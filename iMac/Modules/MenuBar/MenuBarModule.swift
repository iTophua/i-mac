import AppKit
import Carbon.HIToolbox
import SwiftUI

/// 引擎诊断日志（/tmp/imac_menubar_dbg.log）
func mbLog(_ message: String) {
    let line = "\(Date().timeIntervalSince1970)] \(message)\n"
    let url = URL(fileURLWithPath: "/tmp/imac_menubar_dbg.log")
    if let handle = try? FileHandle(forWritingTo: url) {
        defer { try? handle.close() }
        _ = try? handle.seekToEnd()
        if let data = line.data(using: .utf8) { try? handle.write(contentsOf: data) }
    } else {
        try? line.data(using: .utf8)?.write(to: url)
    }
}

/// 菜单栏管理模块（macOS 27+ 内嵌引擎，原三段式体验）：
/// 显示/隐藏/始终隐藏三段（设置页分配），菜单栏控制图标点击展开/收起
/// 隐藏段（⌥H 同效），断言进程持有（退出/崩溃自动复原）。
@MainActor
final class MenuBarModule: NSObject, AppModule {
    static let shared = MenuBarModule()

    let id = "menubar"
    let displayName = "菜单栏管理"
    let symbolName = "sidebar.leading"

    private var hotkeyID: UInt32?

    private override init() {
        super.init()
    }

    private var engine: MenuBarEngine { MenuBarEngine.shared }

    // MARK: - 生命周期

    func activate() {
        hotkeyID = HotkeyCenter.shared.register(
            HotkeyCenter.resolveCombo(key: "menubar.toggleHidden", default: KeyCombo(keyCode: VK.h, modifiers: [.option]))
        ) { [weak self] in
            self?.engine.toggleHiddenSection()
        }

        CommandRegistry.shared.register(
            CommandRegistry.Command(
                id: "menubar.toggleHidden",
                title: "展开/收起隐藏的菜单栏图标",
                subtitle: "菜单栏管理模块 · ⌥H",
                symbolName: "sidebar.leading",
                keywords: ["menubar", "菜单栏", "hide", "隐藏", "图标"]
            ) { [weak self] in
                self?.engine.toggleHiddenSection()
            }
        )

        engine.start()
    }

    func deactivate() {
        if let hotkeyID {
            HotkeyCenter.shared.unregister(hotkeyID)
        }
        hotkeyID = nil
        CommandRegistry.shared.unregister(id: "menubar.toggleHidden")
        engine.stop()
    }

    // MARK: - 菜单

    func menuItems() -> [NSMenuItem] {
        guard engine.isAvailable else {
            return [NSMenuItem(title: "菜单栏隐藏需要 macOS 27", action: nil, keyEquivalent: "")]
        }
        var items: [NSMenuItem] = []
        if engine.hasHiddenItems {
            let reveal = NSMenuItem(
                title: engine.revealTier == 2 ? "恢复我的布局" : "显示全部图标",
                action: #selector(revealAllFromMenu),
                keyEquivalent: ""
            )
            reveal.target = self
            items.append(reveal)
        }
        let settings = NSMenuItem(
            title: "菜单栏设置…", action: #selector(openSettings), keyEquivalent: ""
        )
        settings.target = self
        if !items.isEmpty {
            items.append(NSMenuItem.separator())
        }
        items.append(settings)
        return items
    }

    @objc private func revealAllFromMenu() { engine.toggleRevealAll() }

    @objc private func openSettings() {
        SettingsWindowController.shared.showWindow()
        NotificationCenter.default.post(name: .iMacOpenModuleSettings, object: id)
    }

    var settingsView: AnyView? {
        AnyView(MenuBarEngineSettingsView(engine: engine))
    }
}

// MARK: - 设置页：三段式布局分配（原版菜单栏布局页的等价交互）

private struct MenuBarEngineSettingsView: View {
    let engine: MenuBarEngine

    @State private var apps: [(bundleID: String, name: String, icon: NSImage)] = []
    @State private var hidden: Set<String> = []
    @State private var alwaysHidden: Set<String> = []
    @State private var revealTier = 0

