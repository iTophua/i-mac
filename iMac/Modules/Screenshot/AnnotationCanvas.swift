import AppKit
import SwiftUI

// MARK: - 步骤4 标注层：渲染 + 选中态交互（画布上的标注绘制/手柄/删除）
//
// 主体见 ScreenshotEditorView.swift；标注数据模型见 AnnotationModels.swift。

extension ScreenshotEditorView {
    /// 标注层：全部标注 + 拖拽中的草稿 + 选中/hover 包围框
    func annotationLayer(geometry: GeometryProxy) -> some View {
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
                // 选中框 = 截图模块色（深色面孔的亮品红：落在任意深浅的画面上
                // 都读得出来），与选区边框 / 工具栏同源
                context.stroke(
                    Path(rect),
                    with: .color(ModuleIdentity.screenshot.dark.halo),
                    style: StrokeStyle(lineWidth: 1.5, dash: [5, 3])
                )
            }
            // hover 标注的浅色提示框（无工具态，未选中的）
            if let hoverID = hoverAnnotationID,
               hoverID != viewModel.selectedID,
               let hovered = viewModel.annotations.first(where: { $0.id == hoverID }) {
                let rect = CGRect(
                    x: hovered.rect.minX * size.width - 2,
                    y: hovered.rect.minY * size.height - 2,
                    width: hovered.rect.width * size.width + 4,
                    height: hovered.rect.height * size.height + 4
                )
                // 悬停提示框走「黑晕白芯」（DiagonalCursor 同款画法）：先描
                // 一条较粗的深色实底虚线，再叠白色细虚线。此前只有纯白
                // 1.2pt 虚线、没有深色垫底，在白色网页/文档截图上完全看不见
                //（选中框是 accentColor、手柄是白底彩边+黑描边，唯独 hover
                // 漏了对比度）
                let hoverPath = Path(rect)
                let hoverDash: [CGFloat] = [4, 3]
                context.stroke(
                    hoverPath,
                    with: .color(.black.opacity(0.55)),
                    style: StrokeStyle(lineWidth: 3, dash: hoverDash)
                )
                context.stroke(
                    hoverPath,
                    with: .color(.white.opacity(0.95)),
                    style: StrokeStyle(lineWidth: 1.2, dash: hoverDash)
                )
            }
        }
        .allowsHitTesting(false)
    }

    /// 选中标注的浮动删除按钮（选中框右上角，clamp 在画布内）
    func deleteHandle(for rect: CGRect, geometrySize: CGSize) -> some View {
        Button {
            viewModel.deleteSelected()
        } label: {
            Image(systemName: "xmark")
                .font(.system(size: 9, weight: .bold))
                .foregroundStyle(.white)
                .frame(width: 18, height: 18)
                .background(Circle().fill(.red.opacity(0.9)))
                .overlay {
                    Circle().strokeBorder(.white.opacity(0.6), lineWidth: 0.5)
                }
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .help("删除此标注（⌫）")
        .position(
            x: min(max(rect.maxX * geometrySize.width + 2, 12), geometrySize.width - 4),
            y: min(max(rect.minY * geometrySize.height - 12, 12), geometrySize.height - 4)
        )
        .zIndex(6)
    }

    /// 选中标注的尺寸手柄：4 角 + 4 边中点（⇧ 拖角等比）。
    /// 边中点先加、四角后加——ZStack 后者在上：小标注上中点手柄热区
    /// 与角重叠时，角优先（角的斜向光标/拉伸语义更具体，不能被遮）
    func resizeHandles(for rect: CGRect, geometrySize: CGSize) -> some View {
        ZStack {
            resizeHandle(
                at: CGPoint(x: rect.midX * geometrySize.width, y: rect.minY * geometrySize.height),
                horizontal: .none, vertical: .top, geometrySize: geometrySize
            )
            resizeHandle(
                at: CGPoint(x: rect.midX * geometrySize.width, y: rect.maxY * geometrySize.height),
                horizontal: .none, vertical: .bottom, geometrySize: geometrySize
            )
            resizeHandle(
                at: CGPoint(x: rect.minX * geometrySize.width, y: rect.midY * geometrySize.height),
                horizontal: .leading, vertical: .none, geometrySize: geometrySize
            )
            resizeHandle(
                at: CGPoint(x: rect.maxX * geometrySize.width, y: rect.midY * geometrySize.height),
                horizontal: .trailing, vertical: .none, geometrySize: geometrySize
            )
            resizeHandle(
                at: CGPoint(x: rect.minX * geometrySize.width, y: rect.minY * geometrySize.height),
                horizontal: .leading, vertical: .top, geometrySize: geometrySize
            )
            resizeHandle(
                at: CGPoint(x: rect.maxX * geometrySize.width, y: rect.minY * geometrySize.height),
                horizontal: .trailing, vertical: .top, geometrySize: geometrySize
            )
            resizeHandle(
                at: CGPoint(x: rect.minX * geometrySize.width, y: rect.maxY * geometrySize.height),
                horizontal: .leading, vertical: .bottom, geometrySize: geometrySize
            )
            resizeHandle(
                at: CGPoint(x: rect.maxX * geometrySize.width, y: rect.maxY * geometrySize.height),
                horizontal: .trailing, vertical: .bottom, geometrySize: geometrySize
            )
        }
        .zIndex(7)
    }

    /// 单个尺寸手柄（白底蓝边小方块，热区外扩；hover 光标与拖动方向一致）
    private func resizeHandle(
        at point: CGPoint,
        horizontal: AnnotationViewModel.ResizeAxisH,
        vertical: AnnotationViewModel.ResizeAxisV,
        geometrySize: CGSize
    ) -> some View {
        RoundedRectangle(cornerRadius: 2)
            .fill(Color.white)
            .frame(width: 9, height: 9)
            .overlay {
                RoundedRectangle(cornerRadius: 2)
                    .strokeBorder(Color.accentColor, lineWidth: 1.5)
            }
            .padding(4) // 热区外扩
            .contentShape(Rectangle())
            .position(point)
            // 光标不在手柄视图上算（相邻手柄 17pt 方形热区在小标注上
            // 互相重叠、谁在上层谁说了算——角/中点来回打架）：统一由
            // 编辑器的边框环带按指针几何位置算轴向；手柄只管拖拽
            .gesture(
                DragGesture(minimumDistance: 1)
                    .onChanged { value in
                        // 首次回调快照原 rect（锚 = original 的对边/对角）
                        if resizeOriginal == nil, let selected = viewModel.selectedAnnotation {
                            resizeOriginal = selected.rect
                        }
                        guard let original = resizeOriginal else { return }
                        viewModel.resizeSelected(
                            to: normalize(value.location, in: geometrySize),
                            from: original,
                            horizontal: horizontal,
                            vertical: vertical
                        )
                    }
                    .onEnded { _ in
                        resizeOriginal = nil
                    }
            )
    }

    // MARK: - 标注绘制（预览与导出共用同一套几何公式）

    private func draw(_ annotation: Annotation, in context: inout GraphicsContext, canvasSize: CGSize) {
        let rect = CGRect(
            x: annotation.rect.origin.x * canvasSize.width,
            y: annotation.rect.origin.y * canvasSize.height,
            width: annotation.rect.width * canvasSize.width,
            height: annotation.rect.height * canvasSize.height
        )
        let color = Color(nsColor: annotation.color)
        let fillColor = annotation.fillColor.map { Color(nsColor: $0) }
        // 线宽/字号与导出同公式、同单位（点）。导出上下文的用户空间是点（实测
        // CTM 缩放 = 像素/点），此前预览把线宽、字号除以「像素/点」——Retina 屏上
        // 画布里的线只有导出的一半粗，文字提交后缩成一半大，序号圆点比命中框小
        let lineWidth = max(2, annotation.lineWidth)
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
            // C1 三种箭头样式：单线 / 双头 / 粗旗（banner：尾部加粗渐缩实心体）
            let endpoints = annotation.lineEndpoints
            let head = CGPoint(x: endpoints.head.x * canvasSize.width, y: endpoints.head.y * canvasSize.height)
            let tail = CGPoint(x: endpoints.tail.x * canvasSize.width, y: endpoints.tail.y * canvasSize.height)
            switch annotation.arrowStyle {
            case .single:
                var path = Path()
                path.move(to: tail)
                path.addLine(to: head)
                context.stroke(path, with: .color(color), style: StrokeStyle(lineWidth: lineWidth, lineCap: .round, dash: dash))
                drawPreviewArrowHead(&context, head: head, tail: tail, color: color, width: lineWidth)
            case .double:
                var path = Path()
                path.move(to: tail)
                path.addLine(to: head)
                context.stroke(path, with: .color(color), style: StrokeStyle(lineWidth: lineWidth, lineCap: .round, dash: dash))
                drawPreviewArrowHead(&context, head: head, tail: tail, color: color, width: lineWidth)
                drawPreviewArrowHead(&context, head: tail, tail: head, color: color, width: lineWidth)
            case .banner:
                // 实心旗形：尾端宽 lineWidth×2.8，向头部渐缩至尖
                let angle = atan2(head.y - tail.y, head.x - tail.x)
                let tailWidth = max(lineWidth * 2.8, 6)
                let perp = angle + .pi / 2
                var path = Path()
                path.move(to: CGPoint(x: tail.x + tailWidth / 2 * cos(perp), y: tail.y + tailWidth / 2 * sin(perp)))
                path.addLine(to: head)
                path.addLine(to: CGPoint(x: tail.x - tailWidth / 2 * cos(perp), y: tail.y - tailWidth / 2 * sin(perp)))
                path.closeSubpath()
                context.fill(path, with: .color(color))
            }

        case .line:
            let endpoints = annotation.lineEndpoints
            var path = Path()
            path.move(to: CGPoint(x: endpoints.tail.x * canvasSize.width, y: endpoints.tail.y * canvasSize.height))
            path.addLine(to: CGPoint(x: endpoints.head.x * canvasSize.width, y: endpoints.head.y * canvasSize.height))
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
            // stroked = 8 向偏移描边；C2 富样式（粗/斜/下划线/删除线）。
            // 多行按 \n 逐行绘制以支持左/中/右对齐（与导出 paragraph 对齐一致）
            let fontSize = max(13, annotation.lineWidth * 5)
            let pad: CGFloat = 7
            if let fillColor {
                let box = Path(roundedRect: rect, cornerRadius: 5)
                context.fill(box, with: .color(fillColor.opacity(0.92)))
            }
            let textColor: Color = fillColor != nil ? .white : color
            let lines = text.components(separatedBy: "\n")
            let lineSum = lines.reduce(0) { $0 + context.resolve(styledText($1, annotation: annotation, color: textColor, fontSize: fontSize)).measure(in: CGSize(width: 10_000, height: 10_000)).height }
            let lineHeight = lines.isEmpty ? fontSize : lineSum / CGFloat(lines.count)
            let totalHeight = lineHeight * CGFloat(lines.count)
            let available = max(rect.width - pad * 2, 0)
            var yOffset = rect.minY + pad
            for line in lines {
                let resolved = context.resolve(styledText(line, annotation: annotation, color: textColor, fontSize: fontSize))
                let size = resolved.measure(in: CGSize(width: 10_000, height: 10_000))
                let x: CGFloat
                switch annotation.textAlign {
                case .leading: x = rect.minX + pad + size.width / 2
                case .center: x = rect.minX + pad + (available - size.width) / 2 + size.width / 2
                case .trailing: x = rect.minX + pad + available - size.width / 2
                }
                if annotation.stroked {
                    let strokeColor: Color = fillColor != nil ? .black : .white
                    let strokeText = context.resolve(styledText(line, annotation: annotation, color: strokeColor, fontSize: fontSize))
                    for (dx, dy) in [(-1.0, 0.0), (1.0, 0.0), (0.0, -1.0), (0.0, 1.0), (-1.0, -1.0), (1.0, -1.0), (-1.0, 1.0), (1.0, 1.0)] {
                        context.draw(
                            strokeText,
                            at: CGPoint(x: x + dx * 1.2, y: yOffset + lineHeight / 2 + dy * 1.2)
                        )
                    }
                }
                context.draw(resolved, at: CGPoint(x: x, y: yOffset + lineHeight / 2))
                yOffset += lineHeight
            }


        case .mosaic, .blur:
            if let tile = effectTile(for: annotation) {
                context.draw(Image(nsImage: tile), in: rect)
            } else {
                context.fill(Path(rect), with: .color(.gray.opacity(0.5)))
            }

        case .number(let number):
            let diameter = max(22, lineWidth * 7)
            // 锚点 = rect 中心（addNumber 放的框以点击点为中心）
            let center = CGPoint(x: rect.midX, y: rect.midY)
            let circle = CGRect(
                x: center.x - diameter / 2,
                y: center.y - diameter / 2,
                width: diameter,
                height: diameter
            )
            context.fill(Path(ellipseIn: circle), with: .color(color))
            context.draw(
                Text(annotation.numberStyle.format(number))
                    .font(.system(size: diameter * 0.55, weight: .bold)) // 与导出同比例
                    .foregroundColor(.white),
                at: CGPoint(x: circle.midX, y: circle.midY)
            )

        case .spotlight:
            // C4 聚光灯：标注区域外压暗（evenodd 挖洞），强度 = 粗细映射 0.25–0.7
            let strength = min(0.7, 0.25 + Double(max(0, annotation.lineWidth - 2)) * 0.045)
            var path = Path(CGRect(origin: .zero, size: canvasSize))
            path.addRect(rect)
            context.fill(
                path,
                with: .color(.black.opacity(strength)),
                style: FillStyle(eoFill: true)
            )

        case .stamp(let emoji):
            // C5 Emoji 戳：字号 = lineWidth × 8，锚点 = rect 中心（原色渲染）
            let fontSize = max(20, annotation.lineWidth * 8)
            context.draw(
                Text(emoji).font(.system(size: fontSize)),
                at: CGPoint(x: rect.midX, y: rect.midY)
            )
        }
    }

    /// C2 富样式文字（预览端；Text 链式 trait 修饰。对齐由 draw 循环逐行
    /// 定位实现——multilineTextAlignment 返回 some View 无法进 Canvas resolve）
    private func styledText(_ text: String, annotation: Annotation, color: Color, fontSize: CGFloat) -> Text {
        var t = Text(text)
            .font(.system(size: fontSize, weight: annotation.textBold ? .bold : .regular))
            .foregroundColor(color)
        if annotation.textItalic { t = t.italic() }
        if annotation.textUnderline { t = t.underline() }
        if annotation.textStrikethrough { t = t.strikethrough() }
        return t
    }

    private func drawPreviewArrowHead(
        _ context: inout GraphicsContext,
        head: CGPoint,
        tail: CGPoint,
        color: Color,
        width: CGFloat
    ) {
        let angle = atan2(head.y - tail.y, head.x - tail.x)
        let length = max(12, width * 4) // 与导出同公式
        var path = Path()
        path.move(to: head)
        path.addLine(to: CGPoint(x: head.x - length * cos(angle - .pi / 6), y: head.y - length * sin(angle - .pi / 6)))
        path.addLine(to: CGPoint(x: head.x - length * cos(angle + .pi / 6), y: head.y - length * sin(angle + .pi / 6)))
        path.closeSubpath()
        context.fill(path, with: .color(color))
    }

    /// 马赛克/模糊瓦片：裁剪原图区域 → 与导出同一套 ImageEffects，所见即所得
    /// 强度 = lineWidth（面板可调），缓存键含强度。
    /// 键 = **内容区域**（冻结帧像素坐标）而非 regionRect：区域平移时标注
    /// 按内容锚定迁移，覆盖的屏幕像素不变 → 瓦片也不变；旧键含 regionRect
    /// 导致平移每步都失效重算像素完全相同的瓦片（拖区域带大马赛克必卡）
    private func effectTile(for annotation: Annotation) -> NSImage? {
        guard let cgImage = frozenCGCache.image(for: frozenImage) else { return nil }
        // 标注像素区域 = region 左上偏移 + 标注归一化 × region 尺寸，再按像素比换算
        // （CG 裁剪坐标原点在图像左上。旧实现把归一化分数直接乘像素比，
        // 且 y 用 (1-…) 翻转，裁出区域完全错位）
        let scaleX = CGFloat(cgImage.width) / max(frozenFrame.width, 1)
        let scaleY = CGFloat(cgImage.height) / max(frozenFrame.height, 1)
        let cropRect = CGRect(
            x: ((regionRect.minX - frozenFrame.minX) + annotation.rect.minX * regionRect.width) * scaleX,
            y: ((regionRect.minY - frozenFrame.minY) + annotation.rect.minY * regionRect.height) * scaleY,
            width: max(1, annotation.rect.width * regionRect.width * scaleX),
            height: max(1, annotation.rect.height * regionRect.height * scaleY)
        ).integral
        let kindKey = annotation.kind == .mosaic ? "m" : "b"
        let key = "\(kindKey)|\(cropRect)|\(annotation.lineWidth)"
        if let cached = effectCache.image(key: key) {
            return cached
        }
        guard let cropped = cgImage.cropping(to: cropRect) else { return nil }
        let processed = annotation.kind == .mosaic
            ? ImageEffects.pixelated(cropped, factor: max(3, annotation.lineWidth))
            : ImageEffects.blurred(cropped, radius: max(3, annotation.lineWidth))
        guard let processed else { return nil }
        let tile = NSImage(
            cgImage: processed,
            size: CGSize(
                width: annotation.rect.width * regionRect.width,
                height: annotation.rect.height * regionRect.height
            )
        )
        // 拖拽中的草稿不入缓存：每一帧的裁剪区都不同，整块高分辨率瓦片会把
        // 缓存撑到几百 MB 后才被「超 400 条全清」连已提交的一起清掉
        if viewModel.draftAnnotation?.id != annotation.id {
            effectCache.store(image: tile, key: key)
        }
        return tile
    }
}

/// 冻结帧的 CGImage 换算缓存盒（引用类型，见 EffectTileCache 同款理由：
/// Canvas 渲染闭包内懒填充，不触碰 SwiftUI state）。编辑器会话内
/// frozenImage 不变，整场只换算一次；效果瓦片裁剪共用。仅主线程访问
final class FrozenCGCache {
    private var cached: CGImage?

    func image(for nsImage: NSImage) -> CGImage? {
        if let cached { return cached }
        let cg = nsImage.cgImage(forProposedRect: nil, context: nil, hints: nil)
        cached = cg
        return cg
    }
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

    /// 截图区域重裁剪后底图变化：全部瓦片失效
    func removeAll() {
        storage.removeAll()
    }
}
