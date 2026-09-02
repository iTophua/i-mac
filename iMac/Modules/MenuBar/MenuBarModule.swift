import AppKit
import SwiftUI

/// 菜单栏管理模块（Thaw/Ice 核心机制重写）：
/// 两个分隔标记（可见段 | 隐藏段）——隐藏 = 把分隔 statusItem 的 length 拉到
/// 10000pt，物理上把它右侧的图标推出屏幕外；显示 = 恢复 variableLength。
///
/// 限制（v1，无 CGS 私有 API）：分隔符在 iMac 启动时创建，之后启动的 app 的
/// 图标才会落在分隔符右侧（可被隐藏）；先于 iMac 创建的图标留在可见段。
/// 完整项枚举/重排序在二期接 CGS（Thaw 路径）。
@MainActor
final class MenuBarModule: AppModule {
    static let shared = MenuBarModule()

    let id = "menubar"
    let displayName = "菜单栏管理"
    let symbolName = "rectangle.compress.vertical"

    /// 可见段与隐藏段之间的分隔
    private var hiddenDivider: NSStatusItem?
    /// 隐藏段与始终隐藏段之间的分隔
    private var alwaysHiddenDivider: NSStatusItem?

    @Published private(set) var hiddenShown = false
    @Published private(set) var alwaysHiddenShown = false

    /// 推出屏外的宽度（Thaw 同款 10000pt）
    private let pushLength: CGFloat = 10000

    private init() {}

    func activate() {
        // 分隔符懒创建：启动时创建 10000pt 宽的推出项会让系统拒绝装配
        // 本 app 的全部状态项（实测 WP18 后图标消失的根因）——首次切换时才创建
        CommandRegistry.shared.register(
            CommandRegistry.Command(
                id: "menubar.toggleHidden",
                title: "显示/隐藏菜单栏图标",
                subtitle: "菜单栏管理模块",
                symbolName: "rectangle.compress.vertical",
                keywords: ["menubar", "cdl", "菜单栏", "hide", "隐藏"]
            ) { [weak self] in
                self?.toggleHidden()
            }
        )
    }

    func deactivate() {
        // 停用前先恢复显示，避免图标被留在屏幕外
        setHidden(false, section: .hidden)
        setHidden(false, section: .alwaysHidden)
        if let hiddenDivider {
            NSStatusBar.system.removeStatusItem(hiddenDivider)
        }
        if let alwaysHiddenDivider {
            NSStatusBar.system.removeStatusItem(alwaysHiddenDivider)
        }
        hiddenDivider = nil
        alwaysHiddenDivider = nil
        CommandRegistry.shared.unregister(id: "menubar.toggleHidden")
    }

    func menuItems() -> [NSMenuItem] {
        let toggleItem = NSMenuItem(
            title: hiddenShown ? "隐藏菜单栏图标（收起）" : "显示菜单栏图标（展开）",
            action: #selector(toggleHiddenFromMenu),
            keyEquivalent: ""
        )
        toggleItem.target = self

        let panelItem = NSMenuItem(
            title: "菜单栏管理面板…",
            action: #selector(showPanelFromMenu),
            keyEquivalent: ""
        )
        panelItem.target = self

        return [toggleItem, panelItem]
    }

    @objc private func showPanelFromMenu() {
        showManagementPanel()
    }

    var settingsView: AnyView? {
        AnyView(MenuBarSettingsView(module: self))
    }

    /// 管理面板锚点（隐藏分隔符按钮；未创建时返回 nil）
    var dividerButtonForPanel: NSStatusBarButton? {
        hiddenDivider?.button
    }

    /// 收起全部（重隐藏策略调用）
    func collapseAll() {
        guard hiddenDivider != nil else { return }
        setHidden(false, section: .hidden)
        setHidden(false, section: .alwaysHidden)
    }

    // MARK: - 分隔符创建

