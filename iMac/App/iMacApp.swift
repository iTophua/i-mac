import AppKit
import SwiftUI

/// iMac 主入口。
/// LSUIElement 应用（无 Dock 图标），驻留菜单栏（唯一图标由 MenuBarCoordinator 管理）。
/// macOS 26 实测：SwiftUI @main（App/Scene）生命周期下创建的 NSStatusItem 不会被
/// 菜单栏装配（最小 SwiftUI 探针可复现；纯 AppKit 入口正常）——故用纯 AppKit 入口。
/// 全部 UI 均经 NSHostingView 手动挂载，无 Scene 依赖。
@main
enum iMacMain {
    static func main() {
        let app = NSApplication.shared
        let delegate = iMacAppDelegate()
        app.delegate = delegate
        iMacAppDelegate.keepAlive = delegate
        app.setActivationPolicy(.accessory)
        app.run()
    }
}

@MainActor
final class iMacAppDelegate: NSObject, NSApplicationDelegate {
    static var keepAlive: iMacAppDelegate?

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

        // 唯一菜单栏图标（模块之后创建：菜单内容包含各模块入口）
        MenuBarCoordinator.shared.start()
    }
}

