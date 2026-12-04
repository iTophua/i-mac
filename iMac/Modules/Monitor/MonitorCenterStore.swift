import Combine
import Foundation

/// 监控中心底部曲线的一个点（页可见时每 2s 一个）。磁盘活动与 GPU 没有
/// 历史可补，只有现采的点才有值
struct MonitorSeriesPoint: Equatable {
    var cpuUser: Double = 0
    var cpuSystem: Double = 0
    var memoryTotal: Int64 = 0
    var memoryWired: Int64 = 0
    var memoryUsed: Int64 = 0
    var netDown: Double = 0
    var netUp: Double = 0
    var diskRead: Double = 0
    var diskWrite: Double = 0
    /// GPU 整体利用率（0–1）
    var gpu: Double = 0
}

/// 监控中心的系统级读数（表下统计条用）
struct MonitorSystemStats: Equatable {
    var snapshot = MetricsSnapshot()
    /// 全量进程组数 / 其中应用数 / 线程合计（只算线程数读得到的组）
    var processCount = 0
    var appCount = 0
    var threadCount = 0
    /// GPU 系统级读数，读不到为 nil
    var gpu: GPUStats?
    /// 读得到能耗的进程（本用户）的当前功率合计（毫瓦）
    var powerMilliwatts = 0.0
}

/// 监控中心页的状态：全量进程表（范围 / 搜索 / 排序）+ 系统曲线。
///
/// 采样只在「监控维护中心停在监控中心页且窗口可见」时进行（CleanModule 调
/// setActive）：一轮 = ps 两次 fork（≈130ms CPU）+ 每进程几个 syscall，nettop
/// 另有 10s 一次；离开这页立刻停，常驻菜单栏应用不能背着这笔开销
@MainActor
final class MonitorCenterStore: ObservableObject {
    static let shared = MonitorCenterStore()

    // MARK: - 表的视角

    /// 表的视角：与活动监视器同一组（GPU 没有每进程读数，并进能耗视角看系统曲线）
    enum Tab: String, CaseIterable, Identifiable {
        case cpu = "CPU"
        case memory = "内存"
        case energy = "能耗"
        case disk = "磁盘"
        case network = "网络"

        var id: String { rawValue }

        /// 切到这一页时的默认排序（降序）
        var defaultSort: SortKey {
            switch self {
            case .cpu: return .cpu
            case .memory: return .memory
            case .energy: return .power
            case .network: return .netDown
            case .disk: return .diskWrite
            }
        }
    }

    enum Scope: String, CaseIterable, Identifiable {
        case all = "全部进程"
        case apps = "应用"
        case processes = "后台进程"

        var id: String { rawValue }
    }

    enum SortKey: CaseIterable {
        case name, cpu, cpuTime, threads, memory, power, energy, wakeups, pid, user
        case netDown, netUp, netReceived, netSent
        case diskWrite, diskRead, diskWritten, diskReadTotal
    }

    // MARK: - 状态

    /// 筛选 + 排序后的行（每次数据更新重算，视图直接渲染）
    @Published private(set) var rows: [ProcessRow] = []
    @Published private(set) var stats = MonitorSystemStats()
    @Published private(set) var series: [MonitorSeriesPoint] = []
    /// 现采的第一个点在 series 里的下标：开页时用历史补的那段没有磁盘活动与
    /// GPU 读数，这两条曲线只画现采的这一段
    @Published private(set) var liveStart = 0
    @Published private(set) var tab: Tab = .cpu
    @Published private(set) var scope: Scope = .all
    @Published private(set) var searchText = ""
    @Published private(set) var sortKey: SortKey = .cpu
    @Published private(set) var ascending = false
    /// 当前选中行（id 稳定，读数随每轮采样更新）；筛选后消失即清除选中
    @Published private(set) var selectedID: String?
    var selectedRow: ProcessRow? {
        guard let selectedID else { return nil }
        return rows.first { $0.id == selectedID }
    }

    /// 页是否在采样（自检日志用）
    private(set) var isActive = false

    private var cancellables: Set<AnyCancellable> = []
    /// nettop 固定要 1–6 秒才返回：上一轮没回来就跳过这一拍
    private var netTimer: Timer?
    private var netSampling = false
    private var netBaseline: [Int32: (bytes: ProcessNetBytes, time: Date)] = [:]
    private var netByPID: [Int32: NetRate] = [:]
    /// 系统磁盘活动的差分基线
    private var storageBaseline: (bytes: ProcessDiskBytes, time: Date)?
    /// 曲线点数：120 点 × 2s ≈ 最近 4 分钟
    private static let seriesLimit = 120

    private struct NetRate {
        var receivedPerSec: Double?
        var sentPerSec: Double?
    }

    private init() {}

    // MARK: - 用户操作

    func selectTab(_ newTab: Tab) {
        guard newTab != tab else { return }
        tab = newTab
        sortKey = newTab.defaultSort
        ascending = false
        recompute()
    }

    func toggleSelection(_ row: ProcessRow) {
        selectedID = selectedID == row.id ? nil : row.id
    }

