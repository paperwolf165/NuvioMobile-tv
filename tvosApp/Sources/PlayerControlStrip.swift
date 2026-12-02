import SwiftUI

/// Shared pieces of the Android `PlayerControlsOverlay` button row: the panel
/// identifiers the selection sheet understands, the uniform circular button
/// style, and the speed / resize cycling helpers.
enum PlayerControlStrip {
    enum Panel: String, Identifiable {
        case subtitles, audio, sources, episodes, speed
        var id: String { rawValue }
    }

    static let playbackSpeeds: [Double] = [0.5, 0.75, 1, 1.25, 1.5, 1.75, 2]

    static func speedTitle(_ speed: Double) -> String {
        speed == 1 ? "Normal" : "\(speed.formatted())x"
    }
}

/// Android `ControlButton`: a 48dp circle with a 28dp icon, transparent until
/// focused, then solid white with a black glyph. Every player control uses
/// this one style so the row reads as a single set.
struct PlayerControlButtonStyle: ButtonStyle {
    @Environment(\.isFocused) private var isFocused
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .frame(width: PlayerControlMetrics.button, height: PlayerControlMetrics.button)
            .foregroundStyle(isFocused ? Color.black : Color.white)
            .background(isFocused ? Color.white : Color.clear, in: Circle())
            .contentShape(Circle())
            .scaleEffect(
                reduceMotion ? 1 :
                    (isFocused ? 1.06 : (configuration.isPressed ? 0.94 : 1))
            )
            .animation(reduceMotion ? nil : .easeOut(duration: 0.12), value: isFocused)
            .animation(reduceMotion ? nil : .easeOut(duration: 0.12), value: configuration.isPressed)
    }
}

enum PlayerControlMetrics {
    /// Android 48dp button, 28dp glyph at the 2x tvOS scale, trimmed slightly
    /// so the full row fits a 1920pt screen with the time readout.
    static let button: CGFloat = 80
    static let glyph: CGFloat = 34
    static let spacing: CGFloat = 8
    /// Android `spacing.xxl` / `spacing.xl` around the bottom block.
    static let horizontalPadding: CGFloat = 64
    static let verticalPadding: CGFloat = 48
}

extension PlayerResizeMode {
    var next: PlayerResizeMode {
        let modes = Self.allCases
        guard let index = modes.firstIndex(of: self) else { return .fit }
        return modes[(index + 1) % modes.count]
    }
}
