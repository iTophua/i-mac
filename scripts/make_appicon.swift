// 程序化生成 iMac 应用图标与菜单栏图标（纯 CoreGraphics，无外部依赖）。
// 用法：swift scripts/make_appicon.swift [输出目录，默认 iMac/Resources]
//
// 设计语言与 app 内视觉体系一致：
//   · 深紫对角渐变 squircle（监控面板 #34147A / 清理窗口紫 (140,46,209)）
//   · 中央白色灵动岛胶囊：左健康绿点 + 右深紫波形竖条（监控曲线）
//   · 底部柔光 + 四角星 sparkles（智能扫描）
//   · 菜单栏：同构黑色 template PNG（胶囊描边 + 波形竖条）

import Foundation
import CoreGraphics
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

// MARK: - 基础图形

/// macOS 图标标准 squircle：1024 画布上 824×824 居中，圆角 ~22.6%
func squirclePath(inset: Double, radius: Double) -> CGPath {
    CGPath(roundedRect: CGRect(x: inset, y: inset, width: S - inset * 2, height: S - inset * 2),
           cornerWidth: radius, cornerHeight: radius, transform: nil)
}

/// 四角星（sparkle）：凹边二次曲线
func sparklePath(cx: Double, cy: Double, r: Double) -> CGPath {
    let p = CGMutablePath()
    let k = r * 0.14 // 腰部收窄比例
    p.move(to: CGPoint(x: cx, y: cy + r))
    p.addQuadCurve(to: CGPoint(x: cx + r, y: cy), control: CGPoint(x: cx + k, y: cy + k))
    p.addQuadCurve(to: CGPoint(x: cx, y: cy - r), control: CGPoint(x: cx + k, y: cy - k))
    p.addQuadCurve(to: CGPoint(x: cx - r, y: cy), control: CGPoint(x: cx - k, y: cy - k))
    p.addQuadCurve(to: CGPoint(x: cx, y: cy + r), control: CGPoint(x: cx - k, y: cy + k))
    p.closeSubpath()
    return p
}

func linearGradient(_ ctx: CGContext, _ colors: [CGColor], from: CGPoint, to: CGPoint) {
    ctx.saveGState()
    let grad = CGGradient(colorsSpace: cs, colors: colors as CFArray, locations: nil)!
    ctx.beginPath()
    ctx.addRect(ctx.boundingBoxOfClipPath)
    ctx.drawLinearGradient(grad, start: from, end: to, options: [.drawsBeforeStartLocation, .drawsAfterEndLocation])
    ctx.restoreGState()
}

func radialGlow(_ ctx: CGContext, center: CGPoint, radius: Double, color: CGColor) {
    ctx.saveGState()
    let grad = CGGradient(colorsSpace: cs,
                          colors: [color, color.copy(alpha: 0)!] as CFArray,
                          locations: [0, 1])!
    ctx.beginPath()
    ctx.addRect(ctx.boundingBoxOfClipPath)
    ctx.drawRadialGradient(grad,
                           startCenter: center, startRadius: 0,
                           endCenter: center, endRadius: radius,
                           options: [.drawsBeforeStartLocation, .drawsAfterEndLocation])
    ctx.restoreGState()
}

// MARK: - 应用图标（1024）

