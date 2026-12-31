import Defaults
import SwiftUI

/// 灵动岛主页和页眉的外观（对标 NookX 真机实拍的取色）：
/// 编辑模式下的卡片 `#1C1C1C`、圆钮和选中的页签底 `#3A3A3A`、名字药丸和候选药丸 `#2A2A2A`、
/// 页签图标 `#B4B4B4`、提示字 `#8E8E8E`；日历天气卡片的时钟、天气、气温和月历格另有自己的一组
enum IslandBoardStyle {
    private static func gray(_ value: Int) -> Color {
        Color(white: CGFloat(value) / 255)
    }

    static let cardFill = gray(0x1C)
    static let chromeFill = gray(0x3A)
    /// 圆钮悬停时亮一档（`#4A4A4A`）
    static let chromeFillHover = gray(0x4A)
    static let pillFill = gray(0x2A)
    static let iconTint = gray(0xB4)
    /// ⌘ 按住时页签右上角的数字提示
    static let shortcutTint = gray(0xC8)
    static let hintTint = gray(0x8E)

    /// 卡片的圆角（实拍约 16）
    static let cardCornerRadius: CGFloat = 16

    /// 页眉图标位（页签、功能按钮）的点击区；图标本身 16pt
    static let headerIconSize: CGFloat = 24

    // MARK: 日历天气卡片（对标 NookX 真机实拍的取色）

    private static func rgb(_ red: Int, _ green: Int, _ blue: Int) -> Color {
        Color(.sRGB, red: Double(red) / 255, green: Double(green) / 255, blue: Double(blue) / 255)
    }

    /// 时钟的分钟、星期里周日那个字：橙（实拍 `#FF8D29`）
    static let calendarAccent = rgb(0xFF, 0x8D, 0x29)
    /// 天气行的图标和天况：粉（实拍 `#E095AD`）
    static let calendarWeatherTint = rgb(0xE0, 0x95, 0xAD)
    /// 气温行：最低温（向下的三角 + 数字）浅蓝、最高温浅粉
    static let calendarLowTemperatureTint = rgb(0xA4, 0xDD, 0xED)
    static let calendarHighTemperatureTint = rgb(0xFF, 0xBF, 0xD4)
    /// 月历格：已经过去的日子绿、今天一圈浅绿的环、往后的日子深灰。
    /// 未来那格实拍是半透明地压在壁纸上（`#3D3F43`…`#4A4E5A`），面板是纯黑的，取偏亮的那头
    static let calendarDayPast = rgb(0x41, 0xC4, 0x64)
    static let calendarDayToday = rgb(0x9B, 0xE9, 0xA8)
    static let calendarDayFuture = rgb(0x4B, 0x4E, 0x59)
}

// MARK: - 页眉

/// 页眉图标位的样式：24pt 的点击区、图标平时没有底、颜色是 `#B4B4B4`；
/// 悬停出 24pt 的圆底（`#3A3A3A`）并且图标变白，激活（选中的页签、开着的开关）时常驻圆底。
/// `shortcut` 是这一格对应的数字键：`showsShortcut` 为真时在右上角画一个上标（「修饰键 + 数字」直达页签的提示，
/// 对标 NookX——按住所选修饰键（默认 ⌘，见 `IslandTabShortcuts`）、指针停在展开的岛上时才出）
struct IslandHeaderIconLabel: View {
    let symbol: String
    var pointSize: CGFloat = 16
    var weight: Font.Weight = .medium
    var isActive: Bool = false
    var shortcut: Int?
    var showsShortcut = false
    /// 没激活时的图标颜色（第三方扩展页签用它自己的强调色）
    var tint: Color = IslandBoardStyle.iconTint
    /// 激活时的图标颜色
    var activeTint: Color = .white
    /// 平时就垫一颗深色圆底（NookX 页眉右边的编辑 / 设置是这样）：不靠悬停或激活才出底
    var showsChrome = false

    @State private var isHovering = false

