#if os(iOS)
import ActivityKit
import Combine
import Foundation
import GlucoseKit
import UIKit
import WidgetKit

/// Fork only: keeps the glucose display on the Lock Screen up to date and starts it again in time.
/// iOS lets an app start one only while it is on screen, or from a `LiveActivityIntent`.
@MainActor
final class GlucoseLiveActivityController {
    static let shared = GlucoseLiveActivityController()

    typealias Display = Activity<GlucoseActivityAttributes>

    private static let renewAfter: TimeInterval = 60 * 60
    /// iOS grants a widget 40 to 70 reloads a day.
    private static let widgetPause: TimeInterval = 20 * 60

    private let glucose = GlucoseService.shared
    private let alarms = GlucoseAlarmService.shared
    private let insulin = InsulinService.shared
    private let permission = ActivityAuthorizationInfo()
    private var changes: AnyCancellable?
    private var shown: GlucoseGlance?
    private var saved: GlucoseGlance?
    private var lastReload: Date?

    private init() {}

    /// Called once from the app's `init`, so it also runs when iOS starts NOOP in the background.
    func attach() {
        glucose.showsCurve = { [weak self] in self?.current != nil }
        GlucoseShared.seen = { [weak self] in
            GlucoseAlarmService.shared.acknowledge()
            _ = await self?.refresh()?.value
        }
        GlucoseShared.setSport = { [weak self] on in
            if on { GlucoseAlarmService.shared.startSport() } else { GlucoseAlarmService.shared.stopSport() }
            _ = await self?.refresh()?.value
        }
        // These report before the change; the hop to the next turn of the main queue sees it done.
        changes = Publishers.Merge3(glucose.objectWillChange, alarms.objectWillChange, insulin.objectWillChange)
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in self?.refresh() }
    }

    func appBecameActive() { refresh(onScreen: true) }

    /// From a shortcut: a fresh display with another eight hours, without opening NOOP.
    func renewFromShortcut() async -> Bool {
        guard glucose.lockScreen, permission.areActivitiesEnabled else { return false }
        if glucose.reading == nil { await glucose.refresh(.screen) }
        guard let glance = makeGlance() ?? current?.content.state else { return false }
        return await start(glance)?.value != nil
    }

    // MARK: - Display

    private var current: Display? {
        Display.activities.first { $0.activityState == .active || $0.activityState == .stale }
    }

    /// Nil before the first value.
    private func makeGlance() -> GlucoseGlance? {
        guard let reading = glucose.reading else { return nil }
        let settings = alarms.settings
        return GlucoseGlance(reading: reading, history: glucose.history, lowLimit: alarms.lowLimit, sportLimit: alarms.sportLimit,
                             highLimit: settings.enabled && settings.highEnabled ? settings.highSteps.map(\.above).min() : nil,
                             open: alarms.openAlert, acknowledged: alarms.acknowledgedAlert, sport: alarms.sportActive,
                             insulin: insulin.log.last(.bolus) == nil ? nil : insulin.log.activeUnits(at: Date()))
    }

    /// Returns the update under way, so a button can wait for it before iOS pauses the app again.
    @discardableResult
    private func refresh(onScreen: Bool = false) -> Task<Void, Never>? {
        let running = current
        guard glucose.signedInEmail != nil else {
            updateWidget(nil)
            return end()
        }
        guard var glance = makeGlance() ?? running?.content.state else { return nil }
        // Right after a start there is no value yet, but the alert and sport mode are already known.
        glance.open = alarms.openAlert
        glance.acknowledged = alarms.acknowledgedAlert
        glance.sport = alarms.sportActive
        let onScreen = onScreen || UIApplication.shared.applicationState == .active
        updateWidget(glance, onScreen: onScreen)
        guard glucose.lockScreen else { return end() }
        guard let running else { return onScreen ? start(glance) : nil }
        if onScreen, Date().timeIntervalSince(running.attributes.startedAt) >= Self.renewAfter, let started = start(glance) {
            return started
        }
        guard glance != shown else { return nil }
        shown = glance
        let content = Self.content(glance)
        return background { await running.update(content) }
    }

    /// The new one first, so there is no moment without a display. Nil when iOS refused it.
    private func start(_ glance: GlucoseGlance) -> Task<Void, Never>? {
        guard permission.areActivitiesEnabled else { return nil }
        let old = Display.activities
        guard (try? Display.request(attributes: GlucoseActivityAttributes(startedAt: Date()),
                                    content: Self.content(glance), pushType: nil)) != nil else { return nil }
        shown = glance
        return background { for display in old { await display.end(nil, dismissalPolicy: .immediate) } }
    }

    private func end() -> Task<Void, Never>? {
        shown = nil
        let all = Display.activities
        guard !all.isEmpty else { return nil }
        return background { for display in all { await display.end(nil, dismissalPolicy: .immediate) } }
    }

    private static func content(_ glance: GlucoseGlance) -> ActivityContent<GlucoseGlance> {
        ActivityContent(state: glance, staleDate: glance.outdatedAt, relevanceScore: glance.open == nil ? 50 : 100)
    }

    private func background(_ work: @escaping () async -> Void) -> Task<Void, Never> {
        let time = BackgroundTime(name: "noop.glucose.display")
        return Task {
            await work()
            time.end()
        }
    }

    // MARK: - Widget

    private func updateWidget(_ glance: GlucoseGlance?, onScreen: Bool = false) {
        guard glance != saved || (glance == nil && GlucoseShared.load() != nil) else { return }
        let urgent = glance?.open != saved?.open || glance?.acknowledged != saved?.acknowledged || glance == nil
        saved = glance
        GlucoseShared.save(glance)
        let now = Date()
        guard onScreen || urgent || lastReload.map({ abs(now.timeIntervalSince($0)) >= Self.widgetPause }) ?? true else { return }
        lastReload = now
        WidgetCenter.shared.reloadTimelines(ofKind: GlucoseShared.widgetKind)
    }
}
#endif
