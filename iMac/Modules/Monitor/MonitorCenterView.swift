import AppKit
import SwiftUI

// MARK: - 列定义与格式化

/// 进程表的一列：四个视角共用同一份定义（标题、宽度、排序键）
struct MonitorColumn: Identifiable {
    enum Kind {
        case name, cpu, cpuTime, threads, memory, pid, user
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
        case .cpu: return 96
        case .cpuTime: return 84
        case .threads: return 52
        case .memory: return 88
        case .pid: return 56
        case .user: return 72
        case .netDown, .netUp, .diskWrite, .diskRead: return 92
        case .netReceived, .netSent, .diskWritten, .diskReadTotal: return 80
        }
    }

    var sortKey: MonitorCenterStore.SortKey {
        switch kind {
        case .name: return .name
        case .cpu: return .cpu
        case .cpuTime: return .cpuTime
        case .threads: return .threads
        case .memory: return .memory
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

    static let cpu: [MonitorColumn] = [
        .init(.name), .init(.cpu), .init(.cpuTime), .init(.threads), .init(.memory), .init(.pid), .init(.user),
    ]
    static let memory: [MonitorColumn] = [
        .init(.name), .init(.memory), .init(.cpu), .init(.threads), .init(.pid), .init(.user),
    ]
    static let network: [MonitorColumn] = [
        .init(.name), .init(.netDown), .init(.netUp), .init(.netReceived), .init(.netSent), .init(.pid),
    ]
    static let disk: [MonitorColumn] = [
        .init(.name), .init(.diskWrite), .init(.diskRead), .init(.diskWritten), .init(.diskReadTotal), .init(.pid),
    ]

    static func columns(for tab: MonitorCenterStore.Tab) -> [MonitorColumn] {
        switch tab {
        case .cpu: return cpu
        case .memory: return memory
        case .network: return network
        case .disk: return disk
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

/// 监控中心的语义色（状态色沿用 CMM）
private enum MonitorCenterTint {
    static let warm = Color(red: 0.98, green: 0.60, blue: 0.25)
    static let hot = Color(red: 1.0, green: 0.42, blue: 0.36)
    static let cool = Color(red: 0.40, green: 0.85, blue: 0.95)
    static let violet = Color(red: 0.80, green: 0.55, blue: 1.0)
}

// MARK: - 页面

/// 监控维护中心的「监控中心」页：全量进程表（CPU / 内存 / 网络 / 磁盘四个视角）
/// + 底部系统实时图。按活动监视器的功能面做；读数的来源与权限边界见
/// ProcessDetailReader，采样只在页可见时进行（MonitorCenterStore）
struct MonitorCenterView: View {
    @ObservedObject var store: MonitorCenterStore

    var body: some View {
        VStack(spacing: 10) {
            MonitorCenterToolbar(store: store)
            MonitorProcessTable(store: store)
            MonitorSystemStrip(store: store)
        }
        .padding(.top, 6)
    }
}

// MARK: - 顶部：视角 / 范围 / 搜索

private struct MonitorCenterToolbar: View {
    @ObservedObject var store: MonitorCenterStore

    var body: some View {
        HStack(spacing: 10) {
            ForEach(MonitorCenterStore.Tab.allCases) { tab in
                let active = store.tab == tab
                Button {
                    withAnimation(.easeInOut(duration: 0.18)) { store.selectTab(tab) }
                } label: {
                    Text(tab.rawValue)
                        .font(.system(size: 13, weight: active ? .semibold : .regular))
                        .foregroundStyle(.white)
                        .padding(.horizontal, 14)
                        .padding(.vertical, 6)
                        .background(Capsule().fill(active ? CMM.accent : Color.white.opacity(0.10)))
                }
                .buttonStyle(.plain)
                .accessibilityLabel("\(tab.rawValue) 视角")
                .accessibilityAddTraits(active ? .isSelected : AccessibilityTraits())
            }

            Spacer(minLength: 8)

            scopeMenu
            searchField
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
            .foregroundStyle(.white)
            .padding(.horizontal, 11)
            .padding(.vertical, 6)
            .background(Capsule().fill(Color.white.opacity(0.10)))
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
                .foregroundStyle(CMM.textSub)
                .accessibilityHidden(true)
            TextField("搜索进程或 PID", text: Binding(
                get: { store.searchText },
                set: { store.search($0) }
            ))
            .textFieldStyle(.plain)
            .font(.system(size: 12))
            .foregroundStyle(.white)
            .frame(width: 140)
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
        .background(Capsule().fill(Color.white.opacity(0.10)))
    }
}

// MARK: - 进程表

private struct MonitorProcessTable: View {
    @ObservedObject var store: MonitorCenterStore
    @State private var hoveredID: String?
    @State private var selectedID: String?
    @State private var detailRow: ProcessRow?

    private var columns: [MonitorColumn] { MonitorColumn.columns(for: store.tab) }

    var body: some View {
        VStack(spacing: 0) {
            header
            Rectangle().fill(Color.white.opacity(0.10)).frame(height: 1)
            if store.rows.isEmpty {
                emptyState
            } else {
                list
            }
        }
        .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(Color.white.opacity(0.05)))
        .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(CMM.cardBorder))
        .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
        .popover(item: $detailRow, arrowEdge: .bottom) { row in
            // 弹窗是另一个窗口：外层强制的深色环境带不过去，这里自己定
            MonitorProcessDetail(row: row, totalMemory: store.stats.snapshot.memoryTotal)
                .preferredColorScheme(.dark)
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
                    .foregroundStyle(active ? Color.white : CMM.textSub)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .columnFrame(column)
                .accessibilityLabel("\(column.title)，\(active ? (store.ascending ? "升序" : "降序") : "未排序")")
            }
        }
        // 与行对齐：行是 4（外）+ 14（内）的左右留白
        .padding(.horizontal, 18)
        .frame(height: 28)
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
                        hovered: hoveredID == row.id, selected: selectedID == row.id
                    )
                    .background(index.isMultiple(of: 2) ? Color.white.opacity(0.025) : Color.clear)
                    .contentShape(Rectangle())
                    .onTapGesture { selectedID = selectedID == row.id ? nil : row.id }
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
            .frame(maxWidth: .infinity, minHeight: 200)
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
            .frame(maxWidth: .infinity, minHeight: 200)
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
        .frame(height: 26)
        .background(
            RoundedRectangle(cornerRadius: 6, style: .continuous)
                .fill(selected ? Color.white.opacity(0.17) : (hovered ? Color.white.opacity(0.10) : Color.clear))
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
                    ? MonitorCenterTint.hot
                    : (row.entry.cpuPercent >= 50 ? MonitorCenterTint.warm : CMM.accent)
            )
        case .memory:
            meter(
                fraction: Double(row.entry.memoryBytes) / Double(max(1, peakMemory)),
                value: formatBytes(row.entry.memoryBytes),
                tint: CMM.accent
            )
        case .cpuTime:
            text(MonitorCenterFormat.cpuTime(row.entry.cpuSeconds))
        case .threads:
            text(row.threads.map(String.init) ?? MonitorCenterFormat.unavailable, dim: row.threads == nil)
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
            Capsule().fill(Color.white.opacity(0.10))
            Capsule()
                .fill(tint.opacity(0.50))
                .frame(width: 68 * CGFloat(max(0, min(1, fraction))))
            Text(value)
                .font(.system(size: 12).monospacedDigit())
                .foregroundStyle(.white)
                .frame(maxWidth: .infinity, alignment: .trailing)
        }
        .frame(height: 16)
    }

    private func text(_ value: String, dim: Bool = false) -> some View {
        Text(value)
            .font(.system(size: 12).monospacedDigit())
            .foregroundStyle(dim ? CMM.textDim : Color.white)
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

private struct MonitorSystemStrip: View {
    @ObservedObject var store: MonitorCenterStore

    var body: some View {
        HStack(alignment: .top, spacing: 18) {
            VStack(alignment: .leading, spacing: 6) {
                HStack {
                    Text(title)
                        .font(.system(size: 13, weight: .semibold))
                    Spacer()
                    Text(subtitle)
                        .font(.system(size: 11).monospacedDigit())
                        .foregroundStyle(subtitleColor)
                }
                MonitorSystemGraph(tab: store.tab, series: store.series, liveStart: store.liveStart)
                    .frame(height: 60)
            }
            .frame(maxWidth: .infinity)
            HStack(spacing: 22) {
                ForEach(stats.indices, id: \.self) { index in
                    bigStat(stats[index].value, stats[index].label, stats[index].color)
                }
            }
            .fixedSize()
        }
        .padding(14)
        .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(Color.white.opacity(0.05)))
        .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(CMM.cardBorder))
        .frame(height: 112)
    }

    private var title: String {
        switch store.tab {
        case .cpu: return "CPU 负载"
        case .memory: return "内存压力"
        case .network: return "网络吞吐"
        case .disk: return "磁盘活动"
        }
    }

    private var subtitleColor: Color {
        guard store.tab == .memory else { return CMM.textSub }
        switch store.stats.snapshot.memoryPressureLevel {
        case 4: return MonitorCenterTint.hot
        case 2: return MonitorCenterTint.warm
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
            return "压力\(pressure) · 已用 \(formatBytes(snapshot.memoryUsed))"
        case .network:
            return "↓ \(MonitorCenterFormat.rate(snapshot.networkDownBytesPerSec))  ↑ \(MonitorCenterFormat.rate(snapshot.networkUpBytesPerSec))"
        case .disk:
            return "读 \(diskRate(\.diskRead)) · 写 \(diskRate(\.diskWrite))"
        }
    }

    private var stats: [(value: String, label: String, color: Color)] {
        let snapshot = store.stats.snapshot
        switch store.tab {
        case .cpu:
            let idle = max(0, 100 - percent(snapshot.cpuUserUsage) - percent(snapshot.cpuSystemUsage))
            return [
                ("\(idle)%", "空闲", CMM.green),
                (store.stats.gpu.map { "\(Int(($0 * 100).rounded()))%" } ?? MonitorCenterFormat.unavailable, "GPU", MonitorCenterTint.violet),
                ("\(store.stats.processCount)", "进程 · 线程 \(store.stats.threadCount)", CMM.accent),
            ]
        case .memory:
            return [
                (formatBytes(snapshot.memoryUsed), "已使用 · 共 \(formatBytes(snapshot.memoryTotal))", CMM.accent),
                (formatBytes(snapshot.memoryCompressed), "已压缩", MonitorCenterTint.violet),
                (formatBytes(snapshot.swapUsed), "交换", CMM.green),
            ]
        case .network:
            return [
                (MonitorCenterFormat.rate(snapshot.networkDownBytesPerSec), "下行", CMM.green),
                (MonitorCenterFormat.rate(snapshot.networkUpBytesPerSec), "上行", MonitorCenterTint.warm),
            ]
        case .disk:
            return [
                (diskRate(\.diskRead), "读取", MonitorCenterTint.cool),
                (diskRate(\.diskWrite), "写入", MonitorCenterTint.warm),
                (formatBytes(snapshot.diskFree), "启动卷可用", CMM.accent),
            ]
        }
    }

    private func percent(_ fraction: Double) -> Int {
        Int((fraction * 100).rounded())
    }

    /// 系统磁盘速率只有现采的点才有：没有历史可补
    private func diskRate(_ value: KeyPath<MonitorSeriesPoint, Double>) -> String {
        store.series.last.map { MonitorCenterFormat.rate($0[keyPath: value]) } ?? MonitorCenterFormat.unavailable
    }
}

