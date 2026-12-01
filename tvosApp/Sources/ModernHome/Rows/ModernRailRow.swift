import SwiftUI

public struct ModernRailRow: View {
    public let section: RailSection
    var claimsInitialFocus = false
    public let artworkProvider: PosterArtworkProvider
    public let onSelect: (RailItem) -> Void
    public let onFocus: (RailItem) -> Void
    public let onOpen: (() -> Void)?
    public let onPrefetch: (String) -> Void

    @StateObject private var prefetchTrigger: RailPrefetchTrigger
    @FocusState private var focusedItemID: String?

    public init(
        section: RailSection,
        claimsInitialFocus: Bool = false,
        artworkProvider: @escaping PosterArtworkProvider,
        onSelect: @escaping (RailItem) -> Void,
        onFocus: @escaping (RailItem) -> Void = { _ in },
        onOpen: (() -> Void)? = nil,
        onPrefetch: @escaping (String) -> Void = { _ in }
    ) {
        self.section = section
        self.claimsInitialFocus = claimsInitialFocus
        self.artworkProvider = artworkProvider
        self.onSelect = onSelect
        self.onFocus = onFocus
        self.onOpen = onOpen
        self.onPrefetch = onPrefetch
        _prefetchTrigger = StateObject(
            wrappedValue: RailPrefetchTrigger {
                onPrefetch(section.id)
            }
        )
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: ModernHomeMetrics.dp(7)) {
            // Android Modern rows have a plain title header; the catalog is
            // reachable from a trailing tile so Down always lands on posters.
            Text(section.title)
                .nuvioTextStyle(.sectionTitle)
                .foregroundStyle(.white)
                .lineLimit(1)
                .padding(.leading, ModernHomeMetrics.rowLeading)
                .padding(.trailing, ModernHomeRowTokens.screenHorizontalMargin)

            ScrollView(.horizontal, showsIndicators: false) {
                LazyHStack(alignment: .top, spacing: ModernHomeRowTokens.itemGap) {
                    ForEach(Array(section.items.enumerated()), id: \.element.id) { index, item in
                        card(item, at: index)
                    }

                    if let onOpen, !section.items.isEmpty {
                        SeeAllTile(title: section.title, action: onOpen)
                    }

                    if section.isLoading {
                        ProgressView()
                            .controlSize(.large)
                            .frame(
                                width: ModernHomeRowTokens.posterWidth,
                                height: ModernHomeRowTokens.posterHeight
                            )
                            .accessibilityLabel("Loading more \(section.title)")
                    }
                }
                .padding(.leading, ModernHomeMetrics.rowLeading)
                .padding(.trailing, ModernHomeRowTokens.screenHorizontalMargin)
                .padding(.vertical, ModernHomeRowTokens.softBlur)
            }
            .scrollClipDisabled()
        }
        .focusSection()
        .onAppear {
            prefetchTrigger.updateAction { onPrefetch(section.id) }
        }
        .onChange(of: section.id) { _, newSectionID in
            prefetchTrigger.reset()
            prefetchTrigger.updateAction { onPrefetch(newSectionID) }
        }
        .onReceive(NotificationCenter.default.publisher(for: .nuvioFocusHomeContent)) { _ in
            if claimsInitialFocus { focusedItemID = section.items.first?.id }
        }
        .onChange(of: focusedItemID) { _, newItemID in
            if let newItemID,
               let index = section.items.firstIndex(where: { $0.id == newItemID }) {
                observePrefetch(at: index)
                onFocus(section.items[index])
            }
        }
    }

    private func card(_ item: RailItem, at index: Int) -> some View {
        PosterCardView(
            title: item.title,
            year: item.year,
            artwork: item.posterArtwork,
            status: item.status,
            showsLabel: true,
            isExpanded: false,
            expansion: nil,
            artworkProvider: artworkProvider,
            onSelect: { onSelect(item) }
        )
        .focused($focusedItemID, equals: item.id)
        .onAppear {
            observePrefetch(at: index)
        }
    }

    private func observePrefetch(at index: Int) {
        prefetchTrigger.observe(
            index: index,
            itemCount: section.items.count,
            hasMore: section.hasMore,
            isLoading: section.isLoading
        )
    }
}

/// Trailing "See All" card, poster-sized so the row keeps one rhythm.
private struct SeeAllTile: View {
    let title: String
    let action: () -> Void

    var body: some View {
        Button(action: action) { SeeAllTileLabel() }
            .buttonStyle(PosterCardButtonStyle())
            .accessibilityLabel("See all \(title)")
    }
}

private struct SeeAllTileLabel: View {
    @Environment(\.isFocused) private var isFocused

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: ModernHomeRowTokens.posterCornerRadius, style: .continuous)
        VStack(spacing: 14) {
            Image(systemName: "square.grid.2x2")
                .font(.system(size: 40, weight: .semibold))
            Text("See All")
                .nuvioTextStyle(.cardTitle)
        }
        .foregroundStyle(.white)
        .frame(width: ModernHomeRowTokens.posterWidth, height: ModernHomeRowTokens.posterHeight)
        .background(ModernHomeRowTokens.elevated, in: shape)
        .overlay {
            shape.stroke(.white, lineWidth: ModernHomeRowTokens.focusRingWidth).opacity(isFocused ? 1 : 0)
        }
    }
}
