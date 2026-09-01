import AppKit
import Combine
import SwiftUI

/// 系统监控模块：菜单栏图标+弹出卡片面板；标题栏实时显示 CPU 占用。
@MainActor
final class MonitorModule: NSObject, AppModule {
    static let shared = MonitorModule()

    let id = "monitor"
    let displayName = "系统监控"
    let symbolName = "gauge.with.dots.needle.50percent"

    private var statusItem: NSStatusItem?
    private let popover = NSPopover()
    private var cancellables: Set<AnyCancellable> = []
    private let collector = MetricsCollector.shared

    private override init() {
        super.init()
    }

    func activate() {
        // 菜单栏图标
        let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        item.button?.image = NSImage(systemSymbolName: "gauge.with.dots.needle.50percent", accessibilityDescription: "iMac 监控")
        item.button?.action = #selector(togglePopover)
        item.button?.target = self
        statusItem = item

        // 弹出面板
        popover.contentViewController = NSHostingController(rootView: MonitorPanelView(collector: collector))
        popover.behavior = .transient // 点击外部自动关闭
        popover.animates = true
        popover.contentSize = CGSize(width: 400, height: 520)
        popover.delegate = self

        // 标题栏实时 CPU%（按钮标题）
        collector.$latest
            .receive(on: DispatchQueue.main)
            .sink { [weak self] snapshot in
                let text = Int(snapshot.cpuUsage * 100).description + "%"
                self?.statusItem?.button?.title = text
            }
            .store(in: &cancellables)

        // 后台采样启动（15s 低速）+ 告警评估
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
                self?.showPopover()
            }
        )
    }

    func deactivate() {
        collector.shutdown()
        if let statusItem {
            NSStatusBar.system.removeStatusItem(statusItem)
        }
        statusItem = nil
        cancellables.removeAll()
        CommandRegistry.shared.unregister(id: "monitor.panel")
    }

    func menuItems() -> [NSMenuItem] {
        let panelItem = NSMenuItem(
            title: "系统监控面板",
            action: #selector(togglePopover),
            keyEquivalent: ""
        )
        panelItem.target = self
        return [panelItem]
    }

    // MARK: - 弹出面板

    @objc private func togglePopover() {
        if popover.isShown {
            popover.performClose(nil)
        } else {
            showPopover()
        }
    }

    private func showPopover() {
        guard let button = statusItem?.button else { return }
        collector.addConsumer() // 可见 → 2s 高频采样
        popover.show(relativeTo: button.bounds, of: button, preferredEdge: .minY)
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
