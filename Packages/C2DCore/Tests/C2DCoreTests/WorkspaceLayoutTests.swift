import Foundation
import Testing
@testable import C2DCore

private func twoGroups() -> (WorkspaceLayout, Panel, Panel, NodeID, NodeID) {
    let a = Panel(kind: .editor, title: "A"), b = Panel(kind: .terminal, title: "B")
    let ga = NodeID("ga"), gb = NodeID("gb")
    let root = LayoutNode.split(id: NodeID("root"), orientation: .horizontal,
                                children: [.group(id: ga, panels: [a.id], active: a.id), .group(id: gb, panels: [b.id], active: b.id)],
                                weights: [0.6, 0.4])
    return (WorkspaceLayout(name: "t", root: root, panels: [a, b]), a, b, ga, gb)
}

@Suite struct WorkspaceLayoutTests {

    @Test func identityIsStableAcrossMoves() throws {
        var (layout, a, b, ga, gb) = twoGroups()
        try layout.move(a.id, toGroup: gb)
        #expect(layout.group(containing: a.id) == gb)
        #expect(layout.panels[a.id]?.title == "A")
        #expect(layout.visiblePanelIDs == [b.id, a.id])
        #expect(layout.activePanel(in: gb) == a.id)
        #expect(!layout.groupIDs.contains(ga), "emptied group is pruned and the split collapses")
        if case .group = layout.root {} else { Issue.record("root should collapse to the remaining group") }
    }

    @Test func addBesideSplitsAndReusesMatchingOrientation() throws {
        var (layout, _, _, ga, _) = twoGroups()
        let c = Panel(kind: .tasks)
        try layout.add(c, beside: ga, edge: .left)
        guard case .split(_, let o, let children, let weights) = layout.root else { Issue.record("no split"); return }
        #expect(o == .horizontal)
        #expect(children.count == 3, "same orientation: inserted into the existing split")
        #expect(abs(weights.reduce(0, +) - 1.0) < 1e-9)
        #expect(children.first?.panelIDs == [c.id])

        let d = Panel(kind: .gitChanges)
        try layout.add(d, beside: ga, edge: .bottom)
        guard case .split(_, _, let children2, _) = layout.root, case .split(_, let o2, let nested, _) = children2[1] else { Issue.record("no nested split"); return }
        #expect(o2 == .vertical)
        #expect(nested.last?.panelIDs == [d.id])
    }

    // The drag-to-dock operation the canvas drop handlers call: move(_:beside:edge:). add(beside:)
    // is covered above; this moves an *existing* panel out of its group into a new docked split.

    @Test func moveBesideDocksExistingPanelAndPrunesSource() throws {
        var (layout, a, b, ga, _) = twoGroups()
        try layout.move(b.id, beside: ga, edge: .bottom)   // dock B below A's group
        // gb emptied → pruned; the root is now a vertical split of A's group over B's new group.
        guard case .split(_, let o, let children, _) = layout.root else { Issue.record("expected a split root"); return }
        #expect(o == .vertical)
        #expect(children.count == 2 && children[0].panelIDs == [a.id] && children[1].panelIDs == [b.id])
        #expect(layout.group(containing: b.id) != nil && layout.group(containing: b.id) != ga)
        #expect(layout.panels.count == 2, "docking moves, never drops or duplicates a panel")
        #expect(layout.activePanel(in: layout.group(containing: b.id)!) == b.id)
    }

    @Test func moveBesideTopInsertsBeforeTarget() throws {
        var (layout, a, b, ga, _) = twoGroups()
        try layout.move(b.id, beside: ga, edge: .top)   // B's new group goes *before* A's
        guard case .split(_, let o, let children, _) = layout.root else { Issue.record("expected split"); return }
        #expect(o == .vertical)
        #expect(children.first?.panelIDs == [b.id] && children.last?.panelIDs == [a.id])
    }

    @Test func moveBesideFromMultiPanelGroupKeepsSiblings() throws {
        var (layout, a, b, ga, gb) = twoGroups()
        let c = Panel(kind: .tasks, title: "C")
        try layout.add(c, to: ga)                       // ga = [A, C]
        try layout.move(c.id, beside: gb, edge: .right) // dock C to the right of B's group
        #expect(layout.group(containing: a.id) == ga, "the sibling A stays in its group")
        #expect(WorkspaceLayout.node(ga, in: layout.root)?.panelIDs == [a.id])
        #expect(layout.group(containing: c.id) != ga && layout.group(containing: c.id) != gb)
        #expect(layout.panels.count == 3)
    }

