import Foundation

/// Two-way sync of the Apple TV settings that have an exact Android TV
/// equivalent, through the shared `tv` profile settings blob
/// (Android TV `ProfileSettingsSyncService`, platform "tv").
///
/// Safety rules, because Android TV clears each settings feature and
/// rebuilds it from the blob on every pull:
/// - only read-modify-write an existing blob, keeping every key the Apple
///   TV does not own exactly as it was;
/// - never create the blob (a blob holding only these keys would reset
///   every other setting on Android TV devices);
/// - write with `sync_push_profile_settings_blob_guarded` and the
///   `updated_at` that was read, re-reading and retrying once on conflict.
@MainActor
final class ProfileSettingsSync: ObservableObject {
    struct Mapping {
        let settingID: String
        let feature: String
        let key: String
    }

    /// Boolean settings whose meaning is the same on both apps. Engine,
    /// decoder and hardware settings stay per device.
    static let mappings: [Mapping] = [
        Mapping(settingID: "playback.loadingOverlay", feature: "player_settings", key: "loading_overlay_enabled"),
        Mapping(settingID: "playback.showLoadingStatus", feature: "player_settings", key: "show_player_loading_status"),
        Mapping(settingID: "playback.pauseOverlay", feature: "player_settings", key: "pause_overlay_enabled"),
        Mapping(settingID: "playback.osdClock", feature: "player_settings", key: "osd_clock_enabled"),
        Mapping(settingID: "playback.skipIntroButton", feature: "player_settings", key: "skip_intro_enabled"),
        Mapping(settingID: "playback.parentalGuide", feature: "player_settings", key: "parental_guide_enabled"),
        Mapping(settingID: "playback.showOnlyPreferredSubtitleLanguages", feature: "player_settings", key: "subtitle_show_only_preferred_languages"),
        Mapping(settingID: "playback.subtitleCustomizeAss", feature: "player_settings", key: "subtitle_customize_ass"),
        Mapping(settingID: "playback.useForcedSubtitles", feature: "player_settings", key: "subtitle_use_forced_subtitles"),
        // Text setting (Android stores the language code as a string).
        Mapping(settingID: "playback.preferredSubtitleLanguage", feature: "player_settings", key: "subtitle_preferred_language"),
        Mapping(settingID: "layout.modernLandscapePosters", feature: "layout_settings", key: "modern_landscape_posters_enabled"),
        Mapping(settingID: "layout.modernHeroFullScreenBackdrop", feature: "layout_settings", key: "modern_hero_full_screen_backdrop"),
        Mapping(settingID: "layout.classicFocusGradient", feature: "layout_settings", key: "classic_focus_gradient_enabled"),
    ]

    /// Posted after remote values are written to the local settings keys so
    /// a live `NuvioSettingsStore` reloads.
    static let didApplyRemote = Notification.Name("nuvio.tv.settingsSync.didApplyRemote")
    static let platform = "tv"

    @Published private(set) var statusMessage: String?

    private let defaults: UserDefaults
    private let service: NuvioAccountService
    private var profileID = 1
    private var accountContext: AuthStore?
    private var pushTask: Task<Void, Never>?
    private static let settingsPrefix = "nuvio.tv.settings.v2."
    private static let pendingPrefix = "nuvio.tv.settingsSync.pending.v1."

    init(defaults: UserDefaults = .standard, service: NuvioAccountService = NuvioAccountService()) {
        self.defaults = defaults
        self.service = service
    }

    // MARK: Local changes

    /// Records a settings change made on this Apple TV and schedules a push.
    func noteLocalChange(_ change: NuvioSettingsChange) {
        guard Self.mappings.contains(where: { $0.settingID == change.settingID }) else { return }
        let encoded: String
        switch change.value {
        case .toggle(let enabled): encoded = enabled ? "t:1" : "t:0"
        case .option(let id): encoded = "o:\(id)"
        default: return
        }
        var pending = loadPending()
        pending[change.settingID] = encoded
        savePending(pending)
        schedulePush()
    }

    // MARK: Sync

