import SwiftUI
import DoesntSleepCore

struct MenuView: View {
    @EnvironmentObject var c: Controller
    @ObservedObject private var updater = Updater.shared

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 10) {
                Image(nsImage: Icons.color(c.decision.status.icon, scale: 3))
                    .interpolation(.none)
                VStack(alignment: .leading, spacing: 2) {
                    Text("Claude Doesn't Sleep").font(.headline)
                    Text(statusText).font(.subheadline).foregroundStyle(statusColor)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }

            Toggle("Keep awake with the lid closed", isOn: Binding(get: { c.armed }, set: { c.setArmed($0) }))
                .toggleStyle(.switch)
                .help(Help.armed)

            if let error = c.setupError {
                Text(error).font(.caption).foregroundStyle(.red).fixedSize(horizontal: false, vertical: true)
            }

            Divider()

            powerSettings

            Picker("Menu bar icon", selection: Binding(get: { c.iconScale }, set: { c.setIconScale($0) })) {
                Text("Small (16 pt)").tag(1.0)
                Text("Large (24 pt)").tag(1.5)
            }
            .help(Help.icon)
            Toggle("Launch at login", isOn: Binding(get: { c.launchAtLogin }, set: { c.launchAtLogin = $0 }))
                .help(Help.login)

            Divider()

            VStack(alignment: .leading, spacing: 3) {
                check("sudo rule (pmset disablesleep only)", c.snapshot.ruleWorks).help(Help.rule)
                check("Boot reset of SleepDisabled", c.snapshot.bootResetInstalled).help(Help.bootReset)
                check(hookText, c.snapshot.lastHook != nil).help(Help.plugin)
                Text(detailsText).foregroundStyle(.secondary).help(Help.details)
            }
            .font(.caption)

            Divider()

            updateSection

            HStack {
                Button("Uninstall…") { c.uninstall() }
                Spacer()
                Button("Quit") { NSApp.terminate(nil) }
                    .keyboardShortcut("q")
            }
        }
        .padding(14)
        .frame(width: 360)
        .onAppear { c.refreshSetup(); c.evaluate() }
    }

    /// Idle window and max unattended on battery and on AC, side by side (Q31).
    private var powerSettings: some View {
        let onAC = c.snapshot.power.onAC
        return Grid(alignment: .leading, horizontalSpacing: 8, verticalSpacing: 6) {
            GridRow {
                Text("")
                powerHeader("Battery", active: !onAC).help(Help.batteryColumn)
                powerHeader("AC", active: onAC).help(Help.acColumn)
            }
            GridRow {
                Text("Idle window").help(Help.idle)
                choice(PowerProfile.idleChoicesBattery, \.idleMinutesBattery, label: minutes).help(Help.idle)
                choice(PowerProfile.idleChoicesAC, \.idleMinutesAC, label: minutes).help(Help.idle)
            }
            GridRow {
                Text("Max unattended").help(Help.maxUnattended)
                choice(PowerProfile.maxChoicesBattery, \.maxHoursBattery, label: hours).help(Help.maxUnattended)
                choice(PowerProfile.maxChoicesAC, \.maxHoursAC, label: hours).help(Help.maxUnattended)
            }
            GridRow {
                Text("Battery floor").help(Help.batteryFloor)
                Picker("Battery floor", selection: Binding(get: { c.batteryFloor }, set: { c.batteryFloor = $0 })) {
                    ForEach(Array(stride(from: 5, through: 50, by: 5)), id: \.self) { Text("\($0) %").tag($0) }
                }
                .labelsHidden()
                .frame(width: 100)
                .help(Help.batteryFloor)
                Text("")
            }
        }
    }

    private func powerHeader(_ title: String, active: Bool) -> some View {
        HStack(spacing: 4) {
            Text(title).fontWeight(active ? .semibold : .regular)
            if active { Circle().fill(.green).frame(width: 6, height: 6) }
        }
        .foregroundStyle(active ? .primary : .secondary)
    }

    private func choice(_ values: [Int], _ key: WritableKeyPath<PowerProfile, Int>, label: @escaping (Int) -> String) -> some View {
        Picker("", selection: Binding(get: { c.profile[keyPath: key] }, set: { var p = c.profile; p[keyPath: key] = $0; c.profile = p })) {
            ForEach(values, id: \.self) { Text(label($0)).tag($0) }
        }
        .labelsHidden()
        .frame(width: 100)
    }

    @ViewBuilder private var updateSection: some View {
        HStack {
            switch updater.state {
            case .available(let r):
                Button("Update to \(r.version)") { updater.install() }.buttonStyle(.borderedProminent)
            case .installing:
                ProgressView().controlSize(.small)
                Text("Updating…")
            case .checking:
                Text("Checking for updates…").foregroundStyle(.secondary)
            case .upToDate:
                Text("Version \(updater.currentVersion), up to date").foregroundStyle(.secondary)
            case .failed(let message):
                Text(message).foregroundStyle(.red).fixedSize(horizontal: false, vertical: true)
            case .idle:
                Text("Version \(updater.currentVersion)").foregroundStyle(.secondary)
            }
            Spacer()
            if updater.state != .installing && updater.state != .checking {
                Button("Check") { updater.check() }
            }
        }
        .font(.caption)
    }

    // MARK: text

    private var statusText: String {
        switch c.decision.status {
        case .disarmed:
            return "Off: the Mac sleeps as usual when the lid closes."
        case .holding(.claudeWorking(let n)):
            return "Awake: Claude is working (\(n) session\(n == 1 ? "" : "s"))."
        case .holding(.noIdleLimit):
            return "Awake while armed: no idle limit on AC\(maxSuffix)."
        case .holding(.recentActivity(let until)):
            return "Awake until \(until.formatted(date: .omitted, time: .shortened)) unless Claude works again."
        case .waiting:
            return "Armed, idle: the Mac may sleep. Claude activity or opening the lid wakes the guard."
        case .limitReached:
            return "Released: no sign of Claude for \(hours(currentMaxHours)) (Max unattended). Claude activity or opening the lid resumes."
        case .problem(.lowBattery(let p)):
            return "Released: battery at \(p) % (floor \(c.batteryFloor) %). Plug in to resume."
        case .problem(.thermal(let level)):
            return "Released: the Mac is too hot (\(level == .critical ? "critical" : "serious"))."
        case .problem(.fault(let f)):
            return faultText(f)
        }
    }

    private func faultText(_ f: Fault) -> String {
        switch f {
        case .crashLoop: return "Stopped after 3 crashes in 10 minutes. Re-arm to try again."
        case .privilegedCommandFailed: return "Cannot change the sleep setting: the sudo rule is missing or broken."
        case .sleepDisabledMismatch: return "The sleep setting did not take the expected value."
        case .sleepDisabledSetElsewhere: return "Sleep was already disabled by something else; leaving it alone."
        case .claudeHooksNotDetected: return "Claude Code plugin not seen yet: install it with /plugin, then send Claude a message."
        }
    }

    private var statusColor: Color {
        if case .problem = c.decision.status { return .red }
        return .secondary
    }

    private var hookText: String {
        guard let t = c.snapshot.lastHook else { return "Claude Code plugin: not seen yet (it shows up after your next message to Claude)" }
        return "Claude Code plugin: last seen \(t.formatted(.relative(presentation: .named)))"
    }

    private var detailsText: String {
        let s = c.snapshot
        let power = s.power.onAC ? "AC" : "battery"
        let pct = s.power.percent.map { " \($0) %" } ?? ""
        let sd = s.sleepDisabled.map { $0 ? "1" : "0" } ?? "?"
        return "Lid \(s.lidClosed ? "closed" : "open") · \(power)\(pct) · SleepDisabled \(sd) · sessions \(s.workingSessions)/\(s.sessions)"
    }

    private var currentMaxHours: Int { c.snapshot.power.onAC ? c.profile.maxHoursAC : c.profile.maxHoursBattery }

    private var maxSuffix: String {
        currentMaxHours == PowerProfile.noLimit ? "" : ", for up to \(hours(currentMaxHours)) without a sign of Claude"
    }

    private func hours(_ h: Int) -> String { h == PowerProfile.noLimit ? "No limit" : "\(h) h" }

    private func minutes(_ m: Int) -> String { m == PowerProfile.noLimit ? "No limit" : m < 60 ? "\(m) min" : (m % 60 == 0 ? "\(m / 60) h" : "\(m / 60) h \(m % 60)") }

    private func check(_ label: String, _ ok: Bool) -> some View {
        HStack(spacing: 4) {
            Image(systemName: ok ? "checkmark.circle.fill" : "xmark.circle").foregroundStyle(ok ? .green : .orange)
            Text(label)
        }
    }
}

