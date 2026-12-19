import Defaults
import SwiftUI

/// 设置页顶部的岛预览：按这块屏真实的尺寸画收起态 / 展开态。收起态带上两侧选了的常驻图标和歌词，
/// 点左半边 / 右半边选要编辑的那一侧（对标 NookX 的「灵动岛预览」）
struct IslandPreview: View {
    let state: IslandPreviewState
    /// 哪块屏的尺寸（nil = 这台 Mac 的主屏）
    let screenName: String?
    let leading: IslandWingContent?
    let trailing: IslandWingContent?
    /// 正在编辑哪一侧
    let editingSide: IslandWingSide
    let onPick: (IslandWingSide) -> Void

    @Environment(\.colorScheme) private var colorScheme

    /// 两种状态各自多高
    static func height(for state: IslandPreviewState) -> CGFloat {
        state == .closed ? 92 : 240
    }

    /// 一次布局里各处要用的数。`getClosedNotchSize` / `openNotchSize` 每次都要量内容宽，
    /// 别在几个子视图里各算一遍
    private struct Metrics {
        let isPill: Bool
        let closedSize: CGSize
        let openSize: CGSize
        /// 悬浮胶囊形态下岛离屏幕顶边多远（设置里的「灵动岛顶部边距」）；贴顶刘海是 0
        let topGap: CGFloat

        init(screenName: String?) {
            let screen = screenName.flatMap { name in
                NSScreen.screens.first { $0.localizedName == name }
            } ?? NSScreen.main
            isPill = shouldUseDynamicIslandMode(for: screen?.localizedName)
            closedSize = getClosedNotchSize(screen: screen?.localizedName)
            openSize = openNotchSize
            topGap = isPill ? dynamicIslandTopOffset : 0
        }
    }

    var body: some View {
        let metrics = Metrics(screenName: screenName)
        GeometryReader { proxy in
            ZStack(alignment: .top) {
                Self.wallpaper(isDark: colorScheme == .dark)
                menuBar
                if state == .closed {
                    closed(metrics)
                        .offset(y: metrics.topGap)
                } else {
                    open(metrics, availableWidth: proxy.size.width)
                        .offset(y: metrics.topGap)
                }
                // 只有收起态有左右两半可点（选编辑哪一侧的图标）
                if state == .closed {
                    tapAreas
                }
            }
            .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
            .overlay {
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .strokeBorder(Ink.hairline.color, lineWidth: 1)
            }
        }
    }

    // MARK: 收起态

    /// 和岛上同一个布局：[左翅膀][中间][右翅膀]，中间永远在正中，两翅膀不等宽也不会把刘海挤偏
    private func closed(_ metrics: Metrics) -> some View {
        // 和岛上一样：不悬停时翅膀比刘海矮 12pt，底下露出一条边
        let wingHeight = max(0, metrics.closedSize.height - 12)
        return IslandClosedWingLayout(placement: .centered, coreMinWidth: metrics.closedSize.width) {
            wing(leading, side: .leading, height: wingHeight, metrics: metrics)
            closedCore(metrics)
            wing(trailing, side: .trailing, height: wingHeight, metrics: metrics)
        }
        .shadow(color: Color.black.opacity(0.35), radius: 6, y: 3)
    }

    private func closedCore(_ metrics: Metrics) -> some View {
        let shape: AnyShape = metrics.isPill
            ? AnyShape(DynamicIslandPillShape(cornerRadius: 16))
            : AnyShape(NotchShape(
                topCornerRadius: cornerRadiusInsets.closed.top,
                bottomCornerRadius: cornerRadiusInsets.closed.bottom
            ))
        return shape
            .fill(.black)
            .frame(width: metrics.closedSize.width, height: metrics.closedSize.height)
    }

