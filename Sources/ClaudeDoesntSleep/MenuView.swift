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

            if let error = c.setupError {
                Text(error).font(.caption).foregroundStyle(.red).fixedSize(horizontal: false, vertical: true)
            }

            Divider()

            Picker("Idle window", selection: Binding(get: { c.idleMinutes }, set: { c.idleMinutes = $0 })) {
                ForEach([5, 10, 15, 30, 45, 60, 90, 120, 240], id: \.self) { Text(minutes($0)).tag($0) }
            }
            Picker("Max unattended", selection: Binding(get: { c.maxUnattendedHours }, set: { c.maxUnattendedHours = $0 })) {
                ForEach([1, 2, 4, 8, 12], id: \.self) { Text("\($0) h").tag($0) }
                Text("No limit").tag(0)
            }
            Picker("Battery floor", selection: Binding(get: { c.batteryFloor }, set: { c.batteryFloor = $0 })) {
                ForEach(Array(stride(from: 5, through: 50, by: 5)), id: \.self) { Text("\($0) %").tag($0) }
            }
            Picker("Menu bar icon", selection: Binding(get: { c.iconScale }, set: { c.setIconScale($0) })) {
                Text("Small (16 pt)").tag(1.0)
                Text("Large (24 pt)").tag(1.5)
            }
            Toggle("Launch at login", isOn: Binding(get: { c.launchAtLogin }, set: { c.launchAtLogin = $0 }))

            Divider()

            VStack(alignment: .leading, spacing: 3) {
                check("sudo rule (pmset disablesleep only)", c.snapshot.ruleWorks)
                check("Boot reset of SleepDisabled", c.snapshot.bootResetInstalled)
                check(hookText, c.snapshot.lastHook != nil)
                Text(detailsText).foregroundStyle(.secondary)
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
        .frame(width: 320)
        .onAppear { c.refreshSetup(); c.evaluate() }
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
        case .holding(.recentActivity(let until)):
            return "Awake until \(until.formatted(date: .omitted, time: .shortened)) unless Claude works again."
        case .waiting:
            return "Armed, idle: the Mac may sleep. Claude activity or opening the lid wakes the guard."
        case .limitReached:
            return "Released: no sign of Claude for \(c.maxUnattendedHours) h (Max unattended). Claude activity or opening the lid resumes."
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

    private func minutes(_ m: Int) -> String { m < 60 ? "\(m) min" : (m % 60 == 0 ? "\(m / 60) h" : "\(m / 60) h \(m % 60)") }

    private func check(_ label: String, _ ok: Bool) -> some View {
        HStack(spacing: 4) {
            Image(systemName: ok ? "checkmark.circle.fill" : "xmark.circle").foregroundStyle(ok ? .green : .orange)
            Text(label)
        }
    }
}
