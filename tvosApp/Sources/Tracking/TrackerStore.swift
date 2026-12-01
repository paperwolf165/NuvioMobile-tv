import Foundation

/// Per-profile Trakt and MDBList connections: device-code sign-in, token
/// refresh, scrobbling, and list browsing. Tokens live in the Keychain per
/// profile, like Android TV's profile-scoped tracker auth stores.
@MainActor
final class TrackerStore: ObservableObject {
    enum ConnectionState: Equatable {
        case notConfigured
        case disconnected
        case awaitingApproval(TrackerDeviceCode)
        case connected(username: String?)
        case failed(String)
    }

    @Published private(set) var states: [TrackerProvider: ConnectionState] = [:]
    @Published private(set) var lists: [TrackerProvider: [TrackerList]] = [:]
    @Published private(set) var listItems: [String: [MetaSummary]] = [:]
    @Published private(set) var loadingListIDs: Set<String> = []

    let auth: TrackerAuthService
    private let storage: TrackerTokenStorage
    private var profileID = 1
    private var pollTasks: [TrackerProvider: Task<Void, Never>] = [:]
    private var refreshTasks: [TrackerProvider: Task<TrackerTokens, Error>] = [:]

    init(auth: TrackerAuthService = TrackerAuthService(), storage: TrackerTokenStorage = TrackerTokenStorage()) {
        self.auth = auth
        self.storage = storage
        reloadStates()
    }

    func state(_ provider: TrackerProvider) -> ConnectionState {
        states[provider] ?? .disconnected
    }

    func isConnected(_ provider: TrackerProvider) -> Bool {
        if case .connected = state(provider) { return true }
        return false
    }

    var connectedProviders: [TrackerProvider] {
        TrackerProvider.allCases.filter(isConnected)
    }

    // MARK: Profile

    func selectProfile(_ profileID: Int) {
        guard self.profileID != profileID else { return }
        cancelAllPolling()
        self.profileID = profileID
        lists = [:]
        listItems = [:]
        reloadStates()
    }

    func clearForLogout() {
        cancelAllPolling()
        storage.clearAll()
        lists = [:]
        listItems = [:]
        profileID = 1
        reloadStates()
    }

    // MARK: Sign-in

    func connect(_ provider: TrackerProvider) {
        guard auth.configuration.isConfigured(provider) else {
            states[provider] = .notConfigured
            return
        }
        pollTasks[provider]?.cancel()
        let profileID = profileID
        pollTasks[provider] = Task { [weak self] in
            guard let self else { return }
            do {
                var code = try await self.auth.startDeviceAuthorization(provider)
                guard self.profileID == profileID else { return }
                self.states[provider] = .awaitingApproval(code)
                while !Task.isCancelled {
                    try await Task.sleep(for: .seconds(code.interval))
                    guard !Task.isCancelled, self.profileID == profileID else { return }
                    switch try await self.auth.pollDeviceAuthorization(provider, code: code) {
                    case .pending:
                        continue
                    case .slowDown:
                        code.interval += 5
                    case .authorized(var tokens):
                        tokens.username = await self.fetchUsername(provider, accessToken: tokens.accessToken)
                        guard self.profileID == profileID else { return }
                        self.storage.save(tokens, provider, profileID: profileID)
                        self.states[provider] = .connected(username: tokens.username)
                        await self.refreshLists(provider)
                        return
                    case .expired:
                        self.states[provider] = .failed("The code expired. Try again.")
                        return
                    case .denied:
                        self.states[provider] = .failed("Access was denied.")
                        return
                    }
                }
            } catch is CancellationError {
                return
            } catch {
                guard self.profileID == profileID else { return }
                self.states[provider] = .failed(error.userMessage)
            }
        }
    }

    func cancelConnect(_ provider: TrackerProvider) {
        pollTasks[provider]?.cancel()
        pollTasks[provider] = nil
        reloadState(provider)
    }

