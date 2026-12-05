import SwiftUI

// MARK: - 启动台主题

/// 启动台两套主题，每套自动适配系统浅色 / 深色外观。
/// 经典：中性灰面板，与全 app 面板一致（默认）。
/// 深空：呼应应用图标「霓虹保护伞」——浅色晨雾冷白，深色夜幕玻璃 + 青→粉点缀。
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
        case .classic: return "中性灰调，与系统面板一致"
        case .deepspace: return "呼应应用图标的霓虹夜空"
        }
    }

    /// UserDefaults 存 rawValue。设置页与面板都用 @AppStorage 读这个 key，
    /// 跨窗口 KVO——设置里换主题，开着的天台面板即时换装
    static let storageKey = "launcher.theme"

    /// 深空主题的霓虹双色（与应用图标伞点同源：青 #22D3EE → 粉 #EC4899）
    static let neonCyan = Color(red: 34 / 255, green: 211 / 255, blue: 238 / 255)
    static let neonPink = Color(red: 236 / 255, green: 72 / 255, blue: 153 / 255)

    func palette(for scheme: ColorScheme) -> LauncherPalette {
        switch self {
        case .classic:
            // 与现版面板完全一致：windowBackgroundColor 底 + primary/accent 透明度
            return LauncherPalette(
                panelBase: AnyShapeStyle(Color(nsColor: .windowBackgroundColor)),
                panelTint: nil,
                hoverFill: .primary.opacity(0.09),
                selectedFill: AnyShapeStyle(Color.accentColor.opacity(0.20)),
                pillFill: .primary.opacity(0.045),
                pillHoverFill: .primary.opacity(0.08),
                searchIcon: .accentColor,
                swatchCanopy: [.primary.opacity(0.30), .primary.opacity(0.5), .primary.opacity(0.30)],
                swatchApple: .primary.opacity(0.85)
            )
        case .deepspace:
            if scheme == .light {
                // 晨雾：冷白微渐变（青紫双头），比经典的系统灰更亮更冷
                return LauncherPalette(
                    panelBase: AnyShapeStyle(LinearGradient(
                        colors: [
                            Color(red: 0.973, green: 0.984, blue: 1.0),
                            Color(red: 0.949, green: 0.937, blue: 0.988),
                        ],
                        startPoint: .topLeading, endPoint: .bottomTrailing)),
                    panelTint: nil,
                    hoverFill: Color(red: 0.839, green: 0.957, blue: 0.988).opacity(0.75),
                    selectedFill: AnyShapeStyle(LinearGradient(
                        colors: [Self.neonCyan.opacity(0.16), Self.neonPink.opacity(0.15)],
                        startPoint: .topLeading, endPoint: .bottomTrailing)),
                    pillFill: Self.neonCyan.opacity(0.10),
                    pillHoverFill: Self.neonCyan.opacity(0.18),
                    searchIcon: Color(red: 8 / 255, green: 145 / 255, blue: 178 / 255),
                    swatchCanopy: [Self.neonCyan, Self.neonPink, Self.neonCyan],
                    swatchApple: Color(red: 0.15, green: 0.20, blue: 0.35).opacity(0.8)
                )
            }
            // 夜幕：深空玻璃——材质打底 + 藏青氛围渐变（顶部偏青、底部偏紫）。
            // 氛围层给到 0.8+ 不透明度，保证白字悬在任意桌面上都可读
            return LauncherPalette(
                panelBase: AnyShapeStyle(.ultraThinMaterial),
                panelTint: AnyShapeStyle(LinearGradient(
                    stops: [
                        .init(color: Color(red: 0.11, green: 0.15, blue: 0.28).opacity(0.80), location: 0),
                        .init(color: Color(red: 0.08, green: 0.09, blue: 0.20).opacity(0.84), location: 0.55),
                        .init(color: Color(red: 0.10, green: 0.06, blue: 0.18).opacity(0.88), location: 1),
                    ],
                    startPoint: .top, endPoint: .bottom)),
                hoverFill: .white.opacity(0.09),
                selectedFill: AnyShapeStyle(LinearGradient(
                    colors: [Self.neonCyan.opacity(0.28), Self.neonPink.opacity(0.26)],
                    startPoint: .topLeading, endPoint: .bottomTrailing)),
                pillFill: .white.opacity(0.08),
                pillHoverFill: .white.opacity(0.14),
                searchIcon: Self.neonCyan,
                swatchCanopy: [Self.neonCyan, Self.neonPink, Self.neonCyan],
                swatchApple: .white.opacity(0.92)
            )
        }
    }
}

// MARK: - 主题调色板

/// 一套主题在某档外观（浅/深）下的全部着色点。
/// 面板根算好后经环境注入，卡片 / 底栏只管取用，不感知主题与外观。
struct LauncherPalette {
    /// 面板最底层（实色 / 渐变 / 材质）
    let panelBase: AnyShapeStyle
    /// 面板叠层（材质上的氛围渐变），nil = 无
    let panelTint: AnyShapeStyle?
    /// 应用项 hover 底
    let hoverFill: Color
    /// 应用项选中底（经典 = accent 实色，深空 = 青→粉渐变）
    let selectedFill: AnyShapeStyle
    /// 「展开全部」胶囊底 / hover 底
    let pillFill: Color
    let pillHoverFill: Color
    /// 主搜索框放大镜颜色
    let searchIcon: Color
    /// 设置页样片的伞点 / 苹果色（微缩图标母题）
    let swatchCanopy: [Color]
    let swatchApple: Color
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
