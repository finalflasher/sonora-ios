import SwiftUI
import UIKit

enum ArtworkColorExtractor {
    static func extractPalette(from image: UIImage) -> [Color] {
        guard let cgImage = image.cgImage else {
            return defaultPalette
        }
        let width = 12
        let height = 12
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
            return defaultPalette
        }
        ctx.draw(cgImage, in: CGRect(x: 0, y: 0, width: width, height: height))

        var candidates: [(r: Double, g: Double, b: Double, score: Double)] = []
        for idx in stride(from: 0, to: raw.count, by: 4) {
            let r = Double(raw[idx]) / 255.0
            let g = Double(raw[idx + 1]) / 255.0
            let b = Double(raw[idx + 2]) / 255.0
            let maxC = max(r, g, b)
            let minC = min(r, g, b)
            let sat = maxC > 0 ? (maxC - minC) / maxC : 0
            let lum = 0.299 * r + 0.587 * g + 0.114 * b
            if lum > 0.10 && lum < 0.90 {
                let score = sat * 1.6 + (1.0 - abs(lum - 0.5)) * 0.6
                candidates.append((r, g, b, score))
            }
        }
        candidates.sort { $0.score > $1.score }
        var picked: [Color] = []
        var pickedRGB: [(Double, Double, Double)] = []
        for c in candidates {
            let farEnough = pickedRGB.allSatisfy { p in
                let dr = p.0 - c.r, dg = p.1 - c.g, db = p.2 - c.b
                return (dr * dr + dg * dg + db * db) > 0.08
            }
            if farEnough {
                // Slightly boost vibrancy for dark-mode mesh glow
                let ui = UIColor(red: c.r, green: c.g, blue: c.b, alpha: 1.0)
                var h: CGFloat = 0, s: CGFloat = 0, br: CGFloat = 0, a: CGFloat = 0
                ui.getHue(&h, saturation: &s, brightness: &br, alpha: &a)
                let boosted = Color(hue: Double(h), saturation: min(1.0, Double(s) * 1.25), brightness: max(0.32, min(0.82, Double(br) * 1.1)))
                picked.append(boosted)
                pickedRGB.append((c.r, c.g, c.b))
                if picked.count == 3 { break }
            }
        }
        while picked.count < 3 {
            picked.append(defaultPalette[picked.count])
        }
        return picked
    }

    static let defaultPalette: [Color] = [
        Color(red: 0.92, green: 0.16, blue: 0.30),
        Color(red: 0.28, green: 0.14, blue: 0.52),
        Color(red: 0.08, green: 0.22, blue: 0.42)
    ]
}

struct ArtworkImageView: View {
    let url: URL?
    var cornerRadius: CGFloat = 10

