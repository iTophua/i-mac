import Defaults
import SwiftUI

/// 灵动岛主页的小组件板（对标 NookX 真机实拍）：一排卡片直接画在面板上，平时没有卡片底、不出名字；
/// 进了编辑模式面板加宽加高，每张卡才显出底色，下沿出「‹ 名字 › ⊖」的药丸（可以拖动、点箭头换位，
/// ⊖ 移出），卡片下面一条分隔线、「添加组件」和候选药丸那一行。改动即时保存
///
/// 主页的高度、刘海的宽度都从这里的静态属性算（`notchHeight`、`requiredNotchWidth`），
/// SwiftUI 的内容框、NSWindow 和视图模型三处共用同一套数
struct IslandWidgetBoard: View {
    let context: IslandWidgetContext

    @ObservedObject private var registry = IslandWidgetRegistry.shared
    @ObservedObject private var board = IslandBoardState.shared
    // 「可用」会读到的对象与开关：设置里改了、曲目来了走了，卡片都要跟着变
    @ObservedObject private var musicManager = MusicManager.shared
    @ObservedObject private var webcamManager = WebcamManager.shared
    // 番茄钟一轮开始 / 放弃：主页在大圆环和卡片之间换，要的宽高跟着变
    @ObservedObject private var pomodoroManager = PomodoroManager.shared
    @Default(.showStandardMediaControls) private var showStandardMediaControls
    @Default(.showCalendar) private var showCalendar
    @Default(.showCalendarBesideMusicPlayer) private var showCalendarBesideMusicPlayer
    @Default(.enableNotes) private var enableNotes
    @Default(.enableTimerFeature) private var enableTimerFeature
    @EnvironmentObject private var vm: DynamicIslandViewModel
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @StateObject private var drag = IslandCardDragState()
    @State private var presentedToken: UUID?
    /// 板子出现后翻成 true：卡片错峰淡入（见 body 里 ForEach 那几行）。板子每次被建出来（展开、切回主页）
    /// 都是新的一份 `@State`，所以每次出现都淡入一次
    @State private var cardReveal = false

    // MARK: 尺寸

    /// 卡片自己的内边距
    static let cardPadding: CGFloat = 12
    /// 紧凑卡片内容区的高度（音乐卡片：封面 68 + 间距 6 + 进度条一行 12）
    static let compactContentHeight: CGFloat = 86
    /// 紧凑卡片的外框高度
    static var cardHeight: CGFloat { compactContentHeight + cardPadding * 2 }
    /// 卡片之间的间距
    static let spacing: CGFloat = 10
    /// 卡片位置所在的坐标系（每块屏的组件板各有一个同名坐标系，互不相干）
    static let rowSpaceName = "IslandWidgetBoard.row"

    // 编辑模式（尺寸对着 NookX 真机实拍）
    /// 编辑模式下名字药丸的高；圆心落在卡片下沿上，上半截压进卡片 13pt
    static let editPillHeight: CGFloat = 26
    /// 编辑模式下卡片内容底部多留的：药丸压进来的 13 + 3 的空，所以卡片比平时高这么多
    static let editContentBottomExtra: CGFloat = 16
    /// 编辑模式下候选药丸的高
    static let editCandidateHeight: CGFloat = 38
    /// 编辑模式卡片下沿往下那一块的高度：药丸露出来的下半截 13 + 7 → 分隔线 1 → 10 →
    /// 「添加组件」一行 28 → 2 → 候选药丸一行 38 → 4
    static let editBarHeight: CGFloat = 20 + 1 + 10 + 28 + 2 + editCandidateHeight + 4

    /// 编辑模式面板可见的宽度（平时两张卡时 700 左右，编辑时要给药丸和候选条留位置）
    static let editVisibleWidth: CGFloat = 960

    /// 编辑模式要的刘海宽度：可见面板 = 根视图框（宽 + 24）减去刘海形状两侧各往里缩的一个顶部圆角
    static var editNotchWidth: CGFloat {
        let topRadius = Defaults[.cornerRadiusScaling] ? cornerRadiusInsets.opened.top : cornerRadiusInsets.closed.top
        return editVisibleWidth + topRadius * 2 - 24
    }

    /// 刘海宽度里不归卡片的那部分：两侧各 12 的外边距、圆角内缩（跟「圆角缩放」开关走，
    /// 和 ContentView 的 notchHorizontalPadding 同一个式子）和 8 的主页内边距。
    /// 上游给同一批内边距的预算只有 `SideLyricsLayout.combinedInset`（40），那是按内容
    /// 能随便压算的；卡片是实体，放不下会挤到一起，所以这里要实际值（开着圆角缩放是 68）
    static var horizontalInsets: CGFloat {
        let cornerInset = Defaults[.cornerRadiusScaling]
            ? cornerRadiusInsets.opened.top - 5
            : cornerRadiusInsets.opened.bottom - 5
        return 24 + cornerInset * 2 + 16
    }

    /// 主页高度里不归卡片的那一截（按实测）：
    /// - 12：上游的根视图框比 NSWindow 多要了底部 12pt 的内边距（`rootBodyView` 的 maxHeight 是
    ///   刘海高 + 34，窗口只有 + 22）。内容放得下时 SwiftUI 实际拿到的高度因此比 `notchHeight` 少 12；
    ///   卡片是定高的，放不下时整块布局会按内容的最小高度撑开——所以预算要给足，别让它撑
    /// - 32：页眉的基准高度（`openNotchHeaderBaselineHeight`。更高的页眉由 `headerAdjustedNotchSize` 另补）；
    /// - 4：上游把页眉和内容放在一个不带间距参数的 VStack 里，地方紧时它给的行距是 4–6（宽裕时是 8）。
    ///   预算按最小的算，多出来的那一两 pt 落在底部那截透明的留白里，看不出来；
    /// - 16：主页内容区上下各 8 的内边距
    ///
    /// 量出来的样子（主页 174 时）：顶部 4pt 出血、页眉 32、上留白 18、卡片 110、下留白 16，
    /// 可见的黑色面板 180pt 高。对标 NookX 的 28 / 18 / 103 / 12：高的这 15pt 是物理刘海要的页眉（+4）、
    /// 封面和进度条要的卡片（+7）、上游固定的底部留白（+4）
    private static let verticalChrome: CGFloat = 12 + openNotchHeaderBaselineHeight + 4 + 16

    /// 板子把上游主页的内边距匀一匀：卡片整体往下挪 4（上面的留白多一截，和 NookX 一样上宽下窄）
    private static let verticalRebalance: CGFloat = 4

