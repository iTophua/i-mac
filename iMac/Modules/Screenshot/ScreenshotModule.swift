import AppKit
import SwiftUI
#if DEBUG
import AVFoundation
#endif

/// 编辑器窗口（macshot 架构）：NSPanel + .nonactivatingPanel——窗口
/// 成为 key 接收键盘（Esc/快捷键/文字输入经响应链进 app），不抢前一个
/// 前台 app 的激活权。编辑器通常**不新建**，而是接管选区所在屏的遮罩
/// 窗口（openEditor → takeOverlayWindow：无交接空窗、事件通道保留）。
/// 接管不到（贴图重开/滚动拼接等无选区会话的路径）才新建本类。
/// 收场走 `teardownCaptureWindow()` 真正释放（见该方法注释）
final class EditorWindow: NSPanel {
    init(contentRect: NSRect) {
        super.init(
            contentRect: contentRect,
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        backgroundColor = .clear
        isOpaque = false
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        hidesOnDeactivate = false
        hasShadow = false
        animationBehavior = .none
        // SwiftUI 的 onHover / 控件 tracking 依赖窗口接收鼠标移动（新建
        // 路径没有遮罩阶段可继承，必须显式打开）
        acceptsMouseMovedEvents = true
        // isReleasedWhenClosed 保持 false（ARC 下设 true 会让 close() 多 release
        // 一次，实测自动释放池排空时 SIGSEGV）；释放靠 teardownCaptureWindow
        isReleasedWhenClosed = false
    }

    override var canBecomeKey: Bool { true }
}

extension NSWindow {
    /// 选区遮罩/编辑器窗口的收场：立即离屏，下一拍摘掉 contentView 并关闭。
    ///
    /// 只 `orderOut` 是不够的（探针实测，macOS 26）：窗口不会因失去强引用而
    /// 析构，SwiftUI 的 `onDisappear` 也**不会**触发——编辑器装在 onAppear 里
    /// 的键盘/鼠标监听卸不掉，越积越多后旧会话的监听会先吃掉新编辑器的按键
    /// （本地监听的调用顺序不保证）；整屏冻结帧（Retina 双屏约 50–65 MB）
    /// 也随宿主视图一直滞留。摘掉 contentView 才触发 onDisappear（卸监听、
    /// 关取词浮层）并放掉宿主视图与冻结帧，`close()` 之后窗口随强引用归零析构。
    ///
    /// 摘视图与关闭都推迟到下一拍：收场可能正处在该窗口自己视图的按钮动作/
    /// 事件监听回调栈里，当拍拆宿主视图等于拆掉还在栈上的对象。
    /// `isReleasedWhenClosed` 必须保持 false：ARC 下设 true 会让 close() 多
    /// release 一次（实测自动释放池排空时 SIGSEGV）
    func teardownCaptureWindow() {
        orderOut(nil)
        DispatchQueue.main.async { [self] in
            contentView = nil
            close()
        }
    }
}

/// 编辑器/贴图宿主视图：接管滚轮/触控板捏合（贴图缩放）。
/// 滚轮事件：contentView 是 responder chain 顶端，必然冒泡到这里。
final class EditorHostingView<Content: View>: NSHostingView<Content> {
    /// 滚轮/捏合是否作用于缩放（false 时事件还给 SwiftUI）
    var zoomHitTest: ((NSPoint) -> Bool)?
    var onScrollDelta: ((CGFloat) -> Void)?
    var onMagnify: ((CGFloat) -> Void)?

    /// app 全程不激活（macshot 设计）→ 编辑器窗口常处于"非激活 app 的
    /// key 窗口"态，用户第一次点击会被系统当作"激活 app"吞掉（工具栏
    /// 按钮"点两次才中"的根因；全屏路径用空格确认、之前从未点击过我们
    /// 的窗口，必现）。接受首击：事件直达视图，不被激活点击吃掉
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func scrollWheel(with event: NSEvent) {
        // ⌘+滚轮 = 缩放（仅命中区域；纯滚轮不拦截，避免误触缩放）
        if event.modifierFlags.contains(.command),
           let zoomHitTest, zoomHitTest(event.locationInWindow) {
            onScrollDelta?(event.scrollingDeltaY)
        } else {
            super.scrollWheel(with: event)
        }
    }

    override func magnify(with event: NSEvent) {
        if let zoomHitTest, zoomHitTest(event.locationInWindow) {
            onMagnify?(event.magnification)
        } else {
            super.magnify(with: event)
        }
    }
}

/// 截图模块：⌘⇧A 选区截图 → 编辑器（标注工具条）→ 复制/保存/贴图/OCR。
///
/// # 主流程（六步）
/// 1. **区域选择**：`startCapture` → `SelectionController.begin`——冻结屏幕
///    （CaptureEngine 冻结帧垫在遮罩下）、十字光标；可手画区域，也可自动
///    检测窗口（悬停高亮）。区域内原样还原画面，区域外暗遮罩。
/// 2. **区域确定**：手画区域松手直接确定；自动检测的窗口单击一下确认；
///    双击/空格 = 全屏。统一走 `confirmSelection`（防重入 + 抓取 + 收场）。
/// 3. **编辑工具栏**：区域确定后自动进入编辑器（`openEditor`），工具栏出现
///    在选区下方；此时区域仍可移动（拖画布）、调整（边缘手柄）——遮罩式，
///    洞动帧不动，框内实时还原对应位置原画面。
/// 4. **编辑工具**：矩形/椭圆/箭头/直线/画笔/文字/序号/马赛克/模糊 +
///    撤销重做（EditorToolbar / ToolSettingsPanel / AnnotationCanvas）。
/// 5. **完成截图**：Esc 退出；复制 (⌘↩) / 保存 (⌘S) / 贴图 (⌘P) / OCR
///    按钮完成并退出（EditorCompletion）。
/// 6. **截图历史**：所有出口自动入库（ShotHistoryStore / ShotHistoryPanel）。
@MainActor
final class ScreenshotModule: AppModule {
    static let shared = ScreenshotModule()

    let id = "screenshot"
    let displayName = "截图"
    let symbolName = "camera.viewfinder"
    var requiresScreenRecording: Bool { true }

    private var hotkeyID: UInt32?
    private var historyHotkeyID: UInt32?
    private var quickSaveHotkeyID: UInt32?
    private let selectionController = SelectionController()
    private var editorWindow: NSWindow?
    /// 编辑器出现到视图键盘就绪之间的空窗期 Esc 监听（见 openEditor）；
    /// 挂成属性是为了 dismissEditor 能一并卸掉——闭包强捕获编辑器窗口
    private var gapEscMonitor: Any?
    /// 僵尸窗口安全网：无活动会话时，Esc 落在残留的遮罩/编辑器窗口上
    /// → 强制收窗。现场证据（旧日志）：存在"遮罩持 key 但键盘监控已拆"
    /// 的残留态——Esc 全哑、点击只激活窗口，用户只能点按钮逃脱
    private var zombieGuard: Any?
    /// 屏幕参数变化（拔插/改排列/改分辨率）→ 抓帧的显示器枚举缓存失效
    private var screenParamsObserver: NSObjectProtocol?

    private init() {}

