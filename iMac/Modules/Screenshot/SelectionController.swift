import AppKit
import CoreGraphics
import ScreenCaptureKit
import SwiftUI

/// 截图模块诊断日志（追加写 /tmp/imac_shot_dbg.log；复现后直接看文件）
func shotLog(_ message: @autoclosure () -> String) {
    let line = "\(Date().timeIntervalSince1970)] \(message())\n"
    let url = URL(fileURLWithPath: "/tmp/imac_shot_dbg.log")
    if let handle = try? FileHandle(forWritingTo: url) {
        defer { try? handle.close() }
        _ = try? handle.seekToEnd()
        if let data = line.data(using: .utf8) { try? handle.write(contentsOf: data) }
    } else {
        try? line.data(using: .utf8)?.write(to: url)
    }
}

/// 可截取窗口（正常图层、有归属与标题）
struct WindowHit {
    let frame: CGRect
    let ownerName: String
    let title: String?
    /// 归属进程 pid（元素检测按它定向查目标应用 AX 树，绕开自家覆盖层）
    var ownerPID: Int32 = 0

    /// 悬停提示文案：App 名 · 窗口标题
    var label: String {
        if let title, !title.isEmpty { return "\(ownerName) · \(title)" }
        return ownerName
    }
}

/// 复合面板子区域注册表：应用内"一窗多卡"的面板（如监控一二级卡片，
/// 共用一个 borderless 窗口）把各卡片的全局 frame 挂进来，截图窗口
/// 检测即可分别框选各卡片——否则窗口级检测只能框整个复合窗口。
/// 仅主线程读写；owner 隔离不同模块的条目。
enum SubRegionRegistry {
    struct Entry {
        let frame: CGRect   // AppKit 全局
        let label: String
        let owner: String
    }

    /// 整组替换某 owner 的条目（空数组即清除）
    static func set(_ owner: String, _ newEntries: [Entry]) {
        entries.removeAll { $0.owner == owner }
        entries.append(contentsOf: newEntries)
    }

    private(set) static var entries: [Entry] = []
}

/// 大号选区十字光标：系统默认十字偏小、在亮背景下不醒目。
/// 自绘 32pt「＋」：2pt 黑线 + 1.5pt 白晕（白晕先画垫底，深浅背景都可见）。
enum CaptureCursor {
    static let crosshair: NSCursor = make()

    private static func make() -> NSCursor {
        let side: CGFloat = 32
        let image = NSImage(size: NSSize(width: side, height: side))
        image.lockFocus()
        defer { image.unlockFocus() }

        let black: CGFloat = 2
        let halo: CGFloat = 1.5
        let bandHalf = black / 2 + halo
        let center = side / 2

        func band(_ rect: CGRect, _ color: NSColor) {
            color.setFill()
            rect.fill()
        }
        // 白晕整条铺底，黑线叠中间（深浅背景下都清晰）
        band(CGRect(x: 0, y: center - bandHalf, width: side, height: bandHalf * 2), .white)
        band(CGRect(x: center - bandHalf, y: 0, width: bandHalf * 2, height: side), .white)
        band(CGRect(x: 0, y: center - black / 2, width: side, height: black), .black)
        band(CGRect(x: center - black / 2, y: 0, width: black, height: side), .black)
        return NSCursor(image: image, hotSpot: NSPoint(x: center, y: center))
    }
}

/// 截图选区控制器：流程步骤1（区域选择：冻结屏幕 + 十字光标，手画或自动
/// 检测窗口）与步骤2（区域确定：手画松手即确定、自动检测窗口单击确定）
/// 的会话编排。像素抓取见 CaptureEngine；选区 UI 见 SelectionOverlayView。
///
/// 手势语义（Snipaste）：选区阶段拖动永远是自由画矩形，悬停窗口只通过
/// 单击确认——两种方式互不抢占；确认后进编辑器，区域微调（移动/手柄）
/// 在编辑器内完成，选区阶段无"拖动窗口框固化微调"。
///
/// 单击/双击确认（v2 点下即锁定）：左键 mouseDown 瞬间快照当前检测框为
/// 锁定目标（元素 > 悬停窗口 > 桌面目标），此后无论指针怎么抖，松手都按
/// 锁定框确认——只有持续拖动 ≥clickSlop 才切换为自由画矩形。双击窗口期
/// 内的第二击 = 含菜单栏整屏。实现见 SelectionController 的左键监控
/// （SwiftUI tap 手势的移动容差小且不可控，抖动点击会两头落空，已弃用）
@MainActor
final class SelectionController {
    /// 点击与拖画的分界（pt）：按下后移动在此之内一律视为点击（锁定框
    /// 确认）；拖画出两边都 ≥ 此值的矩形才算有效手画选区
    static let clickSlop: CGFloat = 14
    /// 首击延迟确认（双击窗口期；与旧 tap+双击并存的系统消歧延迟同量级）
    private static let clickConfirmDelayNanos: UInt64 = 300_000_000

    struct CapturedShot {
        let image: NSImage
        /// 全局选区（AppKit 坐标）
        let rect: CGRect
        /// 选区所在屏的整屏冻结帧（编辑器遮罩式显示、区域调整时框内
        /// 实时还原用）；nil = 冻结不可用，编辑器退化为仅选区画面
        var frozenScreenImage: NSImage? = nil
        /// 冻结帧覆盖范围（AppKit 全局坐标；与 frozenScreenImage 成对）
        var frozenScreenFrame: CGRect? = nil
    }

    enum SelectionError: LocalizedError {
        case cancelled
        case captureFailed
        case noPermission

        var errorDescription: String? {
            switch self {
            case .cancelled: return "已取消"
            case .captureFailed: return "截图失败"
            case .noPermission: return "缺少屏幕录制权限"
            }
        }
    }

