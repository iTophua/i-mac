import AppKit
import SwiftUI

/// 展开态主题背景：只在岛展开且主题开着时画；收起时透明（露出纯黑岛体）。
/// 指针位置由 `IslandPointerTracker` 报上来（归一化 0…1，左上角原点），关掉「指针互动」时不传
struct IslandThemeBackdrop: View {
    let isOpen: Bool
    @ObservedObject private var manager = IslandThemeManager.shared
    @State private var pointer: CGPoint?
    @State private var lastPointerUpdate = Date.distantPast
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        Group {
            if isOpen, manager.isEnabled {
                TimelineView(.animation(minimumInterval: 1.0 / 24.0, paused: reduceMotion)) { context in
                    IslandThemeSceneView(
                        theme: manager.activeTheme,
                        palette: manager.palette,
                        timeOfDay: manager.timeOfDay,
                        density: manager.density,
                        pointer: reduceMotion ? nil : (manager.pointerInteraction ? pointer : nil),
                        edgeDecorations: manager.edgeDecorations,
                        time: context.date,
                        animated: !reduceMotion
                    )
                }
                .allowsHitTesting(false)
                .background(IslandPointerTracker { point in
                    // 关掉指针互动就不收；开着也节流到 40ms 一档、量化到 1/64，别让鼠标事件把 Canvas 重绘抬到 120Hz
                    guard manager.pointerInteraction, !reduceMotion else { return }
                    let now = Date()
                    guard now.timeIntervalSince(lastPointerUpdate) >= 0.04 else { return }
                    lastPointerUpdate = now
                    if let point {
                        pointer = CGPoint(
                            x: (point.x * 64).rounded() / 64,
                            y: (point.y * 64).rounded() / 64
                        )
                    } else {
                        pointer = nil
                    }
                })
                .transition(reduceMotion ? .identity : .opacity)
            } else {
                Color.clear
                    .allowsHitTesting(false)
            }
        }
    }
}

/// 读鼠标在岛里的位置（归一化 0…1）。只挂跟踪区，不拦点击（hitTest 返回 nil）
struct IslandPointerTracker: NSViewRepresentable {
    let onChange: (CGPoint?) -> Void

    func makeNSView(context: Context) -> TrackingView {
        let view = TrackingView()
        view.onChange = onChange
        return view
    }

    func updateNSView(_ nsView: TrackingView, context: Context) {
        nsView.onChange = onChange
    }

    final class TrackingView: NSView {
        var onChange: ((CGPoint?) -> Void)?
        private var trackingArea: NSTrackingArea?

        override func updateTrackingAreas() {
            super.updateTrackingAreas()
            if let trackingArea { removeTrackingArea(trackingArea) }
            let area = NSTrackingArea(
                rect: bounds,
                options: [.mouseMoved, .mouseEnteredAndExited, .activeAlways, .inVisibleRect],
                owner: self,
                userInfo: nil
            )
            addTrackingArea(area)
            trackingArea = area
        }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
        }

        override func hitTest(_ point: NSPoint) -> NSView? { nil }

        override func mouseMoved(with event: NSEvent) {
            let point = convert(event.locationInWindow, from: nil)
            guard bounds.width > 0, bounds.height > 0 else { return }
            onChange?(CGPoint(x: point.x / bounds.width, y: 1 - point.y / bounds.height))
        }

        override func mouseEntered(with event: NSEvent) {
            mouseMoved(with: event)
        }

        override func mouseExited(with event: NSEvent) {
            onChange?(nil)
        }
    }
}

/// 一块主题场景（展开态背景 / 设置页主题卡预览共用）。`animated` 为 false 时用固定时间画静帧
struct IslandThemeSceneView: View {
    let theme: IslandSceneTheme
    let palette: IslandThemePalette
    let timeOfDay: IslandThemeTimeOfDay
    let density: Double
    let pointer: CGPoint?
    let edgeDecorations: Bool
    let time: Date
    let animated: Bool

    var body: some View {
        Canvas { context, size in
            IslandThemeRenderer.draw(
                context: &context,
                size: size,
                theme: theme,
                palette: palette,
                timeOfDay: timeOfDay,
                density: density,
                pointer: pointer,
                edgeDecorations: edgeDecorations,
                time: time,
                animated: animated
            )
        }
    }
}

