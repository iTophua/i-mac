import CoreTransferable
import Defaults
import SwiftUI
import UniformTypeIdentifiers

// MARK: - 展开态组件

/// 设置里各组件叫什么、什么颜色、还能按什么词搜到——叫法对着 NookX。
/// 主页「展开态组件」的行和左栏的搜索条目共用这一份，两边的字不会走样。
/// 只管设置这一处：岛上的组件板和「添加组件」栏还读 `IslandWidgetDescriptor.title`，不去动它
enum IslandWidgetEntry: CaseIterable, Identifiable {
    case music, calendar, weather, notes, timer, pomodoro, todo, shortcuts, systemPanel, photo, flowLyrics, mirror

    /// 组件的 id（就是 `IslandWidgetDescriptor.id`）
    var id: String {
        switch self {
        case .music: "music"
        case .calendar: "calendar"
        case .weather: "weather"
        case .notes: "notes"
        case .timer: "timer"
        case .pomodoro: "pomodoro"
        case .todo: "todo"
        case .shortcuts: "shortcuts"
        case .systemPanel: "systemPanel"
        case .photo: "photo"
        case .flowLyrics: "flowLyrics"
        case .mirror: "mirror"
        }
    }

    /// 设置里的名字，也是搜索条目的标题（行上的字一字不差）
    var title: String {
        switch self {
        case .music: "流光声域"
        case .calendar: "日历天气"
        case .weather: "天气"
        case .notes: "临时笔记"
        case .timer: "计时器"
        case .pomodoro: "番茄钟"
        case .todo: "待办"
        case .shortcuts: "快捷指令"
        case .systemPanel: "系统面板"
        case .photo: "照片"
        case .flowLyrics: "流光歌词"
        case .mirror: "镜子"
        }
    }

    /// 磁贴的颜色：对着 NookX 里同名组件的图标色，从 IslandTile 的色板里挑最接近的一枚。
    /// 「天气」NookX 没有单独的（并在日历里），取一枚和其余都不撞的浅蓝
    var tint: IslandTile.Tint {
        switch self {
        case .music: .magenta
        case .calendar: .blue
        case .weather: .sky
        case .notes: .bronze
        case .timer: .amber
        case .pomodoro: .tomato
        case .todo: .amber
        case .shortcuts: .indigo
        case .systemPanel: .green
        case .photo: .pink
        case .flowLyrics: .lavender
        case .mirror: .teal
        }
    }

    /// 这一段自己的搜索条目落在左卡的标题行上（「岛内」两个字真实存在）：高亮靠标题找行，
    /// 那一行挂着同一个词。搜「小组件」「组件」靠它到这一段
    static let sectionTitle = "岛内"

    /// 左栏搜索里的条目，都落在主页：先是这一段自己的那一条，再是各组件
    static var searchEntries: [IslandSearchEntry] {
        [IslandSearchEntry(owner: .dashboard, title: sectionTitle, keywords: ["小组件", "组件", "展开态", "岛内"])]
            + allCases.map { IslandSearchEntry(owner: .dashboard, title: $0.title, keywords: $0.keywords) }
    }

    /// 这一段里能被搜索定位的标题（各组件 + 「岛内」）：搜索落到其中任何一个，主页都得先把预览切到展开态
    static let searchableTitles: Set<String> = Set(searchEntries.map(\.title))

    /// 只放各自的专属词。「组件 / 小组件 / 展开态」这种泛词在这一段自己的条目上——
    /// 各组件条目都带的话，查一次一起冒出来，把别的真结果挤出前 12
    private var keywords: [String] {
        switch self {
        case .music: ["音乐", "歌词", "播放器"]
        case .calendar: ["日历", "日程"]
        case .weather: ["温度", "天气"]
        case .notes: ["便签", "笔记"]
        case .timer: ["计时器", "倒计时"]
        case .pomodoro: ["专注", "休息", "focus", "循环"]
        case .todo: ["清单", "任务", "todo", "checklist", "今天"]
        case .shortcuts: ["shortcut", "自动化", "运行", "快捷指令"]
        case .systemPanel: ["CPU", "内存", "磁盘", "存储", "监控", "system", "读数"]
        case .photo: ["照片", "图片", "相册", "轮播", "photo"]
        case .flowLyrics: ["歌词", "lyric", "lyrics", "逐句", "滚动"]
        case .mirror: ["摄像头", "镜像"]
        }
    }
}

