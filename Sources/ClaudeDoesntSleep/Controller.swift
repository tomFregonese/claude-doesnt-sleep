import AppKit
import Foundation
import os
import DoesntSleepCore

/// Read with: log show --last 1h --predicate 'subsystem == "io.github.tomfregonese.claude-doesnt-sleep"'
let log = Logger(subsystem: "io.github.tomfregonese.claude-doesnt-sleep", category: "app")

/// Glue between the system and `Policy`. Everything runs on the main thread.
final class Controller: ObservableObject {
    static let shared = Controller()

    struct Snapshot: Equatable {
        var lidClosed = false
        var sleepDisabled: Bool?
        var power = SystemProbe.Power(onAC: true, percent: nil)
        var thermal: ThermalLevel = .nominal
        var sessions = 0
        var workingSessions = 0
        var externalDisplays = 0
        var lastHook: Date?
        var ruleWorks = false
        var bootResetInstalled = false
    }

    let store = Store()
    @Published private(set) var armed = false
    @Published private(set) var decision = Decision(wantSleepDisabled: false, status: .disarmed, batteryLatched: false, deadline: nil)
    @Published private(set) var snapshot = Snapshot()
    @Published var setupError: String?
    @Published var iconScale: Double = 1.5

    private var faults: Set<Fault> = []
    private var batteryLatched = false
    /// SleepDisabled was already 1, set by someone else, when we armed: we never touch it then.
    private var foreignHold = false
    private var lastLidOpen: Date?
    private var lastWorkSeen: Date?
    private var lastLoggedLidClosed: Bool?
    private var wasLidClosed = false
    private var watchers: Watchers?
    private var timer: Timer?

    var idleMinutes: Int {
        get { store.idleMinutes }
        set { store.idleMinutes = newValue; objectWillChange.send(); evaluate() }
    }
    var maxUnattendedHours: Int {
        get { store.maxUnattendedHours }
        set { store.maxUnattendedHours = newValue; objectWillChange.send(); evaluate() }
    }
    var batteryFloor: Int {
        get { store.batteryFloor }
        set { store.batteryFloor = newValue; objectWillChange.send(); evaluate() }
    }
    var launchAtLogin: Bool {
        get { store.launchAtLogin }
        set { store.launchAtLogin = newValue; objectWillChange.send(); LaunchAgent.updateIfInstalled(runAtLoad: newValue) }
    }

    // MARK: lifecycle

    func start() {
        iconScale = store.iconScale
        recoverOnLaunch()
        let w = Watchers(onChange: { [weak self] in self?.evaluate() },
                         onScreenWake: { [weak self] in self?.screenWoke() })
        w.start()
        watchers = w
        timer = Timer.scheduledTimer(withTimeInterval: 15, repeats: true) { [weak self] _ in self?.evaluate() }
        refreshSetup()
        evaluate()
    }

    /// Q-F / Q-G / Q20 bis: resume after a crash in the same boot, start disarmed otherwise.
    private func recoverOnLaunch() {
        let now = Date()
        let sameBoot = store.armedBootTime == SystemProbe.bootTime()
        let updated = store.restartingForUpdate
        store.restartingForUpdate = false
        let crashed = store.armed && !store.cleanExit && sameBoot
        store.cleanExit = false
        if updated && store.armed && sameBoot {
            armed = true                                  // relaunched by an update: carry on
            log.notice("relaunched after update, still armed")
        } else if crashed {
            let recent = store.crashTimes.filter { now.timeIntervalSince($0) < 600 } + [now]
            store.crashTimes = recent
            if recent.count >= 3 {
                faults.insert(.crashLoop)
                store.crashTimes = []
                disarm(keepCrashLoop: true)
            } else {
                armed = true
            }
        } else {
            store.armed = false
            armed = false
            release()
        }
    }

