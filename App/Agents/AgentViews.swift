import C2DCore
import SwiftUI

/// Agent panel: the provider's own terminal UI, plus an honest header. There is no structured
/// event stream for Claude Code, so status is the process state and nothing more (Bible Part 7 §16).
struct AgentPanelView: View {
    let controller: TerminalPanelController
    let workspace: WorkspaceController
    @State private var showLaunch = false

    @Environment(AppModel.self) private var model

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: Theme.space2) {
                IconTile(symbol: "cpu", tint: Theme.accent, size: 26)
                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 6) {
                        Text(controller.agentPlan?.provider.displayName ?? controller.agentRecord.flatMap { r in AgentProvider.builtIn.first { $0.id == r.providerID }?.displayName } ?? "Agent").font(.system(size: 12.5, weight: .semibold))
                        StatusChip(text: agentChipText, color: controller.isRunning ? Theme.success : Theme.textSecondary, symbol: controller.isRunning ? "circle.fill" : "stop.fill")
                    }
                    HStack(spacing: 6) {
                        Text(controller.agentPlan?.workingDirectory ?? controller.agentRecord?.workingDirectory ?? "").font(Theme.Typography.metadata).foregroundStyle(Theme.textMuted).lineLimit(1).truncationMode(.middle)
                        if model.developerMode, let r = controller.agentRecord { Text("session \(r.id.prefix(8))").font(Theme.Typography.monoMetadata).foregroundStyle(Theme.textMuted) }
                    }
                    if let t = controller.agentPlan?.task ?? controller.agentRecord?.taskSummary, !t.isEmpty {
                        Text("Task: \(t)").font(Theme.Typography.badge).foregroundStyle(Theme.textSecondary).lineLimit(1)
                    }
                }
                Spacer()
                if controller.isRunning {
                    Button("Stop") { Task { await controller.terminate() } }.help("SIGHUP, then SIGKILL after 2 s. Files already changed stay changed.")
                } else if controller.state?.isFinished == true, controller.agentPlan != nil {
                    // The surface stays mounted so the exit output is readable; the restart lives in the header.
                    Button("New Session") { controller.startNewSession() }.help("Starts the provider again in the same directory.")
                }
            }
            .padding(.horizontal, Theme.space2).padding(.vertical, 6)
            .background(Theme.panel)
            Divider()
            if controller.isRunning || controller.state != nil {
                TerminalSurfaceView(controller: controller)
            } else {
                VStack(spacing: 8) {
                    Text(controller.agentRecord == nil && controller.agentPlan == nil ? "No agent in this panel yet" : controller.statusText).foregroundStyle(Theme.textSecondary)
                    if controller.agentPlan != nil {
                        Button("New Session") { controller.startNewSession() }
                            .help("Starts the provider again in the same directory. Previous work on disk is untouched.")
                    } else if controller.agentRecord != nil {
                        if model.providersRefreshedAt == nil {
                            Text("Checking whether the provider is installed…").font(.caption).foregroundStyle(Theme.textMuted)
                        } else {
                            Text("Provider not available on this machine; the previous session cannot be restarted here.").font(.caption).foregroundStyle(Theme.warning)
                        }
                    }
                    Button("Start Agent…") { showLaunch = true }.tint(Theme.accent).buttonStyle(.clickProminent)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(Theme.panel)   // placeholder, not a terminal: readable in light themes
            }
        }
        .sheet(isPresented: $showLaunch) { AgentLaunchSheet(workspace: workspace, targetPanel: controller.panelID) }
    }

    private var agentChipText: String {
        if case .running(let pid) = controller.state { return model.developerMode ? "Running · pid \(pid)" : "Running" }
        return controller.statusText
    }
}

