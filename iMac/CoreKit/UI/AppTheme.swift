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

    /// 深色的底要够深：光压在中灰底上成了颜料，压在近黑的底上才是光。原先顶部
    /// #20222C（上下亮度差一倍），叠上色晕和受光后整个上半截发灰
    var baseTop: Color { isDark ? dsHex(0x16181E) : dsHex(0xFCFCFE) }
    var baseBottom: Color { isDark ? dsHex(0x0E0F13) : dsHex(0xEDF0F5) }
    var base: LinearGradient {
        LinearGradient(colors: [baseTop, baseBottom], startPoint: .top, endPoint: .bottom)
    }
    /// 色晕浓度：浅色里颜色天生显淡，给浓一档；深色里天生显艳，适中最耐看。
    /// 深色的衰减分了四段（见 PanelBackdrop）：顶部一束留住浓度，往下快退——
    /// 线性衰减时宽面板整面带色，像浸在颜料里
    var haloAlpha: Double { isDark ? 0.31 : 0.39 }
    var secondAlpha: Double { isDark ? 0.10 : 0.16 }
    /// 顶部受光：玻璃面板被上方照亮的那一层
    var keyLight: Color { isDark ? .white.opacity(0.045) : .white.opacity(0.7) }
    /// 发光描边的上缘：吃到模块色，往下退成中性发丝线。深色里只给一半浓度：
    /// 满浓度的饱和色细线压在近黑底上成了霓虹管
    var rimTop: Color { halo.opacity(isDark ? 0.5 : 0.65) }
    var hairline: Color { Ink.hairline.fixed(isDark: isDark) }

    // MARK: 内容层

    // 这几个中性色按调色板自己的 isDark 取固定的一份，而不是用动态色：
    // 截图工具栏这类面会在深色窗口里强制浅色环境（.environment(\.colorScheme, .light)），
    // 动态色按真实绘制外观解析会让纸片 / 发丝线与这里的底色对不上
    /// 浮在色晕上的「纸片」：输入区 / 译文区 / 列表行
    var cardFill: Color { Ink.card.fixed(isDark: isDark) }
    var cardBorder: Color { Ink.cardBorder.fixed(isDark: isDark) }
    /// 大内容卡（剪贴板卡片这类一屏并排多张、要一眼分得出边界的）：比纸片实一档
    var cardRaised: Color { Ink.cardRaised.fixed(isDark: isDark) }
    var hoverFill: Color { Ink.hoverFill.fixed(isDark: isDark) }
    var selectedFill: Color { halo.opacity(isDark ? 0.16 : 0.18) }
    var selectedStroke: Color { halo.opacity(isDark ? 0.42 : 0.55) }
    var divider: Color { hairline }
    /// 「展开全部」这类胶囊
    var pillFill: Color { Ink.pill.fixed(isDark: isDark) }
    var pillHoverFill: Color { Ink.pillHover.fixed(isDark: isDark) }
    /// 次要文字（标签、说明）
    var textSub: Color { Ink.textSub.fixed(isDark: isDark) }
    /// 更淡一层的注释（时间刻度、计数）
    var textDim: Color { Ink.textDim.fixed(isDark: isDark) }
    /// 图表底轨 / 进度槽
    var track: Color { Ink.track.fixed(isDark: isDark) }
    /// 量条、刻度环这类要读得出边界的槽
    var trackStrong: Color { Ink.trackStrong.fixed(isDark: isDark) }
}

// MARK: - 随外观解析的颜色

/// 浅色 / 深色各一份的颜色，包成动态 NSColor：按**绘制时**的外观解析。
///
/// 主题里不随模块变的中性色（次要文字、底轨、纸片）用它定义一次，
/// Canvas / 渐变 / 跨视图共用的片段里都能直接取——这些地方读不到 SwiftUI
/// 环境；而 `Color.white.opacity(0.07)` 这种写死的白色在浅色外观下不会翻转
struct AdaptiveColor {
    let light: NSColor
    let dark: NSColor

    init(light: NSColor, dark: NSColor) {
        self.light = light
        self.dark = dark
    }

    /// 两个固定色（#RRGGBB）
    init(_ light: UInt32, _ dark: UInt32) {
        self.init(light: Self.rgb(light), dark: Self.rgb(dark))
    }

    /// 中性墨色：浅色外观下是黑、深色下是白，各带自己的不透明度。
    /// 同一个数值白叠在深底上比黑叠在浅底上更显，所以两边可以不对称
    init(inkAlpha: CGFloat, whiteAlpha: CGFloat) {
        self.init(light: NSColor(white: 0, alpha: inkAlpha), dark: NSColor(white: 1, alpha: whiteAlpha))
    }

