import SwiftUI

/// Android-parity Library composition wired to LibraryStore (Saved),
/// the Cloud placeholder, and connected Trakt/MDBList lists. Watched
/// markers combine finished progress with explicit watched items.
struct LibraryView: View {
    let onSelect: (MetaSummary) -> Void

    @EnvironmentObject private var library: LibraryStore
    @EnvironmentObject private var watchProgress: WatchProgressStore
    @EnvironmentObject private var watchedItems: WatchedItemsStore
    @EnvironmentObject private var trackers: TrackerStore
    @State private var presentation = LibraryPresentation()

    var body: some View {
        LibraryParityView(presentation: $presentation, onSelect: onSelect)
            .onAppear { syncPresentation() }
            .task(id: trackers.connectedProviders) { await trackers.refreshAllLists() }
            .onChange(of: library.items) { _, _ in syncPresentation() }
            .onChange(of: watchProgress.records) { _, _ in syncPresentation() }
            .onChange(of: watchedItems.items) { _, _ in syncPresentation() }
            .onChange(of: trackers.states) { _, _ in syncPresentation() }
            .onChange(of: trackers.lists) { _, _ in syncPresentation() }
            .onChange(of: trackers.listItems) { _, _ in syncPresentation() }
            .onChange(of: trackers.loadingListIDs) { _, _ in syncPresentation() }
            .onChange(of: presentation.viewMode) { _, _ in
                presentation.selectedListKey = nil
                syncPresentation()
            }
            .onChange(of: presentation.selectedListKey) { _, _ in syncPresentation() }
    }

    /// Rebuilds the pure presentation inputs from the stores while keeping
    /// the user's active filter, sort, and query selections.
    private func syncPresentation() {
        let connected = trackers.connectedProviders
        presentation.availableViewModes = [.saved, .cloud] + connected.map(Self.viewMode)
        if let provider = Self.provider(presentation.viewMode), !connected.contains(provider) {
            presentation.viewMode = .saved
        }
        presentation.watchedKeys = Set(
            watchProgress.records
                .filter(\.isCompleted)
                .map { "\($0.contentType.lowercased()):\($0.contentID)" }
        ).union(watchedItems.watchedContentKeys)

        guard let provider = Self.provider(presentation.viewMode) else {
            presentation.listChoices = []
            presentation.isLoadingList = false
            presentation.items = library.items
            return
        }
        let lists = trackers.lists[provider] ?? []
        presentation.listChoices = lists.map { LibraryFilterChoice(id: $0.id, label: $0.title) }
        let selectedID = presentation.selectedListKey ?? lists.first?.id
        guard let list = lists.first(where: { $0.id == selectedID }) else {
            presentation.items = []
            presentation.isLoadingList = lists.isEmpty
            return
        }
        presentation.items = trackers.listItems[list.id] ?? []
        presentation.isLoadingList = trackers.listItems[list.id] == nil
        if trackers.listItems[list.id] == nil {
            Task { await trackers.loadItems(list) }
        }
    }

    private static func viewMode(_ provider: TrackerProvider) -> LibraryViewMode {
        provider == .trakt ? .trakt : .mdblist
    }

    private static func provider(_ mode: LibraryViewMode) -> TrackerProvider? {
        switch mode {
        case .trakt: return .trakt
        case .mdblist: return .mdblist
        case .saved, .cloud: return nil
        }
    }
}
