import Foundation

/// One reminder for high values: at `above` or higher, for at least `after` minutes.
public struct HighStep: Codable, Equatable, Identifiable, Sendable {
    public static let aboveRange = 140...400
    public static let afterRange = 0...180
    public static let repeatRange = 0...180

    public var id: UUID
    /// mg/dL, the value itself included.
    public var above: Int
    /// Minutes the value has to stay there first; 0 reminds at once.
    public var after: Int
    /// Minutes between reminders while it stays high; 0 reminds once.
    public var repeatEvery: Int

    public init(id: UUID = UUID(), above: Int, after: Int, repeatEvery: Int) {
        self.id = id
        self.above = above
        self.after = after
        self.repeatEvery = repeatEvery
    }
}

/// Everything the person can set for the glucose alerts. Values in mg/dL, times in minutes.
public struct GlucoseAlarmSettings: Codable, Equatable, Sendable {
    public static let lowRange = 70...120
    public static let sportLowRange = 75...180
    public static let pulseRange = 80...180
    public static let maxHighSteps = 5

    public var enabled = true

    public var lowEnabled = true
    public var lowAt = 80
    /// Minutes between reminders until the alert is acknowledged; 0 switches them off.
    public var lowRepeat = 5

    public var highEnabled = true
    public var highSteps = [HighStep(above: 200, after: 0, repeatEvery: 0),
                            HighStep(above: 250, after: 30, repeatEvery: 30)]
    public var highAtNight = false

    public var sportLowAt = 100
    /// As `lowRepeat`.
    public var sportRepeat = 15
    public var sportAutomatic = true
    public var sportPulse = 120
    /// The pulse has to stay up this long before sport mode starts by itself.
    public var sportAfter = 10
    /// Sport mode stays on this long after the pulse came down, or after a workout ended.
    public var sportEndAfter = 30
    /// Sport mode started by hand ends after this time.
    public var sportManual = 120

    public var noDataEnabled = true
    /// Also show each alert on the iPhone. Without a strap to buzz it is shown regardless.
    public var notify = true

    // Night is 22:00 to 07:00, as for `highAtNight`.
    public var buzzLow = StrapBuzz.double
    public var buzzLowNight = StrapBuzz.continuous
    public var buzzSport = StrapBuzz.double
    public var buzzHigh = StrapBuzz.short
    public var buzzHighNight = StrapBuzz.normal

    public init() {}

    public func buzz(for alert: GlucoseAlert, night: Bool) -> StrapBuzz {
        switch alert {
        case .low(_, .sport): return buzzSport
        case .low: return night ? buzzLowNight : buzzLow
        case .high: return night ? buzzHighNight : buzzHigh
        case .noData: return .short
        }
    }

    /// The value at or below which the low alert starts.
    public func lowLimit(sport: Bool) -> Int { sport ? max(lowAt, sportLowAt) : lowAt }

    /// A field missing in the stored data keeps its default, so a later version can add fields.
    public init(from decoder: Decoder) throws {
        self.init()
        let box = try decoder.container(keyedBy: CodingKeys.self)
        func read<T: Decodable>(_ key: CodingKeys, _ field: inout T) {
            if let value = try? box.decodeIfPresent(T.self, forKey: key) { field = value }
        }
        read(.enabled, &enabled)
        read(.lowEnabled, &lowEnabled)
        read(.lowAt, &lowAt)
        read(.lowRepeat, &lowRepeat)
        read(.highEnabled, &highEnabled)
        read(.highSteps, &highSteps)
        read(.highAtNight, &highAtNight)
        read(.sportLowAt, &sportLowAt)
        read(.sportRepeat, &sportRepeat)
        read(.sportAutomatic, &sportAutomatic)
        read(.sportPulse, &sportPulse)
        read(.sportAfter, &sportAfter)
        read(.sportEndAfter, &sportEndAfter)
        read(.sportManual, &sportManual)
        read(.noDataEnabled, &noDataEnabled)
        read(.notify, &notify)
        read(.buzzLow, &buzzLow)
        read(.buzzLowNight, &buzzLowNight)
        read(.buzzSport, &buzzSport)
        read(.buzzHigh, &buzzHigh)
        read(.buzzHighNight, &buzzHighNight)
    }
}