    var body: some View {
        let showsCircle = showsChrome || isActive || isHovering
        Image(systemName: symbol)
            .font(.system(size: pointSize, weight: weight))
            .foregroundStyle(isActive ? activeTint : (isHovering || showsChrome ? .white : tint))
            .frame(width: IslandBoardStyle.headerIconSize, height: IslandBoardStyle.headerIconSize)
            .background {
                Circle()
                    .fill(showsChrome && !isActive && !isHovering ? IslandBoardStyle.pillFill : IslandBoardStyle.chromeFill)
                    .opacity(showsCircle ? 1 : 0)
            }
            .overlay(alignment: .topTrailing) {
                if showsShortcut, let shortcut {
                    IslandShortcutBadge(digit: shortcut)
                        .offset(x: 9, y: -7.5)
                }
            }
            .animation(.easeOut(duration: 0.12), value: isHovering)
            .animation(.easeOut(duration: 0.12), value: showsShortcut)
            .onHover { isHovering = $0 }
            .accessibilityHint(shortcut.map { "\(IslandTabShortcuts.title(IslandTabShortcuts.carbonModifiers))\($0)" } ?? "")
    }
}

/// 页签右上角的数字上标（NookX 2026-12-25 实拍）：只有数字、没有底，约 10pt 的常规字，
/// 浅灰白；数字落在图标中心的右上（右 9、上 7.5），下沿贴着图标顶
struct IslandShortcutBadge: View {
    let digit: Int

    var body: some View {
        Text("\(digit)")
            .font(.system(size: 10, weight: .regular))
            .monospacedDigit()
            .foregroundStyle(IslandBoardStyle.shortcutTint)
            .fixedSize()
            .allowsHitTesting(false)
            .accessibilityHidden(true)
    }
}

/// 带动作的页眉图标位（页签、编辑、设置）
struct IslandHeaderIcon: View {
    let symbol: String
    var pointSize: CGFloat = 16
    var weight: Font.Weight = .medium
    var isActive: Bool = false
    var tint: Color = IslandBoardStyle.iconTint
    var activeTint: Color = .white
    var help: String = ""
    var shortcut: Int?
    var showsShortcut = false
    var showsChrome = false
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            IslandHeaderIconLabel(symbol: symbol, pointSize: pointSize, weight: weight, isActive: isActive,
                                  shortcut: shortcut, showsShortcut: showsShortcut,
                                  tint: tint, activeTint: activeTint, showsChrome: showsChrome)
        }
        .buttonStyle(PlainButtonStyle())
        .help(help)
    }
}

/// 页眉左上角的品牌徽标「iMac」，点它回主页。对标 NookX 的「Nook X」（真机实拍）：
/// 在主页上时是圆角 8、底色 `#3A3A3A` 的一块；切到别的页签后变成没有底的纯文字；
/// 鼠标悬停时换成一颗圆底（和页签的悬停反馈一样），字比圆宽就让它伸出去
struct IslandBrandBadge: View {
    /// 此刻在不在主页上
    var isOnHome = true
    /// 主页就是第 1 个页签：修饰键按住时右上角出 1
    var showsShortcut = false

    @ObservedObject private var coordinator = DynamicIslandViewCoordinator.shared
    @State private var isHovering = false

    private static let height: CGFloat = 22

    var body: some View {
        Button {
            coordinator.currentView = .home
        } label: {
            Text("iMac")
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(.white)
                .lineLimit(1)
                .fixedSize()
                .padding(.horizontal, 9)
                .frame(height: Self.height)
                // 一颗深色药丸（NookX 实拍的样子）：在主页上常驻，不在主页上只剩字；悬停亮一档
                .background {
                    Capsule()
                        .fill(isHovering ? IslandBoardStyle.chromeFillHover : IslandBoardStyle.pillFill)
                        .opacity(isOnHome || isHovering ? 1 : 0)
                }
                .contentShape(Rectangle())
                .overlay(alignment: .topTrailing) {
                    if showsShortcut {
                        IslandShortcutBadge(digit: 1)
                            .offset(x: 6, y: -7.5)
                    }
                }
        }
        .buttonStyle(PlainButtonStyle())
        .animation(.easeOut(duration: 0.12), value: showsShortcut)
        .onHover { isHovering = $0 }
        .animation(.easeOut(duration: 0.12), value: isHovering)
        .help("回到主页")
        .accessibilityLabel("iMac，回到主页")
    }
}

