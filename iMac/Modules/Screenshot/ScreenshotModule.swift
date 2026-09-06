import AppKit
import SwiftUI

/// 编辑器窗口：borderless NSWindow 默认 canBecomeKey == false，
/// makeKeyAndOrderFront 不会真正持有键盘（Esc/文字输入全部失效），
/// 必须覆写。这是编辑器键盘问题的确切根因。
final class EditorWindow: NSWindow {
    override var canBecomeKey: Bool { true }
}

/// 编辑器宿主视图：接管滚轮/触控板捏合（画布缩放）+ 原生窗口拖动。
/// 滚轮事件：contentView 是 responder chain 顶端，必然冒泡到这里。
/// 拖动：SwiftUI 逐帧 setFrameOrigin 移窗会闪动（每帧重布局/材质重采样），
/// 无工具且未命中标注的 mouseDown 直接交系统 performDrag（阻塞式原生循环，零闪动）。
final class EditorHostingView<Content: View>: NSHostingView<Content> {
    /// 是否走原生拖窗（module 提供：无工具 + 文字输入关闭 + 点击处无标注）
    var wantsNativeWindowDrag: ((NSPoint) -> Bool)?
    /// 滚轮/捏合是否作用于画布缩放（false 时事件还给 SwiftUI，如工具栏区域）
    var zoomHitTest: ((NSPoint) -> Bool)?
    var onScrollDelta: ((CGFloat) -> Void)?
    var onMagnify: ((CGFloat) -> Void)?

    override func mouseDown(with event: NSEvent) {
        // locationInWindow 即内容坐标（borderless 无标题栏）
        if let wantsNativeWindowDrag, wantsNativeWindowDrag(event.locationInWindow) {
            window?.performDrag(with: event)
            return
        }
        super.mouseDown(with: event)
    }

