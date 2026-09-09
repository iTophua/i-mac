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

    /// 悬停提示文案：App 名 · 窗口标题
    var label: String {
        if let title, !title.isEmpty { return "\(ownerName) · \(title)" }
        return ownerName
    }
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
@MainActor
final class SelectionController {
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
    private var keyMonitor: Any?
    private var keyUpMonitor: Any?
    /// 选区阶段右键退出监控（编辑器阶段有自己的右键监控，职责不重叠：
    /// 成功交付后 finishSession 会先撤掉这个）
    private var rightMonitor: Any?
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

    /// 开始选区；结果回调主线程
    func begin(completion: @escaping (Result<CapturedShot, SelectionError>) -> Void) {
        cancel()
        CaptureEngine.warmUp()
        gatherWindowHits()

        generation += 1
        let sessionGeneration = generation
        overlaysKeyed = false
        let selectionState = SelectionState()
        self.selectionState = selectionState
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
            if case .success = result {
                completion(result)
                self.finishSession()
            } else {
                self.finishSession()
                completion(result)
            }
        }

        // 键盘立刻生效（不等冻结/遮罩）：Esc 取消 / 空格截鼠标所在屏。
        // 曾把监控装到遮罩出现之后——冻结画面 0~1.2s 的空窗期里 Esc 完全
        // 没反应（"Esc 退不出截图"的根因）。取消会 bump generation，
        // 进行中的冻结/出遮罩 Task 有代次守卫，会自动作废不弹编辑器。
        // （nonactivating 面板：app 不激活，Esc/空格经 key 面板进 app 事件流）
        keyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            guard let self else { return event }
            switch event.keyCode {
            case 53: // VK.escape → 取消整个选区会话
                shotLog("sel esc：取消会话 gen=\(sessionGeneration)")
                self.cancel()
                completion(.failure(.cancelled))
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
            completion(.failure(.cancelled))
            return nil
        }
        shotLog("begin：gen=\(sessionGeneration) 键盘/右键监控已装")

        // 步骤1 遮罩窗口**立即**出场：既当"输入盾"吞掉鼠标事件（冻结
        // 抓帧期间屏幕是裸的，用户此时的点击/拖动会直达真实 app），也
        // **立即亮起压暗+检测框**——按下热键 ~20ms 内屏幕给出视觉反馈，
        // 冻结帧到屏后在压暗下淡入落位（此前 UI 全等冻结完成才亮，
        // 按键后 0.1~0.2s 屏幕毫无反应 = "截图有延时"的感知来源）。
        // 注意 DispatchQueue.main.async：出盾必须离开热键回调栈——
        // 在事件派发栈内做 makeKeyAndOrderFront 会让窗口排序进入过渡态
        // （点击穿透遮罩直达底下 app），macshot 也是异步呈现
        DispatchQueue.main.async { [weak self] in
            guard let self, self.selectionState === selectionState,
                  self.generation == sessionGeneration else { return }
            self.presentOverlays(
                state: selectionState,
                generation: sessionGeneration,
                deliver: deliver
            )
        }

