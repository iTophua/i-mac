import AppKit
import Combine
import SwiftUI

/// 灵动岛模块（总开关）：开关直接控制 Atoll 原生刘海窗口的显隐。
/// 刘海内部的功能（媒体/日历/计时器/Shelf/手势/大小变化行为等）全部由 Atoll
/// 原生系统驱动，其细粒度设置在统一设置窗口的原生页面中，不在此重复。
@MainActor
final class NotchModule: AppModule {
    static let shared = NotchModule()

    let id = "notch"
    let displayName = "灵动岛"
    let symbolName = "rectangle.topthird.inset.filled"

    private init() {}

    func activate() {
        setNotchWindowsHidden(false)
        CommandRegistry.shared.register(
            CommandRegistry.Command(
                id: "notch.toggle",
                title: "切换灵动岛",
                subtitle: "灵动岛模块 · 展开/收起面板",
                symbolName: "rectangle.topthird.inset.filled",
                keywords: ["notch", "lhdd", "刘海", "island"]
            ) { [weak self] in
                self?.toggleExpansion()
            }
        )
    }

    func deactivate() {
        CommandRegistry.shared.unregister(id: "notch.toggle")
        setNotchWindowsHidden(true)
    }

    func menuItems() -> [NSMenuItem] {
        let item = NSMenuItem(
            title: "切换灵动岛展开",
            action: #selector(toggleFromMenu),
            keyEquivalent: ""
        )
        item.target = self
        return [item]
    }

    var settingsView: AnyView? {
        // 原生灵动岛设置整体嵌入（侧栏子页导航 + 搜索），过滤被 iMac 全局
        // 设置替代的项（登录自启/退出按钮/关于更新页）
        AnyView(
            SettingsView(updaterController: nil, embedded: true, tabbedEmbedding: true)
                .onAppear {
                    UserDefaults.standard.set(true, forKey: "iMac.settings.embedded")
                }
                .onDisappear {
                    UserDefaults.standard.set(false, forKey: "iMac.settings.embedded")
                }
        )
    }

    // MARK: - Atoll 窗口显隐

    /// 隐藏/恢复 Atoll 的全部刘海窗口（单屏 window + 多屏 windows）
    private func setNotchWindowsHidden(_ hidden: Bool) {
        guard let delegate = NSApp.delegate as? AppDelegate else { return }
        var targets: [NSWindow] = delegate.windows.values.map { $0 }
        if let w = delegate.window { targets.append(w) }
        for w in targets {
            if hidden {
                w.orderOut(nil)
            } else {
                w.alphaValue = 1
                w.orderFrontRegardless()
            }
        }
    }

    private func toggleExpansion() {
        (NSApp.delegate as? AppDelegate)?.togglePopover(nil)
    }

    @objc private func toggleFromMenu() {
        toggleExpansion()
    }
}
