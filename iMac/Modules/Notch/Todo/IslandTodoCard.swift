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
