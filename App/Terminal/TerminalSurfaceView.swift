import AppKit
import SwiftTerm
import SwiftUI

/// Hosts SwiftTerm's `TerminalView` for one panel controller. The delegate is set before the
/// first real frame so the initial grid reaches the PTY (spike finding: no `sizeChanged` otherwise).
/// Editor-style line editing in the keys the shell already understands (zsh emacs keymap):
/// Option+←/→ (with or without Shift) jump words as ESC b / ESC f — SwiftTerm's own `CSI 1;3D` is
/// unbound in zsh; Cmd+Backspace clears the line (^U); Ctrl-C goes through `interrupt()` so a second
/// press at an idle prompt ends the shell. Installed as a local event monitor because SwiftTerm's
/// `keyDown` is not overridable; the monitor only acts while this view is the first responder.
@MainActor
private func handleEditingKey(_ event: NSEvent, view: TerminalView, controller: TerminalPanelController) -> Bool {
    let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
    let key = event.charactersIgnoringModifiers?.unicodeScalars.first.map { Int($0.value) }
    if flags.contains(.option), !flags.contains(.command), !flags.contains(.control) {
        if key == NSLeftArrowFunctionKey { controller.disarmInterrupt(); view.send([0x1b, UInt8(ascii: "b")]); return true }
        if key == NSRightArrowFunctionKey { controller.disarmInterrupt(); view.send([0x1b, UInt8(ascii: "f")]); return true }
        // Option is not Meta (so Option+Q types "@" on a Turkish layout); keep Option+Backspace as delete-word (ESC DEL).
        if key == 0x7f { controller.disarmInterrupt(); view.send([0x1b, 0x7f]); return true }
    }
    if flags == .command, key == 0x7f { controller.disarmInterrupt(); view.send([0x15]); return true }
    if flags == .control, event.charactersIgnoringModifiers == "c", controller.interrupt() { return true }
    controller.disarmInterrupt()
    return false
}

/// SwiftTerm's `TerminalView` does not take keyboard focus when clicked (its `mouseDown` never calls
/// `makeFirstResponder`, unlike the editor's text view), so a freshly shown terminal could not be
/// typed into until something else happened to focus it. Grabbing focus on click fixes that. (`keyDown`
/// is not `open`, so the editing shortcuts stay in the local monitor; `mouseDown` is.)
final class FocusableTerminalView: TerminalView {
    /// Dropping files from Finder types their shell-escaped paths, space-separated, like iTerm.
    override init(frame: CGRect, font: NSFont?, options: TerminalOptions) {
        super.init(frame: frame, font: font, options: options)
        registerForDraggedTypes([.fileURL])
    }
    required init?(coder: NSCoder) { super.init(coder: coder) }

    override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation {
        sender.draggingPasteboard.canReadObject(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) ? .copy : []
    }

    override func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
        guard let urls = sender.draggingPasteboard.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL],
              !urls.isEmpty else { return false }
        send(txt: urls.map { Self.shellEscaped($0.path) }.joined(separator: " ") + " ")
        window?.makeFirstResponder(self)
        return true
    }

    /// Backslash-escapes shell metacharacters (iTerm style), so `My File (1).png` arrives as `My\ File\ \(1\).png`.
    static func shellEscaped(_ path: String) -> String {
        let special = Set(" \t\\'\"`$&|;<>()[]{}*?!#~^=%,")
        return path.reduce(into: "") { out, ch in if special.contains(ch) { out.append("\\") }; out.append(ch) }
    }

    override func mouseDown(with event: NSEvent) {
        if window?.firstResponder !== self { window?.makeFirstResponder(self) }
        super.mouseDown(with: event)
    }

    /// During a live window drag SwiftTerm 1.99 queues each size for its render loop instead of resizing the
    /// grid synchronously (`queueSizeChange`), and nothing reconciles at the end of the drag. Re-applying the
    /// final frame once the drag is over takes the synchronous path (`inLiveResize` is false now), so the grid
    /// — and through `sizeChanged`, the PTY — always ends at the settled size. A no-op when already consistent.
    #if DEBUG
    /// `-c2dResizeCheck` moves the window programmatically, which never sets `inLiveResize`; this flag makes the
    /// view take SwiftTerm's live-drag path (queued size changes) so the check covers what a pointer drag does.
    var simulatedLiveResize = false
    override var inLiveResize: Bool { simulatedLiveResize || super.inLiveResize }
    #endif

    override func viewDidEndLiveResize() {
        super.viewDidEndLiveResize()
        DispatchQueue.main.async { [weak self] in
            guard let self, !self.inLiveResize else { return }
            self.setFrameSize(self.frame.size)
            debugTrace("live resize ended: view=\(Int(self.frame.width))x\(Int(self.frame.height)) container=\(Int(self.superview?.frame.width ?? 0))x\(Int(self.superview?.frame.height ?? 0))")
        }
    }
}

struct TerminalSurfaceView: NSViewRepresentable {
    let controller: TerminalPanelController
    /// Settings → Terminal. Changing either re-runs `updateNSView`, which re-applies font and colours live.
    @AppStorage(TerminalAppearance.fontKey) private var fontFamily = ""
    @AppStorage(TerminalAppearance.sizeKey) private var fontSize = TerminalAppearance.defaultSize

    /// Scrollback lines kept per terminal. SwiftTerm's default is 500, which loses a build log; 10 000
    /// is the bound (Bible Part 4 §5.4). Memory stays bounded by this cap — see `docs/PERFORMANCE.md`.
    static let scrollbackLines = 10_000

