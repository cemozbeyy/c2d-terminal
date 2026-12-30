import Foundation
import Testing
@testable import C2DCore

@Suite struct AgentDescriptorTests {
    @Test func builtInProvidersAreHonest() {
        let ids = AgentProvider.builtIn.map(\.id)
        #expect(ids == ["claude-code", "codex"])
        let claude = AgentProvider.claudeCode
        #expect(claude.capabilities.interactiveTerminal && claude.capabilities.initialPromptArgument)
        #expect(!claude.capabilities.sessionResume && !claude.capabilities.structuredEvents && !claude.capabilities.permissionPrompts && !claude.capabilities.usageReporting)
        #expect(claude.launchArguments(task: nil) == [])
        #expect(claude.launchArguments(task: "fix the bug") == ["fix the bug"])
        let codex = AgentProvider.codex
        #expect(!codex.capabilities.initialPromptArgument)
        #expect(codex.launchArguments(task: "anything") == [], "unverified capability must not change argv")
        #expect(codex.capabilities.notes.contains("UNVERIFIED"))
    }

    @Test func launchPlanValidates() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("c2d-agents-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let notExec = dir.appendingPathComponent("tool.txt"); try Data("x".utf8).write(to: notExec)
        #expect(throws: AgentError.invalidWorkingDirectory("/no/such/dir")) {
            try AgentLaunchPlan.make(provider: .claudeCode, executablePath: "/bin/ls", projectPath: dir.path, workingDirectory: "/no/such/dir", task: nil)
        }
        #expect(throws: AgentError.executableNotFound("/no/such/exe")) {
            try AgentLaunchPlan.make(provider: .claudeCode, executablePath: "/no/such/exe", projectPath: dir.path, workingDirectory: dir.path, task: nil)
        }
        #expect(throws: AgentError.executableNotRunnable(notExec.path)) {
            try AgentLaunchPlan.make(provider: .claudeCode, executablePath: notExec.path, projectPath: dir.path, workingDirectory: dir.path, task: nil)
        }
        let plan = try AgentLaunchPlan.make(provider: .claudeCode, executablePath: "/bin/ls", projectPath: dir.path, workingDirectory: dir.path, task: "do it")
        // TS-2: Claude Code gets a fresh, valid `--session-id` before the prompt; the same id is kept on the plan.
        // Activity hooks come first (`--settings <json>`), pointing at this session's state file.
        #expect(plan.arguments.count == 5 && plan.arguments[0] == "--settings" && plan.arguments[2] == "--session-id" && plan.arguments[4] == "do it" && plan.environmentAdditions.isEmpty)
        #expect(UUID(uuidString: plan.arguments[3]) != nil && plan.providerSessionID == plan.arguments[3])
        #expect(plan.arguments[1].contains(AgentActivity.stateFile(sessionID: plan.arguments[3]).lastPathComponent))
        let again = try AgentLaunchPlan.make(provider: .claudeCode, executablePath: "/bin/ls", projectPath: dir.path, workingDirectory: dir.path, task: "do it")
        #expect(again.providerSessionID != plan.providerSessionID, "every launch gets its own id (the CLI refuses a reused one)")
        let codexPlan = try AgentLaunchPlan.make(provider: .codex, executablePath: "/bin/ls", projectPath: dir.path, workingDirectory: dir.path, task: "do it")
        #expect(codexPlan.arguments.isEmpty && codexPlan.providerSessionID == nil, "unverified provider: no session id, no argv change")
        #expect(plan.displaySummary.contains("Task: do it") && plan.displaySummary.contains("Claude Code"))
    }

    /// ADR-034 security regression: a Claude launch carries activity hooks only — no `PreToolUse` rewrite hook, no
    /// `permissions` (allow rules), and no reference to the removed runner modes.
    @Test func launchesCarryNoRewriteHookAndNoAllowRule() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("c2d-launch-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let plan = try AgentLaunchPlan.make(provider: .claudeCode, executablePath: "/bin/ls", projectPath: dir.path, workingDirectory: dir.path, task: "t")
        let settingsIndex = try #require(plan.arguments.firstIndex(of: "--settings"))
        let settings = try #require(try JSONSerialization.jsonObject(with: Data(plan.arguments[settingsIndex + 1].utf8)) as? [String: Any])
        #expect(Set(settings.keys) == ["hooks"], "no permissions block")
        let hooks = try #require(settings["hooks"] as? [String: Any])
        #expect(Set(hooks.keys) == Set(AgentActivity.events.map(\.event)) && hooks["PreToolUse"] == nil)
        #expect(!plan.arguments.joined(separator: " ").contains("--c2d-token"))
    }

    @Test func tokenSaverLeversAreOptInAndUserEnvironmentWins() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("c2d-levers-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let plain = try AgentLaunchPlan.make(provider: .claudeCode, executablePath: "/bin/ls", projectPath: dir.path, workingDirectory: dir.path, task: "t")
        // Off adds nothing: only --session-id, --settings and the task, as before ADR-044.
        #expect(plain.arguments.count == 5 && plain.arguments.last == "t")
        #expect(TokenSaverLevers.off.launchArguments.isEmpty && TokenSaverLevers.off.settingsAdditions.isEmpty)
        let on = TokenSaverLevers(noMCP: true, shortSkillList: true, hideRareTools: true)
        let plan = try AgentLaunchPlan.make(provider: .claudeCode, executablePath: "/bin/ls", projectPath: dir.path, workingDirectory: dir.path, task: "t", levers: on)
        #expect(plan.arguments.contains("--strict-mcp-config") && !plan.arguments.contains("--disable-slash-commands"), "keeps /compact and /clear")
        let si = try #require(plan.arguments.firstIndex(of: "--settings"))
        let settings = try #require(try JSONSerialization.jsonObject(with: Data(plan.arguments[si + 1].utf8)) as? [String: Any])
        #expect(settings["skillListingBudgetFraction"] as? Double == TokenSaverLevers.skillListingBudgetFraction && settings["hooks"] != nil)
        #expect((settings["permissions"] as? [String: Any])?["deny"] as? [String] == TokenSaverLevers.rareTools)
        #expect(TokenSaverLevers(shortSkillList: true).settingsAdditions["permissions"] == nil, "off adds no deny rule")
        #expect(plan.arguments.last == "t", "the prompt stays the trailing positional")
        #expect(!plan.arguments.contains("--append-system-prompt"))
    }

    @Test func mcpProfileKeepsOnlyUsedServersAndNeverGuesses() throws {
        let home = FileManager.default.temporaryDirectory.appendingPathComponent("mcpprof-\(UUID().uuidString)/.claude")
        defer { try? FileManager.default.removeItem(at: home.deletingLastPathComponent()) }
        let project = "/tmp/proj-x"
        let folder = ClaudeTranscriptReader.projectFolder(for: project, claudeHome: home)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let call = { (n: String) in #"{"type":"assistant","message":{"content":[{"type":"tool_use","id":"t","name":"\#(n)","input":{}}]}}"# }
        let quoted = #"{"type":"user","message":{"content":"text mentioning \"name\":\"mcp__slack__post\""}}"#   // content, not a call
        try [call("mcp__my_db__query"), call("mcp__claude-in-chrome__navigate"), call("Read"), quoted]
            .joined(separator: "\n").write(to: folder.appendingPathComponent("s.jsonl"), atomically: true, encoding: .utf8)
        #expect(MCPProfile.usedServers(projectPath: project, claudeHome: home) == ["my_db", "claude-in-chrome"])
        #expect(MCPProfile.usedServers(projectPath: "/tmp/no-history", claudeHome: home) == nil, "no history is not \"uses nothing\"")

        let configured: [String: Any] = ["my.db": ["type": "http", "url": "u"], "notion": ["type": "http", "url": "n"]]
        let p = try #require(MCPProfile.plan(used: ["my_db", "claude-in-chrome"], configured: configured))
        #expect(p.kept == ["my.db"], "unused notion dropped; built-in chrome needs no entry")
        #expect(MCPProfile.plan(used: ["claude_ai_Slack"], configured: configured) == nil, "a connector it cannot re-create: launch unchanged")
        #expect(MCPProfile.plan(used: [], configured: configured)?.kept == [])

        let dir = home.deletingLastPathComponent()
        let file = try #require(MCPProfile.configFile(p, projectPath: project, directory: dir))
        #expect((try FileManager.default.attributesOfItem(atPath: file.path)[.posixPermissions] as? Int) == 0o600)
        #expect(TokenSaverLevers(noMCP: true, mcpProfile: true).launchArguments(projectPath: project) == ["--strict-mcp-config"])
        #expect(TokenSaverLevers.off.launchArguments(projectPath: project).isEmpty)
    }

    @Test func activityHookSettingsAreValidAndQuoteThePath() throws {
        let path = "/tmp/a dir/it's"
        let json = AgentActivity.hookSettings(stateFile: path)
        let obj = try #require(try JSONSerialization.jsonObject(with: Data(json.utf8)) as? [String: Any])
        let hooks = try #require(obj["hooks"] as? [String: Any])
        #expect(Set(hooks.keys) == ["SessionStart", "UserPromptSubmit", "PostToolUse", "Notification", "Stop"])
        let stop = try #require(((hooks["Stop"] as? [[String: Any]])?.first?["hooks"] as? [[String: Any]])?.first?["command"] as? String)
        #expect(stop == #"printf done > '/tmp/a dir/it'\''s'"#)
        // The command really writes where it says, through a shell, with spaces and a quote in the path.
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("act \(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let file = dir.appendingPathComponent("it's")
        let cmd = try #require(((((try JSONSerialization.jsonObject(with: Data(AgentActivity.hookSettings(stateFile: file.path).utf8)) as? [String: Any])?["hooks"] as? [String: Any])?["Notification"] as? [[String: Any]])?.first?["hooks"] as? [[String: Any]])?.first?["command"] as? String)
        let p = Process(); p.executableURL = URL(fileURLWithPath: "/bin/sh"); p.arguments = ["-c", cmd]
        try p.run(); p.waitUntilExit()
        #expect(AgentActivity.read(file) == .waiting)
        try Data("garbage".utf8).write(to: file)
        #expect(AgentActivity.read(file) == nil, "unknown content is not guessed")
    }

    @Test func registryRoundTripRestartAndPanelLookup() throws {
        let store = JSONDocumentStore(directory: FileManager.default.temporaryDirectory.appendingPathComponent("c2d-agents-reg-\(UUID().uuidString)"))
        defer { try? FileManager.default.removeItem(at: store.directory) }
        var registry = try AgentSessionRegistry(store: store)
        let panel = PanelID()
        var older = AgentSessionRecord(providerID: "claude-code", panelID: panel, projectPath: "/p", workingDirectory: "/p")
        older.startedAt = Date(timeIntervalSinceNow: -100)
        older.lifecycle = .exited
        let live = AgentSessionRecord(providerID: "claude-code", panelID: panel, projectPath: "/p", workingDirectory: "/p", taskSummary: "t")
        try registry.register(older)
        try registry.register(live)
        try registry.update(live.id) { $0.lifecycle = .running }
        #expect(registry.record(forPanel: panel)?.id == live.id)
        #expect(registry.records(forProject: "/p").count == 2 && registry.records(forProject: "/q").isEmpty)

        let reloaded = try AgentSessionRegistry(store: store)
        #expect(reloaded.record(live.id)?.lifecycle == .endedByRestart)
        #expect(reloaded.record(live.id)?.endedAt != nil)
        #expect(reloaded.record(older.id)?.lifecycle == .exited, "already-ended records are untouched")
        var r = reloaded
        try r.forget(older.id)
        #expect(r.records.count == 1)
    }
}

@Suite(.serialized) struct AgentDiscoveryTests {
    @Test func loginShellPathLooksLikeAPath() {
        let path = AgentDiscovery.loginShellPath()
        #expect(path.contains("/bin"), "login PATH: \(path.prefix(80))")
        #expect(!path.contains(AgentDiscovery.pathMarker))
    }

    /// A slow `.zshrc` at login must not leave agents on the PATH without `node` until the app quits.
    @Test func fallbackLoginPathIsReplacedOnceTheInteractiveShellAnswers() async throws {
        let cache = LoginPathCache()
        let slowShell: @Sendable (TimeInterval) -> String? = { $0 > 8 ? "/nvm/bin:/usr/bin" : nil }
        #expect(cache.value(interactive: slowShell, fallback: { "/usr/bin" }) == "/usr/bin")
        var path = ""
        for _ in 0..<250 where path != "/nvm/bin:/usr/bin" {
            try await Task.sleep(for: .milliseconds(20))
            path = cache.value(interactive: slowShell, fallback: { "/usr/bin" })
        }
        #expect(path == "/nvm/bin:/usr/bin")
        #expect(cache.value(interactive: { _ in nil }, fallback: { "" }) == path, "a good PATH is kept")
    }

    @Test func markedPathIgnoresDotfileChatter() {
        let m = AgentDiscovery.pathMarker
        #expect(AgentDiscovery.markedPath(in: "Welcome!\nnvm loaded\n\n\(m)/a/bin:/usr/bin\(m)\n") == "/a/bin:/usr/bin")
        #expect(AgentDiscovery.markedPath(in: "no markers here") == nil)
        #expect(AgentDiscovery.markedPath(in: "\(m)\(m)") == nil)
        #expect(AgentDiscovery.markedPath(in: "\(m)only one") == nil)
    }

    @Test func locateRejectsNonsense() {
        let bogus = AgentProvider(id: "x", displayName: "x", executableNames: ["c2d-no-such-agent-\(UUID().uuidString)"], capabilities: .init())
        #expect(AgentDiscovery.locate(bogus) == nil)
    }

    // Skipped (visibly) where Claude Code is not installed, e.g. CI runners.
    @Test(.enabled(if: AgentDiscovery.locate(.claudeCode) != nil, "claude not installed on this machine"))
    func locateFindsClaude() {
        let path = AgentDiscovery.locate(.claudeCode)!
        #expect(path.hasSuffix("/claude") && access(path, X_OK) == 0)
    }

    /// `runSync` must wait without spinning the caller's run loop. SwiftUI re-enters its view update from
    /// run-loop observers, and a view body that reached `waitUntilExit` recursed until the launch hung
    /// (P0, 2026-10-19). A block queued on the main run loop must still be pending afterwards.
    @Test @MainActor func runSyncDoesNotSpinTheCallersRunLoop() {
        final class Flag: @unchecked Sendable { var fired = false }
        let flag = Flag()
        RunLoop.main.perform { flag.fired = true }
        let result = AgentDiscovery.runSync("/bin/sh", ["-c", "exit 0"], timeout: 5)
        guard case .success = result else { Issue.record("expected success, got \(result)"); return }
        #expect(!flag.fired, "a run-loop block ran inside runSync")
        let timedOut = AgentDiscovery.runSync("/bin/sleep", ["30"], timeout: 0.3)
        guard case .failure(let reason) = timedOut, reason.hasPrefix("timed out") else { Issue.record("expected timeout, got \(timedOut)"); return }
        #expect(!flag.fired, "a run-loop block ran inside the timeout path")
    }

    @Test func statusReportsVersionAndAbsence() async {
        if case .unavailable = await AgentDiscovery.status(of: .codex) {} else {
            // Codex is not installed on the dev machine; if it ever is, this just stops being an absence check.
        }
        guard AgentDiscovery.locate(.claudeCode) != nil else { return }
        let status = await AgentDiscovery.status(of: .claudeCode)
        guard case .available(let path, let version) = status else { Issue.record("expected available, got \(status)"); return }
        #expect(path.hasSuffix("/claude"))
        #expect(version?.range(of: #"^\d+\.\d+"#, options: .regularExpression) != nil, "version: \(version ?? "nil")")
    }
}