/// 程序化场景渲染：渐变天幕 + 场景层 + 暗角遮罩（保证白字可读）+ 指针光晕 + 边缘装饰。
/// 全部用 Canvas 画，不依赖任何图片资源
enum IslandThemeRenderer {
    static func draw(
        context: inout GraphicsContext,
        size: CGSize,
        theme: IslandSceneTheme,
        palette: IslandThemePalette,
        timeOfDay: IslandThemeTimeOfDay,
        density: Double,
        pointer: CGPoint?,
        edgeDecorations: Bool,
        time: Date,
        animated: Bool
    ) {
        guard size.width > 1, size.height > 1 else { return }
        let colors = palette.adjusted(for: timeOfDay)
        let t = animated ? time.timeIntervalSinceReferenceDate : 0
        let d = min(max(density, 0.2), 1.0)
        let w = size.width
        let h = size.height
        let full = Path(CGRect(origin: .zero, size: size))

        // 天幕
        context.fill(full, with: .linearGradient(
            Gradient(colors: [colors.skyTop.color, colors.skyBottom.color]),
            startPoint: CGPoint(x: w * 0.5, y: 0),
            endPoint: CGPoint(x: w * 0.5, y: h)
        ))

        switch theme.scene {
        case .petals:
            drawPetalsScene(&context, w: w, h: h, colors: colors, t: t, d: d, pointer: pointer)
        case .waves:
            drawWavesScene(&context, w: w, h: h, colors: colors, t: t, d: d)
        case .leaves:
            drawLeavesScene(&context, w: w, h: h, colors: colors, t: t, d: d, pointer: pointer)
        case .snow:
            drawSnowScene(&context, w: w, h: h, colors: colors, t: t, d: d, pointer: pointer)
        case .lanterns:
            drawLanternsScene(&context, w: w, h: h, colors: colors, t: t, d: d, pointer: pointer)
        case .moon:
            drawMoonScene(&context, w: w, h: h, colors: colors, t: t, d: d)
        case .rain:
            drawRainScene(&context, w: w, h: h, colors: colors, t: t, d: d)
        case .fireflies:
            drawFirefliesScene(&context, w: w, h: h, colors: colors, t: t, d: d, pointer: pointer)
        case .stars:
            drawStarsScene(&context, w: w, h: h, colors: colors, t: t, d: d)
        case .gradient:
            drawGradientScene(&context, w: w, h: h, colors: colors, t: t, d: d)
        case .train:
            drawTrainScene(&context, w: w, h: h, colors: colors, t: t, d: d, pointer: pointer)
        case .lighthouse:
            drawLighthouseScene(&context, w: w, h: h, colors: colors, t: t, d: d)
        case .balloons:
            drawBalloonsScene(&context, w: w, h: h, colors: colors, t: t, d: d)
        case .cat:
            drawCatScene(&context, w: w, h: h, colors: colors, t: t, d: d)
        case .bubbles:
            drawBubblesScene(&context, w: w, h: h, colors: colors, t: t, d: d)
        case .dunes:
            drawDunesScene(&context, w: w, h: h, colors: colors, t: t, d: d)
        case .bamboo:
            drawBambooScene(&context, w: w, h: h, colors: colors, t: t, d: d)
        case .lotus:
            drawLotusScene(&context, w: w, h: h, colors: colors, t: t, d: d)
        }

        // 指针光晕（画在暗角之前，别把白字对比度拉低）
        if let pointer {
            let p = CGPoint(x: pointer.x * w, y: pointer.y * h)
            let radius = max(w, h) * 0.42
            let glow = Gradient(colors: [
                colors.glow.color.opacity(0.18),
                colors.accent.color.opacity(0.08),
                .clear,
            ])
            context.fill(
                Path(ellipseIn: CGRect(x: p.x - radius, y: p.y - radius, width: radius * 2, height: radius * 2)),
                with: .radialGradient(glow, center: p, startRadius: 0, endRadius: radius)
            )
        }

        // 暗角遮罩：白字压在主题上也要读得清（顶部也压够，面板上 / 中部白字密集）
        context.fill(full, with: .linearGradient(
            Gradient(colors: [
                Color.black.opacity(0.16 + 0.10 * d),
                Color.black.opacity(0.28 + 0.18 * d),
            ]),
            startPoint: .zero,
            endPoint: CGPoint(x: 0, y: h)
        ))

        // 边缘装饰
        if edgeDecorations {
            drawEdgeDecorations(&context, w: w, h: h, colors: colors, t: t, d: d, scene: theme.scene)
        }
    }

    // MARK: 场景

    private static func drawPetalsScene(
        _ context: inout GraphicsContext, w: CGFloat, h: CGFloat,
        colors: IslandThemePalette, t: Double, d: Double, pointer: CGPoint?
    ) {
        drawHills(&context, w: w, h: h, color: colors.ground.color, baseline: h * 0.78, amplitude: h * 0.08, phase: 0.6, opacity: 0.85)
        drawHills(&context, w: w, h: h, color: colors.ground.color.opacity(0.55), baseline: h * 0.88, amplitude: h * 0.05, phase: 2.1, opacity: 0.9)
        let count = Int(14 + 22 * d)
        let px = pointer.map { ($0.x - 0.5) * 14 } ?? 0
        let py = pointer.map { ($0.y - 0.5) * 8 } ?? 0
        for i in 0..<count {
            let speed = 8 + rand(i, 2) * 12
            let x = (rand(i, 1) * Double(w) + t * speed + px).truncatingRemainder(dividingBy: Double(w) + 30) - 15
            let y = (rand(i, 3) * Double(h) + t * (12 + rand(i, 4) * 16) + py).truncatingRemainder(dividingBy: Double(h) + 30) - 15
            let r = 2.2 + rand(i, 5) * 2.6
            let angle = t * (0.6 + rand(i, 6)) + rand(i, 7) * 6
            let color = (i % 3 == 0 ? colors.accent2 : colors.accent).color.opacity(0.45 + 0.4 * d)
            context.drawLayer { layer in
                layer.translateBy(x: x, y: y)
                layer.rotate(by: Angle(radians: angle))
                layer.fill(Path(ellipseIn: CGRect(x: -r, y: -r * 0.55, width: r * 2, height: r * 1.1)), with: .color(color))
            }
        }
    }

    private static func drawWavesScene(
        _ context: inout GraphicsContext, w: CGFloat, h: CGFloat,
        colors: IslandThemePalette, t: Double, d: Double
    ) {
        drawStars(&context, w: w, h: h * 0.62, count: Int(18 + 22 * d), colors: colors, t: t, d: d)
        // 月亮
        let moon = CGPoint(x: w * 0.78, y: h * 0.24)
        drawGlowCircle(&context, center: moon, radius: h * 0.075, color: colors.glow.color, glow: colors.glow.color.opacity(0.25))
        // 海面
        let seaTop = h * 0.58
        context.fill(Path(CGRect(x: 0, y: seaTop, width: w, height: h - seaTop)), with: .linearGradient(
            Gradient(colors: [colors.accent.color.opacity(0.22), colors.ground.color.opacity(0.85)]),
            startPoint: CGPoint(x: 0, y: seaTop), endPoint: CGPoint(x: 0, y: h)
        ))
        for band in 0..<3 {
            let baseline = seaTop + CGFloat(band) * h * 0.11
            let phase = t * (0.5 + Double(band) * 0.2) + Double(band) * 1.4
            drawWaveBand(&context, w: w, baseline: baseline, amplitude: h * 0.025, phase: phase,
                         color: colors.accent.color.opacity(0.22 - Double(band) * 0.04))
        }
    }

    private static func drawLeavesScene(
        _ context: inout GraphicsContext, w: CGFloat, h: CGFloat,
        colors: IslandThemePalette, t: Double, d: Double, pointer: CGPoint?
    ) {
        drawHills(&context, w: w, h: h, color: colors.ground.color, baseline: h * 0.8, amplitude: h * 0.09, phase: 1.2, opacity: 0.85)
        let count = Int(12 + 18 * d)
        let px = pointer.map { ($0.x - 0.5) * 12 } ?? 0
        for i in 0..<count {
            let x = (rand(i, 1) * Double(w) + t * (10 + rand(i, 2) * 14) + px).truncatingRemainder(dividingBy: Double(w) + 30) - 15
            let y = (rand(i, 3) * Double(h) + t * (14 + rand(i, 4) * 18)).truncatingRemainder(dividingBy: Double(h) + 30) - 15
            let r = 2.6 + rand(i, 5) * 3.2
            let angle = t * (0.8 + rand(i, 6)) + rand(i, 7) * 6
            let color = (i % 2 == 0 ? colors.accent : colors.accent2).color.opacity(0.5 + 0.35 * d)
            context.drawLayer { layer in
                layer.translateBy(x: x, y: y)
                layer.rotate(by: Angle(radians: angle))
                var leaf = Path()
                leaf.move(to: CGPoint(x: -r, y: 0))
                leaf.addQuadCurve(to: CGPoint(x: r, y: 0), control: CGPoint(x: 0, y: -r * 0.9))
                leaf.addQuadCurve(to: CGPoint(x: -r, y: 0), control: CGPoint(x: 0, y: r * 0.9))
                layer.fill(leaf, with: .color(color))
            }
        }
    }