/// Hover texts for the menu (Q31).
private enum Help {
    static let armed = "Master switch. When on, the Mac stays awake with the lid closed while Claude Code works, then for the idle window. When off, the Mac sleeps as usual. It never turns itself back on after a restart."
    static let idle = "How long the Mac stays awake after Claude stops working: the end of its turn and of any command it is still running. It starts again whenever Claude works, you open the lid or you switch the app on. No limit (on AC): stays awake while the app is on, within Max unattended."
    static let maxUnattended = "Safety cap: never keep the Mac awake longer than this after the last sign of life from Claude (any activity) or from you (switching the app on, opening the lid). Stops a forgotten command, such as a dev server, from keeping the Mac awake all night. It overrides the idle window and running commands."
    static let batteryFloor = "On battery, let the Mac sleep when the charge drops below this level, even if Claude is working. Resumes when plugged in, or 5 % above the floor."
    static let batteryColumn = "Settings used while the Mac runs on battery. The dot shows the column in use now. Unplugging applies them at once: if Claude has been idle longer than the battery idle window, the Mac may sleep right away."
    static let acColumn = "Settings used while the Mac is plugged in. The dot shows the column in use now. No limit is offered on AC only."
    static let icon = "Size of the character in the menu bar."
    static let login = "Start the app when you log in. It starts switched off, whatever its state before."
    static let rule = "Lets the app run exactly 'pmset -a disablesleep 0' and '1' without a password. Installed once, with your administrator password, the first time you switch the app on."
    static let bootReset = "At startup, macOS resets the sleep setting, so a Mac that restarted while the app was on can still sleep."
    static let plugin = "The Claude Code plugin tells the app when Claude is working. Install it with /plugin; it shows up after your next message to Claude."
    static let details = "Live state: lid, power source and charge, the macOS SleepDisabled setting (1 = kept awake), and Claude sessions working / open."
}
