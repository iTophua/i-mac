import AppKit
import Combine
import Defaults
import SwiftUI

// MARK: - 待办卡片

/// 主页上的待办小组件（对标 NookX 的待办卡）：顶上一行是月份、昨天 / 今天 / 明天三颗日期和「…」；
/// 下面是所选那一天的待办（点前面的圆角方框打勾），没打完的排前面。「…」里能新增待办、
/// 换排序方式、打开系统日历；某一条上右键能标为重要 / 删除
struct IslandTodoCard: View {
    @ObservedObject private var store = IslandTodoStore.shared
    @ObservedObject private var board = IslandBoardState.shared
    @EnvironmentObject private var vm: DynamicIslandViewModel
    @Default(.islandTodoSort) private var sortMode
    @Default(.islandTodoShowsCompleted) private var showsCompleted

    /// 选中的是今天往前 / 往后第几天：-1 昨天、0 今天、1 明天。记偏移而不是日期，
    /// 过了半夜「今天」换了，选中的还是同一颗
    @State private var dayOffset = 0
    @State private var showMenu = false
    /// 正在卡片里录一条新待办（输入框出现在列表最上面）
    @State private var isAdding = false
    @State private var draftTitle = ""
    @State private var cardWindow: NSWindow?
    /// 弹窗开着 / 录待办时拦住「鼠标移开就收起」：弹窗和输入框都在岛外，不然一点就收了
    @State private var suppressionToken = UUID()
    @FocusState private var draftFocused: Bool

    private let calendar = Calendar.current

    /// 选中日期和勾选框的蓝（同设置里的强调蓝）
    private static let accent = Color(islandHex: 0x3BA7FF)
    /// 重要标记的圆点
    private static let importantTint = Color(islandHex: 0xF5A623)

    private var today: Date { calendar.startOfDay(for: Date()) }

    /// 一排三个日期：昨天、今天、明天（今天是中间那颗），按日历日算
    private var days: [Date] {
        [-1, 0, 1].compactMap { calendar.date(byAdding: .day, value: $0, to: today) }
    }

    private var selectedDay: Date {
        calendar.date(byAdding: .day, value: dayOffset, to: today) ?? today
    }

    private var visibleItems: [IslandTodoItem] {
        store.items(on: selectedDay, sort: sortMode, includesDone: showsCompleted)
    }