    /// The updater replaced the app: exit so launchd starts the new version, keeping the armed state.
    func exitForUpdate() -> Never {
        store.restartingForUpdate = true
        log.notice("exiting to relaunch the updated app")
        if LaunchAgent.isManagedByLaunchd {
            exit(75)   // non-zero: KeepAlive relaunches it (launchd may wait up to ~10 s)
        }
        Shell.run("/usr/bin/open", ["-n", Bundle.main.bundlePath])
        exit(0)
    }

    /// Called from applicationWillTerminate: Quit, logout, shutdown. A crash never gets here.
    func shutdown() {
        disarm()
        store.cleanExit = true
    }

    // MARK: user actions

    func setArmed(_ on: Bool) { on ? arm() : disarm() }

    func arm() {
        setupError = nil
        if !Privileged.ruleWorks() || !Privileged.bootResetInstalled() {
            do { try Privileged.install() } catch {
                setupError = "Setup not completed: \(error.localizedDescription)"
                refreshSetup()
                return
            }
        }
        faults.removeAll()
        foreignHold = SystemProbe.sleepDisabled == true && !store.ownsSleepDisabled
        armed = true
        store.armed = true
        store.armedAt = Date()
        store.armedBootTime = SystemProbe.bootTime()
        refreshSetup()
        evaluate()
    }

    func disarm(keepCrashLoop: Bool = false) {
        armed = false
        store.armed = false
        foreignHold = false
        faults = keepCrashLoop ? faults.intersection([.crashLoop]) : []
        release()
        evaluate()
    }

    func setIconScale(_ s: Double) {
        store.iconScale = s
        iconScale = s
    }

    func uninstall() {
        setupError = nil
        armed = false
        store.armed = false
        let reset = store.ownsSleepDisabled && SystemProbe.sleepDisabled == true
        do {
            try Privileged.uninstall(resetSleepDisabled: reset)
        } catch {
            setupError = "Uninstall not completed: \(error.localizedDescription)"
            return
        }
        store.ownsSleepDisabled = false
        store.cleanExit = true
        try? FileManager.default.removeItem(at: Paths.support)
        if let id = Bundle.main.bundleIdentifier {
            UserDefaults.standard.removePersistentDomain(forName: id)
            // cfprefsd leaves an empty plist behind: remove the file as well.
            let prefs = FileManager.default.homeDirectoryForCurrentUser
                .appendingPathComponent("Library/Preferences/\(id).plist")
            try? FileManager.default.removeItem(at: prefs)
        }
        log.notice("uninstalled")
        LaunchAgent.removeAndExit()
    }

    // MARK: evaluation

    func refreshSetup() {
        snapshot.ruleWorks = Privileged.ruleWorks()
        snapshot.bootResetInstalled = Privileged.bootResetInstalled()
    }

