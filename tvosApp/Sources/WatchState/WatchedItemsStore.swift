import Foundation

/// Explicit watched state (`watched_items`), separate from playback progress.
/// Port of Android TV `WatchedItemsSyncService` + `WatchedItemsPreferences` +
/// `WatchStateMutationStore`:
/// - local marks are applied immediately and queued as pending upserts or
///   deletes, so a remote pull never undoes a change that has not been
///   pushed yet;
/// - sync pushes pending deletes, then pending upserts, then pulls via the
///   delta cursor (or a snapshot the first time).
@MainActor
final class WatchedItemsStore: ObservableObject {
    @Published private(set) var items: [WatchedItemKey: SyncWatchedItem] = [:]

    private let defaults: UserDefaults
    private let accountService: NuvioAccountService
    private let deltaStore: SyncDeltaStateStore
    private var profileID = 1
    private var pending = PendingMutations()
    private var accountContext: AuthStore?
    private var syncTask: Task<Void, Never>?

    private struct PendingMutations: Codable {
        var upserts: [WatchedItemKey: SyncWatchedItem] = [:]
        var deletes: Set<WatchedItemKey> = []
    }

    private struct Persisted: Codable {
        var items: [SyncWatchedItem]
        var pending: PendingMutations
    }

    init(
        defaults: UserDefaults = .standard,
        accountService: NuvioAccountService = NuvioAccountService()
    ) {
        self.defaults = defaults
        self.accountService = accountService
        self.deltaStore = SyncDeltaStateStore(defaults: defaults)
        load()
    }

    // MARK: Queries

    /// `type:id` keys of movies and series marked watched as a whole.
    var watchedContentKeys: Set<String> {
        Set(items.values
            .filter { $0.season == nil && $0.episode == nil }
            .map { "\($0.contentType.lowercased()):\($0.contentID)" })
    }

    func isWatched(contentID: String) -> Bool {
        items[WatchedItemKey(contentID: contentID, season: nil, episode: nil)] != nil
    }

    func isWatched(contentID: String, season: Int, episode: Int) -> Bool {
        items[WatchedItemKey(contentID: contentID, season: season, episode: episode)] != nil
    }

    func watchedEpisodes(contentID: String) -> Set<WatchedItemKey> {
        Set(items.keys.filter { $0.contentID == contentID && $0.season != nil && $0.episode != nil })
    }

    // MARK: Mutations

    func markWatched(contentID: String, contentType: String, title: String, season: Int? = nil, episode: Int? = nil) {
        markWatched([SyncWatchedItem(
            contentID: contentID,
            contentType: contentType,
            title: title,
            season: season,
            episode: episode,
            watchedAt: Self.nowMilliseconds()
        )])
    }

    func markWatched(_ newItems: [SyncWatchedItem]) {
        guard !newItems.isEmpty else { return }
        for item in newItems {
            items[item.key] = item
            pending.deletes.remove(item.key)
            pending.upserts[item.key] = item
        }
        save()
        schedulePush()
    }

    func unmarkWatched(contentID: String, season: Int? = nil, episode: Int? = nil) {
        unmarkWatched([WatchedItemKey(contentID: contentID, season: season, episode: episode)])
    }

    func unmarkWatched(_ keys: [WatchedItemKey]) {
        guard !keys.isEmpty else { return }
        for key in keys {
            items[key] = nil
            pending.upserts[key] = nil
            pending.deletes.insert(key)
        }
        save()
        schedulePush()
    }

    // MARK: Sync

    func selectProfile(_ profileID: Int) {
        guard self.profileID != profileID else { return }
        syncTask?.cancel()
        self.profileID = profileID
        load()
    }

