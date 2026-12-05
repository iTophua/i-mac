import SwiftUI

// MARK: - 启动台主题

/// 启动台两套主题，每套自动适配系统浅色 / 深色外观。
/// 设计原则（2026-12-05 用户定调：噪点凸显高级感不行）：高级感来自克制与精确——
/// 面板本体安静，颜色只出现在少数几个点上（搜索镜 / 选中块 / 一颗氛围光）。
/// 经典：中性灰玻璃，与全 app 面板同源（默认）。
/// 深空：呼应应用图标「霓虹保护伞」——浅色云白近纯白，深色墨玉近黑玻璃 +
/// 单颗青色氛围光；霓虹只出现在点缀色，不做大面积渲染。
enum LauncherTheme: String, CaseIterable, Identifiable {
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

    /// UserDefaults 存 rawValue。设置页与面板都用 @AppStorage 读这个 key，
    /// 跨窗口 KVO——设置里换主题，开着的天台面板即时换装
    static let storageKey = "launcher.theme"

    /// 深空主题的点缀青（与应用图标伞点同源 #22D3EE，只做单色点缀）
    static let teal = Color(red: 34 / 255, green: 211 / 255, blue: 238 / 255)
    /// 深空浅色的青（加深一档保证浅底上的辨识度）
    static let tealDeep = Color(red: 8 / 255, green: 145 / 255, blue: 178 / 255)

    func palette(for scheme: ColorScheme) -> LauncherPalette {
        switch self {
        case .classic:
            if scheme == .light {
                return LauncherPalette(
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
                    hoverFill: .black.opacity(0.05),
                    selectedFill: AnyShapeStyle(Color.accentColor.opacity(0.18)),
                    divider: nil,
                    pillFill: .primary.opacity(0.045),
                    pillHoverFill: .primary.opacity(0.08),
                    searchIcon: .accentColor,
                    swatchCanopy: [.primary.opacity(0.30), .primary.opacity(0.5), .primary.opacity(0.30)],
                    swatchApple: .primary.opacity(0.85)
                )
            }
            return LauncherPalette(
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
                hoverFill: .white.opacity(0.06),
                selectedFill: AnyShapeStyle(Color.accentColor.opacity(0.20)),
                divider: nil,
                pillFill: .primary.opacity(0.045),
                pillHoverFill: .primary.opacity(0.08),
                searchIcon: .accentColor,
                swatchCanopy: [.primary.opacity(0.30), .primary.opacity(0.5), .primary.opacity(0.30)],
                swatchApple: .primary.opacity(0.85)
            )
        case .deepspace:
            if scheme == .light {
                // 云白：近纯白的中性冷调实底，干净利落
                return LauncherPalette(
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
                    hoverFill: .black.opacity(0.05),
                    selectedFill: AnyShapeStyle(Self.tealDeep.opacity(0.12)),
                    divider: .black.opacity(0.06),
                    pillFill: .black.opacity(0.04),
                    pillHoverFill: .black.opacity(0.08),
                    searchIcon: Self.tealDeep,
                    swatchCanopy: [Self.teal, Self.neonPinkSwatch, Self.teal],
                    swatchApple: Color(red: 0.15, green: 0.20, blue: 0.35).opacity(0.8)
                )
            }
            // 墨玉：近黑墨色玻璃 + 单颗青色氛围光（0.07，幽灵级），其余全单色
            return LauncherPalette(
                panelBase: AnyShapeStyle(.ultraThinMaterial),
                panelTint: AnyShapeStyle(LinearGradient(
                    stops: [
                        .init(color: Color(red: 0.078, green: 0.086, blue: 0.118).opacity(0.85), location: 0),
                        .init(color: Color(red: 0.055, green: 0.059, blue: 0.082).opacity(0.90), location: 1),
                    ],
                    startPoint: .top, endPoint: .bottom)),
                glows: [
                    LauncherGlow(color: Self.teal, center: UnitPoint(x: 0.5, y: 0.0), radiusFraction: 0.5, opacity: 0.07),
                ],
                edgeTop: .white.opacity(0.12),
                edgeBottom: .white.opacity(0.02),
                hoverFill: .white.opacity(0.06),
                selectedFill: AnyShapeStyle(Self.teal.opacity(0.16)),
                divider: .white.opacity(0.08),
                pillFill: .white.opacity(0.06),
                pillHoverFill: .white.opacity(0.10),
                searchIcon: Self.teal,
                swatchCanopy: [Self.teal, Self.neonPinkSwatch, Self.teal],
                swatchApple: .white.opacity(0.92)
            )
        }
    }

    /// 样片里的中点仍保留品牌粉（icon 伞点同源），仅作样片点缀，不上面板
    static let neonPinkSwatch = Color(red: 236 / 255, green: 72 / 255, blue: 153 / 255)
}

// MARK: - 主题调色板

/// 一套主题在某档外观（浅/深）下的全部着色点。
/// 面板根算好后经环境注入，卡片 / 底栏只管取用，不感知主题与外观。
struct LauncherPalette {
    /// 面板最底层（实色 / 渐变 / 材质），由 panelChrome(background:) 画
    let panelBase: AnyShapeStyle
    /// 线性氛围层（顶部提亮 / 底部微沉），垫在内容后
    let panelTint: AnyShapeStyle?
    /// 氛围光晕（最多一颗，幽灵级透明度）
    let glows: [LauncherGlow]
    /// 上缘受光的内高光描边（top→bottom 渐变两端）
    let edgeTop: Color
    let edgeBottom: Color
    /// 应用项 hover 底
    let hoverFill: Color
    /// 应用项选中底（实色，单色系）
    let selectedFill: AnyShapeStyle
    /// 分隔线颜色（nil = 系统 Divider）
    let divider: Color?
    /// 「展开全部」胶囊底 / hover 底
    let pillFill: Color
    let pillHoverFill: Color
    /// 主搜索框放大镜颜色
    let searchIcon: Color
    /// 设置页样片的伞点 / 苹果色（微缩图标母题）
    let swatchCanopy: [Color]
    let swatchApple: Color
}

/// 径向光晕：颜色 + 中心（UnitPoint）+ 半径（相对面板长边）
struct LauncherGlow: Identifiable {
    let color: Color
    let center: UnitPoint
    let radiusFraction: CGFloat
    let opacity: Double

    var id: String { "\(center.x)/\(center.y)/\(radiusFraction)" }
}

// MARK: - 面板背景组装（氛围层 + 光晕）

/// 主题面板的质感层：panelChrome 的 background: 只画 panelBase（材质/实色），
/// 这些层依次叠在其上、内容之下。整个面板已被 chrome clipShape 锁进圆角。
struct LauncherPanelBackground: View {
    let palette: LauncherPalette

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

private struct LauncherPaletteKey: EnvironmentKey {
    static let defaultValue = LauncherTheme.classic.palette(for: .light)
}

extension EnvironmentValues {
    var launcherPalette: LauncherPalette {
        get { self[LauncherPaletteKey.self] }
        set { self[LauncherPaletteKey.self] = newValue }
    }
}
