import AppKit
import Combine
import SwiftUI

/// 系统监控模块：监控面板（由 MenuBarCoordinator 左键唤出）+ 告警 + 启动台命令。
/// 不拥有菜单栏图标（图标归 MenuBarCoordinator 统一管理）。
@MainActor
final class MonitorModule: NSObject, AppModule {
    static let shared = MonitorModule()

    let id = "monitor"
    let displayName = "系统监控"
    let symbolName = "gauge.with.dots.needle.50percent"

    private let popover = NSPopover()
    private let collector = MetricsCollector.shared

    private override init() {
        super.init()
    }

    func activate() {
        // 弹出面板
        popover.contentViewController = NSHostingController(rootView: MonitorPanelView(collector: collector))
        popover.behavior = .transient // 点击外部自动关闭
        popover.animates = true
        popover.contentSize = CGSize(width: 400, height: 520)
        popover.delegate = self

        // 后台采样启动（15s 低速，保历史曲线与告警）
        collector.sample()
        collector.startBackground()

        CommandRegistry.shared.register(
            CommandRegistry.Command(
                id: "monitor.panel",
                title: "系统监控面板",
                subtitle: "监控模块 · CPU/内存/网络/电池",
                symbolName: "gauge.with.dots.needle.50percent",
                keywords: ["monitor", "cpu", "battery", "jk", "监控", "电池", "内存"]
            ) { [weak self] in
                self?.presentPanel(from: MenuBarCoordinator.shared.statusBarButton)
            }
        )
    }

    func deactivate() {
        collector.shutdown()
        popover.performClose(nil)
        CommandRegistry.shared.unregister(id: "monitor.panel")
    }

    func menuItems() -> [NSMenuItem] {
        // 面板入口由协调器菜单置顶提供，此处无需额外项
        []
    }

    // MARK: - 面板呈现（协调器/启动台调用）

    func presentPanel(from button: NSStatusBarButton?) {
        if popover.isShown {
            popover.performClose(nil)
            return
        }
        collector.addConsumer() // 可见 → 2s 高频采样
        if let button {
            popover.show(relativeTo: button.bounds, of: button, preferredEdge: .minY)
        }
    }
}

// MARK: - NSPopoverDelegate（关闭时降频）

extension MonitorModule: NSPopoverDelegate {
    nonisolated func popoverDidClose(_ notification: Notification) {
        Task { @MainActor in
            MetricsCollector.shared.removeConsumer() // 不可见 → 15s 低速
        }
    }
}
