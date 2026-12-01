import Foundation

/// Per-profile, per-surface delta cursor. `initialized` is false until a full
/// snapshot has been applied with the cursor taken just before it, so events
/// that land during the snapshot are replayed on the next delta pull.
struct SyncDeltaState: Codable, Equatable {
    var cursor: Int64 = 0
    var initialized = false
}

struct SyncDeltaStateStore {
    private let defaults: UserDefaults
    private static let prefix = "nuvio.tv.syncDelta.v1."

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
    }

    func state(_ surface: SyncDeltaSurface, profileID: Int) -> SyncDeltaState {
        guard let data = defaults.data(forKey: key(surface, profileID)),
              let state = try? JSONDecoder().decode(SyncDeltaState.self, from: data) else {
            return SyncDeltaState()
        }
        return state
    }

    func set(_ state: SyncDeltaState, _ surface: SyncDeltaSurface, profileID: Int) {
        guard let data = try? JSONEncoder().encode(state) else { return }
        defaults.set(data, forKey: key(surface, profileID))
    }

    func reset(_ surface: SyncDeltaSurface, profileID: Int) {
        defaults.removeObject(forKey: key(surface, profileID))
    }

    func clearAll() {
        for key in defaults.dictionaryRepresentation().keys where key.hasPrefix(Self.prefix) {
            defaults.removeObject(forKey: key)
        }
    }

    private func key(_ surface: SyncDeltaSurface, _ profileID: Int) -> String {
        "\(Self.prefix)\(surface.rawValue).\(profileID)"
    }
}

/// Shared delta-or-snapshot loop used by watched items, watch progress and
/// library, matching the Android TV services:
/// - not initialized: read the cursor, take a full snapshot, then store the
///   cursor read *before* the snapshot;
/// - initialized: page events after the cursor, applying each page and
///   advancing the cursor as it goes;
/// - a delta failure falls back to a snapshot and resets the state.
enum SyncDeltaRunner {
    static let pageSize = 900

    struct Outcome {
        var usedSnapshot = false
        var upserts = 0
        var deletes = 0
    }

    @MainActor
    static func run<Event>(
        surface: SyncDeltaSurface,
        profileID: Int,
        stateStore: SyncDeltaStateStore,
        fetchCursor: () async throws -> Int64,
        snapshot: () async throws -> Void,
        fetchPage: (_ since: Int64) async throws -> [Event],
        eventID: (Event) -> Int64,
        apply: ([Event]) -> (upserts: Int, deletes: Int)
    ) async throws -> Outcome {
        var outcome = Outcome()
        let state = stateStore.state(surface, profileID: profileID)

        guard state.initialized else {
            let cursor: Int64?
            do {
                cursor = try await fetchCursor()
            } catch {
                AppLog.sync.warning("Delta cursor unavailable surface=\(surface.rawValue, privacy: .public); snapshot only")
                cursor = nil
            }
            try await snapshot()
            if let cursor {
                stateStore.set(SyncDeltaState(cursor: cursor, initialized: true), surface, profileID: profileID)
            } else {
                stateStore.reset(surface, profileID: profileID)
            }
            outcome.usedSnapshot = true
            return outcome
        }

        var cursor = state.cursor
        while true {
            let events: [Event]
            do {
                events = try await fetchPage(cursor)
            } catch is CancellationError {
                throw CancellationError()
            } catch {
                AppLog.sync.warning("Delta pull failed surface=\(surface.rawValue, privacy: .public); falling back to snapshot")
                try await snapshot()
                stateStore.reset(surface, profileID: profileID)
                outcome.usedSnapshot = true
                return outcome
            }
            if events.isEmpty { break }
            let applied = apply(events)
            outcome.upserts += applied.upserts
            outcome.deletes += applied.deletes
            cursor = max(cursor, events.map(eventID).max() ?? cursor)
            stateStore.set(SyncDeltaState(cursor: cursor, initialized: true), surface, profileID: profileID)
            if events.count < pageSize { break }
        }
        return outcome
    }
}
