import SwiftUI

struct DetailsView: View {
    let summary: MetaSummary

    @EnvironmentObject private var library: LibraryStore
    @EnvironmentObject private var addonStore: AddonStore
    @EnvironmentObject private var watchProgress: WatchProgressStore
    @EnvironmentObject private var watchedItems: WatchedItemsStore
    @EnvironmentObject private var deepLinkStore: NuvioDeepLinkStore
    @Environment(\.nuvioTheme) private var theme
    @State private var similarItems: [MetaSummary] = []
    @State private var detail: MetaDetail?
    @State private var isLoading = true
    @State private var errorMessage: String?
    @State private var selectedVideo: StremioVideo?
    @State private var selectedSeason: Int?
    @State private var sourcesTarget: SourcesTarget?

    private let detailsRepository = DetailsRepository.shared

    var body: some View {
        ZStack(alignment: .topLeading) {
            DetailsBackdrop(urlString: detail?.background ?? summary.background)

            ScrollView {
                VStack(alignment: .leading, spacing: 42) {
                    if isLoading {
                        DetailsLoadingView()
                            .padding(.horizontal, NuvioDesignTokens.Spacing.Screen.horizontal)
                    } else if let errorMessage {
                        ErrorPanel(message: errorMessage, retry: reload)
                            .padding(.horizontal, NuvioDesignTokens.Spacing.Screen.horizontal)
                    } else if let detail {
                        paritySections(detail)
                    }
                }
                // Sections pad themselves (104pt) so their rows can scroll
                // edge to edge like Home; padding here doubled the inset and
                // clipped every row 104pt short of the right edge.
                .padding(.top, 64)
                .padding(.bottom, 80)
            }
        }
        .background(theme.background)
        .task { await loadDetail() }
        // Android: Play / an episode opens the stream screen.
        .fullScreenCover(item: $sourcesTarget) { target in
            StreamSourcesScreen(target: target, onClose: { sourcesTarget = nil })
        }
    }

    @ViewBuilder
    private func paritySections(_ detail: MetaDetail) -> some View {
        let presentation = presentation(detail)

        DetailsHeroHeaderView(
            model: presentation.hero,
            actions: heroActions,
            onAction: performAction
        )
        .frame(height: 500)

        if presentation.isSeries {
            let season = selectedSeason ?? presentation.seasons.first?.season ?? 1
            DetailsEpisodesSectionView(
                seasons: presentation.seasons,
                selectedSeason: season,
                episodes: presentation.episodes(season: season),
                fallbackArtworkURLString: detail.background ?? detail.poster,
                onSelectSeason: { selectedSeason = $0 },
                onSelectEpisode: { episode in
                    selectedVideo = detail.videos.first { $0.id == episode.id }
                    sourcesTarget = SourcesTarget(detail: detail, video: selectedVideo)
                }
            )
        }


        if let castSection = presentation.castSection {
            DetailsCastSectionView(model: castSection)
        }
        if let similarSection = presentation.similarSection,
           !similarSection.items.isEmpty {
            DetailsMoreLikeThisSectionView(
                model: similarSection,
                onSelectItem: selectPosterItem
            )
        }
    }

