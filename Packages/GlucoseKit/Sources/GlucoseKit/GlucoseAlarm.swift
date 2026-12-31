import Foundation

public enum LowLevel: Int, Codable, Comparable, Sendable {
    /// Between the normal limit and the earlier one of sport mode.
    case sport, low
    /// Below 65, where the Libre app sounds its own alarm.
    case urgent

    public static func < (a: LowLevel, b: LowLevel) -> Bool { a.rawValue < b.rawValue }
}

public enum GlucoseAlert: Equatable, Sendable {
    case low(value: Int, level: LowLevel)
    /// `minutes` counts from the first value at or above the step's limit.
    case high(value: Int, above: Int, minutes: Int)
    case noData

    /// For the local log, without the value.
    public var logName: String {
        switch self {
        case .low(_, .sport): return "low sport"
        case .low: return "low"
        case .high: return "high"
        case .noData: return "no data"
        }
    }
}

/// Which alert the person can acknowledge, or has acknowledged.
public enum GlucosePhase: String, Codable, Sendable {
    case low, high
}

/// Turns readings into alerts. Pure and storable, so a restart neither repeats an alert nor forgets that
/// it was acknowledged. An acknowledged alert stays quiet until the value was back in range.
public struct GlucoseAlarm: Codable, Equatable, Sendable {
    /// An older reading says nothing about now.
    public static let oldest: TimeInterval = 10 * 60
    public static let noDataAfter: TimeInterval = 15 * 60
    /// How far above the limit a value counts as recovered; it has to do so twice in a row.
    static let lowMargin = 5
    /// A dip smaller than this does not end a high phase.
    static let highMargin = 10
    /// After a longer gap nobody knows whether the value stayed high.
    static let longestGap: TimeInterval = 90 * 60
    /// The same for a low value, which changes faster. An old acknowledgement must not hide a new low.
    static let longestLowGap: TimeInterval = 30 * 60
    /// By day values can be 15 minutes apart, and the alert has to stay acknowledgeable in between.
    static let acknowledgeable: TimeInterval = 30 * 60
    /// Requests are about a minute apart; this keeps "every 5 minutes" from becoming 6.
    static let tolerance: TimeInterval = 30

    private struct Low: Codable, Equatable, Sendable {
        var level: LowLevel
        var lastAlert: Date
        var recovered = 0
        /// Nothing up to this level alerts any more.
        var seen: LowLevel?
    }

    private struct High: Codable, Equatable, Sendable {
        var since: Date
        var lastAlert: Date?
    }

    private var lastReading: Date?
    private var low: Low?
    private var high: [UUID: High] = [:]
    private var highSeen = false
    private var noDataReported = false
    private var lastTick: Date?
    private var watchingSince: Date?

    public init() {}

    /// Nil also when `reading` was already evaluated.
    public mutating func evaluate(_ reading: GlucoseReading, now: Date, sport: Bool,
                                  settings: GlucoseAlarmSettings, calendar: Calendar) -> GlucoseAlert? {
        if let lastReading, lastReading > now.addingTimeInterval(Self.oldest) { self.lastReading = nil }
        let previous = lastReading
        guard reading.measuredAt > previous ?? .distantPast else { return nil }
        guard now.timeIntervalSince(reading.measuredAt) <= Self.oldest else { return nil }
        lastReading = reading.measuredAt
        noDataReported = false
        guard settings.enabled else {
            low = nil
            high = [:]
            highSeen = false
            return nil
        }
        if let previous, reading.measuredAt.timeIntervalSince(previous) > Self.longestLowGap { low = nil }
        // Both are always updated; a low value is the more pressing one.
        let lowAlert = evaluateLow(reading.milligramsPerDeciliter, now: now, sport: sport, settings: settings)
        let highAlert = evaluateHigh(reading, previous: previous, now: now, settings: settings, calendar: calendar)
        return lowAlert ?? highAlert
    }

    // MARK: - Low

    private mutating func evaluateLow(_ value: Int, now: Date, sport: Bool, settings: GlucoseAlarmSettings) -> GlucoseAlert? {
        guard settings.lowEnabled else {
            low = nil
            return nil
        }
        let limit = settings.lowLimit(sport: sport)
        guard value <= limit else {
            guard var current = low else { return nil }
            current.recovered = value >= limit + Self.lowMargin ? current.recovered + 1 : 0
            low = current.recovered >= 2 ? nil : current
            return nil
        }
        let level: LowLevel = value < GlucoseLevel.lowBelow ? .urgent : value <= settings.lowAt ? .low : .sport
        guard var current = low else {
            low = Low(level: level, lastAlert: now)
            return .low(value: value, level: level)
        }
        current.recovered = 0
        let worse = level > current.level
        if worse {
            current.level = level
        } else if level < current.level, value >= upperEdge(of: current.level, settings) + Self.lowMargin {
            // Only a clear rise counts as better, or a value swinging around the limit would alert each minute.
            current.level = level
            // Back above the normal limit during sport: the next real low is a new one.
            if level == .sport, current.seen != nil { current.seen = .sport }
        }
        let pause = Double(current.level == .sport ? settings.sportRepeat : settings.lowRepeat) * 60
        let since = now.timeIntervalSince(current.lastAlert)
        // A negative time means the clock was set back.
        let due = worse || (pause > 0 && (since < 0 || since >= pause - Self.tolerance))
        guard due, current.seen.map({ current.level > $0 }) ?? true else {
            low = current
            return nil
        }
        current.lastAlert = now
        low = current
        return .low(value: value, level: level)
    }

