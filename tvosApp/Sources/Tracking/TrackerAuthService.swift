import Foundation
import Security

struct TrackerTokens: Codable, Equatable, Sendable {
    var accessToken: String
    var refreshToken: String
    /// Epoch milliseconds.
    var expiresAt: Int64
    var username: String?

    var needsRefresh: Bool {
        expiresAt - Int64(Date().timeIntervalSince1970 * 1_000) < 5 * 60 * 1_000
    }
}

struct TrackerDeviceCode: Equatable, Sendable {
    let deviceCode: String
    let userCode: String
    let verificationURL: URL
    /// URL with the code prefilled when the provider offers one (QR target).
    let completeURL: URL
    let expiresAt: Date
    var interval: TimeInterval
}

enum TrackerPollResult: Equatable, Sendable {
    case pending
    case slowDown
    case authorized(TrackerTokens)
    case expired
    case denied
}

enum TrackerError: LocalizedError, Equatable {
    case notConfigured(TrackerProvider)
    case notConnected(TrackerProvider)
    case invalidResponse
    case http(Int)
    case revoked

    var errorDescription: String? {
        switch self {
        case .notConfigured(let provider):
            return "\(provider.displayName) is not configured in this build. Add its API keys to Secrets.xcconfig."
        case .notConnected(let provider):
            return "\(provider.displayName) is not connected."
        case .invalidResponse:
            return "The service returned an unexpected response."
        case .http(let status):
            return "The service returned status \(status)."
        case .revoked:
            return "Access was revoked. Connect the account again."
        }
    }
}

/// Keychain storage of tracker tokens, one item per provider and profile.
struct TrackerTokenStorage {
    private let service: String

    init(bundleIdentifier: String? = Bundle.main.bundleIdentifier) {
        service = "\(bundleIdentifier ?? "com.nuvio.app.tvos").trackers"
    }

