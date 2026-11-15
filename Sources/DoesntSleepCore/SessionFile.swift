import Foundation

/// The file a plugin hook writes per Claude Code session:
/// `~/Library/Application Support/ClaudeDoesntSleep/sessions/<session_id>.json`
/// containing `{"state":"busy"|"idle","ts":<unix seconds>,"pid":<claude pid>}`.
public struct SessionFile: Codable, Equatable, Sendable {
    public var state: SessionActivity.State
    public var ts: Double
    public var pid: Int32

    public init(state: SessionActivity.State, ts: Double, pid: Int32) {
        self.state = state
        self.ts = ts
        self.pid = pid
    }

    public static func parse(_ data: Data) -> SessionFile? {
        guard let f = try? JSONDecoder().decode(SessionFile.self, from: data), f.pid > 1 else { return nil }
        return f
    }

    /// Session ids become file names: only accept what Claude Code produces (UUID-like).
    public static func isValidID(_ id: String) -> Bool {
        !id.isEmpty && id.count <= 128 && id.allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "-" || $0 == "_") }
    }

    /// Marker in the arguments of the shells Claude Code's Bash tool starts (observed 2026-11-15, undocumented).
    public static let bashToolMarker = "/.claude/shell-snapshots/"
}