    /// 两个已在别处定义的固定 SwiftUI 颜色（按分量桥接成 NSColor）
    init(light: Color, dark: Color) {
        self.init(light: NSColor(light), dark: NSColor(dark))
    }

    /// 同一个固定色（#RRGGBB）在两种外观下各带一个不透明度（叠在纸片上的选中色）
    init(tint hex: UInt32, alphaLight: CGFloat, alphaDark: CGFloat) {
        self.init(light: Self.rgb(hex, alpha: alphaLight), dark: Self.rgb(hex, alpha: alphaDark))
    }

    var color: Color {
        Color(nsColor: NSColor(name: nil) { appearance in
            appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua ? self.dark : self.light
        })
    }

    /// 明暗已知时取固定的一份（不随绘制外观变）：给读得到环境的调色板用，
    /// 视图强制了 colorScheme 的面也能跟着环境走
    func fixed(isDark: Bool) -> Color {
        Color(nsColor: isDark ? dark : light)
    }

    private static func rgb(_ value: UInt32, alpha: CGFloat = 1) -> NSColor {
        NSColor(
            srgbRed: CGFloat((value >> 16) & 0xFF) / 255,
            green: CGFloat((value >> 8) & 0xFF) / 255,
            blue: CGFloat(value & 0xFF) / 255,
            alpha: alpha
        )
    }
}

/// 单一主题的中性内容色（不随模块变）。调色板 `AppPalette` 与各模块的
/// 取色出口都从这里取，保证「纸片」「次要文字」在全 app 是同一个值
enum Ink {
    /// 发丝线：卡片 / 分隔线 / 面板描边的中性段
    static let hairline = AdaptiveColor(inkAlpha: 0.08, whiteAlpha: 0.11)
    /// 纸片：浮在色晕上的内容卡。深色下填充压到 5%：底加深后靠填充分层次已经
    /// 分不出（对底 1.1:1），层次交给描边和上缘高光（见 themedCard）
    static let card = AdaptiveColor(light: NSColor(white: 1, alpha: 0.78), dark: NSColor(white: 1, alpha: 0.05))
    static let cardBorder = AdaptiveColor(inkAlpha: 0.06, whiteAlpha: 0.12)
    /// 大内容卡（剪贴板卡片）：比纸片实一档。深色写成叠在底上的半透明白，不写固定的
    /// 中性灰——跟着底的色调走，底加深改浅它都对得上
    static let cardRaised = AdaptiveColor(light: NSColor(white: 1, alpha: 0.96), dark: NSColor(white: 1, alpha: 0.12))
    static let hoverFill = AdaptiveColor(inkAlpha: 0.05, whiteAlpha: 0.07)
    static let pill = AdaptiveColor(inkAlpha: 0.04, whiteAlpha: 0.055)
    static let pillHover = AdaptiveColor(inkAlpha: 0.08, whiteAlpha: 0.10)
    /// 次要文字。压在色晕上也要读得出：原先两边都是 0.55，深色下压在色晕上
    /// 只有 2.7–3.5:1
    static let textSub = AdaptiveColor(inkAlpha: 0.64, whiteAlpha: 0.66)
    /// 更淡一层的注释（时间戳、计数）。下限是色晕之外的底上 4.5:1：原先浅色 0.42 /
    /// 深色 0.40 只有 3.0 / 3.7。系统三级文字（1.9 / 2.3）不能拿来放要读的小字
    static let textDim = AdaptiveColor(inkAlpha: 0.54, whiteAlpha: 0.52)
    /// 图表底轨 / 进度槽
    static let track = AdaptiveColor(inkAlpha: 0.08, whiteAlpha: 0.10)
    /// 量条、刻度环这类要读得出边界的槽
    static let trackStrong = AdaptiveColor(inkAlpha: 0.12, whiteAlpha: 0.17)
    /// 轻提示的纸片：比内容卡更实——它浮在卡片带之上，底下压着什么颜色不可控
    static let toast = AdaptiveColor(light: NSColor(white: 1, alpha: 0.94), dark: NSColor(white: 1, alpha: 0.16))
    /// 纸片压在底上的那层软影：浅色下是一圈淡灰，深色下加深周围
    static let cardShadow = AdaptiveColor(
        light: NSColor(white: 0, alpha: 0.05),
        dark: NSColor(white: 0, alpha: 0.32)
    )
}

// MARK: - 动效档位

