import C2DCore
import Foundation
import Observation

/// Owns the live layout for one project, the panel controllers, and debounced persistence.
/// Layout state and session state stay separate (Bible Part 3 §1).
@MainActor
@Observable
final class WorkspaceController {
    private(set) var layout: WorkspaceLayout
    let projectPath: String
    let restoredFromDisk: Bool
    private(set) var terminals: [PanelID: TerminalPanelController] = [:]
    private(set) var editors: [PanelID: EditorPanelController] = [:]
    let explorer: ExplorerController
    let git: GitController
    let tasks: TaskController
    let optimizer: OptimizerController
    unowned let app: AppModel
    @ObservationIgnored private var watcher: FileWatcher?
    private(set) var lastSaveError: String?
    private(set) var lastSavedAt: Date?
    /// Panel currently being dragged; drop zones render only while this is set.
    var draggingPanel: PanelID?
    /// Panel asking for close confirmation because its session is still running.
    var closeConfirmation: PanelID?

    @ObservationIgnored private var saveTask: Task<Void, Never>?
    static let saveDebounce: Duration = .milliseconds(500)

    init(layout: WorkspaceLayout, projectPath: String, app: AppModel, restoredFromDisk: Bool) {
        // Layouts saved before the VS Code sidebar can show Changes and Explorer side by side: keep one sidebar.
        var layout = layout
        let visibleKinds = layout.visiblePanelIDs.map { ($0, layout.panels[$0]?.kind) }
        if visibleKinds.contains(where: { $0.1 == .projectExplorer }) {
            for (id, kind) in visibleKinds where kind == .gitChanges { try? layout.hide(id) }
        }
        self.layout = layout
        self.projectPath = projectPath
        self.app = app
        self.restoredFromDisk = restoredFromDisk
        self.explorer = ExplorerController(rootPath: projectPath)
        self.git = GitController(projectPath: projectPath, diagnostics: app.diagnosticsRecorder)
        self.tasks = TaskController(projectPath: projectPath, store: app.taskStore, app: app)
        self.optimizer = OptimizerController(projectPath: projectPath, app: app)
        // Remote failures (fetch/pull/push) are started from the top bar, so they must be visible even
        // when the Git panel is hidden: route them to the window-level message banner as well.
        git.onRemoteFailure = { [weak app] title, detail in app?.report(title, detail) }
        scheduleSave()   // a freshly created layout must survive a quit before the first edit
        do {
            watcher = try FileWatcher(root: projectPath) { [weak self] paths in
                Task { @MainActor in self?.filesChanged(paths) }
            }
        } catch {
            app.report("File watching unavailable", "Explorer and editor will not notice external changes automatically. \(error)")
        }
    }

    private func filesChanged(_ paths: [String]) {
        explorer.filesChanged(paths)
        for e in editors.values { e.filesChanged(paths) }
        git.scheduleRefresh()
    }

    // MARK: Editor

    func editor(for panel: PanelID) -> EditorPanelController {
        if let e = editors[panel] { return e }
        let e = EditorPanelController(panelID: panel, projectPath: projectPath, app: app)
        editors[panel] = e
        return e
    }

    /// Opens in the active editor panel, or creates one beside the first group (Bible Part 5 §3.3).
    func openFile(path: String, line: Int? = nil, column: Int? = nil) {
        let e = editor(for: editorTarget())
        e.open(path: path)
        if let line { e.goTo(line: line, column: column) }
    }

    /// Shows the Source Control selection's diff as a tab in the editor, instead of inside the narrow Git panel.
    func openDiff() {
        editor(for: editorTarget()).showDiff(from: git)
    }

