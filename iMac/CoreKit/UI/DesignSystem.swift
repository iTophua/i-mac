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

    // MARK: - 投影

    /// 浮层投影（毛玻璃必须有阴影才悬浮）
    static let floatShadow: (color: Color, radius: CGFloat, y: CGFloat) = (
        .black.opacity(0.18), 24, 10
    )
    /// 紧凑浮层投影 + 所需窗口余量（启动台等贴屏元素）。
    /// 余量必须容纳投影 radius+y 的可见主体，否则被无边框窗口切硬边
    static let compactShadow: (color: Color, radius: CGFloat, y: CGFloat, margin: CGFloat) = (
        .black.opacity(0.18), 5, 2, 6
    )
    /// 卡片微投影
    static let cardShadow: (radius: CGFloat, y: CGFloat) = (4, 1)

    /// 玻璃顶边高光描边（模拟玻璃厚度）
    static let hairline = Color.primary.opacity(0.08)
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
    /// - Parameter compact: 紧凑投影（radius 12），宿主余量可用
    ///   DS.compactShadow.margin（12pt）；默认大投影需 ≥24pt 余量
    func panelChrome(compact: Bool = false) -> some View {
        let shape = RoundedRectangle(cornerRadius: DS.Radius.panel, style: .continuous)
        let shadow = compact ? DS.compactShadow : nil
        return self
            .background(Color(nsColor: .windowBackgroundColor), in: shape)
            // 滚动内容等一切出界绘制锁进圆角
            .clipShape(shape)
            .overlay {
                shape
                    .strokeBorder(DS.hairline, lineWidth: 1)
            }
            .shadow(
                color: shadow?.color ?? DS.floatShadow.color,
                radius: shadow?.radius ?? DS.floatShadow.radius,
                y: shadow?.y ?? DS.floatShadow.y
            )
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

/// 提示行（键帽 + 说明），如 [⏎] 打开
struct HintRow: View {
    let pairs: [(String, String)]

    var body: some View {
        HStack(spacing: DS.Space.s2) {
            ForEach(Array(pairs.enumerated()), id: \.offset) { _, pair in
                HStack(spacing: 4) {
                    KbdKey(text: pair.0)
                    Text(pair.1)
                        .foregroundStyle(.tertiary)
                }
            }
        }
        .font(.caption)
    }
}