    private var monthTitle: String {
        "\(calendar.component(.month, from: selectedDay))月"
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            header
            if isAdding {
                addRow
            }
            list
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(IslandTodoWindowReader { window in
            if cardWindow !== window { cardWindow = window }
        })
        .onChange(of: showMenu) { _, _ in syncSuppression() }
        .onChange(of: isAdding) { _, _ in syncSuppression() }
        // 输入框丢了焦点（点了岛外面、切了 app）：有字就存下、没字就收起来，别让岛一直收着键盘、一直不收
        .onChange(of: draftFocused) { _, focused in
            if !focused, isAdding { commitDraft() }
        }
        // 窗口失掉 key 时（点了别的 app）焦点不一定跟着变——直接在窗口失 key 时收尾
        .onReceive(NotificationCenter.default.publisher(for: NSWindow.didResignKeyNotification)) { note in
            guard isAdding, let window = note.object as? NSWindow, window === cardWindow else { return }
            commitDraft()
        }
        // 进编辑模式时整张卡片不再响应点击：正在录的那条就收起来，别让刘海一直收着键盘
        .onChange(of: board.isEditing) { _, editing in
            if editing { cancelAdding() }
        }
        .onDisappear {
            // 卡片可能不是跟着整块板子一起走的（换了张卡片放大、被移出等）：状态和键盘都在这里还回去
            vm.setAutoCloseSuppression(false, token: suppressionToken)
            if isAdding { endAdding() }
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) {
                vm.shouldRecheckHover.toggle()
            }
        }
    }

    // MARK: 顶行

    private var header: some View {
        HStack(alignment: .center, spacing: 6) {
            Text(monthTitle)
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(.white.opacity(0.92))
                .monospacedDigit()
            Spacer(minLength: 2)
            ForEach(Array(days.enumerated()), id: \.element) { index, day in
                dayButton(day, offset: index - 1)
            }
            menuButton
        }
        .frame(height: 28)
    }

    private func dayButton(_ day: Date, offset: Int) -> some View {
        let isSelected = offset == dayOffset
        let isToday = offset == 0
        return Button {
            dayOffset = offset
        } label: {
            VStack(spacing: 0) {
                Text(weekdayTitle(day))
                    .font(.system(size: 9, weight: .medium))
                    .foregroundStyle(isSelected ? Self.accent : .white.opacity(0.5))
                Text(dayNumber(day))
                    .font(.system(size: 12.5, weight: .semibold))
                    .monospacedDigit()
                    .foregroundStyle(isSelected ? Self.accent : .white.opacity(0.85))
            }
            .frame(width: 28, height: 28)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help("\(fullDateTitle(day))\(isToday ? "（今天）" : "")")
        .accessibilityLabel("\(fullDateTitle(day))\(isToday ? "，今天" : "")")
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }

    private func weekdayTitle(_ day: Date) -> String {
        let symbols = calendar.shortStandaloneWeekdaySymbols
        let index = calendar.component(.weekday, from: day) - 1
        return symbols.indices.contains(index) ? symbols[index] : ""
    }

    private func dayNumber(_ day: Date) -> String {
        String(format: "%02d", calendar.component(.day, from: day))
    }

    private func fullDateTitle(_ day: Date) -> String {
        "\(calendar.component(.month, from: day))月\(calendar.component(.day, from: day))日 \(weekdayTitle(day))"
    }

    private var menuButton: some View {
        Button {
            if isAdding { cancelAdding() }
            showMenu = true
        } label: {
            Image(systemName: "ellipsis")
                .font(.system(size: 10, weight: .semibold))
                .foregroundStyle(.white.opacity(0.75))
                .frame(width: 20, height: 20)
                .background(Circle().fill(Color.white.opacity(0.1)))
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .help("新增待办、排序方式")
        .accessibilityLabel("待办菜单")
        .popover(isPresented: $showMenu, arrowEdge: .bottom) {
            IslandTodoMenuContent(
                onAdd: {
                    showMenu = false
                    beginAdding()
                },
                onOpenCalendar: {
                    showMenu = false
                    openCalendar()
                }
            )
            .notchPopoverStyle()
        }
    }

    // MARK: 新增

    private var addRow: some View {
        HStack(spacing: 6) {
            RoundedRectangle(cornerRadius: 3.5, style: .continuous)
                .strokeBorder(Color.white.opacity(0.4), lineWidth: 1.4)
                .frame(width: 12, height: 12)
            TextField("要做的事", text: $draftTitle)
                .textFieldStyle(.plain)
                .font(.system(size: 11.5))
                .foregroundStyle(.white)
                .focused($draftFocused)
                .onSubmit { commitDraft() }
                .onExitCommand { cancelAdding() }
                .onAppear {
                    // 输入框出现之后再把窗口设成 key、把焦点给它：那时窗口才拿得到键盘
                    DispatchQueue.main.async {
                        cardWindow?.makeKey()
                        draftFocused = true
                    }
                }
            Text("回车保存")
                .font(.system(size: 9))
                .foregroundStyle(.white.opacity(0.35))
                .fixedSize()
        }
        .frame(height: 16)
    }

    /// 开始录一条新待办：让这块屏的刘海窗口能收键盘（`DynamicIslandWindow.canBecomeKey` 看 `vm.isAddingTodo`），
    /// 把窗口设成 key（焦点由输入框自己出现时接上）
    private func beginAdding() {
        draftTitle = ""
        isAdding = true
        vm.isAddingTodo = true
        DispatchQueue.main.async {
            cardWindow?.makeKey()
        }
    }

    private func cancelAdding() {
        endAdding()
    }

    private func commitDraft() {
        let trimmed = draftTitle.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmed.isEmpty {
            store.add(title: trimmed, dueDate: selectedDay)
        }
        endAdding()
    }

    private func endAdding() {
        guard isAdding || vm.isAddingTodo else { return }
        isAdding = false
        vm.isAddingTodo = false
        draftFocused = false
        draftTitle = ""
        cardWindow?.makeFirstResponder(nil)
    }

    // MARK: 列表

    private var list: some View {
        let items = visibleItems
        // 录待办时把那一行让出来：最多露两条
        let limit = isAdding ? 2 : 3
        return Group {
            if items.isEmpty {
                Text("这一天暂无待办事项")
                    .font(.system(size: 11))
                    .foregroundStyle(.white.opacity(0.38))
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            } else {
                VStack(alignment: .leading, spacing: 3) {
                    ForEach(Array(items.prefix(limit).enumerated()), id: \.element.id) { index, item in
                        todoRow(item, hiddenCount: index == limit - 1 ? items.count - limit : 0)
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            }
        }
    }

    private func todoRow(_ item: IslandTodoItem, hiddenCount: Int) -> some View {
        Button {
            store.toggleDone(item.id)
        } label: {
            HStack(spacing: 6) {
                checkbox(isDone: item.isDone)
                Text(item.title)
                    .font(.system(size: 11.5))
                    .foregroundStyle(item.isDone ? .white.opacity(0.4) : .white.opacity(0.88))
                    .strikethrough(item.isDone, color: .white.opacity(0.35))
                    .lineLimit(1)
                if item.isImportant {
                    Circle()
                        .fill(Self.importantTint)
                        .frame(width: 4, height: 4)
                        .help("重要")
                }
                Spacer(minLength: 0)
                if hiddenCount > 0 {
                    Text("+\(hiddenCount)")
                        .font(.system(size: 9.5, weight: .medium))
                        .monospacedDigit()
                        .foregroundStyle(.white.opacity(0.35))
                        .help("这一天还有 \(hiddenCount) 项没显示")
                }
            }
            .frame(height: 15)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(item.isDone ? "标为未完成" : "标为已完成")
        .contextMenu {
            Button {
                store.setImportant(item.id, !item.isImportant)
            } label: {
                Label(item.isImportant ? "取消重要" : "标为重要", systemImage: item.isImportant ? "star.slash" : "star")
            }
            Button(role: .destructive) {
                store.remove(item.id)
            } label: {
                Label("删除", systemImage: "trash")
            }
        }
    }

    private func checkbox(isDone: Bool) -> some View {
        ZStack {
            if isDone {
                RoundedRectangle(cornerRadius: 3.5, style: .continuous)
                    .fill(Color.white.opacity(0.88))
                Image(systemName: "checkmark")
                    .font(.system(size: 7.5, weight: .heavy))
                    .foregroundStyle(Color.black.opacity(0.8))
            } else {
                RoundedRectangle(cornerRadius: 3.5, style: .continuous)
                    .strokeBorder(Color.white.opacity(0.42), lineWidth: 1.4)
            }
        }
        .frame(width: 12, height: 12)
    }

    // MARK: 弹窗与键盘

    /// 弹窗开着、或者在录待办：拦住「鼠标移开就收起」。都结束了放掉，补一次悬停复查
    private func syncSuppression() {
        let active = showMenu || isAdding
        vm.setAutoCloseSuppression(active, token: suppressionToken)
        if !active {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) {
                vm.shouldRecheckHover.toggle()
            }
        }
    }

    private func openCalendar() {
        guard let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: "com.apple.iCal") else { return }
        NSWorkspace.shared.openApplication(at: url, configuration: NSWorkspace.OpenConfiguration()) { _, _ in }
    }
}

// MARK: - 「…」菜单

/// 待办卡片「…」弹出来的菜单（对标 NookX 的待办菜单）：新增待办 / 排序方式（六种，当前的一种打勾）/
/// 打开系统日历。样子照页眉的 ⋯ 菜单：hudWindow 材质、圆角 12、每行 28 高
private struct IslandTodoMenuContent: View {
    @Default(.islandTodoSort) private var sortMode
    let onAdd: () -> Void
    let onOpenCalendar: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            IslandTodoMenuRow(symbol: "plus", title: "新增待办", action: onAdd)
            menuDivider
            Text("排序方式")
                .font(.system(size: 10, weight: .medium))
                .foregroundStyle(.white.opacity(0.4))
                .padding(.horizontal, 10)
                .padding(.vertical, 2)
            ForEach(IslandTodoSort.allCases) { mode in
                IslandTodoMenuRow(
                    symbol: mode == sortMode ? "checkmark.circle.fill" : "circle",
                    title: mode.title
                ) {
                    sortMode = mode
                }
            }
            menuDivider
            IslandTodoMenuRow(symbol: "calendar", title: "打开系统日历", action: onOpenCalendar)
        }
        .padding(6)
        .frame(width: 196)
        .background(
            VisualEffectView(material: .hudWindow, blendingMode: .behindWindow)
                .cornerRadius(12)
        )
    }

    private var menuDivider: some View {
        Rectangle()
            .fill(Color.white.opacity(0.08))
            .frame(height: 1)
            .padding(.vertical, 3)
    }
}