    /// The editor in the layout (possibly a background tab), else a hidden one restored, else a new one —
    /// as a tab beside the first terminal rather than a new column; activated.
    private func editorTarget() -> PanelID {
        let target: PanelID
        if let visible = layout.visiblePanelIDs.first(where: { layout.panels[$0]?.kind == .editor }) {
            target = visible
        } else if let hiddenEditor = layout.hidden.first(where: { layout.panels[$0]?.kind == .editor }) {
            restore(hiddenEditor); target = hiddenEditor
        } else if let term = layout.visiblePanelIDs.first(where: { layout.panels[$0]?.kind == .terminal }),
                  let group = layout.group(containing: term) {
            let panel = Panel(kind: .editor, title: "Editor")
            mutate("new editor") { try $0.add(panel, to: group) }
            target = panel.id
        } else {
            target = addPanel(.editor, title: "Editor", besideGroup: layout.groupIDs.first)
        }
        // A restore lands in the first group, usually the docked sidebar; an editor tabbed there hides the
        // file tree on every open. Pull it out: above the first terminal, else right of the sidebar.
        if let group = layout.group(containing: target),
           layout.visiblePanelIDs.contains(where: { layout.group(containing: $0) == group && [.projectExplorer, .gitChanges].contains(layout.panels[$0]?.kind) }) {
            let termGroup = layout.visiblePanelIDs.lazy.filter { self.layout.panels[$0]?.kind == .terminal }
                .compactMap { self.layout.group(containing: $0) }.first { $0 != group }
            mutate("move editor out of sidebar") { try $0.move(target, beside: termGroup ?? group, edge: termGroup == nil ? .right : .top) }
        }
        activate(target)
        return target
    }

    /// Shows or hides the file-tree sidebar (VS-Code ⌘B): hides a visible explorer, restores a hidden
    /// one, or docks a fresh one on the far left when the project's layout has none.
    func toggleExplorer() { toggleDockedPanel(.projectExplorer, title: "Explorer") }

    /// "Reveal in Explorer View": expands the file's ancestors, selects it and shows the explorer.
    func revealInExplorer(_ path: String) {
        let file = ExplorerController.canonical(path)
        let root = ExplorerController.canonical(explorer.rootPath)
        var dir = (file as NSString).deletingLastPathComponent
        var ancestors: [String] = []
        while dir.hasPrefix(root), dir != root { ancestors.append(dir); dir = (dir as NSString).deletingLastPathComponent }
        for d in ancestors.reversed() { explorer.expanded.insert(d); explorer.reload(d) }
        explorer.selectedPath = file
        if !layout.visiblePanelIDs.contains(where: { layout.panels[$0]?.kind == .projectExplorer }), !flipVisibleSidebar(to: .projectExplorer) { toggleExplorer() }
    }

    /// The Claude Code executable path when that provider is installed — i.e. whether "AI is connected"
    /// for features like generating a commit message. nil until providers are discovered / if absent.
    var claudePath: String? { app.providerPaths["claude-code"] }
    func ensureProvidersLoaded() async { if app.providersRefreshedAt == nil { await app.refreshProviders() } }

    /// Source Control as a left sidebar block (not a full-screen view): reveals a Git changes panel
    /// docked on the left, next to the editor — the way VS Code shows it.
    /// Repeated clicks keep it there (VS Code's activity bar), they never hide it.
    func toggleGitPanel() {
        showSidebar(.gitChanges)
        Task { await git.refresh() }
    }

    /// The rail's Explorer / Git items: bring that sidebar forward, flipping the other one in place, or dock it.
    func showSidebar(_ kind: PanelKind) {
        if let visible = layout.visiblePanelIDs.first(where: { layout.panels[$0]?.kind == kind }) {
            activate(visible)
        } else if !flipVisibleSidebar(to: kind) {
            toggleDockedPanel(kind, title: Self.defaultTitle(for: kind))
        }
    }

    /// Which sidebar the rail highlights: Source Control only while it is on screen without an Explorer.
    var sidebarShowsChanges: Bool {
        let kinds = layout.visiblePanelIDs.compactMap { layout.panels[$0]?.kind }
        return kinds.contains(.gitChanges) && !kinds.contains(.projectExplorer)
    }

    /// When `kind` is not on screen but the other sidebar kind is, flips that panel in place instead of
    /// docking a second sidebar beside it. Returns whether it flipped.
    private func flipVisibleSidebar(to kind: PanelKind) -> Bool {
        let other: PanelKind = kind == .gitChanges ? .projectExplorer : .gitChanges
        guard !layout.visiblePanelIDs.contains(where: { layout.panels[$0]?.kind == kind }),
              let id = layout.visiblePanelIDs.first(where: { layout.panels[$0]?.kind == other }) else { return false }
        switchSidebar(id, to: kind)
        activate(id)
        return true
    }