/// Pre-launch flow (Bible Part 7 §5): provider readiness, directory, task, and what will happen.
struct AgentLaunchSheet: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    let workspace: WorkspaceController
    let linkedTask: TaskRecord?
    let targetPanel: PanelID?
    @State private var providerID: String
    @State private var directory: String
    @State private var task = ""
    @State private var error: String?

    init(workspace: WorkspaceController, task: TaskRecord? = nil, targetPanel: PanelID? = nil, provider: String? = nil) {
        self.workspace = workspace
        _providerID = State(initialValue: provider ?? workspace.app.enabledProviders[0].id)
        self.linkedTask = task
        self.targetPanel = targetPanel
        _directory = State(initialValue: task?.worktreePath ?? workspace.projectPath)
        _task = State(initialValue: task.map { t in t.details.isEmpty ? t.title : "\(t.title)\n\n\(t.details)" } ?? "")
    }

    private var provider: AgentProvider { AgentProvider.builtIn.first { $0.id == providerID } ?? .claudeCode }
    private var status: AgentProviderStatus? { model.providerStatuses[providerID] }
    private var plan: AgentLaunchPlan? {
        guard let path = model.providerPaths[providerID] else { return nil }
        return try? AgentLaunchPlan.make(provider: provider, executablePath: path, projectPath: workspace.projectPath, workingDirectory: directory, task: task.isEmpty ? nil : task,
                                         tokenSaverHook: model.tokenSaverHookDecision(projectPath: workspace.projectPath).hook, levers: model.tokenSaverLevers)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(linkedTask.map { "Start \(provider.displayName) for “\($0.title)”" } ?? "Start \(provider.displayName)").font(.headline)
            if model.enabledProviders.count > 1 || !model.enabledProviderIDs.contains(providerID) {
                Picker("Provider", selection: $providerID) {
                    ForEach(model.enabledProviders) { p in Text(p.displayName).tag(p.id) }
                }.clickCursor()
            }
            statusLine
            Picker("Directory", selection: $directory) {
                Text("Project root — \(workspace.projectName)").tag(workspace.projectPath)
                ForEach(workspace.git.worktrees, id: \.path) { w in
                    Text("Worktree \(w.branch ?? "?") — \(w.path)").tag(w.path)
                }
            }.clickCursor()
            .task { await workspace.git.loadWorktrees() }
            if provider.capabilities.initialPromptArgument {
                TextField("Task (optional, passed as the initial prompt)", text: $task, axis: .vertical).lineLimit(2...4)
            } else {
                Text("This provider starts interactively; type the task in its terminal.").font(.caption).foregroundStyle(Theme.textSecondary)
            }
            if let plan {
                GroupBox {
                    Text(plan.displaySummary).font(Theme.Typography.monoBody).frame(maxWidth: .infinity, alignment: .leading)
                }
                let others = workspace.liveAgents(in: directory)
                if !others.isEmpty {
                    Label("\(others.count) other agent session(s) already run in this directory. They share one mutable working tree; a worktree keeps them apart.", systemImage: "exclamationmark.triangle")
                        .font(.caption).foregroundStyle(Theme.warning)
                }
                Text("The agent runs with your user's full permissions and its own approval prompts inside the terminal. C2D does not sandbox it.")
                    .font(.caption).foregroundStyle(Theme.textSecondary)
            }
            if let t = linkedTask {
                let unmet = workspace.tasks.unmetDependencies(of: t)
                if !unmet.isEmpty {
                    Label("This task waits on \(unmet.count) unfinished task(s): \(unmet.map(\.title).joined(separator: ", ")). Launching starts it against incomplete prerequisites.", systemImage: "hand.raised")
                        .font(.caption).foregroundStyle(Theme.warning)
                }
            }
            if let error { Text(error).font(.caption).foregroundStyle(Theme.warning) }
            HStack {
                Spacer()
                Button("Cancel") { dismiss() }
                Button("Launch") {
                    guard let plan else { error = "Provider is not ready."; return }
                    workspace.launchAgent(plan, task: linkedTask, intoPanel: targetPanel)
                    dismiss()
                }
                .keyboardShortcut(.defaultAction)
                .disabled(plan == nil)
            }
        }
        .padding(16)
        .frame(width: 520)
        .task { if model.providersRefreshedAt == nil { await model.refreshProviders() } }
    }

    @ViewBuilder private var statusLine: some View {
        switch status {
        case .available(let path, let version):
            Label("Ready: \(path)\(version.map { " · v\($0)" } ?? "")", systemImage: "checkmark.circle").font(.caption).foregroundStyle(Theme.success)
        case .setupRequired(let reason):
            Label("Setup required: \(reason)", systemImage: "exclamationmark.circle").font(.caption).foregroundStyle(Theme.warning)
        case .unavailable:
            Label("Not installed (not found on PATH, login PATH, ~/.local/bin, /opt/homebrew/bin, /usr/local/bin)", systemImage: "xmark.circle").font(.caption).foregroundStyle(Theme.warning)
        case .unknown, .none:
            Label("Checking…", systemImage: "hourglass").font(.caption).foregroundStyle(Theme.textSecondary)
        }
    }
}

