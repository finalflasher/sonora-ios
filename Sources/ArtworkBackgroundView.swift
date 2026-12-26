import SwiftUI
import UIKit

struct MonotoneTheme {
    let accent: Color       // Vibrant high-contrast dominant highlight for buttons, scrub bar, visualizer, active icons
    let deepTint: Color     // Rich ultra-dark surface tint derived from the same hue
    let palette: [Color]    // [accent, midGlow, deepTint] for subtle ambient backdrop
}

enum ArtworkColorExtractor {
    static let defaultTheme = MonotoneTheme(
        accent: Color(red: 0.96, green: 0.34, blue: 0.44),
        deepTint: Color(red: 0.06, green: 0.06, blue: 0.08),
        palette: [
            Color(red: 0.96, green: 0.34, blue: 0.44),
            Color(white: 0.18),
            Color(white: 0.06)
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

                // Weight strongly toward rich mid-to-bright saturated dominant tones
                let brightnessFactor = 1.0 - abs(val - 0.62) * 0.9
                let weight = pow(sat, 1.45) * max(0.25, brightnessFactor)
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

        // True monochrome / B&W cover -> crisp pure silver-white Apple-style accent
        if bestBin < 0 || (maxWeight < 0.35 && avgSat < 0.12) {
            return MonotoneTheme(
                accent: Color(white: 0.94),
                deepTint: Color(white: 0.07),
                palette: [Color(white: 0.42), Color(white: 0.20), Color(white: 0.06)]
            )
        }

        let dominantHue = binHueSum[bestBin] / maxWeight
        let dominantSat = binSatSum[bestBin] / maxWeight

        // Vibrant, rich, jewel-tone Apple-grade accent (never muddy or washed-out pastel!)
        let accentSat = min(0.92, max(0.68, dominantSat * 1.18))
        let accentBright = 0.95
        let accent = Color(hue: dominantHue, saturation: accentSat, brightness: accentBright)

        // Rich atmospheric mid-tone & deep obsidian tint
        let midGlow = Color(hue: dominantHue, saturation: min(0.78, max(0.45, dominantSat * 0.95)), brightness: 0.36)
        let deepTint = Color(hue: dominantHue, saturation: min(0.58, max(0.28, dominantSat * 0.72)), brightness: 0.12)

        return MonotoneTheme(
            accent: accent,
            deepTint: deepTint,
            palette: [accent, midGlow, deepTint]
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

                    // Pure GPU RadialGradient atmospheric bloom (zero live blur rasterization = 120fps pull-down)
                    RadialGradient(
                        colors: [
                            accent.opacity(0.32),
                            mid.opacity(0.14),
                            Color.clear
                        ],
                        center: UnitPoint(x: 0.5, y: 0.24),
                        startRadius: 10,
                        endRadius: w * 0.85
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

    var body: some View {
        ZStack(alignment: .bottom) {
            // Subtle bottom fade scrim so artwork remains vivid while thin spectrum bars stay legible
            LinearGradient(
                colors: [
                    Color.clear,
                    Color.black.opacity(0.22),
                    Color.black.opacity(0.54)
                ],
                startPoint: .top,
                endPoint: .bottom
            )

            Canvas { context, size in
                let bars = visualizer.bars
                let count = bars.count
                guard count > 0, size.width > 0, size.height > 0 else { return }

                let insetX: CGFloat = 14
                let usableW = max(1, size.width - insetX * 2)
                let barWidth: CGFloat = 2.2
                let totalBarsW = CGFloat(count) * barWidth
                let spacing = max(2.0, (usableW - totalBarsW) / CGFloat(max(1, count - 1)))
                let maxH = size.height * 0.86
                let minH: CGFloat = 3.0

                for i in 0..<count {
                    let raw = isPlaying ? max(0.04, min(1.0, bars[i])) : 0.04
                    let h = max(minH, raw * maxH)
                    let x = insetX + CGFloat(i) * (barWidth + spacing)
                    let y = size.height - h - 10
                    let rect = CGRect(x: x, y: y, width: barWidth, height: h)
                    let path = Path(roundedRect: rect, cornerRadius: barWidth * 0.5)
                    let alpha = 0.24 + Double(raw) * 0.54 // Tasteful faded translucency over artwork
                    context.fill(path, with: .color(accent.opacity(alpha)))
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
