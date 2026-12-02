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
        SettingsWorkspaceContainer {
            VStack(alignment: .leading, spacing: SettingsDesignMetrics.sectionSpacing) {
                SettingsSectionCard(title: "Home", subtitle: "What Home shows above and inside its rows") {
                    SettingsBoolToggleRow(
                        icon: "rectangle.inset.filled",
                        title: "Show featured hero",
                        isOn: preferences.value.heroEnabled,
                        onToggle: { set(preferences.setHeroEnabled, $0) }
                    )
                    .focused(focus, equals: .hero)
                    SettingsBoolToggleRow(
                        icon: "tag",
                        title: "Show catalog media type",
                        subtitle: "Label rows as Movie or Series",
                        isOn: preferences.value.showCatalogType,
                        onToggle: { set(preferences.setShowCatalogType, $0) }
                    )
                    .focused(focus, equals: .catalogType)
                    SettingsBoolToggleRow(
                        icon: "calendar.badge.clock",
                        title: "Hide unreleased content",
                        isOn: preferences.value.hideUnreleasedContent,
                        onToggle: { set(preferences.setHideUnreleasedContent, $0) }
                    )
                    .focused(focus, equals: .unreleased)
                }
                let rows = sectionRows()
                SettingsSectionCard(title: "Home Sections", subtitle: "Turn sections on or off and set their order on Home") {
                    LazyVStack(alignment: .leading, spacing: NuvioDesignTokens.Spacing.xs) {
                        ForEach(rows) { row in
                            sectionRow(row, isFirst: row.key == rows.first?.key, isLast: row.key == rows.last?.key)
                        }
                    }
                    SettingsPlainRow(
                        icon: "plus.rectangle.on.rectangle",
                        title: "New Collection",
                        subtitle: "Group catalogs into folders on Home",
                        showsChevron: true,
                        action: { showsNewCollection = true }
                    )
                }
            }
        }
        .sheet(isPresented: $showsNewCollection) {
            CollectionEditingSheet(existing: nil)
        }
    }

    private func set(_ apply: (Bool) -> Void, _ value: Bool) {
        apply(value)
        push()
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
        HStack(spacing: NuvioDesignTokens.Spacing.sm) {
            SettingsBoolToggleRow(
                icon: row.key.hasPrefix("collection_") ? "folder" : "rectangle.stack",
                title: row.title,
                subtitle: row.detail,
                isOn: row.enabled,
                onToggle: { set({ preferences.setEnabled(key: row.key, enabled: $0) }, $0) }
            )
            SettingsRowIconButton(symbol: "arrow.up", label: "Move \(row.title) up", isEnabled: !isFirst) {
                move(row.key, direction: -1)
            }
            .focused(focus, equals: .homeItem(row.key, -1))
            SettingsRowIconButton(symbol: "arrow.down", label: "Move \(row.title) down", isEnabled: !isLast) {
                move(row.key, direction: 1)
            }
            .focused(focus, equals: .homeItem(row.key, 1))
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
