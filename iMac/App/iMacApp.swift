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
    /// imac:// 深链入口（自动化/快捷方式/自测通道）
    /// 路由表：imac://<command-id>（对应 CommandRegistry 注册的命令 id，点分隔转横线）
    /// 常用：launcher?（见下） / clipboard.openPanel / clean.smartScan / terminal.toggle /
    ///       monitor.panel / console.open / translate.input / screenshot.start
    func application(_ application: NSApplication, open urls: [URL]) {
        guard let url = urls.first, url.scheme == "imac" else { return }
        let host = url.host ?? url.pathComponents.dropFirst().first ?? ""
        let commandID = host.replacingOccurrences(of: "-", with: ".")
        guard !commandID.isEmpty else { return }

        // 特例：imac://launcher 直接唤出启动台面板（不是命令面板）
        if commandID == "launcher" {
            LauncherModule.shared.togglePublic()
            return
        }
        CommandRegistry.shared.perform(id: commandID)
    }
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