    /// 此刻主页是不是小组件板。条件：非极简；板上有卡片（或正在编辑）；并且不是
    /// 「板上只剩播放器、上游在这种设置下本来用歌词侧栏」——那种情况沿用上游的布局。
    /// 没在播的流光声域只是几句提示，没有歌词可摆，不算「只剩播放器」
    @MainActor
    static var isActive: Bool {
        #if DEBUG
        if IslandBoardState.shared.debugForceLegacy { return false }
        #endif
        guard !Defaults[.enableMinimalisticUI] else { return false }
        if IslandBoardState.shared.isEditing { return true }
        let visible = cards
        if visible.isEmpty { return false }
        let onlyPlayer = visible.count == 1 && visible.first?.id == IslandWidgets.music.id
        return !(onlyPlayer && usesSideLyricsLayout)
    }

    /// 上游的另一种主页布局：播放器在左、歌词侧栏在右（真在播、歌词开着且日历不并排时）
    private static var usesSideLyricsLayout: Bool {
        IslandWidgets.isPlayerActive && Defaults[.enableLyrics]
            && !(Defaults[.showCalendar] && Defaults[.showCalendarBesideMusicPlayer])
    }

    /// 此刻排在板上的卡片：可显示的组件，放大查看时只剩被放大的那张
    @MainActor
    static var cards: [IslandWidgetDescriptor] {
        let visible = IslandWidgetRegistry.shared.visible
        // 番茄钟的大圆环占着这一行：别的卡片收起（对标 NookX「点了播放后其它组件收起」）。
        // 编辑模式除外：一轮进行中进的编辑模式也照常显示全部卡片，番茄钟按紧凑卡排（它才能被拖着换位、移出）
        if !IslandBoardState.shared.isEditing, IslandBoardState.shared.showsPomodoroBigRing,
           let ring = visible.first(where: { $0.id == IslandWidgets.pomodoro.id }) {
            return [ring]
        }
        guard let expandedID = IslandBoardState.shared.expandedID,
              visible.contains(where: { $0.id == expandedID }) else {
            return visible
        }
        return visible.filter { $0.id == expandedID }
    }

    /// 日历是不是整行铺满（板上只有它，或者被放大查看）
    @MainActor
    static var calendarIsFullWidth: Bool {
        cards.count == 1 && cards.first?.id == IslandWidgets.calendar.id
    }

    /// 一排里吃掉剩余宽度的是哪张：先轮到 `fillsRemainingWidth` 的（现在没有），再轮到正在显示放大态
    /// 内容、而且内容能跟着变宽的（流光声域的完整播放器、整行的完整日历）。紧凑的流光声域（216）和
    /// 紧凑的日历天气都不抢宽度，卡片保持自己的尺寸，右边空着就空着——整排从面板左内边距起靠左排
    ///（对标 NookX 真机实拍），平时、放大态、编辑模式都一样
    @MainActor
    static var expandingCardID: String? {
        if IslandBoardState.shared.isEditing { return nil }
        // 番茄钟的大圆环撑满一行：环在面板里居中（面板至少有页签要的那么宽，不跟着卡片收窄）
        if pomodoroBigRingShows { return IslandWidgets.pomodoro.id }
        if let filler = cards.first(where: \.fillsRemainingWidth) {
            return filler.id
        }
        return cards.first {
            $0.prefersFullWidth && showsExpandedContent($0, among: cards)
        }?.id
    }

    /// 这张卡片此刻显示的是不是放大态的完整内容：用户点卡片下沿那颗放大钮放大的，或者板上只有它
    /// 一张（整行本来就是它的，和上游「主页没有播放器就把整行留给日历」一致）
    @MainActor
    static func showsExpandedContent(_ descriptor: IslandWidgetDescriptor,
                                     among cards: [IslandWidgetDescriptor]) -> Bool {
        guard descriptor.makeExpandedView != nil else { return false }
        // 番茄钟进行中一律是大圆环，别的卡片让开（对标 NookX）；用户可以把它收成卡
        if descriptor.id == IslandWidgets.pomodoro.id {
            return !IslandBoardState.shared.isEditing && IslandBoardState.shared.showsPomodoroBigRing
        }
        return IslandBoardState.shared.expandedID == descriptor.id
            || (cards.count == 1 && cards.first?.id == descriptor.id)
    }

    /// 番茄钟的大圆环此刻占着这一行
    @MainActor
    static var pomodoroBigRingShows: Bool {
        cards.contains { $0.id == IslandWidgets.pomodoro.id } && IslandBoardState.shared.showsPomodoroBigRing
    }

    /// 大圆环那一态面板要多宽：环居中、两侧各留一截黑，和放大后的播放器差不多宽（376）。
    /// 紧凑流光声域卡另按自己的 216 宽排，不走这个数
    private static let pomodoroBigRingWidth: CGFloat = IslandWidgets.musicExpandedWidth

    /// 一排里最高的那张卡片的紧凑高度
    @MainActor
    private static var tallestCompactCard: CGFloat {
        cards.map { $0.contentHeight + cardPadding * 2 }.max() ?? cardHeight
    }

    /// 此刻一排卡片的外框高度（不含编辑模式多出来的那一截）：整行的日历按完整日历算，
    /// 放大的卡片按它的放大内容算，其余按一排里最高的那张紧凑卡片。编辑模式下每张再高 `editContentBottomExtra`
    @MainActor
    static func rowHeight(allowsFullMonth: Bool) -> CGFloat {
        var height: CGFloat
        if calendarIsFullWidth {
            height = fullCalendarCardHeight(allowsFullMonth: allowsFullMonth)
        } else if let expandedID = IslandBoardState.shared.expandedID,
                  let expanded = cards.first(where: { $0.id == expandedID }),
                  let contentHeight = expanded.expandedContentHeight() {
            height = contentHeight + cardPadding * 2
        } else if pomodoroBigRingShows,
                  let contentHeight = IslandWidgets.pomodoro.expandedContentHeight() {
            // 番茄钟的大圆环不是「放大查看」出来的，按它自己报的高度定这一行
            height = contentHeight + cardPadding * 2
        } else {
            height = tallestCompactCard
        }
        if IslandBoardState.shared.isEditing {
            height += editContentBottomExtra
        }
        return height
    }

    /// 整行的日历：内容区和上游「主页只有日历」时一样大（周视图 200、月视图 340，各减去
    /// 页眉和内边距那一截），外面再包一圈卡片内边距。月视图多出来的高度只在展开态算
    @MainActor
    static func fullCalendarCardHeight(allowsFullMonth: Bool) -> CGFloat {
        var upstream = openNotchSize.height
        if allowsFullMonth, Defaults[.showCalendarDatePicker] {
            upstream = max(upstream, Defaults[.calendarViewMode].notchHeight)
        }
        return upstream - verticalChrome + cardPadding * 2
    }

