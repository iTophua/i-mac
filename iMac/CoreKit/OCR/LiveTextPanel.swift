import AppKit
import Vision
import VisionKit

/// 一条识别结果（行）：文本 + Vision 归一化包围盒（原点左下）
struct LiveTextLine {
    let text: String
    let normalizedRect: CGRect
}

/// 截图 OCR 的「图内取词」浮层：独立无边框窗口，正好盖在选区上。
///
/// 为什么是独立窗口而不是 SwiftUI 视图：编辑器的画布挂着 DragGesture，
/// SwiftUI 的手势识别器会把左键拖动吃掉（右键不受影响），导致取词层
/// 收不到 mouseDown、无法拖选。浮层窗口有自己的事件路径，鼠标事件
/// 直达 ImageAnalysisOverlayView，拖选/双击选词都是系统原生行为。
///
/// 面板内容 = 成图 + 识别高亮 + Live Text 覆盖层 + 顶部状态条。
@MainActor
final class LiveTextPanelController: NSObject {
    static let shared = LiveTextPanelController()

    /// 分析结束回调（false = 图中没有可识别文字）
    var onAnalysis: ((Bool) -> Void)?
    /// 右键菜单「翻译」回调
    var onTranslate: ((String) -> Void)?
    /// 面板关闭（Esc / 外部退出）回调
    var onDismiss: (() -> Void)?

    private var panel: LiveTextPanel?
    private var container: LiveTextContainerView?
    private var coordinator: LiveTextCoordinator?
    private var keyMonitor: Any?
    private var rightClickMonitor: Any?
    private weak var parentWindow: NSWindow?

    var isVisible: Bool { panel?.isVisible ?? false }

    private override init() { super.init() }

    /// 在选区位置弹出取词浮层（screenRect 为屏幕坐标）
    func show(image: NSImage, screenRect: NSRect, above parent: NSWindow) {
        // 先清理上一次（不回调 onDismiss——否则会把刚置上的识别态立刻清掉）
        teardown(notify: false)
        guard screenRect.width > 1, screenRect.height > 1 else { return }

        let panel = LiveTextPanel(
            contentRect: screenRect,
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = false
        panel.isMovable = false
        panel.isMovableByWindowBackground = false // 点/拖文字不能把浮层拖走
        panel.hidesOnDeactivate = false
        panel.isReleasedWhenClosed = false
        panel.becomesKeyOnlyIfNeeded = false // 点击即成为 key，Live Text 交互不依赖编辑器焦点
        // 比编辑器（.screenSaver = 1000）高一层：同层时子窗口次序由 AppKit
        // 决定，实测会被编辑器盖住——浮层「看不见也点不到」的根因
        panel.level = NSWindow.Level(rawValue: parent.level.rawValue + 1)
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        panel.onEscape = { [weak self] in self?.dismiss() }

        let container = LiveTextContainerView(frame: NSRect(origin: .zero, size: screenRect.size))
        container.autoresizingMask = [.width, .height]
        panel.contentView = container

        let coordinator = LiveTextCoordinator()
        coordinator.onAnalyzed = { [weak self, weak container] hasText in
            container?.hideStatus()
            if !hasText {
                container?.showStatus("未识别到文字", spinning: false, autoHideAfter: 2.5)
            } else {
                container?.showStatus("拖选文字 · 右键复制", spinning: false, autoHideAfter: 2.5)
            }
            self?.onAnalysis?(hasText)
        }
        coordinator.onTranslate = { [weak self] text in
            self?.onTranslate?(text)
        }
        container.overlay.delegate = coordinator

        self.panel = panel
        self.container = container
        self.coordinator = coordinator
        self.parentWindow = parent

        container.showStatus("识别中…", spinning: true)
        LiveTextSession.attach(container.overlay)
        coordinator.analyze(image: image, in: container)

        parent.addChildWindow(panel, ordered: .above)
        panel.orderFrontRegardless()
        shotLog("OCR 浮层：rect=\(screenRect) level=\(panel.level.rawValue) visible=\(panel.isVisible) occlusion=\(panel.occlusionState.contains(.visible))")
        installKeyMonitor()
        installRightClickMonitor()
    }

    /// 关闭浮层（幂等）
    func dismiss() {
        teardown(notify: true)
    }

    private func teardown(notify: Bool) {
        removeKeyMonitor()
        removeRightClickMonitor()
        guard let panel else { return }
        if let overlay = container?.overlay {
            LiveTextSession.detach(overlay)
        }
        parentWindow?.removeChildWindow(panel)
        panel.orderOut(nil)
        self.panel = nil
        self.container = nil
        self.coordinator = nil
        // 编辑器自己收场时（窗口即将关闭）不必抢回 key
        if let parentWindow, parentWindow.isVisible {
            parentWindow.makeKey()
        }
        if notify { onDismiss?() }
    }

    /// 浮层成为 key 窗口后，键盘事件走这里（编辑器的监听收不到）
    private func installKeyMonitor() {
        keyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            guard let self, event.window === self.panel else { return event }
            if event.keyCode == 53 { // Esc
                self.dismiss()
                return nil
            }
            let cmdOnly = event.modifierFlags
                .intersection([.command, .shift, .option, .control]) == .command
            if cmdOnly, event.keyCode == 8 { // ⌘C
                LiveTextSession.copySelection()
                return nil
            }
            if cmdOnly, event.keyCode == 0 { // ⌘A
                LiveTextSession.selectAll()
                return nil
            }
            return event
        }
    }

