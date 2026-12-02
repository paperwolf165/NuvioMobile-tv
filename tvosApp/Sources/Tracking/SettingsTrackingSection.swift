import CoreImage.CIFilterBuiltins
import SwiftUI

/// Trakt and MDBList connections for the active profile. Sign-in uses the
/// device-code flow: the TV shows a short code and a QR to the provider's
/// activation page, and polls until the phone approves.
struct SettingsTrackingSection: View {
    @ObservedObject var trackers: TrackerStore

    var body: some View {
        SettingsWorkspaceContainer {
            SettingsSectionCard(
                title: "Tracking",
                subtitle: "Scrobble what you watch and browse your watchlist and lists in Library. Connections are per profile."
            ) {
                ForEach(TrackerProvider.allCases) { provider in
                    providerRow(provider)
                }
            }
        }
    }

    @ViewBuilder
    private func providerRow(_ provider: TrackerProvider) -> some View {
        let state = trackers.state(provider)
        SettingsPlainRow(
            icon: provider == .trakt ? "checkmark.seal" : "list.bullet.rectangle",
            title: provider.displayName,
            subtitle: statusText(state),
            value: actionTitle(state),
            showsChevron: actionTitle(state) != nil,
            action: action(provider, state: state)
        )
        if case .awaitingApproval(let code) = state {
            approvalPanel(provider, code: code)
                .padding(.vertical, 12)
        }
    }

    private func actionTitle(_ state: TrackerStore.ConnectionState) -> String? {
        switch state {
        case .notConfigured: return nil
        case .disconnected, .failed: return "Connect"
        case .awaitingApproval: return "Cancel"
        case .connected: return "Disconnect"
        }
    }

    private func action(_ provider: TrackerProvider, state: TrackerStore.ConnectionState) -> (() -> Void)? {
        switch state {
        case .notConfigured: return nil
        case .disconnected, .failed: return { trackers.connect(provider) }
        case .awaitingApproval: return { trackers.cancelConnect(provider) }
        case .connected: return { Task { await trackers.disconnect(provider) } }
        }
    }

    private func approvalPanel(_ provider: TrackerProvider, code: TrackerDeviceCode) -> some View {
        HStack(alignment: .center, spacing: 32) {
            if let image = Self.qrImage(code.completeURL.absoluteString) {
                Image(uiImage: image)
                    .interpolation(.none)
                    .resizable()
                    .frame(width: 220, height: 220)
                    .accessibilityLabel("QR code for \(provider.displayName) activation")
            }
            VStack(alignment: .leading, spacing: 10) {
                Text("On your phone, open").foregroundStyle(.secondary)
                Text(code.verificationURL.absoluteString).font(.title3.weight(.semibold))
                Text("and enter").foregroundStyle(.secondary)
                Text(code.userCode)
                    .font(.system(size: 52, weight: .bold, design: .monospaced))
                    .accessibilityLabel("Code \(code.userCode.map(String.init).joined(separator: " "))")
                Text("Waiting for approval...").font(.callout).foregroundStyle(.secondary)
            }
        }
        .padding(.leading, 56)
    }

    private func statusText(_ state: TrackerStore.ConnectionState) -> String {
        switch state {
        case .notConfigured: return "Not configured in this build (add API keys to Secrets.xcconfig)"
        case .disconnected: return "Not connected"
        case .awaitingApproval: return "Waiting for approval"
        case .connected(let username): return username.map { "Connected as \($0)" } ?? "Connected"
        case .failed(let message): return message
        }
    }

    private static func qrImage(_ string: String) -> UIImage? {
        let filter = CIFilter.qrCodeGenerator()
        filter.message = Data(string.utf8)
        filter.correctionLevel = "M"
        guard let output = filter.outputImage?.transformed(by: CGAffineTransform(scaleX: 10, y: 10)),
              let cgImage = CIContext().createCGImage(output, from: output.extent) else { return nil }
        return UIImage(cgImage: cgImage)
    }
}
