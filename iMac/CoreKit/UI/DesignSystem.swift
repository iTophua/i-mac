import AppKit
import SwiftUI

/// 输入法组字中（拼音候选未上屏）：此时回车/方向键/退格/空格都属于
/// 输入法操作（确认候选/翻页/删拼音字母），面板的按键拦截必须放行，
/// 否则回车会误启动选中项、Esc 会误关面板。组字期间文本框看似为空，
/// 仅判断搜索文本会误拦。
var imeComposing: Bool {
    (NSApp.keyWindow?.firstResponder as? NSTextView)?.hasMarkedText() == true
}

/// iMac 设计系统（需求文档 11.2 的 tokens 落地）。
/// 全 app 统一从这里取半径/间距/投影/描边，容器用 chrome 修饰符保证面板质感一致（实色底）。
enum DS {
    // MARK: - 圆角

    enum Radius {
        static let card: CGFloat = 12
        static let panel: CGFloat = 16
        static let control: CGFloat = 8
        static let chip: CGFloat = 999
    }

    // MARK: - 间距刻度（4 的倍数）

    enum Space {
        static let s1: CGFloat = 4
        static let s2: CGFloat = 8
        static let s3: CGFloat = 12
        static let s4: CGFloat = 16
        static let s5: CGFloat = 20
    }

    // MARK: - 动效令牌

    /// 全 app 共用四个节奏（此前 62 处动画各写各的时长）。回弹类只在
    /// dsExpressive 为真时才该被用到——精简档 / 系统「减弱动态效果」下退回
    /// standard 或直接切换
    enum Motion {
        /// 轻：悬停 / 颜色 / 透明度
        static let quick = Animation.easeOut(duration: 0.14)
        /// 标准：布局 / 展开 / 收起
        static let standard = Animation.spring(response: 0.34, dampingFraction: 0.82)
        /// 强调：带一点回弹——按压回弹 / 到位反馈 / 出场
        static let lively = Animation.spring(response: 0.42, dampingFraction: 0.68)
        /// 滑动高亮：跟手又带一点惯性
        static let glide = Animation.spring(response: 0.38, dampingFraction: 0.8)
        /// 氛围色晕呼吸的半周期（秒）
        static let breathe: TimeInterval = 5

        /// 当前是否走「生动」档：设置没选精简、且系统没开「减弱动态效果」。
        /// 窗口级出场动画在 SwiftUI 环境之外，模块从这里取
        @MainActor
        static var expressive: Bool {
            UserDefaults.standard.string(forKey: MotionSettings.storageKey) != MotionSettings.reduced
                && !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        }

        /// 面板出场的弹性缩放：0.94 → 1 带一点回弹（启动台 / 翻译 / 底部抽屉
        /// 共用这一条配方）。模型值直接落到 1，过渡交给 Core Animation 的
        /// spring；淡入由调用方自己做。精简档下不缩放
        @MainActor
        static func popIn(layer: CALayer?) {
            guard expressive, let layer else { return }
            let from: CGFloat = 0.94
            layer.transform = CATransform3DMakeScale(from, from, 1)
            let pop = CASpringAnimation(keyPath: "transform.scale")
            pop.fromValue = from
            pop.toValue = 1.0
            pop.damping = 17
            pop.stiffness = 200
            pop.mass = 1.0
            pop.duration = 0.5
            layer.add(pop, forKey: "ds.motion.popIn")
            layer.transform = CATransform3DIdentity
        }
    }

    // MARK: - 投影

