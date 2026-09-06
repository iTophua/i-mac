import AppKit
import SwiftUI

/// 截图编辑器：原选区位置的无边框窗口，图片 + 标注画布 + 即时工具条。
struct ScreenshotEditorView: View {
    let shot: SelectionController.CapturedShot
    /// 显示缩放状态（module 的 hosting 事件驱动：滚轮/触控板捏合）
    @ObservedObject var scaleModel: EditorScaleModel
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
    /// 无工具拖动选中标注时的目标与上次位置（归一化）
    @State private var annotationDragID: UUID?
    @State private var annotationDragPoint: CGPoint?
    /// 工具栏按钮悬停的即时提示（不等系统 tooltip 的秒级延迟）
    @State private var hoverHint: String?
    /// 自定义粗细浮层（级联菜单「自定义…」打开）
    @State private var showCustomWeight = false
    /// Esc 兜底监听（onKeyPress 依赖焦点链，按钮/滑杆持焦时可能收不到）
    @State private var escMonitor: Any?

    var body: some View {
        // 紧贴：截图与工具栏间距收紧到 2pt
        VStack(spacing: 2) {
            // 截图内容直出（无外层包裹），工具栏浮岛直接贴在下面
            editorCanvas

            toolbar
        }
        .overlay(alignment: .bottom) {
            // 自定义粗细浮层（工具栏上方，示例线实时跟随）
            if showCustomWeight {
                customWeightPopover
                    .padding(.bottom, 46)
                    .transition(.opacity.combined(with: .move(edge: .bottom)))
                    .zIndex(10)
            }
        }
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
                // ⌘Enter：确认文字输入；无输入时复制截图
                if textInput != nil {
                    commitTextInput()
                } else {
                    copyAction()
                }
                return .handled
            }
            if press.key == .delete, textInput == nil {
                // 删除选中的标注
                viewModel.deleteSelected()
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
            textInputPosition = nil
        } else if viewModel.selectedID != nil {
            // 先取消选中（属性条随选中态消失），再按一次才退出（避免误关）
            viewModel.deselect()
        } else if viewModel.currentTool != nil {
            viewModel.currentTool = nil
        } else {
            onDismiss()
        }
    }

    // MARK: - 画布（图片 + 标注）

    /// 画布尺寸 = 原选区尺寸 × 显示缩放（滚轮/捏合可调；大图初始自动缩小 fit）
    private var canvasSize: CGSize {
        CGSize(
            width: shot.rect.size.width * scaleModel.scale,
            height: shot.rect.size.height * scaleModel.scale
        )
    }

    private var editorCanvas: some View {
        GeometryReader { geometry in
            ZStack(alignment: .bottom) {
                Image(nsImage: shot.image)
                    .resizable()
                    .interpolation(.medium) // 显示用中质插值,降低大图缩放开销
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

                // 缩放比例读数（右上角常驻小标签）
                Text("\(Int((scaleModel.scale * 100).rounded()))%")
                    .font(.caption2.monospacedDigit())
                    .foregroundStyle(.white)
                    .padding(.horizontal, 7)
                    .padding(.vertical, 2)
                    .background(Capsule().fill(.black.opacity(0.45)))
                    .padding(8)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topTrailing)
                    .allowsHitTesting(false)
                    .animation(.easeInOut(duration: 0.15), value: scaleModel.scale)
                    .opacity(scaleModel.scale >= 0.999 && scaleModel.scale <= 1.001 ? 0 : 1)
            }
            .clipped()
            .contentShape(Rectangle())
            .onTapGesture(count: 2) {
                // 双击画布直接复制截图（文字工具除外，避免与点击输入冲突）
                if viewModel.currentTool != .text {
                    copyAction()
                }
            }
            .onChange(of: scaleModel.scale) { _, newScale in
                // 缩放由 hosting 的滚轮/捏合事件驱动，窗口尺寸在此同步
                onScaleChange?(newScale)
            }
            .gesture(
                DragGesture(minimumDistance: 1)
                    .onChanged { value in
                        guard textInput == nil else { return }
                        if viewModel.currentTool == nil {
                            // 无工具：按下点命中标注 → 拖动该标注
                            // （未命中时 mouseDown 已被 hosting 接管走原生拖窗，到不了这里）
                            if annotationDragID == nil {
                                let start = normalize(value.startLocation, in: geometry.size)
                                if viewModel.select(at: start) {
                                    annotationDragID = viewModel.selectedID
                                    annotationDragPoint = start
                                }
                            }
                            if annotationDragID != nil, viewModel.selectedID == annotationDragID {
                                let current = normalize(value.location, in: geometry.size)
                                if let last = annotationDragPoint {
                                    viewModel.moveSelected(by: CGPoint(
                                        x: current.x - last.x,
                                        y: current.y - last.y
                                    ))
                                }
                                annotationDragPoint = current
                            }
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
                        annotationDragID = nil
                        annotationDragPoint = nil
                        guard viewModel.currentTool != nil else { return }
                        if viewModel.currentTool == .text {
                            openTextInput(at: viewModel.draftStart)
                        } else {
                            _ = viewModel.endDraft()
                        }
                    }
            )
            .onTapGesture { location in
                let normalized = normalize(location, in: geometry.size)
                if viewModel.currentTool == .text {
                    // 文字工具：点击别处 = 确认当前文字并在新位置开输入框
                    commitTextInput()
                    openTextInput(at: normalized)
                } else if viewModel.currentTool == nil {
                    // 无工具：点选标注（空白处取消选中）
                    viewModel.select(at: normalized)
                }
            }
        }
        .frame(width: canvasSize.width, height: canvasSize.height)
    }

    /// 开启文字输入（归一化位置）
    private func openTextInput(at point: CGPoint?) {
        guard let point else { return }
        textInputPosition = point
        textInput = ""
        DispatchQueue.main.async { textFocused = true }
    }

    /// 确认当前文字输入（⌘Enter / 点击别处时调用）
    private func commitTextInput() {
        defer {
            textInput = nil
            textInputPosition = nil
        }
        guard let text = textInput, !text.isEmpty, let position = textInputPosition else { return }
        viewModel.addText(text, at: position, canvasSize: canvasSize)
    }

    /// 滚轮/捏合缩放命中判定：仅画布区域生效（工具栏区域还给系统处理滚动）
    func isZoomPoint(_ point: CGPoint) -> Bool {
        point.y < canvasSize.height
    }

    /// 无工具且点击处无标注 → 系统原生拖窗（hosting mouseDown 调用，
    /// point 为窗口内容坐标）。命中工具栏区域（画布下方）不拦截；
    /// 点画布空白时先取消选中（拖窗路径收不到 SwiftUI 手势）
    func wantsWindowDrag(at point: CGPoint) -> Bool {
        guard point.y < canvasSize.height else { return false }
        guard textInput == nil, viewModel.currentTool == nil else { return false }
        let normalized = CGPoint(
            x: point.x / max(canvasSize.width, 1),
            y: point.y / max(canvasSize.height, 1)
        )
        if viewModel.containsAnnotation(at: normalized) { return false }
        if viewModel.selectedID != nil {
            viewModel.deselect()
        }
        return true
    }

    /// 提示条文案：悬停中的按钮优先，否则显示当前工具用法
    private var statusHint: String {
        if let hoverHint { return hoverHint }
        if textInput != nil {
            return "Enter 换行 · ⌘Enter 或点击空白确认 · Esc 取消"
        }
        if viewModel.selectedAnnotation != nil {
            return "已选中标注 · 拖动移动 · ⚙ 菜单改样式 · ⌫ 删除 · 点空白取消"
        }
        if let tool = viewModel.currentTool {
            return "\(tool.hint) · 再次点击工具取消"
        }
        return "拖动空白移动截图 · 点选标注可编辑 · 点选工具开始标注 · ⌘↩ 复制 Esc 退出"
    }

    // MARK: - 工具设置级联菜单（选中工具/标注时出现在工具栏）

    /// 级联菜单的上下文类型：选中标注的类型优先，否则当前工具
    private var propertyContextTool: AnnotationViewModel.Tool? {
        if let selected = viewModel.selectedAnnotation {
            switch selected.kind {
            case .rectangle: return .rectangle
            case .ellipse: return .ellipse
            case .arrow: return .arrow
            case .line: return .line
            case .pen: return .pen
            case .text: return .text
            case .mosaic: return .mosaic
            case .blur: return .blur
            case .number: return .number
            }
        }
        return viewModel.currentTool
    }

    /// 常用颜色（级联菜单用，带名字）
    private static let colorOptions: [(name: String, color: NSColor)] = [
        ("红色", .systemRed), ("橙色", .systemOrange), ("黄色", .systemYellow),
        ("绿色", .systemGreen), ("蓝色", .systemBlue), ("紫色", .systemPurple),
        ("黑色", .black), ("白色", .white),
    ]

    /// 粗细档位
    private static let weightOptions: [CGFloat] = [2, 4, 7, 11]


    /// 自定义粗细浮层（示例线实时跟随）
    private var customWeightPopover: some View {
        HStack(spacing: DS.Space.s3) {
            // 实时示例线（高度 = 当前值）
            ZStack {
                Capsule().fill(Color.primary.opacity(0.12)).frame(height: 22)
                Capsule()
                    .fill(Color(nsColor: viewModel.effectiveColor))
                    .frame(height: min(viewModel.effectiveLineWidth, 20))
            }
            .frame(width: 80)

            Slider(
                value: Binding(
                    get: { viewModel.effectiveLineWidth },
                    set: { viewModel.applyLineWidth($0) }
                ),
                in: 2...24
            )
            .frame(width: 140)

            Text(String(format: "%.0f", viewModel.effectiveLineWidth))
                .font(.caption.monospacedDigit())
                .foregroundStyle(.secondary)
                .frame(width: 24)

            Button {
                withAnimation(.spring(response: 0.25, dampingFraction: 0.85)) {
                    showCustomWeight = false
                }
            } label: {
                Image(systemName: "xmark")
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(.secondary)
            }
            .buttonStyle(.plain)
            .help("完成")
        }
        .padding(DS.Space.s3)
        .background(.ultraThickMaterial, in: Capsule())
        .overlay {
            Capsule().strokeBorder(DS.hairline, lineWidth: 1)
        }
        .shadow(color: DS.floatShadow.color, radius: 10, y: 4)
    }

    /// 挂在工具按钮右侧的级联入口：极小实心三角，鼠标移上去直接弹出
    /// NSMenu（子级悬停展开是系统原生行为；菜单项示例图用 NSImage 绘制）
    private func toolStyleChevron(for tool: AnnotationViewModel.Tool) -> some View {
        ToolChevronMenu(
            makeMenu: { self.buildStyleMenu(for: tool) },
            onHover: { hovering in
                hoverHint = hovering ? styleTargetHint("工具设置 · 颜色/线型/粗细/填充") : nil
            }
        )
        .frame(width: 12, height: 26)
    }

    /// 构建工具设置的 NSMenu（颜色/线条样式/粗细/填充，项内带真实示例图）
    private func buildStyleMenu(for tool: AnnotationViewModel.Tool) -> NSMenu {
        let menu = NSMenu()
        menu.autoenablesItems = false

        func addItem(
            _ target: NSMenu,
            title: String,
            image: NSImage? = nil,
            state: Bool = false,
            handler: @escaping () -> Void
        ) {
            let item = NSMenuItem(title: title, action: #selector(MenuActionRouter.invoke(_:)), keyEquivalent: "")
            item.target = MenuActionRouter.shared
            item.representedObject = MenuHandlerBox(handler)
            item.image = image
            item.state = state ? .on : .off
            target.addItem(item)
        }

        func addSubmenu(_ title: String, build: (NSMenu) -> Void) {
            let sub = NSMenu()
            sub.autoenablesItems = false
            build(sub)
            let item = NSMenuItem(title: title, action: nil, keyEquivalent: "")
            item.submenu = sub
            menu.addItem(item)
        }

        // 颜色（所有工具，色块示例）
        addSubmenu("颜色") { sub in
            for option in Self.colorOptions {
                addItem(sub, title: option.name,
                        image: MenuExampleImages.swatch(option.color),
                        state: isColorSelected(option.color)) {
                    viewModel.applyColor(option.color)
                }
            }
        }

        // 线条样式（形状类，点/划示例线）
        switch tool {
        case .rectangle, .ellipse, .arrow, .line, .pen:
            addSubmenu("线条样式") { sub in
                for style in LineStyle.allCases {
                    addItem(sub, title: style.label,
                            image: MenuExampleImages.line(style),
                            state: viewModel.effectiveLineStyle == style) {
                        viewModel.applyLineStyle(style)
                    }
                }
            }
        default:
            break
        }

        // 粗细/字号（粗细示例条 + 自定义）
        addSubmenu(tool == .text ? "字号" : "粗细") { sub in
            for weight in Self.weightOptions {
                addItem(sub, title: "\(Int(weight))",
                        image: MenuExampleImages.weight(weight),
                        state: abs(viewModel.effectiveLineWidth - weight) < 0.5) {
                    viewModel.applyLineWidth(weight)
                }
            }
            sub.addItem(.separator())
            addItem(sub, title: "自定义…") {
                showCustomWeight = true
            }
        }

        // 填充（颜色可选，色块示例）
        switch tool {
        case .rectangle, .ellipse:
            addSubmenu("填充") { sub in
                addItem(sub, title: "无填充", state: viewModel.effectiveFillColor == nil) {
                    viewModel.applyFillColor(nil)
                }
                for option in Self.colorOptions {
                    addItem(sub, title: option.name,
                            image: MenuExampleImages.swatch(option.color),
                            state: viewModel.effectiveFillColor == option.color) {
                        viewModel.applyFillColor(option.color)
                    }
                }
            }
        case .text:
            addSubmenu("色块底") { sub in
                addItem(sub, title: "无（纯色字）", state: viewModel.effectiveFillColor == nil) {
                    viewModel.applyFillColor(nil)
                }
                for option in Self.colorOptions {
                    addItem(sub, title: option.name,
                            image: MenuExampleImages.swatch(option.color),
                            state: viewModel.effectiveFillColor == option.color) {
                        viewModel.applyFillColor(option.color)
                    }
                }
            }
            addItem(menu, title: "文字描边", state: viewModel.effectiveTextStroke) {
                viewModel.toggleTextStroke()
            }
        default:
            break
        }
        return menu
    }

    @ViewBuilder
    private func annotationLayer(geometry: GeometryProxy) -> some View {
        Canvas { context, size in
            for annotation in viewModel.annotations + (viewModel.draftAnnotation.map { [$0] } ?? []) {
                draw(annotation, in: &context, canvasSize: size)
            }
            // 选中标注的虚线包围框（提示属性修改/拖动/删除目标）
            if let selected = viewModel.selectedAnnotation {
                let rect = CGRect(
                    x: selected.rect.minX * size.width - 3,
                    y: selected.rect.minY * size.height - 3,
                    width: selected.rect.width * size.width + 6,
                    height: selected.rect.height * size.height + 6
                )
                context.stroke(
                    Path(rect),
                    with: .color(.accentColor),
                    style: StrokeStyle(lineWidth: 1.5, dash: [5, 3])
                )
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
        let fillColor = annotation.fillColor.map { Color(nsColor: $0) }
        let lineWidth = max(1.5, annotation.lineWidth * (canvasSize.width / shot.image.size.width))
        let dash = annotation.lineStyle.dash(for: lineWidth)

        switch annotation.kind {
        case .rectangle:
            if let fillColor {
                context.fill(Path(rect), with: .color(fillColor.opacity(0.35)))
            }
            let path = Path(rect.insetBy(dx: lineWidth / 2, dy: lineWidth / 2))
            context.stroke(path, with: .color(color), style: StrokeStyle(lineWidth: lineWidth, lineCap: .round, dash: dash))

        case .ellipse:
            if let fillColor {
                context.fill(Path(ellipseIn: rect), with: .color(fillColor.opacity(0.35)))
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
            // 字号 = lineWidth×5（导出同公式）；fillColor = 色块+白字，否则纯色字；
            // stroked = 8 向偏移描边（近似 NSAttributedString 外描边）
            let fontSize = max(11, annotation.lineWidth * 5 * (canvasSize.width / shot.image.size.width))
            let pad: CGFloat = 7
            if let fillColor {
                let box = Path(roundedRect: rect, cornerRadius: 5)
                context.fill(box, with: .color(fillColor.opacity(0.92)))
            }
            let textColor: Color = fillColor != nil ? .white : color
            let resolved = context.resolve(
                Text(text)
                    .font(.system(size: fontSize, weight: .bold))
                    .foregroundColor(textColor)
            )
            // 宽裕 proposal：仅在文字自身含 \n 处换行（多行）
            let textSize = resolved.measure(in: CGSize(width: 10_000, height: 10_000))
            let center = CGPoint(x: rect.minX + pad + textSize.width / 2, y: rect.minY + pad + textSize.height / 2)
            if annotation.stroked {
                let strokeColor: Color = fillColor != nil ? .black : .white
                let strokeText = context.resolve(
                    Text(text)
                        .font(.system(size: fontSize, weight: .bold))
                        .foregroundColor(strokeColor)
                )
                for (dx, dy) in [(-1.0, 0.0), (1.0, 0.0), (0.0, -1.0), (0.0, 1.0), (-1.0, -1.0), (1.0, -1.0), (-1.0, 1.0), (1.0, 1.0)] {
                    context.draw(
                        strokeText,
                        at: CGPoint(x: center.x + dx * 1.2, y: center.y + dy * 1.2)
                    )
                }
            }
            context.draw(resolved, at: center)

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

    // MARK: - 工具条（截图下方，纯图标 + 悬停提示，整体靠右；样式走上拉面板）

    private var toolbar: some View {
        HStack(spacing: DS.Space.s2) {
                // 标注工具组（无默认选中；再次点击已选中工具取消；
                // 选中工具/对应类型标注时，按钮右侧出现 ▸ 级联设置入口）
                toolGroup {
                    ForEach(AnnotationViewModel.Tool.allCases, id: \.rawValue) { tool in
                        HStack(spacing: 0) {
                            toolButton(tool)
                            if propertyContextTool == tool, tool != .mosaic, tool != .blur {
                                toolStyleChevron(for: tool)
                            }
                        }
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

            // 动作组（纯图标，悬停提示见底部提示条）
            toolGroup {
                toolbarIcon("doc.on.doc", help: "复制到剪贴板 (⌘↩) · 双击画布同样复制", tint: .accentColor) {
                    copyAction()
                }
                toolbarIcon("square.and.arrow.down", help: "保存为 PNG (⌘S)") {
                    saveAction()
                }
                toolbarIcon("pin", help: "直接钉在屏幕上置顶显示 (⌘P)") {
                    pinAction()
                }
                toolbarIcon("text.viewfinder", help: "识别截图中的文字", disabled: ocrRunning) {
                    ocrAction()
                }
                toolbarIcon("xmark", help: "放弃本次截图 (Esc)", tint: .red) { onDismiss() }
            }
        }
        .padding(.horizontal, DS.Space.s2)
        .padding(.vertical, 4)
        .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: DS.Radius.card, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: DS.Radius.card, style: .continuous)
                .strokeBorder(DS.hairline, lineWidth: 1)
        }
        .shadow(color: DS.floatShadow.color, radius: DS.floatShadow.radius, y: DS.floatShadow.y)
        // 浮岛：背景只包住内容本身，外层 HStack 负责靠右（不横跨窗口全宽）
        .frame(maxWidth: .infinity, alignment: .trailing)
        .padding(.trailing, DS.Space.s2)
        .padding(.bottom, 2)
    }

    private func isColorSelected(_ paletteColor: NSColor) -> Bool {
        Color(nsColor: viewModel.effectiveColor) == Color(nsColor: paletteColor)
    }

    /// 样式提示前缀：作用于选中标注 / 作用于新标注
    private func styleTargetHint(_ text: String) -> String {
        viewModel.selectedAnnotation != nil ? "选中标注 · \(text)" : text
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
        let numberColor = Color(nsColor: viewModel.style(for: .number).color)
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
                        .background(Circle().fill(isSelected ? Color.white : numberColor))
                        .foregroundStyle(isSelected ? numberColor : .white)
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

    // MARK: - 文本输入浮层（多行：Enter 换行，⌘Enter/点击别处确认，Esc 取消）

    private func textEntryField(text: String, position: CGPoint, geometrySize: CGSize) -> some View {
        let fontSize = max(13, viewModel.effectiveLineWidth * 5)
        let fillColor = viewModel.effectiveFillColor
        return TextEditor(text: $textInput ?? "")
            .font(.system(size: fontSize, weight: .bold))
            .foregroundStyle(fillColor != nil ? .white : Color(nsColor: viewModel.effectiveColor))
            .scrollContentBackground(.hidden)
            .frame(width: 220, height: fontSize + 34)
            .fixedSize(horizontal: false, vertical: true)
            .padding(.horizontal, 4)
            .padding(.vertical, 2)
            .background(
                RoundedRectangle(cornerRadius: 5)
                    .fill(
                        fillColor != nil
                            ? Color(nsColor: fillColor!).opacity(0.92)
                            : Color.black.opacity(0.25)
                    )
            )
            .overlay {
                RoundedRectangle(cornerRadius: 5)
                    .strokeBorder(Color.accentColor.opacity(0.8), lineWidth: 1.5)
            }
            .focused($textFocused)
            .position(
                x: min(max(110, position.x * geometrySize.width), geometrySize.width - 110),
                y: min(position.y * geometrySize.height, geometrySize.height - (fontSize + 34) / 2)
            )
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

    /// 导出圆角（设置项，未设置时默认 16，0 = 关闭）
    private var exportCornerRadius: CGFloat {
        if let stored = UserDefaults.standard.object(forKey: "screenshot.cornerRadius") as? Double {
            return CGFloat(stored)
        }
        return 16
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

// MARK: - 工具设置级联菜单（NSMenu 原生：项内示例图 + 子级悬停展开）

/// 菜单项动作闭包盒子（放 representedObject，被 NSMenuItem 强持有；
/// NSMenuItem.target 不会持有对象，直接挂临时 target 会悬垂失效）
final class MenuHandlerBox: NSObject {
    let handler: () -> Void

    init(_ handler: @escaping () -> Void) {
        self.handler = handler
    }
}

/// 共享菜单动作路由
final class MenuActionRouter: NSObject {
    static let shared = MenuActionRouter()

    @objc func invoke(_ sender: NSMenuItem) {
        (sender.representedObject as? MenuHandlerBox)?.handler()
    }
}

/// 菜单项示例图（NSImage 绘制：色块 / 点划线 / 粗细条）
enum MenuExampleImages {
    /// 颜色色块
    static func swatch(_ color: NSColor) -> NSImage {
        let size = NSSize(width: 22, height: 13)
        let image = NSImage(size: size)
        image.lockFocus()
        let border = NSBezierPath(roundedRect: NSRect(origin: .zero, size: size).insetBy(dx: 0.5, dy: 0.5), xRadius: 3, yRadius: 3)
        NSColor.labelColor.withAlphaComponent(0.25).setStroke()
        border.stroke()
        let fill = NSBezierPath(roundedRect: NSRect(origin: .zero, size: size).insetBy(dx: 1.8, dy: 1.8), xRadius: 2, yRadius: 2)
        color.setFill()
        fill.fill()
        image.unlockFocus()
        return image
    }

    /// 线条样式示意（按样式画点/划，labelColor 随明暗外观）
    static func line(_ style: LineStyle) -> NSImage {
        let size = NSSize(width: 46, height: 12)
        let image = NSImage(size: size)
        image.lockFocus()
        let path = NSBezierPath()
        path.move(to: NSPoint(x: 3, y: 6))
        path.line(to: NSPoint(x: size.width - 3, y: 6))
        let width: CGFloat = style == .solid ? 2.5 : 2
        path.lineWidth = width
        path.lineCapStyle = .round
        var dash = style.dash(for: width)
        if !dash.isEmpty {
            path.setLineDash(&dash, count: dash.count, phase: 0)
        }
        NSColor.labelColor.setStroke()
        path.stroke()
        image.unlockFocus()
        return image
    }

    /// 粗细示意条
    static func weight(_ weight: CGFloat) -> NSImage {
        let size = NSSize(width: 34, height: 15)
        let image = NSImage(size: size)
        image.lockFocus()
        let h = min(weight, size.height - 3)
        let rect = NSRect(x: 2, y: size.height / 2 - h / 2, width: size.width - 4, height: h)
        let path = NSBezierPath(roundedRect: rect, xRadius: h / 2, yRadius: h / 2)
        NSColor.labelColor.withAlphaComponent(0.8).setFill()
        path.fill()
        image.unlockFocus()
        return image
    }
}

/// 极小实心三角按钮：鼠标移上去直接弹出菜单（无需点击）
final class ToolChevronButton: NSView {
    var menuProvider: () -> NSMenu = { NSMenu() }
    var onHoverChange: (Bool) -> Void = { _ in }
    private var trackingArea: NSTrackingArea?
    private var menuIsUp = false
    private var isHovering = false

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let trackingArea {
            removeTrackingArea(trackingArea)
        }
        let area = NSTrackingArea(
            rect: bounds,
            options: [.mouseEnteredAndExited, .activeAlways],
            owner: self,
            userInfo: nil
        )
        addTrackingArea(area)
        trackingArea = area
    }

    override func mouseEntered(with event: NSEvent) {
        onHoverChange(true)
        guard !menuIsUp, bounds.width > 0 else { return }
        isHovering = true
        // 异步弹出：tracking 回调里同步启动菜单事件追踪会话
        // 会与 tracking area 相互干扰（子级悬停展开失效）
        DispatchQueue.main.async { [weak self] in
            guard let self, self.isHovering, !self.menuIsUp else { return }
            self.menuIsUp = true
            // 实测：hover 启动的 popUp(positioning:) 会话子菜单不展开
            // （一级高亮跟随正常，submenu 悬停展开失效）；
            // 改走系统右键菜单路径 popUpContextMenu，子级展开由系统保证，
            // 菜单出现在光标（三角）下方
            let menu = self.menuProvider()
            let location = NSEvent.mouseLocation
            let event = NSEvent.mouseEvent(
                with: .rightMouseDown,
                location: location,
                modifierFlags: [],
                timestamp: ProcessInfo.processInfo.systemUptime,
                windowNumber: self.window?.windowNumber ?? 0,
                context: nil,
                eventNumber: 0,
                clickCount: 1,
                pressure: 0
            )
            if let event {
                NSMenu.popUpContextMenu(menu, with: event, for: self)
            } else {
                menu.popUp(positioning: nil, at: NSPoint(x: 0, y: self.bounds.height), in: self)
            }
            self.menuIsUp = false
        }
    }

    override func mouseExited(with event: NSEvent) {
        isHovering = false
        onHoverChange(false)
    }

    override func draw(_ dirtyRect: NSRect) {
        // 极小实心三角（约 5×7pt，垂直居中）
        let cx = bounds.midX
        let cy = bounds.midY
        let path = NSBezierPath()
        path.move(to: NSPoint(x: cx - 2.5, y: cy - 3.5))
        path.line(to: NSPoint(x: cx - 2.5, y: cy + 3.5))
        path.line(to: NSPoint(x: cx + 3.5, y: cy))
        path.close()
        NSColor.labelColor.withAlphaComponent(0.55).setFill()
        path.fill()
    }
}

/// SwiftUI 包装
struct ToolChevronMenu: NSViewRepresentable {
    let makeMenu: () -> NSMenu
    let onHover: (Bool) -> Void

    func makeNSView(context: Context) -> ToolChevronButton {
        let view = ToolChevronButton()
        view.onHoverChange = onHover
        view.menuProvider = makeMenu
        return view
    }

    func updateNSView(_ nsView: ToolChevronButton, context: Context) {
        // 闭包捕获最新视图状态（tool/选中态在弹出瞬间取值）
        nsView.menuProvider = makeMenu
        nsView.onHoverChange = onHover
    }
}
