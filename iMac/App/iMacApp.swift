import AppKit
import SwiftUI

/// iMac 主入口。
/// LSUIElement 应用（无 Dock 图标），驻留菜单栏；
/// 各功能模块经 ModuleRegistry 注册启用，设置窗口承载配置。
@main
struct iMacApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate

    var body: some Scene {
        Settings {
            EmptyView()
        }
    }
}

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    private var statusItemController: StatusItemController?

    func applicationDidFinishLaunching(_ notification: Notification) {
        // 各功能模块在此注册（WP4+ 陆续接入：清洁/启动台/截图/翻译/终端/监控…）
        ModuleRegistry.shared.register(ClipboardModule.shared)
        ModuleRegistry.shared.register(CleanModule.shared)
        ModuleRegistry.shared.register(LauncherModule.shared)
        ModuleRegistry.shared.register(ScreenshotModule.shared)
        ModuleRegistry.shared.register(TranslateModule.shared)
        ModuleRegistry.shared.register(TerminalModule.shared)
        ModuleRegistry.shared.register(MonitorModule.shared)
        statusItemController = StatusItemController()
        statusItemController?.start()
    }
}

/// 菜单栏驻留入口：菜单每次打开时按当前模块状态重建。
@MainActor
final class StatusItemController: NSObject, NSMenuDelegate {
    private var statusItem: NSStatusItem?

    func start() {
        let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        item.button?.image = NSImage(
            systemSymbolName: "circle.grid.2x2",
            accessibilityDescription: "iMac"
        )
        let menu = NSMenu()
        menu.delegate = self
        item.menu = menu
        statusItem = item
    }

    func stop() {
        if let statusItem {
            NSStatusBar.system.removeStatusItem(statusItem)
        }
        statusItem = nil
    }

    // MARK: - NSMenuDelegate（菜单每次展开时重建，保持权限/模块状态新鲜）

    func menuNeedsUpdate(_ menu: NSMenu) {
        menu.removeAllItems()
        buildMenu(into: menu)
    }

    // MARK: - 菜单构建

    private func buildMenu(into menu: NSMenu) {
        let permissions = PermissionManager.shared

        // 权限缺失提醒（置顶，确保可见）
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

    @objc private func requestAccessibility() {
        PermissionManager.shared.requestAccessibility()
    }
}
