import SwiftUI

struct SettingsHomeSection: View {
    @ObservedObject var auth: AuthStore
    @ObservedObject var profiles: TVProfileStore
    @ObservedObject var preferences: HomePreferencesStore
    @ObservedObject var addons: AddonStore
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
                ForEach(orderedItems, id: \.key) { item in
                    sectionRow(item)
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

    private var orderedItems: [HomeCatalogPreference] {
        preferences.value.items.sorted { $0.order < $1.order }
    }

    private func sectionRow(_ item: HomeCatalogPreference) -> some View {
        HStack(spacing: 14) {
            Toggle(isOn: binding(
                get: { preferences.value.preference(for: item.key)?.enabled ?? true },
                set: { preferences.setEnabled(key: item.key, enabled: $0) }
            )) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(item.customTitle.trimmedNonEmpty ?? itemName(item.key))
                        .lineLimit(1)
                    if let detail = itemDetail(item.key) {
                        Text(detail)
                            .nuvioTextStyle(.metadata)
                            .foregroundStyle(NuvioDesignTokens.Colors.secondaryText)
                            .lineLimit(1)
                    }
                }
            }
            NuvioButton(title: "", symbol: "arrow.up") {
                move(item.key, direction: -1)
            }
            .frame(width: 96)
            .accessibilityLabel("Move up")
            .focused(focus, equals: .homeItem(item.key, -1))
            .disabled(item.key == orderedItems.first?.key)
            NuvioButton(title: "", symbol: "arrow.down") {
                move(item.key, direction: 1)
            }
            .frame(width: 96)
            .accessibilityLabel("Move down")
            .focused(focus, equals: .homeItem(item.key, 1))
            .disabled(item.key == orderedItems.last?.key)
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

    /// Keys are "addonID:type:catalogID" (or "collection_<id>"); resolve
    /// the catalog's real name from the installed manifests.
    private func itemName(_ key: String) -> String {
        if key.hasPrefix("collection_") { return "Collection" }
        if let (addon, catalog) = resolve(key) {
            return catalog?.name.trimmedNonEmpty ?? addon.name
        }
        return key.split(separator: ":").last.map(String.init) ?? "Catalog"
    }

    private func itemDetail(_ key: String) -> String? {
        guard let (addon, _) = resolve(key) else { return nil }
        let parts = key.split(separator: ":", omittingEmptySubsequences: false).map(String.init)
        let type = parts.count >= 3 ? parts[parts.count - 2].capitalized : nil
        return [type, addon.name].compactMap { $0 }.joined(separator: " · ")
    }

    private func resolve(_ key: String) -> (HomeAddon, AddonCatalog?)? {
        let parts = key.split(separator: ":", omittingEmptySubsequences: false).map(String.init)
        guard parts.count >= 3 else { return nil }
        let catalogID = parts[parts.count - 1]
        let type = parts[parts.count - 2]
        let addonID = parts[0..<(parts.count - 2)].joined(separator: ":")
        guard let addon = addons.homeAddons.first(where: { $0.manifest.id == addonID }) else { return nil }
        let catalog = addon.manifest.catalogs.first { $0.id == catalogID && $0.type == type }
        return (addon, catalog)
    }
}
