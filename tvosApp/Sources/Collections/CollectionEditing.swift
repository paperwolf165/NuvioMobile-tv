import Foundation
import SwiftUI

// MARK: - Collection push (Android CollectionSyncService.pushToRemote)

extension NuvioAccountService {
    /// `sync_push_collections`: replaces the profile's collections with the
    /// given list, serializing to the same camelCase shape the pull decodes.
    func pushCollections(
        _ collections: [TVCollection],
        preserving pulledJSON: Data? = nil,
        profileID: Int,
        accessToken: String
    ) async throws {
        let pulled = pulledJSON.flatMap { try? JSONSerialization.jsonObject(with: $0) as? [[String: Any]] } ?? []
        let pulledByID = Dictionary(
            pulled.compactMap { item -> (String, [String: Any])? in
                guard let id = item["id"] as? String else { return nil }
                return (id, item)
            },
            uniquingKeysWith: { first, _ in first }
        )
        try await requestVoid(
            path: "/rest/v1/rpc/sync_push_collections",
            jsonBody: [
                "p_profile_id": profileID,
                "p_collections_json": collections.map { Self.collectionJSON($0, base: pulledByID[$0.id] ?? [:]) },
                "p_origin_client_id": TVSyncClientIdentity.current(),
            ],
            accessToken: accessToken
        )
    }

    /// Starts from the pulled JSON for this collection (if any) and only
    /// overwrites the fields the Apple TV edits.
    private static func collectionJSON(_ collection: TVCollection, base: [String: Any]) -> [String: Any] {
        var json = base
        json["id"] = collection.id
        json["title"] = collection.title
        json["pinToTop"] = collection.pinToTop
        let baseFolders = (base["folders"] as? [[String: Any]]) ?? []
        let baseFoldersByID = Dictionary(
            baseFolders.compactMap { folder -> (String, [String: Any])? in
                guard let id = folder["id"] as? String else { return nil }
                return (id, folder)
            },
            uniquingKeysWith: { first, _ in first }
        )
        json["folders"] = collection.folders.map { folderJSON($0, base: baseFoldersByID[$0.id] ?? [:]) }
        if let backdrop = collection.backdropImageUrl {
            json["backdropImageUrl"] = backdrop
        }
        return json
    }

    private static func folderJSON(_ folder: TVCollectionFolder, base: [String: Any]) -> [String: Any] {
        var json = base
        json["id"] = folder.id
        json["title"] = folder.title
        json["tileShape"] = folder.tileShape
        json["hideTitle"] = folder.hideTitle
        let baseSources = (base["sources"] as? [[String: Any]]) ?? (base["catalogSources"] as? [[String: Any]]) ?? []
        json["sources"] = folder.sources.map { source in
            // Keep the pulled entry (filters and any newer fields) for a
            // source that is still the same source.
            let match = baseSources.first { sameSource($0, source) } ?? [:]
            return sourceJSON(source, base: match)
        }
        json["catalogSources"] = nil
        if let cover = folder.coverImageUrl {
            json["coverImageUrl"] = cover
        }
        return json
    }

    private static func sameSource(_ raw: [String: Any], _ source: TVCollectionSource) -> Bool {
        let provider = ((raw["provider"] as? String) ?? "addon").lowercased()
        guard provider == source.provider.lowercased() else { return false }
        switch provider {
        case "tmdb":
            return (raw["tmdbSourceType"] as? String) == source.tmdbSourceType
                && (raw["tmdbId"] as? NSNumber)?.intValue == source.tmdbId
                && (raw["title"] as? String) == source.title
        case "trakt":
            return (raw["traktListId"] as? NSNumber)?.int64Value == source.traktListId
        default:
            return (raw["addonId"] as? String) == source.addonId
                && (raw["type"] as? String) == source.type
                && (raw["catalogId"] as? String) == source.catalogId
                && (raw["genre"] as? String) == source.genre
        }
    }

    private static func sourceJSON(_ source: TVCollectionSource, base: [String: Any]) -> [String: Any] {
        var json = base
        json["provider"] = source.provider
        json["addonId"] = source.addonId as Any?
        json["type"] = source.type as Any?
        json["catalogId"] = source.catalogId as Any?
        json["genre"] = source.genre as Any?
        json["title"] = source.title as Any?
        json["tmdbSourceType"] = source.tmdbSourceType as Any?
        json["tmdbId"] = source.tmdbId as Any?
        json["traktListId"] = source.traktListId as Any?
        json["mediaType"] = source.mediaType as Any?
        json["sortBy"] = source.sortBy as Any?
        json["sortHow"] = source.sortHow as Any?
        // `as Any?` stores NSNull for nil, which would erase a pulled value
        // the Apple TV never had; drop explicit nulls the base did not have.
        for (key, value) in json where value is NSNull && base[key] != nil {
            json[key] = base[key]
        }
        return json
    }
}

