import SwiftUI

/// Signed-in devices for the Nuvio account, with remote sign-out for every
/// session except this Apple TV (which signs out from the account section).
struct SettingsDevicesSection: View {
    @ObservedObject var auth: AuthStore
    @ObservedObject var devices: DeviceSessionStore
    @State private var pendingRevoke: DeviceSession?

    var body: some View {
        NuvioPanel {
            VStack(alignment: .leading, spacing: 18) {
                HStack {
                    Label("Signed-in Devices", systemImage: "rectangle.connected.to.line.below")
                        .font(.title2.weight(.semibold))
                    Spacer()
                    if devices.isLoading { ProgressView() }
                }
                if auth.session == nil {
                    Text("Sign in to see the devices on your Nuvio account.")
                        .foregroundStyle(.secondary)
                } else {
                    ForEach(devices.sessions) { session in
                        row(session)
                    }
                    NuvioButton(title: "Refresh", symbol: "arrow.clockwise") {
                        Task { await devices.refresh(auth: auth) }
                    }
                    .frame(width: 260)
                }
                if let message = devices.message {
                    NuvioStatusMessage(message: message, symbol: "info.circle")
                }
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

    private func row(_ session: DeviceSession) -> some View {
        HStack(spacing: 16) {
            Image(systemName: symbol(session))
                .font(.title3)
                .frame(width: 40)
            VStack(alignment: .leading, spacing: 4) {
                Text(title(session)).font(.headline)
                Text(detail(session)).font(.callout).foregroundStyle(.secondary)
            }
            Spacer()
            if session.isCurrent {
                Text("This Apple TV").font(.callout.weight(.semibold)).foregroundStyle(.secondary)
            } else {
                NuvioButton(title: "Sign Out", symbol: "rectangle.portrait.and.arrow.right") {
                    pendingRevoke = session
                }
                .frame(width: 240)
            }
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
