import AppKit
import SwiftUI
import Vision
import VisionKit

/// 截图 OCR 的「图内取词」层：成图铺底 + 识别区域高亮 + 系统 Live Text 覆盖层。
///
/// - 高亮：Vision 文字行包围盒画成浅色圆角块，一眼看出哪些文字已识别；
/// - 交互：ImageAnalysisOverlayView 提供系统原生拖选/双击选词/右键菜单
///   （与预览、访达里的 Live Text 一致）。相比"把文字抽到旁边文本框"，
///   不丢版面信息，也能只取需要的片段。
///
/// 用法：进入识别态时把本视图铺满截图区域，`onAnalyzed` 回填识别状态。
struct LiveTextImageView: NSViewRepresentable {
    /// 底图：必须与识别用的是同一张（坐标一一对应）
    let image: NSImage
    /// 分析结束回调：false = 图中没有可识别文字
    var onAnalyzed: ((Bool) -> Void)?
    /// 右键菜单「翻译」回调（选中文字优先，无选中传全部）
    var onTranslate: ((String) -> Void)?

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeNSView(context: Context) -> LiveTextContainerView {
        let container = LiveTextContainerView()
        container.overlay.delegate = context.coordinator
        context.coordinator.container = container
        context.coordinator.onAnalyzed = onAnalyzed
        context.coordinator.onTranslate = onTranslate
        LiveTextSession.attach(container.overlay)
        context.coordinator.analyze(image: image, in: container)
        return container
    }

    func updateNSView(_ nsView: LiveTextContainerView, context: Context) {
        context.coordinator.onAnalyzed = onAnalyzed
        context.coordinator.onTranslate = onTranslate
        // 同一会话内图片不变（每次识别都是新 NSImage）；变了才重新分析
        if context.coordinator.analyzedImage !== image {
            context.coordinator.analyze(image: image, in: nsView)
        }
    }

    static func dismantleNSView(_ nsView: LiveTextContainerView, coordinator: Coordinator) {
        coordinator.cancel()
        LiveTextSession.detach(nsView.overlay)
    }

    @MainActor
    final class Coordinator: NSObject, ImageAnalysisOverlayViewDelegate {
        weak var container: LiveTextContainerView?
        var onAnalyzed: ((Bool) -> Void)?
        var onTranslate: ((String) -> Void)?
        private(set) var analyzedImage: NSImage?
        private var task: Task<Void, Never>?

        func analyze(image: NSImage, in container: LiveTextContainerView) {
            analyzedImage = image
            container.setImage(image)
            container.overlay.analysis = nil
            container.setHighlights([])
            task?.cancel()
            task = Task { @MainActor [weak self, weak container] in
                // 两路并行：VisionKit 分析（取词/交互） + Vision 识别
                // （拿每行包围盒画高亮）。同一张图，坐标天然一致
                async let liveText = Self.liveTextAnalysis(for: image)
                async let lines = Self.textLineRects(for: image)
                let analysis = await liveText
                let rects = await lines
                guard !Task.isCancelled else { return }
                container?.setHighlights(rects)
                container?.overlay.analysis = analysis
                self?.onAnalyzed?(analysis?.hasResults(for: [.text]) ?? false)
            }
        }

        func cancel() {
            task?.cancel()
            task = nil
        }

        // MARK: - 识别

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
            return try? await analyzer.analyze(
                image,
                orientation: .up,
                configuration: configuration
            )
        }

        /// Vision 识别 → 每行归一化包围盒（原点左下，供高亮层换算）
        private static func textLineRects(for image: NSImage) async -> [CGRect] {
            guard let cgImage = image.cgImage(forProposedRect: nil, context: nil, hints: nil) else {
                return []
            }
            return await withCheckedContinuation { continuation in
                let request = VNRecognizeTextRequest { request, error in
                    guard error == nil,
                          let observations = request.results as? [VNRecognizedTextObservation]
                    else {
                        continuation.resume(returning: [])
                        return
                    }
                    continuation.resume(returning: observations.map(\.boundingBox))
                }
                request.recognitionLevel = .accurate
                let locales = preferredLocales()
                if !locales.isEmpty { request.recognitionLanguages = locales }
                request.usesLanguageCorrection = true
                DispatchQueue.global(qos: .userInitiated).async {
                    do {
                        try VNImageRequestHandler(cgImage: cgImage, options: [:]).perform([request])
                    } catch {
                        continuation.resume(returning: [])
                    }
                }
            }
        }

        // MARK: - 右键菜单

        /// 图内容区（overlay 与图片同 frame，即自身 bounds）
        func contentsRect(for overlayView: ImageAnalysisOverlayView) -> CGRect {
            overlayView.bounds
        }

