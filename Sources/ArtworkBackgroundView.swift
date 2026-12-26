import SwiftUI
import UIKit

struct MonotoneTheme {
    let accent: Color           // First Contrast: primary dominant highlight from artwork
    let secondaryAccent: Color  // Second Contrast: complementary contrasting hue (>= 45° away) from artwork
    let deepTint: Color         // Rich ultra-dark surface tint derived from the dominant hue
    let palette: [Color]        // [accent, midGlow, deepTint, secondaryAccent] for subtle ambient backdrop
}

enum ArtworkColorExtractor {
    static let defaultTheme = MonotoneTheme(
        accent: Color(red: 0.96, green: 0.34, blue: 0.44),
        secondaryAccent: Color(red: 0.44, green: 0.72, blue: 0.98),
        deepTint: Color(red: 0.06, green: 0.06, blue: 0.08),
        palette: [
            Color(red: 0.96, green: 0.34, blue: 0.44),
            Color(white: 0.18),
            Color(white: 0.06),
            Color(red: 0.44, green: 0.72, blue: 0.98)
        ]
    )

    static let defaultPalette: [Color] = defaultTheme.palette

    static func extractMonotoneTheme(from image: UIImage) -> MonotoneTheme {
        guard let cgImage = image.cgImage else { return defaultTheme }
        let width = 24
        let height = 24
        var raw = [UInt8](repeating: 0, count: width * height * 4)
        let colorSpace = CGColorSpaceCreateDeviceRGB()
        guard let ctx = CGContext(
            data: &raw,
            width: width,
            height: height,
            bitsPerComponent: 8,
            bytesPerRow: width * 4,
            space: colorSpace,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else {
            return defaultTheme
        }
        ctx.draw(cgImage, in: CGRect(x: 0, y: 0, width: width, height: height))

        // 24-bin hue histogram focusing on the inner 80% of the artwork (ignores tiny corner logos/watermarks)
        let binCount = 24
        var binWeight = [Double](repeating: 0, count: binCount)
        var binHueSum = [Double](repeating: 0, count: binCount)
        var binSatSum = [Double](repeating: 0, count: binCount)
        var totalSat: Double = 0
        var sampleCount: Double = 0

        let marginX = 2
        let marginY = 2

        for y in marginY..<(height - marginY) {
            for x in marginX..<(width - marginX) {
                let idx = (y * width + x) * 4
                let r = Double(raw[idx]) / 255.0
                let g = Double(raw[idx + 1]) / 255.0
                let b = Double(raw[idx + 2]) / 255.0
                let ui = UIColor(red: r, green: g, blue: b, alpha: 1.0)
                var h: CGFloat = 0, s: CGFloat = 0, br: CGFloat = 0, a: CGFloat = 0
                ui.getHue(&h, saturation: &s, brightness: &br, alpha: &a)

                let hue = Double(h)
                let sat = Double(s)
                let val = Double(br)
                totalSat += sat
                sampleCount += 1

                // Skip near-black shadows, blown-out whites, and grey haze
                guard val > 0.18 && val < 0.96 && sat > 0.16 else { continue }

                // Balanced weighting so large vivid skies/backdrops aren't drowned out by tiny flecks
                let brightnessFactor = 1.0 - abs(val - 0.62) * 0.85
                let weight = pow(sat, 1.15) * max(0.28, brightnessFactor)
                let bin = min(binCount - 1, max(0, Int(hue * Double(binCount))))
                binWeight[bin] += weight
                binHueSum[bin] += hue * weight
                binSatSum[bin] += sat * weight
            }
        }

        let avgSat = sampleCount > 0 ? totalSat / sampleCount : 0
        var bestBin = -1
        var maxWeight: Double = 0
        for b in 0..<binCount {
            if binWeight[b] > maxWeight {
                maxWeight = binWeight[b]
                bestBin = b
            }
        }

        // True monochrome / B&W cover -> crisp pure silver-white + soft platinum 2-tone accent
        if bestBin < 0 || (maxWeight < 0.35 && avgSat < 0.12) {
            return MonotoneTheme(
                accent: Color(white: 0.94),
                secondaryAccent: Color(white: 0.72),
                deepTint: Color(white: 0.07),
                palette: [Color(white: 0.42), Color(white: 0.20), Color(white: 0.06), Color(white: 0.72)]
            )
        }

        let dominantHue = binHueSum[bestBin] / maxWeight
        let dominantSat = binSatSum[bestBin] / maxWeight

        // First Contrast: vibrant Apple-grade primary monotone accent
        let accentSat = min(0.90, max(0.64, dominantSat * 1.15))
        let accent = Color(hue: dominantHue, saturation: accentSat, brightness: 0.95)

        // Second Contrast: find strongest distinct contrasting hue (>= 45° away on hue wheel) in artwork
        var secondBin = -1
        var secondMaxWeight: Double = 0
        for b in 0..<binCount where binWeight[b] > 0 {
            let candidateHue = binHueSum[b] / binWeight[b]
            let rawDist = abs(candidateHue - dominantHue)
            let circDist = min(rawDist, 1.0 - rawDist)
            if circDist >= 0.125 && binWeight[b] > secondMaxWeight {
                secondMaxWeight = binWeight[b]
                secondBin = b
            }
        }

        let secondaryAccent: Color
        if secondBin >= 0 && secondMaxWeight >= maxWeight * 0.14 {
            let secondHue = binHueSum[secondBin] / secondMaxWeight
            let secondSat = binSatSum[secondBin] / secondMaxWeight
            secondaryAccent = Color(
                hue: secondHue,
                saturation: min(0.88, max(0.58, secondSat * 1.12)),
                brightness: 0.95
            )
        } else {
            // Monochromatic artwork -> harmonious split-tonal second contrast
            let shiftedHue = (dominantHue + 0.12).truncatingRemainder(dividingBy: 1.0)
            secondaryAccent = Color(
                hue: shiftedHue,
                saturation: min(0.68, max(0.42, accentSat * 0.72)),
                brightness: 0.97
            )
        }

        // Rich atmospheric mid-tone & deep obsidian tint
        let midGlow = Color(hue: dominantHue, saturation: min(0.76, max(0.42, dominantSat * 0.92)), brightness: 0.34)
        let deepTint = Color(hue: dominantHue, saturation: min(0.56, max(0.26, dominantSat * 0.70)), brightness: 0.11)

        return MonotoneTheme(
            accent: accent,
            secondaryAccent: secondaryAccent,
            deepTint: deepTint,
            palette: [accent, midGlow, deepTint, secondaryAccent]
        )
    }

    static func extractPalette(from image: UIImage) -> [Color] {
        extractMonotoneTheme(from: image).palette
    }
}

struct ArtworkImageView: View {
    let url: URL?
    var cornerRadius: CGFloat = 12
    @State private var useFallbackURL = false

