import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers

enum Film: Int, CaseIterable {
    case color = 0, bw = 1, slide = 2
    var title: String { ["Colour negative", "Black & white", "Slide"][rawValue] }
    var icon: String { ["camera.filters", "circle.lefthalf.filled", "photo"][rawValue] }
    var c: fs_film { fs_film(rawValue: UInt32(rawValue)) }
}

func makeImage(_ data: Data, _ w: Int, _ h: Int, bits: Int, channels: Int) -> CGImage? {
    let info: UInt32 = channels == 4 ? CGImageAlphaInfo.noneSkipLast.rawValue
        : CGImageAlphaInfo.none.rawValue | (bits == 16 ? CGBitmapInfo.byteOrder16Little.rawValue : 0)
    return CGImage(width: w, height: h, bitsPerComponent: bits, bitsPerPixel: bits * channels, bytesPerRow: w * channels * bits / 8,
                   space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGBitmapInfo(rawValue: info),
                   provider: CGDataProvider(data: data as CFData)!, decode: nil, shouldInterpolate: true, intent: .defaultIntent)
}

struct Turn: Equatable {
    var quarter = 2          // clockwise quarter turns; the lens turns the picture upside down, hence 2
    var mirror = false

    /// Rearranges 16 bit RGB pixels: quarter turns first, then left-right mirroring.
    func apply(_ p: [UInt16], _ w: Int, _ h: Int) -> ([UInt16], Int, Int) {
        let q = ((quarter % 4) + 4) % 4
        let (W, H) = q % 2 == 0 ? (w, h) : (h, w)
        var out = [UInt16](repeating: 0, count: p.count)
        p.withUnsafeBufferPointer { s in out.withUnsafeMutableBufferPointer { o in
            for Y in 0..<H { for X in 0..<W {
                let x0 = mirror ? W - 1 - X : X
                let (x, y): (Int, Int)
                switch q {
                case 0: (x, y) = (x0, Y)
                case 1: (x, y) = (Y, h - 1 - x0)
                case 2: (x, y) = (w - 1 - x0, h - 1 - Y)
                default: (x, y) = (w - 1 - Y, x0)
                }
                let a = 3 * (y * w + x), b = 3 * (Y * W + X)
                o[b] = s[a]; o[b + 1] = s[a + 1]; o[b + 2] = s[a + 2]
            } }
        } }
        return (out, W, H)
    }
}

/// The measured evenness of the lamp, kept between launches.
enum Light {
    private static let file = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appendingPathComponent("Film Scanner/light.json")

    static func load() -> [Float]? {
        guard let d = try? Data(contentsOf: file), let l = try? JSONDecoder().decode([Float].self, from: d), l.count == Int(FS_LN), l.allSatisfy({ $0 > 0 }) else { return nil }
        return l
    }
    static func save(_ l: [Float]) throws {
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try JSONEncoder().encode(l).write(to: file, options: .atomic)
    }
    static func remove() { try? FileManager.default.removeItem(at: file) }

    /// Nil if there seems to be film in the scanner.
    static func measure(_ linear: [Float]) -> (light: [Float], falloff: Float)? {
        var l = [Float](repeating: 0, count: Int(FS_LN)), f: Float = 0
        return fs_light(linear, &l, &f) ? (l, f) : nil
    }
}

func develop(_ raw: [Float], _ film: Film, _ brightness: Float, _ turn: Turn, _ light: [Float]?) -> CGImage? {
    var linear = raw
    fs_level(&linear, light)
    var rgb = [UInt16](repeating: 0, count: Int(FS_N) * 3)
    fs_develop(linear, film.c, brightness, &rgb)
    let (p, w, h) = turn.apply(rgb, Int(FS_W), Int(FS_H))
    return makeImage(p.withUnsafeBytes { Data($0) }, w, h, bits: 16, channels: 3)
}

func write(_ image: CGImage, to url: URL) -> Bool {
    let tiff = url.pathExtension.lowercased().hasPrefix("tif")
    guard let d = CGImageDestinationCreateWithURL(url as CFURL, (tiff ? UTType.tiff : UTType.jpeg).identifier as CFString, 1, nil) else { return false }
    let options: [CFString: Any] = tiff ? [kCGImagePropertyTIFFDictionary: [kCGImagePropertyTIFFCompression: 5]]
        : [kCGImageDestinationLossyCompressionQuality: 0.95]
    // JPEG has 8 bits per colour
    var out = image
    if !tiff, let c = CGContext(data: nil, width: image.width, height: image.height, bitsPerComponent: 8, bytesPerRow: 0,
                                space: image.colorSpace!, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) {
        c.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
        out = c.makeImage() ?? image
    }
    CGImageDestinationAddImage(d, out, options as CFDictionary)
    return CGImageDestinationFinalize(d)
}
