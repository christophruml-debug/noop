import XCTest
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
@testable import GlucoseKit

/// Every account, token and value here is invented.
final class FakeTransport: HTTPTransport, @unchecked Sendable {
    struct Answer {
        var status = 200
        var body = ""
        var headers: [String: String] = [:]
        var fails = false
    }
    var answers: [Answer]
    var requests: [URLRequest] = []

    init(_ answers: [Answer]) { self.answers = answers }

    func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        requests.append(request)
        guard !answers.isEmpty else { throw URLError(.badServerResponse) }
        let a = answers.removeFirst()
        if a.fails { throw URLError(.notConnectedToInternet) }
        let response = HTTPURLResponse(url: request.url!, statusCode: a.status, httpVersion: nil, headerFields: a.headers)!
        return (Data(a.body.utf8), response)
    }
}

final class LinkUpClientTests: XCTestCase {
    typealias Answer = FakeTransport.Answer

    let now = Date(timeIntervalSince1970: 1_800_000_000)
    let login = Answer(body: #"{"status":0,"data":{"user":{"id":"abc"},"authTicket":{"token":"t1","expires":1800003600}}}"#)
    let redirect = Answer(body: #"{"status":0,"data":{"redirect":true,"region":"eu2"}}"#)
    let value = Answer(body: #"{"status":0,"data":[{"glucoseMeasurement":{"FactoryTimestamp":"1/15/2027 7:59:00 AM","ValueInMgPerDl":104,"TrendArrow":2}}]}"#)

    func client(_ transport: FakeTransport, session: LinkUpSession? = nil) -> LinkUpClient {
        let now = self.now
        return LinkUpClient(credentials: .init(email: "test@example.com", password: "invented"),
                            transport: transport, session: session, now: { now })
    }

    func assertFails(_ expected: LinkUpError, _ answers: [Answer], file: StaticString = #filePath, line: UInt = #line) async {
        do {
            _ = try await client(FakeTransport(answers)).latestReading()
            XCTFail("expected \(expected)", file: file, line: line)
        } catch {
            XCTAssertEqual(error as? LinkUpError, expected, file: file, line: line)
        }
    }

    func testSignsInFollowsRedirectAndReads() async throws {
        let transport = FakeTransport([redirect, login, value])
        let reading = try await client(transport).latestReading()
        XCTAssertEqual(reading.milligramsPerDeciliter, 104)
        XCTAssertEqual(reading.trend, .falling)
        XCTAssertEqual(reading.measuredAt, Date(timeIntervalSince1970: 1_800_000_000 - 60))
        XCTAssertEqual(transport.requests.map { $0.url!.host! },
                       ["api.libreview.io", "api-eu2.libreview.io", "api-eu2.libreview.io"])
        let last = transport.requests[2]
        XCTAssertEqual(last.value(forHTTPHeaderField: "Authorization"), "Bearer t1")
        XCTAssertEqual(last.value(forHTTPHeaderField: "product"), "llu.android")
        XCTAssertEqual(last.value(forHTTPHeaderField: "version"), "5.0.1")
        XCTAssertEqual(last.value(forHTTPHeaderField: "Account-Id"),
                       "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad")
    }

    func testRefusesARegionThatCouldChangeTheHost() async {
        let bad = Answer(body: #"{"status":0,"data":{"redirect":true,"region":"x.evil.com/"}}"#)
        await assertFails(.unexpected(status: 200), [bad])
    }

    func testReusesAValidSessionAndRenewsAnExpiredOne() async throws {
        let valid = LinkUpSession(token: "old", accountId: "a", region: "eu", expires: now.addingTimeInterval(600))
        let first = FakeTransport([value])
        _ = try await client(first, session: valid).latestReading()
        XCTAssertEqual(first.requests.count, 1)

        let expired = LinkUpSession(token: "old", accountId: "a", region: "eu", expires: now)
        let second = FakeTransport([login, value])
        _ = try await client(second, session: expired).latestReading()
        XCTAssertEqual(second.requests.count, 2)
    }

    func testSignsInAgainOnceWhenTheTokenIsRejected() async throws {
        let valid = LinkUpSession(token: "old", accountId: "a", region: nil, expires: now.addingTimeInterval(600))
        let rejected = Answer(status: 401, body: #"{"message":"invalid or expired jwt"}"#)
        let transport = FakeTransport([rejected, login, value])
        _ = try await client(transport, session: valid).latestReading()
        XCTAssertEqual(transport.requests.count, 3)
    }

    func testAdoptsTheMinimumVersion() async throws {
        let tooOld = Answer(status: 403, body: #"{"status":920,"data":{"minimumVersion":"5.2.0"}}"#)
        let transport = FakeTransport([tooOld, login, value])
        _ = try await client(transport).latestReading()
        XCTAssertEqual(transport.requests.last?.value(forHTTPHeaderField: "version"), "5.2.0")
        await assertFails(.versionRejected, [tooOld, tooOld])
    }

    func testRateLimitIsHonouredWithoutAnotherRequest() async {
        let limited = Answer(status: 429, headers: ["Retry-After": "120"])
        let transport = FakeTransport([limited])
        let subject = client(transport)
        let expected = LinkUpError.rateLimited(until: now.addingTimeInterval(120))
        for _ in 0..<2 {
            do { _ = try await subject.latestReading(); XCTFail() }
            catch { XCTAssertEqual(error as? LinkUpError, expected) }
        }
        XCTAssertEqual(transport.requests.count, 1)
    }

    func testFailuresHaveTheirOwnErrors() async {
        await assertFails(.badCredentials, [Answer(body: #"{"status":2,"error":{"message":"notAuthenticated"}}"#)])
        await assertFails(.termsRequired, [Answer(body: #"{"status":4,"data":{"step":{"type":"tou"}}}"#)])
        await assertFails(.offline, [Answer(fails: true)])
        await assertFails(.noConnection, [login, Answer(body: #"{"status":0,"data":[]}"#)])
        await assertFails(.noReading, [login, Answer(body: #"{"status":0,"data":[{}]}"#)])
        await assertFails(.unexpected(status: 503), [Answer(status: 503, body: "<html>")])
    }

    func testFactoryTimestampIsReadAsUTC() {
        func seconds(_ text: String) -> TimeInterval? {
            LinkUpResponses.date(fromFactoryTimestamp: text)?.timeIntervalSince1970
        }
        // Midnight and noon, then both sides of the Austrian summer time change on 28 March 2027.
        XCTAssertEqual(seconds("1/15/2027 12:00:00 AM"), 1_799_971_200)
        XCTAssertEqual(seconds("1/15/2027 12:00:00 PM"), 1_800_014_400)
        XCTAssertEqual(seconds("3/28/2027 1:00:00 AM")! - seconds("3/28/2027 12:59:00 AM")!, 60)
        XCTAssertNil(seconds("15.01.2027 12:00"))
    }

    func testHistoryReadsTheGraphOfTheSamePerson() async throws {
        let current = Answer(body: #"{"status":0,"data":[{"patientId":"ab-12","glucoseMeasurement":{"FactoryTimestamp":"1/15/2027 7:59:00 AM","ValueInMgPerDl":104}}]}"#)
        let graph = Answer(body: #"{"status":0,"data":{"graphData":[{"FactoryTimestamp":"1/15/2027 7:44:00 AM","ValueInMgPerDl":99},{"ValueInMgPerDl":1}]}}"#)
        let transport = FakeTransport([login, current, graph])
        let subject = client(transport)
        _ = try await subject.latestReading()
        let history = try await subject.history()
        XCTAssertEqual(history.map(\.milligramsPerDeciliter), [99])
        XCTAssertEqual(transport.requests.last?.url?.path, "/llu/connections/ab-12/graph")
    }

    func testHistoryIgnoresAnIdThatCouldChangeThePath() async throws {
        let current = Answer(body: #"{"status":0,"data":[{"patientId":"../x","glucoseMeasurement":{"FactoryTimestamp":"1/15/2027 7:59:00 AM","ValueInMgPerDl":104}}]}"#)
        let transport = FakeTransport([login, current])
        let subject = client(transport)
        _ = try await subject.latestReading()
        let history = try await subject.history()
        XCTAssertTrue(history.isEmpty)
        XCTAssertEqual(transport.requests.count, 2)
    }

    func testLevelsAtTheirLimits() {
        let values = [64, 65, 80, 81, 180, 181].map { GlucoseLevel(milligramsPerDeciliter: $0) }
        XCTAssertEqual(values, [.low, .preWarning, .preWarning, .inRange, .inRange, .high])
    }

    func testHistoryKeepsFiveHoursOnceEach() {
        func at(_ minutesAgo: Double) -> GlucoseReading {
            GlucoseReading(milligramsPerDeciliter: 100, trend: nil, measuredAt: now.addingTimeInterval(-minutesAgo * 60))
        }
        let merged = GlucoseHistory.merge([at(301), at(200), at(20)], [at(20), at(1)], now: now)
        XCTAssertEqual(merged, [at(200), at(20), at(1)])
    }

    func testPollPolicy() {
        func pause(_ failures: Int, _ error: LinkUpError?) -> TimeInterval? {
            PollPolicy.nextAttempt(after: now, failures: failures, error: error)?.timeIntervalSince(now)
        }
        XCTAssertEqual(pause(0, nil), 60)
        XCTAssertEqual(pause(1, .offline), 120)
        XCTAssertEqual(pause(50, .offline), 120)
        XCTAssertEqual(pause(50, .timedOut), 120)
        XCTAssertEqual(pause(2, .noReading), 240)
        XCTAssertEqual(pause(50, .unexpected(status: 503)), 300)
        XCTAssertNil(pause(1, .badCredentials))
        XCTAssertNil(pause(1, .termsRequired))
        // Repeated rate limits back off too, and the server's own time always wins when it is later.
        XCTAssertEqual(pause(1, .rateLimited(until: now.addingTimeInterval(60))), 120)
        XCTAssertEqual(pause(1, .rateLimited(until: now.addingTimeInterval(900))), 900)
    }

    func testIsDue() {
        XCTAssertTrue(PollPolicy.isDue(at: now, after: nil, failures: 0, error: nil))
        XCTAssertFalse(PollPolicy.isDue(at: now, after: now.addingTimeInterval(-59), failures: 0, error: nil))
        XCTAssertTrue(PollPolicy.isDue(at: now, after: now.addingTimeInterval(-60), failures: 0, error: nil))
        XCTAssertFalse(PollPolicy.isDue(at: now, after: now.addingTimeInterval(-9999), failures: 1, error: .badCredentials))
        // The clock was set back by an hour.
        XCTAssertTrue(PollPolicy.isDue(at: now, after: now.addingTimeInterval(3600), failures: 0, error: nil))
    }

    func testARequestThatNeverEndsIsCutOff() async {
        struct Hanging: HTTPTransport {
            func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
                try await Task.sleep(nanoseconds: 60_000_000_000)
                throw URLError(.timedOut)
            }
        }
        let subject = LinkUpClient(credentials: .init(email: "test@example.com", password: "invented"), transport: Hanging())
        let started = Date()
        do {
            _ = try await subject.latestReading(within: 0.05)
            XCTFail("expected a timeout")
        } catch {
            XCTAssertEqual(error as? LinkUpError, .timedOut)
        }
        XCTAssertLessThan(Date().timeIntervalSince(started), 5)
    }
}
