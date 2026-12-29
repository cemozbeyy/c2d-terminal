import Foundation

/// Finds provider executables and checks they answer `--version`. A GUI app's PATH is not the
/// user's shell PATH, so the login shell's PATH is consulted too (Bible Part 7 §4).
public enum AgentDiscovery {
    private static let loginPathCache = LoginPathCache()

    public static let defaultExtraSearchPaths = [
        NSHomeDirectory() + "/.local/bin", "/opt/homebrew/bin", "/usr/local/bin",
    ]

    /// Absolute path of the first runnable executable, or nil.
    public static func locate(_ provider: AgentProvider, extraSearchPaths: [String] = defaultExtraSearchPaths) -> String? {
        var dirs = (ProcessInfo.processInfo.environment["PATH"] ?? "").split(separator: ":").map(String.init)
        dirs += loginShellPath().split(separator: ":").map(String.init)
        dirs += extraSearchPaths
        var seen = Set<String>()
        for dir in dirs where seen.insert(dir).inserted {
            for name in provider.executableNames {
                let candidate = (dir as NSString).appendingPathComponent(name)
                var isDir: ObjCBool = false
                if FileManager.default.fileExists(atPath: candidate, isDirectory: &isDir), !isDir.boolValue, access(candidate, X_OK) == 0 {
                    return candidate
                }
            }
        }
        return nil
    }

    /// Runs `<exe> --version` (10 s timeout). Exit 0 → available; nonzero → setup required;
    /// missing executable → unavailable.
    public static func status(of provider: AgentProvider, extraSearchPaths: [String] = defaultExtraSearchPaths) async -> AgentProviderStatus {
        // `locate` may run the login shell once; keep that off the caller's (main) thread.
        let located = await withCheckedContinuation { c in
            DispatchQueue.global(qos: .utility).async { c.resume(returning: locate(provider, extraSearchPaths: extraSearchPaths)) }
        }
        guard let path = located else { return .unavailable }
        let result = await run(path, provider.versionArguments, timeout: 10)
        switch result {
        case .success(let output):
            let line = output.split(whereSeparator: \.isNewline).first.map(String.init) ?? ""
            let version = line.range(of: #"\d+\.\d+(\.\d+)?"#, options: .regularExpression).map { String(line[$0]) }
            Log.agents.info("provider \(provider.id, privacy: .public) available version=\(version ?? "?", privacy: .public)")
            return .available(path: path, version: version)
        case .failure(let reason):
            Log.agents.notice("provider \(provider.id, privacy: .public) setup required")
            return .setupRequired(reason: reason)
        }
    }

    /// PATH as the user's login shell sees it, cached; empty on failure.
    /// Interactive login first (`-l -i`): zsh reads `~/.zshrc` only in interactive shells, and that is where nvm, fnm,
    /// asdf and friends put `node` — a plain `-l` PATH misses it, so Claude Code's `node` hooks failed with
    /// "node: command not found" in C2D but not in Terminal.app (whose shells are interactive login shells).
    /// `.zshrc` may print anything, so the PATH is read between markers; plain `-l` is the fallback,
    /// used only until a background retry of the interactive shell succeeds (see `LoginPathCache`).
    public static func loginShellPath() -> String {
        loginPathCache.value(interactive: { probeLoginPath(["-l", "-i"], timeout: $0) },
                             fallback: { probeLoginPath(["-l"], timeout: 8) ?? "" })
    }

    private static func probeLoginPath(_ flags: [String], timeout: TimeInterval) -> String? {
        guard let shell = try? PTYSessionConfiguration.loginShell() else { return nil }
        let probe = "printf '\\n\(pathMarker)%s\(pathMarker)\\n' \"$PATH\""
        switch runSync(shell, flags + ["-c", probe], timeout: timeout) {
        case .success(let out):
            if let path = markedPath(in: out) { return path }
            Log.agents.notice("login PATH probe \(flags.joined(separator: " "), privacy: .public): no PATH in output")
        case .failure(let reason):
            Log.agents.notice("login PATH probe \(flags.joined(separator: " "), privacy: .public) failed: \(reason, privacy: .private)")
        }
        return nil
    }

    static let pathMarker = "__C2D_LOGIN_PATH__"

    /// The PATH between the last pair of markers in a shell's output (dotfile chatter around it is ignored); nil when absent or empty.
    static func markedPath(in output: String) -> String? {
        let parts = output.components(separatedBy: pathMarker)
        guard parts.count >= 3 else { return nil }
        let path = parts[parts.count - 2].trimmingCharacters(in: .whitespacesAndNewlines)
        return path.isEmpty ? nil : path
    }

    public enum RunResult: Sendable { case success(String), failure(String) }

    public static func run(_ executable: String, _ arguments: [String], timeout: TimeInterval) async -> RunResult {
        await withCheckedContinuation { c in
            DispatchQueue.global(qos: .utility).async { c.resume(returning: runSync(executable, arguments, timeout: timeout)) }
        }
    }

    /// Argument arrays only, PATH/HOME environment, stdin from /dev/null, hard kill on timeout.
    /// Waits by polling, never via `waitUntilExit`: that spins the caller's run loop, and on the main
    /// thread a spun run loop re-enters SwiftUI mid-update (the 2026-10-19 launch hang).
    static func runSync(_ executable: String, _ arguments: [String], timeout: TimeInterval) -> RunResult {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: executable)
        p.arguments = arguments
        var env: [String: String] = [:]
        env["PATH"] = ProcessInfo.processInfo.environment["PATH"] ?? "/usr/bin:/bin"
        env["HOME"] = NSHomeDirectory()
        p.environment = env
        p.standardInput = FileHandle.nullDevice
        let out = Pipe(), err = Pipe()
        p.standardOutput = out
        p.standardError = err
        do { try p.run() } catch { return .failure("launch failed: \(error.localizedDescription)") }
        let outData = out.fileHandleForReading.readToEndInBackground()
        let errData = err.fileHandleForReading.readToEndInBackground()
        let deadline = Date().addingTimeInterval(timeout)
        while p.isRunning && Date() < deadline { Thread.sleep(forTimeInterval: 0.02) }
        if p.isRunning {
            p.terminate()
            let killAt = Date().addingTimeInterval(1)
            while p.isRunning { if Date() > killAt { kill(p.processIdentifier, SIGKILL) }; Thread.sleep(forTimeInterval: 0.02) }
            return .failure("timed out after \(Int(timeout)) s")
        }
        let stdout = String(decoding: outData.wait(), as: UTF8.self)
        let stderr = String(decoding: errData.wait(), as: UTF8.self)
        if p.terminationStatus == 0 { return .success(stdout.isEmpty ? stderr : stdout) }
        let reason = (stderr.isEmpty ? stdout : stderr).trimmingCharacters(in: .whitespacesAndNewlines)
        return .failure("exit \(p.terminationStatus)\(reason.isEmpty ? "" : ": " + reason.prefix(300))")
    }
}

