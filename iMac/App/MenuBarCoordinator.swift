import AppKit
import Combine
import SwiftUI

/// 菜单栏协调器：统一管理唯一的菜单栏图标。
/// 左键 → 监控面板（监控模块启用时，iStat Menus 式直达；未启用则弹菜单）
/// 右键 → 应用功能菜单（模块入口/设置/关于/退出）
/// 图标归 App 层所有，模块开关不影响图标存亡。
@MainActor
final class MenuBarCoordinator: NSObject {
    static let shared = MenuBarCoordinator()

    private var statusItem: NSStatusItem?
    private var menu = NSMenu()
    private var cancellables: Set<AnyCancellable> = []

    private override init() {
        super.init()
        menu.delegate = self
        menu.autoenablesItems = false
    }

    func start() {
        // 设置窗口深链命令：imac://settings-open（自动化/自测通道）
        CommandRegistry.shared.register(
            CommandRegistry.Command(
                id: "settings.open",
                title: "打开设置",
                subtitle: "应用 · 统一设置窗口",
                symbolName: "gearshape",
                keywords: ["settings", "sz", "设置", "preferences"]
            ) { SettingsWindowController.shared.showWindow() }
        )
        // 在线更新入口（装在 /Applications 的副本才有；开发构建不参与）
        if UpdateCoordinator.shared.isActive {
            CommandRegistry.shared.register(
                CommandRegistry.Command(
                    id: "app.checkUpdates",
                    title: "检查更新",
                    subtitle: "应用 · 关于与更新",
                    symbolName: "arrow.down.circle",
                    keywords: ["update", "gx", "gengxin", "更新", "版本"]
                ) { UpdateCoordinator.shared.checkOrShow() }
            )
        }
        #if DEBUG
        // 自检通道（发布构建里没有）：imac://settings-debugclose——验证「关掉设置后
        // Dock 图标是否还在」要先开监控维护中心再关设置，没有别的办法从外部关这个窗口
        CommandRegistry.shared.register(
            CommandRegistry.Command(
                id: "settings.debugclose",
                title: "设置自检·关窗",
                subtitle: "应用 · 开发自测",
                symbolName: "gearshape",
                keywords: ["debug", "设置自检"]
            ) { SettingsWindowController.shared.window?.close() }
        )
        CommandRegistry.shared.register(
            CommandRegistry.Command(
                id: "menu.debugdump",
                title: "托盘菜单自检·结构",
                subtitle: "应用 · 开发自测",
                symbolName: "list.bullet.indent",
                keywords: ["debug", "托盘菜单自检"]
            ) { [weak self] in self?.debugDumpMenu() }
        )
        #endif

        installMainMenu()

        let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        // 位置自愈：系统会把 item 位置持久化，但曾出现落到屏幕外（x=5866/-3985）
        // 或深入前台 app 菜单文字区（x=303 被遮挡不可见）。每次启动重置，
        // 让系统分配到可见的默认位置（系统图标左侧）。
        UserDefaults.standard.removeObject(forKey: "NSStatusItem Preferred Position iMac.MainIcon")
        UserDefaults.standard.removeObject(forKey: "NSStatusItem Visible iMac.MainIcon")
        // 显式 autosaveName：避免系统按创建顺序分配 Item-N 键，
        // 多次重启/多屏坐标变化时把位置持久化到屏幕外
        item.autosaveName = "iMac.MainIcon"
        statusItem = item
        buildMenu(into: menu)

        guard let button = item.button else { return }
        // 自绘灵动岛图标（scripts/make_appicon.swift 生成），与 app 图标同构；缺失时回退 SF Symbol
        let statusIcon: NSImage
        if let custom = NSImage(named: "StatusIcon") {
            custom.isTemplate = true
            custom.size = NSSize(width: 18, height: 18)
            statusIcon = custom
        } else {
            statusIcon = NSImage(
                systemSymbolName: "gauge.with.dots.needle.50percent",
                accessibilityDescription: "iMac"
            ) ?? NSImage()
        }
        button.image = statusIcon
        item.isVisible = true

        // 左/右键分派：不挂 item.menu（系统会拦截左键），改为按钮统一接收
        button.target = self
        button.action = #selector(statusItemClicked(_:))
        button.sendAction(on: [.leftMouseUp, .rightMouseUp])

        // 托盘标题按显示模式（设置 → 通用：仅图标/CPU/内存/网速/温度/电池），
        // 监控模块启用时生效
        let titleSink = MetricsCollector.shared.latestUpdates
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in self?.refreshTrayTitle() }
        titleSink.store(in: &cancellables)