private extension IslandWidgetDescriptor {
    /// 这个组件在设置里对应的那一条；注册表里以后多出来的别的是 nil（名字照 `title`、颜色用灰的）
    var settingsEntry: IslandWidgetEntry? { IslandWidgetEntry.allCases.first { $0.id == id } }
    var settingsTitle: String { settingsEntry?.title ?? title }
    var settingsTint: IslandTile.Tint { settingsEntry?.tint ?? .steel }
}

/// 预览在「展开态」时预览下面那一段，对着 NookX 的「展开态组件」：标题后面跟着岛上组件的小页签，
/// 下面并排两张卡——左边「岛内」竖排药丸（拖着排序，右侧的半圆开关移出），右边「未加入」流式药丸（点一下加入）。
///
/// 这一段的尺寸都是对着 NookX 的 2 倍截图（`settings-expanded-crop.png`）和辅助功能树
/// （`now-dashboard.tree.txt`）量的，逐项写在用到的地方。NookX 截图是浅色的，深色下的颜色另定
struct IslandExpandedWidgetsSection: View {
    @ObservedObject private var widgets = IslandWidgetRegistry.shared
    // 带开关的两个组件（日历、镜子）开没开存在它们自己的键里，注册表不会为它们的改动发通知。
    // 这里自己看着这两个键：段落的「重置」或别处改了之后，岛内 / 未加入两边的行才换得过去
    @Default(.showCalendar) private var showCalendar
    @Default(.showMirror) private var showMirror
    // 「此刻有没有内容可显示」会读到的对象和开关（和岛上的组件板 IslandWidgetBoard 看的是同一份）：
    // 摄像头插拔、设置里改了这几个开关，「流光声域」「镜子」的置灰要跟着变；曲目来了走了只影响
    //「日历天气」的置灰（流光声域没在播时也显示提示，算可显示）。这些都不归注册表管，得自己看着
    @ObservedObject private var musicManager = MusicManager.shared
    @ObservedObject private var webcamManager = WebcamManager.shared
    @Default(.showStandardMediaControls) private var showStandardMediaControls
    @Default(.showCalendarBesideMusicPlayer) private var showCalendarBesideMusicPlayer
    @Default(.enableNotes) private var enableNotes
    @Default(.enableTimerFeature) private var enableTimerFeature
    /// 小页签里正在看的那一个
    @Binding var selectedID: String?
    let reset: IslandReset
    /// 拖着一行停到哪一行上了（那一行描一圈蓝边）
    @State private var dropTargetID: String?
    /// 正在拖的是哪一行：它自己的原位不算落点
    @State private var draggingID: String?
    /// 点了页签：岛内对应的那一行闪一下
    @State private var flash: RowFlash?

    private struct RowFlash: Equatable {
        let id: String
        let token: UUID
    }

    /// 组件此刻开没开：带开关的那两个读上面自己看着的键，其余问注册表
    private func isEnabled(_ descriptor: IslandWidgetDescriptor) -> Bool {
        switch descriptor.settingsEntry {
        case .calendar: showCalendar
        case .mirror: showMirror
        default: descriptor.isEnabled(in: widgets)
        }
    }

    /// 岛上的组件（打开了的），按顺序
    private var inIsland: [IslandWidgetDescriptor] {
        widgets.order.compactMap { widgets.descriptor(id: $0) }.filter { isEnabled($0) }
    }

    /// 没加入的：顺序表里靠前的还在前面（刚移出的那一个不会跳到最后），其余按注册顺序
    private var notJoined: [IslandWidgetDescriptor] {
        widgets.order.compactMap { widgets.descriptor(id: $0) }.filter { !isEnabled($0) }
    }

    /// 正在看的那一个；它已经不在岛上（或者还没点过页签）时看第一个
    private var watchedID: String? {
        if let selectedID, inIsland.contains(where: { $0.id == selectedID }) { return selectedID }
        return inIsland.first?.id
    }

