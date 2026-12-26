import AppKit
import Defaults
import KeyboardShortcuts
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
        // AI Agent Hook 命令行：`iMac --agent-hook claude` 读 stdin JSON 转发给本机桥接，不启动 GUI
        if IslandAgentHookCLI.runIfRequested() { return }
        // 灵动岛的偏好键从带点的旧名搬到不带点的新名。必须是第一句：本进程里任何地方
        // 读这些键（含 Atoll 启动时顺着读到的）都得读到搬完之后的值
        IslandDefaultsMigration.run()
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
        //（灵动岛模块持久化关闭时先置抑制位：引擎不起、窗口不建不显——
        // 之后 register → deactivate 走运行中关闭的同一条路径）
        if !ModuleRegistry.shared.isEnabled(NotchModule.shared.id) {
            notchSuppressed = true
        }
        #if DEBUG
        // 自测：`-imac.audioTapPID <pid>` 把指定进程纳入音频 tap（命令行工具 afplay 没有
        // bundle id，不在目标名单里；指定进程不需要授权）。`-imac.audioTapAll` 是采全部
        // 进程的全局 tap，可能触发系统的授权提示，只在对授权心里有数时用
        let arguments = CommandLine.arguments
        if arguments.contains("-imac.audioTapAll") { AudioTap.debugCaptureAll = true }
        if let index = arguments.firstIndex(of: "-imac.audioTapPID"), index + 1 < arguments.count,
           let pid = Int32(arguments[index + 1]) {
            AudioTap.debugTapPID = pid
        }
        // 自测对照：`-imac.legacyHome` 让主页退回上游原来的固定一行（不进小组件板）
        if arguments.contains("-imac.legacyHome") { IslandBoardState.shared.debugForceLegacy = true }
        #endif
        super.applicationDidFinishLaunching(notification)

        // 关停 Atoll 的第二套全局热键。它用 KeyboardShortcuts 库注册，与 iMac
        // 自研 HotkeyCenter 并行存在且互不知情，键位（⌘⇧P 取色器 / ⌘⇧A 屏幕助手 /
        // ⌘⇧T 计时器 / ⌘⇧I 展开岛 / ⌘⇧H 速览 / ⌘F1·F2 背光）从不出现在 iMac
        // 快捷键设置页，只能进 Atoll 原生设置页深层改——实际是幽灵键位：按下去
        // 不知道是谁响应，还会抢 iMac 截图默认键 ⌘⇧A。全局键位统一交还
        // HotkeyCenter 一套管理。
        // 两个开关都要落：Defaults 让 Atoll 设置页的"启用快捷键"同步显示为关
        // （否则用户随手打开即复活整套键位），isEnabled 是库的全局总闸。
        Defaults[.enableShortcuts] = false
        KeyboardShortcuts.isEnabled = false

        // 显式装配应用图标：绕过 iconservices 缓存。开发期固定签名路径下系统缓存
        // 不随 icns 更新失效，设置窗口/关于面板/Dock 会一直显示旧图。
        if let iconURL = Bundle.main.url(forResource: "icon", withExtension: "icns"),
           let icon = NSImage(contentsOf: iconURL) {
            NSApp.applicationIconImage = icon
        }

        // iMac 自有功能模块（剪贴板/启动台/终端/截图/翻译/系统维护/菜单栏管理/灵动岛/插件）
        ModuleRegistry.shared.register(ClipboardModule.shared)
        ModuleRegistry.shared.register(LauncherModule.shared)
        ModuleRegistry.shared.register(ScreenshotModule.shared)
        ModuleRegistry.shared.register(TranslateModule.shared)
        ModuleRegistry.shared.register(TerminalModule.shared)
        ModuleRegistry.shared.register(SystemCareModule.shared)
        ModuleRegistry.shared.register(NotchModule.shared)
        ModuleRegistry.shared.register(PluginModule.shared)

        // 在线更新（装在 /Applications 的副本才启用；开发构建不参与）。
        // 要排在菜单栏图标之前：托盘菜单和启动台入口按它是否启用来决定挂不挂「检查更新」
        UpdateCoordinator.shared.start()

        // 唯一菜单栏图标（模块之后创建：菜单内容包含各模块入口）
        MenuBarCoordinator.shared.start()

        // 防休眠启动恢复：上次开着则重建 IOPMAssertion（进程退出断言即失效）
        CaffeineManager.shared.refresh()

        #if DEBUG
        // 自测侧信道（见 DebugCommandBridge）：与正式版并行跑时靠它接收自测命令
        DebugCommandBridge.shared.install()
        #endif
    }

    /// imac:// 深链入口（自动化/快捷方式/自测通道），其余 URL 交给 Atoll（Shelf 文件拖入）
    /// 路由表：imac://<command-id>（对应 CommandRegistry 注册的命令 id，点分隔转横线）
    /// 常用：imac://launcher / clipboard.openPanel / clean.center / clean.smartScan / terminal.toggle /
    ///       monitor.panel / translate.input / screenshot.start
    /// 实时活动开放接口：imac://live/start|update|end?identifier=…&title=…&detail=…&progress=0…1&seconds=…&value=…&color=…
    ///（不是命令，见 IslandLiveActivityCenter）
    override func application(_ application: NSApplication, open urls: [URL]) {
        // 深链去重：macOS 对 open URL 存在双投递（Apple 事件 + NSApp delegate
        // 各一次，实测同 URL 252ms 内到达两次——toggle 类命令会藏了又显，
        // 启动台深链"时灵时不灵"的根因）。同 URL 800ms 内只处理一次
        //（实时活动 imac://live/… 用 300ms 的短窗：刚够吃掉那一次双投递，又不吞半秒一拍的进度更新）
        let now = Date().timeIntervalSince1970
        let deduped = urls.filter { url in
            guard url.scheme == "imac" else { return true }
            let window: TimeInterval = IslandLiveActivityCenter.isLiveActivityURL(url) ? 0.3 : 0.8
            if let last = lastDeepLinkTimes[url.absoluteString], now - last < window {
                return false
            }
            lastDeepLinkTimes[url.absoluteString] = now
            return true
        }
        // 清理过期记录，防字典无限增长（整张表扫，不只当前这一批）
        lastDeepLinkTimes = lastDeepLinkTimes.filter { now - $0.value < 0.8 }

        let imacURLs = deduped.filter { $0.scheme == "imac" }
        // 双击 .imacpkg / .zip 插件包（Finder 关联打开）：解包 + 权限确认安装。
        // 插件模块停用时忽略（无安装去向）
        let packageURL = deduped.first { url in
            guard url.isFileURL else { return false }
            let ext = url.pathExtension.lowercased()
            return ext == "imacpkg" || ext == "zip"
        }
        if let packageURL, PluginStore.shared.moduleEnabled {
            Task { @MainActor in
                PluginPackageInstaller.confirmAndInstall(packageURL)
            }
        }

        for url in imacURLs {
            // 实时活动开放接口：imac://live/start|update|end?...（不是命令面板里的命令，单独路由；
            // 没有主机名的 imac:///live/... 也认，见 IslandLiveActivityCenter.isLiveActivityURL）
            if IslandLiveActivityCenter.isLiveActivityURL(url) {
                IslandLiveActivityCenter.shared.handle(url: url)
                continue
            }
            let host = url.host ?? url.pathComponents.dropFirst().first ?? ""
            let commandID = host.replacingOccurrences(of: "-", with: ".")
            guard !commandID.isEmpty else { continue }

            // 特例：imac://launcher 直接唤出启动台面板（不是命令面板）
            if commandID == "launcher" {
                LauncherModule.shared.togglePublic()
                continue
            }
            #if DEBUG
            // 自检：imac://launcher-debugshot?path=/tmp/… 截当前启动台面板（主题/布局验证）
            if commandID == "launcher.debugshot",
               let comps = URLComponents(url: url, resolvingAgainstBaseURL: false),
               let path = (comps.queryItems ?? []).first(where: { $0.name == "path" })?.value {
                LauncherModule.shared.debugShotSelf(path: path)
                continue
            }
            // 自检：imac://launcher-debugcards?set=modules|pages 把一组指定的入口卡片钉进面板
            if commandID == "launcher.debugcards",
               let comps = URLComponents(url: url, resolvingAgainstBaseURL: false),
               let set = (comps.queryItems ?? []).first(where: { $0.name == "set" })?.value {
                LauncherModule.shared.debugShowCards(set: set)
                continue
            }
            // 自检：imac://launcher-debugsearch?q=<词>&path=/tmp/… 搜一次，
            // 把前几条结果的标题追加写进 path（不开面板、不往面板里打字）
            if commandID == "launcher.debugsearch",
               let comps = URLComponents(url: url, resolvingAgainstBaseURL: false),
               let query = (comps.queryItems ?? []).first(where: { $0.name == "q" })?.value,
               let path = (comps.queryItems ?? []).first(where: { $0.name == "path" })?.value {
                LauncherModule.shared.debugSearchSelf(query: query, path: path)
                continue
            }
            // 自检：imac://monitor-debugscreen?n=<序号> 把监控面板的「鼠标所在屏」固定成
            // 第 n 块屏（n=-1 取消）——多屏开合自检用，配合 imac://monitor-panel 开合
            if commandID == "monitor.debugscreen",
               let comps = URLComponents(url: url, resolvingAgainstBaseURL: false),
               let raw = (comps.queryItems ?? []).first(where: { $0.name == "n" })?.value,
               let index = Int(raw) {
                MonitorModule.shared.debugPinScreen(index: index >= 0 ? index : nil)
                continue
            }
            // 自检：imac://monitor-debugcard?c=memory|storage|battery|cpu|network|bluetooth|none
            // 切换监控面板展开的二级详情卡，便于不注入鼠标点击直接核对真实详情页布局
            if commandID == "monitor.debugcard",
               let comps = URLComponents(url: url, resolvingAgainstBaseURL: false),
               let raw = (comps.queryItems ?? []).first(where: { $0.name == "c" })?.value {
                let card: MonitorPanelState.Card? = switch raw {
                case "storage": .storage
                case "memory": .memory
                case "battery": .battery
                case "cpu": .cpu
                case "network": .network
                case "bluetooth": .bluetooth
                default: nil
                }
                MonitorPanelState.shared.selectedCard = card
                continue
            }
            #endif
            // 深链参数：imac://settings-open?module=<id> 打开设置并直达模块详情页。
            // 可选 &page=<子页>：灵动岛用（左栏页的 id 或 detail:子页 id，直接落到那一页）。
            // 先写路由再开窗（窗口首次创建时 Hub 尚未订阅通知，post 会丢）
            if let comps = URLComponents(url: url, resolvingAgainstBaseURL: false) {
                let items = comps.queryItems ?? []
                if let moduleID = items.first(where: { $0.name == "module" })?.value {
                    iMacSettingsRouter.shared.selectedID = moduleID
                    // &page=<左栏页的 id | detail:子页 id>：灵动岛的设置直接落到某一页（从岛上跳过去时用）
                    if moduleID == "notch",
                       let page = items.first(where: { $0.name == "page" })?.value,
                       let route = IslandSettingsRouter.shared.route(named: page) {
                        IslandSettingsRouter.shared.go(to: route)
                    }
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
