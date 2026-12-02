import Foundation

/// macOS thermal pressure, mirrored from `ProcessInfo.ThermalState` so the core stays Foundation-only.
public enum ThermalLevel: Int, Comparable, Sendable {
    case nominal, fair, serious, critical
    public static func < (a: ThermalLevel, b: ThermalLevel) -> Bool { a.rawValue < b.rawValue }
}

/// What one Claude Code session is doing, as reported by the plugin hooks plus the process tree.
public struct SessionActivity: Equatable, Sendable {
    public enum State: String, Codable, Sendable { case busy, idle }
    public var id: String
    public var state: State
    /// When the state was last written by a hook.
    public var timestamp: Date
    /// A Bash tool command (foreground or `run_in_background`) is still running under this session.
    public var hasBackgroundWork: Bool

    public init(id: String, state: State, timestamp: Date, hasBackgroundWork: Bool = false) {
        self.id = id
        self.state = state
        self.timestamp = timestamp
        self.hasBackgroundWork = hasBackgroundWork
    }

    public var isWorking: Bool { state == .busy || hasBackgroundWork }
}

/// Something wrong that the user should see (the "dead" icon), beyond battery and heat.
public enum Fault: Int, Comparable, Hashable, Sendable {
    // Ordered by display priority: the first present one is shown.
    case crashLoop
    case privilegedCommandFailed
    case sleepDisabledMismatch
    case sleepDisabledSetElsewhere
    case claudeHooksNotDetected

    public static func < (a: Fault, b: Fault) -> Bool { a.rawValue < b.rawValue }
}

public enum Problem: Equatable, Sendable {
    case lowBattery(percent: Int)
    case thermal(ThermalLevel)
    case fault(Fault)
}

public enum HoldReason: Equatable, Sendable {
    /// At least one session is mid-turn or running a command.
    case claudeWorking(sessions: Int)
    /// Recent activity (Claude turn end, arming, lid open); held until the date.
    case recentActivity(until: Date)
    /// The idle window has no limit (on AC, if chosen): held while armed, within Max unattended.
    case noIdleLimit
}

public enum Status: Equatable, Sendable {
    case disarmed
    case holding(HoldReason)
    /// Armed, but the idle window has run out: the Mac may sleep.
    case waiting
    /// Armed, but Claude gave no sign of life for longer than the limit (e.g. a forgotten dev server
    /// kept running in the background): released, the Mac may sleep.
    case limitReached
    case problem(Problem)
}

public struct Inputs: Sendable {
    public var armed: Bool
    public var now: Date
    /// nil = no limit: held while armed (still cut by `maxUnattended`).
    public var idleWindow: TimeInterval?
    public var batteryFloor: Int
    /// Latest of: arming time, last time the lid was seen open (Q-A, Q9).
    public var lastUserActivity: Date?
    /// Last time a session was seen working (mid-turn or running a command). The idle window starts
    /// when the work ends, not at the last message: a 40-minute command must not be followed by sleep.
    public var lastWorkSeen: Date?
    /// Last hook call from any Claude Code session (any event).
    public var lastHookActivity: Date?
    /// Never hold more than this long after the last sign of life from Claude or the user. nil = no limit.
    public var maxUnattended: TimeInterval?
    public var lidOpen: Bool
    public var sessions: [SessionActivity]
    public var onAC: Bool
    /// nil on a Mac without a battery.
    public var batteryPercent: Int?
    public var thermal: ThermalLevel
    /// Carried over from the previous decision (battery hysteresis, Q-B).
    public var batteryLatched: Bool
    public var faults: Set<Fault>

    public init(armed: Bool, now: Date, idleWindow: TimeInterval?, batteryFloor: Int,
                lastUserActivity: Date?, lidOpen: Bool, sessions: [SessionActivity],
                onAC: Bool, batteryPercent: Int?, thermal: ThermalLevel,
                batteryLatched: Bool, faults: Set<Fault>, lastWorkSeen: Date? = nil,
                lastHookActivity: Date? = nil, maxUnattended: TimeInterval? = nil) {
        self.lastHookActivity = lastHookActivity
        self.maxUnattended = maxUnattended
        self.lastWorkSeen = lastWorkSeen
        self.armed = armed
        self.now = now
        self.idleWindow = idleWindow
        self.batteryFloor = batteryFloor
        self.lastUserActivity = lastUserActivity
        self.lidOpen = lidOpen
        self.sessions = sessions
        self.onAC = onAC
        self.batteryPercent = batteryPercent
        self.thermal = thermal
        self.batteryLatched = batteryLatched
        self.faults = faults
    }
}

