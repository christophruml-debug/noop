import Foundation

/// How a dose of rapid insulin acts over time: the exponential model of the open source app Loop
/// (LoopKit `ExponentialInsulinModel`). The effect starts after `onset`, is strongest `peak` later and
/// ends `duration` after it started. Loop's values for Lyumjev are the defaults.
public struct InsulinCurve: Codable, Equatable, Sendable {
    /// All in minutes. The model has no solution when the peak reaches half the duration, which the
    /// ranges rule out.
    public static let onsetRange = 0...40
    public static let peakRange = 35...100
    public static let durationRange = 240...480

    public let onset: Int
    public let peak: Int
    public let duration: Int

    public init(onset: Int = 10, peak: Int = 55, duration: Int = 360) {
        self.onset = min(max(onset, Self.onsetRange.lowerBound), Self.onsetRange.upperBound)
        self.peak = min(max(peak, Self.peakRange.lowerBound), Self.peakRange.upperBound)
        self.duration = min(max(duration, Self.durationRange.lowerBound), Self.durationRange.upperBound)
    }

    /// Goes through the limits too, so a damaged file cannot put the model outside its valid range.
    public init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        self.init(onset: try values.decode(Int.self, forKey: .onset),
                  peak: try values.decode(Int.self, forKey: .peak),
                  duration: try values.decode(Int.self, forKey: .duration))
    }

    /// From the injection until nothing is left.
    public var length: TimeInterval { TimeInterval(onset + duration) * 60 }

    /// Share of a dose that has not acted yet, from 1 down to 0.
    public func remaining(after elapsed: TimeInterval) -> Double {
        let t = elapsed / 60 - Double(onset)
        if t <= 0 { return 1 }
        if t >= Double(duration) { return 0 }
        let (td, tau, a, s) = constants
        return 1 - s * (1 - a) * ((t * t / (tau * td * (1 - a)) - t / tau - 1) * exp(-t / tau) + 1)
    }

    /// Share of a dose that acts per hour at this moment.
    public func activity(after elapsed: TimeInterval) -> Double {
        let t = elapsed / 60 - Double(onset)
        if t <= 0 || t >= Double(duration) { return 0 }
        let (td, tau, _, s) = constants
        return 60 * s / (tau * tau) * t * (1 - t / td) * exp(-t / tau)
    }

    /// The highest value `activity` reaches.
    public var highestActivity: Double { activity(after: TimeInterval(onset + peak) * 60) }

    private var constants: (td: Double, tau: Double, a: Double, s: Double) {
        let td = Double(duration), tp = Double(peak)
        let tau = tp * (1 - tp / td) / (1 - 2 * tp / td)
        let a = 2 * tau / td
        return (td, tau, a, 1 / (1 - a + (1 + a) * exp(-td / tau)))
    }
}
