import SwiftUI
import StrandDesign
import GlucoseKit

/// Fork only: all settings of the glucose alerts and of sport mode in one place.
struct GlucoseAlarmBoard: View {
    @StateObject private var alarms = GlucoseAlarmService.shared
    @StateObject private var glucose = GlucoseService.shared
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    general
                    if alarms.settings.enabled {
                        sport
                        low
                        high
                        test
                    }
                    note("The buzz can fail silently, for example without a connection. Keep the alarms in the Libre app switched on and never dose by it.")
                }
                .padding(16)
            }
            .background(StrandPalette.surfaceBase.ignoresSafeArea())
            .navigationTitle(Text("Glucose alerts"))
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
        .frame(minWidth: 460, minHeight: 600)
        #endif
        .task {
            GlucoseAlarmService.requestAuthorization()
            await alarms.watchSport()
        }
    }

    // MARK: - Sections

    private var general: some View {
        card(icon: "bell.badge.fill", title: "Glucose alerts") {
            Toggle("Buzz the strap", isOn: setting(\.enabled))
            note("Works even when wrist alerts are switched off.")
            if alarms.settings.enabled {
                if !glucose.schedule.enabled {
                    Text("Values are not fetched while the iPhone is locked, so alerts only come with NOOP open. Switch it on in the glucose card.")
                        .font(StrandFont.footnote).foregroundStyle(StrandPalette.statusWarning)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Toggle("Also show on the iPhone", isOn: setting(\.notify))
                note("With the value on the lock screen, without a sound. If the strap is not on your wrist, the iPhone always reports with a sound.")
                Toggle("Tell me when values stop coming", isOn: setting(\.noDataEnabled))
                note("One short buzz after 15 minutes, as long as a value is due every minute.")
            }
        }
    }

    private var sport: some View {
        let s = alarms.settings
        return card(icon: "figure.run", title: "Sport mode") {
            SportModeRow()
            Divider()
            stepper("Low alert already from \(s.lowLimit(sport: true)) mg/dL", \.sportLowAt, GlucoseAlarmSettings.sportLowRange, 5)
            stepper("Repeat every \(s.sportRepeat) min", \.sportRepeat, 5...60, 5)
            note("At \(s.lowAt) mg/dL and below the normal low alert takes over.")
            Divider()
            Toggle("Recognise sport by pulse", isOn: setting(\.sportAutomatic))
            if s.sportAutomatic {
                stepper("Pulse from \(s.sportPulse)", \.sportPulse, GlucoseAlarmSettings.pulseRange, 5)
                stepper("For at least \(s.sportAfter) min", \.sportAfter, 1...30, 1)
                note("NOOP then listens to the strap all day and fetches a value about every minute. The strap uses more battery.")
            }
            stepper("Stays on \(s.sportEndAfter) min after sport", \.sportEndAfter, 5...180, 5)
            stepper("Started by hand: ends after \(s.sportManual) min", \.sportManual, 30...360, 30)
            note("A workout started in NOOP switches sport mode on as well.")
        }
    }

    private var low: some View {
        let s = alarms.settings
        return card(icon: "arrow.down.circle.fill", title: "Low glucose") {
            Toggle("Low alert", isOn: setting(\.lowEnabled))
            if s.lowEnabled {
                stepper("From \(s.lowAt) mg/dL", \.lowAt, GlucoseAlarmSettings.lowRange, 1)
                stepper("Repeat every \(s.lowRepeat) min", \.lowRepeat, 5...60, 5)
                stepper("Double tap: quiet for \(s.snooze) min", \.snooze, 5...120, 5)
                note("Two buzzes in a row. Below 65 mg/dL a quiet time ends at once.")
            } else {
                note("Sport mode does not warn either while this is off.")
            }
        }
    }

    private var high: some View {
        let s = alarms.settings
        return card(icon: "arrow.up.circle.fill", title: "High glucose") {
            Toggle("High alert", isOn: setting(\.highEnabled))
            if s.highEnabled {
                ForEach(s.highSteps) { step in
                    Divider()
                    HStack {
                        Text("From \(step.above) mg/dL").font(StrandFont.headline)
                        Spacer()
                        Button(role: .destructive) {
                            alarms.change { $0.highSteps.removeAll { $0.id == step.id } }
                        } label: {
                            Image(systemName: "trash")
                        }
                        .buttonStyle(.borderless)
                        .accessibilityLabel(Text("Delete"))
                    }
                    Stepper(value: high(step, \.above), in: HighStep.aboveRange, step: 10) { Text("Limit \(step.above) mg/dL") }
                    Stepper(value: high(step, \.after), in: HighStep.afterRange, step: 5) {
                        step.after == 0 ? Text("At once") : Text("After \(step.after) min above it")
                    }
                    Stepper(value: high(step, \.repeatEvery), in: HighStep.repeatRange, step: 15) {
                        step.repeatEvery == 0 ? Text("Remind once") : Text("Repeat every \(step.repeatEvery) min")
                    }
                }
                Divider()
                if s.highSteps.count < GlucoseAlarmSettings.maxHighSteps {
                    Button("Add a step") {
                        let above = min((s.highSteps.map(\.above).max() ?? 150) + 50, HighStep.aboveRange.upperBound)
                        alarms.change { $0.highSteps.append(HighStep(above: above, after: 0, repeatEvery: 0)) }
                    }
                    .buttonStyle(.bordered).tint(StrandPalette.accent)
                }
                Toggle("Also from 10 pm to 7 am", isOn: setting(\.highAtNight))
                note("One buzz. A step can remind again once the value was more than 10 mg/dL below its limit.")
            }
        }
    }

    private var test: some View {
        card(icon: "waveform", title: "Test") {
            if let due = alarms.testAt {
                Text("Buzzes at \(due.formatted(date: .omitted, time: .standard)). Lock the iPhone now.")
                    .foregroundStyle(StrandPalette.textSecondary)
            } else {
                Button("Test alert in 60 seconds") { alarms.startTest() }
                    .buttonStyle(.bordered).tint(StrandPalette.accent)
            }
        }
    }

    // MARK: - Parts

    private func card<Content: View>(icon: String, title: LocalizedStringKey,
                                     @ViewBuilder content: @escaping () -> Content) -> some View {
        StrandCard(padding: 20, tint: StrandPalette.accent) {
            VStack(alignment: .leading, spacing: 14) {
                HStack(spacing: 10) {
                    Image(systemName: icon).foregroundStyle(StrandPalette.accent).accessibilityHidden(true)
                    Text(title).font(StrandFont.title2).foregroundStyle(StrandPalette.textPrimary)
                }
                content()
            }
            .font(StrandFont.body).foregroundStyle(StrandPalette.textPrimary).tint(StrandPalette.accent)
        }
    }

    private func note(_ text: LocalizedStringKey) -> some View {
        Text(text).font(StrandFont.footnote).foregroundStyle(StrandPalette.textTertiary)
            .fixedSize(horizontal: false, vertical: true)
    }

    private func stepper(_ label: LocalizedStringKey, _ field: WritableKeyPath<GlucoseAlarmSettings, Int>,
                         _ range: ClosedRange<Int>, _ step: Int) -> some View {
        Stepper(value: setting(field), in: range, step: step) { Text(label) }
    }

    private func setting<Value>(_ field: WritableKeyPath<GlucoseAlarmSettings, Value>) -> Binding<Value> {
        Binding(get: { alarms.settings[keyPath: field] }, set: { new in alarms.change { $0[keyPath: field] = new } })
    }

    private func high(_ step: HighStep, _ field: WritableKeyPath<HighStep, Int>) -> Binding<Int> {
        Binding(get: { step[keyPath: field] }, set: { new in
            alarms.change { settings in
                guard let index = settings.highSteps.firstIndex(where: { $0.id == step.id }) else { return }
                settings.highSteps[index][keyPath: field] = new
            }
        })
    }
}