// MARK: - 小锁

/// 贴在展开面板右下角外侧的圆钮（对标 NookX 真机实拍）：平时是小锁——锁着 `lock.fill`、没锁 `lock.open`，
/// 点了切换「保持展开」；进了编辑模式换成「⌨」，点它打开灵动岛设置的「快捷键与手势」
///（NookX 编辑模式下这个位置也是一颗 ⌨；它点了干什么没法看，iMac 这边让它去快捷键那一页）。
///
/// 挂在 ContentView 的裁剪之外（面板形状会把它裁掉），圆心落在面板的底边上、离可见的右边 14pt，
/// 一半露在面板外面。它画在哪，ContentView 的悬停判定形状（`IslandNotchHitShape`）就在哪多出一颗圆——
/// 指针停在上面岛不收、按钮点得到
struct IslandLockOverlay: View {
    /// 量到自己在窗口里的位置（SwiftUI 的全局坐标）就报上来；ContentView 换到屏幕坐标，判「鼠标在不在岛上」时用。
    /// 不显示的时候报 `.zero`
    let onFrameChange: (CGRect) -> Void

    @EnvironmentObject private var vm: DynamicIslandViewModel
    @ObservedObject private var board = IslandBoardState.shared
    @Default(.islandShowsLockButton) private var showsLockButton
    @Default(.enableMinimalisticUI) private var enableMinimalisticUI

    nonisolated static let diameter: CGFloat = 26

    /// 此刻该不该显示。编辑模式下一定有（是那颗 ⌨）。小锁：锁着的时候一定有（不然没处解锁）；
    /// 没锁着时看设置里的「显示固定展开按钮」，极简界面下不出——那一套的自动收起本来就不算小锁的。
    /// ContentView 问它来决定悬停判定形状里要不要并上这颗圆
    @MainActor
    static func isVisible(notchOpen: Bool) -> Bool {
        guard notchOpen, !Defaults[.enableMinimalisticUI] else { return false }
        return IslandBoardState.shared.isEditing || lockIsVisible()
    }

    /// 小锁此刻该不该显示（不看编辑模式）
    @MainActor
    private static func lockIsVisible() -> Bool {
        IslandBoardState.shared.keepExpanded || Defaults[.islandShowsLockButton]
    }

    /// 这颗圆在挂着它的那一层里的位置：右缘离那一层的右缘 `trailingInset`，底缘离底缘 `bottomInset`
    ///（可以是负数，就是挂到底下去）。overlay 的定位和悬停判定形状都按这两个数算，
    /// 所以圆画在哪、就能在哪点到。纯几何，不碰任何状态：悬停判定形状（`IslandNotchHitShape`）在
    /// 非隔离的 `path(in:)` 里也要算它，所以标成 nonisolated
    nonisolated static func circleRect(in container: CGRect, trailingInset: CGFloat, bottomInset: CGFloat) -> CGRect {
        CGRect(
            x: container.maxX - trailingInset - diameter,
            y: container.maxY - bottomInset - diameter,
            width: diameter,
            height: diameter
        )
    }

    private var isEditing: Bool {
        board.isEditing
    }