func drawAppIcon() -> CGImage {
    let ctx = CGContext(data: nil, width: Int(S), height: Int(S),
                        bitsPerComponent: 8, bytesPerRow: 0, space: cs,
                        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
    let inset = 100.0, radius = 186.0
    let squircle = squirclePath(inset: inset, radius: radius)

    // 落影（极淡，macOS 官方图标同款手法）
    ctx.saveGState()
    ctx.setShadow(offset: CGSize(width: 0, height: -10), blur: 36,
                  color: rgba(10, 0, 40, 0.35))
    ctx.setFillColor(rgba(10, 0, 40, 1))
    ctx.beginPath()
    ctx.addPath(squircle)
    ctx.fillPath()
    ctx.restoreGState()

    // 深紫对角渐变底：左上亮紫 → 右下深紫（监控面板色系）
    ctx.saveGState()
    ctx.beginPath()
    ctx.addPath(squircle)
    ctx.clip()
    linearGradient(ctx, [rgba(156, 82, 255), rgba(104, 38, 216), rgba(43, 10, 100)],
                   from: CGPoint(x: 90, y: 934), to: CGPoint(x: 934, y: 90))
    // 中上部径向提亮，营造纵深
    radialGlow(ctx, center: CGPoint(x: 470, y: 700), radius: 620, color: rgba(255, 255, 255, 0.10))
    // 底部中央辉光（面板发光钮元素）
    radialGlow(ctx, center: CGPoint(x: 512, y: 250), radius: 430, color: rgba(178, 122, 255, 0.28))
    // 顶部内侧高光边（玻璃质感）
    ctx.saveGState()
    ctx.beginPath()
    ctx.addPath(squircle)
    ctx.clip()
    linearGradient(ctx, [rgba(255, 255, 255, 0.22), rgba(255, 255, 255, 0.0)],
                   from: CGPoint(x: 512, y: 924), to: CGPoint(x: 512, y: 700))
    ctx.restoreGState()
    // 内描边高光
    ctx.beginPath()
    ctx.addPath(squircle)
    ctx.setStrokeColor(rgba(255, 255, 255, 0.14))
    ctx.setLineWidth(3)
    ctx.strokePath()
    ctx.restoreGState()

    // —— 中央主体：灵动岛胶囊 ——
    let pillX = 232.0, pillY = 417.0, pillW = 560.0, pillH = 190.0
    let pill = CGPath(roundedRect: CGRect(x: pillX, y: pillY, width: pillW, height: pillH),
                      cornerWidth: pillH / 2, cornerHeight: pillH / 2, transform: nil)

    // 岛下柔光
    radialGlow(ctx, center: CGPoint(x: 512, y: 400), radius: 330, color: rgba(255, 255, 255, 0.20))

    // 胶囊本体：白 → 微冷灰渐变，轻投影
    ctx.saveGState()
    ctx.setShadow(offset: CGSize(width: 0, height: -14), blur: 30, color: rgba(20, 4, 60, 0.45))
    ctx.beginPath()
    ctx.addPath(pill)
    ctx.clip()
    linearGradient(ctx, [rgba(255, 255, 255, 1), rgba(238, 233, 250, 1)],
                   from: CGPoint(x: 512, y: pillY + pillH), to: CGPoint(x: 512, y: pillY))
    ctx.restoreGState()
    ctx.saveGState()
    ctx.beginPath()
    ctx.addPath(pill)
    ctx.setStrokeColor(rgba(255, 255, 255, 0.65))
    ctx.setLineWidth(2)
    ctx.strokePath()
    ctx.restoreGState()

    let midY = pillY + pillH / 2 // 512

    // 健康绿点（监控绿环同色系）
    ctx.saveGState()
    ctx.setShadow(offset: .zero, blur: 26, color: rgba(48, 209, 88, 0.85))
    ctx.setFillColor(rgba(48, 209, 88, 1))
    ctx.fillEllipse(in: CGRect(x: 348 - 46, y: midY - 46, width: 92, height: 92))
    ctx.restoreGState()
    // 绿点高光
    radialGlow(ctx, center: CGPoint(x: 336, y: midY + 16), radius: 30, color: rgba(255, 255, 255, 0.55))

    // 波形竖条（深紫渐变，监控曲线意象），垂直居中对齐
    let bars: [(cx: Double, h: Double)] = [(450, 88), (525, 148), (600, 118), (675, 70)]
    for bar in bars {
        let rect = CGRect(x: bar.cx - 23, y: midY - bar.h / 2, width: 46, height: bar.h)
        let path = CGPath(roundedRect: rect, cornerWidth: 23, cornerHeight: 23, transform: nil)
        ctx.saveGState()
        ctx.beginPath()
        ctx.addPath(path)
        ctx.clip()
        linearGradient(ctx, [rgba(72, 26, 156, 1), rgba(124, 58, 237, 1)],
                       from: CGPoint(x: bar.cx, y: midY + bar.h / 2),
                       to: CGPoint(x: bar.cx, y: midY - bar.h / 2))
        ctx.restoreGState()
    }

    // sparkles 四角星（智能扫描）
    ctx.saveGState()
    ctx.setShadow(offset: .zero, blur: 18, color: rgba(255, 255, 255, 0.5))
    ctx.setFillColor(rgba(255, 255, 255, 0.96))
    ctx.beginPath()
    ctx.addPath(sparklePath(cx: 796, cy: 724, r: 60))
    ctx.fillPath()
    ctx.setFillColor(rgba(255, 255, 255, 0.72))
    ctx.beginPath()
    ctx.addPath(sparklePath(cx: 234, cy: 316, r: 38))
    ctx.fillPath()
    ctx.restoreGState()

    return ctx.makeImage()!
}

// MARK: - 菜单栏图标（黑色 template PNG，18pt @1x/@2x）

func drawMenuBarIcon(scale: Double) -> CGImage {
    let px = Int(36 * scale)
    let ctx = CGContext(data: nil, width: px, height: px, bitsPerComponent: 8, bytesPerRow: 0,
                        space: cs, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
    ctx.scaleBy(x: scale, y: scale)
    let black = rgba(0, 0, 0, 1)

    // 实心灵动岛胶囊，内部 even-odd 挖出三根波形竖条（中高旁低）。
    // 18pt 下空心描边会糊成一团，实心+镂空在小尺寸依然清晰。
    let pillRect = CGRect(x: 2, y: 6, width: 32, height: 24)
    ctx.beginPath()
    ctx.addPath(CGPath(roundedRect: pillRect, cornerWidth: 12, cornerHeight: 12, transform: nil))
    let midY = 18.0
    for bar in [(11, 11), (18, 16), (25, 11)] {
        let rect = CGRect(x: Double(bar.0) - 2.3, y: midY - Double(bar.1) / 2, width: 4.6, height: Double(bar.1))
        ctx.addPath(CGPath(roundedRect: rect, cornerWidth: 2.3, cornerHeight: 2.3, transform: nil))
    }
    ctx.setFillColor(black)
    ctx.fillPath(using: .evenOdd)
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

    // 菜单栏 template PNG（@1x/@2x）
    try writePNG(drawMenuBarIcon(scale: 1), to: dir.appendingPathComponent("StatusIcon.png"))
    try writePNG(drawMenuBarIcon(scale: 2), to: dir.appendingPathComponent("StatusIcon@2x.png"))

    // 预览大图（自查用）
    try writePNG(icon, to: main.appendingPathComponent("preview_1024.png"))
    print("✅ 图标已生成: \(icns.path)")
}

try run()