    /// VS Code's activity bar: one sidebar panel flips between Explorer and Source Control in place.
    func switchSidebar(_ id: PanelID, to kind: PanelKind) {
        guard let current = layout.panels[id]?.kind, current != kind else { return }
        mutate("sidebar \(kind.rawValue)") { layout in
            layout.panels[id]?.kind = kind
            layout.panels[id]?.title = Self.defaultTitle(for: kind)
        }
        if kind == .gitChanges { Task { await git.refresh() } }
    }

    private func toggleDockedPanel(_ kind: PanelKind, title: String) {
        if let visible = layout.visiblePanelIDs.first(where: { layout.panels[$0]?.kind == kind }) { hide(visible); return }
        // A hidden sidebar comes back docked on the far left, not as a tab in whatever group is first.
        if let hidden = layout.hidden.first(where: { layout.panels[$0]?.kind == kind }) {
            mutate("restore \(kind.rawValue)") { layout in
                let leftmost = layout.groupIDs.first
                try layout.restore(hidden)
                if let leftmost { try layout.move(hidden, beside: leftmost, edge: .left) }
            }
            return
        }
        let panel = Panel(kind: kind, title: title)
        mutate("show \(kind.rawValue)") { layout in
            if let leftmost = layout.groupIDs.first {
                try layout.add(panel, beside: leftmost, edge: .left)
            } else {
                layout.root = .group(id: NodeID(), panels: [panel.id], active: panel.id); layout.panels[panel.id] = panel
            }
        }
    }


    /// Adds a panel of any kind to the right of `besideGroup` (or as the only panel of an empty layout).
    @discardableResult
    func addPanel(_ kind: PanelKind, title: String, besideGroup: NodeID? = nil) -> PanelID {
        let panel = Panel(kind: kind, title: title)
        mutate("new \(kind.rawValue)") { layout in
            if let g = besideGroup ?? layout.groupIDs.last { try layout.add(panel, beside: g, edge: .right) } else {
                layout.root = .group(id: NodeID(), panels: [panel.id], active: panel.id); layout.panels[panel.id] = panel
            }
        }
        return panel.id
    }

    func fileRenamed(from old: String, to new: String) {
        for e in editors.values {
            if let tab = e.tabs.first(where: { $0.path == old }) { e.close(tab); e.open(path: new) }
        }
    }

    func saveActiveEditor() {
        editors.values.first { $0.activeTab != nil }?.saveActive()
    }

    var hasUnsavedEditors: Bool { editors.values.contains { $0.hasUnsavedChanges } }

    var projectName: String { URL(fileURLWithPath: projectPath).lastPathComponent }

    // MARK: Layout mutations

    private func mutate(_ what: String, _ body: (inout WorkspaceLayout) throws -> Void) {
        do {
            try body(&layout)
            scheduleSave()
        } catch {
            app.report("Layout operation failed", "\(what): \(error)")
        }
    }

    @discardableResult
    func newTerminal(in group: NodeID? = nil, beside: NodeID? = nil, edge: DockEdge = .right) -> TerminalPanelController {
        let panel = Panel(kind: .terminal, title: "Terminal")
        place(panel, in: group, beside: beside, edge: edge, what: "new terminal")
        return terminal(for: panel.id, autoStart: true)
    }

    private func place(_ panel: Panel, in group: NodeID?, beside: NodeID? = nil, edge: DockEdge = .right, what: String) {
        mutate(what) { layout in
            if let beside {
                try layout.add(panel, beside: beside, edge: edge)
            } else if let group = group ?? layout.groupIDs.first {
                try layout.add(panel, to: group)
            } else {
                layout.root = .group(id: NodeID(), panels: [panel.id], active: panel.id)
                layout.panels[panel.id] = panel
            }
        }
    }

    /// Moves a terminal panel to another page with its shell still running (no restart, scrollback kept).
    /// It lands as a tab beside the target page's first terminal; later "New session"s there start in that project.
    func moveTerminal(_ panel: PanelID, to target: WorkspaceController) {
        guard target !== self, let p = layout.panels[panel], p.kind == .terminal else { return }
        // A background tab not shown yet has no controller; the target builds it from the panel's record.
        if let t = terminals.removeValue(forKey: panel) {
            t.projectPath = target.projectPath
            target.terminals[panel] = t
        }
        mutate("move terminal to page") { try $0.close(panel) }
        let termGroup = target.layout.visiblePanelIDs.first { target.layout.panels[$0]?.kind == .terminal }
            .flatMap { target.layout.group(containing: $0) }
        target.place(p, in: termGroup, what: "adopt terminal")
        app.showPage(target)
    }

