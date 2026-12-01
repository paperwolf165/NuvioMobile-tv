import SwiftUI
import UIKit

struct SettingsView: View {
    @EnvironmentObject private var auth: AuthStore
    @EnvironmentObject private var addons: AddonStore
    @EnvironmentObject private var integrations: IntegrationStore
    @EnvironmentObject private var library: LibraryStore
    @EnvironmentObject private var profiles: TVProfileStore
    @EnvironmentObject private var homePreferences: HomePreferencesStore
    @EnvironmentObject private var watchProgress: WatchProgressStore
    @EnvironmentObject private var watchedItems: WatchedItemsStore
    @EnvironmentObject private var trackers: TrackerStore
    @EnvironmentObject private var deviceSessions: DeviceSessionStore
    @EnvironmentObject private var settingsSync: ProfileSettingsSync
    @EnvironmentObject private var collections: CollectionStore
    @EnvironmentObject private var home: HomeStore
    @StateObject private var paritySettings = NuvioSettingsStore()
    @State private var cacheMessage: String?
    @State private var showLogout = false
    @FocusState private var focus: Action?

    enum Action: Hashable {
        case account, logout, clearCache, skipIntro, syncIntegrations
        case profile(Int), hero, catalogType, unreleased, homeItem(String, Int)
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 30) {
                NuvioPageHeader(
                    title: "Settings",
                    subtitle: "Account, Home, playback integrations, and storage"
                )
                SettingsAccountSection(
                    auth: auth,
                    addons: addons,
                    profiles: profiles,
                    focus: $focus,
                    onSignOut: { showLogout = true }
                )
                SettingsHomeSection(
                    auth: auth,
                    profiles: profiles,
                    preferences: homePreferences,
                    focus: $focus
                )
                SettingsRootView(
                    state: paritySettings.state,
                    onChange: handleChange
                )
                SettingsIntegrationsSection(
                    auth: auth,
                    addons: addons,
                    integrations: integrations,
                    focus: $focus
                )
                SettingsTrackingSection(trackers: trackers)
                SettingsDevicesSection(auth: auth, devices: deviceSessions)
                storageSection
            }
            .padding(48)
        }
        .defaultFocus($focus, auth.session == nil ? .account : .profile(profiles.activeProfileID))
        .confirmationDialog("Sign out of Nuvio?", isPresented: $showLogout, titleVisibility: .visible) {
            Button("Sign Out", role: .destructive) { Task { await signOut() } }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("Account data and synchronized addons will be removed from this Apple TV.")
        }
    }

    /// Applies a parity settings change; the skip-intro row also drives the
    /// runtime IntegrationStore the player reads, keeping one source of
    /// truth for the feature across both settings surfaces.
    private func handleChange(_ change: NuvioSettingsChange) {
        paritySettings.handle(change)
        settingsSync.noteLocalChange(change)
        if change.settingID == "playback.skipIntroButton",
           case .toggle(let enabled) = change.value {
            integrations.setSkipIntroEnabled(enabled)
        }
    }

    private var storageSection: some View {
        NuvioPanel {
            VStack(alignment: .leading, spacing: 16) {
                Label("Storage", systemImage: "internaldrive")
                    .font(.title2.weight(.semibold))
                Text("Clear cached artwork and addon responses. Your library and addon list stay saved.")
                    .foregroundStyle(.secondary)
                NuvioButton(title: "Clear Network Cache", symbol: "trash") {
                    URLCache.shared.removeAllCachedResponses()
                    Task { await ArtworkLoader.shared.clear() }
                    cacheMessage = "Network and artwork caches cleared."
                }
                .frame(width: 310)
                .focused($focus, equals: .clearCache)
                if let cacheMessage {
                    NuvioStatusMessage(message: cacheMessage, symbol: "checkmark.circle.fill")
                }
                Divider()
                Label(
                    "Nuvio \(appVersion) on \(UIDevice.current.systemName) \(UIDevice.current.systemVersion)",
                    systemImage: "appletv.fill"
                )
                .font(.callout)
                .foregroundStyle(.secondary)
            }
        }
    }

    private var appVersion: String {
        let short = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "1.0"
        let build = Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "1"
        return "\(short) (\(build))"
    }

    private func signOut() async {
        URLCache.shared.removeAllCachedResponses()
        TVSyncClientIdentity.clear()
        addons.clearForLogout()
        library.clearForLogout()
        watchProgress.clearForLogout()
        watchedItems.clearForLogout()
        trackers.clearForLogout()
        deviceSessions.clearForLogout()
        settingsSync.clearForLogout()
        collections.clearForLogout()
        home.clearForLogout()
        profiles.clear()
        integrations.clearForLogout()
        homePreferences.clearForLogout()
        PlaybackProgressStore().clearAll()
        await auth.logout()
    }
}