/// 设置 → 通用 → 动态效果。「精简」与系统「减弱动态效果」等效：不做出场回弹、
/// 按压缩放，只保留直接切换（色晕呼吸已整个去掉，见 PanelBackdrop）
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

/// 在 `.themedPanel` / `.themedSurface` / `.moduleTint` 的**子树内**读取注入的
/// 调色板与动效档。
///
/// 为什么不能在挂修饰符的同一个 View struct 上直接写 `@Environment(\.appPalette)`：
/// SwiftUI 里一个 View 自己的 `@Environment` 只读父视图注入的值，读不到它在自己
/// `body` 里向下注入的环境——会一直落到默认值 `AppPalette(identity: .launcher, isDark: false)`
/// （深色模式下卡片底变 78% 惨白、强调色变启动台青）。面板根应拆成「外壳挂修饰符 +
/// 内层子 View 读环境」；不便拆独立 View 的局部片段用这个 reader 跨越边界。
struct AppThemeReader<Content: View>: View {
    @Environment(\.appPalette) private var palette
    @Environment(\.dsExpressive) private var expressive
    @ViewBuilder let content: (AppPalette, Bool) -> Content

    var body: some View {
        content(palette, expressive)
    }
}

// MARK: - 面板外壳

extension View {
    /// 面板根：算出该模块在当前外观下的调色板，画主题外壳（墨纸底 + 模块色晕
    /// + 顶部受光 + 发光描边 + 投影），并把调色板 / 模块身份 / 强调色注入子树。
    /// - Parameter chrome: 投影预设，语义同 panelChrome（.compact 需宿主留余量）
    /// - Parameter breathing: 色晕是否「呼吸」。参数保留是为了调用方写法不变，但色晕
    ///   已经不再动——原因见 PanelBackdrop 的类型注释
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
            // 子树里的强调色跟着换成模块色（见 moduleAccent）
            .moduleAccent(palette)
            .environment(\.dsExpressive, expressive)
    }
}

private extension View {
    /// 主题向子树注入模块强调色。两个修饰符各管一半，缺一不可（离屏实测，
    /// 2026-12-06）：
    /// - `.tint` 只染系统控件（开关 / 进度 / 按钮）；
    /// - `Color.accentColor` **不认 `.tint`**——形状填充、Canvas、渐变、文字里的
    ///   强调色只跟着 `.accentColor` 走。它已弃用、没有非弃用的替代（环境键的
    ///   setter 是 package 级的），所以这里继续用它。
    /// 此前只写了 `.tint`，各面板里 `Color.accentColor` 画的选中勾 / 停留环
    /// 一直是系统强调色
    func moduleAccent(_ palette: AppPalette) -> some View {
        tint(palette.accent)
            .accentColor(palette.accent)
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
            .moduleAccent(palette)
    }
}

// MARK: - 标准窗口的主题底

extension View {
    /// 标准窗口的主题底：墨纸渐变 + 模块色晕，注入调色板 / 模块身份 / 强调色。
    /// 与 themedPanel 的区别：不裁圆角、不画描边和投影（窗口自己有系统
    /// chrome），内容层的安全区也不动——fullSizeContentView 窗口在调用处
    /// 自己 `.ignoresSafeArea()`。给长时间停留的大窗口用（监控维护中心）
    /// - Parameter breathing: 大窗口默认不呼吸：几千平方点的渐变若一直
    ///   补间，整窗都要逐帧重绘
    func themedSurface(
        _ identity: ModuleIdentity,
        breathing: Bool = false,
        haloStrength: Double = 1
    ) -> some View {
        modifier(ThemedSurfaceModifier(identity: identity, breathing: breathing, haloStrength: haloStrength))
    }
}

struct ThemedSurfaceModifier: ViewModifier {
    let identity: ModuleIdentity
    let breathing: Bool
    let haloStrength: Double

    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @AppStorage(MotionSettings.storageKey) private var motionLevel = MotionSettings.full

    func body(content: Content) -> some View {
        let palette = AppPalette(identity: identity, isDark: colorScheme == .dark)
        let expressive = !reduceMotion && motionLevel != MotionSettings.reduced
        content
            .background { PanelBackdrop(palette: palette, breathing: breathing && expressive, strength: haloStrength) }
            .background(palette.base)
            .environment(\.appPalette, palette)
            .environment(\.moduleIdentity, identity)
            .moduleAccent(palette)
            .environment(\.dsExpressive, expressive)
    }
}