/// 待办菜单里的一行：图标 + 名字；点一下执行。排序方式那几行的图标是单选圈
private struct IslandTodoMenuRow: View {
    let symbol: String
    let title: String
    let action: () -> Void

    @State private var isHovering = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: 9) {
                Image(systemName: symbol)
                    .font(.system(size: 12, weight: .medium))
                    .frame(width: 16)
                Text(title)
                    .font(.system(size: 12))
                    .lineLimit(1)
                Spacer(minLength: 10)
            }
            .foregroundStyle(.white.opacity(0.9))
            .padding(.horizontal, 10)
            .frame(height: 28)
            .background(
                RoundedRectangle(cornerRadius: 7, style: .continuous)
                    .fill(Color.white.opacity(isHovering ? 0.1 : 0))
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(PlainButtonStyle())
        .onHover { isHovering = $0 }
        .animation(.easeOut(duration: 0.1), value: isHovering)
    }
}

// MARK: - 窗口句柄

/// 拿到卡片所在的窗口：录待办时要把它设成 key
private struct IslandTodoWindowReader: NSViewRepresentable {
    let onResolve: (NSWindow?) -> Void

    final class Coordinator {
        var lastWindow: NSWindow?
    }

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeNSView(context: Context) -> NSView {
        let view = NSView()
        DispatchQueue.main.async { onResolve(view.window) }
        return view
    }