    private static func drawSnowScene(
        _ context: inout GraphicsContext, w: CGFloat, h: CGFloat,
        colors: IslandThemePalette, t: Double, d: Double, pointer: CGPoint?
    ) {
        drawHills(&context, w: w, h: h, color: colors.ground.color.opacity(0.9), baseline: h * 0.82, amplitude: h * 0.07, phase: 0.4, opacity: 0.9)
        drawHills(&context, w: w, h: h, color: colors.accent2.color.opacity(0.22), baseline: h * 0.88, amplitude: h * 0.04, phase: 1.8, opacity: 0.9)
        let moon = CGPoint(x: w * 0.2, y: h * 0.26)
        drawGlowCircle(&context, center: moon, radius: h * 0.06, color: colors.glow.color, glow: colors.glow.color.opacity(0.2))
        let count = Int(30 + 42 * d)
        let px = pointer.map { ($0.x - 0.5) * 16 } ?? 0
        let py = pointer.map { ($0.y - 0.5) * 8 } ?? 0
        for i in 0..<count {
            let x = (rand(i, 1) * Double(w) + sin(t * 0.5 + Double(i)) * 10 + px).truncatingRemainder(dividingBy: Double(w) + 20) - 10
            let y = (rand(i, 2) * Double(h) + t * (8 + rand(i, 3) * 16) + py).truncatingRemainder(dividingBy: Double(h) + 20) - 10
            let r = 0.9 + rand(i, 4) * 2.2
            let opacity = 0.35 + 0.55 * d
            context.fill(Path(ellipseIn: CGRect(x: x - r, y: y - r, width: r * 2, height: r * 2)),
                         with: .color(colors.glow.color.opacity(opacity)))
        }
    }

    private static func drawLanternsScene(
        _ context: inout GraphicsContext, w: CGFloat, h: CGFloat,
        colors: IslandThemePalette, t: Double, d: Double, pointer: CGPoint?
    ) {
        drawHills(&context, w: w, h: h, color: colors.ground.color, baseline: h * 0.86, amplitude: h * 0.05, phase: 0.8, opacity: 0.9)
        let count = Int(5 + 5 * d)
        for i in 0..<count {
            let x = (0.12 + rand(i, 1) * 0.76) * Double(w)
            let sway = sin(t * 0.6 + Double(i) * 1.3) * 5
            let y = (0.2 + rand(i, 2) * 0.42) * Double(h) + sway
            let r = 7 + rand(i, 3) * 6
            // 吊绳
            var string = Path()
            string.move(to: CGPoint(x: x, y: 0))
            string.addLine(to: CGPoint(x: x + sway * 0.3, y: y - r))
            context.stroke(string, with: .color(colors.accent.color.opacity(0.35)), lineWidth: 1)
            // 光晕
            drawGlowCircle(&context, center: CGPoint(x: x, y: y), radius: r * 1.9,
                           color: colors.accent.color.opacity(0.16), glow: colors.accent.color.opacity(0.22))
            // 灯笼
            let body = Path(roundedRect: CGRect(x: x - r * 0.72, y: y - r, width: r * 1.44, height: r * 1.8), cornerRadius: r * 0.55)
            context.fill(body, with: .color(colors.accent.color.opacity(0.85)))
            context.fill(Path(CGRect(x: x - r * 0.35, y: y - r * 1.15, width: r * 0.7, height: r * 0.22)),
                         with: .color(colors.accent2.color.opacity(0.8)))
            context.fill(Path(CGRect(x: x - r * 0.35, y: y + r * 0.78, width: r * 0.7, height: r * 0.22)),
                         with: .color(colors.accent2.color.opacity(0.8)))
        }
        // 指针停住放一朵小烟花
        if let pointer {
            let p = CGPoint(x: pointer.x * w, y: pointer.y * h)
            for i in 0..<10 {
                let angle = Double(i) / 10 * Double.pi * 2 + t * 0.4
                let inner = 6.0
                let outer = 18.0 + 6.0 * sin(t * 2 + Double(i))
                var ray = Path()
                ray.move(to: CGPoint(x: p.x + cos(angle) * inner, y: p.y + sin(angle) * inner))
                ray.addLine(to: CGPoint(x: p.x + cos(angle) * outer, y: p.y + sin(angle) * outer))
                context.stroke(ray, with: .color(colors.accent2.color.opacity(0.55)), lineWidth: 1.4)
            }
        }
    }

    private static func drawMoonScene(
        _ context: inout GraphicsContext, w: CGFloat, h: CGFloat,
        colors: IslandThemePalette, t: Double, d: Double
    ) {
        drawStars(&context, w: w, h: h * 0.75, count: Int(16 + 20 * d), colors: colors, t: t, d: d)
        let moon = CGPoint(x: w * 0.74, y: h * 0.3)
        drawGlowCircle(&context, center: moon, radius: h * 0.11, color: colors.accent.color, glow: colors.accent.color.opacity(0.28))
        // 云
        for i in 0..<3 {
            let cx = (0.15 + Double(i) * 0.3 + sin(t * 0.15 + Double(i)) * 0.04) * Double(w)
            let cy = (0.42 + Double(i % 2) * 0.1) * Double(h)
            let cw = 90.0 + Double(i) * 20
            let ch = 18.0 + Double(i % 2) * 6
            context.fill(Path(roundedRect: CGRect(x: cx - cw / 2, y: cy - ch / 2, width: cw, height: ch), cornerRadius: ch / 2),
                         with: .color(colors.accent2.color.opacity(0.12)))
        }
        drawHills(&context, w: w, h: h, color: colors.ground.color, baseline: h * 0.86, amplitude: h * 0.06, phase: 0.5, opacity: 0.9)
    }