    func evaluate() {
        let now = Date()
        let lidClosed = SystemProbe.lidClosed
        if !lidClosed { lastLidOpen = now }
        let sessions = SessionReader.load()
        if sessions.contains(where: \.isWorking) { lastWorkSeen = now }
        let power = SystemProbe.power()
        let thermal = SystemProbe.thermal
        let lastHook = (try? FileManager.default.attributesOfItem(atPath: Paths.hookHeartbeat.path))?[.modificationDate] as? Date

        if armed && lastHook == nil { faults.insert(.claudeHooksNotDetected) } else { faults.remove(.claudeHooksNotDetected) }
        if foreignHold { faults.insert(.sleepDisabledSetElsewhere) } else { faults.remove(.sleepDisabledSetElsewhere) }

        func inputs() -> Inputs {
            Inputs(armed: armed, now: now, idleWindow: TimeInterval(store.idleMinutes * 60),
                   batteryFloor: store.batteryFloor,
                   lastUserActivity: [store.armedAt, lastLidOpen].compactMap { $0 }.max(),
                   lidOpen: !lidClosed, sessions: sessions, onAC: power.onAC, batteryPercent: power.percent,
                   thermal: thermal, batteryLatched: batteryLatched, faults: faults, lastWorkSeen: lastWorkSeen, lastHookActivity: lastHook,
                   maxUnattended: store.maxUnattendedHours > 0 ? TimeInterval(store.maxUnattendedHours * 3600) : nil)
        }
        var d = Policy.decide(inputs())
        batteryLatched = d.batteryLatched
        if armed { apply(want: d.wantSleepDisabled) }
        d = Policy.decide(inputs())   // apply() may have added or cleared a fault
        // Log changes of state only: "awake until" moves forward every few seconds while the lid is open.
        if Self.kind(d.status) != Self.kind(decision.status) || lidClosed != lastLoggedLidClosed {
            lastLoggedLidClosed = lidClosed
            log.notice("status: \(Self.kind(d.status), privacy: .public) lid=\(lidClosed ? "closed" : "open", privacy: .public) power=\(power.onAC ? "AC" : "battery", privacy: .public) \(power.percent ?? -1, privacy: .public)%")
        }
        decision = d

        let actual = SystemProbe.sleepDisabled
        let external = SystemProbe.externalDisplayCount()
        if lidClosed && armed && actual == true && external == 0 && (!wasLidClosed || d.wantSleepDisabled) {
            SystemProbe.sleepDisplayIfLidStillClosed()       // Q14
        }
        wasLidClosed = lidClosed

        var s = snapshot
        s.lidClosed = lidClosed
        s.sleepDisabled = actual
        s.power = power
        s.thermal = thermal
        s.sessions = sessions.count
        s.workingSessions = sessions.filter { $0.state == .busy || $0.hasBackgroundWork }.count
        s.externalDisplays = external
        s.lastHook = lastHook
        if s != snapshot { snapshot = s }
    }

    private func screenWoke() {
        guard armed, decision.wantSleepDisabled, SystemProbe.externalDisplayCount() == 0 else { return }
        SystemProbe.sleepDisplayIfLidStillClosed()
    }

    /// Make SleepDisabled match the wish, touching only what we own.
    private func apply(want: Bool) {
        guard !foreignHold else { return }
        let actual = SystemProbe.sleepDisabled
        if want && actual != true {
            guard Privileged.setSleepDisabled(true) else { faults.insert(.privilegedCommandFailed); log.error("setting SleepDisabled=1 failed"); return }
            store.ownsSleepDisabled = true
            log.notice("SleepDisabled set to 1 (hold)")
        } else if !want && actual == true && store.ownsSleepDisabled {
            guard Privileged.setSleepDisabled(false) else { faults.insert(.privilegedCommandFailed); log.error("setting SleepDisabled=0 failed"); return }
            store.ownsSleepDisabled = false
            log.notice("SleepDisabled set to 0 (release)")
        }
        faults.remove(.privilegedCommandFailed)
        let after = SystemProbe.sleepDisabled
        let mismatch = want ? after != true : (after == true && store.ownsSleepDisabled)
        if mismatch { faults.insert(.sleepDisabledMismatch) } else { faults.remove(.sleepDisabledMismatch) }
    }

    /// Reset SleepDisabled if (and only if) we set it.
    private func release() {
        guard store.ownsSleepDisabled else { return }
        if SystemProbe.sleepDisabled != true || Privileged.setSleepDisabled(false) {
            store.ownsSleepDisabled = false
            log.notice("SleepDisabled released (disarm or quit)")
        }
    }

    /// The status without its changing details (deadline), for the log.
    private static func kind(_ s: Status) -> String {
        switch s {
        case .disarmed: return "disarmed"
        case .holding(.claudeWorking): return "holding (Claude working)"
        case .holding(.recentActivity): return "holding (idle window)"
        case .waiting: return "waiting (window over)"
        case .limitReached: return "released (max unattended)"
        case .problem(let p): return "problem (\(p))"
        }
    }
}