    private func createDividersIfNeeded() {
        guard hiddenDivider == nil else { return }
        hiddenShown = true
        alwaysHiddenShown = true

        let hidden = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        hidden.autosaveName = "iMac.MenuBar.HiddenDivider"
        configure(hidden, symbol: "chevron.left.chevron.right", action: #selector(toggleHiddenFromMenu))
        hiddenDivider = hidden

        let alwaysHidden = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        alwaysHidden.autosaveName = "iMac.MenuBar.AlwaysHiddenDivider"
        configure(alwaysHidden, symbol: "chevron.left.to.line", action: #selector(toggleAlwaysHiddenFromMenu))
        alwaysHiddenDivider = alwaysHidden
    }

    private func configure(_ item: NSStatusItem, symbol: String, action: Selector) {
        item.button?.image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)
        item.button?.target = self
        item.button?.action = action
        item.button?.toolTip = "iMac 菜单栏分隔 · 点击切换显隐"
        item.length = NSStatusItem.variableLength
    }

    // MARK: - 显隐状态

    enum Section {
        case hidden
        case alwaysHidden
    }

    func toggleHidden() {
        createDividersIfNeeded()
        setHidden(!hiddenShown, section: .hidden)
    }

    func toggleAlwaysHidden() {
        createDividersIfNeeded()
        setHidden(!alwaysHiddenShown, section: .alwaysHidden)
    }

    func setHidden(_ shown: Bool, section: Section) {
        let item: NSStatusItem?
        switch section {
        case .hidden:
            hiddenShown = shown
            item = hiddenDivider
        case .alwaysHidden:
            alwaysHiddenShown = shown
            item = alwaysHiddenDivider
        }
        item?.length = shown ? NSStatusItem.variableLength : pushLength
    }

    private func applyState() {
        hiddenDivider?.length = hiddenShown ? NSStatusItem.variableLength : pushLength
        alwaysHiddenDivider?.length = alwaysHiddenShown ? NSStatusItem.variableLength : pushLength
    }

    @objc private func toggleHiddenFromMenu() {
        toggleHidden()
    }

    @objc private func toggleAlwaysHiddenFromMenu() {
        toggleAlwaysHidden()
    }
}

// MARK: - 设置页

private struct MenuBarSettingsView: View {
    weak var module: MenuBarModule?
    @State private var hiddenShown = false
    @State private var alwaysHiddenShown = false

    var body: some View {
        Form {
            Section("状态") {
                Toggle("显示隐藏段图标", isOn: $hiddenShown)
                    .onChange(of: hiddenShown) { _, newValue in
                        module?.setHiddenPublic(newValue, section: .hidden)
                    }
                Toggle("显示始终隐藏段图标", isOn: $alwaysHiddenShown)
                    .onChange(of: alwaysHiddenShown) { _, newValue in
                        module?.setHiddenPublic(newValue, section: .alwaysHidden)
                    }
            }

            Section("使用说明") {
                Text("""
                机制：两个分隔标记把菜单栏分成「可见 | 隐藏 | 始终隐藏」三段，收起时把分隔标记拉宽将右侧图标推出屏幕。

                当前限制（v1）：分隔标记在 iMac 启动时创建——之后启动的应用图标会落在可隐藏段；先于 iMac 启动的图标留在可见段。完整的项目枚举与重排序（可任意分组已有图标）在后续版本接入。

                建议：开启 iMac 开机启动可获得最佳隐藏覆盖率。
                """)
                .font(.caption)
                .foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
        .navigationTitle("菜单栏管理")
        .onAppear {
            hiddenShown = module?.hiddenShown ?? false
            alwaysHiddenShown = module?.alwaysHiddenShown ?? false
        }
    }
}

// MARK: - 供设置页调用的公开包装

@MainActor
extension MenuBarModule {
    func setHiddenPublic(_ shown: Bool, section: Section) {
        createDividersIfNeeded()
        reflectSetting(shown, section: section)
    }

    private func reflectSetting(_ shown: Bool, section: Section) {
        let item: NSStatusItem?
        switch section {
        case .hidden:
            hiddenShown = shown
            item = hiddenDivider
        case .alwaysHidden:
            alwaysHiddenShown = shown
            item = alwaysHiddenDivider
        }
        item?.length = shown ? NSStatusItem.variableLength : pushLength
    }
}