    private static func drawRainScene(
        _ context: inout GraphicsContext, w: CGFloat, h: CGFloat,
        colors: IslandThemePalette, t: Double, d: Double
    ) {
        // 窗里的暖灯
        let lamp = CGPoint(x: w * 0.22, y: h * 0.62)
        drawGlowCircle(&context, center: lamp, radius: h * 0.16, color: colors.accent.color.opacity(0.18), glow: colors.accent.color.opacity(0.2))
        drawHills(&context, w: w, h: h, color: colors.ground.color, baseline: h * 0.84, amplitude: h * 0.06, phase: 1.1, opacity: 0.9)
        let count = Int(42 + 52 * d)
        for i in 0..<count {
            let x = rand(i, 1) * Double(w)
            let y = (rand(i, 2) * Double(h) + t * (170 + rand(i, 3) * 140)).truncatingRemainder(dividingBy: Double(h) + 30) - 15
            let len = 9 + rand(i, 4) * 14
            var line = Path()
            line.move(to: CGPoint(x: x, y: y))
            line.addLine(to: CGPoint(x: x - len * 0.28, y: y + len))
            context.stroke(line, with: .color(colors.accent2.color.opacity(0.22 + 0.28 * d)), lineWidth: 1)
        }
    }

    private static func drawFirefliesScene(
        _ context: inout GraphicsContext, w: CGFloat, h: CGFloat,
        colors: IslandThemePalette, t: Double, d: Double, pointer: CGPoint?
    ) {
        drawHills(&context, w: w, h: h, color: colors.ground.color, baseline: h * 0.82, amplitude: h * 0.08, phase: 0.9, opacity: 0.9)
        let count = Int(12 + 16 * d)
        let px = pointer.map { ($0.x - 0.5) * 18 } ?? 0
        for i in 0..<count {
            let x = (rand(i, 1) * Double(w) + sin(t * 0.4 + Double(i) * 1.7) * 22 + px).truncatingRemainder(dividingBy: Double(w) + 20) - 10
            let y = (0.35 + rand(i, 2) * 0.5) * Double(h) + cos(t * 0.35 + Double(i)) * 10
            let pulse = 0.55 + 0.45 * sin(t * 1.4 + Double(i) * 2.1)
            let r = 1.6 + rand(i, 3) * 1.8
            drawGlowCircle(&context, center: CGPoint(x: x, y: y), radius: r * 3.2,
                           color: colors.accent2.color.opacity(0.12 * pulse), glow: colors.accent2.color.opacity(0.28 * pulse))
            context.fill(Path(ellipseIn: CGRect(x: x - r, y: y - r, width: r * 2, height: r * 2)),
                         with: .color(colors.glow.color.opacity(0.5 + 0.4 * pulse)))
        }
    }

    private static func drawStarsScene(
        _ context: inout GraphicsContext, w: CGFloat, h: CGFloat,
        colors: IslandThemePalette, t: Double, d: Double
    ) {
        // 银河带
        var band = Path()
        band.move(to: CGPoint(x: 0, y: h * 0.62))
        band.addLine(to: CGPoint(x: w, y: h * 0.18))
        band.addLine(to: CGPoint(x: w, y: h * 0.36))
        band.addLine(to: CGPoint(x: 0, y: h * 0.82))
        band.closeSubpath()
        context.fill(band, with: .linearGradient(
            Gradient(colors: [colors.accent2.color.opacity(0.14), colors.accent.color.opacity(0.05)]),
            startPoint: CGPoint(x: 0, y: h * 0.7), endPoint: CGPoint(x: w, y: h * 0.2)
        ))
        drawStars(&context, w: w, h: h * 0.9, count: Int(34 + 40 * d), colors: colors, t: t, d: d)
        // 偶尔一颗流星
        let cycle = t.truncatingRemainder(dividingBy: 7)
        if cycle < 0.9 {
            let progress = cycle / 0.9
            let sx = w * (0.15 + 0.5 * progress)
            let sy = h * (0.12 + 0.18 * progress)
            var streak = Path()
            streak.move(to: CGPoint(x: sx, y: sy))
            streak.addLine(to: CGPoint(x: sx - 26, y: sy - 10))
            context.stroke(streak, with: .color(colors.glow.color.opacity(0.6 * (1 - progress))), lineWidth: 1.4)
        }
        drawHills(&context, w: w, h: h, color: colors.ground.color, baseline: h * 0.9, amplitude: h * 0.05, phase: 0.2, opacity: 0.9)
    }

    private static func drawGradientScene(
        _ context: inout GraphicsContext, w: CGFloat, h: CGFloat,
        colors: IslandThemePalette, t: Double, d: Double
    ) {
        // 每日一色：三团慢慢挪的柔光
        let blobs: [(IslandThemeRGB, Double, Double, Double)] = [
            (colors.accent, 0.25, 0.35, 0.42),
            (colors.accent2, 0.75, 0.55, 0.38),
            (colors.glow, 0.5, 0.2, 0.3),
        ]
        for (index, blob) in blobs.enumerated() {
            let cx = (blob.1 + sin(t * 0.12 + Double(index) * 1.8) * 0.06) * Double(w)
            let cy = (blob.2 + cos(t * 0.1 + Double(index) * 1.3) * 0.05) * Double(h)
            let radius = blob.3 * Double(max(w, h)) * (0.7 + 0.3 * d)
            let gradient = Gradient(colors: [blob.0.color.opacity(0.35 * d), .clear])
            context.fill(
                Path(ellipseIn: CGRect(x: cx - radius, y: cy - radius, width: radius * 2, height: radius * 2)),
                with: .radialGradient(gradient, center: CGPoint(x: cx, y: cy), startRadius: 0, endRadius: radius)
            )
        }
    }

