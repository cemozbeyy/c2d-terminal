import Foundation

/// Opt-in, per-launch Token Saver levers (ADR-044). All off by default; `.off` changes nothing.
/// Flags reach only Claude launched from C2D. Nothing is written to `~/.claude`. Effort, a Read-over-cat steer and a
/// smaller auto-compact window were tried and removed: no saving in the 2026-12-04 A/Bs (200K window: +16 % on one long read task).
public struct TokenSaverLevers: Hashable, Sendable {
    /// `--strict-mcp-config` with no `--mcp-config`: no MCP servers or connectors in the session.
    public var noMCP = false
    /// `skillListingBudgetFraction` in the launch `--settings`: the skill listing shrinks to a few names. Skills and
    /// built-ins (/compact, /clear) stay typable. Replaced `--disable-slash-commands`, which also disabled /compact.
    public var shortSkillList = false
    /// `permissions.deny` for `rareTools` in the launch `--settings`: their definitions leave every request.
    public var hideRareTools = false
    /// ADR-049: keep only the MCP servers this project has called (`MCPProfile`). Ignored when `noMCP` is on.
    public var mcpProfile = false

    public init(noMCP: Bool = false, shortSkillList: Bool = false, hideRareTools: Bool = false, mcpProfile: Bool = false) {
        self.noMCP = noMCP; self.shortSkillList = shortSkillList; self.hideRareTools = hideRareTools; self.mcpProfile = mcpProfile
    }

    public static let off = TokenSaverLevers()

    public var launchArguments: [String] {
        noMCP ? ["--strict-mcp-config"] : []
    }

    /// `launchArguments` plus the MCP profile for `projectPath`. The profile adds nothing when it cannot keep every
    /// server the project used, or when its config file cannot be written.
    public func launchArguments(projectPath: String) -> [String] {
        guard mcpProfile, !noMCP, let plan = MCPProfile.plan(projectPath: projectPath),
              let file = MCPProfile.configFile(plan, projectPath: projectPath) else { return launchArguments }
        return ["--strict-mcp-config", "--mcp-config", file.path]
    }

    /// Keys merged into the launch `--settings` JSON. 0.0005 of the context window; measured 2026-12-04 (2.1.336, Haiku
    /// probe): with no-MCP, start-up context 41.2K → 27.3K. 0 did nothing (taken as unset).
    public static let skillListingBudgetFraction = 0.0005
    /// Built-in tools most sessions never call: workflows, /code-review's findings list, /loop's self-paced wake-up,
    /// the onboarding-guide upload, the agent list for SendMessage. Haiku probe (2.1.336, 2026-12-04): −5.8K tokens of
    /// start-up context on top of the two levers above; Opus fix task n=3 each, all passed, −3.6 % cost. Deny rules merge
    /// with the user's own; a name an older CLI lacks matches nothing.
    public static let rareTools = ["Workflow", "ReportFindings", "ScheduleWakeup", "ShareOnboardingGuide", "ListAgents"]
    public var settingsAdditions: [String: Any] {
        var s: [String: Any] = [:]
        if shortSkillList { s["skillListingBudgetFraction"] = Self.skillListingBudgetFraction }
        if hideRareTools { s["permissions"] = ["deny": Self.rareTools] }
        return s
    }
}
