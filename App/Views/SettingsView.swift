import C2DCore
import AppKit
import SwiftUI

/// Settings (⌘,). Every row is wired to something that works today; nothing here is a promise.
struct SettingsView: View {
    @Environment(AppModel.self) private var model
    @State private var themes = ThemeManager.shared
    @State private var buddy = BuddyPet.shared
    @State private var autoUpdates = AppUpdater.shared.automaticallyChecks
    @State private var section: Section = .general
    @State private var families: [String] = []

    @AppStorage("reopenPagesOnLaunch") private var reopenPages = true
    @AppStorage("confirmQuitRunning") private var confirmQuit = true
    @AppStorage("restoreTerminalWindows") private var restoreTerminals = true
    @AppStorage(QuickTerminal.enabledKey) private var quickTerminal = true
    @AppStorage(TerminalAppearance.fontKey) private var fontFamily = ""
    @AppStorage(TerminalAppearance.sizeKey) private var fontSize = TerminalAppearance.defaultSize
    @AppStorage("terminalScrollback") private var scrollback = TerminalSurfaceView.scrollbackLines

    enum Section: String, CaseIterable, Identifiable {
        case general = "General", appearance = "Appearance", terminal = "Terminal", tokenSaver = "Token Saver"
        case extensions = "Extensions", updates = "Updates", shortcuts = "Shortcuts"
        var id: String { rawValue }
        var symbol: String {
            switch self {
            case .general: "gearshape"
            case .appearance: "paintpalette"
            case .terminal: "terminal"
            case .tokenSaver: "gauge.with.dots.needle.33percent"
            case .extensions: "puzzlepiece.extension"
            case .updates: "arrow.triangle.2.circlepath"
            case .shortcuts: "keyboard"
            }
        }
    }

    var body: some View {
        HStack(spacing: 0) {
            VStack(alignment: .leading, spacing: 2) {
                Text("Settings").font(.title2).fontWeight(.semibold).padding(.horizontal, 10).padding(.bottom, 10)
                ForEach(Section.allCases) { s in
                    HStack(spacing: 8) {
                        Image(systemName: s.symbol).frame(width: 18)
                        Text(s.rawValue)
                        Spacer()
                    }
                    .font(Theme.Typography.body)
                    .foregroundStyle(section == s ? Theme.textPrimary : Theme.textSecondary)
                    .padding(.horizontal, 10).frame(height: 28)
                    .background(section == s ? Theme.accentSoft : .clear, in: RoundedRectangle(cornerRadius: Theme.controlRadius))
                    .contentShape(Rectangle()).clickCursor()
                    .onTapGesture { section = s }
                }
                Spacer()
            }
            .padding(16).frame(width: 200).background(Theme.rail)
            .overlay(alignment: .trailing) { Rectangle().fill(Theme.borderSubtle).frame(width: 1) }

            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    Text(section.rawValue).font(.title3).fontWeight(.semibold)
                    content
                }
                .padding(24).frame(maxWidth: 640, alignment: .leading)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .onAppear {
            if families.isEmpty { families = TerminalAppearance.monospacedFamilies() }
            #if DEBUG
            if let raw = UserDefaults.standard.string(forKey: "c2dSettingsSection"), let s = Section(rawValue: raw) { section = s }   // screenshot checks
            #endif
        }
    }

