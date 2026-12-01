import Foundation

@MainActor
final class WatchProgressStore: ObservableObject {
    @Published private(set) var records: [WatchProgressRecord] = []

    private let defaults: UserDefaults
    private let accountService: NuvioAccountService
    private let deltaStore: SyncDeltaStateStore
    private var profileID = 1
    /// Progress keys changed locally and not yet pushed. Only these are sent
    /// on sync, and remote delta events never overwrite them.
    private var pendingPushKeys: Set<String> = []
    private var pendingDeleteKeys: Set<String> = []
    private var accountContext: AuthStore?
    private var pushTask: Task<Void, Never>?

    init(
        defaults: UserDefaults = .standard,
        accountService: NuvioAccountService = NuvioAccountService()
    ) {
        self.defaults = defaults
        self.accountService = accountService
        self.deltaStore = SyncDeltaStateStore(defaults: defaults)
        load()
    }

    func selectProfile(_ profileID: Int) {
        guard self.profileID != profileID else { return }
        pushTask?.cancel()
        self.profileID = profileID
        load()
    }

    func record(
        summary: MetaSummary,
        videoID: String,
        season: Int?,
        episode: Int?,
        episodeTitle: String?,
        episodeThumbnail: String?,
        positionSeconds: Double,
        durationSeconds: Double
    ) {
        guard durationSeconds > 0 else { return }
        let position = Int64(max(positionSeconds, 0) * 1_000)
        let duration = Int64(durationSeconds * 1_000)
        let key = WatchProgressRecord.key(
            contentID: summary.id,
            videoID: videoID,
            season: season,
            episode: episode
        )
        let record = WatchProgressRecord(
            contentID: summary.id,
            contentType: summary.type,
            videoID: videoID,
            season: season,
            episode: episode,
            position: position,
            duration: duration,
            lastWatched: Int64(Date().timeIntervalSince1970 * 1_000),
            progressKey: key,
            summary: summary,
            episodeTitle: episodeTitle,
            episodeThumbnail: episodeThumbnail
        )
        upsert(record)
        pendingPushKeys.insert(key)
        pendingDeleteKeys.remove(key)
        save()
        schedulePush()
    }

    /// Removes progress rows (for example when an item is marked unwatched)
    /// locally and, on the next push, remotely.
    func remove(progressKeys: [String]) {
        guard !progressKeys.isEmpty else { return }
        let keys = Set(progressKeys)
        records.removeAll { keys.contains($0.progressKey) }
        pendingPushKeys.subtract(keys)
        pendingDeleteKeys.formUnion(keys)
        save()
        schedulePush()
    }

    func resumablePosition(videoID: String, contentID: String) -> Double? {
        resumableRecord(videoID: videoID, contentID: contentID).map {
            Double($0.position) / 1_000
        }
    }

    func latestResumableRecord(contentID: String) -> WatchProgressRecord? {
        records
            .filter { $0.contentID == contentID && !$0.isCompleted && $0.position >= 15_000 }
            .max(by: WatchProgressRecord.isOlder)
    }

    func records(contentID: String) -> [WatchProgressRecord] {
        records.filter { $0.contentID == contentID }
    }

    private func resumableRecord(videoID: String, contentID: String) -> WatchProgressRecord? {
        let record = records
            .filter { $0.videoID == videoID && $0.contentID == contentID }
            .max(by: WatchProgressRecord.isOlder)
        guard let record, !record.isCompleted, record.position >= 15_000 else { return nil }
        return record
    }

    func clearForLogout() {
        pushTask?.cancel()
        records = []
        profileID = 1
        pendingPushKeys = []
        pendingDeleteKeys = []
        accountContext = nil
        for key in defaults.dictionaryRepresentation().keys
        where key.hasPrefix(Self.storagePrefix) || key.hasPrefix(Self.pendingPrefix) {
            defaults.removeObject(forKey: key)
        }
    }

