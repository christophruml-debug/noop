import Combine
import Foundation
import GlucoseKit
import UserNotifications

/// Fork only: buzzes the strap for low and high glucose and keeps sport mode. `GlucoseService` feeds it
/// with values and with the strap's pace.
@MainActor
final class GlucoseAlarmService: ObservableObject {
    static let shared = GlucoseAlarmService()

    private static let settingsKey = "glucose.alarm.settings"
    private static let stateKey = "glucose.alarm.state"
    private static let sportKey = "glucose.alarm.sport"
    private static let testDelay: TimeInterval = 60

    @Published private(set) var settings = GlucoseAlarmSettings()
    @Published private(set) var sportActive = false
    /// Nil during a workout, which has no fixed end.
    @Published private(set) var sportEnds: Date?
    @Published private(set) var testAt: Date?

    /// Set by `GlucoseService`: whether the strap has to stay awake may have changed.
    var needsChanged: (() -> Void)?

    private var alarm = GlucoseAlarm()
    private var sport = SportMode()
    private var lastPacket: Date?
    private weak var ble: BLEManager?
    private weak var live: LiveState?
    private var workouts: AnyCancellable?

    private init() { load() }

    /// Also called after the first unlock: before it iOS hands out empty preferences.
    func load() {
        settings = Self.read(Self.settingsKey) ?? GlucoseAlarmSettings()
        alarm = Self.read(Self.stateKey) ?? GlucoseAlarm()
        sport = Self.read(Self.sportKey) ?? SportMode()
        updateSport(now: Date())
    }

    func attach(ble: BLEManager, live: LiveState, workoutRunning: AnyPublisher<Bool, Never>) {
        self.ble = ble
        self.live = live
        var first = true
        workouts = workoutRunning.removeDuplicates().sink { [weak self] running in
            guard let self else { return }
            defer { first = false }
            // A workout restored after a restart keeps the stored state, which may say "stopped by hand".
            if running, first { return }
            if running { self.sport.workoutStarted() } else { self.sport.workoutEnded(at: Date(), settings: self.settings) }
            self.sportChanged()
        }
    }

    /// Whether the strap's stream has to stay open outside the night as well.
    var needsStream: Bool {
        testAt != nil || (settings.enabled && settings.lowEnabled && (settings.sportAutomatic || sportActive))
    }

    /// The limit of the low alert right now, or the usual one while the alert is off.
    var warnLimit: Int {
        settings.enabled && settings.lowEnabled ? settings.lowLimit(sport: sportActive) : GlucoseLevel.preWarningUpTo
    }

    // MARK: - Settings

    func change(_ change: (inout GlucoseAlarmSettings) -> Void) {
        var new = settings
        change(&new)
        guard new != settings else { return }
        settings = new
        Self.write(new, Self.settingsKey)
        updateSport(now: Date())
        needsChanged?()
    }

    func startSport() {
        sport.start(at: Date(), settings: settings)
        sportChanged()
    }

    func stopSport() {
        sport.stop()
        sportChanged()
    }

    private func sportChanged() {
        Self.write(sport, Self.sportKey)
        updateSport(now: Date())
        needsChanged?()
    }

    private func updateSport(now: Date) {
        let active = sport.isActive(at: now, settings: settings)
        let ends = sport.ends(at: now, settings: settings)
        // While the pulse is up the end moves with every packet; minutes are enough for the screen.
        if active != sportActive { sportActive = active }
        if ends.map({ Int($0.timeIntervalSince1970 / 60) }) != sportEnds.map({ Int($0.timeIntervalSince1970 / 60) }) {
            sportEnds = ends
        }
    }

    /// Keeps the shown state right while a screen is open, also without a strap.
    func watchSport() async {
        while !Task.isCancelled {
            updateSport(now: Date())
            try? await Task.sleep(nanoseconds: 15_000_000_000)
        }
    }

    /// Signed out: an alert of the old account must not continue.
    func reset() {
        alarm = GlucoseAlarm()
        Self.write(alarm, Self.stateKey)
    }

    // MARK: - Events

