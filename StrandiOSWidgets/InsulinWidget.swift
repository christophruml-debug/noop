import AppIntents
import GlucoseKit
import StrandDesign
import SwiftUI
import WidgetKit

/// Fork only: active insulin at a glance, and a dose entered without opening the app.
struct InsulinEntry: TimelineEntry {
    let date: Date
    /// Nil when the log cannot be read.
    let log: InsulinLog?
    /// Resolved here, not in the view: a draft that was not touched yet gets a new id each time, and the
    /// buttons of one entry must agree on it.
    let draft: InsulinDraft
    let rapidDraft: InsulinDraft

    init(date: Date, log: InsulinLog?) {
        self.date = date
        self.log = log
        let source = log ?? InsulinLog()
        draft = source.shownDraft(at: date)
        rapidDraft = source.shownDraft(.bolus, at: date)
    }
}

struct InsulinProvider: TimelineProvider {
    func placeholder(in context: Context) -> InsulinEntry {
        InsulinEntry(date: Date(), log: InsulinLog())
    }

    func getSnapshot(in context: Context, completion: @escaping (InsulinEntry) -> Void) {
        completion(InsulinEntry(date: Date(), log: load()))
    }

    /// The active insulin falls by itself, so the whole way down to zero is planned ahead. Every change
    /// reloads the widget.
    func getTimeline(in context: Context, completion: @escaping (Timeline<InsulinEntry>) -> Void) {
        let now = Date()
        guard let log = load() else {
            // For example before the first unlock after a restart.
            completion(Timeline(entries: [InsulinEntry(date: now, log: nil)], policy: .after(now.addingTimeInterval(15 * 60))))
            return
        }
        var dates = [now]
        dates += [log.undoable(at: now)?.until, log.draftEnds(at: now)].compactMap { $0 }
        if let end = log.activeUntil(at: now) {
            dates += stride(from: 10 * 60, to: end.timeIntervalSince(now), by: 10 * 60).map { now.addingTimeInterval($0) }
            dates.append(end)
        }
        completion(Timeline(entries: dates.sorted().map { InsulinEntry(date: $0, log: log) }, policy: .never))
    }

    private func load() -> InsulinLog? {
        try? InsulinShared.store?.load()
    }
}

struct InsulinWidgetView: View {
    @Environment(\.widgetFamily) private var family
    let entry: InsulinEntry

    private var tint: Color { StrandPalette.metricPurple }

    private var active: String {
        guard let log = entry.log, log.last(.bolus) != nil else { return "–" }
        return InsulinText.active(log.activeUnits(at: entry.date))
    }

