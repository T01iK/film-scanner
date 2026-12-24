import CoreGraphics
import Foundation

/// Owns the device. Frames arrive on the USB thread and are handled on `queue`.
final class Scanner: @unchecked Sendable {
    struct Settings { var film = Film.color; var brightness: Float = 0 }

    var onPreview: ((CGImage) -> Void)?
    var onButton: (() -> Void)?
    var onLost: (() -> Void)?

    private let queue = DispatchQueue(label: "scanner")
    private var device: OpaquePointer?
    private var settings = Settings()
    private var busy = false                 // a preview is being made (guarded by lock)
    private let lock = NSLock()

    private var full = false                 // which mode the scanner is in
    private var live = 90, exposure = 12     // exposure for the live view and for the scan
    private var ratio = 0.3                 // how much shorter the scan's has to be; learned with every scan
    private var wait = 0, tooBright = 1 << 20
    private var look = fs_look()
    private var job: Job?

    /// One scan: up to three exposures, each four times as long as the one before, several pictures of each.
    private final class Job {
        var times = [1], frames: [Int32] = [10]
        var sums: [[UInt32]] = []
        var units: [Int] = []       // exposure used for each
        var k = 0, n: Int32 = 0     // which exposure, pictures of it so far
        var level = 0.0, stale = 0  // brightness of the last picture; pictures thrown away because they still had the old exposure
        var tries = 0, exposed = false
        let captured: () -> Void, done: ([Float]) -> Void
        init(captured: @escaping () -> Void, done: @escaping ([Float]) -> Void) { self.captured = captured; self.done = done }

        /// Spends the pictures where this film needs them. A pixel is best served by the longest exposure that does not blow it out.
        func plan(_ raw: UnsafePointer<UInt8>) {
            var share = [0.0, 0.0, 0.0], all = 0.0
            for i in stride(from: 0, to: Int(FS_N), by: 97) { let v = raw[i]; share[v < 15 ? 2 : v < 58 ? 1 : 0] += 1; all += 1 }
            times = []; frames = []
            for k in 0..<3 where k == 0 || share[k] > 0.005 * all {
                times.append([1, 4, 16][k]); frames.append(max(2, Int32((10 * share[k] / all).rounded())))
            }
            sums = times.map { _ in [UInt32](repeating: 0, count: Int(FS_N)) }
        }

        func merged() -> [Float] {
            var out = [Float](repeating: 0, count: Int(FS_N))
            let t = units.map { Float($0) / Float(units[0]) }
            let p = sums.map { s in s.withUnsafeBufferPointer { b in
                let m = UnsafeMutablePointer<UInt32>.allocate(capacity: b.count)
                m.initialize(from: b.baseAddress!, count: b.count); return m } }
            fs_merge(p.map { UnsafePointer<UInt32>($0) as UnsafePointer<UInt32>? }, t, frames, Int32(p.count), &out)
            p.forEach { $0.deallocate() }
            return out
        }
    }

    /// Returns nil if it worked, otherwise what went wrong.
    func open() -> String? {
        close()
        var error: UnsafePointer<CChar>?
        let me = Unmanaged.passUnretained(self).toOpaque()
        let d = fs_open({ ctx, data, full in
            Unmanaged<Scanner>.fromOpaque(ctx!).takeUnretainedValue().frame(data!, full)
        }, { ctx, event in
            let s = Unmanaged<Scanner>.fromOpaque(ctx!).takeUnretainedValue()
            if event == 1 { s.onButton?() } else { s.onLost?() }
        }, me, &error)
        guard let d else { return error.map { String(cString: $0) } ?? "The scanner could not be opened." }
        queue.sync { device = d; full = false; wait = 2; look = fs_look() }
        return nil
    }

    func close() {
        let d: OpaquePointer? = queue.sync { let d = device; device = nil; job = nil; return d }
        if let d { fs_close(d) }
        queue.sync {}
    }

    func set(_ s: Settings) { queue.async { self.settings = s } }

