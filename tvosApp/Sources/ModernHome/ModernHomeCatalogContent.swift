import SwiftUI

/// Modern Home, laid out like Android TV `ModernHomeContent.kt`:
/// - the hero always previews the focused item (debounced like
///   `MODERN_HERO_FOCUS_DEBOUNCE_MS`), it does not rotate on its own;
/// - hero media sits top-trailing at 72% of the screen width, bleeding past
///   the trailing edge, faded into the canvas on the leading and bottom edges;
/// - the title block docks above the rows viewport;
/// - rows live in a clipped viewport covering the bottom 52% of the screen
///   and the focused row snaps its header 40dp below the viewport top, so
///   rows never slide over the hero.
///
/// Android dp are mapped to tvOS points at 2x (a 1080p Android TV lays out
/// on a 960x540 dp canvas; Apple TV on 1920x1080 pt).
struct ModernHomeCatalogContent: View {
    let presentation: ModernHomePresentation
    let continueWatching: [ContinueWatchingCard]
    let upcoming: [ContinueWatchingCard]
    let collections: [TVCollection]
    let message: String?
    let isOffline: Bool
    let onSelect: (MetaSummary) -> Void
    let onOpenCatalog: (HomeCatalogSection) -> Void
    let onOpenCollection: (TVCollection) -> Void
    let onPrefetchCatalog: (String) -> Void

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @EnvironmentObject private var homePreferences: HomePreferencesStore
    @StateObject private var enrichment = HeroEnrichmentStore()
    @State private var heroSummary: MetaSummary?
    @State private var heroPage: HeroItem?
    @State private var focusedRowKey: String?
    @State private var heroDebounce: Task<Void, Never>?

    init(
        presentation: ModernHomePresentation,
        continueWatching: [ContinueWatchingCard],
        upcoming: [ContinueWatchingCard],
        collections: [TVCollection],
        message: String?,
        isOffline: Bool,
        onSelect: @escaping (MetaSummary) -> Void,
        onOpenCatalog: @escaping (HomeCatalogSection) -> Void,
        onOpenCollection: @escaping (TVCollection) -> Void,
        onPrefetchCatalog: @escaping (String) -> Void = { _ in }
    ) {
        self.presentation = presentation
        self.continueWatching = continueWatching
        self.upcoming = upcoming
        self.collections = collections
        self.message = message
        self.isOffline = isOffline
        self.onSelect = onSelect
        self.onOpenCatalog = onOpenCatalog
        self.onOpenCollection = onOpenCollection
        self.onPrefetchCatalog = onPrefetchCatalog
    }

    var body: some View {
        GeometryReader { proxy in
            let metrics = ModernHomeMetrics(size: proxy.size)
            ZStack(alignment: .topLeading) {
                NuvioDesignTokens.Colors.canvasBlack
                heroMedia(metrics)
                heroTitleBlock(metrics)
                rows(metrics)
                    .frame(width: metrics.width, height: metrics.rowsHeight)
                    .clipped()
                    .offset(y: metrics.height - metrics.rowsHeight)
            }
            .frame(width: metrics.width, height: metrics.height)
        }
        .ignoresSafeArea()
        .onAppear(perform: seedHeroIfNeeded)
        .onChange(of: presentation.heroes) { _, _ in seedHeroIfNeeded() }
        .onChange(of: continueWatching) { _, _ in seedHeroIfNeeded() }
        .onChange(of: enrichment.cache) { _, _ in applyEnrichment() }
        .onDisappear { heroDebounce?.cancel() }
    }

    // MARK: Hero

    private func heroMedia(_ metrics: ModernHomeMetrics) -> some View {
        ZStack {
            if let page = heroPage {
                NuvioArtworkView(
                    urlString: page.backdropURL,
                    mode: .backdrop,
                    pixelSize: CGSize(width: metrics.heroMediaWidth, height: metrics.heroHeight),
                    cornerRadius: 0,
                    fadeDuration: NuvioMotion.overlayTransition
                )
                .id(page.backdropURL ?? page.id)
                .transition(.opacity)
            }
            ModernHeroGradient()
        }
        .frame(width: metrics.heroMediaWidth, height: metrics.heroHeight)
        .clipped()
        .offset(x: metrics.width - metrics.heroMediaWidth + metrics.heroMediaBleed)
        .animation(
            reduceMotion ? nil : .easeInOut(duration: NuvioMotion.heroTransition),
            value: heroPage?.backdropURL
        )
        .accessibilityHidden(true)
    }

