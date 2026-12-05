import SwiftUI

// MARK: - 单一主题的调色板

/// 全 app 只有一套主题：中性墨纸底 + 模块色晕。这是它在「某模块 × 某外观」
/// 下的调色板——面板根（themedPanel）算好一份，经环境注入整棵子树，子视图读
/// `@Environment(\.appPalette)`。
struct AppPalette: Equatable {
    let identity: ModuleIdentity
    let isDark: Bool

    var face: IdentityFace { identity.face(isDark: isDark) }
    /// 强调色：搜索镜 / 聚焦环 / 激活态图标 / 主按钮文字以外的着色
    var accent: Color { face.accent }
    /// 主按钮 / 磁贴渐变
    var gradient: [Color] { face.gradient }
    /// 色晕 / 发光用的亮色
    var halo: Color { face.halo }

    // MARK: 表面

    var baseTop: Color { isDark ? dsHex(0x20222C) : dsHex(0xFCFCFE) }
    var baseBottom: Color { isDark ? dsHex(0x121319) : dsHex(0xEDF0F5) }
    var base: LinearGradient {
        LinearGradient(colors: [baseTop, baseBottom], startPoint: .top, endPoint: .bottom)
    }
    /// 色晕浓度：浅色里颜色天生显淡，给浓一档；深色里天生显艳，适中最耐看
    var haloAlpha: Double { isDark ? 0.34 : 0.39 }
    var secondAlpha: Double { isDark ? 0.13 : 0.16 }
    /// 顶部受光：玻璃面板被上方照亮的那一层
    var keyLight: Color { isDark ? .white.opacity(0.06) : .white.opacity(0.7) }
    /// 发光描边的上缘：吃到模块色，往下退成中性发丝线
    var rimTop: Color { halo.opacity(isDark ? 0.8 : 0.65) }
    var hairline: Color { isDark ? .white.opacity(0.11) : .black.opacity(0.08) }

    // MARK: 内容层

    /// 浮在色晕上的「纸片」：输入区 / 译文区 / 列表行
    var cardFill: Color { isDark ? .white.opacity(0.07) : .white.opacity(0.78) }
    var cardBorder: Color { isDark ? .white.opacity(0.10) : .black.opacity(0.06) }
    var hoverFill: Color { isDark ? .white.opacity(0.09) : .black.opacity(0.05) }
    var selectedFill: Color { halo.opacity(isDark ? 0.22 : 0.18) }
    var selectedStroke: Color { halo.opacity(0.55) }
    var divider: Color { hairline }
    /// 「展开全部」这类胶囊
    var pillFill: Color { isDark ? .white.opacity(0.07) : .black.opacity(0.04) }
    var pillHoverFill: Color { isDark ? .white.opacity(0.12) : .black.opacity(0.08) }
}

// MARK: - 动效档位

/// 设置 → 通用 → 动态效果。「精简」与系统「减弱动态效果」等效：不做出场回弹、
/// 按压缩放、色晕呼吸，只保留直接切换
enum MotionSettings {
    static let storageKey = "ui.motionLevel"
    static let full = "full"
    static let reduced = "reduced"
}

// MARK: - 环境注入

private struct AppPaletteKey: EnvironmentKey {
    static let defaultValue = AppPalette(identity: .launcher, isDark: false)
}

private struct ModuleIdentityKey: EnvironmentKey {
    static let defaultValue: ModuleIdentity? = nil
}

private struct ExpressiveMotionKey: EnvironmentKey {
    static let defaultValue = true
}

extension EnvironmentValues {
    /// 当前面板的调色板（themedPanel 注入）
    var appPalette: AppPalette {
        get { self[AppPaletteKey.self] }
        set { self[AppPaletteKey.self] = newValue }
    }

    /// 当前面板属于哪个模块（themedPanel 注入）
    var moduleIdentity: ModuleIdentity? {
        get { self[ModuleIdentityKey.self] }
        set { self[ModuleIdentityKey.self] = newValue }
    }

