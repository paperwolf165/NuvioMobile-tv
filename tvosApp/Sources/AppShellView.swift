import SwiftUI

struct AppShellView: View {
    @EnvironmentObject private var authStore: AuthStore
    @EnvironmentObject private var addonStore: AddonStore
    @EnvironmentObject private var integrationStore: IntegrationStore
    @EnvironmentObject private var libraryStore: LibraryStore
    @EnvironmentObject private var profileStore: TVProfileStore
    @EnvironmentObject private var deepLinkStore: NuvioDeepLinkStore
    @EnvironmentObject private var trackerStore: TrackerStore
    @EnvironmentObject private var deviceSessions: DeviceSessionStore
    @EnvironmentObject private var settingsSync: ProfileSettingsSync
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.nuvioTheme) private var theme
    @State private var selection: AppSection
    @State private var path: [AppRoute] = []
    @State private var showProfileGateway = false
    @State private var shellEpoch = 0

    init() {
        var initial: AppSection = .home
        var initialPath: [AppRoute] = []
#if DEBUG
        let arguments = ProcessInfo.processInfo.arguments
        if let marker = arguments.firstIndex(of: "-selected-tab"),
           arguments.indices.contains(marker + 1),
           let requested = AppSection(rawValue: arguments[marker + 1]) {
            initial = requested
        }
        if arguments.contains("-audit-route-movie") {
            initialPath = [.details(MetaSummary(
                id: "tt1160419",
                type: "movie",
                name: "Dune",
                poster: "https://images.metahub.space/poster/medium/tt1160419/img.jpg",
                background: "https://images.metahub.space/background/medium/tt1160419/img.jpg",
                description: "Paul Atreides, a brilliant and gifted young man born into a great destiny beyond his understanding, must travel to the most dangerous planet in the universe to ensure the future of his family and his people.",
                releaseInfo: "2021",
                genres: ["Action", "Adventure", "Sci-Fi"]
            ))]
        } else if arguments.contains("-audit-route-series") {
            initialPath = [.details(MetaSummary(
                id: "tt0903747",
                type: "series",
                name: "Breaking Bad",
                poster: "https://images.metahub.space/poster/medium/tt0903747/img.jpg",
                background: "https://images.metahub.space/background/medium/tt0903747/img.jpg",
                description: "A high school chemistry teacher diagnosed with inoperable lung cancer turns to manufacturing and selling methamphetamine in order to secure his family's future.",
                releaseInfo: "2008-2013",
                genres: ["Crime", "Drama", "Thriller"]
            ))]
        } else if arguments.contains("-audit-route-player") {
            initialPath = [.player(PlayerRoute.sampleAuditRoute)]
        }
#endif
        _selection = State(initialValue: initial)
        _path = State(initialValue: initialPath)
#if DEBUG
        _showProfileGateway = State(initialValue: ProcessInfo.processInfo.arguments.contains("-audit-gateway"))
#endif
    }

    var body: some View {
        NavigationStack(path: $path) {
            TabView(selection: $selection) {
                Tab("Home", systemImage: "house", value: .home) {
                    CatalogView(
                        onSelect: showDetails,
                        onOpenCatalog: showCatalog,
                        onOpenCollection: showCollection
                    )
                }
                Tab("Discover", systemImage: "safari", value: .discover) {
                    DiscoverView(onSelect: showDetails).nuvioScreenEdges()
                }
                Tab("Search", systemImage: "magnifyingglass", value: .search, role: .search) {
                    SearchView(onSelect: showDetails)
                }
                Tab("Library", systemImage: "rectangle.stack", value: .library) {
                    LibraryView(onSelect: showDetails).nuvioScreenEdges()
                }
                Tab("Addons", systemImage: "puzzlepiece.extension", value: .addons) {
                    AddonsView().nuvioScreenEdges()
                }
                Tab("Settings", systemImage: "gearshape", value: .settings) {
                    SettingsView().nuvioScreenEdges()
                }
            }
            .tabViewStyle(.sidebarAdaptable)
            // Rebuilt after the profile gateway closes so tvOS evaluates
            // default focus afresh (content, like Android) instead of
            // restoring it to the tab sidebar.
            .id(shellEpoch)
            .background(theme.background.ignoresSafeArea())
            .navigationDestination(for: AppRoute.self) { route in
                switch route {
                case .details(let summary):
                    DetailsView(summary: summary).nuvioScreenEdges()
                case .catalog(let listing):
                    CatalogGridScreen(listing: listing, onSelect: showDetails).nuvioScreenEdges()
                case .folder(let collection, let folderID):
                    if let folder = collection.folders.first(where: { $0.id == folderID }) {
                        FolderDetailView(collection: collection, folder: folder, onSelect: showDetails)
                    }
                case .collection(let collection):
                    CollectionDetailView(collection: collection, onSelect: showDetails).nuvioScreenEdges()
                case .player(let route):
                    PlayerView(route: route)
                }
            }
        }
        .fullScreenCover(isPresented: $showProfileGateway) {
            profileGatewayCover
        }
        .task(id: authStore.signedInEmail) { await synchronizeAccount() }
        .onChange(of: scenePhase) { _, phase in
            guard phase == .active else { return }
            Task {
                await deviceSessions.register(auth: authStore)
                await syncSettings(profileID: profileStore.activeProfileID)
            }
        }
        .onChange(of: profileStore.activeProfileID) { _, profileID in
            trackerStore.selectProfile(profileID)
            Task {
                await syncAddons(profileID: profileID)
                await syncSettings(profileID: profileID)
            }
            // Library is stored per profile; Home's prelude covers progress
            // and watched items for the newly selected profile.
            guard authStore.session != nil else { return }
            Task { await libraryStore.syncFromAccount(auth: authStore, profileID: profileID) }
        }
        .onReceive(NotificationCenter.default.publisher(for: .nuvioShowProfileGateway)) { _ in
            showProfileGateway = true
        }
        .task(id: deepLinkStore.pending) {
            guard let deepLink = deepLinkStore.pending else { return }
            await route(deepLink)
        }
    }

    @MainActor
    private func route(_ deepLink: NuvioDeepLink) async {
        defer { deepLinkStore.consume(deepLink) }
        switch deepLink.destination {
        case let .details(type, id):
            do {
                let detail = try await StremioService().details(type: type, id: id)
                selection = .home
                path = [.details(detail.summary)]
            } catch {
                AppLog.provider.error(
                    "Deep link metadata failed type=\(type, privacy: .public) id=\(id, privacy: .public) detail=\(AppLog.safeDescription(error), privacy: .public)"
                )
            }
        }
    }

    private func showDetails(_ summary: MetaSummary) {
        path.append(.details(summary))
    }

    private func showCatalog(_ listing: CatalogListing) {
        path.append(.catalog(listing))
    }

    private func showCollection(_ collection: TVCollection) {
        if let folderID = collection.openFolderID {
            var base = collection
            base.openFolderID = nil
            path.append(.folder(base, folderID))
        } else {
            path.append(.collection(collection))
        }
    }

    private func synchronizeAccount() async {
        guard authStore.session != nil else {
            await addonStore.refreshManifests()
            return
        }
        await deviceSessions.register(auth: authStore, force: true)
        await profileStore.sync(auth: authStore)
        // Android shows profile selection before Home, so present it as soon
        // as the profile list is known instead of after the account syncs.
        if !ProcessInfo.processInfo.arguments.contains(where: { $0.hasPrefix("-audit-route-") }),
           profileStore.profiles.count > 1 {
            showProfileGateway = true
        }
        let profileID = profileStore.activeProfileID
        trackerStore.selectProfile(profileID)
        async let addons: Void = syncAddons(profileID: profileID)
        async let integrations: Void = integrationStore.syncFromAccount(auth: authStore)
        async let library: Void = libraryStore.syncFromAccount(auth: authStore, profileID: profileID)
        _ = await (addons, integrations, library)
        await syncSettings(profileID: profileID)
    }

    /// Profiles can share the primary profile's addons.
    private func syncAddons(profileID: Int) async {
        let profile = profileStore.profiles.first { $0.profileIndex == profileID }
        let addonProfileID = profile?.usesPrimaryAddons == true ? 1 : profileID
        await addonStore.syncFromAccount(auth: authStore, profileID: addonProfileID)
    }

    /// Pulls/pushes the Android TV-shared settings. Skip intro also drives
    /// the IntegrationStore the player reads, so mirror it there.
    private func syncSettings(profileID: Int) async {
        let changed = await settingsSync.sync(auth: authStore, profileID: profileID)
        if changed.contains("playback.skipIntroButton") {
            let enabled = UserDefaults.standard.string(forKey: "nuvio.tv.settings.v2.playback.skipIntroButton") == "t:1"
            integrationStore.setSkipIntroEnabled(enabled)
        }
    }

    /// The parity profile gateway (Android `ProfileSelectionScreen.kt`),
    /// shown over the shell until a profile is confirmed. PIN verification
    /// hits the server `verify_profile_pin` RPC, honoring its lockout
    /// window on failure.
    /// DEBUG `-audit-gateway`: sample profiles so the gateway layout can be
    /// checked without an account.
    private static var auditGatewayProfiles: [GatewayProfile]? {
#if DEBUG
        guard ProcessInfo.processInfo.arguments.contains("-audit-gateway") else { return nil }
        return [
            GatewayProfile(id: 1, name: "Pat", avatarColorHex: "#E91E63"),
            GatewayProfile(id: 2, name: "Aaaaaaa", avatarColorHex: "#FF7A1A", lock: .pinLocked),
            GatewayProfile(id: 3, name: "bbbb", avatarColorHex: "#1E88E5"),
        ]
#else
        return nil
#endif
    }

    private var profileGatewayCover: some View {
        ProfileGatewayView(
            profiles: Self.auditGatewayProfiles ?? profileStore.profiles.map { profile in
                var gateway = GatewayProfile(tvProfile: profile, lock: gatewayLock(for: profile))
                // Resolve the catalog avatar image like the Android card.
                if let resolved = ProfileAvatarCatalog.shared.displayURL(
                    avatarID: gateway.avatarID,
                    customURL: gateway.avatarURL
                ) {
                    gateway.avatarURL = resolved.absoluteString
                }
                return gateway
            },
            activeProfileID: profileStore.activeProfileID,
            verifyPIN: { profile, pin, completion in
                Task { @MainActor in
                    let result = await profileStore.verifyPin(profile.id, pin: pin, auth: authStore)
                    if result.unlocked {
                        completion(.success)
                    } else {
                        completion(.failure(retryAfterSeconds: result.retryAfterSeconds))
                    }
                }
            },
            onSelection: { outcome in
                profileStore.select(outcome.profile.id)
                showProfileGateway = false
                selection = .home
                shellEpoch += 1
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.8) {
                    NotificationCenter.default.post(name: .nuvioFocusHomeContent, object: nil)
                }
            }
        )
    }

    private func gatewayLock(for profile: TVProfile) -> ProfileLockState {
        profileStore.isPinEnabled(profile.profileIndex) ? .pinLocked : .unlocked
    }
}

enum AppRoute: Hashable {
    case details(MetaSummary)
    case catalog(CatalogListing)
    case collection(TVCollection)
    case folder(TVCollection, String)
    case player(PlayerRoute)
}

enum AppSection: String, Hashable {
    case home, discover, search, library, addons, settings
}

extension View {
    /// Android lays screens out 52dp from the edge of the display. tvOS adds
    /// its own 80pt safe-area margin on top of each screen's padding, which
    /// left content ~160pt in; drop the horizontal safe area so the shared
    /// screen padding (104pt = 52dp) is measured from the screen edge.
    func nuvioScreenEdges() -> some View {
        ignoresSafeArea(.container, edges: .horizontal)
    }
}
