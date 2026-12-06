import AppKit
import SwiftUI

// MARK: - 列定义与格式化

/// 进程表的一列：各视角共用同一份定义（标题、宽度、排序键）
struct MonitorColumn: Identifiable {
    enum Kind {
        case name, cpu, cpuTime, threads, memory, power, energy, wakeups, pid, user
        case netDown, netUp, netReceived, netSent
        case diskWrite, diskRead, diskWritten, diskReadTotal
    }

    let kind: Kind

    init(_ kind: Kind) {
        self.kind = kind
    }

    var id: Kind { kind }

    var title: String {
        switch kind {
        case .name: return "进程名称"
        case .cpu: return "% CPU"
        case .cpuTime: return "CPU 时间"
        case .threads: return "线程"
        case .memory: return "内存"
        case .power: return "功率"
        case .energy: return "累计能耗"
        case .wakeups: return "唤醒/秒"
        case .pid: return "PID"
        case .user: return "用户"
        case .netDown: return "接收速率"
        case .netUp: return "发送速率"
        case .netReceived: return "已接收"
        case .netSent: return "已发送"
        case .diskWrite: return "写入速率"
        case .diskRead: return "读取速率"
        case .diskWritten: return "已写入"
        case .diskReadTotal: return "已读取"
        }
    }

    /// 0 = 弹性宽度（只有进程名称一列）
    var width: CGFloat {
        switch kind {
        case .name: return 0
        case .cpu, .power, .cpuTime: return 84
        case .threads: return 52
        case .memory: return 92
        case .energy: return 88
        case .wakeups: return 76
        case .pid: return 56
        case .user: return 72
        case .netDown, .netUp, .diskWrite, .diskRead: return 92
        case .netReceived, .netSent, .diskWritten, .diskReadTotal: return 84
        }
    }

    var sortKey: MonitorCenterStore.SortKey {
        switch kind {
        case .name: return .name
        case .cpu: return .cpu
        case .cpuTime: return .cpuTime
        case .threads: return .threads
        case .memory: return .memory
        case .power: return .power
        case .energy: return .energy
        case .wakeups: return .wakeups
        case .pid: return .pid
        case .user: return .user
        case .netDown: return .netDown
        case .netUp: return .netUp
        case .netReceived: return .netReceived
        case .netSent: return .netSent
        case .diskWrite: return .diskWrite
        case .diskRead: return .diskRead
        case .diskWritten: return .diskWritten
        case .diskReadTotal: return .diskReadTotal
        }
    }

    /// 每个视角只放本视角的读数（与活动监视器同一思路）：CPU 里没有内存列，
    /// 内存里也没有 CPU 列。进程名称 / PID / 用户是各视角共有的。活动监视器
    /// CPU 页的「% GPU / GPU 时间」列这里没有：每进程 GPU 时间要读别的进程的
    /// 任务端口（系统 app 才有资格），普通 app 拿不到，见 ProcessDetailReader
    static let cpu: [MonitorColumn] = [
        .init(.name), .init(.cpu), .init(.cpuTime), .init(.threads), .init(.wakeups), .init(.pid), .init(.user),
    ]
    static let memory: [MonitorColumn] = [
        .init(.name), .init(.memory), .init(.threads), .init(.pid), .init(.user),
    ]
    static let energy: [MonitorColumn] = [
        .init(.name), .init(.power), .init(.energy), .init(.wakeups), .init(.pid), .init(.user),
    ]
    static let disk: [MonitorColumn] = [
        .init(.name), .init(.diskWrite), .init(.diskRead), .init(.diskWritten), .init(.diskReadTotal), .init(.pid), .init(.user),
    ]
    static let network: [MonitorColumn] = [
        .init(.name), .init(.netDown), .init(.netUp), .init(.netReceived), .init(.netSent), .init(.pid), .init(.user),
    ]

    static func columns(for tab: MonitorCenterStore.Tab) -> [MonitorColumn] {
        switch tab {
        case .cpu: return cpu
        case .memory: return memory
        case .energy: return energy
        case .disk: return disk
        case .network: return network
        }
    }
}

/// 监控中心表格里的紧凑格式（列宽有限，单位之间不留空格）
enum MonitorCenterFormat {
    /// 读不到的值的占位
    static let unavailable = "—"

    /// CPU 累计时间：1:02:03；超过一天带天数
    static func cpuTime(_ seconds: Double) -> String {
        let total = Int(max(0, seconds))
        let days = total / 86_400
        let remainder = total % 86_400
        let text = String(format: "%d:%02d:%02d", remainder / 3600, (remainder % 3600) / 60, remainder % 60)
        return days > 0 ? "\(days)天 " + text : text
    }

    /// 速率：1.2MB/秒、36KB/秒（进制 1000，与面板的 formatRate 同口径）
    static func rate(_ bytesPerSec: Double) -> String {
        if bytesPerSec >= 1_000_000_000 { return String(format: "%.1fGB/秒", bytesPerSec / 1e9) }
        if bytesPerSec >= 1_000_000 { return String(format: "%.1fMB/秒", bytesPerSec / 1e6) }
        if bytesPerSec >= 1000 { return String(format: "%.0fKB/秒", bytesPerSec / 1e3) }
        return String(format: "%.0fB/秒", bytesPerSec)
    }