    func disconnect(_ provider: TrackerProvider) async {
        cancelConnect(provider)
        if let tokens = storage.load(provider, profileID: profileID) {
            await auth.revoke(provider, tokens: tokens)
        }
        storage.clear(provider, profileID: profileID)
        lists[provider] = nil
        listItems = listItems.filter { !$0.key.hasPrefix("\(provider.rawValue):") }
        reloadState(provider)
    }

    // MARK: Authorized access

    /// A valid access token, refreshed when close to expiry. Concurrent
    /// callers share one refresh. A revoked refresh disconnects the account.
    func accessToken(_ provider: TrackerProvider) async throws -> String {
        guard let tokens = storage.load(provider, profileID: profileID) else {
            throw TrackerError.notConnected(provider)
        }
        guard tokens.needsRefresh else { return tokens.accessToken }
        if let running = refreshTasks[provider] { return try await running.value.accessToken }
        let profileID = profileID
        let task = Task { try await auth.refresh(provider, tokens: tokens) }
        refreshTasks[provider] = task
        defer { refreshTasks[provider] = nil }
        do {
            let refreshed = try await task.value
            if self.profileID == profileID { storage.save(refreshed, provider, profileID: profileID) }
            return refreshed.accessToken
        } catch TrackerError.revoked {
            storage.clear(provider, profileID: profileID)
            if self.profileID == profileID { states[provider] = .failed(TrackerError.revoked.errorDescription ?? "") }
            throw TrackerError.revoked
        }
    }

    func send(
        _ provider: TrackerProvider,
        method: String,
        path: String,
        query: [URLQueryItem] = [],
        json: Any? = nil
    ) async throws -> (Data, HTTPURLResponse) {
        let token = try await accessToken(provider)
        return try await auth.authorized(provider, method: method, path: path, query: query, json: json, accessToken: token)
    }

    // MARK: Lists

    func refreshAllLists() async {
        for provider in connectedProviders { await refreshLists(provider) }
    }

    func refreshLists(_ provider: TrackerProvider) async {
        do {
            lists[provider] = try await TrackerListService(store: self).lists(provider)
        } catch {
            AppLog.sync.warning("\(provider.rawValue, privacy: .public) lists failed detail=\(AppLog.safeDescription(error), privacy: .public)")
        }
    }

    func loadItems(_ list: TrackerList, force: Bool = false) async {
        if !force, listItems[list.id] != nil { return }
        guard !loadingListIDs.contains(list.id) else { return }
        loadingListIDs.insert(list.id)
        defer { loadingListIDs.remove(list.id) }
        do {
            listItems[list.id] = try await TrackerListService(store: self).items(list)
        } catch {
            AppLog.sync.warning("Tracker list items failed provider=\(list.provider.rawValue, privacy: .public) detail=\(AppLog.safeDescription(error), privacy: .public)")
        }
    }

    // MARK: Private

    private func fetchUsername(_ provider: TrackerProvider, accessToken: String) async -> String? {
        let path = provider == .trakt ? "/users/settings" : "/user"
        guard let (data, http) = try? await auth.authorized(provider, method: "GET", path: path, accessToken: accessToken),
              (200..<300).contains(http.statusCode),
              let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return nil }
        if provider == .trakt {
            return (object["user"] as? [String: Any])?["username"] as? String
        }
        return object["username"] as? String ?? object["name"] as? String
    }

    private func reloadStates() {
        for provider in TrackerProvider.allCases { reloadState(provider) }
    }

    private func reloadState(_ provider: TrackerProvider) {
        if !auth.configuration.isConfigured(provider) {
            states[provider] = .notConfigured
        } else if let tokens = storage.load(provider, profileID: profileID) {
            states[provider] = .connected(username: tokens.username)
        } else {
            states[provider] = .disconnected
        }
    }

    private func cancelAllPolling() {
        pollTasks.values.forEach { $0.cancel() }
        pollTasks = [:]
    }
}
