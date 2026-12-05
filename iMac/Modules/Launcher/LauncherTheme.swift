import SwiftUI

// MARK: - 启动台主题

/// 启动台两套主题，每套自动适配系统浅色 / 深色外观。
/// 经典：中性灰面板（微渐变 + 噪点提质感），与全 app 面板同源（默认）。
/// 深空：呼应应用图标「霓虹保护伞」——浅色晨雾冷白，深色夜幕玻璃
///（材质 + 藏青氛围 + 青/粉双色光晕 + 噪点），描边 / 选中带霓虹细节。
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
        case .classic: return "中性灰调，细腻低奢"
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
            if scheme == .light {
                // 经典浅色：系统灰底 + 顶部提亮 / 底部微沉的线性氛围
                return LauncherPalette(
                    panelBase: AnyShapeStyle(Color(nsColor: .windowBackgroundColor)),
                    panelTint: AnyShapeStyle(LinearGradient(
                        stops: [
                            .init(color: .white.opacity(0.12), location: 0),
                            .init(color: .clear, location: 0.5),
                            .init(color: .black.opacity(0.025), location: 1),
                        ],
                        startPoint: .top, endPoint: .bottom)),
                    glows: [],
                    noise: 0.02,
                    edgeTop: .white.opacity(0.9),
                    edgeBottom: .black.opacity(0.05),
                    hoverFill: .primary.opacity(0.09),
                    selectedFill: AnyShapeStyle(Color.accentColor.opacity(0.20)),
                    selectedStroke: .white.opacity(0.4),
                    divider: nil,
                    pillFill: .primary.opacity(0.045),
                    pillHoverFill: .primary.opacity(0.08),
                    searchIcon: .accentColor,
                    swatchCanopy: [.primary.opacity(0.30), .primary.opacity(0.5), .primary.opacity(0.30)],
                    swatchApple: .primary.opacity(0.85)
                )
            }
            // 经典深色：石墨底 + 顶部微光 / 底部下沉
            return LauncherPalette(
                panelBase: AnyShapeStyle(Color(nsColor: .windowBackgroundColor)),
                panelTint: AnyShapeStyle(LinearGradient(
                    stops: [
                        .init(color: .white.opacity(0.055), location: 0),
                        .init(color: .clear, location: 0.5),
                        .init(color: .black.opacity(0.05), location: 1),
                    ],
                    startPoint: .top, endPoint: .bottom)),
                glows: [],
                noise: 0.025,
                edgeTop: .white.opacity(0.14),
                edgeBottom: .white.opacity(0.02),
                hoverFill: .primary.opacity(0.09),
                selectedFill: AnyShapeStyle(Color.accentColor.opacity(0.20)),
                selectedStroke: .white.opacity(0.10),
                divider: nil,
                pillFill: .primary.opacity(0.045),
                pillHoverFill: .primary.opacity(0.08),
                searchIcon: .accentColor,
                swatchCanopy: [.primary.opacity(0.30), .primary.opacity(0.5), .primary.opacity(0.30)],
                swatchApple: .primary.opacity(0.85)
            )
        case .deepspace:
            if scheme == .light {
                // 晨雾：冷白渐变实底 + 青/粉柔光晕（浅色霓虹淡彩）
                return LauncherPalette(
                    panelBase: AnyShapeStyle(LinearGradient(
                        colors: [
                            Color(red: 0.976, green: 0.985, blue: 1.0),
                            Color(red: 0.953, green: 0.945, blue: 0.992),
                        ],
                        startPoint: .topLeading, endPoint: .bottomTrailing)),
                    panelTint: AnyShapeStyle(LinearGradient(
                        stops: [
                            .init(color: .white.opacity(0.10), location: 0),
                            .init(color: .clear, location: 0.55),
                        ],
                        startPoint: .top, endPoint: .bottom)),
                    glows: [
                        LauncherGlow(color: Self.neonCyan, center: UnitPoint(x: 0.18, y: 0.02), radiusFraction: 0.5, opacity: 0.12),
                        LauncherGlow(color: Color(red: 0.72, green: 0.62, blue: 0.95), center: UnitPoint(x: 0.88, y: 0.96), radiusFraction: 0.55, opacity: 0.10),
                    ],
                    noise: 0.02,
                    edgeTop: .white.opacity(0.95),
                    edgeBottom: Self.neonCyan.opacity(0.10),
                    hoverFill: Color(red: 0.85, green: 0.96, blue: 0.99).opacity(0.7),
                    selectedFill: AnyShapeStyle(LinearGradient(
                        colors: [Self.neonCyan.opacity(0.18), Self.neonPink.opacity(0.16)],
                        startPoint: .topLeading, endPoint: .bottomTrailing)),
                    selectedStroke: .white.opacity(0.5),
                    divider: Color(red: 0.55, green: 0.62, blue: 0.75).opacity(0.18),
                    pillFill: Self.neonCyan.opacity(0.10),
                    pillHoverFill: Self.neonCyan.opacity(0.18),
                    searchIcon: Color(red: 8 / 255, green: 145 / 255, blue: 178 / 255),
                    swatchCanopy: [Self.neonCyan, Self.neonPink, Self.neonCyan],
                    swatchApple: Color(red: 0.15, green: 0.20, blue: 0.35).opacity(0.8)
                )
            }
            // 夜幕：深空玻璃——材质 + 藏青氛围（0.7~0.8 保白字可读又透玻璃）
            // + 青（左上）/ 粉（右下）双光晕 + 噪点，描边 / 选中带霓虹
            return LauncherPalette(
                panelBase: AnyShapeStyle(.ultraThinMaterial),
                panelTint: AnyShapeStyle(LinearGradient(
                    stops: [
                        .init(color: Color(red: 0.11, green: 0.15, blue: 0.28).opacity(0.70), location: 0),
                        .init(color: Color(red: 0.08, green: 0.09, blue: 0.20).opacity(0.76), location: 0.55),
                        .init(color: Color(red: 0.10, green: 0.06, blue: 0.18).opacity(0.82), location: 1),
                    ],
                    startPoint: .top, endPoint: .bottom)),
                glows: [
                    LauncherGlow(color: Self.neonCyan, center: UnitPoint(x: 0.22, y: 0.04), radiusFraction: 0.55, opacity: 0.13),
                    LauncherGlow(color: Self.neonPink, center: UnitPoint(x: 0.82, y: 0.97), radiusFraction: 0.6, opacity: 0.11),
                ],
                noise: 0.03,
                edgeTop: .white.opacity(0.20),
                edgeBottom: .white.opacity(0.03),
                hoverFill: .white.opacity(0.09),
                selectedFill: AnyShapeStyle(LinearGradient(
                    colors: [Self.neonCyan.opacity(0.30), Self.neonPink.opacity(0.28)],
                    startPoint: .topLeading, endPoint: .bottomTrailing)),
                selectedStroke: .white.opacity(0.22),
                divider: .white.opacity(0.10),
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
    /// 面板最底层（实色 / 渐变 / 材质），由 panelChrome(background:) 画
    let panelBase: AnyShapeStyle
    /// 线性氛围层（顶部提亮 / 底部微沉），垫在内容后
    let panelTint: AnyShapeStyle?
    /// 霓虹光晕（径向渐变，深空主题的性格来源）
    let glows: [LauncherGlow]
    /// 噪点透明度（0 = 关）——静态颗粒去「塑料感」
    let noise: Double
    /// 上缘受光的内高光描边（top→bottom 渐变两端）
    let edgeTop: Color
    let edgeBottom: Color
    /// 应用项 hover 底
    let hoverFill: Color
    /// 应用项选中底（经典 = accent 实色，深空 = 青→粉渐变）
    let selectedFill: AnyShapeStyle
    /// 选中块内高光描边（nil = 无）
    let selectedStroke: Color?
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

// MARK: - 面板背景组装（氛围层 + 光晕 + 噪点）

/// 主题面板的质感层：panelChrome 的 background: 只画 panelBase（材质/实色），
/// 这三层依次叠在其上、内容之下。整个面板已被 chrome clipShape 锁进圆角。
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
                if palette.noise > 0 {
                    NoiseOverlay(opacity: palette.noise)
                }
            }
        }
    }
}