    override func scrollWheel(with event: NSEvent) {
        // ⌘+滚轮 = 缩放（仅画布区域；纯滚轮不拦截，避免误触缩放）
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

/// 编辑器显示缩放状态（module 持有，hosting 事件驱动，视图观察）
@MainActor
final class EditorScaleModel: ObservableObject {
    @Published var scale: CGFloat

    init(_ initial: CGFloat) {
        scale = initial
    }

    static let range: ClosedRange<CGFloat> = 0.15...3

    func apply(factor: CGFloat) {
        scale = min(Self.range.upperBound, max(Self.range.lowerBound, scale * factor))
    }
}

/// 截图模块：⌘⇧A 选区截图 → 编辑器（标注工具条）→ 复制/保存/贴图/OCR。
@MainActor
final class ScreenshotModule: AppModule {
    static let shared = ScreenshotModule()

    let id = "screenshot"
    let displayName = "截图"
    let symbolName = "camera.viewfinder"
    var requiresScreenRecording: Bool { true }

    private var hotkeyID: UInt32?
    private var historyHotkeyID: UInt32?
    private let selectionController = SelectionController()
    private var editorWindow: NSWindow?

    private init() {}

    func activate() {
        hotkeyID = HotkeyCenter.shared.register(
            HotkeyCenter.resolveCombo(key: "screenshot.start", default: KeyCombo(keyCode: VK.a, modifiers: [.command, .shift]))
        ) { [weak self] in
            self?.startCapture()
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
                subtitle: "截图模块 · ⌘⇧A",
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
                subtitle: "截图模块 · 当前 \(PinWindowManager.shared.count) 张",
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
        if let hotkeyID {
            HotkeyCenter.shared.unregister(hotkeyID)
        }
        hotkeyID = nil
        if let historyHotkeyID {
            HotkeyCenter.shared.unregister(historyHotkeyID)
        }
        historyHotkeyID = nil
        selectionController.cancel()
        editorWindow?.close()
        CommandRegistry.shared.unregister(id: "screenshot.start")
        CommandRegistry.shared.unregister(id: "screenshot.closePins")
        CommandRegistry.shared.unregister(id: "screenshot.history")
    }

    var settingsView: AnyView? {
        AnyView(ScreenshotSettingsView())
    }

    func menuItems() -> [NSMenuItem] {
        let captureItem = NSMenuItem(
            title: "截图  ⌘⇧A",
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
        return [captureItem, historyItem, pinItem]
    }

    // MARK: - 截图流程

    func startCapture() {
        guard PermissionManager.shared.ensure([.screenRecording]) else {
            NSSound.beep()
            return
        }
        // 编辑器还开着：先收掉（防止新旧编辑器+遮罩叠加）
        editorWindow?.orderOut(nil)
        editorWindow = nil
        // 历史窗口若开着：记录层级，activate 顶起后压回原位
        // （保持可见可截，不影响目标窗口）
        ShotHistoryPanelController.shared.stashZOrder()
        selectionController.begin { [weak self] result in
            switch result {
            case .success(let shot):
                self?.openEditor(shot: shot)
            case .failure(let error):
                if case .cancelled = error { return }
                let alert = NSAlert()
                alert.messageText = "截图失败"
                alert.informativeText = error.localizedDescription
                alert.runModal()
            }
        }
        DispatchQueue.main.async {
            ShotHistoryPanelController.shared.reassertZOrder()
        }
    }

    /// 当前编辑器会话的选区（重裁剪后更新；窗口尺寸/贴图尺寸跟随）
    private var currentEditorRect: CGRect = .zero

    /// 贴图「重新编辑」入口：在贴图原位重开标注编辑器
    func reopenEditor(image: NSImage, at rect: CGRect) {
        openEditor(shot: SelectionController.CapturedShot(image: image, rect: rect))
    }

    /// 工具栏 + 间距的额外窗口高度（与编辑器紧凑布局约定一致）
    private static let editorToolbarExtra: CGFloat = 44
    /// 工具栏最小需求宽度（窄截图时窗口加宽到此值，画布居中）
    private static let editorMinWidth: CGFloat = 680

    private func openEditor(shot: SelectionController.CapturedShot) {
        editorWindow?.close()

        let toolbarExtraHeight = Self.editorToolbarExtra
        let minToolbarWidth = Self.editorMinWidth

        // 大图自动缩小 fit 可视区（全屏截图也能放下工具栏）
        let visible = (ScreenPicker.preferred() ?? NSScreen.main)?.visibleFrame
            ?? NSScreen.main?.frame
            ?? NSRect(x: 0, y: 0, width: 1280, height: 800)
        let margin: CGFloat = 24
        let initialScale = min(
            1,
            (visible.width - margin) / shot.rect.width,
            (visible.height - toolbarExtraHeight - margin) / shot.rect.height
        )
        let size = CGSize(
            width: max(shot.rect.width * initialScale, minToolbarWidth),
            height: shot.rect.height * initialScale + toolbarExtraHeight
        )
        // 画布左上角对齐原选区位置：窗口顶 = 选区顶，工具栏垂在选区下方；
        // 窗口比画布宽时画布居中（水平中心 = 选区中心）
        var origin = CGPoint(
            x: shot.rect.midX - size.width / 2,
            y: shot.rect.minY
        )
        origin.x = min(max(origin.x, visible.minX), visible.maxX - size.width)
        origin.y = min(max(origin.y, visible.minY), visible.maxY - size.height)

        let window = EditorWindow(
            contentRect: NSRect(origin: origin, size: size),
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        // 高于选区遮罩（screenSaver 1000）：编辑期遮罩保持显示，
        // 编辑器浮于其上交互
        window.level = NSWindow.Level(rawValue: 1001)
        window.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        window.isOpaque = false
        window.backgroundColor = .clear
        // 无窗口阴影：选区内完整还原原画面（阴影在画布边缘形成暗带）
        window.hasShadow = false
        window.isReleasedWhenClosed = false
        // 无工具状态下拖动画布移动窗口（ScreenshotEditorView.moveWindow）

        let scaleModel = EditorScaleModel(initialScale)
        currentEditorRect = shot.rect
        let contentView = ScreenshotEditorView(
            shot: shot,
            scaleModel: scaleModel,
            onScaleChange: { [weak self, weak window] scale in
                guard let window, let self else { return }
                let newSize = CGSize(
                    width: max(self.currentEditorRect.width * scale, minToolbarWidth),
                    height: self.currentEditorRect.height * scale + Self.editorToolbarExtra
                )
                // 缩放保持画布左上角不动（窗口顶 = 画布顶）
                var newOrigin = window.frame.origin
                if newOrigin.y + newSize.height > visible.maxY {
                    newOrigin.y = visible.maxY - newSize.height
                }
                newOrigin.y = max(newOrigin.y, visible.minY)
                if newOrigin.x + newSize.width > visible.maxX {
                    newOrigin.x = visible.maxX - newSize.width
                }
                newOrigin.x = max(newOrigin.x, visible.minX)
                window.setFrame(
                    NSRect(origin: newOrigin, size: newSize),
                    display: true,
                    animate: false
                )
            },
            onDismiss: { [weak window] in
                window?.orderOut(nil)
                self.editorWindow = nil
                // 编辑完成：收尾保持中的选区遮罩
                self.selectionController.finishSession()
            },
            onRegionChange: { [weak self, weak window] swiftRect in
                // 画布边缘手柄调整截图区域：冻结帧重裁剪 + 窗口同步。
                // 编辑器传 SwiftUI 全局（左上原点）→ AppKit（左下）
                guard let self, let window else { return nil }
                let mainMaxY = NSScreen.screens.first?.frame.maxY ?? 0
                let newRect = CGRect(
                    x: swiftRect.minX,
                    y: mainMaxY - swiftRect.maxY,
                    width: swiftRect.width,
                    height: swiftRect.height
                )
                guard case .success(let newShot) = await self.selectionController.capture(rect: newRect)
                else { return nil }
                // 遮罩挖洞跟随新区域
                self.selectionController.selectionState?.selectionRect = newShot.rect
                self.currentEditorRect = newShot.rect
                let scale = scaleModel.scale
                let visible = (ScreenPicker.preferred() ?? NSScreen.main)?.visibleFrame
                    ?? NSScreen.main?.frame
                    ?? NSRect(x: 0, y: 0, width: 1280, height: 800)
                let newSize = CGSize(
                    width: max(newShot.rect.width * scale, minToolbarWidth),
                    height: newShot.rect.height * scale + Self.editorToolbarExtra
                )
                // 与 openEditor 同款布局：窗口底 = 选区底，水平居中于选区
                var origin = CGPoint(
                    x: newShot.rect.midX - newSize.width / 2,
                    y: newShot.rect.minY
                )
                origin.x = min(max(origin.x, visible.minX), visible.maxX - newSize.width)
                origin.y = min(max(origin.y, visible.minY), visible.maxY - newSize.height)
                window.setFrame(
                    NSRect(origin: origin, size: newSize),
                    display: true,
                    animate: false
                )
                return newShot
            },
            onPin: { [weak self] image in
                // 1:1 当前区域尺寸贴图（重裁剪后跟随）
                let rect = self?.currentEditorRect ?? shot.rect
                PinWindowManager.shared.pin(
                    image: image,
                    preferredSize: rect.size,
                    at: rect.shotCenter
                )
            }
        )
        let hosting = EditorHostingView(rootView: contentView)
        // 无工具且点击处无标注 → 系统原生拖窗（不闪动）；否则事件给 SwiftUI
        hosting.wantsNativeWindowDrag = { [weak hosting] point in
            hosting?.rootView.wantsWindowDrag(at: point) ?? false
        }
        // 缩放仅画布区域生效（工具栏区域滚轮/捏合还给系统）
        hosting.zoomHitTest = { [weak hosting] point in
            hosting?.rootView.isZoomPoint(point) ?? false
        }
        // 滚轮/触控板捏合 → 画布缩放（工具栏区域滚轮仍归工具栏滚动）。
        // 步进放缓（1.05），避免一格滚轮跳太多
        hosting.onScrollDelta = { [weak scaleModel] delta in
            let factor: CGFloat = delta > 0 ? 1.05 : 0.952
            scaleModel?.apply(factor: factor)
        }
        hosting.onMagnify = { [weak scaleModel] magnification in
            scaleModel?.apply(factor: 1 + magnification * 0.6)
        }
        window.contentView = hosting
        // 必须激活 app：nonactivating 面板不激活时键盘事件（Esc 退出、文字输入）
        // 仍路由给前一个前台应用
        NSApp.activate(ignoringOtherApps: true)
        window.makeKeyAndOrderFront(nil)
        editorWindow = window
    }

    @objc private func startCaptureFromMenu() {
        startCapture()
    }

    // MARK: - 截图历史

    func showHistory() {
        ShotHistoryPanelController.shared.show()
    }

    @objc private func showHistoryFromMenu() {
        showHistory()
    }

    // MARK: - 滚动长截图

    func startScrollCapture() {
        guard PermissionManager.shared.ensure([.screenRecording]) else {
            NSSound.beep()
            return
        }
        selectionController.begin { [weak self] result in
            guard case .success(let shot) = result else { return }
            // 滚动拼接/录制期间遮罩必须退出（否则拼接内容带上遮罩暗度、
            // 且遮罩锁交互挡住滚动操作）——success 的"编辑期保持"仅适用
            // 于进标注器的路径
            self?.selectionController.finishSession()
            ScrollCaptureController.shared.start(rect: shot.rect) { finalImage in
                self?.openEditor(
                    shot: SelectionController.CapturedShot(image: finalImage, rect: shot.rect)
                )
            }
        }
    }

    @objc private func startScrollCaptureFromMenu() {
        startScrollCapture()
    }

    // MARK: - 录屏（区域选择 → 录制）

    func startRecording() {
        guard PermissionManager.shared.ensure([.screenRecording]) else {
            NSSound.beep()
            return
        }
        selectionController.begin { [weak self] result in
            guard case .success(let shot) = result, let self else { return }
            // 录制前遮罩退出（同滚动截屏：录制内容不能带遮罩）
            self.selectionController.finishSession()
            RecordingController.shared.start(rect: shot.rect)
        }
    }

    @objc private func startRecordingFromMenu() {
        startRecording()
    }

    @objc private func closePins() {
        PinWindowManager.shared.closeAll()
    }
}

private extension CGRect {
    var shotCenter: CGPoint {
        CGPoint(x: midX, y: midY)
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
private struct ScreenshotSettingsView: View {
    /// 选区边框可选色板
    static let borderPalette: [(name: String, hex: String)] = [
        ("蓝色", "3478F6"), ("红色", "FF453A"), ("橙色", "FF9F0A"),
        ("黄色", "FFD60A"), ("绿色", "30D158"), ("紫色", "BF5AF2"),
        ("白色", "FFFFFF"), ("黑色", "000000"),
    ]

    /// 导出圆角半径，默认 16（0 = 关闭）
    @AppStorage("screenshot.cornerRadius") private var cornerRadius = 16.0
    /// 选区/窗口高亮边框颜色（hex，默认系统蓝）
    @AppStorage("screenshot.selectionBorderColor") private var borderColor = "3478F6"

    var body: some View {
        Form {
            ModuleHotkeySection(moduleID: "screenshot", entries: ModuleHotkeys.entries(for: "screenshot"))
            Section("导出") {
                Toggle("复制/保存时应用圆角", isOn: Binding(
                    get: { cornerRadius > 0 },
                    set: { on in cornerRadius = on ? 16.0 : 0.0 }
                ))
                if cornerRadius > 0 {
                    LabeledContent("圆角半径") {
                        Slider(value: $cornerRadius, in: 10...36, step: 2)
                            .frame(width: 160)
                    }
                }
            }
            Section("选区") {
                LabeledContent("边框颜色") {
                    HStack(spacing: 6) {
                        ForEach(Self.borderPalette, id: \.hex) { option in
                            Button {
                                borderColor = option.hex
                            } label: {
                                Circle()
                                    .fill(Color(hex: option.hex) ?? .blue)
                                    .frame(width: 16, height: 16)
                                    .overlay {
                                        if option.hex == borderColor {
                                            Circle().strokeBorder(Color.primary.opacity(0.6), lineWidth: 1.5).padding(-3)
                                        }
                                    }
                                    .contentShape(Circle())
                            }
                            .buttonStyle(.plain)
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
                LabeledContent("截图目录") {
                    Button("在 Finder 中打开") {
                        NSWorkspace.shared.open(URL(fileURLWithPath: NSHomeDirectory() + "/Pictures/iMac"))
                    }
                }
            }
            Section("能力") {
                Text("区域截图（矩形/椭圆/箭头/直线/画笔/文字/序号/马赛克/高斯模糊）、窗口智能检测与边缘磁吸、贴图（双击关闭）、截图历史、录屏（含系统音频）、滚动截屏、OCR 取词。")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
        .navigationTitle("截图")
    }
}