    var body: some View {
        let joined = inIsland
        let outside = notJoined
        // 此刻各组件有没有内容可显示。会读到的对象和开关是这一段自己看着的（见上），变了就在这里重算一遍
        // 再交给各行——行自己不看着它们
        let available = Dictionary((joined + outside).map { ($0.id, $0.isAvailable()) }, uniquingKeysWith: { first, _ in first })
        ScrollViewReader { proxy in
            IslandSection("展开态组件", icon: "square.grid.2x2", reset: reset, unwrapped: true, accessory: {
                headerAccessory(joined)
            }) {
                HStack(alignment: .top, spacing: 8) {
                    IslandInIslandCard(
                        items: joined,
                        available: available,
                        dropTargetID: $dropTargetID,
                        draggingID: $draggingID,
                        flashID: flash?.id,
                        move: { id, target, side in move(id, beside: target, side: side) },
                        drop: { dragged, target in drop(dragged, onto: target) },
                        remove: { id in
                            withAnimation(.snappy(duration: 0.25)) { widgets.setEnabled(id: id, false) }
                        }
                    )
                    IslandNotJoinedCard(items: outside, available: available) { id in
                        withAnimation(.snappy(duration: 0.25)) { widgets.setEnabled(id: id, true) }
                    }
                }
            }
            // 点了页签：把那一行滚到眼前（窗口矮、内容往下滚了的时候才用得上）
            .onChange(of: flash?.token) { _, _ in
                guard let flash else { return }
                withAnimation(.smooth(duration: 0.3)) { proxy.scrollTo(flash.id, anchor: .center) }
            }
        }
    }

    /// 标题后面、占满到「重置」之前的一段：小页签靠左，提示靠右。
    /// 页签是一枚 24 高的胶囊，里面每个组件一格 20×20 的点击范围、一枚 13 的磁贴，格之间留 6，离胶囊两头各 10
    /// （3 个组件时正好是 NookX 辅助功能树里的 71×24）
    private func headerAccessory(_ joined: [IslandWidgetDescriptor]) -> some View {
        HStack(spacing: 0) {
            if !joined.isEmpty {
                HStack(spacing: -1) {
                    ForEach(joined) { descriptor in
                        IslandWidgetChip(descriptor: descriptor, selected: descriptor.id == watchedID) {
                            watch(descriptor)
                        }
                    }
                }
                .padding(.horizontal, 6.5)
                .padding(.vertical, 2)
                .background(Capsule().fill(IslandTheme.Palette.card))
                .overlay {
                    Capsule().strokeBorder(IslandTheme.Palette.dotted, lineWidth: 1)
                }
                .accessibilityIdentifier("island.widgets.chips")
                // 离标题 10（外面的 HStack 自己带了 5）
                .padding(.leading, 5)
            }
            Spacer(minLength: 12)
            Text("点击标签加入或移出，拖动排序")
                .font(IslandTheme.Typography.subtitle)
                .foregroundStyle(IslandTheme.Palette.secondaryText)
                .lineLimit(1)
        }
    }

    /// 点页签：换成看这一个，岛内对应的那一行滚到眼前闪一下
    private func watch(_ descriptor: IslandWidgetDescriptor) {
        withAnimation(.easeOut(duration: 0.12)) { selectedID = descriptor.id }
        let token = UUID()
        flash = RowFlash(id: descriptor.id, token: token)
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.2) {
            // 这中间又点了别的页签：这一行交给那一次去灭
            if flash?.token == token { flash = nil }
        }
    }

    /// 上移 / 下移：挪到 `target` 的前面 / 后面
    private func move(_ id: String, beside target: String, side: IslandWidgetRegistry.DropSide) {
        withAnimation(.snappy(duration: 0.25)) { widgets.move(id: id, beside: target, side: side) }
    }

    /// 拖动排序：从后往前拖的放到目标的前面，从前往后拖的放到后面
    private func drop(_ dragged: String, onto target: String) {
        draggingID = nil
        guard dragged != target,
              let from = widgets.order.firstIndex(of: dragged),
              let to = widgets.order.firstIndex(of: target) else { return }
        move(dragged, beside: target, side: from > to ? .before : .after)
    }
}