    private var overlayWindows: [NSWindow] = []
    /// 在途会话的结果回调：cancel 时以 .cancelled 结清。此前只有 Esc/右键
    /// 自己调回调——新会话顶掉旧会话（连按热键）、停用模块时旧回调永不触发：
    /// 插件取图的 Promise 悬空、启动台面板留在隐藏态、截图翻译的续体泄漏
    private var pendingCompletion: ((Result<CapturedShot, SelectionError>) -> Void)?
    private var keyMonitor: Any?
    private var keyUpMonitor: Any?
    /// 滚轮 = 检测层级调整（元素链逐层缩放）。本地监控而非视图层
    /// scrollWheel：覆盖层内容是 SwiftUI 宿主视图，滚轮命中链先到它，
    /// 垫底的 HoverTracker 未必收得到
    private var scrollMonitor: Any?
    /// 选区阶段右键退出监控（编辑器阶段有自己的右键监控，职责不重叠：
    /// 成功交付后 finishSession 会先撤掉这个）
    private var rightMonitor: Any?
    /// 左键单击/双击语义（点下即锁定）：mouseDown 快照检测框 → 松手按
    /// 锁定框确认；拖画（视图 DragGesture ≥clickSlop）才改选区。tap 手势
    /// 移动容差小且不可控，统一在事件层处理
    private var clickDownMonitor: Any?
    private var clickUpMonitor: Any?
    /// 首击的延迟确认（等双击窗口期过后仍无第二击才按锁定框确认）
    private var pendingClickConfirm: Task<Void, Never>?
    /// 双击窗口期内收到第二击按下：其抬起 = 整屏确认
    private var awaitingSecondClickUp = false
    /// 会话代次：确认抓取是异步的，期间 Esc 取消后旧抓取结果必须作废
    /// （否则"取消"后仍会弹出编辑器）
    private var generation = 0
    /// 本会话遮罩是否已转 key（转 key = 抢键盘焦点，会让前台 app 的
    /// 下拉/菜单收起，必须等冻结帧到手后做）
    private var overlaysKeyed = false
    /// 当前选区会话状态（冻结帧挂在上面；begin 设置 / cancel 清除）
    private(set) var selectionState: SelectionState?
    /// 悬停窗口检测用的窗口列表（frame 为全局 AppKit 坐标）
    private(set) var windowHits: [WindowHit] = []
    /// 元素检测引擎（网页弹窗/卡片/图片级选区；无辅助功能权限或目标
    /// 应用不实现 AX 时静默降级回窗口级，用户无感知）
    private let elementDetector = ElementDetector()

