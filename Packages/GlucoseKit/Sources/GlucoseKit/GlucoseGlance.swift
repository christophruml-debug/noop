import Foundation

/// What the lock screen shows. Kept small: iOS allows a Live Activity 4 KB.
public struct GlucoseGlance: Codable, Hashable, Sendable {
    public static let span: TimeInterval = 3 * 3600
    static let spacing: TimeInterval = 5 * 60
    /// Points further apart are not joined: nothing was measured in between.
    static let longestJoin = 20

    public struct Point: Identifiable, Equatable, Sendable {
        public let id: Date
        public let value: Int
        public let segment: Int
    }

    public let value: Int
    public let trend: GlucoseTrend?
    public let measuredAt: Date
    public let lowLimit: Int
    /// Where sport mode warns, nil while it is off.
    public let sportLimit: Int?
    /// The lowest high step, nil while the high alert is off.
    public let highLimit: Int?
    public var open: GlucosePhase?
    public var acknowledged: GlucosePhase?
    public var sport: Bool
    /// Active insulin in units, nil when none was ever entered.
    public let insulin: Double?
    /// Minutes before `measuredAt`, oldest first, with the value at the same place in `values`.
    let minutes: [Int]
    let values: [Int]

    public init(reading: GlucoseReading, history: [GlucoseReading], lowLimit: Int, sportLimit: Int?, highLimit: Int?,
                open: GlucosePhase?, acknowledged: GlucosePhase?, sport: Bool, insulin: Double?) {
        value = reading.milligramsPerDeciliter
        trend = reading.trend
        measuredAt = reading.measuredAt
        self.lowLimit = lowLimit
        self.sportLimit = sportLimit
        self.highLimit = highLimit
        self.open = open
        self.acknowledged = acknowledged
        self.sport = sport
        self.insulin = insulin.map { ($0 * 10).rounded() / 10 }
        var kept = [reading]
        for older in history.sorted(by: { $0.measuredAt > $1.measuredAt })
        where reading.measuredAt.timeIntervalSince(older.measuredAt) <= Self.span
            && kept[kept.count - 1].measuredAt.timeIntervalSince(older.measuredAt) >= Self.spacing - 30 {
            kept.append(older)
        }
        kept.reverse()
        minutes = kept.map { Int((reading.measuredAt.timeIntervalSince($0.measuredAt) / 60).rounded()) }
        values = kept.map(\.milligramsPerDeciliter)
    }

    public var points: [Point] {
        var segment = 0
        var previous: Int?
        return zip(minutes, values).map { minute, value in
            if let previous, previous - minute > Self.longestJoin { segment += 1 }
            previous = minute
            return Point(id: measuredAt.addingTimeInterval(Double(-minute) * 60), value: value, segment: segment)
        }
    }

    public var level: GlucoseLevel { GlucoseLevel(milligramsPerDeciliter: value, preWarningUpTo: lowLimit) }

    /// From then on the value says nothing about now.
    public var outdatedAt: Date { measuredAt.addingTimeInterval(GlucoseAlarm.oldest) }
}