    func selectScope(_ newScope: Scope) {
        guard newScope != scope else { return }
        scope = newScope
        recompute()
    }

    func search(_ text: String) {
        guard text != searchText else { return }
        searchText = text
        recompute()
    }

    /// 点列头：当前排序列反序，否则按这一列降序
    func toggleSort(_ key: SortKey) {
        if sortKey == key {
            ascending.toggle()
        } else {
            sortKey = key
            ascending = false
        }
        recompute()
    }

    // MARK: - 生命周期

    func setActive(_ active: Bool) {
        guard active != isActive else { return }
        isActive = active
        if active {
            MetricsCollector.shared.addConsumer(.detail)
            // 先拿历史补一段曲线，页一打开不是空白
            series = MetricsCollector.shared.history.suffix(Self.seriesLimit).map(Self.seriesPoint(from:))
            liveStart = series.count
            observe()
            startNetworkSampling()
        } else {
            cancellables.removeAll()
            netTimer?.invalidate()
            netTimer = nil
            netSampling = false
            MetricsCollector.shared.removeConsumer(.detail)
        }
    }

    private func observe() {
        let collector = MetricsCollector.shared
        collector.$census
            .receive(on: DispatchQueue.main)
            .sink { [weak self] census in self?.apply(census) }
            .store(in: &cancellables)
        collector.$latest
            .receive(on: DispatchQueue.main)
            .sink { [weak self] snapshot in self?.append(snapshot) }
            .store(in: &cancellables)
        apply(collector.census)
        if let snapshot = collector.history.last {
            append(snapshot)
        }
    }

    // MARK: - 数据更新

    private func apply(_ census: ProcessCensus) {
        stats.processCount = census.groups.count
        stats.appCount = census.groups.filter(\.isApp).count
        stats.threadCount = census.extras.values.reduce(0) { $0 + ($1.threads ?? 0) }
        stats.powerMilliwatts = census.extras.values.reduce(0) { $0 + ($1.powerMilliwatts ?? 0) }
        recompute()
    }

    /// 每 2s 一拍：记一个曲线点，顺带读 GPU 与系统磁盘活动（IOKit，微秒级）
    private func append(_ snapshot: MetricsSnapshot) {
        stats.snapshot = snapshot
        stats.gpu = ProcessDetailReader.gpuStatistics()
        var point = Self.seriesPoint(from: snapshot)
        point.gpu = stats.gpu?.utilization ?? 0
        if let bytes = ProcessDetailReader.storageBytes() {
            if let baseline = storageBaseline {
                let elapsed = max(0.5, Date().timeIntervalSince(baseline.time))
                point.diskRead = bytes.read >= baseline.bytes.read
                    ? Double(bytes.read - baseline.bytes.read) / elapsed : 0
                point.diskWrite = bytes.written >= baseline.bytes.written
                    ? Double(bytes.written - baseline.bytes.written) / elapsed : 0
            }
            storageBaseline = (bytes, Date())
        }
        series.append(point)
        if series.count > Self.seriesLimit {
            let excess = series.count - Self.seriesLimit
            series.removeFirst(excess)
            liveStart = max(0, liveStart - excess)
        }
    }

    nonisolated private static func seriesPoint(from snapshot: MetricsSnapshot) -> MonitorSeriesPoint {
        var point = MonitorSeriesPoint()
        point.cpuUser = snapshot.cpuUserUsage
        point.cpuSystem = snapshot.cpuSystemUsage
        point.memoryTotal = snapshot.memoryTotal
        point.memoryWired = snapshot.memoryWired
        point.memoryUsed = snapshot.memoryUsed
        point.netDown = snapshot.networkDownBytesPerSec
        point.netUp = snapshot.networkUpBytesPerSec
        return point
    }

    // MARK: - 每进程网络（nettop，10s 一拍）