    /// Pushes pending local changes, then applies remote values for every
    /// mapped setting without a pending change. Returns the setting ids
    /// whose local value changed.
    @discardableResult
    func sync(auth: AuthStore, profileID: Int) async -> Set<String> {
        if self.profileID != profileID {
            pushTask?.cancel()
            self.profileID = profileID
        }
        accountContext = auth
        guard auth.session != nil else { return [] }
        do {
            let token = try await auth.validAccessToken()
            try await pushPending(token: token, profileID: profileID)
            guard let blob = try await service.pullSettingsBlob(profileID: profileID, platform: Self.platform, accessToken: token),
                  self.profileID == profileID else { return [] }
            return applyRemote(blob.settings)
        } catch is CancellationError {
            return []
        } catch {
            AppLog.sync.error("Settings sync failed profile=\(profileID) detail=\(AppLog.safeDescription(error), privacy: .public)")
            return []
        }
    }

    func clearForLogout() {
        pushTask?.cancel()
        accountContext = nil
        statusMessage = nil
        for key in defaults.dictionaryRepresentation().keys where key.hasPrefix(Self.pendingPrefix) {
            defaults.removeObject(forKey: key)
        }
    }

    // MARK: Private

    private func schedulePush() {
        guard let auth = accountContext, auth.session != nil else { return }
        let profileID = profileID
        pushTask?.cancel()
        pushTask = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(1_500))
            guard let self, !Task.isCancelled else { return }
            do {
                let token = try await auth.validAccessToken()
                try await self.pushPending(token: token, profileID: profileID)
            } catch {
                AppLog.sync.error("Settings push failed profile=\(profileID) detail=\(AppLog.safeDescription(error), privacy: .public)")
            }
        }
    }

    private func pushPending(token: String, profileID: Int) async throws {
        let pending = loadPending()
        guard !pending.isEmpty else { return }
        for attempt in 0..<2 {
            guard let blob = try await service.pullSettingsBlob(profileID: profileID, platform: Self.platform, accessToken: token) else {
                statusMessage = "Settings will sync after a Nuvio Android TV device saves settings for this profile."
                return
            }
            var settings = blob.settings
            guard let originalFeatures = settings["features"] as? [String: Any] else {
                statusMessage = "Settings will sync after a Nuvio Android TV device saves settings for this profile."
                return
            }
            var features = originalFeatures
            var applied: [String: String] = [:]
            for mapping in Self.mappings {
                guard let value = pending[mapping.settingID] else { continue }
                // Only edit a settings group Android TV already saved. A new
                // group holding just this key would make Android TV clear the
                // rest of that group on its next pull.
                guard var feature = originalFeatures[mapping.feature] as? [String: Any] else { continue }
                guard let entry = Self.encodedEntry(value) else { continue }
                feature[mapping.key] = entry
                features[mapping.feature] = feature
                applied[mapping.settingID] = value
            }
            guard !applied.isEmpty else { return }
            guard Self.changesOnlyMappedKeys(original: originalFeatures, updated: features) else {
                AppLog.sync.error("Settings push aborted: write would alter keys this app does not own")
                return
            }
            settings["features"] = features
            do {
                try await service.pushSettingsBlobGuarded(
                    profileID: profileID,
                    platform: Self.platform,
                    settings: settings,
                    expectedUpdatedAt: blob.updatedAt,
                    accessToken: token
                )
                guard self.profileID == profileID else { return }
                // Keep entries that changed again while the push was in flight.
                var remaining = loadPending()
                for (id, value) in applied where remaining[id] == value { remaining[id] = nil }
                savePending(remaining)
                statusMessage = nil
                return
            } catch AccountServiceError.http(let status, _) where status == 409 && attempt == 0 {
                continue
            }
        }
    }

    /// Last line of defence before a write: the same settings groups, every
    /// existing key still present, and every value other than the mapped
    /// keys byte-for-byte equal to what was read.
    static func changesOnlyMappedKeys(original: [String: Any], updated: [String: Any]) -> Bool {
        guard Set(original.keys) == Set(updated.keys) else { return false }
        let owned = Dictionary(grouping: mappings, by: \.feature).mapValues { Set($0.map(\.key)) }
        for (featureName, originalValue) in original {
            guard let updatedValue = updated[featureName] else { return false }
            let ownedKeys = owned[featureName] ?? []
            if ownedKeys.isEmpty {
                guard (originalValue as AnyObject).isEqual(updatedValue) else { return false }
                continue
            }
            guard let before = originalValue as? [String: Any],
                  let after = updatedValue as? [String: Any],
                  Set(before.keys).isSubset(of: Set(after.keys)),
                  Set(after.keys).subtracting(before.keys).isSubset(of: ownedKeys) else { return false }
            for (key, value) in before where !ownedKeys.contains(key) {
                guard (value as AnyObject).isEqual(after[key]) else { return false }
            }
        }
        return true
    }

    private func applyRemote(_ settings: [String: Any]) -> Set<String> {
        guard let features = settings["features"] as? [String: Any] else { return [] }
        let pending = loadPending()
        var changed: Set<String> = []
        for mapping in Self.mappings where pending[mapping.settingID] == nil {
            guard let feature = features[mapping.feature] as? [String: Any],
                  let entry = feature[mapping.key] as? [String: Any],
                  let encoded = Self.localValue(entry) else { continue }
            let key = Self.settingsPrefix + mapping.settingID
            if defaults.string(forKey: key) != encoded {
                defaults.set(encoded, forKey: key)
                changed.insert(mapping.settingID)
            }
        }
        if !changed.isEmpty {
            NotificationCenter.default.post(name: Self.didApplyRemote, object: nil)
        }
        return changed
    }

    private var pendingKey: String { "\(Self.pendingPrefix)\(profileID)" }

    /// Pending values in the local settings encoding ("t:1", "o:en").
    private func loadPending() -> [String: String] {
        let raw = defaults.dictionary(forKey: pendingKey) ?? [:]
        return raw.compactMapValues { value in
            if let text = value as? String { return text }
            if let flag = value as? Bool { return flag ? "t:1" : "t:0" }
            return nil
        }
    }

    /// Local encoding -> Android preference entry.
    private static func encodedEntry(_ encoded: String) -> [String: Any]? {
        if encoded == "t:1" || encoded == "t:0" { return ["type": "boolean", "value": encoded == "t:1"] }
        if encoded.hasPrefix("o:") { return ["type": "string", "value": String(encoded.dropFirst(2))] }
        return nil
    }

    /// Android preference entry -> local encoding.
    private static func localValue(_ entry: [String: Any]) -> String? {
        switch entry["type"] as? String {
        case "boolean": return (entry["value"] as? Bool).map { $0 ? "t:1" : "t:0" }
        case "string": return (entry["value"] as? String)?.trimmedNonEmpty.map { "o:\($0)" }
        default: return nil
        }
    }

    private func savePending(_ pending: [String: String]) {
        if pending.isEmpty {
            defaults.removeObject(forKey: pendingKey)
        } else {
            defaults.set(pending, forKey: pendingKey)
        }
    }
}