    @ViewBuilder private var content: some View {
        @Bindable var model = model
        switch section {
        case .general:
            group("Agents") {
                ForEach(AgentProvider.builtIn) { p in
                    toggle(p.displayName, p.id == AgentProvider.codex.id
                           ? "OpenAI's coding CLI. Starts in its own terminal; C2D does not track its activity yet."
                           : "Anthropic's coding CLI. Buddy, the Agents screen and Token Saver follow it.",
                           Binding(get: { model.enabledProviderIDs.contains(p.id) },
                                   set: { on in
                                       if on { if !model.enabledProviderIDs.contains(p.id) { model.enabledProviderIDs.append(p.id) } }
                                       else if model.enabledProviderIDs.count > 1 { model.enabledProviderIDs.removeAll { $0 == p.id } }
                                   }))
                    .disabled(model.enabledProviderIDs == [p.id])   // at least one agent stays on
                }
            }
            group("Startup and quit") {
                toggle("Reopen last pages on launch", "Opens the projects that were open when you quit. Shells never survive a quit.", $reopenPages)
                toggle("Reopen terminal windows on launch", "Brings back each terminal window in its last folder with fresh shells, and resumes the Claude conversation that was running in a pane (claude --resume).", $restoreTerminals)
                toggle("Ask before quitting with running shells", "Off: quitting stops running shells without asking. The unsaved-files warning always stays.", $confirmQuit)
            }
            group("Window") {
                toggle("Quick terminal hot key (⌃⌥T)", "From any app: brings the terminal window to the front, or opens one in the current project. Press again to hide C2D.",
                       Binding(get: { quickTerminal }, set: { quickTerminal = $0; QuickTerminal.setEnabled($0) }))
                toggle("Show Buddy", "The desktop pet that mirrors your agents' activity.", Binding(get: { buddy.isVisible }, set: { $0 ? buddy.show() : buddy.hide() }))
                toggle("Developer Mode", "Shows process ids, session ids and paths. Never changes behaviour.", $model.developerMode)
            }
            if let ws = model.workspace {
                group("Layout") {
                    row("Default layout", "New projects start with the current page's arrangement.") {
                        Button("Save Current as Default") { ws.saveAsGlobalDefault() }.buttonStyle(.clickDefault)
                    }
                }
            }
            group("Diagnostics") {
                row("Export diagnostics", "Saves a local report (app and system versions, recent errors with secrets removed) to attach to a bug report. Nothing is sent.") {
                    Button("Export…") { model.prepareDiagnosticsExport() }.buttonStyle(.clickDefault)
                }
            }

        case .appearance:
            group("Theme") {
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 150), spacing: 10)], spacing: 10) {
                    ForEach(themes.themes) { t in
                        let active = t.id == themes.selected.id
                        VStack(alignment: .leading, spacing: 6) {
                            HStack(spacing: 4) {
                                ForEach([t.palette.window, t.palette.panel, t.palette.accent, t.palette.success], id: \.self) {
                                    RoundedRectangle(cornerRadius: 3).fill($0).frame(height: 18)
                                }
                            }
                            Text(t.name).font(Theme.Typography.caption).fontWeight(.medium).foregroundStyle(Theme.textPrimary).lineLimit(1)
                        }
                        .padding(8)
                        .background(Theme.panel, in: RoundedRectangle(cornerRadius: Theme.controlRadius))
                        .overlay(RoundedRectangle(cornerRadius: Theme.controlRadius).stroke(active ? Theme.accent : Theme.borderSubtle, lineWidth: active ? 1.5 : 1))
                        .contentShape(Rectangle()).clickCursor()
                        .onTapGesture { themes.apply(t.id) }
                    }
                }
                Text("More themes, and your own, in Market. The terminal follows the theme's background and accent.")
                    .font(Theme.Typography.metadata).foregroundStyle(Theme.textMuted)
            }

        case .terminal:
            group("Font") {
                row("Font", "Fixed-pitch fonts only. Fonts added in Market appear here too.") {
                    Picker("", selection: $fontFamily) {
                        Text("System Monospaced").tag("")
                        Divider()
                        ForEach(families, id: \.self) { Text($0).tag($0) }
                    }
                    .labelsHidden().frame(width: 220).clickCursor()
                }
                row("Size", nil) {
                    Stepper(value: $fontSize, in: 8...32, step: 0.5) { Text(String(format: "%.1f pt", fontSize)).monospacedDigit() }.clickCursor()
                }
                Text("The quick brown fox › claude --resume  0123456789 {}[]()=>")
                    .font(Font(TerminalAppearance.font(family: fontFamily, size: fontSize)))
                    .foregroundStyle(themes.isDark ? Theme.textPrimary : Color(nsColor: NSColor(hex: 0xE8EAF1)))
                    .padding(10).frame(maxWidth: .infinity, alignment: .leading)
                    .background(Theme.terminalBackground, in: RoundedRectangle(cornerRadius: Theme.controlRadius))
                Button("Reset to Default") { fontFamily = ""; fontSize = TerminalAppearance.defaultSize }.buttonStyle(.clickDefault)
            }
            group("Scrollback") {
                row("Lines kept per terminal", "Applies to terminals opened after the change.") {
                    Picker("", selection: $scrollback) {
                        ForEach([1_000, 5_000, 10_000, 25_000, 50_000, 100_000], id: \.self) { Text("\($0.formatted())").tag($0) }
                    }
                    .labelsHidden().frame(width: 140).clickCursor()
                }
            }

        case .tokenSaver:
            group("Token Saver") {
                toggle("Token Saver", "Reads Claude Code's local transcripts and RTK's own counts. Nothing leaves this Mac.", $model.optimizerEnabled)
                toggle("Count Claude typed by hand in C2D terminals",
                       "Also counts a `claude` you start yourself in any C2D shell, by the session id Claude writes for that process. RTK filtering, when its Claude hook is set up, applies to them like any session; this only makes them show up in the numbers. C2D's own fold does not reach them.",
                       $model.countTypedClaude)
                    .disabled(!model.optimizerEnabled)
                #if DEBUG
                toggle("Fold Bash output (Debug only)", "C2D's own output fold for Claude launched from C2D. Off in Release until its gate passes.", $model.tokenSaverFoldEnabled)
                    .disabled(!model.optimizerEnabled)
                #endif
                row("Sessions seen in C2D terminals", "\(model.detectedClaudeSessions.count) remembered (newest 300).") { EmptyView() }
            }
            group("Lean sessions (new sessions only, all off by default)") {
                toggle("Leave MCP servers out",
                       "Claude launched from C2D starts with no MCP servers or connectors. On the Mac we measured (Claude Code 2.1.336, 2026-12-04), start-up context went from 43.1K to 34.3K tokens per call; yours depends on how many servers you have. Turn off when a session needs a connector.",
                       $model.leverNoMCP)
                toggle("Keep only MCP servers this project used",
                       "Claude launched from C2D starts with only the MCP servers its earlier sessions in this project called (C2D reads tool names from Claude's transcripts, nothing else). Claude in Chrome always stays. When the project used a claude.ai connector or a plugin server, which C2D cannot pass on, the session starts with every server as before. A server the project never called is unavailable in that session; turn this off to get it back. Savings not measured on a task yet.",
                       $model.leverMCPProfile)
                    .disabled(model.leverNoMCP)
                toggle("Shorten the skill list",
                       "Claude launched from C2D sees only a few skill names at start instead of every skill's description. Skills and commands such as /compact and /clear still work when you type them; Claude is less likely to pick a skill on its own. On the Mac we measured (Claude Code 2.1.336), with MCP also off, start-up context went from 41.2K to 27.3K tokens per call, and a short Opus fix task (n=3 each, all passed) used 45% less.",
                       $model.leverNoSkills)
                toggle("Hide rarely used tools",
                       "Claude launched from C2D starts without five built-in tools most sessions never call: Workflow, the /code-review findings list, /loop's self-paced wake-up, onboarding-guide sharing and the agent list. Those features are unavailable in that session. On the Mac we measured (Claude Code 2.1.336), with the two settings above on, each request carried about 5.8K fewer tokens, and a short Opus fix task (n=3 each, all passed) used 3.6% less.",
                       $model.leverHideRareTools)
                Text("Nothing is written to Claude's settings files.")
                    .font(.caption).foregroundStyle(Theme.textMuted)
            }
            .disabled(!model.optimizerEnabled)

        case .extensions:
            group("Your extensions") {
                let store = ExtensionStore.shared
                row("Installed", "\(store.items.count) item(s): themes, fonts and formatters from the extensions folder.\(store.problems.isEmpty ? "" : " \(store.problems.count) skipped, see Market.")") {
                    Button("Open in Market") { model.destination = .marketplace }.buttonStyle(.clickDefault)
                }
                HStack {
                    Button("Open Extensions Folder") { store.openFolder() }.buttonStyle(.clickDefault)
                    Button("Import…") { store.importWithPanel() }.buttonStyle(.clickDefault)
                    Button("Reload") { store.reload() }.buttonStyle(.clickDefault)
                }
            }

        case .updates:
            group("Updates") {
                toggle("Check for updates automatically (once a day)", AppUpdater.shared.isRunning ? AppUpdater.shared.statusLine : "Updater unavailable: \(AppUpdater.shared.statusLine)", $autoUpdates)
                    .disabled(!AppUpdater.shared.isRunning)
                    .onChange(of: autoUpdates) { _, on in AppUpdater.shared.automaticallyChecks = on }
                row("Version", "\(model.diagnostics.summary)") {
                    Button("Check Now") { AppUpdater.shared.checkForUpdates() }.buttonStyle(.clickDefault).disabled(!AppUpdater.shared.canCheckForUpdates)
                }
            }

        case .shortcuts:
            group("Keyboard") {
                ForEach(Self.shortcuts, id: \.0) { keys, what in
                    HStack {
                        Text(what).foregroundStyle(Theme.textSecondary)
                        Spacer()
                        Text(keys).font(.system(.body, design: .monospaced)).foregroundStyle(Theme.textPrimary)
                    }
                    .font(Theme.Typography.body)
                }
            }
        }
    }

    static let shortcuts: [(String, String)] = [
        ("⌘N", "New terminal window"), ("⌘T", "New terminal in this page"), ("⌘D / ⇧⌘D", "Split pane right / down"),
        ("⌘O", "Open project"), ("⇧⌘N", "New page"), ("⌥⌘→ / ⌥⌘←", "Next / previous page"),
        ("⌘K / ⌘P", "Search files and commands"), ("⇧⌘F", "Find in project"), ("⌘L", "Go to line"),
        ("⌘S", "Save"), ("⇧⌘↩", "Toggle focus mode"), ("⌘1…⌘9", "Pick a terminal tab"), ("⇧⌘T", "Reopen closed terminal"),
        ("⌥⌘1…⌥⌘6", "Projects, Explorer, Git, Agents, Market, Settings"), ("⇧⌘B", "Show / hide Buddy"), ("⌘B", "Toggle sidebar"), ("⌘,", "Settings"),
    ]

    // MARK: - Building blocks

    private func group<C: View>(_ title: String, @ViewBuilder _ c: () -> C) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(title.uppercased()).font(Theme.Typography.metadata).fontWeight(.semibold).foregroundStyle(Theme.textMuted)
            VStack(alignment: .leading, spacing: 14) { c() }
                .padding(14).frame(maxWidth: .infinity, alignment: .leading)
                .background(Theme.panel, in: RoundedRectangle(cornerRadius: Theme.panelRadius))
                .overlay(RoundedRectangle(cornerRadius: Theme.panelRadius).stroke(Theme.borderSubtle))
        }
    }

    private func toggle(_ title: String, _ detail: String?, _ isOn: Binding<Bool>) -> some View {
        row(title, detail) { Toggle("", isOn: isOn).labelsHidden().toggleStyle(.switch).controlSize(.small).tint(Theme.accent).clickCursor() }
    }

    private func row<T: View>(_ title: String, _ detail: String?, @ViewBuilder trailing: () -> T) -> some View {
        HStack(alignment: .center, spacing: 12) {
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(Theme.Typography.body).foregroundStyle(Theme.textPrimary)
                if let detail { Text(detail).font(Theme.Typography.metadata).foregroundStyle(Theme.textMuted).fixedSize(horizontal: false, vertical: true) }
            }
            Spacer(minLength: 12)
            trailing()
        }
    }
}
