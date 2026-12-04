import Foundation

/// Opt-in, per-launch Token Saver levers (ADR-044). All off by default; `.off` changes nothing.
/// Flags reach only Claude launched from C2D; the environment variable reaches every C2D shell, so a `claude`
/// typed by hand gets it too. A variable already in the user's environment always wins. Nothing is
/// written to `~/.claude`. Effort and a Read-over-cat steer were tried and removed: no saving in the 2026-12-04 A/B.
public struct TokenSaverLevers: Hashable, Sendable {
    /// `--strict-mcp-config` with no `--mcp-config`: no MCP servers or connectors in the session.
    public var noMCP = false
    /// `skillListingBudgetFraction` in the launch `--settings`: the skill listing shrinks to a few names. Skills and
    /// built-ins (/compact, /clear) stay typable. Replaced `--disable-slash-commands`, which also disabled /compact.
    public var shortSkillList = false
    /// `CLAUDE_CODE_AUTO_COMPACT_WINDOW` in tokens; nil = Claude's default.
    public var compactWindow: Int?

    public init(noMCP: Bool = false, shortSkillList: Bool = false, compactWindow: Int? = nil) {
        self.noMCP = noMCP; self.shortSkillList = shortSkillList; self.compactWindow = compactWindow
    }

    public static let off = TokenSaverLevers()
    /// The CLI rejects windows below 100k.
    public static let compactWindows = [100_000, 150_000, 200_000, 300_000]

    public var launchArguments: [String] {
        noMCP ? ["--strict-mcp-config"] : []
    }

    /// Keys merged into the launch `--settings` JSON. 0.0005 of the context window; measured 2026-12-04 (2.1.336, Haiku
    /// probe): with no-MCP, start-up context 41.2K → 27.3K. 0 did nothing (taken as unset).
    public static let skillListingBudgetFraction = 0.0005
    public var settingsAdditions: [String: Double] {
        shortSkillList ? ["skillListingBudgetFraction": Self.skillListingBudgetFraction] : [:]
    }

    /// Variables to add to a C2D shell. Unknown values are dropped, never passed on.
    public func environment(inherited: [String: String]) -> [String: String] {
        var env: [String: String] = [:]
        if let compactWindow, Self.compactWindows.contains(compactWindow) { env["CLAUDE_CODE_AUTO_COMPACT_WINDOW"] = String(compactWindow) }
        return env.filter { inherited[$0.key] == nil }
    }
}