struct SettingsBlob {
    let settings: [String: Any]
    /// Passed back verbatim as the optimistic-concurrency token.
    let updatedAt: String
}

extension NuvioAccountService {
    func pullSettingsBlob(profileID: Int, platform: String, accessToken: String) async throws -> SettingsBlob? {
        var request = URLRequest(url: endpointURL(path: "/rest/v1/rpc/sync_pull_profile_settings_blob"))
        request.httpMethod = "POST"
        addHeaders(to: &request, accessToken: accessToken)
        request.httpBody = try JSONSerialization.data(withJSONObject: ["p_profile_id": profileID, "p_platform": platform])
        let (data, response) = try await URLSession.shared.data(for: request)
        guard let http = response as? HTTPURLResponse else { throw AccountServiceError.invalidResponse }
        guard (200..<300).contains(http.statusCode) else {
            throw AccountServiceError.http(status: http.statusCode, message: nil)
        }
        guard let rows = try JSONSerialization.jsonObject(with: data) as? [[String: Any]],
              let row = rows.first,
              let settings = row["settings_json"] as? [String: Any],
              let updatedAt = row["updated_at"] as? String else { return nil }
        return SettingsBlob(settings: settings, updatedAt: updatedAt)
    }

    func pushSettingsBlobGuarded(
        profileID: Int,
        platform: String,
        settings: [String: Any],
        expectedUpdatedAt: String,
        accessToken: String
    ) async throws {
        try await requestVoid(
            path: "/rest/v1/rpc/sync_push_profile_settings_blob_guarded",
            jsonBody: [
                "p_profile_id": profileID,
                "p_settings_json": settings,
                "p_platform": platform,
                "p_expected_updated_at": expectedUpdatedAt,
            ],
            accessToken: accessToken
        )
    }
}
