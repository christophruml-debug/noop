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

/// Where a value sits, in mg/dL. The early warning follows the alert settings, the rest is fixed.
public enum GlucoseLevel: Equatable, Sendable {
    case low, preWarning, inRange, high

    public static let lowBelow = 65
    public static let preWarningUpTo = 80
    public static let highAbove = 180

    public init(milligramsPerDeciliter value: Int, preWarningUpTo limit: Int = Self.preWarningUpTo) {
        if value < Self.lowBelow { self = .low }
        else if value <= limit { self = .preWarning }
        else if value > Self.highAbove { self = .high }
        else { self = .inRange }
    }
}

/// The recent values drawn as a curve.
public enum GlucoseHistory {
    public static let span: TimeInterval = 5 * 3600

    /// Joins two lists by measurement time, oldest first, keeping only the last `span`.
    public static func merge(_ old: [GlucoseReading], _ new: [GlucoseReading], now: Date) -> [GlucoseReading] {
        var byTime: [Date: GlucoseReading] = [:]
        for reading in old + new { byTime[reading.measuredAt] = reading }
        let earliest = now.addingTimeInterval(-span)
        return byTime.values
            .filter { $0.measuredAt >= earliest }
            .sorted { $0.measuredAt < $1.measuredAt }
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
    case timedOut
    case versionRejected
    case unexpected(status: Int)

    /// For the local log.
    public var logName: String {
        switch self {
        case .badCredentials: return "badCredentials"
        case .termsRequired: return "termsRequired"
        case .rateLimited: return "rateLimited"
        case .noConnection: return "noConnection"
        case .noReading: return "noReading"
        case .offline: return "offline"
        case .timedOut: return "timedOut"
        case .versionRejected: return "versionRejected"
        case .unexpected(let status): return "unexpected \(status)"
        }
    }
}