    /// 展开的主页需要的高度。`allowsFullMonth` 为 false（收起态的内容框）时不算
    /// 月视图的高度——收起态没有东西需要那么高，同上游 #956
    @MainActor
    static func notchHeight(allowsFullMonth: Bool) -> CGFloat {
        var height = verticalChrome + rowHeight(allowsFullMonth: allowsFullMonth)
        if IslandBoardState.shared.isEditing {
            height += editBarHeight
        }
        return height
    }

    /// 这几张卡片连间距一共多宽（没人撑满时按各自的宽度算）
    @MainActor
    private static var cardsWidth: CGFloat {
        cards.reduce(CGFloat.zero) { total, card in
            total + (card.id == IslandWidgets.pomodoro.id && pomodoroBigRingShows ? pomodoroBigRingWidth : card.width)
        } + spacing * CGFloat(max(cards.count - 1, 0))
    }

    /// 刘海至少要多宽才放得下这一排卡片；0 表示不用加宽。
    /// 编辑模式固定加宽到可见 960（放不下的照实加宽）
    @MainActor
    static var requiredNotchWidth: CGFloat {
        guard isActive else { return 0 }
        if IslandBoardState.shared.isEditing {
            return max(editNotchWidth, cardsWidth + horizontalInsets)
        }
        guard !calendarIsFullWidth, !cards.isEmpty else { return 0 }
        return cardsWidth + horizontalInsets
    }

    #if DEBUG
    /// 自测用：板子的布局数据（`notch.board` 命令写出来，核对尺寸计算和 `horizontalInsets`）。
    /// 窗口列表里带上类名：刘海窗口和「灵动岛形态」窗口的内边距不一样，要分开对
    @MainActor
    static var debugDescription: String {
        let ids = cards.map(\.id).joined(separator: ",")
        let widths = IslandBoardState.shared.debugBoardWidths
            .sorted { $0.key < $1.key }
            .map { "\($0.key)=\(Int($0.value))" }
            .joined(separator: " ")
        let windows = NSApp.windows
            .filter { $0.isVisible && $0.frame.width > 300 }
            .map { "\(type(of: $0)) \(Int($0.frame.width))x\(Int($0.frame.height)) @\(Int($0.frame.minX)),\(Int($0.frame.minY))" }
            .joined(separator: " | ")
        let frame = IslandBoardState.shared.debugBoardFrame
        return "cards=[\(ids)] cardsWidth=\(cardsWidth) requiredNotchWidth=\(requiredNotchWidth) "
            + "notchHeight(closedPath)=\(notchHeight(allowsFullMonth: false)) notchHeight(openPath)=\(notchHeight(allowsFullMonth: true)) "
            + "openNotchSize=\(openNotchSize) fullCalendar=\(calendarIsFullWidth) editing=\(IslandBoardState.shared.isEditing) "
            + "rowHeight=\(rowHeight(allowsFullMonth: true)) measured{\(widths)} "
            + "boardFrame{\(Int(frame.minY)),\(Int(frame.minX)) \(Int(frame.width))x\(Int(frame.height))} windows{\(windows)}"
    }
    #endif

    // MARK: 视图

    var body: some View {
        let cards = Self.cards
        let expandingCardID = Self.expandingCardID
        let visibleIDs = cards.map(\.id)
        let rowHeight = Self.rowHeight(allowsFullMonth: vm.notchState == .open)
        let isEditing = board.isEditing
        VStack(spacing: 0) {
            HStack(alignment: .top, spacing: Self.spacing) {
                ForEach(Array(cards.enumerated()), id: \.element.id) { index, descriptor in
                    IslandWidgetCard(
                        context: context,
                        descriptor: descriptor,
                        height: cardHeight(for: descriptor, rowHeight: rowHeight),
                        count: cards.count,
                        previousID: index > 0 ? cards[index - 1].id : nil,
                        nextID: index + 1 < cards.count ? cards[index + 1].id : nil,
                        // 编辑模式面板加宽了，卡片各归各的宽度、靠左排，谁也不撑
                        expands: !isEditing && descriptor.id == expandingCardID,
                        showsExpandedContent: Self.showsExpandedContent(descriptor, among: cards),
                        visibleIDs: visibleIDs,
                        drag: drag
                    )
                    // 板子出现时卡片逐张淡入（对标 NookX 实拍的内容错峰淡入）：每张比前一张晚 0.04 秒，
                    // 连着上面轻轻抬起一点。平时卡片变化（加 / 减 / 换位）不受它影响——`cardReveal` 翻过
                    // 就是 true 了。系统开着「减少动态效果」时直接到位
                    .opacity(cardReveal ? 1 : 0)
                    .offset(y: cardReveal ? 0 : 5)
                    .animation(reduceMotion ? nil : .smooth(duration: 0.30).delay(Double(index) * 0.04), value: cardReveal)
                }
                if cards.isEmpty {
                    emptyState
                }
            }
            // 卡片的高度是板子自己定的，不让容器来分：卡片填满这一行，整排从左边起靠左排
            //（平时、放大态、编辑模式都一样；撑满的那张自己会占掉整行）
            .frame(height: rowHeight)
            .frame(maxWidth: .infinity, alignment: .leading)
            .coordinateSpace(name: Self.rowSpaceName)
            .background {
                IslandCardFrameReader { frame in
                    drag.rowFrame = frame
                    recordLayout(frame)
                }
            }

            if isEditing {
                editBar
                    .transition(.move(edge: .bottom).combined(with: .opacity))
            }
        }
        .padding(.top, Self.verticalRebalance)
        .padding(.bottom, -Self.verticalRebalance)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .animation(IslandPanelMotion.resizeAnimation, value: registry.order)
        .animation(IslandPanelMotion.resizeAnimation, value: board.expandedID)
        // 进出编辑跟面板轮廓用同一条曲线（`IslandPanelMotion`）：卡片收得比轮廓快的话，中途会画到轮廓外面
        .animation(IslandPanelMotion.resizeAnimation, value: board.isEditing)
        .onAppear {
            // 错峰淡入：板子出现后翻这一位，卡片一张张冒出来
            cardReveal = true
            let token = UUID()
            presentedToken = token
            IslandBoardState.shared.boardAppeared(token: token)
            let suppression = UUID()
            drag.onDragActivityChanged = { active in
                // 根视图挂着下滑展开、横滑切歌、上滑收起几个手势。拖卡片时给它们递一张
                // 抑制令牌，它们的处理器看到就提前返回（同上游日历日期条的做法）
                vm.setScrollGestureSuppression(active, token: suppression)
                if !active {
                    // 拖动中指针出岛时，悬停已经记成「不在」，只是被拖动位拦着没关；现在补一次复查
                    vm.shouldRecheckHover.toggle()
                }
            }
        }
        .onDisappear {
            // 离开主页（切页签或收起）即结束编辑、放大与拖动——它们是看着主页时的临时状态
            let token = presentedToken
            // 还在拖就走人了：把手里的抑制令牌还回去
            drag.reset()
            DispatchQueue.main.async {
                if let token { IslandBoardState.shared.endTransientModes(ifPresented: token) }
            }
        }
    }

