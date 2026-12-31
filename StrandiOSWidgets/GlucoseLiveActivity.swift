import ActivityKit
import AppIntents
import Charts
import GlucoseKit
import StrandDesign
import SwiftUI
import WidgetKit

/// Fork only: value, curve and three buttons on the Lock Screen.
struct GlucoseLiveActivity: Widget {
    var body: some WidgetConfiguration {
        ActivityConfiguration(for: GlucoseActivityAttributes.self) { context in
            // iOS cuts off everything above 160 points.
            VStack(spacing: 8) {
                header(context.state, outdated: context.isStale)
                GlucoseGlanceChart(glance: context.state, outdated: context.isStale).frame(height: 50)
                buttons(context.state)
            }
            .padding(.horizontal, 14).padding(.vertical, 10)
            .activityBackgroundTint(StrandPalette.surfaceBase)
            .activitySystemActionForegroundColor(StrandPalette.textPrimary)
        } dynamicIsland: { context in
            DynamicIsland {
                DynamicIslandExpandedRegion(.leading) { value(context.state, outdated: context.isStale) }
                DynamicIslandExpandedRegion(.trailing) { details(context.state, outdated: context.isStale) }
                DynamicIslandExpandedRegion(.bottom) { buttons(context.state) }
            } compactLeading: {
                Text(verbatim: "\(context.state.value)").font(StrandFont.headline)
                    .foregroundStyle(context.state.color(outdated: context.isStale))
            } compactTrailing: {
                Text(verbatim: context.isStale ? "–" : context.state.trend?.arrow ?? "").font(StrandFont.headline)
            } minimal: {
                Text(verbatim: "\(context.state.value)").font(StrandFont.caption).minimumScaleFactor(0.6)
                    .foregroundStyle(context.state.color(outdated: context.isStale))
            }
        }
    }

    private func header(_ glance: GlucoseGlance, outdated: Bool) -> some View {
        HStack(alignment: .center) {
            value(glance, outdated: outdated)
            Spacer(minLength: 8)
            details(glance, outdated: outdated)
        }
    }

    private func value(_ glance: GlucoseGlance, outdated: Bool) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 5) {
            Text(verbatim: "\(glance.value)").font(StrandFont.display(30))
                .foregroundStyle(glance.color(outdated: outdated))
            if !outdated, let arrow = glance.trend?.arrow {
                Text(verbatim: arrow).font(StrandFont.headline).foregroundStyle(StrandPalette.textPrimary)
            }
            Text(verbatim: "mg/dL").font(StrandFont.caption).foregroundStyle(StrandPalette.textSecondary)
        }
        .lineLimit(1)
        .accessibilityElement(children: .combine)
    }

    private func details(_ glance: GlucoseGlance, outdated: Bool) -> some View {
        VStack(alignment: .trailing, spacing: 1) {
            glance.title(outdated: outdated).font(StrandFont.subhead)
                .foregroundStyle(glance.color(outdated: outdated))
            HStack(spacing: 4) {
                Text(glance.measuredAt, style: .time)
                if let insulin = glance.insulin { Text("· \(InsulinText.active(insulin)) U active") }
            }
            .font(StrandFont.caption).foregroundStyle(StrandPalette.textSecondary)
        }
        .lineLimit(1).minimumScaleFactor(0.7)
        .accessibilityElement(children: .combine)
    }

    private func buttons(_ glance: GlucoseGlance) -> some View {
        HStack(spacing: 8) {
            if glance.open != nil {
                Button(intent: GlucoseSeenIntent()) {
                    label(Text("Alert seen"), fill: StrandPalette.statusCritical.opacity(0.25))
                }
                .buttonStyle(.plain)
            } else if let seen = glance.acknowledged {
                (seen == .sport ? Text("Sport warning seen") : Text("Quiet until in range"))
                    .font(StrandFont.caption).foregroundStyle(StrandPalette.textSecondary)
                    .lineLimit(1).minimumScaleFactor(0.7).frame(maxWidth: .infinity)
            }
            Button(intent: GlucoseSportIntent(on: !glance.sport)) {
                label(glance.sport ? Text("Stop sport") : Text("Sport"),
                      fill: glance.sport ? StrandPalette.accent.opacity(0.35) : StrandPalette.surfaceInset)
            }
            .buttonStyle(.plain)
            Link(destination: InsulinShared.link) {
                label(Text("+ Insulin"), fill: StrandPalette.metricPurple.opacity(0.25))
            }
        }
        .frame(height: 34)
    }

    private func label(_ text: Text, fill: Color) -> some View {
        text.font(StrandFont.subhead.weight(.semibold)).foregroundStyle(StrandPalette.textPrimary)
            .lineLimit(1).minimumScaleFactor(0.7)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(fill, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
    }
}

struct GlucoseGlanceChart: View {
    let glance: GlucoseGlance
    let outdated: Bool

