import SwiftUI

/// Signed-in devices for the Nuvio account, with remote sign-out for every
/// session except this Apple TV (which signs out from the account section).
struct SettingsDevicesSection: View {
    @ObservedObject var auth: AuthStore
    @ObservedObject var devices: DeviceSessionStore
    @State private var pendingRevoke: DeviceSession?

    var body: some View {
        SettingsSectionCard(title: "Signed-in Devices", subtitle: "Sign out devices you no longer use") {
            if auth.session == nil {
                SettingsPlainRow(icon: "rectangle.connected.to.line.below", title: "Sign in to see the devices on your Nuvio account")
            } else {
                ForEach(devices.sessions) { session in
                    SettingsPlainRow(
                        icon: symbol(session),
                        title: title(session),
                        subtitle: detail(session),
                        value: session.isCurrent ? "This Apple TV" : "Sign Out",
                        action: session.isCurrent ? nil : { pendingRevoke = session }
                    )
                }
                SettingsPlainRow(
                    icon: "arrow.clockwise",
                    title: devices.isLoading ? "Refreshing…" : "Refresh",
                    subtitle: devices.message,
                    action: { Task { await devices.refresh(auth: auth) } }
                )
            }
        }
        .task(id: auth.signedInEmail) { await devices.refresh(auth: auth) }
        .confirmationDialog(
            "Sign out \(pendingRevoke?.deviceName ?? "this device")?",
            isPresented: Binding(get: { pendingRevoke != nil }, set: { if !$0 { pendingRevoke = nil } }),
            titleVisibility: .visible
        ) {
            Button("Sign Out Device", role: .destructive) {
                if let session = pendingRevoke {
                    Task { await devices.revoke(session, auth: auth) }
                }
                pendingRevoke = nil
            }
            Button("Cancel", role: .cancel) { pendingRevoke = nil }
        } message: {
            Text("That device will need to sign in to Nuvio again.")
        }
    }

    private func title(_ session: DeviceSession) -> String {
        session.deviceName?.trimmedNonEmpty ?? session.clientName ?? "Unknown device"
    }

    private func detail(_ session: DeviceSession) -> String {
        var parts: [String] = []
        if let client = session.clientName { parts.append(client) }
        if let platform = session.platform?.trimmedNonEmpty { parts.append(platform) }
        if let date = session.lastActiveDate {
            parts.append("Active \(date.formatted(.relative(presentation: .named)))")
        }
        return parts.joined(separator: " · ")
    }

    private func symbol(_ session: DeviceSession) -> String {
        let platform = (session.platform ?? "").lowercased()
        switch session.clientName {
        case "Nuvio TV": return platform.hasPrefix("tvos") ? "appletv" : "tv"
        case "Nuvio Mobile": return "iphone"
        case "Nuvio Desktop": return "desktopcomputer"
        case "Nuvio Web": return "globe"
        default: return "questionmark.square"
        }
    }
}
