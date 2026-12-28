import Foundation

public enum InsulinKind: String, Codable, CaseIterable, Sendable {
    /// Rapid insulin at meals. It has a curve and counts as active insulin.
    case bolus
    /// Long-acting insulin. Its effect is nearly flat for more than a day, so it is only noted down.
    case basal

    /// The two products this build is made for. Brand names are the same in every language.
    public var name: String {
        switch self {
        case .bolus: return "Lyumjev"
        case .basal: return "Tresiba"
        }
    }
}

public enum InsulinText {
    /// An entered amount: "5" or "5.5", in the format of the region.
    public static func entered(_ units: Double) -> String {
        units.formatted(.number.precision(.fractionLength(0...1)))
    }

    /// A calculated amount, always with one decimal.
    public static func active(_ units: Double) -> String {
        units.formatted(.number.precision(.fractionLength(1)))
    }
}

public struct InsulinDose: Codable, Equatable, Identifiable, Sendable {
    public let id: UUID
    public let kind: InsulinKind
    public let units: Double
    /// Time of the injection, not of the entry.
    public let at: Date

    public init(id: UUID = UUID(), kind: InsulinKind, units: Double, at: Date) {
        self.id = id
        self.kind = kind
        self.units = units
        self.at = at
    }
}

/// The amount being set in the widget. Its id becomes the id of the dose, so a button that is tapped
/// twice before the widget redraws enters the dose once.
public struct InsulinDraft: Codable, Equatable, Sendable {
    public let id: UUID
    public let kind: InsulinKind
    public let units: Double
    public let changedAt: Date

    public init(id: UUID, kind: InsulinKind, units: Double, changedAt: Date) {
        self.id = id
        self.kind = kind
        self.units = units
        self.changedAt = changedAt
    }
}

/// Every entered dose and the settings around them. Nothing in here suggests a dose.
public struct InsulinLog: Codable, Equatable, Sendable {
    public static let unitRange = 0.5...100.0
    /// A half-set amount is forgotten after this time, so it cannot be entered by accident hours later.
    public static let draftLifetime: TimeInterval = 10 * 60
    /// How long the widget offers to undo.
    public static let undoLifetime: TimeInterval = 2 * 60

    /// Oldest first.
    public private(set) var doses: [InsulinDose] = []
    public var curve = InsulinCurve()
    /// Pens for half units exist, but most count whole ones.
    public var halfUnits = false
    private var draft: InsulinDraft?
    private var undo: Undo?

    private struct Undo: Codable, Equatable, Sendable {
        let id: UUID
        let until: Date
    }

    public init() {}