    private func heroTitleBlock(_ metrics: ModernHomeMetrics) -> some View {
        VStack(alignment: .leading, spacing: ModernHomeMetrics.dp(8)) {
            Spacer(minLength: 0)
            if let page = heroPage {
                ModernHeroTitleContent(page: page, summary: heroSummary)
                    .id(page.id)
                    .transition(.opacity)
            }
        }
        .frame(width: metrics.heroTextWidth, alignment: .leading)
        .frame(height: metrics.height - metrics.rowsHeight - ModernHomeMetrics.dp(16), alignment: .bottomLeading)
        .padding(.leading, ModernHomeMetrics.rowLeading)
        .animation(reduceMotion ? nil : .easeInOut(duration: 0.2), value: heroPage?.id)
    }

    // MARK: Rows

    private func rows(_ metrics: ModernHomeMetrics) -> some View {
        ScrollViewReader { scroller in
            ScrollView(.vertical, showsIndicators: false) {
                LazyVStack(alignment: .leading, spacing: ModernHomeMetrics.dp(24)) {
                    if let message, presentation.catalogRows.isEmpty {
                        statusBanner(message)
                    }
                    if !continueWatching.isEmpty {
                        rowContainer(key: "continue_watching") {
                            personalRow(title: "Continue Watching", items: continueWatching, key: "continue_watching", claimsFocus: true)
                        }
                    }
                    if !upcoming.isEmpty {
                        rowContainer(key: "upcoming") {
                            personalRow(title: "Upcoming", items: upcoming, key: "upcoming", claimsFocus: continueWatching.isEmpty)
                        }
                    }
                    // Android orders collections and catalogs together by the
                    // Home section order, instead of all collections first.
                    ForEach(orderedRows) { entry in
                        switch entry {
                        case .collection(let collection):
                            rowContainer(key: entry.id) {
                                CatalogCollectionRail(
                                    collection: collection,
                                    leadingInset: ModernHomeMetrics.rowLeading,
                                    claimsInitialFocus: continueWatching.isEmpty && upcoming.isEmpty && entry.id == orderedRows.first?.id,
                                    onOpen: { onOpenCollection(collection) },
                                    onOpenFolder: { folder in
                                        var target = collection
                                        target.openFolderID = folder.id
                                        onOpenCollection(target)
                                    },
                                    onFocus: { focusRow(entry.id) }
                                )
                            }
                        case .catalog(let row):
                            rowContainer(key: row.id) {
                                ModernRailRow(
                                    section: row,
                                    claimsInitialFocus: continueWatching.isEmpty && upcoming.isEmpty && entry.id == orderedRows.first?.id,
                                    artworkProvider: artwork,
                                    onSelect: select,
                                    onFocus: { item in
                                        focusRow(row.id)
                                        previewHero(presentation.summary(for: item))
                                    },
                                    onOpen: {
                                        guard let section = presentation.sectionsByID[row.id] else { return }
                                        onOpenCatalog(section)
                                    },
                                    onPrefetch: onPrefetchCatalog
                                )
                            }
                        }
                    }
                }
                .padding(.top, ModernHomeMetrics.rowHeaderFocusInset)
                // Lets the last row scroll up to the snap position.
                .padding(.bottom, metrics.rowsHeight)
            }
            .onChange(of: focusedRowKey) { _, key in
                guard let key else { return }
                withAnimation(reduceMotion ? nil : .easeOut(duration: 0.28)) {
                    scroller.scrollTo(Self.anchorID(key), anchor: .top)
                }
            }
        }
    }