    func activate() {
        shotLog("screenshot 模块 activate()：开始注册热键")
        // 选区边框默认色换成模块品红后，老设置里存的旧默认值一次性迁过来
        ScreenshotSettingsView.migrateBorderColorDefault()
        // 僵尸窗口安全网（常驻）：无活动会话时 Esc 落在残留遮罩/编辑器
        // 窗口上 → 强制收窗（残留态里 Esc 全哑、首击只激活窗口的逃生口）
        zombieGuard = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            guard let self, event.keyCode == 53 else { return event }
            // 活动会话有自己的 Esc 处理（选区/编辑器监控），此处只兜残留
            guard self.selectionController.selectionState == nil,
                  self.editorWindow == nil,
                  let window = event.window,
                  window is SelectionOverlayWindow || window is EditorWindow
            else { return event }
            shotLog("僵尸安全网：收残留窗口 \(type(of: window)) \(window.frame)（Esc 逃生）")
            window.teardownCaptureWindow()
            self.selectionController.cancel()
            return nil
        }
        screenParamsObserver = NotificationCenter.default.addObserver(
            forName: NSApplication.didChangeScreenParametersNotification,
            object: nil,
            queue: .main
        ) { _ in
            CaptureEngine.invalidateDisplayCache()
        }
        // 冻结管道预热：启动数秒后后台抓一帧丢弃（SCK 首抓冷启动在
        // 启动期焐掉，首次热键的冻结帧与稳态同速）；不阻塞启动
        Task {
            try? await Task.sleep(nanoseconds: 4_000_000_000)
            await CaptureEngine.primePipeline()
        }
        // 屏幕录制实效性探测：授权翻转后实测抓一帧，能截就免重启生效
        // （CoreKit 不直接依赖 SCK，探测实现在 CaptureEngine，此处注入）
        PermissionManager.shared.screenCaptureEffectivenessProbe = {
            await CaptureEngine.probeScreenCaptureEffective()
        }
        #if DEBUG
        // 开发自测通道：imac://screenshot.debugrecord —— 录主屏 3 秒后自动停止，每一步
        // 结果写进 shotLog（/tmp/imac_shot_dbg.log），录出来的文件随即删除。排查录屏
        // 链路用，发布构建里没有
        let debugCommands: [(String, String, () -> Void)] = [
            ("screenshot.debugrecord", "录屏自检（引擎）", { Self.debugRecordSmokeTest(region: false) }),
            // 走完整控制流程：边框 + 停止胶囊 + 完成窗（2.5 秒后自动丢弃收窗）
            ("screenshot.debugrecordregion", "录屏自检（区域全流程）", { Self.debugRecordSmokeTest(region: true) }),
            // 长截图自动滚动自检：对 defaults 里指定的矩形（debug.scrollRect = "x,y,w,h"，
            // AppKit 坐标，须是**别的进程**的窗口——本 app 的窗口抓不到）走引擎 +
            // 真实滚轮注入，不弹浮窗/编辑器，结果写日志后丢弃
            ("screenshot.debugscroll", "长截图自检（自动滚动）", { Self.debugScrollSmokeTest() }),
            // 编辑器鼠标交互探针：真实流程开遮罩 → 确认 → 编辑器，投真实鼠标移动，
            // 看编辑器的 hover 是否活着（排查「截自己的窗口后按钮点不动」）
            ("screenshot.debugprobe", "编辑器鼠标交互探针", { [weak self] in self?.debugEditorProbe() }),
            // 不经过抓屏：合成一张画面直接开编辑器，A/B 对照新旧窗口策略。
            // 只悬停和点「矩形」工具（不复制、不入史、不碰真实剪贴板）
            ("screenshot.debugeditor", "编辑器工具栏探针（不抓屏）", { [weak self] in self?.debugEditorOnlyProbe() }),
        ]
        for (id, title, action) in debugCommands {
            CommandRegistry.shared.register(
                CommandRegistry.Command(
                    id: id,
                    title: title,
                    subtitle: "截图模块 · 开发自测",
                    symbolName: "record.circle",
                    keywords: ["debugrecord", "录屏自检"]
                ) { action() }
            )
        }
        // 独立探针 app 用：启动参数直接跑一轮（深链会被同 scheme 的正式 app
        // 抢走，无法保证路由到这个临时 bundle）
        if UserDefaults.standard.bool(forKey: "screenshot.debugEditorProbeOnLaunch") {
            Task { @MainActor [weak self] in
                try? await Task.sleep(nanoseconds: 800_000_000)
                self?.debugEditorOnlyProbe()
            }
        }
        #endif
        hotkeyID = HotkeyCenter.shared.register(
            HotkeyCenter.resolveCombo(key: "screenshot.start", default: KeyCombo(keyCode: VK.a, modifiers: [.command, .shift]))
        ) { [weak self] in
            shotLog("热键触发：startCapture")
            self?.startCapture()
        }
        // B7 快速保存：选区后不进编辑器，直接落盘 + 入库 + 复制
        quickSaveHotkeyID = HotkeyCenter.shared.register(
            HotkeyCenter.resolveCombo(key: "screenshot.quickSave", default: KeyCombo(keyCode: VK.s, modifiers: [.command, .shift]))
        ) { [weak self] in
            shotLog("热键触发：startQuickSave")
            self?.startQuickSave()
        }
        historyHotkeyID = HotkeyCenter.shared.register(
            HotkeyCenter.resolveCombo(key: "screenshot.history", default: KeyCombo(keyCode: VK.l, modifiers: [.command, .shift]))
        ) { [weak self] in
            self?.showHistory()
        }
        CommandRegistry.shared.register(
            CommandRegistry.Command(
                id: "screenshot.record",
                title: "录屏",
                subtitle: "截图模块 · 区域录制 + 系统音频/麦克风 + 裁剪",
                symbolName: "record.circle",
                keywords: ["record", "lp", "录屏", "screen recording", "video"]
            ) { [weak self] in
                self?.startRecording()
            }
        )
        CommandRegistry.shared.register(
            CommandRegistry.Command(
                id: "screenshot.scroll",
                title: "滚动长截图",
                subtitle: "截图模块 · 选区后自动滚动拼接",
                symbolName: "arrow.down.doc",
                keywords: ["scroll", "changjt", "长截图", "scrolling"]
            ) { [weak self] in
                self?.startScrollCapture()
            }
        )
        CommandRegistry.shared.register(
            CommandRegistry.Command(
                id: "screenshot.start",
                title: "截图",
                subtitle: "截图模块 · \(HotkeyCenter.resolveCombo(key: "screenshot.start", default: KeyCombo(keyCode: VK.a, modifiers: [.command, .shift])).displayString)",
                symbolName: "camera.viewfinder",
                keywords: ["screenshot", "jt", "截图", "capture", "shot"]
            ) { [weak self] in
                self?.startCapture()
            }
        )
        CommandRegistry.shared.register(
            CommandRegistry.Command(
                id: "screenshot.closePins",
                title: "关闭全部贴图",
                // 计数不写进副标题：命令注册时求值一次，写死会一直显示"当前 0 张"
                subtitle: "截图模块 · 收掉所有钉在屏幕上的贴图",
                symbolName: "pin.slash",
                keywords: ["pin", "tie tu", "贴图", "关闭"]
            ) {
                PinWindowManager.shared.closeAll()
            }
        )
        CommandRegistry.shared.register(
            CommandRegistry.Command(
                id: "screenshot.history",
                title: "截图历史",
                subtitle: "截图模块 · 查看与管理历史截图",
                symbolName: "clock.arrow.circlepath",
                keywords: ["history", "ls", "历史", "lishi", "records"]
            ) { [weak self] in
                self?.showHistory()
            }
        )
    }

    func deactivate() {
        if let zombieGuard {
            NSEvent.removeMonitor(zombieGuard)
        }
        zombieGuard = nil
        if let screenParamsObserver {
            NotificationCenter.default.removeObserver(screenParamsObserver)
        }
        screenParamsObserver = nil
        if let hotkeyID {
            HotkeyCenter.shared.unregister(hotkeyID)
        }
        hotkeyID = nil
        if let historyHotkeyID {
            HotkeyCenter.shared.unregister(historyHotkeyID)
        }
        historyHotkeyID = nil
        if let quickSaveHotkeyID {
            HotkeyCenter.shared.unregister(quickSaveHotkeyID)
        }
        quickSaveHotkeyID = nil
        // 停用 = 整个模块下线：收编辑器、结清在途选区；录屏/长截图两条命令
        // 一并注销（此前漏掉，模块关了还能从启动台发起录屏）
        dismissEditor()
        selectionController.cancel()
        CommandRegistry.shared.unregister(id: "screenshot.start")
        CommandRegistry.shared.unregister(id: "screenshot.closePins")
        CommandRegistry.shared.unregister(id: "screenshot.history")
        CommandRegistry.shared.unregister(id: "screenshot.record")
        CommandRegistry.shared.unregister(id: "screenshot.scroll")
        #if DEBUG
        CommandRegistry.shared.unregister(id: "screenshot.debugrecord")
        CommandRegistry.shared.unregister(id: "screenshot.debugrecordregion")
        CommandRegistry.shared.unregister(id: "screenshot.debugscroll")
        CommandRegistry.shared.unregister(id: "screenshot.debugprobe")
        CommandRegistry.shared.unregister(id: "screenshot.debugeditor")
        #endif
    }

    #if DEBUG
    // MARK: - 编辑器鼠标交互探针（发布构建里没有）

