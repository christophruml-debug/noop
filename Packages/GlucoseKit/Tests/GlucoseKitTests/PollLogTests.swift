import XCTest
@testable import GlucoseKit

final class PollLogTests: XCTestCase {
    var calendar: Calendar = {
        var c = Calendar(identifier: .gregorian)
        c.timeZone = TimeZone(identifier: "Europe/Vienna")!
        return c
    }()

    func at(_ day: Int, _ hour: Int, _ minute: Int = 0, month: Int = 1) -> Date {
        calendar.date(from: DateComponents(year: 2027, month: month, day: day, hour: hour, minute: minute))!
    }

    func successes(from: Date, to: Date, every seconds: TimeInterval = 60) -> [PollLogEntry] {
        stride(from: from.timeIntervalSince1970, to: to.timeIntervalSince1970, by: seconds).map {
            PollLogEntry(at: Date(timeIntervalSince1970: $0), event: .success, trigger: .strapData)
        }
    }

    // MARK: - Schedule

    func testNightWindowAcrossMidnight() {
        let schedule = PollSchedule()
        let wanted = [(21, 59, false), (22, 0, true), (0, 0, true), (6, 59, true), (7, 0, false), (12, 0, false)]
        for (hour, minute, expected) in wanted {
            XCTAssertEqual(schedule.wantsStream(at: at(10, hour, minute), calendar: calendar), expected, "\(hour):\(minute)")
        }
    }

    func testTriggersOutsideTheWindow() {
        let noon = at(10, 12)
        XCTAssertFalse(PollSchedule().allows(.strapData, at: noon, calendar: calendar))
        XCTAssertTrue(PollSchedule().allows(.sync, at: noon, calendar: calendar))
        XCTAssertTrue(PollSchedule(allDay: true).allows(.strapData, at: noon, calendar: calendar))
        let off = PollSchedule(enabled: false, allDay: true)
        XCTAssertFalse(off.allows(.strapData, at: noon, calendar: calendar))
        XCTAssertFalse(off.allows(.sync, at: noon, calendar: calendar))
        XCTAssertTrue(off.allows(.screen, at: noon, calendar: calendar))
    }

    // MARK: - Nights

    func testAFullNightMeetsTheGoal() {
        let entries = successes(from: at(10, 21), to: at(11, 8))
        let nights = PollNight.recent(3, in: entries, now: at(11, 12), calendar: calendar)
        XCTAssertEqual(nights.count, 1)
        XCTAssertEqual(nights[0].start, at(10, 22))
        XCTAssertEqual(nights[0].sections, 108)
        XCTAssertEqual(nights[0].covered, 108)
        XCTAssertTrue(nights[0].meetsGoal)
    }

    func testAGapFailsTheGoalEvenWithAGoodShare() {
        let entries = successes(from: at(10, 21), to: at(11, 2)) + successes(from: at(11, 2, 15), to: at(11, 8))
        let night = PollNight.recent(3, in: entries, now: at(11, 12), calendar: calendar)[0]
        XCTAssertEqual(night.covered, 105)
        XCTAssertGreaterThan(night.share, PollNight.wantedShare)
        XCTAssertEqual(night.longestGap, 16 * 60)
        XCTAssertFalse(night.meetsGoal)
    }

    func testANightWithoutEntriesCountsAsMissed() {
        let entries = successes(from: at(9, 12), to: at(9, 13))
        let nights = PollNight.recent(3, in: entries, now: at(11, 12), calendar: calendar)
        XCTAssertEqual(nights.map(\.start), [at(10, 22), at(9, 22)])
        XCTAssertEqual(nights.map(\.covered), [0, 0])
        XCTAssertEqual(nights[0].longestGap, 9 * 3600)
    }

    func testARunningAndAHalfRecordedNightAreIncomplete() {
        let entries = successes(from: at(10, 23), to: at(11, 1))
        let running = PollNight.recent(3, in: entries, now: at(11, 1), calendar: calendar)
        XCTAssertEqual(running.count, 1)
        XCTAssertEqual(running[0].sections, 24)
        XCTAssertEqual(running[0].covered, 24)
        XCTAssertFalse(running[0].isComplete)
        XCTAssertFalse(running[0].meetsGoal)
    }

    func testFailuresDoNotCoverASection() {
        let entries = [PollLogEntry(at: at(10, 21), event: .success),
                       PollLogEntry(at: at(10, 22, 1), event: .failure, detail: "offline")]
        XCTAssertEqual(PollNight.recent(1, in: entries, now: at(10, 22, 30), calendar: calendar)[0].covered, 0)
    }

    func testClockChangeChangesTheLengthOfTheNight() {
        // Austria: 28 March 2027 loses an hour, 31 October 2027 gains one.
        let spring = successes(from: at(27, 21, month: 3), to: at(28, 8, month: 3))
        let autumn = successes(from: at(30, 21, month: 10), to: at(31, 8, month: 10))
        XCTAssertEqual(PollNight.recent(1, in: spring, now: at(28, 12, month: 3), calendar: calendar).first?.sections, 96)
        XCTAssertEqual(PollNight.recent(1, in: autumn, now: at(31, 12, month: 10), calendar: calendar).first?.sections, 120)
    }

    func testBatteryIgnoresChargingAndCountsDisconnects() {
        let start = at(10, 22)
        func entry(_ minutes: Double, _ event: PollLogEntry.Event, _ battery: Int?) -> PollLogEntry {
            PollLogEntry(at: start.addingTimeInterval(minutes * 60), event: event, strapBattery: battery)
        }
        let entries = [entry(0, .success, 60), entry(10, .success, 57), entry(20, .strapDisconnected, nil),
                       entry(30, .success, 70), entry(40, .success, 68)]
        let night = PollNight.recent(1, in: entries, now: at(10, 23), calendar: calendar)[0]
        XCTAssertEqual(night.batteryUsed, 5)
        XCTAssertEqual(night.disconnects, 1)
    }

    // MARK: - File

    func testLogSurvivesARestartACutOffLineAndDropsOldEntries() throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
            .appendingPathComponent("log.jsonl")
        defer { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }
        let now = at(10, 12)
        let old = PollLogEntry(at: now.addingTimeInterval(-9 * 24 * 3600), event: .success)
        let fresh = PollLogEntry(at: now, event: .failure, trigger: .sync, detail: "offline", strapBattery: 40)
        let later = PollLogEntry(at: now.addingTimeInterval(60), event: .success, trigger: .strapData, readingAge: 90)

        let first = PollLog(url: url, now: now)
        first.append(old)
        first.append(fresh)
        let handle = try FileHandle(forWritingTo: url)
        try handle.seekToEnd()
        try handle.write(contentsOf: Data("\n{\"at\":1".utf8))
        try handle.close()

        let second = PollLog(url: url, now: now)
        XCTAssertEqual(second.entries, [fresh])
        second.append(later)
        XCTAssertEqual(PollLog(url: url, now: now).entries, [fresh, later])

        second.clear()
        XCTAssertTrue(PollLog(url: url, now: now).entries.isEmpty)
    }
}