    @Test func moveBesideLonePanelIntoItsOwnGroupIsANoOp() throws {
        var (layout, a, _, ga, _) = twoGroups()
        let before = layout.root
        try layout.move(a.id, beside: ga, edge: .left)   // A is alone in ga → nothing should change
        #expect(layout.root == before, "no empty split created, no panel lost")
        #expect(layout.group(containing: a.id) == ga)
    }

    @Test func hideRestoreCloseAreDistinct() throws {
        var (layout, a, b, ga, gb) = twoGroups()
        try layout.hide(a.id)
        #expect(layout.hidden == [a.id])
        #expect(layout.panels[a.id] != nil, "hidden keeps identity")
        #expect(!layout.visiblePanelIDs.contains(a.id))
        try layout.hide(a.id)   // idempotent
        #expect(layout.hidden == [a.id])

        try layout.restore(a.id, into: ga)   // ga was pruned → falls back to first group
        #expect(layout.hidden.isEmpty)
        #expect(layout.group(containing: a.id) == gb)

        try layout.close(b.id)
        #expect(layout.panels[b.id] == nil)
        #expect(layout.visiblePanelIDs == [a.id])
        #expect(throws: LayoutError.unknownPanel(b.id)) { try layout.activate(b.id) }
    }

    @Test func closingLastPanelLeavesAnEmptyRootGroup() throws {
        var (layout, a, b, _, _) = twoGroups()
        try layout.close(a.id); try layout.close(b.id)
        #expect(layout.visiblePanelIDs.isEmpty)
        #expect(layout.groupIDs.count == 1)
        let c = Panel(kind: .terminal)
        try layout.add(c, to: layout.groupIDs[0])
        #expect(layout.visiblePanelIDs == [c.id])
    }

    @Test func tabsActivatePredictablyWhenActiveCloses() throws {
        let p1 = Panel(kind: .terminal), p2 = Panel(kind: .terminal), p3 = Panel(kind: .terminal)
        let g = NodeID("g")
        var layout = WorkspaceLayout(name: "t", root: .group(id: g, panels: [p1.id, p2.id, p3.id], active: p2.id), panels: [p1, p2, p3])
        try layout.close(p2.id)
        #expect(layout.activePanel(in: g) == p1.id)
        try layout.activate(p3.id)
        #expect(layout.activePanel(in: g) == p3.id)
        try layout.move(p1.id, toGroup: g, index: 5)
        #expect(layout.visiblePanelIDs == [p3.id, p1.id])
    }

    @Test func moveWithinOwnGroupReordersInPlace() throws {
        let p = (1...3).map { Panel(kind: .terminal, title: "\($0)") }, ids = p.map(\.id)
        let g = NodeID("g")
        let start = WorkspaceLayout(name: "t", root: .group(id: g, panels: ids, active: ids[0]), panels: p)
        var right = start
        try right.move(ids[0], toGroup: g, index: 1)
        #expect(right.visiblePanelIDs == [ids[1], ids[0], ids[2]])
        var left = start
        try left.move(ids[2], toGroup: g, index: 0)
        #expect(left.visiblePanelIDs == [ids[2], ids[0], ids[1]])
        #expect(left.activePanel(in: g) == ids[2])

        var (layout, a, _, ga, _) = twoGroups()
        let before = layout
        try layout.move(a.id, toGroup: ga)
        #expect(layout == before, "a lone tab dropped on its own group must not discard the other groups")
    }

    @Test func hiddenSidebarReturnsFullHeightAtItsOldWidth() throws {
        let e = Panel(kind: .projectExplorer), t1 = Panel(kind: .terminal), t2 = Panel(kind: .terminal)
        func g(_ p: Panel) -> LayoutNode { .group(id: NodeID("g" + p.id.rawValue), panels: [p.id], active: p.id) }
        let stack = LayoutNode.split(id: NodeID("v"), orientation: .vertical, children: [g(t1), g(t2)], weights: [0.7, 0.3])
        var layout = WorkspaceLayout(name: "t", root: .split(id: NodeID("h"), orientation: .horizontal, children: [g(e), stack], weights: [0.3, 0.9]), panels: [e, t1, t2])
        try layout.hide(e.id)
        #expect(layout.root == stack, "terminals take the whole workspace")
        layout.dockSidebar(e)
        guard case .split(_, .horizontal, let c, let w) = layout.root else { Issue.record("no split"); return }
        #expect(c.count == 2 && c[0].panelIDs == [e.id] && c[1] == stack, "full height, terminals untouched")
        #expect(abs(w[0] / (w[0] + w[1]) - 0.25) < 1e-9)
        #expect(layout.hidden.isEmpty)
    }

