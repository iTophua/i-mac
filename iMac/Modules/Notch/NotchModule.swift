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
        AnyView(
            Form {
                LabeledContent("说明") {
                    Text("刘海窗口由 Atoll 原生系统驱动：悬停展开、媒体控制、日历、计时器、Shelf、大小变化行为等。\n这些能力的详细设置在本设置窗口左侧各原生页面（外观/媒体/日历/快捷键等）。\n关闭上方总开关可隐藏刘海并释放其资源。")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
            .formStyle(.grouped)
            .navigationTitle("灵动岛")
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
