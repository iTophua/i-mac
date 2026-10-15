import AppKit
import ApplicationServices
import Foundation

/// C 桥接（MenuBarEngineBridge.m；@_silgen_name 免改 bridging header）
@_silgen_name("mbengine_available") private func c_mbengineAvailable() -> Bool
@_silgen_name("mbengine_activate")
private func c_mbengineActivate(
    allowedBundles: CFArray?,
    allowedSystemItems: CFArray?
) -> UnsafeMutableRawPointer?
@_silgen_name("mbengine_deactivate")
private func c_mbengineDeactivate(_ assertion: UnsafeMutableRawPointer?)

/// macOS 27 菜单栏引擎（评估模式断言）——原 Ice/Thaw 三段式模型的等价实现。
///
/// 三段语义（与原版一致）：
/// - 显示：常驻菜单栏
/// - 隐藏：点控制图标/⌥H 展开（临时），再点收回
/// - 始终隐藏：仅「显示全部」时出现（原版第二段展开）
/// - 未配置/新出现的应用默认在显示段
///
/// 交互载体 = 菜单栏控制图标（原版 ControlItem 的可见段 chevron）：
/// 点击展开/收回隐藏段。
///
/// 应用目录来源 = AX 枚举（各 app 的 AXExtrasMenuBar；布局表 plist 受
/// macl 保护 app 不可直读——真机实测）。断言进程持有：退出/崩溃自动复原。
/// 已知边界：不支持拖拽重排（系统布局表写协议不开放）。
@MainActor
final class MenuBarEngine {
    static let shared = MenuBarEngine()

    private var assertion: UnsafeMutableRawPointer?
    private var workspaceObservers: [NSObjectProtocol] = []
    private var rescanTask: Task<Void, Never>?
    /// 首轮扫描完成前不挂断言（允许集为空会隐藏一切）
    private(set) var hasInitialScan = false
    /// 控制图标（原版可见段 chevron 的等价物）
    private var controlItem: NSStatusItem?

    // MARK: - 三段模型

    enum Section: String, CaseIterable {
        case visible = "显示"
        case hidden = "隐藏"
        case alwaysHidden = "始终隐藏"

        /// 点击循环顺序：显示 → 隐藏 → 始终隐藏 → 显示
        var next: Section {
            switch self {
            case .visible: .hidden
            case .hidden: .alwaysHidden
            case .alwaysHidden: .visible
            }
        }
    }

    /// 展开层级（会话级）：0=收起 1=展开隐藏段 2=显示全部
    private(set) var revealTier = 0

    /// 引擎是否可用（仅 macOS 27+ 且辅助功能已授权）
    var isAvailable: Bool {
        c_mbengineAvailable() && PermissionManager.shared.accessibilityGranted
    }

    // MARK: - 偏好（三段分配）

    private static func bundleSet(_ key: String) -> Set<String> {
        Set(UserDefaults.standard.stringArray(forKey: key) ?? [])
    }

    private static func store(_ bundles: Set<String>, key: String) {
        UserDefaults.standard.set(Array(bundles).sorted(), forKey: key)
    }

    /// 隐藏段（点击 chevron 展开）
    var hiddenBundles: Set<String> {
        get { Self.bundleSet("menubar.section.hidden") }
        set { Self.store(newValue, key: "menubar.section.hidden") }
    }

    /// 始终隐藏段（仅「显示全部」时出现）
    var alwaysHiddenBundles: Set<String> {
        get { Self.bundleSet("menubar.section.alwaysHidden") }
        set { Self.store(newValue, key: "menubar.section.alwaysHidden") }
    }

    /// 见过的带图标应用全集（AX 扫描累积持久）
    var knownBundles: Set<String> {
        get { Self.bundleSet("menubar.knownBundles") }
        set { Self.store(newValue, key: "menubar.knownBundles") }
    }