extension NuvioAccountService {
    /// Pulls collections plus their exact JSON so pushes can preserve it.
    func collectionsSnapshot(accessToken: String, profileID: Int) async throws -> (collections: [TVCollection], raw: Data?) {
        var request = URLRequest(url: endpointURL(path: "/rest/v1/rpc/sync_pull_collections"))
        request.httpMethod = "POST"
        addHeaders(to: &request, accessToken: accessToken)
        request.httpBody = try JSONSerialization.data(withJSONObject: ["p_profile_id": profileID])
        let (data, response) = try await URLSession.shared.data(for: request)
        guard let http = response as? HTTPURLResponse else { throw AccountServiceError.invalidResponse }
        guard (200..<300).contains(http.statusCode) else {
            throw AccountServiceError.http(status: http.statusCode, message: nil)
        }
#if DEBUG
        let preview = String(decoding: data.prefix(600), as: UTF8.self)
        AppLog.sync.notice("collections.raw bytes=\(data.count) head=\(preview, privacy: .private)")
#endif
        let rows = try JSONDecoder().decode([CollectionSyncBlob].self, from: data)
        let rawRows = try? JSONSerialization.jsonObject(with: data) as? [[String: Any]]
        let rawCollections = rawRows?.first?["collections_json"]
        let raw = rawCollections.flatMap { try? JSONSerialization.data(withJSONObject: $0) }
        return (rows.first?.collections ?? [], raw)
    }
}

// MARK: - Editor hosting

/// Hosts the parity collection editor against `CollectionStore`: saving
/// maps the editor state onto `TVCollection` and pushes the list.
struct CollectionEditingSheet: View {
    @EnvironmentObject private var collectionStore: CollectionStore
    @EnvironmentObject private var auth: AuthStore
    @EnvironmentObject private var profiles: TVProfileStore
    @EnvironmentObject private var addons: AddonStore
    @Environment(\.dismiss) private var dismiss

    let existing: TVCollection?
    @State private var state = CollectionEditorState()

    var body: some View {
        NavigationStack {
            CollectionEditorView(
                state: state,
                onSave: { edited in save(edited) },
                onCancel: { dismiss() },
                onImportSource: { _, _ in }
            )
            .navigationTitle(existing?.title ?? "New Collection")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
            }
        }
        .onAppear(perform: buildState)
    }

    private func buildState() {
        state = CollectionEditorState(
            collection: existing,
            folderItems: [:],
            protectedFolderIDs: [],
            sourceOptions: Self.sourceOptions(addons: addons.addons)
        )
    }

    /// One option per addon catalog, like the Android catalog picker.
    private static func sourceOptions(addons: [AddonEndpoint]) -> [CollectionSourceOption] {
        addons.compactMap { addon -> CollectionSourceOption? in
            guard let manifest = addon.manifest else { return nil }
            return CollectionSourceOption(
                id: addon.baseURL,
                kind: .addon,
                title: addon.name,
                subtitle: "\(manifest.catalogs.count) catalogs",
                coverImageUrl: manifest.logoURL,
                source: CollectionSourceDraft(
                    provider: "addon",
                    addonId: manifest.id,
                    type: manifest.catalogs.first?.type,
                    catalogId: manifest.catalogs.first?.id
                )
            )
        }
    }

    private func save(_ edited: CollectionEditorState) {
        let folders = edited.folders.map { draft in
            TVCollectionFolder(
                id: draft.id,
                title: draft.title,
                coverImageUrl: draft.coverImageUrl,
                tileShape: draft.tileShape.rawValue,
                hideTitle: draft.hideTitle,
                sources: draft.sources.map { draft in
                    TVCollectionSource(
                        provider: draft.provider,
                        addonId: draft.addonId,
                        type: draft.type,
                        catalogId: draft.catalogId,
                        genre: draft.genre,
                        title: draft.title,
                        tmdbSourceType: draft.tmdbSourceType,
                        tmdbId: draft.tmdbId,
                        traktListId: draft.traktListId,
                        mediaType: draft.mediaType,
                        sortBy: draft.sortBy,
                        sortHow: draft.sortHow
                    )
                }
            )
        }
        let collection = TVCollection(
            id: edited.collectionID,
            title: edited.title,
            backdropImageUrl: edited.backdropImageUrl,
            pinToTop: edited.pinToTop,
            folders: folders
        )
        var list = collectionStore.collections
        if let index = list.firstIndex(where: { $0.id == collection.id }) {
            list[index] = collection
        } else {
            list.append(collection)
        }
        Task { @MainActor in
            await collectionStore.save(list, auth: auth, profileID: profiles.activeProfileID)
            dismiss()
        }
    }
}
