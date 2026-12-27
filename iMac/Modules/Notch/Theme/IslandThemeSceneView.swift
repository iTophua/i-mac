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
                        animated: !reduceMotion,
                        artStyle: manager.artStyle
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
    var artStyle: IslandThemeArtStyle = .cinematic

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
                animated: animated,
                artStyle: artStyle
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
        animated: Bool,
        artStyle: IslandThemeArtStyle = .cinematic
    ) {
        guard size.width > 1, size.height > 1 else { return }
        let colors = palette.adjusted(for: timeOfDay).styled(artStyle)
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
        case .pumpkin:
            drawPumpkinScene(&context, w: w, h: h, colors: colors, t: t, d: d)
        case .fireworks:
            drawFireworksScene(&context, w: w, h: h, colors: colors, t: t, d: d)
        case .hearts:
            drawHeartsScene(&context, w: w, h: h, colors: colors, t: t, d: d, pointer: pointer)
        case .clouds:
            drawCloudsScene(&context, w: w, h: h, colors: colors, t: t, d: d)
        case .peaks:
            drawPeaksScene(&context, w: w, h: h, colors: colors, t: t, d: d)
        case .aurora:
            drawAuroraScene(&context, w: w, h: h, colors: colors, t: t, d: d)
        case .waterfall:
            drawWaterfallScene(&context, w: w, h: h, colors: colors, t: t, d: d)
        case .cranes:
            drawCranesScene(&context, w: w, h: h, colors: colors, t: t, d: d)
        case .meadow:
            drawMeadowScene(&context, w: w, h: h, colors: colors, t: t, d: d)
        case .thunder:
            drawThunderScene(&context, w: w, h: h, colors: colors, t: t, d: d)
        case .whale:
            drawWhaleScene(&context, w: w, h: h, colors: colors, t: t, d: d)
        case .forest:
            drawForestScene(&context, w: w, h: h, colors: colors, t: t, d: d)
        case .castle:
            drawCastleScene(&context, w: w, h: h, colors: colors, t: t, d: d)
        case .beanstalk:
            drawBeanstalkScene(&context, w: w, h: h, colors: colors, t: t, d: d)
        case .cards:
            drawCardsScene(&context, w: w, h: h, colors: colors, t: t, d: d)
        case .lamp:
            drawLampScene(&context, w: w, h: h, colors: colors, t: t, d: d)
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

        // 拓墨的纸纹和朱红小印画在暗角之后，才压得住
        if artStyle == .ink {
            drawInkOverlay(&context, w: w, h: h, d: d)
        }

        // 边缘装饰
        if edgeDecorations {
            drawEdgeDecorations(&context, w: w, h: h, colors: colors, t: t, d: d, scene: theme.scene)
        }

        // 点阵：最后把画面切成对齐网格的圆点，圆点外面是纯黑
        if artStyle == .dotMatrix {
            applyDotMatrix(&context, w: w, h: h)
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

    // MARK: 第四批场景（对标 NookX 57 主题里新增的意象）

    private static func drawPumpkinScene(
        _ context: inout GraphicsContext, w: CGFloat, h: CGFloat,
        colors: IslandThemePalette, t: Double, d: Double
    ) {
        drawStars(&context, w: w, h: h * 0.68, count: Int(12 + 12 * d), colors: colors, t: t, d: d)
        let moon = CGPoint(x: w * 0.78, y: h * 0.24)
        drawGlowCircle(&context, center: moon, radius: h * 0.085,
                       color: colors.accent2.color.opacity(0.85), glow: colors.accent2.color.opacity(0.25))
        // 蝙蝠
        for i in 0..<4 {
            let bx = w * CGFloat(0.12 + rand(i, 41) * 0.62 + sin(t * 0.4 + Double(i)) * 0.03)
            let by = h * CGFloat(0.12 + rand(i, 42) * 0.22 + cos(t * 0.5 + Double(i) * 1.4) * 0.02)
            let s = CGFloat(5 + rand(i, 43) * 3)
            var bat = Path()
            bat.move(to: CGPoint(x: bx, y: by))
            bat.addQuadCurve(to: CGPoint(x: bx - s * 2, y: by - s * 0.7), control: CGPoint(x: bx - s, y: by - s * 1.2))
            bat.addQuadCurve(to: CGPoint(x: bx - s * 1.2, y: by + s * 0.1), control: CGPoint(x: bx - s * 1.7, y: by - s * 0.1))
            bat.addQuadCurve(to: CGPoint(x: bx, y: by + s * 0.35), control: CGPoint(x: bx - s * 0.6, y: by + s * 0.5))
            bat.addQuadCurve(to: CGPoint(x: bx + s * 1.2, y: by + s * 0.1), control: CGPoint(x: bx + s * 0.6, y: by + s * 0.5))
            bat.addQuadCurve(to: CGPoint(x: bx + s * 2, y: by - s * 0.7), control: CGPoint(x: bx + s * 1.7, y: by + s * 0.1))
            bat.addQuadCurve(to: CGPoint(x: bx, y: by), control: CGPoint(x: bx + s, y: by - s * 1.2))
            context.fill(bat, with: .color(colors.ground.color.opacity(0.85)))
        }
        drawHills(&context, w: w, h: h, color: colors.ground.color, baseline: h * 0.86, amplitude: h * 0.05, phase: 0.3, opacity: 0.95)
        // 南瓜
        let positions: [CGFloat] = [0.22, 0.5, 0.78]
        for (idx, spot) in positions.enumerated() {
            let cx = w * spot
            let baseY = h * 0.92
            let r = h * CGFloat(0.07 + rand(idx, 44) * 0.022) * (idx == 1 ? 1.15 : 1.0)
            let body = CGRect(x: cx - r * 1.15, y: baseY - r * 1.55, width: r * 2.3, height: r * 1.5)
            drawGlowCircle(&context, center: CGPoint(x: cx, y: baseY - r * 0.8), radius: r * 0.55,
                           color: colors.accent.color.opacity(0.78), glow: colors.accent.color.opacity(0.22))
            context.fill(Path(roundedRect: body, cornerRadius: r * 0.5), with: .color(colors.accent.color.opacity(0.9)))
            context.fill(Path(CGRect(x: cx - r * 0.12, y: body.minY - r * 0.32, width: r * 0.24, height: r * 0.36)),
                         with: .color(colors.ground.color.opacity(0.9)))
            let eyeSize = r * 0.2
            let eyeY = body.minY + r * 0.42
            context.fill(Path(ellipseIn: CGRect(x: cx - r * 0.45, y: eyeY, width: eyeSize, height: eyeSize * 1.2)),
                         with: .color(colors.ground.color.opacity(0.9)))
            context.fill(Path(ellipseIn: CGRect(x: cx + r * 0.25, y: eyeY, width: eyeSize, height: eyeSize * 1.2)),
                         with: .color(colors.ground.color.opacity(0.9)))
            var mouth = Path()
            mouth.move(to: CGPoint(x: cx - r * 0.4, y: eyeY + r * 0.55))
            mouth.addQuadCurve(to: CGPoint(x: cx + r * 0.4, y: eyeY + r * 0.55),
                               control: CGPoint(x: cx, y: eyeY + r * 0.95 + CGFloat(sin(t * 2 + Double(idx)) * 1.2)))
            context.stroke(mouth, with: .color(colors.ground.color.opacity(0.9)), lineWidth: max(1.2, r * 0.12))
        }
    }

    private static func drawFireworksScene(
        _ context: inout GraphicsContext, w: CGFloat, h: CGFloat,
        colors: IslandThemePalette, t: Double, d: Double
    ) {
        drawStars(&context, w: w, h: h * 0.7, count: Int(16 + 16 * d), colors: colors, t: t, d: d)
        let bursts: [(CGFloat, CGFloat, Double)] = [(0.22, 0.34, 0), (0.52, 0.24, 1.1), (0.78, 0.4, 2.2)]
        let cycle = 3.2
        for (i, burst) in bursts.enumerated() {
            let life = ((t * 0.5 + burst.2).truncatingRemainder(dividingBy: cycle)) / cycle
            let radius = h * CGFloat(0.05 + 0.24 * life)
            let fade = max(0, 1 - life)
            let center = CGPoint(x: w * burst.0, y: h * burst.1)
            let color = (i % 2 == 0 ? colors.accent : colors.accent2).color
            drawGlowCircle(&context, center: center, radius: max(1, radius * 0.1),
                           color: color.opacity(0.6 * fade), glow: color.opacity(0.16 * fade))
            for ray in 0..<14 {
                let angle = Double(ray) / 14 * Double.pi * 2 + Double(i) * 0.4
                let inner = radius * 0.35
                let outer = radius * (0.82 + 0.18 * CGFloat(rand(i * 14 + ray, 45)))
                var line = Path()
                line.move(to: CGPoint(x: center.x + cos(angle) * inner, y: center.y + sin(angle) * inner))
                line.addLine(to: CGPoint(x: center.x + cos(angle) * outer, y: center.y + sin(angle) * outer))
                context.stroke(line, with: .color(color.opacity(0.75 * fade)), lineWidth: 1.6)
                context.fill(Path(ellipseIn: CGRect(x: center.x + cos(angle) * outer - 1.5,
                                                   y: center.y + sin(angle) * outer - 1.5,
                                                   width: 3, height: 3)),
                             with: .color(colors.glow.color.opacity(0.8 * fade)))
            }
        }
        drawHills(&context, w: w, h: h, color: colors.ground.color, baseline: h * 0.88, amplitude: h * 0.05, phase: 0.7, opacity: 0.95)
    }

    private static func drawHeartsScene(
        _ context: inout GraphicsContext, w: CGFloat, h: CGFloat,
        colors: IslandThemePalette, t: Double, d: Double, pointer: CGPoint?
    ) {
        drawStars(&context, w: w, h: h * 0.55, count: Int(10 + 12 * d), colors: colors, t: t, d: d)
        drawHills(&context, w: w, h: h, color: colors.ground.color, baseline: h * 0.88, amplitude: h * 0.05, phase: 0.5, opacity: 0.9)
        let px = pointer.map { ($0.x - 0.5) * 14 } ?? 0
        let count = Int(9 + 9 * d)
        for i in 0..<count {
            let x = (rand(i, 46) * Double(w) + sin(t * 0.5 + Double(i) * 1.3) * 14 + Double(px)).truncatingRemainder(dividingBy: Double(w) + 40) - 20
            let y = Double(h) + 20 - (rand(i, 47) * Double(h) + t * (10 + rand(i, 48) * 12)).truncatingRemainder(dividingBy: Double(h) + 50)
            let size = CGFloat(10 + rand(i, 49) * 12)
            let color = (i % 2 == 0 ? colors.accent : colors.accent2).color
            let opacity = 0.35 + 0.45 * d
            context.drawLayer { layer in
                layer.translateBy(x: x, y: y)
                layer.rotate(by: Angle(radians: sin(t * 0.6 + Double(i)) * 0.25))
                layer.fill(heartPath(center: .zero, size: size), with: .color(color.opacity(opacity)))
            }
        }
    }

    private static func heartPath(center: CGPoint, size: CGFloat) -> Path {
        let s = size
        var path = Path()
        path.move(to: CGPoint(x: center.x, y: center.y + s * 0.42))
        path.addCurve(to: CGPoint(x: center.x - s * 0.5, y: center.y - s * 0.05),
                      control1: CGPoint(x: center.x - s * 0.32, y: center.y + s * 0.22),
                      control2: CGPoint(x: center.x - s * 0.58, y: center.y + s * 0.12))
        path.addCurve(to: CGPoint(x: center.x, y: center.y - s * 0.18),
                      control1: CGPoint(x: center.x - s * 0.5, y: center.y - s * 0.38),
                      control2: CGPoint(x: center.x - s * 0.14, y: center.y - s * 0.36))
        path.addCurve(to: CGPoint(x: center.x + s * 0.5, y: center.y - s * 0.05),
                      control1: CGPoint(x: center.x + s * 0.14, y: center.y - s * 0.36),
                      control2: CGPoint(x: center.x + s * 0.5, y: center.y - s * 0.38))
        path.addCurve(to: CGPoint(x: center.x, y: center.y + s * 0.42),
                      control1: CGPoint(x: center.x + s * 0.58, y: center.y + s * 0.12),
                      control2: CGPoint(x: center.x + s * 0.32, y: center.y + s * 0.22))
        path.closeSubpath()
        return path
    }

    private static func drawCloudsScene(
        _ context: inout GraphicsContext, w: CGFloat, h: CGFloat,
        colors: IslandThemePalette, t: Double, d: Double
    ) {
        drawStars(&context, w: w, h: h * 0.5, count: Int(14 + 14 * d), colors: colors, t: t, d: d)
        let moon = CGPoint(x: w * 0.76, y: h * 0.24)
        drawGlowCircle(&context, center: moon, radius: h * 0.075,
                       color: colors.glow.color.opacity(0.85), glow: colors.accent.color.opacity(0.22))
        for band in 0..<4 {
            let baseY = h * (0.42 + CGFloat(band) * 0.14)
            let speed = 4 + Double(band) * 3
            let color = band < 2 ? colors.accent2.color : colors.accent.color
            for i in 0..<5 {
                let x = (rand(i, 51 + band) * Double(w) + t * speed)
                    .truncatingRemainder(dividingBy: Double(w) + 160) - 80
                let cw = CGFloat(70 + rand(i, 52 + band) * 80)
                let ch = CGFloat(12 + rand(i, 53 + band) * 10)
                let alpha = 0.12 + 0.12 * d
                let puffs: [(CGFloat, CGFloat, CGFloat)] = [
                    (-0.28, 0.10, 0.62), (0.26, 0.12, 0.55), (0, -0.18, 0.74), (0, 0, 1.0),
                ]
                for puff in puffs {
                    let pw = cw * puff.2
                    let ph = ch * puff.2
                    let rect = CGRect(x: x + cw * puff.0 - pw / 2, y: baseY + ch * puff.1 - ph / 2, width: pw, height: ph)
                    context.fill(Path(ellipseIn: rect), with: .color(color.opacity(alpha)))
                }
            }
        }
        drawHills(&context, w: w, h: h, color: colors.ground.color, baseline: h * 0.9, amplitude: h * 0.06, phase: 0.4, opacity: 0.95)
    }

    private static func drawPeaksScene(
        _ context: inout GraphicsContext, w: CGFloat, h: CGFloat,
        colors: IslandThemePalette, t: Double, d: Double
    ) {
        drawStars(&context, w: w, h: h * 0.42, count: Int(12 + 14 * d), colors: colors, t: t, d: d)
        let moon = CGPoint(x: w * 0.24, y: h * 0.24)
        drawGlowCircle(&context, center: moon, radius: h * 0.065,
                       color: colors.glow.color.opacity(0.8), glow: colors.accent2.color.opacity(0.22))
        for layer in 0..<3 {
            let baseY = h * (0.64 + CGFloat(layer) * 0.12)
            let peakH = h * (0.36 - CGFloat(layer) * 0.07)
            let peaks = 5 + layer
            let color: Color = layer == 0
                ? colors.accent2.color.opacity(0.26)
                : (layer == 1 ? colors.accent.color.opacity(0.36) : colors.ground.color.opacity(0.97))
            var path = Path()
            path.move(to: CGPoint(x: 0, y: h))
            path.addLine(to: CGPoint(x: 0, y: baseY))
            var tops: [CGPoint] = []
            for i in 0..<peaks {
                let x0 = w * CGFloat(i) / CGFloat(peaks)
                let x1 = w * CGFloat(i + 1) / CGFloat(peaks)
                let mid = (x0 + x1) / 2
                let heightVar = 0.62 + 0.38 * CGFloat(rand(i, 61 + layer))
                let top = CGPoint(x: mid, y: baseY - peakH * heightVar)
                tops.append(top)
                path.addLine(to: top)
                path.addLine(to: CGPoint(x: x1, y: baseY))
            }
            path.addLine(to: CGPoint(x: w, y: h))
            path.closeSubpath()
            context.fill(path, with: .color(color))
            // 最前一层加雪顶（雪山更白，青山偏绿光）
            if layer == 2 {
                for (i, top) in tops.enumerated() {
                    let x0 = w * CGFloat(i) / CGFloat(peaks)
                    let x1 = w * CGFloat(i + 1) / CGFloat(peaks)
                    let capY = top.y + peakH * 0.22
                    var cap = Path()
                    cap.move(to: top)
                    cap.addLine(to: CGPoint(x: top.x + (x1 - top.x) * 0.42, y: capY))
                    cap.addLine(to: CGPoint(x: top.x - (top.x - x0) * 0.42, y: capY))
                    cap.closeSubpath()
                    context.fill(cap, with: .color(colors.glow.color.opacity(0.34)))
                }
            }
        }
        for i in 0..<4 {
            let y = h * (0.58 + CGFloat(i) * 0.09)
            let x = CGFloat((rand(i, 68) * Double(w) + t * (4 + Double(i) * 2))
                .truncatingRemainder(dividingBy: Double(w) + 220)) - 110
            let cw = CGFloat(140 + rand(i, 69) * 80)
            context.fill(Path(roundedRect: CGRect(x: x, y: y, width: cw, height: 9), cornerRadius: 4.5),
                         with: .color(colors.glow.color.opacity(0.10 + 0.05 * d)))
        }
    }

    private static func drawAuroraScene(
        _ context: inout GraphicsContext, w: CGFloat, h: CGFloat,
        colors: IslandThemePalette, t: Double, d: Double
    ) {
        drawStars(&context, w: w, h: h * 0.78, count: Int(20 + 20 * d), colors: colors, t: t, d: d)
        drawHills(&context, w: w, h: h, color: colors.ground.color, baseline: h * 0.88, amplitude: h * 0.05, phase: 0.4, opacity: 0.95)
        let ww = Double(w)
        let hh = Double(h)
        for c in 0..<4 {
            let baseX = (0.08 + Double(c) * 0.24) * ww
            let width = ww * 0.15
            let amp = 7 + rand(c, 81) * 10
            let color = (c % 2 == 0 ? colors.accent : colors.accent2).color
            let steps = 16
            var ribbon = Path()
            for s in 0...steps {
                let p = Double(s) / Double(steps)
                let y = p * hh * 0.72
                let x = baseX + sin(t * 0.6 + p * 4.2 + Double(c) * 1.7) * amp + p * 26
                if s == 0 { ribbon.move(to: CGPoint(x: x, y: y)) } else { ribbon.addLine(to: CGPoint(x: x, y: y)) }
            }
            for s in stride(from: steps, through: 0, by: -1) {
                let p = Double(s) / Double(steps)
                let y = p * hh * 0.72
                let x = baseX + width + sin(t * 0.6 + p * 4.2 + Double(c) * 1.7 + 0.8) * amp + p * 26
                ribbon.addLine(to: CGPoint(x: x, y: y))
            }
            ribbon.closeSubpath()
            context.fill(ribbon, with: .linearGradient(
                Gradient(colors: [color.opacity(0.5 * d), color.opacity(0.18 * d), .clear]),
                startPoint: CGPoint(x: baseX, y: 0),
                endPoint: CGPoint(x: baseX, y: hh * 0.74)
            ))
            for r in 0..<3 {
                let rx = baseX + width * Double(r + 1) / 4
                var ray = Path()
                ray.move(to: CGPoint(x: rx, y: 0))
                ray.addLine(to: CGPoint(x: rx + 6, y: hh * 0.62))
                context.stroke(ray, with: .color(color.opacity(0.12 * d)), lineWidth: 1)
            }
        }
    }

    private static func drawWaterfallScene(
        _ context: inout GraphicsContext, w: CGFloat, h: CGFloat,
        colors: IslandThemePalette, t: Double, d: Double
    ) {
        drawStars(&context, w: w, h: h * 0.4, count: Int(12 + 12 * d), colors: colors, t: t, d: d)
        let ww = Double(w)
        let hh = Double(h)
        // 左崖
        var cliff = Path()
        cliff.move(to: CGPoint(x: 0, y: hh))
        cliff.addLine(to: CGPoint(x: 0, y: hh * 0.34))
        cliff.addLine(to: CGPoint(x: ww * 0.34, y: hh * 0.26))
        cliff.addLine(to: CGPoint(x: ww * 0.45, y: hh * 0.36))
        cliff.addLine(to: CGPoint(x: ww * 0.4, y: hh * 0.6))
        cliff.addLine(to: CGPoint(x: ww * 0.34, y: hh * 0.82))
        cliff.addLine(to: CGPoint(x: ww * 0.5, y: hh))
        cliff.closeSubpath()
        context.fill(cliff, with: .color(colors.ground.color.opacity(0.96)))
        // 右崖
        var cliff2 = Path()
        cliff2.move(to: CGPoint(x: ww, y: hh))
        cliff2.addLine(to: CGPoint(x: ww, y: hh * 0.42))
        cliff2.addLine(to: CGPoint(x: ww * 0.8, y: hh * 0.34))
        cliff2.addLine(to: CGPoint(x: ww * 0.7, y: hh * 0.42))
        cliff2.addLine(to: CGPoint(x: ww * 0.74, y: hh * 0.68))
        cliff2.addLine(to: CGPoint(x: ww * 0.8, y: hh * 0.86))
        cliff2.addLine(to: CGPoint(x: ww * 0.68, y: hh))
        cliff2.closeSubpath()
        context.fill(cliff2, with: .color(colors.ground.color.opacity(0.94)))
        // 瀑布水帘
        let fallTop = hh * 0.3
        let fallLeft = ww * 0.45
        let fallRight = ww * 0.71
        let fallBottom = hh * 0.88
        context.fill(Path(CGRect(x: fallLeft, y: fallTop, width: fallRight - fallLeft, height: fallBottom - fallTop)),
                     with: .linearGradient(
                        Gradient(colors: [colors.accent.color.opacity(0.42), colors.glow.color.opacity(0.24)]),
                        startPoint: CGPoint(x: fallLeft, y: fallTop), endPoint: CGPoint(x: fallRight, y: fallBottom)
                     ))
        for i in 0..<Int(10 + 12 * d) {
            let x = fallLeft + rand(i, 91) * (fallRight - fallLeft)
            let span = fallBottom - fallTop
            let y = fallTop + (rand(i, 92) * span + t * (150 + rand(i, 93) * 120)).truncatingRemainder(dividingBy: span)
            let len = min(fallBottom - y, 16 + rand(i, 94) * 20)
            var line = Path()
            line.move(to: CGPoint(x: x, y: y))
            line.addLine(to: CGPoint(x: x, y: y + len))
            context.stroke(line, with: .color(colors.glow.color.opacity(0.35 + 0.25 * d)), lineWidth: 1.5)
        }
        // 水潭
        let poolTop = hh * 0.84
        context.fill(Path(CGRect(x: 0, y: poolTop, width: ww, height: hh - poolTop)),
                     with: .linearGradient(
                        Gradient(colors: [colors.accent.color.opacity(0.3), colors.ground.color.opacity(0.95)]),
                        startPoint: CGPoint(x: 0, y: poolTop), endPoint: CGPoint(x: 0, y: hh)
                     ))
        drawWaveBand(&context, w: w, baseline: CGFloat(poolTop + 4), amplitude: h * 0.018,
                     phase: t * 0.6, color: colors.accent2.color.opacity(0.22))
        for i in 0..<5 {
            let cx = fallLeft + (fallRight - fallLeft) * rand(i, 95) + sin(t * 0.5 + Double(i)) * 6
            let cy = poolTop - 2 + rand(i, 96) * 8
            let r = 12 + rand(i, 97) * 12
            context.fill(Path(ellipseIn: CGRect(x: cx - r, y: cy - r * 0.5, width: r * 2, height: r)),
                         with: .color(colors.glow.color.opacity(0.10 + 0.08 * d)))
        }
    }

    private static func drawCranesScene(
        _ context: inout GraphicsContext, w: CGFloat, h: CGFloat,
        colors: IslandThemePalette, t: Double, d: Double
    ) {
        drawStars(&context, w: w, h: h * 0.5, count: Int(12 + 12 * d), colors: colors, t: t, d: d)
        let sun = CGPoint(x: w * 0.24, y: h * 0.28)
        drawGlowCircle(&context, center: sun, radius: h * 0.07,
                       color: colors.accent2.color.opacity(0.75), glow: colors.accent2.color.opacity(0.2))
        let waterTop = h * 0.74
        context.fill(Path(CGRect(x: 0, y: waterTop, width: w, height: h - waterTop)),
                     with: .linearGradient(
                        Gradient(colors: [colors.accent.color.opacity(0.2), colors.ground.color.opacity(0.95)]),
                        startPoint: CGPoint(x: 0, y: waterTop), endPoint: CGPoint(x: 0, y: h)
                     ))
        drawWaveBand(&context, w: w, baseline: waterTop + 5, amplitude: h * 0.015,
                     phase: t * 0.5, color: colors.accent2.color.opacity(0.22))
        let count = Int(3 + 2 * d)
        for i in 0..<count {
            let x = w * CGFloat(0.14 + rand(i, 141) * 0.68 + sin(t * 0.22 + Double(i)) * 0.05)
            let y = h * CGFloat(0.3 + rand(i, 142) * 0.26 + cos(t * 0.3 + Double(i) * 1.5) * 0.02)
            let size = h * CGFloat(0.22 + rand(i, 143) * 0.1)
            drawCrane(&context, center: CGPoint(x: x, y: y), size: size,
                      phase: Double(i) * 1.7, t: t,
                      color: (i % 2 == 0 ? colors.accent : colors.glow).color.opacity(0.92))
        }
    }

    private static func drawCrane(
        _ context: inout GraphicsContext, center: CGPoint, size: CGFloat,
        phase: Double, t: Double, color: Color
    ) {
        let flap = CGFloat(sin(t * 2.4 + phase))
        let body = Path(ellipseIn: CGRect(x: center.x - size * 0.5, y: center.y - size * 0.16,
                                          width: size, height: size * 0.32))
        context.fill(body, with: .color(color))
        var neck = Path()
        neck.move(to: CGPoint(x: center.x + size * 0.34, y: center.y - size * 0.04))
        neck.addQuadCurve(to: CGPoint(x: center.x + size * 0.86, y: center.y - size * 0.26),
                          control: CGPoint(x: center.x + size * 0.62, y: center.y - size * 0.28))
        context.stroke(neck, with: .color(color), lineWidth: max(1.4, size * 0.07))
        var beak = Path()
        beak.move(to: CGPoint(x: center.x + size * 0.86, y: center.y - size * 0.26))
        beak.addLine(to: CGPoint(x: center.x + size * 1.06, y: center.y - size * 0.22))
        context.stroke(beak, with: .color(color), lineWidth: max(1, size * 0.04))
        var legs = Path()
        legs.move(to: CGPoint(x: center.x - size * 0.15, y: center.y + size * 0.12))
        legs.addLine(to: CGPoint(x: center.x - size * 0.5, y: center.y + size * 0.34))
        legs.move(to: CGPoint(x: center.x - size * 0.05, y: center.y + size * 0.12))
        legs.addLine(to: CGPoint(x: center.x - size * 0.36, y: center.y + size * 0.38))
        context.stroke(legs, with: .color(color.opacity(0.7)), lineWidth: max(0.8, size * 0.03))
        for side in [-1.0, 1.0] {
            var wing = Path()
            wing.move(to: CGPoint(x: center.x - size * 0.1, y: center.y - size * 0.05))
            wing.addQuadCurve(
                to: CGPoint(x: center.x - size * (0.42 + 0.12 * flap), y: center.y - size * (0.45 + 0.32 * flap * CGFloat(side))),
                control: CGPoint(x: center.x - size * 0.3, y: center.y - size * (0.25 + 0.1 * flap))
            )
            context.stroke(wing, with: .color(color.opacity(0.85)), lineWidth: max(1.2, size * 0.055))
        }
    }

    private static func drawMeadowScene(
        _ context: inout GraphicsContext, w: CGFloat, h: CGFloat,
        colors: IslandThemePalette, t: Double, d: Double
    ) {
        drawStars(&context, w: w, h: h * 0.45, count: Int(12 + 12 * d), colors: colors, t: t, d: d)
        let sun = CGPoint(x: w * 0.76, y: h * 0.3)
        drawGlowCircle(&context, center: sun, radius: h * 0.07,
                       color: colors.accent.color.opacity(0.75), glow: colors.accent.color.opacity(0.22))
        drawHills(&context, w: w, h: h, color: colors.accent2.color.opacity(0.32), baseline: h * 0.64, amplitude: h * 0.07, phase: 0.4, opacity: 0.9)
        drawHills(&context, w: w, h: h, color: colors.accent.color.opacity(0.28), baseline: h * 0.78, amplitude: h * 0.06, phase: 1.6, opacity: 0.9)
        drawHills(&context, w: w, h: h, color: colors.ground.color, baseline: h * 0.9, amplitude: h * 0.04, phase: 2.7, opacity: 0.95)
        let ww = Double(w)
        let hh = Double(h)
        let bladeCount = Int(30 + 46 * d)
        for i in 0..<bladeCount {
            let x = rand(i, 101) * ww
            let baseY = hh * (0.72 + rand(i, 102) * 0.22)
            let len = 6 + rand(i, 103) * 12
            let sway = sin(t * 1.1 + x * 0.02 + Double(i)) * 3
            var blade = Path()
            blade.move(to: CGPoint(x: x, y: baseY))
            blade.addQuadCurve(to: CGPoint(x: x + sway, y: baseY - len),
                               control: CGPoint(x: x + sway * 0.3, y: baseY - len * 0.6))
            let color = i % 3 == 0 ? colors.accent.color : colors.accent2.color
            context.stroke(blade, with: .color(color.opacity(0.35 + 0.25 * d)), lineWidth: 1)
        }
    }

    private static func drawThunderScene(
        _ context: inout GraphicsContext, w: CGFloat, h: CGFloat,
        colors: IslandThemePalette, t: Double, d: Double
    ) {
        // 乌云
        for i in 0..<6 {
            let cx = w * CGFloat(0.06 + rand(i, 111) * 0.88)
            let cy = h * CGFloat(0.08 + rand(i, 112) * 0.18)
            let cw = CGFloat(100 + rand(i, 113) * 90)
            let ch = CGFloat(26 + rand(i, 114) * 18)
            context.fill(Path(ellipseIn: CGRect(x: cx - cw / 2, y: cy - ch / 2, width: cw, height: ch)),
                         with: .color(colors.ground.color.opacity(0.88)))
        }
        drawHills(&context, w: w, h: h, color: colors.ground.color, baseline: h * 0.86, amplitude: h * 0.06, phase: 0.9, opacity: 0.96)
        // 雨
        let count = Int(34 + 40 * d)
        for i in 0..<count {
            let x = rand(i, 115) * Double(w)
            let y = (rand(i, 116) * Double(h) + t * (160 + rand(i, 117) * 130)).truncatingRemainder(dividingBy: Double(h) + 30) - 15
            let len = 8 + rand(i, 118) * 12
            var line = Path()
            line.move(to: CGPoint(x: x, y: y))
            line.addLine(to: CGPoint(x: x - len * 0.28, y: y + len))
            context.stroke(line, with: .color(colors.accent2.color.opacity(0.2 + 0.24 * d)), lineWidth: 1)
        }
        // 闪电：每 3.4 秒劈一下，位置隔一次换一边
        let phase = t.truncatingRemainder(dividingBy: 3.4)
        if phase < 0.4 {
            let fade = 1 - phase / 0.4
            let seed = Int(t / 3.4)
            let bx = w * CGFloat(0.28 + 0.44 * rand(seed, 119))
            var bolt = Path()
            var x = bx
            var y = h * 0.2
            bolt.move(to: CGPoint(x: x, y: y))
            for s in 1...6 {
                x += CGFloat(rand(seed * 7 + s, 120) - 0.5) * 26
                y += h * 0.092
                bolt.addLine(to: CGPoint(x: x, y: y))
            }
            context.stroke(bolt, with: .color(colors.accent.color.opacity(0.38 * fade)), lineWidth: 5)
            context.stroke(bolt, with: .color(colors.glow.color.opacity(0.9 * fade)), lineWidth: 2)
        }
    }

    private static func drawWhaleScene(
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
        let whaleX = w * CGFloat(0.5 + 0.06 * sin(t * 0.16))
        let whaleY = h * 0.56
        let s = h * 0.2
        context.drawLayer { layer in
            layer.translateBy(x: whaleX, y: whaleY)
            layer.rotate(by: Angle(radians: sin(t * 0.3) * 0.05))
            layer.fill(Path(ellipseIn: CGRect(x: -s * 1.5, y: -s * 0.55, width: s * 2.5, height: s * 1.1)),
                       with: .color(colors.accent2.color.opacity(0.52)))
            var tail = Path()
            tail.move(to: CGPoint(x: s * 0.8, y: -s * 0.1))
            tail.addQuadCurve(to: CGPoint(x: s * 1.72, y: -s * 0.78), control: CGPoint(x: s * 1.22, y: -s * 0.22))
            tail.addQuadCurve(to: CGPoint(x: s * 1.58, y: s * 0.04), control: CGPoint(x: s * 1.52, y: -s * 0.36))
            tail.addQuadCurve(to: CGPoint(x: s * 0.8, y: s * 0.24), control: CGPoint(x: s * 1.18, y: s * 0.25))
            tail.closeSubpath()
            layer.fill(tail, with: .color(colors.accent2.color.opacity(0.48)))
            layer.fill(Path(ellipseIn: CGRect(x: -s * 1.15, y: s * 0.1, width: s * 1.7, height: s * 0.3)),
                       with: .color(colors.glow.color.opacity(0.16)))
            layer.fill(Path(ellipseIn: CGRect(x: -s * 0.95, y: -s * 0.12, width: s * 0.1, height: s * 0.1)),
                       with: .color(colors.glow.color.opacity(0.8)))
        }
        // 气泡
        let count = Int(16 + 20 * d)
        for i in 0..<count {
            let x = rand(i, 121) * Double(w) + sin(t * 0.6 + Double(i)) * 6
            let y = (rand(i, 122) * Double(h) - t * (10 + rand(i, 123) * 16))
                .truncatingRemainder(dividingBy: Double(h) + 20)
            let yy = y < 0 ? y + Double(h) + 20 : y
            let r = 1.4 + rand(i, 124) * 3.2
            context.stroke(Path(ellipseIn: CGRect(x: x - r, y: yy - r, width: r * 2, height: r * 2)),
                           with: .color(colors.glow.color.opacity(0.3 + 0.25 * d)), lineWidth: 1)
        }
        drawWaveBand(&context, w: w, baseline: h * 0.9, amplitude: h * 0.02,
                     phase: t * 0.5, color: colors.accent.color.opacity(0.22))
    }

    private static func drawForestScene(
        _ context: inout GraphicsContext, w: CGFloat, h: CGFloat,
        colors: IslandThemePalette, t: Double, d: Double
    ) {
        drawStars(&context, w: w, h: h * 0.55, count: Int(14 + 16 * d), colors: colors, t: t, d: d)
        let moon = CGPoint(x: w * 0.76, y: h * 0.24)
        drawGlowCircle(&context, center: moon, radius: h * 0.07,
                       color: colors.accent2.color.opacity(0.8), glow: colors.accent2.color.opacity(0.22))
        drawHills(&context, w: w, h: h, color: colors.ground.color, baseline: h * 0.86, amplitude: h * 0.05, phase: 0.6, opacity: 0.95)
        let ww = Double(w)
        let hh = Double(h)
        let treeCount = Int(7 + 5 * d)
        for i in 0..<treeCount {
            let x = (0.04 + rand(i, 125) * 0.92) * ww
            let baseY = hh * (0.82 + rand(i, 126) * 0.06)
            let treeH = hh * (0.22 + rand(i, 127) * 0.2)
            let treeW = treeH * 0.52
            let color = colors.ground.color.opacity(0.98)
            for tier in 0..<3 {
                let ty = baseY - treeH * Double(tier) / 3
                let tw = treeW * Double(3 - tier) / 3
                var tri = Path()
                tri.move(to: CGPoint(x: x, y: ty - treeH * 0.4))
                tri.addLine(to: CGPoint(x: x - tw * 0.5, y: ty))
                tri.addLine(to: CGPoint(x: x + tw * 0.5, y: ty))
                tri.closeSubpath()
                context.fill(tri, with: .color(color))
            }
            context.fill(Path(CGRect(x: x - 2, y: baseY - 4, width: 4, height: 12)), with: .color(color))
        }
        // 小屋 + 暖窗
        let houseX = ww * 0.62
        let houseY = hh * 0.86
        let hw = hh * 0.2
        let bh = hh * 0.14
        context.fill(Path(CGRect(x: houseX - hw / 2, y: houseY - bh, width: hw, height: bh)),
                     with: .color(colors.ground.color.opacity(0.98)))
        var roof = Path()
        roof.move(to: CGPoint(x: houseX - hw * 0.62, y: houseY - bh))
        roof.addLine(to: CGPoint(x: houseX, y: houseY - bh * 1.78))
        roof.addLine(to: CGPoint(x: houseX + hw * 0.62, y: houseY - bh))
        roof.closeSubpath()
        context.fill(roof, with: .color(colors.ground.color.opacity(0.98)))
        let winRect = CGRect(x: houseX - hw * 0.16, y: houseY - bh * 0.76, width: hw * 0.32, height: bh * 0.42)
        drawGlowCircle(&context, center: CGPoint(x: winRect.midX, y: winRect.midY), radius: 3,
                       color: colors.accent.color.opacity(0.95), glow: colors.accent.color.opacity(0.25))
        context.fill(Path(roundedRect: winRect, cornerRadius: 1.5), with: .color(colors.accent.color.opacity(0.9)))
    }

    private static func drawCastleScene(
        _ context: inout GraphicsContext, w: CGFloat, h: CGFloat,
        colors: IslandThemePalette, t: Double, d: Double
    ) {
        drawStars(&context, w: w, h: h * 0.7, count: Int(18 + 18 * d), colors: colors, t: t, d: d)
        let moon = CGPoint(x: w * 0.78, y: h * 0.24)
        drawGlowCircle(&context, center: moon, radius: h * 0.08,
                       color: colors.accent2.color.opacity(0.8), glow: colors.accent2.color.opacity(0.22))
        drawHills(&context, w: w, h: h, color: colors.ground.color, baseline: h * 0.86, amplitude: h * 0.05, phase: 0.4, opacity: 0.96)
        let ww = Double(w)
        let hh = Double(h)
        let cx = ww * 0.52
        let baseY = hh * 0.87
        let bodyW = ww * 0.24
        let bodyH = hh * 0.26
        let wallColor = colors.ground.color.opacity(0.97)
        context.fill(Path(CGRect(x: cx - bodyW / 2, y: baseY - bodyH, width: bodyW, height: bodyH)), with: .color(wallColor))
        // 城垛
        let teeth = 5
        for i in 0..<teeth {
            let tw = bodyW / CGFloat(teeth) * 0.55
            let tx = cx - bodyW / 2 + bodyW * CGFloat(i) / CGFloat(teeth)
            context.fill(Path(CGRect(x: tx, y: baseY - bodyH - hh * 0.035, width: tw, height: hh * 0.04)), with: .color(wallColor))
        }
        // 四座塔楼
        let towers: [(CGFloat, CGFloat, CGFloat)] = [(-0.62, 0.4, 0.08), (-0.3, 0.5, 0.07), (0.3, 0.48, 0.07), (0.62, 0.38, 0.08)]
        for (offset, heightRatio, widthRatio) in towers {
            let tx = cx + bodyW * offset
            let tw = ww * widthRatio
            let th = hh * heightRatio
            context.fill(Path(CGRect(x: tx - tw / 2, y: baseY - th, width: tw, height: th)), with: .color(wallColor))
            var roof = Path()
            roof.move(to: CGPoint(x: tx - tw * 0.72, y: baseY - th))
            roof.addLine(to: CGPoint(x: tx, y: baseY - th - tw * 1.4))
            roof.addLine(to: CGPoint(x: tx + tw * 0.72, y: baseY - th))
            roof.closeSubpath()
            context.fill(roof, with: .color(colors.accent2.color.opacity(0.55)))
            let win = CGRect(x: tx - tw * 0.16, y: baseY - th + tw * 0.5, width: tw * 0.32, height: tw * 0.55)
            drawGlowCircle(&context, center: CGPoint(x: win.midX, y: win.midY), radius: 1.5,
                           color: colors.accent.color.opacity(0.95), glow: colors.accent.color.opacity(0.25))
            context.fill(Path(roundedRect: win, cornerRadius: 1), with: .color(colors.accent.color.opacity(0.9)))
        }
        // 城门暖光
        let gate = CGRect(x: cx - ww * 0.035, y: baseY - bodyH * 0.62, width: ww * 0.07, height: bodyH * 0.62)
        context.fill(Path(roundedRect: gate, cornerRadius: gate.width / 2), with: .color(colors.accent.color.opacity(0.55)))
    }

    private static func drawBeanstalkScene(
        _ context: inout GraphicsContext, w: CGFloat, h: CGFloat,
        colors: IslandThemePalette, t: Double, d: Double
    ) {
        drawStars(&context, w: w, h: h * 0.8, count: Int(16 + 16 * d), colors: colors, t: t, d: d)
        let ww = Double(w)
        let hh = Double(h)
        for i in 0..<4 {
            let cx = (0.1 + rand(i, 128) * 0.8 + sin(t * 0.2 + Double(i)) * 0.03) * ww
            let cy = (0.12 + rand(i, 129) * 0.16) * hh
            let r = 40 + rand(i, 130) * 30
            context.fill(Path(ellipseIn: CGRect(x: cx - r, y: cy - r * 0.4, width: r * 2, height: r * 0.8)),
                         with: .color(colors.accent2.color.opacity(0.14)))
        }
        var stalk = Path()
        for s in 0...24 {
            let p = Double(s) / 24
            let x = ww * (0.2 + 0.56 * p) + sin(p * 6 + t * 0.3) * ww * 0.03
            let y = hh * (1.02 - 1.06 * p)
            if s == 0 { stalk.move(to: CGPoint(x: x, y: y)) } else { stalk.addLine(to: CGPoint(x: x, y: y)) }
        }
        context.stroke(stalk, with: .color(colors.accent.color.opacity(0.8)), lineWidth: max(4, h * 0.035))
        for i in 2..<20 {
            let p = Double(i) / 20
            let x = ww * (0.2 + 0.56 * p) + sin(p * 6 + t * 0.3) * ww * 0.03
            let y = hh * (1.02 - 1.06 * p)
            let side: CGFloat = i % 2 == 0 ? 1 : -1
            let leafW = hh * CGFloat(0.11 + 0.04 * sin(Double(i)))
            let rot = Double(side) * (0.45 + 0.15 * sin(t * 0.8 + Double(i)))
            context.drawLayer { layer in
                layer.translateBy(x: x, y: y)
                layer.rotate(by: Angle(radians: rot))
                layer.fill(Path(ellipseIn: CGRect(x: side > 0 ? 0 : -leafW, y: -leafW * 0.28,
                                                  width: leafW, height: leafW * 0.56)),
                           with: .color(colors.accent2.color.opacity(0.58)))
            }
        }
    }

    private static func drawCardsScene(
        _ context: inout GraphicsContext, w: CGFloat, h: CGFloat,
        colors: IslandThemePalette, t: Double, d: Double
    ) {
        drawStars(&context, w: w, h: h * 0.8, count: Int(14 + 14 * d), colors: colors, t: t, d: d)
        let ww = Double(w)
        let hh = Double(h)
        let count = Int(6 + 5 * d)
        for i in 0..<count {
            let x = ((rand(i, 131) * ww + sin(t * 0.5 + Double(i)) * 20).truncatingRemainder(dividingBy: ww + 40)) - 20
            let y = ((rand(i, 132) * hh + t * (14 + rand(i, 133) * 16)).truncatingRemainder(dividingBy: hh + 50)) - 25
            let cw = CGFloat(12 + rand(i, 134) * 10)
            let ch = cw * 1.4
            let angle = (rand(i, 135) - 0.5) * 2.0 + t * (0.3 + rand(i, 136) * 0.4)
            let isRed = i % 2 == 0
            context.drawLayer { layer in
                layer.translateBy(x: x, y: y)
                layer.rotate(by: Angle(radians: angle))
                let rect = CGRect(x: -cw / 2, y: -ch / 2, width: cw, height: ch)
                layer.fill(Path(roundedRect: rect, cornerRadius: 2.5), with: .color(colors.glow.color.opacity(0.85)))
                let pip: Color = isRed
                    ? Color(red: 0.8, green: 0.18, blue: 0.2, opacity: 0.85)
                    : colors.ground.color.opacity(0.85)
                layer.fill(Path(ellipseIn: CGRect(x: -cw * 0.16, y: -ch * 0.24, width: cw * 0.32, height: cw * 0.32)),
                           with: .color(pip))
                layer.fill(Path(ellipseIn: CGRect(x: -cw * 0.32, y: -ch * 0.38, width: cw * 0.14, height: cw * 0.14)),
                           with: .color(pip))
                layer.fill(Path(ellipseIn: CGRect(x: cw * 0.18, y: ch * 0.22, width: cw * 0.14, height: cw * 0.14)),
                           with: .color(pip))
            }
        }
    }

    private static func drawLampScene(
        _ context: inout GraphicsContext, w: CGFloat, h: CGFloat,
        colors: IslandThemePalette, t: Double, d: Double
    ) {
        drawStars(&context, w: w, h: h * 0.6, count: Int(18 + 18 * d), colors: colors, t: t, d: d)
        drawHills(&context, w: w, h: h, color: colors.accent2.color.opacity(0.3), baseline: h * 0.74, amplitude: h * 0.07, phase: 0.4, opacity: 0.9)
        drawHills(&context, w: w, h: h, color: colors.ground.color, baseline: h * 0.88, amplitude: h * 0.06, phase: 1.5, opacity: 0.95)
        let lx = w * 0.52
        let ly = h * 0.6
        let s = h * 0.16
        drawGlowCircle(&context, center: CGPoint(x: lx, y: ly), radius: s * 0.5,
                       color: colors.accent.color.opacity(0.88), glow: colors.accent.color.opacity(0.3))
        let bodyColor = colors.accent2.color.opacity(0.68)
        context.fill(Path(ellipseIn: CGRect(x: lx - s * 0.9, y: ly - s * 0.35, width: s * 1.8, height: s * 0.9)),
                     with: .color(bodyColor))
        context.fill(Path(roundedRect: CGRect(x: lx - s * 0.6, y: ly + s * 0.52, width: s * 1.2, height: s * 0.2), cornerRadius: s * 0.08),
                     with: .color(bodyColor))
        var spout = Path()
        spout.move(to: CGPoint(x: lx + s * 0.8, y: ly - s * 0.05))
        spout.addQuadCurve(to: CGPoint(x: lx + s * 1.75, y: ly - s * 0.4), control: CGPoint(x: lx + s * 1.4, y: ly - s * 0.1))
        spout.addQuadCurve(to: CGPoint(x: lx + s * 0.7, y: ly + s * 0.2), control: CGPoint(x: lx + s * 1.2, y: ly + s * 0.2))
        spout.closeSubpath()
        context.fill(spout, with: .color(bodyColor))
        var handle = Path()
        handle.addArc(center: CGPoint(x: lx - s * 0.95, y: ly), radius: s * 0.35,
                      startAngle: .degrees(70), endAngle: .degrees(290), clockwise: false)
        context.stroke(handle, with: .color(bodyColor), lineWidth: s * 0.12)
        for i in 0..<3 {
            let p = (t * 0.35 + Double(i) / 3).truncatingRemainder(dividingBy: 1.0)
            let wx = lx + CGFloat(sin(p * 6 + Double(i))) * 6
            let wy = ly - s * CGFloat(0.6 + p * 1.6)
            context.fill(Path(ellipseIn: CGRect(x: wx - 2.5, y: wy - 2.5, width: 5, height: 5)),
                         with: .color(colors.glow.color.opacity(0.35 * (1 - p))))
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

    // MARK: 画风

    /// 拓墨画风：暗纸底的纤维、墨晕和右上角一点朱红小印
    private static func drawInkOverlay(
        _ context: inout GraphicsContext, w: CGFloat, h: CGFloat, d: Double
    ) {
        for i in 0..<Int(10 + 14 * d) {
            let y = rand(i, 71) * Double(h)
            let x = rand(i, 72) * Double(w)
            let len = 18 + rand(i, 73) * 60
            var fiber = Path()
            fiber.move(to: CGPoint(x: x, y: y))
            fiber.addLine(to: CGPoint(x: x + len, y: y + (rand(i, 74) - 0.5) * 3))
            context.stroke(fiber, with: .color(Color(red: 0.93, green: 0.89, blue: 0.82, opacity: 0.06 + 0.05 * d)), lineWidth: 0.8)
        }
        for i in 0..<3 {
            let cx = (0.2 + rand(i, 75) * 0.6) * Double(w)
            let cy = (0.3 + rand(i, 76) * 0.4) * Double(h)
            let r = CGFloat(40 + rand(i, 77) * 70)
            context.fill(
                Path(ellipseIn: CGRect(x: cx - r, y: cy - r * 0.5, width: r * 2, height: r)),
                with: .radialGradient(
                    Gradient(colors: [Color(red: 0.88, green: 0.84, blue: 0.76, opacity: 0.06 * d), .clear]),
                    center: CGPoint(x: cx, y: cy), startRadius: 0, endRadius: r
                )
            )
        }
        // 一点朱红：右上角小印（离右边 23pt 起，给设置页预览卡的选中勾留位置）
        let seal = CGRect(x: w - 34, y: 14, width: 11, height: 11)
        context.fill(Path(roundedRect: seal, cornerRadius: 2),
                     with: .color(Color(red: 0.78, green: 0.22, blue: 0.18, opacity: 0.9)))
        context.stroke(Path(roundedRect: seal.insetBy(dx: 2, dy: 2), cornerRadius: 1),
                       with: .color(Color(red: 0.97, green: 0.91, blue: 0.84, opacity: 0.7)), lineWidth: 0.8)
    }

    /// 点阵蒙版按画布尺寸缓存：画面每帧重绘时不用把上千个椭圆 Path 重新拼一遍
    private final class DotMaskBox {
        let path: Path
        init(_ path: Path) { self.path = path }
    }
    private static let dotMaskCache: NSCache<NSString, DotMaskBox> = {
        let cache = NSCache<NSString, DotMaskBox>()
        cache.countLimit = 12
        return cache
    }()

    /// 点阵画风：把画面按对齐的网格裁成一粒粒圆点（网格外纯黑，像点阵屏）
    private static func applyDotMatrix(_ context: inout GraphicsContext, w: CGFloat, h: CGFloat) {
        // 半像素一档做键：画布尺寸稳定时一直命中同一份蒙版
        let key = "\(Int((w * 2).rounded()))x\(Int((h * 2).rounded()))" as NSString
        let mask: Path
        if let cached = dotMaskCache.object(forKey: key) {
            mask = cached.path
        } else {
            // 网格密度跟画布宽成比例（岛展开 68 列）；小预览卡设 3pt 下限，点才看得清
            let spacing = max(w / 68, 3.0)
            let radius = spacing * 0.34
            var path = Path()
            path.addRect(CGRect(x: 0, y: 0, width: w, height: h))
            var y = spacing * 0.5
            while y < h {
                var x = spacing * 0.5
                while x < w {
                    path.addEllipse(in: CGRect(x: x - radius, y: y - radius, width: radius * 2, height: radius * 2))
                    x += spacing
                }
                y += spacing
            }
            mask = path
            dotMaskCache.setObject(DotMaskBox(path), forKey: key)
        }
        context.fill(mask, with: .color(.black), style: FillStyle(eoFill: true))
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
