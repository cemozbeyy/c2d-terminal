import AppKit
import C2DCore
import CoreText
import SwiftUI

/// User extensions (ADR-021 follow-up, owner 2026-12-03): one JSON manifest per item in
/// `~/Library/Application Support/C2D Terminal/extensions/`, loaded at launch and on Reload.
/// Kinds: `theme` (palette), `font` (a bundled .ttf/.otf, registered for this process only),
/// `formatter` (listed only; C2D never runs it until running user commands on save is decided, see DECISIONS).
/// Manifests are untrusted input: size-capped, hex-validated, and never allowed to shadow a built-in id.
struct ExtensionManifest: Decodable {
    enum Kind: String, Decodable { case theme, font, formatter }
    var kind: Kind
    var id: String
    var name: String
    var author: String?
    var description: String?
    var version: String?
    // theme
    var isDark: Bool?
    var palette: [String: String]?
    // font
    var family: String?
    var file: String?
    // formatter
    var command: String?
    var fileExtensions: [String]?
}

struct InstalledExtension: Identifiable {
    let manifest: ExtensionManifest
    let fileURL: URL
    var id: String { manifest.id }
}

@MainActor
@Observable
final class ExtensionStore {
    static let shared = ExtensionStore()
    private(set) var items: [InstalledExtension] = []
    private(set) var themes: [ThemeDescriptor] = []
    /// One line per manifest that was skipped, shown in the Marketplace.
    private(set) var problems: [String] = []
    @ObservationIgnored private var registeredFonts: Set<URL> = []

    static var directory: URL? { try? JSONDocumentStore.applicationSupport(subdirectory: "extensions").directory }

    private init() { reload() }

