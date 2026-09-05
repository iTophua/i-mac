import AppKit
import SwiftUI

/// 截图编辑器：原选区位置的无边框窗口，图片 + 标注画布 + 即时工具条。
struct ScreenshotEditorView: View {
    let shot: SelectionController.CapturedShot
    /// 初始显示缩放（大图自动 fit，由模块按可视区算好）
    var initialScale: CGFloat = 1
    /// 显示缩放变化时同步编辑器窗口尺寸（保持窗口中心）
    var onScaleChange: ((CGFloat) -> Void)?
    let onDismiss: () -> Void
    let onPin: (NSImage) -> Void

    @ObservedObject private var viewModel = AnnotationViewModel()
    @State private var textInput: String?
    @State private var textInputPosition: CGPoint?
    @FocusState private var textFocused: Bool
    @State private var ocrRunning = false
    @State private var ocrResult: String?
    /// 效果瓦片缓存（马赛克/模糊）。引用类型：Canvas 渲染闭包内只改对象内部，
    /// 不触碰 SwiftUI state（渲染期写 @State 会触发 view-update 警告）。
    @State private var effectCache = EffectTileCache()
    /// 无工具拖动窗口的起始 frame（AppKit 坐标）
    @State private var windowDragStart: NSPoint?
    /// 工具栏按钮悬停的即时提示（不等系统 tooltip 的秒级延迟）
    @State private var hoverHint: String?
    /// Esc 兜底监听（onKeyPress 依赖焦点链，按钮/滑杆持焦时可能收不到）
    @State private var escMonitor: Any?
    /// 画布显示缩放（滚轮调节；nil = 未改动，用初始值。
    /// 标注为归一化坐标，缩放不影响预览/导出一致性）
    @State private var displayScale: CGFloat?
    private var effectiveScale: CGFloat { displayScale ?? initialScale }