    /// 这张卡片此刻的外框高度：显示放大态内容的占满一行，其余是自己的紧凑高度
    @MainActor
    private func cardHeight(for descriptor: IslandWidgetDescriptor, rowHeight: CGFloat) -> CGFloat {
        let showsExpanded = Self.showsExpandedContent(descriptor, among: Self.cards)
            && (Self.calendarIsFullWidth || descriptor.expandedContentHeight() != nil)
        return showsExpanded ? rowHeight : descriptor.contentHeight + Self.cardPadding * 2 + Self.rowExtra
    }

    /// 编辑模式下每张卡片比平时高的那一截
    @MainActor
    private static var rowExtra: CGFloat {
        IslandBoardState.shared.isEditing ? editContentBottomExtra : 0
    }

    private func recordLayout(_ frame: CGRect) {
        #if DEBUG
        IslandBoardState.shared.debugBoardWidths[vm.screen ?? "main"] = frame.width
        IslandBoardState.shared.debugBoardFrame = frame
        #endif
    }

    private var emptyState: some View {
        VStack(spacing: 8) {
            Image(systemName: "square.grid.2x2")
                .font(.system(size: 20, weight: .light))
                .foregroundStyle(.white.opacity(0.35))
            Text(board.isEditing ? "卡片都移走了" : "主页还没有小组件")
                .font(.system(size: 12))
                .foregroundStyle(.white.opacity(0.55))
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    // MARK: 编辑模式底部

    /// 编辑模式卡片下面的那一块（对标 NookX 真机实拍）：一条细分隔线；线下一行——左边「⊕ 添加组件」灰字，
    /// 右边一句更灰的提示；再一行候选药丸。此刻没有内容可显示的候选整颗置灰、点不了
    private var editBar: some View {
        VStack(alignment: .leading, spacing: 0) {
            Rectangle()
                .fill(Color.white.opacity(0.08))
                .frame(height: 1)
            editBarCaption
                .padding(.top, 10)
            editCandidates
                .padding(.top, 2)
        }
        .padding(.top, 20)
        .padding(.bottom, 4)
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var editBarCaption: some View {
        HStack(alignment: .firstTextBaseline) {
            Label("添加组件", systemImage: "plus")
                .font(.system(size: 11, weight: .medium))
                .foregroundStyle(IslandBoardStyle.iconTint)
                .fixedSize()
            Spacer(minLength: 12)
            Text("拖动或点击箭头调整位置 · 自动保存")
                .font(.system(size: 10))
                .foregroundStyle(IslandBoardStyle.hintTint.opacity(0.8))
                .lineLimit(1)
                .fixedSize()
        }
        .frame(height: 28)
    }

    @ViewBuilder
    private var editCandidates: some View {
        let candidates = registry.descriptors.filter { !$0.isEnabled(in: registry) }
        if candidates.isEmpty {
            Text("能加的都加了")
                .font(.system(size: 11))
                .foregroundStyle(IslandBoardStyle.hintTint)
                .frame(height: Self.editCandidateHeight, alignment: .leading)
        } else {
            HStack(spacing: 8) {
                ForEach(candidates) { descriptor in
                    let available = descriptor.isAvailable()
                    IslandAddCandidateButton(descriptor: descriptor, available: available) {
                        withAnimation(IslandPanelMotion.resizeAnimation) {
                            registry.setEnabled(id: descriptor.id, true)
                        }
                    }
                }
            }
            .frame(height: Self.editCandidateHeight, alignment: .leading)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }
}

/// 「添加组件」后面的候选药丸：组件图标 + 名字 + ⊕，高 38、圆角 12、底 #2A2A2A。
/// 此刻没有内容可显示的整颗置灰、点不了（悬停说明原因）
private struct IslandAddCandidateButton: View {
    let descriptor: IslandWidgetDescriptor
    let available: Bool
    let action: () -> Void

    @State private var isHovering = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: 7) {
                Image(systemName: descriptor.symbolName)
                    .font(.system(size: 12, weight: .medium))
                    .frame(width: 14)
                Text(descriptor.title)
                    .font(.system(size: 11, weight: .medium))
                    .lineLimit(1)
                    .fixedSize()
                Image(systemName: "plus")
                    .font(.system(size: 9, weight: .bold))
                    .foregroundStyle(.white.opacity(available ? 0.5 : 0.2))
                    .padding(.leading, 2)
            }
            .foregroundStyle(.white.opacity(available ? 0.9 : 0.3))
            .padding(.horizontal, 12)
            .frame(height: IslandWidgetBoard.editCandidateHeight)
            .background(
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .fill(IslandBoardStyle.pillFill.opacity(available ? 1 : 0.55))
            )
            .overlay {
                if isHovering && available {
                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                        .stroke(Color.white.opacity(0.14), lineWidth: 1)
                }
            }
            .contentShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
        }
        .buttonStyle(PlainButtonStyle())
        .disabled(!available)
        .onHover { isHovering = $0 }
        .animation(.easeOut(duration: 0.1), value: isHovering)
        .help(available ? "添加「\(descriptor.title)」" : descriptor.unavailableHint)
    }
}

/// 拖动排序进行中的状态。每块屏的组件板各有一份
///
/// 不走系统的拖放会话：刘海根部有一个给 Shelf 用的「拖入文件」探测器，什么都收，
/// 卡片在自己的窗口里拖动会被它当成拖入又移出，岛在拖动途中就收起了。
/// 自己用 DragGesture 跟着指针走，还顺带拿到可靠的开始 / 结束时机
@MainActor
final class IslandCardDragState: ObservableObject {
    /// 被拖的卡片；nil 表示没在拖
    @Published private(set) var draggingID: String?
    /// 被拖的卡片相对原位的横向位移（已限制在这一排的范围里）
    @Published private(set) var translation: CGFloat = 0

    /// 各卡片在板坐标系里的位置。没在拖时随布局更新，开始拖的那一刻定下来
    private(set) var frames: [String: CGRect] = [:]
    /// 这一行卡片的可用范围（板坐标系）
    var rowFrame: CGRect = .zero
    /// 开始拖时板上的卡片顺序，松手按它算落到了第几位
    private(set) var orderedIDs: [String] = []

