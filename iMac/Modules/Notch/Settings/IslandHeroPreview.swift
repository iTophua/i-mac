import AppKit
import Defaults
import SwiftUI

// MARK: - 岛预览

/// 主页顶上的岛预览：一张壁纸卡，中间贴顶画着岛，左右两块深色的是翅膀的位置；
/// 点左半边 / 右半边选要编辑哪一侧的常驻图标。卡片下面居中悬一颗「紧凑态 / 展开态」切换。
/// 岛的底色跟设置走：展开态主题开着画主题（同真实岛），否则 / 收起态画 `islandBackgroundStyle` 的材质
struct IslandHeroPreview: View {
    @Binding var expanded: Bool
    var leadingName: String?
    var trailingName: String?
    @Binding var editingSide: IslandWingSide

    @Default(.islandBackgroundStyle) private var backgroundStyle
    @ObservedObject private var themeManager = IslandThemeManager.shared
    /// 主题静帧的固定时刻（和主题卡预览同一个，不随帧抖）
    private static let previewDate = Date(timeIntervalSinceReferenceDate: 1000)

    /// 预览里的岛横向放大 1.5 倍，纵向压到 0.92 倍（和 NookX 一样是又宽又扁的一道），看得清又像
    private static let scale: CGFloat = 1.5
    private static let heightScale: CGFloat = 0.92
    private static let height: CGFloat = 176

    var body: some View {
        VStack(spacing: 10) {
            card
            toggle
        }
    }

    private var card: some View {
        ZStack(alignment: .top) {
            IslandWallpaper()
            if expanded {
                openScene
            } else {
                closedScene
            }
        }
        .frame(height: Self.height)
        .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
        .padding(.horizontal, -IslandTheme.Metric.cardBleed)
        .accessibilityIdentifier("island.preview")
    }

    private var closedScene: some View {
        GeometryReader { proxy in
            let size = getClosedNotchSize(screen: nil)
            let notch = CGSize(width: size.width * Self.scale, height: size.height * Self.heightScale)
            let inset: CGFloat = 12
            let wingWidth = max(0, (proxy.size.width - inset * 2 - notch.width - 14) / 2)
            let wingHeight: CGFloat = 152
            let pill = shouldUseDynamicIslandMode(for: nil)
            let selectedName = editingSide == .leading ? leadingName : trailingName
            ZStack(alignment: .top) {
                HStack(alignment: .top, spacing: 7) {
                    wingZone(side: .leading, width: wingWidth, height: wingHeight)
                    Color.clear.frame(width: notch.width)
                    wingZone(side: .trailing, width: wingWidth, height: wingHeight)
                }
                .padding(.top, inset)
                IslandBackgroundSurface(shape: coreShape(pill: pill), style: backgroundStyle)
                    .frame(width: notch.width, height: notch.height)
                    .position(x: proxy.size.width / 2, y: inset + notch.height / 2)
                Text("\(editingSide.title) · \(selectedName ?? "未选择")")
                    .font(IslandTheme.Typography.subtitle)
                    .foregroundStyle(Color(islandHex: 0x2C3138))
                    .position(x: proxy.size.width / 2, y: inset + notch.height + 22)
                // 左右两半都能点：点哪半边就在编辑哪一侧的图标
                HStack(spacing: 0) {
                    tapHalf(.leading)
                    tapHalf(.trailing)
                }
            }
        }
    }

    /// 收起态中间那道黑：上沿是直的（贴着卡片里侧），下面两个角是圆的
    private func coreShape(pill: Bool) -> AnyShape {
        pill
            ? AnyShape(DynamicIslandPillShape(cornerRadius: 14))
            : AnyShape(UnevenRoundedRectangle(bottomLeadingRadius: 12, bottomTrailingRadius: 12, style: .continuous))
    }

