import AppKit
import Combine
import SwiftUI

/// 展开态主题背景：只在岛展开且主题开着时画；收起时透明（露出岛体底色）。
/// 主题画在岛体底色之上；刘海屏上传入 `notchAvoidTop`（物理刘海那条的高度），主题避开刘海两侧
/// （顶上那一条留底色，纯黑时和刘海连成一体），主题内容从下面淡入。
/// 指针位置由 `IslandPointerTracker` 报上来（归一化 0…1，左上角原点），关掉「指针互动」时不传
struct IslandThemeBackdrop: View {
    let isOpen: Bool
    /// 刘海屏上主题要避开的高度（0 = 外接屏 / 无刘海屏，主题铺满整个岛面）
    var notchAvoidTop: CGFloat = 0
    @ObservedObject private var manager = IslandThemeManager.shared
    @State private var pointer: CGPoint?
    @State private var lastPointerUpdate = Date.distantPast
    @StateObject private var snowGround = IslandSnowGroundState()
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
                        artStyle: manager.artStyle,
                        snowBank: manager.activeTheme.scene == .snow
                            ? snowGround.profile(at: context.date.timeIntervalSinceReferenceDate)
                            : nil
                    )
                    .mask {
                        if notchAvoidTop > 0 {
                            IslandThemeNotchAvoidMask(topHeight: notchAvoidTop)
                        } else {
                            Color.white
                        }
                    }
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
                        // 下雪天：指针在底边扫过把积雪拨开（右侧堆一点）
                        if manager.activeTheme.scene == .snow {
                            snowGround.sweep(x: Double(point.x), y: Double(point.y),
                                             at: now.timeIntervalSinceReferenceDate)
                        }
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
        .onChange(of: manager.activeTheme.id) { _, _ in snowGround.reset() }
        .onChange(of: isOpen) { _, open in
            if open { snowGround.reset() }
        }
    }
}

/// 刘海屏上主题内容的遮罩：顶上 `topHeight`（物理刘海那一条，左右两侧都在里面）整段透明——
/// 露出岛体底色（纯黑时和刘海连成一体、主题不压到刘海两侧）；再用 `fadeHeight` 一小段淡入主题内容
struct IslandThemeNotchAvoidMask: View {
    let topHeight: CGFloat
    var fadeHeight: CGFloat = 18

    var body: some View {
        VStack(spacing: 0) {
            Color.clear.frame(height: topHeight)
            LinearGradient(colors: [.clear, .white], startPoint: .top, endPoint: .bottom)
                .frame(height: fadeHeight)
            Color.white
        }
    }
}

/// 下雪天的地面积雪模型：80 段雪堆高度（基准厚度的倍率）。指针在底边扫过就把附近的雪拨开、
/// 往扫的方向前面堆一小座；停手后约 2.6 秒半衰期慢慢弹回基准形。预览卡不传状态，直接用 `baseProfile`
final class IslandSnowGroundState: ObservableObject {
    static let bucketCount = 80
    /// 基准雪堆：三道错落的起伏 + 一点抖动（预览卡 / 岛上都从它开始）
    static let baseProfile: [Double] = (0..<bucketCount).map { i in
        let x = Double(i) / Double(bucketCount - 1)
        let drift = 0.30 * sin(x * 10.5 + 0.6) + 0.14 * sin(x * 27.0 + 1.9) + 0.08 * sin(x * 51.0 + 0.2)
        let jitter = (hash(i) - 0.5) * 0.10
        return min(1.45, max(0.55, 1.0 + drift + jitter))
    }

    private static let relaxSeconds: Double = 2.6

    private var heights: [Double] = baseProfile
    private var lastTouch: Double = -.infinity
    private var lastX: Double?

    private static func hash(_ index: Int) -> Double {
        let value = sin(Double(index) * 12.9898 + 4.1414) * 43758.5453
        return value - floor(value)
    }

    func reset() {
        heights = Self.baseProfile
        lastTouch = -.infinity
        lastX = nil
    }

    /// 此刻该画的雪堆：离上次扫过越久越接近基准形
    func profile(at time: Double) -> [Double] {
        let elapsed = time - lastTouch
        guard elapsed > 0 else { return heights }
        if elapsed >= 40 { return Self.baseProfile }
        let decay = exp(-elapsed / Self.relaxSeconds)
        return zip(heights, Self.baseProfile).map { current, base in
            base + (current - base) * decay
        }
    }