/// 标题行里的组件小页签：13 的磁贴。正在看的满色，其余降一点透明度，停上来提亮一点；
/// 点它换成看这一个，岛内对应的那一行闪一下
private struct IslandWidgetChip: View {
    let descriptor: IslandWidgetDescriptor
    let selected: Bool
    let action: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            IslandTile(descriptor.symbolName, tint: descriptor.settingsTint, size: 13, radius: 3)
                .opacity(selected ? 1 : (hovering ? 0.8 : 0.5))
                .frame(width: 20, height: 20)
                .contentShape(Rectangle())
        }
        .buttonStyle(IslandPressStyle())
        .onHover { hovering = $0 }
        .animation(.easeOut(duration: 0.12), value: hovering)
        .help("\(descriptor.settingsTitle)\(selected ? "，正在看这一个" : "，点一下看它")")
        .accessibilityLabel(Text(descriptor.settingsTitle))
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}

/// 「岛内」卡。NookX 是 162 宽 = 药丸 119 + 左 16 + 右 27；这里宽出 8，给药丸右边的上移 / 下移留位置
/// （不悬停的时候它们是透明的，看不出差别）。上下各留 12：标题行 16，隔 8，下面一行一个药丸，行距 6
private struct IslandInIslandCard: View {
    let items: [IslandWidgetDescriptor]
    /// 此刻各组件有没有内容可显示（段里算好的）
    let available: [String: Bool]
    @Binding var dropTargetID: String?
    @Binding var draggingID: String?
    /// 点了页签的那一行：闪一下
    let flashID: String?
    /// 把 `id` 挪到 `target` 的前面 / 后面
    let move: (String, String, IslandWidgetRegistry.DropSide) -> Void
    /// 拖动排序：把拖着的组件落到 `target` 这一行
    let drop: (String, String) -> Void
    let remove: (String) -> Void

    static let width: CGFloat = 170

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            IslandWidgetCardHeader(mark: .solid, title: IslandWidgetEntry.sectionTitle, count: items.count)
                // 搜索里那一条「岛内」落在这一行上
                .islandSearchable(IslandWidgetEntry.sectionTitle)
                .padding(.top, 12)
                .padding(.bottom, 8)
            if items.isEmpty {
                // 这张卡里放得下的宽度只有 149：12 个字用 12 号字排成一行（13 号会差几个点），真放不下就折行，不截
                Text("还没有组件，从右边加一个")
                    .font(.system(size: 12))
                    .foregroundStyle(IslandTheme.Palette.secondaryText)
                    .lineLimit(2)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(minHeight: 30, alignment: .topLeading)
            } else {
                ForEach(Array(items.enumerated()), id: \.element.id) { index, descriptor in
                    IslandInIslandRow(
                        descriptor: descriptor,
                        position: index + 1,
                        available: available[descriptor.id] ?? false,
                        showsUp: index > 0,
                        showsDown: index < items.count - 1,
                        flashing: flashID == descriptor.id,
                        dropTargetID: $dropTargetID,
                        draggingID: $draggingID,
                        moveUp: { shift(descriptor, by: -1) },
                        moveDown: { shift(descriptor, by: 1) },
                        drop: drop,
                        remove: remove
                    )
                    .padding(.bottom, index < items.count - 1 ? 6 : 0)
                }
            }
        }
        .padding(.leading, 16)
        .padding(.trailing, 5)
        .padding(.bottom, 12)
        .frame(width: Self.width, alignment: .topLeading)
        // 和右边那张卡一样高（并排的两张下沿对齐）
        .frame(maxHeight: .infinity, alignment: .top)
        .background(
            RoundedRectangle(cornerRadius: IslandTheme.Metric.pairedCardRadius, style: .continuous)
                .fill(IslandTheme.Palette.card)
        )
        .accessibilityIdentifier("island.widgets.joined")
    }

    /// 上移 / 下移：挪到相邻那一行的前面 / 后面。顺序表里还夹着没显示的组件（关着的），
    /// 所以按「挪到谁的旁边」挪，不按下标对换——换了可能看不出来
    private func shift(_ descriptor: IslandWidgetDescriptor, by direction: Int) {
        guard let index = items.firstIndex(where: { $0.id == descriptor.id }),
              items.indices.contains(index + direction) else { return }
        move(descriptor.id, items[index + direction].id, direction < 0 ? .before : .after)
    }
}