    /// 探针期间编辑器的光标决策次数（logCursor 里累加——hover 活着的信号）
    static var debugProbeCursorLogs = 0
    /// 探针期间本 app 收到的鼠标事件落在哪个窗口（类型/层级/尺寸）
    static var debugProbeEvents: [String] = []
    /// 工具栏各按钮在编辑器窗口坐标里的实测位置（key = 提示文案）
    static var debugProbeButtonFrames: [String: CGRect] = [:]
    /// 各按钮实际收到的 hover / 点击次数（key = 提示文案）
    static var debugProbeButtonHovers: [String: Int] = [:]
    static var debugProbeButtonClicks: [String: Int] = [:]

    /// 复现「iMac 已是前台 app（开着监控维护中心）时截它自己的窗口」：开监控维护
    /// 中心 → startCapture → 等遮罩转 key → 直接按窗口矩形确认 → 编辑器接管
    /// （或按自检开关复用旧遮罩）→ 投真实鼠标到工具栏按钮，检查 hover 与点击。
    /// 结果写 shotLog（找「probe result」行）。
    /// 副作用：监控维护中心与截图遮罩/编辑器先后出现几秒，鼠标被挪动后放回；
    /// 只点矩形工具（不复制、不入史、不碰真实剪贴板）。
    /// -screenshot.debugProbeActive <bool>：1 = 先开监控维护中心（复现场景），
    /// 0 = 对照组（app 不激活，普通流程）。
    /// -screenshot.debugProbeOther <bool>：开着监控维护中心但截屏中央的普通区域
    ///（区分「app 已激活」与「截的是自己的窗口」两个因素）
    /// -screenshot.debugReuseOverlay <bool>：1 = 恢复旧的复用窗口路径做对照。
    private func debugEditorProbe() {
        let active = UserDefaults.standard.bool(forKey: "screenshot.debugProbeActive")
        let otherTarget = UserDefaults.standard.bool(forKey: "screenshot.debugProbeOther")
        Self.resetProbeCounters()
        Task { @MainActor [self] in
            guard editorWindow == nil else {
                shotLog("probe result: skipped（编辑器开着）")
                return
            }
            let monitor = NSEvent.addLocalMonitorForEvents(matching: [.mouseMoved, .leftMouseDown, .leftMouseUp]) { event in
                let window = event.window.map { "\(type(of: $0))/\(Int($0.level.rawValue))/\(Int($0.frame.width))x\(Int($0.frame.height))" } ?? "nil"
                Self.debugProbeEvents.append("\(event.type.rawValue):\(window)")
                return event
            }
            defer { NSEvent.removeMonitor(monitor) }
            // 复现场景：iMac 已是前台 app，监控维护中心是 key 窗口
            var target: NSWindow?
            if active {
                CleanModule.shared.openScanWindowPublic(page: .monitorCenter)
                _ = await debugWait(timeout: 3) { NSApp.isActive && NSApp.keyWindow?.title == "监控维护中心" }
                target = NSApp.windows.first { $0.isVisible && $0.title == "监控维护中心" }
            }
            // 对照组 / 普通区域：鼠标所在屏中央 600×400
            let visible = (NSScreen.screenWithMouse ?? NSScreen.main)?.visibleFrame ?? .zero
            let neutral = CGRect(x: visible.midX - 300, y: visible.midY - 200, width: 600, height: 400)
            let rect = (active && !otherTarget) ? (target?.frame ?? neutral) : neutral
            shotLog("probe start: active=\(active) appActive=\(NSApp.isActive) key=\(NSApp.keyWindow?.title ?? "-") rect=\(Int(rect.width))x\(Int(rect.height))")
            startCapture()
            guard await debugWait(timeout: 3, { self.selectionController.debugOverlaysKeyed }) else {
                shotLog("probe result: 遮罩没转 key")
                selectionController.cancel()
                target?.close()
                return
            }
            selectionController.debugConfirm(rect: rect)
            guard await debugWait(timeout: 3, { self.editorWindow != nil }) else {
                shotLog("probe result: 编辑器没开")
                return
            }
            try? await Task.sleep(nanoseconds: 700_000_000)
            await self.debugExerciseToolbar(label: "full")
            dismissEditor()
            target?.close()
        }
    }

    /// 不经过抓屏的编辑器探针：合成画面直接开编辑器，用来高频 A/B 对照窗口
    /// 交接策略。只点矩形工具，不复制、不入史、不碰真实剪贴板
    private func debugEditorOnlyProbe() {
        Self.resetProbeCounters()
        Task { @MainActor [self] in
            guard editorWindow == nil else {
                shotLog("toolbar probe synthetic: skipped（编辑器开着）")
                return
            }
            selectionController.cancel()
            let screen = NSScreen.screenWithMouse ?? NSScreen.main ?? NSScreen.screens[0]
            let rect = screen.frame.insetBy(dx: 160, dy: 140)
            let image = NSImage(size: rect.size)
            image.lockFocus()
            NSColor.systemTeal.setFill()
            NSBezierPath(rect: CGRect(origin: .zero, size: rect.size)).fill()
            NSColor.white.setFill()
            ("工具栏探针" as NSString).draw(at: CGPoint(x: 120, y: 120), withAttributes: [
                .font: NSFont.boldSystemFont(ofSize: 42), .foregroundColor: NSColor.white,
            ])
            image.unlockFocus()
            // 旧路径对照：先放一个已持键的选区面板，openEditor 会接管它
            if UserDefaults.standard.bool(forKey: "screenshot.debugReuseOverlay") {
                selectionController.debugInstallKeyedOverlay(for: screen)
            }
            openEditor(shot: .init(image: image, rect: rect))
            try? await Task.sleep(nanoseconds: 800_000_000)
            await self.debugExerciseToolbar(label: "synthetic")
            dismissEditor()
        }
    }

    private static func resetProbeCounters() {
        Self.debugProbeCursorLogs = 0
        Self.debugProbeEvents = []
        Self.debugProbeButtonFrames = [:]
        Self.debugProbeButtonHovers = [:]
        Self.debugProbeButtonClicks = [:]
    }

    /// 用真实鼠标事件走工具栏的 hover / 点击；只点「矩形」工具，不触碰任何
    /// 完成动作。坐标从 SwiftUI 的实测按钮框换算，避免把「点错位置」误判为失效
    @MainActor
    private func debugExerciseToolbar(label: String) async {
        let saved = NSEvent.mouseLocation
        defer {
            Self.debugPostMouseMoved(to: saved)
            shotLog("toolbar probe \(label): events=\(Self.debugProbeEvents.suffix(8))")
        }
        let help = "矩形 · 拖拽绘制（⇧ 正方形，可填充）"
        guard let frame = Self.debugProbeButtonFrames[help], let window = editorWindow else {
            shotLog("toolbar probe \(label): MISSING_BUTTON frames=\(Self.debugProbeButtonFrames.keys.sorted())")
            return
        }
        let point = CGPoint(
            x: window.frame.minX + frame.midX,
            y: window.frame.minY + window.frame.height - frame.midY
        )
        let before = Self.debugProbeCursorLogs
        shotLog("toolbar probe \(label): start reuse=\(UserDefaults.standard.bool(forKey: "screenshot.debugReuseOverlay")) key=\(window.isKeyWindow) frame=\(frame) point=\(point)")
        Self.debugPostMouseMoved(to: point)
        try? await Task.sleep(nanoseconds: 500_000_000)
        let hovers = Self.debugProbeButtonHovers[help] ?? 0
        let down = Self.debugPostMouse(to: point, type: .leftMouseDown)
        try? await Task.sleep(nanoseconds: 80_000_000)
        let up = Self.debugPostMouse(to: point, type: .leftMouseUp)
        try? await Task.sleep(nanoseconds: 500_000_000)
        let clicks = Self.debugProbeButtonClicks[help] ?? 0
        let selected = window.contentView?.hitTest(window.convertPoint(fromScreen: point)) != nil
        let result = hovers > 0 && clicks > 0 ? "PASS" : "FAIL"
        shotLog("toolbar probe \(label): result=\(result) hovers=\(hovers) clicks=\(clicks) cursorLogs=\(Self.debugProbeCursorLogs - before) down=\(down) up=\(up) hitTest=\(selected) appActive=\(NSApp.isActive) editorKey=\(editorWindow?.isKeyWindow == true)")
    }

