import SwiftUI

/// Android dp -> tvOS points for the gateway (960x540dp vs 1920x1080pt).
enum GatewayMetrics {
    static func dp(_ value: CGFloat) -> CGFloat { value * 2 }
    static let cardWidth = dp(152)
    static let avatarContainer = dp(126)
    static let ring = dp(128)
}

/// Profile card mirroring Android `ProfileCard`: 152dp column, 126dp avatar
/// container, focus scale 1.04, avatar growth (96 -> 102dp) inside a bordered
/// outer circle (114 -> 122dp), primary star badge, name, and the meta slot.
/// Focus is read inside the button label so the card reacts to it, and the
/// focus ring is centred on the avatar rather than the whole card.
struct ProfileGatewayCardView: View {
    let profile: GatewayProfile
    let width: CGFloat
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            ProfileGatewayCardLabel(profile: profile, width: width)
        }
        .buttonStyle(CardButtonStyle())
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(accessibilityLabel)
    }

    private var accessibilityLabel: String {
        var label = profile.name
        if profile.isPrimary { label += ", primary profile" }
        if profile.lock.isLocked { label += ", PIN protected" }
        return label
    }
}

private struct ProfileGatewayCardLabel: View {
    let profile: GatewayProfile
    let width: CGFloat

    @Environment(\.isFocused) private var isFocused
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var focusProgress: CGFloat { isFocused ? 1 : 0 }
    private var avatarSize: CGFloat { GatewayMetrics.dp(96 + 6 * focusProgress) }
    private var outerSize: CGFloat { GatewayMetrics.dp(114 + 8 * focusProgress) }

    var body: some View {
        VStack(spacing: 0) {
            ZStack {
                Circle()
                    .strokeBorder(
                        isFocused ? Color.white.opacity(0.9) : NuvioDesignTokens.Colors.neutral600.opacity(0.75),
                        lineWidth: isFocused ? 4 : 1.5
                    )
                    .frame(width: outerSize, height: outerSize)
                    .shadow(color: .white.opacity(isFocused ? 0.25 : 0), radius: 18)
                ProfileAvatarCircleView(
                    name: profile.name,
                    colorHex: profile.avatarColorHex,
                    size: avatarSize,
                    avatarURL: profile.avatarDisplayURL
                )
                if profile.isPrimary || profile.lock.isLocked {
                    Group {
                        if profile.isPrimary {
                            ProfilePrimaryBadgeView(diameter: GatewayMetrics.dp(26))
                        } else {
                            ProfileLockBadgeView(diameter: GatewayMetrics.dp(26))
                        }
                    }
                    .offset(x: GatewayMetrics.dp(40), y: GatewayMetrics.dp(40))
                }
            }
            .frame(width: GatewayMetrics.avatarContainer, height: GatewayMetrics.avatarContainer)

            Text(profile.name)
                .font(.system(size: 28, weight: isFocused ? .semibold : .medium))
                .foregroundStyle(isFocused ? NuvioDesignTokens.Colors.primaryText : NuvioDesignTokens.Colors.secondaryText)
                .lineLimit(1)
                .truncationMode(.tail)
                .padding(.top, GatewayMetrics.dp(12))

            // Meta slot keeps every card the same height (Android MetaSlotHeight).
            Text(profile.isPrimary ? "PRIMARY" : " ")
                .font(.system(size: 18, weight: .semibold))
                .kerning(1.2)
                .foregroundStyle(ProfileColorParsing.color(hex: ProfileAvatarPalette.primaryBadgeHex))
                .frame(height: GatewayMetrics.dp(16))
                .padding(.top, GatewayMetrics.dp(6))
        }
        .padding(.horizontal, GatewayMetrics.dp(10))
        .padding(.vertical, GatewayMetrics.dp(8))
        .frame(width: width)
        .scaleEffect(reduceMotion ? 1 : (isFocused ? 1.04 : 1))
        .animation(reduceMotion ? nil : .easeOut(duration: 0.21), value: isFocused)
    }
}

/// Add-profile card mirroring Android `AddProfileCard`.
struct ProfileAddCardView: View {
    let width: CGFloat
    let action: () -> Void

    var body: some View {
        Button(action: action) { ProfileAddCardLabel(width: width) }
            .buttonStyle(CardButtonStyle())
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("Add Profile")
    }
}

private struct ProfileAddCardLabel: View {
    let width: CGFloat
    @Environment(\.isFocused) private var isFocused

    var body: some View {
        let outer = GatewayMetrics.dp(isFocused ? 122 : 114)
        VStack(spacing: 0) {
            ZStack {
                Circle()
                    .fill(Color.white.opacity(isFocused ? 0.12 : 0.06))
                    .frame(width: outer, height: outer)
                Circle()
                    .strokeBorder(isFocused ? Color.white.opacity(0.9) : NuvioDesignTokens.Colors.neutral600.opacity(0.5), lineWidth: isFocused ? 4 : 1.5)
                    .frame(width: outer, height: outer)
                Image(systemName: "plus")
                    .font(.system(size: 64, weight: .semibold))
                    .foregroundStyle(isFocused ? Color.white : NuvioDesignTokens.Colors.secondaryText)
            }
            .frame(width: GatewayMetrics.avatarContainer, height: GatewayMetrics.avatarContainer)
            Text("Add Profile")
                .font(.system(size: 28, weight: isFocused ? .semibold : .medium))
                .foregroundStyle(isFocused ? NuvioDesignTokens.Colors.primaryText : NuvioDesignTokens.Colors.secondaryText)
                .lineLimit(1)
                .padding(.top, GatewayMetrics.dp(12))
            Text(" ").font(.system(size: 18)).frame(height: GatewayMetrics.dp(16)).padding(.top, GatewayMetrics.dp(6))
        }
        .padding(.horizontal, GatewayMetrics.dp(10))
        .padding(.vertical, GatewayMetrics.dp(8))
        .frame(width: width)
        .scaleEffect(isFocused ? 1.04 : 1)
        .animation(.easeOut(duration: 0.21), value: isFocused)
    }
}

/// The cards draw their own focus state; the style only removes the system
/// focus platter so nothing is drawn off-centre.
struct CardButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .opacity(configuration.isPressed ? 0.85 : 1)
    }
}