    /// 翅膀的位置：深色的一块，正在编辑的那一侧描一圈浅边
    private func wingZone(side: IslandWingSide, width: CGFloat, height: CGFloat) -> some View {
        RoundedRectangle(cornerRadius: 14, style: .continuous)
            .fill(.black.opacity(0.82))
            .overlay {
                RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .strokeBorder(.white.opacity(editingSide == side ? 0.75 : 0), lineWidth: 1.5)
            }
            .frame(width: width, height: height)
    }

    private func tapHalf(_ side: IslandWingSide) -> some View {
        Color.clear
            .contentShape(Rectangle())
            .onTapGesture {
                withAnimation(.smooth(duration: 0.2)) { editingSide = side }
            }
            .help(editingSide == side ? "正在编辑\(side.title)图标，从下面的格子里选" : "点这里改为编辑\(side.title)图标")
    }

    /// 「紧凑态 / 展开态」切换：28 高、不带轨道也没有底块，选中格是满高的柔光蓝药丸，
    /// 直接悬在预览卡下面的面板上（NookX 实测就是这个样子，居中放）
    private var toggle: some View {
        IslandSegmented(selection: $expanded, options: [false, true], fillsWidth: false, showsTrack: false, height: IslandTheme.Metric.bareSegmentedHeight) { isExpanded in
            Text(isExpanded ? "展开态" : "紧凑态")
        }
        .frame(maxWidth: .infinity, alignment: .center)
    }

    /// 展开态：展开后的岛按卡片宽度等比缩小，只看得到上面一截
    private var openScene: some View {
        GeometryReader { proxy in
            let open = openNotchSize
            let scale = min(1.35, (proxy.size.width - 24) / max(open.width, 1))
            ZStack(alignment: .top) {
                VStack(alignment: .leading, spacing: 14) {
                    HStack(spacing: 10) {
                        ForEach(0..<5, id: \.self) { index in
                            Capsule()
                                .fill(Color.white.opacity(index == 0 ? 0.55 : 0.18))
                                .frame(width: index == 0 ? 30 : 16, height: 8)
                        }
                        Spacer()
                        Circle().strokeBorder(Color.white.opacity(0.35), lineWidth: 1.2).frame(width: 14, height: 14)
                        Circle().strokeBorder(Color.white.opacity(0.35), lineWidth: 1.2).frame(width: 14, height: 14)
                    }
                    HStack(spacing: 12) {
                        cardPlaceholder(width: 170)
                        cardPlaceholder(width: 128)
                        cardPlaceholder(width: 96)
                        Spacer(minLength: 0)
                    }
                }
                .padding(.top, 14)
                .padding(.horizontal, 26)
                .padding(.bottom, 16)
            }
            .frame(width: open.width, height: open.height, alignment: .top)
            .background {
                ZStack {
                    IslandBackgroundSurface(shape: openClipShape, style: backgroundStyle)
                    if themeManager.isEnabled {
                        IslandThemeSceneView(
                            theme: themeManager.activeTheme,
                            palette: themeManager.palette,
                            timeOfDay: themeManager.timeOfDay,
                            density: themeManager.density,
                            pointer: nil,
                            edgeDecorations: themeManager.edgeDecorations,
                            time: Self.previewDate,
                            animated: false,
                            artStyle: themeManager.artStyle
                        )
                        .mask {
                            if previewNotchAvoidTop > 0 {
                                IslandThemeNotchAvoidMask(topHeight: previewNotchAvoidTop)
                            } else {
                                Color.white
                            }
                        }
                    }
                }
            }
            .clipShape(openClipShape)
            .scaleEffect(scale, anchor: .top)
            .frame(width: proxy.size.width, alignment: .top)
            .padding(.top, 12)
            .position(x: proxy.size.width / 2, y: 12 + open.height * scale / 2)
        }
    }

    /// 展开态预览的岛形：和 ContentView 的 `currentNotchShape` 同一套圆角
    private var openClipShape: AnyShape {
        shouldUseDynamicIslandMode(for: nil)
            ? AnyShape(DynamicIslandPillShape(cornerRadius: 24))
            : AnyShape(NotchShape(topCornerRadius: cornerRadiusInsets.opened.top, bottomCornerRadius: expandedNotchBottomCornerRadius))
    }