    /// 轮询等待（探针用）
    private func debugWait(timeout: TimeInterval, _ condition: @MainActor () -> Bool) async -> Bool {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            if condition() { return true }
            try? await Task.sleep(nanoseconds: 50_000_000)
        }
        return condition()
    }

    /// 投一个真实的鼠标移动（AppKit 全局坐标 → CG 左上原点）。要有辅助功能权限
    private static func debugPostMouseMoved(to point: NSPoint) {
        _ = debugPostMouse(to: point, type: .mouseMoved)
    }

    @discardableResult
    private static func debugPostMouse(to point: NSPoint, type: CGEventType) -> Bool {
        let primary = NSScreen.screens.first ?? NSScreen.main
        let cg = CGPoint(x: point.x, y: (primary?.frame.height ?? 0) - point.y)
        guard let event = CGEvent(mouseEventSource: nil, mouseType: type, mouseCursorPosition: cg, mouseButton: .left) else {
            return false
        }
        if type == .leftMouseDown || type == .leftMouseUp {
            event.setIntegerValueField(.mouseEventClickState, value: 1)
        }
        event.post(tap: .cghidEventTap)
        return true
    }
    #endif

    #if DEBUG
    /// 长截图自动滚动自检（见命令注册处）。光标会被挪到目标矩形中间几秒
    static func debugScrollSmokeTest() {
        let raw = UserDefaults.standard.string(forKey: "debug.scrollRect") ?? ""
        let parts = raw.split(separator: ",").compactMap { Double($0) }
        guard parts.count == 4 else {
            shotLog("长截图自检：debug.scrollRect 没设成 x,y,w,h（\(raw)）")
            return
        }
        let rect = CGRect(x: parts[0], y: parts[1], width: parts[2], height: parts[3])
        Task { @MainActor in
            let granted = PermissionManager.checkAccessibility()
            shotLog("长截图自检：开始 rect=\(raw) 辅助功能=\(granted)")
            guard granted else {
                shotLog("长截图自检：没有辅助功能授权，发不了滚轮事件")
                return
            }
            let scroller = ScrollScroller(rect: rect)
            let stopFlag = ScrollCaptureEngine.StopFlag()
            var config = ScrollCaptureEngine.Config()
            config.maxDuration = 12
            let started = Date()
            do {
                let image = try await ScrollCaptureEngine.run(
                    rect: rect, config: config, stopFlag: stopFlag,
                    scroll: { points in await scroller.scroll(by: points) },
                    progress: { _, count in shotLog("长截图自检：进度 \(count) 帧") },
                    status: { value in shotLog("长截图自检：状态 \(value)") }
                )
                shotLog("长截图自检：完成 \(Int(image.size.width))×\(Int(image.size.height))px 用时 \(String(format: "%.1f", Date().timeIntervalSince(started)))s（结果丢弃）")
                if let cg = image.cgImage(forProposedRect: nil, context: nil, hints: nil) {
                    try? FileManager.default.createDirectory(atPath: "/tmp/imac-scroll-debug", withIntermediateDirectories: true)
                    try? NSBitmapImageRep(cgImage: cg).representation(using: .png, properties: [:])?
                        .write(to: URL(fileURLWithPath: "/tmp/imac-scroll-debug/selftest.png"))
                }
            } catch {
                shotLog("长截图自检：失败 \(error.localizedDescription)")
            }
            scroller.restoreCursor()
        }
    }

    static func debugRecordSmokeTest(region: Bool) {
        Task { @MainActor in
            if region {
                // 主屏正中 600×400，走真实控制流程；有副屏时（环境变量 IMAC_DEBUG_LAST_SCREEN=1）用最后一块屏
                let screens = NSScreen.screens
                let useLast = ProcessInfo.processInfo.environment["IMAC_DEBUG_LAST_SCREEN"] == "1" && screens.count > 1
                guard let screen = useLast ? screens.last : screens.first else { return }
                shotLog("录屏自检：所用屏 frame=\(screen.frame) scale=\(screen.backingScaleFactor) id=\(CaptureEngine.displayID(for: screen).map(String.init) ?? "nil")")
                let rect = CGRect(x: screen.frame.midX - 300, y: screen.frame.midY - 200, width: 600, height: 400)
                shotLog("录屏自检：区域全流程开始 rect=\(rect)")
                RecordingController.shared.start(rect: rect)
                try? await Task.sleep(nanoseconds: 3_000_000_000)
                shotLog("录屏自检：调用停止 phase=\(ScreenRecorder.shared.phase)")
                RecordingController.shared.stop()
                try? await Task.sleep(nanoseconds: 2_500_000_000)
                let pendingName = RecordingController.shared.pendingURL?.lastPathComponent ?? "nil"
                shotLog("录屏自检：处理窗状态 pendingURL=\(pendingName) 说明=\(RecordingController.shared.savedMessage ?? "无")")
                // 「裁剪并保存」的第一步（导出）也走一遍
                if let url = RecordingController.shared.pendingURL {
                    let temp = FileManager.default.temporaryDirectory.appendingPathComponent("imac-debug-trim.mp4")
                    try? FileManager.default.removeItem(at: temp)
                    do {
                        try await ScreenRecorder.trim(source: url, startSeconds: 0.5, endSeconds: 1.5, to: temp)
                        let size = (try? FileManager.default.attributesOfItem(atPath: temp.path)[.size] as? NSNumber)?.intValue ?? -1
                        shotLog("录屏自检：裁剪导出成功 \(size) 字节")
                        try? FileManager.default.removeItem(at: temp)
                    } catch {
                        shotLog("录屏自检：裁剪导出失败 \(error.localizedDescription)")
                    }
                }
                RecordingController.shared.discard()
                shotLog("录屏自检：已丢弃并收窗")
                return
            }
            shotLog("录屏自检：开始（主屏整屏，3 秒）")
            do {
                try await ScreenRecorder.shared.start(rect: nil)
            } catch {
                shotLog("录屏自检：start 失败 \(error.localizedDescription)")
                return
            }
            try? await Task.sleep(nanoseconds: 3_000_000_000)
            do {
                let recording = try await ScreenRecorder.shared.stop()
                let url = recording.url
                let size = (try? FileManager.default.attributesOfItem(atPath: url.path)[.size] as? NSNumber)?.intValue ?? -1
                let duration = (try? await AVURLAsset(url: url).load(.duration).seconds) ?? -1
                shotLog("录屏自检：stop 成功 \(size) 字节 时长=\(String(format: "%.2f", duration))s 说明=\(recording.note ?? "无")（文件随即删除）")
                try? FileManager.default.removeItem(at: url)
            } catch {
                shotLog("录屏自检：stop 失败 \(error.localizedDescription)")
            }
        }
    }
    #endif

    var settingsView: AnyView? {
        AnyView(ScreenshotSettingsView())
    }

    func menuItems() -> [NSMenuItem] {
        let captureItem = NSMenuItem(
            title: "截图  \(captureHotkeyDisplay)",
            action: #selector(startCaptureFromMenu),
            keyEquivalent: ""
        )
        captureItem.target = self

        let historyItem = NSMenuItem(
            title: "截图历史（\(ShotHistoryStore.shared.items.count)）",
            action: #selector(showHistoryFromMenu),
            keyEquivalent: ""
        )
        historyItem.target = self

        let scrollItem = NSMenuItem(
            title: "滚动长截图…",
            action: #selector(startScrollCaptureFromMenu),
            keyEquivalent: ""
        )
        scrollItem.target = self

        let recordItem = NSMenuItem(
            title: "录屏…",
            action: #selector(startRecordingFromMenu),
            keyEquivalent: ""
        )
        recordItem.target = self

        let pinItem = NSMenuItem(
            title: "关闭全部贴图（\(PinWindowManager.shared.count)）",
            action: #selector(closePins),
            keyEquivalent: ""
        )
        pinItem.target = self
        // 录屏 / 滚动长截图自加入起就建了菜单项却没放进返回数组（菜单栏里
        // 一直没有，只能从命令面板进）——验收清单写的是菜单入口，补回
        return [captureItem, scrollItem, recordItem, historyItem, pinItem]
    }

    // MARK: - 步骤1+2：区域选择与确定

    /// 当前生效的截图热键（用户可在设置改；菜单/命令面板动态显示，
    /// 不再硬编码——曾因用户自定义 ⌥1 而菜单仍显示 ⌘⇧A 造成"热键失灵"错觉）
    private var captureHotkeyDisplay: String {
        HotkeyCenter.resolveCombo(
            key: "screenshot.start",
            default: KeyCombo(keyCode: VK.a, modifiers: [.command, .shift])
        ).displayString
    }

    /// 插件取图入口（imac.captureSelection）：复用同一条选区管线，但选完
    /// 不进编辑器——PNG 直接交回插件。取消/失败回 nil；完成后把键盘焦点
    /// 还给启动台面板（选区遮罩夺走过 key）
    func captureForPlugin(completion: @escaping (NSImage?) -> Void) {
        guard PermissionManager.shared.ensure([.screenRecording]) else {
            NSSound.beep()
            completion(nil)
            return
        }
        guard PermissionManager.shared.gateScreenRecordingEffectiveness() else {
            completion(nil)
            return
        }
        // 编辑器还开着、长截图还在进行：先收掉（防止编辑器+遮罩叠加）
        dismissEditor()
        ScrollCaptureController.shared.cancel()
        // 面板是自家庄窗口，CG 冻结路径不排除本 app——不藏会拍进画面
        LauncherModule.shared.setPanelVisibleForCapture(false)
        selectionController.begin { result in
            switch result {
            case .success(let shot):
                completion(shot.image)
            case .failure(let error):
                if case .cancelled = error {
                    completion(nil)
                    LauncherModule.shared.setPanelVisibleForCapture(true)
                    return
                }
                let alert = NSAlert()
                alert.messageText = "截图失败"
                alert.informativeText = error.localizedDescription
                alert.runModal()
                completion(nil)
            }
            LauncherModule.shared.setPanelVisibleForCapture(true)
        }
    }

    func startCapture() {
        guard PermissionManager.shared.ensure([.screenRecording]) else {
            NSSound.beep()
            return
        }
        // 授权在运行中完成的：macOS 要求重启才生效，弹窗一键重启
        guard PermissionManager.shared.gateScreenRecordingEffectiveness() else { return }
        // 编辑器还开着、长截图还在进行：都先收掉（防止新旧编辑器+遮罩叠加）
        dismissEditor()
        ScrollCaptureController.shared.cancel()
        // 历史窗口不隐藏不挪层（截图全程保持原样；见
        // ShotHistoryPanelController 头注释——隐藏/恢复逻辑正是沉底来源）
        // 选区遮罩的收场由 SelectionController 在确认/取消时统一完成
        selectionController.begin { [weak self] result in
            switch result {
            case .success(let shot):
                self?.openEditor(shot: shot)
            case .failure(let error):
                self?.reportCaptureFailure(error)
            }
        }
    }

    /// 当前生效的编辑器会话选区（重裁剪后更新；窗口尺寸/贴图尺寸跟随）
    private var currentEditorRect: CGRect = .zero

    /// 贴图「重新编辑」入口：在贴图原位重开标注编辑器
    func reopenEditor(image: NSImage, at rect: CGRect) {
        openEditor(shot: SelectionController.CapturedShot(image: image, rect: rect))
    }

    // MARK: - 步骤3+4+5：编辑器（工具栏自动出现 → 工具标注 → 完成退出）

    /// 编辑器画布的位置（AppKit 全局坐标）。原大放得下就原位原样（1:1 还原，见
    /// openEditor）；放不下的（贴图重开、长截图的长图）等比缩小，以选区为中心摆，
    /// 并收回可视区——顶部让开菜单栏，底部给工具栏留出一行（它优先摆在选区下方
    /// 外侧，才不会压住画面）。此前仍按原 rect 的原点摆缩小后的画布，长图顶部
    /// 整段跑到屏幕外：用户拖上下沿裁剪时，框选的根本不是看到的那一段
    static func canvasRect(for rect: CGRect, fitScale: CGFloat, on screen: NSScreen) -> CGRect {
        guard fitScale < 1 else { return rect }
        let visible = screen.visibleFrame
        let top = visible.maxY - 8
        let bottom = max(visible.minY, screen.frame.minY + 86) + 8
        let scale = min(
            fitScale,
            (visible.width - 16) / max(rect.width, 1),
            max(60, top - bottom) / max(rect.height, 1)
        )
        let size = CGSize(width: max(60, rect.width * scale), height: max(60, rect.height * scale))
        var origin = CGPoint(x: rect.midX - size.width / 2, y: rect.midY - size.height / 2)
        origin.x = min(max(origin.x, visible.minX + 8), visible.maxX - 8 - size.width)
        origin.y = min(max(origin.y, bottom), top - size.height)
        return CGRect(origin: origin, size: size)
    }

    /// 收掉当前编辑器并还原 app 形态。所有「编辑器还开着」的出口统一走这里：
    /// 完成/退出（onDismiss）、空窗期 Esc、开始新会话（截图/快速保存/插件取图/
    /// 录屏/长截图）、停用模块。只 orderOut 不够——窗口要真正释放（见
    /// `teardownCaptureWindow()`），编辑器期间临时切的 .regular 也要按
    /// Dock 策略还原，否则这次选区一旦取消，Dock 图标就一直留着
    private func dismissEditor() {
        if let gapEscMonitor {
            NSEvent.removeMonitor(gapEscMonitor)
            self.gapEscMonitor = nil
        }
        // 没有编辑器时什么都不动：新会话开始都会调用这里，不能顺手去还原
        // 激活策略（别的模块临时切到 .regular 的窗口可能还开着）
        guard let window = editorWindow else { return }
        // 取词浮层是编辑器的子窗口，先关掉，不等下一拍随宿主视图收场
        LiveTextPanelController.shared.dismiss()
        window.teardownCaptureWindow()
        editorWindow = nil
        DockPolicyManager.shared.restore()
    }

    /// 编辑器开在选区所在屏；画布 1:1 原样还原（见 fitScale 注释）
    private func openEditor(shot: SelectionController.CapturedShot) {
        dismissEditor()

        // 编辑器开在选区所在屏（手画/窗口选择都发生在鼠标所在屏，
        // 与 ScreenPicker.preferred 一致；贴图重编辑用选区 rect 判定）
        let screen = ((NSScreen.screens ?? []).first { $0.frame.contains(shot.rect) })
            ?? ScreenPicker.preferred()
            ?? NSScreen.screens[0]
        // 1:1 原样还原：画布（选区洞口）= 选区在原屏的原位置原大小——
        // 冻结帧垫底与导出裁剪都按这一坐标，保证整屏/最大化窗口截图
        // 导出为原选区全尺寸（旧版按 visible 预留工具栏边距整体缩小，
        // 造成大选区"所截非所选"的中心裁剪 + 尺寸偏小）。
        // 仅当选区放不进所在屏（贴图重开/滚动拼接超屏图）才等比缩小适配，
        // 洞口内容仍对应该选区原图。
        let fitScale = min(
            1,
            screen.frame.width / max(shot.rect.width, 1),
            screen.frame.height / max(shot.rect.height, 1)
        )

        // 窗口策略（macshot 核心）：**优先原地接管选区所在屏的遮罩窗口**
        // ——contentView 换成编辑器即完成"遮罩→编辑器"切换。屏幕上始终
        // 有我们的窗口盖着（无交接空窗）、窗口一直是 key（键盘不断线）、
        // 窗口上已建立的事件通道原样保留。70b7736 曾改为「始终新建
        // EditorWindow」以修「app 已激活时换装后工具栏全哑」，但真实源码
        // 探针证明新窗口收不到 mouseDragged——按下/抬起/悬停都到、唯独
        // 拖动事件根本进不了 app（选区拖不动、标注画笔全哑，与用户现场
        // 完全一致），已回退；「app 已激活时换装」的挂载问题改由下面的
        // 失活-再激活 churn 修复（探针 S1/S2 双场景实测全活）。接管不到
        // （贴图重开/滚动拼接等无选区会话的路径）才新建 EditorWindow
        let appWasActive = NSApp.isActive
        let reused = selectionController.takeOverlayWindow(containing: shot.rect)
        let window: NSPanel
        if let reused {
            window = reused
            window.level = .screenSaver
            shotLog("editor 复用选区窗口（appWasActive=\(appWasActive)）")
        } else {
            window = EditorWindow(contentRect: screen.frame)
            window.level = .screenSaver
            shotLog("editor 新建窗口（无选区会话可接管）")
        }

        // 画布初始显示 rect（SwiftUI 全局左上原点）：原选区位置；缩小显示的
        // 以选区为中心摆，并收回可视区——此前仍用原 rect 的原点摆缩小后的
        // 画布，长图的顶部整段跑到屏幕外（用户拖上下沿裁剪时框选的根本不是
        // 看到的那一段）
        let mainMaxY = NSScreen.screens.first?.frame.maxY ?? 0
        let canvas = Self.canvasRect(for: shot.rect, fitScale: fitScale, on: screen)
        let initialCanvas = CGRect(
            x: canvas.minX,
            y: mainMaxY - canvas.maxY,
            width: canvas.width,
            height: canvas.height
        )
        // 窗口在 SwiftUI 全局坐标的原点（窗口=屏 frame，恒定不动）
        let windowSwiftOrigin = CGPoint(
            x: screen.frame.minX,
            y: mainMaxY - screen.frame.maxY
        )

        // 冻结帧（遮罩式底层）：选区所在屏的定格画面；选区会话已交付
        // 时必然有值，贴图重编辑/滚动拼接等无冻结上下文时退化为仅选区画面
        let frozenImage = shot.frozenScreenImage ?? shot.image
        let frozenFrame: CGRect = shot.frozenScreenFrame.map { frame in
            CGRect(
                origin: CGPoint(x: frame.minX, y: mainMaxY - frame.maxY),
                size: frame.size
            )
        } ?? initialCanvas

        currentEditorRect = shot.rect
        // 键盘空窗期兜底：选区的 Esc 监控在 deliver→finishSession 时已移除，
        // 编辑器自己的监控要等视图 onAppear 才装上——中间几十毫秒按 Esc
        // 无人响应（"选区确定后 Esc 退不出截图"）。此处先挂一个仅守本窗口
        // 的临时 Esc 监控，视图键盘就绪后由 onKeyboardReady 撤掉。
        let contentView = ScreenshotEditorView(
            frozenImage: frozenImage,
            frozenFrame: frozenFrame,
            initialCanvas: initialCanvas,
            windowSwiftOrigin: windowSwiftOrigin,
            windowSwiftSize: screen.frame.size,
            onDismiss: { [weak self] in
                shotLog("onDismiss：退出编辑器（按钮/Esc/右键触发）")
                self?.dismissEditor()
                // 兜底：任何路径漏收的**可见**编辑器窗口一并收掉——Esc 永远退得干净
                for stale in NSApp.windows
                where stale.isVisible && stale.contentView is NSHostingView<ScreenshotEditorView> {
                    shotLog("onDismiss：额外收可见编辑器窗口 \(stale.frame)")
                    stale.teardownCaptureWindow()
                }
            },
            onRegionDidChange: { [weak self] swiftRect in
                // 选区变化：更新贴图尺寸基准（SwiftUI 左上 → AppKit 左下）
                let mainMaxY = NSScreen.screens.first?.frame.maxY ?? 0
                self?.currentEditorRect = CGRect(
                    x: swiftRect.minX,
                    y: mainMaxY - swiftRect.maxY,
                    width: swiftRect.width,
                    height: swiftRect.height
                )
            },
            onPin: { [weak self] image in
                // 1:1 当前区域尺寸贴图（重裁剪后跟随）
                let rect = self?.currentEditorRect ?? shot.rect
                PinWindowManager.shared.pin(
                    image: image,
                    preferredSize: rect.size,
                    at: CGPoint(x: rect.midX, y: rect.midY)
                )
            },
            onKeyboardReady: { [weak self] in
                if let monitor = self?.gapEscMonitor {
                    NSEvent.removeMonitor(monitor)
                    self?.gapEscMonitor = nil
                }
            },
            onScrollCapture: { [weak self] rect in
                self?.scrollCapture(rect: rect)
            },
            onRecord: { rect in
                RecordingController.shared.start(rect: rect)
            }
        )
        let hosting = EditorHostingView(rootView: contentView)
        window.contentView = hosting
        if gapEscMonitor == nil {
            // 视图 onAppear 尚未跑（contentView 刚挂上）：装临时监控
            gapEscMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
                guard event.keyCode == 53, let win = event.window, win === window else { return event }
                shotLog("gap esc：空窗期退出")
                // 此刻文字输入不可能已开始：直接退出整个截图
                self?.dismissEditor()
                return nil
            }
        }
        shotLog("editor open：screen=\(Int(screen.frame.width))×\(Int(screen.frame.height)) appWasActive=\(appWasActive)")
        // 清场（收一切孤儿遮罩/编辑器窗口）：放在激活**之前**——激活后再
        // orderOut 会把激活权抖回旧 app（编辑器键盘全哑的历史现场）；
        // 清掉的窗口也绝不会再挡本会话的点击/hover
        for orphan in NSApp.windows
        where orphan !== window && (orphan is SelectionOverlayWindow || orphan is EditorWindow) {
            if orphan.isVisible {
                shotLog("清场：收孤儿窗口 \(type(of: orphan)) \(orphan.frame)")
                orphan.teardownCaptureWindow()
            }
        }
        hosting.layoutSubtreeIfNeeded()
        if appWasActive {
            // S2（app 已激活，如开着监控维护中心截自己的窗口）：换装后先
            // 失活、持键上屏，下一拍再恢复激活——这次激活churn让 AppKit/
            // SwiftUI 把鼠标 tracking 完整挂上（真实失败基线实测：直接换装
            // 则 hover/点击/拖动手势全哑——70b7736 想修的那个 bug 的真修
            // 法）。屏幕此刻已被冻结帧盖满，激活切换用户不可见；保存/取词
            // 等后续动作依赖的激活语义由下一拍的恢复保住
            NSApp.deactivate()
        } else {
            // S1（app 后台，热键触发的常态）：同步激活（历史验证序列）
            NSApp.setActivationPolicy(.regular)
            NSApp.activate(ignoringOtherApps: true)
        }
        window.makeKeyAndOrderFront(nil)
        // 复用遮罩窗口换 contentView 后必须重指 firstResponder：默认仍指向
        // 已移除的旧遮罩 hosting（悬空）——SwiftUI 的手势/hover 绑定
        // responder 链，悬空时整个交互层僵死（mouseDown 能到 AppKit 但
        // 按钮/onHover 全不响应；键盘监控不走 responder 所以 Esc 正常）
        window.makeFirstResponder(hosting)
        window.displayIfNeeded()
        editorWindow = window
        if appWasActive {
            DispatchQueue.main.async {
                NSApp.setActivationPolicy(.regular)
                NSApp.activate(ignoringOtherApps: true)
            }
        }
        shotLog("editor 上屏：isActive=\(NSApp.isActive) isKey=\(window.isKeyWindow)")
        shotLog("editor 键状态：isKey=\(window.isKeyWindow)（复现 Esc 哑/首击不达按钮时看此行）")
        // 补键保险：全屏会话偶发开窗后未持键（现象即 Esc 失效、第一次
        // 点击只激活窗口不达按钮）——下一拍复查，未持键则重新 makeKey
        DispatchQueue.main.async { [weak window] in
            guard let window else { return }
            if !window.isKeyWindow {
                shotLog("editor 未持键：补 makeKey")
                window.makeKeyAndOrderFront(nil)
                shotLog("editor 补键后 isKey=\(window.isKeyWindow)")
            }
        }
    }

    @objc private func startCaptureFromMenu() {
        startCapture()
    }

    // MARK: - B7 快速保存：选区后直接落盘+入库+复制，不进编辑器

    func startQuickSave() {
        guard PermissionManager.shared.ensure([.screenRecording]) else {
            NSSound.beep()
            return
        }
        guard PermissionManager.shared.gateScreenRecordingEffectiveness() else { return }
        dismissEditor()
        ScrollCaptureController.shared.cancel()
        selectionController.begin { [weak self] result in
            guard let self else { return }
            switch result {
            case .success(let shot):
                self.quickSave(image: shot.image)
            case .failure(let error):
                self.reportCaptureFailure(error)
            }
        }
    }

    /// 选区会话失败提示（取消不提示）。此前只有「截图」入口会报错，快速
    /// 保存/录屏/长截图在抓帧失败时是静默无反应
    private func reportCaptureFailure(_ error: SelectionController.SelectionError) {
        if case .cancelled = error { return }
        let alert = NSAlert()
        alert.messageText = "截图失败"
        alert.informativeText = error.localizedDescription
        alert.runModal()
    }

    /// 其它模块复用选区前的统一收场（截图翻译）：编辑器还开着、长截图还在
    /// 进行都先收掉，和截图自己的各入口同一套前置条件——否则两套全屏遮罩
    /// （同为 screenSaver 层级）会叠在一起
    func prepareForSharedSelection() {
        dismissEditor()
        ScrollCaptureController.shared.cancel()
    }

    /// 默认截图目录（未配置时的目录选择起点）
    static var defaultSaveDirectory: URL {
        URL(fileURLWithPath: NSHomeDirectory() + "/Pictures/iMac", isDirectory: true)
    }

    /// 当前生效的保存目录（已配置返回；未配置返回默认，用于打开面板起点）
    static var resolvedSaveDirectory: URL {
        let configured = UserDefaults.standard.string(forKey: "screenshot.saveDirectory") ?? ""
        return configured.isEmpty
            ? defaultSaveDirectory
            : URL(fileURLWithPath: configured, isDirectory: true)
    }

    private static func timestamp() -> String {
        let formatter = DateFormatter()
        formatter.dateFormat = "yyyyMMdd_HHmmss"
        return formatter.string(from: Date())
    }

    /// 快速保存落盘：入历史 + 按配置落盘（自动目录 / 首次询问后记住 / 每次询问）+ 复制。
    /// - 未设置目录：弹目录选择，选中后记住（下次自动）；取消 = 放弃本次落盘
    /// - 「每次询问」模式：每张弹 NSSavePanel
    /// - 复制 + 蜂鸣仅在实际写出文件后给出（取消无副作用，图仍可在历史面板找回）
    /// 目的地先定，PNG 编码只在入库的后台队列做一次，同一份字节写文件 + 进剪贴板。
    /// 此前主线程先同步走一遍 TIFF→PNG（大图几百 ms，保存面板弹出前先卡一下），
    /// 入库时又编码一次
    private func quickSave(image: NSImage) {
        // 保存/目录选择面板都是模态的，而此刻选区遮罩还盖在 screenSaver 层
        //（成功交付是先回调后收场）——不先收掉，面板会被整体挡住
        selectionController.dismissOverlays()
        let defaults = UserDefaults.standard
        // 键不存在时 bool(forKey:) 返回 false，与「默认每次询问」不符 → 显式回落
        let askEveryTime = defaults.object(forKey: "screenshot.saveAskEveryTime") as? Bool ?? true
        let destination: URL?
        if askEveryTime {
            let panel = NSSavePanel()
            panel.allowedContentTypes = [.png]
            panel.nameFieldStringValue = "截图 \(Self.timestamp()).png"
            panel.directoryURL = Self.resolvedSaveDirectory
            NSApp.activate(ignoringOtherApps: true)
            destination = panel.runModal() == .OK ? panel.url : nil
            if destination == nil {
                shotLog("quickSave：询问模式用户取消")
            }
        } else {
            let configured = defaults.string(forKey: "screenshot.saveDirectory") ?? ""
            if configured.isEmpty {
                guard let picked = ScreenshotSettingsView.presentDirectoryChooser() else {
                    shotLog("quickSave：首次目录选择被取消，放弃落盘（图已入历史）")
                    ShotHistoryStore.shared.recordAsync(image)
                    return
                }
                defaults.set(picked.path, forKey: "screenshot.saveDirectory")
            }
            destination = Self.resolvedSaveDirectory.appendingPathComponent("截图 \(Self.timestamp()).png")
        }
        // 取消也入历史（图仍可在历史面板找回），只是不落盘、不动剪贴板
        ShotHistoryStore.shared.recordAsync(image) { [weak self] pngData in
            guard let destination else { return }
            self?.writeQuickSave(png: pngData, image: image, to: destination)
        }
    }

    /// 写出 PNG + 双风味剪贴板 + 完成蜂鸣（失败蜂鸣示警）。
    /// 入库 completion 回在主线程，携带后台编好的 PNG 字节
    private func writeQuickSave(png: Data?, image: NSImage, to url: URL) {
        guard let png else {
            NSSound.beep()
            return
        }
        do {
            try FileManager.default.createDirectory(
                at: url.deletingLastPathComponent(), withIntermediateDirectories: true
            )
            try png.write(to: url)
            // 双风味直写（与编辑器 copyAction 同约定）：PNG 字节优先
            //（微信/企微取 PNG 风味的字节级所见即所得）+ TIFF（NSImage 兼容）。
            // TIFF 取自身 rep：tiffRepresentation 在本进程会被在屏 2x 窗口重栅格化
            let tiff = (image.representations.first as? NSBitmapImageRep)?.tiffRepresentation
            ClipboardMonitor.shared.performProgrammaticWrite {
                let pasteboard = NSPasteboard.general
                pasteboard.clearContents()
                pasteboard.setData(png, forType: .png)
                if let tiff {
                    pasteboard.setData(tiff, forType: .tiff)
                }
            }
            NSSound.beep() // 完成 Feedback（macshot 快速模式同款轻提示）
            shotLog("quickSave 完成：\(url.path)")
        } catch {
            shotLog("quickSave 写入失败：\(error.localizedDescription)")
            NSSound.beep()
        }
    }

    // MARK: - 步骤6：截图历史

    func showHistory() {
        ShotHistoryPanelController.shared.show()
    }

    @objc private func showHistoryFromMenu() {
        showHistory()
    }

    // MARK: - 滚动长截图（命令/菜单入口：先选区；编辑器工具栏直接给当前选区）

    func startScrollCapture() {
        guard PermissionManager.shared.ensure([.screenRecording]) else {
            NSSound.beep()
            return
        }
        guard PermissionManager.shared.gateScreenRecordingEffectiveness() else { return }
        dismissEditor()
        ScrollCaptureController.shared.cancel()
        selectionController.begin { [weak self] result in
            guard let self else { return }
            switch result {
            case .failure(let error):
                self.reportCaptureFailure(error)
            case .success(let shot):
                // 遮罩已由 SelectionController 确认时收场（拼接内容不带遮罩）
                self.scrollCapture(rect: shot.rect)
            }
        }
    }

    /// 对已确定的选区做滚动长截图：用户自己滚动页面，引擎自动拼接；拼好的长图
    /// 再进编辑器（按成图点尺寸给 rect，见 longShotRect）
    private func scrollCapture(rect: CGRect) {
        ScrollCaptureController.shared.start(rect: rect) { [weak self] finalImage in
            self?.openEditor(shot: Self.longShotRect(image: finalImage, selection: rect))
        }
    }

    /// 长截图成图进编辑器时的 rect：按成图的**点尺寸**（像素 ÷ 选区所在屏缩放）、
    /// 以选区为中心。尺寸远大于选区，放不进屏——由 openEditor 等比缩小并收回
    /// 可视区内（见 fitCanvas）
    static func longShotRect(image: NSImage, selection: CGRect) -> SelectionController.CapturedShot {
        let screen = (NSScreen.screens ?? []).first { $0.frame.contains(selection) }
        let scale = max(1, screen?.backingScaleFactor ?? 2)
        let size = CGSize(width: image.size.width / scale, height: image.size.height / scale)
        let center = CGPoint(x: selection.midX, y: selection.midY)
        return SelectionController.CapturedShot(
            image: image,
            rect: CGRect(x: center.x - size.width / 2, y: center.y - size.height / 2, width: size.width, height: size.height)
        )
    }

    @objc private func startScrollCaptureFromMenu() {
        startScrollCapture()
    }

    // MARK: - 录屏（复用步骤1+2 选区 → 录制）

    func startRecording() {
        guard PermissionManager.shared.ensure([.screenRecording]) else {
            NSSound.beep()
            return
        }
        guard PermissionManager.shared.gateScreenRecordingEffectiveness() else { return }
        dismissEditor()
        ScrollCaptureController.shared.cancel()
        selectionController.begin { [weak self] result in
            guard let self else { return }
            switch result {
            case .failure(let error):
                self.reportCaptureFailure(error)
            case .success(let shot):
                RecordingController.shared.start(rect: shot.rect)
            }
        }
    }

    @objc private func startRecordingFromMenu() {
        startRecording()
    }

    @objc private func closePins() {
        PinWindowManager.shared.closeAll()
    }
}

