import SwiftUI

/// Marketplace: built-in themes plus the user's own extensions (themes, fonts, formatters) from a local
/// folder (ADR-021 follow-up). No online catalog: sharing an item means sharing its manifest file.
struct MarketplaceView: View {
    @State private var manager = ThemeManager.shared
    @State private var store = ExtensionStore.shared
    @AppStorage(TerminalAppearance.fontKey) private var terminalFont = ""
    @State private var category: Category = .themes

    enum Category: String, CaseIterable { case themes = "Themes", fonts = "Fonts", formatters = "Formatters" }

    private let columns = [GridItem(.adaptive(minimum: 260, maximum: 360), spacing: 16)]

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                HStack(alignment: .top) {
                    VStack(alignment: .leading, spacing: 4) {
                        Text("Marketplace").font(.title2).bold()
                        Text("Built-in themes, plus anything you add: drop a manifest into the extensions folder or import one.")
                            .font(Theme.Typography.caption).foregroundStyle(Theme.textSecondary)
                    }
                    Spacer()
                    Button { store.importWithPanel() } label: { Label("Import…", systemImage: "square.and.arrow.down") }
                        .buttonStyle(.clickProminent).controlSize(.small)
                    Menu {
                        Button("Open Extensions Folder") { store.openFolder() }
                        Button("Reload Extensions") { store.reload() }
                        Divider()
                        Button("Create Example Theme File") { store.writeExample() }
                    } label: { Image(systemName: "ellipsis.circle") }
                        .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize().clickCursor()
                }
                Picker("", selection: $category) { ForEach(Category.allCases, id: \.self) { Text($0.rawValue) } }
                    .pickerStyle(.segmented).labelsHidden().fixedSize().clickCursor()

                if !store.problems.isEmpty {
                    VStack(alignment: .leading, spacing: 3) {
                        Label("Some extensions were skipped", systemImage: "exclamationmark.triangle").font(Theme.Typography.caption).fontWeight(.semibold).foregroundStyle(Theme.warning)
                        ForEach(store.problems, id: \.self) { Text($0).font(Theme.Typography.metadata).foregroundStyle(Theme.textSecondary).textSelection(.enabled) }
                    }
                    .padding(10).frame(maxWidth: .infinity, alignment: .leading)
                    .background(Theme.warning.opacity(0.10), in: RoundedRectangle(cornerRadius: Theme.controlRadius))
                }

                switch category {
                case .themes:
                    LazyVGrid(columns: columns, alignment: .leading, spacing: 16) {
                        ForEach(manager.themes) { theme in
                            ThemeCard(theme: theme, isActive: theme.id == manager.selected.id,
                                      userItem: store.items.first { $0.id == theme.id }, onRemove: { store.remove($0) }) { manager.apply(theme.id) }
                        }
                    }
                case .fonts:
                    let fonts = store.items.filter { $0.manifest.kind == .font }
                    ItemList(empty: "No fonts added yet. A font item is a manifest {\"kind\":\"font\", \"id\", \"name\", \"family\", \"file\":\"MyMono.ttf\"} next to its .ttf/.otf. Installed Mac fonts are already in Settings → Terminal.") {
                        ForEach(fonts) { item in
                            let family = item.manifest.family ?? item.manifest.name
                            ItemRow(item: item, detail: "Family \(family)", onRemove: { store.remove(item) }) {
                                if terminalFont == family {
                                    Label("In use", systemImage: "checkmark.circle.fill").font(Theme.Typography.caption).foregroundStyle(Theme.success)
                                } else {
                                    Button("Use in Terminal") { terminalFont = family }.buttonStyle(.clickProminent).controlSize(.small)
                                }
                            }
                        }
                    }
                case .formatters:
                    let formatters = store.items.filter { $0.manifest.kind == .formatter }
                    ItemList(empty: "No formatters added yet. A formatter item is a manifest {\"kind\":\"formatter\", \"id\", \"name\", \"command\":\"prettier --write\", \"fileExtensions\":[\"js\",\"ts\"]}.") {
                        ForEach(formatters) { item in
                            ItemRow(item: item, detail: "\(item.manifest.command ?? "") · \((item.manifest.fileExtensions ?? []).map { "." + $0 }.joined(separator: " "))", onRemove: { store.remove(item) }) {
                                Text("Not run yet").font(Theme.Typography.caption).foregroundStyle(Theme.textMuted)
                                    .help("C2D lists formatters but does not run them on save yet: running a command from a shared file needs a decision first.")
                            }
                        }
                    }
                }
            }
            .padding(20)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }
}

