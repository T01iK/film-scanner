import AppKit
import ImageIO
import QuickLook
import SwiftUI

struct LiveView: View {
    @ObservedObject var live: Live
    @ObservedObject var m: Model

    var body: some View {
        GeometryReader { g in
            ZStack {
                Color(white: 0.12)
                if let p = live.image {
                    let side = m.turn.quarter % 2 != 0
                    let k = min(g.size.width / CGFloat(side ? p.height : p.width), g.size.height / CGFloat(side ? p.width : p.height))
                    Image(decorative: p, scale: 1).resizable().interpolation(.high)
                        .frame(width: CGFloat(p.width) * k, height: CGFloat(p.height) * k)
                        .rotationEffect(.degrees(Double(m.turn.quarter) * 90))
                        .scaleEffect(x: m.turn.mirror ? -1 : 1, y: 1)
                        .opacity(m.scanning ? 0.5 : 1)
                } else {
                    Text(m.status).foregroundStyle(.white.opacity(0.7)).font(.title3)
                }
                if m.scanning { ProgressView().controlSize(.large).tint(.white) }
            }
            .frame(width: g.size.width, height: g.size.height)
        }
    }
}

/// One saved scan: click for Quick Look, Cmd-click to select, right-click for more.
struct Thumb: View {
    let url: URL
    @ObservedObject var m: Model
    @State private var image: CGImage?

    var body: some View {
        let on = m.selection.contains(url)
        Button { m.click(url) } label: {
            Group {
                if let i = image { Image(decorative: i, scale: 2).resizable().scaledToFit() } else { Color(white: 0.25).frame(width: 105) }
            }
            .frame(height: 70)
            .overlay { if on { Rectangle().strokeBorder(Color.accentColor, lineWidth: 3) } }
            .overlay(alignment: .bottomTrailing) {
                if on { Image(systemName: "checkmark.circle.fill").foregroundStyle(.white, Color.accentColor).padding(5) }
            }
        }
        .buttonStyle(.plain)
        .help(url.lastPathComponent)
        .accessibilityLabel(url.lastPathComponent)
        .task(id: url) { image = await Self.load(url) }
        .contextMenu {
            let t = m.targets(url), n = t.count > 1 ? " \(t.count) Scans" : ""
            Button("Open" + n) { m.open(t, with: nil) }
            Menu("Open\(n) In") {
                ForEach(Self.apps(url), id: \.self) { a in
                    Button { m.open(t, with: a) } label: {
                        Label { Text(a.deletingPathExtension().lastPathComponent) } icon: { Image(nsImage: Self.icon(a)) }.labelStyle(.titleAndIcon)
                    }
                }
                Divider()
                Button("Other…") { m.chooseApp(t) }
            }
            Divider()
            Button("Delete" + n, role: .destructive) { m.delete(t) }
        }
    }

    private static func load(_ u: URL) async -> CGImage? {
        await Task.detached {
            guard let s = CGImageSourceCreateWithURL(u as CFURL, nil) else { return nil }
            return CGImageSourceCreateThumbnailAtIndex(s, 0, [kCGImageSourceCreateThumbnailFromImageAlways: true,
                kCGImageSourceCreateThumbnailWithTransform: true, kCGImageSourceThumbnailMaxPixelSize: 210] as CFDictionary)
        }.value
    }

    private static var known: [String: [URL]] = [:]

    /// Apps that can open the picture, the usual one first, the rest by name.
    private static func apps(_ url: URL) -> [URL] {
        let kind = url.pathExtension.lowercased()
        if let k = known[kind] { return k }
        let usual = NSWorkspace.shared.urlForApplication(toOpen: url)
        var names = Set<String>()
        let all = NSWorkspace.shared.urlsForApplications(toOpen: url)
            .sorted { $0.lastPathComponent.localizedStandardCompare($1.lastPathComponent) == .orderedAscending }
        let list = ((usual.map { [$0] } ?? []) + all).filter { names.insert($0.lastPathComponent).inserted }
        if !list.isEmpty { known[kind] = list }
        return list
    }

    private static func icon(_ app: URL) -> NSImage {
        let i = NSWorkspace.shared.icon(forFile: app.path); i.size = NSSize(width: 16, height: 16); return i
    }
}

struct ContentView: View {
    @StateObject var m = Model()

    var body: some View {
        VStack(spacing: 0) {
            LiveView(live: m.live, m: m)
            if !m.shown.isEmpty {
                ScrollView(.horizontal) {
                    LazyHStack(spacing: 6) { ForEach(m.shown, id: \.self) { Thumb(url: $0, m: m) } }.padding(6)
                }
                .frame(height: 82)
                .background(Color.black.opacity(0.001).onTapGesture { m.selection = [] })
            }
            Divider()
            HStack(spacing: 14) {
                Picker("Film", selection: $m.film) { ForEach(Film.allCases, id: \.self) { Label($0.title, systemImage: $0.icon).labelStyle(.titleAndIcon).tag($0) } }.fixedSize()
                Button { m.turn.quarter = (m.turn.quarter + (m.turn.mirror ? 3 : 1)) % 4 } label: { Label("Rotate", systemImage: "rotate.right") }
                Toggle(isOn: $m.turn.mirror) { Label("Mirror", systemImage: "arrow.left.and.right.righttriangle.left.righttriangle.right") }
                    .toggleStyle(.button).help("If writing in the picture reads backwards")
                HStack(spacing: 4) {
                    Image(systemName: "sun.min")
                    Slider(value: $m.brightness, in: -1...1).frame(width: 130)
                    Image(systemName: "sun.max")
                }.help("Brightness. Double-click to reset").onTapGesture(count: 2) { m.brightness = 0 }
                Spacer()
                Button { m.scan() } label: { Label("Scan", systemImage: "scanner").frame(width: 80) }
                    .keyboardShortcut(.defaultAction).controlSize(.large).disabled(!m.connected || m.scanning)
            }.padding(.horizontal, 12).padding(.top, 10)
            HStack(spacing: 10) {
                Text(m.selection.isEmpty ? m.status : "\(m.selection.count) selected").lineLimit(1)
                Spacer()
                Toggle("Earlier scans", isOn: $m.showEarlier).help("Also show scans already in the folder")
                Toggle("Save as TIFF (large)", isOn: $m.tiff)
                Button("Calibrate light") { m.asking = true }.disabled(!m.connected || m.scanning)
                    .help(m.light == nil ? "Evens out the lamp. Needs doing once, without film" : "Calibrated. Do it again if scans look uneven")
                Button("Folder: \(m.folder.lastPathComponent)") { m.chooseFolder() }.help(m.folder.path)
                Button("Show") { try? FileManager.default.createDirectory(at: m.folder, withIntermediateDirectories: true); NSWorkspace.shared.open(m.folder) }
            }.font(.callout).foregroundStyle(.secondary).padding(.horizontal, 12).padding(.vertical, 8)
        }
        .frame(minWidth: 860, minHeight: 620)
        .alert("Take the film out of the scanner", isPresented: $m.asking) {
            Button("Calibrate") { m.calibrate() }
            if m.light != nil { Button("Remove calibration", role: .destructive) { Light.remove(); m.light = nil; m.status = "Calibration removed" } }
            Button("Cancel", role: .cancel) {}
        } message: { Text("The app measures how evenly the lamp shines and corrects every scan from then on. It takes a few seconds and only needs doing once.") }
        .quickLookPreview($m.looking, in: m.shown)
    }
}