    private func removeKeyMonitor() {
        if let keyMonitor { NSEvent.removeMonitor(keyMonitor) }
        keyMonitor = nil
    }

    /// 右键：不用 Live Text 自带菜单（英文 Copy/Look Up，且没有整段复制），
    /// 拦截后弹我们自己的中文菜单
    private func installRightClickMonitor() {
        rightClickMonitor = NSEvent.addLocalMonitorForEvents(matching: .rightMouseDown) { [weak self] event in
            guard let self,
                  let panel = self.panel,
                  event.window === panel,
                  let container = self.container,
                  let coordinator = self.coordinator
            else { return event }
            let point = container.overlay.convert(event.locationInWindow, from: nil)
            let menu = coordinator.makeContextMenu(at: point)
            NSMenu.popUpContextMenu(menu, with: event, for: container.overlay)
            return nil
        }
    }

    private func removeRightClickMonitor() {
        if let rightClickMonitor { NSEvent.removeMonitor(rightClickMonitor) }
        rightClickMonitor = nil
    }
}

/// 无边框浮层窗口：可成为 key（首次点击进入取词就接管键盘），
/// 但不抢 app 激活；Esc 走 cancelOperation 兜底
@MainActor
final class LiveTextPanel: NSPanel {
    var onEscape: (() -> Void)?

    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }

    override func cancelOperation(_ sender: Any?) {
        onEscape?()
    }
}

/// 当前识别会话的 Live Text 覆盖层句柄：编辑器/面板的事件监听
/// 通过这里做 ⌘C / ⌘A
@MainActor
enum LiveTextSession {
    private(set) static weak var overlay: ImageAnalysisOverlayView?

    static func attach(_ overlay: ImageAnalysisOverlayView) {
        self.overlay = overlay
    }

    static func detach(_ overlay: ImageAnalysisOverlayView) {
        if self.overlay === overlay { self.overlay = nil }
    }

    /// 复制当前选区（无选区则全部文字）
    @discardableResult
    static func copySelection() -> Bool {
        guard let overlay else { return false }
        let selected = overlay.selectedText
        let text = selected.isEmpty ? overlay.text : selected
        guard !text.isEmpty else { return false }
        ClipboardMonitor.shared.performUserCopy {
            let pasteboard = NSPasteboard.general
            pasteboard.clearContents()
            pasteboard.setString(text, forType: .string)
        }
        return true
    }

    /// 全选识别到的文字
    @discardableResult
    static func selectAll() -> Bool {
        guard let overlay, !overlay.text.isEmpty else { return false }
        overlay.selectedRanges = [overlay.text.startIndex..<overlay.text.endIndex]
        return true
    }
}

// MARK: - 识别协调器

@MainActor
final class LiveTextCoordinator: NSObject, ImageAnalysisOverlayViewDelegate {
    var onAnalyzed: ((Bool) -> Void)?
    var onTranslate: ((String) -> Void)?

    private weak var container: LiveTextContainerView?
    private var task: Task<Void, Never>?

