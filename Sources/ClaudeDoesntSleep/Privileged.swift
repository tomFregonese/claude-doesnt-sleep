import Foundation

/// Everything that touches root. The app itself never runs as root:
/// - `/etc/sudoers.d/claude-doesnt-sleep` lets the user run exactly `pmset -a disablesleep 0|1` (Q19);
/// - a boot LaunchDaemon runs `pmset -a disablesleep 0`, nothing else, no script (Q20).
/// Both are installed and removed through the standard macOS administrator prompt.
enum Privileged {
    static let sudoersPath = "/etc/sudoers.d/claude-doesnt-sleep"
    static let bootLabel = "io.github.tomfregonese.claude-doesnt-sleep.boot-reset"
    static var bootPlistPath: String { "/Library/LaunchDaemons/\(bootLabel).plist" }

    static func setSleepDisabled(_ on: Bool) -> Bool {
        Shell.run("/usr/bin/sudo", ["-n", "/usr/bin/pmset", "-a", "disablesleep", on ? "1" : "0"]).status == 0
    }

    /// The sudoers rule is present and lets us run the command without a password.
    static func ruleWorks() -> Bool {
        Shell.run("/usr/bin/sudo", ["-n", "-l", "/usr/bin/pmset", "-a", "disablesleep", "1"]).status == 0
    }

    static func bootResetInstalled() -> Bool { FileManager.default.fileExists(atPath: bootPlistPath) }

    enum SetupError: LocalizedError {
        case badUserName(String), cancelled(String)
        var errorDescription: String? {
            switch self {
            case .badUserName(let n): return "Unexpected user name: \(n)"
            case .cancelled(let m): return m.isEmpty ? "Cancelled" : m
            }
        }
    }

    static func sudoersContent(user: String) -> String {
        """
        # Installed by Claude Doesn't Sleep. Lets \(user) toggle lid-closed sleep and nothing else.
        \(user) ALL=(root) NOPASSWD: /usr/bin/pmset -a disablesleep 0, /usr/bin/pmset -a disablesleep 1

        """
    }

    static func bootPlist() throws -> Data {
        try PropertyListSerialization.data(fromPropertyList: [
            "Label": bootLabel,
            "ProgramArguments": ["/usr/bin/pmset", "-a", "disablesleep", "0"],
            "RunAtLoad": true,
        ] as [String: Any], format: .xml, options: 0)
    }

    /// Writes both files after one administrator prompt. Validates the sudoers file with visudo first.
    static func install() throws {
        let user = NSUserName()
        guard !user.isEmpty, user.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber || "._-".contains($0)) }) else {
            throw SetupError.badUserName(user)
        }
        let tmp = FileManager.default.temporaryDirectory.appendingPathComponent("claude-doesnt-sleep-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: tmp, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tmp) }
        let sudoers = tmp.appendingPathComponent("sudoers")
        let plist = tmp.appendingPathComponent("boot.plist")
        try sudoersContent(user: user).write(to: sudoers, atomically: true, encoding: .utf8)
        try bootPlist().write(to: plist)
        try runAsAdmin([
            "/usr/sbin/visudo -cf '\(sudoers.path)'",
            "/usr/bin/install -o root -g wheel -m 0440 '\(sudoers.path)' '\(sudoersPath)'",
            "/usr/bin/install -o root -g wheel -m 0644 '\(plist.path)' '\(bootPlistPath)'",
        ])
    }

    /// Removes both files after one administrator prompt; resets SleepDisabled only if we had set it.
    static func uninstall(resetSleepDisabled: Bool) throws {
        // Unload the boot daemon too (it stays loaded until reboot otherwise); ignore "not loaded".
        var commands = ["(/bin/launchctl bootout system/\(bootLabel) 2>/dev/null || true)",
                        "/bin/rm -f '\(sudoersPath)' '\(bootPlistPath)'"]
        if resetSleepDisabled { commands.insert("/usr/bin/pmset -a disablesleep 0", at: 0) }
        try runAsAdmin(commands)
    }

    private static func runAsAdmin(_ commands: [String]) throws {
        let script = commands.joined(separator: " && ")
        let escaped = script.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\"")
        let r = Shell.run("/usr/bin/osascript", ["-e", "do shell script \"\(escaped)\" with administrator privileges"])
        if r.status != 0 { throw SetupError.cancelled(r.output.trimmingCharacters(in: .whitespacesAndNewlines)) }
    }
}
