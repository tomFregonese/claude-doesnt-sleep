import AppKit
import CoreGraphics
import Foundation
import IOKit
import IOKit.ps
import IOKit.pwr_mgt
import DoesntSleepCore

/// Read-only access to the machine state. Nothing here needs root.
enum SystemProbe {
    private static func rootDomainBool(_ key: String) -> Bool? {
        let rd = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching("IOPMrootDomain"))
        guard rd != 0 else { return nil }
        defer { IOObjectRelease(rd) }
        guard let v = IORegistryEntryCreateCFProperty(rd, key as CFString, kCFAllocatorDefault, 0)?.takeRetainedValue()
        else { return nil }
        return (v as? NSNumber)?.boolValue
    }

    static var lidClosed: Bool { rootDomainBool("AppleClamshellState") ?? false }

    /// Read from the registry: `pmset -g` only prints this line when it is 1 (seen 2026-11-15).
    static var sleepDisabled: Bool? { rootDomainBool("SleepDisabled") }

    struct Power: Equatable { var onAC: Bool; var percent: Int? }

    static func power() -> Power {
        let info = IOPSCopyPowerSourcesInfo().takeRetainedValue()
        let providing = IOPSGetProvidingPowerSourceType(info)?.takeUnretainedValue() as String?
        var percent: Int?
        let list = IOPSCopyPowerSourcesList(info).takeRetainedValue() as [CFTypeRef]
        for source in list {
            guard let d = IOPSGetPowerSourceDescription(info, source)?.takeUnretainedValue() as? [String: Any],
                  (d[kIOPSTypeKey] as? String) == kIOPSInternalBatteryType,
                  let cur = d[kIOPSCurrentCapacityKey] as? Int, let max = d[kIOPSMaxCapacityKey] as? Int, max > 0
            else { continue }
            percent = cur * 100 / max
        }
        return Power(onAC: providing != kIOPMBatteryPowerKey, percent: percent)
    }

    static var thermal: ThermalLevel {
        switch ProcessInfo.processInfo.thermalState {
        case .nominal: return .nominal
        case .fair: return .fair
        case .serious: return .serious
        case .critical: return .critical
        @unknown default: return .serious
        }
    }

    static func externalDisplayCount() -> Int {
        var count: UInt32 = 0
        guard CGGetOnlineDisplayList(0, nil, &count) == .success, count > 0 else { return 0 }
        var ids = [CGDirectDisplayID](repeating: 0, count: Int(count))
        guard CGGetOnlineDisplayList(count, &ids, &count) == .success else { return 0 }
        return ids.prefix(Int(count)).filter { CGDisplayIsBuiltin($0) == 0 }.count
    }

    /// Identifies the current boot, to tell a crash relaunch from a reboot (Q-F, Q20 bis).
    static func bootTime() -> Int {
        var tv = timeval()
        var size = MemoryLayout<timeval>.size
        var mib: [Int32] = [CTL_KERN, KERN_BOOTTIME]
        guard sysctl(&mib, 2, &tv, &size, nil, 0) == 0 else { return 0 }
        return tv.tv_sec
    }

    /// Turns the display off (no root needed). Re-checks the lid right before: polling raced with
    /// opening the lid in test S2 and blacked out a freshly opened screen.
    static func sleepDisplayIfLidStillClosed() {
        guard lidClosed else { return }
        _ = Shell.run("/usr/bin/pmset", ["displaysleepnow"])
    }
}

/// The process table, read with sysctl.
enum ProcessTable {
    struct Entry { let pid: pid_t; let ppid: pid_t; let name: String }

    static func snapshot() -> [Entry] {
        var mib: [Int32] = [CTL_KERN, KERN_PROC, KERN_PROC_ALL, 0]
        var size = 0
        guard sysctl(&mib, 4, nil, &size, nil, 0) == 0 else { return [] }
        let stride = MemoryLayout<kinfo_proc>.stride
        var procs = [kinfo_proc](repeating: kinfo_proc(), count: size / stride + 32)
        size = procs.count * stride
        guard sysctl(&mib, 4, &procs, &size, nil, 0) == 0 else { return [] }
        return procs.prefix(size / stride).map { p in
            var comm = p.kp_proc.p_comm
            let name = withUnsafeBytes(of: &comm) { String(decoding: $0.prefix(while: { $0 != 0 }), as: UTF8.self) }
            return Entry(pid: p.kp_proc.p_pid, ppid: p.kp_eproc.e_ppid, name: name)
        }
    }

    /// Full command line of a process (our own processes only; others return nil).
    static func arguments(of pid: pid_t) -> String? {
        var mib: [Int32] = [CTL_KERN, KERN_PROCARGS2, pid]
        var size = 0
        guard sysctl(&mib, 3, nil, &size, nil, 0) == 0, size > 4 else { return nil }
        var buf = [UInt8](repeating: 0, count: size)
        guard sysctl(&mib, 3, &buf, &size, nil, 0) == 0, size > 4 else { return nil }
        return String(decoding: buf[4..<size].map { $0 == 0 ? 0x20 : $0 }, as: UTF8.self)
    }

    /// True when `pid` is a live Claude Code process. The kernel name (p_comm) is useless here: the
    /// `claude` command is a symlink to a file named after the version (e.g. `versions/2.1.325`), so
    /// p_comm is "2.1.325". Like the hook (`ps -o comm=`), check the name it was launched as (argv[0]).
    static func isClaude(_ pid: pid_t) -> Bool {
        guard pid > 1 else { return false }
        var mib: [Int32] = [CTL_KERN, KERN_PROCARGS2, pid]
        var size = 0
        guard sysctl(&mib, 3, nil, &size, nil, 0) == 0, size > 4 else { return false }
        var buf = [UInt8](repeating: 0, count: size)
        guard sysctl(&mib, 3, &buf, &size, nil, 0) == 0, size > 4 else { return false }
        // Layout: argc (Int32), exec path, NUL padding, argv[0], NUL, ...
        var i = 4
        while i < size, buf[i] != 0 { i += 1 }
        while i < size, buf[i] == 0 { i += 1 }
        var j = i
        while j < size, buf[j] != 0 { j += 1 }
        let argv0 = String(decoding: buf[i..<j], as: UTF8.self)
        return argv0.split(separator: "/").last == "claude"
    }

    /// True when a descendant of `root` is a shell started by Claude Code's Bash tool (Q7b).
    static func hasBashToolDescendant(of root: pid_t, in table: [Entry]) -> Bool {
        var children: [pid_t: [pid_t]] = [:]
        for e in table { children[e.ppid, default: []].append(e.pid) }
        var queue = children[root] ?? []
        var seen = Set<pid_t>()
        while let pid = queue.popLast() {
            guard seen.insert(pid).inserted else { continue }
            if let args = arguments(of: pid), args.contains(SessionFile.bashToolMarker) { return true }
            queue.append(contentsOf: children[pid] ?? [])
        }
        return false
    }
}

enum Shell {
    @discardableResult
    static func run(_ path: String, _ args: [String]) -> (status: Int32, output: String) {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: path)
        p.arguments = args
        let pipe = Pipe()
        p.standardOutput = pipe
        p.standardError = pipe
        p.standardInput = FileHandle.nullDevice
        do { try p.run() } catch { return (-1, "\(error)") }
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        p.waitUntilExit()
        return (p.terminationStatus, String(decoding: data, as: UTF8.self))
    }
}
