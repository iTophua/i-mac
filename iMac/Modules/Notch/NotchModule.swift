import AppKit
import Combine
import SwiftUI

/// 灵动岛模块：刘海窗口（Atoll 同源定位算法）+ 监控/剪贴板紧凑视图。
/// 媒体控制、锁屏组件、手势等 Atoll 重活在二期按增量路径接入。
@MainActor
final class NotchModule: AppModule {
    static let shared = NotchModule()

    let id = "notch"
    let displayName = "灵动岛"
    let symbolName = "rectangle.topthird.inset.filled"

    private let windowController = AtollNotchWindowController() // WP33 Atoll 移植版
    private var cancellables: Set<AnyCancellable> = []

    private init() {}

    func activate() {
        // BISECT-STEP2: 临时禁用刘海窗口（验证与状态项装配的冲突）
        if UserDefaults.standard.bool(forKey: "notch.disabled") { return }
        windowController.start()
        CommandRegistry.shared.register(
            CommandRegistry.Command(
                id: "notch.toggle",
                title: "切换灵动岛",
                subtitle: "灵动岛模块 · 刘海展开/收起",
                symbolName: "rectangle.topthird.inset.filled",
                keywords: ["notch", "lhdd", "刘海", "island"]
            ) { [weak self] in
                self?.windowController.toggle()
            }
        )
    }

    func deactivate() {
        windowController.stop()
        CommandRegistry.shared.unregister(id: "notch.toggle")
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
                    Text("刘海区域悬停展开；展开面板含监控紧凑指标与最近剪贴板（点按回贴）。\n媒体控制/锁屏组件在后续版本接入。")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
            .formStyle(.grouped)
            .navigationTitle("灵动岛")
        )
    }

    @objc private func toggleFromMenu() {
        windowController.toggle()
    }
}