/// 「岛内」的一行：药丸 119×30（离左 5 是 20 的图标，隔 6.5 是名字，开关的小圆离右边 20.5），
/// 右边留 26 给上移 / 下移——平时透明、位置照占，鼠标停在这一行或键盘聚焦上去才出现。
/// 整个药丸既能拖着走，也是别的行落下的地方
private struct IslandInIslandRow: View {
    let descriptor: IslandWidgetDescriptor
    /// 在岛内排第几个（读给辅助功能听）
    let position: Int
    /// 此刻有没有内容可显示：没有的置灰，悬停说明原因
    let available: Bool
    let showsUp: Bool
    let showsDown: Bool
    /// 点了标题后面的小页签：闪一下
    let flashing: Bool
    @Binding var dropTargetID: String?
    @Binding var draggingID: String?
    let moveUp: () -> Void
    let moveDown: () -> Void
    let drop: (String, String) -> Void
    let remove: (String) -> Void

    private enum Arrow { case up, down }

    @State private var hovering = false
    @FocusState private var focusedArrow: Arrow?

    private var name: String { descriptor.settingsTitle }
    private var tile: IslandTile { IslandTile(descriptor.symbolName, tint: descriptor.settingsTint, size: 20, radius: 4.5) }
    private var targeted: Bool { dropTargetID == descriptor.id }

    var body: some View {
        HStack(spacing: 4) {
            pill
            arrows
        }
        .onHover { hovering = $0 }
        // 上移 / 下移是跟着悬停淡入淡出的
        .animation(.easeOut(duration: 0.12), value: hovering)
        .islandSearchable(name)
    }

    @ViewBuilder
    private var pill: some View {
        // 图标和名字是一组（之间 6.5），开关贴右；中间的 Spacer 不带行距——药丸里一共只有 119，
        // 名字 4 个字 52，两头再各多算一份行距就放不下了
        let content = HStack(spacing: 0) {
            HStack(spacing: 6.5) {
                tile
                Text(name)
                    .font(IslandTheme.Typography.row)
                    .foregroundStyle(IslandTheme.Palette.text)
                    .lineLimit(1)
            }
            Spacer(minLength: 0)
            Button(action: { remove(descriptor.id) }) {
                IslandHalfToggle(tint: descriptor.settingsTint)
                    // 点击范围比开关自己大一圈
                    .frame(width: 22, height: 24)
                    .contentShape(Rectangle())
            }
            .buttonStyle(IslandPressStyle())
            .help("把\(name)移出岛")
            .accessibilityLabel(Text(name))
            .accessibilityValue(Text("岛内 \(position)"))
            .accessibilityHint(Text("点一下把它移出岛"))
            // 读屏里排序走这两个操作：那两颗箭头平时是透明的，不进读屏
            .accessibilityAction(named: Text("上移")) { moveUp() }
            .accessibilityAction(named: Text("下移")) { moveDown() }
        }
        // 开关的点击范围（22）比它自己宽：右边只补 9.5，小圆的中心离药丸右边正好 20.5（NookX 量的）
        .padding(.leading, 5)
        .padding(.trailing, 9.5)
        .frame(width: 119, height: 30)
        .background(Capsule().fill(IslandTheme.Palette.pill))
        .overlay {
            // 停上来亮一点（看得出拖着走）；别的行拖到这一行上时垫一层蓝底、描一圈蓝边；
            // 点了页签垫一层蓝底闪一下（和左栏搜到一行时的高亮同一种蓝）
            Capsule().fill(IslandTheme.Palette.hover.opacity(hovering && !targeted ? 1 : 0))
            Capsule().fill(IslandTheme.Palette.accent.opacity(flashing ? 0.22 : 0))
            Capsule().fill(IslandTheme.Palette.accent.opacity(targeted ? 0.16 : 0))
            Capsule().strokeBorder(IslandTheme.Palette.accent.opacity(targeted ? 0.9 : 0), lineWidth: 1.5)
        }
        .animation(.easeInOut(duration: 0.22), value: flashing)
        // 此刻没有内容可显示的置灰；悬停说明原因。能显示的不挂说明——不然鼠标每扫过一行都弹一个泡
        .opacity(available ? 1 : 0.55)
        let withHint = Group {
            if available {
                content
            } else {
                content.help(descriptor.unavailableHint)
            }
        }
        withHint
            .draggable(dragPayload()) { dragPreview }
            .dropDestination(for: IslandWidgetDrag.self) { dragged, _ in
                guard let dragged = dragged.first?.id, dragged != descriptor.id else { return false }
                drop(dragged, descriptor.id)
                return true
            } isTargeted: { entered in
                // 自己的原位不算落点；从一行挪到相邻一行时上一行「离开」的回调可能晚于这一行「进入」：
                // 只认「进来的是自己」和「离开的正是自己」
                if entered {
                    guard descriptor.id != draggingID else { return }
                    dropTargetID = descriptor.id
                } else if dropTargetID == descriptor.id {
                    dropTargetID = nil
                }
            }
    }