        // 冻结每屏画面（垫在遮罩下；遮罩/检测框已随输入盾即时亮起，
        // 冻结帧到屏后在压暗下淡入落位）。每屏一个并发 Task——串行时
        // 多屏的冻结延迟 = 单屏 × 屏数（实测两屏串行 60~100ms）。都在
        // MainActor 上：await 挂起点释放 actor，captureImage 的 I/O
        // 真并发，而 freezeFrame 内部的 NSScreen 访问仍全程主线程。
        // 全部到帧后 keyOverlays 转 key 接收键盘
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
                    pending -= 1
                    if pending == 0 {
                        shotLog("冻结完成（\(selectionState.frozenFrames.count)/\(screens.count) 屏有帧）")
                        keyOverlays(reason: "冻结就绪")
                    }
                }
            }
        }
        // 键盘超时兜底：冻结偶发慢/失败（SCK 抖动）也要转 key——否则
        // Esc 一直无效。下拉保留的代价仅此窗口期（稳态 40~100ms）
        Task { [weak self] in
            try? await Task.sleep(nanoseconds: 600_000_000)
            guard let self, self.selectionState === selectionState,
                  self.generation == sessionGeneration else { return }
            self.keyOverlays(reason: "超时兜底")
        }
    }

    /// 出选区遮罩：每屏一个覆盖窗口。窗口**只上屏不夺键**（orderFront
    /// 而非 makeKey）：makeKey 会让前台 app 打开的下拉框/菜单收起——
    /// 若在抓帧前夺键，冻结画面里下拉已经没了（"截图后下拉框收起"的
    /// 根因）。压暗/检测框随窗口即时亮起（自身已被 SCK 排除、不会烧进
    /// 冻结帧），冻结帧到手后 keyOverlays 再转 key 接收键盘
    private func presentOverlays(
        state: SelectionState,
        generation sessionGeneration: Int,
        deliver: @escaping (Result<CapturedShot, SelectionError>) -> Void
    ) {
        for screen in NSScreen.screens ?? [] {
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
        }
        shotLog("输入盾已出：\(overlayWindows.count) 屏（非 key：下拉/菜单保持打开）")
        // 进入截图立即大十字光标（等首次 mouseMoved 才换会慢半拍）
        DispatchQueue.main.async { CaptureCursor.crosshair.set() }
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

    /// 把选区所在屏的遮罩窗口**移交给编辑器复用**（macshot：同一个
    /// NSPanel 贯穿选区与编辑全程——contentView 原地替换，屏幕上始终
    /// 有窗口盖着：无交接空窗、无激活权变化、无幽灵残留窗口）。
    /// 从 overlayWindows 摘除后 finishSession 不会再收它
    func takeOverlayWindow(containing rect: CGRect) -> SelectionOverlayWindow? {
        guard let idx = overlayWindows.firstIndex(where: {
            ($0 as? SelectionOverlayWindow)?.screen?.frame.contains(rect) == true
        }) else {
            return nil
        }
        return overlayWindows.remove(at: idx) as? SelectionOverlayWindow
    }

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
        if let keyMonitor {
            NSEvent.removeMonitor(keyMonitor)
        }
        keyMonitor = nil
        if let keyUpMonitor {
            NSEvent.removeMonitor(keyUpMonitor)
        }
        keyUpMonitor = nil
        if let rightMonitor {
            NSEvent.removeMonitor(rightMonitor)
        }
        rightMonitor = nil
        overlayWindows.forEach { $0.orderOut(nil) }
        overlayWindows.removeAll()
        selectionState = nil
    }

    /// 会话收场：撤键盘监控、收遮罩窗口、清状态。
    /// 确认交付与取消共用（确认成功即收场——编辑器自带遮罩视觉）。
    private func finishSession() {
        overlaysKeyed = false
        if let keyMonitor {
            NSEvent.removeMonitor(keyMonitor)
        }
        keyMonitor = nil
        if let keyUpMonitor {
            NSEvent.removeMonitor(keyUpMonitor)
        }
        keyUpMonitor = nil
        if let rightMonitor {
            NSEvent.removeMonitor(rightMonitor)
        }
        rightMonitor = nil
        overlayWindows.forEach { $0.orderOut(nil) }
        overlayWindows.removeAll()
        selectionState = nil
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

    // MARK: - 窗口自动检测（步骤1：悬停高亮 / 单击确认）

    /// 供覆盖层命中检测：屏幕上可见的他人应用窗口（只取正常图层，
    /// 排除自身/桌面/菜单栏/Dock 等系统层）
    private func gatherWindowHits() {
        windowHits = []
        let options: CGWindowListOption = [.optionOnScreenOnly, .excludeDesktopElements]
        guard let infos = CGWindowListCopyWindowInfo(options, kCGNullWindowID) as? [[String: Any]] else {
            return
        }
        let ownPID = ProcessInfo.processInfo.processIdentifier
        for info in infos {
            // 应用窗口层：normal(0) + floating(3)——含监控面板等浮层
            // NSPanel；菜单栏(24)/Dock(25)/更高置顶层仍排除
            let layer = info[kCGWindowLayer as String] as? Int ?? 0
            guard layer == 0 || layer == 3,
                  let pid = info[kCGWindowOwnerPID as String] as? Int32, pid != ownPID,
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
                windowHits.append(WindowHit(frame: frame, ownerName: ownerName, title: title))
            }
        }
    }

    /// 命中检测：包含点的最上层窗口
    func windowHit(at point: NSPoint) -> WindowHit? {
        windowHits.first { $0.frame.insetBy(dx: 4, dy: 4).contains(point) }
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
            }
        }
    }
    /// 当前拖拽/确认的选区（全局坐标）
    @Published var selectionRect: CGRect?
    /// 悬停命中的窗口
    @Published var hoveredWindow: WindowHit?
    /// 各屏冻结帧（开始截图时抓取；遮罩下显示定格画面）
    @Published var frozenFrames: [CGDirectDisplayID: NSImage] = [:]
    /// 鼠标当前位置（AppKit 全局；HoverTracker 每 mouseMoved 更新，
    /// 供选区放大镜取景）
    @Published var mousePoint: CGPoint?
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

    var hoveredWindowFrame: CGRect? { hoveredWindow?.frame }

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
        isReleasedWhenClosed = false
        // 上屏禁用系统出场动画（macshot issue #205 的教训）：默认动画在
        // "减少动态效果"下是缩放入场，会让遮罩首帧与真实屏幕错位
        animationBehavior = .none
    }

    override var canBecomeKey: Bool { true }
}
