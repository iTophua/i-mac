import AppKit
import SwiftUI

/// 菜单栏管理模块（Thaw 原生核心整体迁移）：
/// - activate/deactivate = ThawCoreBridge 启停 Thaw 完整系统
///   （ControlItem 三段 / IceBar / 拖拽重排 / 自动隐藏策略 / 搜索面板 / 外观管理）
/// - 所有 UI、行为、设置均为 Thaw 原版（vendor/ThawCore），不做二次实现
/// - 设置页 = Thaw 原生设置面板（通用/布局/外观/快捷键/显示器/高级）
@MainActor
final class MenuBarModule: NSObject, AppModule {
    static let shared = MenuBarModule()

    let id = "menubar"
    let displayName = "菜单栏管理"
    let symbolName = "sidebar.leading"

    private override init() {
        super.init()
    }

    func activate() {
        ThawCoreBridge.shared.start()
        CommandRegistry.shared.register(
            CommandRegistry.Command(
                id: "menubar.toggleHidden",
                title: "显示/隐藏菜单栏图标",
                subtitle: "菜单栏管理模块",
                symbolName: "sidebar.leading",
                keywords: ["menubar", "cdl", "菜单栏", "hide", "隐藏"]
            ) {
                // Thaw 原生热键系统已含切换（可在其设置-快捷键页改键）
            }
        )
    }

    func deactivate() {
        CommandRegistry.shared.unregister(id: "menubar.toggleHidden")
        ThawCoreBridge.shared.stop()
    }

    func menuItems() -> [NSMenuItem] {
        [
            NSMenuItem(
                title: "菜单栏布局编辑…（Thaw 原生）",
                action: #selector(openLayoutEditor),
                keyEquivalent: ""
            ).withTarget(self),
            NSMenuItem(
                title: "菜单栏设置…",
                action: #selector(openSettings),
                keyEquivalent: ""
            ).withTarget(self),
        ]
    }

    var settingsView: AnyView? {
        ThawCoreBridge.shared.settingsView()
    }

    @objc private func openSettings() {
        SettingsWindowController.shared.showWindow()
        NotificationCenter.default.post(name: .iMacOpenModuleSettings, object: id)
    }

    @objc private func openLayoutEditor() {
        // 直达「菜单栏布局」子页（ThawCoreBridge 设置根的二级导航
        // 持久化在 AppStorage，与 SubPage.layout.rawValue 对应）
        UserDefaults.standard.set("layout", forKey: "menubar.settings.subpage")
        openSettings()
    }
}

/// 便捷：NSMenuItem 挂 target
private extension NSMenuItem {
    func withTarget(_ target: AnyObject) -> NSMenuItem {
        self.target = target
        return self
    }
}