    /// 浮层投影（毛玻璃必须有阴影才悬浮）
    /// 收紧为紧凑软影：此前 24pt 半径 + 10pt 偏移要求宿主留 24pt 余量，
    /// 在翻译面板上表现为主体四周一圈过宽的透明边（用户反馈）。
    /// 新参数只要 ≥10pt 余量即可容纳，翻译面板据此把 outerMargin 降到 12。
    static let floatShadow: (color: Color, radius: CGFloat, y: CGFloat) = (
        .black.opacity(0.20), 10, 2
    )
    /// 紧凑浮层投影 + 所需窗口余量（启动台等贴屏元素）。
    /// 余量必须容纳投影 radius+y 的可见主体，否则被无边框窗口切硬边。
    /// 2026-12-05 三调终值：用户两次反馈透明边太宽（14/6/20 → 10/4/12 → 回到
    /// 5/2/6 原始紧凑值）——质感由纹理层（光晕/噪点/描边）承担，阴影不参与，
    /// 余量必须小（见 feedback-ui-minimal-chrome）。.compact 仅启动台在用
    static let compactShadow: (color: Color, radius: CGFloat, y: CGFloat, margin: CGFloat) = (
        .black.opacity(0.18), 5, 2, 6
    )
    /// 卡片微投影
    static let cardShadow: (radius: CGFloat, y: CGFloat) = (4, 1)
    /// 底部抽屉投影：宿主 NSPanel 自带系统窗口阴影，这里补一层更深的软影
    /// 增加厚度。抽屉窗口高度为固定值（非 fittingSize），不另外要余量 padding
    static let drawerShadow: (color: Color, radius: CGFloat, y: CGFloat) = (
        .black.opacity(0.28), 28, 12
    )

    /// 玻璃顶边高光描边（模拟玻璃厚度）
    static let hairline = Color.primary.opacity(0.08)
}

/// 面板 chrome 预设：决定投影形态与宿主需要具备的窗口余量
enum DSPanelChrome {
    /// 大浮层：24pt 软投影（翻译窗、截图工具条等）。宿主需 ≥24pt 余量
    case float
    /// 贴屏紧凑浮层：小投影（启动台）。宿主需 DS.compactShadow.margin 余量
    case compact
    /// 底部抽屉：宿主窗口尺寸固定，自带厚重投影，无需额外余量
    case drawer
    /// 阴影交给宿主 NSPanel（hasShadow=true，系统按窗口形状在窗口外绘制，
    /// 不会被无边框窗口裁剪）。视图自身不画阴影——用于零透明余量的面板。
    case host
}

// MARK: - 容器修饰符

/// 浮层面板外观：实色面板底 + 圆角 + 浮层投影 + 顶边高光。
/// 不用 material：透明无边框窗口里 material 的模糊区由窗口服务器按
/// 方形边框裁剪，圆角外会漏出半透明灰膜（用户可见"四个小直角"），
/// SwiftUI 的 clipShape 剪不掉（真机两次实证）。实色底跟随深浅色、
/// 文字对比度稳定——剪贴板/翻译面板同款方案（见各自注释）。
/// 注意：自绘投影出界部分会被无边框窗口裁掉，宿主需自带投影余量
///（如启动台 .padding(24)，参照 TranslateInputPanelView 的 outerMargin 注释）。
extension View {
    /// 面板统一外观（背景 / 圆角 / 内容裁剪 / 描边 / 投影）。
    /// - Parameter style: 投影与余量预设；选 `.float` 或 `.compact` 时宿主要留
    ///   够余量，否则出界投影会被无边框窗口切成硬边
    /// - Parameter background: 覆盖底色（默认 windowBackgroundColor）。
    ///   启动台主题用：可传材质（如 AnyShapeStyle(.ultraThinMaterial)）或主题渐变
    func panelChrome(_ style: DSPanelChrome = .float, background: AnyShapeStyle? = nil) -> AnyView {
        let shape = RoundedRectangle(cornerRadius: DS.Radius.panel, style: .continuous)
        let base = self
            .background(background ?? AnyShapeStyle(Color(nsColor: .windowBackgroundColor)), in: shape)
            // 滚动内容等一切出界绘制锁进圆角
            .clipShape(shape)
            .overlay {
                shape
                    .strokeBorder(DS.hairline, lineWidth: 1)
            }
        switch style {
        case .host:
            // 阴影交给宿主 NSPanel（系统按窗口形状绘制在窗口外，不被裁剪）
            return AnyView(base)
        case .float, .compact, .drawer:
            return AnyView(base.dsPanelShadow(style))
        }
    }

