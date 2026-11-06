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
    }

    func deactivate() {
        store.shutdown()
    }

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
