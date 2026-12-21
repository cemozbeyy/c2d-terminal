import C2DCore
import Foundation
import Observation

/// Git state for one workspace. Git itself is the source of truth; this object only holds the
/// last observed snapshot and refreshes after its own operations and on filesystem hints
/// (Bible Part 6 §3, §21). Operations are serialized through `isBusy`.
@MainActor
@Observable
final class GitController {
    let projectPath: String
    private(set) var repository: GitRepository?
    private(set) var discoveryError: String?
    private(set) var status: GitStatus?
    private(set) var branches: [GitBranch] = []
    private(set) var history: [GitCommit] = []
    private(set) var worktrees: [GitWorktree] = []
    private(set) var isBusy = false
    private(set) var lastRefreshedAt: Date?
    var lastError: String?

    var selectedPath: String?
    var selectedIsStaged = false
    private(set) var selectedDiff: [FileDiff] = []
    private(set) var selectedDiffTruncated = false
    /// Set when the selected path is conflicted; drives the conflict-resolution view instead of the diff.
    private(set) var selectedConflictKind: ConflictKind?
    private(set) var selectedConflictStages: ConflictStages?
    /// A multi-step operation (merge/rebase/cherry-pick/revert) is mid-flight, so an abort is offered.
    private(set) var operation: MergeOperation?
    /// Pending abort confirmation (high-risk: resets the whole working tree).
    var abortRequest: MergeOperation?
    var commitMessage = ""
    private(set) var lastCommitHash: String?
    /// Paths waiting for discard confirmation (destructive, Bible Part 6 §9).
    var discardRequest: [String]?
    /// When set, the History section shows only commits touching this path ("View File History").
    var historyPath: String?
    var worktreeRemoveRequest: GitWorktree?

    @ObservationIgnored private var refreshTask: Task<Void, Never>?
    static let diffLineLimit = 5000

    /// Called once per failed remote operation (fetch/pull/push) with a short title and a redacted
    /// detail, so the app can show it outside this panel (Bible Part 6 §10: failures must be visible).
    /// `lastError` is still set for the panel's own banner.
    @ObservationIgnored var onRemoteFailure: ((String, String) -> Void)?

    @ObservationIgnored private let diagnostics: DiagnosticsRecorder?

    init(projectPath: String, diagnostics: DiagnosticsRecorder? = nil) {
        self.projectPath = projectPath
        self.diagnostics = diagnostics
        Task { await discover() }
    }

    var isAvailable: Bool { repository != nil }

    /// Status paths are repo-root relative.
    func absolutePath(_ path: String) -> String { ((repository?.root ?? projectPath) as NSString).appendingPathComponent(path) }

    var branchLabel: String {
        guard let s = status else { return repository == nil ? "no git" : "…" }
        if s.isUnborn { return "no commits yet" }
        if s.isDetached { return "detached HEAD" }
        var label = s.branch ?? "?"
        if s.ahead > 0 { label += " ↑\(s.ahead)" }
        if s.behind > 0 { label += " ↓\(s.behind)" }
        return label
    }

    /// Path → one-letter badge for the explorer (M/A/D/R/U/C). Staged and unstaged states collapse
    /// to one badge here; the Git panel keeps them separate.
    var badges: [String: String] {
        guard let s = status else { return [:] }
        var out: [String: String] = [:]
        for e in s.entries {
            let full = (projectPath as NSString).appendingPathComponent(e.path)
            if e.isConflicted { out[full] = "C" }
            else if e.isUntracked { out[full] = "U" }
            else if e.staged == .added || e.unstaged == .added { out[full] = "A" }
            else if e.staged == .deleted || e.unstaged == .deleted { out[full] = "D" }
            else if e.staged == .renamed || e.unstaged == .renamed { out[full] = "R" }
            else { out[full] = "M" }
        }
        return out
    }

    // MARK: Discovery and refresh

    func discover() async {
        do {
            repository = try await GitRepository.discover(path: projectPath)
            discoveryError = nil
            await refresh()
        } catch {
            repository = nil
            discoveryError = describe(error)
        }
    }

