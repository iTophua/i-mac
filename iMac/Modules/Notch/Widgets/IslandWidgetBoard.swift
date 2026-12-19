import Defaults
import SwiftUI

/// 灵动岛主页的小组件板（对标 NookX）：一排卡片，每张卡片底部有名字药丸；
/// 编辑模式下卡片可拖动排序、可移除，底部出现「添加组件」栏。改动即时保存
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
    @Default(.showStandardMediaControls) private var showStandardMediaControls
    @Default(.autoHideInactiveNotchMediaPlayer) private var autoHideInactiveNotchMediaPlayer
    @Default(.showCalendar) private var showCalendar
    @Default(.showCalendarBesideMusicPlayer) private var showCalendarBesideMusicPlayer
    @Default(.enableNotes) private var enableNotes
    @Default(.enableTimerFeature) private var enableTimerFeature
    @EnvironmentObject private var vm: DynamicIslandViewModel
    @StateObject private var drag = IslandCardDragState()
    @State private var presentedToken: UUID?

    // MARK: 尺寸

    /// 卡片外壳比裸内容多占的高度：上内边距 8 + 底部名字一条 24
    static let extraHeight: CGFloat = 32
    /// 编辑模式底部「添加组件」栏连间距的高度
    static let editBarHeight: CGFloat = 28
    /// 卡片之间的间距
    static let spacing: CGFloat = 10
    /// 卡片位置所在的坐标系（每块屏的组件板各有一个同名坐标系，互不相干）
    static let rowSpaceName = "IslandWidgetBoard.row"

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

    /// 页眉加上主页上下内边距。上游 200pt 的主页减去它就是内容区
    private static let homeChromeHeight: CGFloat = 48
    /// 上游主页的内容区高度（200 − 页眉 32 − 内边距 16）：播放器和整行的日历都是按它排的
    static let standardContentHeight: CGFloat = 152

    /// 此刻主页是不是小组件板。条件：非极简；板上有卡片（或正在编辑）；并且不是
    /// 「板上只剩播放器、上游在这种设置下本来用歌词侧栏」——那种情况沿用上游的布局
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

    /// 上游的另一种主页布局：播放器在左、歌词侧栏在右（歌词开着且日历不并排时）
    private static var usesSideLyricsLayout: Bool {
        IslandWidgets.isMusicShown && Defaults[.enableLyrics]
            && !(Defaults[.showCalendar] && Defaults[.showCalendarBesideMusicPlayer])
    }

    /// 此刻排在板上的卡片：可显示的组件，放大查看时只剩被放大的那张
    @MainActor
    static var cards: [IslandWidgetDescriptor] {
        let visible = IslandWidgetRegistry.shared.visible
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

    /// 一排里吃掉剩余宽度的是哪张：先轮到播放器这种自己会抢的；都没有时轮到第一张
    /// 内容能跟着变宽的（日历）；再没有就谁也不撑满，整排居中
    @MainActor
    static var expandingCardID: String? {
        cards.first(where: \.fillsRemainingWidth)?.id
            ?? cards.first(where: \.prefersFullWidth)?.id
    }

    /// 这张卡片此刻显示的是不是放大态的完整内容：用户点名字放大的，或者板上只有它
    /// 一张（整行本来就是它的，和上游「主页没有播放器就把整行留给日历」一致）
    @MainActor
    static func showsExpandedContent(_ descriptor: IslandWidgetDescriptor,
                                     among cards: [IslandWidgetDescriptor]) -> Bool {
        guard descriptor.makeExpandedView != nil else { return false }
        return IslandBoardState.shared.expandedID == descriptor.id
            || (cards.count == 1 && cards.first?.id == descriptor.id)
    }

    /// 卡片的内容高度：一排里最高的那张。整行铺满的日历显示的是完整版，按主页的
    /// 整个内容区排（紧凑版才是 120）
    @MainActor
    static var contentHeight: CGFloat {
        let heights = cards.map { $0.id == IslandWidgets.calendar.id && calendarIsFullWidth ? standardContentHeight : $0.contentHeight }
        return heights.max() ?? 120
    }

    /// 展开的主页需要的高度。`allowsFullMonth` 为 false（收起态的内容框）时不算
    /// 月视图的高度——收起态没有东西需要那么高，同上游 #956
    @MainActor
    static func notchHeight(allowsFullMonth: Bool) -> CGFloat {
        var height = homeChromeHeight + extraHeight + contentHeight
        if allowsFullMonth, calendarIsFullWidth, Defaults[.showCalendarDatePicker] {
            // 整行的日历在月视图下要显示六周（上游的数），卡片外壳照加
            height = max(height, Defaults[.calendarViewMode].notchHeight + extraHeight)
        }
        if IslandBoardState.shared.isEditing {
            height += editBarHeight
        }
        return height
    }

    /// 刘海至少要多宽才放得下这一排卡片；0 表示不用加宽
    @MainActor
    static var requiredNotchWidth: CGFloat {
        guard isActive, !calendarIsFullWidth, !cards.isEmpty else { return 0 }
        let width = cards.reduce(0) { $0 + $1.width }
        return width + spacing * CGFloat(cards.count - 1) + horizontalInsets
    }

    #if DEBUG
    /// 自测用：板子的布局数据（`notch.board` 命令写出来，核对尺寸计算和 `horizontalInsets`）。
    /// 窗口列表里带上类名：刘海窗口和「灵动岛形态」窗口的内边距不一样，要分开对
    @MainActor
    static var debugDescription: String {
        let ids = cards.map(\.id).joined(separator: ",")
        let cardsWidth = cards.reduce(0) { $0 + $1.width } + spacing * CGFloat(max(cards.count - 1, 0))
        let widths = IslandBoardState.shared.debugBoardWidths
            .sorted { $0.key < $1.key }
            .map { "\($0.key)=\(Int($0.value))" }
            .joined(separator: " ")
        let windows = NSApp.windows
            .filter { $0.isVisible && $0.frame.width > 300 }
            .map { "\(type(of: $0)) \(Int($0.frame.width))x\(Int($0.frame.height)) @\(Int($0.frame.minX)),\(Int($0.frame.minY))" }
            .joined(separator: " | ")
        return "cards=[\(ids)] cardsWidth=\(cardsWidth) requiredNotchWidth=\(requiredNotchWidth) "
            + "notchHeight=\(notchHeight(allowsFullMonth: true)) openNotchSize=\(openNotchSize) "
            + "fullCalendar=\(calendarIsFullWidth) measured{\(widths)} windows{\(windows)}"
    }
    #endif

    // MARK: 视图

    var body: some View {
        let cards = Self.cards
        let expandingCardID = Self.expandingCardID
        let visibleIDs = cards.map(\.id)
        VStack(spacing: 8) {
            HStack(alignment: .top, spacing: Self.spacing) {
                ForEach(Array(cards.enumerated()), id: \.element.id) { index, descriptor in
                    IslandWidgetCard(
                        context: context,
                        descriptor: descriptor,
                        count: cards.count,
                        previousID: index > 0 ? cards[index - 1].id : nil,
                        nextID: index + 1 < cards.count ? cards[index + 1].id : nil,
                        expands: descriptor.id == expandingCardID,
                        showsExpandedContent: Self.showsExpandedContent(descriptor, among: cards),
                        visibleIDs: visibleIDs,
                        drag: drag
                    )
                }
                if cards.isEmpty {
                    emptyState
                }
            }
            // 谁都不撑满时整排居中，两边不留出一大块空
            .frame(maxWidth: .infinity, maxHeight: .infinity,
                   alignment: expandingCardID == nil ? .center : .top)
            .coordinateSpace(name: Self.rowSpaceName)
            .background {
                GeometryReader { geometry in
                    Color.clear
                        .onChange(of: geometry.frame(in: .named(Self.rowSpaceName)), initial: true) { _, frame in
                            drag.rowFrame = frame
                        }
                        .onAppear { recordWidth(geometry.size.width) }
                        .onChange(of: geometry.size.width) { _, width in recordWidth(width) }
                }
            }

            if board.isEditing {
                addBar
            }
        }
        .animation(.snappy(duration: 0.25), value: registry.order)
        .animation(.snappy(duration: 0.25), value: board.expandedID)
        .animation(.easeOut(duration: 0.15), value: board.isEditing)
        .onAppear {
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

    private func recordWidth(_ width: CGFloat) {
        #if DEBUG
        IslandBoardState.shared.debugBoardWidths[vm.screen ?? "main"] = width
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

    /// 编辑模式底部的一栏：还没加进来的组件，点一下添加。此刻没有内容可显示的
    /// 那些置灰，悬停说明原因——不然点了没反应
    private var addBar: some View {
        HStack(spacing: 6) {
            Text("添加组件")
                .font(.system(size: 10, weight: .semibold))
                .foregroundStyle(.white.opacity(0.5))
            let candidates = registry.descriptors.filter { !$0.isEnabled(in: registry) }
            if candidates.isEmpty {
                Text("能加的都加了")
                    .font(.system(size: 10))
                    .foregroundStyle(.white.opacity(0.35))
            }
            ForEach(candidates) { descriptor in
                let available = descriptor.isAvailable()
                Button {
                    withAnimation(.snappy(duration: 0.25)) {
                        registry.setEnabled(id: descriptor.id, true)
                    }
                } label: {
                    Label(descriptor.title, systemImage: descriptor.symbolName)
                        .font(.system(size: 10, weight: .medium))
                        .foregroundStyle(.white.opacity(available ? 0.75 : 0.3))
                        .padding(.horizontal, 8)
                        .padding(.vertical, 3)
                        .background(Color.white.opacity(available ? 0.10 : 0.04), in: Capsule())
                }
                .buttonStyle(.plain)
                .disabled(!available)
                .help(available ? "添加「\(descriptor.title)」" : descriptor.unavailableHint)
            }
            Spacer(minLength: 0)
            Text("拖动卡片或点箭头调整顺序 · 自动保存")
                .font(.system(size: 9))
                .foregroundStyle(.white.opacity(0.35))
        }
        .frame(height: 20)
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

/// 一张小组件卡片：内容 + 底部一条名字药丸。
/// 平时拖名字药丸即可换位；编辑模式下整张卡片可拖，左上角出现移除按钮
private struct IslandWidgetCard: View {
    let context: IslandWidgetContext
    let descriptor: IslandWidgetDescriptor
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
    @EnvironmentObject private var vm: DynamicIslandViewModel
    /// 鼠标正停在卡片上
    @State private var isHovering = false
    /// 最近一次量到的卡片位置（拖动结束后要拿它补记，见 shell 末尾）
    @State private var latestFrame: CGRect = .zero

    private static let cornerRadius: CGFloat = 14

    private var cardShape: RoundedRectangle {
        RoundedRectangle(cornerRadius: Self.cornerRadius, style: .continuous)
    }

    private var isEditing: Bool {
        board.isEditing
    }

    private var isDragging: Bool {
        drag.draggingID == descriptor.id
    }

    /// 别的卡片同排时，带放大态的组件点名字可以在「紧凑 / 整行」之间切换；
    /// 被放大的那张总有「收起」。板上只有它一张时它本来就占满一行，没什么可切
    private var togglesExpansion: Bool {
        guard descriptor.makeExpandedView != nil else { return false }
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

    private var shell: some View {
        VStack(spacing: 0) {
            // 内容按卡片量出来的可用尺寸排，而不是让内容的最小宽度反过来撑开卡片：
            // 播放器自己排下来有三百多点放不下的最小宽度，撑开卡片会挤到旁边的卡片。
            // 各卡片声明的宽度已经留够了（`IslandWidgets.music.width`），这里只是兜底
            GeometryReader { geometry in
                content
                    .padding(.horizontal, 8)
                    .padding(.top, 8)
                    .frame(width: geometry.size.width, height: geometry.size.height, alignment: .topLeading)
                    // 整行日历的高度默认按刘海高度自己算（那是按直接铺在主页上算的），这里告诉它卡片里实际有多少
                    .environment(\.standaloneCalendarHeightOverride, geometry.size.height - 8)
                    // 编辑模式下内容不响应点击，整张卡片都是拖动的抓手
                    .allowsHitTesting(!isEditing)
                    .opacity(isEditing ? 0.55 : 1)
            }
            nameLabel
        }
        .frame(minWidth: descriptor.width, maxWidth: expands ? .infinity : descriptor.width)
        .frame(maxHeight: .infinity, alignment: .top)
        .background(cardShape.fill(Color.white.opacity(isEditing ? 0.035 : 0.055)))
        .overlay(cardShape.stroke(Color.white.opacity(isDragging ? 0.28 : 0.07), lineWidth: 1))
        .overlay(alignment: .topLeading) {
            if isEditing {
                removeBadge
            }
        }
        .overlay(alignment: .bottomLeading) {
            // 能放大 / 收起的卡片，悬停时名字左端出现展开按钮（和右端的「移除」对称）
            if !isEditing, isHovering, togglesExpansion {
                circleButton(
                    showsExpandedContent ? "arrow.down.right.and.arrow.up.left" : "arrow.up.left.and.arrow.down.right",
                    help: showsExpandedContent ? "收起，回到组件板" : "展开占满一行"
                ) {
                    withAnimation(.snappy(duration: 0.25)) {
                        board.expandedID = showsExpandedContent ? nil : descriptor.id
                    }
                }
                .padding(.leading, 4)
                .padding(.bottom, 3)
                .transition(.opacity.combined(with: .scale(scale: 0.6)))
            }
        }
        .overlay(alignment: .bottomTrailing) {
            // 平时鼠标停在卡片上，名字那一条的右端出现「移除」（对标 NookX 的悬停小圆按钮）。
            // 贴着卡片右缘放，不挤动名字药丸
            if !isEditing, isHovering {
                circleButton("xmark", help: "从主页移除") {
                    removeCard()
                }
                .padding(.trailing, 4)
                .padding(.bottom, 3)
                .transition(.opacity.combined(with: .scale(scale: 0.6)))
            }
        }
        .animation(.easeOut(duration: 0.12), value: isHovering)
        .contentShape(cardShape)
        // 编辑模式下整张卡片是拖动的抓手；平时只让子视图自己的手势生效（名字那一条能拖）
        .simultaneousGesture(reorderDrag, including: isEditing ? .all : .subviews)
        .onHover { isHovering = $0 }
        .background {
            GeometryReader { geometry in
                Color.clear
                    .onChange(of: geometry.frame(in: .named(IslandWidgetBoard.rowSpaceName)), initial: true) { _, frame in
                        latestFrame = frame
                        drag.recordFrame(frame, of: descriptor.id)
                        recordWidth(frame.width)
                    }
            }
        }
        .onChange(of: drag.draggingID) { _, dragging in
            // 拖动中布局可能已经变了，而各卡片量到的位置都带着位移，不能记；
            // 结束后拿此刻量到的补记一次，不然停在原位的卡片会留着拖动前的旧位置
            if dragging == nil, latestFrame != .zero {
                drag.recordFrame(latestFrame, of: descriptor.id)
            }
        }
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

    /// 底部一条 24pt：名字药丸居中，编辑模式下两侧出现「左移 / 右移」
    private var nameLabel: some View {
        HStack(spacing: 4) {
            if isEditing {
                circleButton("chevron.left", help: "左移", disabled: previousID == nil) {
                    if let previousID {
                        withAnimation(.snappy(duration: 0.25)) {
                            registry.move(id: descriptor.id, beside: previousID, side: .before)
                        }
                    }
                }
            }
            namePill
            if isEditing {
                circleButton("chevron.right", help: "右移", disabled: nextID == nil) {
                    if let nextID {
                        withAnimation(.snappy(duration: 0.25)) {
                            registry.move(id: descriptor.id, beside: nextID, side: .after)
                        }
                    }
                }
            }
        }
        .frame(height: 24)
        .frame(maxWidth: .infinity)
        .contentShape(Rectangle())
        // 平时就是靠拖这条名字换位
        .simultaneousGesture(reorderDrag)
    }

    /// 名字药丸：图标 + 名字。能放大 / 收起的卡片名字后面带一个小箭头示意；
    /// 整条都是拖动的抓手，所以药丸本身不做按钮（按钮按下会抢走拖动手势）
    private var namePill: some View {
        HStack(spacing: 4) {
            Image(systemName: descriptor.symbolName)
                .font(.system(size: 9, weight: .semibold))
            Text(descriptor.title)
                .font(.system(size: 10, weight: .medium))
                .lineLimit(1)
                .fixedSize()
            if togglesExpansion {
                Image(systemName: showsExpandedContent ? "chevron.down" : "chevron.right")
                    .font(.system(size: 7, weight: .bold))
                    .foregroundStyle(.white.opacity(0.45))
            }
        }
        .foregroundStyle(.white.opacity(isEditing ? 0.8 : 0.55))
        .padding(.horizontal, 8)
        .padding(.vertical, 3)
        .background(Color.white.opacity(isEditing ? 0.14 : 0.10), in: Capsule())
    }

    /// 从板上移除这张卡片。刘海的宽度是卡片撑出来的，移除后可能变窄，指针就落在岛外了：
    /// 先短暂拦住自动收起，等窗口收完再复查悬停（编辑模式下本来就不自动收起）
    private func removeCard() {
        withAnimation(.snappy(duration: 0.25)) {
            registry.setEnabled(id: descriptor.id, false)
        }
        guard !isEditing else { return }
        IslandBoardState.shared.suppressAutoClose(for: 0.8)
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.85) {
            vm.shouldRecheckHover.toggle()
        }
    }

    /// 编辑模式：卡片左上角的移除按钮，压在角上
    private var removeBadge: some View {
        Button {
            removeCard()
        } label: {
            Image(systemName: "minus")
                .font(.system(size: 9, weight: .bold))
                .foregroundStyle(.white)
                .frame(width: 18, height: 18)
                .background(Circle().fill(Color.black.opacity(0.8)))
                .overlay(Circle().stroke(Color.white.opacity(0.5), lineWidth: 1))
        }
        .buttonStyle(.plain)
        .offset(x: -6, y: -6)
        .help("移除")
    }

    private func circleButton(_ symbol: String, help: String, disabled: Bool = false,
                              action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 8, weight: .bold))
                .foregroundStyle(.white.opacity(disabled ? 0.25 : 0.8))
                .frame(width: 18, height: 18)
                .background(Color.white.opacity(disabled ? 0.05 : 0.14), in: Circle())
        }
        .buttonStyle(.plain)
        .disabled(disabled)
        .help(help)
    }

    // MARK: 拖动排序

    /// 必须是 simultaneousGesture：根视图的滑动手势从 0 点位移就开始，普通 gesture 会被
    /// 它压过去，卡片永远收不到拖动
    private var reorderDrag: some Gesture {
        DragGesture(minimumDistance: 4)
            .onChanged { value in
                if drag.draggingID == nil {
                    drag.begin(id: descriptor.id, orderedIDs: visibleIDs)
                }
                if drag.draggingID == descriptor.id {
                    drag.update(translation: value.translation.width)
                }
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
        withAnimation(.snappy(duration: 0.25)) {
            drag.reset()
            if drop.index < others.count {
                registry.move(id: descriptor.id, beside: others[drop.index], side: .before)
            } else if let last = others.last {
                registry.move(id: descriptor.id, beside: last, side: .after)
            }
        }
    }
}
