import Foundation

/// Watched items, delta cursors and delta pulls. Mirrors the Android TV
/// `WatchedItemsSyncService`, `WatchProgressSyncService` and
/// `LibrarySyncService` RPC usage against the same Supabase functions.
extension NuvioAccountService {
    // MARK: Watched items

    func watchedItems(accessToken: String, profileID: Int, page: Int, pageSize: Int) async throws -> [SyncWatchedItem] {
        try await request(
            url: endpointURL(path: "/rest/v1/rpc/sync_pull_watched_items"),
            body: WatchedItemsPagePayload(profileID: profileID, page: page, pageSize: pageSize),
            accessToken: accessToken
        )
    }

    func pushWatchedItems(_ items: [SyncWatchedItem], accessToken: String, profileID: Int) async throws {
        guard !items.isEmpty else { return }
        try await requestVoid(
            path: "/rest/v1/rpc/sync_push_watched_items",
            jsonBody: [
                "p_profile_id": profileID,
                "p_items": items.map(\.pushJSONObject),
                "p_origin_client_id": TVSyncClientIdentity.current(),
            ],
            accessToken: accessToken
        )
    }

    func deleteWatchedItems(_ keys: [WatchedItemKey], accessToken: String, profileID: Int) async throws {
        guard !keys.isEmpty else { return }
        try await requestVoid(
            path: "/rest/v1/rpc/sync_delete_watched_items",
            jsonBody: [
                "p_profile_id": profileID,
                "p_keys": keys.map(\.deleteJSONObject),
                "p_origin_client_id": TVSyncClientIdentity.current(),
            ],
            accessToken: accessToken
        )
    }

    func watchedItemsDelta(accessToken: String, profileID: Int, since: Int64, limit: Int) async throws -> [SyncWatchedItemEvent] {
        try await request(
            url: endpointURL(path: "/rest/v1/rpc/sync_pull_watched_items_delta"),
            body: DeltaPagePayload(profileID: profileID, since: since, limit: limit),
            accessToken: accessToken
        )
    }

    // MARK: Watch progress delta

    func watchProgressDelta(accessToken: String, profileID: Int, since: Int64, limit: Int) async throws -> [SyncWatchProgressEvent] {
        try await request(
            url: endpointURL(path: "/rest/v1/rpc/sync_pull_watch_progress_delta"),
            body: DeltaPagePayload(profileID: profileID, since: since, limit: limit),
            accessToken: accessToken
        )
    }

    func deleteWatchProgress(keys: [String], accessToken: String, profileID: Int) async throws {
        guard !keys.isEmpty else { return }
        try await requestVoid(
            path: "/rest/v1/rpc/sync_delete_watch_progress",
            jsonBody: [
                "p_profile_id": profileID,
                "p_keys": keys,
                "p_origin_client_id": TVSyncClientIdentity.current(),
            ],
            accessToken: accessToken
        )
    }

    // MARK: Library paging and delta

    func libraryPage(accessToken: String, profileID: Int, limit: Int, offset: Int) async throws -> [LibrarySyncRecord] {
        try await request(
            url: endpointURL(path: "/rest/v1/rpc/sync_pull_library"),
            body: LibraryPagePayload(profileID: profileID, limit: limit, offset: offset),
            accessToken: accessToken
        )
    }

    func libraryDelta(accessToken: String, profileID: Int, since: Int64, limit: Int) async throws -> [SyncLibraryEvent] {
        try await request(
            url: endpointURL(path: "/rest/v1/rpc/sync_pull_library_delta"),
            body: DeltaPagePayload(profileID: profileID, since: since, limit: limit),
            accessToken: accessToken
        )
    }

    // MARK: Cursors

    func deltaCursor(_ surface: SyncDeltaSurface, accessToken: String, profileID: Int) async throws -> Int64 {
        try await request(
            url: endpointURL(path: "/rest/v1/rpc/\(surface.cursorFunction)"),
            body: CursorPayload(profileID: profileID),
            accessToken: accessToken
        )
    }
}

enum SyncDeltaSurface: String, CaseIterable {
    case watchedItems = "watched_items"
    case watchProgress = "watch_progress"
    case library

    var cursorFunction: String {
        switch self {
        case .watchedItems: return "sync_get_watched_items_delta_cursor"
        case .watchProgress: return "sync_get_watch_progress_delta_cursor"
        case .library: return "sync_get_library_delta_cursor"
        }
    }
}

enum SyncDeltaOperation {
    static func isUpsert(_ value: String) -> Bool { value.caseInsensitiveCompare("upsert") == .orderedSame }
    static func isDelete(_ value: String) -> Bool { value.caseInsensitiveCompare("delete") == .orderedSame }
}

// MARK: - Models

/// Identity of a watched row: a movie or whole series has no season/episode.
struct WatchedItemKey: Codable, Hashable, Sendable {
    let contentID: String
    let season: Int?
    let episode: Int?

    var deleteJSONObject: [String: Any] {
        var payload: [String: Any] = ["content_id": contentID]
        if let season { payload["season"] = season }
        if let episode { payload["episode"] = episode }
        return payload
    }
}

