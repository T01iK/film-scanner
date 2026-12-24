import AppKit
import SwiftUI
import UniformTypeIdentifiers

@MainActor final class Live: ObservableObject { @Published var image: CGImage? }

@MainActor final class Model: ObservableObject {
    let live = Live()           // on its own, so that a new picture does not redraw the whole window
    @Published var status = "Connecting…"
    @Published var connected = false
    @Published var scanning = false
    @Published var light = Light.load()     // measured evenness of the lamp
    @Published var asking = false           // about to calibrate
    @Published var saved: [URL] = []        // scans made since the app was opened, newest first
    @Published var earlier: [URL] = []      // scans found in the folder
    @Published var showEarlier: Bool { didSet { keep(); refresh() } }
    @Published var selection: Set<URL> = []
    @Published var looking: URL?            // scan shown in Quick Look
    private var scans = 0
    @Published var film: Film { didSet { keep() } }
    @Published var brightness = 0.0 { didSet { keep() } }
    @Published var turn: Turn { didSet { keep() } }
    @Published var tiff: Bool { didSet { keep() } }
    @Published var folder: URL { didSet { keep(); refresh() } }

    let scanner = Scanner()
    private let d = UserDefaults.standard

    init() {
        d.register(defaults: ["quarter": 2, "earlier": true])
        film = Film(rawValue: d.integer(forKey: "film")) ?? .color
        turn = Turn(quarter: d.integer(forKey: "quarter"), mirror: d.bool(forKey: "mirror"))
        tiff = d.bool(forKey: "tiff")
        showEarlier = d.bool(forKey: "earlier")
        folder = d.string(forKey: "folder").map { URL(fileURLWithPath: $0) }
            ?? FileManager.default.urls(for: .picturesDirectory, in: .userDomainMask)[0].appendingPathComponent("Film Scans")
        scanner.onPreview = { i in Task { @MainActor in self.live.image = i } }
        scanner.onButton = { Task { @MainActor in self.scan() } }
        scanner.onLost = { Task { @MainActor in
            self.connected = false; self.scanning = false; self.live.image = nil
            self.status = "The scanner was unplugged."
            self.scanner.close()
        } }
        keep()
        refresh()
        // Scans may have been moved or deleted while another app was in front
        NotificationCenter.default.addObserver(forName: NSApplication.didBecomeActiveNotification, object: nil, queue: .main) { _ in
            Task { @MainActor in self.refresh() }
        }
        connect()
        // Plugging the scanner in later just works
        Timer.scheduledTimer(withTimeInterval: 2, repeats: true) { _ in Task { @MainActor in if !self.connected { self.connect() } } }
    }

    private func keep() {
        d.set(film.rawValue, forKey: "film"); d.set(turn.quarter, forKey: "quarter"); d.set(turn.mirror, forKey: "mirror")
        d.set(tiff, forKey: "tiff"); d.set(showEarlier, forKey: "earlier"); d.set(folder.path, forKey: "folder")
        scanner.set(.init(film: film, brightness: Float(brightness)))
    }

    func connect() {
        if let e = scanner.open() { connected = false; status = e } else { connected = true; status = "Ready" }
    }

    /// Returns false if the scanner is busy or missing.
    private func begin(_ text: String) -> Bool {
        guard connected, !scanning else { return false }
        scanning = true
        status = text
        scans += 1
        let n = scans
        Task { @MainActor in
            try? await Task.sleep(for: .seconds(30))
            guard self.scanning, self.scans == n else { return }
            self.scanning = false; self.connected = false     // reconnects by itself
            self.scanner.close()
            self.status = "The scanner stopped sending pictures. Try again."
        }
        return true
    }