    /// 功率：3.2W / 850mW / 0.4mW
    static func power(_ milliwatts: Double) -> String {
        if milliwatts >= 1000 { return String(format: "%.1fW", milliwatts / 1000) }
        if milliwatts >= 10 { return String(format: "%.0fmW", milliwatts) }
        return String(format: "%.1fmW", milliwatts)
    }

    /// 累计能耗：1.9kJ / 350J / 2.5J
    static func energy(_ joules: Double) -> String {
        if joules >= 1000 { return String(format: "%.1fkJ", joules / 1000) }
        if joules >= 10 { return String(format: "%.0fJ", joules) }
        return String(format: "%.1fJ", joules)
    }

    /// 每秒唤醒：120 / 12.3 / 0.45
    static func wakeups(_ perSecond: Double) -> String {
        if perSecond <= 0 { return "0" }
        if perSecond >= 100 { return String(format: "%.0f", perSecond) }
        if perSecond >= 10 { return String(format: "%.1f", perSecond) }
        return String(format: "%.2f", perSecond)
    }

    /// 纵轴上限：不小于该值的 1 / 2 / 5 × 10ⁿ（曲线不会被削顶，也不至于
    /// 压成一条线）。阈值必须卡在档位本身上——写成 <3 取 2 的话，25 会取到 20
    static func niceScale(_ value: Double) -> Double {
        guard value > 0 else { return 1 }
        let base = pow(10, floor(log10(value)))
        switch value / base {
        case ...1: return base
        case ...2: return 2 * base
        case ...5: return 5 * base
        default: return 10 * base
        }
    }
}

// MARK: - 页面

/// 监控维护中心的「监控中心」页：全量进程表（CPU / 内存 / 能耗 / 磁盘 / 网络
/// 五个视角）+ 底部系统实时图。按活动监视器的功能面做；读数的来源与权限
/// 边界见 ProcessDetailReader，采样只在页可见时进行（MonitorCenterStore）。
/// 铺满主区并顶对齐：主区是 ZStack，默认居中会把内容推到窗口中间
struct MonitorCenterView: View {
    @ObservedObject var store: MonitorCenterStore

    var body: some View {
        VStack(spacing: 10) {
            MonitorCenterToolbar(store: store)
            MonitorProcessTable(store: store)
            MonitorSystemStrip(store: store)
        }
        .padding(.top, 8)
        // 底部留边：窗口是 fullSizeContentView，内容贴到底会被窗口圆角裁掉
        .padding(.bottom, 16)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
    }
}

// MARK: - 顶部：视角 / 范围 / 搜索

private struct MonitorCenterToolbar: View {
    @ObservedObject var store: MonitorCenterStore
    @Namespace private var highlight
    @Environment(\.dsExpressive) private var expressive
    @FocusState private var focused: Bool

