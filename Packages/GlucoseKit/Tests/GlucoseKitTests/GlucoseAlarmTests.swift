import XCTest
@testable import GlucoseKit

final class GlucoseAlarmTests: XCTestCase {
    let calendar: Calendar = {
        var c = Calendar(identifier: .gregorian)
        c.timeZone = TimeZone(identifier: "Europe/Vienna")!
        return c
    }()
    var settings = GlucoseAlarmSettings()
    var alarm = GlucoseAlarm()

    func time(_ hour: Int, _ minute: Int = 0) -> Date {
        calendar.date(from: DateComponents(year: 2027, month: 1, day: 10, hour: hour, minute: minute))!
    }

    /// Feeds one value per `step` minutes from noon on and returns the minutes with an alert.
    @discardableResult
    func run(_ values: [Int], from start: Int = 0, step: Int = 1, sport: Bool = false) -> [Int: GlucoseAlert] {
        var alerts: [Int: GlucoseAlert] = [:]
        for (index, value) in values.enumerated() {
            let minute = start + index * step
            alerts[minute] = feed(value, at: time(12).addingTimeInterval(Double(minute) * 60), sport: sport)
        }
        return alerts
    }

    func feed(_ value: Int, at now: Date, age: TimeInterval = 0, sport: Bool = false) -> GlucoseAlert? {
        alarm.evaluate(GlucoseReading(milligramsPerDeciliter: value, trend: nil, measuredAt: now.addingTimeInterval(-age)),
                       now: now, sport: sport, settings: settings, calendar: calendar)
    }

    // MARK: - Low

    func testLowStartsAtLimitAndRepeats() {
        XCTAssertEqual(run([82, 81]), [:])
        XCTAssertEqual(run([80] + Array(repeating: 78, count: 10), from: 2).keys.sorted(), [2, 7, 12])
    }

    func testLowEndsAfterTwoRecoveredValues() {
        XCTAssertEqual(run([80, 85, 84, 85, 80]).keys.sorted(), [0], "one recovered value is not enough")
        XCTAssertEqual(run([85, 86, 80], from: 5).keys.sorted(), [7])
    }

    func testSportWarnsInAddition() {
        XCTAssertEqual(run([95, 95]), [:])
        XCTAssertEqual(run(Array(repeating: 95, count: 17), from: 2, sport: true),
                       [2: .sport(value: 95), 17: .sport(value: 95)])
        // The low alert starts at its own limit at once, then at its own pace.
        XCTAssertEqual(run([80, 81, 80, 81, 80, 80], from: 19, sport: true),
                       [19: .low(value: 80, level: .low), 24: .low(value: 80, level: .low)])
    }

    /// Below its limit the low alert is the same with and without sport, and so is the high alert.
    func testSportChangesNoOtherAlert() {
        let values = [100, 90, 82, 80, 78, 70, 64, 63, 70, 80, 84, 86, 90, 79, 75, 60, 90, 95, 110, 120,
                      190, 200, 240, 255, 260] + Array(repeating: 260, count: 60)
        for acknowledgeAt in [nil, 1, 4, 13, 22] {
            var results: [[Int: GlucoseAlert]] = []
            for sport in [false, true] {
                alarm = GlucoseAlarm()
                var alerts: [Int: GlucoseAlert] = [:]
                for (minute, value) in values.enumerated() {
                    alerts.merge(run([value], from: minute, sport: sport)) { $1 }
                    if minute == acknowledgeAt { _ = alarm.acknowledge(now: time(12, minute)) }
                }
                results.append(alerts.filter { if case .sport = $0.value { return false } else { return true } })
            }
            XCTAssertFalse(results[0].isEmpty)
            XCTAssertEqual(results[0], results[1], "acknowledged at \(acknowledgeAt ?? -1)")
        }
    }

    func testSportWarnsWhileTheLowAlertIsOff() {
        settings.lowEnabled = false
        XCTAssertEqual(run([95, 70], sport: true), [0: .sport(value: 95)])
    }

    func testSportLimitBelowTheNormalOneAddsNothing() {
        settings.lowAt = 110
        XCTAssertEqual(run([105, 98], sport: true), [0: .low(value: 105, level: .low)])
    }

    func testAcknowledgedLowStaysQuietUntilBackInRange() {
        run([78])
        XCTAssertEqual(alarm.open(at: time(12)), .low)
        XCTAssertTrue(alarm.acknowledge(now: time(12)))
        XCTAssertFalse(alarm.acknowledge(now: time(12)), "already acknowledged")
        XCTAssertEqual(alarm.acknowledged(at: time(12)), .low)
        XCTAssertEqual(run(Array(repeating: 70, count: 60) + [60, 50, 84, 86, 80], from: 1), [:])
        XCTAssertEqual(run([85, 86, 80], from: 66).keys.sorted(), [68])
        XCTAssertEqual(alarm.open(at: time(13, 8)), .low)
    }

