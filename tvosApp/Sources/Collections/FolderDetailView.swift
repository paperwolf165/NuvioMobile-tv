import SwiftUI

/// Android `FolderDetailScreen` (TABBED_GRID): one header line with the
/// folder cover, title and a tab row ("All" + one tab per source, each with
/// its type), and a poster grid for the selected tab. Tabs switch on focus;
/// the grid pages in more items as focus nears the end.
struct FolderDetailView: View {
    let collection: TVCollection
    let folder: TVCollectionFolder
    let onSelect: (MetaSummary) -> Void

    @EnvironmentObject private var addons: AddonStore
    @EnvironmentObject private var collections: CollectionStore
    @EnvironmentObject private var watchedItems: WatchedItemsStore
    @StateObject private var store = FolderDetailStore()
    @State private var selectedTab = 0
    @FocusState private var focusedTab: Int?

    private static func dp(_ value: CGFloat) -> CGFloat { value * 2 }
    /// Android grid card: posterCardWidthDp (126) x 1.5.
    private static let cardWidth = dp(126)
    private static let cardHeight = dp(189)

    var body: some View {
        VStack(alignment: .leading, spacing: Self.dp(12)) {
            header
            content
        }
        .padding(.top, Self.dp(24))
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        // Android pads the folder 48dp from the screen edge, not the TV safe area.
        .ignoresSafeArea(edges: .horizontal)
        .background(NuvioDesignTokens.Colors.canvas.ignoresSafeArea())
        .task(id: folder.id) {
            await store.load(
                folder: folder,
                descriptors: collections.descriptors(for: folder, addons: addons.homeAddons),
                unresolved: unresolvedMessage
            )
        }
        .onChange(of: focusedTab) { _, tab in
            if let tab { selectedTab = tab }
        }
    }

    // MARK: Header

    private var header: some View {
        HStack(spacing: Self.dp(12)) {
            cover
            Text(folder.title.tvSafe)
                .font(.system(size: 48, weight: .semibold))
                .foregroundStyle(.white)
                .lineLimit(1)
                .frame(maxWidth: Self.dp(300), alignment: .leading)
            if store.tabs.count > 1 {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: Self.dp(4)) {
                        ForEach(Array(store.tabs.enumerated()), id: \.offset) { index, tab in
                            Button {
                                selectedTab = index
                            } label: {
                                FolderTabLabel(tab: tab, isSelected: selectedTab == index)
                            }
                            .buttonStyle(FolderPlainButtonStyle())
                            .focused($focusedTab, equals: index)
                        }
                    }
                    .padding(.vertical, 8)
                }
                .scrollClipDisabled()
                .focusSection()
            }
        }
        .padding(.horizontal, Self.dp(48))
        .padding(.vertical, Self.dp(8))
    }

    @ViewBuilder
    private var cover: some View {
        if let url = folder.coverImageUrl?.trimmedNonEmpty {
            let shape = folder.tileShape.lowercased()
            let size: CGSize = shape.contains("land") || shape == "wide"
                ? CGSize(width: Self.dp(64), height: Self.dp(36))
                : shape == "square" ? CGSize(width: Self.dp(48), height: Self.dp(48))
                : CGSize(width: Self.dp(32), height: Self.dp(48))
            NuvioArtworkView(urlString: url, mode: .backdrop, pixelSize: size, cornerRadius: Self.dp(8))
                .frame(width: size.width, height: size.height)
        }
    }

    // MARK: Content

    @ViewBuilder
    private var content: some View {
        if store.tabs.isEmpty {
            if store.isLoading {
                ProgressView().controlSize(.large).frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                NuvioUnavailableView(
                    title: store.message ?? "This folder is empty",
                    symbol: "folder",
                    message: "Choose another folder or try again later."
                )
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        } else {
            let tab = store.tabs[min(selectedTab, store.tabs.count - 1)]
            ScrollView {
                LazyVGrid(
                    columns: [GridItem(.adaptive(minimum: Self.cardWidth, maximum: Self.cardWidth), spacing: Self.dp(14), alignment: .top)],
                    alignment: .leading,
                    spacing: Self.dp(18)
                ) {
                    ForEach(Array(tab.items.enumerated()), id: \.element.id) { index, item in
                        FolderPosterCard(
                            item: item,
                            width: Self.cardWidth,
                            height: Self.cardHeight,
                            isWatched: watchedItems.watchedContentKeys.contains("\(item.type.lowercased()):\(item.id)")
                        ) { onSelect(item) }
                        .onAppear {
                            if index >= tab.items.count - 6 {
                                Task { await store.loadMore(tabIndex: min(selectedTab, store.tabs.count - 1)) }
                            }
                        }
                    }
                }
                .padding(.horizontal, Self.dp(48))
                .padding(.vertical, Self.dp(16))
            }
            .id(tab.id)
            .focusSection()
        }
    }

    private var unresolvedMessage: String? {
        let missing = Set(folder.sources.filter { $0.provider.lowercased() == "addon" }.compactMap(\.addonId))
            .filter { id in !addons.homeAddons.contains { $0.manifest.id == id } }
        if !missing.isEmpty {
            return "Install the addon\(missing.count == 1 ? "" : "s") this folder uses: \(missing.sorted().joined(separator: ", "))"
        }
        if folder.sources.contains(where: { $0.provider.lowercased() == "trakt" }) {
            return "Trakt list folders are not supported on Apple TV yet."
        }
        return nil
    }
}

