import AppKit
import SwiftUI

final class Delegate: NSObject, NSApplicationDelegate {
    func applicationShouldTerminateAfterLastWindowClosed(_: NSApplication) -> Bool { true }
}

struct FilmScannerApp: App {
    @NSApplicationDelegateAdaptor(Delegate.self) var delegate
    var body: some Scene { Window("Film Scanner", id: "main") { ContentView() } }
}

/// For testing: "Film Scanner" --scan out.jpg [--film color|bw|slide] [--quarter 0-3] [--mirror] [--brightness x]
func commandLineScan(_ a: [String]) -> Int32 {
    func value(_ k: String) -> String? { a.firstIndex(of: k).flatMap { $0 + 1 < a.count ? a[$0 + 1] : nil } }
    let film: Film = ["bw": .bw, "slide": .slide][value("--film") ?? ""] ?? .color
    let turn = Turn(quarter: Int(value("--quarter") ?? "2") ?? 2, mirror: a.contains("--mirror"))
    let b = Float(value("--brightness") ?? "0") ?? 0
    let s = Scanner()
    if let e = s.open() { print(e); return 1 }
    let t = DispatchSemaphore(value: 0)
    var ok = false
    s.scan { l in ok = develop(l, film, b, turn, Light.load()).map { write($0, to: URL(fileURLWithPath: value("--scan")!)) } ?? false; t.signal() }
    let r = t.wait(timeout: .now() + 30)
    s.close()
    print(r == .timedOut ? "No picture within 30 seconds" : ok ? "Saved" : "Could not save")
    return ok ? 0 : 1
}

@main enum Main {
    static func main() {
        let a = CommandLine.arguments
        if a.contains("--scan") { exit(commandLineScan(a)) }
        FilmScannerApp.main()
    }
}
