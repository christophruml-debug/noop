import ActivityKit
import AppIntents
import Foundation
import GlucoseKit
import WidgetKit

/// Fork only: the glucose display on the Lock Screen, shared by the app that feeds it and the extension
/// that draws it.
struct GlucoseActivityAttributes: ActivityAttributes {
    typealias ContentState = GlucoseGlance

    /// iOS ends a Live Activity eight hours after this.
    let startedAt: Date
}

enum GlucoseShared {
    static let widgetKind = "GlucoseWidget"
    private static let key = "glucose.glance"

    /// Set by the app at launch. The buttons run in the app's process, also when iOS starts it for them;
    /// the extension only needs to know the types.
    @MainActor static var seen: (@MainActor () async -> Void)?
    @MainActor static var setSport: (@MainActor (Bool) async -> Void)?

    private static var defaults: UserDefaults? { UserDefaults(suiteName: WidgetSnapshot.suiteName) }

    static func load() -> GlucoseGlance? {
        defaults?.data(forKey: key).flatMap { try? JSONDecoder().decode(GlucoseGlance.self, from: $0) }
    }

    static func save(_ glance: GlucoseGlance?) {
        defaults?.set(glance.flatMap { try? JSONEncoder().encode($0) }, forKey: key)
    }
}

struct GlucoseSeenIntent: LiveActivityIntent {
    static var title: LocalizedStringResource = "Alert seen"
    static var isDiscoverable = false

    @MainActor
    func perform() async throws -> some IntentResult {
        await GlucoseShared.seen?()
        return .result()
    }
}

struct GlucoseSportIntent: LiveActivityIntent {
    static var title: LocalizedStringResource = "Switch sport mode"
    static var isDiscoverable = false

    @Parameter(title: "On") var on: Bool

    init() {}
    init(on: Bool) { self.on = on }

    @MainActor
    func perform() async throws -> some IntentResult {
        await GlucoseShared.setSport?(on)
        return .result()
    }
}