    /// Android hero: a Play/Resume pill, then round icon buttons.
    private var heroActions: [DetailsHeroActionModel] {
        let isSaved = library.contains(summary.id)
        var actions = [
            DetailsHeroActionModel(id: "play", title: playTitle, systemImage: "play.fill", isPrimary: true),
            DetailsHeroActionModel(
                id: "library",
                title: "",
                systemImage: isSaved ? "checkmark" : "plus",
                accessibility: isSaved ? "Remove from Library" : "Add to Library"
            ),
        ]
        guard let detail else { return actions }
        if detail.type.lowercased() == "movie" {
            let watched = isMovieWatched(detail)
            actions.append(DetailsHeroActionModel(
                id: "watched",
                title: "",
                systemImage: watched ? "eye.slash" : "eye",
                accessibility: watched ? "Mark Unwatched" : "Mark Watched"
            ))
        } else {
            if let video = selectedVideo, let season = video.season, let episode = video.episode {
                let watched = watchedEpisodeIDs(detail).contains(video.id)
                actions.append(DetailsHeroActionModel(
                    id: "watched.episode",
                    title: "",
                    systemImage: watched ? "eye.slash" : "eye",
                    accessibility: watched ? "Mark S\(season)E\(episode) Unwatched" : "Mark S\(season)E\(episode) Watched"
                ))
            }
            let season = selectedSeason ?? selectedVideo?.season
            if let season {
                let seasonVideos = episodeVideos(detail, season: season)
                let watchedIDs = watchedEpisodeIDs(detail)
                let allWatched = !seasonVideos.isEmpty && seasonVideos.allSatisfy { watchedIDs.contains($0.id) }
                actions.append(DetailsHeroActionModel(
                    id: "watched.season",
                    title: "",
                    systemImage: allWatched ? "rectangle.stack.badge.minus" : "checkmark.rectangle.stack",
                    accessibility: allWatched ? "Mark Season \(season) Unwatched" : "Mark Season \(season) Watched"
                ))
            }
        }
        return actions
    }

    private func performAction(_ action: DetailsHeroActionModel) {
        switch action.id {
        case "play":
            guard let detail else { return }
            sourcesTarget = SourcesTarget(detail: detail, video: selectedVideo ?? (detail.type == "movie" ? nil : detail.videos.first))
        case "library":
            library.toggle(detail?.summary ?? summary)
        case "watched":
            guard let detail else { return }
            setWatched(!isMovieWatched(detail), detail: detail, videos: [])
        case "watched.episode":
            guard let detail, let video = selectedVideo else { return }
            setWatched(!watchedEpisodeIDs(detail).contains(video.id), detail: detail, videos: [video])
        case "watched.season":
            guard let detail, let season = selectedSeason ?? selectedVideo?.season else { return }
            let videos = episodeVideos(detail, season: season)
            let watchedIDs = watchedEpisodeIDs(detail)
            let allWatched = !videos.isEmpty && videos.allSatisfy { watchedIDs.contains($0.id) }
            setWatched(!allWatched, detail: detail, videos: videos)
        default:
            break
        }
    }

    /// "Play", or "Resume" / "Resume S1 E3" when there is progress (Android).
    private var playTitle: String {
        guard let record = watchProgress.latestResumableRecord(contentID: summary.id) else { return "Play" }
        if let season = record.season, let episode = record.episode { return "Resume S\(season) E\(episode)" }
        return "Resume"
    }

    // MARK: Watched state

    private func isMovieWatched(_ detail: MetaDetail) -> Bool {
        watchedItems.isWatched(contentID: detail.id)
            || watchProgress.records(contentID: detail.id).contains(where: \.isCompleted)
    }

    /// Episode video IDs watched either explicitly (`watched_items`) or by
    /// finishing playback (progress >= 90%).
    private func watchedEpisodeIDs(_ detail: MetaDetail) -> Set<String> {
        let explicit = watchedItems.watchedEpisodes(contentID: detail.id)
        var ids = Set(watchProgress.records(contentID: detail.id).filter(\.isCompleted).map(\.videoID))
        for video in detail.videos {
            guard let season = video.season, let episode = video.episode else { continue }
            if explicit.contains(WatchedItemKey(contentID: detail.id, season: season, episode: episode)) {
                ids.insert(video.id)
            }
        }
        return ids
    }

    private func episodeVideos(_ detail: MetaDetail, season: Int) -> [StremioVideo] {
        detail.videos.filter { $0.season == season && $0.episode != nil }
    }