    func testAcknowledgedSportWarningDoesNotHideARealLow() {
        run([95], sport: true)
        XCTAssertEqual(alarm.open(at: time(12)), .sport)
        XCTAssertTrue(alarm.acknowledge(now: time(12)))
        XCTAssertEqual(alarm.acknowledged(at: time(12)), .sport)
        XCTAssertEqual(run(Array(repeating: 90, count: 20) + [80], from: 1, sport: true).keys.sorted(), [21])
        XCTAssertTrue(alarm.acknowledge(now: time(12, 21)))
        XCTAssertEqual(run([60, 80, 90, 90, 80], from: 22, sport: true).keys.sorted(), [26])
    }

    func testAcknowledgementEndsWithAGap() {
        run([78])
        XCTAssertTrue(alarm.acknowledge(now: time(12)))
        XCTAssertEqual(run([78], from: 30), [:])
        XCTAssertEqual(run([78], from: 61).keys.sorted(), [61])
        run([210], from: 100)
        XCTAssertTrue(alarm.acknowledge(now: time(13, 40)))
        XCTAssertEqual(run([210], from: 190), [:])
        XCTAssertEqual(run([210], from: 281).keys.sorted(), [281])
    }

    func testLowWithoutReminders() {
        settings.lowRepeat = 0
        XCTAssertEqual(run(Array(repeating: 75, count: 60) + [64, 63]).keys.sorted(), [0, 60], "below 65 once more")
    }

    func testNothingToAcknowledge() {
        run([120])
        XCTAssertFalse(alarm.acknowledge(now: time(12)))
        run([78], from: 1)
        XCTAssertFalse(alarm.acknowledge(now: time(12, 32)), "the values stopped coming")
        XCTAssertNil(feed(210, at: time(23)))
        XCTAssertFalse(alarm.acknowledge(now: time(23)), "never reported at night")
    }

    func testAcknowledgedHighSilencesAllSteps() {
        run([200])
        XCTAssertTrue(alarm.acknowledge(now: time(12)))
        XCTAssertEqual(alarm.acknowledged(at: time(12)), .high)
        XCTAssertEqual(run(Array(repeating: 260, count: 90) + [195, 205], from: 1), [:])
        XCTAssertEqual(run([189, 200], from: 93).keys.sorted(), [94])
    }

    // MARK: - Buzz

    func testBuzzFollowsSituationAndNight() {
        let low = GlucoseAlert.low(value: 60, level: .urgent)
        XCTAssertEqual(settings.buzz(for: low, night: false), .double)
        XCTAssertEqual(settings.buzz(for: low, night: true), .continuous)
        XCTAssertEqual(settings.buzz(for: .sport(value: 95), night: true), .double)
        XCTAssertEqual(settings.buzz(for: .high(value: 210, above: 200, minutes: 0), night: false), .short)
        for buzz in StrapBuzz.allCases {
            XCTAssertEqual(buzz.steps.first?.at, 0)
            XCTAssertLessThan(buzz.steps.last!.at, 20, "iOS grants about 30 seconds")
        }
    }

    func testOldAndRepeatedReadings() {
        XCTAssertNil(feed(60, at: time(12), age: 11 * 60))
        XCTAssertNotNil(feed(60, at: time(12, 5)))
        XCTAssertNil(feed(60, at: time(12, 11), age: 6 * 60), "the same measurement again")
    }

    func testRestartKeepsTheState() throws {
        run([78])
        XCTAssertTrue(alarm.acknowledge(now: time(12)))
        run([210], from: 1)
        let restored = try JSONDecoder().decode(GlucoseAlarm.self, from: JSONEncoder().encode(alarm))
        XCTAssertEqual(restored, alarm)
    }

    // MARK: - High

    func testHighSteps() {
        // 200 reminds once, 250 after half an hour and then every half hour.
        let alerts = run([190, 200] + Array(repeating: 260, count: 62))
        XCTAssertEqual(alerts, [1: .high(value: 200, above: 200, minutes: 0),
                                32: .high(value: 260, above: 250, minutes: 30),
                                62: .high(value: 260, above: 250, minutes: 60)])
    }

    func testSmallDipsDoNotRestartHigh() {
        XCTAssertEqual(run([201, 195, 202, 191, 203]).keys.sorted(), [0])
        XCTAssertEqual(run([189, 200], from: 5).keys.sorted(), [6])
    }

    func testHighWithAValueEvery15Minutes() {
        XCTAssertEqual(run([255, 255, 255, 255, 255], step: 15).keys.sorted(), [0, 30, 60])
    }

    func testHighQuietAtNightReportsInTheMorning() {
        XCTAssertNil(feed(210, at: time(5)))
        XCTAssertNil(feed(210, at: time(6, 59)))
        XCTAssertNotNil(feed(210, at: time(7)))
        XCTAssertNotNil(feed(70, at: time(23)), "low values alert at any time")
        settings.highAtNight = true
        XCTAssertNotNil(feed(210, at: time(23, 30)))
    }

