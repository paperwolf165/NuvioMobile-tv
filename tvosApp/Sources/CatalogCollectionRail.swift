import SwiftUI

/// A synced collection on Home: header plus its folder tiles. Selecting a
/// folder opens that folder (Android `CollectionRowSection` -> FolderDetail).
struct CatalogCollectionRail: View {
    let collection: TVCollection
    var leadingInset: CGFloat = 48
    var claimsInitialFocus = false
    let onOpen: () -> Void
    var onOpenFolder: ((TVCollectionFolder) -> Void)? = nil
    var onFocus: () -> Void = {}

    @FocusState private var focusedFolderID: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text(collection.title.tvSafe)
                .nuvioTextStyle(.sectionTitle)
                .foregroundStyle(.white)
                .lineLimit(1)
                .padding(.leading, leadingInset)
            ScrollView(.horizontal, showsIndicators: false) {
                LazyHStack(alignment: .top, spacing: 26) {
                    ForEach(collection.folders) { folder in
                        FolderButton(folder: folder, count: nil) {
                            if let onOpenFolder { onOpenFolder(folder) } else { onOpen() }
                        }
                        .focused($focusedFolderID, equals: folder.id)
                    }
                }
                .padding(.leading, leadingInset)
                .padding(.trailing, 48)
                .padding(.vertical, 18)
            }
            .scrollClipDisabled()
        }
        .focusSection()
        .onReceive(NotificationCenter.default.publisher(for: .nuvioFocusHomeContent)) { _ in
            if claimsInitialFocus { focusedFolderID = collection.folders.first?.id }
        }
        .onChange(of: focusedFolderID) { _, id in
            if id != nil { onFocus() }
        }
    }
}