    /// 右键命中的那一行（菜单构建时记录，点菜单项时取用）
    private var pendingLineText: String?

    func analyze(image: NSImage, in container: LiveTextContainerView) {
        self.container = container
        container.setImage(image)
        container.overlay.analysis = nil
        container.setHighlights([])
        task?.cancel()
        task = Task { @MainActor [weak self, weak container] in
            let started = Date()
            // Live Text 先就绪：取词/拖选/右键复制立刻可用
            let analysis = await Self.liveTextAnalysis(for: image)
            guard !Task.isCancelled else { return }
            container?.overlay.analysis = analysis
            let hasText = analysis?.hasResults(for: [.text]) ?? false
            shotLog("OCR 分析：\(Int(Date().timeIntervalSince(started) * 1000))ms hasText=\(hasText)")
            self?.onAnalyzed?(hasText)
            // 行数据随后到（高亮 + "拷贝这一段"），单独超时兜底，
            // 不阻塞已经可用的取词交互
            let linesStarted = Date()
            let recognized = await Self.textLines(for: image)
            guard !Task.isCancelled else { return }
            shotLog("OCR 行：\(Int(Date().timeIntervalSince(linesStarted) * 1000))ms count=\(recognized.count)")
            container?.setLines(recognized)
            container?.setHighlights(recognized.map(\.normalizedRect))
        }
    }

    func cancel() {
        task?.cancel()
        task = nil
    }

    // MARK: 识别

    /// 只允许成功回调一次的闸（超时/正常完成竞争用）
    private final class ResumeOnce: @unchecked Sendable {
        private let lock = NSLock()
        private var done = false

        func claim() -> Bool {
            lock.lock()
            defer { lock.unlock() }
            guard !done else { return false }
            done = true
            return true
        }
    }

    private static func preferredLocales() -> [String] {
        // 按宿主实际支持的语言收敛（不确定的语种会让 analyze 直接报错）
        let supported = Set(ImageAnalyzer.supportedTextRecognitionLanguages)
        return ["zh-Hans", "en-US"].filter { supported.contains($0) }
    }

    private static func liveTextAnalysis(for image: NSImage) async -> ImageAnalysis? {
        let analyzer = ImageAnalyzer()
        var configuration = ImageAnalyzer.Configuration([.text])
        let locales = preferredLocales()
        if !locales.isEmpty { configuration.locales = locales }
        let once = ResumeOnce()
        return await withCheckedContinuation { continuation in
            Task {
                let analysis = try? await analyzer.analyze(
                    image,
                    orientation: .up,
                    configuration: configuration
                )
                if once.claim() { continuation.resume(returning: analysis) }
            }
            // 兜底：极端情况下 Vision 长时间不返回，不能让取词面板一直转圈
            DispatchQueue.global(qos: .userInitiated).asyncAfter(deadline: .now() + 30) {
                if once.claim() { continuation.resume(returning: nil) }
            }
        }
    }

    private static func textLines(for image: NSImage) async -> [LiveTextLine] {
        guard let cgImage = image.cgImage(forProposedRect: nil, context: nil, hints: nil) else {
            return []
        }
        let once = ResumeOnce()
        return await withCheckedContinuation { continuation in
            let request = VNRecognizeTextRequest { request, error in
                guard once.claim() else { return }
                guard error == nil,
                      let observations = request.results as? [VNRecognizedTextObservation]
                else {
                    continuation.resume(returning: [])
                    return
                }
                let lines = observations.compactMap { observation -> LiveTextLine? in
                    guard let candidate = observation.topCandidates(1).first else { return nil }
                    return LiveTextLine(text: candidate.string, normalizedRect: observation.boundingBox)
                }
                continuation.resume(returning: lines)
            }
            request.recognitionLevel = .accurate
            let locales = preferredLocales()
            if !locales.isEmpty { request.recognitionLanguages = locales }
            request.usesLanguageCorrection = true
            DispatchQueue.global(qos: .userInitiated).async {
                do {
                    try VNImageRequestHandler(cgImage: cgImage, options: [:]).perform([request])
                } catch {
                    if once.claim() { continuation.resume(returning: []) }
                }
            }
            // 兜底：这一路只影响高亮/整段复制，卡住也不拖累已就绪的取词。
            // 首次识别要加载 Vision 模型（实测冷启动可达 10s+），阈值放宽
            DispatchQueue.global(qos: .userInitiated).asyncAfter(deadline: .now() + 30) {
                if once.claim() { continuation.resume(returning: []) }
            }
        }
    }