    /// Pushes local changes, then pulls remote changes through the
    /// `watch_progress` delta cursor (a full snapshot the first time or when
    /// the delta endpoint fails). Android `WatchProgressSyncService`.
    func sync(auth: AuthStore, profileID: Int, service: StremioService = StremioService()) async {
        selectProfile(profileID)
        guard auth.session != nil else { return }
        accountContext = auth
        do {
            let token = try await auth.validAccessToken()
            try await pushPending(token: token, profileID: profileID)
            let outcome = try await SyncDeltaRunner.run(
                surface: .watchProgress,
                profileID: profileID,
                stateStore: deltaStore,
                fetchCursor: { try await self.accountService.deltaCursor(.watchProgress, accessToken: token, profileID: profileID) },
                snapshot: { try await self.applySnapshot(token: token, profileID: profileID) },
                fetchPage: { since in
                    try await self.accountService.watchProgressDelta(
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
            await fillMissingSummaries(service: service, profileID: profileID)
            AppLog.sync.debug("Watch progress synced profile=\(profileID) snapshot=\(outcome.usedSnapshot) upserts=\(outcome.upserts) deletes=\(outcome.deletes)")
        } catch is CancellationError {
            return
        } catch {
            let detail = AppLog.safeDescription(error)
            AppLog.sync.error("Watch progress sync failed profile=\(profileID) detail=\(detail, privacy: .public)")
        }
    }

    private func schedulePush() {
        guard let auth = accountContext, auth.session != nil else { return }
        let profileID = profileID
        pushTask?.cancel()
        pushTask = Task { [weak self] in
            // The player saves often; push at most every few seconds.
            try? await Task.sleep(for: .seconds(4))
            guard let self, !Task.isCancelled else { return }
            do {
                let token = try await auth.validAccessToken()
                try await self.pushPending(token: token, profileID: profileID)
            } catch {
                AppLog.sync.error("Watch progress push failed profile=\(profileID) detail=\(AppLog.safeDescription(error), privacy: .public)")
            }
        }
    }

    private func pushPending(token: String, profileID: Int) async throws {
        let deletes = Array(pendingDeleteKeys)
        if !deletes.isEmpty {
            try await accountService.deleteWatchProgress(keys: deletes, accessToken: token, profileID: profileID)
            guard self.profileID == profileID else { return }
            pendingDeleteKeys.subtract(deletes)
            save()
        }
        let dirty = records.filter { pendingPushKeys.contains($0.progressKey) }
        if !dirty.isEmpty {
            let sent = Dictionary(dirty.map { ($0.progressKey, $0.lastWatched) }, uniquingKeysWith: { Swift.max($0, $1) })
            try await accountService.save(dirty, accessToken: token, profileID: profileID)
            guard self.profileID == profileID else { return }
            // Keep keys that changed again while the request was in flight.
            for record in records where sent[record.progressKey] == record.lastWatched {
                pendingPushKeys.remove(record.progressKey)
            }
            save()
        }
    }

    private func applySnapshot(token: String, profileID: Int) async throws {
        let remote = try await accountService.watchProgress(accessToken: token, profileID: profileID)
        guard self.profileID == profileID else { throw CancellationError() }
        let remoteKeys = Set(remote.map(\.progressKey))
        // Drop local rows the server no longer has, unless they are unpushed.
        records.removeAll { !remoteKeys.contains($0.progressKey) && !pendingPushKeys.contains($0.progressKey) }
        for item in remote where !pendingPushKeys.contains(item.progressKey) && !pendingDeleteKeys.contains(item.progressKey) {
            applyRemote(item)
        }
    }

    private func applyDelta(_ events: [SyncWatchProgressEvent]) -> (upserts: Int, deletes: Int) {
        var upserts = 0
        var deletes = 0
        for event in events {
            let key = event.progressKey
            if pendingPushKeys.contains(key) || pendingDeleteKeys.contains(key) { continue }
            if SyncDeltaOperation.isDelete(event.operation) {
                records.removeAll { $0.progressKey == key }
                deletes += 1
            } else if SyncDeltaOperation.isUpsert(event.operation), let item = event.record {
                applyRemote(item)
                upserts += 1
            }
        }
        return (upserts, deletes)
    }

    private func applyRemote(_ item: SyncWatchProgressRecord) {
        let existing = records.first { $0.progressKey == item.progressKey }
        upsert(WatchProgressRecord(
            contentID: item.contentID,
            contentType: item.contentType,
            videoID: item.videoID,
            season: item.season,
            episode: item.episode,
            position: item.position,
            duration: item.duration,
            lastWatched: item.lastWatched,
            progressKey: item.progressKey,
            summary: existing?.summary,
            episodeTitle: existing?.episodeTitle,
            episodeThumbnail: existing?.episodeThumbnail
        ))
    }

    /// Continue Watching needs artwork. Fetch metadata for the most recent
    /// unfinished titles that arrived from another device without it.
    private func fillMissingSummaries(service: StremioService, profileID: Int) async {
        let missing = records
            .latestRecordPerContent()
            .filter { $0.summary == nil && !$0.isCompleted }
            .sorted { $0.lastWatched > $1.lastWatched }
            .prefix(40)
        guard !missing.isEmpty else { return }
        for record in missing {
            guard !Task.isCancelled, self.profileID == profileID else { return }
            let item = SyncWatchProgressRecord(
                contentID: record.contentID,
                contentType: record.contentType,
                videoID: record.videoID,
                season: record.season,
                episode: record.episode,
                position: record.position,
                duration: record.duration,
                lastWatched: record.lastWatched,
                progressKey: record.progressKey
            )
            guard let summary = await metadataSummary(for: item, service: service) else { continue }
            for index in records.indices where records[index].contentID == record.contentID && records[index].summary == nil {
                records[index].summary = summary
            }
        }
        save()
    }

    var continueWatching: [ContinueWatchingCard] {
        records
            .latestRecordPerContent()
            .filter { !$0.isCompleted && $0.position >= 5_000 && $0.summary != nil }
            .sorted { $0.lastWatched > $1.lastWatched }
            .prefix(30)
            .compactMap { record in
                guard let summary = record.summary else { return nil }
                return ContinueWatchingCard(
                    id: record.progressKey,
                    summary: summary,
                    videoID: record.videoID,
                    season: record.season,
                    episode: record.episode,
                    episodeTitle: record.episodeTitle,
                    episodeThumbnail: record.episodeThumbnail,
                    released: nil,
                    positionMilliseconds: record.position,
                    durationMilliseconds: record.duration,
                    lastWatchedMilliseconds: record.lastWatched,
                    isUpcoming: false
                )
            }
    }

    private func metadataSummary(for item: SyncWatchProgressRecord, service: StremioService) async -> MetaSummary? {
        do {
            return try await service.details(type: item.contentType, id: item.contentID).summary
        } catch {
            let detail = AppLog.safeDescription(error)
            AppLog.sync.warning("Progress metadata unavailable content=\(item.contentID, privacy: .private(mask: .hash)) detail=\(detail, privacy: .public)")
            return nil
        }
    }

    private func upsert(_ record: WatchProgressRecord) {
        if let index = records.firstIndex(where: { $0.progressKey == record.progressKey }) {
            if record.lastWatched >= records[index].lastWatched { records[index] = record }
        } else {
            records.append(record)
        }
    }

    private static let storagePrefix = "nuvio.tv.watchProgress.v2."
    private static let pendingPrefix = "nuvio.tv.watchProgressPending.v1."
    private var storageKey: String { "\(Self.storagePrefix)\(profileID)" }
    private var pendingKey: String { "\(Self.pendingPrefix)\(profileID)" }

    private struct PendingKeys: Codable {
        var push: Set<String>
        var delete: Set<String>
    }

    private func load() {
        if let data = defaults.data(forKey: pendingKey),
           let pending = try? JSONDecoder().decode(PendingKeys.self, from: data) {
            pendingPushKeys = pending.push
            pendingDeleteKeys = pending.delete
        } else {
            pendingPushKeys = []
            pendingDeleteKeys = []
        }
        guard let data = defaults.data(forKey: storageKey) else {
            records = []
            return
        }
        do {
            records = try JSONDecoder().decode([WatchProgressRecord].self, from: data)
        } catch {
            AppLog.sync.error("Local progress decode failed profile=\(self.profileID) detail=\(AppLog.safeDescription(error), privacy: .public)")
            records = []
        }
    }

    private func save() {
        let newest = records.sorted { $0.lastWatched > $1.lastWatched }.prefix(1_000)
        do {
            defaults.set(try JSONEncoder().encode(PendingKeys(push: pendingPushKeys, delete: pendingDeleteKeys)), forKey: pendingKey)
            defaults.set(try JSONEncoder().encode(Array(newest)), forKey: storageKey)
        } catch {
            AppLog.sync.error("Local progress encode failed profile=\(self.profileID) detail=\(AppLog.safeDescription(error), privacy: .public)")
        }
    }
}

private extension Array where Element == WatchProgressRecord {
    func latestRecordPerContent() -> [WatchProgressRecord] {
        var latest: [String: WatchProgressRecord] = [:]
        for record in self {
            let key = "\(record.contentType.lowercased()):\(record.contentID)"
            if let current = latest[key], !WatchProgressRecord.isOlder(current, record) { continue }
            latest[key] = record
        }
        return Array(latest.values)
    }
}

private extension WatchProgressRecord {
    static func isOlder(_ left: WatchProgressRecord, _ right: WatchProgressRecord) -> Bool {
        if left.lastWatched != right.lastWatched { return left.lastWatched < right.lastWatched }
        if left.season != right.season { return (left.season ?? 0) < (right.season ?? 0) }
        if left.episode != right.episode { return (left.episode ?? 0) < (right.episode ?? 0) }
        return left.position < right.position
    }
}