    /// 开始选区；结果回调主线程。在途会话被新会话顶掉、或被模块停用/兜底
    /// 取消时，旧会话的回调也会以 .cancelled 结清（见 cancel）
    func begin(completion: @escaping (Result<CapturedShot, SelectionError>) -> Void) {
        cancel()
        pendingCompletion = completion
        CaptureEngine.warmUp()
        gatherWindowHits()

        generation += 1
        let sessionGeneration = generation
        overlaysKeyed = false
        let selectionState = SelectionState()
        self.selectionState = selectionState
        // 元素检测：会话启动（权限预检）+ 链到达回调
        elementDetector.beginSession()
        elementDetector.onChain = { [weak self] pid, point, raw in
            self?.installElementChain(pid: pid, queriedAt: point, raw: raw)
        }
        // 滚轮调层级（本地监控，会话期独占；消费后返回 nil）
        scrollMonitor = NSEvent.addLocalMonitorForEvents(matching: .scrollWheel) { [weak self] event in
            guard let self,
                  let state = self.selectionState,
                  state.selectionRect == nil,
                  event.scrollingDeltaY != 0
            else { return event }
            self.cycleElement(delta: event.scrollingDeltaY)
            return nil
        }
        // 活动屏 = 鼠标所在屏（只有该屏显示遮罩/检测 UI，多屏不整屏蒙黑）
        let mouse = NSEvent.mouseLocation
        selectionState.activeDisplayID = (NSScreen.screens ?? []).first { $0.frame.contains(mouse) }
            .flatMap { CaptureEngine.displayID(for: $0) }

        // 统一完成语义（步骤2）：交付结果并收场。
        // macshot 核心架构：**选区与编辑共用同一个窗口**——成功时先
        // completion（编辑器把选区所在屏的窗口**原地接管**，换 contentView
        // 即完成"遮罩→编辑器"切换，屏幕上始终有我们的窗口盖着，无空窗、
        // 无窗口交接、无焦点变化），随后 finishSession 只收**其余屏**的
        // 遮罩并撤键盘监控。全程不 activate，不存在激活权争夺
        let deliver: (Result<CapturedShot, SelectionError>) -> Void = { [weak self] result in
            guard let self else {
                completion(result)
                return
            }
            // 结果在此交付，回调自此结清：随后的 finishSession 不会再触发它
            pendingCompletion = nil
            if case .success = result {
                completion(result)
                self.finishSession()
            } else {
                self.finishSession()
                completion(result)
            }
        }
        #if DEBUG
        debugDeliver = deliver
        #endif

        // 键盘立刻生效（不等冻结/遮罩）：Esc 取消 / 空格截鼠标所在屏。
        // 曾把监控装到遮罩出现之后——冻结画面 0~1.2s 的空窗期里 Esc 完全
        // 没反应（"Esc 退不出截图"的根因）。取消会 bump generation，
        // 进行中的冻结/出遮罩 Task 有代次守卫，会自动作废不弹编辑器。
        // （nonactivating 面板：app 不激活，Esc/空格经 key 面板进 app 事件流）
        keyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            guard let self else { return event }
            switch event.keyCode {
            case 53: // VK.escape → 取消整个选区会话（cancel 负责以 .cancelled 结清回调）
                shotLog("sel esc：取消会话 gen=\(sessionGeneration)")
                self.cancel()
                return nil
            case 49: // VK.space：
                // 拖动选区中按住 = 平移选区（不重定大小，设计工具惯例）；
                // 未在画选区 = 整屏截取（鼠标所在屏，含菜单栏兜底）
                if selectionState.selectionRect != nil {
                    selectionState.spaceHeld = true
                    return nil
                }
                shotLog("sel space：整屏确认")
                let mouse = NSEvent.mouseLocation
                let screen = (NSScreen.screens ?? []).first { $0.frame.contains(mouse) }
                    ?? NSScreen.main
                if let screen {
                    Task { await self.confirmSelection(
                        rect: screen.frame,
                        state: selectionState,
                        generation: sessionGeneration,
                        deliver: deliver
                    ) }
                }
                return nil
            default:
                return event
            }
        }
        // keyUp 只跟踪空格释放（平移结束）；其余放行
        keyUpMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyUp) { event in
            if event.keyCode == 49 {
                selectionState.spaceHeld = false
            }
            return event
        }
        // 右键 = 退出截图（与 Esc 同语义）：选区阶段（未确定区域/拖动中）
        // 右键此前无任何功能，用户只能按 Esc——补齐与编辑器一致的退出方式
        rightMonitor = NSEvent.addLocalMonitorForEvents(matching: .rightMouseDown) { [weak self] event in
            guard let self else { return event }
            shotLog("sel 右键：取消会话 gen=\(sessionGeneration)")
            self.cancel()
            return nil
        }
        // 左键点击语义（点下即锁定）：mouseDown 快照检测框，松手按锁定框
        // 确认——按下后无论怎么抖都不改区。首击延迟 clickConfirmDelay 再
        // 确认（双击窗口期，第二击 = 整屏）；拖画被视图 DragGesture 抢占时
        // selectionRect != nil，松手监控自动让路
        clickDownMonitor = NSEvent.addLocalMonitorForEvents(matching: .leftMouseDown) { [weak self] event in
            guard let self, let state = self.selectionState,
                  state.selectionRect == nil, !state.completing
            else { return event }
            if self.pendingClickConfirm != nil {
                // 双击的第二击：取消首击延迟确认，本次抬起直接整屏
                self.pendingClickConfirm?.cancel()
                self.pendingClickConfirm = nil
                self.awaitingSecondClickUp = true
                shotLog("click 二击按下：等抬起整屏")
            } else {
                // 点下即锁定：检测框快照进 state（非 nil = 视图检测 UI
                // 冻结——悬停跟踪停更、检测框钉死，确认全程画面稳定）
                state.pressLockedFrame = self.detectionFrameAtPress()
            }
            return event
        }
        clickUpMonitor = NSEvent.addLocalMonitorForEvents(matching: .leftMouseUp) { [weak self] event in
            guard let self else { return event }
            guard let state = self.selectionState,
                  state.selectionRect == nil, !state.completing
            else {
                // 拖画松手（选区已画出）/确认中：交给视图手势收尾
                self.awaitingSecondClickUp = false
                return event
            }
            if self.awaitingSecondClickUp {
                // 双击第二击抬起 = 含菜单栏整屏（与空格同款兜底）
                self.awaitingSecondClickUp = false
                let mouse = NSEvent.mouseLocation
                let screen = (NSScreen.screens ?? []).first { $0.frame.contains(mouse) }
                    ?? NSScreen.main
                if let screen {
                    shotLog("click 双击：整屏确认")
                    Task { await self.confirmSelection(
                        rect: screen.frame,
                        state: state,
                        generation: sessionGeneration,
                        deliver: deliver
                    ) }
                }
                return event
            }
            guard let locked = state.pressLockedFrame else { return event }
            let lockedRect = locked
            // 锁定框保持到会话结束（双击等待期检测 UI 不回跟随指针），
            // 会话收场时 state 整体丢弃即解除冻结
            self.pendingClickConfirm = Task { [weak self] in
                try? await Task.sleep(nanoseconds: Self.clickConfirmDelayNanos)
                guard let self, self.selectionState === state,
                      self.generation == sessionGeneration,
                      !state.completing, state.selectionRect == nil
                else { return }
                shotLog("click 单击：按锁定框确认 \(Int(lockedRect.width))×\(Int(lockedRect.height))@(\(Int(lockedRect.minX)),\(Int(lockedRect.minY)))")
                await self.confirmSelection(
                    rect: lockedRect,
                    state: state,
                    generation: sessionGeneration,
                    deliver: deliver
                )
            }
            return event
        }
        shotLog("begin：gen=\(sessionGeneration) 键盘/右键/左键监控已装")

        // 步骤1（架构 v3：冻结先行）：**任何窗口操作之前**抓帧——遮罩
        // 窗口哪怕不夺键，出现在菜单层之上本身就会让系统结束菜单跟踪
        // （下拉/菜单开始收起动画，定格里就"已经在消失"）；只有抓帧
        // 发生在遮罩出现前，展开的下拉才保得住（Snipaste 等同为先抓帧
        // 后出窗）。代价：热键后 ~50-110ms 屏幕暂无遮罩（经典截图工具
        // 同款空窗，无 UI 可误触）；遮罩+压暗+检测框+定格随冻结完成
        // 一起亮起，随即转 key（此刻菜单即使收起已无害——定格已保住）
        Task { [weak self] in
            await CaptureEngine.loadDisplays()
            await CaptureEngine.refreshOwnAppIfNeeded()
            guard let self, self.selectionState === selectionState,
                  self.generation == sessionGeneration else { return }
            let screens = NSScreen.screens ?? []
            var pending = screens.count
            for screen in screens {
                guard let id = CaptureEngine.displayID(for: screen) else {
                    pending -= 1
                    continue
                }
                Task { @MainActor in
                    let image = await CaptureEngine.freezeFrame(for: screen)
                    guard self.selectionState === selectionState,
                          self.generation == sessionGeneration else { return }
                    if let image {
                        selectionState.frozenFrames[id] = image
                    }
                    // 该屏帧到手（或失败）立即出该屏遮罩——不等慢屏，
                    // 鼠标屏（用户视角的主战场）最先定格最先亮
                    self.presentOverlay(
                        for: screen,
                        state: selectionState,
                        generation: sessionGeneration,
                        deliver: deliver
                    )
                    pending -= 1
                    if pending == 0 {
                        shotLog("冻结完成（\(selectionState.frozenFrames.count)/\(screens.count) 屏有帧）")
                        self.keyOverlays(reason: "冻结就绪")
                    }
                }
            }
        }
        // 兜底：冻结迟迟不完（SCK 偶发慢/失败）也要出遮罩+转 key——
        // 否则 Esc 无效、看得见桌面却点不动（压暗下透出实时画面，
        // 迟到的定格帧淡入——自排除保证不把遮罩烧进画面）
        Task { [weak self] in
            try? await Task.sleep(nanoseconds: 600_000_000)
            guard let self, self.selectionState === selectionState,
                  self.generation == sessionGeneration else { return }
            if self.overlayWindows.isEmpty {
                shotLog("冻结超时：兜底出遮罩")
                self.presentOverlays(
                    state: selectionState,
                    generation: sessionGeneration,
                    deliver: deliver
                )
            }
            self.keyOverlays(reason: "超时兜底")
        }
    }

    /// 出选区遮罩（批量版）：给还没有遮罩的屏逐个补窗（超时兜底用）
    private func presentOverlays(
        state: SelectionState,
        generation sessionGeneration: Int,
        deliver: @escaping (Result<CapturedShot, SelectionError>) -> Void
    ) {
        for screen in NSScreen.screens ?? [] {
            presentOverlay(for: screen, state: state, generation: sessionGeneration, deliver: deliver)
        }
    }

    /// 出**单屏**选区遮罩：该屏冻结帧到手后立即上屏（主屏 27~31ms、
    /// 外接屏 ~52ms——不等慢屏，快屏先亮，微信/Snipaste 的体感来源）。
    /// 幂等：冻结完成、超时兜底、异常路径多次调用只出一次。
    /// 抓帧必然先于本调用（v3 冻结先行），定格里保得住展开的下拉
    private func presentOverlay(
        for screen: NSScreen,
        state: SelectionState,
        generation sessionGeneration: Int,
        deliver: @escaping (Result<CapturedShot, SelectionError>) -> Void
    ) {
        guard !hasOverlay(for: screen) else { return }
        let window = SelectionOverlayWindow(screen: screen)
        let hosting = NSHostingView(
            rootView: SelectionOverlayView(
                screen: screen,
                state: state,
                controller: self,
                confirm: { [weak self] rect in
                    guard let self else { return }
                    Task { await self.confirmSelection(
                        rect: rect,
                        state: state,
                        generation: sessionGeneration,
                        deliver: deliver
                    ) }
                }
            )
        )
        window.contentView = hosting
        window.orderFrontRegardless()
        overlayWindows.append(window)
        shotLog("遮罩已出：\(Int(screen.frame.width))×\(Int(screen.frame.height)) 屏")
        // 进入截图立即大十字光标（等首次 mouseMoved 才换会慢半拍）
        DispatchQueue.main.async { CaptureCursor.crosshair.set() }
    }

    private func hasOverlay(for screen: NSScreen) -> Bool {
        overlayWindows.contains { ($0 as? SelectionOverlayWindow)?.screen?.frame == screen.frame }
    }

    /// 遮罩转 key（键盘就绪：Esc/空格）。冻结帧到手后才夺键——此刻下拉
    /// 即使收起也无所谓，定格画面里已经有了。超时兜底同样调用
    /// （键盘不能无限等），一次会话只转一次
    private func keyOverlays(reason: String) {
        guard !overlaysKeyed, !overlayWindows.isEmpty else { return }
        overlaysKeyed = true
        let mouse = NSEvent.mouseLocation
        let target = overlayWindows.first {
            ($0 as? SelectionOverlayWindow)?.screen?.frame.contains(mouse) == true
        } ?? overlayWindows.first
        target?.makeKeyAndOrderFront(nil)
        shotLog("遮罩转 key（\(reason)）")
    }

    /// 把选区所在屏的遮罩窗口移交给编辑器接管（macshot 原始架构：选区与
    /// 编辑共用同一个窗口——无交接空窗、窗口常驻 key、窗口上已建立的事件
    /// 通道原样保留，拖动/悬停/键盘都连续）。真实源码探针实测：始终新建
    /// EditorWindow 的路径收不到 mouseDragged（事件根本进不了 app，选区
    /// 拖不动、标注画笔全哑），已回退到接管；「app 已激活时换装」的挂载
    /// 问题由 openEditor 的失活-再激活 churn 处理（见其注释）
    func takeOverlayWindow(containing rect: CGRect) -> SelectionOverlayWindow? {
        guard let idx = overlayWindows.firstIndex(where: {
            ($0 as? SelectionOverlayWindow)?.screen?.frame.contains(rect) == true
        }) else {
            return nil
        }
        return overlayWindows.remove(at: idx) as? SelectionOverlayWindow
    }

    #if DEBUG
    /// 合成画面的编辑器探针用：装一个透明选区面板并转 key，让 openEditor
    /// 可以走「复用已持键面板」的旧路径做 A/B 对照（不需要真实抓屏）
    func debugInstallKeyedOverlay(for screen: NSScreen) {
        let window = SelectionOverlayWindow(screen: screen)
        window.contentView = NSHostingView(rootView: Color.clear)
        window.orderFrontRegardless()
        overlayWindows.append(window)
        window.makeKeyAndOrderFront(nil)
    }
    #endif

    /// 步骤2 确认选区：抓取 → 交付。松手/悬停窗口单击/空格全屏三条路径共用；
    /// completing 防重入（确认后、抓取完成前再次触发 → 重复截图/双编辑器）；
    /// 代次校验保证会话取消（Esc）后旧的异步抓取结果被丢弃。
    private func confirmSelection(
        rect: CGRect,
        state: SelectionState,
        generation sessionGeneration: Int,
        deliver: @escaping (Result<CapturedShot, SelectionError>) -> Void
    ) async {
        guard selectionState === state, !state.completing, generation == sessionGeneration else {
            shotLog("confirm 被守卫拦下：same=\(selectionState === state) completing=\(state.completing) gen=\(generation == sessionGeneration)")
            return
        }
        state.completing = true
        shotLog("confirm 开始：rect=\(Int(rect.width))×\(Int(rect.height))@(\(Int(rect.minX)),\(Int(rect.minY)))")
        let result = await capture(rect: rect)
        if case .success = result {
            shotLog("capture 成功")
        } else if case .failure(let err) = result {
            shotLog("capture 失败：\(err.localizedDescription)")
        }
        guard selectionState === state, generation == sessionGeneration else { return }
        deliver(result)
    }

    func cancel() {
        generation += 1
        overlaysKeyed = false
        removeEventMonitors()
        overlayWindows.forEach { $0.teardownCaptureWindow() }
        overlayWindows.removeAll()
        elementDetector.endSession()
        selectionState = nil
        // 在途回调以取消结清（Esc/右键/被新会话顶掉/停用模块同一条路）
        if let completion = pendingCompletion {
            pendingCompletion = nil
            completion(.failure(.cancelled))
        }
    }

    /// 会话收场：撤键盘监控、收遮罩窗口、清状态。
    /// 确认交付与取消共用（确认成功即收场——编辑器自带遮罩视觉）。
    private func finishSession() {
        overlaysKeyed = false
        removeEventMonitors()
        overlayWindows.forEach { $0.teardownCaptureWindow() }
        overlayWindows.removeAll()
        elementDetector.endSession()
        selectionState = nil
        #if DEBUG
        debugDeliver = nil
        #endif
    }

    #if DEBUG
    // MARK: - 自检探针（发布构建里没有）

    /// 本会话的交付闭包（begin 里那份），自检探针直接走确认用
    private var debugDeliver: ((Result<CapturedShot, SelectionError>) -> Void)?

    /// 遮罩是否已转 key（探针等遮罩就绪用）
    var debugOverlaysKeyed: Bool { overlaysKeyed }

    /// 自检探针用：不经鼠标，直接按给定矩形走「确认 → 抓取 → 交付」（与松手确认
    /// 同一条路，编辑器照常接管遮罩窗口）。调用方先 begin 并等遮罩转 key
    func debugConfirm(rect: CGRect) {
        guard let state = selectionState, let deliver = debugDeliver, !state.completing else {
            shotLog("debugConfirm：会话不可确认（state=\(selectionState != nil)）")
            return
        }
        Task { await self.confirmSelection(rect: rect, state: state, generation: generation, deliver: deliver) }
    }
    #endif

    /// 不经编辑器的出口（快速保存）在 completion 里弹模态面板之前调用。
    /// 成功交付是「先 completion、后收场」（编辑器要原地接管遮罩窗口），
    /// 所以 completion 执行期间遮罩还盖在 screenSaver 层——正常层级的保存
    /// 面板 / 目录选择面板会被整体挡住，看似没反应。幂等，随后 deliver 里的
    /// finishSession 再跑一次是空操作
    func dismissOverlays() {
        finishSession()
    }

    /// 撤掉本会话的全部事件监控与点击待定状态（取消/确认收场共用；
    /// 监控逐个成对安装，遗漏一个就会泄漏到其他模块的事件流里）
    private func removeEventMonitors() {
        for monitor in [keyMonitor, keyUpMonitor, rightMonitor, scrollMonitor, clickDownMonitor, clickUpMonitor] {
            if let monitor {
                NSEvent.removeMonitor(monitor)
            }
        }
        keyMonitor = nil
        keyUpMonitor = nil
        rightMonitor = nil
        scrollMonitor = nil
        clickDownMonitor = nil
        clickUpMonitor = nil
        pendingClickConfirm?.cancel()
        pendingClickConfirm = nil
        awaitingSecondClickUp = false
    }

    /// 抓取选区（confirmSelection 专用；权限/失败语义在此收敛）
    private func capture(rect: CGRect) async -> Result<CapturedShot, SelectionError> {
        guard PermissionManager.checkScreenRecording() else {
            return .failure(.noPermission)
        }

        // 所截即所选：不做"≥90% 屏自动放大整屏"（编辑器自由布局下
        // 会造成区域突变——画布 rect 与重裁剪结果不一致，布局错乱；
        // Snipaste 同样拉到 99% 就是 99%）
        let frozenFrames = selectionState?.frozenFrames ?? [:]
        guard let cgImage = await CaptureEngine.captureImage(rect: rect, frozenFrames: frozenFrames) else {
            return .failure(.captureFailed)
        }

        // 冻结上下文：选区所在屏的整屏冻结帧交给编辑器（遮罩式显示、
        // 区域移动/调整时框内实时还原对应位置原画面）
        let screen = (NSScreen.screens ?? []).first { $0.frame.contains(rect) }
        let frozenScreenImage: NSImage?
        if let screen, let id = CaptureEngine.displayID(for: screen) {
            frozenScreenImage = frozenFrames[id]
        } else {
            frozenScreenImage = nil
        }
        let shot = CapturedShot(
            image: NSImage(cgImage: cgImage, size: NSSize(width: rect.width, height: rect.height)),
            rect: rect,
            frozenScreenImage: frozenScreenImage,
            frozenScreenFrame: frozenScreenImage != nil ? screen?.frame : nil
        )
        return .success(shot)
    }

    // MARK: - 元素检测（步骤1 智能分级：网页弹窗/卡片/图片 + 滚轮层级）

    /// 悬停移动驱动元素检测（OverlayView 的 HoverTracker 每 mouseMoved 调）。
    /// 已画出选区时不查（检测 UI 已被选区取代，省 IPC）
    func hoverMoved(to point: NSPoint) {
        guard let selectionState, selectionState.selectionRect == nil else { return }
        elementDetector.hoverMoved(to: point, window: selectionState.hoveredWindow)
    }

    /// 滚轮调整检测层级：元素链内逐层缩放（下滚=更深/更小，上滚=更外/
    /// 更大），滚出最外层回窗口级。单击确认随时可用
    func cycleElement(delta: CGFloat) {
        guard let selectionState, selectionState.selectionRect == nil,
              !selectionState.elementChain.isEmpty
        else { return }
        let outerMax = selectionState.elementChain.count - 1
        if let index = selectionState.elementIndex {
            if delta > 0 {
                selectionState.elementIndex = index >= outerMax ? nil : index + 1
            } else {
                selectionState.elementIndex = max(0, index - 1)
            }
        } else if delta < 0 {
            // 窗口级下滚进入元素链：从智能默认起跳（无推荐则最外层）
            selectionState.elementIndex = selectionState.elementDefaultIndex ?? outerMax
        }
    }

    /// 元素链到达（检测引擎回调）：坐标转换 + 合理性过滤 + 智能分级安装
    private func installElementChain(
        pid: Int32,
        queriedAt point: NSPoint,
        raw: [ElementDetector.RawLevel]
    ) {
        guard let selectionState, selectionState.selectionRect == nil,
              let window = selectionState.hoveredWindow, window.ownerPID == pid
        else { return }
        let state = selectionState
        // 结果可能滞后于鼠标：悬停点须还在该窗口内、且鼠标没划远
        guard window.frame.insetBy(dx: -24, dy: -24).contains(point),
              abs(NSEvent.mouseLocation.x - point.x) <= 24,
              abs(NSEvent.mouseLocation.y - point.y) <= 24
        else { return }

        let mainMaxY = NSScreen.screens.first?.frame.maxY ?? 0
        var chain: [ElementCandidate] = []
        for level in raw {
            // CG 左上原点 → AppKit 左下原点
            let frame = CGRect(
                x: level.cgFrame.minX,
                y: mainMaxY - level.cgFrame.maxY,
                width: level.cgFrame.width,
                height: level.cgFrame.height
            )
            // 合理性：包含悬停点（父链天然满足，防异常 frame）、尺寸
            // 下限（太小是控件碎片）、不显著超出所属窗口（菜单等系统
            // 浮层可略溢出，留 80pt 余量）
            guard frame.insetBy(dx: -2, dy: -2).contains(point),
                  frame.width >= 32, frame.height >= 24,
                  frame.width <= window.frame.width + 80,
                  frame.height <= window.frame.height + 80
            else { continue }
            // 连续近同尺寸去重（AX 常见多级包装同 frame；浮点坐标有
            // 噪声，精确相等会漏——0.5pt 容差）
            if let last = chain.last,
               abs(last.frame.width - frame.width) < 0.5,
               abs(last.frame.height - frame.height) < 0.5,
               abs(last.frame.minX - frame.minX) < 0.5,
               abs(last.frame.minY - frame.minY) < 0.5 {
                continue
            }
            chain.append(ElementCandidate(frame: frame, kind: .from(role: level.role)))
        }
        // 最外层 AXWindow 与窗口本身重复 → 摘掉（窗口级检测已覆盖）
        if let last = chain.last,
           abs(last.frame.width - window.frame.width) < 2,
           abs(last.frame.height - window.frame.height) < 2 {
            chain.removeLast()
        }
        guard !chain.isEmpty else {
            state.elementChain = []
            state.elementIndex = nil
            return
        }

        // 智能分级：语义弹窗 > 图片 > 容器突变（冻结帧视觉裁决；
        // 冻结帧按候选所在屏取——元素与链首分属两屏时也能正确验证）
        var defaultIndex: Int?
        if let index = ElementDetector.semanticIndex(in: chain, windowFrame: window.frame) {
            defaultIndex = index
        } else if let index = ElementDetector.imageIndex(in: chain) {
            defaultIndex = index
        } else {
            for index in ElementDetector.jumpIndices(in: chain, windowFrame: window.frame) {
                let candidate = chain[index]
                let screen = (NSScreen.screens ?? []).first { $0.frame.intersects(candidate.frame) }
                if let screen, let frozen = state.frozenImage(for: screen),
                   !ElementDetector.visuallyBounded(candidate.frame, screen: screen, frozen: frozen) {
                    continue
                }
                defaultIndex = index
                break
            }
        }
        state.elementChain = chain
        state.elementDefaultIndex = defaultIndex
        state.elementIndex = defaultIndex
        shotLog("""
        元素链：\(chain.count) 层 [\(chain.map { $0.kind.label }.joined(separator: "→"))] \
        默认=\(defaultIndex.map { "\($0)" } ?? "无(窗口级)")
        """)
    }

    // MARK: - 窗口自动检测（步骤1：悬停高亮 / 单击确认）

    /// 按下时刻的检测目标（与视图渲染同一优先级：元素 > 悬停窗口 >
    /// 桌面目标）。mouseMoved 在按下前已把悬停态刷到指针处，这里快照
    /// 即"点下锁定"的框；仅活动屏有效（非活动屏无检测 UI，与旧 tap 的
    /// isActive 守卫同语义）
    private func detectionFrameAtPress() -> CGRect? {
        guard let state = selectionState else { return nil }
        let mouse = NSEvent.mouseLocation
        guard let screen = (NSScreen.screens ?? []).first(where: { $0.frame.contains(mouse) }),
              CaptureEngine.displayID(for: screen) == state.activeDisplayID
        else { return nil }
        if let element = state.effectiveElement {
            return element.frame
        }
        if let hovered = state.hoveredWindow,
           hovered.frame.insetBy(dx: -6, dy: -6).contains(mouse) {
            return hovered.frame
        }
        let menuBar = max(0, screen.frame.maxY - screen.visibleFrame.maxY)
        if menuBar > 1, mouse.y > screen.frame.maxY - menuBar {
            // 菜单栏条
            return CGRect(
                x: screen.frame.minX,
                y: screen.frame.maxY - menuBar,
                width: screen.frame.width,
                height: menuBar
            )
        }
        // 工作区（整屏不含顶部菜单栏）
        return CGRect(
            x: screen.frame.minX,
            y: screen.frame.minY,
            width: screen.frame.width,
            height: screen.frame.height - menuBar
        )
    }

    /// 供覆盖层命中检测：屏幕上可见的应用窗口（正常图层、浮层 NSPanel、
    /// 桌面小组件）——**含自家窗口**（监控面板/控制台/终端抽屉等都要能
    /// 悬停检测与截图）。选区遮罩自身在 screenSaver 图层，由下方图层
    /// 过滤排除；刘海/菜单栏浮层在 statusBar(24) 及以上同样排除
    private func gatherWindowHits() {
        windowHits = []
        // 不用 .excludeDesktopElements：它会把桌面小组件（通知中心承载，
        // layer -2147483601，壁纸/图标层之上、normal 层之下）连同壁纸
        // 一起滤掉——悬停检测不到桌面小组件的原因
        let options: CGWindowListOption = [.optionOnScreenOnly]
        guard let infos = CGWindowListCopyWindowInfo(options, kCGNullWindowID) as? [[String: Any]] else {
            return
        }
        // 桌面小组件层（无公开常量，实测 kCGDesktopIconWindowLayer+2；
        // 通知中心的天气/日历/电池等小组件都在这层）
        let desktopWidgetLayer = -2147483601
        for info in infos {
            // 应用窗口层：normal(0) + floating(3) + 桌面小组件层；
            // 菜单栏(24)/Dock(25)/更高置顶层与壁纸/图标/兜底层仍排除；
            // 透明度下限排除隐藏中的自家园面板（0 alpha 但仍在屏列表）
            let layer = info[kCGWindowLayer as String] as? Int ?? 0
            let alpha = info[kCGWindowAlpha as String] as? Double ?? 1
            guard layer == 0 || layer == 3 || layer == desktopWidgetLayer,
                  alpha > 0.05,
                  let pid = info[kCGWindowOwnerPID as String] as? Int32,
                  let bounds = info[kCGWindowBounds as String] as? [String: Any],
                  let x = bounds["X"] as? Double,
                  let y = bounds["Y"] as? Double,
                  let w = bounds["Width"] as? Double,
                  let h = bounds["Height"] as? Double
            else { continue }
            let ownerName = (info[kCGWindowOwnerName as String] as? String) ?? "未知应用"
            let title = info[kCGWindowName as String] as? String
            // Finder 桌面伪窗口（无标题整屏底层）不算可截窗口：桌面悬停/单击
            // 不误触，全屏截图 = 悬停整屏应用窗口单击，或双击/空格
            if ownerName == "Finder",
               let title, title.isEmpty || title == "Desktop" {
                continue
            }
            if ownerName == "Finder", title == nil {
                continue
            }
            // CGWindow 坐标（左上原点）→ AppKit（左下原点），相对主屏
            let appKitY = (NSScreen.screens.first?.frame.maxY ?? 0) - y - h
            let frame = CGRect(x: x, y: appKitY, width: w, height: h)
            if frame.width > 60, frame.height > 40 {
                windowHits.append(WindowHit(
                    frame: frame,
                    ownerName: ownerName,
                    title: friendlyWidgetTitle(title),
                    ownerPID: pid
                ))
            }
        }
        // 注册的复合面板子卡片插到最前：命中检测取首个包含点的条目，
        // 子卡片必须排在整窗命中之前（卡片视觉上也在窗口最上层）
        let ownPID = ProcessInfo.processInfo.processIdentifier
        for entry in SubRegionRegistry.entries.reversed() where entry.frame.width > 60 && entry.frame.height > 40 {
            windowHits.insert(
                WindowHit(
                    frame: entry.frame,
                    ownerName: entry.label,
                    title: nil,
                    ownerPID: ownPID
                ),
                at: 0
            )
        }
    }

    /// 小组件窗口标题形如 "bundle.id::extension:widget"——剥掉 bundle
    /// id 段只留友好名（"月"/"精选"原样），全是机器串则交回属主名兜底
    private func friendlyWidgetTitle(_ title: String?) -> String? {
        guard let title, !title.isEmpty else { return nil }
        if !title.contains(":") { return title }
        let friendly = title
            .split(separator: ":")
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .first { !$0.isEmpty && !$0.contains(".") }
        return friendly ?? nil
    }

    /// 命中检测：包含点的最上层窗口。此前把窗口框内缩 4pt 再判——贴着窗口
    /// 边缘 4pt 内悬停谁都不命中，落回工作区检测框（跨相邻窗口时闪一下）
    func windowHit(at point: NSPoint) -> WindowHit? {
        windowHits.first { $0.frame.contains(point) }
    }

    /// 选区边缘磁吸：把接近窗口边缘（≤ 阈值）的选区边吸到窗口边上
    static func magnetized(_ rect: CGRect, to target: CGRect, threshold: CGFloat = 8) -> CGRect {
        var result = rect
        if abs(result.minX - target.minX) <= threshold { result.origin.x = target.minX }
        if abs(result.maxX - target.maxX) <= threshold {
            result.size.width = target.maxX - result.origin.x
        }
        if abs(result.minY - target.minY) <= threshold { result.origin.y = target.minY }
        if abs(result.maxY - target.maxY) <= threshold {
            result.size.height = target.maxY - result.origin.y
        }
        return result
    }
}