/// 底部曲线：随视角切换内容（CPU / 内存是分层面积，网络 / 磁盘是速率线）
private struct MonitorSystemGraph: View {
    let tab: MonitorCenterStore.Tab
    let series: [MonitorSeriesPoint]
    /// 现采的第一个点在这段曲线里的下标。磁盘活动没有历史可补，只画现采的这一段
    let liveStart: Int

    var body: some View {
        Canvas { context, size in
            for fraction in [0.25, 0.5, 0.75] {
                var grid = Path()
                grid.move(to: CGPoint(x: 0, y: size.height * fraction))
                grid.addLine(to: CGPoint(x: size.width, y: size.height * fraction))
                context.stroke(grid, with: .color(.white.opacity(0.08)), lineWidth: 0.5)
            }
            guard series.count > 1 else { return }
            let step = size.width / CGFloat(series.count - 1)
            let start = tab == .disk ? min(max(0, liveStart), series.count - 1) : 0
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
                context.fill(area(user), with: .color(CMM.accent.opacity(0.35)))
                context.stroke(user, with: .color(CMM.accent), lineWidth: 1.2)
                context.fill(area(system), with: .color(MonitorCenterTint.hot.opacity(0.60)))
                context.stroke(system, with: .color(MonitorCenterTint.hot), lineWidth: 1.2)
            case .memory:
                // 下层联动内存，其上是其余已用，顶部留白即可用
                let total = Double(series.map(\.memoryTotal).max() ?? 1)
                let wired = curve { Double($0.memoryWired) / total }
                let used = curve { Double($0.memoryUsed) / total }
                context.fill(area(used), with: .color(CMM.accent.opacity(0.30)))
                context.stroke(used, with: .color(CMM.accent), lineWidth: 1.2)
                context.fill(area(wired), with: .color(MonitorCenterTint.warm.opacity(0.55)))
                context.stroke(wired, with: .color(MonitorCenterTint.warm), lineWidth: 1.2)
            case .network:
                let scale = MonitorCenterFormat.niceScale(series.map { max($0.netDown, $0.netUp) }.max() ?? 1)
                let down = curve { $0.netDown / scale }
                let up = curve { $0.netUp / scale }
                context.fill(area(down), with: .color(CMM.green.opacity(0.25)))
                context.stroke(down, with: .color(CMM.green), lineWidth: 1.2)
                context.stroke(up, with: .color(MonitorCenterTint.warm), lineWidth: 1.2)
            case .disk:
                let scale = MonitorCenterFormat.niceScale(series[start...].map { max($0.diskRead, $0.diskWrite) }.max() ?? 1)
                context.stroke(curve { $0.diskRead / scale }, with: .color(MonitorCenterTint.cool), lineWidth: 1.2)
                context.stroke(curve { $0.diskWrite / scale }, with: .color(MonitorCenterTint.warm), lineWidth: 1.2)
            }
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
        .foregroundStyle(.white)
        // 自带底色：不依赖弹窗材质的明暗
        .background(Color(red: 0.16, green: 0.07, blue: 0.28))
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
