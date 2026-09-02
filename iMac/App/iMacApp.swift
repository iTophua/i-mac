import AppKit
import SwiftUI

/// iMac 主入口。
/// LSUIElement 应用（无 Dock 图标），驻留菜单栏（唯一图标由 MenuBarCoordinator 管理）。
/// macOS 26 实测：SwiftUI @main（App/Scene）生命周期下创建的 NSStatusItem 不会被
/// 菜单栏装配（最小 SwiftUI 探针可复现；纯 AppKit 入口正常）——故用纯 AppKit 入口。
/// AppDelegate 继承 Atoll 的 AppDelegate：super.applicationDidFinishLaunching
/// 会创建刘海窗口并初始化 Atoll 全部管理器（媒体/锁屏/手势/设置等），
/// iMac 自有模块在其后注册。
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
final class iMacAppDelegate: AppDelegate {
    static var keepAlive: iMacAppDelegate?

    override func applicationDidFinishLaunching(_ notification: Notification) {
        // Atoll 完整启动：刘海窗口创建、LockScreen/Music/Shelf 等管理器初始化
        super.applicationDidFinishLaunching(notification)

        // iMac 自有功能模块（剪贴板/启动台/终端/截图/翻译/监控/清理/卸载器/菜单栏管理）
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

    /// imac:// 深链入口（自动化/快捷方式/自测通道），其余 URL 交给 Atoll（Shelf 文件拖入）
    /// 路由表：imac://<command-id>（对应 CommandRegistry 注册的命令 id，点分隔转横线）
    /// 常用：imac://launcher / clipboard.openPanel / clean.smartScan / terminal.toggle /
    ///       monitor.panel / console.open / translate.input / screenshot.start
    override func application(_ application: NSApplication, open urls: [URL]) {
        let imacURLs = urls.filter { $0.scheme == "imac" }
        for url in imacURLs {
            let host = url.host ?? url.pathComponents.dropFirst().first ?? ""
            let commandID = host.replacingOccurrences(of: "-", with: ".")
            guard !commandID.isEmpty else { continue }

            // 特例：imac://launcher 直接唤出启动台面板（不是命令面板）
            if commandID == "launcher" {
                LauncherModule.shared.togglePublic()
                continue
            }
            CommandRegistry.shared.perform(id: commandID)

            // 深链参数：imac://settings-open?module=<id> 打开设置并直达模块详情页
            if let comps = URLComponents(url: url, resolvingAgainstBaseURL: false),
               let moduleID = comps.queryItems?.first(where: { $0.name == "module" })?.value {
                NotificationCenter.default.post(name: .iMacOpenModuleSettings, object: moduleID)
            }
        }
        // 非 imac URL（文件/shelf）仍走 Atoll 原生处理
        let others = urls.filter { $0.scheme != "imac" }
        if !others.isEmpty {
            super.application(application, open: others)
        }
    }
}