    /// `captured` is called when the film may be moved, `done` gets the linear picture. Both on background queues.
    func scan(captured: @escaping () -> Void = {}, done: @escaping ([Float]) -> Void) {
        queue.async {
            guard self.job == nil, self.device != nil else { return }
            self.job = Job(captured: captured, done: done)
            self.tooBright = 1 << 20
            self.exposure = min(max(Int(Double(self.live) * self.ratio), 1), 450)
            self.change(full: true)
        }
    }

    private func change(full: Bool) {
        guard let device else { return }
        self.full = full
        wait = full ? 0 : 2
        if !fs_start(device, full, Int32(full ? exposure : live)) { job = nil; onLost?() }
    }

    private func units(_ k: Int) -> Int { min(exposure * (job?.times[k] ?? 1), 1900) }   // 1900 = nearly the whole 0.2 s

    // USB thread
    private func frame(_ data: UnsafePointer<UInt8>, _ full: Bool) {
        lock.lock(); let skip = busy; busy = true; lock.unlock()
        if skip { return }
        let copy = Data(bytes: data, count: Int(full ? FS_N : FS_LIVE))
        queue.async {
            if full == self.full {      // not one from before the mode changed
                copy.withUnsafeBytes { b in
                    let p = b.bindMemory(to: UInt8.self).baseAddress!
                    if full { self.collect(p) } else { self.show(p) }
                }
            }
            self.lock.lock(); self.busy = false; self.lock.unlock()
        }
    }

    /// Live view
    private func show(_ data: UnsafePointer<UInt8>) {
        guard let device else { return }
        let w = Int(FS_PW), h = Int(FS_PH), s = settings
        var px = [UInt8](repeating: 0, count: w * h * 4)
        let top = Int(fs_preview(data, s.film.c, s.brightness, &look, &px))
        if let i = makeImage(Data(px), w, h, bits: 8, channels: 4) { onPreview?(i) }

        if wait > 0 { wait -= 1; return }
        var next = live
        if top >= 250 { next = live * 6 / 10 }
        else if top < 190 || top > 235 { next = Int(Double(live) * min(pow(215 / Double(max(top, 20)), 2.2), 8)) }
        next = min(max(next, 1), 400)
        if next != live { live = next; wait = 3; fs_set_exposure(device, Int32(next)) }
    }

    /// Scan
    private func collect(_ raw: UnsafePointer<UInt8>) {
        guard let device, let job else { return }
        if wait > 0 { wait -= 1; return }
        if !job.exposed {
            // The clearest part of the film should be just below white. Short exposures go in coarse steps,
            // so remember which one was too bright and do not go back to it.
            let top = Int(fs_highlight(raw))
            var next = exposure
            if top >= 240 { tooBright = min(tooBright, exposure); next = top >= 250 ? exposure / 2 : exposure * 8 / 10 }
            else if top < 150 { next = Int(Double(exposure) * min(210 / Double(max(top - 4, 4)), 20)) }
            next = min(max(min(next, tooBright - 1), 1), 450)
            job.tries += 1
            if next != exposure && job.tries < 8 { exposure = next; wait = 2; fs_set_exposure(device, Int32(next)); return }
            job.exposed = true
            job.plan(raw)
            ratio = Double(exposure) / Double(live)
        }
        let level = stride(from: 0, to: Int(FS_N), by: 97).reduce(0.0) { $0 + Double(raw[$1]) }
        if job.n == 0 && job.k > 0 && job.stale < 2 && level < job.level * 1.02 { job.stale += 1; return }
        if job.n == 0 { job.units.append(units(job.k)); job.stale = 0 }
        job.level = level
        job.sums[job.k].withUnsafeMutableBufferPointer { b in for i in 0..<b.count { b[i] &+= UInt32(raw[i]) } }
        job.n += 1
        let last = job.k == job.times.count - 1
        // A new exposure only shows in the picture after next, so ask for it one picture early
        if job.n == job.frames[job.k] - 1 && !last { fs_set_exposure(device, Int32(units(job.k + 1))) }
        guard job.n == job.frames[job.k] else { return }
        if !last { job.k += 1; job.n = 0; return }
        self.job = nil
        job.captured()
        DispatchQueue.global(qos: .userInitiated).async { job.done(job.merged()) }
        change(full: false)
    }
}