    @Test func sidebarDocksIntoRowAndEmptyLayout() throws {
        var (row, a, b, _, _) = twoGroups()
        let e = Panel(kind: .projectExplorer)
        row.dockSidebar(e)
        guard case .split(_, _, let c, let w) = row.root else { Issue.record("no split"); return }
        #expect(c.map(\.panelIDs) == [[e.id], [a.id], [b.id]])
        #expect(abs(w[0] / w.reduce(0, +) - 0.2) < 1e-9 && abs(w[1] / w[2] - 1.5) < 1e-9)

        var only = WorkspaceLayout(name: "t", root: .group(id: NodeID("g"), panels: [e.id], active: e.id), panels: [e])
        try only.hide(e.id)
        only.dockSidebar(e)
        #expect(only.root.panelIDs == [e.id])
        if case .group = only.root {} else { Issue.record("empty group must not stay beside the sidebar") }
    }

    @Test func focusModeKeepsTreeIntact() throws {
        var (layout, a, _, ga, _) = twoGroups()
        let before = layout.root
        try layout.maximize(ga)
        #expect(layout.maximizedGroup == ga)
        #expect(layout.root == before)
        try layout.hide(a.id)
        #expect(layout.maximizedGroup == nil, "maximized group vanished → focus exits")
        layout.exitFocusMode()
        #expect(layout.maximizedGroup == nil)
    }

    @Test func weightsValidated() throws {
        var (layout, _, _, _, _) = twoGroups()
        #expect(throws: LayoutError.invalidWeights) { try layout.setWeights([0, 1], of: NodeID("root")) }
        try layout.setWeights([0.3, 0.7], of: NodeID("root"))
        guard case .split(_, _, _, let w) = layout.root else { Issue.record("no split"); return }
        #expect(w == [0.3, 0.7])
        #expect(throws: LayoutError.unknownGroup(NodeID("nope"))) { try layout.setWeights([1], of: NodeID("nope")) }
    }

    @Test func invalidOperationsDoNotMutate() throws {
        var (layout, a, _, _, _) = twoGroups()
        let before = layout
        #expect(throws: LayoutError.unknownGroup(NodeID("x"))) { try layout.add(Panel(kind: .editor), to: NodeID("x")) }
        #expect(throws: LayoutError.panelAlreadyPlaced(a.id)) { try layout.add(a, to: NodeID("gb")) }
        #expect(throws: LayoutError.unknownPanel(PanelID("ghost"))) { try layout.move(PanelID("ghost"), toGroup: NodeID("gb")) }
        #expect(layout == before)
    }

    @Test func recoveryReplacesUnavailableKindsAndPrunesDanglingReferences() throws {
        let (layout, a, b, _, _) = twoGroups()
        var bogus = layout
        bogus.root = .split(id: NodeID(), orientation: .vertical, children: [layout.root, .group(id: NodeID(), panels: [PanelID("dangling")], active: nil)], weights: [1, 1])
        bogus.panels[b.id]?.kind = PanelKind(rawValue: "hologram")
        let affected = bogus.recover(availableKinds: [.editor, .terminal])
        #expect(affected == [b.id])
        #expect(bogus.panels[b.id]?.kind == .unavailable)
        #expect(bogus.panels[b.id]?.attributes["originalKind"] == "hologram")
        #expect(Set(bogus.visiblePanelIDs) == [a.id, b.id], "slot kept, dangling reference dropped")
    }

    @Test func roundTripsThroughJSON() throws {
        var (layout, a, _, _, gb) = twoGroups()
        try layout.hide(a.id)
        try layout.maximize(gb)
        let data = try JSONEncoder().encode(layout)
        let back = try JSONDecoder().decode(WorkspaceLayout.self, from: data)
        #expect(back == layout)
        #expect(back.schemaVersion == WorkspaceLayout.currentSchemaVersion)
    }

    @Test func presetsDegradeToAvailableKinds() {
        let full = LayoutPreset.development.makeLayout(available: [.projectExplorer, .editor, .terminal, .agentSession])
        #expect(full.panels.count == 4)
        #expect(full.panels.values.map(\.kind).sorted { $0.rawValue < $1.rawValue } == [.agentSession, .editor, .projectExplorer, .terminal])
        if case .split(_, .horizontal, let cols, _) = full.root, cols.count == 3, case .split(_, .vertical, _, _) = cols[1] {} else {
            Issue.record("development preset should be explorer | editor over terminal | agent")
        }
        #expect(full.isBuiltIn)
        let partial = LayoutPreset.development.makeLayout(available: [.terminal])
        #expect(partial.panels.count == 1)
        if case .group = partial.root {} else { Issue.record("single available panel should collapse to one group") }
        let none = LayoutPreset.codeReview.makeLayout(available: [])
        #expect(none.visiblePanelIDs.isEmpty && none.groupIDs.count == 1)
        for p in LayoutPreset.allCases { #expect(!p.makeLayout(available: [.terminal, .editor]).id.isEmpty) }
    }
}

@Suite struct PersistenceTests {
    private func tempStore() throws -> JSONDocumentStore {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("c2d-tests-\(UUID().uuidString)")
        return JSONDocumentStore(directory: dir)
    }