    /// 载荷是拖起来那一刻才求值的：借这一下记下「正在拖的是这一行」，它经过自己的原位时就不当落点。
    /// 写状态排到下一轮——真在视图更新里被求值了，也不能在更新中间改状态
    private func dragPayload() -> IslandWidgetDrag {
        let id = descriptor.id
        DispatchQueue.main.async {
            draggingID = id
            // 开始拖的那一下指针就压在自己身上，「进来」的回调可能已经把自己记成落点了：撤掉
            if dropTargetID == id { dropTargetID = nil }
        }
        return IslandWidgetDrag(id: id)
    }

    /// 拖起来跟着鼠标走的那一小块：图标和名字（开关不跟着）
    private var dragPreview: some View {
        HStack(spacing: 6.5) {
            tile
            Text(name)
                .font(IslandTheme.Typography.row)
                .foregroundStyle(IslandTheme.Palette.text)
                .lineLimit(1)
        }
        .padding(.horizontal, 12)
        .frame(height: 30)
        .background(Capsule().fill(IslandTheme.Palette.pill))
        .opacity(0.85)
    }

    private var arrows: some View {
        let visible = hovering || focusedArrow != nil
        return HStack(spacing: 2) {
            arrow(.up, symbol: "chevron.up", help: "上移\(name)", shows: showsUp, visible: visible, action: moveUp)
            arrow(.down, symbol: "chevron.down", help: "下移\(name)", shows: showsDown, visible: visible, action: moveDown)
        }
        .frame(width: 26, height: 24)
    }

    /// 一颗 12×24 的小箭头。不在这一行的（第一行的「上移」）照样占位、点不动；看得见与否跟着悬停和焦点走
    private func arrow(_ direction: Arrow, symbol: String, help: String, shows: Bool, visible: Bool, action: @escaping () -> Void) -> some View {
        let button = Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 10, weight: .semibold))
                .foregroundStyle(IslandTheme.Palette.secondaryText)
                .frame(width: 12, height: 24)
                .contentShape(Rectangle())
        }
        .buttonStyle(IslandPressStyle())
        .focused($focusedArrow, equals: direction)
        .opacity(shows && visible ? 1 : 0)
        .disabled(!shows)
        // 平时是透明的，不进读屏（读屏里排序走开关上的「上移 / 下移」）；键盘聚焦到它时会显出来
        .accessibilityHidden(true)

        // 没有这一颗时不挂说明：提示泡是按坐标找的，透明的那一颗不该拦下药丸的
        return Group {
            if shows {
                button.help(help)
            } else {
                button
            }
        }
    }
}

/// 拖动排序时跟着鼠标走的「东西」：只有一个组件 id。专门定一个类型、只登记一个自己的 UTI，
/// 不拿 String 当载荷——不然把药丸拖到别的 app 里，人家会把「music」这样的 id 当成一段文字收下
private struct IslandWidgetDrag: Codable, Transferable {
    /// 只在本 app 里有意义的类型（没在 Info.plist 里声明成导出类型，所以也传不到别的 app 去）
    private static let type = UTType(exportedAs: "com.itophua.imac.island-widget-drag", conformingTo: .data)

