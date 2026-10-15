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

        // 显式装配应用图标：绕过 iconservices 缓存。开发期固定签名路径下系统缓存
        // 不随 icns 更新失效，设置窗口/关于面板/Dock 会一直显示旧图。
        if let iconURL = Bundle.main.url(forResource: "icon", withExtension: "icns"),
           let icon = NSImage(contentsOf: iconURL) {
            NSApp.applicationIconImage = icon
        }

        // iMac 自有功能模块（剪贴板/启动台/终端/截图/翻译/系统维护/菜单栏管理/灵动岛）
        ModuleRegistry.shared.register(ClipboardModule.shared)
        ModuleRegistry.shared.register(LauncherModule.shared)
        ModuleRegistry.shared.register(ScreenshotModule.shared)
        ModuleRegistry.shared.register(TranslateModule.shared)
        ModuleRegistry.shared.register(TerminalModule.shared)
        ModuleRegistry.shared.register(SystemCareModule.shared)
        ModuleRegistry.shared.register(NotchModule.shared)
        ModuleRegistry.shared.register(MenuBarModule.shared)

        // 唯一菜单栏图标（模块之后创建：菜单内容包含各模块入口）
        MenuBarCoordinator.shared.start()

        // 防休眠启动恢复：上次开着则重建 IOPMAssertion（进程退出断言即失效）
        CaffeineManager.shared.refresh()
    }

    /// imac:// 深链入口（自动化/快捷方式/自测通道），其余 URL 交给 Atoll（Shelf 文件拖入）
    /// 路由表：imac://<command-id>（对应 CommandRegistry 注册的命令 id，点分隔转横线）
    /// 常用：imac://launcher / clipboard.openPanel / clean.smartScan / terminal.toggle /
    ///       monitor.panel / console.open / translate.input / screenshot.start
    override func application(_ application: NSApplication, open urls: [URL]) {
        // 深链去重：macOS 对 open URL 存在双投递（Apple 事件 + NSApp delegate
        // 各一次，实测同 URL 252ms 内到达两次——toggle 类命令会藏了又显，
        // 启动台深链"时灵时不灵"的根因）。同 URL 800ms 内只处理一次
        let now = Date().timeIntervalSince1970
        let deduped = urls.filter { url in
            guard url.scheme == "imac" else { return true }
            if let last = lastDeepLinkTimes[url.absoluteString], now - last < 0.8 {
                return false
            }
            lastDeepLinkTimes[url.absoluteString] = now
            return true
        }
        urls.forEach { url in // 清理过期记录，防字典无限增长
            if let last = lastDeepLinkTimes[url.absoluteString], now - last >= 0.8 {
                lastDeepLinkTimes.removeValue(forKey: url.absoluteString)
            }
        }

        let imacURLs = deduped.filter { $0.scheme == "imac" }
        for url in imacURLs {
            let host = url.host ?? url.pathComponents.dropFirst().first ?? ""
            let commandID = host.replacingOccurrences(of: "-", with: ".")
            guard !commandID.isEmpty else { continue }

            // 特例：imac://launcher 直接唤出启动台面板（不是命令面板）
            if commandID == "launcher" {
                LauncherModule.shared.togglePublic()
                continue
            }
            // 深链参数：imac://settings-open?module=<id> 打开设置并直达模块详情页。
            // 可选 &page=<子页>（菜单栏管理专用，直达其二级页，如 layout/advanced）。
            // 先写路由再开窗（窗口首次创建时 Hub 尚未订阅通知，post 会丢）
            if let comps = URLComponents(url: url, resolvingAgainstBaseURL: false) {
                let items = comps.queryItems ?? []
                if let moduleID = items.first(where: { $0.name == "module" })?.value {
                    iMacSettingsRouter.shared.selectedID = moduleID
                }
                if let page = items.first(where: { $0.name == "page" })?.value {
                    // 菜单栏管理二级页直达：root 用 @AppStorage 读取（持久化，
                    // 视图重建/窗口已开场景都生效）
                    UserDefaults.standard.set(page, forKey: "menubar.settings.subpage")
                }
            }
            CommandRegistry.shared.perform(id: commandID)
        }
        // 非 imac URL（文件/shelf）仍走 Atoll 原生处理
        let others = deduped.filter { $0.scheme != "imac" }
        if !others.isEmpty {
            super.application(application, open: others)
        }
    }

    /// 深链去重表（url → 上次处理时间；见 application(_:open:) 注释）
    private var lastDeepLinkTimes: [String: TimeInterval] = [:]
}