struct FolderTab: Identifiable, Equatable {
    let id: String
    let label: String
    let typeLabel: String
    var items: [MetaSummary]
    var listing: CatalogListing?
    var isAll: Bool { id == "all" }
}

@MainActor
final class FolderDetailStore: ObservableObject {
    @Published private(set) var tabs: [FolderTab] = []
    @Published private(set) var isLoading = false
    @Published private(set) var message: String?

    private let repository: CatalogRepository
    private var loadingMore: Set<Int> = []

    init(repository: CatalogRepository = .shared) {
        self.repository = repository
    }

    func load(folder: TVCollectionFolder, descriptors: [CatalogDescriptor], unresolved: String?) async {
        isLoading = true
        defer { isLoading = false }
        tabs = []
        message = nil
        var sourceTabs: [FolderTab] = []
        var errors: [String] = []
        await withTaskGroup(of: (Int, FolderTab?).self) { group in
            for (index, descriptor) in descriptors.enumerated() {
                group.addTask { [repository] in
                    guard let page = try? await repository.firstPage(of: descriptor) else { return (index, nil) }
                    let listing = CatalogListing(descriptor: descriptor, items: page.items, nextSkip: page.nextSkip)
                    return (index, FolderTab(
                        id: descriptor.id,
                        label: descriptor.catalogName,
                        typeLabel: Self.typeLabel(descriptor.type),
                        items: page.items,
                        listing: listing
                    ))
                }
            }
            var results: [(Int, FolderTab)] = []
            for await (index, tab) in group { if let tab, !tab.items.isEmpty { results.append((index, tab)) } }
            sourceTabs = results.sorted { $0.0 < $1.0 }.map(\.1)
        }
        for source in folder.sources where source.provider.lowercased() == "tmdb" {
            do {
                let items = try await TMDBCollectionService().items(for: source)
                guard !items.isEmpty else { continue }
                let type = (source.mediaType ?? "movie").lowercased() == "tv" ? "series" : "movie"
                sourceTabs.append(FolderTab(
                    id: "tmdb:\(source.tmdbSourceType ?? ""):\(source.tmdbId ?? 0):\(source.title ?? "")",
                    label: source.title?.trimmedNonEmpty ?? "TMDB",
                    typeLabel: Self.typeLabel(type),
                    items: items,
                    listing: nil
                ))
            } catch {
                errors.append(error.userMessage)
            }
        }
        guard !sourceTabs.isEmpty else {
            message = errors.first ?? unresolved ?? (folder.sources.isEmpty ? "This folder has no sources" : "This folder has no available titles")
            return
        }
        // Android adds a combined "All" tab when there is more than one source.
        if sourceTabs.count > 1 {
            sourceTabs.insert(FolderTab(
                id: "all",
                label: "All",
                typeLabel: "Combined",
                items: Self.interleave(sourceTabs.map(\.items)),
                listing: nil
            ), at: 0)
        }
        tabs = sourceTabs
    }