    /// 动效是否走「生动」档：设置没选精简、且系统没开「减弱动态效果」
    var dsExpressive: Bool {
        get { self[ExpressiveMotionKey.self] }
        set { self[ExpressiveMotionKey.self] = newValue }
    }
}

// MARK: - 面板外壳

extension View {
    /// 面板根：算出该模块在当前外观下的调色板，画主题外壳（墨纸底 + 模块色晕
    /// + 顶部受光 + 发光描边 + 投影），并把调色板 / 模块身份 / 强调色注入子树。
    /// - Parameter chrome: 投影预设，语义同 panelChrome（.compact 需宿主留余量）
    /// - Parameter breathing: 面板可见时色晕缓慢呼吸（「生动」档才生效）
    /// - Parameter haloStrength: 色晕强度系数（1 = 整档）。又矮又长的小浮岛
    ///   （截图工具栏）整个落在色晕最浓的顶部，按整档会染得太艳，压低用
    func themedPanel(
        _ identity: ModuleIdentity,
        chrome: DSPanelChrome = .host,
        breathing: Bool = true,
        radius: CGFloat = DS.Radius.panel,
        haloStrength: Double = 1
    ) -> some View {
        modifier(ThemedPanelModifier(
            identity: identity, chrome: chrome, breathing: breathing, radius: radius, haloStrength: haloStrength
        ))
    }
}

struct ThemedPanelModifier: ViewModifier {
    let identity: ModuleIdentity
    let chrome: DSPanelChrome
    let breathing: Bool
    let radius: CGFloat
    let haloStrength: Double

    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @AppStorage(MotionSettings.storageKey) private var motionLevel = MotionSettings.full

    private var expressive: Bool {
        !reduceMotion && motionLevel != MotionSettings.reduced
    }

    func body(content: Content) -> some View {
        let palette = AppPalette(identity: identity, isDark: colorScheme == .dark)
        let shape = RoundedRectangle(cornerRadius: radius, style: .continuous)
        content
            // 质感层（色晕 + 受光）：画在底色之上、内容之下，被下面的 clipShape 锁进圆角
            .background {
                PanelBackdrop(palette: palette, breathing: breathing && expressive, strength: haloStrength)
            }
            .background(palette.base, in: shape)
            .clipShape(shape)
            .overlay {
                shape.strokeBorder(
                    LinearGradient(
                        stops: [
                            .init(color: palette.rimTop, location: 0),
                            .init(color: palette.hairline, location: 0.42),
                            .init(color: palette.hairline, location: 1),
                        ],
                        startPoint: .top, endPoint: .bottom
                    ),
                    lineWidth: 1
                )
            }
            .dsPanelShadow(chrome)
            .environment(\.appPalette, palette)
            .environment(\.moduleIdentity, identity)
            // 子树里所有 Color.accentColor / 系统控件着色跟着换成模块色：
            // 选中态 / 开关 / 命中高亮不用逐处改
            .tint(palette.accent)
            .environment(\.dsExpressive, expressive)
    }
}

/// 只取模块强调色、不换面板外壳：标准窗口（截图历史）这类保留系统窗口
/// 底色的面，只让选中环 / 按钮等着色点变成模块色
extension View {
    func moduleTint(_ identity: ModuleIdentity) -> some View {
        modifier(ModuleTintModifier(identity: identity))
    }
}

struct ModuleTintModifier: ViewModifier {
    let identity: ModuleIdentity
    @Environment(\.colorScheme) private var colorScheme

    func body(content: Content) -> some View {
        let palette = AppPalette(identity: identity, isDark: colorScheme == .dark)
        content
            .environment(\.appPalette, palette)
            .environment(\.moduleIdentity, identity)
            .tint(palette.accent)
    }
}

