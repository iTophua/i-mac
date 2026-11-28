import AppKit
import CoreGraphics
import Foundation

/// 标注导出：把标注渲染到原图上，生成最终 NSImage。
/// 坐标约定：归一化 (0–1)、原点左上（与预览 Canvas 一致）；
/// AppKit 绘制上下文原点左下，转换时必须翻转 y（否则标注上下镜像错位）。
enum AnnotationExporter {
    /// 渲染最终图。cornerRadius > 0 时对四角做圆角裁剪（PNG 透明角）。
    /// 画布密度由 basePixelSize 决定（调用方直传裁剪产物的原生像素，
    /// 绕开 NSImage.cgImage(forProposedRect:) 的重栅格化陷阱——编辑器
    /// 进程持有 2x 全屏窗口时它会把 1x 图重新栅格化成 2x，全图发虚）。
    static func render(
        base: NSImage,
        annotations: [Annotation],
        cornerRadius: CGFloat = 0,
        basePixelSize: CGSize? = nil
    ) -> NSImage {
        let size = base.size
        let pxSize: CGSize
        if let basePixelSize {
            pxSize = basePixelSize
        } else if let baseCG = base.cgImage(forProposedRect: nil, context: nil, hints: nil) {
            pxSize = CGSize(width: baseCG.width, height: baseCG.height)
        } else {
            return base
        }
        shotLog("导出诊断：px=\(Int(pxSize.width))×\(Int(pxSize.height)) size=\(Int(size.width))×\(Int(size.height))pt → 画布=\(Int(pxSize.width))×\(Int(pxSize.height))px")
        guard let rep = NSBitmapImageRep(
            bitmapDataPlanes: nil,
            pixelsWide: Int(pxSize.width),
            pixelsHigh: Int(pxSize.height),
            bitsPerSample: 8,
            samplesPerPixel: 4,
            hasAlpha: true,
            isPlanar: false,
            colorSpaceName: .calibratedRGB,
            bytesPerRow: 0,
            bitsPerPixel: 0
        ) else { return base }
        rep.size = size
        guard let nsContext = NSGraphicsContext(bitmapImageRep: rep) else { return base }
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = nsContext
        defer {
            nsContext.flushGraphics()
            NSGraphicsContext.restoreGraphicsState()
        }

        let context = nsContext.cgContext

        if cornerRadius > 0 {
            let path = CGPath(
                roundedRect: CGRect(origin: .zero, size: size),
                cornerWidth: cornerRadius,
                cornerHeight: cornerRadius,
                transform: nil
            )
            context.addPath(path)
            context.clip()
        }

        nsContext.imageInterpolation = .high
        base.draw(in: NSRect(origin: .zero, size: size))

        for annotation in annotations {
            // 归一化 rect（左上原点）→ AppKit rect（左下原点）
            let pixelRect = CGRect(
                x: annotation.rect.origin.x * size.width,
                y: (1 - annotation.rect.maxY) * size.height,
                width: annotation.rect.width * size.width,
                height: annotation.rect.height * size.height
            )
            draw(annotation, on: context, base: base, imageSize: size, pixelRect: pixelRect)
        }
        let output = NSImage(size: size)
        output.addRepresentation(rep)
        return output
    }

