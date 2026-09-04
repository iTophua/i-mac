import AppKit
import os.lock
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
    private let panelState = MonitorPanelState.shared
    private var panel: NSPanel?
    private var stateObservation: AnyCancellable?
    private var outsideClickMonitors: [Any] = []
    /// 收起防重入：事件监听与托盘点击可能对同一次关闭双触发，
    /// 重启动画会表现为"猛地一下"跳出去
    private var isClosing = false
    private var slideAnimation: NSViewAnimation?
    /// NSViewAnimation 的 delegate 需强引用存活到动画结束
    private var slideDelegate: SlideAnimationDelegate?

    private var panelSize: CGSize {
        CGSize(width: panelState.panelWidth, height: MonitorPanelState.panelHeight)
    }

    private override init() {
        super.init()
    }

    func activate() {
        // 后台采样启动（15s 低速，保历史曲线与告警）
        collector.sample()
        collector.startBackground()

        // 选中卡片 → 面板向左扩出详情栏（CleanMyMac 两栏式）
        stateObservation = panelState.$selectedCard
            .removeDuplicates()
            .receive(on: RunLoop.main)
            .sink { [weak self] _ in
                self?.resizePanelKeepingRightEdge()
            }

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
        panelState.selectedCard = nil
        stateObservation?.cancel()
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
        if panel?.isVisible == true || isClosing == true {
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
        let finalFrame = NSRect(
            x: visible.maxX - panelSize.width - 8,
            y: visible.maxY - panelSize.height,
            width: panelSize.width,
            height: panelSize.height
        )
        let startFrame = NSRect(
            x: visible.maxX - MonitorPanelState.mainWidth + 12,
            y: finalFrame.minY,
            width: MonitorPanelState.mainWidth,
            height: finalFrame.height
        )

        isClosing = false
        slideAnimation?.stop()
        slideDelegate = nil
        panel.setFrame(startFrame, display: false)
        panel.orderFrontRegardless()
        startSlide(panel: panel, from: startFrame, to: finalFrame, curve: .easeIn, duration: 0.28)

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
        guard !isClosing else { return }
        isClosing = true
        outsideClickMonitors.forEach { NSEvent.removeMonitor($0) }
        outsideClickMonitors.removeAll()
        MetricsCollector.shared.removeConsumer() // 不可见 → 15s 低速

        guard let panel, panel.isVisible else { return }
        guard animated, let screen = panel.screen ?? NSScreen.main else {
            panel.orderOut(nil)
            return
        }
        let visible = screen.visibleFrame
        let frame = panel.frame
        let offscreen = frame.offsetBy(dx: frame.width + 12, dy: 0)
        slideAnimation?.stop()
        slideDelegate = nil
        startSlide(panel: panel, from: frame, to: offscreen, curve: .easeOut, duration: 0.25) { [weak self] in
            panel.orderOut(nil)
            self?.isClosing = false
        }
    }

    /// 选中态变化时向左扩出/收回详情栏（右缘与顶部固定）
    private func resizePanelKeepingRightEdge() {
        guard let panel, panel.isVisible, let screen = panel.screen ?? NSScreen.main else { return }
        let visible = screen.visibleFrame
        let target = NSRect(
            x: visible.maxX - panelSize.width - 8,
            y: visible.maxY - panelSize.height,
            width: panelSize.width,
            height: panelSize.height
        )
        slideAnimation?.stop()
        slideDelegate = nil
        startSlide(panel: panel, from: panel.frame, to: target, curve: .easeIn, duration: 0.24)
    }

    /// NSViewAnimation：专为窗口帧动画设计。animator() 隐式动画在
    /// 收起路径上不可靠（瞬移、双触发重启），这里统一走显式动画。
    private func startSlide(
        panel: NSPanel,
        from start: NSRect,
        to end: NSRect,
        curve: NSAnimation.Curve,
        duration: TimeInterval,
        completion: (() -> Void)? = nil
    ) {
        let animation = NSViewAnimation(viewAnimations: [[
            .target: panel,
            .startFrame: NSValue(rect: start),
            .endFrame: NSValue(rect: end),
        ]])
        animation.duration = duration
        animation.animationCurve = curve
        animation.animationBlockingMode = .nonblocking
        let delegate = SlideAnimationDelegate(completion)
        animation.delegate = delegate
        slideAnimation = animation
        slideDelegate = delegate
        animation.start()
    }
}

/// 动画结束回调载体（NSViewAnimation 的 delegate 是弱语义，需外部强持有）
private final class SlideAnimationDelegate: NSObject, NSAnimationDelegate {
    private let completion: (() -> Void)?
    private let fired = OSAllocatedUnfairLock(initialState: false)

    init(_ completion: (() -> Void)?) {
        self.completion = completion
    }

    func animationDidEnd(_ animation: NSAnimation) {
        fireOnce()
    }

    func animationDidStop(_ animation: NSAnimation) {
        fireOnce()
    }

    private func fireOnce() {
        let shouldFire = fired.withLock { state in
            guard !state else { return false }
            state = true
            return true
        }
        guard shouldFire else { return }
        if let completion {
            Task { @MainActor in completion() }
        }
    }
}
