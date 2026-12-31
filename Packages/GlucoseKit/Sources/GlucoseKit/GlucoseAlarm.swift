import Foundation

public enum LowLevel: Int, Codable, Comparable, Sendable {
    case low
    /// Below 65, where the Libre app sounds its own alarm.
    case urgent

    public static func < (a: LowLevel, b: LowLevel) -> Bool { a.rawValue < b.rawValue }
}

public enum GlucoseAlert: Equatable, Sendable {
    case low(value: Int, level: LowLevel)
    /// The extra warning of sport mode, above the limit of the low alert.
    case sport(value: Int)
    /// `minutes` counts from the first value at or above the step's limit.
    case high(value: Int, above: Int, minutes: Int)
    case noData

    /// For the local log, without the value.
    public var logName: String {
        switch self {
        case .sport: return "sport"
        case .low: return "low"
        case .high: return "high"
        case .noData: return "no data"
        }
    }
}

/// Which alert the person can acknowledge, or has acknowledged.
public enum GlucosePhase: String, Codable, Sendable {
    case low, sport, high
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

    /// What decides whether a low value or sport warning speaks again.
    private struct Quiet: Codable, Equatable, Sendable {
        var lastAlert: Date
        var recovered = 0
        var seen = false

        /// A value above the limit. Returns true once the value counts as recovered.
        mutating func recovers(_ value: Int, limit: Int) -> Bool {
            recovered = value >= limit + GlucoseAlarm.lowMargin ? recovered + 1 : 0
            return recovered >= 2
        }

        func isDue(_ now: Date, every minutes: Int) -> Bool {
            let since = now.timeIntervalSince(lastAlert)
            // A negative time means the clock was set back.
            return minutes > 0 && (since < 0 || since >= Double(minutes) * 60 - GlucoseAlarm.tolerance)
        }
    }

    private struct Low: Codable, Equatable, Sendable {
        var level: LowLevel
        var quiet: Quiet
    }

    private struct High: Codable, Equatable, Sendable {
        var since: Date
        var lastAlert: Date?
    }

    private var lastReading: Date?
    private var low: Low?
    private var sport: Quiet?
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
            self.sport = nil
            high = [:]
            highSeen = false
            return nil
        }
        if let previous, reading.measuredAt.timeIntervalSince(previous) > Self.longestLowGap {
            low = nil
            self.sport = nil
        }
        // All are always updated; a low value is the most pressing one, the extra warning of sport the least.
        let value = reading.milligramsPerDeciliter
        let lowAlert = evaluateLow(value, now: now, settings: settings)
        let sportAlert = evaluateSport(value, now: now, active: sport, lowAlerted: lowAlert != nil, settings: settings)
        let highAlert = evaluateHigh(reading, previous: previous, now: now, settings: settings, calendar: calendar)
        return lowAlert ?? highAlert ?? sportAlert
    }

    // MARK: - Low

    private mutating func evaluateLow(_ value: Int, now: Date, settings: GlucoseAlarmSettings) -> GlucoseAlert? {
        guard settings.lowEnabled else {
            low = nil
            return nil
        }
        guard value <= settings.lowAt else {
            if low?.quiet.recovers(value, limit: settings.lowAt) == true { low = nil }
            return nil
        }
        let level: LowLevel = value < GlucoseLevel.lowBelow ? .urgent : .low
        guard var current = low else {
            low = Low(level: level, quiet: Quiet(lastAlert: now))
            return .low(value: value, level: level)
        }
        current.quiet.recovered = 0
        let worse = level > current.level
        // Only a clear rise counts as better, or a value swinging around the limit would alert each minute.
        if worse || value >= GlucoseLevel.lowBelow + Self.lowMargin { current.level = level }
        let due = !current.quiet.seen && (worse || current.quiet.isDue(now, every: settings.lowRepeat))
        if due { current.quiet.lastAlert = now }
        low = current
        return due ? .low(value: value, level: level) : nil
    }

    // MARK: - Sport

    /// An extra warning between the two limits. It never changes the low alert, which takes over below its own.
    private mutating func evaluateSport(_ value: Int, now: Date, active: Bool, lowAlerted: Bool,
                                        settings: GlucoseAlarmSettings) -> GlucoseAlert? {
        guard active else {
            sport = nil
            return nil
        }
        guard value <= settings.sportLowAt else {
            if sport?.recovers(value, limit: settings.sportLowAt) == true { sport = nil }
            return nil
        }
        let covered = settings.lowEnabled && value <= settings.lowAt
        guard var current = sport else {
            sport = Quiet(lastAlert: now, seen: covered && low?.quiet.seen == true)
            return covered ? nil : .sport(value: value)
        }
        current.recovered = 0
        let due = !covered && !current.seen && current.isDue(now, every: settings.sportRepeat)
        if due || lowAlerted { current.lastAlert = now }
        sport = current
        return due ? .sport(value: value) : nil
    }

    // MARK: - Acknowledging

    /// The alert that waits to be acknowledged. A high value that was never reported, as at night, is none.
    public func open(at now: Date) -> GlucosePhase? {
        guard isCurrent(now) else { return nil }
        if let low, !low.quiet.seen { return .low }
        if let sport, !sport.seen { return .sport }
        return !highSeen && high.values.contains { $0.lastAlert != nil } ? .high : nil
    }

    /// The alert that is quiet because it was acknowledged.
    public func acknowledged(at now: Date) -> GlucosePhase? {
        guard isCurrent(now), open(at: now) == nil else { return nil }
        return low != nil ? .low : sport != nil ? .sport : highSeen ? .high : nil
    }

    /// Returns false when nothing is open.
    public mutating func acknowledge(now: Date) -> Bool {
        guard let phase = open(at: now) else { return false }
        switch phase {
        case .low:
            low?.quiet.seen = true
            sport?.seen = true
        // Seeing the extra warning of sport mode says nothing about a real low later on.
        case .sport: sport?.seen = true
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
