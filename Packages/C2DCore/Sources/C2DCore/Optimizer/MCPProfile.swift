import Foundation
import Synchronization

/// ADR-049 per-project MCP profile: a C2D launch keeps only the MCP servers this project's Claude sessions have called.
/// Reads tool-call *names* from the project's top-level transcripts (`mcp__<server>__<tool>`), never inputs or outputs.
/// Probe (2.1.336, Haiku, 2026-12-04): `--strict-mcp-config` + `--mcp-config <subset>` removes the rest with their
/// instructions (46.3K → 39.9K with one server kept); claude-in-chrome is built in and survives strict mode, so it is
/// never in the subset. `permissions.deny` leaves server instructions in the prefix (−3.5K only), so it is not used.
public enum MCPProfile {
    /// Servers C2D can re-create (user scope and this project's scope in `~/.claude.json`, `<project>/.mcp.json`).
    /// Only servers the project already called are passed, so an unapproved `.mcp.json` server never starts.
    public struct Plan: Hashable, Sendable {
        public let kept: [String]
        public let configJSON: String
    }

    /// Built-in servers that survive `--strict-mcp-config` and need no config entry.
    static let builtIn: Set<String> = ["claude-in-chrome"]

    /// `name` as it appears inside a tool name: every character other than ASCII letters, digits, `_` and `-` becomes `_`.
    static func toolForm(_ name: String) -> String {
        String(name.unicodeScalars.map { $0.isASCII && (CharacterSet.alphanumerics.contains($0) || $0 == "_" || $0 == "-") ? Character($0) : "_" })
    }

    /// Per transcript file: (size, mtime) → servers. A file is re-read only when it changed (folders reach ~100 MB).
    private static let fileCache = Mutex<[String: (size: Int, mtime: Date, servers: Set<String>)]>([:])

    /// Server part of every `mcp__<server>__<tool>` tool call in the project's transcripts (tool-name form);
    /// nil when the project has no transcripts (no history: the profile must not read that as "uses no server").
    public static func usedServers(projectPath: String, claudeHome: URL = ClaudeTranscriptReader.defaultClaudeHome()) -> Set<String>? {
        let folder = ClaudeTranscriptReader.projectFolder(for: projectPath, claudeHome: claudeHome)
        let keys: [URLResourceKey] = [.fileSizeKey, .contentModificationDateKey]
        let files = ((try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: keys)) ?? []).filter { $0.pathExtension == "jsonl" }
        guard !files.isEmpty else { return nil }
        return files.reduce(into: Set<String>()) { used, file in
            let v = try? file.resourceValues(forKeys: Set(keys))
            let size = v?.fileSize ?? -1, mtime = v?.contentModificationDate ?? .distantPast
            if let hit = fileCache.withLock({ $0[file.path] }), hit.size == size, hit.mtime == mtime { used.formUnion(hit.servers); return }
            let servers = servers(inTranscript: file)
            fileCache.withLock { $0[file.path] = (size, mtime, servers) }
            used.formUnion(servers)
        }
    }

    static func servers(inTranscript file: URL) -> Set<String> {
        guard let data = try? Data(contentsOf: file, options: .mappedIfSafe) else { return [] }
        var used = Set<String>()
        let text = String(decoding: data, as: UTF8.self)   // one bad byte must not discard the file
        for line in text.split(separator: "\n") where line.contains("\"name\":\"mcp__") {
            guard let root = try? JSONSerialization.jsonObject(with: Data(line.utf8)) as? [String: Any],
                  root["type"] as? String == "assistant",
                  let blocks = (root["message"] as? [String: Any])?["content"] as? [[String: Any]] else { continue }
            for b in blocks where b["type"] as? String == "tool_use" {
                guard let name = b["name"] as? String, name.hasPrefix("mcp__") else { continue }
                let rest = name.dropFirst(5)
                if let end = rest.range(of: "__") { used.insert(String(rest[..<end.lowerBound])) }
            }
        }
        return used
    }

    /// Server configs C2D can pass on, keyed by their configured name. Later sources win, as in the CLI (project over user).
    static func configuredServers(projectPath: String, claudeJSON: URL) -> [String: Any] {
        func servers(_ any: Any?) -> [String: Any] { (any as? [String: Any])?["mcpServers"] as? [String: Any] ?? [:] }
        let root = (try? Data(contentsOf: claudeJSON)).flatMap { try? JSONSerialization.jsonObject(with: $0) } as? [String: Any] ?? [:]
        let mcpJSON = (try? Data(contentsOf: URL(fileURLWithPath: projectPath).appendingPathComponent(".mcp.json")))
            .flatMap { try? JSONSerialization.jsonObject(with: $0) }
        return [servers(root), servers((root["projects"] as? [String: Any])?[projectPath]), servers(mcpJSON)]
            .reduce(into: [:]) { $0.merge($1) { _, new in new } }
    }

    /// nil = the profile cannot keep every server the project used (a claude.ai connector or plugin server, which no
    /// `--mcp-config` can re-create): the launch then stays unchanged rather than lose a tool the project needs.
    public static func plan(used: Set<String>, configured: [String: Any]) -> Plan? {
        var kept: [String: Any] = [:]
        for server in used.subtracting(builtIn) {
            guard let (name, config) = configured.first(where: { toolForm($0.key) == server }) else { return nil }
            kept[name] = config
        }
        guard let data = try? JSONSerialization.data(withJSONObject: ["mcpServers": kept], options: [.sortedKeys]) else { return nil }
        return Plan(kept: kept.keys.sorted(), configJSON: String(decoding: data, as: UTF8.self))
    }

    /// Server configs can carry tokens, so they go to a 0600 file, not onto the command line (visible in `ps`).
    /// One file per project, rewritten only when it changes.
    public static func configFile(_ plan: Plan, projectPath: String, directory: URL = AgentActivity.directory()) -> URL? {
        let url = directory.appendingPathComponent("mcp-profile-\(ClaudeTranscriptReader.projectFolderName(for: projectPath)).json")
        if (try? String(contentsOf: url, encoding: .utf8)) == plan.configJSON { return url }
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        guard FileManager.default.createFile(atPath: url.path, contents: Data(plan.configJSON.utf8), attributes: [.posixPermissions: 0o600]) else { return nil }
        return url
    }

    private static let cache = Mutex<[String: (at: Date, plan: Plan?)]>([:])

    /// Cached for 30 s: the launch sheet rebuilds its plan on every keystroke.
    public static func plan(projectPath: String, claudeHome: URL = ClaudeTranscriptReader.defaultClaudeHome()) -> Plan? {
        if let hit = cache.withLock({ $0[projectPath] }), Date().timeIntervalSince(hit.at) < 30 { return hit.plan }
        // `~/.claude.json` sits next to `~/.claude`; with CLAUDE_CONFIG_DIR it lives inside that folder.
        let claudeJSON = claudeHome.lastPathComponent == ".claude" ? claudeHome.deletingLastPathComponent().appendingPathComponent(".claude.json")
                                                                   : claudeHome.appendingPathComponent(".claude.json")
        let result = usedServers(projectPath: projectPath, claudeHome: claudeHome).flatMap {
            plan(used: $0, configured: configuredServers(projectPath: projectPath, claudeJSON: claudeJSON))
        }
        cache.withLock { $0[projectPath] = (Date(), result) }
        return result
    }
}
