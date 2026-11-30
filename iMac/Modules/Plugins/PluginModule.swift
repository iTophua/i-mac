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
        #endif
    }

    func deactivate() {
        store.shutdown()
        #if DEBUG
        CommandRegistry.shared.unregister(id: "plugins.debugstate")
        #endif
    }

    #if DEBUG
    private func debugLogState() {
        let listed = store.plugins.map {
            "\($0.id)(\($0.isDev ? "dev" : "installed")\(store.isPluginEnabled($0) ? "" : ",off"))"
        }
        let line = "[plugins-debug] moduleEnabled=\(store.moduleEnabled ? 1 : 0) count=\(store.plugins.count) plugins=\(listed) devPaths=\(store.devPaths.count) session=\(PluginRuntime.shared.session?.plugin.id ?? "-") subInput=\(PluginRuntime.shared.subInputPlaceholder == nil ? 0 : 1) pageError=\(PluginRuntime.shared.pageError == nil ? 0 : 1) pluginCommands=\(CommandRegistry.shared.commands.filter { $0.id.hasPrefix("plugin.") }.count) policy=\(NSApp.activationPolicy().rawValue)"
        NSLog("[iMac]%@", line)
        guard let path = UserDefaults.standard.string(forKey: "plugins.debugStateLog"),
              let data = (Date().formatted(date: .omitted, time: .standard) + " " + line + "\n").data(using: .utf8)
        else { return }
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
