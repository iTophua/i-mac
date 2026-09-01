import AppKit
import Combine
import SwiftUI

/// 菜单栏协调器：统一管理唯一的菜单栏图标。
/// 左键 → 监控面板（若监控模块启用），右键 → 应用功能菜单。
/// 图标归 App 层所有，模块开关不影响图标存亡。
@MainActor
final class MenuBarCoordinator: NSObject, NSMenuDelegate {
    static let shared = MenuBarCoordinator()

    private var statusItem: NSStatusItem?
    private var cancellables: Set<AnyCancellable> = []

    private override init() {
        super.init()
    }

    func start() {
        let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        item.button?.image = NSImage(
            systemSymbolName: "gauge.with.dots.needle.50percent",
            accessibilityDescription: "iMac"
        )
        item.button?.sendAction(on: [.leftMouseUp, .rightMouseUp])
        item.button?.action = #selector(handleClick)
        item.button?.target = self
        statusItem = item

        // 标题实时显示 CPU%（仅监控模块启用时）
        MetricsCollector.shared.$latest
            .receive(on: DispatchQueue.main)
            .sink { [weak self] snapshot in
                guard let self, let button = self.statusItem?.button else { return }
                if ModuleRegistry.shared.isEnabled("monitor") {
                    button.title = "\(Int(snapshot.cpuUsage * 100))%"
                } else {
                    button.title = ""
                }
            }
            .store(in: &cancellables)
    }

    /// 菜单栏按钮（监控模块定位弹窗用）
    var statusBarButton: NSStatusBarButton? {
        statusItem?.button
    }

    // MARK: - 点击分发

    @objc private func handleClick() {
        guard let event = NSApp.currentEvent else { return }
        guard let button = statusItem?.button else { return }

        if event.type == .rightMouseUp {
            showMenu(from: button)
        } else {
            // 左键：监控面板（模块启用时），否则退化为菜单
            if ModuleRegistry.shared.isEnabled("monitor") {
                MonitorModule.shared.presentPanel(from: button)
            } else {
                showMenu(from: button)
            }
        }
    }

    // MARK: - 应用菜单（右键）

    private func showMenu(from button: NSStatusBarButton) {
        let menu = NSMenu()
        menu.delegate = self
        statusItem?.menu = menu // 挂载后系统自动在按钮旁弹出
        menu.popUp(positioning: nil, at: .zero, in: button)
        // popUp 返回后解除挂载，恢复按钮 action 响应
        DispatchQueue.main.async { [weak self] in
            self?.statusItem?.menu = nil
        }
    }

    func menuNeedsUpdate(_ menu: NSMenu) {
        menu.removeAllItems()
        buildMenu(into: menu)
    }

    private func buildMenu(into menu: NSMenu) {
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

        // 监控面板（左键直达，菜单里也保留入口）
        if ModuleRegistry.shared.isEnabled("monitor") {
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
        SettingsWindowController.shared.show()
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