    private var effectiveURL: URL? {
        guard let url else { return nil }
        if useFallbackURL && url.absoluteString.contains("maxresdefault.jpg") {
            return URL(string: url.absoluteString.replacingOccurrences(of: "maxresdefault.jpg", with: "hqdefault.jpg"))
        }
        return url
    }

    var body: some View {
        AsyncImage(url: effectiveURL) { phase in
            switch phase {
            case .success(let image):
                image
                    .resizable()
                    .scaledToFill()
            case .failure:
                placeholder
                    .onAppear {
                        if !useFallbackURL, let s = url?.absoluteString, s.contains("maxresdefault.jpg") {
                            useFallbackURL = true
                        }
                    }
            case .empty:
                placeholder
            @unknown default:
                placeholder
            }
        }
        .clipped()
        .clipShape(RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
        .onChange(of: url) { _, _ in
            useFallbackURL = false
        }
    }

    private var placeholder: some View {
        ZStack {
            LinearGradient(
                colors: [Color(white: 0.14), Color(white: 0.08)],
                startPoint: .topLeading,
                endPoint: .bottomTrailing
            )
            Image(systemName: "music.note")
                .font(.system(size: 20, weight: .medium))
                .foregroundStyle(.white.opacity(0.28))
        }
    }
}

/// Clean Apple Music-style static atmospheric gradient (zero blinking/breathing; pure #000000 in OLED Black Mode)
struct BreathingMeshBackdrop: View {
    let artworkURL: URL?
    let colors: [Color]
    let bassLevel: CGFloat
    let oledBlack: Bool