/// Keeps the interactive shell's PATH for the process lifetime, but a fallback only until a retry succeeds: opened at
/// login, the app probed a shell slowed by boot load, timed out, and every agent for days ran without `node` (2026-12-29).
/// Retries run in the background with a longer timeout, one at a time, because agent launches call this on the main thread.
final class LoginPathCache: @unchecked Sendable {
    private let lock = NSLock()
    private var cached: String?
    private var isFallback = false
    private var retrying = false

    func value(interactive: @escaping @Sendable (_ timeout: TimeInterval) -> String?, fallback: () -> String) -> String {
        lock.lock(); defer { lock.unlock() }
        if cached == nil {
            cached = interactive(8)
            if cached == nil { cached = fallback(); isFallback = true }
        }
        if isFallback, !retrying {
            retrying = true
            DispatchQueue.global(qos: .utility).async { [self] in
                let path = interactive(60)
                lock.withLock {
                    retrying = false
                    if let path { cached = path; isFallback = false }
                }
            }
        }
        return cached ?? ""
    }
}

/// Drains a pipe on a background thread so a chatty child cannot deadlock the parent.
private extension FileHandle {
    final class Drain: @unchecked Sendable {
        private let group = DispatchGroup()
        private var data = Data()
        init(_ fh: FileHandle) {
            group.enter()
            // Close explicitly: dealloc alone left the fd open (2 fds leaked per call, 2026-12-20).
            DispatchQueue.global(qos: .utility).async { self.data = fh.readDataToEndOfFile(); try? fh.close(); self.group.leave() }
        }
        func wait() -> Data { group.wait(); return data }
    }
    func readToEndInBackground() -> Drain { Drain(self) }
}
