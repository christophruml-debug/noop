import Foundation
import Combine
import GlucoseKit
#if os(iOS)
import UIKit
#endif

/// Holds the newest glucose value and fetches the next one. Requests run one at a time.
@MainActor
final class GlucoseService: ObservableObject {
    static let shared = GlucoseService()

    private static let backgroundKey = "glucose.background"
    private static let allDayKey = "glucose.allDay"
    private static let lockScreenKey = "glucose.lockScreen"
    /// For all requests of one attempt together. iOS grants about 30 seconds in the background.
    private static let timeLimit: TimeInterval = 15

    @Published private(set) var reading: GlucoseReading?
    @Published private(set) var history: [GlucoseReading] = []
    @Published private(set) var problem: LinkUpError?
    @Published private(set) var isLoading = false
    @Published private(set) var signedInEmail: String?
    @Published private(set) var schedule: PollSchedule
    /// Show value and curve on the Lock Screen, iPhone only.
    @Published private(set) var lockScreen: Bool

    let log: PollLog

    /// Set by the lock screen display: it needs the curve although nobody has the app open.
    var showsCurve: () -> Bool = { false }

    private var client: LinkUpClient?
    /// The client whose request is under way. Signing out clears it, so a new account never waits for the old one.
    private var running: LinkUpClient?
    private var savedSession: LinkUpSession?
    private var lastAttempt: Date?
    private var failures = 0
    private var lastHistory: Date?

    private weak var ble: BLEManager?
    private weak var live: LiveState?
    private var cancellables: Set<AnyCancellable> = []

    private init() {
        let defaults = UserDefaults.standard
        schedule = PollSchedule(enabled: defaults.object(forKey: Self.backgroundKey) as? Bool ?? true,
                                allDay: defaults.bool(forKey: Self.allDayKey))
        lockScreen = defaults.object(forKey: Self.lockScreenKey) as? Bool ?? true
        let folder = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory
        log = PollLog(url: folder.appendingPathComponent("Glucose/poll-log.jsonl"))
        signedInEmail = GlucoseCredentialStore.credentials?.email
    }

    // MARK: - Strap

    /// Lets the strap set the pace: while its stream is open, iOS keeps waking the app for each packet.
    func attach(ble: BLEManager, live: LiveState, workoutRunning: AnyPublisher<Bool, Never>) {
        self.ble = ble
        self.live = live
        let alarms = GlucoseAlarmService.shared
        alarms.needsChanged = { [weak self] in self?.alarmNeedsChanged() }
        alarms.attach(ble: ble, live: live, workoutRunning: workoutRunning)
        schedule.neededByAlarms = alarms.needsStream
        cancellables = []
        ble.glucoseWantsStream = { [weak self] in self?.wantsStream ?? false }
        // Every packet, not `live.$heartRate`: that one stays silent while the pulse does not change.
        ble.onStrapData = { [weak self] in self?.strapData() }
        live.$lastSyncedAt.dropFirst().compactMap { $0 }.removeDuplicates()
            .sink { [weak self] _ in self?.trigger(.sync) }
            .store(in: &cancellables)
        live.$connected.dropFirst().removeDuplicates()
            .sink { [weak self] connected in
                guard let self, self.signedInEmail != nil, self.schedule.enabled else { return }
                self.log.append(PollLogEntry(at: Date(), event: connected ? .strapConnected : .strapDisconnected))
            }
            .store(in: &cancellables)
        #if os(iOS)
        // iOS can start the app after a reboot before the first unlock, when the Keychain is still closed.
        NotificationCenter.default.publisher(for: UIApplication.protectedDataDidBecomeAvailableNotification)
            .sink { [weak self] _ in
                guard let self, self.signedInEmail == nil else { return }
                self.signedInEmail = GlucoseCredentialStore.credentials?.email
                GlucoseAlarmService.shared.load()
                self.alarmNeedsChanged()
                self.ble?.reevaluateBackgroundStream()
            }
            .store(in: &cancellables)
        #endif
    }

    private var wantsStream: Bool {
        signedInEmail != nil && schedule.wantsStream(at: Date(), calendar: .current)
    }

    private func strapData() {
        guard signedInEmail != nil else { return }
        GlucoseAlarmService.shared.packet(expectsValues: wantsStream)
        trigger(.strapData)
    }

    private func alarmNeedsChanged() {
        let needed = GlucoseAlarmService.shared.needsStream
        guard needed != schedule.neededByAlarms else { return }
        schedule.neededByAlarms = needed
        ble?.reevaluateBackgroundStream()
    }

    /// Called for every packet of the strap, so the cheap checks come first.
    private func trigger(_ cause: PollTrigger) {
        guard signedInEmail != nil, running == nil, isDue,
              schedule.allows(cause, at: Date(), calendar: .current) else { return }
        Task { await refresh(cause) }
    }

    private var isDue: Bool {
        PollPolicy.isDue(at: Date(), after: lastAttempt, failures: failures, error: problem)
    }

    // MARK: - Settings

    func setBackground(_ on: Bool) {
        // A new measurement: nights while it was off would otherwise look like failed ones.
        if on, !schedule.enabled { log.clear() }
        schedule.enabled = on
        UserDefaults.standard.set(on, forKey: Self.backgroundKey)
        ble?.reevaluateBackgroundStream()
    }