    var body: some View {
        if oledBlack {
            Color.black.ignoresSafeArea()
        } else {
            GeometryReader { geo in
                let w = geo.size.width
                let h = geo.size.height
                let accent = colors.indices.contains(0) ? colors[0] : Color(white: 0.4)
                let mid = colors.indices.contains(1) ? colors[1] : Color(white: 0.18)
                let deep = colors.indices.contains(2) ? colors[2] : Color(white: 0.06)
                let secondary = colors.indices.contains(3) ? colors[3] : accent

                ZStack {
                    Color(red: 0.025, green: 0.025, blue: 0.035)

                    LinearGradient(
                        colors: [
                            mid.opacity(0.82),
                            deep.opacity(0.95),
                            Color(red: 0.02, green: 0.02, blue: 0.03)
                        ],
                        startPoint: .top,
                        endPoint: .bottom
                    )

                    // Dual-Contrast GPU RadialGradient atmospheric bloom (zero live blur = 120fps)
                    RadialGradient(
                        colors: [
                            accent.opacity(0.30),
                            mid.opacity(0.12),
                            Color.clear
                        ],
                        center: UnitPoint(x: 0.35, y: 0.22),
                        startRadius: 10,
                        endRadius: w * 0.82
                    )

                    RadialGradient(
                        colors: [
                            secondary.opacity(0.20),
                            Color.clear
                        ],
                        center: UnitPoint(x: 0.78, y: 0.48),
                        startRadius: 8,
                        endRadius: w * 0.68
                    )

                    // Subtle bottom dark scrim for crisp controls contrast
                    LinearGradient(
                        colors: [
                            Color.black.opacity(0.06),
                            Color.black.opacity(0.26),
                            Color.black.opacity(0.76)
                        ],
                        startPoint: .top,
                        endPoint: .bottom
                    )
                }
                .frame(width: w, height: h)
                .clipped()
            }
            .ignoresSafeArea()
        }
    }
}

/// Rock-solid Apple Music hero artwork (zero blinking/breathing; clean spring scale on Play/Pause)
struct BeatReactiveArtworkView: View {
    let url: URL?
    let isPlaying: Bool
    let bassLevel: CGFloat
    let spectrumBars: [CGFloat]
    let accentColor: Color
    let secondaryColor: Color

    var body: some View {
        ArtworkImageView(url: url, cornerRadius: 16)
            .aspectRatio(1, contentMode: .fit)
            .overlay(
                RoundedRectangle(cornerRadius: 16, style: .continuous)
                    .stroke(.white.opacity(0.12), lineWidth: 0.6)
            )
            .scaleEffect(isPlaying ? 1.0 : 0.87)
            .shadow(color: .black.opacity(isPlaying ? 0.52 : 0.28), radius: isPlaying ? 28 : 14, y: isPlaying ? 14 : 7)
            .animation(.spring(response: 0.42, dampingFraction: 0.80), value: isPlaying)
    }
}

/// Full-Artwork Overlaid Faded 40-Bar High-Sensitivity Real-Time FFT Visualizer
/// Left = Bass (32-220Hz), Center = Vocals (220Hz-3.8kHz), Right = Treble (3.8-15.5kHz)
struct AudioSpectrumVisualizerView: View {
    @ObservedObject var visualizer: VisualizerModel
    let isPlaying: Bool
    let accent: Color
    var secondaryAccent: Color? = nil
    var barCount: Int = 40
    var opacityLevel: Double = 0.78