    var body: some View {
        HStack(spacing: 6) {
            // 视角切换：选中块是一颗模块色渐变胶囊，在视角间滑动
            HStack(spacing: 2) {
                ForEach(MonitorCenterStore.Tab.allCases) { tab in
                    let active = store.tab == tab
                    Button {
                        store.selectTab(tab)
                    } label: {
                        Text(tab.rawValue)
                            .font(.system(size: 13, weight: active ? .semibold : .regular))
                            .foregroundStyle(active ? Color.white : Color.primary)
                            .padding(.horizontal, 14)
                            .padding(.vertical, 6)
                            .background {
                                if active {
                                    Capsule()
                                        .fill(LinearGradient(colors: CMM.gradient, startPoint: .top, endPoint: .bottom))
                                        .matchedGeometryEffect(id: "tab", in: highlight)
                                }
                            }
                            .contentShape(Capsule())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("\(tab.rawValue) 视角")
                    .accessibilityAddTraits(active ? .isSelected : AccessibilityTraits())
                }
            }
            .animation(expressive ? DS.Motion.glide : nil, value: store.tab)

            Spacer(minLength: 8)

            scopeMenu
            searchField
            quitButton
        }
    }

    /// 选中行后的快捷操作；没有选中行、或该进程不允许退出时禁用。
    /// 温和退出与强制退出共用右键菜单的安全边界（iMac 自己和其它用户不碰）
    private var quitButton: some View {
        let access = store.selectedRow.map { MonitorProcessActions.quitAccess(for: $0.entry) }
        return Button {
            guard let selectedRow = store.selectedRow else { return }
            MonitorProcessActions.quit(selectedRow.entry)
        } label: {
            HStack(spacing: 5) {
                Image(systemName: "rectangle.portrait.and.arrow.right")
                    .font(.system(size: 11))
                Text("退出进程")
                    .font(.system(size: 12))
            }
            .foregroundStyle(.primary)
            .padding(.horizontal, 11)
            .padding(.vertical, 6)
            .background(Capsule().fill(CMM.pill))
        }
        .buttonStyle(DSPressButtonStyle(scale: 0.95))
        .disabled(access == nil || access == .unavailable)
        .opacity(access == .unavailable || access == nil ? 0.4 : 1)
        .help(quitHelp(access))
        .accessibilityLabel("退出选中的进程")
    }

    private func quitHelp(_ access: MonitorProcessActions.QuitAccess?) -> String {
        switch access {
        case .none:
            return "先在进程表中选择一行"
        case .unavailable:
            return "iMac 自己和其它用户的进程不能从这里退出"
        case .app:
            return "请求选中的应用正常退出；未保存的更改仍由应用自己处理"
        case .userProcess:
            return "退出选中的后台进程（会先确认）"
        }
    }

    /// 显示范围（与活动监视器的「显示」菜单同一思路）
    private var scopeMenu: some View {
        Menu {
            ForEach(MonitorCenterStore.Scope.allCases) { scope in
                Button {
                    store.selectScope(scope)
                } label: {
                    if store.scope == scope {
                        Label(scope.rawValue, systemImage: "checkmark")
                    } else {
                        Text(scope.rawValue)
                    }
                }
            }
        } label: {
            HStack(spacing: 5) {
                Text(store.scope.rawValue)
                Image(systemName: "chevron.down")
                    .font(.system(size: 9, weight: .bold))
                    .accessibilityHidden(true)
            }
            .font(.system(size: 12))
            .foregroundStyle(.primary)
            .padding(.horizontal, 11)
            .padding(.vertical, 6)
            .background(Capsule().fill(CMM.pill))
        }
        // 默认的菜单按钮带一圈系统描边，与旁边的胶囊不是一路
        .menuStyle(.borderlessButton)
        .menuIndicator(.hidden)
        .fixedSize()
        .accessibilityLabel("显示范围：\(store.scope.rawValue)")
    }

    private var searchField: some View {
        HStack(spacing: 6) {
            Image(systemName: "magnifyingglass")
                .font(.system(size: 11))
                .foregroundStyle(focused ? CMM.accent : CMM.textSub)
                .accessibilityHidden(true)
            TextField("搜索进程或 PID", text: Binding(
                get: { store.searchText },
                set: { store.search($0) }
            ))
            .textFieldStyle(.plain)
            .font(.system(size: 12))
            .foregroundStyle(.primary)
            .focused($focused)
            .frame(width: 128)
            .accessibilityLabel("搜索进程")
            if !store.searchText.isEmpty {
                Button {
                    store.search("")
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .font(.system(size: 12))
                        .foregroundStyle(CMM.textSub)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("清除搜索")
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 6)
        // 聚焦：纸片提亮 + 模块色光环 + 同色描边
        .background {
            Capsule()
                .fill(focused ? CMM.cardHover : CMM.card)
                .shadow(color: focused ? CMM.halo.opacity(0.35) : .clear, radius: focused ? 7 : 0)
        }
        .overlay {
            Capsule().strokeBorder(focused ? CMM.accent.opacity(0.75) : CMM.cardBorder, lineWidth: focused ? 1.5 : 1)
        }
        .dsAnimate(DS.Motion.quick, value: focused)
    }
}

// MARK: - 进程表

private struct MonitorProcessTable: View {
    @ObservedObject var store: MonitorCenterStore
    @State private var hoveredID: String?
    @State private var detailRow: ProcessRow?

    /// 行高：比活动监视器略宽松，比原来的 26 紧凑——同样高度多显示几行
    private let rowHeight: CGFloat = 22

    private var columns: [MonitorColumn] { MonitorColumn.columns(for: store.tab) }

    var body: some View {
        VStack(spacing: 0) {
            header
            Rectangle().fill(CMM.divider).frame(height: 1)
            if store.rows.isEmpty {
                emptyState
            } else {
                list
            }
        }
        .frame(maxHeight: .infinity)
        .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(CMM.card))
        .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(CMM.cardBorder))
        .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
        .popover(item: $detailRow, arrowEdge: .bottom) { row in
            MonitorProcessDetail(row: row, totalMemory: store.stats.snapshot.memoryTotal)
        }
    }

    // MARK: 列头

    private var header: some View {
        HStack(spacing: 0) {
            ForEach(columns) { column in
                let active = store.sortKey == column.sortKey
                Button {
                    store.toggleSort(column.sortKey)
                } label: {
                    HStack(spacing: 3) {
                        Text(column.title)
                        if active {
                            Image(systemName: store.ascending ? "chevron.up" : "chevron.down")
                                .font(.system(size: 8, weight: .bold))
                                .accessibilityHidden(true)
                        }
                    }
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(active ? CMM.accent : CMM.textSub)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .columnFrame(column)
                .accessibilityLabel("\(column.title)，\(active ? (store.ascending ? "升序" : "降序") : "未排序")")
            }
        }
        // 与行对齐：行是 4（外）+ 14（内）的左右留白
        .padding(.horizontal, 18)
        .frame(height: 26)
    }

    // MARK: 行

    private var list: some View {
        ScrollView {
            LazyVStack(spacing: 0) {
                // 内存条按当前列表里最大的那一行取满：同列里谁大谁小一眼可见
                let peakMemory = store.rows.map(\.entry.memoryBytes).max() ?? 1
                ForEach(Array(store.rows.enumerated()), id: \.element.id) { index, row in
                    MonitorProcessRow(
                        row: row, columns: columns, peakMemory: peakMemory,
                        hovered: hoveredID == row.id, selected: store.selectedID == row.id
                    )
                    .frame(height: rowHeight)
                    .background(index.isMultiple(of: 2) ? CMM.zebra : Color.clear)
                    .contentShape(Rectangle())
                    .onTapGesture { store.toggleSelection(row) }
                    .onTapGesture(count: 2) { detailRow = row }
                    .onHover { inside in
                        if inside {
                            hoveredID = row.id
                        } else if hoveredID == row.id {
                            hoveredID = nil
                        }
                    }
                    .contextMenu { contextMenu(for: row) }
                }
            }
            .padding(.vertical, 3)
        }
        .scrollIndicators(.hidden)
    }

    @ViewBuilder
    private func contextMenu(for row: ProcessRow) -> some View {
        let access = MonitorProcessActions.quitAccess(for: row.entry)
        Button("显示简介") { detailRow = row }
        Button("在 Finder 中显示") { MonitorProcessActions.revealInFinder(row.entry) }
        if access != .unavailable {
            Divider()
            Button("退出") { MonitorProcessActions.quit(row.entry) }
            Button("强制退出…", role: .destructive) { MonitorProcessActions.forceQuit(row.entry) }
        }
    }

    // MARK: 空态

    @ViewBuilder
    private var emptyState: some View {
        if store.searchText.isEmpty && store.scope == .all {
            VStack(spacing: 10) {
                ProgressView()
                    .controlSize(.small)
                Text("正在读取进程…")
                    .font(.system(size: 12))
                    .foregroundStyle(CMM.textSub)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
            VStack(spacing: 6) {
                Image(systemName: "magnifyingglass")
                    .font(.system(size: 20))
                    .foregroundStyle(CMM.textDim)
                    .accessibilityHidden(true)
                Text("没有匹配的进程")
                    .font(.system(size: 13))
                Text("换个关键词，或把显示范围改回「全部进程」")
                    .font(.system(size: 12))
                    .foregroundStyle(CMM.textSub)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }
}

private struct MonitorProcessRow: View {
    let row: ProcessRow
    let columns: [MonitorColumn]
    let peakMemory: Int64
    let hovered: Bool
    let selected: Bool

    var body: some View {
        HStack(spacing: 0) {
            ForEach(columns) { column in
                content(column.kind).columnFrame(column)
            }
        }
        .padding(.horizontal, 14)
        .frame(maxHeight: .infinity)
        .background(
            RoundedRectangle(cornerRadius: 6, style: .continuous)
                .fill(selected ? CMM.accent.opacity(0.18) : (hovered ? CMM.hoverFill : Color.clear))
        )
        .padding(.horizontal, 4)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(accessibilityText)
    }

    @ViewBuilder
    private func content(_ kind: MonitorColumn.Kind) -> some View {
        switch kind {
        case .name:
            nameCell
        case .cpu:
            meter(
                fraction: row.entry.cpuPercent / 100,
                value: String(format: "%.1f", row.entry.cpuPercent),
                tint: row.entry.cpuPercent >= 90
                    ? CMM.red
                    : (row.entry.cpuPercent >= 50 ? CMM.orange : CMM.accentVivid)
            )
        case .memory:
            meter(
                fraction: Double(row.entry.memoryBytes) / Double(max(1, peakMemory)),
                value: formatBytes(row.entry.memoryBytes),
                tint: CMM.accentVivid
            )
        case .cpuTime:
            text(MonitorCenterFormat.cpuTime(row.entry.cpuSeconds))
        case .threads:
            text(row.threads.map(String.init) ?? MonitorCenterFormat.unavailable, dim: row.threads == nil)
        case .power:
            text(row.powerMilliwatts.map(MonitorCenterFormat.power) ?? MonitorCenterFormat.unavailable, dim: row.powerMilliwatts == nil)
        case .energy:
            text(row.energyJoules.map(MonitorCenterFormat.energy) ?? MonitorCenterFormat.unavailable, dim: row.energyJoules == nil)
        case .wakeups:
            text(row.wakeupsPerSec.map(MonitorCenterFormat.wakeups) ?? MonitorCenterFormat.unavailable, dim: row.wakeupsPerSec == nil)
        case .pid:
            text(String(row.entry.mainPID))
        case .user:
            Text(row.user)
                .font(.system(size: 12))
                .foregroundStyle(CMM.textSub)
                .lineLimit(1)
                .truncationMode(.head)
        case .netDown:
            rate(row.netInPerSec)
        case .netUp:
            rate(row.netOutPerSec)
        case .netReceived:
            bytes(row.netReceived)
        case .netSent:
            bytes(row.netSent)
        case .diskWrite:
            rate(row.diskWritePerSec)
        case .diskRead:
            rate(row.diskReadPerSec)
        case .diskWritten:
            bytes(row.diskWriteBytes)
        case .diskReadTotal:
            bytes(row.diskReadBytes)
        }
    }

    private var nameCell: some View {
        HStack(spacing: 7) {
            Image(nsImage: ProcessIconCache.icon(for: row.entry))
                .resizable()
                .scaledToFit()
                .frame(width: 16, height: 16)
                .accessibilityHidden(true)
            Text(row.entry.name)
                .font(.system(size: 12))
                .lineLimit(1)
                .truncationMode(.tail)
            // 合并组：×N 提示同程序多进程（CPU / 内存是组内求和值）
            if row.entry.processCount > 1 {
                Text("×\(row.entry.processCount)")
                    .font(.system(size: 10).monospacedDigit())
                    .foregroundStyle(CMM.textSub)
            }
        }
    }

    /// 数值胶囊：底上一条按比例填充的细条，数字右对齐
    private func meter(fraction: Double, value: String, tint: Color) -> some View {
        ZStack(alignment: .leading) {
            Capsule().fill(CMM.trackStrong)
            Capsule()
                .fill(tint.opacity(0.50))
                .frame(width: 68 * CGFloat(max(0, min(1, fraction))))
            Text(value)
                .font(.system(size: 12).monospacedDigit())
                .foregroundStyle(.primary)
                .frame(maxWidth: .infinity, alignment: .trailing)
        }
        .frame(height: 15)
    }

    private func text(_ value: String, dim: Bool = false) -> some View {
        Text(value)
            .font(.system(size: 12).monospacedDigit())
            .foregroundStyle(dim ? CMM.textDim : Color.primary)
    }

    private func rate(_ value: Double?) -> some View {
        text(value.map(MonitorCenterFormat.rate) ?? MonitorCenterFormat.unavailable, dim: value == nil)
    }

    private func bytes(_ value: Int64?) -> some View {
        text(value.map { formatBytes($0) } ?? MonitorCenterFormat.unavailable, dim: value == nil)
    }

    private func bytes(_ value: UInt64?) -> some View {
        text(value.map { formatBytes(Int64($0)) } ?? MonitorCenterFormat.unavailable, dim: value == nil)
    }

    /// 整行是一个可访问元素：名称 + 各列读数
    private var accessibilityText: String {
        var parts = [
            "\(row.entry.name)，CPU \(String(format: "%.1f", row.entry.cpuPercent))%，内存 \(formatBytes(row.entry.memoryBytes))",
            "PID \(row.entry.mainPID)",
        ]
        if let threads = row.threads {
            parts.append("线程 \(threads)")
        }
        if let power = row.powerMilliwatts {
            parts.append("功率 \(MonitorCenterFormat.power(power))")
        }
        return parts.joined(separator: "，")
    }
}

// MARK: - 列宽（列头与单元格共用）

private extension View {
    /// 按列定义定宽：固定列右对齐，进程名称占满剩余宽度
    func columnFrame(_ column: MonitorColumn) -> some View {
        frame(width: column.width == 0 ? nil : column.width, alignment: column.width == 0 ? .leading : .trailing)
            .frame(maxWidth: column.width == 0 ? .infinity : nil, alignment: .leading)
    }
}

// MARK: - 底部：系统实时图 + 读数

/// 一行高的统计条：标题与副题 | 曲线 | 2×2 读数（「标签 值」单行排法——
/// 上下叠放时两行要 70pt，超出条的内高，第二行会被窗口下沿裁掉）。压到 84pt，
/// 高度让给进程表
private struct MonitorSystemStrip: View {
    @ObservedObject var store: MonitorCenterStore

    private struct Stat {
        var value: String
        var label: String
        var color: Color
    }

    var body: some View {
        HStack(spacing: 14) {
            VStack(alignment: .leading, spacing: 3) {
                Text(title)
                    .font(.system(size: 13, weight: .semibold))
                Text(subtitle)
                    .font(.system(size: 11).monospacedDigit())
                    .foregroundStyle(subtitleColor)
                    .lineLimit(1)
            }
            .frame(width: 160, alignment: .leading)
            MonitorSystemGraph(
                tab: store.tab, series: store.series, liveStart: store.liveStart,
                scale: scale, scaleLabel: scaleLabel
            )
            LazyVGrid(
                columns: [GridItem(.flexible(minimum: 108), alignment: .leading), GridItem(.flexible(minimum: 108), alignment: .leading)],
                alignment: .leading,
                spacing: 8
            ) {
                let stats = self.stats
                ForEach(stats.indices, id: \.self) { index in
                    // 基线对齐：10pt 的标签与 15pt 的数值坐在同一条线上
                    HStack(alignment: .firstTextBaseline, spacing: 6) {
                        Text(stats[index].label)
                            .font(.system(size: 10))
                            .foregroundStyle(CMM.textSub)
                            .lineLimit(1)
                        Spacer(minLength: 0)
                        Text(stats[index].value)
                            .font(.system(size: 15, weight: .semibold).monospacedDigit())
                            .foregroundStyle(stats[index].color)
                            .lineLimit(1)
                            .minimumScaleFactor(0.7)
                    }
                    .frame(height: 20)
                }
            }
            .frame(width: 228)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 12)
        .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(CMM.card))
        .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(CMM.cardBorder))
        .frame(height: 84)
    }

    private var title: String {
        switch store.tab {
        case .cpu: return "CPU 负载"
        case .memory: return "内存用量"
        case .energy: return "GPU 利用率"
        case .network: return "网络吞吐"
        case .disk: return "磁盘活动"
        }
    }

    private var subtitleColor: Color {
        guard store.tab == .memory else { return CMM.textSub }
        switch store.stats.snapshot.memoryPressureLevel {
        case 4: return CMM.red
        case 2: return CMM.orange
        default: return CMM.green
        }
    }

    private var subtitle: String {
        let snapshot = store.stats.snapshot
        switch store.tab {
        case .cpu:
            return "用户 \(percent(snapshot.cpuUserUsage))% · 系统 \(percent(snapshot.cpuSystemUsage))%"
        case .memory:
            let pressure: String
            switch snapshot.memoryPressureLevel {
            case 4: pressure = "危险"
            case 2: pressure = "警告"
            default: pressure = "正常"
            }
            return "共 \(formatBytes(snapshot.memoryTotal)) · 压力\(pressure)"
        case .energy:
            let gpu = store.stats.gpu
            return "渲染 \(percent(gpu?.renderer ?? 0))% · 分块 \(percent(gpu?.tiler ?? 0))%"
        case .network:
            return "↓ \(MonitorCenterFormat.rate(snapshot.networkDownBytesPerSec))  ↑ \(MonitorCenterFormat.rate(snapshot.networkUpBytesPerSec))"
        case .disk:
            return "读 \(diskRate(\.diskRead)) · 写 \(diskRate(\.diskWrite))"
        }
    }

    /// 纵轴上限：比例尺类固定 1，速率类按窗口内的峰值取整档
    private var scale: Double {
        let live = store.series.dropFirst(store.liveStart)
        switch store.tab {
        case .cpu, .memory, .energy: return 1
        case .network: return MonitorCenterFormat.niceScale(store.series.map { max($0.netDown, $0.netUp) }.max() ?? 1)
        case .disk: return MonitorCenterFormat.niceScale(live.map { max($0.diskRead, $0.diskWrite) }.max() ?? 1)
        }
    }

    private var scaleLabel: String {
        switch store.tab {
        case .cpu, .energy: return "100%"
        case .memory: return formatBytes(store.stats.snapshot.memoryTotal)
        case .network, .disk: return MonitorCenterFormat.rate(scale)
        }
    }

    private var stats: [Stat] {
        let snapshot = store.stats.snapshot
        switch store.tab {
        case .cpu:
            let idle = max(0, 100 - percent(snapshot.cpuUserUsage) - percent(snapshot.cpuSystemUsage))
            return [
                Stat(value: "\(idle)%", label: "空闲", color: CMM.green),
                Stat(value: gpuPercent, label: "GPU", color: CMM.pink),
                Stat(value: "\(store.stats.processCount)", label: "进程", color: CMM.accent),
                Stat(value: "\(store.stats.threadCount)", label: "线程", color: CMM.accent),
            ]
        case .memory:
            // 可用 = 总量 − 已用（已用的口径是总量减去空闲 / 推测 / 不活跃页，
            // 剩下的都能被新分配直接拿来用）
            return [
                Stat(value: formatBytes(snapshot.memoryUsed), label: "已使用", color: CMM.accent),
                Stat(value: formatBytes(max(0, snapshot.memoryTotal - snapshot.memoryUsed)), label: "可用", color: CMM.green),
                Stat(value: formatBytes(snapshot.memoryCompressed), label: "已压缩", color: CMM.pink),
                Stat(value: formatBytes(snapshot.swapUsed), label: "交换", color: CMM.textSub),
            ]
        case .energy:
            let gpu = store.stats.gpu
            return [
                Stat(value: gpuPercent, label: "整体利用", color: CMM.pink),
                Stat(value: gpu?.memoryInUse.map { formatBytes(Int64($0)) } ?? MonitorCenterFormat.unavailable, label: "显存占用", color: CMM.accent),
                Stat(value: gpu?.memoryAllocated.map { formatBytes(Int64($0)) } ?? MonitorCenterFormat.unavailable, label: "显存分配", color: CMM.textSub),
                Stat(value: MonitorCenterFormat.power(store.stats.powerMilliwatts), label: "进程功率", color: CMM.orange),
            ]
        case .network:
            let active = store.rows.filter { ($0.netInPerSec ?? 0) > 0 || ($0.netOutPerSec ?? 0) > 0 }.count
            return [
                Stat(value: MonitorCenterFormat.rate(snapshot.networkDownBytesPerSec), label: "下行", color: CMM.green),
                Stat(value: MonitorCenterFormat.rate(snapshot.networkUpBytesPerSec), label: "上行", color: CMM.orange),
                Stat(value: "\(active)", label: "收发中的进程", color: CMM.accent),
            ]
        case .disk:
            let active = store.rows.filter { ($0.diskReadPerSec ?? 0) > 0 || ($0.diskWritePerSec ?? 0) > 0 }.count
            return [
                Stat(value: diskRate(\.diskRead), label: "读取", color: CMM.cyan),
                Stat(value: diskRate(\.diskWrite), label: "写入", color: CMM.orange),
                Stat(value: "\(active)", label: "读写中的进程", color: CMM.accent),
                Stat(value: formatBytes(snapshot.diskFree), label: "启动卷可用", color: CMM.accent),
            ]
        }
    }

    private var gpuPercent: String {
        store.stats.gpu.map { "\(Int(($0.utilization * 100).rounded()))%" } ?? MonitorCenterFormat.unavailable
    }

    private func percent(_ fraction: Double) -> Int {
        Int((fraction * 100).rounded())
    }

    /// 系统磁盘速率只有现采的点才有：没有历史可补
    private func diskRate(_ value: KeyPath<MonitorSeriesPoint, Double>) -> String {
        store.series.last.map { MonitorCenterFormat.rate($0[keyPath: value]) } ?? MonitorCenterFormat.unavailable
    }
}

/// 底部曲线：随视角切换内容（CPU / 内存 / GPU 是面积，网络 / 磁盘是速率线）
private struct MonitorSystemGraph: View {
    let tab: MonitorCenterStore.Tab
    let series: [MonitorSeriesPoint]
    /// 现采的第一个点在这段曲线里的下标。磁盘活动与 GPU 没有历史可补，
    /// 只画现采的这一段
    let liveStart: Int
    /// 纵轴上限：比例尺类为 1（值 0–1），速率类为字节/秒
    let scale: Double
    let scaleLabel: String

    var body: some View {
        Canvas { context, size in
            for fraction in [0.25, 0.5, 0.75] {
                var grid = Path()
                grid.move(to: CGPoint(x: 0, y: size.height * fraction))
                grid.addLine(to: CGPoint(x: size.width, y: size.height * fraction))
                context.stroke(grid, with: .color(CMM.track), lineWidth: 0.5)
            }
            guard series.count > 1 else { return }
            let step = size.width / CGFloat(series.count - 1)
            let liveOnly = tab == .disk || tab == .energy
            let start = liveOnly ? min(max(0, liveStart), series.count - 1) : 0
            guard series.count - start > 1 else { return }

            // value 把一个点归一到 0–1
            func curve(_ value: (MonitorSeriesPoint) -> Double) -> Path {
                var path = Path()
                for (index, point) in series.enumerated() where index >= start {
                    let normalized = max(0, min(1, value(point)))
                    let vertex = CGPoint(x: CGFloat(index) * step, y: size.height * (1 - CGFloat(normalized)))
                    if index == start {
                        path.move(to: vertex)
                    } else {
                        path.addLine(to: vertex)
                    }
                }
                return path
            }
            func area(_ line: Path) -> Path {
                var filled = line
                filled.addLine(to: CGPoint(x: size.width, y: size.height))
                filled.addLine(to: CGPoint(x: CGFloat(start) * step, y: size.height))
                filled.closeSubpath()
                return filled
            }

            switch tab {
            case .cpu:
                // 与活动监视器同一口径：下方系统态、上方用户态
                let system = curve { $0.cpuSystem }
                let user = curve { min(1, $0.cpuUser + $0.cpuSystem) }
                context.fill(area(user), with: .color(CMM.accentVivid.opacity(0.35)))
                context.stroke(user, with: .color(CMM.accentVivid), lineWidth: 1.2)
                context.fill(area(system), with: .color(CMM.red.opacity(0.60)))
                context.stroke(system, with: .color(CMM.red), lineWidth: 1.2)
            case .memory:
                // 下层联动内存，其上是其余已用，顶部留白即可用
                let total = Double(series.map(\.memoryTotal).max() ?? 1)
                let wired = curve { Double($0.memoryWired) / total }
                let used = curve { Double($0.memoryUsed) / total }
                context.fill(area(used), with: .color(CMM.accentVivid.opacity(0.30)))
                context.stroke(used, with: .color(CMM.accentVivid), lineWidth: 1.2)
                context.fill(area(wired), with: .color(CMM.orange.opacity(0.55)))
                context.stroke(wired, with: .color(CMM.orange), lineWidth: 1.2)
            case .energy:
                let line = curve { $0.gpu }
                context.fill(area(line), with: .color(CMM.pink.opacity(0.30)))
                context.stroke(line, with: .color(CMM.pink), lineWidth: 1.2)
            case .network:
                let down = curve { $0.netDown / scale }
                let up = curve { $0.netUp / scale }
                context.fill(area(down), with: .color(CMM.green.opacity(0.25)))
                context.stroke(down, with: .color(CMM.green), lineWidth: 1.2)
                context.stroke(up, with: .color(CMM.orange), lineWidth: 1.2)
            case .disk:
                context.stroke(curve { $0.diskRead / scale }, with: .color(CMM.cyan), lineWidth: 1.2)
                context.stroke(curve { $0.diskWrite / scale }, with: .color(CMM.orange), lineWidth: 1.2)
            }
        }
        // 纵轴刻度：比例尺类是 100% / 总量，速率类是取整后的峰值档
        .overlay(alignment: .topTrailing) {
            Text(scaleLabel)
                .font(.system(size: 9).monospacedDigit())
                .foregroundStyle(CMM.textDim)
                .padding(.trailing, 2)
        }
        .accessibilityHidden(true)
    }
}

// MARK: - 进程简介（弹窗）

private struct MonitorProcessDetail: View {
    let row: ProcessRow
    let totalMemory: Int64

    private var access: MonitorProcessActions.QuitAccess {
        MonitorProcessActions.quitAccess(for: row.entry)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(alignment: .top, spacing: 10) {
                Image(nsImage: ProcessIconCache.icon(for: row.entry))
                    .resizable()
                    .scaledToFit()
                    .frame(width: 36, height: 36)
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 3) {
                    Text(row.entry.name)
                        .font(.system(size: 15, weight: .semibold))
                        .lineLimit(2)
                    Text(kindText)
                        .font(.system(size: 12))
                        .foregroundStyle(CMM.textSub)
                }
                Spacer(minLength: 0)
            }

            LazyVGrid(
                columns: [
                    GridItem(.fixed(72), alignment: .leading),
                    GridItem(.flexible(), alignment: .leading),
                ],
                alignment: .leading,
                spacing: 8
            ) {
                field("进程 ID", row.entry.processCount > 1
                    ? "\(row.entry.mainPID)（共 \(row.entry.processCount) 个）"
                    : String(row.entry.mainPID))
                field("用户", row.user)
                field("线程", row.threads.map(String.init) ?? MonitorCenterFormat.unavailable)
                field("CPU 时间", MonitorCenterFormat.cpuTime(row.entry.cpuSeconds))
                field("内存", memoryText)
                field("功率", powerText)
                field("唤醒", row.wakeupsPerSec.map { "\(MonitorCenterFormat.wakeups($0))/秒" } ?? MonitorCenterFormat.unavailable)
                field("磁盘", pair(row.diskReadBytes.map(Int64.init), row.diskWriteBytes.map(Int64.init), "读", "写"))
                field("网络", pair(row.netReceived, row.netSent, "收", "发"))
            }

            VStack(alignment: .leading, spacing: 3) {
                Text("位置")
                    .font(.system(size: 12))
                    .foregroundStyle(CMM.textSub)
                Text(row.entry.bundlePath ?? row.entry.executablePath)
                    .font(.system(size: 11).monospaced())
                    .lineLimit(3)
                    .truncationMode(.middle)
                    .textSelection(.enabled)
            }

            HStack {
                Button("在 Finder 中显示") {
                    MonitorProcessActions.revealInFinder(row.entry)
                }
                Spacer()
                if access != .unavailable {
                    Button("退出") {
                        MonitorProcessActions.quit(row.entry)
                    }
                    Button("强制退出…", role: .destructive) {
                        MonitorProcessActions.forceQuit(row.entry)
                    }
                }
            }
        }
        .padding(16)
        .frame(width: 380)
        // 自带主题底（墨纸 + 色晕）：不依赖弹窗材质的明暗，浅色深色都读得清
        .themedSurface(.systemcare, haloStrength: 0.6)
    }

    private var kindText: String {
        if row.isSelf { return "iMac 自身" }
        return row.entry.isApp ? "应用" : "后台进程"
    }

    private var memoryText: String {
        guard totalMemory > 0 else { return formatBytes(row.entry.memoryBytes) }
        let share = Double(row.entry.memoryBytes) / Double(totalMemory) * 100
        return "\(formatBytes(row.entry.memoryBytes))（\(String(format: "%.1f", share))%）"
    }

    /// 当前功率 + 启动以来累计；别的用户的进程读不到
    private var powerText: String {
        guard let power = row.powerMilliwatts, let energy = row.energyJoules else {
            return MonitorCenterFormat.unavailable
        }
        return "\(MonitorCenterFormat.power(power)) · 累计 \(MonitorCenterFormat.energy(energy))"
    }

    /// 「读 X · 写 Y」这样的两项合计；读不到（别的用户的进程）只给占位
    private func pair(_ first: Int64?, _ second: Int64?, _ firstLabel: String, _ secondLabel: String) -> String {
        guard let first, let second else { return MonitorCenterFormat.unavailable }
        return "\(firstLabel) \(formatBytes(first)) · \(secondLabel) \(formatBytes(second))"
    }

    @ViewBuilder
    private func field(_ label: String, _ value: String) -> some View {
        Text(label)
            .font(.system(size: 12))
            .foregroundStyle(CMM.textSub)
        Text(value)
            .font(.system(size: 12).monospacedDigit())
            .lineLimit(1)
            .textSelection(.enabled)
    }
}