    func sync(auth: AuthStore, profileID: Int) async {
        selectProfile(profileID)
        guard auth.session != nil else { return }
        accountContext = auth
        do {
            let token = try await auth.validAccessToken()
            try await pushPending(token: token, profileID: profileID)
            let outcome = try await SyncDeltaRunner.run(
                surface: .watchedItems,
                profileID: profileID,
                stateStore: deltaStore,
                fetchCursor: { try await self.accountService.deltaCursor(.watchedItems, accessToken: token, profileID: profileID) },
                snapshot: { try await self.applySnapshot(token: token, profileID: profileID) },
                fetchPage: { since in
                    try await self.accountService.watchedItemsDelta(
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
            AppLog.sync.debug("Watched items synced profile=\(profileID) snapshot=\(outcome.usedSnapshot) upserts=\(outcome.upserts) deletes=\(outcome.deletes)")
        } catch is CancellationError {
            return
        } catch {
            AppLog.sync.error("Watched items sync failed profile=\(profileID) detail=\(AppLog.safeDescription(error), privacy: .public)")
        }
    }

    func clearForLogout() {
        syncTask?.cancel()
        items = [:]
        pending = PendingMutations()
        profileID = 1
        accountContext = nil
        for key in defaults.dictionaryRepresentation().keys where key.hasPrefix(Self.storagePrefix) {
            defaults.removeObject(forKey: key)
        }
        deltaStore.clearAll()
    }

    // MARK: Private

    private func schedulePush() {
        guard let auth = accountContext, auth.session != nil else { return }
        let profileID = profileID
        syncTask?.cancel()
        syncTask = Task { [weak self] in
            // Coalesce bursts such as marking a whole season.
            try? await Task.sleep(for: .milliseconds(600))
            guard let self, !Task.isCancelled else { return }
            do {
                let token = try await auth.validAccessToken()
                try await self.pushPending(token: token, profileID: profileID)
            } catch {
                AppLog.sync.error("Watched items push failed profile=\(profileID) detail=\(AppLog.safeDescription(error), privacy: .public)")
            }
        }
    }

    private func pushPending(token: String, profileID: Int) async throws {
        let deletes = Array(pending.deletes)
        if !deletes.isEmpty {
            try await accountService.deleteWatchedItems(deletes, accessToken: token, profileID: profileID)
            guard self.profileID == profileID else { return }
            pending.deletes.subtract(deletes)
            save()
        }
        let upserts = Array(pending.upserts.values)
        if !upserts.isEmpty {
            try await accountService.pushWatchedItems(upserts, accessToken: token, profileID: profileID)
            guard self.profileID == profileID else { return }
            for item in upserts where pending.upserts[item.key] == item {
                pending.upserts[item.key] = nil
            }
            save()
        }
    }

    private func applySnapshot(token: String, profileID: Int) async throws {
        var remote: [SyncWatchedItem] = []
        var page = 1
        while true {
            let batch = try await accountService.watchedItems(
                accessToken: token,
                profileID: profileID,
                page: page,
                pageSize: SyncDeltaRunner.pageSize
            )
            remote.append(contentsOf: batch)
            if batch.count < SyncDeltaRunner.pageSize { break }
            page += 1
        }
        guard self.profileID == profileID else { throw CancellationError() }
        var next = Dictionary(remote.map { ($0.key, $0) }, uniquingKeysWith: { lhs, rhs in
            lhs.watchedAt >= rhs.watchedAt ? lhs : rhs
        })
        for (key, item) in pending.upserts { next[key] = item }
        for key in pending.deletes { next[key] = nil }
        items = next
    }

    private func applyDelta(_ events: [SyncWatchedItemEvent]) -> (upserts: Int, deletes: Int) {
        var upserts = 0
        var deletes = 0
        for event in events {
            let key = event.key
            // A local change that has not been pushed wins over the server.
            if pending.upserts[key] != nil || pending.deletes.contains(key) { continue }
            if SyncDeltaOperation.isDelete(event.operation) {
                items[key] = nil
                deletes += 1
            } else if SyncDeltaOperation.isUpsert(event.operation), let item = event.item {
                items[key] = item
                upserts += 1
            }
        }
        return (upserts, deletes)
    }

    private static let storagePrefix = "nuvio.tv.watchedItems.v1."
    private var storageKey: String { "\(Self.storagePrefix)\(profileID)" }

    private func load() {
        guard let data = defaults.data(forKey: storageKey),
              let persisted = try? JSONDecoder().decode(Persisted.self, from: data) else {
            items = [:]
            pending = PendingMutations()
            return
        }
        items = Dictionary(persisted.items.map { ($0.key, $0) }, uniquingKeysWith: { lhs, _ in lhs })
        pending = persisted.pending
    }

    private func save() {
        let persisted = Persisted(items: Array(items.values), pending: pending)
        do {
            defaults.set(try JSONEncoder().encode(persisted), forKey: storageKey)
        } catch {
            AppLog.sync.error("Watched items encode failed detail=\(AppLog.safeDescription(error), privacy: .public)")
        }
    }

    private static func nowMilliseconds() -> Int64 {
        Int64(Date().timeIntervalSince1970 * 1_000)
    }
}