    /// 预览按当前主屏的刘海走：刘海屏 / 刘海形态时主题顶上留出刘海那一条（同真实岛）；外接屏 / 悬浮胶囊为 0
    private var previewNotchAvoidTop: CGFloat {
        guard !shouldUseDynamicIslandMode(for: nil), let screen = NSScreen.main, screen.safeAreaInsets.top > 0 else {
            return 0
        }
        return screen.safeAreaInsets.top
    }

    private func cardPlaceholder(width: CGFloat) -> some View {
        RoundedRectangle(cornerRadius: 12, style: .continuous)
            .fill(Color.white.opacity(0.07))
            .overlay {
                VStack(alignment: .leading, spacing: 8) {
                    Capsule().fill(Color.white.opacity(0.30)).frame(width: width * 0.45, height: 6)
                    HStack(spacing: 3) {
                        ForEach(0..<10, id: \.self) { index in
                            Capsule().fill(Color.white.opacity(0.38)).frame(width: 2, height: CGFloat(5 + (index * 7) % 15))
                        }
                    }
                    .frame(height: 18, alignment: .bottom)
                }
                .padding(12)
                .frame(width: width, height: 84, alignment: .topLeading)
            }
    }
}

/// 预览卡里的「桌面」：浅蓝灰的竖向渐变，上面撒一层细密、深浅不一的竖线。种子写死，每次画出来一样
struct IslandWallpaper: View {
    var body: some View {
        LinearGradient(
            colors: [Color(islandHex: 0xD6E0EC), Color(islandHex: 0xADBED2), Color(islandHex: 0x90A7C1)],
            startPoint: .top, endPoint: .bottom
        )
        .overlay {
            // 竖着的纹理：先是几条很淡的明暗带（两头渐隐），再撒一层疏密深浅都不匀的细竖线，偶尔一道粗的
            Canvas { context, size in
                // 两层各用一份种子：明暗带的条数随宽度变，细线不能跟着它重排（不然拖窗口时整幅竖线在跳）
                var bandSeed: UInt64 = 20_261_219
                var lineSeed: UInt64 = 19_261_220
                func next(_ seed: inout UInt64) -> Double {
                    seed = seed &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
                    return Double(seed >> 11) / Double(1 << 53)
                }
                var bandX: CGFloat = -30
                while bandX < size.width {
                    let width = 40 + next(&bandSeed) * 90
                    let tint = next(&bandSeed) < 0.5 ? Color.white : Color.black
                    let alpha = 0.04 + next(&bandSeed) * 0.07
                    let band = CGRect(x: bandX, y: 0, width: width, height: size.height)
                    context.fill(
                        Path(band),
                        with: .linearGradient(
                            Gradient(colors: [tint.opacity(0), tint.opacity(alpha), tint.opacity(alpha * 0.6), tint.opacity(0)]),
                            startPoint: CGPoint(x: band.minX, y: 0),
                            endPoint: CGPoint(x: band.maxX, y: 0)
                        )
                    )
                    bandX += width * (0.55 + next(&bandSeed) * 0.6)
                }
                var x: CGFloat = 0
                while x < size.width {
                    let roll = next(&lineSeed)
                    let width: CGFloat = roll < 0.07 ? 1.8 + next(&lineSeed) * 1.2 : (roll < 0.3 ? 1.1 : 0.6)
                    let alpha = roll < 0.07 ? 0.7 + next(&lineSeed) * 0.25 : 0.05 + next(&lineSeed) * next(&lineSeed) * 0.42
                    context.fill(Path(CGRect(x: x, y: 0, width: width, height: size.height)), with: .color(.black.opacity(alpha)))
                    x += width + 1.5 + next(&lineSeed) * next(&lineSeed) * 14
                }
            }
        }
    }
}
