import Foundation

@MainActor
final class LibraryStore: ObservableObject {
    @Published private(set) var items: [MetaSummary] = []

    private let defaults: UserDefaults
    private let deltaStore: SyncDeltaStateStore
    private static let storagePrefix = "nuvio.tv.library.v2."
    private static let legacyKey = "nuvio.tv.library.v1"
    private var profileID = 1
    private var accountContext: (auth: AuthStore, profileID: Int)?
    /// `type:id` keys toggled locally whose push has not succeeded yet.
    /// Remote delta events skip these so an unsent change is not undone.
    private var pendingKeys: Set<String> = []

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        self.deltaStore = SyncDeltaStateStore(defaults: defaults)
        migrateLegacyStorage()
        load()
    }

    func contains(_ id: String) -> Bool {
        items.contains { $0.id == id }
    }

    func toggle(_ item: MetaSummary) {
        let removed: Bool
        if let index = items.firstIndex(where: { $0.id == item.id && $0.type == item.type }) {
            items.remove(at: index)
            removed = true
        } else {
            items.insert(item, at: 0)
            removed = false
        }
        pendingKeys.insert(Self.key(item))
        save()
        Task { await pushMutation(item, removed: removed) }
    }

    func clearForLogout() {
        items = []
        accountContext = nil
        pendingKeys = []
        profileID = 1
        for key in defaults.dictionaryRepresentation().keys where key.hasPrefix(Self.storagePrefix) {
            defaults.removeObject(forKey: key)
        }
    }

    func selectProfile(_ profileID: Int) {
        guard self.profileID != profileID else { return }
        self.profileID = profileID
        load()
    }

    /// Pulls library changes through the `library` delta cursor, taking a
    /// fully paged snapshot the first time (the old single 500-row pull cut
    /// larger libraries short). Android `LibrarySyncService`.
    func syncFromAccount(auth: AuthStore, profileID: Int, service: NuvioAccountService = NuvioAccountService()) async {
        selectProfile(profileID)
        guard auth.session != nil else { return }
        accountContext = (auth, profileID)
        do {
            let token = try await auth.validAccessToken()
            await retryPendingMutations(service: service, token: token, profileID: profileID)
            _ = try await SyncDeltaRunner.run(
                surface: .library,
                profileID: profileID,
                stateStore: deltaStore,
                fetchCursor: { try await service.deltaCursor(.library, accessToken: token, profileID: profileID) },
                snapshot: { try await self.applySnapshot(service: service, token: token, profileID: profileID) },
                fetchPage: { since in
                    try await service.libraryDelta(
                        accessToken: token,
                        profileID: profileID,
                        since: since,
                        limit: SyncDeltaRunner.pageSize
                    )
                },
                eventID: \.eventID,
                apply: { events in self.applyDelta(events) }
            )
            guard self.profileID == profileID else { return }
            save()
        } catch is CancellationError {
            return
        } catch {
            AppLog.sync.error("Library sync failed profile=\(profileID) detail=\(AppLog.safeDescription(error), privacy: .public)")
        }
    }

    private func applySnapshot(service: NuvioAccountService, token: String, profileID: Int) async throws {
        let pageSize = 500
        var remote: [MetaSummary] = []
        var offset = 0
        while true {
            let page = try await service.libraryPage(accessToken: token, profileID: profileID, limit: pageSize, offset: offset)
            remote.append(contentsOf: page.map(\.summary))
            if page.count < pageSize { break }
            offset += pageSize
        }
        guard self.profileID == profileID else { throw CancellationError() }
        var next = remote.uniqued(by: Self.key)
        // Keep unsent local changes on top of the server snapshot.
        let pendingLocal = items.filter { pendingKeys.contains(Self.key($0)) }
        next.removeAll { pendingKeys.contains(Self.key($0)) }
        items = pendingLocal + next
    }

    private func applyDelta(_ events: [SyncLibraryEvent]) -> (upserts: Int, deletes: Int) {
        var upserts = 0
        var deletes = 0
        for event in events {
            let key = "\((event.contentType ?? "").lowercased()):\(event.contentID)"
            if pendingKeys.contains(key) { continue }
            if SyncDeltaOperation.isDelete(event.operation) {
                items.removeAll { $0.id == event.contentID && (event.contentType == nil || $0.type == event.contentType) }
                deletes += 1
            } else if SyncDeltaOperation.isUpsert(event.operation), let summary = event.summary {
                items.removeAll { Self.key($0) == Self.key(summary) }
                items.insert(summary, at: 0)
                upserts += 1
            }
        }
        return (upserts, deletes)
    }

    private func pushMutation(_ item: MetaSummary, removed: Bool) async {
        guard let context = accountContext, context.profileID == profileID else { return }
        do {
            let token = try await context.auth.validAccessToken()
            let service = NuvioAccountService()
            if removed {
                try await service.deleteLibraryItem(item, accessToken: token, profileID: context.profileID)
            } else {
                try await service.saveLibraryItem(item, accessToken: token, profileID: context.profileID)
            }
            guard profileID == context.profileID else { return }
            pendingKeys.remove(Self.key(item))
            save()
        } catch {
            AppLog.sync.error("Library mutation push failed profile=\(context.profileID) detail=\(AppLog.safeDescription(error), privacy: .public)")
        }
    }

    /// Re-sends toggles whose push failed earlier (offline, expired token).
    /// The current local state decides whether it is an add or a remove.
    private func retryPendingMutations(service: NuvioAccountService, token: String, profileID: Int) async {
        for key in pendingKeys {
            guard self.profileID == profileID,
                  let separator = key.firstIndex(of: ":") else { continue }
            let type = String(key[..<separator])
            let id = String(key[key.index(after: separator)...])
            do {
                if let item = items.first(where: { Self.key($0) == key }) {
                    try await service.saveLibraryItem(item, accessToken: token, profileID: profileID)
                } else {
                    let stub = MetaSummary(
                        id: id, type: type, name: "", poster: nil, background: nil,
                        description: nil, releaseInfo: nil, genres: []
                    )
                    try await service.deleteLibraryItem(stub, accessToken: token, profileID: profileID)
                }
                pendingKeys.remove(key)
            } catch {
                AppLog.sync.warning("Library retry failed profile=\(profileID) detail=\(AppLog.safeDescription(error), privacy: .public)")
            }
        }
        save()
    }

    private static func key(_ item: MetaSummary) -> String {
        "\(item.type.lowercased()):\(item.id)"
    }

    private struct Persisted: Codable {
        var items: [MetaSummary]
        var pendingKeys: Set<String>
    }

    private var storageKey: String { "\(Self.storagePrefix)\(profileID)" }

    /// v1 stored one library for every profile; seed the primary profile
    /// with it so offline use keeps working until the first sync.
    private func migrateLegacyStorage() {
        guard let data = defaults.data(forKey: Self.legacyKey) else { return }
        if defaults.data(forKey: "\(Self.storagePrefix)1") == nil,
           let legacy = try? JSONDecoder().decode([MetaSummary].self, from: data),
           let encoded = try? JSONEncoder().encode(Persisted(items: legacy, pendingKeys: [])) {
            defaults.set(encoded, forKey: "\(Self.storagePrefix)1")
        }
        defaults.removeObject(forKey: Self.legacyKey)
    }

    private func load() {
        guard let data = defaults.data(forKey: storageKey),
              let decoded = try? JSONDecoder().decode(Persisted.self, from: data) else {
            items = []
            pendingKeys = []
            return
        }
        items = decoded.items
        pendingKeys = decoded.pendingKeys
    }

    private func save() {
        guard let data = try? JSONEncoder().encode(Persisted(items: items, pendingKeys: pendingKeys)) else { return }
        defaults.set(data, forKey: storageKey)
    }
}

