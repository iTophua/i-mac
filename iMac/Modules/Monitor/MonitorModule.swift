import AppKit
import Combine
import SwiftUI

/// 系统监控模块：右侧划出监控面板（CleanMyMac 风格卡片）+ 告警 + 启动台命令。
/// 不拥有菜单栏图标（图标归 MenuBarCoordinator 统一管理）。
@MainActor
final class MonitorModule: NSObject, AppModule {
    static let shared = MonitorModule()

    let id = "monitor"
    let displayName = "系统监控"
    let symbolName = "gauge.with.dots.needle.50percent"

    private let collector = MetricsCollector.shared
    private var panel: NSPanel?
    private var outsideClickMonitors: [Any] = []

    private let panelSize = CGSize(width: 400, height: 540)

    private override init() {
        super.init()
    }

    func activate() {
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
                self?.presentPanel(from: nil)
            }
        )
    }

    func deactivate() {
        closePanel(animated: false)
        collector.shutdown()
        CommandRegistry.shared.unregister(id: "monitor.panel")
    }

    func menuItems() -> [NSMenuItem] {
        []
    }

    // MARK: - 面板呈现（右侧划出）

    /// 弹出/收起监控面板。固定从活动屏幕右侧划出（不再锚定托盘按钮，
    /// 避免大面板被菜单栏遮挡）；点击面板外任意处自动收起。
    func presentPanel(from button: NSStatusBarButton?) {
        if panel?.isVisible == true {
            closePanel()
            return
        }
        collector.addConsumer() // 可见 → 2s 高频采样
        showPanel()
    }

    private func makePanel() -> NSPanel {
        let screen = NSScreen.screenWithActiveMenuBar ?? NSScreen.main ?? NSScreen.screens.first!
        let visibleFrame = screen.visibleFrame
        let origin = NSPoint(
            x: visibleFrame.maxX - panelSize.width,
            y: visibleFrame.maxY - panelSize.height
        )
        let panel = NSPanel(
            contentRect: NSRect(origin: origin, size: panelSize),
            styleMask: [.nonactivatingPanel, .borderless, .resizable],
            backing: .buffered,
            defer: false
        )
        panel.isFloatingPanel = true
        panel.level = .floating
        panel.titleVisibility = .hidden
        panel.titlebarAppearsTransparent = true
        panel.isMovable = false
        panel.hasShadow = true
        panel.ignoresMouseEvents = false
        panel.backgroundColor = .clear
        panel.isOpaque = false
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]
        panel.hidesOnDeactivate = false
        // 圆角卡片由 SwiftUI 内容自绘（Material + RoundedRectangle）
        let hosting = NSHostingView(rootView: MonitorPanelView(collector: collector))
        hosting.frame = NSRect(origin: .zero, size: panelSize)
        hosting.autoresizingMask = [.width, .height]
        panel.contentView = hosting
        return panel
    }

    private func showPanel() {
        let panel = self.panel ?? makePanel()
        self.panel = panel

        guard let screen = panel.screen ?? NSScreen.main else { return }
        let visible = screen.visibleFrame
        let finalX = visible.maxX - panelSize.width - 8
        let y = visible.maxY - panelSize.height

        // 起点：屏幕右缘外 → 终点：贴右侧划入
        panel.setFrameOrigin(NSPoint(x: visible.maxX + 4, y: y))
        panel.orderFrontRegardless()
        NSAnimationContext.runAnimationGroup({ context in
            context.duration = 0.28
            context.timingFunction = CAMediaTimingFunction(name: .easeOut)
            context.allowsImplicitAnimation = true
            panel.animator().setFrame(NSRect(x: finalX, y: y, width: panelSize.width, height: panelSize.height), display: true)
        })

        installOutsideClickDismissal()
    }

    /// 点击面板外任意处（含其他 App）收起；再点托盘图标也收起
    private func installOutsideClickDismissal() {
        outsideClickMonitors.forEach { NSEvent.removeMonitor($0) }
        outsideClickMonitors.removeAll()
        let global = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown, .otherMouseDown]) { [weak self] _ in
            Task { @MainActor in
                self?.closePanel()
            }
        }
        // 面板自身（nonactivating）上的点击走 local monitor：命中面板区域不收起
        let local = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown, .otherMouseDown]) { [weak self] event in
            if let panel = self?.panel,
               event.window === panel,
               NSMouseInRect(NSEvent.mouseLocation, panel.frame, false) {
                return event // 面板内点击，放行
            }
            Task { @MainActor in
                self?.closePanel()
            }
            return event
        }
        outsideClickMonitors = [global, local].compactMap { $0 }
    }

    private func closePanel(animated: Bool = true) {
        outsideClickMonitors.forEach { NSEvent.removeMonitor($0) }
        outsideClickMonitors.removeAll()

        guard let panel, panel.isVisible else {
            MetricsCollector.shared.removeConsumer()
            return
        }
        MetricsCollector.shared.removeConsumer() // 不可见 → 15s 低速
        guard animated, let screen = panel.screen else {
            panel.orderOut(nil)
            return
        }
        let visible = screen.visibleFrame
        let frame = panel.frame
        // 与滑入对称：整帧动画滑向右缘外，完成后才 orderOut
        // （setFrameOrigin 在部分窗口状态下不注册动画 → 看起来瞬间消失）
        NSAnimationContext.runAnimationGroup({ context in
            context.duration = 0.25
            context.timingFunction = CAMediaTimingFunction(name: .easeIn)
            context.allowsImplicitAnimation = true
            panel.animator().setFrame(
                NSRect(x: visible.maxX + 4, y: frame.minY, width: frame.width, height: frame.height),
                display: true
            )
        }, completionHandler: {
            panel.orderOut(nil)
        })
    }
}