/// The Agents screen: start an agent in the current project, see what every running agent is doing, and get back
/// to any earlier conversation (Claude Code resumes it with `claude --resume` in a terminal window).
struct AgentsDestinationView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.openWindow) private var openWindow
    @State private var launchProvider: String?

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                HStack(alignment: .firstTextBaseline) {
                    Text("Agents").font(.title2).bold()
                    if let ws = model.workspace { Text(ws.projectName).foregroundStyle(Theme.textSecondary) }
                    Spacer()
                    Button { Task { await model.refreshProviders() } } label: { Label("Check again", systemImage: "arrow.clockwise") }
                        .buttonStyle(.clickPlain).foregroundStyle(Theme.textSecondary)
                }
                section("Start") {
                    HStack(alignment: .top, spacing: 12) {
                        ForEach(model.enabledProviders) { p in ProviderCard(provider: p) { launchProvider = p.id } }
                    }
                    Text("Choose your agents in Settings → Agents.").font(Theme.Typography.micro).foregroundStyle(Theme.textMuted)
                }
                section("Running now") {
                    if model.liveAgentTerminals.isEmpty {
                        empty("No agent is running. Ones you start here, or type in any C2D terminal, show up with what they are doing.")
                    } else {
                        ForEach(model.liveAgentTerminals, id: \.terminal.panelID) { LiveAgentRow(page: $0.page, terminal: $0.terminal) }
                    }
                }
                section("Recent") {
                    let recent = Array(model.agentSessions.records.sorted { $0.startedAt > $1.startedAt }.prefix(30))
                    if recent.isEmpty { empty("Agents you start from C2D are listed here, newest first.") }
                    ForEach(recent) { RecentAgentRow(record: $0, resume: resume) }
                }
            }
            .padding(20)
            .frame(maxWidth: 900, alignment: .leading)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .sheet(item: Binding(get: { launchProvider.map(ProviderChoice.init) }, set: { launchProvider = $0?.id })) { choice in
            if let ws = model.workspace { AgentLaunchSheet(workspace: ws, provider: choice.id).environment(model) }
        }
        .task { if model.providersRefreshedAt == nil { await model.refreshProviders() } }
    }

    /// Reopens a Claude conversation in a terminal window in its folder (`claude --resume <id>`).
    private func resume(_ r: AgentSessionRecord) {
        guard let id = r.providerSessionID else { return }
        let pane = AppModel.SavedPane(directory: r.workingDirectory, claudeSessionID: id)
        openWindow(id: "terminal", value: TerminalWindowRequest(directory: r.workingDirectory, restore: [pane]))
    }

    private func section<C: View>(_ title: String, @ViewBuilder _ content: () -> C) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(title).font(.headline)
            content()
        }
    }

    private func empty(_ text: String) -> some View {
        Text(text).font(.caption).foregroundStyle(Theme.textSecondary)
            .padding(10).frame(maxWidth: .infinity, alignment: .leading)
            .background(Theme.panel, in: RoundedRectangle(cornerRadius: Theme.controlRadius))
    }
}

private struct ProviderChoice: Identifiable { let id: String }

/// One agent you can start: installed or not, its version, and a Start button for the current project.
private struct ProviderCard: View {
    @Environment(AppModel.self) private var model
    let provider: AgentProvider
    let start: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                IconTile(symbol: provider.id == AgentProvider.codex.id ? "chevron.left.forwardslash.chevron.right" : "sparkles", tint: Theme.accent, size: 28)
                VStack(alignment: .leading, spacing: 2) {
                    Text(provider.displayName).font(.system(size: 13, weight: .semibold))
                    status
                }
            }
            Button(action: start) {
                Label(model.workspace.map { "Start in \($0.projectName)" } ?? "Open a project first", systemImage: "play.fill")
                    .frame(maxWidth: .infinity)
            }
            .buttonStyle(.clickProminent).tint(Theme.accent)
            .disabled(model.workspace == nil || model.providerPaths[provider.id] == nil)
        }
        .padding(12)
        .frame(width: 260, alignment: .leading)
        .background(Theme.panel, in: RoundedRectangle(cornerRadius: Theme.panelRadius))
        .overlay(RoundedRectangle(cornerRadius: Theme.panelRadius).strokeBorder(Theme.borderSubtle))
    }

    @ViewBuilder private var status: some View {
        switch model.providerStatuses[provider.id] {
        case .available(_, let v): Text("Ready\(v.map { " · v\($0)" } ?? "")").font(.caption).foregroundStyle(Theme.success)
        case .setupRequired(let r): Text("Setup required · \(r)").font(.caption).foregroundStyle(Theme.warning).lineLimit(2)
        case .unavailable: Text("Not installed on this Mac").font(.caption).foregroundStyle(Theme.warning)
        default: Text("Checking…").font(.caption).foregroundStyle(Theme.textSecondary)
        }
    }
}

