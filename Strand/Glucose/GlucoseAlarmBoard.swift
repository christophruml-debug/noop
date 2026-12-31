import SwiftUI
import StrandDesign
import GlucoseKit

/// Fork only: all settings of the glucose alerts and of sport mode in one place.
struct GlucoseAlarmBoard: View {
    @StateObject private var alarms = GlucoseAlarmService.shared
    @StateObject private var glucose = GlucoseService.shared
    @Environment(\.dismiss) private var dismiss
    @State private var unreachable = false

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    general
                    if alarms.settings.enabled {
                        sport
                        low
                        high
                        vibration
                        test
                    }
                    #if os(iOS)
                    lockScreen
                    #endif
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
            reminder(\.sportRepeat)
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
                reminder(\.lowRepeat)
                note("Reminders come until you confirm the alert: double-tap the strap, or \u{201C}Alert seen\u{201D} on the iPhone. Then it stays quiet, even below 65 mg/dL, until the value was back in range.")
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
                        step.repeatEvery == 0 ? Text("No reminders") : Text("Repeat every \(step.repeatEvery) min")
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
                note("Confirming silences all steps. A step can remind again once the value was more than 10 mg/dL below its limit.")
            }
        }
    }

    private var vibration: some View {
        card(icon: "applewatch.radiowaves.left.and.right", title: "Vibration") {
            picker("Low by day", \.buzzLow)
            picker("Low from 10 pm to 7 am", \.buzzLowNight)
            picker("Low during sport", \.buzzSport)
            picker("High by day", \.buzzHigh)
            if alarms.settings.highAtNight { picker("High from 10 pm to 7 am", \.buzzHighNight) }
            Divider()
            Text("Try out").font(StrandFont.headline)
            ForEach(StrapBuzz.allCases) { buzz in
                HStack {
                    buzz.title
                    Spacer()
                    Button { unreachable = !alarms.tryOut(buzz) } label: { Image(systemName: "play.fill") }
                        .buttonStyle(.bordered).tint(StrandPalette.accent)
                        .accessibilityLabel(Text("Try out") + Text(verbatim: " ") + buzz.title)
                }
            }
            if unreachable {
                Text("The strap is not connected.").font(StrandFont.footnote).foregroundStyle(StrandPalette.statusWarning)
            }
            note("A double tap on the strap stops it. The numbered patterns are built into the strap. Some may do nothing, so only choose one you have felt.")
        }
    }

    #if os(iOS)
    private var lockScreen: some View {
        card(icon: "lock.iphone", title: "Lock Screen") {
            Toggle("Show value and curve", isOn: Binding(get: { glucose.lockScreen }, set: { glucose.setLockScreen($0) }))
            if glucose.lockScreen {
                note("iOS ends the display after 8 hours. Opening NOOP starts it again. To keep it without opening NOOP, create a daily automation in the Shortcuts app, for example at 7 am, 2 pm and 10 pm, with \u{201C}Run Immediately\u{201D} and the action \u{201C}Show glucose on the Lock Screen\u{201D}.")
            }
        }
    }
    #endif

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

    private func reminder(_ field: WritableKeyPath<GlucoseAlarmSettings, Int>) -> some View {
        let minutes = alarms.settings[keyPath: field]
        return Stepper(value: setting(field), in: 0...60, step: 5) {
            minutes == 0 ? Text("No reminders") : Text("Repeat every \(minutes) min")
        }
    }

    private func picker(_ label: LocalizedStringKey, _ field: WritableKeyPath<GlucoseAlarmSettings, StrapBuzz>) -> some View {
        Picker(selection: setting(field)) {
            ForEach(StrapBuzz.allCases) { $0.title.tag($0) }
        } label: {
            Text(label)
        }
        .pickerStyle(.menu)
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

private extension StrapBuzz {
    var title: Text {
        switch self {
        case .short: return Text("Short")
        case .normal: return Text("Normal")
        case .double: return Text("Twice")
        case .pulsed: return Text("Pulsed, 12 seconds")
        case .continuous: return Text("Continuous, 15 seconds")
        default: return Text("Strap pattern \(tableNumber ?? 0)")
        }
    }
}
