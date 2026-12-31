import Foundation

/// What caused a request. Written to the local log.
public enum PollTrigger: String, Codable, Sendable {
    /// Any packet from the strap. Keeps the app awake while the stream is open.
    case strapData
    case sync
    case screen
    case manual
}

/// When values are fetched without a glucose screen being open.
public struct PollSchedule: Equatable, Sendable {
    /// 22:00 to 07:00 in the phone's own time, so a clock change moves the window along with it.
    public static let nightStart = 22 * 60
    public static let nightEnd = 7 * 60

    public var enabled: Bool
    public var allDay: Bool
    /// The alerts need the pulse or a value each minute right now, whatever the time of day.
    public var neededByAlarms = false

    public init(enabled: Bool = true, allDay: Bool = false) {
        self.enabled = enabled
        self.allDay = allDay
    }

    /// Whether the strap's stream should be held open now.
    public func wantsStream(at date: Date, calendar: Calendar) -> Bool {
        enabled && (allDay || neededByAlarms || Self.isNight(date, calendar: calendar))
    }

    public func allows(_ trigger: PollTrigger, at date: Date, calendar: Calendar) -> Bool {
        switch trigger {
        case .screen, .manual: return true
        case .sync: return enabled
        case .strapData: return wantsStream(at: date, calendar: calendar)
        }
    }

    public static func isNight(_ date: Date, calendar: Calendar) -> Bool {
        let parts = calendar.dateComponents([.hour, .minute], from: date)
        let minute = (parts.hour ?? 0) * 60 + (parts.minute ?? 0)
        return minute >= nightStart || minute < nightEnd
    }
}
