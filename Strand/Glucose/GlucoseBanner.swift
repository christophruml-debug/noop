import SwiftUI
import Charts
import StrandDesign
import GlucoseKit

/// Fork only: the newest glucose value and its curve on Today. Hidden until signed in.
struct GlucoseBanner: View {
    @StateObject private var glucose = GlucoseService.shared

    var body: some View {
        if glucose.signedInEmail != nil {
            // Redrawn on a timer so an old value cannot keep looking current.
            TimelineView(.periodic(from: .now, by: 30)) { context in
                card(now: context.date)
            }
            .task {
                while !Task.isCancelled {
                    await glucose.refresh(.screen)
                    try? await Task.sleep(nanoseconds: 15_000_000_000)
                }
            }
        }
    }

    private func card(now: Date) -> some View {
        let reading = glucose.reading
        let minutes = reading.map { max(0, Int(now.timeIntervalSince($0.measuredAt) / 60)) }
        let outdated = (minutes ?? 0) >= 10
        let level = reading.map { GlucoseLevel(milligramsPerDeciliter: $0.milligramsPerDeciliter) }
        let tint = outdated ? StrandPalette.textTertiary : color(for: level)
        return StrandCard(padding: 18, tint: tint) {
            VStack(alignment: .leading, spacing: 10) {
                HStack(alignment: .firstTextBaseline) {
                    Text("Glucose").strandOverline()
                    Spacer()
                    if let reading, let minutes {
                        if outdated {
                            Text("nothing new for \(minutes) min")
                                .font(StrandFont.footnote).foregroundStyle(StrandPalette.statusWarning)
                        } else {
                            Text("\(minutes) min ago · \(reading.measuredAt.formatted(date: .omitted, time: .shortened))")
                                .font(StrandFont.footnote).foregroundStyle(StrandPalette.textSecondary)
                        }
                    }
                }
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    Text(verbatim: reading.map { "\($0.milligramsPerDeciliter)" } ?? "–")
                        .font(StrandFont.display(48))
                        .foregroundStyle(outdated || level == .inRange || level == nil ? (outdated ? StrandPalette.textTertiary : StrandPalette.textPrimary) : tint)
                    if !outdated, let arrow = reading?.trend?.arrow {
                        Text(verbatim: arrow).font(StrandFont.title2).foregroundStyle(StrandPalette.textPrimary)
                    }
                    Text(verbatim: "mg/dL").font(StrandFont.subhead).foregroundStyle(StrandPalette.textSecondary)
                    Spacer()
                    // The words carry the state too, so colour is never the only sign.
                    Text(title(for: level, outdated: outdated))
                        .font(StrandFont.subhead).foregroundStyle(tint)
                }
                if glucose.history.count > 1 {
                    curve(now: now)
                }
            }
        }
        .accessibilityElement(children: .combine)
    }

    private struct Point: Identifiable {
        let id: Date
        let value: Int
        /// Points further apart than 20 minutes are not joined: nothing was measured in between.
        let segment: Int
    }

    private func curve(now: Date) -> some View {
        var segment = 0
        var previous: Date?
        let points = GlucoseHistory.merge(glucose.history, [], now: now).map { reading -> Point in
            if let previous, reading.measuredAt.timeIntervalSince(previous) > 20 * 60 { segment += 1 }
            previous = reading.measuredAt
            return Point(id: reading.measuredAt, value: reading.milligramsPerDeciliter, segment: segment)
        }
        let lowest = min(points.map(\.value).min() ?? 60, 60)
        let highest = max(points.map(\.value).max() ?? 160, 160)
        return VStack(alignment: .leading, spacing: 4) {
            Chart {
                RuleMark(y: .value("Limit", GlucoseLevel.preWarningUpTo))
                    .foregroundStyle(StrandPalette.statusWarning)
                    .lineStyle(StrokeStyle(lineWidth: 1, dash: [4, 4]))
                ForEach(points) { point in
                    LineMark(x: .value("Time", point.id),
                             y: .value("Value", point.value),
                             series: .value("Segment", point.segment))
                        .foregroundStyle(StrandPalette.accent)
                        .lineStyle(StrokeStyle(lineWidth: 3, lineCap: .round, lineJoin: .round))
                }
                if let last = points.last {
                    PointMark(x: .value("Time", last.id), y: .value("Value", last.value))
                        .foregroundStyle(StrandPalette.textPrimary)
                }
            }
            .chartXScale(domain: now.addingTimeInterval(-GlucoseHistory.span)...now)
            .chartYScale(domain: (lowest - 5)...(highest + 5))
            .chartXAxis(.hidden)
            .chartYAxis(.hidden)
            .frame(height: 76)
            .accessibilityLabel(Text("Curve of the last 3 hours"))
            Text("80 early warning").font(StrandFont.footnote).foregroundStyle(StrandPalette.statusWarning)
            HStack {
                Text("3 h ago")
                Spacer()
                Text("now")
            }
            .font(StrandFont.footnote).foregroundStyle(StrandPalette.textTertiary)
        }
    }

    private func color(for level: GlucoseLevel?) -> Color {
        switch level {
        case .low: return StrandPalette.statusCritical
        case .preWarning, .high: return StrandPalette.statusWarning
        case .inRange: return StrandPalette.statusPositive
        case nil: return StrandPalette.textTertiary
        }
    }

    private func title(for level: GlucoseLevel?, outdated: Bool) -> String {
        if outdated { return String(localized: "Outdated") }
        switch level {
        case .low: return String(localized: "Below 65")
        case .preWarning: return String(localized: "Early warning")
        case .inRange: return String(localized: "In range")
        case .high: return String(localized: "High")
        case nil: return String(localized: "No data")
        }
    }
}
