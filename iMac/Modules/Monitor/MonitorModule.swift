import AppKit
import Combine
import os.lock
import SwiftUI

/// 系统监控模块：CleanMyMac 式双窗口监控面板 + 告警 + 启动台命令。
/// 主面板从活动屏右侧滑入（高度随内容自适应）；点卡片后独立详情窗口
/// 从主面板底下向左滑出（顶边对齐、10pt 间隙）；点击外部任意处收起。
@MainActor
final class MonitorModule: NSObject, AppModule {
    static let shared = MonitorModule()

    let id = "monitor"
    let displayName = "系统监控"
    let symbolName = "gauge.with.dots.needle.50percent"

    private let collector = MetricsCollector.shared
    private let panelState = MonitorPanelState.shared
    private var panel: NSPanel?
    private var slideAnimation: NSViewAnimation?
    /// 全部滑入/滑出动画的 delegate 终身持有（NSAnimation.delegate 是弱语义，
    /// 提前释放会丢 didEnd/didStop 回调 → isClosing/isPresenting 卡死、
    /// 关闭动画的 orderOut 落到重开后的新会话上）
    private var slideDelegates: [SlideAnimationDelegate] = []
    private var stateObservation: AnyCancellable?
    private var heightObservation: AnyCancellable?
    private var outsideClickMonitors: [Any] = []
    /// 收起防重入：事件监听与托盘点击可能对同一次关闭双触发
    private var isClosing = false
    /// 滑入动画进行中：期间挂起详情扩宽（完成后再对齐尺寸，避免动画互相打断）
    private var isPresenting = false

    private override init() {
        super.init()
    }

    func activate() {
        // 后台采样启动（15s 低速，保历史曲线与告警）
        collector.sample()
        collector.startBackground()

        // 选中卡片/内容高度变化 → 窗口尺寸跟随（右缘固定向左扩宽，底边随高度伸缩）
        stateObservation = panelState.$selectedCard
            .removeDuplicates()
            .receive(on: RunLoop.main)
            .sink { [weak self] _ in
                // 延后一拍：等 SwiftUI 提交新选中态并上报新高度，宽高尽量一次动画到位
                DispatchQueue.main.async { self?.resizePanelForDetail() }
            }
        heightObservation = panelState.$contentHeight
            .removeDuplicates()
            .receive(on: RunLoop.main)
            .sink { [weak self] height in
                guard height > 100 else { return }
                self?.resizePanelForDetail()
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
        // 深链 monitor.panel.card: imac://monitor.panel-card?card=storage
        CommandRegistry.shared.register(
            CommandRegistry.Command(
                id: "monitor.panel-card",
                title: "监控面板·直达详情",
                subtitle: "监控模块 · 打开面板并选中卡片",
                symbolName: "square.grid.2x2",
                keywords: ["monitor", "card", "卡片"]
            ) { [weak self] in
                let raw = UserDefaults.standard.string(forKey: "monitor.pendingCard") ?? ""
                let card = MonitorPanelState.Card.allCases.first { $0.rawValue == raw }
                    ?? MonitorPanelState.Card.allCases.first(where: { $0.rawValue.contains(raw) })
                    ?? .storage
                UserDefaults.standard.removeObject(forKey: "monitor.pendingCard")
                // 面板关着才弹出（开着时仅切换选中卡片，不触发 toggle 关闭）
                if self?.panel?.isVisible != true {
                    self?.presentPanel(from: nil)
                }
                MonitorPanelState.shared.selectedCard = card
            }
        )


    }

    func deactivate() {
        panelState.selectedCard = nil
        stateObservation?.cancel()
        heightObservation?.cancel()
        closePanel(animated: false)
        collector.shutdown()
        SubRegionRegistry.set("monitor", [])
        CommandRegistry.shared.unregister(id: "monitor.panel")
    }

    func menuItems() -> [NSMenuItem] {
        []
    }

    // MARK: - 面板呈现

    /// 外部打开其他窗口后主动收起面板（深链/按钮跳转用）
    func dismissPanel() {
        closePanel()
    }

    func presentPanel(from button: NSStatusBarButton?) {
        // 自愈：关闭流程被中断导致 isClosing 卡死而面板实际已隐藏时，直接复位
        if isClosing, panel?.isVisible != true {
            isClosing = false
        }
        if isClosing { return } // 关闭动画中忽略重复触发
        if panel?.isVisible == true {
            closePanel()
            return
        }
        collector.addConsumer() // 可见 → 2s 高频采样
        showPanel()
    }

    /// 面板卡顶与状态栏的视觉间隔（窗口定位偏移承载，非窗口内边距：
    /// 保证窗口框与可视卡片重合，截图检测/成品不带透明带）
    private static let topGap: CGFloat = 10

    private func makeMainPanel() -> NSPanel {
        // screenWithActiveMenuBar 原是 ThawCore 扩展（vendor 已随 2.x 退役）：
        // NSScreen.main（键鼠焦点屏）语义足够
        let screen = NSScreen.main ?? NSScreen.screens.first!
        let host = NSHostingView(rootView: MonitorPanelView(collector: collector))
        // 高度自适应：宽度固定，取内容理想高度（视图内已无窗口级边距）
        host.setFrameSize(NSSize(width: MonitorPanelState.mainWidth, height: 600))
        let height = max(480, host.fittingSize.height)
        // 视图首帧布局前先以此值兜底，首帧上报后由 contentHeight 接管
        panelState.contentHeight = height
        let panel = NSPanel(
            contentRect: NSRect(
                origin: NSPoint(
                    x: screen.visibleFrame.maxX - MonitorPanelState.mainWidth,
                    y: screen.visibleFrame.maxY - height - Self.topGap
                ),
                size: CGSize(width: MonitorPanelState.mainWidth, height: height)
            ),
            styleMask: [.nonactivatingPanel, .borderless],
            backing: .buffered,
            defer: false
        )
        configure(panel)
        if #available(macOS 15.0, *) {
            host.sizingOptions = []
        }
        host.frame = NSRect(origin: .zero, size: CGSize(width: MonitorPanelState.mainWidth, height: height))
        host.autoresizingMask = [.width, .height]
        panel.contentView = host
        return panel
    }

