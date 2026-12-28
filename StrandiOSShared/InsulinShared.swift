import AppIntents
import Foundation
import GlucoseKit
import WidgetKit

/// Fork only: what the app and the widget share to enter insulin.
enum InsulinShared {
    static let widgetKind = "InsulinWidget"
    /// Opens the entry screen in the app.
    static let link = URL(string: "noop://insulin")!

    /// Nil when the App Group is missing after signing. The widget then says so instead of keeping doses
    /// the app would never see.
    static var store: InsulinStore? {
        FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: WidgetSnapshot.suiteName)
            .map { InsulinStore(folder: $0.appendingPathComponent("Insulin", isDirectory: true)) }
    }

    static func reloadWidget() {
        WidgetCenter.shared.reloadTimelines(ofKind: widgetKind)
    }

    static func change(_ change: (inout InsulinLog) -> Void) throws {
        guard let store else { throw CocoaError(.fileNoSuchFile) }
        try store.update(change)
        reloadWidget()
    }
}

// The buttons of the widget. They carry the amount the widget showed, so what is entered is what was
// seen. They stay out of the Shortcuts app, where a draft makes no sense.

struct InsulinStepIntent: AppIntent {
    static var title: LocalizedStringResource = "Change the insulin amount"
    static var isDiscoverable = false

    @Parameter(title: "Draft") var draft: String
    @Parameter(title: "Insulin") var kind: String
    @Parameter(title: "Units") var units: Double
    @Parameter(title: "More") var up: Bool

    init() {}
    init(_ shown: InsulinDraft, up: Bool) {
        draft = shown.id.uuidString
        kind = shown.kind.rawValue
        units = shown.units
        self.up = up
    }

    func perform() async throws -> some IntentResult {
        if let shown = InsulinDraft(draft, kind, units) {
            try InsulinShared.change { $0.adjust(shown, up: up, now: Date()) }
        }
        return .result()
    }
}

struct InsulinKindIntent: AppIntent {
    static var title: LocalizedStringResource = "Choose the insulin"
    static var isDiscoverable = false

    @Parameter(title: "Insulin") var kind: String

    init() {}
    init(_ kind: InsulinKind) { self.kind = kind.rawValue }

    func perform() async throws -> some IntentResult {
        if let kind = InsulinKind(rawValue: kind) {
            try InsulinShared.change { $0.choose(kind, now: Date()) }
        }
        return .result()
    }
}

struct InsulinEnterIntent: AppIntent {
    static var title: LocalizedStringResource = "Enter the shown insulin"
    static var isDiscoverable = false

    @Parameter(title: "Draft") var draft: String
    @Parameter(title: "Insulin") var kind: String
    @Parameter(title: "Units") var units: Double

    init() {}
    init(_ shown: InsulinDraft) {
        draft = shown.id.uuidString
        kind = shown.kind.rawValue
        units = shown.units
    }

    func perform() async throws -> some IntentResult {
        if let shown = InsulinDraft(draft, kind, units) {
            try InsulinShared.change { $0.enter(shown, now: Date()) }
        }
        return .result()
    }
}

/// Closes the confirmation, and takes the dose back if `undo` is set.
struct InsulinConfirmIntent: AppIntent {
    static var title: LocalizedStringResource = "Confirm or undo the insulin"
    static var isDiscoverable = false

    @Parameter(title: "Dose") var dose: String
    @Parameter(title: "Undo") var undo: Bool

    init() {}
    init(_ dose: InsulinDose, undo: Bool) {
        self.dose = dose.id.uuidString
        self.undo = undo
    }

    func perform() async throws -> some IntentResult {
        if let id = UUID(uuidString: dose) {
            try InsulinShared.change { if undo { $0.delete(id) } else { $0.dismissUndo() } }
        }
        return .result()
    }
}

private extension InsulinDraft {
    init?(_ id: String, _ kind: String, _ units: Double) {
        guard let id = UUID(uuidString: id), let kind = InsulinKind(rawValue: kind) else { return nil }
        self.init(id: id, kind: kind, units: units, changedAt: Date())
    }
}
