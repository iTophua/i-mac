import AppKit
import SwiftUI

/// 截图编辑器：原选区位置的无边框窗口，图片 + 标注画布 + 即时工具条。
struct ScreenshotEditorView: View {
    let shot: SelectionController.CapturedShot
    let onDismiss: () -> Void
    let onPin: (NSImage) -> Void

    @ObservedObject private var viewModel = AnnotationViewModel()
    @State private var textInput: String?
    @State private var textInputPosition: CGPoint?
    @State private var ocrRunning = false
    @State private var ocrResult: String?
    @State private var mosaicCache: [UUID: NSImage] = [:]

    var body: some View {
        ZStack(alignment: .bottom) {
            editorCanvas

            toolbar
                .padding(.bottom, 12)

            if let textInput, let position = textInputPosition {
                textEntryField(text: textInput, position: position)
            }

            if ocrRunning || ocrResult != nil {
                ocrOverlay
            }
        }
        .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 4))
        .onKeyPress(.escape) {
            if textInput != nil {
                textInput = nil
            } else {
                onDismiss()
            }
            return .handled
        }
        .onKeyPress(phases: .down) { press in
            if press.key == .return, press.modifiers.contains(.command) {
                copyAction()
                return .handled
            }
            return .ignored
        }
    }

    // MARK: - 画布（图片 + 标注）

    private var editorCanvas: some View {
        GeometryReader { geometry in
            ZStack {
                Image(nsImage: shot.image)
                    .resizable()
                    .frame(maxWidth: .infinity, maxHeight: .infinity)

                annotationLayer(geometry: geometry)
            }
            .clipped()
            .contentShape(Rectangle())
            .gesture(
                DragGesture(minimumDistance: 1)
                    .onChanged { value in
                        guard textInput == nil else { return }
                        let start = normalize(value.startLocation, in: geometry.size)
                        let current = normalize(value.location, in: geometry.size)
                        if viewModel.draftStart == nil {
                            viewModel.beginDraft(at: start)
                        }
                        viewModel.updateDraft(to: current)
                    }
                    .onEnded { _ in
                        if viewModel.currentTool == .text {
                            textInputPosition = viewModel.draftStart
                            textInput = ""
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
            }
        }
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

        switch annotation.kind {
        case .rectangle:
            let path = Path(rect.insetBy(dx: lineWidth / 2, dy: lineWidth / 2))
            context.fill(path, with: .color(color.opacity(0.12)))
            context.stroke(path, with: .color(color), lineWidth: lineWidth)

        case .ellipse:
            let path = Path(ellipseIn: rect)
            context.fill(path, with: .color(color.opacity(0.12)))
            context.stroke(path, with: .color(color), lineWidth: lineWidth)

        case .arrow:
            var path = Path()
            path.move(to: CGPoint(x: rect.minX, y: rect.minY))
            path.addLine(to: CGPoint(x: rect.maxX, y: rect.maxY))
            context.stroke(path, with: .color(color), style: StrokeStyle(lineWidth: lineWidth, lineCap: .round))
            drawPreviewArrowHead(&context, head: CGPoint(x: rect.maxX, y: rect.maxY),
                                 tail: CGPoint(x: rect.minX, y: rect.minY), color: color, width: lineWidth)

        case .pen(let points):
            var path = Path()
            guard let first = points.first else { break }
            path.move(to: denormalize(first, canvasSize))
            for point in points.dropFirst() {
                path.addLine(to: denormalize(point, canvasSize))
            }
            context.stroke(path, with: .color(color), style: StrokeStyle(lineWidth: lineWidth, lineCap: .round, lineJoin: .round))

        case .text(let text):
            let fontSize = max(12, annotation.lineWidth * 6 * (canvasSize.width / shot.image.size.width))
            context.draw(
                Text(text)
                    .font(.system(size: fontSize, weight: .bold))
                    .foregroundColor(.black),
                at: CGPoint(x: rect.minX, y: rect.minY + fontSize)
            )

        case .mosaic:
            if let tile = mosaicTile(for: annotation, canvasSize: canvasSize) {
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

    /// 马赛克预览瓦片（小图缓存）
    private func mosaicTile(for annotation: Annotation, canvasSize: CGSize) -> NSImage? {
        if let cached = mosaicCache[annotation.id] {
            return cached
        }
        guard let cgImage = shot.image.cgImage(forProposedRect: nil, context: nil, hints: nil) else { return nil }
        let pixelWidth = CGFloat(cgImage.width)
        let pixelHeight = CGFloat(cgImage.height)
        let x = annotation.rect.minX * pixelWidth
        let y = (1 - annotation.rect.maxY) * pixelHeight
        let width = max(1, annotation.rect.width * pixelWidth)
        let height = max(1, annotation.rect.height * pixelHeight)
        let cropRect = CGRect(x: x, y: y, width: width, height: height)
        guard let cropped = cgImage.cropping(to: cropRect.integral) else { return nil }
        let smallWidth = max(1, width / 12)
        let smallHeight = max(1, height / 12)
        let small = NSImage(cgImage: cropped, size: NSSize(width: smallWidth, height: smallHeight))
        mosaicCache[annotation.id] = small
        return small
    }

    // MARK: - 工具条

    private var toolbar: some View {
        HStack(spacing: DS.Space.s2) {
            // 标注工具组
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
                ColorPicker("", selection: Binding(
                    get: { Color(nsColor: viewModel.color) },
                    set: { viewModel.color = NSColor($0) }
                ))
                .labelsHidden()
                .frame(width: 22)

                Slider(value: $viewModel.lineWidth, in: 2...12)
                    .frame(width: 64)
                    .help("粗细")
            }

            groupDivider

            // 动作组
            toolGroup {
                Button {
                    copyAction()
                } label: {
                    Label("复制", systemImage: "doc.on.doc")
                        .font(.caption.weight(.medium))
                        .foregroundStyle(.white)
                        .padding(.horizontal, DS.Space.s2)
                        .padding(.vertical, 4)
                        .background(Capsule().fill(Color.accentColor))
                }
                .buttonStyle(.plain)
                .help("⌘↩")

                toolbarIcon("square.and.arrow.down", help: "保存") { saveAction() }
                toolbarIcon("pin", help: "贴图") { pinAction() }
                toolbarIcon("text.viewfinder", help: "OCR 识别文字", disabled: ocrRunning) { ocrAction() }
                toolbarIcon("xmark", help: "放弃 (Esc)", tint: .red) { onDismiss() }
            }
        }
        .padding(.horizontal, DS.Space.s3)
        .padding(.vertical, DS.Space.s2)
        .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: DS.Radius.card, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: DS.Radius.card, style: .continuous)
                .strokeBorder(DS.hairline, lineWidth: 1)
        }
        .shadow(color: DS.floatShadow.color, radius: DS.floatShadow.radius, y: DS.floatShadow.y)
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
    }

    private func toolButton(_ tool: AnnotationViewModel.Tool) -> some View {
        let isSelected = viewModel.currentTool == tool
        return Button {
            viewModel.currentTool = tool
        } label: {
            Group {
                if tool == .number {
                    Text("\(viewModel.nextNumber)")
                        .font(.caption.bold())
                        .frame(width: 18, height: 18)
                        .background(Circle().fill(isSelected ? Color.white : Color(nsColor: viewModel.color)))
                        .foregroundStyle(isSelected ? Color(nsColor: viewModel.color) : .white)
                } else {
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
        .help(tool.rawValue)
        .animation(.easeInOut(duration: 0.12), value: viewModel.currentTool)
    }

    // MARK: - 文本输入浮层

    private func textEntryField(text: String, position: CGPoint) -> some View {
        GeometryReader { geometry in
            TextField("输入文字，↩ 确认", text: $textInput ?? "")
                .textFieldStyle(.roundedBorder)
                .frame(width: 160)
                .position(
                    x: min(max(80, position.x * geometry.size.width), geometry.size.width - 80),
                    y: position.y * geometry.size.height
                )
                .onSubmit {
                    if let textInput {
                        viewModel.addText(textInput, at: position)
                    }
                    self.textInput = nil
                    self.textInputPosition = nil
                }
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
        .padding(.bottom, 60)
    }

    // MARK: - 动作实现

    private var finalImage: NSImage {
        AnnotationExporter.render(base: shot.image, annotations: viewModel.annotations)
    }

    private func copyAction() {
        let image = finalImage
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
        if let tiff = image.tiffRepresentation,
           let rep = NSBitmapImageRep(data: tiff),
           let png = rep.representation(using: .png, properties: [:]) {
            try? png.write(to: url)
        }
        onDismiss()
    }

    private func pinAction() {
        onPin(finalImage)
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