    func updateNSView(_ nsView: NSView, context: Context) {
        let window = nsView.window
        guard window !== context.coordinator.lastWindow else { return }
        context.coordinator.lastWindow = window
        DispatchQueue.main.async { onResolve(window) }
    }
}

// MARK: - 待办完整页（看板 / 日历 / 筛选）

/// 完整页用的两种强调色（和紧凑卡的蓝 / 重要圆点一致）
enum IslandTodoFullPalette {
    static let accent = Color(islandHex: 0x3BA7FF)
    static let important = Color(islandHex: 0xF5A623)
}

/// 待办卡片放大后的完整页（对标 NookX 的待办完整页）：顶上一排三档「看板 / 日历 / 筛选」。
/// - 看板：按截止日分「过期 / 今天 / 明天 / 本周 / 以后 / 已完成」六栏，横着排
/// - 日历：一个月一格一天，有看办的日子带小点；点一天在右边列出当天的待办
/// - 筛选：全部 / 未完成 / 已完成 / 重要 / 今天 / 本周 / 过期
/// 方框可以打勾，右键能标重要 / 删除；新增待办仍走紧凑卡的「…」
struct IslandTodoFullView: View {
    @ObservedObject private var store = IslandTodoStore.shared
    @Default(.islandTodoSort) private var sortMode

    enum Mode: String, CaseIterable, Identifiable {
        case board, calendar, filter

        var id: String { rawValue }

        var title: String {
            switch self {
            case .board: "看板"
            case .calendar: "日历"
            case .filter: "筛选"
            }
        }
    }

    @State private var mode: Mode = .board
    @State private var selectedDay = Calendar.current.startOfDay(for: Date())
    @State private var displayedMonth = IslandTodoFullView.startOfMonth(Date())
    @State private var filter: IslandTodoBoardFilter = .all
    private let calendar: Calendar = .current

