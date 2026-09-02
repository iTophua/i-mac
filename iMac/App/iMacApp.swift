import AppKit
import SwiftUI

/// iMac 主入口。
/// LSUIElement 应用（无 Dock 图标），驻留菜单栏（唯一图标由 MenuBarCoordinator 管理）；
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
    func applicationDidFinishLaunching(_ notification: Notification) {
        // 各功能模块在此注册（刘海/菜单栏移植在后续版本接入）
        ModuleRegistry.shared.register(ClipboardModule.shared)
        ModuleRegistry.shared.register(CleanModule.shared)
        ModuleRegistry.shared.register(LauncherModule.shared)
        ModuleRegistry.shared.register(ScreenshotModule.shared)
        ModuleRegistry.shared.register(TranslateModule.shared)
        ModuleRegistry.shared.register(TerminalModule.shared)
        ModuleRegistry.shared.register(MonitorModule.shared)
        ModuleRegistry.shared.register(ConsoleModule.shared)
        ModuleRegistry.shared.register(NotchModule.shared)
        ModuleRegistry.shared.register(MenuBarModule.shared)

        // 唯一菜单栏图标：左键监控面板，右键功能菜单
        MenuBarCoordinator.shared.start()
    }
}