@MainActor
final class AddonStore: ObservableObject {
    @Published private(set) var addons: [AddonEndpoint] = []
    @Published private(set) var homeAddons: [HomeAddon] = []
    @Published private(set) var disabledBases: Set<String> = []
    @Published private(set) var isRefreshing = false
    @Published private(set) var syncMessage: String?

    private let defaults: UserDefaults
    private let service: StremioService
    private let accountService: NuvioAccountService
    private let key = "nuvio.tv.addonBases.v1"
    private let disabledKey = "nuvio.tv.addonDisabled.v2"
    private var storedBases: [String]
    private var accountContext: (auth: AuthStore, profileID: Int)?

    init(
        defaults: UserDefaults = .standard,
        service: StremioService = StremioService(),
        accountService: NuvioAccountService = NuvioAccountService()
    ) {
        self.defaults = defaults
        self.service = service
        self.accountService = accountService
        storedBases = (defaults.stringArray(forKey: key) ?? []).uniqued()
        disabledBases = Set(defaults.stringArray(forKey: disabledKey) ?? [])
        addons = Self.deduplicate(storedBases.map {
            AddonEndpoint(baseURL: $0, name: URL(string: $0)?.host ?? "Saved addon", detail: nil, providesStreams: true)
        })
        homeAddons = []
    }

    func syncFromAccount(auth: AuthStore, profileID: Int = 1) async {
        accountContext = (auth, profileID)
        syncMessage = "Syncing account addons..."
        do {
            let token = try await auth.validAccessToken()
            let owner = try await accountService.effectiveOwner(accessToken: token)
            let remote = try await accountService.addons(
                accessToken: token,
                ownerID: owner,
                profileID: profileID
            )
                .filter(\.enabled)
                .sorted { $0.sortOrder < $1.sortOrder }
            let remoteURLs = remote.map(\.url).uniqued()
            if remoteURLs.isEmpty, !storedBases.isEmpty {
                await pushToAccount()
            } else {
                storedBases = remoteURLs
                persist()
            }
            await refreshManifests()
            syncMessage = "Synced \(remoteURLs.count) account addon\(remoteURLs.count == 1 ? "" : "s")."
        } catch {
            let detail = AppLog.safeDescription(error)
            AppLog.sync.error("Addon sync failed profile=\(profileID) detail=\(detail, privacy: .public)")
            syncMessage = "Addon sync failed: \(detail)"
        }
    }

