import Foundation

/// How the strap vibrates for an alert. The strap has a table of preset patterns and no setting for the
/// strength. Only pattern 2 is known to work, so the named kinds are built from it.
public enum StrapBuzz: String, Codable, CaseIterable, Identifiable, Sendable {
    case short, normal, double, pulsed, continuous
    /// The other entries of the strap's table. How they feel, and whether all of them exist, shows only on the wrist.
    case pattern0, pattern1, pattern3, pattern4, pattern5, pattern6, pattern7

    public enum Command: Equatable, Sendable {
        /// The confirmed pair of commands that reaches the strap most reliably.
        case full
        case pattern(id: UInt8, loops: UInt8)
    }

    public struct Step: Equatable, Sendable {
        /// Seconds after the start.
        public let at: TimeInterval
        public let command: Command
    }

    public var id: String { rawValue }

    /// The number in the strap's own table, nil for the named kinds.
    public var tableNumber: Int? {
        switch self {
        case .short, .normal, .double, .pulsed, .continuous: return nil
        case .pattern0: return 0
        case .pattern1: return 1
        case .pattern3: return 3
        case .pattern4: return 4
        case .pattern5: return 5
        case .pattern6: return 6
        case .pattern7: return 7
        }
    }

    public var steps: [Step] {
        switch self {
        case .short: return [Step(at: 0, command: .pattern(id: 2, loops: 1))]
        case .normal: return [Step(at: 0, command: .full)]
        case .double: return [0, 4].map { Step(at: $0, command: .full) }
        case .pulsed: return (0..<8).map { Step(at: Double($0) * 1.5, command: .pattern(id: 2, loops: 1)) }
        // One buzz after the other, because nobody has measured how long the strap allows a single one.
        case .continuous: return (0..<5).map { Step(at: Double($0) * 3, command: .full) }
        default: return [Step(at: 0, command: .pattern(id: UInt8(tableNumber ?? 2), loops: 3))]
        }
    }
}
