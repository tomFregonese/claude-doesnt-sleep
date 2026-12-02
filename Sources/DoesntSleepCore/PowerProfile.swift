import Foundation

/// Idle window and max unattended, chosen separately on battery and on AC. 0 means no limit, which is
/// offered on AC only: on battery both are always bounded.
public struct PowerProfile: Equatable, Sendable {
    public var idleMinutesBattery: Int
    public var idleMinutesAC: Int
    public var maxHoursBattery: Int
    public var maxHoursAC: Int

    public static let noLimit = 0
    public static let idleChoicesBattery = [5, 10, 15, 30, 45, 60, 90, 120, 240]
    public static let idleChoicesAC = idleChoicesBattery + [noLimit]
    public static let maxChoicesBattery = [1, 2, 4, 8, 12, 24]
    public static let maxChoicesAC = maxChoicesBattery + [noLimit]

    /// Defaults for a new install: cautious on battery, longer on AC.
    public static let defaults = PowerProfile(idleMinutesBattery: 30, idleMinutesAC: 60, maxHoursBattery: 2, maxHoursAC: 8)

    public init(idleMinutesBattery: Int, idleMinutesAC: Int, maxHoursBattery: Int, maxHoursAC: Int) {
        self.idleMinutesBattery = Self.clamp(idleMinutesBattery, to: Self.idleChoicesBattery)
        self.idleMinutesAC = Self.clamp(idleMinutesAC, to: Self.idleChoicesAC)
        self.maxHoursBattery = Self.clamp(maxHoursBattery, to: Self.maxChoicesBattery)
        self.maxHoursAC = Self.clamp(maxHoursAC, to: Self.maxChoicesAC)
    }

    /// The idle window that applies now; nil = no limit.
    public func idleWindow(onAC: Bool) -> TimeInterval? {
        let m = onAC ? idleMinutesAC : idleMinutesBattery
        return m == Self.noLimit ? nil : TimeInterval(m * 60)
    }

    /// The max unattended limit that applies now; nil = no limit.
    public func maxUnattended(onAC: Bool) -> TimeInterval? {
        let h = onAC ? maxHoursAC : maxHoursBattery
        return h == Self.noLimit ? nil : TimeInterval(h * 3600)
    }

    /// A stored value that is not offered (an old "no limit" on battery, a hand-edited value) becomes
    /// the largest offered value not above it, or the largest one for "no limit".
    static func clamp(_ value: Int, to choices: [Int]) -> Int {
        if choices.contains(value) { return value }
        let bounded = choices.filter { $0 != noLimit }
        if value == noLimit { return bounded.max()! }
        return bounded.filter { $0 <= value }.max() ?? bounded.min()!
    }
}