extension Color {
    /// "#RRGGBB"（无 #）解析；非法输入返回 nil
    init?(hex: String) {
        var value: UInt64 = 0
        guard Scanner(string: hex).scanHexInt64(&value), hex.count == 6 else { return nil }
        self.init(
            red: Double((value >> 16) & 0xFF) / 255,
            green: Double((value >> 8) & 0xFF) / 255,
            blue: Double(value & 0xFF) / 255
        )
    }
}

/// 截图设置页（独立 View：@AppStorage 变化驱动重绘，Slider 显隐即时生效）
/// 截图选区边框的默认色（模块品红）与历史默认色（系统蓝）。
/// 选区遮罩 / 编辑器 / 设置页三处共用，跨文件取值
enum ShotBorder {
    /// 默认色 = 截图模块的身份色（品红，与工具栏 / 截图历史的色晕同源）。
    /// 2026-12-05 之前默认是系统蓝
    static let defaultHex = "EC4899"
    static let legacyDefaultHex = "3478F6"
}

private struct ScreenshotSettingsView: View {
    static let defaultBorderColorHex = ShotBorder.defaultHex
    static let legacyDefaultBorderColorHex = ShotBorder.legacyDefaultHex

    /// 选区边框可选色板
    static let borderPalette: [(name: String, hex: String)] = [
        ("品红", defaultBorderColorHex), ("蓝色", legacyDefaultBorderColorHex),
        ("红色", "FF453A"), ("橙色", "FF9F0A"),
        ("黄色", "FFD60A"), ("绿色", "30D158"), ("紫色", "BF5AF2"),
        ("白色", "FFFFFF"), ("黑色", "000000"),
    ]