/// 主题的质感层：顶部居中一颗模块色大光晕、对角一颗副色、顶部受光。
///
/// 色晕分四段衰减（满 / 52% / 16% / 0）：顶部一束留住浓度，往下快退。只有
/// 「满 → 0」两段线性衰减时，深色下大半个面板都带着色——启动台 420pt 高里
/// 417pt 带色、剪贴板抽屉 316pt 里 313pt，次要文字压在上面只有 2.7–3.5:1
///
/// 光晕半径取「宽度的 0.62」与「高度的 1.35」里较小的那个——又宽又矮的
/// 抽屉（剪贴板卡带 88% 屏宽 × 316）若只按宽度算，整条抽屉会被均匀染色、
/// 看不出渐变；收半径的同时把光晕横向拉宽（最多 2.4 倍），仍是一条横贯
/// 顶部的光。启动台 / 翻译这类接近方形的面板不受影响（拉伸比为 1）
///
/// 色晕不呼吸。原先大光晕每 5 秒在 0.88–1.12 倍浓度间补间一次，是 SwiftUI 动画：
/// 补间的每一帧都要在主线程重算属性图、重排显示列表、再把整层重画一遍，面板
/// 开着什么都不干也要约 18% CPU；面板关掉后窗口只是 orderOut，动画还在看不见
/// 的窗口里继续跑（2026-12-06 实测）。试过把补间挪给 Core Animation（CALayer 位图），
/// CPU 是降到 0 了，但托盘监控面板第二次打开时整块画不出来——那种做法已经撤掉，
/// 色晕回到 SwiftUI 自己画、停在满档
struct PanelBackdrop: View {
    let palette: AppPalette
    /// 兼容旧调用方的占位参数：色晕不再呼吸，传什么都不影响
    var breathing = false
    /// 色晕强度系数（1 = 整档；小浮岛压低用）
    var strength: Double = 1