    /// Wraps a row with an invisible anchor `rowHeaderFocusInset` above its
    /// header. Scrolling that anchor to the viewport top leaves the header
    /// at the Android inset.
    private func rowContainer<Content: View>(key: String, @ViewBuilder content: () -> Content) -> some View {
        content()
            .overlay(alignment: .topLeading) {
                Color.clear
                    .frame(width: 1, height: 1)
                    .alignmentGuide(.top) { $0[.top] + ModernHomeMetrics.rowHeaderFocusInset }
                    .id(Self.anchorID(key))
                    .accessibilityHidden(true)
            }
    }

    private static func anchorID(_ key: String) -> String { "row-anchor-\(key)" }

    private func personalRow(title: String, items: [ContinueWatchingCard], key: String, claimsFocus: Bool) -> some View {
        VStack(alignment: .leading, spacing: ModernHomeMetrics.dp(14)) {
            Text(title)
                .nuvioTextStyle(.sectionTitle)
                .foregroundStyle(.white)
                .lineLimit(1)
                .padding(.leading, ModernHomeMetrics.rowLeading)
            ProgressRail(
                items: items,
                leadingInset: ModernHomeMetrics.rowLeading,
                claimsInitialFocus: claimsFocus,
                onSelect: selectProgress,
                onFocus: { item in
                    focusRow(key)
                    previewHero(item.summary)
                }
            )
        }
    }

    // MARK: Row order

    enum HomeRowEntry: Identifiable {
        case collection(TVCollection)
        case catalog(RailSection)

        var id: String {
            switch self {
            case .collection(let collection): return "collection_\(collection.id)"
            case .catalog(let row): return row.id
            }
        }
    }

    /// Collections and catalog rows merged in the user's Home order
    /// (HomeCatalogPreference.order); unknown keys keep their position.
    private var orderedRows: [HomeRowEntry] {
        let entries: [HomeRowEntry] = collections.map(HomeRowEntry.collection) + presentation.catalogRows.map(HomeRowEntry.catalog)
        let order = Dictionary(
            homePreferences.value.items.map { ($0.key, $0.order) },
            uniquingKeysWith: { first, _ in first }
        )
        return entries.enumerated().sorted { lhs, rhs in
            let l = order[lhs.element.id] ?? Int.max
            let r = order[rhs.element.id] ?? Int.max
            return l != r ? l < r : lhs.offset < rhs.offset
        }.map(\.element)
    }

    // MARK: Focus

    private func focusRow(_ key: String) {
        guard focusedRowKey != key else { return }
        focusedRowKey = key
    }

    private func previewHero(_ summary: MetaSummary?) {
        guard let summary else { return }
        heroDebounce?.cancel()
        heroDebounce = Task { @MainActor in
            // MODERN_HERO_FOCUS_DEBOUNCE_MS: fast scrubbing does not churn
            // the backdrop and metadata fetches.
            try? await Task.sleep(for: .milliseconds(450))
            guard !Task.isCancelled else { return }
            showHero(summary)
        }
    }

    private func showHero(_ summary: MetaSummary) {
        heroSummary = summary
        heroPage = enrichment.heroItem(byMerging: presentation.heroPage(for: summary))
        enrichment.enrich(summary)
    }

    /// The hero starts on the first item of the first row, like Android's
    /// initial active row, until something is focused.
    private func seedHeroIfNeeded() {
        guard heroPage == nil else { return }
        if let first = continueWatching.first {
            showHero(first.summary)
        } else if let first = presentation.catalogRows.first?.items.first,
                  let summary = presentation.summary(for: first) {
            showHero(summary)
        } else if let page = presentation.heroes.first, let summary = presentation.summary(for: page) {
            showHero(summary)
        }
    }

    private func applyEnrichment() {
        guard let summary = heroSummary else { return }
        heroPage = enrichment.heroItem(byMerging: presentation.heroPage(for: summary))
    }

    // MARK: Actions

    private func selectProgress(_ item: ContinueWatchingCard) {
        onSelect(item.summary.routedTo(
            videoID: item.videoID,
            season: item.season,
            episode: item.episode
        ))
    }

