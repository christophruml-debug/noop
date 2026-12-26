import Foundation
import GlucoseKit

/// Holds the newest glucose value for the screen. Requests run one at a time.
@MainActor
final class GlucoseService: ObservableObject {
    static let shared = GlucoseService()

    @Published private(set) var reading: GlucoseReading?
    @Published private(set) var problem: LinkUpError?
    @Published private(set) var isLoading = false
    @Published private(set) var signedInEmail: String?

    private var client: LinkUpClient?
    private var lastAttempt: Date?
    private var failures = 0

    private init() {
        signedInEmail = GlucoseCredentialStore.credentials?.email
    }

    /// Returns false when the Keychain refused to store the data.
    func signIn(email: String, password: String) async -> Bool {
        let credentials = LinkUpCredentials(email: email.trimmingCharacters(in: .whitespacesAndNewlines),
                                            password: password)
        GlucoseCredentialStore.clear()
        guard GlucoseCredentialStore.save(credentials) else { return false }
        reset()
        signedInEmail = credentials.email
        await refresh(force: true)
        return true
    }

    func signOut() {
        GlucoseCredentialStore.clear()
        reset()
        signedInEmail = nil
    }

    /// `force` is the person pressing the button; it skips the pause but not a server rate limit.
    func refresh(force: Bool = false) async {
        guard !isLoading, let credentials = GlucoseCredentialStore.credentials else { return }
        if !force, let lastAttempt {
            guard let next = PollPolicy.nextAttempt(after: lastAttempt, failures: failures, error: problem),
                  next <= Date() else { return }
        }
        let active = client ?? LinkUpClient(credentials: credentials,
                                            transport: URLSessionTransport(),
                                            session: GlucoseCredentialStore.session)
        client = active
        isLoading = true
        lastAttempt = Date()
        defer { isLoading = false }
        let result: Result<GlucoseReading, LinkUpError>
        do {
            result = .success(try await active.latestReading())
        } catch {
            result = .failure(error as? LinkUpError ?? .offline)
        }
        let session = await active.session
        // Signed out or switched accounts while the request ran: drop the answer.
        guard client === active else { return }
        GlucoseCredentialStore.save(session: session)
        switch result {
        case .success(let value):
            reading = value
            problem = nil
            failures = 0
        case .failure(let error):
            problem = error
            failures += 1
        }
    }

    private func reset() {
        client = nil
        reading = nil
        problem = nil
        lastAttempt = nil
        failures = 0
    }
}