    @Test func saveLoadDeleteAndList() throws {
        let store = try tempStore()
        defer { try? FileManager.default.removeItem(at: store.directory) }
        #expect(try store.load(WorkspaceLayout.self, named: "missing") == nil)
        let layout = LayoutPreset.terminalFocus.makeLayout(available: [.terminal])
        try store.save(layout, as: "one")
        #expect(try store.load(WorkspaceLayout.self, named: "one") == layout)
        #expect(store.list() == ["one"])
        #expect(!FileManager.default.fileExists(atPath: store.url(for: "one").appendingPathExtension("tmp").path), "temp file renamed away")
        try store.delete("one")
        #expect(store.list().isEmpty)
    }

    @Test func tornWriteCannotCorruptExistingDocument() throws {
        let store = try tempStore()
        defer { try? FileManager.default.removeItem(at: store.directory) }
        let good = LayoutPreset.terminalFocus.makeLayout(available: [.terminal])
        try store.save(good, as: "doc")
        // Simulate a crash after the temp file was partially written and before the rename.
        try Data("{\"schemaVersion\": 1, \"id\": \"half".utf8).write(to: store.url(for: "doc").appendingPathExtension("tmp"))
        #expect(try store.load(WorkspaceLayout.self, named: "doc") == good)
    }

    @Test func corruptAndNewerDocumentsFailLoudly() throws {
        let store = try tempStore()
        defer { try? FileManager.default.removeItem(at: store.directory) }
        try FileManager.default.createDirectory(at: store.directory, withIntermediateDirectories: true)
        try Data("not json".utf8).write(to: store.url(for: "bad"))
        #expect(throws: (any Error).self) { try store.load(WorkspaceLayout.self, named: "bad") }

        var future = LayoutPreset.terminalFocus.makeLayout(available: [.terminal])
        future.schemaVersion = 99
        try store.save(future, as: "global-default")
        let layouts = LayoutStore(documents: store)
        #expect(throws: LayoutStoreError.unsupportedSchema(99)) { try layouts.loadGlobalDefault() }
    }

    @Test func layoutStoreKeysProjectsByPath() throws {
        let store = try tempStore()
        defer { try? FileManager.default.removeItem(at: store.directory) }
        let layouts = LayoutStore(documents: store)
        let layout = LayoutPreset.terminalFocus.makeLayout(available: [.terminal])
        try layouts.save(layout, forProjectPath: "/tmp/proj-a/")
        #expect(try layouts.load(forProjectPath: "/tmp/proj-a") == layout, "trailing slash normalized")
        #expect(try layouts.load(forProjectPath: "/tmp/proj-b") == nil)
        #expect(try layouts.loadGlobalDefault() == nil)
    }
}

@Suite struct ProjectRegistryTests {
    private func tempDirs() throws -> (JSONDocumentStore, URL) {
        let base = FileManager.default.temporaryDirectory.appendingPathComponent("c2d-proj-\(UUID().uuidString)")
        let project = base.appendingPathComponent("MyApp")
        try FileManager.default.createDirectory(at: project, withIntermediateDirectories: true)
        return (JSONDocumentStore(directory: base.appendingPathComponent("store")), project)
    }

    @Test func openRecordsActivatesAndPersists() throws {
        let (store, dir) = try tempDirs()
        defer { try? FileManager.default.removeItem(at: store.directory.deletingLastPathComponent()) }
        var registry = try ProjectRegistry(store: store)
        let p = try registry.open(path: dir.path + "/")
        #expect(p.name == "MyApp")
        #expect(p.path == dir.standardizedFileURL.path)
        #expect(registry.activeProject == p)
        #expect(p.isAvailable)

        let reloaded = try ProjectRegistry(store: store)
        #expect(reloaded.projects.map(\.path) == [p.path])
        #expect(reloaded.activeProject?.path == p.path)
    }

