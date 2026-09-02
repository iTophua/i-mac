import AppKit
import SwiftUI

/// 菜单栏管理模块（Thaw/Ice 核心机制）：
/// - 独立图标（anchor）：模块开启即显示，左键弹菜单（切换分段/面板/设置）
/// - 两个分隔标记：可见段 | 隐藏段 | 始终隐藏段——隐藏 = 分隔项宽度拉到
///   10000pt 把右侧图标推出屏幕（Thaw 同款机制）
/// - 空闲自动收起：鼠标离开菜单栏区域超过阈值后自动收起隐藏段（轮询
///   NSEvent.mouseLocation，零事件监听开销）
///
/// 限制（无 CGS 私有 API）：分隔符创建后启动的 app 图标才落在可隐藏段；
/// 任意重排序（Thaw CGS 路径）不在本版。
@MainActor
final class MenuBarModule: NSObject, AppModule, NSMenuDelegate {
    static let shared = MenuBarModule()

    let id = "menubar"
    let displayName = "菜单栏管理"
    let symbolName = "sidebar.leading"

    // MARK: - 状态项

    /// 模块独立图标（开启即显示；关闭模块时移除）
    private var anchorItem: NSStatusItem?
    /// 可见段与隐藏段之间的分隔
    private var hiddenDivider: NSStatusItem?
    /// 隐藏段与始终隐藏段之间的分隔
    private var alwaysHiddenDivider: NSStatusItem?

    @Published private(set) var hiddenShown = false
    @Published private(set) var alwaysHiddenShown = false

    /// 推出屏外的宽度（Thaw 同款 10000pt）
    private let pushLength: CGFloat = 10000

    let scanner = MenuBarItemsScanner()
    private var autoHideTimer: Timer?
    private var mouseLeftMenuBarAt: Date?

    private override init() {
        super.init()
    }

    // MARK: - 生命周期

    func activate() {
        createAnchorIfNeeded()

        CommandRegistry.shared.register(
            CommandRegistry.Command(
                id: "menubar.toggleHidden",
                title: "显示/隐藏菜单栏图标",
                subtitle: "菜单栏管理模块",
                symbolName: "sidebar.leading",
                keywords: ["menubar", "cdl", "菜单栏", "hide", "隐藏"]
            ) { [weak self] in
                self?.toggleHidden()
            }
        )

        startAutoHideTimerIfNeeded()
    }

    func deactivate() {
        // 停用前先恢复显示，避免图标被留在屏幕外
        setHidden(false, section: .hidden)
        setHidden(false, section: .alwaysHidden)
        for item in [hiddenDivider, alwaysHiddenDivider, anchorItem] {
            if let item { NSStatusBar.system.removeStatusItem(item) }
        }
        hiddenDivider = nil
        alwaysHiddenDivider = nil
        anchorItem = nil
        autoHideTimer?.invalidate()
        autoHideTimer = nil
        CommandRegistry.shared.unregister(id: "menubar.toggleHidden")
    }

    // MARK: - 独立图标

    private func createAnchorIfNeeded() {
        guard anchorItem == nil else { return }
        let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        item.autosaveName = "iMac.MenuBar.Anchor"
        item.button?.image = NSImage(
            systemSymbolName: "sidebar.leading",
            accessibilityDescription: "菜单栏管理"
        )
        item.button?.toolTip = "iMac 菜单栏管理 · 点击打开"
        let menu = NSMenu()
        menu.autoenablesItems = false
        menu.delegate = self
        buildAnchorMenu(into: menu)
        item.menu = menu
        item.isVisible = UserDefaults.standard.object(forKey: "menubar.anchorVisible") as? Bool ?? true
        anchorItem = item
    }

    /// 独立图标菜单每次打开时重建（展开/收起标题随状态变化）
    func menuNeedsUpdate(_ menu: NSMenu) {
        buildAnchorMenu(into: menu)
    }

    private func buildAnchorMenu(into menu: NSMenu) {
        menu.removeAllItems()

        let toggle = NSMenuItem(
            title: (hiddenShown ? "收起" : "展开") + "隐藏区",
            action: #selector(toggleHiddenFromMenu),
            keyEquivalent: ""
        )
        toggle.target = self
        menu.addItem(toggle)

        let toggleAlways = NSMenuItem(
            title: (alwaysHiddenShown ? "收起" : "展开") + "始终隐藏区",
            action: #selector(toggleAlwaysHiddenFromMenu),
            keyEquivalent: ""
        )
        toggleAlways.target = self
        menu.addItem(toggleAlways)

        menu.addItem(.separator())

        let panel = NSMenuItem(
            title: "管理面板…",
            action: #selector(showPanelFromMenu),
            keyEquivalent: ""
        )
        panel.target = self
        menu.addItem(panel)

        let settings = NSMenuItem(
            title: "模块设置…",
            action: #selector(openModuleSettings),
            keyEquivalent: ""
        )
        settings.target = self
        menu.addItem(settings)

        menu.addItem(.separator())

        let off = NSMenuItem(
            title: "关闭菜单栏管理模块",
            action: #selector(turnOffModule),
            keyEquivalent: ""
        )
        off.target = self
        menu.addItem(off)
    }

