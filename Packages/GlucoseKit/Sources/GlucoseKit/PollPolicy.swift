import Foundation

/// How long to wait before the next request.
public enum PollPolicy {
    public static let interval: TimeInterval = 60
    public static let longestPause: TimeInterval = 15 * 60

    /// `failures` counts consecutive unsuccessful requests. Each one doubles the pause.
    public static func nextAttempt(after last: Date, failures: Int, error: LinkUpError?) -> Date? {
        switch error {
        case .badCredentials, .termsRequired:
            // Only the person can fix these; asking again risks a locked account.
            return nil
        case .rateLimited(let until):
            return max(until, last.addingTimeInterval(interval))
        default:
            let factor = pow(2, Double(min(max(failures, 0), 8)))
            return last.addingTimeInterval(min(interval * factor, longestPause))
        }
    }
}
