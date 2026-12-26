import Foundation

public enum GlucoseTrend: Int, Codable, Sendable {
    case fallingFast = 1, falling, steady, rising, risingFast

    public var arrow: String {
        switch self {
        case .fallingFast: return "↓"
        case .falling: return "↘"
        case .steady: return "→"
        case .rising: return "↗"
        case .risingFast: return "↑"
        }
    }
}

public struct GlucoseReading: Codable, Equatable, Sendable {
    public let milligramsPerDeciliter: Int
    public let trend: GlucoseTrend?
    /// Time the sensor measured the value, not the time it was fetched.
    public let measuredAt: Date

    public init(milligramsPerDeciliter: Int, trend: GlucoseTrend?, measuredAt: Date) {
        self.milligramsPerDeciliter = milligramsPerDeciliter
        self.trend = trend
        self.measuredAt = measuredAt
    }
}

public struct LinkUpCredentials: Codable, Equatable, Sendable {
    public let email: String
    public let password: String

    public init(email: String, password: String) {
        self.email = email
        self.password = password
    }
}

/// A signed-in session. It holds a token, so it belongs in the Keychain.
public struct LinkUpSession: Codable, Equatable, Sendable {
    public let token: String
    public let accountId: String
    public let region: String?
    public let expires: Date

    public init(token: String, accountId: String, region: String?, expires: Date) {
        self.token = token
        self.accountId = accountId
        self.region = region
        self.expires = expires
    }
}

public enum LinkUpError: Error, Equatable, Sendable {
    case badCredentials
    /// Abbott wants new terms accepted. The person does that in the LibreLinkUp app, never NOOP.
    case termsRequired
    case rateLimited(until: Date)
    /// The account follows nobody: the invitation was not accepted.
    case noConnection
    case noReading
    case offline
    case versionRejected
    case unexpected(status: Int)
}
