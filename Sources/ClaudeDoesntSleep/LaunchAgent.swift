import AppKit
import Foundation

/// One user LaunchAgent does both jobs (Q-E, Q-F): launch at login (RunAtLoad) and relaunch after a
/// crash (KeepAlive on unsuccessful exit; Quit exits 0 and is not relaunched).
/// When the app is opened by hand, it hands itself over to launchd so it is always supervised.
enum LaunchAgent {
    static let label = "io.github.tomfregonese.claude-doesnt-sleep"
    static var plistURL: URL {
        FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/LaunchAgents/\(label).plist")
    }
    private static var domain: String { "gui/\(getuid())" }

    static var isManagedByLaunchd: Bool { ProcessInfo.processInfo.environment["XPC_SERVICE_NAME"] == label }
    private static var isBundledApp: Bool { Bundle.main.bundleURL.pathExtension == "app" }

    static func plist(runAtLoad: Bool) throws -> Data {
        try PropertyListSerialization.data(fromPropertyList: [
            "Label": label,
            "ProgramArguments": [Bundle.main.executablePath ?? ""],
            "RunAtLoad": runAtLoad,
            "KeepAlive": ["SuccessfulExit": false],
            "LimitLoadToSessionType": "Aqua",
            "ProcessType": "Interactive",
            "AssociatedBundleIdentifiers": [Bundle.main.bundleIdentifier ?? label],
        ] as [String: Any], format: .xml, options: 0)
    }

    static func write(runAtLoad: Bool) throws {
        try FileManager.default.createDirectory(at: plistURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        try plist(runAtLoad: runAtLoad).write(to: plistURL, options: .atomic)
    }

    /// Returns true when this process should exit because launchd now runs the app.
    static func handOffIfNeeded(runAtLoad: Bool) -> Bool {
        guard isBundledApp, !isManagedByLaunchd, ProcessInfo.processInfo.environment["CDS_NO_AGENT"] == nil else { return false }
        do { try write(runAtLoad: runAtLoad) } catch { return false }
        let printed = Shell.run("/bin/launchctl", ["print", "\(domain)/\(label)"])
        var loaded = printed.status == 0
        // The app was moved (or replaced by a copy elsewhere): launchd still holds the old path.
        // Unload the stale job (this ends the old instance, which releases what it owns) and reload.
        if loaded, let path = Bundle.main.executablePath, !printed.output.contains("program = \(path)\n") {
            Shell.run("/bin/launchctl", ["bootout", "\(domain)/\(label)"])
            loaded = false
        }
        if !loaded {
            // Right after a bootout, launchd refuses the label until the old process is gone: retry ~5 s.
            var ok = false
            for _ in 0..<20 {
                if Shell.run("/bin/launchctl", ["bootstrap", domain, plistURL.path]).status == 0 { ok = true; break }
                usleep(250_000)
            }
            guard ok else { return false }
        }
        // Starts the job if it is not running; does nothing if it already is.
        return Shell.run("/bin/launchctl", ["kickstart", "\(domain)/\(label)"]).status == 0
    }

    static func updateIfInstalled(runAtLoad: Bool) {
        guard FileManager.default.fileExists(atPath: plistURL.path) else { return }
        try? write(runAtLoad: runAtLoad)   // read by launchd at the next login
    }

    /// Uninstall: remove the file, then unload the job, which ends this process.
    static func removeAndExit() -> Never {
        try? FileManager.default.removeItem(at: plistURL)
        // bootout sends SIGTERM and waits for us to exit. Restore the default action first, so the
        // signal ends the process at once instead of waiting for the (blocked) main thread.
        if isManagedByLaunchd {
            signal(SIGTERM, SIG_DFL)
            Shell.run("/bin/launchctl", ["bootout", "\(domain)/\(label)"])
        }
        exit(0)
    }
}