    // MARK: - 右键菜单

    // 不实现 contentsRect(for:)：overlay 作为 trackingImageView 的子视图，
    // VisionKit 自己推导内容区；手工返回坐标矩形反而会让命中/选区错位

    func overlayView(
        _ overlayView: ImageAnalysisOverlayView,
        shouldBeginAt point: CGPoint,
        forAnalysisType analysisType: ImageAnalysisOverlayView.InteractionTypes
    ) -> Bool {
        shotLog("OCR 取词：交互开始 type=\(analysisType.rawValue) @(\(Int(point.x)),\(Int(point.y)))")
        return true
    }

    func textSelectionDidChange(_ overlayView: ImageAnalysisOverlayView) {
        shotLog("OCR 取词：选区 active=\(overlayView.hasActiveTextSelection) text=\(overlayView.selectedText.prefix(24))")
    }

    func overlayView(
        _ overlayView: ImageAnalysisOverlayView,
        shouldShowMenuForEvent event: NSEvent,
        atPoint point: CGPoint
    ) -> Bool {
        shotLog("OCR 取词：右键菜单 @(\(Int(point.x)),\(Int(point.y)))")
        return true
    }

    func overlayView(
        _ overlayView: ImageAnalysisOverlayView,
        updatedMenuFor menu: NSMenu,
        for event: NSEvent,
        atPoint point: CGPoint
    ) -> NSMenu {
        // 系统 Live Text 自带的菜单（Copy/Look Up…）不满足需求，
        // 统一换成我们自己的中文菜单（点菜单/局部复制/翻译）
        makeContextMenu(at: point)
    }