    /// 面板投影：panelChrome 与 themedPanel 共用的同一组参数。
    /// 自绘投影出界部分会被无边框窗口裁掉，宿主要自带领对应的余量
    @ViewBuilder
    func dsPanelShadow(_ style: DSPanelChrome) -> some View {
        switch style {
        case .host:
            self
        case .float:
            shadow(color: DS.floatShadow.color, radius: DS.floatShadow.radius, y: DS.floatShadow.y)
        case .compact:
            shadow(color: DS.compactShadow.color, radius: DS.compactShadow.radius, y: DS.compactShadow.y)
        case .drawer:
            shadow(color: DS.drawerShadow.color, radius: DS.drawerShadow.radius, y: DS.drawerShadow.y)
        }
    }

    /// 卡片外观：浅底 + 圆角 + 微投影
    func cardChrome(selected: Bool = false) -> some View {
        self
            .background(
                RoundedRectangle(cornerRadius: DS.Radius.card, style: .continuous)
                    .fill(selected ? Color.accentColor.opacity(0.10) : Color.primary.opacity(0.045))
            )
            .overlay {
                RoundedRectangle(cornerRadius: DS.Radius.card, style: .continuous)
                    .strokeBorder(
                        selected ? Color.accentColor.opacity(0.65) : DS.hairline,
                        lineWidth: selected ? 1.5 : 1
                    )
            }
            .shadow(color: .black.opacity(selected ? 0.14 : 0.05), radius: selected ? 10 : DS.cardShadow.radius, y: DS.cardShadow.y)
    }

    /// 拖动把手（底部抽屉顶部）
    func grabHandle() -> some View {
        VStack(spacing: 0) {
            Capsule()
                .fill(Color.primary.opacity(0.22))
                .frame(width: 36, height: 4)
                .padding(.top, DS.Space.s2)
                .frame(maxWidth: .infinity)
            Spacer(minLength: 0)
        }
        .allowsHitTesting(false)
    }
}

// MARK: - 渐变图标磁贴（监控卡片用，深浅色通用）

struct GradientTile: View {
    let systemImage: String
    let colors: [Color]
    var size: CGFloat = 34

    var body: some View {
        RoundedRectangle(cornerRadius: size * 0.3, style: .continuous)
            .fill(
                LinearGradient(
                    colors: colors,
                    startPoint: .topLeading,
                    endPoint: .bottomTrailing
                )
            )
            .frame(width: size, height: size)
            .overlay {
                Image(systemName: systemImage)
                    .font(.system(size: size * 0.5, weight: .medium))
                    .foregroundStyle(.white)
            }
            .shadow(color: colors.first?.opacity(0.4) ?? .clear, radius: 4, y: 2)
    }

    static let cpu = GradientTile.gradient(.blue, .purple)
    static let memory = GradientTile.gradient(.purple, .pink)
    static let network = GradientTile.gradient(.cyan, .blue)
    static let storage = GradientTile.gradient(.orange, .yellow)
    static let battery = GradientTile.gradient(.green, .mint)
    static let bluetooth = GradientTile.gradient(.blue, .indigo)

    static func gradient(_ from: Color, _ to: Color) -> [Color] { [from, to] }
}

// MARK: - kbd 键帽胶囊（提示条用）

struct KbdKey: View {
    let text: String

    var body: some View {
        Text(text)
            .font(.caption2.monospaced().weight(.medium))
            .padding(.horizontal, 5)
            .padding(.vertical, 1.5)
            .background(
                RoundedRectangle(cornerRadius: 5, style: .continuous)
                    .fill(Color.primary.opacity(0.08))
            )
            .overlay {
                RoundedRectangle(cornerRadius: 5, style: .continuous)
                    .strokeBorder(Color.primary.opacity(0.12), lineWidth: 0.8)
            }
    }
}

// MARK: - 面板搜索框（启动台大搜索 / 剪贴板工具条内嵌搜索共用）

struct DSSearchField: View {
    /// hero：面板主搜索区，大字号、放大镜走 accent
    /// compact：工具条内的搜索，小字号、中性色
    enum Scale {
        case hero
        case compact

        var font: Font {
            switch self {
            case .hero: return .system(size: 18, weight: .semibold)
            case .compact: return .system(size: 13)
            }
        }

        var iconSize: CGFloat { self == .hero ? 17 : 12 }
        var iconWeight: Font.Weight { self == .hero ? .semibold : .medium }
        var clearSize: CGFloat { self == .hero ? 14 : 11 }
    }

