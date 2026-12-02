import Foundation
import DoesntSleepCore

enum Paths {
    static let support = FileManager.default.homeDirectoryForCurrentUser
        .appendingPathComponent("Library/Application Support/ClaudeDoesntSleep", isDirectory: true)
    static let sessions = support.appendingPathComponent("sessions", isDirectory: true)
    /// Touched by every plugin hook: proves the plugin is installed and working.
    static let hookHeartbeat = support.appendingPathComponent("hook-heartbeat")
}

/// Settings and the state that must survive a crash, in UserDefaults.
struct Store {
    private let d = UserDefaults.standard

    /// Idle window and max unattended, on battery and on AC (Q31). 0 = no limit (AC only).
    /// Before 0.2.0 there was one value of each (`idleMinutes`, `maxUnattendedHours`): it is copied to
    /// both columns, so an update changes nothing until the user does.
    var profile: PowerProfile {
        get {
            let def = PowerProfile.defaults
            let oldIdle = d.object(forKey: "idleMinutes") as? Int
            let oldMax = d.object(forKey: "maxUnattendedHours") as? Int
            return PowerProfile(
                idleMinutesBattery: d.object(forKey: "idleMinutesBattery") as? Int ?? oldIdle ?? def.idleMinutesBattery,
                idleMinutesAC: d.object(forKey: "idleMinutesAC") as? Int ?? oldIdle ?? def.idleMinutesAC,
                maxHoursBattery: d.object(forKey: "maxHoursBattery") as? Int ?? oldMax ?? def.maxHoursBattery,
                maxHoursAC: d.object(forKey: "maxHoursAC") as? Int ?? oldMax ?? def.maxHoursAC)
        }
        nonmutating set {
            d.set(newValue.idleMinutesBattery, forKey: "idleMinutesBattery")
            d.set(newValue.idleMinutesAC, forKey: "idleMinutesAC")
            d.set(newValue.maxHoursBattery, forKey: "maxHoursBattery")
            d.set(newValue.maxHoursAC, forKey: "maxHoursAC")
            d.removeObject(forKey: "idleMinutes")
            d.removeObject(forKey: "maxUnattendedHours")
        }
    }
    var batteryFloor: Int {
        get { d.object(forKey: "batteryFloor") as? Int ?? 20 }                     // Q11
        nonmutating set { d.set(min(50, max(5, newValue)), forKey: "batteryFloor") }
    }
    var launchAtLogin: Bool {
        get { d.object(forKey: "launchAtLogin") as? Bool ?? true }                 // Q-E
        nonmutating set { d.set(newValue, forKey: "launchAtLogin") }
    }
    /// Menu bar size: points per art pixel (1 = 16 pt, 1.5 = 24 pt). To be chosen in the real menu bar.
    var iconScale: Double {
        get { d.object(forKey: "iconScale") as? Double ?? 1.5 }
        nonmutating set { d.set(newValue, forKey: "iconScale") }
    }

    // Crash recovery (Q-F, Q-G).
    var armed: Bool {
        get { d.bool(forKey: "armed") }
        nonmutating set { d.set(newValue, forKey: "armed") }
    }
    var armedAt: Date? {
        get { d.object(forKey: "armedAt") as? Date }
        nonmutating set { d.set(newValue, forKey: "armedAt") }
    }
    var armedBootTime: Int {
        get { d.integer(forKey: "armedBootTime") }
        nonmutating set { d.set(newValue, forKey: "armedBootTime") }
    }
    var cleanExit: Bool {
        get { d.object(forKey: "cleanExit") as? Bool ?? true }
        nonmutating set { d.set(newValue, forKey: "cleanExit") }
    }
    /// SleepDisabled is 1 because we set it: we only ever reset what we set.
    var ownsSleepDisabled: Bool {
        get { d.bool(forKey: "ownsSleepDisabled") }
        nonmutating set { d.set(newValue, forKey: "ownsSleepDisabled") }
    }
    /// Set just before the app exits to let launchd relaunch the updated version: resume, not a crash.
    var restartingForUpdate: Bool {
        get { d.bool(forKey: "restartingForUpdate") }
        nonmutating set { d.set(newValue, forKey: "restartingForUpdate") }
    }
    var crashTimes: [Date] {
        get { d.array(forKey: "crashTimes") as? [Date] ?? [] }
        nonmutating set { d.set(newValue, forKey: "crashTimes") }
    }
}

/// Reads the per-session files written by the plugin hooks, dropping sessions whose process is gone.
enum SessionReader {
    static func load() -> [SessionActivity] {
        let fm = FileManager.default
        guard let names = try? fm.contentsOfDirectory(atPath: Paths.sessions.path) else { return [] }
        let table = ProcessTable.snapshot()
        var result: [SessionActivity] = []
        for name in names where name.hasSuffix(".json") {
            let id = String(name.dropLast(5))
            let url = Paths.sessions.appendingPathComponent(name)
            guard SessionFile.isValidID(id), let data = try? Data(contentsOf: url),
                  let file = SessionFile.parse(data) else { continue }
            guard ProcessTable.isClaude(file.pid) else {        // crashed or quit without SessionEnd
                try? fm.removeItem(at: url)
                continue
            }
            result.append(SessionActivity(
                id: id, state: file.state, timestamp: Date(timeIntervalSince1970: file.ts),
                hasBackgroundWork: ProcessTable.hasBashToolDescendant(of: file.pid, in: table)))
        }
        return result
    }
}