    /// 指针在画布里的归一化位置（x 0…1 左→右，y 0…1 上→下）。只在底边那一段（y > 0.68）扫得动雪
    func sweep(x: Double, y: Double, at time: Double) {
        let reach = min(1, max(0, (y - 0.68) / 0.26))
        guard reach > 0.02 else { return }
        var current = profile(at: time)
        let count = current.count
        let fx = min(max(x, 0), 1) * Double(count - 1)
        let dx = lastX.map { x - $0 } ?? 0
        let speed = min(1, abs(dx) * 14)
        lastX = x
        lastTouch = time
        let radius = 5.4 + 2.6 * reach
        var removed = 0.0
        for i in 0..<count {
            let d = abs(Double(i) - fx) / radius
            if d < 1 {
                let falloff = 1 - d * d
                let take = current[i] * 0.55 * reach * falloff * (0.35 + 0.65 * speed)
                current[i] -= take
                removed += take
            }
        }
        guard removed > 0.0001 else {
            heights = current.map { min(1.8, max(0.06, $0)) }
            return
        }
        // 拨开的雪往扫的方向前面堆一小座
        let direction: Double = dx >= 0 ? 1 : -1
        let target = fx + direction * radius * 0.85
        let pileRadius = radius * 0.95
        var weights = [Double](repeating: 0, count: count)
        var weightSum = 0.0
        for i in 0..<count {
            let d = abs(Double(i) - target) / pileRadius
            if d < 1 {
                let w = 1 - d * d
                weights[i] = w
                weightSum += w
            }
        }
        if weightSum > 0 {
            let pile = removed * 0.80
            for i in 0..<count where weights[i] > 0 {
                current[i] += pile * weights[i] / weightSum
            }
        }
        heights = current.map { min(1.8, max(0.06, $0)) }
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
    /// 下雪天的地面积雪（展开态由 `IslandSnowGroundState` 给；预览卡不传，画基准雪堆）
    var snowBank: [Double]? = nil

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
                artStyle: artStyle,
                snowBank: snowBank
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
        artStyle: IslandThemeArtStyle = .cinematic,
        snowBank: [Double]? = nil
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
        // 地平线薄雾：天幕下半部透一点主题光色，画面有空气感（场景的地面会盖住最底下）
        context.fill(full, with: .linearGradient(
            Gradient(colors: [
                .clear,
                colors.glow.color.opacity(0.05 + 0.05 * d),
                colors.accent.color.opacity(0.04 + 0.03 * d),
            ]),
            startPoint: CGPoint(x: w * 0.5, y: h * 0.30),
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

        // 四角暗角：中间聚光、四周沉下去，画面更有纵深（比只压上下更像实拍镜头）
        context.fill(full, with: .radialGradient(
            Gradient(colors: [.clear, .clear, Color.black.opacity(0.14 + 0.10 * d)]),
            center: CGPoint(x: w * 0.5, y: h * 0.46),
            startRadius: 0,
            endRadius: max(w, h) * 0.70
        ))

        // 指针光晕（画在上下暗角遮罩之前；四角暗角在它前面，别把白字对比度拉低）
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

        // 下雪天的地面积雪：画在暗角之后才白得出来；指针在底边扫过会把雪堆拨开（基准形之外的偏差也是雪尘）
        if theme.scene == .snow {
            drawSnowBank(&context, w: w, h: h, colors: colors, t: t, d: d, profile: snowBank)
        }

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
        drawHills(&context, w: w, h: h, color: colors.ground.color, baseline: h * 0.78,
                  amplitude: h * 0.08, phase: 0.6, opacity: 0.85,
                  rim: colors.accent2.color.opacity(0.22), rimWidth: 1.0)
        drawHills(&context, w: w, h: h, color: colors.ground.color.opacity(0.55), baseline: h * 0.88,
                  amplitude: h * 0.05, phase: 2.1, opacity: 0.9,
                  rim: colors.accent2.color.opacity(0.28), rimWidth: 1.1)
        let ww = Double(w)
        let hh = Double(h)
        let pointerX = pointer.map { Double($0.x) * ww }
        let pointerY = pointer.map { Double($0.y) * hh }
        // 远 / 中 / 近三层：越近越大越亮，飘得也越快
        let layers: [(count: Int, scale: CGFloat, fall: Double, alpha: Double, swirl: Double)] = [
            (Int(8 + 12 * d), 0.82, 8, 0.44 + 0.22 * d, 0.35),
            (Int(8 + 9 * d), 1.15, 12, 0.60 + 0.24 * d, 0.65),
            (Int(4 + 5 * d), 1.75, 17, 0.76 + 0.20 * d, 1.0),
        ]
        for (layerIndex, layer) in layers.enumerated() {
            for i in 0..<layer.count {
                let k = i + layerIndex * 53
                let baseX = rand(k, 1) * ww
                let baseY = rand(k, 3) * hh
                let fall = layer.fall * (0.75 + rand(k, 4) * 0.55)
                let drift = (8 + rand(k, 2) * 14) * (layerIndex == 2 ? 1.25 : 1.0)
                let r = CGFloat(2.2 + rand(k, 5) * 2.8) * layer.scale
                let phase = rand(k, 6) * 6.28
                var x = baseX + t * drift + sin(t * 0.8 + Double(k)) * 7
                var y = baseY + t * fall + cos(t * 0.6 + Double(k) * 1.3) * 4
                x = x.truncatingRemainder(dividingBy: ww + 34) - 17
                y = y.truncatingRemainder(dividingBy: hh + 34) - 17
                // 靠近指针的花瓣被带着绕圈（副标题说的「绕着指针打旋」）
                if let pointerX, let pointerY {
                    let dx = x - pointerX
                    let dy = y - pointerY
                    let dist = sqrt(dx * dx + dy * dy)
                    let influence = 88.0
                    if dist < influence, dist > 0.01 {
                        let pull = (1 - dist / influence) * 26 * layer.swirl
                        x += -dy / dist * pull + dx / dist * pull * 0.35
                        y += dx / dist * pull + dy / dist * pull * 0.35
                    }
                }
                let angle = t * (0.7 + rand(k, 7) * 1.3) + phase + sin(t * 1.2 + Double(k)) * 0.5
                let squash = 0.52 + 0.48 * abs(cos(t * (0.9 + rand(k, 8)) + phase))
                let color = (k % 3 == 0 ? colors.accent2 : colors.accent).color.opacity(layer.alpha)
                context.drawLayer { layerCtx in
                    layerCtx.translateBy(x: x, y: y)
                    layerCtx.rotate(by: Angle(radians: angle))
                    layerCtx.scaleBy(x: 1, y: CGFloat(squash))
                    layerCtx.fill(petalPath(radius: r), with: .color(color))
                    // 花心一点柔光
                    layerCtx.fill(
                        Path(ellipseIn: CGRect(x: -r * 0.17, y: -r * 0.17, width: r * 0.34, height: r * 0.34)),
                        with: .color(colors.glow.color.opacity(0.30 * layer.alpha))
                    )
                }
            }
        }
    }

    private static func drawWavesScene(
        _ context: inout GraphicsContext, w: CGFloat, h: CGFloat,
        colors: IslandThemePalette, t: Double, d: Double
    ) {
        drawStars(&context, w: w, h: h * 0.58, count: Int(20 + 24 * d), colors: colors, t: t, d: d)
        // 月亮
        let moon = CGPoint(x: w * 0.78, y: h * 0.24)
        drawMoon(&context, center: moon, radius: h * 0.070, color: colors.glow.color,
                 glow: colors.glow.color.opacity(0.26), ring: colors.accent.color.opacity(0.34))
        // 海面
        let seaTop = h * 0.58
        context.fill(Path(CGRect(x: 0, y: seaTop, width: w, height: h - seaTop)), with: .linearGradient(
            Gradient(colors: [colors.accent.color.opacity(0.24), colors.ground.color.opacity(0.88)]),
            startPoint: CGPoint(x: 0, y: seaTop), endPoint: CGPoint(x: 0, y: h)
        ))
        // 月光在浪面上的碎光：一条会闪的银色光带
        for i in 0..<Int(12 + 14 * d) {
            let p = rand(i, 301)
            let y = seaTop + CGFloat(p) * (h - seaTop) * 0.92
            let spread = 6 + p * 26
            let x = moon.x + CGFloat(sin(t * (0.6 + rand(i, 302) * 0.8) + Double(i))) * CGFloat(spread)
            let ww = CGFloat(4 + rand(i, 303) * 14) * CGFloat(0.6 + p * 0.8)
            let twinkle = 0.45 + 0.55 * sin(t * (0.9 + rand(i, 304)) + Double(i) * 1.3)
            let alpha = (0.12 + 0.30 * d) * twinkle
            context.fill(Path(roundedRect: CGRect(x: x - ww, y: y, width: ww * 2, height: 1.2), cornerRadius: 0.6),
                         with: .color(colors.glow.color.opacity(alpha)))
        }
        // 浪：四层，每层一道浪线再叠一道浪脊高光
        for band in 0..<4 {
            let baseline = seaTop + CGFloat(band) * h * 0.095
            let phase = t * (0.5 + Double(band) * 0.18) + Double(band) * 1.4
            let amplitude = h * (0.020 + CGFloat(band) * 0.006)
            drawWaveBand(&context, w: w, baseline: baseline, amplitude: amplitude, phase: phase,
                         color: colors.accent.color.opacity(0.24 - Double(band) * 0.04))
            drawWaveBand(&context, w: w, baseline: baseline - amplitude * 0.7, amplitude: amplitude * 0.8,
                         phase: phase + 0.35, color: colors.glow.color.opacity(0.07 + 0.06 * d))
        }
        // 海面细碎反光
        for i in 0..<Int(8 + 10 * d) {
            let x = rand(i, 305) * Double(w)
            let y = Double(seaTop) + rand(i, 306) * Double(h - seaTop)
            let twinkle = 0.5 + 0.5 * sin(t * (1.1 + rand(i, 307)) + Double(i) * 1.4)
            let r = 0.5 + rand(i, 308) * 0.8
            context.fill(Path(ellipseIn: CGRect(x: x - r, y: y - r, width: r * 2, height: r * 2)),
                         with: .color(colors.glow.color.opacity((0.15 + 0.25 * d) * twinkle)))
        }
    }

    private static func drawLeavesScene(
        _ context: inout GraphicsContext, w: CGFloat, h: CGFloat,
        colors: IslandThemePalette, t: Double, d: Double, pointer: CGPoint?
    ) {
        drawHills(&context, w: w, h: h, color: colors.ground.color, baseline: h * 0.8,
                  amplitude: h * 0.09, phase: 1.2, opacity: 0.85,
                  rim: colors.accent.color.opacity(0.22), rimWidth: 1.0)
        let ww = Double(w)
        let hh = Double(h)
        let pointerX = pointer.map { Double($0.x) * ww }
        let pointerY = pointer.map { Double($0.y) * hh }
        let layers: [(count: Int, scale: CGFloat, fall: Double, alpha: Double)] = [
            (Int(7 + 9 * d), 0.72, 9, 0.38 + 0.24 * d),
            (Int(6 + 7 * d), 1.02, 14, 0.52 + 0.28 * d),
            (Int(2 + 3 * d), 1.48, 19, 0.64 + 0.30 * d),
        ]
        for (layerIndex, layer) in layers.enumerated() {
            for i in 0..<layer.count {
                let k = i + layerIndex * 47
                let baseX = rand(k, 1) * ww
                let baseY = rand(k, 3) * hh
                let fall = layer.fall * (0.75 + rand(k, 4) * 0.55)
                let drift = (10 + rand(k, 2) * 14) * (layerIndex == 2 ? 1.25 : 1.0)
                let r = CGFloat(2.4 + rand(k, 5) * 3.0) * layer.scale
                let phase = rand(k, 6) * 6.28
                var x = baseX + t * drift + sin(t * 0.9 + phase) * 11
                var y = baseY + t * fall + cos(t * 0.7 + phase * 1.3) * 5
                x = x.truncatingRemainder(dividingBy: ww + 38) - 19
                y = y.truncatingRemainder(dividingBy: hh + 38) - 19
                if let pointerX, let pointerY {
                    let dx = x - pointerX
                    let dy = y - pointerY
                    let dist = sqrt(dx * dx + dy * dy)
                    let influence = 82.0
                    if dist < influence, dist > 0.01 {
                        let pull = (1 - dist / influence) * 18 * (layerIndex == 2 ? 1 : 0.6)
                        x += -dy / dist * pull + dx / dist * pull * 0.4
                        y += dx / dist * pull + dy / dist * pull * 0.4
                    }
                }
                // 叶子翻飞：绕自身摆动 + 翻面时变窄
                let angle = sin(t * (1.1 + rand(k, 7) * 0.8) + phase) * 1.15 + rand(k, 8) * 6.28
                let squash = 0.45 + 0.55 * abs(cos(t * (1.3 + rand(k, 9)) + phase))
                let color = (k % 2 == 0 ? colors.accent : colors.accent2).color.opacity(layer.alpha)
                context.drawLayer { layerCtx in
                    layerCtx.translateBy(x: x, y: y)
                    layerCtx.rotate(by: Angle(radians: angle))
                    layerCtx.scaleBy(x: 1, y: CGFloat(squash))
                    layerCtx.fill(leafPath(radius: r), with: .color(color))
                    // 叶脉
                    var vein = Path()
                    vein.move(to: CGPoint(x: -r * 0.82, y: 0))
                    vein.addLine(to: CGPoint(x: r * 0.82, y: 0))
                    layerCtx.stroke(vein, with: .color(colors.glow.color.opacity(0.22 * layer.alpha)), lineWidth: 0.8)
                }
            }
        }
    }

    private static func drawSnowScene(
        _ context: inout GraphicsContext, w: CGFloat, h: CGFloat,
        colors: IslandThemePalette, t: Double, d: Double, pointer: CGPoint?
    ) {
        // 远空：稀疏的寒星 + 一轮淡月
        drawStars(&context, w: w, h: h * 0.56, count: Int(10 + 12 * d), colors: colors, t: t, d: d * 0.7)
        let moon = CGPoint(x: w * 0.2, y: h * 0.26)
        drawMoon(&context, center: moon, radius: h * 0.058, color: colors.glow.color,
                 glow: colors.glow.color.opacity(0.20), ring: colors.accent2.color.opacity(0.24))
        // 远山：一道很淡的雪线
        drawHills(&context, w: w, h: h, color: colors.accent2.color.opacity(0.13), baseline: h * 0.71,
                  amplitude: h * 0.045, phase: 0.9, opacity: 0.85)
        // 雪地：两层起伏，带雪脊高光
        drawHills(&context, w: w, h: h, color: colors.ground.color.opacity(0.9), baseline: h * 0.82,
                  amplitude: h * 0.065, phase: 0.4, opacity: 0.92,
                  rim: colors.glow.color.opacity(0.26), rimWidth: 1.1)
        drawHills(&context, w: w, h: h, color: colors.accent2.color.opacity(0.20), baseline: h * 0.88,
                  amplitude: h * 0.038, phase: 1.8, opacity: 0.9,
                  rim: colors.glow.color.opacity(0.40), rimWidth: 1.3)
        // 雪面细闪：落在地上的雪粒反着一点月光
        for i in 0..<Int(10 + 12 * d) {
            let x = rand(i, 231) * Double(w)
            let y = Double(h) * (0.84 + rand(i, 232) * 0.13)
            let twinkle = 0.5 + 0.5 * sin(t * 0.9 + Double(i) * 1.9)
            let r = 0.7 + rand(i, 233) * 1.1
            context.fill(Path(ellipseIn: CGRect(x: x - r, y: y - r, width: r * 2, height: r * 2)),
                         with: .color(colors.glow.color.opacity(0.14 + 0.36 * twinkle * d)))
        }
        // 雪：远层雪尘 / 中层小六出 / 近层大晶体，三层景深
        drawSnowfall(&context, w: w, h: h, colors: colors, t: t, d: d, pointer: pointer, seed: 0)
    }

    private static func drawLanternsScene(
        _ context: inout GraphicsContext, w: CGFloat, h: CGFloat,
        colors: IslandThemePalette, t: Double, d: Double, pointer: CGPoint?
    ) {
        drawHills(&context, w: w, h: h, color: colors.ground.color, baseline: h * 0.86,
                  amplitude: h * 0.05, phase: 0.8, opacity: 0.9,
                  rim: colors.accent.color.opacity(0.25), rimWidth: 1.0)
        // 远处的灯火：模糊的小光点
        for i in 0..<Int(8 + 8 * d) {
            let x = (0.06 + rand(i, 401) * 0.88) * Double(w) + sin(t * 0.25 + Double(i)) * 3
            let y = (0.72 + rand(i, 402) * 0.16) * Double(h)
            let r = 1.2 + rand(i, 403) * 1.8
            let pulse = 0.55 + 0.45 * sin(t * 0.8 + Double(i) * 1.3)
            context.fill(Path(ellipseIn: CGRect(x: x - r * 2.6, y: y - r * 2.6, width: r * 5.2, height: r * 5.2)),
                         with: .color(colors.accent.color.opacity(0.06 * pulse)))
            context.fill(Path(ellipseIn: CGRect(x: x - r, y: y - r, width: r * 2, height: r * 2)),
                         with: .color(colors.accent2.color.opacity(0.32 * pulse)))
        }
        let count = Int(5 + 5 * d)
        for i in 0..<count {
            let baseX = (0.12 + rand(i, 1) * 0.76) * Double(w)
            let sway = sin(t * 0.6 + Double(i) * 1.3) * 5
            let y = (0.2 + rand(i, 2) * 0.4) * Double(h) + sway * 0.4
            let r = 8 + rand(i, 3) * 6
            // 吊绳：从顶边垂下来，带一点弯
            var string = Path()
            string.move(to: CGPoint(x: baseX + sway * 0.3, y: 0))
            string.addQuadCurve(to: CGPoint(x: baseX + sway, y: y - r * 0.9),
                                control: CGPoint(x: baseX + sway * 0.1, y: y * 0.5))
            context.stroke(string, with: .color(colors.accent.color.opacity(0.34)), lineWidth: 1)
            // 光晕
            let glowRadius = r * 2.0
            context.fill(
                Path(ellipseIn: CGRect(x: baseX + sway - glowRadius, y: y - glowRadius, width: glowRadius * 2, height: glowRadius * 2)),
                with: .radialGradient(
                    Gradient(colors: [colors.accent.color.opacity(0.20), .clear]),
                    center: CGPoint(x: baseX + sway, y: y), startRadius: 0, endRadius: CGFloat(glowRadius)
                )
            )
            // 灯身：上深下暖的渐变 + 灯芯亮部
            let body = CGRect(x: baseX + sway - r * 0.80, y: y - r * 1.0, width: r * 1.60, height: r * 1.86)
            let bodyPath = Path(roundedRect: body, cornerRadius: r * 0.58)
            context.fill(bodyPath, with: .linearGradient(
                Gradient(colors: [colors.accent2.color.opacity(0.92), colors.accent.color.opacity(0.92)]),
                startPoint: CGPoint(x: body.midX, y: body.minY),
                endPoint: CGPoint(x: body.midX, y: body.maxY)
            ))
            context.fill(
                Path(ellipseIn: CGRect(x: body.midX - r * 0.34, y: body.midY - r * 0.42, width: r * 0.68, height: r * 0.86)),
                with: .radialGradient(
                    Gradient(colors: [colors.glow.color.opacity(0.55), colors.glow.color.opacity(0.10), .clear]),
                    center: CGPoint(x: body.midX, y: body.midY),
                    startRadius: 0, endRadius: r * 0.5
                )
            )
            // 上下金边
            context.fill(Path(roundedRect: CGRect(x: baseX + sway - r * 0.44, y: body.minY - r * 0.15, width: r * 0.88, height: r * 0.20), cornerRadius: r * 0.08),
                         with: .color(colors.accent2.color.opacity(0.88)))
            context.fill(Path(roundedRect: CGRect(x: baseX + sway - r * 0.40, y: body.maxY - r * 0.05, width: r * 0.80, height: r * 0.18), cornerRadius: r * 0.07),
                         with: .color(colors.accent2.color.opacity(0.88)))
            // 灯骨竖纹
            for rib in [-0.42, 0.0, 0.42] {
                var ribPath = Path()
                let ribX = body.midX + CGFloat(rib) * body.width
                ribPath.move(to: CGPoint(x: ribX, y: body.minY + body.height * 0.12))
                ribPath.addQuadCurve(to: CGPoint(x: ribX, y: body.maxY - body.height * 0.12),
                                     control: CGPoint(x: ribX + CGFloat(rib) * -r * 0.16, y: body.midY))
                context.stroke(ribPath, with: .color(colors.ground.color.opacity(0.16)), lineWidth: 0.8)
            }
            // 流苏
            let tasselTop = body.maxY + r * 0.12
            for strand in -1...1 {
                var tassel = Path()
                let tx = baseX + sway + CGFloat(strand) * r * 0.18
                tassel.move(to: CGPoint(x: tx, y: tasselTop))
                tassel.addLine(to: CGPoint(x: tx + sin(t * 1.1 + Double(i) + Double(strand)) * 1.6, y: tasselTop + r * 0.52))
                context.stroke(tassel, with: .color(colors.accent2.color.opacity(0.72)), lineWidth: 1)
            }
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
        drawStars(&context, w: w, h: h * 0.75, count: Int(18 + 22 * d), colors: colors, t: t, d: d)
        let moon = CGPoint(x: w * 0.74, y: h * 0.3)
        drawMoon(&context, center: moon, radius: h * 0.10, color: colors.accent.color,
                 glow: colors.accent.color.opacity(0.26), ring: colors.accent2.color.opacity(0.30))
        // 云：三层慢慢走，云顶带一点月光亮边（整层轻微虚化）
        context.drawLayer { cloudLayer in
            cloudLayer.addFilter(.blur(radius: 3.5))
            for i in 0..<6 {
                let layer = i % 3
                let speed = 5 + Double(layer) * 3
                let cx = (rand(i, 411) * (Double(w) + 180) + t * speed).truncatingRemainder(dividingBy: Double(w) + 180) - 90
                let cy = h * (0.34 + CGFloat(layer) * 0.10 + CGFloat(rand(i, 412)) * 0.06)
                let cw = CGFloat(66 + rand(i, 413) * 70 + Double(layer) * 22)
                let ch = CGFloat(10 + rand(i, 414) * 7)
                let alpha = 0.11 + 0.11 * d + Double(layer) * 0.02
                let puffs: [(CGFloat, CGFloat, CGFloat)] = [
                    (-0.30, 0.10, 0.58), (0.28, 0.12, 0.52), (-0.06, -0.14, 0.70), (0.04, 0.02, 1.0),
                ]
                for puff in puffs {
                    let pw = cw * puff.2
                    let ph = ch * puff.2
                    let rect = CGRect(x: cx + cw * puff.0 - pw / 2, y: cy + ch * puff.1 - ph / 2, width: pw, height: ph)
                    cloudLayer.fill(Path(ellipseIn: rect), with: .color(colors.accent2.color.opacity(alpha)))
                }
                // 月光照到的云顶
                cloudLayer.fill(
                    Path(ellipseIn: CGRect(x: cx - cw * 0.22, y: cy - ch * 0.55, width: cw * 0.5, height: ch * 0.42)),
                    with: .color(colors.glow.color.opacity(alpha * 0.6))
                )
            }
        }
        drawHills(&context, w: w, h: h, color: colors.ground.color, baseline: h * 0.86,
                  amplitude: h * 0.06, phase: 0.5, opacity: 0.9,
                  rim: colors.accent.color.opacity(0.22), rimWidth: 1.1)
    }

    private static func drawRainScene(
        _ context: inout GraphicsContext, w: CGFloat, h: CGFloat,
        colors: IslandThemePalette, t: Double, d: Double
    ) {
        drawHills(&context, w: w, h: h, color: colors.ground.color, baseline: h * 0.84,
                  amplitude: h * 0.06, phase: 1.1, opacity: 0.92,
                  rim: colors.accent2.color.opacity(0.18), rimWidth: 1.0)
        // 远处的小屋：窗里还亮着灯（副标题的「雨敲着窗，灯还亮着」）
        let houseX = w * 0.16
        let houseW = min(w * 0.15, 78)
        let houseBase = h * 0.9
        let houseH = h * 0.2
        context.fill(Path(CGRect(x: houseX, y: houseBase - houseH, width: houseW, height: houseH)),
                     with: .color(colors.ground.color.opacity(0.98)))
        var roof = Path()
        roof.move(to: CGPoint(x: houseX - houseW * 0.14, y: houseBase - houseH))
        roof.addLine(to: CGPoint(x: houseX + houseW * 0.5, y: houseBase - houseH - houseH * 0.7))
        roof.addLine(to: CGPoint(x: houseX + houseW * 1.14, y: houseBase - houseH))
        roof.closeSubpath()
        context.fill(roof, with: .color(colors.ground.color.opacity(0.98)))
        let winW = houseW * 0.34
        let winH = houseH * 0.4
        let winRect = CGRect(x: houseX + houseW * 0.5 - winW / 2, y: houseBase - houseH * 0.7, width: winW, height: winH)
        drawGlowCircle(&context, center: CGPoint(x: winRect.midX, y: winRect.midY), radius: winH * 0.5,
                       color: colors.accent.color.opacity(0.92), glow: colors.accent.color.opacity(0.28))
        context.fill(Path(roundedRect: winRect, cornerRadius: 1.2), with: .color(colors.accent.color.opacity(0.94)))
        var frame = Path()
        frame.move(to: CGPoint(x: winRect.midX, y: winRect.minY))
        frame.addLine(to: CGPoint(x: winRect.midX, y: winRect.maxY))
        frame.move(to: CGPoint(x: winRect.minX, y: winRect.midY))
        frame.addLine(to: CGPoint(x: winRect.maxX, y: winRect.midY))
        context.stroke(frame, with: .color(colors.ground.color.opacity(0.9)), lineWidth: 1)
        // 雨：远层细密短丝、近层长一些亮一些
        let farCount = Int(44 + 48 * d)
        for i in 0..<farCount {
            let x = rand(i, 1) * Double(w)
            let y = (rand(i, 2) * Double(h) + t * (130 + rand(i, 3) * 100)).truncatingRemainder(dividingBy: Double(h) + 30) - 15
            let len = 6 + rand(i, 4) * 9
            var line = Path()
            line.move(to: CGPoint(x: x, y: y))
            line.addLine(to: CGPoint(x: x - len * 0.26, y: y + len))
            context.stroke(line, with: .color(colors.accent2.color.opacity(0.14 + 0.18 * d)), lineWidth: 0.8)
        }
        let nearCount = Int(14 + 18 * d)
        for i in 0..<nearCount {
            let x = rand(i, 411) * Double(w)
            let y = (rand(i, 412) * Double(h) + t * (230 + rand(i, 413) * 130)).truncatingRemainder(dividingBy: Double(h) + 40) - 20
            let len = 14 + rand(i, 414) * 12
            var line = Path()
            line.move(to: CGPoint(x: x, y: y))
            line.addLine(to: CGPoint(x: x - len * 0.26, y: y + len))
            context.stroke(line, with: .color(colors.glow.color.opacity((0.16 + 0.20 * d))), lineWidth: 1.1)
        }
        // 地上的雨洼涟漪：一圈圈往外扩
        for i in 0..<Int(5 + 7 * d) {
            let cx = (0.08 + rand(i, 421) * 0.84) * Double(w)
            let cy = (0.86 + rand(i, 422) * 0.11) * Double(h)
            let phase = (t * (0.55 + rand(i, 423) * 0.4) + rand(i, 424)).truncatingRemainder(dividingBy: 1.0)
            let rx = CGFloat(2.0 + phase * 12)
            context.stroke(
                Path(ellipseIn: CGRect(x: CGFloat(cx) - rx, y: CGFloat(cy) - rx * 0.3, width: rx * 2, height: rx * 0.6)),
                with: .color(colors.accent2.color.opacity((1 - phase) * (0.18 + 0.16 * d))),
                lineWidth: 0.9
            )
        }
    }

    private static func drawFirefliesScene(
        _ context: inout GraphicsContext, w: CGFloat, h: CGFloat,
        colors: IslandThemePalette, t: Double, d: Double, pointer: CGPoint?
    ) {
        drawHills(&context, w: w, h: h, color: colors.ground.color, baseline: h * 0.82,
                  amplitude: h * 0.08, phase: 0.9, opacity: 0.9,
                  rim: colors.accent.color.opacity(0.24), rimWidth: 1.0)
        let ww = Double(w)
        let hh = Double(h)
        // 草叶剪影
        for i in 0..<Int(26 + 24 * d) {
            let x = rand(i, 431) * ww
            let baseY = hh * (0.84 + rand(i, 432) * 0.14)
            let len = 6 + rand(i, 433) * 12
            let sway = sin(t * 1.0 + x * 0.02 + Double(i)) * 3
            var blade = Path()
            blade.move(to: CGPoint(x: x, y: baseY))
            blade.addQuadCurve(to: CGPoint(x: x + sway, y: baseY - len),
                               control: CGPoint(x: x + sway * 0.3, y: baseY - len * 0.6))
            context.stroke(blade, with: .color(colors.accent.color.opacity(0.22 + 0.16 * d)), lineWidth: 1)
        }
        let pointerX = pointer.map { Double($0.x) * ww }
        let pointerY = pointer.map { Double($0.y) * hh }
        let count = Int(14 + 18 * d)
        for i in 0..<count {
            let baseX = rand(i, 1) * ww
            let baseY = (0.32 + rand(i, 2) * 0.52) * hh
            var x = baseX + sin(t * 0.4 + Double(i) * 1.7) * 22 + sin(t * 0.23 + Double(i) * 0.7) * 8
            var y = baseY + cos(t * 0.35 + Double(i)) * 10 + sin(t * 0.19 + Double(i) * 1.9) * 4
            // 指针靠近时萤火稍微让开一点
            if let pointerX, let pointerY {
                let dx = x - pointerX
                let dy = y - pointerY
                let dist = sqrt(dx * dx + dy * dy)
                if dist < 60, dist > 0.01 {
                    let push = (1 - dist / 60) * 10
                    x += dx / dist * push
                    y += dy / dist * push
                }
            }
            let pulse = 0.45 + 0.55 * max(0, sin(t * (0.8 + rand(i, 434) * 0.7) + Double(i) * 2.1))
            let r = 1.5 + rand(i, 3) * 1.7
            // 柔光晕（径向渐变没有硬边）+ 亮芯
            let halo = r * 5.4
            context.fill(
                Path(ellipseIn: CGRect(x: x - halo, y: y - halo, width: halo * 2, height: halo * 2)),
                with: .radialGradient(
                    Gradient(colors: [
                        colors.accent2.color.opacity((0.24 + 0.28 * pulse) * d),
                        colors.accent2.color.opacity(0.07 * pulse),
                        .clear,
                    ]),
                    center: CGPoint(x: x, y: y), startRadius: 0, endRadius: CGFloat(halo)
                )
            )
            context.fill(Path(ellipseIn: CGRect(x: x - r, y: y - r, width: r * 2, height: r * 2)),
                         with: .color(colors.glow.color.opacity(0.55 + 0.42 * pulse)))
        }
        // 远处的萤火：只有小亮点
        for i in 0..<Int(8 + 8 * d) {
            let x = rand(i, 441) * ww + sin(t * 0.3 + Double(i)) * 10
            let y = (0.3 + rand(i, 442) * 0.5) * hh + cos(t * 0.25 + Double(i) * 1.4) * 5
            let pulse = 0.35 + 0.65 * max(0, sin(t * (0.6 + rand(i, 443) * 0.6) + Double(i) * 1.7))
            let r = 0.6 + rand(i, 444) * 0.7
            context.fill(Path(ellipseIn: CGRect(x: x - r, y: y - r, width: r * 2, height: r * 2)),
                         with: .color(colors.glow.color.opacity(0.30 + 0.40 * pulse * d)))
        }
    }

    private static func drawStarsScene(
        _ context: inout GraphicsContext, w: CGFloat, h: CGFloat,
        colors: IslandThemePalette, t: Double, d: Double
    ) {
        let ww = Double(w)
        let hh = Double(h)
        // 银河带：两道叠着的柔光斜带（沿带子法线方向渐变，边缘是软的）
        for (index, thickness) in [(0, 0.30), (1, 0.15)] {
            let topStart = CGPoint(x: 0, y: h * 0.64)
            let topEnd = CGPoint(x: w, y: h * 0.20)
            let offset = h * CGFloat(thickness)
            var band = Path()
            band.move(to: topStart)
            band.addLine(to: topEnd)
            band.addLine(to: CGPoint(x: topEnd.x, y: topEnd.y + offset))
            band.addLine(to: CGPoint(x: topStart.x, y: topStart.y + offset))
            band.closeSubpath()
            let centerPoint = CGPoint(x: w * 0.5, y: h * 0.42 + offset / 2)
            let dirX = 0.44 * Double(h)
            let dirY = Double(w)
            let length = sqrt(dirX * dirX + dirY * dirY)
            let halfSpan = Double(offset) * Double(w) / length / 2
            let startPt = CGPoint(x: Double(centerPoint.x) - dirX / length * halfSpan,
                                  y: Double(centerPoint.y) - dirY / length * halfSpan)
            let endPt = CGPoint(x: Double(centerPoint.x) + dirX / length * halfSpan,
                                y: Double(centerPoint.y) + dirY / length * halfSpan)
            context.fill(band, with: .linearGradient(
                Gradient(colors: [
                    .clear,
                    colors.accent2.color.opacity(index == 0 ? 0.12 : 0.15),
                    colors.accent.color.opacity(0.06),
                    .clear,
                ]),
                startPoint: startPt, endPoint: endPt
            ))
        }
        // 银河里的细星尘
        for i in 0..<Int(28 + 30 * d) {
            let x = rand(i, 451) * ww
            let bandY = hh * (0.64 - 0.44 * (x / ww))
            let y = bandY + hh * 0.10 + (rand(i, 452) - 0.5) * hh * 0.18
            let twinkle = 0.5 + 0.5 * sin(t * (0.5 + rand(i, 453)) + Double(i) * 1.3)
            let r = 0.45 + rand(i, 454) * 0.75
            context.fill(Path(ellipseIn: CGRect(x: x - r, y: y - r, width: r * 2, height: r * 2)),
                         with: .color(colors.glow.color.opacity((0.20 + 0.40 * twinkle) * (0.55 + 0.45 * d))))
        }
        // 星野：慢慢来回摆（幅度限制在 ±2.6°，避免宽矩形旋转后星星旋出天空）
        drawStars(&context, w: w, h: h * 0.9, count: Int(34 + 40 * d), colors: colors, t: t, d: d, rotation: sin(t * 0.02) * 0.045)
        // 偶尔一颗流星：带一条渐隐的尾巴
        let cycle = t.truncatingRemainder(dividingBy: 7)
        if cycle < 0.9 {
            let progress = cycle / 0.9
            let sx = w * (0.15 + 0.5 * progress)
            let sy = h * (0.12 + 0.18 * progress)
            var streak = Path()
            let tailX = sx - 34
            let tailY = sy - 13
            streak.move(to: CGPoint(x: tailX, y: tailY))
            streak.addLine(to: CGPoint(x: sx, y: sy))
            context.stroke(streak, with: .linearGradient(
                Gradient(colors: [colors.glow.color.opacity(0), colors.glow.color.opacity(0.75 * (1 - progress))]),
                startPoint: CGPoint(x: tailX, y: tailY), endPoint: CGPoint(x: sx, y: sy)
            ), lineWidth: 1.5)
            context.fill(Path(ellipseIn: CGRect(x: sx - 1.6, y: sy - 1.6, width: 3.2, height: 3.2)),
                         with: .color(colors.glow.color.opacity(0.85 * (1 - progress))))
        }
        drawHills(&context, w: w, h: h, color: colors.ground.color, baseline: h * 0.9,
                  amplitude: h * 0.05, phase: 0.2, opacity: 0.92,
                  rim: colors.accent2.color.opacity(0.22), rimWidth: 1.0)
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
            let balloonRect = CGRect(x: x - r, y: y - r * 1.15, width: r * 2, height: r * 2.3)
            context.fill(Path(ellipseIn: balloonRect), with: .linearGradient(
                Gradient(colors: [color.opacity(0.88), color.opacity(0.56)]),
                startPoint: CGPoint(x: x - r, y: y - r * 1.15),
                endPoint: CGPoint(x: x + r, y: y + r * 1.15)
            ))
            // 受光的高光
            context.fill(
                Path(ellipseIn: CGRect(x: x - r * 0.58, y: y - r * 0.86, width: r * 0.42, height: r * 0.82)),
                with: .color(.white.opacity(0.18))
            )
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
        drawMoon(&context, center: moon, radius: h * 0.08, color: colors.accent.color,
                 glow: colors.accent.color.opacity(0.26), ring: colors.accent2.color.opacity(0.28))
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
        // 鱼群：身子带渐变、尾巴摆动、眼睛一点亮
        for i in 0..<Int(5 + 3 * d) {
            let x = (rand(i, 1) * Double(w) + t * (12 + rand(i, 2) * 10)).truncatingRemainder(dividingBy: Double(w) + 80) - 40
            let y = (0.3 + rand(i, 3) * 0.45) * Double(h) + sin(t * 0.9 + Double(i)) * 3
            let r = 7 + rand(i, 4) * 5
            let color = colors.accent2.color
            let bodyRect = CGRect(x: x - r, y: y - r * 0.45, width: r * 2, height: r * 0.9)
            context.fill(Path(ellipseIn: bodyRect), with: .linearGradient(
                Gradient(colors: [color.opacity(0.48), color.opacity(0.26)]),
                startPoint: CGPoint(x: x - r, y: y - r * 0.45),
                endPoint: CGPoint(x: x + r, y: y + r * 0.45)
            ))
            let tailSwing = CGFloat(sin(t * 2.2 + Double(i))) * r * 0.16
            var tail = Path()
            tail.move(to: CGPoint(x: x - r * 0.9, y: y))
            tail.addLine(to: CGPoint(x: x - r * 1.72, y: y - r * 0.5 + tailSwing))
            tail.addLine(to: CGPoint(x: x - r * 1.72, y: y + r * 0.5 + tailSwing))
            tail.closeSubpath()
            context.fill(tail, with: .color(color.opacity(0.32)))
            context.fill(Path(ellipseIn: CGRect(x: x + r * 0.46, y: y - r * 0.18, width: r * 0.16, height: r * 0.16)),
                         with: .color(colors.glow.color.opacity(0.75)))
        }
        // 海草：贴着底边轻轻摆
        for i in 0..<Int(8 + 6 * d) {
            let gx = rand(i, 451) * Double(w)
            let gh = (0.14 + rand(i, 452) * 0.18) * Double(h)
            let sway = sin(t * 0.9 + Double(i) * 1.4) * 7
            var grass = Path()
            grass.move(to: CGPoint(x: gx, y: Double(h)))
            grass.addQuadCurve(to: CGPoint(x: gx + sway, y: Double(h) - gh),
                               control: CGPoint(x: gx + sway * 0.4, y: Double(h) - gh * 0.55))
            context.stroke(grass, with: .color(colors.accent.color.opacity(0.22 + 0.14 * d)), lineWidth: 2)
        }
        // 气泡：玻璃圈 + 一点高光
        let count = Int(18 + 24 * d)
        for i in 0..<count {
            let x = rand(i, 1) * Double(w) + sin(t * 0.6 + Double(i)) * 6
            let y = (rand(i, 2) * Double(h) - t * (10 + rand(i, 3) * 16)).truncatingRemainder(dividingBy: Double(h) + 20)
            let yy = y < 0 ? y + Double(h) + 20 : y
            let r = 1.4 + rand(i, 4) * 3.4
            let rect = CGRect(x: x - r, y: yy - r, width: r * 2, height: r * 2)
            context.stroke(Path(ellipseIn: rect), with: .color(colors.glow.color.opacity(0.35 + 0.3 * d)), lineWidth: 1)
            context.fill(Path(ellipseIn: CGRect(x: x - r * 0.55, y: yy - r * 0.55, width: r * 0.42, height: r * 0.42)),
                         with: .color(colors.glow.color.opacity(0.45 + 0.25 * d)))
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
            Gradient(colors: [colors.accent2.color.opacity(0.18), colors.ground.color.opacity(0.92)]),
            startPoint: CGPoint(x: 0, y: waterTop), endPoint: CGPoint(x: 0, y: h)
        ))
        // 远处的竹影（淡、细）
        for i in 0..<Int(6 + 4 * d) {
            let x = rand(i, 501) * Double(w)
            let sway = sin(t * 0.35 + Double(i) * 1.4) * 4
            let width = 2 + rand(i, 502) * 2
            var stalk = Path()
            stalk.move(to: CGPoint(x: x, y: h * 0.8))
            stalk.addQuadCurve(to: CGPoint(x: x + sway, y: 0), control: CGPoint(x: x + sway * 0.4, y: h * 0.4))
            context.stroke(stalk, with: .color(colors.accent.color.opacity(0.16 + 0.10 * d)), lineWidth: width)
        }
        // 近处的竹子
        let count = Int(5 + 4 * d)
        for i in 0..<count {
            let x = (0.08 + rand(i, 1) * 0.84) * Double(w)
            let sway = sin(t * 0.5 + Double(i) * 1.2) * 6
            let width = 5 + rand(i, 2) * 4
            var stalk = Path()
            stalk.move(to: CGPoint(x: x, y: h))
            stalk.addQuadCurve(to: CGPoint(x: x + sway, y: 0), control: CGPoint(x: x + sway * 0.4, y: h * 0.5))
            context.stroke(stalk, with: .color(colors.accent.color.opacity(0.42 + 0.15 * d)), lineWidth: width)
            // 受光的一侧
            var highlight = Path()
            highlight.move(to: CGPoint(x: x - width * 0.24, y: h))
            highlight.addQuadCurve(to: CGPoint(x: x + sway - width * 0.24, y: 0),
                                   control: CGPoint(x: x + sway * 0.4 - width * 0.24, y: h * 0.5))
            context.stroke(highlight, with: .color(colors.glow.color.opacity(0.14)), lineWidth: width * 0.24)
            // 竹节
            for node in 1..<5 {
                let ny = h * CGFloat(node) / 5
                let nx = x + sway * (1 - ny / h) * 0.4
                context.fill(Path(CGRect(x: nx - width * 0.6, y: ny, width: width * 1.2, height: 2)),
                             with: .color(colors.ground.color.opacity(0.6)))
            }
            // 叶子：每根竹子两簇，细长叶片成对展开
            for cluster in 0..<2 {
                let cy = h * (0.16 + Double(cluster) * 0.24 + rand(i * 2 + cluster, 3) * 0.12)
                let cx = x + sway * (1 - cy / h) + (cluster == 0 ? 6 : -6)
                for leaf in 0..<4 {
                    let angle = (leaf % 2 == 0 ? 0.55 : -0.55) + (Double(leaf) - 1.5) * 0.16 + sin(t + Double(i) + Double(leaf)) * 0.10
                    let leafLen = 11 + rand(i * 5 + cluster * 3 + leaf, 4) * 8
                    context.drawLayer { layer in
                        layer.translateBy(x: cx + CGFloat(leaf - 1) * 1.4, y: cy + CGFloat(leaf) * 2)
                        layer.rotate(by: Angle(radians: angle))
                        layer.fill(slenderLeafPath(length: CGFloat(leafLen), width: 2.6 + CGFloat(rand(i, 5))),
                                   with: .color(colors.accent2.color.opacity(0.42 + 0.22 * d)))
                    }
                }
            }
        }
        // 水面薄雾 + 波纹
        context.fill(Path(CGRect(x: 0, y: waterTop - h * 0.04, width: w, height: h * 0.10)), with: .linearGradient(
            Gradient(colors: [.clear, colors.glow.color.opacity(0.06 + 0.04 * d), .clear]),
            startPoint: CGPoint(x: 0, y: waterTop - h * 0.04), endPoint: CGPoint(x: 0, y: waterTop + h * 0.06)
        ))
        drawWaveBand(&context, w: w, baseline: waterTop + 6, amplitude: h * 0.02, phase: t * 0.6, color: colors.accent2.color.opacity(0.2))
        drawWaveBand(&context, w: w, baseline: waterTop + 12, amplitude: h * 0.012, phase: t * 0.45 + 0.8, color: colors.glow.color.opacity(0.10))
    }

    private static func drawLotusScene(
        _ context: inout GraphicsContext, w: CGFloat, h: CGFloat,
        colors: IslandThemePalette, t: Double, d: Double
    ) {
        let waterTop = h * 0.45
        context.fill(Path(CGRect(x: 0, y: waterTop, width: w, height: h - waterTop)), with: .linearGradient(
            Gradient(colors: [colors.accent.color.opacity(0.15), colors.ground.color.opacity(0.92)]),
            startPoint: CGPoint(x: 0, y: waterTop), endPoint: CGPoint(x: 0, y: h)
        ))
        // 水面薄雾
        context.fill(Path(CGRect(x: 0, y: waterTop, width: w, height: h * 0.10)), with: .linearGradient(
            Gradient(colors: [colors.glow.color.opacity(0.07 + 0.04 * d), .clear]),
            startPoint: CGPoint(x: 0, y: waterTop), endPoint: CGPoint(x: 0, y: waterTop + h * 0.10)
        ))
        // 荷叶：小的先画当远景，大的近处带滚动水珠
        let leaves: [(x: CGFloat, y: CGFloat, rw: CGFloat, rh: CGFloat, phase: Double, near: Bool, seed: Int)] = (0..<5).map { i in
            let phase = rand(i, 151) * 6.28
            let x = w * CGFloat(0.10 + rand(i, 152) * 0.80) + CGFloat(sin(t * 0.3 + phase) * 4)
            let y = h * CGFloat(0.55 + rand(i, 153) * 0.30) + CGFloat(cos(t * 0.34 + phase) * 1.5)
            let rw = CGFloat(28 + rand(i, 154) * 28)
            return (x, y, rw, rw * 0.42, phase, i >= 3, i)
        }.sorted { $0.rw < $1.rw }
        for leaf in leaves {
            let alpha = (leaf.near ? 0.34 : 0.26) + 0.18 * d
            let rect = CGRect(x: leaf.x - leaf.rw / 2, y: leaf.y - leaf.rh / 2, width: leaf.rw, height: leaf.rh)
            context.fill(Path(ellipseIn: rect), with: .color(colors.accent.color.opacity(alpha)))
            // 叶面高光边 + 叶脉
            context.stroke(Path(ellipseIn: rect.insetBy(dx: 1, dy: 1)),
                           with: .color(colors.glow.color.opacity(0.12 + 0.08 * d)), lineWidth: 0.9)
            var vein = Path()
            vein.move(to: CGPoint(x: leaf.x - leaf.rw * 0.36, y: leaf.y + 1))
            vein.addQuadCurve(to: CGPoint(x: leaf.x + leaf.rw * 0.36, y: leaf.y - 1),
                              control: CGPoint(x: leaf.x, y: leaf.y - leaf.rh * 0.22))
            context.stroke(vein, with: .color(colors.accent2.color.opacity(0.18)), lineWidth: 0.8)
            // 滚动的水珠：顺着叶面来回慢慢滚（副标题「荷叶上滚着水珠」）
            let rollPhase = (t * 0.16 + leaf.phase).truncatingRemainder(dividingBy: 1.0)
            let pingpong = 1 - abs(2 * rollPhase - 1)
            let dewX = leaf.x + CGFloat(-0.26 + 0.52 * pingpong) * leaf.rw
            let dewY = leaf.y - leaf.rh * 0.36 - CGFloat(sin(pingpong * Double.pi)) * leaf.rh * 0.10
            drawDewdrop(&context, center: CGPoint(x: dewX, y: dewY), radius: leaf.rw * 0.075, colors: colors,
                        alpha: 0.60 + 0.25 * d)
            if leaf.near {
                let dew2 = CGPoint(
                    x: leaf.x - CGFloat(0.18 + rand(leaf.seed, 155) * 0.10) * leaf.rw,
                    y: leaf.y - leaf.rh * 0.22
                )
                drawDewdrop(&context, center: dew2, radius: leaf.rw * 0.048, colors: colors, alpha: 0.55 + 0.2 * d)
            }
        }
        // 涟漪
        for i in 0..<4 {
            let x = (0.22 + Double(i) * 0.2) * Double(w) + sin(t * 0.25 + Double(i)) * 10
            let y = h * (0.68 + CGFloat(i % 2) * 0.12)
            let phase = (t * 0.3 + Double(i) * 0.27).truncatingRemainder(dividingBy: 1.0)
            let rx = CGFloat(8 + phase * 24)
            context.stroke(Path(ellipseIn: CGRect(x: x - rx, y: y - rx * 0.32, width: rx * 2, height: rx * 0.64)),
                           with: .color(colors.glow.color.opacity((1 - phase) * (0.14 + 0.12 * d))), lineWidth: 1)
        }
        // 荷花：外层大瓣、内层小瓣，圆瓣扇开，中心点一盏黄蕊
        let fx = w * 0.68
        let fy = h * 0.58
        for ring in 0..<2 {
            let petals = ring == 0 ? 6 : 4
            let len = h * (ring == 0 ? 0.17 : 0.12)
            let wid = h * (ring == 0 ? 0.075 : 0.055)
            let alpha = (ring == 0 ? 0.55 : 0.78) + 0.18 * d
            for i in 0..<petals {
                let spread = (Double(i) - Double(petals - 1) / 2) * (ring == 0 ? 0.42 : 0.34)
                context.drawLayer { layer in
                    layer.translateBy(x: fx, y: fy)
                    layer.rotate(by: Angle(radians: spread + sin(t * 0.8 + Double(i)) * 0.03))
                    let rect = CGRect(x: -wid / 2, y: -len, width: wid, height: len)
                    layer.fill(Path(ellipseIn: rect),
                               with: .color((ring == 0 ? colors.accent2 : colors.accent).color.opacity(alpha)))
                }
            }
        }
        drawGlowCircle(&context, center: CGPoint(x: fx, y: fy - h * 0.015), radius: h * 0.016,
                       color: colors.accent2.color.opacity(0.9), glow: colors.glow.color.opacity(0.30))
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
        drawStars(&context, w: w, h: h * 0.5, count: Int(14 + 16 * d), colors: colors, t: t, d: d)
        let moon = CGPoint(x: w * 0.76, y: h * 0.24)
        drawMoon(&context, center: moon, radius: h * 0.070, color: colors.glow.color,
                 glow: colors.accent.color.opacity(0.22), ring: colors.accent2.color.opacity(0.25))
        let ww = Double(w)
        // 四层云海：整层轻微虚化（边缘更柔），越远越淡越慢
        context.drawLayer { cloudLayer in
            cloudLayer.addFilter(.blur(radius: 4.2))
            for band in 0..<4 {
                let baseY = h * (0.42 + CGFloat(band) * 0.14)
                let speed = 4 + Double(band) * 3
                let color = band < 2 ? colors.accent2.color : colors.accent.color
                let alpha = 0.15 + 0.15 * d + Double(band) * 0.015
                for i in 0..<4 {
                    let x = (rand(i, 51 + band) * (ww + 180) + t * speed)
                        .truncatingRemainder(dividingBy: ww + 180) - 90
                    let cw = CGFloat(76 + rand(i, 52 + band) * 88)
                    let ch = CGFloat(13 + rand(i, 53 + band) * 10)
                    let puffs: [(CGFloat, CGFloat, CGFloat)] = [
                        (-0.31, 0.12, 0.56), (0.20, 0.14, 0.55), (0.02, -0.20, 0.72), (-0.12, -0.06, 0.62), (0.0, 0.05, 1.0),
                    ]
                    for (puffIndex, puff) in puffs.enumerated() {
                        let pw = cw * puff.2
                        let ph = ch * puff.2
                        let rect = CGRect(x: x + cw * puff.0 - pw / 2, y: baseY + ch * puff.1 - ph / 2, width: pw, height: ph)
                        cloudLayer.fill(Path(ellipseIn: rect), with: .color(color.opacity(alpha)))
                        // 云顶受光的那一瓣加一点亮
                        if puffIndex == 2 {
                            cloudLayer.fill(
                                Path(ellipseIn: CGRect(x: rect.midX - pw * 0.34, y: rect.minY - ph * 0.05, width: pw * 0.68, height: ph * 0.48)),
                                with: .color(colors.glow.color.opacity(alpha * 0.6))
                            )
                        }
                    }
                }
            }
        }
        // 脚下云海的雾光
        context.fill(Path(CGRect(x: 0, y: h * 0.7, width: w, height: h * 0.3)), with: .linearGradient(
            Gradient(colors: [.clear, colors.glow.color.opacity(0.05 + 0.05 * d)]),
            startPoint: CGPoint(x: 0, y: h * 0.7), endPoint: CGPoint(x: 0, y: h)
        ))
        drawHills(&context, w: w, h: h, color: colors.ground.color, baseline: h * 0.9,
                  amplitude: h * 0.06, phase: 0.4, opacity: 0.95,
                  rim: colors.accent2.color.opacity(0.22), rimWidth: 1.0)
    }

    private static func drawPeaksScene(
        _ context: inout GraphicsContext, w: CGFloat, h: CGFloat,
        colors: IslandThemePalette, t: Double, d: Double
    ) {
        drawStars(&context, w: w, h: h * 0.42, count: Int(12 + 14 * d), colors: colors, t: t, d: d)
        let moon = CGPoint(x: w * 0.24, y: h * 0.24)
        drawMoon(&context, center: moon, radius: h * 0.060, color: colors.glow.color,
                 glow: colors.accent2.color.opacity(0.22), ring: colors.accent2.color.opacity(0.26))
        // 三层山脊：越远越淡，山脊线带肩部折角，不再是一排三角
        for layer in 0..<3 {
            let baseY = h * (0.62 + CGFloat(layer) * 0.13)
            let peakH = h * (0.36 - CGFloat(layer) * 0.07)
            let peaks = 4 + layer
            var path = Path()
            path.move(to: CGPoint(x: 0, y: h))
            path.addLine(to: CGPoint(x: 0, y: baseY))
            var tops: [(top: CGPoint, leftX: CGFloat, rightX: CGFloat, seed: Int)] = []
            for i in 0..<peaks {
                let leftX = w * CGFloat(i) / CGFloat(peaks)
                let rightX = w * CGFloat(i + 1) / CGFloat(peaks)
                let span = rightX - leftX
                let shoulderX = leftX + span * CGFloat(0.16 + 0.18 * rand(i, 73 + layer))
                let shoulderY = baseY - peakH * CGFloat(0.12 + 0.20 * rand(i, 74 + layer))
                let midX = leftX + span * CGFloat(0.4 + 0.22 * rand(i, 61 + layer))
                let topY = baseY - peakH * CGFloat(0.58 + 0.42 * rand(i, 72 + layer))
                let rightBaseY = baseY - peakH * CGFloat(0.05 + 0.12 * rand(i, 75 + layer))
                path.addLine(to: CGPoint(x: shoulderX, y: shoulderY))
                path.addLine(to: CGPoint(x: midX, y: topY))
                path.addLine(to: CGPoint(x: rightX, y: rightBaseY))
                tops.append((CGPoint(x: midX, y: topY), leftX, rightX, i))
            }
            path.addLine(to: CGPoint(x: w, y: h))
            path.closeSubpath()
            let topColor: Color
            let bottomColor: Color
            switch layer {
            case 0:
                topColor = colors.accent2.color.opacity(0.28)
                bottomColor = colors.ground.color.opacity(0.10)
            case 1:
                topColor = colors.accent.color.opacity(0.42)
                bottomColor = colors.ground.color.opacity(0.50)
            default:
                topColor = colors.ground.color.opacity(0.96)
                bottomColor = colors.ground.color.opacity(0.99)
            }
            context.fill(path, with: .linearGradient(
                Gradient(colors: [topColor, bottomColor]),
                startPoint: CGPoint(x: 0, y: baseY - peakH),
                endPoint: CGPoint(x: 0, y: h)
            ))
            // 最前一层画雪顶：带折线的雪帽 + 上亮下淡的渐变
            if layer == 2 {
                for item in tops {
                    let capH = peakH * CGFloat(0.20 + 0.08 * rand(item.seed, 76 + layer))
                    let leftBase = CGPoint(x: item.top.x - (item.top.x - item.leftX) * 0.52, y: item.top.y + capH)
                    let rightBase = CGPoint(x: item.top.x + (item.rightX - item.top.x) * 0.52, y: item.top.y + capH * 0.92)
                    var cap = Path()
                    cap.move(to: item.top)
                    cap.addLine(to: CGPoint(x: rightBase.x, y: rightBase.y))
                    cap.addLine(to: CGPoint(x: item.top.x + (rightBase.x - item.top.x) * 0.26, y: item.top.y + capH * 0.52))
                    cap.addLine(to: CGPoint(x: item.top.x, y: item.top.y + capH * 0.84))
                    cap.addLine(to: CGPoint(x: item.top.x - (item.top.x - leftBase.x) * 0.30, y: item.top.y + capH * 0.50))
                    cap.addLine(to: leftBase)
                    cap.closeSubpath()
                    context.fill(cap, with: .linearGradient(
                        Gradient(colors: [colors.glow.color.opacity(0.64), colors.glow.color.opacity(0.18)]),
                        startPoint: item.top,
                        endPoint: CGPoint(x: item.top.x, y: item.top.y + capH)
                    ))
                }
            }
        }
        // 山腰云雾：柔和的横向雾带，慢慢从山间漫过去
        for i in 0..<Int(5 + 3 * d) {
            let y = h * (0.56 + CGFloat(i) * 0.085)
            let speed = 4 + Double(i) * 2
            let x = CGFloat((rand(i, 68) * Double(w) + t * speed).truncatingRemainder(dividingBy: Double(w) + 240)) - 120
            let cw = CGFloat(140 + rand(i, 69) * 90)
            let ch = CGFloat(10 + rand(i, 70) * 8)
            let rect = CGRect(x: x, y: y, width: cw, height: ch)
            context.fill(Path(ellipseIn: rect), with: .radialGradient(
                Gradient(colors: [colors.glow.color.opacity(0.10 + 0.06 * d), .clear]),
                center: CGPoint(x: rect.midX, y: rect.midY),
                startRadius: 0,
                endRadius: cw / 2
            ))
        }
    }

    private static func drawAuroraScene(
        _ context: inout GraphicsContext, w: CGFloat, h: CGFloat,
        colors: IslandThemePalette, t: Double, d: Double
    ) {
        drawStars(&context, w: w, h: h * 0.74, count: Int(22 + 22 * d), colors: colors, t: t, d: d * 0.8)
        drawHills(&context, w: w, h: h, color: colors.ground.color, baseline: h * 0.88,
                  amplitude: h * 0.05, phase: 0.4, opacity: 0.96,
                  rim: colors.accent.color.opacity(0.28), rimWidth: 1.1)
        let ww = Double(w)
        let hh = Double(h)
        // 五道起伏的极光帘幕：整层虚化一下，边缘柔得像真正的光幕
        var ribbons: [(path: Path, colors: [Color], start: CGPoint, end: CGPoint,
                       haloCenter: CGPoint, haloRadius: CGFloat, haloColor: Color)] = []
        var rays: [(CGPoint, CGPoint, Color)] = []
        for c in 0..<5 {
            let baseX = (0.02 + Double(c) * 0.19) * ww + 14
            let width = ww * (0.10 + rand(c, 81) * 0.07)
            let amp = 8 + rand(c, 82) * 13
            let phase = Double(c) * 1.37
            let colorA = (c % 2 == 0 ? colors.accent : colors.accent2).color
            let colorB = (c % 2 == 0 ? colors.accent2 : colors.accent).color
            let bottom = hh * (0.66 + rand(c, 83) * 0.14)
            let steps = 22
            var leftPts: [CGPoint] = []
            var rightPts: [CGPoint] = []
            for s in 0...steps {
                let p = Double(s) / Double(steps)
                let y = p * bottom
                let wave = sin(t * 0.5 + p * 4.6 + phase) * amp + p * 30
                let bandW = width * (0.62 + 0.38 * sin(p * 5.2 + phase + t * 0.3))
                let lx = baseX + wave
                leftPts.append(CGPoint(x: lx, y: y))
                rightPts.append(CGPoint(x: lx + bandW, y: y + sin(t * 0.4 + p * 3.1 + phase) * 4))
            }
            var ribbon = Path()
            ribbon.move(to: leftPts[0])
            for pt in leftPts.dropFirst() { ribbon.addLine(to: pt) }
            for pt in rightPts.reversed() { ribbon.addLine(to: pt) }
            ribbon.closeSubpath()
            ribbons.append((
                path: ribbon,
                colors: [
                    colorA.opacity(0.18 * d),
                    colorB.opacity(0.40 * d),
                    colorA.opacity(0.20 * d),
                    .clear,
                ],
                start: CGPoint(x: baseX, y: 0),
                end: CGPoint(x: baseX + 24, y: bottom),
                haloCenter: rightPts[steps],
                haloRadius: CGFloat(26 + rand(c, 87) * 20),
                haloColor: colorA
            ))
            // 帘幕里的竖向光丝（不虚化，保留一点细节）
            for r in 0..<6 {
                let idx = min(steps - 1, Int((Double(r) + 0.5) / 6 * Double(steps)))
                let lpt = leftPts[idx]
                let rpt = rightPts[idx]
                let rayX = lpt.x + (rpt.x - lpt.x) * CGFloat(0.16 + 0.68 * rand(c * 6 + r, 84))
                let rayEndX = rayX + CGFloat(8 + rand(c * 6 + r, 85) * 8)
                rays.append((
                    CGPoint(x: rayX, y: 0),
                    CGPoint(x: rayEndX, y: bottom * CGFloat(0.86)),
                    colorB.opacity((0.10 + 0.14 * rand(c * 6 + r, 86)) * d)
                ))
            }
        }
        context.drawLayer { auroraLayer in
            auroraLayer.addFilter(.blur(radius: 7))
            for ribbon in ribbons {
                auroraLayer.fill(ribbon.path, with: .linearGradient(
                    Gradient(colors: ribbon.colors),
                    startPoint: ribbon.start, endPoint: ribbon.end
                ))
                let radius = ribbon.haloRadius
                auroraLayer.fill(
                    Path(ellipseIn: CGRect(x: ribbon.haloCenter.x - radius, y: ribbon.haloCenter.y - radius * 0.55,
                                           width: radius * 2, height: radius * 1.1)),
                    with: .radialGradient(
                        Gradient(colors: [ribbon.haloColor.opacity(0.16 * d), .clear]),
                        center: ribbon.haloCenter, startRadius: 0, endRadius: radius
                    )
                )
            }
        }
        for (start, end, color) in rays {
            var ray = Path()
            ray.move(to: start)
            ray.addLine(to: end)
            context.stroke(ray, with: .color(color), lineWidth: 1.2)
        }
        // 极光映在雪地上的淡光
        context.fill(Path(CGRect(x: 0, y: h * 0.80, width: w, height: h * 0.2)), with: .linearGradient(
            Gradient(colors: [.clear, colors.accent.color.opacity(0.10 * d)]),
            startPoint: CGPoint(x: 0, y: h * 0.80), endPoint: CGPoint(x: 0, y: h)
        ))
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
        // 水雾：在潭面上方虚化散开
        context.drawLayer { mistLayer in
            mistLayer.addFilter(.blur(radius: 5))
            for i in 0..<Int(7 + 4 * d) {
                let cx = fallLeft - 20 + (fallRight - fallLeft + 40) * rand(i, 95) + sin(t * 0.5 + Double(i)) * 8
                let cy = poolTop - 6 + rand(i, 96) * 22
                let r = 16 + rand(i, 97) * 20
                mistLayer.fill(Path(ellipseIn: CGRect(x: cx - r, y: cy - r * 0.55, width: r * 2, height: r * 1.1)),
                               with: .color(colors.glow.color.opacity(0.12 + 0.10 * d)))
            }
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
        drawHills(&context, w: w, h: h, color: colors.ground.color, baseline: h * 0.9, amplitude: h * 0.04,
                  phase: 2.7, opacity: 0.95, rim: colors.glow.color.opacity(0.22), rimWidth: 1.0)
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
        // 草丛里的小花：一点暖色，风吹时跟着摆
        for i in 0..<Int(6 + 8 * d) {
            let x = rand(i, 104) * ww
            let baseY = hh * (0.76 + rand(i, 105) * 0.16) + sin(t * 1.1 + Double(x) * 0.02 + Double(i)) * 2
            let r = 1.2 + rand(i, 106) * 1.6
            let color = i % 2 == 0 ? colors.glow.color : colors.accent2.color
            context.fill(Path(ellipseIn: CGRect(x: x - r, y: baseY - r, width: r * 2, height: r * 2)),
                         with: .color(color.opacity(0.45 + 0.30 * d)))
            context.fill(Path(ellipseIn: CGRect(x: x - r * 0.35, y: baseY - r * 0.35, width: r * 0.7, height: r * 0.7)),
                         with: .color(colors.accent.color.opacity(0.7)))
        }
    }

    private static func drawThunderScene(
        _ context: inout GraphicsContext, w: CGFloat, h: CGFloat,
        colors: IslandThemePalette, t: Double, d: Double
    ) {
        // 乌云：多瓣叠成蓬松的云，再轻微虚化
        context.drawLayer { cloudLayer in
            cloudLayer.addFilter(.blur(radius: 4))
            for i in 0..<7 {
                let cx = w * CGFloat(0.04 + rand(i, 111) * 0.92)
                let cy = h * CGFloat(0.06 + rand(i, 112) * 0.18)
                let cw = CGFloat(80 + rand(i, 113) * 100)
                let ch = CGFloat(22 + rand(i, 114) * 16)
                let puffs: [(CGFloat, CGFloat, CGFloat)] = [(-0.30, 0.06, 0.62), (0.26, 0.08, 0.56), (0.0, -0.12, 0.78), (0.04, 0.04, 1.0)]
                for puff in puffs {
                    let pw = cw * puff.2
                    let ph = ch * puff.2
                    cloudLayer.fill(
                        Path(ellipseIn: CGRect(x: cx + cw * puff.0 - pw / 2, y: cy + ch * puff.1 - ph / 2, width: pw, height: ph)),
                        with: .color(colors.ground.color.opacity(0.82))
                    )
                }
            }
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
        // 闪电：每 3.4 秒劈一下，位置隔一次换一边；主干上挑两条分叉
        let phase = t.truncatingRemainder(dividingBy: 3.4)
        if phase < 0.4 {
            let fade = 1 - phase / 0.4
            let seed = Int(t / 3.4)
            let bx = w * CGFloat(0.28 + 0.44 * rand(seed, 119))
            var bolt = Path()
            var x = bx
            var y = h * 0.2
            bolt.move(to: CGPoint(x: x, y: y))
            var branchStarts: [CGPoint] = []
            for s in 1...6 {
                x += CGFloat(rand(seed * 7 + s, 120) - 0.5) * 26
                y += h * 0.092
                bolt.addLine(to: CGPoint(x: x, y: y))
                if s == 3 || s == 4 { branchStarts.append(CGPoint(x: x, y: y)) }
            }
            context.stroke(bolt, with: .color(colors.accent.color.opacity(0.36 * fade)), lineWidth: 5)
            context.stroke(bolt, with: .color(colors.glow.color.opacity(0.92 * fade)), lineWidth: 2)
            for (index, start) in branchStarts.enumerated() {
                var fork = Path()
                fork.move(to: start)
                let dir: CGFloat = index == 0 ? 1 : -1
                fork.addLine(to: CGPoint(x: start.x + dir * 16, y: start.y + h * 0.07))
                fork.addLine(to: CGPoint(x: start.x + dir * 9, y: start.y + h * 0.14))
                context.stroke(fork, with: .color(colors.glow.color.opacity(0.7 * fade)), lineWidth: 1.4)
            }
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
            // 胸鳍
            var fin = Path()
            fin.move(to: CGPoint(x: -s * 0.35, y: s * 0.2))
            fin.addQuadCurve(to: CGPoint(x: -s * 0.12, y: s * 0.72), control: CGPoint(x: -s * 0.62, y: s * 0.56))
            fin.addQuadCurve(to: CGPoint(x: s * 0.18, y: s * 0.32), control: CGPoint(x: s * 0.06, y: s * 0.58))
            fin.closeSubpath()
            layer.fill(fin, with: .color(colors.accent2.color.opacity(0.44)))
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
        color: Color, baseline: CGFloat, amplitude: CGFloat, phase: Double, opacity: Double,
        rim: Color? = nil, rimWidth: CGFloat = 1.2
    ) {
        let steps = 4
        let stepW = w / CGFloat(steps)
        var top = Path()
        top.move(to: CGPoint(x: 0, y: baseline + CGFloat(sin(phase)) * amplitude))
        for i in 0..<steps {
            let x0 = CGFloat(i) * stepW
            let x1 = x0 + stepW
            let y0 = baseline + CGFloat(sin(phase + Double(i) * 1.7)) * amplitude
            let y1 = baseline + CGFloat(sin(phase + Double(i + 1) * 1.7)) * amplitude
            top.addCurve(
                to: CGPoint(x: x1, y: y1),
                control1: CGPoint(x: x0 + stepW * 0.35, y: y0 - amplitude * 0.6),
                control2: CGPoint(x: x1 - stepW * 0.35, y: y1 + amplitude * 0.4)
            )
        }
        var path = top
        path.addLine(to: CGPoint(x: w, y: h))
        path.addLine(to: CGPoint(x: 0, y: h))
        path.closeSubpath()
        context.fill(path, with: .color(color.opacity(opacity)))
        // 山脊 / 雪脊的受光边
        if let rim {
            context.stroke(top, with: .color(rim), style: StrokeStyle(lineWidth: rimWidth, lineCap: .round))
        }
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
        count: Int, colors: IslandThemePalette, t: Double, d: Double,
        rotation: Double = 0
    ) {
        let center = CGPoint(x: w * 0.5, y: h * 0.52)
        let cosR = cos(rotation)
        let sinR = sin(rotation)
        for i in 0..<count {
            let x0 = rand(i, 11) * Double(w)
            let y0 = rand(i, 12) * Double(h)
            var x = x0
            var y = y0
            if rotation != 0 {
                let dx = x0 - Double(center.x)
                let dy = y0 - Double(center.y)
                x = Double(center.x) + dx * cosR - dy * sinR
                y = Double(center.y) + dx * sinR + dy * cosR
            }
            let r = 0.55 + rand(i, 13) * 1.30
            let twinkle = 0.5 + 0.5 * sin(t * (0.6 + rand(i, 14)) + Double(i))
            let opacity = (0.28 + 0.58 * twinkle) * (0.6 + 0.4 * d)
            let color = colors.glow.color
            // 亮的那些星星带一圈柔光和十字星芒
            if rand(i, 15) > 0.84 {
                let halo = r * 4.4
                context.fill(
                    Path(ellipseIn: CGRect(x: x - halo, y: y - halo, width: halo * 2, height: halo * 2)),
                    with: .radialGradient(
                        Gradient(colors: [color.opacity(opacity * 0.50), .clear]),
                        center: CGPoint(x: x, y: y), startRadius: 0, endRadius: CGFloat(halo)
                    )
                )
                drawMiniSparkle(&context, at: CGPoint(x: x, y: y), radius: CGFloat(r * 3.2),
                                color: color.opacity(opacity * 0.85), rotation: 0)
            }
            context.fill(Path(ellipseIn: CGRect(x: x - r, y: y - r, width: r * 2, height: r * 2)),
                         with: .color(color.opacity(opacity)))
        }
    }

    private static func drawSnowParticles(
        _ context: inout GraphicsContext, w: CGFloat, h: CGFloat,
        colors: IslandThemePalette, t: Double, d: Double, pointer: CGPoint?
    ) {
        drawSnowfall(&context, w: w, h: h, colors: colors, t: t, d: d * 0.8, pointer: pointer, seed: 7)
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

    /// 月亮：月晕 + 淡环 + 月面 + 几块很淡的月海
    private static func drawMoon(
        _ context: inout GraphicsContext, center: CGPoint, radius: CGFloat,
        color: Color, glow: Color, ring: Color
    ) {
        let halo = radius * 3.2
        context.fill(
            Path(ellipseIn: CGRect(x: center.x - halo, y: center.y - halo, width: halo * 2, height: halo * 2)),
            with: .radialGradient(Gradient(colors: [glow, .clear]), center: center, startRadius: radius * 0.2, endRadius: halo)
        )
        context.stroke(
            Path(ellipseIn: CGRect(x: center.x - radius * 1.32, y: center.y - radius * 1.32, width: radius * 2.64, height: radius * 2.64)),
            with: .color(ring), lineWidth: 1
        )
        let disc = Path(ellipseIn: CGRect(x: center.x - radius, y: center.y - radius, width: radius * 2, height: radius * 2))
        context.fill(disc, with: .linearGradient(
            Gradient(colors: [color, color.opacity(0.80)]),
            startPoint: CGPoint(x: center.x - radius * 0.4, y: center.y - radius),
            endPoint: CGPoint(x: center.x + radius * 0.4, y: center.y + radius)
        ))
        if radius > 3 {
            let craters: [(CGFloat, CGFloat, CGFloat)] = [(-0.32, -0.18, 0.20), (0.26, 0.12, 0.13), (-0.04, 0.36, 0.11)]
            for crater in craters {
                let r = radius * crater.2
                context.fill(
                    Path(ellipseIn: CGRect(x: center.x + radius * crater.0 - r, y: center.y + radius * crater.1 - r, width: r * 2, height: r * 2)),
                    with: .color(ring.opacity(0.55))
                )
            }
        }
    }

    /// 荷叶上的一颗水珠：影子 + 上亮下透的水滴 + 高光点
    private static func drawDewdrop(
        _ context: inout GraphicsContext, center: CGPoint, radius: CGFloat,
        colors: IslandThemePalette, alpha: Double
    ) {
        let r = max(radius, 1.4)
        context.fill(Path(ellipseIn: CGRect(x: center.x - r * 1.25, y: center.y + r * 0.45, width: r * 2.5, height: r * 0.8)),
                     with: .color(colors.ground.color.opacity(0.28)))
        context.fill(
            Path(ellipseIn: CGRect(x: center.x - r, y: center.y - r, width: r * 2, height: r * 2)),
            with: .radialGradient(
                Gradient(colors: [colors.glow.color.opacity(min(1, alpha + 0.2)), colors.accent.color.opacity(alpha * 0.4)]),
                center: CGPoint(x: center.x - r * 0.25, y: center.y - r * 0.25),
                startRadius: 0, endRadius: r * 1.2
            )
        )
        context.fill(
            Path(ellipseIn: CGRect(x: center.x - r * 0.52, y: center.y - r * 0.58, width: r * 0.52, height: r * 0.52)),
            with: .color(.white.opacity(0.75))
        )
    }

    /// 樱花瓣：底部收尖、顶部带一个小缺口（半径 r）
    private static func petalPath(radius r: CGFloat) -> Path {
        var path = Path()
        path.move(to: CGPoint(x: 0, y: r))
        path.addCurve(to: CGPoint(x: -r * 0.58, y: -r * 0.30),
                      control1: CGPoint(x: -r * 0.34, y: r * 0.46),
                      control2: CGPoint(x: -r * 0.82, y: r * 0.06))
        path.addCurve(to: CGPoint(x: -r * 0.16, y: -r * 0.72),
                      control1: CGPoint(x: -r * 0.50, y: -r * 0.56),
                      control2: CGPoint(x: -r * 0.28, y: -r * 0.74))
        path.addQuadCurve(to: CGPoint(x: r * 0.16, y: -r * 0.72), control: CGPoint(x: 0, y: -r * 0.52))
        path.addCurve(to: CGPoint(x: r * 0.58, y: -r * 0.30),
                      control1: CGPoint(x: r * 0.28, y: -r * 0.74),
                      control2: CGPoint(x: r * 0.50, y: -r * 0.56))
        path.addCurve(to: CGPoint(x: 0, y: r),
                      control1: CGPoint(x: r * 0.82, y: r * 0.06),
                      control2: CGPoint(x: r * 0.34, y: r * 0.46))
        path.closeSubpath()
        return path
    }

    /// 树叶：两头收尖（半径 r 为半长）
    private static func leafPath(radius r: CGFloat) -> Path {
        var path = Path()
        path.move(to: CGPoint(x: -r, y: 0))
        path.addCurve(to: CGPoint(x: r, y: 0),
                      control1: CGPoint(x: -r * 0.38, y: -r * 0.72),
                      control2: CGPoint(x: r * 0.38, y: -r * 0.72))
        path.addCurve(to: CGPoint(x: -r, y: 0),
                      control1: CGPoint(x: r * 0.38, y: r * 0.72),
                      control2: CGPoint(x: -r * 0.38, y: r * 0.72))
        path.closeSubpath()
        return path
    }

    /// 细长叶片（竹叶）：从原点朝 +x 伸出去，中段最宽
    private static func slenderLeafPath(length: CGFloat, width: CGFloat) -> Path {
        var path = Path()
        path.move(to: .zero)
        path.addQuadCurve(to: CGPoint(x: length, y: 0), control: CGPoint(x: length * 0.38, y: -width))
        path.addQuadCurve(to: .zero, control: CGPoint(x: length * 0.68, y: width * 0.7))
        path.closeSubpath()
        return path
    }

    /// 四角小星芒（亮星 / 边缘装饰用）
    private static func drawMiniSparkle(
        _ context: inout GraphicsContext, at center: CGPoint, radius: CGFloat,
        color: Color, rotation: Double = 0
    ) {
        context.drawLayer { layer in
            layer.translateBy(x: center.x, y: center.y)
            layer.rotate(by: Angle(radians: rotation))
            var path = Path()
            path.move(to: CGPoint(x: 0, y: -radius))
            path.addQuadCurve(to: CGPoint(x: radius, y: 0), control: .zero)
            path.addQuadCurve(to: CGPoint(x: 0, y: radius), control: .zero)
            path.addQuadCurve(to: CGPoint(x: -radius, y: 0), control: .zero)
            path.addQuadCurve(to: CGPoint(x: 0, y: -radius), control: .zero)
            path.closeSubpath()
            layer.fill(path, with: .color(color))
        }
    }

    // MARK: 雪花晶体

    /// 四种六出雪花晶型的单位路径（中心在原点、最大半径约 1）；画的时候缩放 + 旋转 + 描边
    private static let snowflakePaths: [Path] = (0..<4).map { makeSnowflakePath(variant: $0) }

    private static func makeSnowflakePath(variant: Int) -> Path {
        var path = Path()
        let armAngles = (0..<6).map { Double($0) * Double.pi / 3 - Double.pi / 2 }
        func point(_ angle: Double, _ radius: Double, from origin: CGPoint = .zero) -> CGPoint {
            CGPoint(x: origin.x + CGFloat(cos(angle)) * CGFloat(radius),
                    y: origin.y + CGFloat(sin(angle)) * CGFloat(radius))
        }
        func addHexagon(_ radius: CGFloat) {
            for i in 0..<6 {
                let p = point(Double(i) * Double.pi / 3, radius)
                if i == 0 { path.move(to: p) } else { path.addLine(to: p) }
            }
            path.closeSubpath()
        }
        func addDiamond(along angle: Double, inner: Double, outer: Double, halfWidth: Double) {
            let mid = point(angle, (inner + outer) / 2)
            let i0 = point(angle, inner)
            let o0 = point(angle, outer)
            let left = point(angle + Double.pi / 2, halfWidth, from: mid)
            let right = point(angle - Double.pi / 2, halfWidth, from: mid)
            path.move(to: i0)
            path.addLine(to: left)
            path.addLine(to: o0)
            path.addLine(to: right)
            path.closeSubpath()
        }
        switch variant {
        case 0:
            // 经典六出：主枝 + 三对侧枝 + 中心六角
            for angle in armAngles {
                path.move(to: .zero)
                path.addLine(to: point(angle, 1.0))
                for (dist, len) in [(0.34, 0.24), (0.58, 0.32), (0.82, 0.20)] {
                    let origin = point(angle, dist)
                    for side in [-1.0, 1.0] {
                        path.move(to: origin)
                        path.addLine(to: point(angle + side * Double.pi / 3, len, from: origin))
                    }
                }
            }
            addHexagon(0.12)
        case 1:
            // 蕨叶：三对侧枝，侧枝上再挑一根小叉
            for angle in armAngles {
                path.move(to: .zero)
                path.addLine(to: point(angle, 1.0))
                for (dist, len) in [(0.28, 0.22), (0.50, 0.30), (0.72, 0.24)] {
                    let origin = point(angle, dist)
                    for side in [-1.0, 1.0] {
                        let tip = point(angle + side * Double.pi / 3, len, from: origin)
                        path.move(to: origin)
                        path.addLine(to: tip)
                        let mid = CGPoint(x: origin.x + (tip.x - origin.x) * 0.56,
                                          y: origin.y + (tip.y - origin.y) * 0.56)
                        path.move(to: mid)
                        path.addLine(to: point(angle, len * 0.42, from: mid))
                    }
                }
            }
            addHexagon(0.15)
        case 2:
            // 板状：中心六角板 + 短臂 + 菱形端点
            addHexagon(0.30)
            addHexagon(0.19)
            for angle in armAngles {
                path.move(to: point(angle, 0.32))
                path.addLine(to: point(angle, 0.72))
                addDiamond(along: angle, inner: 0.74, outer: 0.99, halfWidth: 0.07)
            }
        default:
            // 星尘：细臂 + 一对小侧枝 + 菱形端点
            for angle in armAngles {
                path.move(to: .zero)
                path.addLine(to: point(angle, 0.86))
                let origin = point(angle, 0.54)
                for side in [-1.0, 1.0] {
                    path.move(to: origin)
                    path.addLine(to: point(angle + side * Double.pi / 3, 0.20, from: origin))
                }
                addDiamond(along: angle, inner: 0.80, outer: 1.0, halfWidth: 0.05)
            }
            path.addEllipse(in: CGRect(x: -0.04, y: -0.04, width: 0.08, height: 0.08))
        }
        return path
    }

    private static func drawSnowflake(
        _ context: inout GraphicsContext, at center: CGPoint, radius: CGFloat,
        rotation: Double, variant: Int, color: Color, lineWidth: CGFloat, haloOpacity: Double = 0
    ) {
        if haloOpacity > 0 {
            let halo = radius * 2.1
            context.fill(
                Path(ellipseIn: CGRect(x: center.x - halo, y: center.y - halo, width: halo * 2, height: halo * 2)),
                with: .radialGradient(
                    Gradient(colors: [color.opacity(haloOpacity), .clear]),
                    center: center, startRadius: 0, endRadius: halo
                )
            )
        }
        let scale = max(radius, 0.5)
        let path = snowflakePaths[abs(variant) % snowflakePaths.count]
        context.drawLayer { layer in
            layer.translateBy(x: center.x, y: center.y)
            layer.rotate(by: Angle(radians: rotation))
            layer.scaleBy(x: scale, y: scale)
            layer.stroke(
                path,
                with: .color(color),
                style: StrokeStyle(lineWidth: max(lineWidth / scale, 0.01), lineCap: .round, lineJoin: .round)
            )
        }
    }

    /// 飘雪：远层雪尘（小圆点）/ 中层小六出 / 近层大晶体，三层景深；指针靠近时雪花被轻轻荡开
    private static func drawSnowfall(
        _ context: inout GraphicsContext, w: CGFloat, h: CGFloat,
        colors: IslandThemePalette, t: Double, d: Double, pointer: CGPoint?, seed: Int
    ) {
        let ww = Double(w)
        let hh = Double(h)
        let pointerX = pointer.map { Double($0.x) * ww }
        let pointerY = pointer.map { Double($0.y) * hh }
        let px = pointer.map { Double($0.x - 0.5) * 10 } ?? 0
        let py = pointer.map { Double($0.y - 0.5) * 5 } ?? 0

        func pushed(_ x: Double, _ y: Double, radius: Double) -> CGPoint {
            var outX = x
            var outY = y
            if let pointerX, let pointerY {
                let dx = x - pointerX
                let dy = y - pointerY
                let dist = sqrt(dx * dx + dy * dy)
                if dist < 78, dist > 0.01 {
                    let push = (1 - dist / 78) * radius * 0.9
                    outX += dx / dist * push
                    outY += dy / dist * push
                }
            }
            return CGPoint(x: outX, y: outY)
        }

        // 远层：细雪 / 雪尘（多、慢、淡）
        let farCount = Int(24 + 26 * d)
        for i in 0..<farCount {
            let k = i + seed * 97
            let x0 = rand(k, 201) * ww
            let y0 = rand(k, 202) * hh
            let fall = 5 + rand(k, 203) * 9
            let sway = sin(t * (0.3 + rand(k, 204) * 0.35) + Double(i)) * (1.5 + rand(k, 205) * 3)
            let x = (x0 + sway + px * 0.35 + t * 2.5).truncatingRemainder(dividingBy: ww + 12) - 6
            let y = (y0 + t * fall + py * 0.3).truncatingRemainder(dividingBy: hh + 12) - 6
            let r = 0.55 + rand(k, 206) * 1.15
            let twinkle = 0.72 + 0.28 * sin(t * (0.8 + rand(k, 207)) + Double(i) * 1.7)
            let alpha = (0.24 + 0.34 * d) * twinkle
            context.fill(
                Path(ellipseIn: CGRect(x: x - r, y: y - r, width: r * 2, height: r * 2)),
                with: .color(colors.glow.color.opacity(alpha))
            )
        }

        // 中层：小六出雪花
        let midCount = Int(7 + 9 * d)
        for i in 0..<midCount {
            let k = i + seed * 131
            let variant = (i + seed) % 4
            let radius = 2.0 + rand(k, 211) * 2.4
            let fall = 11 + rand(k, 212) * 12
            let drift = 4 + rand(k, 213) * 7
            let phase = rand(k, 214) * 6.28
            let x0 = rand(k, 215) * ww
            let y0 = rand(k, 216) * hh
            let x = (x0 + sin(t * (0.4 + rand(k, 217) * 0.3) + phase) * drift + t * 3 + px * 0.6)
                .truncatingRemainder(dividingBy: ww + 24) - 12
            let y = (y0 + t * fall + py * 0.5).truncatingRemainder(dividingBy: hh + 24) - 12
            let pt = pushed(x, y, radius: radius)
            let rotation = t * (0.18 + rand(k, 218) * 0.42) + phase
            let alpha = 0.46 + 0.36 * d
            drawSnowflake(
                &context, at: pt, radius: CGFloat(radius), rotation: rotation, variant: variant,
                color: colors.glow.color.opacity(alpha), lineWidth: 0.76
            )
        }

        // 近层：大雪花晶体（带柔光，一眼认得出是雪花）
        let nearCount = Int(3 + 5 * d)
        for i in 0..<nearCount {
            let k = i + seed * 167
            let variant = (i * 3 + 1 + seed) % 4
            let radius = 5.6 + rand(k, 221) * 4.6
            let fall = 19 + rand(k, 222) * 15
            let drift = 8 + rand(k, 223) * 8
            let phase = rand(k, 224) * 6.28
            let x0 = rand(k, 225) * ww
            let y0 = rand(k, 226) * hh
            let x = (x0 + sin(t * (0.32 + rand(k, 227) * 0.25) + phase) * drift + t * 4 + px)
                .truncatingRemainder(dividingBy: ww + 36) - 18
            let y = (y0 + t * fall + py).truncatingRemainder(dividingBy: hh + 36) - 18
            let pt = pushed(x, y, radius: radius)
            let rotation = t * (0.22 + rand(k, 228) * 0.32) + phase
            let twinkle = 0.82 + 0.18 * sin(t * 1.1 + phase)
            let alpha = (0.66 + 0.26 * d) * twinkle
            drawSnowflake(
                &context, at: pt, radius: CGFloat(radius), rotation: rotation, variant: variant,
                color: colors.glow.color.opacity(alpha), lineWidth: 1.25,
                haloOpacity: 0.11 + 0.09 * d
            )
        }
    }

    /// 底边积雪：贴底起伏的一层雪堆；`profile` 是各段的厚度倍率（扫雪模型传入），不传用基准形。
    /// 被扫开的段会露出低洼、拨到旁边的雪堆成小丘，低洼处腾起一点雪尘
    private static func drawSnowBank(
        _ context: inout GraphicsContext, w: CGFloat, h: CGFloat,
        colors: IslandThemePalette, t: Double, d: Double, profile: [Double]?
    ) {
        let values = profile ?? IslandSnowGroundState.baseProfile
        guard values.count >= 2 else { return }
        let count = values.count
        let baseThickness = max(4.4, h * 0.060) * CGFloat(0.78 + 0.22 * d)
        func thickness(_ i: Int) -> CGFloat {
            baseThickness * CGFloat(values[min(max(i, 0), count - 1)])
        }
        // 贴边的冷白柔光
        let glowH = max(12, baseThickness * 2.6)
        context.fill(Path(CGRect(x: 0, y: h - glowH, width: w, height: glowH)), with: .linearGradient(
            Gradient(colors: [.clear, colors.glow.color.opacity(0.06 + 0.05 * d)]),
            startPoint: CGPoint(x: 0, y: h - glowH), endPoint: CGPoint(x: 0, y: h)
        ))
        // 起伏的雪线
        var top = Path()
        top.move(to: CGPoint(x: 0, y: h - thickness(0)))
        for i in 1..<count {
            let x0 = w * CGFloat(i - 1) / CGFloat(count - 1)
            let x1 = w * CGFloat(i) / CGFloat(count - 1)
            let y0 = h - thickness(i - 1)
            let y1 = h - thickness(i)
            top.addQuadCurve(
                to: CGPoint(x: x1, y: y1),
                control: CGPoint(x: (x0 + x1) / 2, y: (y0 + y1) / 2 - 0.9)
            )
        }
        var bank = top
        bank.addLine(to: CGPoint(x: w, y: h))
        bank.addLine(to: CGPoint(x: 0, y: h))
        bank.closeSubpath()
        context.fill(bank, with: .linearGradient(
            Gradient(colors: [
                colors.glow.color.opacity(0.95),
                colors.glow.color.opacity(0.86),
                colors.accent2.color.opacity(0.58),
            ]),
            startPoint: CGPoint(x: 0, y: h - baseThickness * 1.6),
            endPoint: CGPoint(x: 0, y: h)
        ))
        // 雪脊亮边
        context.stroke(top, with: .color(colors.glow.color.opacity(0.90)),
                       style: StrokeStyle(lineWidth: 1.15, lineCap: .round, lineJoin: .round))
        // 雪面细闪 + 找到被扫得最厉害的一段
        var sweptIndex = 0
        var maxSweep = 0.0
        for i in 0..<count {
            let base = IslandSnowGroundState.baseProfile[min(i, IslandSnowGroundState.baseProfile.count - 1)]
            let diff = base - values[i]
            if diff > maxSweep {
                maxSweep = diff
                sweptIndex = i
            }
            if i % 4 == 0 {
                let x = w * CGFloat(i) / CGFloat(count - 1)
                let y = h - thickness(i) + 1.3
                let twinkle = 0.35 + 0.65 * (0.5 + 0.5 * sin(t * 1.6 + Double(i) * 1.3))
                let r = CGFloat(0.65 + 0.55 * rand(i, 611))
                context.fill(Path(ellipseIn: CGRect(x: x - r, y: y - r, width: r * 2, height: r * 2)),
                             with: .color(colors.glow.color.opacity((0.28 + 0.34 * twinkle) * (0.7 + 0.3 * d))))
            }
        }
        // 刚被扫开的地方腾起一小团雪尘（偏差越大雪尘越明显）
        if maxSweep > 0.05 {
            let energy = min(1, maxSweep / 0.45)
            let cx = w * CGFloat(sweptIndex) / CGFloat(count - 1)
            let baseY = h - thickness(sweptIndex) + 1
            for k in 0..<6 {
                let phase = (t * (0.85 + rand(k, 601) * 0.7) + rand(k, 602)).truncatingRemainder(dividingBy: 1.0)
                let dx = CGFloat((rand(k, 603) - 0.5) * 54 * energy + sin(t * 2.1 + Double(k)) * 8)
                let dy = CGFloat(-phase * (12 + 12 * rand(k, 604)) * energy)
                let r = CGFloat((0.55 + rand(k, 605) * 1.0) * (0.5 + 0.8 * energy))
                context.fill(
                    Path(ellipseIn: CGRect(x: cx + dx - r, y: baseY + dy - r, width: r * 2, height: r * 2)),
                    with: .color(colors.glow.color.opacity((1 - phase) * 0.55 * energy))
                )
            }
        }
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
        // 上沿 / 下沿的装饰：按场景换形状（雪花 / 花瓣 / 叶片 / 水滴 / 星芒 / 小亮点）
        let isSnowScene = scene == .snow || scene == .train
        if isSnowScene {
            // 雪景：贴边一层薄霜雾，加深「雪落在边上」的感觉
            let frostH = min(max(h * 0.17, 10), 24)
            context.fill(Path(CGRect(x: 0, y: 0, width: w, height: frostH)), with: .linearGradient(
                Gradient(colors: [colors.glow.color.opacity(0.10 + 0.06 * d), .clear]),
                startPoint: .zero, endPoint: CGPoint(x: 0, y: frostH)
            ))
            context.fill(Path(CGRect(x: 0, y: h - frostH, width: w, height: frostH)), with: .linearGradient(
                Gradient(colors: [.clear, colors.glow.color.opacity(0.08 + 0.05 * d)]),
                startPoint: CGPoint(x: 0, y: h - frostH), endPoint: CGPoint(x: 0, y: h)
            ))
        }
        let count = Int(14 + 10 * d)
        let color: Color
        switch scene {
        case .snow, .train:
            color = colors.glow.color
        case .petals, .leaves, .bamboo, .lotus:
            color = colors.accent.color
        case .rain, .thunder, .waterfall:
            color = colors.accent2.color
        default:
            color = colors.accent2.color
        }
        for i in 0..<count {
            let x = rand(i, 31) * Double(w)
            let top = i % 2 == 0
            let y = top ? 3.5 + rand(i, 32) * 9.5 : Double(h) - 3.5 - rand(i, 33) * 9.5
            let r = 0.9 + rand(i, 34) * 1.7
            let twinkle = 0.55 + 0.45 * sin(t * 1.1 + Double(i) * 1.7)
            let alpha = (0.35 + 0.35 * d) * twinkle
            switch scene {
            case .snow, .train:
                // 小六出雪花
                drawSnowflake(
                    &context, at: CGPoint(x: x, y: y), radius: CGFloat(r * 1.5 + 1.1),
                    rotation: t * (0.18 + rand(i, 35) * 0.25) + rand(i, 36) * 6.28,
                    variant: i % 4, color: color.opacity(alpha), lineWidth: 0.68,
                    haloOpacity: 0.07
                )
            case .petals:
                context.drawLayer { layer in
                    layer.translateBy(x: x, y: y)
                    layer.rotate(by: Angle(radians: rand(i, 35) * 6.28 + t * 0.25))
                    layer.fill(petalPath(radius: CGFloat(r * 1.25)),
                               with: .color(color.opacity(alpha * 0.85)))
                }
            case .leaves, .bamboo, .lotus:
                context.drawLayer { layer in
                    layer.translateBy(x: x, y: y)
                    layer.rotate(by: Angle(radians: rand(i, 35) * 6.28 + t * 0.18))
                    layer.fill(leafPath(radius: CGFloat(r * 1.7)),
                               with: .color(color.opacity(alpha * 0.9)))
                }
            case .rain, .thunder, .waterfall:
                // 小水滴
                let s = CGFloat(r * 1.2)
                var drop = Path()
                drop.move(to: CGPoint(x: x, y: y - s))
                drop.addQuadCurve(to: CGPoint(x: x, y: y + s * 0.85),
                                  control: CGPoint(x: x + s * 0.85, y: y + s * 0.25))
                drop.addQuadCurve(to: CGPoint(x: x, y: y - s),
                                  control: CGPoint(x: x - s * 0.85, y: y + s * 0.25))
                context.fill(drop, with: .color(color.opacity(alpha * 0.85)))
            case .stars, .aurora, .fireflies, .moon, .clouds, .peaks:
                drawMiniSparkle(&context, at: CGPoint(x: x, y: y), radius: CGFloat(r * 2.0),
                                color: color.opacity(alpha), rotation: rand(i, 37) * 0.5)
            default:
                context.fill(Path(ellipseIn: CGRect(x: x - r, y: y - r, width: r * 2, height: r * 2)),
                             with: .color(color.opacity(alpha)))
            }
        }
        // 上下沿一条很淡的亮边
        let edgeAlpha = isSnowScene ? 0.16 : 0.10
        context.fill(Path(CGRect(x: 0, y: 0, width: w, height: 1.5)), with: .color(colors.glow.color.opacity(edgeAlpha)))
        context.fill(Path(CGRect(x: 0, y: h - 1.5, width: w, height: 1.5)), with: .color(colors.glow.color.opacity(edgeAlpha * 0.8)))
    }

    /// 确定性伪随机：同一索引每帧一样，粒子不会乱跳
    private static func rand(_ index: Int, _ salt: Int) -> Double {
        let value = sin(Double(index * 127 + salt * 311) * 12.9898) * 43758.5453
        return value - floor(value)
    }
}