    func reload() {
        var items: [InstalledExtension] = [], themes: [ThemeDescriptor] = [], problems: [String] = []
        guard let dir = Self.directory else { self.problems = ["Extensions folder unavailable."]; return }
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let files = ((try? FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil)) ?? [])
            .filter { $0.pathExtension.lowercased() == "json" }.sorted { $0.lastPathComponent < $1.lastPathComponent }
        let builtIn = Set(ThemeManager.builtIns.map(\.id))
        var seen = Set<String>()
        for url in files {
            let name = url.lastPathComponent
            guard let data = try? Data(contentsOf: url), data.count <= 64 * 1024 else { problems.append("\(name): unreadable or over 64 KB"); continue }
            let m: ExtensionManifest
            do { m = try JSONDecoder().decode(ExtensionManifest.self, from: data) } catch { problems.append("\(name): not a valid manifest (\(Self.short(error)))"); continue }
            guard !m.id.isEmpty, m.id.count <= 64, !builtIn.contains(m.id), seen.insert(m.id).inserted else { problems.append("\(name): id '\(m.id)' is empty, too long, built-in, or a duplicate"); continue }
            switch m.kind {
            case .theme:
                switch Self.theme(from: m) {
                case .success(let t): themes.append(t)
                case .failure(let why): problems.append("\(name): \(why)"); continue
                }
            case .font:
                guard let file = m.file, !file.contains("/"), ["ttf", "otf"].contains((file as NSString).pathExtension.lowercased()) else {
                    problems.append("\(name): font needs \"file\": a .ttf/.otf next to the manifest"); continue
                }
                let fontURL = dir.appendingPathComponent(file)
                if !registeredFonts.contains(fontURL) {
                    var err: Unmanaged<CFError>?
                    guard CTFontManagerRegisterFontsForURL(fontURL as CFURL, .process, &err) else {
                        problems.append("\(name): could not load \(file)"); continue
                    }
                    registeredFonts.insert(fontURL)
                }
                let family = m.family ?? m.name
                guard let f = NSFontManager.shared.font(withFamily: family, traits: [], weight: 5, size: 12), f.isFixedPitch else {
                    problems.append("\(name): family '\(family)' not found in \(file), or not fixed-pitch"); continue
                }
            case .formatter:
                guard let c = m.command, !c.isEmpty else { problems.append("\(name): formatter needs \"command\""); continue }
            }
            items.append(InstalledExtension(manifest: m, fileURL: url))
        }
        self.items = items; self.themes = themes; self.problems = problems
        ThemeManager.shared.userThemes = themes
        debugTrace("extensions: loaded \(items.count) (\(themes.count) themes), problems=\(problems)")
    }

    /// Copies picked manifests (and, for fonts, picked font files) into the folder, then reloads.
    func importWithPanel() {
        let panel = NSOpenPanel()
        panel.allowsMultipleSelection = true
        panel.allowedContentTypes = [.json, .font]
        panel.message = "Choose C2D extension manifests (.json) and any font files they name."
        guard panel.runModal() == .OK, let dir = Self.directory else { return }
        for url in panel.urls {
            let dest = dir.appendingPathComponent(url.lastPathComponent)
            if dest.standardizedFileURL.resolvingSymlinksInPath() == url.standardizedFileURL.resolvingSymlinksInPath() { continue }   // already here: never delete it
            try? FileManager.default.removeItem(at: dest)
            try? FileManager.default.copyItem(at: url, to: dest)
        }
        reload()
    }

    func remove(_ item: InstalledExtension) {
        try? FileManager.default.trashItem(at: item.fileURL, resultingItemURL: nil)
        reload()
    }

    func openFolder() { if let d = Self.directory { NSWorkspace.shared.open(d) } }

    /// Writes a commented example theme the user can copy and edit.
    func writeExample() {
        guard let dir = Self.directory else { return }
        let url = dir.appendingPathComponent("example-theme.json.sample")
        let sample = """
        {
          "kind": "theme", "id": "my-theme", "name": "My Theme", "author": "you", "isDark": true,
          "description": "Rename this file to .json to load it. Missing colours fall back to Midnight Violet.",
          "palette": {
            "window": "#0C0E14", "rail": "#0F121A", "panel": "#151925", "panelHeader": "#1A1F2E", "elevated": "#1F2436",
            "terminalBackground": "#0B0E16", "field": "#11141D", "borderSubtle": "#262B3B", "borderStrong": "#343A4F",
            "textPrimary": "#E8EAF1", "textSecondary": "#A3A8B8", "textMuted": "#6B7186",
            "accent": "#FF6B9A", "accentSoft": "#3A1F2C", "success": "#3DD68C", "warning": "#F5B84B", "error": "#F26B6B", "info": "#5DA9F6"
          }
        }
        """
        try? sample.write(to: url, atomically: true, encoding: .utf8)
        NSWorkspace.shared.activateFileViewerSelecting([url])
    }

    // MARK: - Parsing

    static func theme(from m: ExtensionManifest) -> Result<ThemeDescriptor, ThemeError> {
        let raw = m.palette ?? [:]
        var colors: [String: Color] = [:]
        for (key, hex) in raw {
            guard ThemeError.keys.contains(key) else { return .failure(.init("unknown palette key '\(key)'")) }
            guard let v = parseHex(hex) else { return .failure(.init("'\(key)' is not a #RRGGBB colour")) }
            colors[key] = Color(nsColor: NSColor(hex: v))
        }
        guard colors["accent"] != nil else { return .failure(.init("palette needs at least \"accent\"")) }
        let dark = m.isDark ?? true
        let base = (dark ? ThemeDescriptor.midnight : .daylight).palette
        func c(_ k: String, _ d: Color) -> Color { colors[k] ?? d }
        let p = ThemePalette(
            window: c("window", base.window), rail: c("rail", base.rail), panel: c("panel", base.panel), panelHeader: c("panelHeader", base.panelHeader),
            elevated: c("elevated", base.elevated), terminalBackground: c("terminalBackground", base.terminalBackground), field: c("field", base.field),
            borderSubtle: c("borderSubtle", base.borderSubtle), borderStrong: c("borderStrong", base.borderStrong),
            textPrimary: c("textPrimary", base.textPrimary), textSecondary: c("textSecondary", base.textSecondary), textMuted: c("textMuted", base.textMuted),
            accent: c("accent", base.accent), accentSoft: c("accentSoft", base.accentSoft), success: c("success", base.success),
            warning: c("warning", base.warning), error: c("error", base.error), info: c("info", base.info))
        // A user theme must stay readable, or it could hide the way back to Settings (ADR-021's check, minimum form).
        if contrast(p.textPrimary, p.panel) < 4.5 { return .failure(.init("text on panel is unreadable (contrast below 4.5:1)")) }
        if contrast(p.accent, p.panel) < 3 { return .failure(.init("accent on panel is too faint (contrast below 3:1)")) }
        return .success(ThemeDescriptor(id: m.id, name: String(m.name.prefix(40)), tagline: String((m.description ?? "User theme").prefix(80)),
                                        author: String((m.author ?? "unknown").prefix(40)), palette: p, isDark: dark,
                                        syntax: dark ? .midnight : .daylight))
    }

    static func contrast(_ a: Color, _ b: Color) -> Double {
        func lum(_ c: Color) -> Double {
            let ns = NSColor(c).usingColorSpace(.sRGB) ?? .black
            func f(_ v: CGFloat) -> Double { let v = Double(v); return v <= 0.03928 ? v / 12.92 : pow((v + 0.055) / 1.055, 2.4) }
            return 0.2126 * f(ns.redComponent) + 0.7152 * f(ns.greenComponent) + 0.0722 * f(ns.blueComponent)
        }
        let la = lum(a), lb = lum(b)
        return (max(la, lb) + 0.05) / (min(la, lb) + 0.05)
    }

    static func parseHex(_ s: String) -> UInt32? {
        var h = s.trimmingCharacters(in: .whitespaces)
        if h.hasPrefix("#") { h.removeFirst() }
        guard h.count == 6, h.allSatisfy(\.isHexDigit) else { return nil }
        return UInt32(h, radix: 16)
    }

    private static func short(_ e: Error) -> String {
        if case DecodingError.keyNotFound(let k, _) = e { return "missing \"\(k.stringValue)\"" }
        if case DecodingError.dataCorrupted = e { return "malformed JSON" }
        if case DecodingError.typeMismatch(_, let c) = e { return "wrong type at \(c.codingPath.map(\.stringValue).joined(separator: "."))" }
        return "\(e)".prefix(80).description
    }
}

struct ThemeError: Error, CustomStringConvertible {
    static let keys: Set<String> = ["window", "rail", "panel", "panelHeader", "elevated", "terminalBackground", "field", "borderSubtle", "borderStrong",
                                    "textPrimary", "textSecondary", "textMuted", "accent", "accentSoft", "success", "warning", "error", "info"]
    let description: String
    init(_ d: String) { description = d }
}
