import XCTest
@testable import GlucoseKit

final class GlucoseGlanceTests: XCTestCase {
    let now = Date(timeIntervalSince1970: 1_800_000_000)

    func reading(_ value: Int, _ minutesAgo: Double) -> GlucoseReading {
        GlucoseReading(milligramsPerDeciliter: value, trend: .falling, measuredAt: now.addingTimeInterval(-minutesAgo * 60))
    }

    func glance(_ history: [GlucoseReading]) -> GlucoseGlance {
        GlucoseGlance(reading: reading(72, 0), history: history, lowLimit: 80, sportLimit: 100, highLimit: 200, open: .low,
                      acknowledged: nil, sport: true, insulin: 1.44)
    }

    func testFiveHoursOfMinutesFitIntoALiveActivity() throws {
        let glance = glance((0...300).map { reading(300, Double($0)) })
        XCTAssertEqual(glance.points.count, 37)
        XCTAssertEqual(glance.points.first?.id, now.addingTimeInterval(-3 * 3600))
        XCTAssertEqual(glance.points.last?.value, 72)
        let data = try JSONEncoder().encode(glance)
        XCTAssertLessThan(data.count, 1000)
        XCTAssertEqual(try JSONDecoder().decode(GlucoseGlance.self, from: data), glance)
    }

    func testGapsAreNotJoined() {
        XCTAssertEqual(glance([reading(90, 50), reading(85, 15)]).points.map(\.segment), [0, 1, 1])
        XCTAssertEqual(glance([]).points.count, 1)
    }
}