    private func configure(_ panel: NSPanel) {
        panel.isFloatingPanel = true
        panel.level = .floating
        panel.titleVisibility = .hidden
        panel.titlebarAppearsTransparent = true
        panel.isMovable = false
        panel.hasShadow = true
        panel.backgroundColor = .clear
        panel.isOpaque = false
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]
        panel.hidesOnDeactivate = false
    }

    private func showPanel() {
        let panel = self.panel ?? makeMainPanel()
        self.panel = panel

        // 每次打开都回到一级面板（不保留上次会话展开的详情）
        panelState.selectedCard = nil

        guard let screen = panel.screen ?? NSScreen.main else { return }
        let visible = screen.visibleFrame
        let width = MonitorPanelState.mainWidth
        let height = max(480, min(panelState.contentHeight > 100 ? panelState.contentHeight : panel.frame.height,
                                  visible.height - 16))
        let finalFrame = NSRect(
            x: visible.maxX - width - 8,
            y: visible.maxY - height - Self.topGap,
            width: width,
            height: height
        )
        let startFrame = finalFrame.offsetBy(dx: finalFrame.width + 12, dy: 0)

        isClosing = false // 先失效旧关闭动画的 orderOut 门闸，再停它
        isPresenting = true
        slideAnimation?.stop()
        panel.setFrame(startFrame, display: false)
        panel.orderFrontRegardless()
        (slideAnimation, _) = startSlide(panel: panel, from: startFrame, to: finalFrame,
                                                     curve: .easeIn, duration: 0.28) { [weak self] in
            // 滑入完成后解除挂起并按当前状态对齐尺寸（深链展开详情也由此接续）
            self?.isPresenting = false
            self?.resizePanelForDetail()
            self?.updateSubRegions()
        }

        installOutsideClickDismissal()
    }

    /// 详情栏扩宽/收回：右缘与顶边固定，宽度和高度随内容动画。
    /// 宽取自当前选中态、高取自视图上报的 contentHeight（都在执行时快照，
    /// 不读 fittingSize——其取值时机在 sizingOptions=[] 下不可靠，
    /// 曾导致窗口偶发偏矮、内容被压扁的绘制劣化）
    private func resizePanelForDetail() {
        guard let panel, panel.isVisible, !isClosing, !isPresenting,
              let screen = panel.screen ?? NSScreen.main,
              panelState.contentHeight > 100 else { return }
        let visible = screen.visibleFrame
        let width = panelState.selectedCard == nil
            ? MonitorPanelState.mainWidth
            : MonitorPanelState.mainWidth + MonitorPanelState.gap + MonitorPanelState.detailWidth
        let height = max(480, min(panelState.contentHeight, visible.height - 16))
        let target = NSRect(
            x: visible.maxX - width - 8,
            y: visible.maxY - height - Self.topGap,
            width: width,
            height: height
        )
        guard abs(target.width - panel.frame.width) > 0.5
            || abs(target.height - panel.frame.height) > 0.5 else { return }
        slideAnimation?.stop()
        (slideAnimation, _) = startSlide(panel: panel, from: panel.frame, to: target,
                                                     curve: .easeIn, duration: 0.28) { [weak self] in
            // 尺寸落定后刷新子区域注册（窗口 frame 变了，卡片屏幕坐标跟着变）
            self?.updateSubRegions()
        }
    }

    /// 两张卡片的全局 frame 注册给截图检测（SwiftUI .global 左上原点 →
    /// AppKit 屏幕），悬停即可分别框选一/二级卡片；面板不在屏上则清除
    private func updateSubRegions() {
        guard let panel, panel.isVisible, !isClosing else {
            SubRegionRegistry.set("monitor", [])
            return
        }
        var entries: [SubRegionRegistry.Entry] = []
        func appKitGlobal(_ swiftUIGlobal: CGRect?) -> CGRect? {
            guard let rect = swiftUIGlobal else { return nil }
            // borderless：hostingView 铺满窗口，窗口坐标 = 内容坐标；
            // SwiftUI 上翻下：window.y = 内容高 - global.maxY
            let windowRect = CGRect(
                x: rect.minX,
                y: panel.frame.height - rect.maxY,
                width: rect.width,
                height: rect.height
            )
            return panel.convertToScreen(windowRect)
        }
        if let frame = appKitGlobal(panelState.mainCardFrame) {
            entries.append(.init(frame: frame, label: "系统监控", owner: "monitor"))
        }
        if let frame = appKitGlobal(panelState.detailCardFrame), panelState.selectedCard != nil {
            entries.append(.init(frame: frame, label: "系统监控 · \(panelState.selectedCard!.rawValue)", owner: "monitor"))
        }
        SubRegionRegistry.set("monitor", entries)
    }

    // MARK: - 点击外部收起

    private func installOutsideClickDismissal() {
        outsideClickMonitors.forEach { NSEvent.removeMonitor($0) }
        outsideClickMonitors.removeAll()
        let global = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown, .otherMouseDown]) { [weak self] _ in
            // app 后台时点击 nonactivating 面板会被双重投递到 global
            // monitor —— 坐标在面板内的点击同样要豁免
            let ours = [self?.panel].compactMap { $0 }
            let location = NSEvent.mouseLocation
            guard !ours.contains(where: { NSMouseInRect(location, $0.frame, false) }) else { return }
            Task { @MainActor in
                self?.closePanel()
            }
        }
        let local = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown, .otherMouseDown]) { [weak self] event in
            // 用屏幕坐标判定而非 event.window（合成事件 window 可能为 nil）
            let ours = [self?.panel].compactMap { $0 }
            let location = NSEvent.mouseLocation
            if ours.contains(where: { NSMouseInRect(location, $0.frame, false) }) {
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
        MetricsCollector.shared.removeConsumer()
        SubRegionRegistry.set("monitor", [])

        guard let panel, panel.isVisible else {
            isClosing = false // 早退路径也复位，否则面板永远打不开/关不净
            return
        }
        guard animated else {
            panel.orderOut(nil)
            isClosing = false
            return
        }
        let frame = panel.frame
        let offscreen = frame.offsetBy(dx: frame.width + 12, dy: 0)
        slideAnimation?.stop()
        (slideAnimation, _) = startSlide(panel: panel, from: frame, to: offscreen,
                                         curve: .easeOut, duration: 0.25) { [weak self] in
            // 门闸：若动画中途被 showPanel 停掉（isClosing 已被置 false），
            // 这笔 orderOut 不得落在重开后的新会话上
            guard let self, self.isClosing else { return }
            panel.orderOut(nil)
            self.isClosing = false
        }
    }

    // MARK: - 动画

    @discardableResult
    private func startSlide(
        panel: NSPanel,
        from start: NSRect,
        to end: NSRect,
        curve: NSAnimation.Curve,
        duration: TimeInterval,
        completion: (() -> Void)? = nil
    ) -> (NSViewAnimation, SlideAnimationDelegate) {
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
        slideDelegates.append(delegate) // 终身持有，见属性注释
        animation.start()
        return (animation, delegate)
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