    /// 一只翅膀：有内容就照岛上的样子画；空的画一个虚线框，告诉人图标会长在这里
    @ViewBuilder
    private func wing(_ content: IslandWingContent?, side: IslandWingSide, height: CGFloat, metrics: Metrics) -> some View {
        let isEditing = editingSide == side
        let radius: CGFloat = metrics.isPill ? 16 : 10
        Group {
            if let content {
                IslandWingFace(content: content)
            } else {
                // 和「最窄的样子」差不多宽，省得空着的那一侧把刘海挤偏；整块都是淡的，一看就是占位
                IslandWingFace(
                    content: IslandWingContent(
                        kind: .resident(.clock), symbolName: "plus", text: "图标",
                        detail: "", tint: .white.opacity(isEditing ? 0.6 : 0.26), reserveText: "图标"
                    )
                )
                .foregroundStyle(.white.opacity(isEditing ? 0.6 : 0.26))
            }
        }
        .frame(height: height)
        .background(wingSurface(side: side, radius: radius))
        .overlay {
            let ring = RoundedRectangle(cornerRadius: radius, style: .continuous).inset(by: -3)
            if content == nil {
                ring.strokeBorder(
                    Color.white.opacity(isEditing ? 0.55 : 0.18),
                    style: StrokeStyle(lineWidth: 1, dash: [3, 3])
                )
            } else {
                ring.strokeBorder(Color.accentColor.opacity(isEditing ? 0.9 : 0), lineWidth: 1.5)
            }
        }
    }

    /// 翅膀的黑面：和刘海连成一条，靠刘海那头的两个角是直的，外侧的角是圆的
    private func wingSurface(side: IslandWingSide, radius: CGFloat) -> some View {
        UnevenRoundedRectangle(
            topLeadingRadius: side == .leading ? radius : 0,
            bottomLeadingRadius: side == .leading ? radius : 0,
            bottomTrailingRadius: side == .trailing ? radius : 0,
            topTrailingRadius: side == .trailing ? radius : 0,
            style: .continuous
        )
        .fill(.black)
    }

    // MARK: 展开态

    private func open(_ metrics: Metrics, availableWidth: CGFloat) -> some View {
        // 放得下就按真实大小；窗口窄就等比缩，顶边钉在屏幕顶边上
        let scale = max(0, min(1, (availableWidth - 40) / metrics.openSize.width))
        let shape: AnyShape = metrics.isPill
            ? AnyShape(DynamicIslandPillShape(cornerRadius: 24))
            : AnyShape(NotchShape(
                topCornerRadius: cornerRadiusInsets.opened.top,
                bottomCornerRadius: cornerRadiusInsets.opened.bottom
            ))
        return shape
            .fill(.black)
            .frame(width: metrics.openSize.width, height: metrics.openSize.height)
            .overlay {
                openContent
                    .padding(.top, metrics.isPill ? 10 : 14)
                    .padding(.horizontal, 26)
                    .padding(.bottom, 16)
            }
            .scaleEffect(scale, anchor: .top)
            .frame(
                width: metrics.openSize.width * scale,
                height: metrics.openSize.height * scale,
                alignment: .top
            )
            .shadow(color: Color.black.opacity(0.4), radius: 10, y: 5)
    }

