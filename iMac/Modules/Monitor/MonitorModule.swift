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
    /// 全部滑入/滑出动画的 delegate 持有到动画结束（NSAnimation.delegate
    /// 是弱语义，提前释放会丢 didEnd/didStop 回调 → isClosing/isPresenting
    /// 卡死、关闭动画的 orderOut 落到重开后的新会话上）。
    /// 只持有仍在进行中的：结束后由 startSlide 在下次开动画前回收，
    /// 否则这个数组会随开关次数无限增长
    private var slideDelegates: [SlideAnimationDelegate] = []
    private var stateObservation: AnyCancellable?
    private var heightObservation: AnyCancellable?
    private var outsideClickMonitors: [Any] = []
    /// 键盘导航监听（Esc 收起 / ↑↓ 切卡）
    private var keyMonitors: [Any] = []
    /// 屏幕参数变化监听（分辨率调整、外接屏拔插、菜单栏换屏）
    private var screenObserver: Any?
    /// 收起防重入：事件监听与托盘点击可能对同一次关闭双触发
    private var isClosing = false
    /// 滑入动画进行中：期间挂起详情扩宽（完成后再对齐尺寸，避免动画互相打断）
    private var isPresenting = false
    /// 高度回落的 settle 计时（卡片高度动画静止后窗口再一次到位）
    private var heightSettleTask: Task<Void, Never>?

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
        removeKeyHandling()
        if let screenObserver {
            NotificationCenter.default.removeObserver(screenObserver)
            self.screenObserver = nil
        }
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
    /// 面板底边与屏幕可视区底边（Dock 上沿）的最小留白
    private static let bottomMargin: CGFloat = 16
    /// 面板右缘离屏边的留白
    private static let rightMargin: CGFloat = 8
    /// 窗口最小高度：原来写死 480，内容矮时把整块面板硬撑成长条、底部一大片
    /// 留白。320 只是「概览 + 六张卡」在任何数据下都不至于被压扁的安全下限
    private static let minHeight: CGFloat = 320
    /// 高度收缩死区（pt）：存储扫描的 du 结果是渐进回来的，每落地一个目录
    /// 内容高度都会掉一点，跟着重算窗口会让整块面板连续抖动 1–2pt。
    /// 收缩才需要死区——变高必须立刻跟上，否则底边会被裁掉，见 resizePanelForDetail
    private static let shrinkDeadzone: CGFloat = 8

    /// 承载面板的屏幕：**鼠标所在那块**优先。
    /// 为什么不用 NSScreen.main（键鼠焦点屏）：用户在副屏工作时从托盘或命令面板
    /// 唤起监控，弹出到主屏要横跨整个桌面；screenWithMouse 才是「用户此刻在看哪块」
    private var hostScreen: NSScreen? {
        NSScreen.screenWithMouse ?? NSScreen.main ?? NSScreen.screens.first
    }

    /// 按当前状态算出窗口目标 frame（纯函数，滑入与重算共用同一口径，
    /// 避免两处各自写公式导致「滑到一半高度不对」）
    private func desiredFrame(height: CGFloat, expanded: Bool, in screen: NSScreen) -> NSRect {
        let visible = screen.visibleFrame
        let availableHeight = max(Self.minHeight, visible.height - Self.topGap - Self.bottomMargin)
        let width = contentWidth(expanded: expanded)
        let height = max(Self.minHeight, min(height, availableHeight))
        return NSRect(
            x: visible.maxX - width - Self.rightMargin,
            y: visible.maxY - height - Self.topGap,
            width: width,
            height: height
        )
    }

    /// 当前内容宽度：展开详情时并排两张卡（CleanMyMac 式：主卡常驻，详情从左侧滑出）
    private func contentWidth(expanded: Bool) -> CGFloat {
        expanded
            ? MonitorPanelState.mainWidth + MonitorPanelState.gap + MonitorPanelState.detailWidth
            : MonitorPanelState.mainWidth
    }

    private func makeMainPanel() -> NSPanel {
        let screen = hostScreen ?? NSScreen.main ?? NSScreen.screens.first!
        // 先把「天花板」告诉视图再排版：首帧就要知道可用高度，否则第一帧按无限高
        // 排版、拿到真正窗口高度后再被拉回，会看到一次明显的高度跳动
        panelState.availableHeight = screen.visibleFrame.height - Self.topGap - Self.bottomMargin
        let host = NSHostingView(rootView: MonitorPanelView(collector: collector))
        host.setFrameSize(NSSize(width: MonitorPanelState.mainWidth, height: 600))
        // 高度自适应：宽度固定，取内容理想高度作为首帧兜底，
        // 真正生效的是随后 contentHeight 的上报（视图 GeometryReader）
        let height = max(Self.minHeight, host.fittingSize.height)
        panelState.contentHeight = height
        let frame = desiredFrame(height: height, expanded: false, in: screen)
        let panel = NSPanel(
            contentRect: frame,
            styleMask: [.nonactivatingPanel, .borderless],
            backing: .buffered,
            defer: false
        )
        configure(panel)
        if #available(macOS 15.0, *) {
            host.sizingOptions = []
        }
        host.frame = NSRect(origin: .zero, size: frame.size)
        host.autoresizingMask = [.width, .height]
        panel.contentView = host
        installScreenChangeObservation()
        return panel
    }

    private func configure(_ panel: NSPanel) {
        panel.isFloatingPanel = true
        panel.level = .floating
        panel.titleVisibility = .hidden
        panel.titlebarAppearsTransparent = true
        panel.isMovable = false
        // 无窗口阴影：阴影改由各卡片自绘。窗口高度与卡片高度不再要求逐帧
        // 同步（变高瞬时补足、变矮延迟回落），窗口阴影会把这些"透明差值"
        // 描出来（卡片下方悬空的阴影边），卡片自绘则完全看不出
        panel.hasShadow = false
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

        guard let screen = panel.screen ?? hostScreen else { return }
        panelState.availableHeight = screen.visibleFrame.height - Self.topGap - Self.bottomMargin
        let height = panelState.contentHeight > 100 ? panelState.contentHeight : panel.frame.height
        let finalFrame = desiredFrame(height: height, expanded: false, in: screen)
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
        installKeyHandling()
    }

    /// 详情栏扩宽/收回：右缘与顶边固定，宽度和高度随内容动画。
    /// 宽取自当前选中态、高取自视图上报的 contentHeight（都在执行时快照，
    /// 不读 fittingSize——其取值时机在 sizingOptions=[] 下不可靠，
    /// 曾导致窗口偶发偏矮、内容被压扁的绘制劣化）
    private func resizePanelForDetail() {
        guard let panel, panel.isVisible, !isClosing, !isPresenting,
              let screen = panel.screen ?? hostScreen,
              panelState.contentHeight > 100 else { return }
        let expanded = panelState.selectedCard != nil
        let target = desiredFrame(height: panelState.contentHeight, expanded: expanded, in: screen)
        // 诊断日志：换卡若仍有抖动，用 `log show --predicate 'eventMessage
        // contains "[MonitorDebug]"' --last 2m` 看究竟是哪次 resize 在动
        NSLog("[MonitorDebug] resize w=%.0f→%.0f h=%.0f→%.0f card=%@ contentH=%.0f",
              panel.frame.width, target.width, panel.frame.height, target.height,
              panelState.selectedCard?.rawValue ?? "nil", panelState.contentHeight)

        let widthChanged = abs(target.width - panel.frame.width) > 0.5
        let heightDelta = target.height - panel.frame.height
        // 变高必须立刻跟（否则底边被裁掉），变矮才走死区过滤——
        // 内容一点点回落时窗口跟着抽动是最刺眼的抖动来源
        guard widthChanged || heightDelta > 0 || -heightDelta > Self.shrinkDeadzone else { return }
        // 诊断日志：换卡若仍有抖动，用 `log show --predicate 'eventMessage
        // contains "[MonitorDebug]"' --last 2m` 看究竟是哪次 resize 在动
        NSLog("[MonitorDebug] resize w=%.0f→%.0f h=%.0f→%.0f card=%@ contentH=%.0f",
              panel.frame.width, target.width, panel.frame.height, target.height,
              panelState.selectedCard?.rawValue ?? "nil", panelState.contentHeight)
        if widthChanged {
            slideAnimation?.stop()
            // 变高先瞬时补足、再动画宽度：窗口透明、卡片顶对齐，瞬时变高
            // 多出的是卡片下方透明区，肉眼不可见；走 0.28s 动画的话新内容
            // 底部会被窗框逐帧"揭幕"，是一次突兀的坠落感
            var from = panel.frame
            if heightDelta > 0 {
                from.origin.y = target.origin.y
                from.size.height = target.height
                panel.setFrame(from, display: false)
                updateSubRegions()
            }
            // easeInOut 与内容侧 0.28s easeInOut 补间对齐：窗口扫出与详情
            // 高度过渡同一节奏收尾
            (slideAnimation, _) = startSlide(panel: panel, from: from, to: target,
                                                         curve: .easeInOut, duration: 0.28) { [weak self] in
                self?.updateSubRegions()
            }
        } else if heightDelta > 0 {
            // 纯变高（无宽度变化）：瞬时到位，同上不可见
            slideAnimation?.stop()
            panel.setFrame(target, display: false)
            updateSubRegions()
        } else {
            // 纯变矮：等卡片高度动画（0.28s）静止后再一次回落。此刻若立即
            // 收窗，会把动画中的卡片底部切出生硬直线边缘；等一拍收窗则窗口
            // 暂时比卡片高——透明窗 + 无窗口阴影，差值完全不可见
            heightSettleTask?.cancel()
            heightSettleTask = Task { [weak self] in
                try? await Task.sleep(nanoseconds: 420_000_000)
                guard !Task.isCancelled else { return }
                self?.settleWindowHeight()
            }
        }
    }

    /// 高度静止后的窗口回落（settle）：按当刻状态重算目标一次到位，不动画
    private func settleWindowHeight() {
        guard let panel, panel.isVisible, !isClosing, !isPresenting,
              let screen = panel.screen ?? hostScreen,
              panelState.contentHeight > 100 else { return }
        let target = desiredFrame(
            height: panelState.contentHeight,
            expanded: panelState.selectedCard != nil,
            in: screen
        )
        guard abs(target.height - panel.frame.height) > 0.5
                || abs(target.width - panel.frame.width) > 0.5 else { return }
        slideAnimation?.stop()
        panel.setFrame(target, display: true)
        updateSubRegions()
    }

    // MARK: - 屏幕变化后重新贴合

    /// 分辨率调整、外接屏拔插、菜单栏换屏之后，面板若还留在旧坐标就可能
    /// 一截跑到屏幕外。这里重新贴合一遍（不动画：屏幕变了谈平滑没有意义）
    private func installScreenChangeObservation() {
        guard screenObserver == nil else { return }
        screenObserver = NotificationCenter.default.addObserver(
            forName: NSApplication.didChangeScreenParametersNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.reanchor() }
        }
    }

    private func reanchor() {
        guard let panel, panel.isVisible, !isClosing, !isPresenting,
              let screen = panel.screen ?? hostScreen,
              panelState.contentHeight > 100 else { return }
        panelState.availableHeight = screen.visibleFrame.height - Self.topGap - Self.bottomMargin
        let target = desiredFrame(
            height: panelState.contentHeight,
            expanded: panelState.selectedCard != nil,
            in: screen
        )
        guard !NSEqualRects(target, panel.frame) else { return }
        slideAnimation?.stop()
        panel.setFrame(target, display: true)
        updateSubRegions()
    }

    // MARK: - 键盘导航

    /// Esc 逐层收起（先收详情、再关面板），↑↓ 在六张卡之间切换。
    ///
    /// 为什么只能装 local 而不是 global 监听：面板是 nonactivating 的浮动窗，
    /// 按键事件的归属始终是当时激活的那个 app——装 global 会让用户在别的
    /// app 里按 Esc 或方向键也被我们吃掉，那是明确的越界。这里只在 iMac
    /// 自己是活跃 app 时生效，属于尽力而为的补充，鼠标操作不受影响
    private func installKeyHandling() {
        removeKeyHandling()
        let local = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            // 别把别的窗口的按键吃掉：设置/终端这类窗口此刻若是 key window，
            // 用户按 Esc（关 sheet、退编辑）应该由它们自己处理。
            // 面板是 nonactivating 的，平时不会成为 keyWindow，所以这里
            // 「没有 keyWindow」正是"现在只有监控面板在前面"的判据
            if let key = NSApp.keyWindow, key !== self?.panel { return event }
            switch event.keyCode {
            case 53: // Esc
                Task { @MainActor in self?.handleEscape() }
                return nil
            case 125, 126: // ↓ / ↑
                let downward = event.keyCode == 125
                Task { @MainActor in self?.stepCardSelection(downward: downward) }
                return nil
            default:
                return event
            }
        }
        keyMonitors = [local].compactMap { $0 }
    }

    private func removeKeyHandling() {
        keyMonitors.forEach { NSEvent.removeMonitor($0) }
        keyMonitors.removeAll()
    }

    private func handleEscape() {
        if panelState.selectedCard != nil {
            panelState.selectedCard = nil
        } else {
            closePanel()
        }
    }

    /// 在一级面板的六张卡之间循环切换。
    /// 没有展开详情时，↑↓ 替用户选出第一张/最后一张卡，等于「键盘也能进二级」；
    /// 已经展开的话就是顺序换下一个详情——把上下键当成卡片视图的游标，
    /// 不用再为「焦点在哪」单独维护一套状态
    private func stepCardSelection(downward: Bool) {
        let cards = MonitorPanelState.Card.allCases
        guard let currentIndex = cards.firstIndex(where: { $0 == panelState.selectedCard }) else {
            panelState.selectedCard = downward ? cards.first : cards.last
            return
        }
        let delta = downward ? 1 : -1
        let next = (currentIndex + delta + cards.count) % cards.count
        panelState.selectedCard = cards[next]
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
        heightSettleTask?.cancel()
        removeKeyHandling()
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
        // 回收上一批已结束的：NSViewAnimation 一停（正常结束或被 stop）
        // 就再也不会回调 delegate，此时持有它已无意义
        slideDelegates.removeAll { $0.isFinished }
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

    /// 回调是否已经发生过。动画一停就再也不会被调用，持有者据此回收
    var isFinished: Bool { fired.withLock { $0 } }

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