    @objc private func openModuleSettings() {
        SettingsWindowController.shared.showWindow()
        // TODO: 深链到 iMac Hub 的菜单栏管理详情页（SettingsTab 选择器接入后）
    }

    @objc private func turnOffModule() {
        ModuleRegistry.shared.setEnabled(id, false)
    }

    // MARK: - 空闲自动收起（Thaw auto-collpase）

    private func startAutoHideTimerIfNeeded() {
        guard autoHideTimer == nil else { return }
        let timer = Timer(timeInterval: 2, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.autoHideTick()
            }
        }
        RunLoop.main.add(timer, forMode: .common)
        autoHideTimer = timer
    }

    private func autoHideTick() {
        let enabled = UserDefaults.standard.object(forKey: "menubar.autoHide") as? Bool ?? true
        guard enabled, hiddenShown || alwaysHiddenShown else {
            mouseLeftMenuBarAt = nil
            return
        }
        let delay = UserDefaults.standard.object(forKey: "menubar.autoHideDelay") as? Double ?? 15

        let mouse = NSEvent.mouseLocation
        let inMenuBar = NSScreen.screens.contains { screen in
            mouse.y > screen.frame.maxY - 24 && screen.frame.contains(mouse)
        }
        if inMenuBar {
            mouseLeftMenuBarAt = nil
        } else {
            if mouseLeftMenuBarAt == nil { mouseLeftMenuBarAt = Date() }
            if Date().timeIntervalSince(mouseLeftMenuBarAt!) >= delay {
                collapseAll()
                mouseLeftMenuBarAt = nil
            }
        }
    }

    // MARK: - 分隔符创建

    private func createDividersIfNeeded() {
        if hiddenDivider == nil {
            let hidden = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
            hidden.autosaveName = "iMac.MenuBar.HiddenDivider"
            configure(hidden, symbol: "chevron.left.chevron.right", action: #selector(toggleHiddenFromMenu))
            hiddenDivider = hidden
        }
        if alwaysHiddenDivider == nil {
            let alwaysHidden = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
            alwaysHidden.autosaveName = "iMac.MenuBar.AlwaysHiddenDivider"
            configure(alwaysHidden, symbol: "chevron.left.to.line", action: #selector(toggleAlwaysHiddenFromMenu))
            alwaysHiddenDivider = alwaysHidden
        }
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

    /// 收起全部（自动收起/管理面板调用）
    func collapseAll() {
        guard hiddenDivider != nil else { return }
        setHidden(false, section: .hidden)
        setHidden(false, section: .alwaysHidden)
    }

    // MARK: - 扫描（供管理面板）

    func scanItems() -> [MenuBarItemsScanner.Item] {
        // 分隔符未创建时窗口在屏外，X 仍有效；用按钮 frame 推导
        let hx = hiddenDivider?.button?.window?.frame.minX ?? buttonX(of: hiddenDivider)
        let ax = alwaysHiddenDivider?.button?.window?.frame.minX ?? buttonX(of: alwaysHiddenDivider)
        return scanner.scan(hiddenDividerX: hx, alwaysHiddenDividerX: ax)
    }

    private func buttonX(of item: NSStatusItem?) -> CGFloat? {
        item?.button?.window?.frame.minX
    }

    // MARK: - 菜单与设置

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

    /// 管理面板锚点：优先独立图标按钮（始终存在），回退分隔符按钮
    var dividerButtonForPanel: NSStatusBarButton? {
        anchorItem?.button ?? hiddenDivider?.button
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
    @AppStorage("menubar.anchorVisible") private var anchorVisible = true
    @AppStorage("menubar.autoHide") private var autoHide = true
    @AppStorage("menubar.autoHideDelay") private var autoHideDelay = 15.0

    var body: some View {
        Form {
            Section("分段状态") {
                Toggle("展开隐藏区", isOn: $hiddenShown)
                    .onChange(of: hiddenShown) { _, newValue in
                        module?.setHidden(newValue, section: .hidden)
                    }
                Toggle("展开始终隐藏区", isOn: $alwaysHiddenShown)
                    .onChange(of: alwaysHiddenShown) { _, newValue in
                        module?.setHidden(newValue, section: .alwaysHidden)
                    }
            }

            Section {
                Toggle("显示模块独立图标", isOn: $anchorVisible)
                Toggle("鼠标离开菜单栏后自动收起", isOn: $autoHide)
                if autoHide {
                    Picker("自动收起延迟", selection: $autoHideDelay) {
                        Text("5 秒").tag(5.0)
                        Text("15 秒").tag(15.0)
                        Text("30 秒").tag(30.0)
                        Text("60 秒").tag(60.0)
                    }
                }
            } header: {
                Text("行为")
            } footer: {
                Text("自动收起在隐藏区处于展开状态时生效：鼠标离开菜单栏区域超过延迟后自动收起。")
            }

            Section("机制说明") {
                Text("""
                三段式：可见 | 隐藏 | 始终隐藏。分隔符把右侧图标推出屏幕实现隐藏。

                当前限制：iMac 启动后才启动的应用图标会落在可隐藏段；任意分组已有图标需要 CGS 私有 API（Thaw 完整路径），不在本版。建议开启开机启动以获得最佳覆盖率。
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
