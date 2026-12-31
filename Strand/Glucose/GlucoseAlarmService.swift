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
    private static let notification = "glucose-alert"
    private static let seenAction = "glucose-seen"

    @Published private(set) var settings = GlucoseAlarmSettings()
    @Published private(set) var sportActive = false
    /// Nil during a workout, which has no fixed end.
    @Published private(set) var sportEnds: Date?
    @Published private(set) var testAt: Date?
    /// The alert waiting to be acknowledged, and the one that is quiet because it was.
    @Published private(set) var openAlert: GlucosePhase?
    @Published private(set) var acknowledgedAlert: GlucosePhase?

    /// Set by `GlucoseService`: whether the strap has to stay awake may have changed.
    var needsChanged: (() -> Void)?

    private var alarm = GlucoseAlarm()
    private var sport = SportMode()
    private var lastPacket: Date?
    private weak var ble: BLEManager?
    private weak var live: LiveState?
    private var workouts: AnyCancellable?
    private var buzzing: Task<Void, Never>?
    /// The strap may still be moving a while after the last command.
    private var buzzEnds: Date?

    private init() { load() }

    /// Also called after the first unlock: before it iOS hands out empty preferences.
    func load() {
        settings = Self.read(Self.settingsKey) ?? GlucoseAlarmSettings()
        alarm = Self.read(Self.stateKey) ?? GlucoseAlarm()
        sport = Self.read(Self.sportKey) ?? SportMode()
        updateSport(now: Date())
        updateAlert(now: Date())
    }

    func attach(ble: BLEManager, live: LiveState, workoutRunning: AnyPublisher<Bool, Never>) {
        self.ble = ble
        self.live = live
        Self.registerSeenAction()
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
        testAt != nil || (settings.enabled && (settings.sportAutomatic || sportActive))
    }

    /// The limit of the low alert, or the usual one while the alert is off.
    var lowLimit: Int {
        settings.enabled && settings.lowEnabled ? settings.lowAt : GlucoseLevel.preWarningUpTo
    }

    /// Where sport mode warns in addition; nil while it does not.
    var sportLimit: Int? {
        settings.enabled && sportActive && settings.sportLowAt > lowLimit ? settings.sportLowAt : nil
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
            updateAlert(now: Date())
            try? await Task.sleep(nanoseconds: 15_000_000_000)
        }
    }

    /// Signed out: an alert of the old account must not continue.
    func reset() {
        alarm = GlucoseAlarm()
        Self.write(alarm, Self.stateKey)
        updateAlert(now: Date())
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
        updateAlert(now: now)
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
        updateAlert(now: now)
        if let alert { deliver(alert) }
    }

    private func updateAlert(now: Date) {
        let open = alarm.open(at: now), acknowledged = alarm.acknowledged(at: now)
        if open != openAlert { openAlert = open }
        if acknowledged != acknowledgedAlert { acknowledgedAlert = acknowledged }
    }

    /// "Alert seen": quiet until the value was back in range. Returns false when no alert is open.
    @discardableResult
    func acknowledge() -> Bool {
        let now = Date()
        guard alarm.acknowledge(now: now) else {
            updateAlert(now: now)
            return false
        }
        Self.write(alarm, Self.stateKey)
        updateAlert(now: now)
        stopBuzz()
        UNUserNotificationCenter.current().removeDeliveredNotifications(withIdentifiers: [Self.notification])
        GlucoseService.shared.log.append(PollLogEntry(at: now, event: .alert, detail: "seen"))
        return true
    }

    /// Double tap on the strap. Returns true when it was meant for an alert, so nothing else should happen.
    func handleDoubleTap() -> Bool {
        let wasBuzzing = isBuzzing
        guard acknowledge() else {
            // Also ends a pattern that is only being tried out.
            if wasBuzzing { stopBuzz() }
            return wasBuzzing
        }
        // The answer on the wrist; after a pattern that was cut off it needs a moment of silence first.
        DispatchQueue.main.asyncAfter(deadline: .now() + (wasBuzzing ? 1.5 : 0)) { [weak self] in
            self?.send(.pattern(id: 2, loops: 1))
        }
        return true
    }

    // MARK: - Buzz

    private var isBuzzing: Bool { buzzEnds.map { Date() < $0 } ?? false }

    /// Returns false when the strap cannot be reached.
    func tryOut(_ buzz: StrapBuzz) -> Bool {
        guard let live, live.connected, live.bonded else { return false }
        play(buzz)
        return true
    }

    private func play(_ buzz: StrapBuzz) {
        buzzing?.cancel()
        buzzEnds = Date().addingTimeInterval((buzz.steps.last?.at ?? 0) + 4)
        buzzing = Task { [weak self] in
            // Without the stream iOS could pause the app in the middle.
            let time = BackgroundTime(name: "noop.glucose.buzz")
            defer { time.end() }
            var passed: TimeInterval = 0
            for step in buzz.steps {
                if step.at > passed { try? await Task.sleep(nanoseconds: UInt64((step.at - passed) * 1_000_000_000)) }
                guard !Task.isCancelled else { return }
                passed = step.at
                self?.send(step.command)
            }
        }
    }

    private func stopBuzz() {
        guard isBuzzing else { return }
        buzzing?.cancel()
        buzzEnds = nil
        ble?.send(.stopHaptics, payload: [0x00])
    }

    private func send(_ command: StrapBuzz.Command) {
        switch command {
        case .full: ble?.buzzStrapOnce()
        case .pattern(let id, let loops):
            ble?.send(.runHapticsPattern, payload: [id, loops, 0, 0, 0], writeType: .withResponse)
        }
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
                log: "test", buzz: isNight ? settings.buzzLowNight : settings.buzzLow)
    }

    // MARK: - Delivery

    private func deliver(_ alert: GlucoseAlert) {
        let buzz = settings.buzz(for: alert, night: isNight)
        switch alert {
        case .low(let value, _):
            deliver(title: String(localized: "\(value) mg/dL, low"), body: String(localized: "Seen it? Double-tap the strap."),
                    log: alert.logName, buzz: buzz, canAcknowledge: true)
        case .sport(let value):
            deliver(title: String(localized: "\(value) mg/dL during sport"),
                    body: String(localized: "Seen it? Double-tap the strap."), log: alert.logName, buzz: buzz, canAcknowledge: true)
        case .high(let value, let above, let minutes):
            let body = minutes > 0 ? String(localized: "At or above \(above) for \(minutes) min.")
                : String(localized: "Reached \(above).")
            deliver(title: String(localized: "\(value) mg/dL, high"), body: body, log: alert.logName,
                    buzz: buzz, canAcknowledge: true)
        case .noData:
            deliver(title: String(localized: "No glucose values"),
                    body: String(localized: "Nothing new for 15 minutes. NOOP cannot warn you right now."),
                    log: alert.logName, buzz: buzz)
        }
    }

    private var isNight: Bool { PollSchedule.isNight(Date(), calendar: .current) }

    private func deliver(title: String, body: String, log: String, buzz: StrapBuzz, canAcknowledge: Bool = false) {
        let onWrist = live.map { $0.connected && $0.bonded && $0.worn } ?? false
        if onWrist { play(buzz) }
        GlucoseService.shared.log.append(PollLogEntry(at: Date(), event: .alert, detail: "\(log), \(onWrist ? "strap" : "phone")"))
        guard settings.notify || !onWrist else { return }
        let content = UNMutableNotificationContent()
        content.title = title
        content.body = body
        // The strap already buzzed; a sound is only needed when it could not.
        content.sound = onWrist ? nil : .default
        if canAcknowledge { content.categoryIdentifier = Self.notification }
        // One identifier, so the newest alert replaces the one before.
        UNUserNotificationCenter.current()
            .add(UNNotificationRequest(identifier: Self.notification, content: content, trigger: nil))
    }

    /// The button on the notification. It works on a locked iPhone, unlike one in a Live Activity.
    private static func registerSeenAction() {
        let seen = UNNotificationAction(identifier: seenAction, title: String(localized: "Alert seen"), options: [])
        UNUserNotificationCenter.current().setNotificationCategories([
            UNNotificationCategory(identifier: notification, actions: [seen], intentIdentifiers: [], options: []),
        ])
    }

    /// Called for every answered notification of the app.
    func handle(action: String) {
        if action == Self.seenAction { acknowledge() }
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
