import AppKit
import CoreGraphics
import Foundation

/// 标注导出：把标注渲染到原图上，生成最终 NSImage。
/// 坐标约定：归一化 (0–1)，原点在左上（与预览 Canvas 一致）；导出时换算到像素。
enum AnnotationExporter {
    static func render(base: NSImage, annotations: [Annotation]) -> NSImage {
        let size = base.size
        let output = NSImage(size: size)
        output.lockFocusFlipped(false) // AppKit 左下原点
        defer { output.unlockFocus() }

        base.draw(in: NSRect(origin: .zero, size: size))
        guard let context = NSGraphicsContext.current?.cgContext else { return output }

        for annotation in annotations {
            let pixelRect = CGRect(
                x: annotation.rect.origin.x * size.width,
                y: annotation.rect.origin.y * size.height,
                width: annotation.rect.width * size.width,
                height: annotation.rect.height * size.height
            )
            draw(annotation, on: context, base: base, imageSize: size, pixelRect: pixelRect)
        }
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
        let lineWidth = max(2, annotation.lineWidth * (imageSize.width / 800))

        switch annotation.kind {
        case .rectangle:
            let path = CGPath(rect: pixelRect, transform: nil)
            context.addPath(path)
            context.setStrokeColor(color.cgColor)
            context.setLineWidth(lineWidth)
            context.setFillColor(color.withAlphaComponent(0.12).cgColor)
            context.fill(pixelRect)
            context.strokePath()

        case .ellipse:
            context.setStrokeColor(color.cgColor)
            context.setLineWidth(lineWidth)
            context.setFillColor(color.withAlphaComponent(0.12).cgColor)
            context.fillEllipse(in: pixelRect)
            context.strokeEllipse(in: pixelRect)

        case .arrow:
            // 尾 → 头（包围盒对角线）
            let start = CGPoint(x: pixelRect.minX, y: pixelRect.minY)
            let head = CGPoint(x: pixelRect.maxX, y: pixelRect.maxY)
            context.setStrokeColor(color.cgColor)
            context.setLineWidth(lineWidth)
            context.setLineCap(.round)
            context.move(to: start)
            context.addLine(to: head)
            context.strokePath()
            drawArrowHead(context, from: start, to: head, color: color, width: lineWidth)

        case .pen(let points):
            guard points.count > 1 else { return }
            context.setStrokeColor(color.cgColor)
            context.setLineWidth(lineWidth)
            context.setLineCap(.round)
            context.setLineJoin(.round)
            for index in 0..<(points.count - 1) {
                context.move(to: denormalize(points[index], imageSize))
                context.addLine(to: denormalize(points[index + 1], imageSize))
            }
            context.strokePath()

        case .text(let text):
            let fontSize = max(14, annotation.lineWidth * 6)
            let attributes: [NSAttributedString.Key: Any] = [
                .font: NSFont.boldSystemFont(ofSize: fontSize),
                .foregroundColor: NSColor.white,
            ]
            let attributed = NSAttributedString(string: text, attributes: attributes)
            // 白底描边保证可读性
            let textRect = NSRect(
                origin: CGPoint(
                    x: pixelRect.minX,
                    y: imageSize.height - pixelRect.minY - fontSize * 1.3
                ),
                size: attributed.size()
            )
            NSColor.white.setFill()
            textRect.insetBy(dx: -4, dy: -2).fill()
            attributed.draw(in: textRect.offsetBy(dx: 0, dy: 2))

        case .mosaic:
            drawMosaic(on: context, base: base, imageSize: imageSize, pixelRect: pixelRect)

        case .number(let number):
            let diameter = max(22, lineWidth * 7)
            let center = CGPoint(x: pixelRect.minX, y: imageSize.height - pixelRect.minY)
            let circle = CGRect(
                x: center.x - diameter / 2,
                y: center.y - diameter / 2,
                width: diameter,
                height: diameter
            )
            context.setFillColor(color.cgColor)
            context.fillEllipse(in: circle)
            let attributes: [NSAttributedString.Key: Any] = [
                .font: NSFont.boldSystemFont(ofSize: diameter * 0.55),
                .foregroundColor: NSColor.white,
            ]
            let text = NSAttributedString(string: "\(number)", attributes: attributes)
            let textSize = text.size()
            text.draw(
                at: CGPoint(
                    x: circle.midX - textSize.width / 2,
                    y: circle.midY - textSize.height / 2
                )
            )
        }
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

    private static func drawMosaic(
        on context: CGContext,
        base: NSImage,
        imageSize: CGSize,
        pixelRect: CGRect
    ) {
        guard let cgImage = base.cgImage(forProposedRect: nil, context: nil, hints: nil) else { return }
        // 注意：base 是 NSImage，其 cgImage 像素坐标原点与绘制上下文可能上下翻转；
        // CI 坐标系（左下原点）与 lockFocusFlipped(false) 一致，此处按图像像素直接裁剪
        let scaleX = CGFloat(cgImage.width) / imageSize.width
        let scaleY = CGFloat(cgImage.height) / imageSize.height
        let cropRect = CGRect(
            x: pixelRect.minX * scaleX,
            y: (imageSize.height - pixelRect.maxY) * scaleY,
            width: max(1, pixelRect.width * scaleX),
            height: max(1, pixelRect.height * scaleY)
        )
        guard let cropped = cgImage.cropping(to: cropRect.integral) else { return }

        // 缩到 1/12 再放大 = 像素化
        let factor: CGFloat = 12
        let smallWidth = max(1, cropRect.width / factor)
        let smallHeight = max(1, cropRect.height / factor)
        guard let smallContext = CGContext(
            data: nil,
            width: Int(smallWidth),
            height: Int(smallHeight),
            bitsPerComponent: 8,
            bytesPerRow: 0,
            space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else { return }
        smallContext.interpolationQuality = .none
        smallContext.draw(cropped, in: CGRect(x: 0, y: 0, width: smallWidth, height: smallHeight))
        guard let smallImage = smallContext.makeImage() else { return }

        context.saveGState()
        context.clip(to: pixelRect)
        context.interpolationQuality = .none
        context.draw(smallImage, in: pixelRect)
        context.restoreGState()
    }

    private static func denormalize(_ point: CGPoint, _ size: CGSize) -> CGPoint {
        CGPoint(x: point.x * size.width, y: (1 - point.y) * size.height)
    }
}