    func testSwitches() {
        settings.highEnabled = false
        XCTAssertEqual(run([300]), [:])
        settings.lowEnabled = false
        XCTAssertEqual(run([50], from: 1), [:])
        settings = GlucoseAlarmSettings()
        settings.enabled = false
        XCTAssertEqual(run([50, 300], from: 2), [:])
    }

    // MARK: - No data

    func testNoDataOncePerGap() {
        run([100])
        var reported: [Int] = []
        for minute in 0..<60 where alarm.tick(now: time(12, minute), settings: settings) != nil { reported.append(minute) }
        XCTAssertEqual(reported, [15])
        // The app slept for hours: the first request gets its time.
        XCTAssertNil(alarm.tick(now: time(18), settings: settings))
        XCTAssertNil(feed(100, at: time(18, 1)))
        for minute in 1..<16 { XCTAssertNil(alarm.tick(now: time(18, minute), settings: settings)) }
        XCTAssertEqual(alarm.tick(now: time(18, 16), settings: settings), .noData)
    }

    // MARK: - Settings

    func testSettingsKeepDefaultsForMissingFields() throws {
        let stored = Data(#"{"lowAt": 90, "added": 1}"#.utf8)
        var expected = GlucoseAlarmSettings()
        expected.lowAt = 90
        let read = try JSONDecoder().decode(GlucoseAlarmSettings.self, from: stored)
        expected.highSteps = read.highSteps // fresh ids
        XCTAssertEqual(read, expected)
        XCTAssertEqual(try JSONDecoder().decode(GlucoseAlarmSettings.self, from: JSONEncoder().encode(read)), read)
    }

    func testAlarmsHoldTheStreamByDay() {
        var schedule = PollSchedule()
        schedule.neededByAlarms = true
        XCTAssertTrue(schedule.wantsStream(at: time(12), calendar: calendar))
        schedule.enabled = false
        XCTAssertFalse(schedule.wantsStream(at: time(12), calendar: calendar))
    }
}

final class SportModeTests: XCTestCase {
    var settings = GlucoseAlarmSettings()
    var sport = SportMode()
    let start = Date(timeIntervalSince1970: 1_800_000_000)

    func at(_ minute: Double) -> Date { start.addingTimeInterval(minute * 60) }
    func active(_ minute: Double) -> Bool { sport.isActive(at: at(minute), settings: settings) }

    /// One pulse every 5 seconds.
    func pulse(_ bpm: Int, _ minutes: ClosedRange<Double>) {
        for second in stride(from: minutes.lowerBound * 60, through: minutes.upperBound * 60, by: 5) {
            sport.pulse(bpm, at: start.addingTimeInterval(second), settings: settings)
        }
    }

    func testStartsAfterTenMinutesOfHighPulse() {
        pulse(130, 0...9.9)
        XCTAssertFalse(active(9.9))
        pulse(130, 10...20)
        XCTAssertTrue(active(20))
        pulse(80, 20.1...49)
        XCTAssertTrue(active(49), "stays on for half an hour afterwards")
        XCTAssertEqual(sport.ends(at: at(49), settings: settings), at(50))
        pulse(80, 49...51)
        XCTAssertFalse(active(51))
    }

    func testShortPausesDoNotMatterLongOnesDo() {
        pulse(130, 0...6)
        pulse(100, 6.1...7.5)
        pulse(130, 7.6...10.1)
        XCTAssertTrue(active(10.1))
        sport = SportMode()
        pulse(130, 0...6)
        pulse(100, 6.1...9)
        pulse(130, 9.1...18)
        XCTAssertFalse(active(18))
    }

    func testByHand() {
        sport.start(at: at(0), settings: settings)
        XCTAssertTrue(active(119))
        XCTAssertFalse(active(120))
        sport.stop()
        XCTAssertFalse(active(1))
    }

    func testStoppedByHandStaysOffDuringTheSameEffort() {
        pulse(130, 0...12)
        sport.stop()
        pulse(130, 12.1...40)
        XCTAssertFalse(active(40))
        pulse(80, 40.1...71)
        pulse(130, 72...82)
        XCTAssertTrue(active(82))
    }

    func testAutomaticOff() {
        settings.sportAutomatic = false
        pulse(130, 0...30)
        XCTAssertFalse(active(30))
        sport.start(at: at(30), settings: settings)
        XCTAssertTrue(active(31))
    }

    func testWorkout() {
        sport.workoutStarted()
        XCTAssertTrue(active(300))
        XCTAssertNil(sport.ends(at: at(300), settings: settings))
        sport.workoutEnded(at: at(300), settings: settings)
        XCTAssertTrue(active(329))
        XCTAssertFalse(active(330))
        sport.workoutEnded(at: at(400), settings: settings)
        XCTAssertFalse(active(401), "a workout stopped before counts once")
    }
}