    private var updateStamp = 0
    /// 拖动开始 / 结束时告诉板子：开始时要让根视图的滑动手势让路，结束后要复查一次悬停
    var onDragActivityChanged: ((Bool) -> Void)?

    func recordFrame(_ frame: CGRect, of id: String) {
        guard draggingID == nil else { return }
        frames[id] = frame
    }

    func begin(id: String, orderedIDs: [String]) {
        draggingID = id
        translation = 0
        self.orderedIDs = orderedIDs
        IslandBoardState.shared.setDraggingCard(true)
        onDragActivityChanged?(true)
        scheduleStaleCheck()
    }

    func update(translation: CGFloat) {
        guard let draggingID, let frame = frames[draggingID] else { return }
        let lowest = rowFrame.minX - frame.minX
        let highest = rowFrame.maxX - frame.maxX
        self.translation = min(max(translation, lowest), max(lowest, highest))
        scheduleStaleCheck()
    }

    /// 被拖的卡片中心是不是已经过了另一张卡片的中线。正好停在中线上算过了——
    /// 拖到头时中心正好落在最后一张的中线上，按「没过」算就永远排不到末尾
    private func hasPassed(center: CGFloat, over frame: CGRect) -> Bool {
        frame.midX > (frames[draggingID ?? ""]?.midX ?? .infinity) ? center >= frame.midX : center <= frame.midX
    }

    /// 某张没被拖的卡片此刻该让开的距离：被拖的卡片中心过了它的中线，它就往反方向
    /// 让出一个卡片加间距的位置
    func shift(for id: String) -> CGFloat {
        guard let draggingID, draggingID != id,
              let dragFrame = frames[draggingID], let frame = frames[id] else { return 0 }
        let center = dragFrame.midX + translation
        return hasPassed(center: center, over: frame)
            ? (frame.minX > dragFrame.minX ? -(dragFrame.width + IslandWidgetBoard.spacing) : dragFrame.width + IslandWidgetBoard.spacing)
            : 0
    }

    /// 松手时被拖的卡片落到了第几位（在除它以外的卡片里数）：原本在它左边、
    /// 现在还在左边的，加上原本在它右边、已经被越过去的。不动状态——
    /// 调用方要把「清状态」和「改顺序」放进同一个动画里，卡片才不会先弹回原位再滑过去
    func destination() -> (draggedID: String, orderedIDs: [String], index: Int)? {
        guard let draggingID, let frame = frames[draggingID] else { return nil }
        let center = frame.midX + translation
        let others = orderedIDs.filter { $0 != draggingID }
        var index = 0
        for other in others {
            guard let otherFrame = frames[other] else { continue }
            let wasOnTheRight = otherFrame.midX > frame.midX
            let passed = hasPassed(center: center, over: otherFrame)
            // 右边的越过去了就排到它前面；左边的没越过去就还在它前面
            if wasOnTheRight ? passed : !passed { index += 1 }
        }
        return (draggingID, orderedIDs, index)
    }

    #if DEBUG
    /// 自测用：拿假的位置把落点与让位的算法跑一遍（拖动手势没法用真的鼠标验，
    /// 算法这一半单独验），返回不通过的项
    @MainActor
    static func debugSelfTest() -> [String] {
        var failures: [String] = []
        let gap: CGFloat = 100 + IslandWidgetBoard.spacing
        var states: [IslandCardDragState] = []
        // begin 会把共享的「正在拖动」置位（岛就不自动收起了），测完必须都复位
        defer { states.forEach { $0.reset() } }

        func makeState(dragging id: String, translation: CGFloat) -> IslandCardDragState {
            let state = IslandCardDragState()
            state.rowFrame = CGRect(x: 0, y: 0, width: 320, height: 100)
            for (offset, card) in zip([0, 110, 220], ["A", "B", "C"]) {
                state.recordFrame(CGRect(x: offset, y: 0, width: 100, height: 100), of: card)
            }
            state.begin(id: id, orderedIDs: ["A", "B", "C"])
            state.update(translation: translation)
            states.append(state)
            return state
        }

        func check(_ name: String, _ actual: String, _ expected: String) {
            if actual != expected { failures.append("\(name)：得到 \(actual)，应为 \(expected)") }
        }

        let cases: [(String, CGFloat, Int, String)] = [
            ("A", 55, 0, "A 右拖半张·留在原位"),
            ("A", 110, 1, "A 停在 B 的中线·排到 B 后"),
            ("A", 500, 2, "A 拖出右界·落到末尾"),
            ("B", -60, 1, "B 左拖不到 A 的中线·留在原位"),
            ("B", -110, 0, "B 拖过 A 的中线·排到最前"),
            ("B", 110, 2, "B 拖过 C 的中线·落到末尾"),
            ("C", -110, 1, "C 停在 B 的中线·排到 B 前"),
            ("C", -500, 0, "C 拖出左界·落到最前"),
        ]
        for (id, translation, expected, name) in cases {
            let state = makeState(dragging: id, translation: translation)
            check(name + "·落点", String(state.destination()?.index ?? -1), String(expected))
        }

        // 让位：A 右拖 110，B 让到最前，C 不动；位移被限制在这一排里
        let state = makeState(dragging: "A", translation: 110)
        check("A 右拖·B 让位", "\(state.shift(for: "B"))", "\(-gap)")
        check("A 右拖·C 不动", "\(state.shift(for: "C"))", "0.0")
        check("A 右拖·自己不让位", "\(state.shift(for: "A"))", "0.0")
        check("拖出右界·位移被限制", "\(makeState(dragging: "A", translation: 500).translation)", "220.0")
        check("拖出左界·位移被限制", "\(makeState(dragging: "C", translation: -500).translation)", "-220.0")
        return failures
    }
    #endif

    func reset() {
        let wasDragging = draggingID != nil
        draggingID = nil
        translation = 0
        IslandBoardState.shared.setDraggingCard(false)
        if wasDragging { onDragActivityChanged?(false) }
    }

    /// DragGesture 没有「被取消」的回调（窗口失活、被别的手势抢走时不会调 onEnded）。
    /// 拖动状态不清掉岛就再也不会自动收起，所以十秒没有新的拖动事件就当作已经结束
    ///（按住不动超过十秒会弹回原位，再动一下会重新跟上指针——拖动的位移是按手势起点算的）
    private func scheduleStaleCheck() {
        updateStamp += 1
        let stamp = updateStamp
        DispatchQueue.main.asyncAfter(deadline: .now() + 10) { [weak self] in
            guard let self, self.updateStamp == stamp, self.draggingID != nil else { return }
            self.reset()
        }
    }
}

/// 量自己在那一行卡片坐标系里的位置（拖动排序的落点、自测的尺寸数据都靠它）
private struct IslandCardFrameReader: View {
    let onChange: (CGRect) -> Void