// MARK: - 噪点纹理

/// 静态噪点（生成一次常驻）：白/黑对称随机点——平均贡献 ≈ 0，不会灰化面板，
/// 只在低透明度下留下细腻颗粒。xorshift 固定无参，进程内一张图反复用。
enum NoiseTexture {
    static let image: CGImage = {
        let w = 520, h = 360
        var pixels = [UInt8](repeating: 0, count: w * h * 4)
        var seed: UInt64 = 0x9E37_79B9_7F4A_7C15
        for i in 0..<(w * h) {
            seed ^= seed << 13
            seed ^= seed >> 7
            seed ^= seed << 17
            let v: UInt8 = (seed >> 33) & 1 == 1 ? 255 : 0
            pixels[i * 4] = v
            pixels[i * 4 + 1] = v
            pixels[i * 4 + 2] = v
            pixels[i * 4 + 3] = 255
        }
        let ctx = CGContext(
            data: &pixels, width: w, height: h, bitsPerComponent: 8,
            bytesPerRow: w * 4, space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        )!
        return ctx.makeImage()!
    }()
}

struct NoiseOverlay: View {
    let opacity: Double

    var body: some View {
        Image(decorative: NoiseTexture.image, scale: 1, orientation: .up)
            .resizable()
            .scaledToFill()
            .opacity(opacity)
            .allowsHitTesting(false)
            .drawingGroup()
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