    func setAllDay(_ on: Bool) {
        schedule.allDay = on
        UserDefaults.standard.set(on, forKey: Self.allDayKey)
        ble?.reevaluateBackgroundStream()
    }

    func setLockScreen(_ on: Bool) {
        UserDefaults.standard.set(on, forKey: Self.lockScreenKey)
        lockScreen = on
    }

    func recentNights() -> [PollNight] {
        PollNight.recent(3, in: log.entries, now: Date(), calendar: .current)
    }

    // MARK: - Account

    /// Returns false when the Keychain refused to store the data.
    func signIn(email: String, password: String) async -> Bool {
        let credentials = LinkUpCredentials(email: email.trimmingCharacters(in: .whitespacesAndNewlines),
                                            password: password)
        GlucoseCredentialStore.clear()
        guard GlucoseCredentialStore.save(credentials) else { return false }
        reset()
        signedInEmail = credentials.email
        ble?.reevaluateBackgroundStream()
        await refresh(.manual)
        return true
    }

    func signOut() {
        GlucoseCredentialStore.clear()
        reset()
        signedInEmail = nil
        ble?.reevaluateBackgroundStream()
    }

    private func reset() {
        history = []
        lastHistory = nil
        client = nil
        running = nil
        savedSession = nil
        isLoading = false
        reading = nil
        problem = nil
        lastAttempt = nil
        failures = 0
        log.clear()
        GlucoseAlarmService.shared.reset()
    }

    // MARK: - Requests

    /// `.manual` is the person pressing the button; it skips the pause but not a server rate limit.
    func refresh(_ cause: PollTrigger) async {
        guard running == nil, signedInEmail != nil else { return }
        guard cause == .manual || isDue else {
            // The strap may already have fetched the value of this minute; the curve still needs its past.
            if cause == .screen, reading != nil, let client { await loadHistory(client) }
            return
        }
        guard let active = client ?? makeClient() else { return }
        client = active
        running = active
        isLoading = true
        lastAttempt = Date()
        let assertion = BackgroundTime(name: "noop.glucose")
        defer {
            assertion.end()
            if running === active {
                running = nil
                isLoading = false
            }
        }
        let result: Result<GlucoseReading, LinkUpError>
        do {
            result = .success(try await active.latestReading(within: Self.timeLimit))
        } catch {
            result = .failure(error as? LinkUpError ?? .offline)
        }
        let session = await active.session
        // Signed out or switched accounts while the request ran: drop the answer.
        guard client === active else { return }
        if session != savedSession {
            GlucoseCredentialStore.save(session: session)
            savedSession = session
        }
        record(result, cause)
        switch result {
        case .success(let value):
            reading = value
            problem = nil
            failures = 0
            history = GlucoseHistory.merge(history, [value], now: Date())
            GlucoseAlarmService.shared.evaluate(value)
            // In the background the values add up to a curve by themselves; only a restart leaves it empty.
            if cause == .screen || cause == .manual || (showsCurve() && isCurveOld) { await loadHistory(active) }
        case .failure(let error):
            problem = error
            failures += 1
        }
    }

    private func makeClient() -> LinkUpClient? {
        guard let credentials = GlucoseCredentialStore.credentials else { return nil }
        savedSession = GlucoseCredentialStore.session
        return LinkUpClient(credentials: credentials, transport: URLSessionTransport(), session: savedSession)
    }

    /// The curve changes slowly, so it is fetched less often. A failure leaves the current value alone.
    private func loadHistory(_ active: LinkUpClient) async {
        if let lastHistory, abs(Date().timeIntervalSince(lastHistory)) < 5 * 60 { return }
        lastHistory = Date()
        guard let earlier = try? await active.history(), client === active else { return }
        history = GlucoseHistory.merge(history, earlier, now: Date())
    }

    private var isCurveOld: Bool {
        lastHistory.map { abs(Date().timeIntervalSince($0)) > 30 * 60 } ?? true
    }

    private func record(_ result: Result<GlucoseReading, LinkUpError>, _ cause: PollTrigger) {
        let now = Date()
        let battery = live?.connected == true ? live?.batteryPct.map { Int($0.rounded()) } : nil
        switch result {
        case .success(let value):
            log.append(PollLogEntry(at: now, event: .success, trigger: cause,
                                    readingAge: Int(now.timeIntervalSince(value.measuredAt)), strapBattery: battery))
        case .failure(let error):
            log.append(PollLogEntry(at: now, event: .failure, trigger: cause,
                                    detail: error.logName, strapBattery: battery))
        }
    }
}

/// Asks iOS not to suspend the app until `end()`. Does nothing on the Mac.
@MainActor
final class BackgroundTime {
    #if os(iOS)
    private var id: UIBackgroundTaskIdentifier = .invalid

    init(name: String) {
        id = UIApplication.shared.beginBackgroundTask(withName: name) { [weak self] in
            // iOS calls this on the main thread and ends the app if the task stays open.
            MainActor.assumeIsolated { self?.end() }
        }
    }

    func end() {
        guard id != .invalid else { return }
        UIApplication.shared.endBackgroundTask(id)
        id = .invalid
    }
    #else
    init(name: String) {}
    func end() {}
    #endif
}
