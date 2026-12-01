import Foundation

/// The external trackers the tvOS app can sign in to.
enum TrackerProvider: String, CaseIterable, Codable, Identifiable, Sendable {
    case trakt
    case mdblist

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .trakt: return "Trakt"
        case .mdblist: return "MDBList"
        }
    }

    var apiBaseURL: URL {
        switch self {
        case .trakt: return URL(string: "https://api.trakt.tv")!
        case .mdblist: return URL(string: "https://api.mdblist.com")!
        }
    }

    /// Hosts a device-code verification URL may point at. Anything else is
    /// rejected so a tampered response cannot put an arbitrary QR on screen.
    var verificationHosts: Set<String> {
        switch self {
        case .trakt: return ["trakt.tv", "www.trakt.tv"]
        case .mdblist: return ["mdblist.com", "www.mdblist.com"]
        }
    }
}

/// OAuth app credentials compiled into the build from the gitignored
/// `tvosApp/Configuration/Secrets.xcconfig` (see `Secrets.example.xcconfig`).
/// Nuvio's own keys are not public and the Nuvio backend only brokers
/// MAL/AniList/Kitsu sign-in, so each build supplies its own:
/// - Trakt: client ID and secret from https://trakt.tv/oauth/applications
/// - MDBList: client ID from an MDBList OAuth application
struct TrackerConfiguration: Sendable {
    let traktClientID: String
    let traktClientSecret: String
    let mdblistClientID: String

    static let current = TrackerConfiguration(bundle: .main)

    init(traktClientID: String, traktClientSecret: String, mdblistClientID: String) {
        self.traktClientID = traktClientID
        self.traktClientSecret = traktClientSecret
        self.mdblistClientID = mdblistClientID
    }

    init(bundle: Bundle) {
        func value(_ key: String) -> String {
            let raw = (bundle.object(forInfoDictionaryKey: key) as? String ?? "")
                .trimmingCharacters(in: .whitespacesAndNewlines)
            // An unset build setting expands to "" or stays as "$(KEY)".
            return raw.hasPrefix("$(") ? "" : raw
        }
        traktClientID = value("NuvioTraktClientID")
        traktClientSecret = value("NuvioTraktClientSecret")
        mdblistClientID = value("NuvioMDBListClientID")
    }

    func isConfigured(_ provider: TrackerProvider) -> Bool {
        switch provider {
        case .trakt: return !traktClientID.isEmpty && !traktClientSecret.isEmpty
        case .mdblist: return !mdblistClientID.isEmpty
        }
    }
}