private struct ItemList<Content: View>: View {
    let empty: String
    @ViewBuilder let content: Content
    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            content
            Text(empty).font(Theme.Typography.caption).foregroundStyle(Theme.textMuted).fixedSize(horizontal: false, vertical: true)
        }
    }
}

private struct ItemRow<Trailing: View>: View {
    let item: InstalledExtension
    let detail: String
    let onRemove: () -> Void
    @ViewBuilder let trailing: Trailing
    var body: some View {
        HStack {
            VStack(alignment: .leading, spacing: 2) {
                Text(item.manifest.name).font(Theme.Typography.body).fontWeight(.semibold).foregroundStyle(Theme.textPrimary)
                Text(detail).font(Theme.Typography.metadata).foregroundStyle(Theme.textSecondary).lineLimit(1)
                Text("by \(item.manifest.author ?? "unknown")\(item.manifest.version.map { " · v\($0)" } ?? "")").font(Theme.Typography.micro).foregroundStyle(Theme.textMuted)
            }
            Spacer()
            trailing
            Button { onRemove() } label: { Image(systemName: "trash") }.buttonStyle(.clickPlain).help("Move this item's manifest to the Trash")
        }
        .padding(12)
        .background(Theme.panel, in: RoundedRectangle(cornerRadius: Theme.panelRadius))
        .overlay(RoundedRectangle(cornerRadius: Theme.panelRadius).stroke(Theme.borderSubtle))
    }
}

private struct ThemeCard: View {
    let theme: ThemeDescriptor
    let isActive: Bool
    var userItem: InstalledExtension? = nil
    var onRemove: (InstalledExtension) -> Void = { _ in }
    let apply: () -> Void

    var body: some View {
        let p = theme.palette
        VStack(alignment: .leading, spacing: 10) {
            // A little live preview of the theme's own surfaces/accent.
            ZStack(alignment: .bottomLeading) {
                RoundedRectangle(cornerRadius: 8).fill(p.window)
                VStack(alignment: .leading, spacing: 5) {
                    HStack(spacing: 5) {
                        Circle().fill(p.accent).frame(width: 9, height: 9)
                        RoundedRectangle(cornerRadius: 3).fill(p.panel).frame(width: 70, height: 9)
                        Spacer()
                    }
                    RoundedRectangle(cornerRadius: 4).fill(p.panelHeader).frame(height: 10)
                    HStack(spacing: 4) {
                        ForEach([p.success, p.warning, p.error, p.info], id: \.self) { Circle().fill($0).frame(width: 7, height: 7) }
                        Spacer()
                        RoundedRectangle(cornerRadius: 3).fill(p.accentSoft).frame(width: 36, height: 8)
                    }
                    Text("Aa").font(Theme.Typography.caption).foregroundStyle(p.textPrimary)
                }
                .padding(10)
            }
            .frame(height: 96)
            .overlay(RoundedRectangle(cornerRadius: 8).stroke(Theme.borderSubtle))

            HStack {
                VStack(alignment: .leading, spacing: 1) {
                    Text(theme.name).font(Theme.Typography.body).fontWeight(.semibold).foregroundStyle(Theme.textPrimary)
                    Text(theme.tagline).font(Theme.Typography.metadata).foregroundStyle(Theme.textSecondary).lineLimit(1)
                }
                Spacer()
                if isActive {
                    Label("Active", systemImage: "checkmark.circle.fill").font(Theme.Typography.caption).foregroundStyle(Theme.success).labelStyle(.titleAndIcon)
                } else {
                    Button("Apply", action: apply).buttonStyle(.clickProminent).controlSize(.small).clickCursor()
                }
            }
            HStack {
                Text("by \(theme.author)\(userItem != nil ? " · your extension" : "")").font(Theme.Typography.micro).foregroundStyle(Theme.textMuted)
                Spacer()
                if let userItem {
                    Button { onRemove(userItem) } label: { Image(systemName: "trash").font(Theme.Typography.micro) }
                        .buttonStyle(.clickPlain).help("Move this theme's manifest to the Trash")
                }
            }
        }
        .padding(12)
        .background(Theme.panel, in: RoundedRectangle(cornerRadius: Theme.panelRadius))
        .overlay(RoundedRectangle(cornerRadius: Theme.panelRadius).stroke(isActive ? Theme.accent : Theme.borderSubtle, lineWidth: isActive ? 1.5 : 1))
    }
}
