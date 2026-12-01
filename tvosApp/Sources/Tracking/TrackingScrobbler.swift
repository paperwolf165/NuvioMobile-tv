import Foundation

/// Sends Trakt/MDBList scrobble start/pause/stop for one playback, following
/// Android TV's `TrackingScrobbleCoordinator` rules in simplified form:
/// - start when playback runs, pause when it pauses, stop when the player
///   closes or the file ends;
/// - only transitions are sent, so a steady state does not repeat calls;
/// - a stop is sent only after a start, or when ending at/above the
///   completion bar (both services record a watch on stop >= 80%).
@MainActor
final class TrackingScrobbler {
    enum Action: String { case start, pause, stop }

    static let completionPercent = 80.0

    private let store: TrackerStore
    private let media: Media?
    private var lastAction: Action?
    private var stopped = false

    struct Media {
        let imdbID: String
        let season: Int?
        let episode: Int?
        var isEpisode: Bool { season != nil && episode != nil }
    }

    init(store: TrackerStore, contentID: String, contentType: String, season: Int?, episode: Int?) {
        self.store = store
        let imdb = contentID.split(separator: ":").first.map(String.init) ?? contentID
        if imdb.hasPrefix("tt") {
            let isSeries = contentType.lowercased() != "movie"
            media = Media(
                imdbID: imdb,
                season: isSeries ? season : nil,
                episode: isSeries ? episode : nil
            )
        } else {
            // Trackers match on IMDb ids; kitsu:/tmdb: content is skipped.
            media = nil
        }
    }

    func playing(position: Double, duration: Double) {
        guard !stopped, lastAction != .start else { return }
        send(.start, position: position, duration: duration)
    }

    func paused(position: Double, duration: Double) {
        guard !stopped, lastAction == .start else { return }
        send(.pause, position: position, duration: duration)
    }

    func finished(position: Double, duration: Double) {
        guard !stopped else { return }
        let percent = Self.percent(position, duration)
        guard lastAction != nil || percent >= Self.completionPercent else { return }
        stopped = true
        send(.stop, position: position, duration: duration)
    }

    private func send(_ action: Action, position: Double, duration: Double) {
        guard let media, duration > 0 else { return }
        let providers = store.connectedProviders
        guard !providers.isEmpty else { return }
        lastAction = action
        let progress = Self.percent(position, duration)
        for provider in providers {
            let body = Self.body(provider, media: media, progress: progress)
            Task { [store] in
                do {
                    let (_, http) = try await store.send(provider, method: "POST", path: "/scrobble/\(action.rawValue)", json: body)
                    // Trakt answers 409 to a repeat stop within an hour.
                    if !(200..<300).contains(http.statusCode), http.statusCode != 409 {
                        AppLog.playback.warning("Scrobble \(action.rawValue, privacy: .public) \(provider.rawValue, privacy: .public) status=\(http.statusCode)")
                    }
                } catch {
                    AppLog.playback.warning("Scrobble \(action.rawValue, privacy: .public) \(provider.rawValue, privacy: .public) failed detail=\(AppLog.safeDescription(error), privacy: .public)")
                }
            }
        }
    }

    private static func percent(_ position: Double, _ duration: Double) -> Double {
        guard duration > 0, position.isFinite else { return 0 }
        return (min(max(position / duration, 0), 1) * 10_000).rounded(.down) / 100
    }

    static func body(_ provider: TrackerProvider, media: Media, progress: Double) -> [String: Any] {
        let ids: [String: Any] = ["imdb": media.imdbID]
        guard media.isEpisode, let season = media.season, let episode = media.episode else {
            return ["movie": ["ids": ids], "progress": progress]
        }
        switch provider {
        case .trakt:
            return [
                "show": ["ids": ids],
                "episode": ["season": season, "number": episode],
                "progress": progress,
            ]
        case .mdblist:
            return [
                "show": ["ids": ids, "season": season, "episode": episode],
                "progress": progress,
            ]
        }
    }
}
