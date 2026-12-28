import XCTest
@testable import GlucoseKit

final class InsulinTests: XCTestCase {
    let noon = Date(timeIntervalSince1970: 1_800_000_000)
    func after(_ minutes: Double) -> Date { noon.addingTimeInterval(minutes * 60) }

    func log(_ doses: (Double, Double)..., kind: InsulinKind = .bolus) -> InsulinLog {
        var log = InsulinLog()
        for (minute, units) in doses { log.save(InsulinDose(kind: kind, units: units, at: after(minute))) }
        return log
    }

    // MARK: - Curve

    func testCurveStartsAfterTheOnsetAndEnds() {
        let curve = InsulinCurve()
        XCTAssertEqual(curve.remaining(after: -60), 1)
        XCTAssertEqual(curve.remaining(after: 10 * 60), 1)
        XCTAssertEqual(curve.activity(after: 10 * 60), 0)
        XCTAssertLessThan(curve.remaining(after: 11 * 60), 1)
        XCTAssertEqual(curve.remaining(after: 369.9 * 60), 0, accuracy: 0.001)
        XCTAssertEqual(curve.remaining(after: 370 * 60), 0)
        XCTAssertEqual(curve.length, 370 * 60)
    }

    /// The activity must be the falling rate of what remains, its maximum must sit at the chosen peak,
    /// and a whole dose must act in total. Over all corners of the settings.
    func testActivityMatchesWhatRemains() {
        for onset in [0, 10, 40] {
            for peak in [35, 55, 75, 100] {
                for duration in [240, 360, 480] {
                    let curve = InsulinCurve(onset: onset, peak: peak, duration: duration)
                    var total = 0.0, highest = (minute: 0, value: 0.0), previous = 1.0
                    for minute in 0..<Int(curve.length / 60) {
                        let middle = curve.activity(after: (Double(minute) + 0.5) * 60)
                        let left = curve.remaining(after: Double(minute + 1) * 60)
                        XCTAssertEqual(previous - left, middle / 60, accuracy: 0.0001)
                        XCTAssertLessThanOrEqual(left, previous)
                        previous = left
                        total += middle / 60
                        if curve.activity(after: Double(minute) * 60) > highest.value {
                            highest = (minute, curve.activity(after: Double(minute) * 60))
                        }
                    }
                    XCTAssertEqual(total, 1, accuracy: 0.001)
                    XCTAssertEqual(highest.minute, onset + peak)
                    XCTAssertEqual(highest.value, curve.highestActivity)
                }
            }
        }
    }