    let id: String

    static var transferRepresentation: some TransferRepresentation {
        CodableRepresentation(contentType: type)
    }
}

/// 半圆的小开关，照 NookX 原样：外径 10 的圆、1.5 的描边，左半个圆盘填实（比环浅一点），颜色是组件自己的。
/// 只画「开」——岛内每一行的组件一定开着，点它就是移出
private struct IslandHalfToggle: View {
    let tint: IslandTile.Tint

    private static let diameter: CGFloat = 10

    var body: some View {
        let ring = tint.colors.0
        ZStack {
            // 圆是从 3 点钟方向起、顺时针描的：从 6 点扫到 12 点正好是左半个
            Circle().trim(from: 0.25, to: 0.75)
                .fill(ring.mix(with: .white, by: 0.22))
            Circle().strokeBorder(ring, lineWidth: 1.5)
        }
        .frame(width: Self.diameter, height: Self.diameter)
        .accessibilityHidden(true)
    }
}

/// 「未加入」卡：撑满右边的宽度，左右各留 16，上下各留 12。药丸流式排，横竖间距都是 6
private struct IslandNotJoinedCard: View {
    let items: [IslandWidgetDescriptor]
    /// 此刻各组件有没有内容可显示（段里算好的）
    let available: [String: Bool]
    let add: (String) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            IslandWidgetCardHeader(mark: .dashed, title: "未加入", count: items.count)
                .padding(.top, 12)
                .padding(.bottom, 8)
            if items.isEmpty {
                Text("能加的都加了")
                    .font(IslandTheme.Typography.row)
                    .foregroundStyle(IslandTheme.Palette.secondaryText)
                    .frame(height: 30, alignment: .topLeading)
            } else {
                IslandPillFlow(spacing: 6) {
                    ForEach(items) { descriptor in
                        IslandNotJoinedPill(descriptor: descriptor, available: available[descriptor.id] ?? false) {
                            add(descriptor.id)
                        }
                    }
                }
            }
        }
        .padding(.horizontal, 16)
        .padding(.bottom, 12)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(
            RoundedRectangle(cornerRadius: IslandTheme.Metric.pairedCardRadius, style: .continuous)
                .fill(IslandTheme.Palette.card)
        )
        .accessibilityIdentifier("island.widgets.notJoined")
    }
}

/// 「未加入」的一个药丸（30 高，圆角 15）：离左 5 是蓝色描边圆圈里的 ⊕（20），隔 6 是 20 的图标，
/// 隔 6 是名字，右边留 14。点一下加入岛；此刻没有内容可显示的置灰、点不动，悬停说明原因
private struct IslandNotJoinedPill: View {
    let descriptor: IslandWidgetDescriptor
    /// 此刻有没有内容可显示
    let available: Bool
    let add: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: add) {
            HStack(spacing: 6) {
                IslandPlusRing()
                    .frame(width: 20, height: 20)
                IslandTile(descriptor.symbolName, tint: descriptor.settingsTint, size: 20, radius: 4.5)
                Text(descriptor.settingsTitle)
                    .font(IslandTheme.Typography.row)
                    .foregroundStyle(IslandTheme.Palette.text)
                    .lineLimit(1)
            }
            .padding(.leading, 5)
            .padding(.trailing, 14)
            .frame(height: 30)
            .background(Capsule().fill(IslandTheme.Palette.pill))
            .overlay {
                // 停上来亮一点：看得出点得动
                Capsule().fill(IslandTheme.Palette.hover.opacity(hovering && available ? 1 : 0))
            }
            .contentShape(Capsule())
        }
        .buttonStyle(IslandPressStyle())
        .onHover { hovering = $0 }
        .animation(.easeOut(duration: 0.12), value: hovering)
        .disabled(!available)
        .opacity(available ? 1 : 0.5)
        .help(available ? "把\(descriptor.settingsTitle)加进岛" : descriptor.unavailableHint)
        .accessibilityValue(Text("未加入"))
        .accessibilityHint(Text("点一下加进岛"))
        .islandSearchable(descriptor.settingsTitle)
    }
}