    /// Adds a new panel of `kind` into `group` as a tab (what the group's "+" menu offers). A terminal
    /// starts a shell at once; an agent panel opens empty and its "Start Agent…" button launches the
    /// session; every other kind opens empty and builds its content on first appearance.
    func newPanel(_ kind: PanelKind, in group: NodeID) {
        if kind == .terminal { newTerminal(in: group); return }
        let panel = Panel(kind: kind, title: Self.defaultTitle(for: kind))
        mutate("new \(kind.rawValue)") { layout in try layout.add(panel, to: group) }
    }

    static func defaultTitle(for kind: PanelKind) -> String {
        switch kind {
        case .agentSession: "Agent"
        case .editor: "Editor"
        case .projectExplorer: "Explorer"
        case .gitChanges: "Changes"
        case .tasks: "Tasks"
        case .tokenOptimizer: "Optimizer"
        case .terminal: "Terminal"
        default: "Panel"
        }
    }

    func activate(_ panel: PanelID) { mutate("activate") { try $0.activate(panel) } }
    func hide(_ panel: PanelID) { mutate("hide") { try $0.hide(panel) } }
    func restore(_ panel: PanelID) { mutate("restore") { try $0.restore(panel) } }
    func maximize(_ group: NodeID) { mutate("focus mode") { try $0.maximize(group) } }
    func exitFocusMode() { mutate("exit focus mode") { $0.exitFocusMode() } }
    func setWeights(_ weights: [Double], of split: NodeID) { mutate("resize") { try $0.setWeights(weights, of: split) } }

    func move(_ panel: PanelID, toGroup group: NodeID, index: Int? = nil) {
        mutate("move") { try $0.move(panel, toGroup: group, index: index) }
    }

    func move(_ panel: PanelID, beside group: NodeID, edge: DockEdge) {
        mutate("dock") { try $0.move(panel, beside: group, edge: edge) }
    }

    /// Closing a panel whose session is running asks first; closing never silently kills (Bible Part 3 §7.3).
    func requestClose(_ panel: PanelID) {
        if let t = terminals[panel], t.isRunning {
            closeConfirmation = panel
        } else if let e = editors[panel], e.hasUnsavedChanges {
            app.report("Unsaved changes", "Save or discard the open files in this editor before closing the panel.")
        } else {
            close(panel)
        }
    }

    /// Terminal panels closed on this page, newest last; ⌘⇧T brings the newest back. Memory only.
    /// ponytail: comes back as a tab of its old group (or the first group), not at its old split position.
    private(set) var recentlyClosed: [(group: NodeID?, pane: AppModel.SavedPane)] = []

    /// ⌘⇧T: a fresh shell in the closed panel's last folder, resuming its Claude conversation if it had one.
    func reopenClosedTerminal() {
        guard let (group, pane) = recentlyClosed.popLast() else { return }
        let t = newTerminal(in: group.flatMap { layout.groupIDs.contains($0) ? $0 : nil })
        var input = ""
        // Quoted for the shell; only an existing folder other than the project root.
        if pane.directory != projectPath, FileManager.default.fileExists(atPath: pane.directory) {
            input += "cd '\(pane.directory.replacingOccurrences(of: "'", with: "'\\''"))'\r"
        }
        if let id = pane.claudeSessionID, UUID(uuidString: id) != nil { input += "claude --resume \(id)\r" }   // a UUID only: typed into a shell
        if !input.isEmpty { t.pendingInput = Data(input.utf8) }
    }

    func close(_ panel: PanelID) {
        closeConfirmation = nil
        if let t = terminals[panel] {
            recentlyClosed.append((layout.group(containing: panel), AppModel.SavedPane(directory: t.resolutionDirectory, claudeSessionID: t.claudeSessionID)))
            if recentlyClosed.count > 20 { recentlyClosed.removeFirst() }
        }
        if let t = terminals.removeValue(forKey: panel) {
            Task { await t.terminateAndClose() }
        }
        editors.removeValue(forKey: panel)
        mutate("close") { try $0.close(panel) }
    }