    /// 应用所属段（未配置 = 显示）
    func section(of bundleID: String) -> Section {
        if hiddenBundles.contains(bundleID) { return .hidden }
        if alwaysHiddenBundles.contains(bundleID) { return .alwaysHidden }
        return .visible
    }

    /// 移动应用到段并立即生效
    func assign(_ bundleID: String, to section: Section) {
        var hidden = hiddenBundles
        var always = alwaysHiddenBundles
        hidden.remove(bundleID)
        always.remove(bundleID)
        switch section {
        case .visible: break
        case .hidden: hidden.insert(bundleID)
        case .alwaysHidden: always.insert(bundleID)
        }
        hiddenBundles = hidden
        alwaysHiddenBundles = always
        revealTier = 0 // 显式调整 = 收起态
        applyLayout()
    }

    /// 有任何隐藏配置
    var hasHiddenItems: Bool {
        !hiddenBundles.isEmpty || !alwaysHiddenBundles.isEmpty
    }

    /// 断言在身（收起或仅展开隐藏段时都是限制态；全部展开=释放）
    var isRestricting: Bool {
        hasHiddenItems && revealTier < 2
    }

    // MARK: - 展开操作（原版交互）

    /// 控制图标点击 / ⌥H：展开隐藏段 ↔ 收起（始终隐藏段不受影响）
    func toggleHiddenSection() {
        guard hasHiddenItems else {
            mbLog("toggleHiddenSection：无隐藏项，忽略")
            return
        }
        revealTier = (revealTier == 1) ? 0 : 1
        mbLog("toggleHiddenSection → 层级\(revealTier)")
        applyLayout()
    }

    /// 显示全部（含始终隐藏段）↔ 恢复布局
    func toggleRevealAll() {
        guard hasHiddenItems else { return }
        revealTier = (revealTier == 2) ? 0 : 2
        mbLog("toggleRevealAll → 层级\(revealTier)")
        applyLayout()
    }

    // MARK: - 布局应用

    /// 当前允许集：按展开层级合并段；恒含 iMac 自身（控制图标自保）
    private var allowedBundles: [String] {
        var allowed = knownBundles
        allowed.subtract(alwaysHiddenBundles)
        if revealTier == 0 {
            allowed.subtract(hiddenBundles)
        }
        allowed.insert(Bundle.main.bundleIdentifier ?? "com.itophua.imac")
        return allowed.sorted()
    }

    func applyLayout() {
        guard isAvailable else { return }
        guard hasInitialScan else {
            mbLog("applyLayout：首轮扫描未完成，跳过（防全隐藏）")
            return
        }
        // 展开态图标已回栏，悬停面板随之收起
        if revealTier > 0 {
            MenuBarHoverPanelController.shared.hide()
        }
        if isRestricting {
            let allowed = allowedBundles
            mbLog("applyLayout：断言，允许 \(allowed.count) 项（隐藏\(hiddenBundles.count)/始终\(alwaysHiddenBundles.count)，层级\(revealTier)）")
            swapAssertion(allowedBundles: allowed)
        } else {
            mbLog("applyLayout：释放（无隐藏项=\(!hasHiddenItems) 层级\(revealTier)）")
            releaseAssertion()
        }
        updateControlItem()
    }

    // MARK: - 生命周期

    func start() {
        guard isAvailable else {
            mbLog("start：引擎不可用（系统<27 或辅助功能未授权）")
            return
        }
        migrateLegacyConfig()
        installControlItem()
        installWorkspaceObservers()
        Task { await rescan(initial: true) }
    }

    /// 一次性迁移：上一版（按应用开关）的隐藏配置并入隐藏段
    private func migrateLegacyConfig() {
        guard hiddenBundles.isEmpty, alwaysHiddenBundles.isEmpty,
              let legacy = UserDefaults.standard.stringArray(forKey: "menubar.hiddenBundles"),
              !legacy.isEmpty
        else { return }
        hiddenBundles = Set(legacy)
        UserDefaults.standard.removeObject(forKey: "menubar.hiddenBundles")
        UserDefaults.standard.removeObject(forKey: "menubar.iconsHidden")
        mbLog("迁移旧配置：隐藏段 ← \(legacy.joined(separator: ", "))")
    }

