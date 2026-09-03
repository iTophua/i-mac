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

        let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        // 显式 autosaveName：避免系统按创建顺序分配 Item-N 键，
        // 多次重启/多屏坐标变化时把位置持久化到屏幕外（曾出现 x=5866 导致图标永不显示）
        item.autosaveName = "iMac.MainIcon"
        statusItem = item
        buildMenu(into: menu)

        guard let button = item.button else { return }
        button.image = NSImage(
            systemSymbolName: "gauge.with.dots.needle.50percent",
            accessibilityDescription: "iMac"
        )
        item.isVisible = true

        // 左/右键分派：不挂 item.menu（系统会拦截左键），改为按钮统一接收
        button.target = self
        button.action = #selector(statusItemClicked(_:))
        button.sendAction(on: [.leftMouseUp, .rightMouseUp])

        // 托盘标题按显示模式（设置 Hub 可选：仅图标/CPU/网速），监控模块启用时生效
        let titleSink = MetricsCollector.shared.$latest
            .receive(on: DispatchQueue.main)
            .sink { [weak self] snapshot in
                guard let self, let button = self.statusItem?.button else { return }
                guard ModuleRegistry.shared.isEnabled("systemcare") else {
                    button.title = ""
                    return
                }
                let mode = UserDefaults.standard.string(forKey: "tray.displayMode") ?? "cpu"
                switch mode {
                case "icon":
                    button.title = ""
                case "net":
                    button.title = Self.formatNet(snapshot.networkDownBytesPerSec)
                default:
                    button.title = "\(Int(snapshot.cpuUsage * 100))%"
                }
            }
            titleSink.store(in: &cancellables)


        // 显示模式切换无需专门监听：指标周期推送时按当前模式重算标题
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
            menu.popUp(positioning: nil, at: NSPoint(x: 0, y: sender.bounds.height + 4), in: sender)
        }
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

        // 监控面板（左键直达项也保留在菜单，供监控未启用习惯右键的用户）
        if ModuleRegistry.shared.isEnabled("systemcare") {
            let monitorItem = NSMenuItem(
                title: "系统监控面板",
                action: #selector(openMonitorPanel),
                keyEquivalent: ""
            )
            monitorItem.target = self
            menu.addItem(monitorItem)
            menu.addItem(.separator())
        }

        // 已启用模块的菜单项
        let moduleItems = ModuleRegistry.shared.activeMenuItems
        if !moduleItems.isEmpty {
            for item in moduleItems {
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

    @objc private func openSettings() {
        SettingsWindowController.shared.showWindow()
    }

    @objc private func openMonitorPanel() {
        if let button = statusItem?.button {
            MonitorModule.shared.presentPanel(from: button)
        }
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