    var body: some View {
        let second = secondaryAccent ?? accent
        ZStack(alignment: .bottom) {
            // Subtle bottom fade scrim so artwork remains vivid while thin spectrum bars stay legible
            LinearGradient(
                colors: [
                    Color.clear,
                    Color.black.opacity(0.18 * opacityLevel),
                    Color.black.opacity(0.52 * opacityLevel)
                ],
                startPoint: .top,
                endPoint: .bottom
            )

            Canvas { context, size in
                let src = visualizer.bars
                let srcCount = src.count
                let count = max(16, min(60, barCount))
                guard srcCount > 0, size.width > 0, size.height > 0 else { return }

                let insetX: CGFloat = 14
                let usableW = max(1, size.width - insetX * 2)
                let barWidth: CGFloat = count <= 28 ? 3.2 : (count >= 48 ? 1.8 : 2.3)
                let totalBarsW = CGFloat(count) * barWidth
                let spacing = max(1.6, (usableW - totalBarsW) / CGFloat(max(1, count - 1)))
                let maxH = size.height * 0.88
                let minH: CGFloat = 3.0

                let shading = GraphicsContext.Shading.linearGradient(
                    Gradient(colors: [accent, second]),
                    startPoint: CGPoint(x: insetX, y: size.height),
                    endPoint: CGPoint(x: size.width - insetX, y: size.height)
                )

                for i in 0..<count {
                    // Smooth linear resampling from 40 FFT bands to live user barCount
                    let pos = count > 1 ? Double(i) * Double(srcCount - 1) / Double(count - 1) : 0
                    let lo = Int(floor(pos))
                    let hi = min(srcCount - 1, lo + 1)
                    let frac = CGFloat(pos - Double(lo))
                    let sampled = src[lo] * (1 - frac) + src[hi] * frac
                    let raw = isPlaying ? max(0.04, min(1.0, sampled)) : 0.04

                    let h = max(minH, raw * maxH)
                    let x = insetX + CGFloat(i) * (barWidth + spacing)
                    let y = size.height - h - 10
                    let rect = CGRect(x: x, y: y, width: barWidth, height: h)
                    let path = Path(roundedRect: rect, cornerRadius: barWidth * 0.5)
                    let alpha = min(1.0, (0.24 + Double(raw) * 0.62) * opacityLevel)

                    var barCtx = context
                    barCtx.opacity = alpha
                    barCtx.fill(path, with: shading)
                }
            }
            .mask(
                LinearGradient(
                    stops: [
                        .init(color: .clear, location: 0.0),
                        .init(color: .black.opacity(0.75), location: 0.25),
                        .init(color: .black, location: 1.0)
                    ],
                    startPoint: .top,
                    endPoint: .bottom
                )
            )
        }
        .allowsHitTesting(false)
    }
}

// Progressive top edge blur under Dynamic Island / status bar
struct ProgressiveTopBlurOverlay: View {
    var body: some View {
        VStack(spacing: 0) {
            Rectangle()
                .fill(.ultraThinMaterial)
                .frame(height: 68)
                .mask(
                    LinearGradient(
                        stops: [
                            .init(color: .black, location: 0.0),
                            .init(color: .black.opacity(0.75), location: 0.55),
                            .init(color: .clear, location: 1.0)
                        ],
                        startPoint: .top,
                        endPoint: .bottom
                    )
                )
            Spacer()
        }
        .ignoresSafeArea(edges: .top)
        .allowsHitTesting(false)
    }
}

extension Color {
    init(hex: String) {
        let clean = hex.trimmingCharacters(in: CharacterSet.alphanumerics.inverted)
        var int: UInt64 = 0
        Scanner(string: clean).scanHexInt64(&int)
        let r = Double((int >> 16) & 0xFF) / 255.0
        let g = Double((int >> 8) & 0xFF) / 255.0
        let b = Double(int & 0xFF) / 255.0
        self.init(red: r, green: g, blue: b)
    }
}