    func stop() {
        releaseAssertion()
        revealTier = 0
        removeControlItem()
        workspaceObservers.forEach { NSWorkspace.shared.notificationCenter.removeObserver($0) }
        workspaceObservers.removeAll()
        rescanTask?.cancel()
    }

    // MARK: - 控制图标（原版可见段 chevron 等价物）

    /// 控制图标屏幕坐标（悬停面板定位锚点；自有 item 的 button window
    /// 在 27 上由 AppKit 保留，转屏坐标即得）
    var controlItemScreenFrame: NSRect? {
        guard let window = controlItem?.button?.window else { return nil }
        return window.convertToScreen(window.contentView?.bounds ?? .zero)
    }

    private func installControlItem() {
        guard controlItem == nil else { return }
        let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        item.button?.action = #selector(controlItemClicked)
        item.button?.target = self
        item.button?.toolTip = "悬停查看隐藏图标；点击展开/收起隐藏段（⌥H 同效）；右键更多"
        // 右键弹出菜单（NSStatusBarButton 设置 menu 后左键也会触发菜单，
        // 用 sendAction 分流：左键走 action，右键走 menu）
        item.button?.sendAction(on: [.leftMouseUp, .rightMouseUp, .mouseEntered, .mouseExited])
        installHoverTracking(on: item.button)
        controlItem = item
        updateControlItem()
    }

    /// 悬停跟踪（mouseEntered/Exited 走 action 分流）：
    /// 进入 → 弹悬停面板；离开 → 延迟收起（面板自身 hover 会续命）
    private func installHoverTracking(on button: NSStatusBarButton?) {
        guard let button else { return }
        let view = HoverTrackingView(frame: button.bounds)
        view.translatesAutoresizingMaskIntoConstraints = false
        button.addSubview(view)
        NSLayoutConstraint.activate([
            view.leadingAnchor.constraint(equalTo: button.leadingAnchor),
            view.trailingAnchor.constraint(equalTo: button.trailingAnchor),
            view.topAnchor.constraint(equalTo: button.topAnchor),
            view.bottomAnchor.constraint(equalTo: button.bottomAnchor),
        ])
        hoverTrackingView = view
    }

    private var hoverTrackingView: HoverTrackingView?

    private final class HoverTrackingView: NSView {
        var trackingArea: NSTrackingArea?

        override init(frame: NSRect) {
            super.init(frame: frame)
        }

        required init?(coder: NSCoder) { fatalError() }

        override func updateTrackingAreas() {
            if let trackingArea {
                removeTrackingArea(trackingArea)
            }
            let area = NSTrackingArea(
                rect: bounds,
                options: [.mouseEnteredAndExited, .activeAlways],
                owner: self,
                userInfo: nil
            )
            addTrackingArea(area)
            trackingArea = area
        }

        override func mouseEntered(with event: NSEvent) {
            MenuBarHoverPanelController.shared.showIfNeeded()
        }

        override func mouseExited(with event: NSEvent) {
            MenuBarHoverPanelController.shared.scheduleHide()
        }
    }

    private func removeControlItem() {
        if let controlItem {
            NSStatusBar.system.removeStatusItem(controlItem)
        }
        controlItem = nil
        hoverTrackingView?.removeFromSuperview()
        hoverTrackingView = nil
        MenuBarHoverPanelController.shared.hide()
    }

