import SwiftUI
import StrandDesign
import GlucoseKit

/// Fork only: sign in to LibreLinkUp and show the newest value on the Automations screen.
struct GlucoseCard: View {
    @StateObject private var glucose = GlucoseService.shared
    @State private var email = ""
    @State private var password = ""
    @State private var saveFailed = false
    @State private var showingAlarms = false

    var body: some View {
        StrandCard(padding: 20, tint: StrandPalette.accent) {
            VStack(alignment: .leading, spacing: 16) {
                HStack(spacing: 10) {
                    Image(systemName: "drop.fill")
                        .foregroundStyle(glucose.signedInEmail == nil ? StrandPalette.textSecondary : StrandPalette.accent)
                        .accessibilityHidden(true)
                    Text("Glucose").font(StrandFont.title2).foregroundStyle(StrandPalette.textPrimary)
                }
                if let account = glucose.signedInEmail {
                    signedIn(account)
                } else {
                    signInForm
                }
                Text("For comfort only. Keep the alarms in the Libre app switched on and never dose by this value.")
                    .font(StrandFont.footnote).foregroundStyle(StrandPalette.textTertiary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .sheet(isPresented: $showingAlarms) { GlucoseAlarmBoard() }
        .task(id: glucose.signedInEmail) {
            // Alerts are on from the start, and without a strap to buzz they need the iPhone.
            if glucose.signedInEmail != nil { GlucoseAlarmService.requestAuthorization() }
        }
        .task {
            while !Task.isCancelled {
                await glucose.refresh(.screen)
                try? await Task.sleep(nanoseconds: 15_000_000_000)
            }
        }
    }

    private var signInForm: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Sign in with your LibreLinkUp account. The data stays in the iPhone's Keychain and goes only to Abbott.")
                .font(StrandFont.subhead).foregroundStyle(StrandPalette.textSecondary)
                .fixedSize(horizontal: false, vertical: true)
            TextField("Email", text: $email)
                .textContentType(.username)
                .autocorrectionDisabled()
                #if os(iOS)
                .textInputAutocapitalization(.never)
                .keyboardType(.emailAddress)
                #endif
                .textFieldStyle(.roundedBorder)
            SecureField("Password", text: $password)
                .textContentType(.password)
                .textFieldStyle(.roundedBorder)
            Button("Sign in") {
                let entered = (email, password)
                password = ""
                Task { saveFailed = !(await glucose.signIn(email: entered.0, password: entered.1)) }
            }
            .buttonStyle(.borderedProminent).tint(StrandPalette.accent)
            .disabled(email.isEmpty || password.isEmpty)
            if saveFailed {
                warning(String(localized: "The sign-in data could not be saved."))
            }
        }
    }

    private func signedIn(_ account: String) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            if let reading = glucose.reading {
                // Redrawn on a timer so an old value cannot keep looking current.
                TimelineView(.periodic(from: .now, by: 30)) { context in
                    value(reading, now: context.date)
                }
            } else if glucose.isLoading {
                ProgressView()
            }
            if let problem = glucose.problem {
                warning(message(for: problem))
            }
            Text(account).font(StrandFont.footnote).foregroundStyle(StrandPalette.textTertiary)
            HStack {
                Button("Test connection") { Task { await glucose.refresh(.manual) } }
                    .buttonStyle(.bordered).tint(StrandPalette.accent)
                    .disabled(glucose.isLoading)
                Spacer()
                Button("Sign out", role: .destructive) { glucose.signOut() }
                    .buttonStyle(.bordered)
            }
            Divider()
            Button { showingAlarms = true } label: {
                Label("Set up alerts and sport mode", systemImage: "bell.badge")
            }
            .buttonStyle(.borderedProminent).tint(StrandPalette.accent)
            Divider()
            backgroundSettings
        }
    }

    @ViewBuilder
    private var backgroundSettings: some View {
        Toggle("Also fetch while the iPhone is locked",
               isOn: Binding(get: { glucose.schedule.enabled }, set: { glucose.setBackground($0) }))
            .font(StrandFont.body).foregroundStyle(StrandPalette.textPrimary).tint(StrandPalette.accent)
        Text("From 10 pm to 7 am about once a minute, otherwise after each strap sync. The strap uses more battery at night.")
            .font(StrandFont.footnote).foregroundStyle(StrandPalette.textTertiary)
            .fixedSize(horizontal: false, vertical: true)
        if glucose.schedule.enabled {
            if glucose.schedule.neededByAlarms {
                Text("At the moment once a minute at any time, because the alerts need it.")
                    .font(StrandFont.footnote).foregroundStyle(StrandPalette.textTertiary)
                    .fixedSize(horizontal: false, vertical: true)
            } else {
                Toggle("Once a minute all day",
                       isOn: Binding(get: { glucose.schedule.allDay }, set: { glucose.setAllDay($0) }))
                    .font(StrandFont.body).foregroundStyle(StrandPalette.textPrimary).tint(StrandPalette.accent)
            }
            nights
        }
    }

    @ViewBuilder
    private var nights: some View {
        let recent = glucose.recentNights()
        if recent.isEmpty {
            Text("The first night shows here how reliably it worked.")
                .font(StrandFont.footnote).foregroundStyle(StrandPalette.textTertiary)
        } else {
            Text("Fetching at night").strandOverline()
            ForEach(recent, id: \.start) { night in
                VStack(alignment: .leading, spacing: 2) {
                    HStack {
                        Text("Night of \(night.start.formatted(.dateTime.day().month()))")
                            .foregroundStyle(StrandPalette.textPrimary)
                        Spacer()
                        Text(verbatim: "\(Int((night.share * 100).rounded(.down))) %")
                            .foregroundStyle(night.meetsGoal ? StrandPalette.statusPositive
                                             : night.isComplete ? StrandPalette.statusWarning : StrandPalette.textSecondary)
                    }
                    .font(StrandFont.subhead)
                    Text(detail(of: night))
                        .font(StrandFont.footnote).foregroundStyle(StrandPalette.textTertiary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .accessibilityElement(children: .combine)
            }
            Text("Goal: 95 percent and no gap over 10 minutes, three nights in a row.")
                .font(StrandFont.footnote).foregroundStyle(StrandPalette.textTertiary)
                .fixedSize(horizontal: false, vertical: true)
            // Times and the names of errors and alerts only, no glucose values and nothing about the account.
            ShareLink(item: glucose.log.url) { Text("Share log") }
                .font(StrandFont.subhead).tint(StrandPalette.accent)
        }
    }

    private func detail(of night: PollNight) -> String {
        var parts = [String(localized: "longest gap \(Int((night.longestGap / 60).rounded(.up))) min"),
                     String(localized: "strap disconnects: \(night.disconnects)")]
        if let used = night.batteryUsed {
            let percent = "\(used) %"
            parts.append(String(localized: "strap battery −\(percent)"))
        }
        if !night.isComplete { parts.append(String(localized: "not a full night")) }
        return parts.joined(separator: " · ")
    }

    private func value(_ reading: GlucoseReading, now: Date) -> some View {
        let minutes = max(0, Int(now.timeIntervalSince(reading.measuredAt) / 60))
        let old = minutes >= 10
        return VStack(alignment: .leading, spacing: 2) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Text(verbatim: "\(reading.milligramsPerDeciliter) \(reading.trend?.arrow ?? "")")
                    .font(StrandFont.title1)
                    .foregroundStyle(old ? StrandPalette.textTertiary : StrandPalette.textPrimary)
                Text(verbatim: "mg/dL").font(StrandFont.subhead).foregroundStyle(StrandPalette.textSecondary)
            }
            Text("Measured at \(reading.measuredAt.formatted(date: .omitted, time: .shortened)), \(minutes) min ago")
                .font(StrandFont.footnote)
                .foregroundStyle(old ? StrandPalette.statusWarning : StrandPalette.textSecondary)
        }
    }

    private func warning(_ text: String) -> some View {
        Text(text).font(StrandFont.footnote).foregroundStyle(StrandPalette.statusWarning)
            .fixedSize(horizontal: false, vertical: true)
    }

    private func message(for problem: LinkUpError) -> String {
        switch problem {
        case .badCredentials:
            return String(localized: "Email or password is wrong. Sign out and sign in again.")
        case .termsRequired:
            return String(localized: "Open the LibreLinkUp app, accept the new terms, then test the connection.")
        case .rateLimited(let until):
            return String(localized: "Too many requests. Next try after \(until.formatted(date: .omitted, time: .shortened)).")
        case .noConnection:
            return String(localized: "This account follows nobody yet. Accept the invitation in the LibreLinkUp app.")
        case .noReading:
            return String(localized: "No current value. Check that the Libre app is receiving the sensor.")
        case .offline:
            return String(localized: "No connection to LibreLinkUp.")
        case .timedOut:
            return String(localized: "LibreLinkUp did not answer in time.")
        case .versionRejected:
            return String(localized: "LibreLinkUp rejects this app version.")
        case .unexpected(let status):
            return String(localized: "Unexpected answer from LibreLinkUp (\(status)).")
        }
    }
}