    @Binding var text: String
    let placeholder: String
    let scale: Scale
    var focus: FocusState<Bool>.Binding
    /// 按键钩子：默认全部放行（宿主自己处理 esc/上下键）
    var onKeyPress: (KeyPress) -> KeyPress.Result = { _ in .ignored }
    /// 放大镜颜色：nil = 默认（hero 用 accent、compact 用 secondary）；
    /// 启动台主题注入自己的主题色（深空 = 霓虹青）
    var iconColor: Color? = nil

    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: "magnifyingglass")
                .font(.system(size: scale.iconSize, weight: scale.iconWeight))
                .foregroundStyle(iconColor ?? (scale == .hero ? Color.accentColor.opacity(0.75) : Color.secondary))
            TextField(placeholder, text: $text)
                .font(scale.font)
                .textFieldStyle(.plain)
                .focused(focus)
                .onKeyPress(action: onKeyPress)
            if !text.isEmpty {
                Button {
                    text = ""
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .font(.system(size: scale.clearSize))
                        .foregroundStyle(.tertiary)
                }
                .buttonStyle(.plain)
                .help("清空")
            }
        }
    }
}

// MARK: - 搜索命中高亮

/// 把命中的子串加粗并染成 accent，让读者一眼看到「这条为什么被匹配」。
/// 拼音/首字母命中时原文里找不到对应字符（wx→微信），自然退化为不高亮。
/// - Parameter base: 未命中部分的字号。命中片段按 base 加粗，
///   显式传入以免 AttributedString 里的 font 覆盖掉外层 Text 的字号
func highlightedText(_ content: String, query: String, base: Font = .body) -> AttributedString {
    let needle = query.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !needle.isEmpty, !content.isEmpty else { return AttributedString(content) }

    var result = AttributedString()
    var cursor = content.startIndex
    while let hit = content.range(of: needle, options: .caseInsensitive, range: cursor..<content.endIndex) {
        if hit.lowerBound > cursor {
            result += AttributedString(String(content[cursor..<hit.lowerBound]))
        }
        var piece = AttributedString(String(content[hit]))
        piece.font = base.weight(.semibold)
        piece.foregroundColor = .accentColor
        result += piece
        cursor = hit.upperBound
        guard cursor < content.endIndex else { break }
    }
    if cursor < content.endIndex {
        result += AttributedString(String(content[cursor...]))
    }
    return result
}

/// 提示行（键帽 + 说明），如 [⏎] 打开
struct HintRow: View {
    let pairs: [(String, String)]

    var body: some View {
        HStack(spacing: DS.Space.s2) {
            ForEach(Array(pairs.enumerated()), id: \.offset) { _, pair in
                HStack(spacing: 4) {
                    KbdKey(text: pair.0)
                    // 系统三级文字的对比度只有 1.9（浅）/ 2.3（深），提示语要读得出
                    Text(pair.1)
                        .foregroundStyle(Ink.textDim.color)
                }
            }
        }
        .font(.caption)
    }
}

// MARK: - 动效降级（遵循系统「减弱动态效果」）

/// 遵循系统「减弱动态效果」（辅助功能 → 显示 → 减弱动态效果）：
/// 开启时把所有 .animation(_:value:) 降级为无动画
private struct ReduceMotionAnimationModifier<V: Equatable>: ViewModifier {
    let animation: Animation
    let value: V
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func body(content: Content) -> some View {
        content.animation(reduceMotion ? nil : animation, value: value)
    }
}

extension View {
    /// 受「减弱动态效果」控制的动画：未开启该开关时与 `.animation(_:value:)`
    /// 完全等价；开启后自动降级为无动画（状态直接切换，不做补间）。
    ///
    /// **覆盖范围（重要）**：本 API 只覆盖 `.animation(_:value:)` 这一种写法。
    /// `withAnimation { ... }` 需要在每个视图里显式读取
    /// `@Environment(\.accessibilityReduceMotion)`，再自行选择传 `Animation` 还是
    /// `nil`，改动面过大，本次未纳入——这类调用仍沿用系统原生行为。
    func dsAnimate<V: Equatable>(_ animation: Animation, value: V) -> some View {
        modifier(ReduceMotionAnimationModifier(animation: animation, value: value))
    }
}