    var body: some View {
        GeometryReader { geometry in
            Color.clear
                .onChange(of: geometry.frame(in: .named(IslandWidgetBoard.rowSpaceName)), initial: true) { _, frame in
                    onChange(frame)
                }
                .onAppear {
                    onChange(geometry.frame(in: .named(IslandWidgetBoard.rowSpaceName)))
                }
        }
    }
}

/// 一张小组件卡片。平时没有卡片底——内容直接画在面板上，也不出名字（对标 NookX 真机实拍：鼠标停在
/// 卡片上什么都不出）。编辑模式下整张卡片可拖，显出圆角 16 的底色，下沿出名字药丸
private struct IslandWidgetCard: View {
    let context: IslandWidgetContext
    let descriptor: IslandWidgetDescriptor
    /// 此刻的外框高度（紧凑卡片、放大态、整行日历各不相同；编辑模式含多出来的那一截）
    let height: CGFloat
    let count: Int
    /// 板上左右相邻的卡片（顺序表里还夹着没显示的组件，箭头要在看得见的卡片之间走）
    let previousID: String?
    let nextID: String?
    /// 吃掉一行里剩下的宽度
    let expands: Bool
    /// 显示放大态的完整内容
    let showsExpandedContent: Bool
    let visibleIDs: [String]
    @ObservedObject var drag: IslandCardDragState

    @ObservedObject private var registry = IslandWidgetRegistry.shared
    @ObservedObject private var board = IslandBoardState.shared
    @ObservedObject private var pomodoro = PomodoroManager.shared
    @EnvironmentObject private var vm: DynamicIslandViewModel
    /// 鼠标正停在卡片上。平时只有能放大的卡片用得上它：下沿出那颗放大钮
    @State private var isHovering = false
    /// 鼠标正停在放大钮上。钮有一半骑在卡片下沿外面，那一半不在卡片的悬停形状里——
    /// 只看卡片自己的悬停，指针从卡片挪到钮的下半截时钮会当场消失、点不到。两个都记，取并集
    @State private var isExpandButtonHovered = false

    /// 最近一次量到的卡片位置（拖动结束后要拿它补记，见 shell 末尾）
    @State private var latestFrame: CGRect = .zero

    private var cardShape: RoundedRectangle {
        RoundedRectangle(cornerRadius: IslandBoardStyle.cardCornerRadius, style: .continuous)
    }

    private var isEditing: Bool {
        board.isEditing
    }

    private var isDragging: Bool {
        drag.draggingID == descriptor.id
    }

    /// 编辑模式下内容底部多留的那一截（给药丸压进来的一半留地方）
    private var bottomInset: CGFloat {
        IslandWidgetBoard.cardPadding + (isEditing ? IslandWidgetBoard.editContentBottomExtra : 0)
    }

    /// 别的卡片同排时，带放大态的组件可以放大成「紧凑 / 整行」；
    /// 被放大的那张总有「收起」。板上只有它一张时它本来就占满一行，没什么可切
    private var togglesExpansion: Bool {
        guard descriptor.makeExpandedView != nil else { return false }
        // 流光声域没在播时不给放大：放大后是上游的完整播放器，这会儿没有曲目，画出来是占位内容
        if descriptor.id == IslandWidgets.music.id, !IslandWidgets.isPlayerActive { return false }
        // 番茄钟：一轮进行中一律有这颗钮——大圆环时是「收起」，收成卡之后是「展开」。
        // 板上只有它一张时也一样：收成卡之后没有别的卡片撑着这一行，不给这颗钮就回不到大圆环
        if descriptor.id == IslandWidgets.pomodoro.id {
            return pomodoro.isActive
        }
        return count > 1 || board.expandedID == descriptor.id
    }

    var body: some View {
        let shift = drag.shift(for: descriptor.id)
        shell
            // 跟手与让位都是纯视觉位移，不改布局：拖动中各卡片量到的位置始终有效
            .offset(x: isDragging ? drag.translation : shift)
            .scaleEffect(isDragging ? 1.03 : 1)
            .zIndex(isDragging ? 1 : 0)
            // 只给「让位」加动画；被拖的那张跟手，不能有延迟
            .animation(.snappy(duration: 0.2), value: shift)
    }

    // MARK: 外壳

    /// 卡片本体 + 叠在下面的东西。修饰符串得太长类型检查器会放弃（报一个对不上的错），
    /// 所以卡片本体单独放在 `cardSurface` 里，量位置的、挂药丸的各自成一个视图
    private var shell: some View {
        cardSurface
            .overlay(cardShape.stroke(edgeStroke, lineWidth: 1))
            .overlay(alignment: .bottom) {
                pillRow
            }
            .overlay(alignment: .bottom) {
                expandButton
            }
            .animation(.easeOut(duration: 0.12), value: isHovering)
            // 编辑模式下整张卡片是拖动的抓手；平时卡片上没有手势（换位、放大之外的事都在编辑模式里做）
            .contentShape(cardShape)
            .simultaneousGesture(reorderDrag, including: isEditing ? .all : .subviews)
            .onHover { hovering in
                isHovering = hovering
            }
            .background {
                IslandCardFrameReader { frame in
                    recordLayout(frame)
                }
            }
            .onChange(of: drag.draggingID) { _, dragging in
                settleAfterDrag(dragging)
            }
    }

    /// 描边：平时没有（卡片连底色都没有）；编辑模式下亮一档，拖动中最亮
    private var edgeStroke: Color {
        Color.white.opacity(isDragging ? 0.3 : (isEditing ? 0.10 : 0))
    }

    /// 量到自己在那一行里的位置就记下：拖动排序的落点和自测的尺寸数据都靠它
    private func recordLayout(_ frame: CGRect) {
        latestFrame = frame
        drag.recordFrame(frame, of: descriptor.id)
        recordWidth(frame.width)
    }

    /// 拖动中布局可能已经变了，而各卡片量到的位置都带着位移，不能记；
    /// 结束后拿此刻量到的补记一次，不然停在原位的卡片会留着拖动前的旧位置
    private func settleAfterDrag(_ dragging: String?) {
        guard dragging == nil, latestFrame != .zero else { return }
        drag.recordFrame(latestFrame, of: descriptor.id)
    }