/// 选区共享状态（跨多屏窗口共享）
@MainActor
final class SelectionState: ObservableObject {
    /// 鼠标当前所在屏（只有该屏渲染遮罩/检测 UI；跨屏移动即切换，
    /// 切换时清掉旧屏的选区/悬停，避免跨屏残留）
    @Published var activeDisplayID: CGDirectDisplayID? {
        didSet {
            if activeDisplayID != oldValue {
                selectionRect = nil
                hoveredWindow = nil
                elementChain = []
                elementIndex = nil
            }
        }
    }
    /// 当前拖拽/确认的选区（全局坐标）
    @Published var selectionRect: CGRect?
    /// 悬停命中的窗口
    @Published var hoveredWindow: WindowHit?
    /// 元素检测链（当前悬停点在目标应用 AX 树的父链，最深→最外，
    /// AppKit 全局）；空 = 该点无可用元素，检测回退窗口级
    @Published var elementChain: [ElementCandidate] = []
    /// 当前选中层级：nil = 窗口级；0..count-1 = 元素链层级
    /// （滚轮手动调整或智能分级默认）
    @Published var elementIndex: Int?
    /// 智能分级推荐层级（滚轮从窗口级首次进入元素模式时从这里起跳）
    var elementDefaultIndex: Int?
    /// 各屏冻结帧（开始截图时抓取；遮罩下显示定格画面）
    @Published var frozenFrames: [CGDirectDisplayID: NSImage] = [:]
    /// 冻结帧的 CGImage 换算缓存：放大镜取景每次鼠标移动都要 CG 底图，
    /// NSImage→CGImage 换算不便宜——会话内每屏只换一次（帧抓到后不再变）
    private var frozenCGCache: [CGDirectDisplayID: CGImage] = [:]
    /// 鼠标当前位置（AppKit 全局；HoverTracker 每 mouseMoved 更新，
    /// 供选区放大镜取景）
    @Published var mousePoint: CGPoint?
    /// 按下时刻锁定的检测框（非 nil = 冻结中）：从首次左键按下到会话
    /// 结束，悬停跟踪与检测 UI 钉死在这个框上——点击确认期间指针再
    /// 怎么甩，画面不跟随、不闪烁（"变一下又恢复"的根治）。冻结期间
    /// 视图的一切检测输入保持按下时刻的值；确认目标也同源于它
    @Published var pressLockedFrame: CGRect?
    /// 空格按住中（拖动选区时按住 = 平移选区而非重定大小；未在拖动时
    /// 空格 = 整屏截图——keyDown 监控里按 selectionRect 区分）
    @Published var spaceHeld = false
    /// 确认防重入（松手自动确认后、capture 完成前的窗口期，
    /// 单击/回车可能再次触发确认 → 重复截图/双编辑器）
    var completing = false