    private func select(_ item: RailItem) {
        guard let summary = presentation.summary(for: item) else { return }
        onSelect(summary)
    }

    private func statusBanner(_ message: String) -> some View {
        Label(message.tvSafe, systemImage: isOffline ? "wifi.slash" : "exclamationmark.triangle.fill")
            .nuvioTextStyle(.button)
            .padding(.horizontal, 22)
            .padding(.vertical, 14)
            .nuvioAdaptiveSurface(Capsule(), material: .ultraThinMaterial)
            .padding(.leading, ModernHomeMetrics.rowLeading)
            .padding(.trailing, NuvioDesignTokens.Layout.safeHorizontal)
    }

    private func artwork(
        _ source: PosterArtworkSource,
        pixelSize: CGSize,
        cornerRadius: CGFloat
    ) -> AnyView {
        switch source {
        case .url(let url):
            return AnyView(NuvioArtworkView(
                url: url,
                mode: pixelSize.width > 200 ? .backdrop : .poster,
                pixelSize: pixelSize,
                cornerRadius: cornerRadius
            ))
        case .loading:
            return AnyView(NuvioShimmerShape(size: pixelSize, cornerRadius: cornerRadius))
        case .placeholder(let systemName):
            return AnyView(NuvioArtworkView(
                url: nil,
                mode: pixelSize.width > 200 ? .backdrop : .poster,
                pixelSize: pixelSize,
                cornerRadius: cornerRadius,
                placeholderSystemImage: systemName
            ))
        }
    }
}

/// Screen geometry from `ModernHomeContent.kt`, in tvOS points.
struct ModernHomeMetrics {
    static func dp(_ value: CGFloat) -> CGFloat { value * 2 }

    /// `rowHorizontalPadding = 52.dp`.
    static let rowLeading: CGFloat = dp(52)
    /// `MODERN_ROW_HEADER_FOCUS_INSET = 40.dp`.
    static let rowHeaderFocusInset: CGFloat = dp(40)

    let width: CGFloat
    let height: CGFloat
    /// `rowsViewportHeightFraction = 0.52`.
    let rowsHeight: CGFloat
    /// `screenHeight - rowsViewportHeight + rowTitleHeight + 14.dp`.
    let heroHeight: CGFloat
    /// `MODERN_HERO_MEDIA_WIDTH_FRACTION = 0.72`.
    let heroMediaWidth: CGFloat
    /// Media is offset `spacing.huge` past the trailing edge.
    let heroMediaBleed: CGFloat = dp(56)
    /// `MODERN_HERO_TEXT_WIDTH_FRACTION = 0.42`.
    let heroTextWidth: CGFloat

    init(size: CGSize) {
        width = size.width
        height = size.height
        rowsHeight = size.height * 0.52
        let rowTitleHeight = NuvioTypographyStyle.sectionTitle.lineHeight
        heroHeight = min(size.height, size.height - rowsHeight + rowTitleHeight + Self.dp(14))
        heroMediaWidth = size.width * 0.72
        heroTextWidth = size.width * 0.42
    }
}

/// `ModernHeroGradientLayer` (non-full-screen variant).
private struct ModernHeroGradient: View {
    var body: some View {
        GeometryReader { proxy in
            let canvas = NuvioDesignTokens.Colors.canvasBlack
            ZStack(alignment: .topLeading) {
                LinearGradient(
                    stops: [
                        .init(color: canvas, location: 0),
                        .init(color: canvas.opacity(0.86), location: 0.22),
                        .init(color: canvas.opacity(0.56), location: 0.46),
                        .init(color: canvas.opacity(0.16), location: 0.76),
                        .init(color: .clear, location: 1),
                    ],
                    startPoint: .leading,
                    endPoint: .trailing
                )
                .frame(width: proxy.size.width * 0.45)
                LinearGradient(
                    stops: [
                        .init(color: .clear, location: 0),
                        .init(color: canvas.opacity(0.25), location: 0.40),
                        .init(color: canvas.opacity(0.65), location: 0.75),
                        .init(color: canvas, location: 1),
                    ],
                    startPoint: .top,
                    endPoint: .bottom
                )
                .frame(height: proxy.size.height * 0.18)
                .offset(y: proxy.size.height * 0.82)
            }
        }
        .allowsHitTesting(false)
    }
}