    private static func draw(
        _ annotation: Annotation,
        on context: CGContext,
        base: NSImage,
        imageSize: CGSize,
        pixelRect: CGRect
    ) {
        let color = annotation.color
        let lineWidth = max(2, annotation.lineWidth)
        // 虚线 dash 与线宽成比例（预览端同公式），跨 Retina 缩放保持一致
        let dashLengths: [CGFloat] = annotation.lineStyle.dash(for: lineWidth)

        switch annotation.kind {
        case .rectangle:
            if let fillColor = annotation.fillColor {
                context.setFillColor(fillColor.withAlphaComponent(0.35).cgColor)
                context.fill(pixelRect)
            }
            let path = CGPath(rect: pixelRect, transform: nil)
            context.setStrokeColor(color.cgColor)
            context.setLineWidth(lineWidth)
            context.setLineCap(.round)
            context.setLineDash(phase: 0, lengths: dashLengths)
            context.addPath(path)
            context.strokePath()
            context.setLineDash(phase: 0, lengths: [])

        case .ellipse:
            if let fillColor = annotation.fillColor {
                context.setFillColor(fillColor.withAlphaComponent(0.35).cgColor)
                context.fillEllipse(in: pixelRect)
            }
            context.setStrokeColor(color.cgColor)
            context.setLineWidth(lineWidth)
            context.setLineCap(.round)
            context.setLineDash(phase: 0, lengths: dashLengths)
            context.strokeEllipse(in: pixelRect)
            context.setLineDash(phase: 0, lengths: [])

        case .arrow:
            // 端点（归一化、左上原点）→ AppKit 坐标（左下原点，y 翻转）
            let endpoints = annotation.lineEndpoints
            let start = CGPoint(x: endpoints.tail.x * imageSize.width, y: (1 - endpoints.tail.y) * imageSize.height)
            let head = CGPoint(x: endpoints.head.x * imageSize.width, y: (1 - endpoints.head.y) * imageSize.height)
            // C1 三种箭头样式：单线 / 双头 / 粗旗
            switch annotation.arrowStyle {
            case .single:
                context.setStrokeColor(color.cgColor)
                context.setLineWidth(lineWidth)
                context.setLineCap(.round)
                context.setLineDash(phase: 0, lengths: dashLengths)
                context.move(to: start)
                context.addLine(to: head)
                context.strokePath()
                context.setLineDash(phase: 0, lengths: [])
                drawArrowHead(context, from: start, to: head, color: color, width: lineWidth)
            case .double:
                context.setStrokeColor(color.cgColor)
                context.setLineWidth(lineWidth)
                context.setLineCap(.round)
                context.setLineDash(phase: 0, lengths: dashLengths)
                context.move(to: start)
                context.addLine(to: head)
                context.strokePath()
                context.setLineDash(phase: 0, lengths: [])
                drawArrowHead(context, from: start, to: head, color: color, width: lineWidth)
                drawArrowHead(context, from: head, to: start, color: color, width: lineWidth)
            case .banner:
                // 实心旗形：尾端宽 lineWidth×2.8 向头部渐缩（预览端同几何）
                let angle = atan2(head.y - start.y, head.x - start.x)
                let tailWidth = max(lineWidth * 2.8, 6)
                let perp = angle + .pi / 2
                context.setFillColor(color.cgColor)
                context.move(to: CGPoint(x: start.x + tailWidth / 2 * cos(perp), y: start.y + tailWidth / 2 * sin(perp)))
                context.addLine(to: head)
                context.addLine(to: CGPoint(x: start.x - tailWidth / 2 * cos(perp), y: start.y - tailWidth / 2 * sin(perp)))
                context.closePath()
                context.fillPath()
            }

        case .line:
            let endpoints = annotation.lineEndpoints
            let start = CGPoint(x: endpoints.tail.x * imageSize.width, y: (1 - endpoints.tail.y) * imageSize.height)
            let end = CGPoint(x: endpoints.head.x * imageSize.width, y: (1 - endpoints.head.y) * imageSize.height)
            context.setStrokeColor(color.cgColor)
            context.setLineWidth(lineWidth)
            context.setLineCap(.round)
            context.setLineDash(phase: 0, lengths: dashLengths)
            context.move(to: start)
            context.addLine(to: end)
            context.strokePath()
            context.setLineDash(phase: 0, lengths: [])

        case .pen(let points):
            guard points.count > 1 else { return }
            context.setStrokeColor(color.cgColor)
            context.setLineWidth(lineWidth)
            context.setLineCap(.round)
            context.setLineJoin(.round)
            context.setLineDash(phase: 0, lengths: dashLengths)
            context.move(to: denormalize(points[0], imageSize))
            for point in points.dropFirst() {
                context.addLine(to: denormalize(point, imageSize))
            }
            context.strokePath()
            context.setLineDash(phase: 0, lengths: [])

        case .text(let text):
            drawText(text, annotation: annotation, on: context, pixelRect: pixelRect)

        case .mosaic, .blur:
            drawEffect(
                on: context,
                base: base,
                imageSize: imageSize,
                pixelRect: pixelRect,
                pixelated: annotation.kind == .mosaic,
                strength: max(3, annotation.lineWidth)
            )

        case .number(let number):
            let diameter = max(22, lineWidth * 7)
            // 锚点 = rect 中心（与预览端一致；pixelRect 已翻转 AppKit 坐标）
            let anchor = CGPoint(x: pixelRect.midX, y: pixelRect.midY)
            let circle = CGRect(
                x: anchor.x - diameter / 2,
                y: anchor.y - diameter / 2,
                width: diameter,
                height: diameter
            )
            context.setFillColor(color.cgColor)
            context.fillEllipse(in: circle)
            let attributes: [NSAttributedString.Key: Any] = [
                .font: NSFont.boldSystemFont(ofSize: diameter * 0.55),
                .foregroundColor: NSColor.white,
            ]
            // C3 序号格式：1 / I / A / a（预览端同公式 format）
            let text = NSAttributedString(string: annotation.numberStyle.format(number), attributes: attributes)
            let textSize = text.size()
            text.draw(
                at: CGPoint(
                    x: circle.midX - textSize.width / 2,
                    y: circle.midY - textSize.height / 2
                )
            )

        case .spotlight:
            // C4 聚光灯：区域外压暗（evenodd：全图 - 洞），强度与预览同映射
            let strength = min(0.7, 0.25 + Double(max(0, annotation.lineWidth - 2)) * 0.045)
            context.saveGState()
            context.setFillColor(NSColor.black.withAlphaComponent(strength).cgColor)
            context.beginPath()
            context.addRect(CGRect(origin: .zero, size: imageSize))
            context.addRect(pixelRect)
            context.drawPath(using: .eoFill)
            context.restoreGState()

        case .stamp(let emoji):
            // C5 Emoji 戳：字号 = lineWidth × 8（与预览/放置尺寸同公式）
            let fontSize = max(20, annotation.lineWidth * 8)
            let attributes: [NSAttributedString.Key: Any] = [
                .font: NSFont.systemFont(ofSize: fontSize),
            ]
            let text = NSAttributedString(string: emoji, attributes: attributes)
            let textSize = text.size()
            text.draw(
                at: CGPoint(
                    x: pixelRect.midX - textSize.width / 2,
                    y: pixelRect.midY - textSize.height / 2
                )
            )
        }
    }