    private static func drawTrainScene(
        _ context: inout GraphicsContext, w: CGFloat, h: CGFloat,
        colors: IslandThemePalette, t: Double, d: Double, pointer: CGPoint?
    ) {
        drawHills(&context, w: w, h: h, color: colors.ground.color.opacity(0.9), baseline: h * 0.78, amplitude: h * 0.06, phase: 0.3, opacity: 0.9)
        // 雪地
        context.fill(Path(CGRect(x: 0, y: h * 0.8, width: w, height: h * 0.2)),
                     with: .linearGradient(Gradient(colors: [colors.accent2.color.opacity(0.2), colors.ground.color.opacity(0.9)]),
                                           startPoint: CGPoint(x: 0, y: h * 0.8), endPoint: CGPoint(x: 0, y: h)))
        // 列车：几节车厢从右往左慢慢走
        let trainY = h * 0.68
        let trainH = h * 0.12
        let offset = (t * 14).truncatingRemainder(dividingBy: Double(w) + 260) - 130
        for car in 0..<4 {
            let carW = w * 0.2
            let x = CGFloat(Double(w) * 0.1 + Double(car) * (Double(carW) + 8) - offset)
            let rect = CGRect(x: x, y: trainY, width: carW, height: trainH)
            context.fill(Path(roundedRect: rect, cornerRadius: 5), with: .color(colors.ground.color.opacity(0.95)))
            // 车窗
            for window in 0..<4 {
                let wx = rect.minX + 8 + CGFloat(window) * (carW - 16) / 4
                let wRect = CGRect(x: wx, y: rect.minY + trainH * 0.24, width: max(2, (carW - 16) / 4 - 4), height: trainH * 0.34)
                context.fill(Path(roundedRect: wRect, cornerRadius: 2), with: .color(colors.accent2.color.opacity(0.75)))
            }
        }
        // 烟
        for i in 0..<5 {
            let px = w * 0.18 + CGFloat(i) * 16 - CGFloat(offset * 0.2)
            let py = trainY - 10 - CGFloat(i) * 7 - CGFloat(sin(t + Double(i)) * 3)
            let r = 5.0 + CGFloat(i) * 1.6
            context.fill(Path(ellipseIn: CGRect(x: px - r, y: py - r, width: r * 2, height: r * 2)),
                         with: .color(colors.glow.color.opacity(0.10)))
        }
        drawSnowParticles(&context, w: w, h: h, colors: colors, t: t, d: d, pointer: pointer)
    }

    private static func drawLighthouseScene(
        _ context: inout GraphicsContext, w: CGFloat, h: CGFloat,
        colors: IslandThemePalette, t: Double, d: Double
    ) {
        drawStars(&context, w: w, h: h * 0.5, count: Int(14 + 16 * d), colors: colors, t: t, d: d)
        // 海
        let seaTop = h * 0.68
        context.fill(Path(CGRect(x: 0, y: seaTop, width: w, height: h - seaTop)), with: .linearGradient(
            Gradient(colors: [colors.accent2.color.opacity(0.18), colors.ground.color.opacity(0.9)]),
            startPoint: CGPoint(x: 0, y: seaTop), endPoint: CGPoint(x: 0, y: h)
        ))
        // 灯塔
        let baseX = w * 0.24
        let baseY = h * 0.72
        let towerH = h * 0.42
        let topY = baseY - towerH
        var tower = Path()
        tower.move(to: CGPoint(x: baseX - 12, y: baseY))
        tower.addLine(to: CGPoint(x: baseX - 7, y: topY))
        tower.addLine(to: CGPoint(x: baseX + 7, y: topY))
        tower.addLine(to: CGPoint(x: baseX + 12, y: baseY))
        tower.closeSubpath()
        context.fill(tower, with: .color(colors.ground.color.opacity(0.95)))
        context.fill(Path(CGRect(x: baseX - 9, y: topY - 8, width: 18, height: 8)), with: .color(colors.accent.color.opacity(0.85)))
        // 扫过的光束
        let angle = t * 0.55
        let beamLength = max(w, h) * 0.9
        let spread = 0.16
        var beam = Path()
        beam.move(to: CGPoint(x: baseX, y: topY - 4))
        beam.addLine(to: CGPoint(x: baseX + cos(angle - spread) * beamLength, y: topY - 4 + sin(angle - spread) * beamLength))
        beam.addLine(to: CGPoint(x: baseX + cos(angle + spread) * beamLength, y: topY - 4 + sin(angle + spread) * beamLength))
        beam.closeSubpath()
        context.fill(beam, with: .linearGradient(
            Gradient(colors: [colors.accent.color.opacity(0.28 * d), .clear]),
            startPoint: CGPoint(x: baseX, y: topY), endPoint: CGPoint(x: baseX + cos(angle) * beamLength, y: topY + sin(angle) * beamLength)
        ))
        drawGlowCircle(&context, center: CGPoint(x: baseX, y: topY - 4), radius: 10, color: colors.accent.color, glow: colors.accent.color.opacity(0.35))
        for band in 0..<2 {
            drawWaveBand(&context, w: w, baseline: seaTop + CGFloat(band) * h * 0.12, amplitude: h * 0.02,
                         phase: t * 0.5 + Double(band) * 1.2, color: colors.accent2.color.opacity(0.18))
        }
    }

    private static func drawBalloonsScene(
        _ context: inout GraphicsContext, w: CGFloat, h: CGFloat,
        colors: IslandThemePalette, t: Double, d: Double
    ) {
        drawHills(&context, w: w, h: h, color: colors.ground.color, baseline: h * 0.88, amplitude: h * 0.05, phase: 0.7, opacity: 0.85)
        let count = Int(3 + 3 * d)
        for i in 0..<count {
            let x = (0.15 + rand(i, 1) * 0.7) * Double(w) + sin(t * 0.25 + Double(i)) * 14
            let y = (0.22 + rand(i, 2) * 0.38) * Double(h) + cos(t * 0.2 + Double(i) * 1.4) * 8
            let r = 12 + rand(i, 3) * 8
            let color = (i % 2 == 0 ? colors.accent : colors.accent2).color
            context.fill(Path(ellipseIn: CGRect(x: x - r, y: y - r * 1.15, width: r * 2, height: r * 2.3)),
                         with: .color(color.opacity(0.75)))
            context.fill(Path(ellipseIn: CGRect(x: x - r * 0.35, y: y + r * 1.1, width: r * 0.7, height: r * 0.45)),
                         with: .color(colors.ground.color.opacity(0.9)))
            var strings = Path()
            strings.move(to: CGPoint(x: x - r * 0.3, y: y + r * 1.1))
            strings.addLine(to: CGPoint(x: x - r * 0.15, y: y + r * 1.55))
            strings.move(to: CGPoint(x: x + r * 0.3, y: y + r * 1.1))
            strings.addLine(to: CGPoint(x: x + r * 0.15, y: y + r * 1.55))
            context.stroke(strings, with: .color(colors.glow.color.opacity(0.35)), lineWidth: 1)
        }
    }

