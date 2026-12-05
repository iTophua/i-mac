// 程序化生成 iMac 应用图标与菜单栏图标（纯 CoreGraphics + CoreText，无外部资源依赖）。
// 用法：swift scripts/make_appicon.swift [输出目录，默认 iMac/Resources]
//
// 2026-12-04 重设计（用户定稿 L · 深空霓虹）：
//   · 深空黑玻璃 squircle（对角渐变 + 紫/青氛围辉光）
//   · 中央「保护伞」标志：13 颗霓虹点（青→紫→粉）连成 172° 包裹弧，
//     中间点最大两端渐小，兜住下方白色苹果标识（系统字形 U+F8FF）
//   · 语义：撑伞护住 Mac（app 职责），不绑定任何单一模块
//   · 菜单栏：同构黑色 template（包裹弧 + 苹果），小尺寸保持实心清晰

import Foundation
import CoreGraphics
import CoreText
import ImageIO
import UniformTypeIdentifiers

let outDir = CommandLine.arguments.count > 2
    ? CommandLine.arguments[2]
    : "iMac/Resources"

let S = 1024.0
let cs = CGColorSpace(name: CGColorSpace.sRGB)!

func rgba(_ r: Double, _ g: Double, _ b: Double, _ a: Double = 1) -> CGColor {
    CGColor(srgbRed: r / 255, green: g / 255, blue: b / 255, alpha: a)
}

// MARK: - 基础图形（每个 addPath 前显式 beginPath，防止路径累积导致裁剪错乱）

func squirclePath(inset: Double, radius: Double) -> CGPath {
    CGPath(roundedRect: CGRect(x: inset, y: inset, width: S - inset * 2, height: S - inset * 2),
           cornerWidth: radius, cornerHeight: radius, transform: nil)
}

func linearGradient(_ ctx: CGContext, _ colors: [CGColor], from: CGPoint, to: CGPoint) {
    ctx.saveGState()
    let grad = CGGradient(colorsSpace: cs, colors: colors as CFArray, locations: nil)!
    ctx.beginPath()
    ctx.addRect(ctx.boundingBoxOfClipPath)
    ctx.drawLinearGradient(grad, start: from, end: to,
                           options: [.drawsBeforeStartLocation, .drawsAfterEndLocation])
    ctx.restoreGState()
}

func radialGlow(_ ctx: CGContext, center: CGPoint, radius: Double, color: CGColor) {
    ctx.saveGState()
    let grad = CGGradient(colorsSpace: cs,
                          colors: [color, color.copy(alpha: 0)!] as CFArray,
                          locations: [0, 1])!
    ctx.beginPath()
    ctx.addRect(ctx.boundingBoxOfClipPath)
    ctx.drawRadialGradient(grad, startCenter: center, startRadius: 0,
                           endCenter: center, endRadius: radius,
                           options: [.drawsBeforeStartLocation, .drawsAfterEndLocation])
    ctx.restoreGState()
}

/// squircle 底：落影 + 渐变 + 氛围辉光 + 顶部内侧高光 + 内描边
func drawBackground(ctx: CGContext, shadow: CGColor, stops: [CGColor],
                    from: CGPoint, to: CGPoint,
                    glows: [(CGPoint, Double, CGColor)],
                    rimStrength: Double, strokeStrength: Double) {
    // 圆角 240/1024（23.4%）：macOS 26 观感比 Big Sur 旧规范（186）明显更圆，
    // 40pt 设置侧栏直读原始 art 时若仍用旧半径会读成「方角」（Dock 有系统遮罩
    // 看不出来，直读路径没有）——2026-12-05 用户实测反馈
    let sq = squirclePath(inset: 100, radius: 240)
    ctx.saveGState()
    ctx.setShadow(offset: CGSize(width: 0, height: -10), blur: 36, color: shadow)
    ctx.setFillColor(shadow.copy(alpha: 1)!)
    ctx.beginPath()
    ctx.addPath(sq)
    ctx.fillPath()
    ctx.restoreGState()

    ctx.saveGState()
    ctx.beginPath()
    ctx.addPath(sq)
    ctx.clip()
    linearGradient(ctx, stops, from: from, to: to)
    for (c, r, col) in glows { radialGlow(ctx, center: c, radius: r, color: col) }
    ctx.saveGState()
    linearGradient(ctx, [rgba(255, 255, 255, rimStrength), rgba(255, 255, 255, 0)],
                   from: CGPoint(x: 512, y: 924), to: CGPoint(x: 512, y: 680))
    ctx.restoreGState()
    ctx.restoreGState()

    ctx.beginPath()
    ctx.addPath(sq)
    ctx.setStrokeColor(rgba(255, 255, 255, strokeStrength))
    ctx.setLineWidth(3)
    ctx.strokePath()
}