    /// Applies a preset without touching sessions: panels that hold state (a live or ended session,
    /// open files) become hidden; empty ones are closed so the hidden list does not pile up.
    func apply(_ preset: LayoutPreset) {
        var next = preset.makeLayout(available: AppModel.availableKinds)
        next.id = UUID().uuidString
        next.isBuiltIn = false
        for (id, panel) in layout.panels {
            if hasState(id, panel) {
                next.panels[id] = panel
                next.hidden.append(id)
            } else {
                terminals.removeValue(forKey: id)
                editors.removeValue(forKey: id)
            }
        }
        layout = next
        scheduleSave()
    }

    /// True when closing the panel would lose something the user may want (Bible Part 3 §7).
    private func hasState(_ id: PanelID, _ panel: Panel) -> Bool {
        switch panel.kind {
        case .terminal, .agentSession:
            if let t = terminals[id] { return t.isRunning || t.record != nil }
            return app.sessions.record(forPanel: id) != nil || app.agentSessions.record(forPanel: id) != nil
        case .editor:
            return !editor(for: id).tabs.isEmpty   // materializes a restored editor; its tabs live on disk until then
        default:
            return false   // explorer, git, tasks, optimizer are stateless views over shared state
        }
    }

    /// Removes hidden panels that no longer hold state (ended sessions, empty editors, stateless views).
    func cleanUpHiddenPanels() {
        for id in layout.hidden {
            guard let panel = layout.panels[id] else { continue }
            let keep: Bool
            switch panel.kind {
            case .terminal, .agentSession: keep = terminals[id]?.isRunning ?? false
            case .editor: keep = !editor(for: id).tabs.isEmpty
            default: keep = false
            }
            if !keep { close(id) }
        }
    }

    // MARK: Panel content

    /// The controller for a terminal panel. A panel that never had a session starts one; a panel
    /// whose previous session ended with the last app run shows that instead of silently
    /// substituting a new shell (Bible Part 4 §11.2).
    func terminal(for panel: PanelID, autoStart: Bool = false) -> TerminalPanelController {
        if let existing = terminals[panel] { return existing }
        let previous = app.sessions.record(forPanel: panel)
        let controller = TerminalPanelController(panelID: panel, projectPath: projectPath, app: app, previousRecord: previous,
                                                 oneShotCommand: pendingCommands.removeValue(forKey: panel))
        terminals[panel] = controller
        if autoStart || previous == nil { controller.startNewSession() }
        return controller
    }

    /// Agent panel: a terminal panel bound to a launch plan. A restored agent panel never relaunches
    /// the agent by itself (re-running could duplicate work, Bible Part 7 §7).
    func agent(for panel: PanelID) -> TerminalPanelController {
        if let existing = terminals[panel] { return existing }
        let previousAgent = app.agentSessions.record(forPanel: panel)
        let previous = app.sessions.record(forPanel: panel)
        let plan = pendingAgentPlans.removeValue(forKey: panel)
        let controller = TerminalPanelController(panelID: panel, projectPath: projectPath, app: app, previousRecord: previous,
                                                 agentPlan: plan ?? previousAgent.flatMap { restoredPlan(from: $0) }, previousAgentRecord: previousAgent)
        terminals[panel] = controller
        if plan != nil {
            controller.startNewSession()
        } else if controller.agentPlan == nil, let previousAgent, app.providersRefreshedAt == nil {
            // Provider discovery runs the login shell. This method is called from view bodies, so the
            // discovery must never happen inline: a synchronous child-process wait re-entered SwiftUI's
            // update from the run loop and recursed until launch hung (P0, 2026-10-19). Resolve it later.
            Task { [weak self, weak controller] in
                await self?.app.refreshProviders()
                guard let self, let controller else { return }
                if let plan = self.restoredPlan(from: previousAgent) { controller.adoptRestoredPlan(plan) }
                debugTrace("agent panel \(panel.rawValue.prefix(8)) restored plan resolved: \(controller.agentPlan != nil)")
            }
        }
        return controller
    }

    @ObservationIgnored private var pendingAgentPlans: [PanelID: AgentLaunchPlan] = [:]
    @ObservationIgnored private var pendingCommands: [PanelID: (argv: [String], title: String)] = [:]