    /// 构建右键菜单（浮层的 rightMouseDown 监听直接调用；也作为
    /// VisionKit 菜单回调的返回）
    func makeContextMenu(at point: CGPoint) -> NSMenu {
        let menu = NSMenu()
        pendingLineText = nil
        // 「只复制这一段」：命中点换算成归一化坐标，找包含它的识别行
        if let overlay = container?.overlay, let line = line(at: point, in: overlay) {
            pendingLineText = line.text
            let preview = line.text.count > 14
                ? String(line.text.prefix(14)) + "…"
                : line.text
            menu.addItem(makeItem("拷贝这一段：\(preview)", action: #selector(copyLineAction)))
            menu.addItem(.separator())
        }
        guard let overlay = container?.overlay, !overlay.text.isEmpty else {
            shotLog("OCR 取词：菜单（无文本）")
            return menu
        }
        if overlay.hasActiveTextSelection, !overlay.selectedText.isEmpty {
            menu.addItem(makeItem("拷贝选中文字", action: #selector(copySelectionAction)))
        }
        menu.addItem(makeItem("拷贝全部文字", action: #selector(copyAllAction)))
        menu.addItem(makeItem("全选文字", action: #selector(selectAllAction)))
        menu.addItem(.separator())
        menu.addItem(makeItem(
            overlay.hasActiveTextSelection ? "翻译选中文字" : "翻译全部文字",
            action: #selector(translateAction)
        ))
        shotLog("OCR 取词：菜单项 \(menu.items.map(\.title))")
        return menu
    }

    private func makeItem(_ title: String, action: Selector) -> NSMenuItem {
        let item = NSMenuItem(title: title, action: action, keyEquivalent: "")
        item.target = self
        return item
    }

    /// 命中测试：overlay 未翻转（原点左下），Vision 包围盒同坐标系
    private func line(at point: CGPoint, in overlayView: ImageAnalysisOverlayView) -> LiveTextLine? {
        guard let container, overlayView.bounds.width > 1, overlayView.bounds.height > 1 else {
            return nil
        }
        let normalized = CGPoint(
            x: (point.x - overlayView.bounds.minX) / overlayView.bounds.width,
            y: (point.y - overlayView.bounds.minY) / overlayView.bounds.height
        )
        return container.lines
            .filter { $0.normalizedRect.insetBy(dx: -0.003, dy: -0.002).contains(normalized) }
            .min { $0.normalizedRect.width * $0.normalizedRect.height
                < $1.normalizedRect.width * $1.normalizedRect.height }
    }

    @objc private func selectAllAction() {
        guard let overlay = container?.overlay, !overlay.text.isEmpty else { return }
        overlay.selectedRanges = [overlay.text.startIndex..<overlay.text.endIndex]
    }

    @objc private func copyLineAction() {
        guard let text = pendingLineText, !text.isEmpty else { return }
        copy(text)
    }

    @objc private func copySelectionAction() {
        guard let text = container?.overlay.selectedText, !text.isEmpty else { return }
        copy(text)
    }

    @objc private func copyAllAction() {
        guard let text = container?.overlay.text, !text.isEmpty else { return }
        copy(text)
    }

    @objc private func translateAction() {
        guard let overlay = container?.overlay else { return }
        let selected = overlay.selectedText
        let text = selected.isEmpty ? overlay.text : selected
        guard !text.isEmpty else { return }
        onTranslate?(text)
    }

    private func copy(_ text: String) {
        // 用户主动复制：走入史通道（用户复制的正是想要的内容，理应进
        // 剪贴板历史；来源记 iMac 而不是被浮层遮住的 frontmost app）
        ClipboardMonitor.shared.performUserCopy {
            let pasteboard = NSPasteboard.general
            pasteboard.clearContents()
            pasteboard.setString(text, forType: .string)
        }
    }
}

// MARK: - 视图层

/// 图片 + 识别高亮 + Live Text 覆盖层 + 状态条：同一容器，坐标一一对应
@MainActor
final class LiveTextContainerView: NSView {
    let imageView = NSImageView()
    let highlightView = TextHighlightLayerView()
    let overlay = ImageAnalysisOverlayView()
    private let statusBar = StatusBarView()

    /// Vision 识别出来的行（右键"拷贝这一段"用）
    private(set) var lines: [LiveTextLine] = []

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        imageView.imageScaling = .scaleAxesIndependently
        imageView.wantsLayer = true
        addSubview(imageView)
        // 关键：高亮层与 Live Text 覆盖层都作为 **imageView 的子视图**
        //（Apple 样例的接法）。trackingImageView 依赖这种包含关系推导
        // 图片内容区；此前把 overlay 当 imageView 的兄弟节点、再用
        // contentsRect 手工换算，坐标映射不可靠——文字能命中但选不中
        imageView.addSubview(highlightView)
        imageView.addSubview(overlay)

        overlay.trackingImageView = imageView
        overlay.preferredInteractionTypes = [.textSelection]
        // 悬停/选中由系统画；常驻高亮我们自绘
        overlay.selectableItemsHighlighted = true
        // 收起 Live Text 的浮起按钮等附加界面，保持截图原样
        overlay.isSupplementaryInterfaceHidden = true

        statusBar.isHidden = true
        addSubview(statusBar)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    func setImage(_ image: NSImage) {
        imageView.image = image
        overlay.trackingImageView = imageView
        needsLayout = true
    }

    func setLines(_ lines: [LiveTextLine]) {
        self.lines = lines
    }

    func setHighlights(_ rects: [CGRect]) {
        highlightView.normalizedRects = rects
    }

    // MARK: 顶部状态条

    private var statusHideTask: Task<Void, Never>?

    func showStatus(_ text: String, spinning: Bool, autoHideAfter: TimeInterval? = nil) {
        statusHideTask?.cancel()
        statusHideTask = nil
        statusBar.update(text: text, spinning: spinning)
        statusBar.isHidden = false
        needsLayout = true
        if let autoHideAfter {
            statusHideTask = Task { @MainActor [weak self] in
                try? await Task.sleep(for: .seconds(autoHideAfter))
                guard !Task.isCancelled else { return }
                self?.hideStatus()
            }
        }
    }

    func hideStatus() {
        statusHideTask?.cancel()
        statusHideTask = nil
        statusBar.isHidden = true
    }

    override func layout() {
        super.layout()
        // 底图按区域等比铺满：overlay 与图片严格同框（Live Text 坐标映射
        // 依赖 trackingImageView 的 frame）
        let rect: CGRect
        if let image = imageView.image, image.size.width > 0, image.size.height > 0 {
            let scale = min(bounds.width / image.size.width, bounds.height / image.size.height)
            let size = CGSize(width: image.size.width * scale, height: image.size.height * scale)
            rect = CGRect(
                x: bounds.midX - size.width / 2,
                y: bounds.midY - size.height / 2,
                width: size.width,
                height: size.height
            )
        } else {
            rect = bounds
        }
        imageView.frame = rect
        // 子视图铺满 imageView（overlay 的坐标系 = 图片显示区）
        highlightView.frame = imageView.bounds
        highlightView.imageRect = imageView.bounds
        overlay.frame = imageView.bounds

        // 状态条：图片顶部居中，不挡文字操作
        let statusSize = statusBar.intrinsicSize
        statusBar.frame = CGRect(
            x: rect.midX - statusSize.width / 2,
            y: rect.maxY - statusSize.height - 8,
            width: statusSize.width,
            height: statusSize.height
        )
    }
}

/// 识别区域高亮层：浅色圆角块 + 细描边，文字本身保持可读。
/// 坐标用 Vision 归一化值（原点左下），绘制时按图片显示矩形换算
@MainActor
final class TextHighlightLayerView: NSView {
    var normalizedRects: [CGRect] = [] {
        didSet { needsDisplay = true }
    }
    var imageRect: CGRect = .zero {
        didSet { needsDisplay = true }
    }

    override var isFlipped: Bool { false }

    override func draw(_ dirtyRect: NSRect) {
        guard !normalizedRects.isEmpty, imageRect.width > 0, imageRect.height > 0 else { return }
        let accent = NSColor.controlAccentColor
        accent.withAlphaComponent(0.13).setFill()
        accent.withAlphaComponent(0.34).setStroke()
        for normalized in normalizedRects {
            let rect = CGRect(
                x: imageRect.minX + normalized.minX * imageRect.width,
                y: imageRect.minY + normalized.minY * imageRect.height,
                width: normalized.width * imageRect.width,
                height: normalized.height * imageRect.height
            ).insetBy(dx: -1.5, dy: -1.5)
            guard rect.width > 1, rect.height > 1 else { continue }
            let path = NSBezierPath(roundedRect: rect, xRadius: 3, yRadius: 3)
            path.lineWidth = 1
            path.fill()
            path.stroke()
        }
    }
}

/// 顶部状态胶囊：识别中（转圈）/ 未识别到文字 / 操作提示
@MainActor
final class StatusBarView: NSView {
    private let label = NSTextField(labelWithString: "")
    private let spinner = NSProgressIndicator()

    private let hPad: CGFloat = 10
    private let vPad: CGFloat = 4
    private let spinnerGap: CGFloat = 6

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        layer?.backgroundColor = NSColor.black.withAlphaComponent(0.62).cgColor

        label.font = .systemFont(ofSize: 11, weight: .medium)
        label.textColor = .white
        label.lineBreakMode = .byTruncatingTail
        addSubview(label)

        spinner.style = .spinning
        spinner.controlSize = .small
        spinner.isDisplayedWhenStopped = false
        addSubview(spinner)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override var isFlipped: Bool { false }

    var intrinsicSize: CGSize {
        let labelWidth = ceil(label.intrinsicContentSize.width)
        let width = hPad * 2 + labelWidth + (spinner.isHidden ? 0 : 14 + spinnerGap)
        return CGSize(width: width, height: 22)
    }

    func update(text: String, spinning: Bool) {
        label.stringValue = text
        spinner.isHidden = !spinning
        if spinning { spinner.startAnimation(nil) } else { spinner.stopAnimation(nil) }
        frame.size = intrinsicSize
        needsLayout = true
    }

    override func layout() {
        super.layout()
        layer?.cornerRadius = bounds.height / 2
        guard !spinner.isHidden else {
            label.frame = CGRect(x: hPad, y: vPad, width: bounds.width - hPad * 2, height: bounds.height - vPad * 2)
            return
        }
        spinner.frame = CGRect(x: hPad, y: (bounds.height - 12) / 2, width: 12, height: 12)
        label.frame = CGRect(
            x: hPad + 14 + spinnerGap,
            y: vPad,
            width: bounds.width - hPad * 2 - 14 - spinnerGap,
            height: bounds.height - vPad * 2
        )
    }
}