    func frozenImage(for screen: NSScreen) -> NSImage? {
        guard let id = (screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? Int).map(CGDirectDisplayID.init) else {
            return nil
        }
        return frozenFrames[id]
    }

    /// 该屏冻结帧的 CGImage（带换算缓存；供放大镜取景高频读取）
    func frozenCGImage(for screen: NSScreen) -> CGImage? {
        guard let id = (screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? Int).map(CGDirectDisplayID.init) else {
            return nil
        }
        if let cached = frozenCGCache[id] { return cached }
        guard let cg = frozenFrames[id]?.cgImage(forProposedRect: nil, context: nil, hints: nil) else {
            return nil
        }
        frozenCGCache[id] = cg
        return cg
    }

    var hoveredWindowFrame: CGRect? { hoveredWindow?.frame }

    /// 当前生效的元素候选（链非空 + 选中层级有效 + 鼠标仍在框内——
    /// 与悬停窗口同款防残留校验）
    var effectiveElement: ElementCandidate? {
        guard let index = elementIndex, elementChain.indices.contains(index) else { return nil }
        let candidate = elementChain[index]
        guard let mouse = mousePoint,
              candidate.frame.insetBy(dx: -6, dy: -6).contains(mouse)
        else { return nil }
        return candidate
    }