    private func startNetworkSampling() {
        sampleNetwork()
        let timer = Timer(timeInterval: 10, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.sampleNetwork() }
        }
        RunLoop.main.add(timer, forMode: .common)
        netTimer = timer
    }

    private func sampleNetwork() {
        guard !netSampling else { return }
        netSampling = true
        Task.detached(priority: .utility) {
            let raw = ProcessDetailReader.networkBytes()
            await MainActor.run { [weak self] in
                guard let self else { return }
                self.netSampling = false
                self.applyNetwork(raw)
            }
        }
    }

    /// 速率 = 与上一拍的累计差 / 间隔。首轮没有基线先不出速率；pid 被复用
    /// 时累计会倒退，按 0 计
    private func applyNetwork(_ raw: [Int32: ProcessNetBytes]) {
        let now = Date()
        var rates: [Int32: NetRate] = [:]
        for (pid, bytes) in raw {
            if let baseline = netBaseline[pid] {
                let elapsed = max(1, now.timeIntervalSince(baseline.time))
                rates[pid] = NetRate(
                    receivedPerSec: bytes.received >= baseline.bytes.received
                        ? Double(bytes.received - baseline.bytes.received) / elapsed : 0,
                    sentPerSec: bytes.sent >= baseline.bytes.sent
                        ? Double(bytes.sent - baseline.bytes.sent) / elapsed : 0
                )
            } else {
                rates[pid] = NetRate(receivedPerSec: nil, sentPerSec: nil)
            }
            netBaseline[pid] = (bytes, now)
        }
        netByPID = rates
        recompute()
    }

    // MARK: - 行的筛选与排序

    private func recompute() {
        let census = MetricsCollector.shared.census
        var rows = census.groups.map { makeRow($0, extras: census.extras[$0.appKey]) }

        let query = searchText.trimmingCharacters(in: .whitespaces)
        let needle = query.lowercased()
        let pidQuery = Int32(query)
        if scope != .all || !needle.isEmpty {
            rows.removeAll { row in
                switch scope {
                case .all: break
                case .apps: if !row.entry.isApp { return true }
                case .processes: if row.entry.isApp { return true }
                }
                guard !needle.isEmpty else { return false }
                if row.entry.name.localizedCaseInsensitiveContains(needle)
                    || row.user.localizedCaseInsensitiveContains(needle) {
                    return false
                }
                if let pidQuery, row.entry.pids.contains(pidQuery) || row.entry.mainPID == pidQuery {
                    return false
                }
                return true
            }
        }

        rows.sort(by: precedes)
        self.rows = rows
        if let selectedID, !rows.contains(where: { $0.id == selectedID }) {
            self.selectedID = nil
        }
    }

    private func makeRow(_ entry: ProcessEntry, extras: ProcessExtras?) -> ProcessRow {
        var receivedPerSecond = 0.0
        var sentPerSecond = 0.0
        var received: Int64 = 0
        var sent: Int64 = 0
        var hasRate = false
        var seen = false
        for pid in entry.pids {
            guard let rate = netByPID[pid] else { continue }
            seen = true
            received += netBaseline[pid]?.bytes.received ?? 0
            sent += netBaseline[pid]?.bytes.sent ?? 0
            if let down = rate.receivedPerSec, let up = rate.sentPerSec {
                hasRate = true
                receivedPerSecond += down
                sentPerSecond += up
            }
        }
        return ProcessRow(
            entry: entry,
            threads: extras?.threads,
            user: extras?.user ?? "",
            diskReadPerSec: extras?.diskReadPerSec,
            diskWritePerSec: extras?.diskWritePerSec,
            diskReadBytes: extras?.diskReadBytes,
            diskWriteBytes: extras?.diskWriteBytes,
            netInPerSec: hasRate ? receivedPerSecond : nil,
            netOutPerSec: hasRate ? sentPerSecond : nil,
            netReceived: seen ? received : nil,
            netSent: seen ? sent : nil,
            powerMilliwatts: extras?.powerMilliwatts,
            energyJoules: extras?.energyJoules,
            wakeupsPerSec: extras?.wakeupsPerSec
        )
    }

    private func precedes(_ lhs: ProcessRow, _ rhs: ProcessRow) -> Bool {
        let order: ComparisonResult
        switch sortKey {
        case .name:
            order = lhs.entry.name.localizedStandardCompare(rhs.entry.name)
        case .user:
            order = lhs.user.localizedStandardCompare(rhs.user)
        default:
            let left = value(of: lhs)
            let right = value(of: rhs)
            order = left == right ? .orderedSame : (left < right ? .orderedAscending : .orderedDescending)
        }
        guard order != .orderedSame else {
            // 同值按名称稳定排序：数值每 4s 一跳，并列的一批不该每轮乱序
            return lhs.entry.name.localizedStandardCompare(rhs.entry.name) == .orderedAscending
        }
        return ascending ? order == .orderedAscending : order == .orderedDescending
    }

    /// 排序键对应的数值；读不到的（—）记 -1，降序时排在最后
    private func value(of row: ProcessRow) -> Double {
        switch sortKey {
        case .cpu: return row.entry.cpuPercent
        case .cpuTime: return row.entry.cpuSeconds
        case .threads: return row.threads.map(Double.init) ?? -1
        case .memory: return Double(row.entry.memoryBytes)
        case .power: return row.powerMilliwatts ?? -1
        case .energy: return row.energyJoules ?? -1
        case .wakeups: return row.wakeupsPerSec ?? -1
        case .pid: return Double(row.entry.mainPID)
        case .netDown: return row.netInPerSec ?? -1
        case .netUp: return row.netOutPerSec ?? -1
        case .netReceived: return row.netReceived.map(Double.init) ?? -1
        case .netSent: return row.netSent.map(Double.init) ?? -1
        case .diskWrite: return row.diskWritePerSec ?? -1
        case .diskRead: return row.diskReadPerSec ?? -1
        case .diskWritten: return row.diskWriteBytes.map(Double.init) ?? -1
        case .diskReadTotal: return row.diskReadBytes.map(Double.init) ?? -1
        case .name, .user: return 0
        }
    }
}