    /// Marking watched writes `watched_items`; marking unwatched also clears
    /// finished progress rows, otherwise the 90% rule keeps it watched.
    private func setWatched(_ watched: Bool, detail: MetaDetail, videos: [StremioVideo]) {
        if videos.isEmpty {
            if watched {
                watchedItems.markWatched(contentID: detail.id, contentType: detail.type, title: detail.name)
            } else {
                watchedItems.unmarkWatched(contentID: detail.id)
                clearFinishedProgress(detail: detail, videoIDs: nil)
            }
            return
        }
        let now = Int64(Date().timeIntervalSince1970 * 1_000)
        if watched {
            watchedItems.markWatched(videos.compactMap { video in
                guard let season = video.season, let episode = video.episode else { return nil }
                return SyncWatchedItem(
                    contentID: detail.id,
                    contentType: detail.type,
                    title: detail.name,
                    season: season,
                    episode: episode,
                    watchedAt: now
                )
            })
        } else {
            watchedItems.unmarkWatched(videos.compactMap { video in
                guard let season = video.season, let episode = video.episode else { return nil }
                return WatchedItemKey(contentID: detail.id, season: season, episode: episode)
            })
            clearFinishedProgress(detail: detail, videoIDs: Set(videos.map(\.id)))
        }
    }

    private func clearFinishedProgress(detail: MetaDetail, videoIDs: Set<String>?) {
        let keys = watchProgress.records(contentID: detail.id)
            .filter { $0.isCompleted && (videoIDs?.contains($0.videoID) ?? true) }
            .map(\.progressKey)
        watchProgress.remove(progressKeys: keys)
    }

    /// Builds the parity presentation from the loaded detail and the watch
    /// progress of the active profile.
    private func presentation(_ detail: MetaDetail) -> DetailsPresentation {
        let records = watchProgress.records(contentID: detail.id)
        var progressByEpisode: [String: Double] = [:]
        for record in records where record.duration > 0 {
            progressByEpisode[record.videoID] =
                min(max(Double(record.position) / Double(record.duration), 0), 1)
        }
        return DetailsPresentation(
            meta: detail,
            watchedEpisodeIDs: watchedEpisodeIDs(detail),
            completedEpisodeIDs: Set(records.filter(\.isCompleted).map(\.videoID)),
            progressByEpisodeID: progressByEpisode,
            similar: similarItems
        )
    }

    /// Android starts series at S1 E1 (or the lowest regular season), never
    /// the specials (season 0) that some addons list first.
    static func firstRegularEpisode(_ videos: [StremioVideo]) -> StremioVideo? {
        videos
            .filter { ($0.season ?? 0) > 0 }
            .min { lhs, rhs in
                (lhs.season ?? 0, lhs.episode ?? 0) < (rhs.season ?? 0, rhs.episode ?? 0)
            }
    }

    private func reload() {
        Task { await loadDetail() }
    }

    @MainActor
    private func loadDetail() async {
        isLoading = true
        errorMessage = nil
        do {
            let loaded = try await detailsRepository.detail(for: summary)
            detail = loaded
            let latestResume = watchProgress.latestResumableRecord(contentID: summary.id)
            selectedVideo = summary.playbackVideoID.flatMap { videoID in
                loaded.videos.first { $0.id == videoID }
            } ?? loaded.videos.first { video in
                video.season == summary.playbackSeason && video.episode == summary.playbackEpisode
            } ?? latestResume.flatMap { record in
                loaded.videos.first { video in
                    video.id == record.videoID ||
                        (video.season == record.season && video.episode == record.episode)
                }
            } ?? Self.firstRegularEpisode(loaded.videos) ?? loaded.videos.first
            selectedSeason = selectedVideo?.season
            await loadSimilarItems()
        } catch {
            errorMessage = error.userMessage
        }
        isLoading = false
    }

    /// Android sources More-Like-This from Trakt/TMDB enrichment; tvOS uses
    /// the same-genre catalog stand-in the post-play system uses until those
    /// integrations ship.
    private func loadSimilarItems() async {
        let service = StremioService()
        let genre = (detail?.genres.first ?? summary.genres.first) ?? ""
        guard let items = try? await service.catalog(
            type: summary.type,
            id: "top",
            genre: genre.isEmpty ? nil : genre
        ) else { return }
        similarItems = items
            .filter { $0.id != summary.id && $0.type == summary.type }
            .prefix(18)
            .map { $0 }
    }

    private func selectPosterItem(_ item: DetailsPosterItemModel) {
        guard let target = similarItems.first(where: { $0.id == item.id }),
              let url = NuvioDeepLink.detailsURL(type: target.type, id: target.id) else { return }
        deepLinkStore.receive(url)
    }
}