public struct Decision: Equatable, Sendable {
    /// The value `SleepDisabled` should have.
    public var wantSleepDisabled: Bool
    public var status: Status
    public var batteryLatched: Bool
    /// When the idle window ends, if it is running.
    public var deadline: Date?

    public init(wantSleepDisabled: Bool, status: Status, batteryLatched: Bool, deadline: Date?) {
        self.wantSleepDisabled = wantSleepDisabled
        self.status = status
        self.batteryLatched = batteryLatched
        self.deadline = deadline
    }
}

public enum Policy {
    /// Once released for low battery, stay released until plugged in or this many points above the floor.
    public static let batteryHysteresis = 5

    public static func decide(_ i: Inputs) -> Decision {
        let latched = batteryLatch(i)

        guard i.armed else {
            let status: Status = i.faults.contains(.crashLoop) ? .problem(.fault(.crashLoop)) : .disarmed
            return Decision(wantSleepDisabled: false, status: status, batteryLatched: latched, deadline: nil)
        }

        // Unattended limit: counted from the last sign of life of Claude (any hook) or of the user
        // (arming, lid open). Cuts everything, including background commands and the idle window.
        let signOfLife = i.lidOpen ? i.now : [i.lastHookActivity, i.lastUserActivity].compactMap { $0 }.max()
        let limitReached = i.maxUnattended.map { cap in signOfLife.map { i.now >= $0.addingTimeInterval(cap) } ?? false } ?? false

        // Activity: working sessions hold indefinitely; everything else opens an idle window.
        let working = i.sessions.filter(\.isWorking)
        var last = i.lastUserActivity
        if i.lidOpen { last = i.now }
        if let w = i.lastWorkSeen { last = max(last ?? w, w) }
        for s in i.sessions where !s.isWorking {
            last = max(last ?? s.timestamp, s.timestamp)
        }
        let deadline = working.isEmpty ? i.idleWindow.flatMap { w in last.map { $0.addingTimeInterval(w) } } : nil
        let windowOpen = i.idleWindow == nil || (deadline.map { i.now < $0 } ?? false)
        let active = !limitReached && (!working.isEmpty || windowOpen)

        // Guards release the Mac whatever the activity.
        if latched {
            return Decision(wantSleepDisabled: false,
                            status: .problem(.lowBattery(percent: i.batteryPercent ?? 0)),
                            batteryLatched: true, deadline: deadline)
        }
        if i.thermal >= .serious {
            return Decision(wantSleepDisabled: false, status: .problem(.thermal(i.thermal)),
                            batteryLatched: latched, deadline: deadline)
        }

        var status: Status
        if limitReached {
            status = .limitReached
        } else if !working.isEmpty {
            status = .holding(.claudeWorking(sessions: working.count))
        } else if active, let d = deadline {
            status = .holding(.recentActivity(until: d))
        } else if active {
            status = .holding(.noIdleLimit)
        } else {
            status = .waiting
        }
        // Faults change what is shown, not what is wanted: the controller decides what it can apply.
        if let fault = i.faults.min() {
            status = .problem(.fault(fault))
        }
        return Decision(wantSleepDisabled: active, status: status, batteryLatched: latched, deadline: deadline)
    }

    static func batteryLatch(_ i: Inputs) -> Bool {
        if i.onAC { return false }
        guard let p = i.batteryPercent else { return false }
        if p < i.batteryFloor { return true }
        if p >= i.batteryFloor + batteryHysteresis { return false }
        return i.batteryLatched
    }
}

/// The three menu bar pictures (plus the steam variant of the first).
public enum IconKind: Equatable, Sendable {
    case cupSteaming   // holding the Mac awake
    case cupStill      // armed, idle window over
    case sleeping      // disarmed
    case dead          // any problem
}

extension Status {
    public var icon: IconKind {
        switch self {
        case .disarmed: return .sleeping
        case .holding: return .cupSteaming
        case .waiting: return .cupStill
        case .limitReached: return .cupStill
        case .problem: return .dead
        }
    }
}