    private func upperEdge(of level: LowLevel, _ settings: GlucoseAlarmSettings) -> Int {
        level == .urgent ? GlucoseLevel.lowBelow : settings.lowAt
    }

    // MARK: - Acknowledging

    /// The alert that waits to be acknowledged. A high value that was never reported, as at night, is none.
    public func open(at now: Date) -> GlucosePhase? {
        guard isCurrent(now) else { return nil }
        if let low, low.seen.map({ low.level > $0 }) ?? true { return .low }
        return !highSeen && high.values.contains { $0.lastAlert != nil } ? .high : nil
    }

    /// The alert that is quiet because it was acknowledged.
    public func acknowledged(at now: Date) -> GlucosePhase? {
        guard isCurrent(now), open(at: now) == nil else { return nil }
        return low?.seen != nil ? .low : highSeen ? .high : nil
    }

    /// Returns false when nothing is open.
    public mutating func acknowledge(now: Date) -> Bool {
        guard let phase = open(at: now) else { return false }
        switch phase {
        // Seeing the early warning of sport mode says nothing about a real low later on.
        case .low:
            let level = low?.level
            low?.seen = level == .sport ? .sport : .urgent
        case .high: highSeen = true
        }
        return true
    }

    private func isCurrent(_ now: Date) -> Bool {
        lastReading.map { now.timeIntervalSince($0) <= Self.acknowledgeable } ?? false
    }

    // MARK: - High

    private mutating func evaluateHigh(_ reading: GlucoseReading, previous: Date?, now: Date,
                                       settings: GlucoseAlarmSettings, calendar: Calendar) -> GlucoseAlert? {
        guard settings.highEnabled else {
            high = [:]
            highSeen = false
            return nil
        }
        let value = reading.milligramsPerDeciliter
        let gap = previous.map { reading.measuredAt.timeIntervalSince($0) > Self.longestGap } ?? false
        if gap, highSeen {
            high = [:]
            highSeen = false
        }
        var due: [HighStep] = []
        for step in settings.highSteps {
            guard value >= step.above else {
                if value < step.above - Self.highMargin { high[step.id] = nil }
                continue
            }
            var run = high[step.id] ?? High(since: reading.measuredAt)
            if gap { run.since = reading.measuredAt }
            high[step.id] = run
            guard reading.measuredAt.timeIntervalSince(run.since) >= Double(step.after) * 60 - (step.after > 0 ? Self.tolerance : 0)
            else { continue }
            if let last = run.lastAlert {
                let since = now.timeIntervalSince(last)
                guard step.repeatEvery > 0, since < 0 || since >= Double(step.repeatEvery) * 60 - Self.tolerance else { continue }
            }
            due.append(step)
        }
        high = high.filter { entry in settings.highSteps.contains { $0.id == entry.key } }
        if high.isEmpty { highSeen = false }
        guard !highSeen else { return nil }
        // At night nothing is marked as reported, so a value still high in the morning is reported then.
        guard settings.highAtNight || !PollSchedule.isNight(now, calendar: calendar) else { return nil }
        guard let top = due.max(by: { ($0.above, $0.after) < ($1.above, $1.after) }), let run = high[top.id] else { return nil }
        for step in due { high[step.id]?.lastAlert = now }
        return .high(value: value, above: top.above, minutes: Int(reading.measuredAt.timeIntervalSince(run.since) / 60))
    }

    // MARK: - No data

    /// Call regularly while values are expected each minute. Reports once per gap.
    public mutating func tick(now: Date, settings: GlucoseAlarmSettings) -> GlucoseAlert? {
        // After a pause of the app itself the first request deserves its time.
        if lastTick.map({ abs(now.timeIntervalSince($0)) > 5 * 60 }) ?? true { watchingSince = now }
        lastTick = now
        guard settings.enabled, settings.noDataEnabled, !noDataReported, let lastReading, let watchingSince,
              now.timeIntervalSince(max(lastReading, watchingSince)) >= Self.noDataAfter else { return nil }
        noDataReported = true
        return .noData
    }
}