    /// 页眉下面那块内容区的高度：完整页总高 152（openNotchSize.height 200 − 页眉 32 − 内边距 16），
    /// 顶上模式条 24 + 间距 6，剩下 122
    private static let bodyHeight: CGFloat = 122

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            header
            Group {
                switch mode {
                case .board: boardView
                case .calendar: calendarView
                case .filter: filterView
                }
            }
            .frame(height: Self.bodyHeight, alignment: .topLeading)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }

    private var header: some View {
        HStack(spacing: 6) {
            ForEach(Mode.allCases) { item in
                Button {
                    mode = item
                } label: {
                    Text(item.title)
                        .font(.system(size: 10.5, weight: .semibold))
                        .foregroundStyle(mode == item ? Color.white : Color.white.opacity(0.55))
                        .padding(.horizontal, 10)
                        .frame(height: 22)
                        .background(Capsule().fill(mode == item ? IslandTodoFullPalette.accent : Color.white.opacity(0.08)))
                        .contentShape(Capsule())
                }
                .buttonStyle(.plain)
                .accessibilityAddTraits(mode == item ? .isSelected : [])
            }
            Spacer(minLength: 4)
            Text("\(store.items.count) 项 · 已完成 \(store.completedCount)")
                .font(.system(size: 9.5, weight: .medium))
                .monospacedDigit()
                .foregroundStyle(.white.opacity(0.46))
        }
        .frame(height: 24)
    }

    // MARK: 看板

    private var boardView: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(alignment: .top, spacing: 6) {
                ForEach(IslandTodoBoardColumn.allCases) { column in
                    let items = items(in: column)
                    VStack(alignment: .leading, spacing: 2) {
                        HStack(spacing: 4) {
                            Text(column.title)
                                .font(.system(size: 10, weight: .semibold))
                                .foregroundStyle(.white.opacity(0.82))
                            Text("\(items.count)")
                                .font(.system(size: 9, weight: .medium))
                                .monospacedDigit()
                                .foregroundStyle(.white.opacity(0.38))
                            Spacer(minLength: 0)
                        }
                        .frame(height: 16)
                        ScrollView(.vertical, showsIndicators: false) {
                            VStack(alignment: .leading, spacing: 1) {
                                if items.isEmpty {
                                    Text("—")
                                        .font(.system(size: 9))
                                        .foregroundStyle(.white.opacity(0.22))
                                        .frame(maxWidth: .infinity, alignment: .leading)
                                        .frame(height: 16)
                                } else {
                                    ForEach(items) { item in
                                        IslandTodoFullRow(item: item, showsDate: false)
                                    }
                                }
                            }
                            .frame(maxWidth: .infinity, alignment: .leading)
                        }
                    }
                    .padding(.horizontal, 6)
                    .padding(.top, 5)
                    .padding(.bottom, 4)
                    .frame(width: 130, height: Self.bodyHeight, alignment: .topLeading)
                    .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(Color.white.opacity(0.055)))
                }
            }
        }
    }

    private func items(in column: IslandTodoBoardColumn) -> [IslandTodoItem] {
        let now = Date()
        let matching = store.items.filter { IslandTodoBoard.column(for: $0, now: now, calendar: calendar) == column }
        return store.sorted(matching, by: sortMode)
    }

    // MARK: 日历

    private var calendarView: some View {
        HStack(alignment: .top, spacing: 10) {
            monthGrid
                .frame(width: 228)
            Divider().overlay(Color.white.opacity(0.08))
            selectedDayList
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        }
        .frame(height: Self.bodyHeight, alignment: .topLeading)
    }

    private var monthGrid: some View {
        let days = monthCells()
        let weekdaySymbols = orderedWeekdaySymbols
        return VStack(spacing: 1) {
            HStack(spacing: 4) {
                Button {
                    shiftMonth(-1)
                } label: {
                    Image(systemName: "chevron.left")
                        .font(.system(size: 9, weight: .semibold))
                        .frame(width: 18, height: 16)
                }
                .buttonStyle(.plain)
                .foregroundStyle(.white.opacity(0.7))
                Text(monthTitle(displayedMonth))
                    .font(.system(size: 10.5, weight: .semibold))
                    .foregroundStyle(.white.opacity(0.9))
                    .frame(minWidth: 56)
                Button {
                    shiftMonth(1)
                } label: {
                    Image(systemName: "chevron.right")
                        .font(.system(size: 9, weight: .semibold))
                        .frame(width: 18, height: 16)
                }
                .buttonStyle(.plain)
                .foregroundStyle(.white.opacity(0.7))
                Spacer(minLength: 0)
                Button("今天") {
                    selectedDay = calendar.startOfDay(for: Date())
                    displayedMonth = Self.startOfMonth(Date(), calendar: calendar)
                }
                .buttonStyle(.plain)
                .font(.system(size: 9, weight: .semibold))
                .foregroundStyle(IslandTodoFullPalette.accent)
            }
            .frame(height: 16)
            HStack(spacing: 0) {
                ForEach(Array(weekdaySymbols.enumerated()), id: \.offset) { _, symbol in
                    Text(symbol)
                        .font(.system(size: 8, weight: .medium))
                        .foregroundStyle(.white.opacity(0.38))
                        .frame(maxWidth: .infinity)
                }
            }
            .frame(height: 11)
            LazyVGrid(columns: Array(repeating: GridItem(.flexible(minimum: 20), spacing: 0), count: 7), spacing: 0) {
                ForEach(Array(days.enumerated()), id: \.offset) { _, day in
                    if let day {
                        dayCell(day)
                    } else {
                        Color.clear.frame(height: 15)
                    }
                }
            }
        }
    }

    private func dayCell(_ day: Date) -> some View {
        let isSelected = calendar.isDate(day, inSameDayAs: selectedDay)
        let isToday = calendar.isDateInToday(day)
        let dayItems = IslandTodoBoard.items(on: day, in: store.items, calendar: calendar)
        let hasOpen = dayItems.contains { !$0.isDone }
        let hasImportant = dayItems.contains(where: \.isImportant)
        return Button {
            selectedDay = calendar.startOfDay(for: day)
        } label: {
            ZStack {
                if isSelected {
                    Circle().fill(IslandTodoFullPalette.accent.opacity(0.9))
                } else if isToday {
                    Circle().strokeBorder(IslandTodoFullPalette.accent.opacity(0.8), lineWidth: 1)
                }
                Text("\(calendar.component(.day, from: day))")
                    .font(.system(size: 8.5, weight: isSelected || isToday ? .bold : .medium))
                    .monospacedDigit()
                    .foregroundStyle(isSelected ? Color.white : (isToday ? IslandTodoFullPalette.accent : Color.white.opacity(hasOpen ? 0.86 : 0.5)))
                if hasOpen || hasImportant {
                    Circle()
                        .fill(hasImportant ? IslandTodoFullPalette.important : IslandTodoFullPalette.accent)
                        .frame(width: 3, height: 3)
                        .offset(y: 6)
                }
            }
            .frame(width: 20, height: 15)
            .frame(maxWidth: .infinity)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help("\(monthTitle(day))\(calendar.component(.day, from: day))日 · \(dayItems.count) 项待办")
    }

    private var selectedDayList: some View {
        let dayItems = IslandTodoBoard.items(on: selectedDay, in: store.items, calendar: calendar).sorted { lhs, rhs in
            if lhs.isDone != rhs.isDone { return !lhs.isDone }
            if lhs.isImportant != rhs.isImportant { return lhs.isImportant }
            return lhs.createdAt < rhs.createdAt
        }
        return VStack(alignment: .leading, spacing: 3) {
            HStack(spacing: 4) {
                Text("\(calendar.component(.month, from: selectedDay))月\(calendar.component(.day, from: selectedDay))日")
                    .font(.system(size: 10.5, weight: .semibold))
                    .foregroundStyle(.white.opacity(0.88))
                Text("\(dayItems.count) 项")
                    .font(.system(size: 9, weight: .medium))
                    .monospacedDigit()
                    .foregroundStyle(.white.opacity(0.38))
                Spacer(minLength: 0)
            }
            .frame(height: 16)
            ScrollView(.vertical, showsIndicators: false) {
                VStack(alignment: .leading, spacing: 1) {
                    if dayItems.isEmpty {
                        Text("这一天没有待办")
                            .font(.system(size: 9.5))
                            .foregroundStyle(.white.opacity(0.32))
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(.top, 4)
                    } else {
                        ForEach(dayItems) { item in
                            IslandTodoFullRow(item: item, showsDate: false)
                        }
                    }
                }
            }
        }
    }

    private var orderedWeekdaySymbols: [String] {
        let symbols = calendar.veryShortStandaloneWeekdaySymbols
        let first = max(1, min(7, calendar.firstWeekday)) - 1
        guard symbols.count == 7 else { return symbols }
        return Array(symbols[first...] + symbols[..<first])
    }

    /// 当月日历格：月初前面补 nil 对齐星期，最多 42 格
    private func monthCells() -> [Date?] {
        guard let interval = calendar.dateInterval(of: .month, for: displayedMonth) else { return [] }
        let firstDay = interval.start
        let dayCount = calendar.range(of: .day, in: .month, for: displayedMonth)?.count ?? 30
        let firstWeekday = calendar.component(.weekday, from: firstDay)
        let leading = (firstWeekday - calendar.firstWeekday + 7) % 7
        var cells: [Date?] = Array(repeating: nil, count: leading)
        for offset in 0..<dayCount {
            if let day = calendar.date(byAdding: .day, value: offset, to: firstDay) {
                cells.append(day)
            }
        }
        while cells.count % 7 != 0 { cells.append(nil) }
        return cells
    }

    private func shiftMonth(_ delta: Int) {
        guard let next = calendar.date(byAdding: .month, value: delta, to: displayedMonth) else { return }
        displayedMonth = Self.startOfMonth(next, calendar: calendar)
    }

    private func monthTitle(_ date: Date) -> String {
        "\(calendar.component(.year, from: date))年\(calendar.component(.month, from: date))月"
    }

    private static func startOfMonth(_ date: Date, calendar: Calendar = .current) -> Date {
        let components = calendar.dateComponents([.year, .month], from: date)
        return calendar.date(from: components) ?? date
    }

    // MARK: 筛选

    private var filterView: some View {
        let filtered = store.sorted(
            store.items.filter { IslandTodoBoard.matches($0, filter: filter, now: Date(), calendar: calendar) },
            by: sortMode
        )
        return VStack(alignment: .leading, spacing: 4) {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 4) {
                    ForEach(IslandTodoBoardFilter.allCases) { item in
                        Button {
                            filter = item
                        } label: {
                            Text(item.title)
                                .font(.system(size: 9.5, weight: .semibold))
                                .foregroundStyle(filter == item ? Color.white : Color.white.opacity(0.58))
                                .padding(.horizontal, 8)
                                .frame(height: 19)
                                .background(Capsule().fill(filter == item ? IslandTodoFullPalette.accent.opacity(0.95) : Color.white.opacity(0.08)))
                                .contentShape(Capsule())
                        }
                        .buttonStyle(.plain)
                    }
                }
            }
            .frame(height: 19)
            ScrollView(.vertical, showsIndicators: false) {
                VStack(alignment: .leading, spacing: 1) {
                    if filtered.isEmpty {
                        Text("没有符合条件的待办")
                            .font(.system(size: 9.5))
                            .foregroundStyle(.white.opacity(0.32))
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(.top, 4)
                    } else {
                        ForEach(filtered) { item in
                            IslandTodoFullRow(item: item, showsDate: true)
                        }
                    }
                }
            }
        }
    }
}