    /// 老设置里存的还是旧默认色（系统蓝）时，一次性迁到新的默认色。只迁一次：
    /// 之后在设置里选回蓝色是用户自己的选择，不再动
    static func migrateBorderColorDefault() {
        let flag = "screenshot.selectionBorderColor.migratedToModule"
        let defaults = UserDefaults.standard
        guard !defaults.bool(forKey: flag) else { return }
        if defaults.string(forKey: "screenshot.selectionBorderColor") == legacyDefaultBorderColorHex {
            defaults.set(defaultBorderColorHex, forKey: "screenshot.selectionBorderColor")
        }
        defaults.set(true, forKey: flag)
    }

    /// 导出圆角半径，默认 16（0 = 关闭）
    @AppStorage("screenshot.cornerRadius") private var cornerRadius = 16.0
    /// 选区/窗口高亮边框颜色（hex，默认模块品红）
    @AppStorage("screenshot.selectionBorderColor") private var borderColor = ScreenshotSettingsView.defaultBorderColorHex
    /// 色板选中环的视觉镜像：macOS 26 下在 Form 里写 @AppStorage 不重渲染
    ///（同主题选择页的教训），选中视觉由 @State 驱动，落盘仍走 borderColor
    @State private var pickedBorderHex = ScreenshotSettingsView.defaultBorderColorHex
    /// 快速保存目录（自动保存模式的落点；未设置时切换模式即弹目录选择）
    @AppStorage("screenshot.saveDirectory") private var saveDirectory = ""
    /// 快速保存方式：true = 每次询问位置（默认）；false = 自动保存到截图目录
    @AppStorage("screenshot.saveAskEveryTime") private var saveAskEveryTime = true

