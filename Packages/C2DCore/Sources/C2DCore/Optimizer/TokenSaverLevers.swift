import Foundation

/// Opt-in, per-launch Token Saver levers (ADR-044). All off by default; `.off` changes nothing.
/// Flags reach only Claude launched from C2D; environment variables reach every C2D shell, so a `claude`
/// typed by hand gets them too. A variable already in the user's environment always wins. Nothing is
/// written to `~/.claude`.
public struct TokenSaverLevers: Hashable, Sendable {
    /// `--strict-mcp-config` with no `--mcp-config`: no MCP servers or connectors in the session.
    public var noMCP = false
    /// `--disable-slash-commands`: no skills or slash commands (their listing leaves the prefix).
    public var noSkills = false
    /// `--append-system-prompt` asking for Read over `cat`/`sed` in Bash.
    public var preferRead = false
    /// `CLAUDE_CODE_EFFORT_LEVEL`; nil = Claude's default.
    public var effort: String?
    /// `CLAUDE_CODE_AUTO_COMPACT_WINDOW` in tokens; nil = Claude's default.
    public var compactWindow: Int?

    public init(noMCP: Bool = false, noSkills: Bool = false, preferRead: Bool = false, effort: String? = nil, compactWindow: Int? = nil) {
        self.noMCP = noMCP; self.noSkills = noSkills; self.preferRead = preferRead; self.effort = effort; self.compactWindow = compactWindow
    }

    public static let off = TokenSaverLevers()
    public static let efforts = ["low", "medium", "high"]
    /// The CLI rejects windows below 100k.
    public static let compactWindows = [100_000, 150_000, 200_000, 300_000]
    public static let readSteer = "When you need a file's contents, use the Read tool (with offset and limit for large files) instead of cat, sed, head or tail in Bash. Use grep -n first to find the lines you need."

    public var launchArguments: [String] {
        (noMCP ? ["--strict-mcp-config"] : []) + (noSkills ? ["--disable-slash-commands"] : [])
            + (preferRead ? ["--append-system-prompt", Self.readSteer] : [])
    }

    /// Variables to add to a C2D shell. Unknown values are dropped, never passed on.
    public func environment(inherited: [String: String]) -> [String: String] {
        var env: [String: String] = [:]
        if let effort, Self.efforts.contains(effort) { env["CLAUDE_CODE_EFFORT_LEVEL"] = effort }
        if let compactWindow, Self.compactWindows.contains(compactWindow) { env["CLAUDE_CODE_AUTO_COMPACT_WINDOW"] = String(compactWindow) }
        return env.filter { inherited[$0.key] == nil }
    }
}