    var body: some View {
        AsyncImage(url: url) { phase in
            switch phase {
            case .success(let image):
                image
                    .resizable()
                    .scaledToFill()
            case .failure:
                placeholder
            case .empty:
                placeholder
            @unknown default:
                placeholder
            }
        }
        .clipped()
        .clipShape(RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
    }

    private var placeholder: some View {
        ZStack {
            LinearGradient(
                colors: [Color(white: 0.18), Color(white: 0.10)],
                startPoint: .topLeading,
                endPoint: .bottomTrailing
            )
            Image(systemName: "music.note")
                .font(.system(size: 22, weight: .semibold))
                .foregroundStyle(.white.opacity(0.35))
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
            TimelineView(.animation(minimumInterval: 1.0 / 24.0)) { timeline in
                let t = timeline.date.timeIntervalSinceReferenceDate
                GeometryReader { geo in
                    let w = geo.size.width
                    let h = geo.size.height
                    let c0 = colors.indices.contains(0) ? colors[0] : Color.pink
                    let c1 = colors.indices.contains(1) ? colors[1] : Color.purple
                    let c2 = colors.indices.contains(2) ? colors[2] : Color.blue
                    let pulse = 1.0 + Double(bassLevel) * 0.16

                    ZStack {
                        Color(red: 0.04, green: 0.04, blue: 0.06)

                        if let url = artworkURL {
                            AsyncImage(url: url) { phase in
                                if case .success(let image) = phase {
                                    image
                                        .resizable()
                                        .scaledToFill()
                                        .frame(width: w, height: h)
                                        .blur(radius: 85, opaque: true)
                                        .saturation(1.6)
                                        .opacity(0.42)
                                }
                            }
                        }

                        // Orb 1 — Top Left Breathing
                        Circle()
                            .fill(c0.opacity(0.55))
                            .frame(width: w * 0.95 * pulse, height: w * 0.95 * pulse)
                            .blur(radius: 90)
                            .offset(
                                x: CGFloat(sin(t * 0.35)) * w * 0.22 - w * 0.18,
                                y: CGFloat(cos(t * 0.28)) * h * 0.12 - h * 0.24
                            )

                        // Orb 2 — Mid Right Breathing
                        Circle()
                            .fill(c1.opacity(0.50))
                            .frame(width: w * 0.85 * pulse, height: w * 0.85 * pulse)
                            .blur(radius: 95)
                            .offset(
                                x: CGFloat(cos(t * 0.31)) * w * 0.24 + w * 0.20,
                                y: CGFloat(sin(t * 0.26)) * h * 0.16
                            )

                        // Orb 3 — Bottom Glow
                        Circle()
                            .fill(c2.opacity(0.45))
                            .frame(width: w * 0.90, height: w * 0.90)
                            .blur(radius: 100)
                            .offset(
                                x: CGFloat(sin(t * 0.22 + 1.4)) * w * 0.20,
                                y: h * 0.30 + CGFloat(cos(t * 0.24)) * h * 0.08
                            )

                        LinearGradient(
                            colors: [
                                Color.black.opacity(0.18),
                                Color.black.opacity(0.42),
                                Color.black.opacity(0.78)
                            ],
                            startPoint: .top,
                            endPoint: .bottom
                        )
                    }
                    .frame(width: w, height: h)
                    .clipped()
                }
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
        VStack(spacing: 14) {
            ZStack {
                // Live Beat-Reactive Multi-Layer Halo Glow
                RoundedRectangle(cornerRadius: 26, style: .continuous)
                    .fill(
                        LinearGradient(
                            colors: [accentColor, secondaryColor],
                            startPoint: .topLeading,
                            endPoint: .bottomTrailing
                        )
                    )
                    .aspectRatio(1, contentMode: .fit)
                    .scaleEffect(isPlaying ? (0.98 + bassLevel * 0.10) : 0.86)
                    .blur(radius: isPlaying ? (28 + bassLevel * 26) : 14)
                    .opacity(isPlaying ? (0.48 + Double(bassLevel) * 0.42) : 0.18)

                ArtworkImageView(url: url, cornerRadius: 20)
                    .aspectRatio(1, contentMode: .fit)
                    .overlay(
                        RoundedRectangle(cornerRadius: 20, style: .continuous)
                            .stroke(
                                LinearGradient(
                                    colors: [
                                        .white.opacity(0.28 + Double(bassLevel) * 0.25),
                                        accentColor.opacity(0.35 + Double(bassLevel) * 0.35)
                                    ],
                                    startPoint: .topLeading,
                                    endPoint: .bottomTrailing
                                ),
                                lineWidth: 1.0 + bassLevel * 1.2
                            )
                    )
                    .scaleEffect(isPlaying ? (1.0 + bassLevel * 0.028) : 0.90)
                    .shadow(color: accentColor.opacity(isPlaying ? (0.42 + Double(bassLevel) * 0.30) : 0.15), radius: 26, y: 12)
            }
            .animation(.spring(response: 0.22, dampingFraction: 0.72), value: bassLevel)
            .animation(.spring(response: 0.42, dampingFraction: 0.74), value: isPlaying)

            // Live Micro Beat-Reactive Spectrum Strip
            HStack(alignment: .center, spacing: 5) {
                ForEach(0..<spectrumBars.count, id: \.self) { idx in
                    let h = isPlaying ? max(4, spectrumBars[idx] * 22) : 4
                    Capsule()
                        .fill(
                            LinearGradient(
                                colors: [accentColor.opacity(0.95), .white.opacity(0.85)],
                                startPoint: .bottom,
                                endPoint: .top
                            )
                        )
                        .frame(width: 3.5, height: h)
                        .animation(.easeOut(duration: 0.10), value: spectrumBars[idx])
                }
            }
            .frame(height: 24)
            .opacity(isPlaying ? 0.92 : 0.32)
        }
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