    /// 卡片本体：内容收在内边距里。平时没有底色（内容直接画在面板上），编辑模式才是圆角 16 的 #1C1C1C
    private var cardSurface: some View {
        content
            .padding(.top, IslandWidgetBoard.cardPadding)
            .padding(.horizontal, IslandWidgetBoard.cardPadding)
            .padding(.bottom, bottomInset)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            // 整行日历的高度默认按刘海高度自己算（那是按直接铺在主页上算的），这里告诉它卡片里实际有多少
            .environment(\.standaloneCalendarHeightOverride, height - IslandWidgetBoard.cardPadding - bottomInset)
            // 编辑模式下内容不响应点击，整张卡片都是拖动的抓手（卡片里的滚动区、滑杆会和拖动排序抢手势）；
            // 但不压暗——NookX 的编辑模式里卡片是原样亮的，压暗会让它看起来像不能用了
            .allowsHitTesting(!isEditing)
            .frame(minWidth: descriptor.width, maxWidth: expands ? .infinity : descriptor.width)
            .frame(height: height)
            .background(cardShape.fill(IslandBoardStyle.cardFill.opacity(isEditing ? 1 : 0)))
            // 内容收到卡片里；名字药丸是之后叠上去的，不受这一刀
            .clipShape(cardShape)
    }

    private func recordWidth(_ width: CGFloat) {
        #if DEBUG
        // 自测：每张卡片的实际宽度（`notch.board` 命令读，核对宽度计算）
        IslandBoardState.shared.debugBoardWidths["card:" + descriptor.id] = width
        #endif
    }

    @ViewBuilder
    private var content: some View {
        if showsExpandedContent, let makeExpandedView = descriptor.makeExpandedView {
            makeExpandedView(context)
        } else {
            descriptor.makeView(context)
        }
    }

    // MARK: 放大

    /// 平时鼠标停在能放大的卡片上，下沿正中出一颗小圆钮（放大 / 收起），圆心骑在卡片的下沿上。
    /// NookX 没有这个东西（它的组件不能放大）；iMac 原来靠名字条上的按钮放大，名字条现在只在编辑模式出，
    /// 入口挪到这儿——不出名字药丸，只有这一颗 18pt 的钮。卡片平时没有底色，钮得自己描一圈才看得见；
    /// 放在下沿上（而不是角上）是因为角上压着内容：日历的星期表头、音乐的三柱图标都在右上角
    @ViewBuilder
    private var expandButton: some View {
        #if DEBUG
        let hovering = isHovering || isExpandButtonHovered || IslandBoardState.shared.debugHoverID == descriptor.id
        #else
        let hovering = isHovering || isExpandButtonHovered
        #endif
        if !isEditing, hovering, togglesExpansion {
            IslandCircleButton(
                symbol: showsExpandedContent
                    ? "arrow.down.right.and.arrow.up.left"
                    : "arrow.up.left.and.arrow.down.right",
                diameter: 18,
                pointSize: 8,
                fill: Color.black.opacity(0.7),
                help: showsExpandedContent
                    ? (descriptor.id == IslandWidgets.pomodoro.id ? "收成一张卡片，别的小组件回来" : "收起，回到组件板")
                    : "展开占满一行"
            ) {
                toggleExpansion()
            }
            .overlay(Circle().stroke(Color.white.opacity(0.28), lineWidth: 1))
            .onHover { isExpandButtonHovered = $0 }
            // 往下挪半个钮：圆心落在卡片下沿上，上面一半只压到卡片底部的内边距
            .padding(.bottom, -9)
            .transition(.opacity.combined(with: .scale(scale: 0.6)))
        }
    }

    private func toggleExpansion() {
        withAnimation(IslandPanelMotion.resizeAnimation) {
            // 番茄钟的大圆环不是「放大查看」：收起 / 展开记在它自己那一位上，一轮结束就清
            if descriptor.id == IslandWidgets.pomodoro.id {
                board.collapsesPomodoro = board.showsPomodoroBigRing
            } else {
                board.expandedID = showsExpandedContent ? nil : descriptor.id
            }
        }
    }

    // MARK: 名字药丸

    @ViewBuilder
    private var pillRow: some View {
        if isEditing {
            IslandCardPillOverlay(onDragChanged: handleDragChanged, onDragEnded: commitReorder) {
                IslandCardPillRow(
                    descriptor: descriptor,
                    hasPrevious: previousID != nil,
                    hasNext: nextID != nil,
                    cardWidth: latestFrame.width,
                    onMovePrevious: { move(beside: previousID, side: .before) },
                    onMoveNext: { move(beside: nextID, side: .after) },
                    onRemove: removeCard,
                    onSettings: openSettings
                )
            }
        }
    }

    /// 和相邻的卡片换位。顺序表里可能夹着没显示出来的组件，按标识挪、不按下标
    private func move(beside targetID: String?, side: IslandWidgetRegistry.DropSide) {
        guard let targetID else { return }
        withAnimation(IslandPanelMotion.resizeAnimation) {
            registry.move(id: descriptor.id, beside: targetID, side: side)
        }
    }

    /// 从板上移除这张卡片。编辑模式下本来就不自动收起，移除后板子多宽都不碍事
    private func removeCard() {
        withAnimation(IslandPanelMotion.resizeAnimation) {
            registry.setEnabled(id: descriptor.id, false)
        }
    }

    /// 名字旁边的「设置」：跳到灵动岛设置里这个组件对应的那一页
    private func openSettings() {
        IslandSettingsRouter.shared.go(to: descriptor.settingsRoute)
        ModuleSettingsShortcut.open(moduleID: "notch")
    }

    // MARK: 拖动排序

    private func handleDragChanged(_ value: DragGesture.Value) {
        if drag.draggingID == nil {
            drag.begin(id: descriptor.id, orderedIDs: visibleIDs)
        }
        if drag.draggingID == descriptor.id {
            drag.update(translation: value.translation.width)
        }
    }

    /// 必须是 simultaneousGesture：根视图的滑动手势从 0 点位移就开始，普通 gesture 会被
    /// 它压过去，卡片永远收不到拖动
    private var reorderDrag: some Gesture {
        DragGesture(minimumDistance: 4)
            .onChanged { value in
                handleDragChanged(value)
            }
            .onEnded { _ in commitReorder() }
    }