        func overlayView(
            _ overlayView: ImageAnalysisOverlayView,
            shouldShowMenuForEvent event: NSEvent,
            atPoint point: CGPoint
        ) -> Bool {
            true
        }

        /// 保留系统菜单（拷贝/查询等），补中文标题与批量操作
        func overlayView(
            _ overlayView: ImageAnalysisOverlayView,
            updatedMenuFor menu: NSMenu,
            for event: NSEvent,
            at point: CGPoint
        ) -> NSMenu {
            for item in menu.items {
                switch item.title {
                case "Copy": item.title = "拷贝选中文字"
                case "Select All": item.title = "全选文字"
                case "Translate": item.title = "翻译选中文字"
                case "Look Up": item.title = "查询"
                default: break
                }
            }
            guard !overlayView.text.isEmpty else { return menu }
            menu.addItem(.separator())
            // 系统菜单若没给拷贝项（部分系统版本右键在空白/无选区时菜单很简），
            // 自己补一条"拷贝选中文字"，保证右键一定能复制
            let hasCopyItem = menu.items.contains {
                ["Copy", "拷贝", "拷贝选中文字"].contains($0.title)
            }
            let selected = overlayView.selectedText
            if !hasCopyItem, !selected.isEmpty {
                let copySelection = NSMenuItem(
                    title: "拷贝选中文字",
                    action: #selector(copySelectionAction),
                    keyEquivalent: ""
                )
                copySelection.target = self
                menu.addItem(copySelection)
            }
            let copyAll = NSMenuItem(
                title: "拷贝全部文字",
                action: #selector(copyAllAction),
                keyEquivalent: ""
            )
            copyAll.target = self
            menu.addItem(copyAll)
            let translate = NSMenuItem(
                title: overlayView.hasActiveTextSelection ? "翻译选中文字" : "翻译全部文字",
                action: #selector(translateAction),
                keyEquivalent: ""
            )
            translate.target = self
            menu.addItem(translate)
            return menu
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
            // 与编辑器其它出口一致：走程序化写入（不污染剪贴板历史）
            ClipboardMonitor.shared.performProgrammaticWrite {
                let pasteboard = NSPasteboard.general
                pasteboard.clearContents()
                pasteboard.setString(text, forType: .string)
            }
        }
    }
}

/// 当前识别会话的 Live Text 覆盖层句柄：编辑器的事件监听拿不到
/// SwiftUI 内部视图引用，⌘C / ⌘A 通过这里触达识别层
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
        ClipboardMonitor.shared.performProgrammaticWrite {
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

/// 图片 + 识别高亮 + Live Text 覆盖层容器：三层同 frame，保证坐标一一对应
@MainActor
final class LiveTextContainerView: NSView {
    let imageView = NSImageView()
    /// 识别区域高亮（Vision 行包围盒）
    let highlightView = TextHighlightLayerView()
    let overlay = ImageAnalysisOverlayView()

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        imageView.imageScaling = .scaleAxesIndependently
        imageView.wantsLayer = true
        addSubview(imageView)
        addSubview(highlightView)

        overlay.preferredInteractionTypes = [.textSelection]
        // 悬停/选中由系统画；常驻高亮我们自绘（系统开关只做兜底）
        overlay.selectableItemsHighlighted = true
        // 收起 Live Text 的浮起按钮等附加界面，保持截图原样
        overlay.isSupplementaryInterfaceHidden = true
        addSubview(overlay)
    }

    /// SwiftUI 侧零 frame 创建
    convenience init() {
        self.init(frame: .zero)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    func setImage(_ image: NSImage) {
        imageView.image = image
        overlay.trackingImageView = imageView
        needsLayout = true
    }

    /// 传入归一化（原点左下）行包围盒
    func setHighlights(_ rects: [CGRect]) {
        highlightView.normalizedRects = rects
        highlightView.needsDisplay = true
    }

    override func layout() {
        super.layout()
        // 底图按区域等比铺满：overlay 与图片严格同框（Live Text 坐标映射
        // 依赖 trackingImageView 的 frame）
        guard let image = imageView.image, image.size.width > 0, image.size.height > 0 else {
            imageView.frame = bounds
            highlightView.frame = bounds
            overlay.frame = bounds
            return
        }
        let scale = min(bounds.width / image.size.width, bounds.height / image.size.height)
        let size = CGSize(width: image.size.width * scale, height: image.size.height * scale)
        let rect = CGRect(
            x: bounds.midX - size.width / 2,
            y: bounds.midY - size.height / 2,
            width: size.width,
            height: size.height
        )
        imageView.frame = rect
        highlightView.imageRect = rect
        highlightView.frame = rect
        overlay.frame = rect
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
