import Foundation

/// TMDB discover filters stored on a collection source (Android
/// `TmdbCollectionFilters`, serialized camelCase under "filters").
struct TMDBCollectionFilters: Codable, Equatable, Hashable, Sendable {
    var withGenres: String?
    var withoutGenres: String?
    var releaseDateGte: String?
    var releaseDateLte: String?
    var voteAverageGte: Double?
    var voteAverageLte: Double?
    var voteCountGte: Int?
    var withOriginalLanguage: String?
    var withOriginCountry: String?
    var withKeywords: String?
    var withoutKeywords: String?
    var withCompanies: String?
    var withoutCompanies: String?
    var withNetworks: String?
    var year: Int?
    var watchRegion: String?
    var withWatchProviders: String?
    var withoutWatchProviders: String?
}

enum TMDBCollectionError: LocalizedError {
    case missingAPIKey
    case unsupported(String)
    case http(Int)

    var errorDescription: String? {
        switch self {
        case .missingAPIKey:
            return "This folder uses TMDB sources. Add NUVIO_TMDB_API_KEY to Secrets.xcconfig to load them."
        case .unsupported(let type): return "TMDB source type \(type) is not supported."
        case .http(let status): return "TMDB returned status \(status)."
        }
    }
}

/// Resolves TMDB collection sources like Android
/// `TmdbCollectionSourceResolver`: discover (with filters), company and
/// network (discover with that id), list, collection, and person/director
/// credits. Items use `tmdb:<id>` ids; Details maps them to IMDb ids.
struct TMDBCollectionService: Sendable {
    static let apiKey: String = {
        let raw = (Bundle.main.object(forInfoDictionaryKey: "NuvioTMDBApiKey") as? String ?? "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return raw.hasPrefix("$(") ? "" : raw
    }()

    static var isConfigured: Bool { !apiKey.isEmpty }

    private let session: URLSession
    private static let base = URL(string: "https://api.themoviedb.org/3")!

    init(session: URLSession = .shared) {
        self.session = session
    }

    func items(for source: TVCollectionSource, page: Int = 1) async throws -> [MetaSummary] {
        guard Self.isConfigured else { throw TMDBCollectionError.missingAPIKey }
        let kind = (source.tmdbSourceType ?? "").uppercased()
        let media = (source.mediaType ?? "movie").lowercased() == "tv" ? "tv" : "movie"
        switch kind {
        case "DISCOVER", "COMPANY", "NETWORK":
            return try await discover(source, kind: kind, media: kind == "NETWORK" ? "tv" : media, page: page)
        case "LIST":
            guard let id = source.tmdbId else { return [] }
            let object = try await get("list/\(id)", query: ["page": String(page)])
            return Self.results((object["items"] as? [[String: Any]]) ?? [], defaultMedia: nil)
        case "COLLECTION":
            guard let id = source.tmdbId else { return [] }
            let object = try await get("collection/\(id)")
            return Self.results((object["parts"] as? [[String: Any]]) ?? [], defaultMedia: "movie")
        case "PERSON", "DIRECTOR":
            guard let id = source.tmdbId else { return [] }
            let object = try await get("person/\(id)/combined_credits")
            let rows: [[String: Any]]
            if kind == "DIRECTOR" {
                rows = ((object["crew"] as? [[String: Any]]) ?? []).filter {
                    ($0["job"] as? String)?.caseInsensitiveCompare("Director") == .orderedSame
                }
            } else {
                rows = (object["cast"] as? [[String: Any]]) ?? []
            }
            return Self.results(rows, defaultMedia: nil)
                .filter { $0.type == (media == "tv" ? "series" : "movie") }
                .sorted { ($0.releaseInfo ?? "") > ($1.releaseInfo ?? "") }
        default:
            throw TMDBCollectionError.unsupported(kind)
        }
    }

    /// TMDB id -> IMDb id, so Details and streams use the usual tt ids.
    func imdbID(tmdbID: String, type: String) async throws -> String? {
        guard Self.isConfigured else { throw TMDBCollectionError.missingAPIKey }
        let media = type == "series" ? "tv" : "movie"
        let object = try await get("\(media)/\(tmdbID)/external_ids")
        return (object["imdb_id"] as? String)?.trimmedNonEmpty
    }

    // MARK: Private

    private func discover(_ source: TVCollectionSource, kind: String, media: String, page: Int) async throws -> [MetaSummary] {
        let filters = source.filters ?? TMDBCollectionFilters()
        var query: [String: String] = [
            "page": String(page),
            "sort_by": Self.sort(source.sortBy, media: media),
            "include_adult": "false",
        ]
        func put(_ key: String, _ value: String?) {
            if let value = value?.trimmedNonEmpty { query[key] = value }
        }
        let isMovie = media == "movie"
        put("with_companies", kind == "COMPANY" ? source.tmdbId.map(String.init) : filters.withCompanies)
        if !isMovie {
            put("with_networks", kind == "NETWORK" ? source.tmdbId.map(String.init) : filters.withNetworks)
        }
        put("with_genres", filters.withGenres)
        put("without_genres", filters.withoutGenres)
        put(isMovie ? "primary_release_date.gte" : "first_air_date.gte", filters.releaseDateGte)
        put(isMovie ? "primary_release_date.lte" : "first_air_date.lte", filters.releaseDateLte)
        put("vote_average.gte", filters.voteAverageGte.map { String($0) })
        put("vote_average.lte", filters.voteAverageLte.map { String($0) })
        put("vote_count.gte", filters.voteCountGte.map(String.init))
        put("with_original_language", filters.withOriginalLanguage)
        put("with_origin_country", filters.withOriginCountry)
        put("with_keywords", filters.withKeywords)
        put("without_keywords", filters.withoutKeywords)
        put("without_companies", filters.withoutCompanies)
        put(isMovie ? "primary_release_year" : "first_air_date_year", filters.year.map(String.init))
        if filters.withWatchProviders?.trimmedNonEmpty != nil || filters.withoutWatchProviders?.trimmedNonEmpty != nil {
            put("watch_region", filters.watchRegion?.trimmedNonEmpty ?? "US")
        }
        put("with_watch_providers", filters.withWatchProviders)
        put("without_watch_providers", filters.withoutWatchProviders)
        if filters.withWatchProviders?.trimmedNonEmpty != nil {
            query["with_watch_monetization_types"] = "flatrate|free|ads|rent|buy"
        }
        if kind == "NETWORK" {
            query["with_status"] = "0|3|4"
        }
        let object = try await get("discover/\(media)", query: query)
        return Self.results((object["results"] as? [[String: Any]]) ?? [], defaultMedia: media)
    }

    private static func sort(_ raw: String?, media: String) -> String {
        let value = raw?.trimmedNonEmpty ?? "popularity.desc"
        if value == "original" { return "popularity.desc" }
        if media == "tv", value == "primary_release_date.desc" { return "first_air_date.desc" }
        if media == "movie", value == "first_air_date.desc" { return "primary_release_date.desc" }
        return value
    }

    private func get(_ path: String, query: [String: String] = [:]) async throws -> [String: Any] {
        var components = URLComponents(url: Self.base.appendingPathComponent(path), resolvingAgainstBaseURL: false)!
        components.queryItems = [URLQueryItem(name: "api_key", value: Self.apiKey)]
            + query.sorted { $0.key < $1.key }.map { URLQueryItem(name: $0.key, value: $0.value) }
        var request = URLRequest(url: components.url!)
        request.timeoutInterval = 20
        let (data, response) = try await session.data(for: request)
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        guard (200..<300).contains(status) else { throw TMDBCollectionError.http(status) }
        return (try? JSONSerialization.jsonObject(with: data) as? [String: Any]) ?? [:]
    }

    private static func results(_ rows: [[String: Any]], defaultMedia: String?) -> [MetaSummary] {
        var seen = Set<String>()
        return rows.compactMap { row -> MetaSummary? in
            guard let id = (row["id"] as? NSNumber)?.intValue else { return nil }
            let media = (row["media_type"] as? String) ?? defaultMedia ?? (row["first_air_date"] != nil ? "tv" : "movie")
            guard media == "movie" || media == "tv" else { return nil }
            let type = media == "tv" ? "series" : "movie"
            guard seen.insert("\(type):\(id)").inserted else { return nil }
            let name = (row["title"] as? String) ?? (row["name"] as? String) ?? ""
            guard !name.isEmpty else { return nil }
            let date = (row["release_date"] as? String) ?? (row["first_air_date"] as? String)
            return MetaSummary(
                id: "tmdb:\(id)",
                type: type,
                name: name,
                poster: image(row["poster_path"], size: "w500") ?? image(row["backdrop_path"], size: "w780"),
                background: image(row["backdrop_path"], size: "w1280"),
                description: (row["overview"] as? String)?.trimmedNonEmpty,
                releaseInfo: date.flatMap { $0.count >= 4 ? String($0.prefix(4)) : nil },
                genres: []
            )
        }
    }

    private static func image(_ value: Any?, size: String) -> String? {
        guard let path = (value as? String)?.trimmedNonEmpty else { return nil }
        return "https://image.tmdb.org/t/p/\(size)\(path)"
    }
}