/// 主题的质感层：顶部居中一颗模块色大光晕、对角一颗副色、顶部受光。
///
/// 光晕半径取「宽度的 0.72」与「高度的 1.6」里较小的那个——又宽又矮的
/// 抽屉（剪贴板卡带 88% 屏宽 × 316）若只按宽度算，整条抽屉会被均匀染色、
/// 看不出渐变；收半径的同时把光晕横向拉宽（最多 2.4 倍），仍是一条横贯
/// 顶部的光。启动台 / 翻译这类接近方形的面板不受影响（拉伸比为 1）
struct PanelBackdrop: View {
    let palette: AppPalette
    var breathing = false
    /// 色晕强度系数（1 = 整档；小浮岛压低用）
    var strength: Double = 1
    @StateObject private var clock = BreathClock()

    var body: some View {
        GeometryReader { geo in
            let width = geo.size.width
            let height = geo.size.height
            let radius = min(width * 0.72, height * 1.6)
            let stretch = radius > 0 ? max(1, min(width / (radius * 2) * 1.2, 2.4)) : 1
            ZStack {
                RadialGradient(
                    colors: [palette.halo.opacity(palette.haloAlpha * intensity * strength), .clear],
                    center: .center,
                    startRadius: 0,
                    endRadius: radius
                )
                .frame(width: radius * 2, height: radius * 2)
                .scaleEffect(x: stretch, y: 1)
                .position(x: width / 2, y: height * (breathing && clock.inhale ? -0.08 : -0.14))
                .animation(.easeInOut(duration: DS.Motion.breathe), value: clock.inhale)
                RadialGradient(
                    colors: [palette.gradient[1].opacity(palette.secondAlpha * strength), .clear],
                    center: UnitPoint(x: 1.04, y: 1.06),
                    startRadius: 0,
                    endRadius: min(width * 0.62, height * 1.5)
                )
                LinearGradient(
                    stops: [
                        .init(color: palette.keyLight, location: 0),
                        .init(color: .clear, location: 1),
                    ],
                    startPoint: .top, endPoint: .bottom
                )
                .frame(height: 110)
                .frame(maxHeight: .infinity, alignment: .top)
            }
        }
        .onAppear { clock.setRunning(breathing) }
        .onChange(of: breathing) { _, running in clock.setRunning(running) }
    }

    /// 呼吸时在 0.88–1.12 间缓慢起伏；不呼吸就停在满值
    private var intensity: Double {
        breathing ? (clock.inhale ? 1.12 : 0.88) : 1
    }
}

/// 色晕呼吸的节拍器：每半个周期翻一次，由 SwiftUI 动画补间。
/// 不用 repeatForever——面板 orderOut 后 SwiftUI 不发 onDisappear，
/// 常驻动画会在看不见的窗口里一直跑；这里每 5 秒才动一次状态
@MainActor
final class BreathClock: ObservableObject {
    @Published var inhale = false
    private var timer: Timer?

    func setRunning(_ running: Bool) {
        guard running != (timer != nil) else { return }
        if running {
            timer = Timer.scheduledTimer(withTimeInterval: DS.Motion.breathe, repeats: true) { [weak self] _ in
                MainActor.assumeIsolated { self?.inhale.toggle() }
            }
        } else {
            timer?.invalidate()
            timer = nil
        }
    }

    deinit {
        timer?.invalidate()
    }
}

// MARK: - 内容卡片

extension View {
    /// 主题内容卡片：纸片浮在色晕上（投影画在背景形状上，不给内容加阴影——
    /// 输入框这类 NSView 内容加 shadow 会发虚）
    /// - Parameter glow: 传入模块色即带同色光晕（聚焦态）
    func themedCard(radius: CGFloat = DS.Radius.control, glow: Color? = nil) -> some View {
        modifier(ThemedCardModifier(radius: radius, glow: glow))
    }
}

struct ThemedCardModifier: ViewModifier {
    let radius: CGFloat
    let glow: Color?
    @Environment(\.appPalette) private var palette