/// 苹果标识（系统私有区字形 U+F8FF，Helvetica/System 字体都有），
/// 等比缩放到指定高度并居中于 (cx, cy)
func drawApple(ctx: CGContext, cx: Double, cy: Double, height: Double, color: CGColor) {
    let font = CTFontCreateWithName("Helvetica" as CFString, 1000, nil)
    let attr = [kCTFontAttributeName: font, kCTForegroundColorAttributeName: color] as CFDictionary
    guard let s = CFAttributedStringCreate(nil, "\u{F8FF}" as CFString, attr) else { return }
    let line = CTLineCreateWithAttributedString(s)
    // 在无变换的独立 context 里测量：CTLineGetImageBounds 会叠加目标 ctx 的 CTM，
    // 目标 ctx 已有缩放时测出的 bounds 会偏大，定位随之错乱
    let measure = CGContext(data: nil, width: 8, height: 8, bitsPerComponent: 8, bytesPerRow: 0,
                            space: cs, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
    let bounds = CTLineGetImageBounds(line, measure)
    guard bounds.height > 0 else { return }
    let scale = height / bounds.height
    ctx.saveGState()
    ctx.translateBy(x: CGFloat(cx), y: CGFloat(cy))
    ctx.scaleBy(x: CGFloat(scale), y: CGFloat(scale))
    ctx.translateBy(x: -bounds.midX, y: -bounds.midY)
    ctx.textPosition = .zero
    CTLineDraw(line, ctx)
    ctx.restoreGState()
}

/// 伞盖上的一颗点：实心圆 + 柔光投影 + 左上高光
func canopyDot(ctx: CGContext, x: Double, y: Double, r: Double, color: CGColor, glow: CGColor) {
    ctx.saveGState()
    ctx.setShadow(offset: CGSize(width: 0, height: -r * 0.35), blur: r * 1.1, color: glow)
    ctx.setFillColor(color)
    ctx.beginPath()
    ctx.addEllipse(in: CGRect(x: x - r, y: y - r, width: r * 2, height: r * 2))
    ctx.fillPath()
    ctx.restoreGState()
    radialGlow(ctx, center: CGPoint(x: x - r * 0.28, y: y + r * 0.3), radius: r * 0.75,
               color: rgba(255, 255, 255, 0.45))
}

/// 包裹弧伞盖：点沿圆弧排列（172°，略超半圆，两端垂到苹果腰部），
/// 中间点最大、向下两端渐小，点色由左到右插值
func canopy(ctx: CGContext, cx: Double, baseY: Double, radius: Double,
            count: Int, dotMin: Double, dotMax: Double,
            leftColor: CGColor, rightColor: CGColor, glow: CGColor) {
    let lc = leftColor.components!, rc = rightColor.components!
    let half = 172.0 / 2 * Double.pi / 180
    for i in 0..<count {
        let t = Double(i) / Double(count - 1)
        let theta = Double.pi / 2 + half - t * 2 * half
        let x = cx + radius * cos(theta)
        let y = baseY + radius * sin(theta)
        let prominence = max(0, sin(theta))
        let r = dotMin * 0.6 + (dotMax - dotMin * 0.6) * (0.35 + 0.65 * prominence)
        let comps = (0..<4).map { lc[$0] + (rc[$0] - lc[$0]) * CGFloat(t) }
        let color = CGColor(colorSpace: cs, components: comps)!
        canopyDot(ctx: ctx, x: x, y: y, r: r, color: color, glow: glow)
    }
}

// MARK: - 应用图标（1024）· 深空霓虹

func drawAppIcon() -> CGImage {
    let ctx = CGContext(data: nil, width: Int(S), height: Int(S),
                        bitsPerComponent: 8, bytesPerRow: 0, space: cs,
                        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
    drawBackground(ctx: ctx,
        shadow: rgba(5, 5, 15, 0.5),
        stops: [rgba(42, 42, 58), rgba(20, 20, 34), rgba(9, 9, 18)],
        from: CGPoint(x: 150, y: 900), to: CGPoint(x: 900, y: 120),
        glows: [(CGPoint(x: 300, y: 200), 480, rgba(124, 58, 237, 0.20)),
                (CGPoint(x: 760, y: 820), 360, rgba(34, 211, 238, 0.10))],
        rimStrength: 0.16, strokeStrength: 0.10)

    // 内容整体放大 1.22（围绕视觉中心，减少四周留白）
    ctx.saveGState()
    ctx.translateBy(x: 512, y: 520)
    ctx.scaleBy(x: 1.22, y: 1.22)
    ctx.translateBy(x: -512, y: -520)

    drawApple(ctx: ctx, cx: 512, cy: 444, height: 208, color: rgba(245, 245, 252, 1))
    canopy(ctx: ctx, cx: 512, baseY: 475, radius: 190, count: 13,
           dotMin: 10, dotMax: 28,
           leftColor: rgba(34, 211, 238, 1), rightColor: rgba(236, 72, 153, 1),
           glow: rgba(124, 58, 237, 0.7))

    ctx.restoreGState()
    return ctx.makeImage()!
}

// MARK: - 菜单栏图标（黑色 template）：包裹弧 + 苹果，18pt 网格实心绘制

/// 托盘 glyph：36pt 逻辑空间（PNG 按 2x 密度输出，NSImage 端按 18pt 使用）
func drawTrayGlyph(_ ctx: CGContext) {
    let black = rgba(0, 0, 0, 1)
    // 内容整体放大（围绕内容中心 18,17.75）：原比例只占画布六成，菜单栏里显小
    ctx.saveGState()
    ctx.translateBy(x: 18, y: 17.75)
    ctx.scaleBy(x: 1.45, y: 1.45)
    ctx.translateBy(x: -18, y: -17.75)

    // 伞盖：7 点包裹弧（与 app 图标同构）
    let cx = 18.0, baseY = 15.5, radius = 10.5
    let half = 172.0 / 2 * Double.pi / 180
    ctx.setFillColor(black)
    for i in 0..<7 {
        let t = Double(i) / 6
        let theta = Double.pi / 2 + half - t * 2 * half
        let x = cx + radius * cos(theta)
        let y = baseY + radius * sin(theta)
        let prominence = max(0, sin(theta))
        let r = 1.3 + 1.6 * prominence
        ctx.beginPath()
        ctx.addEllipse(in: CGRect(x: x - r, y: y - r, width: r * 2, height: r * 2))
        ctx.fillPath()
    }
    // 苹果（实心字形，小尺寸比描边清晰）
    drawApple(ctx: ctx, cx: 18, cy: 14.6, height: 10.4, color: black)

    ctx.restoreGState()
}

func drawMenuBarIcon(pixelSize: Int) -> CGImage {
    let ctx = CGContext(data: nil, width: pixelSize, height: pixelSize,
                        bitsPerComponent: 8, bytesPerRow: 0, space: cs,
                        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
    let gridScale = Double(pixelSize) / 36.0
    ctx.scaleBy(x: CGFloat(gridScale), y: CGFloat(gridScale))
    drawTrayGlyph(ctx)
    return ctx.makeImage()!
}

// MARK: - 输出

func writePNG(_ image: CGImage, to url: URL) throws {
    let dest = CGImageDestinationCreateWithURL(url as CFURL, UTType.png.identifier as CFString, 1, nil)!
    CGImageDestinationAddImage(dest, image, nil)
    guard CGImageDestinationFinalize(dest) else { throw NSError(domain: "icon", code: 1) }
}

func run() throws {
    let dir = URL(fileURLWithPath: outDir, isDirectory: true)
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)

    let icon = drawAppIcon()
    let main = URL(fileURLWithPath: "/tmp/imac_icon_work", isDirectory: true)
    try FileManager.default.createDirectory(at: main, withIntermediateDirectories: true)
    let png1024 = main.appendingPathComponent("icon_1024.png")
    try writePNG(icon, to: png1024)
    // 预览大图（自查用）
    try writePNG(icon, to: main.appendingPathComponent("preview_1024.png"))

    // iconset 十尺寸 → icns
    let iconset = main.appendingPathComponent("icon.iconset")
    try? FileManager.default.removeItem(at: iconset)
    try FileManager.default.createDirectory(at: iconset, withIntermediateDirectories: true)
    for size in [16, 32, 128, 256, 512] {
        for scale in [1, 2] {
            let px = size * scale
            let out = iconset.appendingPathComponent("icon_\(size)x\(size)\(scale == 2 ? "@2x" : "").png")
            let proc = Process()
            proc.executableURL = URL(fileURLWithPath: "/usr/bin/sips")
            proc.arguments = ["-z", "\(px)", "\(px)", png1024.path, "--out", out.path]
            try proc.run()
            proc.waitUntilExit()
        }
    }
    let icns = dir.appendingPathComponent("icon.icns")
    let util = Process()
    util.executableURL = URL(fileURLWithPath: "/usr/bin/iconutil")
    util.arguments = ["-c", "icns", iconset.path, "-o", icns.path]
    try util.run()
    util.waitUntilExit()
    guard util.terminationStatus == 0 else { throw NSError(domain: "iconutil", code: Int(util.terminationStatus)) }

    // 菜单栏 template PNG（36px / 72px，NSImage 端按 18pt 使用并 isTemplate）
    try writePNG(drawMenuBarIcon(pixelSize: 36), to: dir.appendingPathComponent("StatusIcon.png"))
    try writePNG(drawMenuBarIcon(pixelSize: 72), to: dir.appendingPathComponent("StatusIcon@2x.png"))

    // 同步到 vendored AtollCore 的 AppIcon.appiconset —— 构建时资产目录会产出
    // AppIcon.icns 并把 Info.plist 的 CFBundleIconFile 覆盖为 "AppIcon"，
    // Dock 实际生效的是它而不是上面的 icon.icns（iMac 定制，上游同步时保留）
    let appiconset = URL(fileURLWithPath: "vendor/AtollCore/DynamicIsland/Assets.xcassets/AppIcon.appiconset", isDirectory: true)
    if FileManager.default.fileExists(atPath: appiconset.path) {
        for size in [16, 32, 128, 256, 512] {
            for scale in [1, 2] {
                let name = "icon_\(size)x\(size)\(scale == 2 ? "@2x" : "").png"
                let src = iconset.appendingPathComponent(name)
                let dst = appiconset.appendingPathComponent(name)
                try? FileManager.default.removeItem(at: dst)
                try FileManager.default.copyItem(at: src, to: dst)
            }
        }
        print("✅ 已同步 AppIcon.appiconset: \(appiconset.path)")
    }

    print("✅ 图标已生成: \(icns.path)")
}

try run()