    func testSettingsStayInsideTheValidRange() throws {
        XCTAssertEqual(InsulinCurve(onset: -5, peak: 200, duration: 10), InsulinCurve(onset: 0, peak: 100, duration: 240))
        let damaged = Data(#"{"onset":0,"peak":120,"duration":240}"#.utf8)
        XCTAssertEqual(try JSONDecoder().decode(InsulinCurve.self, from: damaged).peak, 100)
    }

    // MARK: - Active insulin

    func testActiveInsulinAddsRapidDosesOnly() {
        var both = log((0, 5), (60, 2))
        let expected = 5 * both.curve.remaining(after: 120 * 60) + 2 * both.curve.remaining(after: 60 * 60)
        XCTAssertEqual(both.activeUnits(at: after(120)), expected, accuracy: 1e-9)
        both.save(InsulinDose(kind: .basal, units: 18, at: after(30)))
        XCTAssertEqual(both.activeUnits(at: after(120)), expected, accuracy: 1e-9)
        XCTAssertEqual(both.activeUntil(at: after(120)), after(60 + 370))
        XCTAssertEqual(both.activeUnits(at: after(60 + 370)), 0)
        XCTAssertNil(both.activeUntil(at: after(60 + 370)))
    }

    func testDosesAreSortedReplacedAndLimited() {
        var log = log((60, 2), (0, 5))
        XCTAssertEqual(log.doses.map(\.units), [5, 2])
        let first = log.doses[0]
        log.save(InsulinDose(id: first.id, kind: .bolus, units: 4, at: after(90)))
        XCTAssertEqual(log.doses.map(\.units), [2, 4])
        for units in [0, -1, 101, .nan, .infinity] {
            XCTAssertFalse(log.save(InsulinDose(kind: .bolus, units: units, at: noon)))
        }
        log.delete(first.id)
        XCTAssertEqual(log.doses.map(\.units), [2])
    }

    // MARK: - Widget

    func testTwoQuickTapsEnterOneDose() {
        var log = InsulinLog()
        let shown = log.shownDraft(at: noon)
        log.enter(shown, now: noon)
        log.enter(shown, now: after(0.01))
        XCTAssertEqual(log.doses.count, 1)
        XCTAssertEqual(log.doses[0].at, noon)
        // A tap on "+" that was meant for the entered dose starts a new one that can be entered.
        log.adjust(shown, up: true, now: after(0.02))
        log.enter(log.shownDraft(at: after(0.03)), now: after(0.03))
        XCTAssertEqual(log.doses.map(\.units), [1, 2])
    }

    func testQuickStepsAllCount() {
        var log = log((-600, 5))
        let shown = log.shownDraft(at: noon)
        XCTAssertEqual(shown.units, 5)
        for _ in 0..<3 { log.adjust(shown, up: true, now: noon) }
        XCTAssertEqual(log.shownDraft(at: noon).units, 8)
        // The button still on screen belongs to the same draft, so the newest amount is entered.
        log.enter(shown, now: noon)
        XCTAssertEqual(log.doses.last?.units, 8)
    }

    func testStepsStayInRange() {
        var log = InsulinLog()
        XCTAssertEqual(log.stepped(1, up: false), 1)
        XCTAssertEqual(log.stepped(100, up: true), 100)
        log.halfUnits = true
        XCTAssertEqual(log.stepped(1, up: false), 0.5)
        XCTAssertEqual(log.stepped(0.5, up: false), 0.5)
    }

    func testAnOldDraftIsForgotten() {
        var log = log((-600, 5))
        log.choose(.basal, now: noon)
        log.adjust(log.shownDraft(at: noon), up: true, now: noon)
        XCTAssertEqual(log.shownDraft(at: after(9)).units, 2)
        XCTAssertEqual(log.draftEnds(at: after(9)), after(10))
        XCTAssertEqual(log.shownDraft(at: after(10)).kind, .bolus)
        XCTAssertEqual(log.shownDraft(at: after(10)).units, 5)
        XCTAssertNil(log.draftEnds(at: after(10)))
        // The small widget offers rapid insulin only, whatever is set in the wide one.
        XCTAssertEqual(log.shownDraft(.bolus, at: noon).units, 5)
    }

    func testADraftIsOverAtExactlyTheTimeItEnds() {
        for index in 0..<1000 {
            let start = noon.addingTimeInterval(Double(index) * 0.123456789)
            var log = InsulinLog()
            log.choose(.basal, now: start)
            XCTAssertNil(log.draftEnds(at: log.draftEnds(at: start)!))
        }
    }

    func testUndo() {
        var log = InsulinLog()
        log.enter(log.shownDraft(at: noon), now: noon)
        let entered = log.undoable(at: after(1))
        XCTAssertEqual(entered?.dose.id, log.doses[0].id)
        XCTAssertEqual(entered?.until, after(2))
        XCTAssertNil(log.undoable(at: after(2)))
        log.delete(log.doses[0].id)
        XCTAssertNil(log.undoable(at: after(1)))
        XCTAssertTrue(log.doses.isEmpty)
    }

    // MARK: - Chart

    func testChart() {
        let log = log((-400, 9), (-60, 5), (-30, 2), (0, 1))
        let chart = InsulinChart(log, from: after(-300), to: after(120))
        XCTAssertEqual(chart.points.first?.at, after(-300))
        XCTAssertEqual(chart.points.last?.at, after(120))
        XCTAssertEqual(chart.points.map(\.height).max()!, 1, accuracy: 1e-9)
        XCTAssertEqual(chart.injections, [after(-60), after(-30), after(0)])
        XCTAssertEqual(chart.markers, [.init(at: after(-60), units: [5, 2]), .init(at: after(0), units: [1])])
        XCTAssertTrue(InsulinChart(InsulinLog(), from: noon, to: after(60)).points.isEmpty)
    }

    func testASmallDoseHasASmallCurve() {
        let chart = InsulinChart(log((0, 1)), from: noon, to: after(300))
        XCTAssertEqual(chart.points.map(\.height).max()!, 0.25, accuracy: 0.001)
    }

    // MARK: - File

    func testStoreKeepsEverythingAndNeverOverwritesADamagedFile() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        let store = InsulinStore(folder: folder)
        XCTAssertEqual(try store.load(), InsulinLog())
        let saved = try store.update {
            $0.curve = InsulinCurve(onset: 20)
            $0.halfUnits = true
            $0.enter($0.shownDraft(at: noon), now: noon)
        }
        XCTAssertEqual(try store.load(), saved)
        XCTAssertEqual(saved.curve.onset, 20)

        let onlyDoses = Data(#"{"doses":[]}"#.utf8)
        try onlyDoses.write(to: store.url)
        XCTAssertEqual(try store.load(), InsulinLog())

        let damaged = Data("{".utf8)
        try damaged.write(to: store.url)
        XCTAssertThrowsError(try store.load())
        XCTAssertThrowsError(try store.update { $0.halfUnits = true })
        XCTAssertEqual(try Data(contentsOf: store.url), damaged)
    }

    func testWritersAtTheSameTimeLoseNothing() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        let store = InsulinStore(folder: folder), start = noon
        DispatchQueue.concurrentPerform(iterations: 40) { index in
            _ = try? store.update { $0.save(InsulinDose(kind: .bolus, units: 1, at: start.addingTimeInterval(Double(index)))) }
        }
        XCTAssertEqual(try store.load().doses.count, 40)
    }
}