    /// 展开后的样子：页眉（页签图标 + 小锁）和几张小组件卡的轮廓
    private var openContent: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 10) {
                ForEach(0..<5, id: \.self) { index in
                    Capsule()
                        .fill(Color.white.opacity(index == 0 ? 0.55 : 0.18))
                        .frame(width: index == 0 ? 30 : 16, height: 8)
                }
                Spacer()
                Circle()
                    .strokeBorder(Color.white.opacity(0.35), lineWidth: 1.2)
                    .frame(width: 14, height: 14)
                Circle()
                    .strokeBorder(Color.white.opacity(0.35), lineWidth: 1.2)
                    .frame(width: 14, height: 14)
            }
            HStack(spacing: 12) {
                card(width: 170) {
                    HStack(spacing: 10) {
                        RoundedRectangle(cornerRadius: 8, style: .continuous)
                            .fill(LinearGradient(
                                colors: [.white.opacity(0.32), .white.opacity(0.10)],
                                startPoint: .topLeading, endPoint: .bottomTrailing
                            ))
                            .frame(width: 58, height: 58)
                        VStack(alignment: .leading, spacing: 6) {
                            Capsule().fill(Color.white.opacity(0.42)).frame(width: 64, height: 7)
                            Capsule().fill(Color.white.opacity(0.20)).frame(width: 42, height: 6)
                            HStack(alignment: .bottom, spacing: 3) {
                                ForEach(0..<14, id: \.self) { index in
                                    Capsule()
                                        .fill(Color.white.opacity(0.38))
                                        .frame(width: 2, height: CGFloat(5 + (index * 7) % 15))
                                }
                            }
                            .frame(height: 18, alignment: .bottom)
                        }
                    }
                }
                card(width: 128) {
                    VStack(alignment: .leading, spacing: 8) {
                        Capsule().fill(Color.white.opacity(0.30)).frame(width: 60, height: 6)
                        VStack(spacing: 5) {
                            ForEach(0..<4, id: \.self) { _ in
                                HStack(spacing: 5) {
                                    ForEach(0..<7, id: \.self) { index in
                                        Circle()
                                            .fill(Color.white.opacity(index == 2 ? 0.55 : 0.16))
                                            .frame(width: 5, height: 5)
                                    }
                                }
                            }
                        }
                    }
                }
                card(width: 96) {
                    VStack(alignment: .leading, spacing: 6) {
                        Text("18°")
                            .font(.system(size: 22, weight: .light, design: .rounded))
                            .foregroundStyle(.white.opacity(0.85))
                        Capsule().fill(Color.white.opacity(0.24)).frame(width: 44, height: 6)
                        Capsule().fill(Color.white.opacity(0.16)).frame(width: 32, height: 6)
                    }
                }
                Spacer(minLength: 0)
            }
        }
    }

    private func card<Content: View>(width: CGFloat, @ViewBuilder content: () -> Content) -> some View {
        content()
            .padding(12)
            .frame(width: width, height: 84, alignment: .topLeading)
            .background(
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .fill(Color.white.opacity(0.07))
            )
    }

    // MARK: 背景

    /// 一小块「桌面」：中性的灰蓝渐变，让黑的岛看得清，又不抢设置内容的戏
    private static func wallpaper(isDark: Bool) -> some View {
        LinearGradient(
            colors: isDark
                ? [Color(red: 0.27, green: 0.31, blue: 0.40), Color(red: 0.12, green: 0.14, blue: 0.20)]
                : [Color(red: 0.80, green: 0.84, blue: 0.92), Color(red: 0.62, green: 0.67, blue: 0.79)],
            startPoint: .topLeading,
            endPoint: .bottomTrailing
        )
    }

    /// 菜单栏那一条上的示意：深色桌面上用白、浅色上用黑
    private var ink: Color { colorScheme == .dark ? .white : .black }

    /// 菜单栏的那一条：左边几段菜单、右边几个状态项，都是淡淡的示意
    private var menuBar: some View {
        HStack(spacing: 8) {
            Capsule().fill(ink.opacity(0.30)).frame(width: 16, height: 5)
            Capsule().fill(ink.opacity(0.22)).frame(width: 28, height: 5)
            Capsule().fill(ink.opacity(0.22)).frame(width: 22, height: 5)
            Spacer()
            ForEach(0..<3, id: \.self) { _ in
                Circle().fill(ink.opacity(0.22)).frame(width: 6, height: 6)
            }
        }
        .padding(.horizontal, 14)
        .frame(height: 24)
        .frame(maxWidth: .infinity)
        .background(ink.opacity(0.06))
    }

    /// 左右两半都能点：点哪半边就在编辑哪一侧的图标
    private var tapAreas: some View {
        HStack(spacing: 0) {
            half(.leading)
            half(.trailing)
        }
    }

    private func half(_ side: IslandWingSide) -> some View {
        Color.clear
            .contentShape(Rectangle())
            .onTapGesture { onPick(side) }
            .help(editingSide == side ? "正在编辑\(side.title)图标，从下面的格子里选" : "点这里改为编辑\(side.title)图标")
    }
}