    /// Debug builds may override the cap (`-c2dScrollbackLines <n>`) so the runtime check can prove the
    /// probe fails at SwiftTerm's default and passes at ours. Release always uses `scrollbackLines`.
    static var effectiveScrollbackLines: Int {
        #if DEBUG
        let override = UserDefaults.standard.integer(forKey: "c2dScrollbackLines")
        if override > 0 { return override }
        #endif
        let chosen = UserDefaults.standard.integer(forKey: "terminalScrollback")   // Settings → Terminal; new terminals only
        return chosen > 0 ? min(chosen, 100_000) : scrollbackLines
    }

    /// SwiftUI owns this throwaway container; the panel-owned `TerminalView` is moved into it as a
    /// subview and survives tab switches, so its scrollback and current screen are never lost (and the
    /// terminal is never blanked when a sibling tab is closed). Returning a cached NSView straight from
    /// `makeNSView` is unsafe; re-parenting a persistent subview between fresh containers is the robust
    /// way to keep an AppKit view alive across SwiftUI view-identity changes.
    /// The terminal always fills its container: `layout()` re-applies `bounds` on every AppKit layout pass, so
    /// the frame can never lag behind a window or divider drag or a re-parenting into a container that had no
    /// size yet. Autoresizing masks alone left the hosted view at a stale width (owner report 2026-10-23: text
    /// cut off at the width of an earlier, narrower pane after the window grew back).
    final class Container: NSView {
        override func layout() {
            super.layout()
            for v in subviews where v.frame != bounds { v.frame = bounds }
        }
    }

    func makeNSView(context: Context) -> NSView {
        let container = Container()
        let term = controller.hostedView ?? makeTerminal()
        TerminalAppearance.apply(to: term, family: fontFamily, size: fontSize)   // a re-parented terminal may have missed a change
        term.frame = container.bounds
        if term.superview !== container { term.removeFromSuperview(); container.addSubview(term) }
        container.needsLayout = true
        DispatchQueue.main.async { [weak term] in
            guard let term, let window = term.window, window.isKeyWindow else { return }
            if !(window.firstResponder is NSText || window.firstResponder is TerminalView) {
                window.makeFirstResponder(term)
            }
        }
        return container
    }

    private func makeTerminal() -> FocusableTerminalView {
        // `cols`/`rows` in the options are recomputed from the frame; only `scrollback` matters here.
        let fresh = FocusableTerminalView(frame: NSRect(x: 0, y: 0, width: 10, height: 10), font: nil,
                                          options: TerminalOptions(scrollback: Self.effectiveScrollbackLines))
        fresh.terminalDelegate = controller
        // SwiftTerm defaults Option to Meta, which turns Option+Q / Option+7 (Turkish "@" / "|") into ESC sequences.
        fresh.optionAsMetaKey = false
        let controller = controller
        controller.keyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak fresh] event in
            guard let fresh, event.window?.firstResponder === fresh else { return event }
            return handleEditingKey(event, view: fresh, controller: controller) ? nil : event
        }
        TerminalAppearance.apply(to: fresh, family: fontFamily, size: fontSize)
        // Cmd-click opens detected file paths and URLs (Bible Part 5 §7.3). Detection runs on hover/click,
        // never on the output stream, so it adds no cost to rendering.
        fresh.linkReporting = .implicit
        fresh.linkHighlightMode = .hoverWithModifier
        controller.hostedView = fresh
        controller.attach(fresh)
        return fresh
    }

    func updateNSView(_ nsView: NSView, context: Context) {
        _ = ThemeManager.shared.selectedID   // observed: a theme switch re-runs this
        if let term = nsView.subviews.first as? TerminalView { TerminalAppearance.apply(to: term, family: fontFamily, size: fontSize) }
    }

    static func dismantleNSView(_ container: NSView, coordinator: ()) {
        // Tab switch: lift the persistent terminal out of the dying container so it survives for the
        // next tab (the controller still owns it). It is released in `detach()` when the panel closes.
        container.subviews.compactMap { $0 as? TerminalView }.forEach { $0.removeFromSuperview() }
    }
}

/// Terminal font and colours from Settings and the active theme. Only fixed-pitch fonts are accepted; anything
/// else (or a font that is not installed) falls back to the system monospaced font.
enum TerminalAppearance {
    static let fontKey = "terminalFontFamily", sizeKey = "terminalFontSize"
    static let defaultSize = 12.5

    static func font(family: String, size: Double) -> NSFont {
        let size = CGFloat(min(max(size, 8), 32))
        if !family.isEmpty, let f = NSFontManager.shared.font(withFamily: family, traits: [], weight: 5, size: size), f.isFixedPitch { return f }
        return NSFont.monospacedSystemFont(ofSize: size, weight: .regular)
    }

    /// Fixed-pitch families installed on this Mac (and registered by extensions), sorted.
    static func monospacedFamilies() -> [String] {
        let names = NSFontManager.shared.availableFontNames(with: .fixedPitchFontMask) ?? []
        return Array(Set(names.compactMap { NSFont(name: $0, size: 12)?.familyName }.filter { !$0.hasPrefix(".") })).sorted()
    }

    @MainActor static func apply(to term: TerminalView, family: String, size: Double) {
        let theme = ThemeManager.shared.selected
        let font = font(family: family, size: size)
        if term.font != font { term.font = font }
        // The terminal stays dark in light themes (Daylight's terminalBackground is dark), so its text stays light there.
        let bg = NSColor(theme.palette.terminalBackground)
        let fg = theme.isDark ? NSColor(theme.palette.textPrimary) : NSColor(hex: 0xE8EAF1)
        if term.nativeBackgroundColor != bg { term.nativeBackgroundColor = bg }
        if term.nativeForegroundColor != fg { term.nativeForegroundColor = fg }
        term.caretColor = NSColor(theme.palette.accent)
    }
}
