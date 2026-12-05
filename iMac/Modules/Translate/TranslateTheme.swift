import SwiftUI

// MARK: - 翻译面板主题

/// 翻译输入面板两套主题，每套自动适配系统浅色 / 深色外观。
/// 设计语言与启动台主题（LauncherTheme）一致：面板本体安静，颜色只出现在
/// 少数点缀点上；深空深色「墨玉」= 近黑墨色玻璃 + 单颗青色氛围光。
enum TranslateTheme: String, CaseIterable, Identifiable {
    case classic
    case deepspace

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .classic: return "经典"
        case .deepspace: return "深空"
        }
    }

    var subtitle: String {
        switch self {
        case .classic: return "中性灰调，安静克制"
        case .deepspace: return "墨玉夜色，一点青"
        }
    }

    /// UserDefaults 存 rawValue；设置页与面板都走 @AppStorage 读这个 key，
    /// 跨窗口 KVO——设置里换主题，开着的天台面板即时换装
    static let storageKey = "translate.theme"

    /// 深空主题的点缀青（与启动台/图标伞点同源 #22D3EE）
    static let teal = Color(red: 34 / 255, green: 211 / 255, blue: 238 / 255)
    static let tealDeep = Color(red: 8 / 255, green: 145 / 255, blue: 178 / 255)

    func palette(for scheme: ColorScheme) -> TranslatePalette {
        switch self {
        case .classic:
            if scheme == .light {
                return TranslatePalette(
                    panelBase: AnyShapeStyle(Color(nsColor: .windowBackgroundColor)),
                    panelTint: AnyShapeStyle(LinearGradient(
                        stops: [
                            .init(color: .white.opacity(0.10), location: 0),
                            .init(color: .clear, location: 0.5),
                        ],
                        startPoint: .top, endPoint: .bottom)),
                    glows: [],
                    edgeTop: .white.opacity(0.7),
                    edgeBottom: .black.opacity(0.04),
                    divider: nil,
                    fieldFill: .primary.opacity(0.045),
                    resultFill: .primary.opacity(0.05),
                    accent: .accentColor,
                    swatchCanopy: [.primary.opacity(0.30), .primary.opacity(0.5), .primary.opacity(0.30)],
                    swatchApple: .primary.opacity(0.85)
                )
            }
            return TranslatePalette(
                panelBase: AnyShapeStyle(Color(nsColor: .windowBackgroundColor)),
                panelTint: AnyShapeStyle(LinearGradient(
                    stops: [
                        .init(color: .white.opacity(0.05), location: 0),
                        .init(color: .clear, location: 0.5),
                        .init(color: .black.opacity(0.04), location: 1),
                    ],
                    startPoint: .top, endPoint: .bottom)),
                glows: [],
                edgeTop: .white.opacity(0.10),
                edgeBottom: .white.opacity(0.02),
                divider: nil,
                fieldFill: .primary.opacity(0.045),
                resultFill: .primary.opacity(0.05),
                accent: .accentColor,
                swatchCanopy: [.primary.opacity(0.30), .primary.opacity(0.5), .primary.opacity(0.30)],
                swatchApple: .primary.opacity(0.85)
            )
        case .deepspace:
            if scheme == .light {
                // 云白：近纯白的中性冷调实底
                return TranslatePalette(
                    panelBase: AnyShapeStyle(LinearGradient(
                        colors: [
                            Color(red: 0.984, green: 0.984, blue: 0.992),
                            Color(red: 0.957, green: 0.965, blue: 0.980),
                        ],
                        startPoint: .top, endPoint: .bottom)),
                    panelTint: nil,
                    glows: [],
                    edgeTop: .white.opacity(0.8),
                    edgeBottom: .black.opacity(0.05),
                    divider: .black.opacity(0.06),
                    fieldFill: .black.opacity(0.04),
                    resultFill: .black.opacity(0.035),
                    accent: Self.tealDeep,
                    swatchCanopy: [Self.teal, Self.neonPinkSwatch, Self.teal],
                    swatchApple: Color(red: 0.15, green: 0.20, blue: 0.35).opacity(0.8)
                )
            }
            // 墨玉：近黑墨色玻璃 + 单颗青色氛围光（0.07 幽灵级）
            return TranslatePalette(
                panelBase: AnyShapeStyle(.ultraThinMaterial),
                panelTint: AnyShapeStyle(LinearGradient(
                    stops: [
                        .init(color: Color(red: 0.078, green: 0.086, blue: 0.118).opacity(0.85), location: 0),
                        .init(color: Color(red: 0.055, green: 0.059, blue: 0.082).opacity(0.90), location: 1),
                    ],
                    startPoint: .top, endPoint: .bottom)),
                glows: [
                    TranslateGlow(color: Self.teal, center: UnitPoint(x: 0.5, y: 0.0), radiusFraction: 0.5, opacity: 0.07),
                ],
                edgeTop: .white.opacity(0.12),
                edgeBottom: .white.opacity(0.02),
                divider: .white.opacity(0.08),
                fieldFill: .white.opacity(0.06),
                resultFill: .white.opacity(0.05),
                accent: Self.teal,
                swatchCanopy: [Self.teal, Self.neonPinkSwatch, Self.teal],
                swatchApple: .white.opacity(0.92)
            )
        }
    }

    /// 样片里的中点保留品牌粉（icon 伞点同源），仅作样片点缀，不上面板
    static let neonPinkSwatch = Color(red: 236 / 255, green: 72 / 255, blue: 153 / 255)
}

