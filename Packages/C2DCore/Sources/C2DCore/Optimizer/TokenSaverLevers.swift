import Foundation

/// Opt-in, per-launch Token Saver levers (ADR-044). All off by default; `.off` changes nothing.
/// Flags reach only Claude launched from C2D; the environment variable reaches every C2D shell, so a `claude`
/// typed by hand gets it too. A variable already in the user's environment always wins. Nothing is
/// written to `~/.claude`. Effort and a Read-over-cat steer were tried and removed: no saving in the 2026-12-04 A/B.
public struct TokenSaverLevers: Hashable, Sendable {
    /// `--strict-mcp-config` with no `--mcp-config`: no MCP servers or connectors in the session.
    public var noMCP = false
    /// `--disable-slash-commands`: no skills or slash commands (their listing leaves the prefix).
    public var noSkills = false
    /// `CLAUDE_CODE_AUTO_COMPACT_WINDOW` in tokens; nil = Claude's default.
    public var compactWindow: Int?

    public init(noMCP: Bool = false, noSkills: Bool = false, compactWindow: Int? = nil) {
        self.noMCP = noMCP; self.noSkills = noSkills; self.compactWindow = compactWindow
    }

    public static let off = TokenSaverLevers()
    /// The CLI rejects windows below 100k.
    public static let compactWindows = [100_000, 150_000, 200_000, 300_000]

    public var launchArguments: [String] {
        (noMCP ? ["--strict-mcp-config"] : []) + (noSkills ? ["--disable-slash-commands"] : [])
    }

    /// Variables to add to a C2D shell. Unknown values are dropped, never passed on.
    public func environment(inherited: [String: String]) -> [String: String] {
        var env: [String: String] = [:]
        if let compactWindow, Self.compactWindows.contains(compactWindow) { env["CLAUDE_CODE_AUTO_COMPACT_WINDOW"] = String(compactWindow) }
        return env.filter { inherited[$0.key] == nil }
    }
}