/// `HeroTitleContent`: logo (220x100dp) or title, a meta line
/// (type • genre | runtime | year | IMDb), and up to four description lines.
private struct ModernHeroTitleContent: View {
    let page: HeroItem
    let summary: MetaSummary?

    var body: some View {
        VStack(alignment: .leading, spacing: ModernHomeMetrics.dp(8)) {
            ModernHeroLogo(title: page.title, logoURL: page.titleLogoURL)
            metaLine
            if let overview = page.overview?.trimmingCharacters(in: .whitespacesAndNewlines), !overview.isEmpty {
                Text(overview)
                    .nuvioTextStyle(.body)
                    .foregroundStyle(NuvioDesignTokens.Colors.primaryText.opacity(0.92))
                    .lineLimit(4)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private var metaLine: some View {
        let leading = [contentType, page.genres.first].compactMap { $0 }.joined(separator: " • ")
        let trailing = [page.formattedRuntime, page.year].compactMap { $0?.trimmedNonEmpty }
        return HStack(spacing: ModernHomeMetrics.dp(8)) {
            if !leading.isEmpty {
                Text(leading).lineLimit(1)
            }
            ForEach(Array(trailing.enumerated()), id: \.offset) { index, value in
                if index > 0 || !leading.isEmpty { divider }
                Text(value).lineLimit(1)
            }
            if let imdb = page.imdbRating?.trimmedNonEmpty {
                if !leading.isEmpty || !trailing.isEmpty { divider }
                HStack(spacing: 6) {
                    Text("IMDb")
                        .font(.system(size: 15, weight: .heavy))
                        .foregroundStyle(.black)
                        .padding(.horizontal, 5)
                        .background(NuvioDesignTokens.Colors.imdb, in: RoundedRectangle(cornerRadius: 3))
                    Text(imdb)
                }
            }
        }
        .nuvioTextStyle(.metadata)
        .foregroundStyle(NuvioDesignTokens.Colors.secondaryText)
    }

    private var divider: some View {
        Circle()
            .fill(NuvioDesignTokens.Colors.secondaryText.opacity(0.7))
            .frame(width: 5, height: 5)
    }

    private var contentType: String? {
        switch summary?.type.lowercased() {
        case "movie": return "Movie"
        case "series", "tv", "show": return "Series"
        case let other?: return other.capitalized
        case nil: return page.badges.first
        }
    }
}

private struct ModernHeroLogo: View {
    let title: String
    let logoURL: String?
    @State private var logo: UIImage?

    var body: some View {
        Group {
            if let logo {
                Image(uiImage: logo)
                    .resizable()
                    .scaledToFit()
                    .frame(maxWidth: ModernHomeMetrics.dp(220), maxHeight: ModernHomeMetrics.dp(100), alignment: .leading)
                    .frame(height: ModernHomeMetrics.dp(100), alignment: .bottomLeading)
                    .accessibilityLabel(title)
            } else {
                Text(title)
                    .nuvioTextStyle(.display)
                    .foregroundStyle(NuvioDesignTokens.Colors.primaryText)
                    .lineLimit(2)
                    .minimumScaleFactor(0.7)
            }
        }
        .task(id: logoURL) {
            logo = nil
            guard let logoURL, let url = URL(string: logoURL) else { return }
            logo = await ArtworkLoader.shared.image(
                for: url,
                pixelSize: CGSize(width: ModernHomeMetrics.dp(220), height: ModernHomeMetrics.dp(100))
            )
        }
    }
}

extension Notification.Name {
    /// Posted when Home should take focus (e.g. after profile selection).
    static let nuvioFocusHomeContent = Notification.Name("nuvio.tv.focusHomeContent")
    static let nuvioShowProfileGateway = Notification.Name("nuvio.tv.showProfileGateway")
}
