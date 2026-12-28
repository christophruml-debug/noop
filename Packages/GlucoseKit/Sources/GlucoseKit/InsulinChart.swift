import Foundation

/// What the glucose chart draws of the rapid insulin.
public struct InsulinChart: Equatable, Sendable {
    public struct Point: Equatable, Sendable {
        public let at: Date
        /// Height from 0 to 1.
        public let height: Double
    }

    /// One label for doses so close together that separate ones would overlap.
    public struct Marker: Equatable, Sendable {
        public let at: Date
        public let units: [Double]
    }

    /// A smaller dose keeps its smaller curve instead of filling the chart.
    static let fullHeightUnits = 4.0
    static let labelDistance: TimeInterval = 40 * 60

    public let points: [Point]
    public let markers: [Marker]
    /// Injection times inside the chart, one per dose.
    public let injections: [Date]

    public init(_ log: InsulinLog, from start: Date, to end: Date, every step: TimeInterval = 5 * 60) {
        let acting = log.acting(from: start, to: end)
        injections = acting.map(\.at).filter { $0 >= start }
        var markers: [Marker] = []
        for dose in acting where dose.at >= start {
            if let last = markers.last, dose.at.timeIntervalSince(last.at) < Self.labelDistance {
                markers[markers.count - 1] = Marker(at: last.at, units: last.units + [dose.units])
            } else {
                markers.append(Marker(at: dose.at, units: [dose.units]))
            }
        }
        self.markers = markers
        guard !acting.isEmpty, end > start else {
            points = []
            return
        }
        let samples = stride(from: 0, to: end.timeIntervalSince(start), by: step).map { start.addingTimeInterval($0) } + [end]
        let values = samples.map { log.activity(at: $0) }
        let full = max(values.max() ?? 0, Self.fullHeightUnits * log.curve.highestActivity)
        points = zip(samples, values).map { Point(at: $0, height: $1 / full) }
    }
}