    private static func drawCatScene(
        _ context: inout GraphicsContext, w: CGFloat, h: CGFloat,
        colors: IslandThemePalette, t: Double, d: Double
    ) {
        drawStars(&context, w: w, h: h * 0.6, count: Int(16 + 18 * d), colors: colors, t: t, d: d)
        let moon = CGPoint(x: w * 0.78, y: h * 0.26)
        drawGlowCircle(&context, center: moon, radius: h * 0.09, color: colors.accent.color, glow: colors.accent.color.opacity(0.25))
        // 屋顶
        let roofY = h * 0.76
        var roof = Path()
        roof.move(to: CGPoint(x: 0, y: h))
        roof.addLine(to: CGPoint(x: 0, y: roofY + 18))
        roof.addLine(to: CGPoint(x: w * 0.28, y: roofY))
        roof.addLine(to: CGPoint(x: w * 0.55, y: roofY + 16))
        roof.addLine(to: CGPoint(x: w * 0.8, y: roofY - 4))
        roof.addLine(to: CGPoint(x: w, y: roofY + 14))
        roof.addLine(to: CGPoint(x: w, y: h))
        roof.closeSubpath()
        context.fill(roof, with: .color(colors.ground.color.opacity(0.95)))
        // 猫：坐在屋顶上，尾巴慢慢摆
        let catX = w * 0.62
        let catY = roofY - 2
        let body = Path(ellipseIn: CGRect(x: catX - 13, y: catY - 26, width: 26, height: 30))
        context.fill(body, with: .color(colors.ground.color.opacity(0.98)))
        let head = Path(ellipseIn: CGRect(x: catX - 10, y: catY - 42, width: 20, height: 18))
        context.fill(head, with: .color(colors.ground.color.opacity(0.98)))
        var ears = Path()
        ears.move(to: CGPoint(x: catX - 9, y: catY - 38))
        ears.addLine(to: CGPoint(x: catX - 8, y: catY - 48))
        ears.addLine(to: CGPoint(x: catX - 2, y: catY - 42))
        ears.move(to: CGPoint(x: catX + 9, y: catY - 38))
        ears.addLine(to: CGPoint(x: catX + 8, y: catY - 48))
        ears.addLine(to: CGPoint(x: catX + 2, y: catY - 42))
        context.fill(ears, with: .color(colors.ground.color.opacity(0.98)))
        var tail = Path()
        tail.move(to: CGPoint(x: catX + 11, y: catY - 6))
        tail.addQuadCurve(to: CGPoint(x: catX + 26, y: catY - 20 + sin(t * 1.2) * 5),
                          control: CGPoint(x: catX + 26, y: catY - 4))
        context.stroke(tail, with: .color(colors.ground.color.opacity(0.98)), lineWidth: 4)
        // 眼睛
        context.fill(Path(ellipseIn: CGRect(x: catX - 5, y: catY - 36, width: 2.4, height: 2.4)), with: .color(colors.accent.color))
        context.fill(Path(ellipseIn: CGRect(x: catX + 3, y: catY - 36, width: 2.4, height: 2.4)), with: .color(colors.accent.color))
    }

    private static func drawBubblesScene(
        _ context: inout GraphicsContext, w: CGFloat, h: CGFloat,
        colors: IslandThemePalette, t: Double, d: Double
    ) {
        // 光柱
        for i in 0..<3 {
            let x = w * (0.2 + CGFloat(i) * 0.3)
            var ray = Path()
            ray.move(to: CGPoint(x: x - 14, y: 0))
            ray.addLine(to: CGPoint(x: x + 14, y: 0))
            ray.addLine(to: CGPoint(x: x + 60, y: h))
            ray.addLine(to: CGPoint(x: x - 60, y: h))
            ray.closeSubpath()
            context.fill(ray, with: .linearGradient(
                Gradient(colors: [colors.glow.color.opacity(0.10), .clear]),
                startPoint: .zero, endPoint: CGPoint(x: 0, y: h)
            ))
        }
        // 鱼群
        for i in 0..<4 {
            let x = (rand(i, 1) * Double(w) + t * (12 + rand(i, 2) * 10)).truncatingRemainder(dividingBy: Double(w) + 80) - 40
            let y = (0.3 + rand(i, 3) * 0.45) * Double(h)
            let r = 7 + rand(i, 4) * 5
            let color = colors.accent2.color.opacity(0.35)
            context.fill(Path(ellipseIn: CGRect(x: x - r, y: y - r * 0.45, width: r * 2, height: r * 0.9)), with: .color(color))
            var tail = Path()
            tail.move(to: CGPoint(x: x - r, y: y))
            tail.addLine(to: CGPoint(x: x - r * 1.7, y: y - r * 0.5))
            tail.addLine(to: CGPoint(x: x - r * 1.7, y: y + r * 0.5))
            tail.closeSubpath()
            context.fill(tail, with: .color(color))
        }
        // 气泡
        let count = Int(18 + 24 * d)
        for i in 0..<count {
            let x = rand(i, 1) * Double(w) + sin(t * 0.6 + Double(i)) * 6
            let y = (rand(i, 2) * Double(h) - t * (10 + rand(i, 3) * 16)).truncatingRemainder(dividingBy: Double(h) + 20)
            let yy = y < 0 ? y + Double(h) + 20 : y
            let r = 1.4 + rand(i, 4) * 3.4
            let rect = CGRect(x: x - r, y: yy - r, width: r * 2, height: r * 2)
            context.stroke(Path(ellipseIn: rect), with: .color(colors.glow.color.opacity(0.35 + 0.3 * d)), lineWidth: 1)
        }
    }

