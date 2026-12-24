// Draws the app icon: swift icon.swift   (writes AppIcon.icns next to it)
import AppKit

func draw(_ px: Int) -> Data {
    let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: px, pixelsHigh: px, bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true,
                               isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
    let g = NSGraphicsContext(bitmapImageRep: rep)!; NSGraphicsContext.current = g
    let c = g.cgContext
    c.scaleBy(x: CGFloat(px) / 1024, y: CGFloat(px) / 1024)
    func rgb(_ h: Int) -> CGColor { CGColor(srgbRed: CGFloat(h >> 16) / 255, green: CGFloat(h >> 8 & 255) / 255, blue: CGFloat(h & 255) / 255, alpha: 1) }
    func fill(_ p: CGPath, _ a: Int, _ b: Int, _ r: CGRect) {        // gradient, top to bottom
        c.saveGState(); c.addPath(p); c.clip()
        let grad = CGGradient(colorsSpace: CGColorSpace(name: CGColorSpace.sRGB), colors: [rgb(a), rgb(b)] as CFArray, locations: [0, 1])!
        c.drawLinearGradient(grad, start: CGPoint(x: 0, y: r.maxY), end: CGPoint(x: 0, y: r.minY), options: []); c.restoreGState()
    }
    func round(_ r: CGRect, _ k: CGFloat) -> CGPath { CGPath(roundedRect: r, cornerWidth: k, cornerHeight: k, transform: nil) }

    let plate = CGRect(x: 100, y: 100, width: 824, height: 824), shape = round(plate, 186)
    fill(shape, 0xFFC45C, 0xE8622C, plate)
    c.addPath(shape); c.clip()

    // Film across the plate
    let film = CGRect(x: 60, y: 252, width: 904, height: 520)
    c.setShadow(offset: CGSize(width: 0, height: -14 * CGFloat(px) / 1024), blur: 36 * CGFloat(px) / 1024, color: CGColor(gray: 0, alpha: 0.4))
    c.setFillColor(rgb(0x2A1C1A)); c.fill(film)
    c.setShadow(offset: .zero, blur: 0, color: nil)
    for x in stride(from: 122 as CGFloat, to: 960, by: 104) {
        for y in [274 as CGFloat, 694] { fill(round(CGRect(x: x, y: y, width: 52, height: 56), 13), 0xFFD88A, 0xF6A04E, CGRect(x: x, y: y, width: 52, height: 56)) }
    }

    // The picture: negative on the left, finished on the right
    let pic = CGRect(x: 232, y: 352, width: 560, height: 320), mid = pic.midX
    func scene(_ skyA: Int, _ skyB: Int, _ sun: Int, _ far: Int, _ near: Int) {
        fill(CGPath(rect: pic, transform: nil), skyA, skyB, pic)
        c.setFillColor(rgb(sun)); c.fillEllipse(in: CGRect(x: mid - 58, y: 520, width: 116, height: 116))
        c.setFillColor(rgb(far)); c.move(to: CGPoint(x: 232, y: 430)); c.addLine(to: CGPoint(x: 372, y: 566)); c.addLine(to: CGPoint(x: 500, y: 440))
        c.addLine(to: CGPoint(x: 640, y: 590)); c.addLine(to: CGPoint(x: 792, y: 440)); c.addLine(to: CGPoint(x: 792, y: 352)); c.addLine(to: CGPoint(x: 232, y: 352)); c.fillPath()
        c.setFillColor(rgb(near)); c.move(to: CGPoint(x: 232, y: 470)); c.addCurve(to: CGPoint(x: 792, y: 420), control1: CGPoint(x: 400, y: 330), control2: CGPoint(x: 600, y: 500))
        c.addLine(to: CGPoint(x: 792, y: 352)); c.addLine(to: CGPoint(x: 232, y: 352)); c.fillPath()
    }
    c.saveGState(); c.addPath(round(pic, 26)); c.clip()
    c.saveGState(); c.clip(to: CGRect(x: 0, y: 0, width: mid, height: 1024)); scene(0x8A4220, 0xB8622E, 0x3B1A16, 0xE59A5C, 0xF9C79A); c.restoreGState()
    c.saveGState(); c.clip(to: CGRect(x: mid, y: 0, width: 1024, height: 1024)); scene(0x4FB4EE, 0xC4EBFA, 0xFFE27A, 0x3F7F96, 0x3E9B62); c.restoreGState()
    c.restoreGState()

    // Scanning light where one turns into the other
    c.setShadow(offset: .zero, blur: 40 * CGFloat(px) / 1024, color: rgb(0xFFFFFF))
    c.setFillColor(rgb(0xFFFFFF)); c.addPath(round(CGRect(x: mid - 9, y: 316, width: 18, height: 392), 9)); c.fillPath()
    g.flushGraphics()
    return rep.representation(using: .png, properties: [:])!
}

let here = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
let set = FileManager.default.temporaryDirectory.appendingPathComponent("AppIcon-\(UUID()).iconset")
try FileManager.default.createDirectory(at: set, withIntermediateDirectories: true)
for s in [16, 32, 128, 256, 512] { for k in [1, 2] {
    try draw(s * k).write(to: set.appendingPathComponent("icon_\(s)x\(s)\(k == 2 ? "@2x" : "").png"))
} }
let p = Process(); p.executableURL = URL(fileURLWithPath: "/usr/bin/iconutil")
p.arguments = ["-c", "icns", set.path, "-o", here.appendingPathComponent("AppIcon.icns").path]
try p.run(); p.waitUntilExit()
try FileManager.default.removeItem(at: set)