    /// Called for every packet of the strap, several per second. `expectsValues`: values are due each minute.
    func packet(expectsValues: Bool) {
        let now = Date()
        if let lastPacket, lastPacket <= now, now.timeIntervalSince(lastPacket) < 5 { return }
        lastPacket = now
        let before = sport
        if let bpm = live?.heartRate { sport.pulse(bpm, at: now, settings: settings) }
        let wasActive = sportActive
        updateSport(now: now)
        if sport != before { Self.write(sport, Self.sportKey) }
        if sportActive != wasActive { needsChanged?() }
        runTestIfDue()
        if expectsValues, let alert = alarm.tick(now: now, settings: settings) {
            Self.write(alarm, Self.stateKey)
            deliver(alert)
        }
    }

    func evaluate(_ reading: GlucoseReading) {
        let now = Date()
        updateSport(now: now)
        let before = alarm
        let alert = alarm.evaluate(reading, now: now, sport: sportActive, settings: settings, calendar: .current)
        if alarm != before { Self.write(alarm, Self.stateKey) }
        if let alert { deliver(alert) }
    }

    /// Double tap on the strap. Returns true when it silenced a low alert, so nothing else should happen.
    func handleDoubleTap() -> Bool {
        guard alarm.snooze(now: Date(), settings: settings) else { return false }
        Self.write(alarm, Self.stateKey)
        shortBuzz()
        return true
    }

    // MARK: - Test

    func startTest() {
        let due = Date().addingTimeInterval(Self.testDelay)
        testAt = due
        needsChanged?()
        Task { [weak self] in
            try? await Task.sleep(nanoseconds: UInt64((Self.testDelay + 0.5) * 1_000_000_000))
            self?.runTestIfDue()
        }
    }

    /// From the timer, or from the strap's packets when iOS paused the timer.
    private func runTestIfDue() {
        guard let testAt, Date() >= testAt else { return }
        self.testAt = nil
        needsChanged?()
        deliver(title: String(localized: "Test alert"), body: String(localized: "This is how a low alert feels."),
                log: "test") { self.lowBuzz() }
    }

    // MARK: - Delivery

    private func deliver(_ alert: GlucoseAlert) {
        switch alert {
        case .low(let value, let level):
            let title = level == .sport ? String(localized: "\(value) mg/dL during sport") : String(localized: "\(value) mg/dL, low")
            deliver(title: title, body: String(localized: "Double-tap the strap for \(settings.snooze) min of quiet."),
                    log: alert.logName) { self.lowBuzz() }
        case .high(let value, let above, let minutes):
            let body = minutes > 0 ? String(localized: "At or above \(above) for \(minutes) min.")
                : String(localized: "Reached \(above).")
            deliver(title: String(localized: "\(value) mg/dL, high"), body: body, log: alert.logName) {
                self.ble?.buzzStrapOnce()
            }
        case .noData:
            deliver(title: String(localized: "No glucose values"),
                    body: String(localized: "Nothing new for 15 minutes. NOOP cannot warn you right now."),
                    log: alert.logName) { self.shortBuzz() }
        }
    }

    private func deliver(title: String, body: String, log: String, buzz: () -> Void) {
        let onWrist = live.map { $0.connected && $0.bonded && $0.worn } ?? false
        if onWrist { buzz() }
        GlucoseService.shared.log.append(PollLogEntry(at: Date(), event: .alert, detail: "\(log), \(onWrist ? "strap" : "phone")"))
        guard settings.notify || !onWrist else { return }
        let content = UNMutableNotificationContent()
        content.title = title
        content.body = body
        // The strap already buzzed; a sound is only needed when it could not.
        content.sound = onWrist ? nil : .default
        // One identifier, so the newest alert replaces the one before.
        UNUserNotificationCenter.current()
            .add(UNNotificationRequest(identifier: "glucose-alert", content: content, trigger: nil))
    }

    /// Twice, so it can be told from a high alert without looking.
    private func lowBuzz() {
        ble?.buzzStrapOnce()
        DispatchQueue.main.asyncAfter(deadline: .now() + 4) { [weak self] in self?.ble?.buzzStrapOnce() }
    }

    private func shortBuzz() {
        ble?.send(.runHapticsPattern, payload: [2, 1, 0, 0, 0], writeType: .withResponse)
    }

    static func requestAuthorization() {
        UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound]) { _, _ in }
    }

    // MARK: - Storage

    private static func read<T: Decodable>(_ key: String) -> T? {
        UserDefaults.standard.data(forKey: key).flatMap { try? JSONDecoder().decode(T.self, from: $0) }
    }

    private static func write<T: Encodable>(_ value: T, _ key: String) {
        if let data = try? JSONEncoder().encode(value) { UserDefaults.standard.set(data, forKey: key) }
    }
}