// MARK: - 主题调色板

struct TranslatePalette {
    /// 面板最底层（实色 / 渐变 / 材质），由 panelChrome(background:) 画
    let panelBase: AnyShapeStyle
    /// 线性氛围层（顶部提亮 / 底部微沉）
    let panelTint: AnyShapeStyle?
    /// 氛围光晕（最多一颗，幽灵级透明度）
    let glows: [TranslateGlow]
    /// 上缘受光的内高光描边（top→bottom 渐变两端）
    let edgeTop: Color
    let edgeBottom: Color
    /// 分隔线颜色（nil = 系统 Divider）
    let divider: Color?
    /// 输入框底
    let fieldFill: Color
    /// 译文块底
    let resultFill: Color
    /// 点缀色：头部图标 / 输入框聚焦描边
    let accent: Color
    /// 设置页样片的伞点 / 苹果色（微缩图标母题）
    let swatchCanopy: [Color]
    let swatchApple: Color
}

/// 径向光晕：颜色 + 中心（UnitPoint）+ 半径（相对面板长边）
struct TranslateGlow: Identifiable {
    let color: Color
    let center: UnitPoint
    let radiusFraction: CGFloat
    let opacity: Double

    var id: String { "\(center.x)/\(center.y)/\(radiusFraction)" }
}

// MARK: - 面板背景组装（氛围层 + 光晕）

/// 主题面板的质感层：panelChrome 的 background: 只画 panelBase，这些层
/// 依次叠在其上、内容之下。面板已被 chrome clipShape 锁进圆角。
struct TranslatePanelBackground: View {
    let palette: TranslatePalette

    var body: some View {
        GeometryReader { geo in
            ZStack {
                if let tint = palette.panelTint {
                    Rectangle().fill(tint)
                }
                ForEach(palette.glows) { glow in
                    Rectangle().fill(
                        RadialGradient(
                            colors: [glow.color.opacity(glow.opacity), .clear],
                            center: glow.center,
                            startRadius: 0,
                            endRadius: max(geo.size.width, geo.size.height) * glow.radiusFraction
                        )
                    )
                }
            }
        }
    }
}

// MARK: - 环境注入

private struct TranslatePaletteKey: EnvironmentKey {
    static let defaultValue = TranslateTheme.classic.palette(for: .light)
}

extension EnvironmentValues {
    var translatePalette: TranslatePalette {
        get { self[TranslatePaletteKey.self] }
        set { self[TranslatePaletteKey.self] = newValue }
    }
}
