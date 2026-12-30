import Foundation

/// Decides whether sport mode is on: started by hand, by a workout, or by a pulse that stays up.
public struct SportMode: Codable, Equatable, Sendable {
    /// A pause at a traffic light does not end a run of high pulse; a longer one does.
    static let shortPause: TimeInterval = 2 * 60

    private var manualUntil: Date?
    private var workout = false
    private var automatic = false
    private var highSince: Date?
    private var lastHigh: Date?
    /// Stopped by hand: the same effort must not switch it on again.
    private var blocked = false

    public init() {}

    public var isWorkout: Bool { workout }

    public func isActive(at now: Date, settings: GlucoseAlarmSettings) -> Bool {
        if workout { return true }
        if let manualUntil, now < manualUntil { return true }
        return settings.sportAutomatic && automatic && isRecent(now, settings)
    }

    /// When it ends if the pulse stays down. Nil while off or during a workout, which has no fixed end.
    public func ends(at now: Date, settings: GlucoseAlarmSettings) -> Date? {
        guard !workout, isActive(at: now, settings: settings) else { return nil }
        let byPulse = settings.sportAutomatic && automatic
            ? lastHigh?.addingTimeInterval(Double(settings.sportEndAfter) * 60) : nil
        return [manualUntil, byPulse].compactMap { $0 }.max()
    }

    public mutating func pulse(_ bpm: Int, at now: Date, settings: GlucoseAlarmSettings) {
        // A time in the future means the clock was set back.
        if let lastHigh, lastHigh > now { self.lastHigh = nil; highSince = nil }
        if !isRecent(now, settings) { automatic = false; blocked = false }
        guard bpm >= settings.sportPulse else { return }
        if lastHigh.map({ now.timeIntervalSince($0) > Self.shortPause }) ?? true { highSince = now }
        let since = highSince ?? now
        highSince = since
        lastHigh = now
        if !blocked, now.timeIntervalSince(since) >= Double(settings.sportAfter) * 60 { automatic = true }
    }

    public mutating func start(at now: Date, settings: GlucoseAlarmSettings) {
        blocked = false
        manualUntil = now.addingTimeInterval(Double(settings.sportManual) * 60)
    }

    public mutating func stop() {
        manualUntil = nil
        workout = false
        automatic = false
        highSince = nil
        blocked = lastHigh != nil
    }

    public mutating func workoutStarted() {
        blocked = false
        workout = true
    }

    /// The value keeps falling after the effort, so the earlier warning stays for a while.
    public mutating func workoutEnded(at now: Date, settings: GlucoseAlarmSettings) {
        guard workout else { return }
        workout = false
        manualUntil = now.addingTimeInterval(Double(settings.sportEndAfter) * 60)
    }

    private func isRecent(_ now: Date, _ settings: GlucoseAlarmSettings) -> Bool {
        guard let lastHigh else { return false }
        return now.timeIntervalSince(lastHigh) < Double(settings.sportEndAfter) * 60
    }
}