/// 「⊕」：20 的圆、1 的描边，中间一个 7 长的十字
private struct IslandPlusRing: View {
    var body: some View {
        Circle()
            .strokeBorder(IslandTheme.Palette.accent, lineWidth: 1)
            .overlay {
                Capsule().fill(IslandTheme.Palette.accentLight).frame(width: 7, height: 1)
                Capsule().fill(IslandTheme.Palette.accentLight).frame(width: 1, height: 7)
            }
            .frame(width: 20, height: 20)
            .accessibilityHidden(true)
    }
}

/// 两张卡各自的标题行（16 高）：最前面的记号（24×8、圆角 3）+ 名字 + 计数。
/// 名字和药丸里的组件名同是 13 号，但颜色是段标题那种灰、常规字重（NookX 里它比段标题细一档）；计数再浅一档
private struct IslandWidgetCardHeader: View {
    let mark: IslandCardMark.Style
    let title: String
    let count: Int

    var body: some View {
        HStack(spacing: 8) {
            IslandCardMark(style: mark)
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Text(title)
                    .font(IslandTheme.Typography.row)
                    .foregroundStyle(IslandTheme.Palette.sectionTitle)
                Text("\(count)")
                    .font(IslandTheme.Typography.row)
                    .foregroundStyle(IslandTheme.Palette.secondaryText)
            }
            Spacer(minLength: 0)
        }
        .frame(height: 16)
        .accessibilityElement(children: .combine)
    }
}

/// 卡片标题行最前面的那个小记号。「岛内」是一枚黑色的小胶囊（NookX 的 ▬，像一道刘海），
/// 「未加入」是同样大小的虚线框（2.5 的线、2 的空）
private struct IslandCardMark: View {
    enum Style { case solid, dashed }

    let style: Style

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 3, style: .continuous)
        Group {
            switch style {
            case .solid:
                shape.fill(.black)
            case .dashed:
                shape.strokeBorder(
                    IslandTheme.Palette.dotted,
                    style: StrokeStyle(lineWidth: 1, lineCap: .round, dash: [2.5, 2])
                )
            }
        }
        .frame(width: 24, height: 8)
        .accessibilityHidden(true)
    }
}

/// 流式排布：从左往右一个接一个，这一行摆不下就另起一行；行里都顶着上沿
private struct IslandPillFlow: Layout {
    var spacing: CGFloat = 6

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let rows = Self.rows(width: proposal.width, subviews: subviews, spacing: spacing)
        let height = rows.reduce(CGFloat.zero) { $0 + $1.height } + CGFloat(max(0, rows.count - 1)) * spacing
        return CGSize(width: proposal.width ?? (rows.map(\.width).max() ?? 0), height: height)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        var y = bounds.minY
        for row in Self.rows(width: bounds.width, subviews: subviews, spacing: spacing) {
            var x = bounds.minX
            for item in row.items {
                subviews[item.index].place(at: CGPoint(x: x, y: y), anchor: .topLeading, proposal: ProposedViewSize(item.size))
                x += item.size.width + spacing
            }
            y += row.height + spacing
        }
    }

    private struct Row {
        var items: [(index: Int, size: CGSize)] = []
        var width: CGFloat = 0
        var height: CGFloat = 0
    }

    /// 按每行最多 `width` 宽把子视图分进各行
    private static func rows(width: CGFloat?, subviews: Subviews, spacing: CGFloat) -> [Row] {
        // 宽度没定下来（没给、或者还不是个有限数）就先排成一行
        let limit: CGFloat? = width.flatMap { $0.isFinite ? $0 : nil }
        var rows: [Row] = [Row()]
        for index in subviews.indices {
            let size = subviews[index].sizeThatFits(.unspecified)
            var row = rows[rows.count - 1]
            let fits = limit.map { row.items.isEmpty || row.width + spacing + size.width <= $0 + 0.5 } ?? true
            if !fits {
                rows.append(Row())
                row = rows[rows.count - 1]
            }
            row.width = row.items.isEmpty ? size.width : row.width + spacing + size.width
            row.height = max(row.height, size.height)
            row.items.append((index, size))
            rows[rows.count - 1] = row
        }
        return rows
    }
}