struct SyncWatchedItem: Codable, Hashable, Sendable {
    let contentID: String
    let contentType: String
    let title: String
    let season: Int?
    let episode: Int?
    let watchedAt: Int64

    enum CodingKeys: String, CodingKey {
        case contentID = "content_id"
        case contentType = "content_type"
        case title, season, episode
        case watchedAt = "watched_at"
    }

    init(contentID: String, contentType: String, title: String, season: Int?, episode: Int?, watchedAt: Int64) {
        self.contentID = contentID
        self.contentType = contentType
        self.title = title
        self.season = season
        self.episode = episode
        self.watchedAt = watchedAt
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        contentID = try container.decode(String.self, forKey: .contentID)
        contentType = try container.decode(String.self, forKey: .contentType)
        title = try container.decodeIfPresent(String.self, forKey: .title) ?? ""
        season = try container.decodeIfPresent(Int.self, forKey: .season)
        episode = try container.decodeIfPresent(Int.self, forKey: .episode)
        watchedAt = try container.decodeIfPresent(Int64.self, forKey: .watchedAt) ?? 0
    }

    var key: WatchedItemKey { WatchedItemKey(contentID: contentID, season: season, episode: episode) }

    var pushJSONObject: [String: Any] {
        [
            "content_id": contentID,
            "content_type": contentType,
            "title": title,
            "season": season.map { $0 as Any } ?? NSNull(),
            "episode": episode.map { $0 as Any } ?? NSNull(),
            "watched_at": watchedAt,
        ]
    }
}

struct SyncWatchedItemEvent: Decodable, Sendable {
    let eventID: Int64
    let operation: String
    let contentID: String
    let contentType: String?
    let title: String?
    let season: Int?
    let episode: Int?
    let watchedAt: Int64?

    enum CodingKeys: String, CodingKey {
        case eventID = "event_id"
        case operation
        case contentID = "content_id"
        case contentType = "content_type"
        case title, season, episode
        case watchedAt = "watched_at"
    }

    var key: WatchedItemKey { WatchedItemKey(contentID: contentID, season: season, episode: episode) }

    var item: SyncWatchedItem? {
        guard let contentType else { return nil }
        return SyncWatchedItem(
            contentID: contentID,
            contentType: contentType,
            title: title ?? "",
            season: season,
            episode: episode,
            watchedAt: watchedAt ?? 0
        )
    }
}

struct SyncWatchProgressEvent: Decodable, Sendable {
    let eventID: Int64
    let operation: String
    let progressKey: String
    let contentID: String?
    let contentType: String?
    let videoID: String?
    let season: Int?
    let episode: Int?
    let position: Int64?
    let duration: Int64?
    let lastWatched: Int64?

    enum CodingKeys: String, CodingKey {
        case eventID = "event_id"
        case operation
        case progressKey = "progress_key"
        case contentID = "content_id"
        case contentType = "content_type"
        case videoID = "video_id"
        case season, episode, position, duration
        case lastWatched = "last_watched"
    }

    var record: SyncWatchProgressRecord? {
        guard let contentID, let contentType else { return nil }
        return SyncWatchProgressRecord(
            contentID: contentID,
            contentType: contentType,
            videoID: videoID ?? contentID,
            season: season,
            episode: episode,
            position: position ?? 0,
            duration: duration ?? 0,
            lastWatched: lastWatched ?? 0,
            progressKey: progressKey
        )
    }
}

struct SyncLibraryEvent: Decodable, Sendable {
    let eventID: Int64
    let operation: String
    let contentID: String
    let contentType: String?
    let name: String?
    let poster: String?
    let background: String?
    let description: String?
    let releaseInfo: String?
    let genres: [String]?

    enum CodingKeys: String, CodingKey {
        case eventID = "event_id"
        case operation
        case contentID = "content_id"
        case contentType = "content_type"
        case name, poster, background, description, genres
        case releaseInfo = "release_info"
    }

    var summary: MetaSummary? {
        guard let contentType else { return nil }
        return MetaSummary(
            id: contentID,
            type: contentType,
            name: name ?? "",
            poster: poster,
            background: background,
            description: description,
            releaseInfo: releaseInfo,
            genres: genres ?? []
        )
    }
}

private struct CursorPayload: Encodable {
    let profileID: Int
    enum CodingKeys: String, CodingKey { case profileID = "p_profile_id" }
}

private struct DeltaPagePayload: Encodable {
    let profileID: Int
    let since: Int64
    let limit: Int
    enum CodingKeys: String, CodingKey {
        case profileID = "p_profile_id"
        case since = "p_since_event_id"
        case limit = "p_limit"
    }
}

private struct WatchedItemsPagePayload: Encodable {
    let profileID: Int
    let page: Int
    let pageSize: Int
    enum CodingKeys: String, CodingKey {
        case profileID = "p_profile_id"
        case page = "p_page"
        case pageSize = "p_page_size"
    }
}

private struct LibraryPagePayload: Encodable {
    let profileID: Int
    let limit: Int
    let offset: Int
    enum CodingKeys: String, CodingKey {
        case profileID = "p_profile_id"
        case limit = "p_limit"
        case offset = "p_offset"
    }
}
