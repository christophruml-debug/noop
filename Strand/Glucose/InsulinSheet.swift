import SwiftUI
import StrandDesign
import GlucoseKit

/// Fork only: enter an insulin dose, or correct an earlier one.
struct InsulinSheet: View {
    @StateObject private var insulin = InsulinService.shared
    @Environment(\.dismiss) private var dismiss

    @State private var kind = InsulinKind.bolus
    @State private var units = InsulinService.shared.log.startingUnits(.bolus)
    /// Nil means "now", taken when the dose is saved.
    @State private var time: Date?
    @State private var editing: InsulinDose?

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    entry
                    if !insulin.log.doses.isEmpty { recent }
                    Text("Active insulin counts only what is entered here. A missing entry makes it too low, so never dose by it alone.")
                        .font(StrandFont.footnote).foregroundStyle(StrandPalette.textTertiary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .padding(16)
            }
            .background(StrandPalette.surfaceBase.ignoresSafeArea())
            .navigationTitle(editing == nil ? Text("Enter insulin") : Text("Edit dose"))
            #if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
            #endif
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Close") { dismiss() }
                }
            }
        }
        #if os(macOS)
        .frame(minWidth: 420, minHeight: 520)
        #endif
        .onAppear { insulin.reload() }
    }

    private var entry: some View {
        StrandCard(padding: 20, tint: StrandPalette.metricPurple) {
            VStack(spacing: 18) {
                Picker("Insulin", selection: Binding(get: { kind }, set: choose)) {
                    ForEach(InsulinKind.allCases, id: \.self) { Text(verbatim: $0.name).tag($0) }
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                HStack {
                    stepButton(up: false)
                    Spacer()
                    Text("\(InsulinText.entered(units)) U")
                        .font(StrandFont.display(48)).foregroundStyle(StrandPalette.textPrimary)
                        .lineLimit(1).minimumScaleFactor(0.6)
                    Spacer()
                    stepButton(up: true)
                }
                // Redrawn each minute, so an untouched time keeps showing what will be saved.
                TimelineView(.everyMinute) { _ in
                    DatePicker("Injected at", selection: Binding(get: { time ?? Date() }, set: { time = $0 }),
                               in: ...Date())
                        .font(StrandFont.body).foregroundStyle(StrandPalette.textPrimary)
                }
                if insulin.failed {
                    Text("The insulin could not be saved.")
                        .font(StrandFont.footnote).foregroundStyle(StrandPalette.statusWarning)
                }
                Button(action: save) {
                    Text(editing == nil ? "Enter" : "Save changes")
                        .font(StrandFont.headline).frame(maxWidth: .infinity)
                }
                .buttonStyle(.borderedProminent).controlSize(.large).tint(StrandPalette.metricPurple)
                if let editing {
                    HStack {
                        Button("Cancel") { startNew() }
                        Spacer()
                        Button("Delete", role: .destructive) {
                            if insulin.change({ $0.delete(editing.id) }) { startNew() }
                        }
                    }
                    .buttonStyle(.bordered)
                }
            }
        }
    }

    private func stepButton(up: Bool) -> some View {
        Button { units = insulin.log.stepped(units, up: up) } label: {
            Image(systemName: up ? "plus" : "minus")
                .font(StrandFont.title2).frame(width: 44, height: 44)
        }
        .buttonStyle(.bordered).buttonBorderShape(.roundedRectangle).tint(StrandPalette.metricPurple)
        .accessibilityLabel(up ? Text("More units") : Text("Fewer units"))
    }

    private var recent: some View {
        StrandCard(padding: 20) {
            VStack(alignment: .leading, spacing: 4) {
                Text("Last doses").strandOverline()
                ForEach(insulin.log.doses.suffix(20).reversed()) { dose in
                    Button { edit(dose) } label: {
                        HStack {
                            Text(verbatim: dose.kind.name)
                                .foregroundStyle(dose.kind == .bolus ? StrandPalette.metricPurple : StrandPalette.textSecondary)
                            Text("\(InsulinText.entered(dose.units)) U").foregroundStyle(StrandPalette.textPrimary)
                            Spacer()
                            Text(dose.at.formatted(.dateTime.weekday().day().month().hour().minute()))
                                .foregroundStyle(StrandPalette.textTertiary)
                        }
                        .font(StrandFont.subhead)
                        .padding(.vertical, 8)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityHint(Text("Edit dose"))
                }
            }
        }
    }

    private func choose(_ new: InsulinKind) {
        kind = new
        if editing == nil { units = insulin.log.startingUnits(new) }
    }

    private func edit(_ dose: InsulinDose) {
        editing = dose
        kind = dose.kind
        units = dose.units
        time = dose.at
    }

    private func startNew() {
        editing = nil
        time = nil
        choose(.bolus)
    }

    private func save() {
        let dose = InsulinDose(id: editing?.id ?? UUID(), kind: kind, units: units, at: time ?? Date())
        guard insulin.change({ $0.save(dose) }) else { return }
        if editing == nil { dismiss() } else { startNew() }
    }
}

/// Fork only: how the effect of the rapid insulin is drawn.
struct InsulinSettingsCard: View {
    @StateObject private var insulin = InsulinService.shared

    var body: some View {
        let curve = insulin.log.curve
        StrandCard(padding: 20, tint: StrandPalette.metricPurple) {
            VStack(alignment: .leading, spacing: 14) {
                HStack(spacing: 10) {
                    Image(systemName: "syringe").foregroundStyle(StrandPalette.metricPurple).accessibilityHidden(true)
                    Text("Insulin").font(StrandFont.title2).foregroundStyle(StrandPalette.textPrimary)
                }
                Text("The curve of \(InsulinKind.bolus.name) follows the model of the open source app Loop. Change it when the start or the end does not fit you.")
                    .font(StrandFont.subhead).foregroundStyle(StrandPalette.textSecondary)
                    .fixedSize(horizontal: false, vertical: true)
                Stepper("Starts after \(curve.onset) min",
                        value: setting(curve.onset) { InsulinCurve(onset: $0, peak: curve.peak, duration: curve.duration) },
                        in: InsulinCurve.onsetRange, step: 5)
                Stepper("Strongest \(curve.peak) min later",
                        value: setting(curve.peak) { InsulinCurve(onset: curve.onset, peak: $0, duration: curve.duration) },
                        in: InsulinCurve.peakRange, step: 5)
                Stepper("Acts for \(curve.duration) min",
                        value: setting(curve.duration) { InsulinCurve(onset: curve.onset, peak: curve.peak, duration: $0) },
                        in: InsulinCurve.durationRange, step: 15)
                if curve != InsulinCurve() {
                    Button("Back to the defaults") { insulin.change { $0.curve = InsulinCurve() } }
                        .buttonStyle(.bordered).tint(StrandPalette.metricPurple)
                }
                Toggle("Count in half units",
                       isOn: Binding(get: { insulin.log.halfUnits }, set: { on in insulin.change { $0.halfUnits = on } }))
                    .tint(StrandPalette.metricPurple)
                if insulin.failed {
                    Text("Insulin data could not be read.")
                        .font(StrandFont.footnote).foregroundStyle(StrandPalette.statusWarning)
                }
            }
            .font(StrandFont.body).foregroundStyle(StrandPalette.textPrimary)
        }
    }

    private func setting(_ value: Int, _ curve: @escaping (Int) -> InsulinCurve) -> Binding<Int> {
        Binding(get: { value }, set: { new in insulin.change { $0.curve = curve(new) } })
    }
}
