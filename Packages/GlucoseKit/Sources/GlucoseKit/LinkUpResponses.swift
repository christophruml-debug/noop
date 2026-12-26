import Foundation

/// Decoding of the LibreLinkUp answers. The interface is undocumented, so every field is optional.
enum LinkUpResponses {
    struct Envelope<T: Decodable>: Decodable {
        let status: Int?
        let data: T?
    }

    struct Login: Decodable {
        struct User: Decodable { let id: String? }
        struct Ticket: Decodable {
            let token: String?
            let expires: Double?
        }
        let user: User?
        let authTicket: Ticket?
        let redirect: Bool?
        let region: String?
    }

    struct Version: Decodable { let minimumVersion: String? }

    struct Connection: Decodable {
        struct Measurement: Decodable {
            let FactoryTimestamp: String?
            let ValueInMgPerDl: Double?
            let TrendArrow: Int?
        }
        let glucoseMeasurement: Measurement?
    }

    /// `FactoryTimestamp` is UTC, e.g. "12/26/2026 4:05:33 PM". The local `Timestamp` field is ignored
    /// because it carries no zone and repeats an hour when summer time ends.
    static func date(fromFactoryTimestamp text: String) -> Date? {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(secondsFromGMT: 0)
        formatter.dateFormat = "M/d/yyyy h:mm:ss a"
        return formatter.date(from: text)
    }

    static func reading(from connections: [Connection]) throws -> GlucoseReading {
        guard let connection = connections.first else { throw LinkUpError.noConnection }
        guard let m = connection.glucoseMeasurement,
              let value = m.ValueInMgPerDl, value > 0, value < 1000,
              let stamp = m.FactoryTimestamp,
              let measuredAt = date(fromFactoryTimestamp: stamp)
        else { throw LinkUpError.noReading }
        return GlucoseReading(milligramsPerDeciliter: Int(value.rounded()),
                              trend: m.TrendArrow.flatMap(GlucoseTrend.init(rawValue:)),
                              measuredAt: measuredAt)
    }
}