    private static func drawDunesScene(
        _ context: inout GraphicsContext, w: CGFloat, h: CGFloat,
        colors: IslandThemePalette, t: Double, d: Double
    ) {
        // 落日
        let sun = CGPoint(x: w * 0.72, y: h * 0.42)
        drawGlowCircle(&context, center: sun, radius: h * 0.1, color: colors.accent.color, glow: colors.accent.color.opacity(0.3))
        // 沙丘
        drawHills(&context, w: w, h: h, color: colors.accent2.color.opacity(0.35), baseline: h * 0.72, amplitude: h * 0.08, phase: 0.4, opacity: 0.9)
        drawHills(&context, w: w, h: h, color: colors.ground.color.opacity(0.95), baseline: h * 0.86, amplitude: h * 0.06, phase: 1.6, opacity: 0.95)
        // 驼队剪影
        for i in 0..<3 {
            let x = w * (0.2 + CGFloat(i) * 0.14) + CGFloat(sin(t * 0.2 + Double(i)) * 4)
            let y = h * 0.8
            let s = 0.8 + CGFloat(i % 2) * 0.15
            var camel = Path()
            camel.move(to: CGPoint(x: x - 12 * s, y: y))
            camel.addLine(to: CGPoint(x: x - 10 * s, y: y - 10 * s))
            camel.addQuadCurve(to: CGPoint(x: x - 2 * s, y: y - 16 * s), control: CGPoint(x: x - 8 * s, y: y - 17 * s))
            camel.addQuadCurve(to: CGPoint(x: x + 6 * s, y: y - 10 * s), control: CGPoint(x: x + 4 * s, y: y - 17 * s))
            camel.addLine(to: CGPoint(x: x + 8 * s, y: y - 18 * s))
            camel.addLine(to: CGPoint(x: x + 12 * s, y: y - 16 * s))
            camel.addLine(to: CGPoint(x: x + 10 * s, y: y - 10 * s))
            camel.addLine(to: CGPoint(x: x + 12 * s, y: y))
            camel.addLine(to: CGPoint(x: x + 8 * s, y: y))
            camel.addLine(to: CGPoint(x: x + 6 * s, y: y - 8 * s))
            camel.addLine(to: CGPoint(x: x - 4 * s, y: y - 8 * s))
            camel.addLine(to: CGPoint(x: x - 6 * s, y: y))
            camel.closeSubpath()
            context.fill(camel, with: .color(colors.ground.color.opacity(0.98)))
        }
    }

    private static func drawBambooScene(
        _ context: inout GraphicsContext, w: CGFloat, h: CGFloat,
        colors: IslandThemePalette, t: Double, d: Double
    ) {
        // 水面
        let waterTop = h * 0.78
        context.fill(Path(CGRect(x: 0, y: waterTop, width: w, height: h - waterTop)), with: .linearGradient(
            Gradient(colors: [colors.accent2.color.opacity(0.16), colors.ground.color.opacity(0.9)]),
            startPoint: CGPoint(x: 0, y: waterTop), endPoint: CGPoint(x: 0, y: h)
        ))
        // 竹子
        let count = Int(5 + 4 * d)
        for i in 0..<count {
            let x = (0.08 + rand(i, 1) * 0.84) * Double(w)
            let sway = sin(t * 0.5 + Double(i) * 1.2) * 6
            let width = 5 + rand(i, 2) * 4
            var stalk = Path()
            stalk.move(to: CGPoint(x: x, y: h))
            stalk.addQuadCurve(to: CGPoint(x: x + sway, y: 0), control: CGPoint(x: x + sway * 0.4, y: h * 0.5))
            context.stroke(stalk, with: .color(colors.accent.color.opacity(0.45)), lineWidth: width)
            // 竹节
            for node in 1..<5 {
                let ny = h * CGFloat(node) / 5
                let nx = x + sway * (1 - ny / h) * 0.4
                context.fill(Path(CGRect(x: nx - width * 0.6, y: ny, width: width * 1.2, height: 2)),
                             with: .color(colors.ground.color.opacity(0.6)))
            }
            // 叶子
            for leaf in 0..<3 {
                let ly = h * (0.18 + rand(i * 3 + leaf, 3) * 0.4)
                let lx = x + sway * (1 - ly / h) + (leaf % 2 == 0 ? 10 : -10)
                context.drawLayer { layer in
                    layer.translateBy(x: lx, y: ly)
                    layer.rotate(by: Angle(radians: (leaf % 2 == 0 ? 0.5 : -0.5) + sin(t + Double(i)) * 0.1))
                    layer.fill(Path(ellipseIn: CGRect(x: -9, y: -2, width: 18, height: 4)),
                               with: .color(colors.accent2.color.opacity(0.55)))
                }
            }
        }
        drawWaveBand(&context, w: w, baseline: waterTop + 6, amplitude: h * 0.02, phase: t * 0.6, color: colors.accent2.color.opacity(0.2))
    }

    private static func drawLotusScene(
        _ context: inout GraphicsContext, w: CGFloat, h: CGFloat,
        colors: IslandThemePalette, t: Double, d: Double
    ) {
        let waterTop = h * 0.45
        context.fill(Path(CGRect(x: 0, y: waterTop, width: w, height: h - waterTop)), with: .linearGradient(
            Gradient(colors: [colors.accent.color.opacity(0.14), colors.ground.color.opacity(0.9)]),
            startPoint: CGPoint(x: 0, y: waterTop), endPoint: CGPoint(x: 0, y: h)
        ))
        // 荷叶
        for i in 0..<5 {
            let x = (0.12 + rand(i, 1) * 0.76) * Double(w) + sin(t * 0.3 + Double(i)) * 5
            let y = (0.55 + rand(i, 2) * 0.32) * Double(h)
            let rw = 26 + rand(i, 3) * 22
            let rh = rw * 0.42
            context.fill(Path(ellipseIn: CGRect(x: x - rw / 2, y: y - rh / 2, width: rw, height: rh)),
                         with: .color(colors.accent.color.opacity(0.35 + 0.2 * d)))
            context.stroke(Path(ellipseIn: CGRect(x: x - rw / 2, y: y - rh / 2, width: rw, height: rh)),
                           with: .color(colors.accent2.color.opacity(0.25)), lineWidth: 1)
        }
        // 水珠 / 涟漪
        for i in 0..<3 {
            let x = (0.25 + Double(i) * 0.25) * Double(w)
            let y = h * (0.68 + Double(i % 2) * 0.12)
            let r = 10 + CGFloat(sin(t * 0.8 + Double(i)) * 4 + 4)
            context.stroke(Path(ellipseIn: CGRect(x: x - r, y: y - r * 0.35, width: r * 2, height: r * 0.7)),
                           with: .color(colors.glow.color.opacity(0.18)), lineWidth: 1)
        }
        // 荷花
        let fx = w * 0.68
        let fy = h * 0.58
        for i in 0..<5 {
            let angle = -Double.pi / 2 + Double(i - 2) * 0.42
            context.drawLayer { layer in
                layer.translateBy(x: fx, y: fy)
                layer.rotate(by: Angle(radians: angle + Double.pi / 2))
                layer.fill(Path(ellipseIn: CGRect(x: -4, y: -18, width: 8, height: 18)),
                           with: .color(colors.accent2.color.opacity(0.65)))
            }
        }
    }