        // 模式切换即时生效：不等下一拍指标推送。面板没打开时后台采样是 15s
        // 一次，光靠指标推送的话改完设置最多要等 15 秒才看到变化，像是没生效。
        // didChangeNotification 通发（任何 key 写入都响），所以先比对模式串，
        // 只有真变了才重算，避免托盘被无关写入反复刷新
        let modeSink = NotificationCenter.default.publisher(for: UserDefaults.didChangeNotification)
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in
                guard let self else { return }
                let mode = Self.currentTrayMode()
                guard mode != self.lastTrayMode else { return }
                self.lastTrayMode = mode
                self.refreshTrayTitle()
            }
        modeSink.store(in: &cancellables)
        lastTrayMode = Self.currentTrayMode()
    }

    /// 上一次生效的显示模式（配合上面的通发通知做去重）
    private var lastTrayMode: String?

    private static func currentTrayMode() -> String {
        UserDefaults.standard.string(forKey: "tray.displayMode") ?? "cpu"
    }

    private func refreshTrayTitle() {
        guard let button = statusItem?.button else { return }
        guard ModuleRegistry.shared.isEnabled("systemcare") else {
            button.title = ""
            return
        }
        button.title = Self.trayTitle(mode: Self.currentTrayMode(), snapshot: MetricsCollector.shared.latest)
    }

    private static func trayTitle(mode: String, snapshot: MetricsSnapshot) -> String {
        switch mode {
        case "icon":
            return ""
        case "mem":
            return formatMemory(snapshot.memoryUsed)
        case "net":
            return formatNet(snapshot.networkDownBytesPerSec)
        case "temp":
            // 读不到 SMC 温度（部分机型/虚拟机）时回退 CPU，否则托盘会一直显示 0°
            return snapshot.cpuTemperature > 0
                ? "\(Int(snapshot.cpuTemperature.rounded()))°"
                : cpuTitle(snapshot)
        case "battery":
            // 台式机没有电池：回退 CPU，避免托盘钉着一个 -1%
            return snapshot.batteryPercent >= 0
                ? "\(Int(snapshot.batteryPercent))%" + (snapshot.batteryCharging ? "⚡︎" : "")
                : cpuTitle(snapshot)
        default:
            return cpuTitle(snapshot)
        }
    }

    private static func cpuTitle(_ snapshot: MetricsSnapshot) -> String {
        "\(Int((snapshot.cpuUsage * 100).rounded()))%"
    }

    private static func formatMemory(_ bytes: Int64) -> String {
        let gb = Double(bytes) / 1_073_741_824
        // 10G 以下留一位小数（日常波动看得见），以上取整——托盘宽度寸土寸金
        return gb >= 10 ? String(format: "%.0fG", gb) : String(format: "%.1fG", gb)
    }

    /// 菜单栏按钮（监控面板定位弹窗用）
    var statusBarButton: NSStatusBarButton? {
        statusItem?.button
    }

    private static func formatNet(_ bytesPerSec: Double) -> String {
        let kb = bytesPerSec / 1024
        return kb >= 1024 ? String(format: "%.1fM", kb / 1024) : String(format: "%.0fK", kb)
    }

    // MARK: - 点击分派

    @objc private func statusItemClicked(_ sender: NSStatusBarButton) {
        let isRight = NSApp.currentEvent?.type == .rightMouseUp
        if !isRight, ModuleRegistry.shared.isEnabled("systemcare") {
            MonitorModule.shared.presentPanel(from: sender)
        } else {
            // 菜单顶部贴紧状态栏下缘（不再 +4 留空隙），x 对齐图标左缘，
            // 一次定位到位，避免 AppKit 二次修正产生的收缩跳动感
            menu.popUp(positioning: nil, at: NSPoint(x: 0, y: sender.bounds.height + 1), in: sender)
        }
    }

    /// 标准主菜单：accessory 应用不显示菜单栏，但 Cmd+Q/Cmd+C 等快捷键
    /// 经 mainMenu 分发——没有它，设置窗口成为 key 后这些快捷键全部失效
    private func installMainMenu() {
        let main = NSMenu()

        let appItem = NSMenuItem()
        main.addItem(appItem)
        let appMenu = NSMenu()
        appMenu.addItem(withTitle: "关于 iMac", action: #selector(NSApplication.orderFrontStandardAboutPanel(_:)), keyEquivalent: "")
        appMenu.addItem(.separator())
        let settings = appMenu.addItem(withTitle: "设置…", action: #selector(openSettings), keyEquivalent: ",")
        settings.target = self
        appMenu.addItem(.separator())
        appMenu.addItem(withTitle: "退出 iMac", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        appItem.submenu = appMenu

        let editItem = NSMenuItem()
        main.addItem(editItem)
        let editMenu = NSMenu(title: "编辑")
        editMenu.addItem(withTitle: "剪切", action: #selector(NSText.cut(_:)), keyEquivalent: "x")
        editMenu.addItem(withTitle: "拷贝", action: #selector(NSText.copy(_:)), keyEquivalent: "c")
        editMenu.addItem(withTitle: "粘贴", action: #selector(NSText.paste(_:)), keyEquivalent: "v")
        editMenu.addItem(withTitle: "全选", action: #selector(NSText.selectAll(_:)), keyEquivalent: "a")
        editItem.submenu = editMenu

        let windowItem = NSMenuItem()
        main.addItem(windowItem)
        let windowMenu = NSMenu(title: "窗口")
        windowMenu.addItem(withTitle: "最小化", action: #selector(NSWindow.performMiniaturize(_:)), keyEquivalent: "m")
        windowMenu.addItem(withTitle: "关闭", action: #selector(NSWindow.performClose(_:)), keyEquivalent: "w")
        windowItem.submenu = windowMenu

        NSApp.mainMenu = main
    }

    // MARK: - 菜单（右键弹出）

    private func buildMenu(into menu: NSMenu) {
        menu.removeAllItems()
        let permissions = PermissionManager.shared

        // 权限缺失提醒（置顶）
        if !permissions.accessibilityGranted {
            let item = NSMenuItem(
                title: "⚠️ 需要辅助功能权限——点击授权",
                action: #selector(requestAccessibility),
                keyEquivalent: ""
            )
            item.target = self
            menu.addItem(item)
            menu.addItem(.separator())
        }

        // 监控维护中心（清理中心窗口，所有维护功能都在里面）——菜单第一项。
        // 监控面板的入口在模块菜单项里（左键仍然是直达面板）
        if ModuleRegistry.shared.isEnabled("systemcare") {
            let centerItem = NSMenuItem(
                title: "监控维护中心",
                action: #selector(openMaintenanceCenter),
                keyEquivalent: ""
            )
            centerItem.target = self
            menu.addItem(centerItem)
            menu.addItem(.separator())
        }

        // 已启用模块：每个模块一个子菜单（模块名做标题），各模块的入口不混在一起
        let groups = ModuleRegistry.shared.activeMenuGroups
        if !groups.isEmpty {
            for group in groups {
                let item = NSMenuItem(title: group.module.displayName, action: nil, keyEquivalent: "")
                // 子菜单各有自己的 autoenablesItems（默认 true）：外层关掉不会
                // 带到子菜单，模块项的 target 会被自动校验拦掉、显示成灰色
                let submenu = NSMenu(title: group.module.displayName)
                submenu.autoenablesItems = false
                for entry in group.items {
                    submenu.addItem(entry)
                }
                item.submenu = submenu
                menu.addItem(item)
            }
            menu.addItem(.separator())
        }

        let settingsItem = NSMenuItem(
            title: "设置…",
            action: #selector(openSettings),
            keyEquivalent: ","
        )
        settingsItem.target = self
        menu.addItem(settingsItem)

        // 在线更新：探到新版本就直接开更新窗，否则打开「关于与更新」页检查
        if UpdateCoordinator.shared.isActive {
            let hasUpdate = UpdateCoordinator.shared.available != nil
            let updateItem = NSMenuItem(
                title: hasUpdate
                    ? "有新版本 \(UpdateCoordinator.shared.available?.displayVersionString ?? "")…"
                    : "检查更新…",
                action: hasUpdate ? #selector(showUpdate) : #selector(checkForUpdates),
                keyEquivalent: ""
            )
            updateItem.target = self
            menu.addItem(updateItem)
        }

        let aboutItem = NSMenuItem(
            title: "关于 iMac",
            action: #selector(NSApplication.orderFrontStandardAboutPanel(_:)),
            keyEquivalent: ""
        )
        aboutItem.target = NSApp
        menu.addItem(aboutItem)
        menu.addItem(.separator())

        let quitItem = NSMenuItem(
            title: "退出 iMac",
            action: #selector(NSApplication.terminate(_:)),
            keyEquivalent: "q"
        )
        menu.addItem(quitItem)
    }

    // MARK: - 动作

    #if DEBUG
    /// 把托盘右键菜单的结构写进 -menu.debugDumpLog <路径>（不弹出菜单）：
    /// 顶层项逐行，子菜单项缩进，带启用状态——验证按模块分组用
    private func debugDumpMenu() {
        buildMenu(into: menu)
        var lines: [String] = []
        for item in menu.items {
            if item.isSeparatorItem {
                lines.append("---")
                continue
            }
            lines.append("[\(item.isEnabled ? "on" : "off")] \(item.title)")
            for sub in item.submenu?.items ?? [] where !sub.isSeparatorItem {
                lines.append("    [\(sub.isEnabled ? "on" : "off")] \(sub.title)")
            }
        }
        let text = "[menu-debug]\n" + lines.joined(separator: "\n")
        NSLog("[iMac]%@", text)
        if let path = UserDefaults.standard.string(forKey: "menu.debugDumpLog"),
           let data = (text + "\n").data(using: .utf8) {
            // 整份覆盖写：一次自检对应一份完整结构
            try? data.write(to: URL(fileURLWithPath: path), options: .atomic)
        }
    }
    #endif

    @objc private func openSettings() {
        SettingsWindowController.shared.showWindow()
    }

    @objc private func checkForUpdates() {
        UpdateCoordinator.shared.checkOrShow()
    }

    @objc private func showUpdate() {
        UpdateCoordinator.shared.showUpdate()
    }

    @objc private func openMaintenanceCenter() {
        CleanModule.shared.openScanWindowPublic(page: .dashboard)
    }

    @objc private func requestAccessibility() {
        PermissionManager.shared.requestAccessibility()
    }
}

extension MenuBarCoordinator: NSMenuDelegate {
    func menuNeedsUpdate(_ menu: NSMenu) {
        buildMenu(into: menu)
    }
}