/// 完整页里的一行待办：方框 + 标题 + 重要圆点（+ 日期）；右键标重要 / 删除
private struct IslandTodoFullRow: View {
    @ObservedObject private var store = IslandTodoStore.shared
    let item: IslandTodoItem
    var showsDate = false
    @State private var hovering = false

    private let calendar = Calendar.current

    var body: some View {
        HStack(spacing: 5) {
            Button {
                store.toggleDone(item.id)
            } label: {
                Image(systemName: item.isDone ? "checkmark.square.fill" : "square")
                    .font(.system(size: 10.5, weight: .semibold))
                    .foregroundStyle(item.isDone ? IslandTodoFullPalette.accent : Color.white.opacity(0.52))
            }
            .buttonStyle(.plain)
            .help(item.isDone ? "标为未完成" : "完成")
            Text(item.title)
                .font(.system(size: 10.5, weight: item.isDone ? .regular : .medium))
                .foregroundStyle(Color.white.opacity(item.isDone ? 0.42 : 0.9))
                .strikethrough(item.isDone, color: Color.white.opacity(0.35))
                .lineLimit(1)
                .truncationMode(.tail)
            if item.isImportant {
                Circle()
                    .fill(IslandTodoFullPalette.important)
                    .frame(width: 4, height: 4)
            }
            if showsDate {
                Spacer(minLength: 4)
                Text(dateLabel)
                    .font(.system(size: 9, weight: .medium))
                    .monospacedDigit()
                    .foregroundStyle(Color.white.opacity(0.4))
            }
        }
        .padding(.horizontal, 4)
        .frame(height: 16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 4, style: .continuous).fill(Color.white.opacity(hovering ? 0.07 : 0)))
        .contentShape(Rectangle())
        .onHover { hovering = $0 }
        .contextMenu {
            Button(item.isImportant ? "取消重要" : "标为重要") {
                store.setImportant(item.id, !item.isImportant)
            }
            Button("删除", role: .destructive) {
                store.remove(item.id)
            }
        }
        .help(item.title)
    }

    private var dateLabel: String {
        "\(calendar.component(.month, from: item.dueDate))月\(calendar.component(.day, from: item.dueDate))日"
    }
}
