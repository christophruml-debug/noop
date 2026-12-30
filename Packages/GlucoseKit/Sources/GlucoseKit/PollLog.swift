import Foundation

/// One line of the local log. Holds no glucose value and nothing about the account.
public struct PollLogEntry: Codable, Equatable, Sendable {
    public enum Event: String, Codable, Sendable {
        case success, failure, strapConnected, strapDisconnected, alert
    }

    public let at: Date
    public let event: Event
    public let trigger: PollTrigger?
    /// Name of the error or alert, see `LinkUpError.logName` and `GlucoseAlert.logName`.
    public let detail: String?
    /// Seconds between the measurement and the request.
    public let readingAge: Int?
    /// Charge of the strap in percent.
    public let strapBattery: Int?

    public init(at: Date, event: Event, trigger: PollTrigger? = nil, detail: String? = nil,
                readingAge: Int? = nil, strapBattery: Int? = nil) {
        self.at = at
        self.event = event
        self.trigger = trigger
        self.detail = detail
        self.readingAge = readingAge
        self.strapBattery = strapBattery
    }
}

/// The log on disk: one JSON object per line, so adding an entry never rewrites the file.
public final class PollLog {
    public static let keptFor: TimeInterval = 8 * 24 * 3600

    public let url: URL
    public private(set) var entries: [PollLogEntry] = []

    public init(url: URL, now: Date = Date()) {
        self.url = url
        let text = (try? String(contentsOf: url, encoding: .utf8)) ?? ""
        // A line cut off by a crash is skipped; the others stay readable.
        let all = text.split(separator: "\n").compactMap {
            try? JSONDecoder().decode(PollLogEntry.self, from: Data($0.utf8))
        }
        entries = all.filter { $0.at > now.addingTimeInterval(-Self.keptFor) }
        if entries.count < all.count { rewrite() }
    }

    public func append(_ entry: PollLogEntry) {
        entries.append(entry)
        if let handle = try? FileHandle(forWritingTo: url) {
            defer { try? handle.close() }
            guard (try? handle.seekToEnd()) != nil else { return }
            try? handle.write(contentsOf: Self.line(entry))
        } else {
            rewrite()
        }
    }

    public func clear() {
        entries = []
        try? FileManager.default.removeItem(at: url)
    }

    /// The line break comes first, so an entry after a cut-off line still starts on its own line.
    private static func line(_ entry: PollLogEntry) -> Data {
        Data("\n".utf8) + ((try? JSONEncoder().encode(entry)) ?? Data())
    }

    private func rewrite() {
        try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        let data = entries.reduce(into: Data()) { $0 += Self.line($1) }
        #if os(iOS)
        // Writable while the iPhone is locked, after the first unlock.
        try? data.write(to: url, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
        #else
        try? data.write(to: url, options: .atomic)
        #endif
    }
}

/// How well fetching worked during one night (22:00 to 07:00).
public struct PollNight: Equatable, Sendable {
    public static let sectionLength: TimeInterval = 5 * 60
    public static let wantedShare = 0.95
    public static let longestAllowedGap: TimeInterval = 10 * 60

    public let start: Date
    /// False while the night is running, or when recording began in the middle of it.
    public let isComplete: Bool
    /// Number of finished 5-minute sections, and how many of them had a successful request.
    public let sections: Int
    public let covered: Int
    public let longestGap: TimeInterval
    public let disconnects: Int
    /// Percentage points the strap lost, charging not counted. Nil without two readings.
    public let batteryUsed: Int?

    public var share: Double { sections == 0 ? 0 : Double(covered) / Double(sections) }
    public var meetsGoal: Bool {
        isComplete && share >= Self.wantedShare && longestGap <= Self.longestAllowedGap
    }

    /// The last nights, newest first. A night without any entry counts as fully missed, because that is
    /// what it looks like when iOS ended the app.
    public static func recent(_ count: Int, in entries: [PollLogEntry], now: Date, calendar: Calendar) -> [PollNight] {
        guard let first = entries.map(\.at).min() else { return [] }
        var nights: [PollNight] = []
        for daysAgo in 0...count {
            guard nights.count < count,
                  let day = calendar.date(byAdding: .day, value: -daysAgo, to: calendar.startOfDay(for: now)),
                  let nextDay = calendar.date(byAdding: .day, value: 1, to: day),
                  let start = time(PollSchedule.nightStart, on: day, calendar),
                  let end = time(PollSchedule.nightEnd, on: nextDay, calendar)
            else { continue }
            let from = max(start, first)
            let to = min(end, now)
            guard to.timeIntervalSince(from) >= sectionLength else { continue }
            nights.append(night(entries.filter { $0.at >= from && $0.at < to }, start: start, from: from, to: to,
                                isComplete: from == start && to == end))
        }
        return nights
    }

    private static func time(_ minutes: Int, on day: Date, _ calendar: Calendar) -> Date? {
        calendar.date(bySettingHour: minutes / 60, minute: minutes % 60, second: 0, of: day)
    }

    private static func night(_ entries: [PollLogEntry], start: Date, from: Date, to: Date, isComplete: Bool) -> PollNight {
        let sections = Int(to.timeIntervalSince(from) / sectionLength)
        let successes = entries.filter { $0.event == .success }.map(\.at).sorted()
        let covered = Set(successes.map { Int($0.timeIntervalSince(from) / sectionLength) }.filter { $0 < sections })
        let marks = [from] + successes + [to]
        let gap = zip(marks, marks.dropFirst()).map { $1.timeIntervalSince($0) }.max() ?? 0
        let charge = entries.compactMap(\.strapBattery)
        let used = zip(charge, charge.dropFirst()).reduce(0) { $0 + max(0, $1.0 - $1.1) }
        return PollNight(start: start, isComplete: isComplete, sections: sections, covered: covered.count,
                         longestGap: gap, disconnects: entries.filter { $0.event == .strapDisconnected }.count,
                         batteryUsed: charge.count > 1 ? used : nil)
    }
}