    /// 松手后把卡片挪到它停下的位置：落在右边第几张卡片之前，或者最后
    private func commitReorder() {
        guard let drop = drag.destination(), drop.draggedID == descriptor.id else {
            drag.reset()
            return
        }
        let others = drop.orderedIDs.filter { $0 != descriptor.id }
        withAnimation(IslandPanelMotion.resizeAnimation) {
            drag.reset()
            if drop.index < others.count {
                registry.move(id: descriptor.id, beside: others[drop.index], side: .before)
            } else if let last = others.last {
                registry.move(id: descriptor.id, beside: last, side: .after)
            }
        }
    }
}

private extension IslandCardPillOverlay {
    /// 这一行往下挪半个身高，圆心正好落在卡片下沿上
    static var cardEdgeDrop: CGFloat { -IslandCardPillRow.height / 2 }
}

/// 把名字药丸那一行挂到卡片下沿（只在编辑模式出现）：平时就是拖这一条换位。
/// 这一行圆心落在卡片的下沿上（对标 NookX）：上面一半压在卡片里，下面一半露在卡片外面
private struct IslandCardPillOverlay<Content: View>: View {
    /// 拖动排序：手指挪了 / 松手了。手势在这里现搭——把手势当属性存起来再交给 `simultaneousGesture`，
    /// 这一版工具链的类型检查过不去
    let onDragChanged: (DragGesture.Value) -> Void
    let onDragEnded: () -> Void
    private let makeContent: () -> Content

    init(onDragChanged: @escaping (DragGesture.Value) -> Void, onDragEnded: @escaping () -> Void,
         @ViewBuilder content: @escaping () -> Content) {
        self.onDragChanged = onDragChanged
        self.onDragEnded = onDragEnded
        makeContent = content
    }

    var body: some View {
        makeContent()
            .simultaneousGesture(
                DragGesture(minimumDistance: 4)
                    .onChanged { onDragChanged($0) }
                    .onEnded { _ in onDragEnded() }
            )
            .contentShape(Rectangle())
            .padding(.bottom, Self.cardEdgeDrop)
            .transition(.opacity.combined(with: .move(edge: .bottom)))
    }
}

/// 卡片下沿的一行：‹ 名字药丸 › ⊖（对标 NookX 真机实拍），最左边的卡片的 ‹ 是置灰的。
/// iMac 自己多一颗「设置」（≡），排在 ⊖ 后面。药丸高 26、底 #2A2A2A。
/// 整行不许比卡片宽：放不下时先省掉药丸里的字（只留图标），再收紧间距，最后把圆钮缩到 14
private struct IslandCardPillRow: View {
    let descriptor: IslandWidgetDescriptor
    let hasPrevious: Bool
    let hasNext: Bool
    /// 卡片此刻有多宽（没量到之前是 0，按放得下算）
    let cardWidth: CGFloat
    let onMovePrevious: () -> Void
    let onMoveNext: () -> Void
    let onRemove: () -> Void
    let onSettings: () -> Void

    /// 这一行的高（就是药丸的高）；里头的图标占 11 宽，左右内边距各 8，图标和字之间 4
    static let height: CGFloat = IslandWidgetBoard.editPillHeight
    private static let pillIconWidth: CGFloat = 11
    private static let pillTextGap: CGFloat = 4

    /// 这一行怎么排
    private struct Metrics {
        /// 小圆钮的直径
        var button: CGFloat
        /// 圆钮和药丸之间的间距
        var gap: CGFloat
        /// 药丸里带不带字
        var showsTitle: Bool
    }

    /// 圆钮一共几颗：‹ › ⊖ ≡
    private static let buttonCount = 4

    private var metrics: Metrics {
        let titleWidth = (descriptor.title as NSString)
            .size(withAttributes: [.font: NSFont.systemFont(ofSize: 11, weight: .medium)])
            .width.rounded(.up)
        let pillWithTitle = 8 + Self.pillIconWidth + Self.pillTextGap + titleWidth + 8
        let pillIconOnly = 8 + Self.pillIconWidth + 8
        func fits(button: CGFloat, gap: CGFloat, pill: CGFloat) -> Bool {
            button * CGFloat(Self.buttonCount) + gap * CGFloat(Self.buttonCount - 1) + pill <= cardWidth
        }
        guard cardWidth > 0 else { return Metrics(button: 16, gap: 6, showsTitle: true) }
        if fits(button: 16, gap: 6, pill: pillWithTitle) { return Metrics(button: 16, gap: 6, showsTitle: true) }
        if fits(button: 16, gap: 6, pill: pillIconOnly) { return Metrics(button: 16, gap: 6, showsTitle: false) }
        if fits(button: 16, gap: 3, pill: pillIconOnly) { return Metrics(button: 16, gap: 3, showsTitle: false) }
        if fits(button: 14, gap: 3, pill: pillIconOnly) { return Metrics(button: 14, gap: 3, showsTitle: false) }
        if fits(button: 12, gap: 2, pill: pillIconOnly) { return Metrics(button: 12, gap: 2, showsTitle: false) }
        // 到这一步只有比镜子（110）还窄的卡片才会来；再窄就只好伸出去了
        return Metrics(button: 12, gap: 2, showsTitle: false)
    }

    var body: some View {
        let metrics = metrics
        HStack(spacing: metrics.gap) {
            circleButton("chevron.left", size: metrics.button, disabled: !hasPrevious, help: "和前一张换位") {
                onMovePrevious()
            }
            namePill(showsTitle: metrics.showsTitle)
            circleButton("chevron.right", size: metrics.button, disabled: !hasNext, help: "和后一张换位") {
                onMoveNext()
            }
            circleButton("minus", size: metrics.button, help: "从主页移除") {
                onRemove()
            }
            circleButton("line.3.horizontal", size: metrics.button, help: "「\(descriptor.title)」的设置") {
                onSettings()
            }
        }
    }

    private func circleButton(_ symbol: String, size: CGFloat, disabled: Bool = false,
                              help: String, action: @escaping () -> Void) -> some View {
        IslandCircleButton(symbol: symbol, diameter: size, pointSize: size < 16 ? 7 : 8,
                           disabled: disabled, help: help, action: action)
    }

    /// 名字药丸：组件图标 + 名字，高 26、圆角 13、底色 #2A2A2A；窄卡片上只留图标。
    /// 整条都是拖动的抓手，所以药丸本身不做按钮（按钮按下会抢走拖动手势）
    private func namePill(showsTitle: Bool) -> some View {
        HStack(spacing: Self.pillTextGap) {
            Image(systemName: descriptor.symbolName)
                .font(.system(size: 9, weight: .semibold))
                .frame(width: Self.pillIconWidth)
            if showsTitle {
                Text(descriptor.title)
                    .font(.system(size: 11, weight: .medium))
                    .lineLimit(1)
                    .fixedSize()
            }
        }
        .foregroundStyle(.white)
        .padding(.horizontal, 8)
        .frame(height: Self.height)
        .background(Capsule().fill(IslandBoardStyle.pillFill))
        .contentShape(Capsule())
        .help(descriptor.title)
    }
}
