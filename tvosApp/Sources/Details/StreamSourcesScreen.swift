import SwiftUI

/// What Play (or an episode) opens: Android `StreamScreen`, a full-screen
/// source picker over the title's backdrop, separate from Details.
struct SourcesTarget: Identifiable, Equatable {
    let detail: MetaDetail
    let video: StremioVideo?

    var id: String { video?.id ?? detail.id }
}

struct StreamSourcesScreen: View {
    let target: SourcesTarget
    let onClose: () -> Void

    @EnvironmentObject private var addonStore: AddonStore
    @State private var playerRoute: PlayerRoute?
    @State private var video: StremioVideo?

    private var detail: MetaDetail { target.detail }
    private var current: StremioVideo? { video ?? target.video }

    var body: some View {
        ZStack(alignment: .topLeading) {
            DetailsBackdrop(urlString: detail.background ?? detail.poster)
                .overlay(Color.black.opacity(0.55))
                .ignoresSafeArea()
            ScrollView {
                VStack(alignment: .leading, spacing: 28) {
                    header
                    StreamSourcesView(
                        summary: detail.summary,
                        logo: detail.logo,
                        type: detail.type,
                        videoID: current?.id ?? detail.id,
                        contentID: current?.id ?? detail.id,
                        title: detail.name,
                        seasonNumber: current?.season,
                        episodeNumber: current?.episode,
                        episodeTitle: current?.name,
                        episodes: detail.videos.map { item in
                            PlayerEpisodeOption(
                                id: item.id,
                                title: item.name,
                                seasonNumber: item.season,
                                episodeNumber: item.episode
                            )
                        },
                        addons: addonStore.enabledAddons,
                        onSelectEpisode: { episode in
                            playerRoute = nil
                            video = detail.videos.first { $0.id == episode.id }
                        },
                        onPlay: { playerRoute = $0 }
                    )
                    .id(current?.id ?? detail.id)
                }
                .padding(.horizontal, NuvioDesignTokens.Spacing.Screen.horizontal)
                .padding(.vertical, 64)
            }
        }
        .ignoresSafeArea(.container, edges: .horizontal)
        .onExitCommand(perform: onClose)
        .fullScreenCover(item: $playerRoute) { route in
            PlayerView(route: route, onReplaceRoute: { playerRoute = $0 })
                .id(route.id)
        }
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(detail.name.tvSafe)
                .nuvioTextStyle(.display)
                .foregroundStyle(.white)
                .lineLimit(1)
            if let current, let season = current.season, let episode = current.episode {
                Text("S\(season) E\(episode)  \(current.name.tvSafe)")
                    .nuvioTextStyle(.sectionTitle)
                    .foregroundStyle(NuvioDesignTokens.Colors.secondaryText)
                    .lineLimit(1)
            }
        }
    }
}