/// Fork only: whether sport mode is on, and the button to switch it. On Today and on the settings board.
struct SportModeRow: View {
    @StateObject private var alarms = GlucoseAlarmService.shared

    var body: some View {
        HStack(alignment: .center, spacing: 12) {
            VStack(alignment: .leading, spacing: 2) {
                Text("Sport mode").font(StrandFont.footnote).foregroundStyle(StrandPalette.textSecondary)
                state.font(StrandFont.subhead)
                    .foregroundStyle(alarms.sportActive ? StrandPalette.accent : StrandPalette.textPrimary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .accessibilityElement(children: .combine)
            Spacer(minLength: 0)
            Button {
                if alarms.sportActive { alarms.stopSport() } else { alarms.startSport() }
            } label: {
                Label(alarms.sportActive ? "Stop" : "Start", systemImage: alarms.sportActive ? "stop.fill" : "figure.run")
            }
            .buttonStyle(.bordered).tint(StrandPalette.accent)
            .accessibilityLabel(alarms.sportActive ? Text("Stop sport mode") : Text("Start sport mode"))
        }
    }

    private var state: Text {
        guard alarms.sportActive else { return Text("Off") }
        guard alarms.settings.lowEnabled else { return Text("On, but the low alert is off") }
        guard let ends = alarms.sportEnds else { return Text("Warns from \(alarms.warnLimit), until the workout ends") }
        return Text("Warns from \(alarms.warnLimit), until about \(ends.formatted(date: .omitted, time: .shortened))")
    }
}