    /// Measures the lamp; the film has to be out.
    func calibrate() {
        guard begin("Measuring the light…") else { return }
        scanner.scan { linear in
            let m = Light.measure(linear)
            Task { @MainActor in
                self.scanning = false
                guard let m else { self.status = "Not calibrated: take the film out of the scanner first"; return }
                do {
                    try Light.save(m.light)
                    self.light = m.light
                    self.status = "Light calibrated. The darkest corner was \(Int((m.falloff * 100).rounded()))% darker"
                } catch { self.status = "Could not save the calibration: \(error.localizedDescription)" }
            }
        }
    }

    func scan() {
        guard begin("Scanning… don't move the film") else { return }
        let (film, brightness, turn, tiff, folder, light) = (film, Float(brightness), turn, tiff, folder, light)
        scanner.scan(captured: { Task { @MainActor in if self.scanning { self.status = "Saving… you can move the film now" } } }) { linear in
            let image = develop(linear, film, brightness, turn, light)
            let f = DateFormatter(); f.locale = Locale(identifier: "en_US_POSIX"); f.dateFormat = "yyyyMMdd_HHmmss"
            let url = folder.appendingPathComponent("scan_\(f.string(from: Date())).\(tiff ? "tif" : "jpg")")
            try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            let ok = image.map { write($0, to: url) } ?? false
            Task { @MainActor in
                self.scanning = false
                if ok { self.saved.insert(url, at: 0); self.status = "Saved \(url.lastPathComponent)" }
                else { self.status = "Could not save to \(folder.path)" }
            }
        }
    }

    /// Everything in the row at the bottom, newest first.
    var shown: [URL] { saved + (showEarlier ? earlier.filter { !saved.contains($0) } : []) }

    func refresh() {
        let f = FileManager.default
        let there = saved.filter { f.fileExists(atPath: $0.path) }
        if there != saved { saved = there }
        let names = showEarlier ? (try? f.contentsOfDirectory(atPath: folder.path)) ?? [] : []
        let found = names.filter { $0.hasPrefix("scan_") && ["jpg", "tif"].contains(($0 as NSString).pathExtension.lowercased()) }
            .sorted(by: >).map { folder.appendingPathComponent($0) }
        if found != earlier { earlier = found }
        let kept = selection.intersection(shown)
        if kept != selection { selection = kept }
    }

    /// What the menu of a scan works on: the whole selection if the scan is part of it.
    func targets(_ u: URL) -> [URL] { selection.contains(u) ? shown.filter(selection.contains) : [u] }

    func click(_ u: URL) {
        if (NSApp.currentEvent?.modifierFlags ?? NSEvent.modifierFlags).contains(.command) {
            if selection.remove(u) == nil { selection.insert(u) }
        } else { selection = []; looking = u }
    }

    /// Moves scans to the Trash.
    func delete(_ urls: [URL]) {
        do {
            for u in urls where FileManager.default.fileExists(atPath: u.path) { try FileManager.default.trashItem(at: u, resultingItemURL: nil) }
            status = urls.count == 1 ? "Moved \(urls[0].lastPathComponent) to the Trash" : "Moved \(urls.count) scans to the Trash"
        } catch { status = "Could not delete: \(error.localizedDescription)" }
        if let l = looking, urls.contains(l) { looking = nil }
        refresh()
    }

    func open(_ urls: [URL], with app: URL?) {
        guard let app = app ?? NSWorkspace.shared.urlForApplication(toOpen: urls[0]) else { return }
        NSWorkspace.shared.open(urls, withApplicationAt: app, configuration: NSWorkspace.OpenConfiguration())
    }

    func chooseApp(_ urls: [URL]) {
        let p = NSOpenPanel()
        p.directoryURL = URL(fileURLWithPath: "/Applications"); p.allowedContentTypes = [.application]
        p.prompt = "Open"
        if p.runModal() == .OK, let u = p.url { open(urls, with: u) }
    }

    func chooseFolder() {
        let p = NSOpenPanel()
        p.canChooseDirectories = true; p.canChooseFiles = false; p.canCreateDirectories = true
        p.prompt = "Save scans here"
        if p.runModal() == .OK, let u = p.url { folder = u }
    }
}