    var body: some View {
        Form {
            if !engine.isAvailable {
                Section {
                    Label("此功能需要 macOS 27 与辅助功能授权（当前不满足）", systemImage: "exclamationmark.triangle")
                        .foregroundStyle(.orange)
                }
            } else {
                Section {
                    Toggle("悬停 « 显示隐藏图标面板", isOn: Binding(
                        get: { MenuBarHoverPanelController.shared.isEnabled },
                        set: { MenuBarHoverPanelController.shared.isEnabled = $0 }
                    ))
                    Text("点按应用循环换段：显示 → 隐藏 → 始终隐藏。菜单栏最左侧的 « 控制图标（或 ⌥H）展开/收起隐藏段；右键控制图标可「显示全部」。")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    sectionRow("显示", apps.filter { engine_section($0.bundleID) == .visible })
                    sectionRow("隐藏（点 « 展开）", apps.filter { engine_section($0.bundleID) == .hidden })
                    sectionRow("始终隐藏（仅显示全部时出现）", apps.filter { engine_section($0.bundleID) == .alwaysHidden })
                    HStack {
                        Button("刷新列表") {
                            Task {
                                await engine.refreshFromSettings()
                                reload()
                            }
                        }
                        Spacer()
                        if engine.hasHiddenItems {
                            Button(engine.revealTier == 2 ? "恢复我的布局" : "显示全部图标") {
                                engine.toggleRevealAll()
                                revealTier = engine.revealTier
                            }
                        }
                    }
                } header: {
                    Text("菜单栏布局")
                } footer: {
                    Text("新出现的应用默认在显示段。时钟、控制中心、WiFi 等系统项不受管理。不支持拖拽排序（系统限制）。")
                        .font(.caption)
                }
            }

            Section("说明") {
                Text("引擎直调 macOS 27 系统框架（评估模式断言），无外部依赖；断言随进程持有，iMac 退出或崩溃时菜单栏自动复原（布局配置保留）。")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
        .navigationTitle("菜单栏管理")
        .onAppear { reload() }
    }

    /// 段查询（视图侧镜像引擎分配）
    private func engine_section(_ bundleID: String) -> MenuBarEngine.Section {
        if hidden.contains(bundleID) { return .hidden }
        if alwaysHidden.contains(bundleID) { return .alwaysHidden }
        return .visible
    }

    private func reload() {
        apps = MenuBarEngine.menuBarApps()
        hidden = engine.hiddenBundles
        alwaysHidden = engine.alwaysHiddenBundles
        revealTier = engine.revealTier
    }

    @ViewBuilder
    private func sectionRow(_ title: String, _ items: [(bundleID: String, name: String, icon: NSImage)]) -> some View {
        LabeledContent(title) {
            if items.isEmpty {
                Text("（空）").foregroundStyle(.tertiary)
            } else {
                FlowLayout(spacing: 6) {
                    ForEach(items, id: \.bundleID) { app in
                        appChip(app)
                    }
                }
            }
        }
    }

    private func appChip(_ app: (bundleID: String, name: String, icon: NSImage)) -> some View {
        let section = engine_section(app.bundleID)
        return Button {
            let next = section.next
            engine.assign(app.bundleID, to: next)
            hidden = engine.hiddenBundles
            alwaysHidden = engine.alwaysHiddenBundles
            revealTier = engine.revealTier
        } label: {
            HStack(spacing: 5) {
                Image(nsImage: app.icon)
                    .resizable()
                    .scaledToFit()
                    .frame(width: 16, height: 16)
                Text(app.name)
                    .font(.caption)
                    .lineLimit(1)
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 4)
            .background(
                Capsule().fill(
                    section == .visible ? Color.primary.opacity(0.06)
                        : section == .hidden ? Color.accentColor.opacity(0.15)
                        : Color.orange.opacity(0.15)
                )
            )
            .overlay {
                Capsule().strokeBorder(
                    section == .visible ? Color.primary.opacity(0.1)
                        : section == .hidden ? Color.accentColor.opacity(0.35)
                        : Color.orange.opacity(0.4),
                    lineWidth: 1
                )
            }
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .help("点按换段：当前「\(section.rawValue)」")
    }
}

/// 简易流式布局（芯片换行）
private struct FlowLayout: Layout {
    var spacing: CGFloat = 6

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let width = proposal.width ?? 360
        var x: CGFloat = 0, y: CGFloat = 0, rowHeight: CGFloat = 0
        for subview in subviews {
            let size = subview.sizeThatFits(.unspecified)
            if x + size.width > width, x > 0 {
                x = 0
                y += rowHeight + spacing
                rowHeight = 0
            }
            x += size.width + spacing
            rowHeight = max(rowHeight, size.height)
        }
        return CGSize(width: width, height: y + rowHeight)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        var x = bounds.minX
        var y = bounds.minY
        var rowHeight: CGFloat = 0
        for subview in subviews {
            let size = subview.sizeThatFits(.unspecified)
            if x + size.width > bounds.maxX, x > bounds.minX {
                x = bounds.minX
                y += rowHeight + spacing
                rowHeight = 0
            }
            subview.place(at: CGPoint(x: x, y: y), proposal: ProposedViewSize(size))
            x += size.width + spacing
            rowHeight = max(rowHeight, size.height)
        }
    }
}