    /// Settings that are missing get their default; a list of doses that cannot be read is an error.
    public init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        doses = try values.decode([InsulinDose].self, forKey: .doses)
        curve = try values.decodeIfPresent(InsulinCurve.self, forKey: .curve) ?? InsulinCurve()
        halfUnits = try values.decodeIfPresent(Bool.self, forKey: .halfUnits) ?? false
        draft = try values.decodeIfPresent(InsulinDraft.self, forKey: .draft)
        undo = try values.decodeIfPresent(Undo.self, forKey: .undo)
    }

    public var step: Double { halfUnits ? 0.5 : 1 }

    // MARK: - Doses

    /// Adds a dose, or replaces the one with the same id. Amounts outside `unitRange` are refused.
    @discardableResult
    public mutating func save(_ dose: InsulinDose) -> Bool {
        guard Self.unitRange.contains(dose.units) else { return false }
        doses.removeAll { $0.id == dose.id }
        doses.append(dose)
        doses.sort { $0.at < $1.at }
        return true
    }

    public mutating func delete(_ id: UUID) {
        doses.removeAll { $0.id == id }
        if undo?.id == id { undo = nil }
    }

    public func last(_ kind: InsulinKind) -> InsulinDose? {
        doses.last { $0.kind == kind }
    }

    /// The amount an entry starts with: the last one of this kind.
    public func startingUnits(_ kind: InsulinKind) -> Double {
        last(kind)?.units ?? 1
    }

    /// `units` changed by one step, within what can be entered.
    public func stepped(_ units: Double, up: Bool) -> Double {
        min(max(units + (up ? step : -step), step), Self.unitRange.upperBound)
    }

    // MARK: - Effect

    /// Entered rapid insulin that has not acted yet. A dose that was never entered is missing here.
    public func activeUnits(at now: Date) -> Double {
        acting(from: now, to: now).reduce(0) { $0 + $1.units * curve.remaining(after: now.timeIntervalSince($1.at)) }
    }

    /// When the last entered rapid insulin has fully acted, or nil when nothing is active.
    public func activeUntil(at now: Date) -> Date? {
        acting(from: now, to: now).last?.at.addingTimeInterval(curve.length)
    }

    /// Strength of all rapid doses together, in units per hour.
    public func activity(at time: Date) -> Double {
        acting(from: time, to: time).reduce(0) { $0 + $1.units * curve.activity(after: time.timeIntervalSince($1.at)) }
    }

    /// Rapid doses that act at some time between the two dates.
    public func acting(from start: Date, to end: Date) -> [InsulinDose] {
        doses.filter { $0.kind == .bolus && $0.at <= end && $0.at.addingTimeInterval(curve.length) > start }
    }

    // MARK: - Widget

    /// The amount the widget shows. `kind` fixes the kind for a widget that offers only one.
    public func shownDraft(_ kind: InsulinKind? = nil, at now: Date) -> InsulinDraft {
        if let draft, isFresh(draft, at: now), kind == nil || draft.kind == kind { return draft }
        let kind = kind ?? .bolus
        return InsulinDraft(id: UUID(), kind: kind, units: startingUnits(kind), changedAt: now)
    }

    /// When the widget goes back to the starting amount.
    public func draftEnds(at now: Date) -> Date? {
        guard let draft, isFresh(draft, at: now) else { return nil }
        return draft.changedAt.addingTimeInterval(Self.draftLifetime)
    }

    private func isFresh(_ draft: InsulinDraft, at now: Date) -> Bool {
        // The end is computed as in `draftEnds`: the widget redraws at exactly that time, and a rounding
        // difference would leave the old amount on it. A clock set back must not keep the draft either.
        now < draft.changedAt.addingTimeInterval(Self.draftLifetime)
            && now > draft.changedAt.addingTimeInterval(-Self.draftLifetime)
    }

    public mutating func choose(_ kind: InsulinKind, now: Date) {
        draft = InsulinDraft(id: UUID(), kind: kind, units: startingUnits(kind), changedAt: now)
    }

    /// `shown` is what the tapped widget displayed. A quicker second tap counts on from the stored amount.
    public mutating func adjust(_ shown: InsulinDraft, up: Bool, now: Date) {
        let current = draft?.id == shown.id ? draft! : shown
        let used = doses.contains { $0.id == shown.id }
        draft = InsulinDraft(id: used ? UUID() : shown.id, kind: current.kind,
                             units: stepped(current.units, up: up), changedAt: now)
    }

    /// Enters the draft as injected now. Does nothing when this draft was already entered.
    public mutating func enter(_ shown: InsulinDraft, now: Date) {
        guard !doses.contains(where: { $0.id == shown.id }) else { return }
        let current = draft?.id == shown.id ? draft! : shown
        guard save(InsulinDose(id: current.id, kind: current.kind, units: current.units, at: now)) else { return }
        draft = nil
        undo = Undo(id: current.id, until: now.addingTimeInterval(Self.undoLifetime))
    }

    /// The dose just entered in the widget, while it can still be undone there.
    public func undoable(at now: Date) -> (dose: InsulinDose, until: Date)? {
        guard let undo, now < undo.until, let dose = doses.first(where: { $0.id == undo.id }) else { return nil }
        return (dose, undo.until)
    }

    public mutating func dismissUndo() { undo = nil }
}