    var body: some View {
        Group {
            if Self.isVisible(notchOpen: vm.notchState == .open) {
                cornerButton
                    .background {
                        GeometryReader { geometry in
                            Color.clear
                                .onChange(of: geometry.frame(in: .global), initial: true) { _, frame in
                                    onFrameChange(frame)
                                }
                        }
                    }
                    .onDisappear {
                        onFrameChange(.zero)
                    }
                    .transition(.opacity.combined(with: .scale(scale: 0.6)))
            }
        }
        .animation(.smooth(duration: 0.25), value: board.keepExpanded)
        .animation(.easeOut(duration: 0.15), value: showsLockButton)
        .animation(.easeOut(duration: 0.15), value: isEditing)
        // 解锁后让岛复查一次悬停：在设置里关掉「保持展开」时指针不在岛上，不复查它就一直开着。
        // 挂在整个覆盖层上（不随小锁按钮一起出没）
        .onChange(of: board.keepExpanded) { _, locked in
            if !locked { vm.shouldRecheckHover.toggle() }
        }
    }

    /// 此刻显示哪一颗：编辑模式是 ⌨；否则小锁（设置里关着「显示固定展开按钮」又没锁着时不出）
    @ViewBuilder
    private var cornerButton: some View {
        if isEditing {
            IslandCornerButton(symbol: "keyboard",
                               help: "快捷键与手势（编辑模式下鼠标移开也不收起，用不到小锁）") {
                IslandSettingsRouter.shared.go(to: .page(.keysGestures))
                ModuleSettingsShortcut.open(moduleID: "notch")
            }
        } else if Self.lockIsVisible() {
            IslandCornerButton(symbol: board.keepExpanded ? "lock.fill" : "lock.open",
                               help: board.keepExpanded
                                    ? "保持展开：已开启（点按取消）"
                                    : "保持展开：点按后鼠标移走也不收起") {
                board.keepExpanded.toggle()
            }
        }
    }
}

/// 右下角那颗 26pt 的圆钮本体（小锁 / ⌨ 共用）。半透明灰底（压在黑面板 / 壁纸上都像 NookX 的磨砂玻璃圆钮）
private struct IslandCornerButton: View {
    let symbol: String
    let help: String
    let action: () -> Void
    @State private var isHovering = false

    var body: some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(.white)
                .frame(width: IslandLockOverlay.diameter, height: IslandLockOverlay.diameter)
                .background(
                    Circle()
                        .fill(Color(white: isHovering ? 0.55 : 0.44).opacity(isHovering ? 0.96 : 0.86))
                )
                .contentShape(Circle())
        }
        .buttonStyle(PlainButtonStyle())
        // 露在面板外面的一半落在壁纸上：描一圈很淡的亮边 + 压一道影子，浅色壁纸上也分得清
        .overlay(Circle().stroke(Color.white.opacity(0.16), lineWidth: 0.6))
        .shadow(color: .black.opacity(0.28), radius: 3, y: 1)
        .onHover { isHovering = $0 }
        .animation(.easeOut(duration: 0.12), value: isHovering)
        .help(help)
        .accessibilityLabel(help)
    }
}

// MARK: - 卡片上的小圆钮

/// 卡片名字药丸两侧的小圆钮（‹ ›、移出、设置、放大）：默认 16pt，悬停亮一档
struct IslandCircleButton: View {
    let symbol: String
    var diameter: CGFloat = 16
    var pointSize: CGFloat = 8
    var weight: Font.Weight = .bold
    var fill: Color = IslandBoardStyle.pillFill
    var tint: Color = .white.opacity(0.8)
    var disabled: Bool = false
    var help: String = ""
    let action: () -> Void

    @State private var isHovering = false

    var body: some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: pointSize, weight: weight))
                .foregroundStyle(tint.opacity(disabled ? 0.3 : 1))
                .frame(width: diameter, height: diameter)
                .background(
                    Circle()
                        .fill(isHovering && !disabled ? Color.white.opacity(0.3) : fill)
                )
                .contentShape(Circle())
        }
        .buttonStyle(PlainButtonStyle())
        .disabled(disabled)
        .onHover { isHovering = $0 }
        .animation(.easeOut(duration: 0.1), value: isHovering)
        .help(help)
    }
}