    /// 目录选择（设置页「选择…」与首次快速保存共用）
    static func presentDirectoryChooser() -> URL? {
        let panel = NSOpenPanel()
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.canCreateDirectories = true
        panel.allowsMultipleSelection = false
        panel.prompt = "选择"
        panel.message = "选择快速保存的截图目录"
        let current = UserDefaults.standard.string(forKey: "screenshot.saveDirectory") ?? ""
        panel.directoryURL = current.isEmpty
            ? ScreenshotModule.defaultSaveDirectory
            : URL(fileURLWithPath: current, isDirectory: true)
        NSApp.activate(ignoringOtherApps: true)
        return panel.runModal() == .OK ? panel.url : nil
    }

    var body: some View {
        Form {
            ModuleHotkeySection(moduleID: "screenshot", entries: ModuleHotkeys.entries(for: "screenshot"))
            Section("导出") {
                Toggle("复制/保存时应用圆角", isOn: Binding(
                    get: { cornerRadius > 0 },
                    set: { on in cornerRadius = on ? 16.0 : 0.0 }
                ))
                // D3 Retina 1x 降采样：分享场景文件更小
                Toggle("导出降为 1x（Retina 屏成图缩小一半）", isOn: Binding(
                    get: { UserDefaults.standard.bool(forKey: "screenshot.exportDownscale1x") },
                    set: { UserDefaults.standard.set($0, forKey: "screenshot.exportDownscale1x") }
                ))
                if cornerRadius > 0 {
                    LabeledContent("圆角半径") {
                        Slider(value: $cornerRadius, in: 10...36, step: 2)
                            .frame(width: 160)
                    }
                }
                Text("仅作用于未开美化的导出；美化开启时图片圆角由编辑器美化面板的圆角滑杆控制。")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Section("选区") {
                LabeledContent("边框颜色") {
                    HStack(spacing: 6) {
                        ForEach(Self.borderPalette, id: \.hex) { option in
                            Button {
                                pickedBorderHex = option.hex   // 先驱选中环（@State 必然重渲染）
                                borderColor = option.hex       // 再落盘
                            } label: {
                                Circle()
                                    .fill(Color(hex: option.hex) ?? .blue)
                                    .frame(width: 16, height: 16)
                                    .overlay {
                                        // 选中环用模块色（与设置页其它强调点同源）
                                        if option.hex == pickedBorderHex {
                                            Circle()
                                                .strokeBorder(Color.accentColor.opacity(0.9), lineWidth: 1.5)
                                                .padding(-3)
                                                .shadow(color: Color.accentColor.opacity(0.5), radius: 3)
                                        }
                                    }
                                    .contentShape(Circle())
                            }
                            .buttonStyle(DSPressButtonStyle(scale: 0.82))
                            .help(option.name)
                        }
                    }
                }
            }
            Section("历史") {
                LabeledContent("已存 \(ShotHistoryStore.shared.items.count) 张（上限 \(ShotHistoryStore.limit)）") {
                    HStack {
                        Button("查看历史") { ScreenshotModule.shared.showHistory() }
                        Button("打开文件夹") {
                            NSWorkspace.shared.open(ShotHistoryStore.directory)
                        }
                    }
                }
            }
            Section("保存") {
                // 切到「自动保存」前必须先有目录：没有则立即弹目录选择；
                // 取消选择 = 保持「每次询问」（选择即生效，无需二次确认）
                Picker("快速保存方式", selection: Binding(
                    get: { saveAskEveryTime },
                    set: { newValue in
                        if !newValue, saveDirectory.isEmpty {
                            if let picked = Self.presentDirectoryChooser() {
                                saveDirectory = picked.path
                                saveAskEveryTime = false
                            } // 取消 → 留在每次询问
                        } else {
                            saveAskEveryTime = newValue
                        }
                    }
                )) {
                    Text("每次询问保存位置").tag(true)
                    Text("自动保存到截图目录").tag(false)
                }
                LabeledContent("截图目录") {
                    HStack(spacing: 8) {
                        if saveDirectory.isEmpty {
                            Text(saveAskEveryTime ? "未设置（仅自动保存需要）" : "未设置")
                                .foregroundStyle(.secondary)
                        } else {
                            Text(saveDirectory)
                                .lineLimit(1)
                                .truncationMode(.middle)
                                .foregroundStyle(.secondary)
                            Button("打开") {
                                NSWorkspace.shared.open(URL(fileURLWithPath: saveDirectory, isDirectory: true))
                            }
                        }
                        Button("选择…") {
                            if let picked = Self.presentDirectoryChooser() {
                                saveDirectory = picked.path
                            }
                        }
                    }
                }
                // 热键可改，文案跟着实际键位走（写死 ⇧⌘S 会在用户改键后误导）
                Text("快速截图保存（\(HotkeyCenter.resolveCombo(key: "screenshot.quickSave", default: KeyCombo(keyCode: VK.s, modifiers: [.command, .shift])).displayString)）默认每次询问位置；选自动保存后直接落盘到截图目录。编辑器内 ⌘S 另存为默认定位到该目录。")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Section("能力") {
                Text("标注：矩形 / 椭圆 / 箭头 / 直线 / 画笔 / 文字 / 序号 / 马赛克 / 高斯模糊 / 聚光灯 / Emoji；窗口智能检测与边缘磁吸；贴图（滚轮缩放、双击复制）；截图历史；录屏（含系统音频）；滚动长截图；OCR 取词。")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
        .navigationTitle("截图")
        .onAppear { pickedBorderHex = borderColor }
    }
}
