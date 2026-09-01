import AppKit
import SwiftUI

/// iMac 主入口。
/// LSUIElement 应用（无 Dock 图标），驻留菜单栏；
/// 各功能模块后续经 ModuleRegistry 注册启用。
@main
struct iMacApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate

    var body: some Scene {
        Settings {
            EmptyView()
        }
    }
}

final class AppDelegate: NSObject, NSApplicationDelegate {
    private var statusItemController: StatusItemController?

    func applicationDidFinishLaunching(_ notification: Notification) {
        statusItemController = StatusItemController()
        statusItemController?.start()
    }
}

/// 菜单栏驻留入口（当前为骨架占位，后续接入各模块与设置窗口）。
@MainActor
final class StatusItemController: NSObject {
    private var statusItem: NSStatusItem?

    func start() {
        let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        item.button?.image = NSImage(
            systemSymbolName: "circle.grid.2x2",
            accessibilityDescription: "iMac"
        )
        item.menu = buildMenu()
        statusItem = item
    }

    func stop() {
        if let statusItem {
            NSStatusBar.system.removeStatusItem(statusItem)
        }
        statusItem = nil
    }

    private func buildMenu() -> NSMenu {
        let menu = NSMenu()

        let aboutItem = NSMenuItem(
            title: "关于 iMac",
            action: #selector(NSApplication.orderFrontStandardAboutPanel(_:)),
            keyEquivalent: ""
        )
        menu.addItem(aboutItem)
        menu.addItem(.separator())

        // WP3+ 接入：设置窗口、各模块入口
        let settingsItem = NSMenuItem(title: "设置…", action: nil, keyEquivalent: ",")
        settingsItem.isEnabled = false
        menu.addItem(settingsItem)
        menu.addItem(.separator())

        let quitItem = NSMenuItem(
            title: "退出 iMac",
            action: #selector(NSApplication.terminate(_:)),
            keyEquivalent: "q"
        )
        menu.addItem(quitItem)
        return menu
    }
}
