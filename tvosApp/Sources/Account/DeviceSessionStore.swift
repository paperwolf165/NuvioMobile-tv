import Foundation
import UIKit

/// One signed-in Nuvio session (`list_my_sessions`).
struct DeviceSession: Decodable, Identifiable, Equatable, Sendable {
    let sessionID: String
    let createdAt: String?
    let lastActiveAt: String?
    let clientName: String?
    let clientVersion: String?
    let platform: String?
    let deviceName: String?
    let isCurrent: Bool

    var id: String { sessionID }

    enum CodingKeys: String, CodingKey {
        case sessionID = "session_id"
        case createdAt = "created_at"
        case lastActiveAt = "last_active_at"
        case clientName = "client_name"
        case clientVersion = "client_version"
        case platform
        case deviceName = "device_name"
        case isCurrent = "is_current"
    }

    var lastActiveDate: Date? { lastActiveAt.flatMap(Self.parseDate) }

    private static func parseDate(_ value: String) -> Date? {
        let withFraction = ISO8601DateFormatter()
        withFraction.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        if let date = withFraction.date(from: value) { return date }
        let plain = ISO8601DateFormatter()
        plain.formatOptions = [.withInternetDateTime]
        if let date = plain.date(from: value) { return date }
        // Postgres text form: "2026-12-01 12:00:00.123+00"
        let postgres = DateFormatter()
        postgres.locale = Locale(identifier: "en_US_POSIX")
        for format in ["yyyy-MM-dd HH:mm:ss.SSSSSSXXXXX", "yyyy-MM-dd HH:mm:ss.SSSXXXXX", "yyyy-MM-dd HH:mm:ssXXXXX", "yyyy-MM-dd HH:mm:ssX"] {
            postgres.dateFormat = format
            if let date = postgres.date(from: value) { return date }
        }
        return nil
    }
}

extension NuvioAccountService {
    /// `register_current_device`. The server only accepts the four official
    /// client names, and `list_my_sessions` only shows those, so the Apple TV
    /// app registers as "Nuvio TV" with a tvOS platform string.
    @MainActor
    func registerCurrentDevice(accessToken: String) async throws {
        let device = UIDevice.current
        let deviceName = String(device.name.prefix(160))
        let platform = "tvOS \(device.systemVersion)"
        let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "1.0"
        try await requestVoid(
            path: "/rest/v1/rpc/register_current_device",
            jsonBody: [
                "p_installation_id": TVSyncClientIdentity.current(),
                "p_client_name": "Nuvio TV",
                "p_client_version": version,
                "p_platform": platform,
                "p_device_name": deviceName.isEmpty ? "Apple TV" : deviceName,
            ],
            accessToken: accessToken
        )
    }

    func listSessions(accessToken: String) async throws -> [DeviceSession] {
        try await request(
            url: endpointURL(path: "/rest/v1/rpc/list_my_sessions"),
            body: EmptyAccountPayload(),
            accessToken: accessToken
        )
    }

    func revokeSession(_ sessionID: String, accessToken: String) async throws {
        try await requestVoid(
            path: "/rest/v1/rpc/revoke_my_session",
            jsonBody: ["p_session_id": sessionID],
            accessToken: accessToken
        )
    }
}

/// Registers this Apple TV against the current auth session (on sign-in,
/// then at most every 15 minutes while in the foreground, like Android TV
/// `DeviceSessionRegistration`) and lists or revokes the account's other
/// signed-in devices.
@MainActor
final class DeviceSessionStore: ObservableObject {
    @Published private(set) var sessions: [DeviceSession] = []
    @Published private(set) var isLoading = false
    @Published private(set) var message: String?

    private let service: NuvioAccountService
    private var lastRegistration: Date?
    private static let registrationInterval: TimeInterval = 15 * 60

    init(service: NuvioAccountService = NuvioAccountService()) {
        self.service = service
    }

    func register(auth: AuthStore, force: Bool = false) async {
        guard auth.session != nil else { return }
        if !force, let lastRegistration, Date().timeIntervalSince(lastRegistration) < Self.registrationInterval {
            return
        }
        do {
            let token = try await auth.validAccessToken()
            try await service.registerCurrentDevice(accessToken: token)
            lastRegistration = Date()
        } catch {
            AppLog.account.warning("Device registration failed detail=\(AppLog.safeDescription(error), privacy: .public)")
        }
    }

    func refresh(auth: AuthStore) async {
        guard auth.session != nil else {
            sessions = []
            return
        }
        isLoading = true
        defer { isLoading = false }
        do {
            let token = try await auth.validAccessToken()
            sessions = try await service.listSessions(accessToken: token)
                .sorted { lhs, rhs in
                    if lhs.isCurrent != rhs.isCurrent { return lhs.isCurrent }
                    return (lhs.lastActiveDate ?? .distantPast) > (rhs.lastActiveDate ?? .distantPast)
                }
            message = nil
        } catch {
            message = "Could not load signed-in devices: \(AppLog.safeDescription(error))"
        }
    }

    func revoke(_ session: DeviceSession, auth: AuthStore) async {
        guard !session.isCurrent else { return }
        do {
            let token = try await auth.validAccessToken()
            try await service.revokeSession(session.sessionID, accessToken: token)
            sessions.removeAll { $0.id == session.id }
            message = "\(session.deviceName ?? "Device") was signed out."
        } catch {
            message = "Could not sign out that device: \(AppLog.safeDescription(error))"
        }
    }

    func clearForLogout() {
        sessions = []
        message = nil
        lastRegistration = nil
    }
}
