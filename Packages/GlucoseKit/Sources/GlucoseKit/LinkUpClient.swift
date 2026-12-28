import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

public protocol HTTPTransport: Sendable {
    func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse)
}

/// Reads the newest value shared with a LibreLinkUp follower account.
public actor LinkUpClient {
    private static let maximumRateLimit: TimeInterval = 15 * 60

    private let credentials: LinkUpCredentials
    private let transport: HTTPTransport
    private let now: @Sendable () -> Date
    private var version: String
    private var blockedUntil: Date?
    public private(set) var session: LinkUpSession?
    private var patientId: String?

    public init(credentials: LinkUpCredentials,
                transport: HTTPTransport,
                session: LinkUpSession? = nil,
                version: String = "5.0.1",
                now: @escaping @Sendable () -> Date = { Date() }) {
        self.credentials = credentials
        self.transport = transport
        self.session = session
        self.version = version
        self.now = now
    }

    /// `latestReading()` with a limit for all of its requests together. iOS grants only a short time in
    /// the background, and a request that never ended would block every later one.
    public func latestReading(within limit: TimeInterval) async throws -> GlucoseReading {
        try await withThrowingTaskGroup(of: GlucoseReading.self) { group in
            defer { group.cancelAll() }
            group.addTask { try await self.latestReading() }
            group.addTask {
                try await Task.sleep(nanoseconds: UInt64(limit * 1_000_000_000))
                throw LinkUpError.timedOut
            }
            guard let reading = try await group.next() else { throw LinkUpError.timedOut }
            return reading
        }
    }

    public func latestReading() async throws -> GlucoseReading {
        if let until = blockedUntil, until > now() { throw LinkUpError.rateLimited(until: until) }
        var active = try await validSession()
        var reply = try await get("/llu/connections", session: active)
        if reply.http == 401 {
            // The server dropped the token early: sign in once more, never in a loop.
            session = nil
            active = try await validSession()
            reply = try await get("/llu/connections", session: active)
        }
        let envelope: LinkUpResponses.Envelope<[LinkUpResponses.Connection]> = try decode(reply)
        guard let connections = envelope.data else { throw LinkUpError.unexpected(status: envelope.status ?? reply.http) }
        guard let connection = connections.first else { throw LinkUpError.noConnection }
        patientId = connection.patientId
        guard let reading = LinkUpResponses.reading(from: connection.glucoseMeasurement) else {
            throw LinkUpError.noReading
        }
        return reading
    }

    /// Earlier values of the person last read by `latestReading()`. Empty before that.
    public func history() async throws -> [GlucoseReading] {
        // The id becomes part of the request path, so only the characters of a UUID pass.
        guard let id = patientId, !id.isEmpty, id.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "-") }),
              let active = session else { return [] }
        let reply = try await get("/llu/connections/\(id)/graph", session: active)
        let envelope: LinkUpResponses.Envelope<LinkUpResponses.Graph> = try decode(reply)
        return (envelope.data?.graphData ?? []).compactMap { LinkUpResponses.reading(from: $0) }
    }

    // MARK: - Sign in

    private func validSession() async throws -> LinkUpSession {
        if let session, session.expires > now().addingTimeInterval(60) { return session }
        session = nil
        var region: String?
        // At most one redirect to the account's own region.
        for _ in 0..<2 {
            var request = try makeRequest("/llu/auth/login", region: region)
            request.httpMethod = "POST"
            request.httpBody = try JSONEncoder().encode(credentials)
            let reply = try await send(request, retry: true)
            let envelope: LinkUpResponses.Envelope<LinkUpResponses.Login> = try decode(reply)
            switch envelope.status {
            case 0: break
            case 2: throw LinkUpError.badCredentials
            case 4: throw LinkUpError.termsRequired
            default: throw LinkUpError.unexpected(status: envelope.status ?? reply.http)
            }
            if envelope.data?.redirect == true, let next = envelope.data?.region, Self.isRegion(next) {
                region = next
                continue
            }
            guard let token = envelope.data?.authTicket?.token, let userId = envelope.data?.user?.id else {
                throw LinkUpError.unexpected(status: reply.http)
            }
            let expires = envelope.data?.authTicket?.expires.map { Date(timeIntervalSince1970: $0) }
                ?? now().addingTimeInterval(3600)
            let new = LinkUpSession(token: token, accountId: sha256Hex(userId), region: region, expires: expires)
            session = new
            return new
        }
        throw LinkUpError.unexpected(status: 0)
    }

    /// The region becomes part of the host name that receives the password, so it is checked strictly.
    static func isRegion(_ text: String) -> Bool {
        (2...5).contains(text.count) && text.allSatisfy { ("a"..."z").contains($0) || ("0"..."9").contains($0) }
    }

    // MARK: - Requests

    private struct Reply {
        let data: Data
        let http: Int
    }

    private func makeRequest(_ path: String, region: String?) throws -> URLRequest {
        let host = region.map { "api-\($0).libreview.io" } ?? "api.libreview.io"
        guard let url = URL(string: "https://\(host)\(path)") else { throw LinkUpError.unexpected(status: 0) }
        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 15)
        request.setValue("llu.android", forHTTPHeaderField: "product")
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        return request
    }

    private func get(_ path: String, session: LinkUpSession) async throws -> Reply {
        var request = try makeRequest(path, region: session.region)
        request.setValue("Bearer \(session.token)", forHTTPHeaderField: "Authorization")
        request.setValue(session.accountId, forHTTPHeaderField: "Account-Id")
        return try await send(request, retry: true)
    }

    /// Adds the client version, honours rate limits, and adopts a newer minimum version once.
    private func send(_ request: URLRequest, retry: Bool) async throws -> Reply {
        var versioned = request
        versioned.setValue(version, forHTTPHeaderField: "version")
        versioned.setValue("LibreLinkUp/\(version)", forHTTPHeaderField: "User-Agent")
        let data: Data
        let response: HTTPURLResponse
        do {
            (data, response) = try await transport.send(versioned)
        } catch {
            throw LinkUpError.offline
        }
        let status = (try? JSONDecoder().decode(LinkUpResponses.Envelope<LinkUpResponses.Version>.self, from: data))
        if response.statusCode == 429 || status?.status == 429 {
            let asked = response.value(forHTTPHeaderField: "Retry-After").flatMap(TimeInterval.init) ?? 60
            let until = now().addingTimeInterval(min(max(asked, 1), Self.maximumRateLimit))
            blockedUntil = until
            throw LinkUpError.rateLimited(until: until)
        }
        if status?.status == 920 {
            guard retry, let minimum = status?.data?.minimumVersion, minimum != version else {
                throw LinkUpError.versionRejected
            }
            version = minimum
            return try await send(request, retry: false)
        }
        return Reply(data: data, http: response.statusCode)
    }

    private func decode<T>(_ reply: Reply) throws -> LinkUpResponses.Envelope<T> {
        guard let envelope = try? JSONDecoder().decode(LinkUpResponses.Envelope<T>.self, from: reply.data) else {
            // An error envelope can carry `data` of another shape; keep its status.
            let status = (try? JSONDecoder().decode(Bare.self, from: reply.data))?.status
            if status == 2 { throw LinkUpError.badCredentials }
            if status == 4 { throw LinkUpError.termsRequired }
            throw LinkUpError.unexpected(status: status ?? reply.http)
        }
        if envelope.status == 4 { throw LinkUpError.termsRequired }
        return envelope
    }
}

/// Just the status, for answers whose `data` has an unexpected shape.
private struct Bare: Decodable { let status: Int? }

public struct URLSessionTransport: HTTPTransport {
    public init() {}

    public func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        // No cookies and no disk cache: nothing about the account or its values stays behind.
        let session = URLSession(configuration: .ephemeral)
        defer { session.finishTasksAndInvalidate() }
        // Ends early when the surrounding task is cancelled.
        let (data, response) = try await session.data(for: request)
        guard let response = response as? HTTPURLResponse else { throw LinkUpError.offline }
        return (data, response)
    }
}
