import SwiftUI

/// Shared Apple HIG layout, spacing, corner-radius, surface, and motion tokens for Sonora.
enum SonoraMetrics {
    static let pageMargin: CGFloat = 20
    static let playerMargin: CGFloat = 24
    static let sectionSpacing: CGFloat = 24
    static let cardSpacing: CGFloat = 14
    static let cardSize: CGFloat = 154
    static let cardRadius: CGFloat = 14
    static let rowArtSize: CGFloat = 52
    static let rowArtRadius: CGFloat = 10
    static let sheetCardRadius: CGFloat = 18
    static let minTapTarget: CGFloat = 44
    static let bottomBarInset: CGFloat = 144
    static let badgeMinWidth: CGFloat = 74
    static let badgeMinHeight: CGFloat = 22
    static let badgeHorizontalPadding: CGFloat = 10
}

enum SonoraSurface {
    static func canvasBackground(oledBlack: Bool) -> Color {
        oledBlack ? .black : Color(red: 0.035, green: 0.035, blue: 0.045)
    }

    static func sheetBackground(oledBlack: Bool) -> Color {
        oledBlack ? .black : Color(red: 0.055, green: 0.055, blue: 0.07)
    }
}

enum SonoraMotion {
    static let playerPresent = Animation.spring(response: 0.36, dampingFraction: 0.88)
    static let snappy = Animation.spring(response: 0.30, dampingFraction: 0.86)
    static let smooth = Animation.spring(response: 0.38, dampingFraction: 0.86)
    static let gentle = Animation.easeInOut(duration: 0.22)
    static let modeOut = Animation.easeOut(duration: 0.11)
    static let modeIn = Animation.easeOut(duration: 0.20).delay(0.08)
    static let reduced = Animation.easeInOut(duration: 0.15)
    static let reducedIn = Animation.easeInOut(duration: 0.15).delay(0.06)

    static func resolve(_ animation: Animation, reduceMotion: Bool) -> Animation {
        reduceMotion ? reduced : animation
    }
}

/// Subtle Apple Music-style tactile press scale that respects Reduce Motion.
struct SonoraPressButtonStyle: ButtonStyle {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    var pressedScale: CGFloat = 0.97

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(configuration.isPressed && !reduceMotion ? pressedScale : 1.0)
            .opacity(configuration.isPressed ? 0.86 : 1.0)
            .animation(
                SonoraMotion.resolve(.spring(response: 0.22, dampingFraction: 0.82), reduceMotion: reduceMotion),
                value: configuration.isPressed
            )
    }
}