    // MARK: 通用元素

    private static func drawHills(
        _ context: inout GraphicsContext, w: CGFloat, h: CGFloat,
        color: Color, baseline: CGFloat, amplitude: CGFloat, phase: Double, opacity: Double
    ) {
        var path = Path()
        path.move(to: CGPoint(x: 0, y: h))
        path.addLine(to: CGPoint(x: 0, y: baseline))
        let steps = 4
        let stepW = w / CGFloat(steps)
        for i in 0..<steps {
            let x0 = CGFloat(i) * stepW
            let x1 = x0 + stepW
            let y0 = baseline + CGFloat(sin(phase + Double(i) * 1.7)) * amplitude
            let y1 = baseline + CGFloat(sin(phase + Double(i + 1) * 1.7)) * amplitude
            path.addCurve(
                to: CGPoint(x: x1, y: y1),
                control1: CGPoint(x: x0 + stepW * 0.35, y: y0 - amplitude * 0.6),
                control2: CGPoint(x: x1 - stepW * 0.35, y: y1 + amplitude * 0.4)
            )
        }
        path.addLine(to: CGPoint(x: w, y: h))
        path.closeSubpath()
        context.fill(path, with: .color(color.opacity(opacity)))
    }

    private static func drawWaveBand(
        _ context: inout GraphicsContext, w: CGFloat, baseline: CGFloat,
        amplitude: CGFloat, phase: Double, color: Color
    ) {
        var path = Path()
        path.move(to: CGPoint(x: 0, y: baseline))
        let steps = 24
        for i in 0...steps {
            let x = w * CGFloat(i) / CGFloat(steps)
            let y = baseline + CGFloat(sin(phase + Double(i) * 0.55)) * amplitude
            path.addLine(to: CGPoint(x: x, y: y))
        }
        context.stroke(path, with: .color(color), lineWidth: 1.4)
    }

    private static func drawStars(
        _ context: inout GraphicsContext, w: CGFloat, h: CGFloat,
        count: Int, colors: IslandThemePalette, t: Double, d: Double
    ) {
        for i in 0..<count {
            let x = rand(i, 11) * Double(w)
            let y = rand(i, 12) * Double(h)
            let r = 0.6 + rand(i, 13) * 1.5
            let twinkle = 0.5 + 0.5 * sin(t * (0.6 + rand(i, 14)) + Double(i))
            let opacity = (0.3 + 0.55 * twinkle) * (0.6 + 0.4 * d)
            context.fill(Path(ellipseIn: CGRect(x: x - r, y: y - r, width: r * 2, height: r * 2)),
                         with: .color(colors.glow.color.opacity(opacity)))
        }
    }

    private static func drawSnowParticles(
        _ context: inout GraphicsContext, w: CGFloat, h: CGFloat,
        colors: IslandThemePalette, t: Double, d: Double, pointer: CGPoint?
    ) {
        let count = Int(20 + 30 * d)
        let px = pointer.map { ($0.x - 0.5) * 14 } ?? 0
        for i in 0..<count {
            let x = (rand(i, 21) * Double(w) + sin(t * 0.5 + Double(i)) * 8 + px).truncatingRemainder(dividingBy: Double(w) + 20) - 10
            let y = (rand(i, 22) * Double(h) + t * (8 + rand(i, 23) * 14)).truncatingRemainder(dividingBy: Double(h) + 20) - 10
            let r = 0.8 + rand(i, 24) * 1.8
            context.fill(Path(ellipseIn: CGRect(x: x - r, y: y - r, width: r * 2, height: r * 2)),
                         with: .color(colors.glow.color.opacity(0.35 + 0.45 * d)))
        }
    }

    private static func drawGlowCircle(
        _ context: inout GraphicsContext, center: CGPoint, radius: CGFloat,
        color: Color, glow: Color
    ) {
        let outer = radius * 2.4
        context.fill(
            Path(ellipseIn: CGRect(x: center.x - outer, y: center.y - outer, width: outer * 2, height: outer * 2)),
            with: .radialGradient(Gradient(colors: [glow, .clear]), center: center, startRadius: 0, endRadius: outer)
        )
        context.fill(
            Path(ellipseIn: CGRect(x: center.x - radius, y: center.y - radius, width: radius * 2, height: radius * 2)),
            with: .color(color)
        )
    }

    private static func drawEdgeDecorations(
        _ context: inout GraphicsContext, w: CGFloat, h: CGFloat,
        colors: IslandThemePalette, t: Double, d: Double, scene: IslandThemeSceneKind
    ) {
        // 上沿 / 下沿各一排小亮点：按场景换颜色和形状（雪花 / 花瓣 / 星点）
        let count = Int(14 + 10 * d)
        let color: Color
        switch scene {
        case .snow, .train:
            color = colors.glow.color
        case .petals, .leaves, .bamboo, .lotus:
            color = colors.accent.color
        default:
            color = colors.accent2.color
        }
        for i in 0..<count {
            let x = rand(i, 31) * Double(w)
            let top = i % 2 == 0
            let y = top ? rand(i, 32) * 9 : Double(h) - rand(i, 33) * 9
            let r = 1.0 + rand(i, 34) * 1.8
            let twinkle = 0.6 + 0.4 * sin(t * 1.1 + Double(i) * 1.7)
            context.fill(Path(ellipseIn: CGRect(x: x - r, y: y - r, width: r * 2, height: r * 2)),
                         with: .color(color.opacity(0.35 + 0.35 * d * twinkle)))
        }
        // 上下沿一条很淡的亮边
        context.fill(Path(CGRect(x: 0, y: 0, width: w, height: 1.5)), with: .color(colors.glow.color.opacity(0.10)))
        context.fill(Path(CGRect(x: 0, y: h - 1.5, width: w, height: 1.5)), with: .color(colors.glow.color.opacity(0.08)))
    }

    /// 确定性伪随机：同一索引每帧一样，粒子不会乱跳
    private static func rand(_ index: Int, _ salt: Int) -> Double {
        let value = sin(Double(index * 127 + salt * 311) * 12.9898) * 43758.5453
        return value - floor(value)
    }
}