    @objc private func controlItemClicked() {
        guard let event = NSApp.currentEvent else {
            toggleHiddenSection()
            return
        }
        if event.type == .rightMouseUp {
            // 右键：定位菜单（原版控制图标的二级入口）
            if let button = controlItem?.button {
                let menu = NSMenu()
                let reveal = NSMenuItem(
                    title: revealTier == 2 ? "恢复我的布局" : "显示全部图标（含始终隐藏）",
                    action: #selector(revealAllFromMenu), keyEquivalent: ""
                )
                reveal.target = self
                let settings = NSMenuItem(
                    title: "菜单栏设置…", action: #selector(openSettingsFromMenu), keyEquivalent: ""
                )
                settings.target = self
                menu.addItem(reveal)
                menu.addItem(NSMenuItem.separator())
                menu.addItem(settings)
                menu.popUp(positioning: nil, at: .zero, in: button)
            }
        } else {
            toggleHiddenSection()
        }
    }

    @objc private func revealAllFromMenu() { toggleRevealAll() }

    /// 悬停面板点击：AXPress 该应用菜单栏项的第一个 extras 子元素——
    /// 图标保持隐藏也能拉起它的原生菜单（app 的 AX 树里按钮仍在）
    func pressMenuBarItem(of bundleID: String) {
        mbLog("pressMenuBarItem：\(bundleID)")
        Task.detached(priority: .userInitiated) {
            let pid = await Self.firstPID(of: bundleID)
            guard let pid else {
                mbLog("pressMenuBarItem：\(bundleID) 未在运行")
                return
            }
            let axApp = AXUIElementCreateApplication(pid)
            AXUIElementSetMessagingTimeout(axApp, 0.5)
            var bar: CFTypeRef?
            guard AXUIElementCopyAttributeValue(axApp, "AXExtrasMenuBar" as CFString, &bar) == .success,
                  let value = bar,
                  CFGetTypeID(value) == AXUIElementGetTypeID()
            else {
                mbLog("pressMenuBarItem：\(bundleID) 无 extras bar")
                return
            }
            var children: CFTypeRef?
            guard AXUIElementCopyAttributeValue(value as! AXUIElement, kAXChildrenAttribute as CFString, &children) == .success,
                  let kids = children as? [AXUIElement],
                  let first = kids.first
            else {
                mbLog("pressMenuBarItem：\(bundleID) extras 无子元素")
                return
            }
            let err = AXUIElementPerformAction(first, kAXPressAction as CFString)
            mbLog("pressMenuBarItem：\(bundleID) AXPress 结果=\(err.rawValue)")
        }
    }

    nonisolated private static func firstPID(of bundleID: String) async -> pid_t? {
        await MainActor.run {
            NSWorkspace.shared.runningApplications
                .first { $0.bundleIdentifier == bundleID }?.processIdentifier
        }
    }

    @objc private func openSettingsFromMenu() {
        SettingsWindowController.shared.showWindow()
        NotificationCenter.default.post(name: .iMacOpenModuleSettings, object: "menubar")
    }

    /// 图标随层级变化：收起 «，展开隐藏段 ›，全部展开 ≡
    private func updateControlItem() {
        guard let button = controlItem?.button else { return }
        let symbol: String
        switch revealTier {
        case 0: symbol = "chevron.left"
        case 1: symbol = "chevron.right"
        default: symbol = "chevron.left.2"
        }
        button.image = NSImage(
            systemSymbolName: symbol,
            accessibilityDescription: "菜单栏隐藏区"
        )
        button.image?.isTemplate = true
    }

    // MARK: - AX 扫描（应用目录来源）

    private func rescan(initial: Bool) async {
        let found: Set<String> = await Task.detached(priority: .userInitiated) {
            await Self.scanMenuBarBundles()
        }.value
        var known = knownBundles
        known.formUnion(found)
        let added = found.subtracting(knownBundles)
        knownBundles = known
        hasInitialScan = true
        mbLog("rescan(initial=\(initial))：在跑带图标 \(found.count) 项，新增 \(added.count)\(added.isEmpty ? "" : "：" + added.sorted().joined(separator: ", "))")
        if isRestricting || !added.isEmpty {
            applyLayout()
        }
    }