    @Test func invalidPathsAreRejected() throws {
        let (store, dir) = try tempDirs()
        defer { try? FileManager.default.removeItem(at: store.directory.deletingLastPathComponent()) }
        var registry = try ProjectRegistry(store: store)
        #expect(throws: ProjectError.notADirectory("/no/such/project")) { try registry.open(path: "/no/such/project") }
        let file = dir.appendingPathComponent("f.txt"); try Data().write(to: file)
        #expect(throws: ProjectError.notADirectory(file.path)) { try registry.open(path: file.path) }
        #expect(registry.projects.isEmpty)
    }

    @Test func missingProjectIsFlaggedNotDeletedAndCanBeRelocated() throws {
        let (store, dir) = try tempDirs()
        defer { try? FileManager.default.removeItem(at: store.directory.deletingLastPathComponent()) }
        var registry = try ProjectRegistry(store: store)
        let p = try registry.open(path: dir.path)
        let moved = dir.deletingLastPathComponent().appendingPathComponent("MyAppMoved")
        try FileManager.default.moveItem(at: dir, to: moved)
        #expect(!registry.projects[0].isAvailable)
        let r = try registry.relocate(p, to: moved.path)
        #expect(r.isAvailable && r.name == "MyAppMoved")
        #expect(registry.projects.count == 1)
        try registry.remove(r)
        #expect(registry.projects.isEmpty && registry.activeProject == nil)
        #expect(FileManager.default.fileExists(atPath: moved.path), "removing an entry never deletes the directory")
    }

    @Test func pinnedProjectsSortFirstThenMostRecent() throws {
        let (store, dir) = try tempDirs()
        defer { try? FileManager.default.removeItem(at: store.directory.deletingLastPathComponent()) }
        let second = dir.deletingLastPathComponent().appendingPathComponent("Second")
        try FileManager.default.createDirectory(at: second, withIntermediateDirectories: true)
        var registry = try ProjectRegistry(store: store)
        let a = try registry.open(path: dir.path)
        let b = try registry.open(path: second.path)
        #expect(registry.projects.map(\.name) == [b.name, a.name])
        try registry.setPinned(true, a)
        #expect(registry.projects.map(\.name) == [a.name, b.name])
    }
}

@Suite struct PaneTreeTests {
    @Test func splitsNestAndCollapse() {
        let a = PanelID(), b = PanelID(), c = PanelID(), d = PanelID()
        var t = PaneTree.pane(a).inserting(b, beside: a, down: false)            // a | b
        #expect(t == .split(down: false, [.pane(a), .pane(b)]))
        t = t.inserting(c, beside: a, down: false)                               // same direction joins the row
        #expect(t == .split(down: false, [.pane(a), .pane(c), .pane(b)]))
        t = t.inserting(d, beside: b, down: true)                                // b splits down → nested column
        #expect(t == .split(down: false, [.pane(a), .pane(c), .split(down: true, [.pane(b), .pane(d)])]))
        #expect(t.panes == [a, c, b, d])
        t = t.removing(b)!                                                       // one-child split collapses
        #expect(t == .split(down: false, [.pane(a), .pane(c), .pane(d)]))
        #expect(PaneTree.pane(a).removing(a) == nil)
    }

    @Test func dragMovesAndSwapsPanes() {
        let a = PanelID(), b = PanelID(), c = PanelID()
        let row = PaneTree.split(down: false, [.pane(a), .pane(b), .pane(c)])        // a | b | c
        #expect(row.moving(c, to: .left, of: a) == .split(down: false, [.pane(c), .pane(a), .pane(b)]))
        #expect(row.moving(a, to: .right, of: c) == .split(down: false, [.pane(b), .pane(c), .pane(a)]))
        // Dropping on the top edge nests a column where the target was.
        #expect(row.moving(c, to: .top, of: b) == .split(down: false, [.pane(a), .split(down: true, [.pane(c), .pane(b)])]))
        #expect(row.moving(a, to: .bottom, of: b) == .split(down: false, [.split(down: true, [.pane(b), .pane(a)]), .pane(c)]))
        // Two panes: moving one under the other turns the row into a column (the emptied split collapses first).
        let two = PaneTree.split(down: false, [.pane(a), .pane(b)])
        #expect(two.moving(b, to: .bottom, of: a) == .split(down: true, [.pane(a), .pane(b)]))
        #expect(row.swapping(a, c) == .split(down: false, [.pane(c), .pane(b), .pane(a)]))
        // No-ops: onto itself, unknown ids.
        #expect(row.moving(a, to: .left, of: a) == row)
        #expect(row.moving(PanelID(), to: .left, of: a) == row)
        #expect(row.swapping(a, PanelID()) == row)
        #expect(Set(row.moving(b, to: .top, of: a).panes) == Set([a, b, c]), "a move never loses or duplicates a pane")
    }
}