    func loadMore(tabIndex: Int) async {
        guard tabs.indices.contains(tabIndex), !loadingMore.contains(tabIndex),
              let listing = tabs[tabIndex].listing, listing.nextSkip != nil else { return }
        loadingMore.insert(tabIndex)
        defer { loadingMore.remove(tabIndex) }
        guard let page = try? await repository.nextPage(of: listing), tabs.indices.contains(tabIndex) else { return }
        var tab = tabs[tabIndex]
        let known = Set(tab.items.map { "\($0.type):\($0.id)" })
        tab.items += page.items.filter { !known.contains("\($0.type):\($0.id)") }
        tab.listing?.items = tab.items
        tab.listing?.nextSkip = page.nextSkip
        tabs[tabIndex] = tab
    }

    nonisolated private static func typeLabel(_ type: String) -> String {
        switch type.lowercased() {
        case "movie": return "Movie"
        case "series", "tv": return "Series"
        default: return type
        }
    }

    nonisolated private static func interleave(_ lists: [[MetaSummary]]) -> [MetaSummary] {
        var result: [MetaSummary] = []
        var seen = Set<String>()
        for round in 0..<(lists.map(\.count).max() ?? 0) {
            for list in lists where round < list.count {
                let item = list[round]
                if seen.insert("\(item.type):\(item.id)").inserted { result.append(item) }
            }
        }
        return result
    }
}

private struct FolderTabLabel: View {
    let tab: FolderTab
    let isSelected: Bool
    @Environment(\.isFocused) private var isFocused

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(tab.label.tvSafe)
                .font(.system(size: 26, weight: .semibold))
                .lineLimit(1)
            Text(tab.typeLabel)
                .font(.system(size: 20, weight: .medium))
                .opacity(0.7)
                .lineLimit(1)
        }
        .foregroundStyle(isFocused ? Color.black : (isSelected ? Color.white : NuvioDesignTokens.Colors.secondaryText))
        .padding(.horizontal, 32)
        .padding(.vertical, 14)
        .background(
            Capsule().fill(isFocused ? Color.white : (isSelected ? NuvioDesignTokens.Colors.elevatedSecondary : .clear))
        )
        .animation(.easeOut(duration: 0.15), value: isFocused)
    }
}

/// Grid poster: artwork with the focus ring on the artwork only, title and
/// year below (Android poster labels).
private struct FolderPosterCard: View {
    let item: MetaSummary
    let width: CGFloat
    let height: CGFloat
    let isWatched: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            VStack(alignment: .leading, spacing: 8) {
                NuvioArtworkView(urlString: item.poster ?? item.background, mode: .poster, pixelSize: CGSize(width: width, height: height), cornerRadius: 24)
                    .frame(width: width, height: height)
                    .overlay(alignment: .topTrailing) {
                        if isWatched {
                            Image(systemName: "checkmark")
                                .font(.system(size: 18, weight: .bold))
                                .foregroundStyle(.black)
                                .frame(width: 34, height: 34)
                                .background(.white, in: Circle())
                                .padding(10)
                        }
                    }
                    .overlay(DetailsFocusRing(shape: RoundedRectangle(cornerRadius: 24, style: .continuous)))
                VStack(alignment: .leading, spacing: 2) {
                    Text(item.name.tvSafe)
                        .nuvioTextStyle(.cardTitle)
                        .foregroundStyle(.white)
                        .lineLimit(1)
                    if let year = item.releaseInfo?.trimmedNonEmpty {
                        Text(year)
                            .nuvioTextStyle(.metadata)
                            .foregroundStyle(NuvioDesignTokens.Colors.secondaryText)
                            .lineLimit(1)
                    }
                }
                .frame(width: width, alignment: .leading)
            }
        }
        .buttonStyle(DetailsPosterCardButtonStyle())
        .accessibilityLabel(item.name)
    }
}

private struct FolderPlainButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label.opacity(configuration.isPressed ? 0.85 : 1)
    }
}