    /// 设置页「刷新列表」：增量扫描
    func refreshFromSettings() async {
        guard isAvailable else { return }
        await rescan(initial: false)
    }

    /// AX 枚举：每个运行中 app 的 AXExtrasMenuBar 有子元素 = 有图标
    nonisolated private static func scanMenuBarBundles() async -> Set<String> {
        let apps = NSWorkspace.shared.runningApplications.filter { $0.bundleIdentifier != nil }
        return await withTaskGroup(of: String?.self) { group in
            for app in apps {
                guard let bundleID = app.bundleIdentifier,
                      // 系统 agent/进程不纳入三方管理；iMac 自身（控制图标）同免
                      !bundleID.hasPrefix("com.apple."),
                      bundleID != Bundle.main.bundleIdentifier
                else { continue }
                group.addTask {
                    let axApp = AXUIElementCreateApplication(app.processIdentifier)
                    AXUIElementSetMessagingTimeout(axApp, 0.3)
                    var bar: CFTypeRef?
                    guard AXUIElementCopyAttributeValue(axApp, "AXExtrasMenuBar" as CFString, &bar) == .success,
                          let value = bar,
                          CFGetTypeID(value) == AXUIElementGetTypeID(),
                          let count = (value as! AXUIElement).childrenCount(), count > 0
                    else { return nil }
                    return bundleID
                }
            }
            var bundles = Set<String>()
            for await bundleID in group {
                if let bundleID { bundles.insert(bundleID) }
            }
            return bundles
        }
    }

    /// 应用启停 → 防抖补扫（新应用图标默认进显示段）
    private func installWorkspaceObservers() {
        guard workspaceObservers.isEmpty else { return }
        let center = NSWorkspace.shared.notificationCenter
        for name in [NSWorkspace.didLaunchApplicationNotification, NSWorkspace.didTerminateApplicationNotification] {
            workspaceObservers.append(center.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated {
                    self?.scheduleRescan()
                }
            })
        }
    }

    private func scheduleRescan() {
        rescanTask?.cancel()
        rescanTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(1.2))
            guard !Task.isCancelled else { return }
            await self?.rescan(initial: false)
        }
    }

    // MARK: - 断言交换（先立新再放旧，避免全显闪烁）

    private func swapAssertion(allowedBundles: [String]) {
        let next = c_mbengineActivate(
            allowedBundles: allowedBundles as CFArray,
            allowedSystemItems: nil
        )
        let old = assertion
        assertion = next
        if let old {
            c_mbengineDeactivate(old)
        }
    }

    private func releaseAssertion() {
        guard assertion != nil else { return }
        c_mbengineDeactivate(assertion)
        assertion = nil
    }

    // MARK: - 应用目录（设置页数据源）

    /// 带图标应用目录（bundle id + 应用名 + 图标，按名排序；滤已卸载）
    nonisolated static func menuBarApps() -> [(bundleID: String, name: String, icon: NSImage)] {
        let bundles = Set(UserDefaults.standard.stringArray(forKey: "menubar.knownBundles") ?? [])
        let workspace = NSWorkspace.shared
        return bundles
            .compactMap { bundleID -> (String, String, NSImage)? in
                guard let url = workspace.urlForApplication(withBundleIdentifier: bundleID) else {
                    return nil
                }
                let info = Bundle(url: url)?.infoDictionary
                let name = (info?["CFBundleDisplayName"] as? String)
                    ?? (info?["CFBundleName"] as? String)
                    ?? bundleID
                return (bundleID, name, workspace.icon(forFile: url.path))
            }
            .sorted { $0.1 < $1.1 }
    }
}

// MARK: - AXUIElement 便捷（子元素计数）

private extension AXUIElement {
    func childrenCount() -> Int? {
        var children: CFTypeRef?
        guard AXUIElementCopyAttributeValue(self, kAXChildrenAttribute as CFString, &children) == .success,
              let kids = children as? [AXUIElement]
        else { return nil }
        return kids.count
    }
}
