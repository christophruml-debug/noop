import Foundation

/// How long to wait before the next request.
public enum PollPolicy {
    public static let interval: TimeInterval = 60
    /// Nothing reached the server, so trying again soon costs it nothing and closes the gap sooner.
    public static let longestPauseOffline: TimeInterval = 2 * 60
    /// Below the 10 minutes after which a value counts as outdated.
    public static let longestPause: TimeInterval = 5 * 60

    /// `failures` counts consecutive unsuccessful requests. Each one doubles the pause.
    public static func nextAttempt(after last: Date, failures: Int, error: LinkUpError?) -> Date? {
        let factor = pow(2, Double(min(max(failures, 0), 8)))
        let doubled = interval * factor
        switch error {
        case .badCredentials, .termsRequired:
            // Only the person can fix these; asking again risks a locked account.
            return nil
        case .rateLimited(let until):
            return max(until, last.addingTimeInterval(min(doubled, longestPause)))
        case .offline, .timedOut:
            return last.addingTimeInterval(min(doubled, longestPauseOffline))
        default:
            return last.addingTimeInterval(min(doubled, longestPause))
        }
    }

    public static func isDue(at now: Date, after last: Date?, failures: Int, error: LinkUpError?) -> Bool {
        // A `last` in the future means the clock was set back; waiting for it could take hours.
        guard let last, last <= now else { return true }
        guard let next = nextAttempt(after: last, failures: failures, error: error) else { return false }
        return next <= now
    }
}
