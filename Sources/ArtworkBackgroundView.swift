import SwiftUI
import UIKit

struct MonotoneTheme {
    let accent: Color       // Crisp high-contrast monotone highlight for buttons, scrub bar, active icons
    let deepTint: Color     // Rich ultra-dark monotone surface tint derived from the same hue
    let palette: [Color]    // [accent, midGlow, deepTint] for subtle ambient backdrop
}

enum ArtworkColorExtractor {
    static let defaultTheme = MonotoneTheme(
        accent: Color(white: 0.94),
        deepTint: Color(red: 0.06, green: 0.06, blue: 0.08),
        palette: [
            Color(white: 0.34),
            Color(white: 0.20),
            Color(white: 0.08)
        ]
    )

    static let defaultPalette: [Color] = defaultTheme.palette

    static func extractMonotoneTheme(from image: UIImage) -> MonotoneTheme {
        guard let cgImage = image.cgImage else { return defaultTheme }
        let width = 16
        let height = 16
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

        // Weighted hue voting so dominant contrasting color wins cleanly without muddy browns
        var bestHue: Double = 0
        var bestSat: Double = 0
        var bestScore: Double = -1
        var totalSat: Double = 0
        var count: Double = 0

        for idx in stride(from: 0, to: raw.count, by: 4) {
            let r = Double(raw[idx]) / 255.0
            let g = Double(raw[idx + 1]) / 255.0
            let b = Double(raw[idx + 2]) / 255.0
            let ui = UIColor(red: r, green: g, blue: b, alpha: 1.0)
            var h: CGFloat = 0, s: CGFloat = 0, br: CGFloat = 0, a: CGFloat = 0
            ui.getHue(&h, saturation: &s, brightness: &br, alpha: &a)

            let sat = Double(s)
            let val = Double(br)
            totalSat += sat
            count += 1

            // Skip pure shadows or blown-out whites
            guard val > 0.16 && val < 0.96 else { continue }
            let vibrancy = sat * sat * 2.2 + (1.0 - abs(val - 0.58)) * 0.45
            if vibrancy > bestScore {
                bestScore = vibrancy
                bestHue = Double(h)
                bestSat = sat
            }
        }

        let avgSat = count > 0 ? totalSat / count : 0

        // Monochrome / neutral artwork -> crisp silver-white contrasting monotone theme
        if bestSat < 0.14 && avgSat < 0.12 {
            return defaultTheme
        }

        // High-contrast monotone 2-color system from the single dominant hue:
        // 1) Crisp bright contrasting accent (readable on dark obsidian glass, never neon or muddy)
        let accentSat = min(0.62, max(0.28, bestSat * 0.72))
        let accent = Color(hue: bestHue, saturation: accentSat, brightness: 0.96)

        // 2) Subtle mid-tone ambient glow (same hue, refined low saturation)
        let midGlow = Color(hue: bestHue, saturation: min(0.55, max(0.24, bestSat * 0.65)), brightness: 0.34)

        // 3) Deep monotone dark tint (same hue, dark obsidian base)
        let deepTint = Color(hue: bestHue, saturation: min(0.42, max(0.18, bestSat * 0.50)), brightness: 0.11)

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
                let pulse = 1.0 + Double(bassLevel) * 0.08

                ZStack {
                    Color(red: 0.03, green: 0.03, blue: 0.04)

                    // Subtle monotone top-to-bottom depth gradient (clean, never muddy)
                    LinearGradient(
                        colors: [
                            mid.opacity(0.65),
                            deep.opacity(0.92),
                            Color(red: 0.025, green: 0.025, blue: 0.035)
                        ],
                        startPoint: .top,
                        endPoint: .bottom
                    )

                    // Soft ambient monotone halo behind artwork
                    Circle()
                        .fill(accent.opacity(0.22 + Double(bassLevel) * 0.10))
                        .frame(width: w * 0.92 * pulse, height: w * 0.92 * pulse)
                        .blur(radius: 110)
                        .offset(y: -h * 0.16)
                        .animation(.easeOut(duration: 0.25), value: bassLevel)

                    // Subtle bottom dark scrim for crisp controls contrast
                    LinearGradient(
                        colors: [
                            Color.black.opacity(0.08),
                            Color.black.opacity(0.28),
                            Color.black.opacity(0.72)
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

struct BeatReactiveArtworkView: View {
    let url: URL?
    let isPlaying: Bool
    let bassLevel: CGFloat
    let spectrumBars: [CGFloat]
    let accentColor: Color
    let secondaryColor: Color

    var body: some View {
        ZStack {
            // Subtle, studio-grade monotone ambient glow reacting gently to bass
            RoundedRectangle(cornerRadius: 24, style: .continuous)
                .fill(accentColor.opacity(isPlaying ? (0.28 + Double(bassLevel) * 0.22) : 0.10))
                .aspectRatio(1, contentMode: .fit)
                .scaleEffect(isPlaying ? (0.98 + bassLevel * 0.05) : 0.88)
                .blur(radius: isPlaying ? (30 + bassLevel * 18) : 16)

            ArtworkImageView(url: url, cornerRadius: 18)
                .aspectRatio(1, contentMode: .fit)
                .overlay(
                    RoundedRectangle(cornerRadius: 18, style: .continuous)
                        .stroke(.white.opacity(0.14), lineWidth: 0.7)
                )
                .scaleEffect(isPlaying ? (1.0 + bassLevel * 0.015) : 0.91)
                .shadow(color: .black.opacity(isPlaying ? 0.55 : 0.30), radius: 28, y: 14)
        }
        .animation(.spring(response: 0.28, dampingFraction: 0.78), value: bassLevel)
        .animation(.spring(response: 0.45, dampingFraction: 0.78), value: isPlaying)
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
