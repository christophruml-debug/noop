import SwiftUI
import Charts
import StrandDesign
import GlucoseKit

/// Fork only: the newest glucose value and its curve on Today. Hidden until signed in.
struct GlucoseBanner: View {
    @StateObject private var glucose = GlucoseService.shared
    @StateObject private var insulin = InsulinService.shared
    @StateObject private var alarms = GlucoseAlarmService.shared
    @State private var enteringInsulin = false
    @State private var showingAlarms = false

    var body: some View {
        if glucose.signedInEmail != nil {
            // Redrawn on a timer so an old value cannot keep looking current.
            TimelineView(.periodic(from: .now, by: 30)) { context in
                card(now: context.date)
            }
            .task {
                while !Task.isCancelled {
                    insulin.reload()
                    await glucose.refresh(.screen)
                    try? await Task.sleep(nanoseconds: 15_000_000_000)
                }
            }
            .task { await alarms.watchSport() }
            .sheet(isPresented: $enteringInsulin) { InsulinSheet() }
            // On its own view: two sheets on one view get in each other's way.
            .background { Color.clear.sheet(isPresented: $showingAlarms) { GlucoseAlarmBoard() } }
        }
    }

    private func card(now: Date) -> some View {
        let reading = glucose.reading
        let minutes = reading.map { max(0, Int(now.timeIntervalSince($0.measuredAt) / 60)) }
        let outdated = (minutes ?? 0) >= 10
        let level = reading.map { GlucoseLevel(milligramsPerDeciliter: $0.milligramsPerDeciliter, preWarningUpTo: alarms.lowLimit) }
        let tint = outdated ? StrandPalette.textTertiary : color(for: level)
        return StrandCard(padding: 18, tint: tint) {
            VStack(alignment: .leading, spacing: 10) {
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
                }
                .accessibilityElement(children: .combine)
                let effect = InsulinChart(insulin.log, from: now.addingTimeInterval(-GlucoseHistory.span),
                                          to: now.addingTimeInterval(Self.lookAhead))
                if glucose.history.count > 1 || !effect.points.isEmpty {
                    curve(now: now, effect: effect)
                }
                insulinRow(now: now)
                if alarms.openAlert != nil {
                    Button { alarms.acknowledge() } label: {
                        Label("Alert seen", systemImage: "checkmark").frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.borderedProminent).tint(StrandPalette.statusCritical)
                } else if let seen = alarms.acknowledgedAlert {
                    Label {
                        seen == .sport ? Text("Sport warning seen. The low alert stays on.")
                            : Text("Alert seen. Quiet until the value is back in range.")
                    } icon: {
                        Image(systemName: "bell.slash")
                    }
                        .font(StrandFont.footnote).foregroundStyle(StrandPalette.textSecondary)
                }
                if alarms.settings.enabled {
                    Divider()
                    SportModeRow()
                    Button { showingAlarms = true } label: {
                        Label("Set up alerts", systemImage: "bell.badge").font(StrandFont.footnote)
                    }
                    .buttonStyle(.plain).foregroundStyle(StrandPalette.accent)
                }
            }
        }
    }

    /// How far the chart continues past now while insulin is still acting.
    private static let lookAhead: TimeInterval = 2 * 3600

    private func insulinRow(now: Date) -> some View {
        HStack(alignment: .center, spacing: 12) {
            VStack(alignment: .leading, spacing: 2) {
                if insulin.failed {
                    Text("Insulin data could not be read.")
                        .font(StrandFont.footnote).foregroundStyle(StrandPalette.statusWarning)
                } else {
                    HStack(alignment: .firstTextBaseline, spacing: 6) {
                        Text("Active insulin").font(StrandFont.footnote).foregroundStyle(StrandPalette.textSecondary)
                        Group {
                            if insulin.log.last(.bolus) == nil {
                                Text(verbatim: "–")
                            } else {
                                Text("\(InsulinText.active(insulin.log.activeUnits(at: now))) U")
                            }
                        }
                        .font(StrandFont.headline).foregroundStyle(StrandPalette.metricPurple)
                    }
                    if let basal = insulin.log.last(.basal) {
                        Text("\(basal.kind.name) \(InsulinText.entered(basal.units)) U, \(basal.at.formatted(.relative(presentation: .numeric)))")
                            .font(StrandFont.footnote).foregroundStyle(StrandPalette.textTertiary)
                    }
                }
            }
            .accessibilityElement(children: .combine)
            Spacer(minLength: 0)
            Button { enteringInsulin = true } label: {
                Label("Insulin", systemImage: "plus")
            }
            .buttonStyle(.bordered).tint(StrandPalette.metricPurple)
            .accessibilityLabel(Text("Enter insulin"))
        }
    }

    private struct Point: Identifiable {
        let id: Date
        let value: Int
        /// Points further apart than 20 minutes are not joined: nothing was measured in between.
        let segment: Int
    }

    private func curve(now: Date, effect: InsulinChart) -> some View {
        var segment = 0
        var previous: Date?
        let points = GlucoseHistory.merge(glucose.history, [], now: now).map { reading -> Point in
            if let previous, reading.measuredAt.timeIntervalSince(previous) > 20 * 60 { segment += 1 }
            previous = reading.measuredAt
            return Point(id: reading.measuredAt, value: reading.milligramsPerDeciliter, segment: segment)
        }
        let hasInsulin = !effect.points.isEmpty
        let lowest = Double(min(points.map(\.value).min() ?? 60, 60)) - 5
        let highest = Double(max(points.map(\.value).max() ?? 160, 160)) + 5
        // With insulin the scale reaches further down, so the two curves rarely cover each other.
        let floor = hasInsulin ? lowest - (highest - lowest) * 0.3 : lowest
        let insulinTop = (highest - floor) * 0.45
        let ahead = effect.points.contains { $0.at > now && $0.height > 0 }
        return VStack(alignment: .leading, spacing: 4) {
            Chart {
                insulinMarks(effect, now: now, floor: floor, top: insulinTop)
                RuleMark(y: .value("Limit", Double(alarms.lowLimit)))
                    .foregroundStyle(StrandPalette.statusWarning)
                    .lineStyle(StrokeStyle(lineWidth: 1, dash: [4, 4]))
                if let limit = alarms.sportLimit {
                    RuleMark(y: .value("Limit", Double(limit)))
                        .foregroundStyle(StrandPalette.accent)
                        .lineStyle(StrokeStyle(lineWidth: 1, dash: [4, 4]))
                }
                if ahead {
                    RuleMark(x: .value("Time", now))
                        .foregroundStyle(StrandPalette.textTertiary)
                        .lineStyle(StrokeStyle(lineWidth: 1))
                }
                ForEach(points) { point in
                    LineMark(x: .value("Time", point.id),
                             y: .value("Value", Double(point.value)),
                             series: .value("Segment", "glucose \(point.segment)"))
                        .foregroundStyle(StrandPalette.accent)
                        .lineStyle(StrokeStyle(lineWidth: 3, lineCap: .round, lineJoin: .round))
                }
                if let last = points.last {
                    PointMark(x: .value("Time", last.id), y: .value("Value", Double(last.value)))
                        .foregroundStyle(StrandPalette.textPrimary)
                }
            }
            .chartXScale(domain: now.addingTimeInterval(-GlucoseHistory.span)...now.addingTimeInterval(ahead ? Self.lookAhead : 0))
            .chartYScale(domain: floor...highest)
            .chartXAxis {
                AxisMarks(values: .stride(by: .hour, count: 2)) { _ in
                    AxisGridLine().foregroundStyle(StrandPalette.hairline)
                    AxisValueLabel(format: .dateTime.hour().minute())
                        .font(StrandFont.caption).foregroundStyle(StrandPalette.textTertiary)
                }
            }
            .chartYAxis(.hidden)
            .frame(height: hasInsulin ? 160 : 110)
            .accessibilityLabel(Text("Curve of the last 5 hours"))
            HStack {
                Text("\(alarms.lowLimit) early warning").foregroundStyle(StrandPalette.statusWarning)
                if let limit = alarms.sportLimit { Text("\(limit) sport").foregroundStyle(StrandPalette.accent) }
                Spacer()
                if hasInsulin {
                    Text("Effect of \(InsulinKind.bolus.name)").foregroundStyle(StrandPalette.metricPurple)
                }
            }
            .font(StrandFont.footnote)
        }
    }

    /// The effect lies behind the glucose curve, paler where it is still to come. It starts by itself some
    /// minutes after the marked injection, so nothing is shifted.
    @ChartContentBuilder
    private func insulinMarks(_ effect: InsulinChart, now: Date, floor: Double, top: Double) -> some ChartContent {
        let markerHeight: Double = floor + top * 1.1
        let height: (InsulinChart.Point) -> Double = { floor + top * $0.height }
        ForEach(effect.points.filter { $0.at <= now }, id: \.at) { point in
            AreaMark(x: .value("Time", point.at),
                     yStart: .value("Floor", floor),
                     yEnd: .value("Insulin", height(point)),
                     series: .value("Segment", "insulin"))
                .foregroundStyle(StrandPalette.metricPurple.opacity(0.35))
        }
        ForEach(effect.points.filter { $0.at >= now }, id: \.at) { point in
            AreaMark(x: .value("Time", point.at),
                     yStart: .value("Floor", floor),
                     yEnd: .value("Insulin", height(point)),
                     series: .value("Segment", "insulin ahead"))
                .foregroundStyle(StrandPalette.metricPurple.opacity(0.15))
        }
        ForEach(effect.injections, id: \.self) { time in
            RuleMark(x: .value("Time", time),
                     yStart: .value("Floor", floor),
                     yEnd: .value("Insulin", markerHeight))
                .foregroundStyle(StrandPalette.metricPurple)
                .lineStyle(StrokeStyle(lineWidth: 1.5, dash: [2, 3]))
        }
        ForEach(effect.markers, id: \.at) { marker in
            PointMark(x: .value("Time", marker.at), y: .value("Insulin", markerHeight))
                .symbolSize(20)
                .foregroundStyle(StrandPalette.metricPurple)
                .annotation(position: .top, spacing: 2) {
                    Text("\(marker.units.map(InsulinText.entered).joined(separator: "+")) U")
                        .font(StrandFont.captionNumber).foregroundStyle(StrandPalette.metricPurple)
                }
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