    func load(_ provider: TrackerProvider, profileID: Int) -> TrackerTokens? {
        var query = baseQuery(provider, profileID)
        query[kSecReturnData as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne
        var result: CFTypeRef?
        guard SecItemCopyMatching(query as CFDictionary, &result) == errSecSuccess,
              let data = result as? Data else { return nil }
        return try? JSONDecoder().decode(TrackerTokens.self, from: data)
    }

    func save(_ tokens: TrackerTokens, _ provider: TrackerProvider, profileID: Int) {
        guard let data = try? JSONEncoder().encode(tokens) else { return }
        let query = baseQuery(provider, profileID)
        let status = SecItemUpdate(query as CFDictionary, [kSecValueData as String: data] as CFDictionary)
        if status == errSecItemNotFound {
            var item = query
            item[kSecValueData as String] = data
            item[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
            SecItemAdd(item as CFDictionary, nil)
        }
    }

    func clear(_ provider: TrackerProvider, profileID: Int) {
        SecItemDelete(baseQuery(provider, profileID) as CFDictionary)
    }

    func clearAll() {
        SecItemDelete([
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
        ] as CFDictionary)
    }

    private func baseQuery(_ provider: TrackerProvider, _ profileID: Int) -> [String: Any] {
        [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: "\(provider.rawValue).\(profileID)",
        ]
    }
}

/// Device-code OAuth and authorized requests for Trakt and MDBList.
/// Trakt: JSON bodies, client secret on token calls, `trakt-api-key` header.
/// MDBList: form bodies, public client (no secret). Mirrors Android TV
/// `TraktAuthService` and `MdbListAuthRepository`.
struct TrackerAuthService: Sendable {
    let configuration: TrackerConfiguration
    private let session: URLSession

    init(configuration: TrackerConfiguration = .current, session: URLSession = .shared) {
        self.configuration = configuration
        self.session = session
    }

    // MARK: Device flow

    func startDeviceAuthorization(_ provider: TrackerProvider) async throws -> TrackerDeviceCode {
        try requireConfigured(provider)
        let response: [String: Any]
        switch provider {
        case .trakt:
            response = try await jsonObject(try await send(
                provider, path: "/oauth/device/code",
                json: ["client_id": configuration.traktClientID]
            ), acceptStatus: 200..<300)
        case .mdblist:
            response = try await jsonObject(try await send(
                provider, path: "/oauth/device-authorization/",
                form: ["client_id": configuration.mdblistClientID, "scope": "write"]
            ), acceptStatus: 200..<300)
        }
        guard let deviceCode = (response["device_code"] as? String)?.trimmedNonEmpty,
              let userCode = (response["user_code"] as? String)?.trimmedNonEmpty,
              let verification = verificationURL(
                  response["verification_url"] as? String ?? response["verification_uri"] as? String,
                  provider: provider
              ) else {
            throw TrackerError.invalidResponse
        }
        let complete = verificationURL(response["verification_uri_complete"] as? String, provider: provider)
            ?? verification
        let expiresIn = (response["expires_in"] as? NSNumber)?.doubleValue ?? 600
        let interval = (response["interval"] as? NSNumber)?.doubleValue ?? 5
        return TrackerDeviceCode(
            deviceCode: deviceCode,
            userCode: userCode,
            verificationURL: verification,
            completeURL: complete,
            expiresAt: Date().addingTimeInterval(min(max(expiresIn, 60), 3_600)),
            interval: min(max(interval, 1), 60)
        )
    }

    func pollDeviceAuthorization(_ provider: TrackerProvider, code: TrackerDeviceCode) async throws -> TrackerPollResult {
        try requireConfigured(provider)
        if Date() >= code.expiresAt { return .expired }
        switch provider {
        case .trakt:
            let (data, http) = try await send(
                provider, path: "/oauth/device/token",
                json: [
                    "code": code.deviceCode,
                    "client_id": configuration.traktClientID,
                    "client_secret": configuration.traktClientSecret,
                ]
            )
            switch http.statusCode {
            case 200..<300: return .authorized(try tokens(from: data, previousRefresh: nil))
            case 400: return .pending
            case 429: return .slowDown
            case 404, 409, 410: return .expired
            case 418: return .denied
            default: throw TrackerError.http(http.statusCode)
            }
        case .mdblist:
            let (data, http) = try await send(
                provider, path: "/oauth/token/",
                form: [
                    "client_id": configuration.mdblistClientID,
                    "grant_type": "urn:ietf:params:oauth:grant-type:device_code",
                    "device_code": code.deviceCode,
                    "scope": "write",
                ]
            )
            if (200..<300).contains(http.statusCode) {
                return .authorized(try tokens(from: data, previousRefresh: nil))
            }
            switch Self.errorCode(data) {
            case "authorization_pending": return .pending
            case "slow_down": return .slowDown
            case "expired_token": return .expired
            case "access_denied": return .denied
            default: throw TrackerError.http(http.statusCode)
            }
        }
    }

    // MARK: Tokens

    func refresh(_ provider: TrackerProvider, tokens current: TrackerTokens) async throws -> TrackerTokens {
        try requireConfigured(provider)
        let (data, http): (Data, HTTPURLResponse)
        switch provider {
        case .trakt:
            (data, http) = try await send(
                provider, path: "/oauth/token",
                json: [
                    "refresh_token": current.refreshToken,
                    "client_id": configuration.traktClientID,
                    "client_secret": configuration.traktClientSecret,
                    "redirect_uri": "urn:ietf:wg:oauth:2.0:oob",
                    "grant_type": "refresh_token",
                ]
            )
        case .mdblist:
            (data, http) = try await send(
                provider, path: "/oauth/token/",
                form: [
                    "client_id": configuration.mdblistClientID,
                    "grant_type": "refresh_token",
                    "refresh_token": current.refreshToken,
                ]
            )
        }
        if http.statusCode == 400 || http.statusCode == 401 { throw TrackerError.revoked }
        guard (200..<300).contains(http.statusCode) else { throw TrackerError.http(http.statusCode) }
        var refreshed = try tokens(from: data, previousRefresh: current.refreshToken)
        refreshed.username = current.username
        return refreshed
    }

    func revoke(_ provider: TrackerProvider, tokens: TrackerTokens) async {
        guard configuration.isConfigured(provider) else { return }
        switch provider {
        case .trakt:
            _ = try? await send(provider, path: "/oauth/revoke", json: [
                "token": tokens.accessToken,
                "client_id": configuration.traktClientID,
                "client_secret": configuration.traktClientSecret,
            ])
        case .mdblist:
            _ = try? await send(provider, path: "/oauth/revoke_token/", form: [
                "client_id": configuration.mdblistClientID,
                "token": tokens.refreshToken,
                "token_type_hint": "refresh_token",
            ])
        }
    }

    // MARK: Authorized API

    /// Sends an authorized request. Returns the raw body and status; callers
    /// decide which statuses are fine (Trakt answers 409 to a duplicate stop).
    func authorized(
        _ provider: TrackerProvider,
        method: String,
        path: String,
        query: [URLQueryItem] = [],
        json: Any? = nil,
        accessToken: String
    ) async throws -> (Data, HTTPURLResponse) {
        try requireConfigured(provider)
        var components = URLComponents(url: provider.apiBaseURL.appending(path: path), resolvingAgainstBaseURL: false)!
        if !query.isEmpty { components.queryItems = query }
        guard let url = components.url else { throw TrackerError.invalidResponse }
        var request = URLRequest(url: url)
        request.httpMethod = method
        request.timeoutInterval = 20
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        request.setValue("Bearer \(accessToken)", forHTTPHeaderField: "Authorization")
        if provider == .trakt {
            request.setValue("2", forHTTPHeaderField: "trakt-api-version")
            request.setValue(configuration.traktClientID, forHTTPHeaderField: "trakt-api-key")
        }
        if let json {
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
            request.httpBody = try JSONSerialization.data(withJSONObject: json)
        }
        return try await execute(request)
    }

    // MARK: Private

    private func requireConfigured(_ provider: TrackerProvider) throws {
        guard configuration.isConfigured(provider) else { throw TrackerError.notConfigured(provider) }
    }

    private func send(_ provider: TrackerProvider, path: String, json: [String: String]) async throws -> (Data, HTTPURLResponse) {
        var request = URLRequest(url: provider.apiBaseURL.appending(path: path))
        request.httpMethod = "POST"
        request.timeoutInterval = 20
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        request.httpBody = try JSONSerialization.data(withJSONObject: json)
        return try await execute(request)
    }

    private func send(_ provider: TrackerProvider, path: String, form: [String: String]) async throws -> (Data, HTTPURLResponse) {
        var request = URLRequest(url: provider.apiBaseURL.appending(path: path))
        request.httpMethod = "POST"
        request.timeoutInterval = 20
        request.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        var components = URLComponents()
        components.queryItems = form.map { URLQueryItem(name: $0.key, value: $0.value) }
        // URLComponents leaves "+" alone; form decoding would read it as a space.
        let body = (components.percentEncodedQuery ?? "").replacingOccurrences(of: "+", with: "%2B")
        request.httpBody = Data(body.utf8)
        return try await execute(request)
    }

    private func execute(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        let (data, response) = try await session.data(for: request)
        guard let http = response as? HTTPURLResponse else { throw TrackerError.invalidResponse }
        return (data, http)
    }

    private func jsonObject(_ result: (Data, HTTPURLResponse), acceptStatus: Range<Int>) async throws -> [String: Any] {
        guard acceptStatus.contains(result.1.statusCode) else { throw TrackerError.http(result.1.statusCode) }
        guard let object = try? JSONSerialization.jsonObject(with: result.0) as? [String: Any] else {
            throw TrackerError.invalidResponse
        }
        return object
    }

    private func tokens(from data: Data, previousRefresh: String?) throws -> TrackerTokens {
        guard let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let access = (object["access_token"] as? String)?.trimmedNonEmpty,
              let refresh = (object["refresh_token"] as? String)?.trimmedNonEmpty ?? previousRefresh else {
            throw TrackerError.invalidResponse
        }
        let expiresIn = (object["expires_in"] as? NSNumber)?.int64Value ?? 3_600
        let now = Int64(Date().timeIntervalSince1970 * 1_000)
        return TrackerTokens(accessToken: access, refreshToken: refresh, expiresAt: now + expiresIn * 1_000, username: nil)
    }

    private func verificationURL(_ value: String?, provider: TrackerProvider) -> URL? {
        guard let value, let url = URL(string: value),
              url.scheme?.lowercased() == "https",
              let host = url.host?.lowercased(),
              provider.verificationHosts.contains(host),
              url.user == nil, url.password == nil else { return nil }
        return url
    }

    private static func errorCode(_ data: Data) -> String? {
        (try? JSONSerialization.jsonObject(with: data) as? [String: Any])?["error"] as? String
    }
}