    /// 文字标注：支持多行；fillColor = 色块底+白字，否则纯色字；
    /// stroked = 文字外描边（对比色）。字号 = lineWidth × 5（与预览一致）。
    /// C2 富样式：粗/斜/下划线/删除线 + 三档对齐（NSAttributedString 语义
    /// 与预览端 SwiftUI Text 一致）
    private static func drawText(
        _ text: String,
        annotation: Annotation,
        on context: CGContext,
        pixelRect: CGRect
    ) {
        let pad: CGFloat = 7
        let fontSize = max(13, annotation.lineWidth * 5)
        let font: NSFont = {
            var f = NSFontManager.shared.convert(
                NSFont.systemFont(ofSize: fontSize),
                toHaveTrait: annotation.textBold ? .boldFontMask : []
            )
            if annotation.textItalic {
                f = NSFontManager.shared.convert(f, toHaveTrait: .italicFontMask)
            }
            return f
        }()
        // 对齐：leading/center/trailing → AppKit natural/center/right
        // （RTL 布局 .natural 即跟随内容方向，与预览 leading 语义一致）
        let paragraph = NSMutableParagraphStyle()
        switch annotation.textAlign {
        case .leading: paragraph.alignment = .natural
        case .center: paragraph.alignment = .center
        case .trailing: paragraph.alignment = .right
        }
        var attributes: [NSAttributedString.Key: Any] = [
            .font: font,
            .paragraphStyle: paragraph,
        ]
        if annotation.textUnderline {
            attributes[.underlineStyle] = NSUnderlineStyle.single.rawValue
        }
        if annotation.textStrikethrough {
            attributes[.strikethroughStyle] = NSUnderlineStyle.single.rawValue
        }
        if annotation.fillColor != nil {
            attributes[.foregroundColor] = NSColor.white
            if annotation.stroked {
                attributes[.strokeWidth] = -3.0
                attributes[.strokeColor] = NSColor.black
            }
        } else {
            attributes[.foregroundColor] = annotation.color
            if annotation.stroked {
                attributes[.strokeWidth] = -3.0
                attributes[.strokeColor] = NSColor.white
            }
        }
        let attributed = NSAttributedString(string: text, attributes: attributes)

        if let fillColor = annotation.fillColor {
            let path = CGPath(
                roundedRect: pixelRect,
                cornerWidth: 5,
                cornerHeight: 5,
                transform: nil
            )
            context.saveGState()
            context.addPath(path)
            context.clip()
            context.setFillColor(fillColor.withAlphaComponent(0.92).cgColor)
            context.fill(pixelRect)
            context.restoreGState()
        }

        let textRect = CGRect(
            x: pixelRect.minX + pad,
            y: pixelRect.minY + 2,
            width: pixelRect.width - pad * 2,
            height: pixelRect.height - 4
        )
        attributed.draw(in: textRect)
    }

