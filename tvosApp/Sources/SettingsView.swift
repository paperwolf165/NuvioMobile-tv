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

    /// Android `SettingsCategory` order (classic rail style).
    enum Page: String, CaseIterable, Identifiable {
        case account, profiles, layout, discovery, playback, integrations, tracking, advanced, about
        var id: String { rawValue }

        var title: String {
            switch self {
            case .account: return "Account"
            case .profiles: return "Profiles"
            case .layout: return "Layout"
            case .discovery: return "Content Discovery"
            case .playback: return "Playback"
            case .integrations: return "Integrations"
            case .tracking: return "Tracking"
            case .advanced: return "Advanced"
            case .about: return "About"
            }
        }

        var subtitle: String {
            switch self {
            case .account: return "Your Nuvio account and signed-in devices"
            case .profiles: return "Who uses this Apple TV"
            case .layout: return "Home layout, posters, and theme"
            case .discovery: return "Home sections, hero, and collections"
            case .playback: return "Player, audio, subtitles, and skipping"
            case .integrations: return "Debrid, TMDB, MDBList, and Anime Skip"
            case .tracking: return "Trakt and MDBList scrobbling and lists"
            case .advanced: return "Network, diagnostics, and storage"
            case .about: return "Version and credits"
            }
        }

        var systemImage: String {
            switch self {
            case .account: return "person.crop.circle"
            case .profiles: return "person.2"
            case .layout: return "square.grid.2x2"
            case .discovery: return "safari"
            case .playback: return "play.circle"
            case .integrations: return "link"
            case .tracking: return "arrow.triangle.2.circlepath"
            case .advanced: return "wrench.and.screwdriver"
            case .about: return "info.circle"
            }
        }
    }

    @State private var page: Page = .account
    @State private var pageSelectTask: Task<Void, Never>?
    @FocusState private var railFocus: Page?

    var body: some View {
        HStack(alignment: .top, spacing: 0) {
            rail
            Divider().opacity(0.25)
            ScrollView {
                VStack(alignment: .leading, spacing: 30) {
                    SettingsDetailHeader(title: page.title, subtitle: page.subtitle)
                    pageContent
                }
                .padding(.leading, 48)
                .padding(.trailing, NuvioDesignTokens.Spacing.Screen.horizontal)
                .padding(.vertical, 40)
                .frame(maxWidth: .infinity, alignment: .leading)
                .id(page)
            }
            .focusSection()
        }
        .background(NuvioDesignTokens.Colors.canvas.ignoresSafeArea())
        .defaultFocus($railFocus, .account)
        .confirmationDialog("Sign out of Nuvio?", isPresented: $showLogout, titleVisibility: .visible) {
            Button("Sign Out", role: .destructive) { Task { await signOut() } }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("Account data and synchronized addons will be removed from this Apple TV.")
        }
    }

    /// Android rail: 220dp wide; moving focus onto a category switches the
    /// page after a short delay (SETTINGS_TAB_FOCUS_SELECT_DELAY_MS = 140).
    private var rail: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("Settings")
                .nuvioTextStyle(.headline)
                .foregroundStyle(.white)
                .padding(.leading, 24)
                .padding(.bottom, 18)
            ForEach(Page.allCases) { item in
                Button {
                    page = item
                } label: {
                    SettingsPageRailLabel(page: item, isSelected: page == item)
                }
                .buttonStyle(SettingsRailButtonStyle())
                .focused($railFocus, equals: item)
            }
            Spacer(minLength: 0)
        }
        .padding(.vertical, 40)
        .padding(.leading, NuvioDesignTokens.Spacing.Screen.horizontal - 24)
        .padding(.trailing, 20)
        .frame(width: 440, alignment: .topLeading)
        .focusSection()
        .onChange(of: railFocus) { _, focused in
            guard let focused else { return }
            pageSelectTask?.cancel()
            pageSelectTask = Task { @MainActor in
                try? await Task.sleep(for: .milliseconds(140))
                guard !Task.isCancelled, railFocus == focused else { return }
                page = focused
            }
        }
    }

    @ViewBuilder
    private var pageContent: some View {
        switch page {
        case .account:
            SettingsAccountSection(
                auth: auth,
                addons: addons,
                profiles: profiles,
                focus: $focus,
                showsProfiles: false,
                onSignOut: { showLogout = true }
            )
            SettingsDevicesSection(auth: auth, devices: deviceSessions)
        case .profiles:
            SettingsAccountSection(
                auth: auth,
                addons: addons,
                profiles: profiles,
                focus: $focus,
                showsAccount: false,
                onSignOut: { showLogout = true }
            )
        case .layout:
            LayoutSettingsView(state: paritySettings.state, onChange: handleChange)
        case .discovery:
            SettingsHomeSection(
                auth: auth,
                profiles: profiles,
                preferences: homePreferences,
                addons: addons,
                focus: $focus
            )
        case .playback:
            PlaybackSettingsView(state: paritySettings.state, onChange: handleChange)
        case .integrations:
            IntegrationsSettingsView(state: paritySettings.state, onChange: handleChange)
            SettingsIntegrationsSection(
                auth: auth,
                addons: addons,
                integrations: integrations,
                focus: $focus
            )
        case .tracking:
            SettingsTrackingSection(trackers: trackers)
        case .advanced:
            NetworkSettingsView(state: paritySettings.state, onChange: handleChange)
            DiagnosticsSettingsView(state: paritySettings.state, diagnostics: NuvioPlaybackDiagnostics(), onChange: handleChange)
            storageSection
        case .about:
            AboutSettingsView(state: paritySettings.state, onChange: handleChange)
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
                    .nuvioTextStyle(.sectionTitle)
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

private struct SettingsPageRailLabel: View {
    let page: SettingsView.Page
    let isSelected: Bool
    @Environment(\.isFocused) private var isFocused

    var body: some View {
        HStack(spacing: 18) {
            Image(systemName: page.systemImage)
                .font(.system(size: 26, weight: .medium))
                .frame(width: 40)
            Text(page.title)
                .font(.system(size: 28, weight: isSelected || isFocused ? .semibold : .medium))
                .lineLimit(1)
                .minimumScaleFactor(0.8)
            Spacer(minLength: 0)
        }
        .foregroundStyle(isFocused ? Color.black : (isSelected ? Color.white : NuvioDesignTokens.Colors.secondaryText))
        .padding(.horizontal, 24)
        .frame(height: 64)
        .background(
            RoundedRectangle(cornerRadius: 16, style: .continuous)
                .fill(isFocused ? Color.white : (isSelected ? NuvioDesignTokens.Colors.elevatedSecondary : .clear))
        )
        .scaleEffect(isFocused ? 1.03 : 1)
        .animation(.easeOut(duration: 0.18), value: isFocused)
    }
}

/// The label draws the focus state; no system platter.
private struct SettingsRailButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label.opacity(configuration.isPressed ? 0.85 : 1)
    }
}
