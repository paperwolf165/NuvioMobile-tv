import CoreImage.CIFilterBuiltins
import SwiftUI

/// Trakt and MDBList connections for the active profile. Sign-in uses the
/// device-code flow: the TV shows a short code and a QR to the provider's
/// activation page, and polls until the phone approves.
struct SettingsTrackingSection: View {
    @ObservedObject var trackers: TrackerStore

    var body: some View {
        NuvioPanel {
            VStack(alignment: .leading, spacing: 18) {
                Label("Tracking", systemImage: "checkmark.rectangle.stack")
                    .font(.title2.weight(.semibold))
                Text("Scrobble what you watch and browse your watchlist and lists in Library. Connections are per profile.")
                    .foregroundStyle(.secondary)
                ForEach(TrackerProvider.allCases) { provider in
                    providerRow(provider)
                }
            }
        }
    }

    @ViewBuilder
    private func providerRow(_ provider: TrackerProvider) -> some View {
        let state = trackers.state(provider)
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 16) {
                Image(systemName: provider == .trakt ? "checkmark.seal" : "list.bullet.rectangle")
                    .font(.title3)
                    .frame(width: 40)
                VStack(alignment: .leading, spacing: 4) {
                    Text(provider.displayName).font(.headline)
                    Text(statusText(state)).font(.callout).foregroundStyle(.secondary)
                }
                Spacer()
                actionButton(provider, state: state)
                    .frame(width: 300)
            }
            if case .awaitingApproval(let code) = state {
                approvalPanel(provider, code: code)
            }
        }
        .padding(.vertical, 6)
    }

    @ViewBuilder
    private func actionButton(_ provider: TrackerProvider, state: TrackerStore.ConnectionState) -> some View {
        switch state {
        case .notConfigured:
            EmptyView()
        case .disconnected, .failed:
            NuvioButton(title: "Connect", symbol: "link") { trackers.connect(provider) }
        case .awaitingApproval:
            NuvioButton(title: "Cancel", symbol: "xmark") { trackers.cancelConnect(provider) }
        case .connected:
            NuvioButton(title: "Disconnect", symbol: "link.badge.minus") {
                Task { await trackers.disconnect(provider) }
            }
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
