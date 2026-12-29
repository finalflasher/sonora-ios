import Foundation
import CoreGraphics
import ImageIO
import UniformTypeIdentifiers
import AppKit

func measureMs(iterations: Int = 20, _ block: () -> Void) -> Double {
    block()
    let start = DispatchTime.now().uptimeNanoseconds
    for _ in 0..<iterations { block() }
    return Double(DispatchTime.now().uptimeNanoseconds - start) / 1_000_000.0 / Double(iterations)
}

func makeSyntheticAlbumArt(size: Int) -> (CGImage, Data) {
    let cs = CGColorSpaceCreateDeviceRGB()
    let ctx = CGContext(
        data: nil, width: size, height: size,
        bitsPerComponent: 8, bytesPerRow: 0, space: cs,
        bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue
    )!
    let colors = [
        CGColor(red: 0.96, green: 0.18, blue: 0.28, alpha: 1.0),
        CGColor(red: 0.16, green: 0.12, blue: 0.34, alpha: 1.0),
        CGColor(red: 0.08, green: 0.56, blue: 0.88, alpha: 1.0)
    ] as CFArray
    let grad = CGGradient(colorsSpace: cs, colors: colors, locations: [0.0, 0.55, 1.0])!
    ctx.drawLinearGradient(grad, start: CGPoint(x: 0, y: CGFloat(size)), end: CGPoint(x: CGFloat(size), y: 0), options: [])
    let cg = ctx.makeImage()!
    let data = NSMutableData()
    let dest = CGImageDestinationCreateWithData(data, UTType.jpeg.identifier as CFString, 1, nil)!
    CGImageDestinationAddImage(dest, cg, [kCGImageDestinationLossyCompressionQuality: 0.88] as CFDictionary)
    CGImageDestinationFinalize(dest)
    return (cg, data as Data)
}

print("=== Sonora iOS (v3.2.0) Automated macOS Performance Benchmarks ===")

// 1. ArtworkURLUpgrader: Per-call NSRegularExpression compile vs precompiled static let
let sampleURLs = [
    "https://lh3.googleusercontent.com/abc123=w120-h120-l90-rj",
    "https://yt3.ggpht.com/xyz789=s600-c-k-c0x00ffffff-no-rj",
    "https://lh3.googleusercontent.com/def456=w544-h544-l90-rj"
]
let oldRegexMs = measureMs(iterations: 10) {
    for _ in 0..<250 {
        for raw in sampleURLs {
            var s = raw
            if let r = try? NSRegularExpression(pattern: "=w\\d+-h\\d+[^\\s]*") {
                s = r.stringByReplacingMatches(in: s, range: NSRange(s.startIndex..., in: s), withTemplate: "=w1200-h1200-l90-rj")
            }
            _ = URL(string: s)
        }
    }
}
let preWh = try! NSRegularExpression(pattern: "=w\\d+-h\\d+[^\\s]*")
let preS = try! NSRegularExpression(pattern: "=s\\d+[^\\s]*")
let newRegexMs = measureMs(iterations: 10) {
    for _ in 0..<250 {
        for raw in sampleURLs {
            var s = raw
            let range = NSRange(s.startIndex..., in: s)
            if preWh.firstMatch(in: s, range: range) != nil {
                s = preWh.stringByReplacingMatches(in: s, range: range, withTemplate: "=w1200-h1200-l90-rj")
            } else if preS.firstMatch(in: s, range: range) != nil {
                s = preS.stringByReplacingMatches(in: s, range: range, withTemplate: "=w1200-h1200-l90-rj")
            }
            _ = URL(string: s)
        }
    }
}
print(String(format: "ArtworkURLUpgrader (750 URLs): Per-call regex = %.2f ms -> Static regex = %.2f ms (%.1fx faster)",
             oldRegexMs, newRegexMs, oldRegexMs / max(newRegexMs, 0.001)))

// 2. ImageIO Card Downsampling (420px) vs Full 1200x1200 Decode (AsyncImage)
let (fullArt, jpegData) = makeSyntheticAlbumArt(size: 1200)
let fullBytes = fullArt.bytesPerRow * fullArt.height
var thumbBytes = 0
let thumbMs = measureMs(iterations: 15) {
    let src = CGImageSourceCreateWithData(jpegData as CFData, [kCGImageSourceShouldCache: false] as CFDictionary)!
    let opts: [CFString: Any] = [
        kCGImageSourceCreateThumbnailFromImageAlways: true,
        kCGImageSourceShouldCacheImmediately: true,
        kCGImageSourceCreateThumbnailWithTransform: true,
        kCGImageSourceThumbnailMaxPixelSize: 420
    ]
    let img = CGImageSourceCreateThumbnailAtIndex(src, 0, opts as CFDictionary)!
    thumbBytes = img.bytesPerRow * img.height
}
print(String(format: "Artwork Downsample (420px vs 1200px): %.2f ms | %.2f MB vs %.2f MB (%.1fx less RAM)",
             thumbMs, Double(thumbBytes) / (1024 * 1024), Double(fullBytes) / (1024 * 1024),
             Double(fullBytes) / Double(max(thumbBytes, 1))))

// 3. RGB->HSV Palette Extraction: Old NSColor.getHue() x400 vs Pure-Swift Math x400
let pxCount = 24 * 24
var raw = [UInt8](repeating: 140, count: pxCount * 4)
for i in 0..<pxCount {
    raw[i * 4] = UInt8((i * 17) % 256)
    raw[i * 4 + 1] = UInt8((i * 41) % 256)
    raw[i * 4 + 2] = UInt8((i * 73) % 256)
    raw[i * 4 + 3] = 255
}
let oldHsvMs = measureMs(iterations: 50) {
    var sum = 0.0
    for y in 2..<22 {
        for x in 2..<22 {
            let idx = (y * 24 + x) * 4
            let c = NSColor(calibratedRed: CGFloat(raw[idx]) / 255.0, green: CGFloat(raw[idx + 1]) / 255.0, blue: CGFloat(raw[idx + 2]) / 255.0, alpha: 1.0)
            var h: CGFloat = 0, s: CGFloat = 0, b: CGFloat = 0, a: CGFloat = 0
            c.getHue(&h, saturation: &s, brightness: &b, alpha: &a)
            sum += Double(h + s + b)
        }
    }
    if sum < -1 { print(sum) }
}
let newHsvMs = measureMs(iterations: 50) {
    var sum = 0.0
    let inv = 1.0 / 255.0
    for y in 2..<22 {
        for x in 2..<22 {
            let idx = (y * 24 + x) * 4
            let r = Double(raw[idx]) * inv
            let g = Double(raw[idx + 1]) * inv
            let b = Double(raw[idx + 2]) * inv
            let maxC = max(r, max(g, b))
            let minC = min(r, min(g, b))
            let delta = maxC - minC
            let s = maxC > 0.0001 ? delta / maxC : 0.0
            var h = 0.0
            if delta > 0.0001 {
                if maxC == r { h = ((g - b) / delta).truncatingRemainder(dividingBy: 6.0); if h < 0 { h += 6.0 } }
                else if maxC == g { h = ((b - r) / delta) + 2.0 }
                else { h = ((r - g) / delta) + 4.0 }
                h /= 6.0
            }
            sum += h + s + maxC
        }
    }
    if sum < -1 { print(sum) }
}
print(String(format: "RGB->HSV Palette Loop (400 px): Obj-C getHue = %.3f ms -> Pure Swift = %.3f ms (%.1fx faster)",
             oldHsvMs, newHsvMs, oldHsvMs / max(newHsvMs, 0.0001)))
