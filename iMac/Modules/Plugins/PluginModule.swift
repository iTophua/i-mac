import AppKit
import SwiftUI

/// 插件模块：uTools 式 web 插件宿主（启动台关键字触发 + WKWebView +
/// imac.* JS 桥）。插件本体在独立仓库 i-mac-plugins 维护。
///
/// 资源模型（对应设置页头部总开关 = ModuleRegistry 模块开关）：
/// - activate：一次磁盘扫描 + 命令注册，无常驻定时器；
/// - deactivate：清列表/撤命令/退插件态/断 WebView——关闭即零资源。
@MainActor
final class PluginModule: AppModule {
    static let shared = PluginModule()

    let id = "plugins"
    let displayName = "插件"
    let symbolName = "puzzlepiece.extension"

    private let store = PluginStore.shared

    private init() {}

    func activate() {
        store.rescan()
        #if DEBUG
        // 自检通道（发布构建里没有）：imac://plugins-debugstate —— 把扫描结果追加到
        // 启动参数 -plugins.debugStateLog 指定的文件（NSLog 在 log show 里读不到）
        CommandRegistry.shared.register(
            CommandRegistry.Command(
                id: "plugins.debugstate",
                title: "插件自检·状态",
                subtitle: "插件 · 开发自测",
                symbolName: "puzzlepiece.extension",
                keywords: ["debug", "插件自检"]
            ) { [weak self] in self?.debugLogState() }
        )
        // 自检收尾：退出当前插件态。深链能打开插件面板，但没有深链能退——
        // 自检开完不退的话，用户下次呼出启动台看到的是脚本留下的那个插件
        CommandRegistry.shared.register(
            CommandRegistry.Command(
                id: "plugins.debugclose",
                title: "插件自检·退出插件态",
                subtitle: "插件 · 开发自测",
                symbolName: "puzzlepiece.extension",
                keywords: ["debug", "插件自检"]
            ) { [weak self] in self?.debugCloseActiveSession() }
        )
        // 自检：imac://plugins-debugconfirm —— 把写 hosts 的原生确认框原样摆出来
        // （真实 hosts + 停用一条的假改动，不写入，几秒后自动收起），核对层级和排版
        CommandRegistry.shared.register(
            CommandRegistry.Command(
                id: "plugins.debugconfirm",
                title: "插件自检·hosts 确认框预览",
                subtitle: "插件 · 开发自测",
                symbolName: "puzzlepiece.extension",
                keywords: ["debug", "插件自检"]
            ) { PluginHostsAccess.debugPreviewConfirm() }
        )
        #endif
    }

    func deactivate() {
        store.shutdown()
        #if DEBUG
        CommandRegistry.shared.unregister(id: "plugins.debugstate")
        CommandRegistry.shared.unregister(id: "plugins.debugclose")
        CommandRegistry.shared.unregister(id: "plugins.debugconfirm")
        #endif
    }

    #if DEBUG
    private func debugCloseActiveSession() {
        PluginRuntime.shared.closeActiveSession()
        LauncherModule.shared.hide()
    }

    private func debugLogState() {
        let listed = store.plugins.map {
            "\($0.id)(\($0.isDev ? "dev" : "installed")\(store.isPluginEnabled($0) ? "" : ",off"))"
        }
        // 启动台去重的探针跟在状态行末尾：部署自检据此确认「插件整体条目」没有和
        // 插件的同名命令重复出现（见 LauncherViewModel.debugAliasProbe）
        let launcher = store.moduleEnabled
            ? LauncherViewModel.debugAliasProbe(store.plugins.filter { store.isPluginEnabled($0) })
            : "launcher=-"
        let line = "[plugins-debug] moduleEnabled=\(store.moduleEnabled ? 1 : 0) count=\(store.plugins.count) plugins=\(listed) devPaths=\(store.devPaths.count) session=\(PluginRuntime.shared.session?.plugin.id ?? "-") subInput=\(PluginRuntime.shared.subInputPlaceholder == nil ? 0 : 1) pageError=\(PluginRuntime.shared.pageError == nil ? 0 : 1) pluginCommands=\(CommandRegistry.shared.commands.filter { $0.id.hasPrefix("plugin.") }.count) policy=\(NSApp.activationPolicy().rawValue) \(launcher)"
        NSLog("[iMac]%@", line)
        guard let path = UserDefaults.standard.string(forKey: "plugins.debugStateLog") else { return }
        // 页面自己打的最近几条日志跟在状态行后面：自检时能看见插件页面到底读到了什么
        let console = PluginRuntime.shared.logs.suffix(5)
            .map { "[\($0.level)] \($0.message)" }
            .joined(separator: " || ")
        let text = Date().formatted(date: .omitted, time: .standard) + " " + line + "\n"
            + (console.isEmpty ? "" : "  console=" + console + "\n")
        guard let data = text.data(using: .utf8) else { return }
        if let handle = FileHandle(forWritingAtPath: path) {
            handle.seekToEndOfFile()
            handle.write(data)
            handle.closeFile()
        } else {
            FileManager.default.createFile(atPath: path, contents: data)
        }
    }
    #endif

    var settingsView: AnyView? {
        AnyView(PluginSettingsView())
    }

    func menuItems() -> [NSMenuItem] {
        let item = NSMenuItem(
            title: "插件管理…",
            action: #selector(openSettingsFromMenu),
            keyEquivalent: ""
        )
        item.target = self
        return [item]
    }

    @objc private func openSettingsFromMenu() {
        ModuleSettingsShortcut.open(moduleID: "plugins")
    }
}