    var body: some View {
        VStack(spacing: DS.Space.s2) {
            editorCanvas

            toolbar
                .padding(.bottom, DS.Space.s1)
        }
        .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 4))
        .onAppear {
            escMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
                guard event.keyCode == 53, // VK.escape
                      let window = event.window,
                      window.contentView is NSHostingView<ScreenshotEditorView>
                else { return event }
                handleEscape()
                return nil
            }
        }
        .onDisappear {
            if let escMonitor {
                NSEvent.removeMonitor(escMonitor)
            }
            escMonitor = nil
        }
        .onKeyPress(phases: .down) { press in
            if press.key == .return, press.modifiers.contains(.command) {
                copyAction()
                return .handled
            }
            if press.key == KeyEquivalent("s"), press.modifiers.contains(.command) {
                saveAction()
                return .handled
            }
            if press.key == KeyEquivalent("p"), press.modifiers.contains(.command) {
                pinAction()
                return .handled
            }
            return .ignored
        }
    }

    private func handleEscape() {
        if textInput != nil {
            textInput = nil
        } else {
            onDismiss()
        }
    }

    // MARK: - 画布（图片 + 标注）

    /// 画布尺寸 = 原选区尺寸 × 显示缩放（滚轮可调；大图初始自动缩小 fit）
    private var canvasSize: CGSize {
        CGSize(
            width: shot.rect.size.width * effectiveScale,
            height: shot.rect.size.height * effectiveScale
        )
    }

    private var editorCanvas: some View {
        GeometryReader { geometry in
            ZStack(alignment: .bottom) {
                Image(nsImage: shot.image)
                    .resizable()
                    .frame(width: geometry.size.width, height: geometry.size.height)

                annotationLayer(geometry: geometry)

                if let textInput, let position = textInputPosition {
                    textEntryField(text: textInput, position: position, geometrySize: geometry.size)
                }

                if ocrRunning || ocrResult != nil {
                    ocrOverlay
                }

                // 即时提示条：悬停按钮的说明 / 当前工具用法（不依赖系统 tooltip 的长延迟）
                Text(statusHint)
                    .font(.caption2)
                    .foregroundStyle(.white)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 3)
                    .background(Capsule().fill(.black.opacity(0.55)))
                    .padding(.bottom, 6)
                    .allowsHitTesting(false)
                    .animation(.easeInOut(duration: 0.12), value: statusHint)
            }
            .clipped()
            .contentShape(Rectangle())
            .background {
                // 滚轮缩放画布显示比例（窗口尺寸随 onScaleChange 同步）
                ScrollWheelRepresentable { deltaY in
                    let factor: CGFloat = deltaY > 0 ? 1.1 : 0.9
                    let next = min(3, max(0.15, effectiveScale * factor))
                    displayScale = next
                    onScaleChange?(next)
                }
            }
            .onTapGesture(count: 2) {
                // 双击画布直接复制截图（文字工具除外，避免与点击输入冲突）
                if viewModel.currentTool != .text {
                    copyAction()
                }
            }
            .gesture(
                DragGesture(minimumDistance: 1)
                    .onChanged { value in
                        guard textInput == nil else { return }
                        if viewModel.currentTool == nil {
                            // 无工具：拖动画布 = 移动编辑器窗口（不误画标注）
                            moveWindow(by: value.translation)
                        } else {
                            let start = normalize(value.startLocation, in: geometry.size)
                            let current = normalize(value.location, in: geometry.size)
                            if viewModel.draftStart == nil {
                                viewModel.beginDraft(at: start)
                            }
                            viewModel.updateDraft(to: current)
                        }
                    }
                    .onEnded { _ in
                        windowDragStart = nil
                        guard viewModel.currentTool != nil else { return }
                        if viewModel.currentTool == .text {
                            textInputPosition = viewModel.draftStart
                            textInput = ""
                            DispatchQueue.main.async { textFocused = true }
                        } else {
                            _ = viewModel.endDraft()
                        }
                    }
            )
            .onTapGesture { location in
                guard viewModel.currentTool == .text else { return }
                let normalized = normalize(location, in: geometry.size)
                textInputPosition = normalized
                textInput = ""
                DispatchQueue.main.async { textFocused = true }
            }
        }
        .frame(width: canvasSize.width, height: canvasSize.height)
    }

    /// 无工具状态下拖动：整窗平移（SwiftUI translation y 向下，AppKit y 向上）
    private func moveWindow(by translation: CGSize) {
        guard let window = NSApp.windows.first(where: { $0.contentView is NSHostingView<ScreenshotEditorView> })
            ?? NSApp.keyWindow
        else { return }
        if windowDragStart == nil {
            windowDragStart = window.frame.origin
        }
        guard let start = windowDragStart else { return }
        window.setFrameOrigin(NSPoint(
            x: start.x + translation.width,
            y: start.y - translation.height
        ))
    }

    /// 提示条文案：悬停中的按钮优先，否则显示当前工具用法
    private var statusHint: String {
        if let hoverHint { return hoverHint }
        if let tool = viewModel.currentTool {
            return "\(tool.hint) · 再次点击工具取消"
        }
        return "拖动可移动截图 · 点选工具开始标注 · ⌘↩ 复制 ⌘S 保存 ⌘P 贴图 Esc 退出"
    }

    @ViewBuilder
    private func annotationLayer(geometry: GeometryProxy) -> some View {
        Canvas { context, size in
            for annotation in viewModel.annotations + (viewModel.draftAnnotation.map { [$0] } ?? []) {
                draw(annotation, in: &context, canvasSize: size)
            }
        }
        .allowsHitTesting(false)
    }

    private func draw(_ annotation: Annotation, in context: inout GraphicsContext, canvasSize: CGSize) {
        let rect = CGRect(
            x: annotation.rect.origin.x * canvasSize.width,
            y: annotation.rect.origin.y * canvasSize.height,
            width: annotation.rect.width * canvasSize.width,
            height: annotation.rect.height * canvasSize.height
        )
        let color = Color(nsColor: annotation.color)
        let lineWidth = max(1.5, annotation.lineWidth * (canvasSize.width / shot.image.size.width))
        // 虚线与线宽成比例（导出端同公式，缩放跨 Retina 一致）
        let dash: [CGFloat] = annotation.dashed ? [lineWidth * 3, lineWidth * 2] : []

        switch annotation.kind {
        case .rectangle:
            if annotation.filled {
                context.fill(Path(rect), with: .color(color.opacity(0.18)))
            }
            let path = Path(rect.insetBy(dx: lineWidth / 2, dy: lineWidth / 2))
            context.stroke(path, with: .color(color), style: StrokeStyle(lineWidth: lineWidth, lineCap: .round, dash: dash))

        case .ellipse:
            if annotation.filled {
                context.fill(Path(ellipseIn: rect), with: .color(color.opacity(0.18)))
            }
            let path = Path(ellipseIn: rect.insetBy(dx: lineWidth / 2, dy: lineWidth / 2))
            context.stroke(path, with: .color(color), style: StrokeStyle(lineWidth: lineWidth, lineCap: .round, dash: dash))

        case .arrow:
            var path = Path()
            path.move(to: CGPoint(x: rect.minX, y: rect.minY))
            path.addLine(to: CGPoint(x: rect.maxX, y: rect.maxY))
            context.stroke(path, with: .color(color), style: StrokeStyle(lineWidth: lineWidth, lineCap: .round, dash: dash))
            drawPreviewArrowHead(&context, head: CGPoint(x: rect.maxX, y: rect.maxY),
                                 tail: CGPoint(x: rect.minX, y: rect.minY), color: color, width: lineWidth)

        case .line:
            var path = Path()
            path.move(to: CGPoint(x: rect.minX, y: rect.minY))
            path.addLine(to: CGPoint(x: rect.maxX, y: rect.maxY))
            context.stroke(path, with: .color(color), style: StrokeStyle(lineWidth: lineWidth, lineCap: .round, dash: dash))

        case .pen(let points):
            var path = Path()
            guard let first = points.first else { break }
            path.move(to: denormalize(first, canvasSize))
            for point in points.dropFirst() {
                path.addLine(to: denormalize(point, canvasSize))
            }
            context.stroke(path, with: .color(color), style: StrokeStyle(lineWidth: lineWidth, lineCap: .round, lineJoin: .round, dash: dash))

        case .text(let text):
            // 色块底 + 白字，字号按框高反推（与导出公式一致）
            let fontSize = max(11, rect.height - 14)
            let box = Path(roundedRect: rect, cornerRadius: 5)
            context.fill(box, with: .color(color.opacity(0.92)))
            let resolved = context.resolve(
                Text(text)
                    .font(.system(size: fontSize, weight: .bold))
                    .foregroundColor(.white)
            )
            // 足够宽的 proposal 防止长文换行（导出为单行，预览需一致）
            let textSize = resolved.measure(in: CGSize(width: 10_000, height: 10_000))
            context.draw(
                resolved,
                at: CGPoint(x: rect.minX + 7 + textSize.width / 2, y: rect.midY)
            )

        case .mosaic, .blur:
            if let tile = effectTile(for: annotation) {
                context.draw(Image(nsImage: tile), in: rect)
            } else {
                context.fill(Path(rect), with: .color(.gray.opacity(0.5)))
            }

        case .number(let number):
            let diameter = max(18, lineWidth * 7)
            let center = CGPoint(x: rect.minX, y: rect.minY)
            let circle = CGRect(
                x: center.x - diameter / 2,
                y: center.y - diameter / 2,
                width: diameter,
                height: diameter
            )
            context.fill(Path(ellipseIn: circle), with: .color(color))
            context.draw(
                Text("\(number)")
                    .font(.system(size: diameter * 0.5, weight: .bold))
                    .foregroundColor(.white),
                at: CGPoint(x: circle.midX, y: circle.midY)
            )
        }
    }

    private func drawPreviewArrowHead(
        _ context: inout GraphicsContext,
        head: CGPoint,
        tail: CGPoint,
        color: Color,
        width: CGFloat
    ) {
        let angle = atan2(head.y - tail.y, head.x - tail.x)
        let length = max(8, width * 3.5)
        var path = Path()
        path.move(to: head)
        path.addLine(to: CGPoint(x: head.x - length * cos(angle - .pi / 6), y: head.y - length * sin(angle - .pi / 6)))
        path.addLine(to: CGPoint(x: head.x - length * cos(angle + .pi / 6), y: head.y - length * sin(angle + .pi / 6)))
        path.closeSubpath()
        context.fill(path, with: .color(color))
    }

    /// 马赛克/模糊瓦片：裁剪原图区域 → 与导出同一套 ImageEffects，所见即所得
    private func effectTile(for annotation: Annotation) -> NSImage? {
        let key = "\(annotation.id.uuidString)|\(annotation.rect)"
        if let cached = effectCache.image(key: key) {
            return cached
        }
        guard let cgImage = shot.image.cgImage(forProposedRect: nil, context: nil, hints: nil) else { return nil }
        let pixelWidth = CGFloat(cgImage.width)
        let pixelHeight = CGFloat(cgImage.height)
        let cropRect = CGRect(
            x: annotation.rect.minX * pixelWidth,
            y: (1 - annotation.rect.maxY) * pixelHeight,
            width: max(1, annotation.rect.width * pixelWidth),
            height: max(1, annotation.rect.height * pixelHeight)
        )
        guard let cropped = cgImage.cropping(to: cropRect.integral) else { return nil }
        let processed = annotation.kind == .mosaic
            ? ImageEffects.pixelated(cropped)
            : ImageEffects.blurred(cropped)
        guard let processed else { return nil }
        let tile = NSImage(cgImage: processed, size: cropRect.size)
        effectCache.store(image: tile, key: key)
        return tile
    }

    // MARK: - 工具条（截图下方，横向可滚动防窄图溢出）

    private var toolbar: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: DS.Space.s2) {
                // 标注工具组（无默认选中；再次点击已选中工具取消）
                toolGroup {
                    ForEach(AnnotationViewModel.Tool.allCases, id: \.rawValue) { tool in
                        toolButton(tool)
                    }
                }

                groupDivider

                // 撤销重做组
                toolGroup {
                    toolbarIcon("arrow.uturn.backward", help: "撤销") { viewModel.undo() }
                        .foregroundStyle(viewModel.canUndo ? .primary : .tertiary)
                    toolbarIcon("arrow.uturn.forward", help: "重做") { viewModel.redo() }
                        .foregroundStyle(viewModel.canRedo ? .primary : .tertiary)
                }

                groupDivider

                // 颜色粗细组
                toolGroup {
                    ForEach(AnnotationViewModel.palette, id: \.self) { paletteColor in
                        Circle()
                            .fill(Color(nsColor: paletteColor))
                            .frame(width: 12, height: 12)
                            .overlay {
                                if isColorSelected(paletteColor) {
                                    Circle().strokeBorder(.white, lineWidth: 1.5)
                                }
                            }
                            .onTapGesture { viewModel.color = paletteColor }
                            .help("颜色")
                            .onHover { hovering in
                                hoverHint = hovering ? "标注颜色" : nil
                            }
                    }
                    ColorPicker("", selection: Binding(
                        get: { Color(nsColor: viewModel.color) },
                        set: { viewModel.color = NSColor($0) }
                    ))
                    .labelsHidden()
                    .frame(width: 22)
                    .help("自定义颜色")
                    .onHover { hovering in
                        hoverHint = hovering ? "自定义任意颜色" : nil
                    }

                    Slider(value: $viewModel.lineWidth, in: 2...12)
                        .frame(width: 56)
                        .help("粗细（文字工具时同时决定字号）")
                        .onHover { hovering in
                            hoverHint = hovering ? "粗细 · 文字工具时同时决定字号" : nil
                        }

                    // 填充开关：矩形/椭圆是否带半透明底色
                    Button {
                        viewModel.fillShapes.toggle()
                    } label: {
                        Image(systemName: "square.fill")
                            .font(.system(size: 13))
                            .foregroundStyle(viewModel.fillShapes ? Color.white : Color.primary)
                            .frame(width: 26, height: 24)
                            .background(
                                RoundedRectangle(cornerRadius: DS.Radius.control)
                                    .fill(viewModel.fillShapes ? AnyShapeStyle(Color.accentColor) : AnyShapeStyle(Color.clear))
                            )
                    }
                    .buttonStyle(.plain)
                    .help("矩形/椭圆填充开关")
                    .onHover { hovering in
                        hoverHint = hovering ? (viewModel.fillShapes ? "填充开 · 矩形/椭圆带半透明底色" : "填充关 · 矩形/椭圆仅边框") : nil
                    }

                    // 虚线开关：矩形/椭圆/箭头/直线/画笔的线条样式
                    Button {
                        viewModel.dashedLines.toggle()
                    } label: {
                        Image(systemName: "rectangle.dashed")
                            .font(.system(size: 13))
                            .foregroundStyle(viewModel.dashedLines ? Color.white : Color.primary)
                            .frame(width: 26, height: 24)
                            .background(
                                RoundedRectangle(cornerRadius: DS.Radius.control)
                                    .fill(viewModel.dashedLines ? AnyShapeStyle(Color.accentColor) : AnyShapeStyle(Color.clear))
                            )
                    }
                    .buttonStyle(.plain)
                    .help("虚线/实线开关")
                    .onHover { hovering in
                        hoverHint = hovering ? (viewModel.dashedLines ? "虚线 · 形状与画笔以虚线绘制" : "实线 · 形状与画笔以实线绘制") : nil
                    }
                }

                groupDivider

                // 动作组（带文字标签，一眼可辨）
                toolGroup {
                    actionButton("复制", systemImage: "doc.on.doc", accent: true, help: "复制到剪贴板 (⌘↩)") {
                        copyAction()
                    }
                    actionButton("保存", systemImage: "square.and.arrow.down", help: "保存为 PNG (⌘S)") {
                        saveAction()
                    }
                    actionButton("贴图", systemImage: "pin", help: "直接钉在屏幕上置顶显示 (⌘P)") {
                        pinAction()
                    }
                    actionButton("OCR", systemImage: "text.viewfinder", disabled: ocrRunning, help: "识别截图中的文字") {
                        ocrAction()
                    }
                    toolbarIcon("xmark", help: "放弃本次截图 (Esc)", tint: .red) { onDismiss() }
                }
            }
            .padding(.horizontal, DS.Space.s3)
            .padding(.vertical, DS.Space.s2)
            .frame(minWidth: 0, maxWidth: .infinity)
        }
        .fixedSize(horizontal: false, vertical: true)
        .scrollBounceBehavior(.basedOnSize)
        .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: DS.Radius.card, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: DS.Radius.card, style: .continuous)
                .strokeBorder(DS.hairline, lineWidth: 1)
        }
        .shadow(color: DS.floatShadow.color, radius: DS.floatShadow.radius, y: DS.floatShadow.y)
        .padding(.horizontal, DS.Space.s2)
    }

    /// 动作按钮：图标 + 文字
    private func actionButton(_ title: String, systemImage: String, accent: Bool = false, disabled: Bool = false, help: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Label(title, systemImage: systemImage)
                .font(.caption.weight(.medium))
                .foregroundStyle(accent ? AnyShapeStyle(Color.white) : AnyShapeStyle(Color.primary))
                .opacity(disabled ? 0.4 : 1)
                .padding(.horizontal, DS.Space.s2)
                .padding(.vertical, 4)
                .background(
                    Capsule().fill(accent ? AnyShapeStyle(Color.accentColor) : AnyShapeStyle(Color.primary.opacity(0.06)))
                )
        }
        .buttonStyle(.plain)
        .disabled(disabled)
        .help(help)
        .onHover { hovering in
            hoverHint = hovering ? help : nil
        }
    }

    private func isColorSelected(_ paletteColor: NSColor) -> Bool {
        Color(nsColor: viewModel.color) == Color(nsColor: paletteColor)
    }

    private var groupDivider: some View {
        Capsule()
            .fill(DS.hairline)
            .frame(width: 1, height: 20)
    }

    private func toolGroup<Content: View>(@ViewBuilder _ content: () -> Content) -> some View {
        HStack(spacing: DS.Space.s1) {
            content()
        }
        .padding(.horizontal, DS.Space.s1)
        .padding(.vertical, 2)
        .background(
            Capsule().fill(Color.primary.opacity(0.045))
        )
    }

    private func toolbarIcon(_ icon: String, help: String, disabled: Bool = false, tint: Color = .primary, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: icon)
                .font(.system(size: 13))
                .foregroundStyle(disabled ? AnyShapeStyle(Color.primary.opacity(0.35)) : AnyShapeStyle(tint))
                .frame(width: 26, height: 24)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(disabled)
        .help(help)
        .onHover { hovering in
            hoverHint = hovering ? help : nil
        }
    }

    private func toolButton(_ tool: AnnotationViewModel.Tool) -> some View {
        let isSelected = viewModel.currentTool == tool
        return Button {
            // 再次点击已选中工具 → 取消选中（回到无工具的移动模式）
            viewModel.currentTool = isSelected ? nil : tool
        } label: {
            Group {
                switch tool {
                case .number:
                    Text("\(viewModel.nextNumber)")
                        .font(.caption.bold())
                        .frame(width: 18, height: 18)
                        .background(Circle().fill(isSelected ? Color.white : Color(nsColor: viewModel.color)))
                        .foregroundStyle(isSelected ? Color(nsColor: viewModel.color) : .white)
                case .text:
                    // 标注工具惯例的 T 字图标
                    Text("T")
                        .font(.system(size: 14, weight: .bold))
                        .foregroundStyle(isSelected ? Color.white : Color.primary)
                case .blur:
                    Image(systemName: "drop.fill")
                        .font(.system(size: 13))
                        .foregroundStyle(isSelected ? Color.white : Color.primary)
                default:
                    Image(systemName: tool.symbolName)
                        .font(.system(size: 13))
                        .foregroundStyle(isSelected ? Color.white : Color.primary)
                }
            }
            .frame(width: 28, height: 26)
            .background(
                RoundedRectangle(cornerRadius: DS.Radius.control)
                    .fill(isSelected ? AnyShapeStyle(Color.accentColor) : AnyShapeStyle(Color.clear))
            )
        }
        .buttonStyle(.plain)
        .help(tool.hint + "（再次点击取消）")
        .onHover { hovering in
            hoverHint = hovering ? tool.hint : nil
        }
        .animation(.easeInOut(duration: 0.12), value: viewModel.currentTool)
    }

    // MARK: - 文本输入浮层

    private func textEntryField(text: String, position: CGPoint, geometrySize: CGSize) -> some View {
        TextField("输入文字，↩ 确认", text: $textInput ?? "")
            .textFieldStyle(.plain)
            .foregroundStyle(.white)
            .font(.system(size: max(13, viewModel.lineWidth * 5), weight: .bold))
            .padding(.horizontal, 7)
            .padding(.vertical, 4)
            .background(
                RoundedRectangle(cornerRadius: 5)
                    .fill(Color(nsColor: viewModel.color).opacity(0.92))
            )
            .focused($textFocused)
            .frame(width: 200)
            .position(
                x: min(max(100, position.x * geometrySize.width), geometrySize.width - 100),
                y: position.y * geometrySize.height
            )
            .onSubmit {
                if let textInput {
                    viewModel.addText(textInput, at: position, canvasSize: geometrySize)
                }
                self.textInput = nil
                self.textInputPosition = nil
            }
    }

    // MARK: - OCR 浮层

    private var ocrOverlay: some View {
        VStack(spacing: 10) {
            if ocrRunning {
                ProgressView("识别中…")
            } else if let ocrResult {
                ScrollView {
                    Text(ocrResult)
                        .textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(8)
                }
                .frame(maxHeight: 160)
                HStack {
                    Button {
                        ClipboardMonitor.shared.performProgrammaticWrite {
                            let pasteboard = NSPasteboard.general
                            pasteboard.clearContents()
                            pasteboard.setString(ocrResult, forType: .string)
                        }
                    } label: {
                        Label("复制文字", systemImage: "doc.on.doc")
                    }
                    Button("关闭") {
                        self.ocrResult = nil
                    }
                }
            }
        }
        .padding(12)
        .frame(maxWidth: 320)
        .background(RoundedRectangle(cornerRadius: 10).fill(.ultraThickMaterial))
        .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(.primary.opacity(0.1)))
        .padding(DS.Space.s2)
    }

    // MARK: - 动作实现

    /// 导出圆角（设置项，0 = 关闭）
    private var exportCornerRadius: CGFloat {
        CGFloat(UserDefaults.standard.double(forKey: "screenshot.cornerRadius"))
    }

    private var finalImage: NSImage {
        AnnotationExporter.render(
            base: shot.image,
            annotations: viewModel.annotations,
            cornerRadius: exportCornerRadius
        )
    }

    private func copyAction() {
        let image = finalImage
        ShotHistoryStore.shared.record(image)
        // 写剪贴板（旁路，避免马上被记为"复制"来源混淆）→ 显式入库标记为截图来源
        ClipboardMonitor.shared.performProgrammaticWrite {
            let pasteboard = NSPasteboard.general
            pasteboard.clearContents()
            pasteboard.writeObjects([image])
        }
        if let tiff = image.tiffRepresentation,
           let rep = NSBitmapImageRep(data: tiff),
           let png = rep.representation(using: .png, properties: [:]) {
            let draft = ClipboardDraft(
                type: .image,
                text: "",
                imageData: png,
                rtfData: nil,
                contentHash: ContentHasher.hash(png),
                sizeBytes: Int64(png.count)
            )
            _ = ClipboardStore.shared.insert(draft, sourceApp: "com.itophua.imac.screenshot")
        }
        onDismiss()
    }

    private func saveAction() {
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.png]
        panel.nameFieldStringValue = "截图 \(Self.timestamp()).png"
        panel.directoryURL = FileManager.default.urls(
            for: .picturesDirectory, in: .userDomainMask
        ).first
        guard panel.runModal() == .OK, let url = panel.url else { return }
        let image = finalImage
        ShotHistoryStore.shared.record(image)
        if let tiff = image.tiffRepresentation,
           let rep = NSBitmapImageRep(data: tiff),
           let png = rep.representation(using: .png, properties: [:]) {
            try? png.write(to: url)
        }
        onDismiss()
    }

    private func pinAction() {
        let image = finalImage
        ShotHistoryStore.shared.record(image)
        onPin(image)
        onDismiss()
    }

    private func ocrAction() {
        ocrRunning = true
        let image = finalImage
        Task {
            let text = await OCRService.recognizeText(in: image)
            await MainActor.run {
                ocrRunning = false
                ocrResult = text ?? "未识别到文字"
            }
        }
    }

    private static func timestamp() -> String {
        let formatter = DateFormatter()
        formatter.dateFormat = "yyyyMMdd_HHmmss"
        return formatter.string(from: Date())
    }

    // MARK: - 坐标

    private func normalize(_ point: CGPoint, in size: CGSize) -> CGPoint {
        guard size.width > 0, size.height > 0 else { return .zero }
        return CGPoint(x: point.x / size.width, y: point.y / size.height)
    }

    private func denormalize(_ point: CGPoint, _ size: CGSize) -> CGPoint {
        CGPoint(x: point.x * size.width, y: point.y * size.height)
    }
}

/// Optional<String> 的 Binding 辅助
private func ?? <T>(lhs: Binding<T?>, rhs: T) -> Binding<T> {
    Binding(
        get: { lhs.wrappedValue ?? rhs },
        set: { lhs.wrappedValue = $0 }
    )
}

/// 效果瓦片缓存盒（引用类型，见 effectCache 注释）
final class EffectTileCache {
    private var storage: [String: NSImage] = [:]

    func image(key: String) -> NSImage? {
        storage[key]
    }

    func store(image: NSImage, key: String) {
        // 防御上限：正常编辑会话远达不到
        if storage.count > 400 {
            storage.removeAll()
        }
        storage[key] = image
    }
}
