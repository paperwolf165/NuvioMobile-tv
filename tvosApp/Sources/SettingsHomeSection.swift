import SwiftUI

struct SettingsHomeSection: View {
    @ObservedObject var auth: AuthStore
    @ObservedObject var profiles: TVProfileStore
    @ObservedObject var preferences: HomePreferencesStore
    @ObservedObject var addons: AddonStore
    @EnvironmentObject private var collections: CollectionStore

    /// One Home section row, resolved once per render (resolving per row,
    /// and re-deriving the ordered list for every row's first/last check,
    /// froze the page for ~10s with a large AIOMetadata catalog list).
    private struct SectionRow: Identifiable {
        let key: String
        let title: String
        let detail: String?
        let enabled: Bool
        var id: String { key }
    }
    var focus: FocusState<SettingsView.Action?>.Binding
    @State private var showsNewCollection = false

    var body: some View {
        NuvioPanel {
            VStack(alignment: .leading, spacing: 20) {
                Toggle("Show featured hero", isOn: binding(
                    get: { preferences.value.heroEnabled },
                    set: preferences.setHeroEnabled
                ))
                .focused(focus, equals: .hero)
                Toggle("Show catalog media type", isOn: binding(
                    get: { preferences.value.showCatalogType },
                    set: preferences.setShowCatalogType
                ))
                .focused(focus, equals: .catalogType)
                Toggle("Hide unreleased content", isOn: binding(
                    get: { preferences.value.hideUnreleasedContent },
                    set: preferences.setHideUnreleasedContent
                ))
                .focused(focus, equals: .unreleased)
                Divider()
                Text("Home Sections")
                    .nuvioTextStyle(.sectionTitle)
                Text("Turn sections on or off and set their order on Home.")
                    .nuvioTextStyle(.metadata)
                    .foregroundStyle(NuvioDesignTokens.Colors.secondaryText)
                let rows = sectionRows()
                LazyVStack(alignment: .leading, spacing: 20) {
                    ForEach(rows) { row in
                        sectionRow(row, isFirst: row.key == rows.first?.key, isLast: row.key == rows.last?.key)
                    }
                }
                NuvioButton(
                    title: "New Collection",
                    symbol: "plus.rectangle.on.rectangle",
                    action: { showsNewCollection = true }
                )
                .frame(width: 320)
            }
        }
        .sheet(isPresented: $showsNewCollection) {
            CollectionEditingSheet(existing: nil)
        }
    }

    /// Android lists only sections it can show: collections and catalogs of
    /// installed addons (stale keys from removed addons stay in the synced
    /// order but are not listed).
    private func sectionRows() -> [SectionRow] {
        let addonsByID = Dictionary(
            addons.homeAddons.map { ($0.manifest.id, $0) },
            uniquingKeysWith: { first, _ in first }
        )
        let collectionTitles = Dictionary(
            collections.collections.map { ($0.id, $0.title) },
            uniquingKeysWith: { first, _ in first }
        )
        return preferences.value.items
            .sorted { $0.order < $1.order }
            .compactMap { item -> SectionRow? in
                let custom = item.customTitle.trimmedNonEmpty
                if item.key.hasPrefix("collection_") {
                    let id = String(item.key.dropFirst("collection_".count))
                    return SectionRow(
                        key: item.key,
                        title: custom ?? collectionTitles[id] ?? "Collection",
                        detail: nil,
                        enabled: item.enabled
                    )
                }
                // Keys are "addonID:type:catalogID"; addon IDs may contain ":".
                let parts = item.key.split(separator: ":", omittingEmptySubsequences: false).map(String.init)
                guard parts.count >= 3 else { return nil }
                let catalogID = parts[parts.count - 1]
                let type = parts[parts.count - 2]
                let addonID = parts[0..<(parts.count - 2)].joined(separator: ":")
                guard let addon = addonsByID[addonID] else { return nil }
                let catalog = addon.manifest.catalogs.first { $0.id == catalogID && $0.type == type }
                return SectionRow(
                    key: item.key,
                    title: custom ?? catalog?.name.trimmedNonEmpty ?? addon.name,
                    detail: [type.capitalized, addon.name].joined(separator: " · "),
                    enabled: item.enabled
                )
            }
    }

    private func sectionRow(_ row: SectionRow, isFirst: Bool, isLast: Bool) -> some View {
        HStack(spacing: 14) {
            Toggle(isOn: binding(
                get: { row.enabled },
                set: { preferences.setEnabled(key: row.key, enabled: $0) }
            )) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(row.title)
                        .lineLimit(1)
                    if let detail = row.detail {
                        Text(detail)
                            .nuvioTextStyle(.metadata)
                            .foregroundStyle(NuvioDesignTokens.Colors.secondaryText)
                            .lineLimit(1)
                    }
                }
            }
            NuvioButton(title: "", symbol: "arrow.up") {
                move(row.key, direction: -1)
            }
            .frame(width: 96)
            .accessibilityLabel("Move up")
            .focused(focus, equals: .homeItem(row.key, -1))
            .disabled(isFirst)
            NuvioButton(title: "", symbol: "arrow.down") {
                move(row.key, direction: 1)
            }
            .frame(width: 96)
            .accessibilityLabel("Move down")
            .focused(focus, equals: .homeItem(row.key, 1))
            .disabled(isLast)
        }
    }

    private func binding(get: @escaping () -> Bool, set: @escaping (Bool) -> Void) -> Binding<Bool> {
        Binding(get: get) { value in
            set(value)
            push()
        }
    }

    private func move(_ key: String, direction: Int) {
        preferences.move(key: key, direction: direction)
        push()
    }

    private func push() {
        preferences.schedulePush(auth: auth, profileID: profiles.activeProfileID)
    }
}