    /// 区域效果：马赛克（像素化）或高斯模糊；裁剪/处理基于原图像素坐标（左上原点）
    private static func drawEffect(
        on context: CGContext,
        base: NSImage,
        imageSize: CGSize,
        pixelRect: CGRect,
        pixelated: Bool,
        strength: CGFloat
    ) {
        guard let cgImage = base.cgImage(forProposedRect: nil, context: nil, hints: nil) else { return }
        let scaleX = CGFloat(cgImage.width) / imageSize.width
        let scaleY = CGFloat(cgImage.height) / imageSize.height
        // pixelRect 是 AppKit 坐标（左下原点）；CGImage 原点左上
        let cropRect = CGRect(
            x: pixelRect.minX * scaleX,
            y: (CGFloat(cgImage.height) - pixelRect.maxY * scaleY),
            width: max(1, pixelRect.width * scaleX),
            height: max(1, pixelRect.height * scaleY)
        )
        guard let cropped = cgImage.cropping(to: cropRect.integral) else { return }
        guard let processed = pixelated
            ? ImageEffects.pixelated(cropped, factor: strength)
            : ImageEffects.blurred(cropped, radius: strength)
        else { return }

        context.saveGState()
        context.clip(to: pixelRect)
        context.interpolationQuality = pixelated ? .none : .high
        context.draw(processed, in: pixelRect)
        context.restoreGState()
    }

    private static func drawArrowHead(
        _ context: CGContext,
        from start: CGPoint,
        to head: CGPoint,
        color: NSColor,
        width: CGFloat
    ) {
        let angle = atan2(head.y - start.y, head.x - start.x)
        let length = max(12, width * 4)
        let wing1 = CGPoint(
            x: head.x - length * cos(angle - .pi / 6),
            y: head.y - length * sin(angle - .pi / 6)
        )
        let wing2 = CGPoint(
            x: head.x - length * cos(angle + .pi / 6),
            y: head.y - length * sin(angle + .pi / 6)
        )
        context.setFillColor(color.cgColor)
        context.move(to: head)
        context.addLine(to: wing1)
        context.addLine(to: wing2)
        context.closePath()
        context.fillPath()
    }

    private static func denormalize(_ point: CGPoint, _ size: CGSize) -> CGPoint {
        CGPoint(x: point.x * size.width, y: (1 - point.y) * size.height)
    }
}

/// 图像效果（预览与导出共用，保证所见即所得）
enum ImageEffects {
    private static let ciContext = CIContext(options: [.useSoftwareRenderer: false])

    /// 像素化（马赛克）：缩到 1/factor 再放大
    static func pixelated(_ image: CGImage, factor: CGFloat = 12) -> CGImage? {
        let smallWidth = max(1, CGFloat(image.width) / factor)
        let smallHeight = max(1, CGFloat(image.height) / factor)
        guard let context = CGContext(
            data: nil,
            width: Int(smallWidth),
            height: Int(smallHeight),
            bitsPerComponent: 8,
            bytesPerRow: 0,
            space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else { return nil }
        context.interpolationQuality = .none
        context.draw(image, in: CGRect(x: 0, y: 0, width: smallWidth, height: smallHeight))
        return context.makeImage()
    }

    /// 高斯模糊（先 clamp 边缘避免四周发虚透明，再裁回原尺寸防止错位）
    static func blurred(_ image: CGImage, radius: CGFloat = 12) -> CGImage? {
        let ciImage = CIImage(cgImage: image)
        // CIAffineClamp 输出无限延伸，blur 后必须裁回输入 extent，
        // 否则输出尺寸与裁剪区不一致，draw 回选区时会错位
        guard let clamp = CIFilter(name: "CIAffineClamp") else { return nil }
        clamp.setValue(ciImage, forKey: kCIInputImageKey)
        clamp.setValue(CGAffineTransform.identity, forKey: kCIInputTransformKey)
        guard let clamped = clamp.outputImage?.cropped(to: ciImage.extent) else { return nil }
        guard let blur = CIFilter(name: "CIGaussianBlur") else { return nil }
        blur.setValue(clamped, forKey: kCIInputImageKey)
        blur.setValue(radius, forKey: kCIInputRadiusKey)
        guard let output = blur.outputImage?.cropped(to: ciImage.extent) else { return nil }
        return ciContext.createCGImage(output, from: output.extent)
    }
}