    func clearForLogout() {
        storedBases = []
        addons = []
        homeAddons = []
        syncMessage = nil
        accountContext = nil
        persist()
    }

    func add(manifestURL: String) async throws {
        let result = try await service.manifest(at: manifestURL)
        let base = result.base.absoluteString
        let endpoint = AddonEndpoint(
            baseURL: base,
            name: result.manifest.name,
            detail: result.manifest.description,
            providesStreams: result.manifest.providesStreams,
            manifest: result.manifest
        )
        let homeAddon = HomeAddon(baseURL: base, name: result.manifest.name, manifest: result.manifest)
        if let index = addons.firstIndex(where: { $0.baseURL == base }) {
            addons[index] = endpoint
            if let homeIndex = homeAddons.firstIndex(where: { $0.baseURL == base }) {
                homeAddons[homeIndex] = homeAddon
            } else {
                homeAddons.append(homeAddon)
            }
        } else {
            addons.append(endpoint)
            homeAddons.append(homeAddon)
        }
        storedBases = addons.map(\.baseURL)
        persist()
        await pushToAccount()
    }

    /// Addons the catalog, stream, and details pipelines query: installed
    /// addons minus locally disabled ones, in display order.
    var enabledAddons: [AddonEndpoint] {
        addons.filter { !disabledBases.contains($0.baseURL) }
    }

    func setEnabled(_ base: String, _ isEnabled: Bool) {
        if isEnabled {
            disabledBases.remove(base)
        } else {
            disabledBases.insert(base)
        }
        defaults.set(Array(disabledBases), forKey: disabledKey)
    }

    /// Reorders an addon by the given offset, matching the Android
    /// up/down list controls; order drives catalog query priority.
    func move(_ base: String, offset: Int) {
        guard let index = addons.firstIndex(where: { $0.baseURL == base }) else { return }
        let target = index + offset
        let clamped = min(max(target, 0), addons.count - 1)
        guard clamped != index else { return }
        let addon = addons.remove(at: index)
        addons.insert(addon, at: clamped)
        storedBases = addons.map(\.baseURL)
        persist()
    }

    func remove(_ addon: AddonEndpoint) async {
        addons.removeAll { $0.baseURL == addon.baseURL }
        homeAddons.removeAll { $0.baseURL == addon.baseURL }
        disabledBases.remove(addon.baseURL)
        defaults.set(Array(disabledBases), forKey: disabledKey)
        storedBases = addons.map(\.baseURL)
        persist()
        await pushToAccount()
    }

    func refreshManifests() async {
        guard !storedBases.isEmpty else { return }
        isRefreshing = true
        defer { isRefreshing = false }

        var refreshed: [AddonEndpoint] = []
        var refreshedHomeAddons: [HomeAddon] = []
        for base in storedBases {
            do {
                let result = try await service.manifest(at: base)
                refreshed.append(AddonEndpoint(
                    baseURL: result.base.absoluteString,
                    name: result.manifest.name,
                    detail: result.manifest.description,
                    providesStreams: result.manifest.providesStreams,
                    manifest: result.manifest
                ))
                refreshedHomeAddons.append(HomeAddon(
                    baseURL: result.base.absoluteString,
                    name: result.manifest.name,
                    manifest: result.manifest
                ))
            } catch {
                let detail = AppLog.safeDescription(error)
                AppLog.provider.error("Manifest refresh failed base=\(Self.safeEndpointLabel(base), privacy: .public) detail=\(detail, privacy: .public)")
                refreshed.append(AddonEndpoint(
                    baseURL: base,
                    name: URL(string: base)?.host ?? "Unavailable addon",
                    detail: "Could not refresh this manifest.",
                    providesStreams: true,
                    manifest: nil
                ))
            }
        }
        addons = Self.deduplicate(refreshed)
        homeAddons = refreshedHomeAddons.uniqued(by: \.baseURL)
    }

    private static func deduplicate(_ endpoints: [AddonEndpoint]) -> [AddonEndpoint] {
        var seenBases = Set<String>()
        var seenIDs = Set<String>()
        return endpoints.filter { endpoint in
            let normalized = endpoint.baseURL.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
            guard seenBases.insert(normalized).inserted else { return false }
            if let manifestID = endpoint.manifest?.id, !manifestID.isEmpty {
                guard seenIDs.insert(manifestID).inserted else { return false }
            }
            return true
        }
    }

    private func pushToAccount() async {
        guard let context = accountContext else { return }
        do {
            let token = try await context.auth.validAccessToken()
            try await accountService.saveAddons(addons, accessToken: token, profileID: context.profileID)
        } catch {
            AppLog.sync.error("Addon push failed profile=\(context.profileID) detail=\(AppLog.safeDescription(error), privacy: .public)")
        }
    }

    private static func safeEndpointLabel(_ value: String) -> String {
        URL(string: value)?.host ?? "invalid-host"
    }

    private func persist() {
        defaults.set(storedBases, forKey: key)
    }
}