    var body: some View {
        let points = glance.points
        let lowest = min(points.map(\.value).min() ?? glance.lowLimit, glance.lowLimit) - 10
        let highest = max(points.map(\.value).max() ?? 160, 160) + 10
        Chart {
            RuleMark(y: .value("Limit", glance.lowLimit))
                .foregroundStyle(StrandPalette.statusWarning)
                .lineStyle(StrokeStyle(lineWidth: 1, dash: [4, 4]))
            if let limit = glance.sportLimit, limit < highest {
                RuleMark(y: .value("Limit", limit))
                    .foregroundStyle(StrandPalette.accent)
                    .lineStyle(StrokeStyle(lineWidth: 1, dash: [4, 4]))
            }
            if let limit = glance.highLimit, limit < highest {
                RuleMark(y: .value("Limit", limit))
                    .foregroundStyle(StrandPalette.statusWarning)
                    .lineStyle(StrokeStyle(lineWidth: 1, dash: [4, 4]))
            }
            ForEach(points) { point in
                LineMark(x: .value("Time", point.id), y: .value("Value", point.value),
                         series: .value("Segment", point.segment))
                    .foregroundStyle(outdated ? StrandPalette.textTertiary : StrandPalette.accent)
                    .lineStyle(StrokeStyle(lineWidth: 2.5, lineCap: .round, lineJoin: .round))
            }
            PointMark(x: .value("Time", glance.measuredAt), y: .value("Value", glance.value))
                .symbolSize(30).foregroundStyle(StrandPalette.textPrimary)
        }
        .chartXScale(domain: glance.measuredAt.addingTimeInterval(-GlucoseGlance.span)...glance.measuredAt.addingTimeInterval(3 * 60))
        .chartYScale(domain: lowest...highest)
        .chartXAxis(.hidden).chartYAxis(.hidden)
        .accessibilityLabel(Text("Curve of the last 3 hours"))
    }
}

extension GlucoseGlance {
    func color(outdated: Bool) -> Color {
        if outdated { return StrandPalette.textTertiary }
        switch level {
        case .low: return StrandPalette.statusCritical
        case .preWarning, .high: return StrandPalette.statusWarning
        case .inRange: return StrandPalette.textPrimary
        }
    }

    /// The state in words, so colour is never the only sign.
    func title(outdated: Bool) -> Text {
        if outdated { return Text("No new value") }
        switch level {
        case .low, .preWarning: return Text("Low")
        case .high: return Text("High")
        case .inRange: return Text("In range")
        }
    }
}

// MARK: - The small widget below the clock

struct GlucoseEntry: TimelineEntry {
    let date: Date
    let glance: GlucoseGlance?

    var outdated: Bool { glance.map { date >= $0.outdatedAt } ?? true }
}

struct GlucoseProvider: TimelineProvider {
    func placeholder(in context: Context) -> GlucoseEntry { GlucoseEntry(date: Date(), glance: nil) }

    func getSnapshot(in context: Context, completion: @escaping (GlucoseEntry) -> Void) {
        completion(GlucoseEntry(date: Date(), glance: GlucoseShared.load()))
    }

    /// The app reloads it when there is something new; what is known ahead is only when the value gets old.
    func getTimeline(in context: Context, completion: @escaping (Timeline<GlucoseEntry>) -> Void) {
        let now = Date(), glance = GlucoseShared.load()
        var entries = [GlucoseEntry(date: now, glance: glance)]
        if let old = glance?.outdatedAt, old > now { entries.append(GlucoseEntry(date: old, glance: glance)) }
        completion(Timeline(entries: entries, policy: .never))
    }
}

/// Reloads are limited, so it always shows the time of the value. A tap opens NOOP.
struct GlucoseWidgetView: View {
    @Environment(\.widgetFamily) private var family
    let entry: GlucoseEntry

    private var value: String { entry.glance.map { "\($0.value)" } ?? "–" }
    private var arrow: String { entry.outdated ? "" : entry.glance?.trend?.arrow ?? "" }

    var body: some View {
        switch family {
        case .accessoryInline:
            if let glance = entry.glance {
                Text("\(value)\(arrow) at \(glance.measuredAt.formatted(date: .omitted, time: .shortened))")
            } else {
                Text(verbatim: "–")
            }
        case .accessoryCircular:
            VStack(spacing: 0) {
                Text(verbatim: value).font(StrandFont.headline).minimumScaleFactor(0.6)
                if let glance = entry.glance { Text(glance.measuredAt, style: .time).font(StrandFont.caption).minimumScaleFactor(0.5) }
            }
            .lineLimit(1)
        default:
            VStack(alignment: .leading, spacing: 2) {
                HStack(alignment: .firstTextBaseline, spacing: 4) {
                    Text(verbatim: "\(value) \(arrow)").font(StrandFont.headline)
                    Spacer(minLength: 0)
                    if let glance = entry.glance { Text(glance.measuredAt, style: .time).font(StrandFont.caption) }
                }
                if let glance = entry.glance {
                    GlucoseGlanceChart(glance: glance, outdated: entry.outdated)
                } else {
                    Text("Open NOOP once.").font(StrandFont.caption)
                }
            }
        }
    }
}

struct GlucoseWidget: Widget {
    var body: some WidgetConfiguration {
        StaticConfiguration(kind: GlucoseShared.widgetKind, provider: GlucoseProvider()) { entry in
            GlucoseWidgetView(entry: entry).containerBackground(.clear, for: .widget)
        }
        .configurationDisplayName("Glucose")
        .description("The newest value with its time. It can be up to 20 minutes behind.")
        .supportedFamilies([.accessoryRectangular, .accessoryCircular, .accessoryInline])
    }
}
