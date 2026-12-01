import Foundation

struct TrackerList: Identifiable, Hashable, Sendable {
    enum Kind: Hashable, Sendable {
        case watchlist
        case personal(String)
    }

    let provider: TrackerProvider
    let kind: Kind
    let title: String

    var id: String {
        switch kind {
        case .watchlist: return "\(provider.rawValue):watchlist"
        case .personal(let listID): return "\(provider.rawValue):list:\(listID)"
        }
    }
}

/// Watchlist and personal lists for Library. Items are mapped to Stremio
/// `MetaSummary` values keyed by IMDb id so they open in Details like any
/// catalog item; items without an IMDb id are skipped.
@MainActor
struct TrackerListService {
    let store: TrackerStore

    func lists(_ provider: TrackerProvider) async throws -> [TrackerList] {
        var result = [TrackerList(provider: provider, kind: .watchlist, title: "Watchlist")]
        let path = provider == .trakt ? "/users/me/lists" : "/lists/user"
        let object = try await getJSON(provider, path: path)
        for entry in (object as? [[String: Any]]) ?? [] {
            guard let name = entry["name"] as? String else { continue }
            let listID: String?
            if provider == .trakt {
                listID = ((entry["ids"] as? [String: Any])?["trakt"] as? NSNumber)?.stringValue
            } else {
                listID = (entry["id"] as? NSNumber)?.stringValue ?? entry["id"] as? String
            }
            guard let listID else { continue }
            result.append(TrackerList(provider: provider, kind: .personal(listID), title: name))
        }
        return result
    }

    func items(_ list: TrackerList) async throws -> [MetaSummary] {
        let path: String
        switch (list.provider, list.kind) {
        case (.trakt, .watchlist): path = "/users/me/watchlist"
        case (.trakt, .personal(let id)): path = "/users/me/lists/\(id)/items"
        case (.mdblist, .watchlist): path = "/watchlist/items"
        case (.mdblist, .personal(let id)): path = "/lists/\(id)/items"
        }
        let object = try await getJSON(list.provider, path: path)
        return Self.flatten(object)
            .compactMap(Self.summary)
            .uniqued(by: { "\($0.type):\($0.id)" })
    }

    private func getJSON(_ provider: TrackerProvider, path: String) async throws -> Any {
        let (data, http) = try await store.send(provider, method: "GET", path: path)
        guard (200..<300).contains(http.statusCode) else { throw TrackerError.http(http.statusCode) }
        return try JSONSerialization.jsonObject(with: data)
    }

    /// Trakt returns an array of `{type, movie|show}`; MDBList returns either
    /// an array or `{movies: [...], shows: [...]}`.
    private static func flatten(_ object: Any) -> [[String: Any]] {
        if let array = object as? [[String: Any]] { return array }
        guard let dictionary = object as? [String: Any] else { return [] }
        var rows: [[String: Any]] = []
        for key in ["movies", "shows", "items"] {
            for row in (dictionary[key] as? [[String: Any]]) ?? [] {
                var tagged = row
                if tagged["mediatype"] == nil, key != "items" {
                    tagged["mediatype"] = key == "movies" ? "movie" : "show"
                }
                rows.append(tagged)
            }
        }
        return rows
    }

    private static func summary(_ row: [String: Any]) -> MetaSummary? {
        // Trakt: {"type": "movie", "movie": {...}}; seasons/episodes skipped.
        var media = row
        var kind = (row["mediatype"] as? String ?? row["type"] as? String)?.lowercased()
        if let type = row["type"] as? String, let nested = row[type] as? [String: Any] {
            media = nested
            kind = type.lowercased()
        }
        let type: String
        switch kind {
        case "movie": type = "movie"
        case "show", "series", "tv": type = "series"
        default: return nil
        }
        let ids = media["ids"] as? [String: Any]
        guard let imdb = (ids?["imdb"] as? String ?? media["imdb_id"] as? String)?.trimmedNonEmpty,
              imdb.hasPrefix("tt") else { return nil }
        let year = (media["year"] as? NSNumber ?? media["release_year"] as? NSNumber)?.stringValue
        return MetaSummary(
            id: imdb,
            type: type,
            name: media["title"] as? String ?? imdb,
            poster: "https://images.metahub.space/poster/medium/\(imdb)/img.jpg",
            background: "https://images.metahub.space/background/medium/\(imdb)/img.jpg",
            description: media["overview"] as? String,
            releaseInfo: year,
            genres: []
        )
    }
}