/// An earlier agent session: what it was for, where, when; Show (its panel is open) or Resume (Claude Code).
private struct RecentAgentRow: View {
    @Environment(AppModel.self) private var model
    let record: AgentSessionRecord
    let resume: (AgentSessionRecord) -> Void

    var body: some View {
        let r = record
        HStack(spacing: 8) {
            Circle().fill(r.isLive ? Theme.success : Theme.textMuted).frame(width: 7, height: 7)
            VStack(alignment: .leading, spacing: 2) {
                Text(r.taskSummary ?? "\(name) session").font(.caption).bold().lineLimit(1)
                Text("\(name) · \(URL(fileURLWithPath: r.projectPath).lastPathComponent) · \(r.startedAt.formatted(date: .abbreviated, time: .shortened))")
                    .font(Theme.Typography.micro).foregroundStyle(Theme.textSecondary).lineLimit(1)
            }
            Spacer()
            if let ws = model.workspace, ws.projectPath == r.projectPath, let p = r.panelID, ws.layout.panels[p] != nil, r.isLive {
                Button("Show") { if ws.layout.hidden.contains(p) { ws.restore(p) }; ws.activate(p); model.destination = .workspace }
                    .buttonStyle(.clickPlain).foregroundStyle(Theme.accent)
            } else if r.providerID == AgentProvider.claudeCode.id, r.providerSessionID != nil {
                Button("Resume") { resume(r) }.buttonStyle(.clickPlain).foregroundStyle(Theme.accent)
                    .help("Opens a terminal window in \(r.workingDirectory) and runs claude --resume")
            }
        }
        .padding(.horizontal, 10).padding(.vertical, 6)
        .background(Theme.panel, in: RoundedRectangle(cornerRadius: Theme.controlRadius))
    }

    private var name: String { AgentProvider.builtIn.first { $0.id == record.providerID }?.displayName ?? record.providerID }
}

/// One running agent in the Live list: what it is doing, where, and a click that takes you to its terminal.
private struct LiveAgentRow: View {
    @Environment(AppModel.self) private var model
    let page: WorkspaceController?
    let terminal: TerminalPanelController

    var body: some View {
        let a = terminal.agentActivity ?? .idle
        Button(action: show) {
            HStack(spacing: 8) {
                Circle().fill(a.color).frame(width: 8, height: 8)
                Text("\(terminal.agentName) · \(a.label)").font(.caption).bold().foregroundStyle(a.color)
                Text(page?.projectName ?? "Terminal window").font(.caption).foregroundStyle(Theme.textPrimary)
                Text(terminal.displayDirectory ?? "").font(Theme.Typography.micro).foregroundStyle(Theme.textSecondary)
                    .lineLimit(1).truncationMode(.middle)
                Spacer()
                Image(systemName: "arrow.up.right").font(.caption2).foregroundStyle(Theme.textMuted)
            }
            .padding(.horizontal, 8).padding(.vertical, 5)
            .background(Theme.panel, in: RoundedRectangle(cornerRadius: Theme.controlRadius))
            .contentShape(Rectangle())
        }
        .buttonStyle(.clickPlain)
        .help("Show this terminal")
    }

    private func show() {
        if let page {
            model.showPage(page)
            if page.layout.hidden.contains(terminal.panelID) { page.restore(terminal.panelID) }
            page.activate(terminal.panelID)
            model.destination = .workspace
        } else if let window = terminal.hostedView?.window {
            NSApp.activate()
            window.makeKeyAndOrderFront(nil)
            window.makeFirstResponder(terminal.hostedView)
        }
    }
}