    var effectiveRect: CGRect? {
        if let selectionRect, selectionRect.width > 8, selectionRect.height > 8 { return selectionRect }
        return nil
    }
}

/// 选区覆盖层窗口：透明、置顶、全屏铺满单屏。
/// NSPanel + .nonactivatingPanel（macshot 同款）：窗口能成为 key 接收
/// 键盘（Esc/空格经本地监控命中），但 **app 不激活**——不和前一个前台
/// app 打焦点战。此前用普通 NSWindow + NSApp.activate：在热键回调栈里
/// 同步抢激活会让 WindowServer 的点击路由进入过渡态，遮罩明明盖在
/// 鼠标下、点击却直达底下的 app（激活它）——"点不动遮罩"的根因
final class SelectionOverlayWindow: NSPanel {
    init(screen: NSScreen) {
        super.init(
            contentRect: screen.frame,
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        backgroundColor = .clear
        isOpaque = false
        level = .screenSaver
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        // app 不激活 ⇄ 面板不因失活隐藏（macshot 同款，两者成对）
        hidesOnDeactivate = false
        ignoresMouseEvents = false
        acceptsMouseMovedEvents = true
        // 保持 false：收场走 teardownCaptureWindow（摘 contentView → 下一拍
        // close），窗口随强引用归零析构；ARC 下设 true 会被 close() 多释放
        isReleasedWhenClosed = false
        // 上屏禁用系统出场动画（macshot issue #205 的教训）：默认动画在
        // "减少动态效果"下是缩放入场，会让遮罩首帧与真实屏幕错位
        animationBehavior = .none
    }

    override var canBecomeKey: Bool { true }
}
