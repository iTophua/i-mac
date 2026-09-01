import AppKit
import SwiftUI

/// 主控制台模块：侧栏导航主窗口（仪表盘/智能扫描/卸载器/磁盘可视化）。
/// 窗口打开期间 Dock 显示（DockPolicyManager 计数）。
@MainActor
final class ConsoleModule: NSObject, AppModule {
    static let shared = ConsoleModule()

    let id = "console"
    let displayName = "主控制台"
    let symbolName = "square.layout.3x3"

    private var window: NSWindow?

    private override init() {
        super.init()
    }

    func activate() {
        CommandRegistry.shared.register(
            CommandRegistry.Command(
                id: "console.open",
                title: "打开主控制台",
                subtitle: "仪表盘 · 智能扫描 · 卸载器 · 磁盘可视化",
                symbolName: "square.layout.3x3",
                keywords: ["console", "zkzt", "控制台", "dashboard", "uninstall", "卸载", "lens"]
            ) { [weak self] in
                self?.openConsole()
            }
        )
    }

    func deactivate() {
        window?.close()
        CommandRegistry.shared.unregister(id: "console.open")
    }

    func menuItems() -> [NSMenuItem] {
        let item = NSMenuItem(
            title: "打开主控制台…",
            action: #selector(openConsoleFromMenu),
            keyEquivalent: ""
        )
        item.target = self
        return [item]
    }

    // MARK: - 窗口

    @objc private func openConsoleFromMenu() {
        openConsole()
    }

    func openConsole() {
        if window == nil {
            let window = NSWindow(
                contentRect: NSRect(x: 0, y: 0, width: 980, height: 640),
                styleMask: [.titled, .closable, .miniaturizable, .resizable],
                backing: .buffered,
                defer: false
            )
            window.title = "iMac 控制台"
            window.contentView = NSHostingView(rootView: ConsoleView())
            window.setFrameAutosaveName("iMacConsoleWindow")
            window.delegate = self
            window.isReleasedWhenClosed = false
            self.window = window
        }
        NSApp.activate(ignoringOtherApps: true)
        window?.makeKeyAndOrderFront(nil)
        DockPolicyManager.shared.push()
    }
}

// MARK: - 窗口关闭 → Dock 计数归还

extension ConsoleModule: NSWindowDelegate {
    nonisolated func windowWillClose(_ notification: Notification) {
        Task { @MainActor in
            DockPolicyManager.shared.pop()
        }
    }
}