    /// Runs one argv (no shell string) in a new terminal pane in the project folder; the user sees and answers it there.
    func runInNewTerminal(_ argv: [String], title: String) {
        let id = addPanel(.terminal, title: title)
        pendingCommands[id] = (argv, title)
        _ = terminal(for: id, autoStart: true)
    }

    /// Creates the panel and starts the agent. The caller has already shown the pre-launch summary.
    func launchAgent(_ plan: AgentLaunchPlan, in group: NodeID? = nil, task: TaskRecord? = nil, intoPanel: PanelID? = nil) {
        let panelID: PanelID
        if let intoPanel, layout.panels[intoPanel]?.kind == .agentSession, terminals[intoPanel]?.isRunning != true {
            // Reuse an empty/ended agent panel: same panel identity, new session identity.
            terminals[intoPanel] = nil
            panelID = intoPanel
            activate(intoPanel)
        } else {
            let panel = Panel(kind: .agentSession, title: plan.provider.displayName, attributes: ["provider": plan.provider.id])
            mutate("new agent session") { layout in
                if let g = group ?? layout.groupIDs.last { try layout.add(panel, to: g) } else {
                    layout.root = .group(id: NodeID(), panels: [panel.id], active: panel.id); layout.panels[panel.id] = panel
                }
            }
            panelID = panel.id
        }
        pendingAgentPlans[panelID] = plan
        let controller = agent(for: panelID)
        // Linking is explicit user intent (the sheet was confirmed); status moves to In progress
        // because the user started work, never because the agent did something (Bible Part 8 §5).
        if let task, let agentID = controller.agentRecord?.id {
            app.updateAgentSession(agentID) { $0.taskID = task.id; $0.taskSummary = task.title }
            Task {
                await tasks.assign(task, agentSessionID: agentID)
                // The confirmed launch sheet (which shows any unmet dependencies) is the informed
                // consent, so starting here overrides the dependency gate rather than failing silently.
                if task.status.canTransition(to: .inProgress) { await tasks.transition(task, to: .inProgress, note: "agent session started", override: true) }
            }
        }
    }

    /// Rebuilds a plan for "New Session" on a restored agent panel; validation happens again at launch.
    /// Uses only already-discovered provider paths; never runs discovery itself (see `agent(for:)`).
    private func restoredPlan(from record: AgentSessionRecord) -> AgentLaunchPlan? {
        guard let provider = AgentProvider.builtIn.first(where: { $0.id == record.providerID }),
              let path = app.providerPaths[provider.id] else { return nil }
        return try? AgentLaunchPlan.make(provider: provider, executablePath: path, projectPath: projectPath, workingDirectory: record.workingDirectory, task: nil,
                                         tokenSaverHook: app.tokenSaverHookDecision(projectPath: projectPath).hook, levers: app.tokenSaverLevers)
    }

    /// Agents currently running in a given directory, for the pre-launch warning (Bible Part 7 §5).
    func liveAgents(in directory: String) -> [TerminalPanelController] {
        terminals.values.filter { $0.agentPlan?.workingDirectory == directory && $0.isRunning }
    }

    func terminateAllSessions() async {
        flushSave()
        watcher?.stop()
        for t in terminals.values { await t.terminateAndClose() }
    }

    var hasRunningSessions: Bool { terminals.values.contains { $0.isRunning } }

    // MARK: Persistence (Bible Part 3 §10.2: debounced, honest about failure)

    private func scheduleSave() {
        saveTask?.cancel()
        saveTask = Task { [weak self] in
            try? await Task.sleep(for: Self.saveDebounce)
            guard !Task.isCancelled else { return }
            self?.saveNow()
        }
    }

    func flushSave() {
        saveTask?.cancel()
        saveNow()
    }

    private func saveNow() {
        guard let store = app.layoutStore else { return }
        do {
            try store.save(layout, forProjectPath: projectPath)
            lastSaveError = nil
            lastSavedAt = Date()
        } catch {
            lastSaveError = "\(error)"
            Log.app.error("layout save failed: \(error, privacy: .public)")
        }
    }

    func saveAsGlobalDefault() {
        guard let store = app.layoutStore else { return }
        do { try store.saveGlobalDefault(layout) } catch { app.report("Could not save default layout", "\(error)") }
    }
}