    var body: some View {
        GeometryReader { geo in
            let width = geo.size.width
            let height = geo.size.height
            let radius = min(width * 0.62, height * 1.35)
            let stretch = radius > 0 ? max(1, min(width / (radius * 2) * 1.2, 2.4)) : 1
            ZStack {
                RadialGradient(
                    colors: [
                        palette.halo.opacity(palette.haloAlpha * strength),
                        palette.halo.opacity(palette.haloAlpha * 0.52 * strength),
                        palette.halo.opacity(palette.haloAlpha * 0.16 * strength),
                        .clear,
                    ],
                    center: .center,
                    startRadius: 0,
                    endRadius: radius
                )
                .frame(width: radius * 2, height: radius * 2)
                .scaleEffect(x: stretch, y: 1)
                .position(x: width / 2, y: height * -0.14)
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
                    .shadow(color: glow ?? Ink.cardShadow.fixed(isDark: palette.isDark), radius: glow == nil ? 7 : 8, y: 2)
            }
            .overlay { shape.strokeBorder(palette.cardBorder, lineWidth: 1) }
            // 深色下卡片靠「上缘吃光」立起来：一条 1pt 高光从顶部亮起、往下退成透明。
            // 深色里靠填充分不出层次（对底 1.1:1），投影也看不出来
            .overlay {
                if palette.isDark {
                    RoundedRectangle(cornerRadius: max(radius - 0.5, 0), style: .continuous)
                        .strokeBorder(
                            LinearGradient(
                                stops: [
                                    .init(color: .white.opacity(0.14), location: 0),
                                    .init(color: .white.opacity(0), location: 0.42),
                                ],
                                startPoint: .top, endPoint: .bottom
                            ),
                            lineWidth: 1
                        )
                }
            }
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

// MARK: - 轻提示

/// 轻提示的类型：只决定图标。颜色一律走模块强调色——主题里色彩只出现在
/// 强调处，不另引一套成功绿 / 警示橙
enum ToastKind {
    case notice
    case success
    case warning

    var symbol: String {
        switch self {
        case .notice: return "info.circle.fill"
        case .success: return "checkmark.circle.fill"
        case .warning: return "exclamationmark.triangle.fill"
        }
    }
}

/// 主题轻提示：浮在面板内容之上的纸片胶囊（模块色图标 + 墨色文字 + 同色微光），
/// 浅色 / 深色跟随调色板。调用方自己决定位置与出场过渡（overlay + transition）
struct DSToast: View {
    let text: String
    var kind: ToastKind = .notice
    @Environment(\.appPalette) private var palette

    var body: some View {
        HStack(spacing: 7) {
            Image(systemName: kind.symbol)
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(palette.accent)
                .accessibilityHidden(true)
            Text(text)
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(.primary)
        }
        // 一句话的提示永远排成一行：浮层给的宽度多窄都不折行
        .fixedSize(horizontal: true, vertical: false)
        .padding(.horizontal, 12)
        .padding(.vertical, 7)
        // 投影画在背景形状上（与 themedCard 同一做法）
        .background {
            Capsule()
                .fill(Ink.toast.fixed(isDark: palette.isDark))
                .shadow(color: Ink.cardShadow.fixed(isDark: palette.isDark), radius: 8, y: 2)
                .shadow(color: palette.halo.opacity(0.35), radius: 10, y: 3)
        }
        .overlay {
            Capsule().strokeBorder(Ink.cardBorder.fixed(isDark: palette.isDark), lineWidth: 1)
        }
        .accessibilityElement(children: .combine)
    }
}

// MARK: - 图标磁贴

/// 图标磁贴的取色方式（设置侧栏、设置详情页头、启动台入口共用）
enum TileStyle {
    /// 模块身份色
    case identity(ModuleIdentity)
    /// 单色（权限 = 蓝、灵动岛 = 黑）
    case tinted(Color)
    /// 中性灰（通用 / 关于 / 自检命令）
    case neutral
    /// 调用方自带的渐变与微光（监控维护中心各页的入口、插件按清单声明的颜色）
    case custom(gradient: [Color], glow: Color)
}

/// 图标磁贴：渐变圆角底 + 白色符号 + 同色微光。设置侧栏（22pt）、模块
/// 详情页头部（40pt）与启动台入口（34pt）共用，同一个东西在这几处是同一块磁贴
struct DSTile: View {
    let symbol: String
    let style: TileStyle
    var size: CGFloat = 22
    @Environment(\.colorScheme) private var colorScheme

    /// 符号名在当前系统上不存在时画的图标
    static let fallbackSymbol = "questionmark.app.dashed"

    var body: some View {
        ZStack {
            RoundedRectangle(cornerRadius: size * 0.25, style: .continuous)
                .fill(LinearGradient(colors: colors, startPoint: .topLeading, endPoint: .bottomTrailing))
            Image(systemName: Self.existing(symbol, fallback: Self.fallbackSymbol))
                .font(.system(size: size * 0.55, weight: .semibold))
                .foregroundStyle(.white)
        }
        .frame(width: size, height: size)
        .shadow(color: glow, radius: size * 0.22, y: 1.5)
    }

    /// `name` 在当前系统上存在就原样用，不存在退回 `fallback`。写错的符号名什么都
    /// 不画，磁贴成了一块纯色（监控维护中心的入口曾因此没有图标），所以画之前先验。
    /// 查过的名字记下来——磁贴跟着列表滚动会反复重画
    @MainActor private static var checked: [String: String] = [:]

    @MainActor static func existing(_ name: String, fallback: String) -> String {
        let key = name + "\u{0}" + fallback
        if let known = checked[key] { return known }
        let resolved = NSImage(systemSymbolName: name, accessibilityDescription: nil) != nil ? name : fallback
        checked[key] = resolved
        return resolved
    }

    private var colors: [Color] {
        switch style {
        case .identity(let identity):
            return identity.face(isDark: colorScheme == .dark).gradient
        case .tinted(let color):
            return [color.opacity(0.95), color.opacity(0.72)]
        case .neutral:
            return [Color(white: 0.58), Color(white: 0.40)]
        case .custom(let gradient, _):
            return gradient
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
        case .custom(_, let glow):
            return glow.opacity(0.4)
        }
    }
}

/// 染色图标：符号直接用颜色画，底下只垫一层同色的浅底，不铺实色。
///
/// 给「自己定义图标和颜色」的入口用——启动台里的插件：图标是插件自己的，颜色也画在
/// 图标上。实色磁贴（DSTile）留给 app 自己的模块，两种画法放在同一格网格里，
/// 一眼分得出「这是内置的、这是插件」
struct DSTintedIcon: View {
    let symbol: String
    /// 浅色外观下的图标色（要压得住，取深一档）
    let light: Color
    /// 深色外观下的图标色（要亮出来，取亮一档）
    let dark: Color
    var size: CGFloat = 34
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        let isDark = colorScheme == .dark
        let ink = isDark ? dark : light
        ZStack {
            RoundedRectangle(cornerRadius: size * 0.25, style: .continuous)
                .fill(ink.opacity(isDark ? 0.26 : 0.14))
            Image(systemName: DSTile.existing(symbol, fallback: DSTile.fallbackSymbol))
                .font(.system(size: size * 0.58, weight: .semibold))
                // 多层的符号按层次降不透明度：同一个颜色的深浅，图标自己就有层次
                .symbolRenderingMode(.hierarchical)
                .foregroundStyle(ink)
        }
        .frame(width: size, height: size)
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