    /// Debounced refresh for watcher hints; `.git` churn during our own commands is coalesced.
    func scheduleRefresh() {
        refreshTask?.cancel()
        refreshTask = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(600))
            guard !Task.isCancelled else { return }
            await self?.refresh()
        }
    }

    func refresh() async {
        guard let repo = repository else { return }
        do {
            let s = try await repo.status()
            status = s
            operation = try? await repo.operationInProgress()
            lastRefreshedAt = Date()
            await reloadSelection()
        } catch {
            lastError = describe(error)
        }
    }

    /// Loads whatever the selected path needs: a conflict view when it is conflicted, otherwise its
    /// diff. Keyed on the live entry's conflicted state, so a file flipping resolved clears the view.
    private func reloadSelection() async {
        guard let repo = repository, let p = selectedPath, let entry = status?.entries.first(where: { $0.path == p }) else {
            if selectedPath != nil, status?.entries.contains(where: { $0.path == selectedPath }) == false { selectedPath = nil }
            selectedDiff = []; selectedConflictKind = nil; selectedConflictStages = nil
            return
        }
        if entry.isConflicted {
            selectedConflictKind = entry.conflictKind
            selectedDiff = []; selectedDiffTruncated = false
            do { selectedConflictStages = try await repo.conflictStages(path: p) }
            catch { lastError = describe(error); selectedConflictStages = nil }
        } else {
            selectedConflictKind = nil; selectedConflictStages = nil
            await loadDiff(path: p, staged: selectedIsStaged)
        }
    }

    func loadBranchesAndHistory() async {
        guard let repo = repository else { return }
        do {
            branches = try await repo.branches()
            history = try await repo.log(limit: 50, path: historyPath)
        } catch { lastError = describe(error) }
    }

    func loadWorktrees() async {
        guard let repo = repository else { return }
        do { worktrees = try await repo.worktrees() } catch { lastError = describe(error) }
    }

    // MARK: Diff

    func select(path: String, staged: Bool) async {
        selectedPath = path
        selectedIsStaged = staged
        await reloadSelection()
    }

    var selectedIsConflicted: Bool { selectedConflictKind != nil }

    func resolveConflict(_ path: String, using side: ConflictSide) async {
        await perform("Resolve conflict") { try await $0.resolveConflict(path: path, using: side) }
    }

    func markResolved(_ path: String) async {
        await perform("Mark resolved") { try await $0.markResolved(path: path) }
    }

    func abort(_ op: MergeOperation) async {
        abortRequest = nil
        await perform("Abort \(op.rawValue)") { try await $0.abortOperation(op) }
        await loadBranchesAndHistory()
    }

    private func loadDiff(path: String, staged: Bool) async {
        guard let repo = repository else { return }
        do {
            let text = try await repo.diff(path: path, staged: staged)
            var files = GitRepository.parseUnifiedDiff(text)
            let total = files.reduce(0) { $0 + $1.hunks.reduce(0) { $0 + $1.lines.count } }
            selectedDiffTruncated = total > Self.diffLineLimit
            if selectedDiffTruncated {
                // Keep the first hunks only and say so; never pretend the diff is complete (Part 6 §6).
                var budget = Self.diffLineLimit
                files = files.map { f in
                    var hunks: [DiffHunk] = []
                    for h in f.hunks where budget > 0 { hunks.append(h); budget -= h.lines.count }
                    return FileDiff(oldPath: f.oldPath, newPath: f.newPath, isBinary: f.isBinary, hunks: hunks)
                }
            }
            selectedDiff = files
        } catch { lastError = describe(error); selectedDiff = [] }
    }

    // MARK: Operations (each refreshes afterwards; Git state is re-read, never assumed)

    private func perform(_ what: String, remote: Bool = false, _ body: (GitRepository) async throws -> Void) async {
        guard let repo = repository, !isBusy else { return }
        isBusy = true
        defer { isBusy = false }
        let start = ContinuousClock.now
        do {
            try await body(repo)
            lastError = nil
        } catch {
            let detail = describe(error)
            lastError = "\(what): \(detail)"
            if remote {
                let title = (error as? GitError).map { GitRepository.remoteFailureTitle($0, operation: what) } ?? "\(what) failed"
                onRemoteFailure?(title, detail)
            }
            let ms = Int(start.duration(to: .now) / .milliseconds(1))
            if let diagnostics { Task { await diagnostics.record(module: "git", operation: what, error: error, durationMS: ms) } }
        }
        await refresh()
    }

    /// `nil` when the selected file can't do per-hunk staging: binary, or a whole new/deleted file
    /// (one hunk whose reverse is a whole-file unstage), or conflicted. Otherwise the button label.
    var hunkActionTitle: String? {
        guard selectedPath != nil, let f = selectedDiff.first, f.oldPath != nil, f.newPath != nil, !f.isBinary else { return nil }
        if let e = status?.entries.first(where: { $0.path == selectedPath }), e.isConflicted { return nil }
        return selectedIsStaged ? "Unstage hunk" : "Stage hunk"
    }

    func stageHunk(index: Int, hunk: DiffHunk) async {
        guard let p = selectedPath else { return }
        let staged = selectedIsStaged
        await perform(staged ? "Unstage hunk" : "Stage hunk") { repo in
            if staged { try await repo.unstageHunk(path: p, index: index, expected: hunk) }
            else { try await repo.stageHunk(path: p, index: index, expected: hunk) }
        }
    }

    // MARK: Remote sync (Bible Part 6 §10)

    func fetch() async { await perform("Fetch", remote: true) { try await $0.fetch() } }
    func pull() async {
        await perform("Pull", remote: true) { try await $0.pull() }
        await loadBranchesAndHistory()
    }
    func push() async { await perform("Push", remote: true) { try await $0.push() } }
    func publish() async { await perform("Publish branch", remote: true) { try await $0.publish() } }

    /// VS Code's status-bar sync: fetch, pull when behind, push when ahead.
    func sync() async {
        await fetch()
        guard lastError == nil else { return }
        if behindCount > 0 { await pull(); guard lastError == nil else { return } }
        if aheadCount > 0 { await push() }
    }

    var aheadCount: Int { status?.ahead ?? 0 }
    var behindCount: Int { status?.behind ?? 0 }
    var hasUpstream: Bool { status?.upstream != nil }

    func stage(_ paths: [String]) async { await perform("Stage") { try await $0.stage(paths: paths) } }
    func unstage(_ paths: [String]) async { await perform("Unstage") { try await $0.unstage(paths: paths) } }
    func stageAll() async { await perform("Stage all") { try await $0.stageAll() } }

    func discard(_ paths: [String]) async {
        discardRequest = nil
        await perform("Discard") { try await $0.discardChanges(paths: paths) }
    }

    /// Writes HEAD's copy of `path` to a temp file and returns it, for "Open File (HEAD)".
    func headCopy(of path: String) async -> String? {
        guard let repo = repository else { return nil }
        do {
            let data = try await repo.contentAtHEAD(path: path)
            let dir = FileManager.default.temporaryDirectory.appendingPathComponent("c2d-head-\(UUID().uuidString.prefix(8))")
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            let url = dir.appendingPathComponent("\((path as NSString).lastPathComponent) (HEAD)")
            try data.write(to: url)
            return url.path
        } catch { lastError = "Open File (HEAD): \(describe(error))"; return nil }
    }

    /// Appends `path` (anchored to the repo root) to the root `.gitignore`.
    func addToGitignore(_ path: String) async {
        guard let root = repository?.root else { return }
        let url = URL(fileURLWithPath: root).appendingPathComponent(".gitignore")
        var text = (try? String(contentsOf: url, encoding: .utf8)) ?? ""
        if !text.isEmpty && !text.hasSuffix("\n") { text += "\n" }
        text += "/\(path)\n"
        do { try text.write(to: url, atomically: true, encoding: .utf8) } catch { lastError = "Add to .gitignore: \(error.localizedDescription)" }
        await refresh()
    }

    var stagedCount: Int { status?.entries.filter(\.hasStagedChange).count ?? 0 }
    var hasConflicts: Bool { status?.entries.contains(where: \.isConflicted) ?? false }
    /// Anything a commit could include: staged, unstaged, or untracked (not just already-staged files).
    var hasCommittableChanges: Bool { status?.entries.contains { $0.hasStagedChange || $0.hasUnstagedChange || $0.isUntracked } ?? false }
    var canCommit: Bool { !commitMessage.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && !isBusy && !hasConflicts && hasCommittableChanges }

    func commit() async {
        let message = commitMessage
        let stageEverythingFirst = stagedCount == 0   // VS Code: "Commit" with nothing staged commits all changes
        await perform("Commit") { repo in
            if stageEverythingFirst { try await repo.stageAll() }
            let hash = try await repo.commit(message: message)
            self.lastCommitHash = hash
            self.commitMessage = ""
        }
        await loadBranchesAndHistory()
    }

    /// True while an AI commit message is being generated.
    private(set) var generatingMessage = false

    /// Asks the Claude Code CLI to summarise the to-be-committed diff into a Conventional-Commits message
    /// (VS Code's ✨ "generate commit message"). Only called when a Claude provider is available; the
    /// CLI runs off the main thread with the diff on stdin, and the result goes into the message box.
    func generateCommitMessage(claudePath: String) async {
        guard !generatingMessage, repository != nil else { return }
        generatingMessage = true
        defer { generatingMessage = false }
        let project = projectPath
        let instruction = "You are writing a git commit message. Read the diff on stdin and reply with ONE concise message in Conventional Commits style (for example: feat: add X, or fix: handle Y). Reply with only the commit message itself — no quotes, no code fences, no preamble."
        // The message must describe what the Commit button will actually commit (Bible Part 6 §8): the
        // index when something is staged, otherwise every tracked change ("Commit all").
        let diffCmd = stagedCount > 0 ? "git diff --cached" : "git diff HEAD"
        let cmd = "cd \(Self.shQuote(project)) && \(diffCmd) 2>/dev/null | head -c 120000 | \(Self.shQuote(claudePath)) -p \(Self.shQuote(instruction))"
        let result: GenOutcome = await Task.detached(priority: .userInitiated) { Self.runGen(cmd) }.value
        switch result {
        case .message(let raw):
            let msg = Self.cleanGeneratedMessage(raw)
            if msg.isEmpty { lastError = "The agent returned no message." } else { commitMessage = msg }
        case .failed(let why):
            lastError = "Couldn’t generate a message: \(why)"
        }
    }

    private enum GenOutcome: Sendable { case message(String), failed(String) }

    /// Synchronous (so it can block on the pipes) — always called off the main actor via `Task.detached`.
    private nonisolated static func runGen(_ cmd: String) -> GenOutcome {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/bin/zsh")
        p.arguments = ["-lc", cmd]
        p.standardInput = FileHandle.nullDevice
        let out = Pipe(), err = Pipe()
        p.standardOutput = out; p.standardError = err
        do { try p.run() } catch { return .failed("could not launch the agent") }
        let outBox = DataBox(), errBox = DataBox()
        let g = DispatchGroup()
        g.enter(); DispatchQueue.global().async { outBox.data = out.fileHandleForReading.readDataToEndOfFile(); g.leave() }
        g.enter(); DispatchQueue.global().async { errBox.data = err.fileHandleForReading.readDataToEndOfFile(); g.leave() }
        p.waitUntilExit()
        g.wait()
        try? out.fileHandleForReading.close(); try? err.fileHandleForReading.close()
        if p.terminationStatus == 0 { return .message(String(decoding: outBox.data, as: UTF8.self)) }
        let reason = String(decoding: errBox.data, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
        return .failed(reason.isEmpty ? "the agent exited with code \(p.terminationStatus)" : String(reason.prefix(200)))
    }

    private final class DataBox: @unchecked Sendable { var data = Data() }

    private static func shQuote(_ s: String) -> String { "'" + s.replacingOccurrences(of: "'", with: "'\\''") + "'" }

    private static func cleanGeneratedMessage(_ raw: String) -> String {
        var t = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if t.hasPrefix("```") {   // strip a ``` fence if the model wrapped it
            t = t.replacingOccurrences(of: "```", with: "").trimmingCharacters(in: .whitespacesAndNewlines)
        }
        if t.count >= 2, t.hasPrefix("\""), t.hasSuffix("\"") { t = String(t.dropFirst().dropLast()) }
        return t.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// Set when git refused a checkout to protect uncommitted files; the branch picker then offers Stash & Checkout.
    private(set) var checkoutBlocked: (ref: String, detached: Bool, paths: [String])?

    func checkout(_ ref: String, detached: Bool = false) async {
        checkoutBlocked = nil
        await perform("Checkout \(ref)") { repo in
            do { if detached { try await repo.checkoutDetached(ref) } else { try await repo.checkout(branch: ref) } }
            catch GitError.checkoutWouldOverwrite(let paths) {
                self.checkoutBlocked = (ref, detached, paths)
                throw GitError.checkoutWouldOverwrite(paths: paths)
            }
        }
        await loadBranchesAndHistory()
    }

    /// VS Code's "Stash & Checkout": stash everything (untracked included), then retry the blocked checkout.
    /// The stash is left for the user (`git stash pop`); nothing is popped automatically.
    func stashAndCheckout() async {
        guard let b = checkoutBlocked else { return }
        await perform("Stash") { try await $0.stash(message: "C2D: before checkout \(b.ref)") }
        guard lastError == nil else { return }
        await checkout(b.ref, detached: b.detached)
    }

    func cancelBlockedCheckout() { checkoutBlocked = nil; lastError = nil }

    func createBranch(_ name: String, from: String? = nil) async {
        await perform("Create branch") { try await $0.createBranch(name, checkout: true, from: from) }
        await loadBranchesAndHistory()
    }

    func addWorktree(path: String, branch: String, createBranch: Bool) async {
        await perform("Add worktree") { try await $0.addWorktree(path: path, branch: branch, createBranch: createBranch) }
        await loadWorktrees()
    }

    func removeWorktree(_ wt: GitWorktree) async {
        worktreeRemoveRequest = nil
        await perform("Remove worktree") { try await $0.removeWorktree(path: wt.path, force: false) }
        await loadWorktrees()
    }

    /// Human-readable error. Git's stderr is redacted before display: a remote URL can embed a token
    /// and hooks can print anything (Bible Part 13: never surface credentials or home paths).
    func describe(_ error: Error) -> String {
        switch error as? GitError {
        case .gitUnavailable: "git executable not found"
        case .notARepository: "not a Git repository"
        case .commandFailed(let code, let stderr): "git exited \(code): \(stderr.isEmpty ? "no details" : SecretRedactor.redact(stderr))"
        case .dirtyWorkingTree: "working tree has uncommitted changes; commit, stash or discard them first (nothing was changed)"
        case .checkoutWouldOverwrite(let paths): "your changes to \(paths.prefix(3).joined(separator: ", "))\(paths.count > 3 ? " and \(paths.count - 3) more" : "") would be overwritten (nothing was changed)"
        case .nothingToCommit: "nothing is staged"
        case .emptyMessage: "commit message is empty"
        case .identityNotConfigured: "git user.name / user.email are not configured"
        case .invalidPath: "invalid path"
        case .staleDiff: "this diff changed since it was shown; nothing was staged — refresh and retry"
        case .patchDoesNotApply(let stderr): "the hunk no longer applies to the index (nothing changed): \(stderr.isEmpty ? "refresh and retry" : SecretRedactor.redact(stderr))"
        case .conflictMarkersRemain(let lines): "conflict markers are still present (lines \(lines.prefix(5).map(String.init).joined(separator: ", "))\(lines.count > 5 ? "…" : "")); remove them before marking resolved"
        case .notConflicted: "this file is no longer in a conflicted state"
        case .authenticationRequired: "authentication failed — set up your Git credentials or SSH key (nothing was changed)"
        case .networkUnavailable: "could not reach the remote — check your network connection (nothing was changed)"
        case .pushRejected(let stderr): "push rejected: the remote has commits you don't have. Pull first, then push. \(SecretRedactor.redact(stderr))"
        case .noUpstreamConfigured:
            "this branch has no upstream (nothing was changed). In the terminal: git push -u origin \(status?.branch ?? "<branch>") to publish it, or git branch --set-upstream-to=origin/\(status?.branch ?? "<branch>") to track an existing remote branch"
        case .operationTimedOut: "timed out — the remote state is unknown; fetch or refresh to re-check"
        case .none: "\(error)"
        }
    }
}