    func body(content: Content) -> some View {
        let shape = RoundedRectangle(cornerRadius: radius, style: .continuous)
        content
            .background {
                shape.fill(palette.cardFill)
                    .shadow(
                        color: glow ?? .black.opacity(palette.isDark ? 0.22 : 0.05),
                        radius: glow == nil ? 7 : 8,
                        y: 2
                    )
            }
            .overlay { shape.strokeBorder(palette.cardBorder, lineWidth: 1) }
    }
}

// MARK: - 主按钮

/// 模块色渐变主按钮：白字 + 渐变胶囊 + 同色光晕；按下缩到 0.94、松手带回弹
struct DSGradientButtonStyle: ButtonStyle {
    @Environment(\.appPalette) private var palette
    @Environment(\.dsExpressive) private var expressive
    @Environment(\.isEnabled) private var isEnabled

    func makeBody(configuration: Configuration) -> some View {
        let pressed = configuration.isPressed
        configuration.label
            .font(.system(size: 13, weight: .semibold))
            .foregroundStyle(.white)
            .padding(.horizontal, 16)
            .padding(.vertical, 5)
            .background {
                Capsule()
                    .fill(LinearGradient(colors: palette.gradient, startPoint: .top, endPoint: .bottom))
                    .shadow(color: palette.halo.opacity(pressed ? 0.75 : 0.45), radius: pressed ? 12 : 8, y: 3)
            }
            .scaleEffect(pressed && expressive ? 0.94 : 1)
            .opacity(isEnabled ? 1 : 0.4)
            .animation(pressed ? DS.Motion.quick : DS.Motion.lively, value: pressed)
            .contentShape(Capsule())
    }
}

// MARK: - 图标磁贴

/// 设置里图标磁贴的取色方式
enum TileStyle {
    /// 模块身份色
    case identity(ModuleIdentity)
    /// 单色（权限 = 蓝、灵动岛 = 黑）
    case tinted(Color)
    /// 中性灰（通用 / 关于）
    case neutral
}

/// 图标磁贴：渐变圆角底 + 白色符号 + 同色微光。设置侧栏（22pt）与模块
/// 详情页头部（40pt）共用，模块色在这两处天然一致
struct DSTile: View {
    let symbol: String
    let style: TileStyle
    var size: CGFloat = 22
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        ZStack {
            RoundedRectangle(cornerRadius: size * 0.25, style: .continuous)
                .fill(LinearGradient(colors: colors, startPoint: .topLeading, endPoint: .bottomTrailing))
            Image(systemName: symbol)
                .font(.system(size: size * 0.55, weight: .semibold))
                .foregroundStyle(.white)
        }
        .frame(width: size, height: size)
        .shadow(color: glow, radius: size * 0.22, y: 1.5)
    }

    private var colors: [Color] {
        switch style {
        case .identity(let identity):
            return identity.face(isDark: colorScheme == .dark).gradient
        case .tinted(let color):
            return [color.opacity(0.95), color.opacity(0.72)]
        case .neutral:
            return [Color(white: 0.58), Color(white: 0.40)]
        }
    }

    private var glow: Color {
        switch style {
        case .identity(let identity):
            return identity.face(isDark: colorScheme == .dark).halo.opacity(0.4)
        case .tinted(let color):
            return color.opacity(0.25)
        case .neutral:
            return .black.opacity(0.15)
        }
    }
}

// MARK: - 轻按压

/// 图标按钮的按压反馈：按下缩到 0.86，松手带一点回弹。样式本体透明，
/// 着色 / 尺寸仍由调用方的 label 决定（与 .plain 等价，只多一层缩放）
struct DSPressButtonStyle: ButtonStyle {
    var scale: CGFloat = 0.86
    @Environment(\.dsExpressive) private var expressive

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .contentShape(Rectangle())
            .scaleEffect(configuration.isPressed && expressive ? scale : 1)
            .animation(configuration.isPressed ? DS.Motion.quick : DS.Motion.lively, value: configuration.isPressed)
    }
}