    var body: some View {
        switch family {
        case .accessoryInline:
            Text("Active insulin \(active) U")
        case .accessoryCircular:
            VStack(spacing: 0) {
                Image(systemName: "syringe").font(StrandFont.caption)
                Text(verbatim: active).font(StrandFont.headline).minimumScaleFactor(0.6)
            }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(Text("Active insulin \(active) U"))
        case .accessoryRectangular:
            VStack(alignment: .leading, spacing: 2) {
                Text("Active insulin").font(StrandFont.caption)
                Text("\(active) U").font(StrandFont.headline)
                basal
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        case .systemMedium:
            HStack(spacing: 14) {
                VStack(alignment: .leading, spacing: 4) {
                    Text("Active insulin").font(StrandFont.caption).foregroundStyle(StrandPalette.textSecondary)
                    Text("\(active) U").font(StrandFont.title1).foregroundStyle(tint)
                        .lineLimit(1).minimumScaleFactor(0.6)
                    Spacer(minLength: 0)
                    basal.foregroundStyle(StrandPalette.textSecondary)
                }
                .frame(width: 104, alignment: .leading)
                controls(entry.draft, withKinds: true)
            }
        default:
            VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: 4) {
                    Text("Active").foregroundStyle(StrandPalette.textSecondary)
                    Spacer(minLength: 0)
                    Text("\(active) U").foregroundStyle(tint)
                }
                .font(StrandFont.subhead).lineLimit(1).minimumScaleFactor(0.7)
                controls(entry.rapidDraft, withKinds: false)
            }
        }
    }

    @ViewBuilder
    private var basal: some View {
        if let dose = entry.log?.last(.basal) {
            VStack(alignment: .leading, spacing: 0) {
                Text("\(dose.kind.name) \(InsulinText.entered(dose.units)) U")
                Text(dose.at, format: .dateTime.weekday().hour().minute())
            }
            .font(StrandFont.caption).lineLimit(1).minimumScaleFactor(0.7)
        }
    }

    @ViewBuilder
    private func controls(_ draft: InsulinDraft, withKinds: Bool) -> some View {
        if entry.log == nil {
            Text("Open NOOP to enter insulin.")
                .font(StrandFont.footnote).foregroundStyle(StrandPalette.statusWarning)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else if let entered = entry.log?.undoable(at: entry.date)?.dose {
            VStack(spacing: 6) {
                VStack(spacing: 0) {
                    Text("\(InsulinText.entered(entered.units)) U \(entered.kind.name)")
                        .font(StrandFont.headline).foregroundStyle(StrandPalette.textPrimary)
                    Text("entered at \(entered.at.formatted(date: .omitted, time: .shortened))")
                        .font(StrandFont.caption).foregroundStyle(StrandPalette.textSecondary)
                }
                .lineLimit(1).minimumScaleFactor(0.7)
                Spacer(minLength: 0)
                button(InsulinConfirmIntent(entered, undo: true), fill: StrandPalette.surfaceInset) {
                    Text("Take back").foregroundStyle(StrandPalette.textPrimary)
                }
                button(InsulinConfirmIntent(entered, undo: false), fill: tint) {
                    Text("Done").foregroundStyle(StrandPalette.surfaceBase)
                }
            }
        } else {
            VStack(spacing: 6) {
                if withKinds {
                    HStack(spacing: 6) {
                        ForEach(InsulinKind.allCases, id: \.self) { kind in
                            let chosen = kind == draft.kind
                            button(InsulinKindIntent(kind), fill: chosen ? tint.opacity(0.25) : StrandPalette.surfaceInset) {
                                Text(verbatim: kind.name)
                                    .foregroundStyle(chosen ? StrandPalette.textPrimary : StrandPalette.textSecondary)
                            }
                            .accessibilityAddTraits(chosen ? .isSelected : [])
                        }
                    }
                } else {
                    Text(verbatim: draft.kind.name)
                        .font(StrandFont.caption).foregroundStyle(StrandPalette.textSecondary)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                HStack(spacing: 6) {
                    button(InsulinStepIntent(draft, up: false), fill: StrandPalette.surfaceInset) {
                        Image(systemName: "minus").foregroundStyle(tint)
                    }
                    .accessibilityLabel(Text("Fewer units"))
                    Text("\(InsulinText.entered(draft.units)) U")
                        .font(StrandFont.headline).foregroundStyle(StrandPalette.textPrimary)
                        .lineLimit(1).minimumScaleFactor(0.6)
                        .frame(maxWidth: .infinity)
                    button(InsulinStepIntent(draft, up: true), fill: StrandPalette.surfaceInset) {
                        Image(systemName: "plus").foregroundStyle(tint)
                    }
                    .accessibilityLabel(Text("More units"))
                }
                button(InsulinEnterIntent(draft), fill: tint) {
                    Text("Enter").foregroundStyle(StrandPalette.surfaceBase)
                }
            }
        }
    }

    private func button<I: AppIntent, L: View>(_ intent: I, fill: Color, @ViewBuilder label: () -> L) -> some View {
        Button(intent: intent) {
            label()
                .font(StrandFont.subhead.weight(.semibold))
                .lineLimit(1).minimumScaleFactor(0.7)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(fill, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
        }
        .buttonStyle(.plain)
    }
}

struct InsulinWidget: Widget {
    var body: some WidgetConfiguration {
        StaticConfiguration(kind: InsulinShared.widgetKind, provider: InsulinProvider()) { entry in
            InsulinWidgetView(entry: entry)
                .containerBackground(StrandPalette.surfaceBase, for: .widget)
                .widgetURL(InsulinShared.link)
        }
        .configurationDisplayName("Insulin")
        .description("Shows the active insulin. On the Home Screen a dose can be entered directly.")
        .supportedFamilies([.systemMedium, .systemSmall, .accessoryRectangular, .accessoryCircular, .accessoryInline])
    }
}
