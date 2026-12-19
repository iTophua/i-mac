import Combine
import Darwin
import Foundation
import IOKit
import IOKit.ps
import AppKit

/// 系统指标快照（单次采样结果）
struct MetricsSnapshot: Codable, Equatable {
    // CPU
    var cpuUsage: Double = 0            // 0–1
    /// 用户态占用（0–1，差分真实值；旧历史条目无此字段默认 0）
    var cpuUserUsage: Double = 0
    /// 系统态占用（0–1）
    var cpuSystemUsage: Double = 0
    var perCoreUsage: [Double] = []     // 0–1
    // 内存
    var memoryTotal: Int64 = 0
    var memoryUsed: Int64 = 0
    var memoryWired: Int64 = 0
    var memoryCompressed: Int64 = 0
    var memoryPressureLevel: Int = 0    // 1 正常 2 警告 4 危险（kern.memorystatus_vm_pressure_level）
    var swapUsed: Int64 = 0
    // 网络
    var networkDownBytesPerSec: Double = 0
    var networkUpBytesPerSec: Double = 0
    // 磁盘
    var diskTotal: Int64 = 0
    var diskFree: Int64 = 0
    // 电池
    var batteryPercent: Double = -1     // -1 = 无电池
    var batteryCharging: Bool = false
    var batteryPowerSource: String = ""
    var batteryCycleCount: Int = 0
    var batteryMaxCapacity: Int = 0     // 满充容量 mAh
    var batteryDesignCapacity: Int = 0
    /// 当前容量 mAh（充满剩余时间估算用）
    var batteryCurrentCapacity: Int = 0
    /// 瞬时电流 mA（Apple 约定放电为正、充电为负）
    var batteryAmperage: Int = 0
    var batteryTemperature: Double = -1 // °C
    var batteryWatts: Double = 0        // 正=放电, 负=充电
    /// 系统估的还能用多久（分钟；<0 = 计算中或接电源不限时）。由采样线程问
    /// powerd 取好，面板只读字段——不在每次刷新时现查
    var batteryTimeRemainingMinutes: Int = -1
    // SMC（温度/风扇；0 或空 = 无传感器）
    var cpuTemperature: Double = 0      // °C
    var fanSpeeds: [Int] = []           // rpm
    // 蓝牙外设电量（HID）
    var bluetoothBatteries: [String: Int] = [:]
    // 时间
    var timestamp: Date = Date()
    // 差分基线（内部使用，UI 忽略）
    var cpuTotalTicks: UInt64 = 0
    var cpuIdleTicks: UInt64 = 0
}

/// 应用条目（Top 列表）：同程序多进程已合并——CPU/内存求和，取主进程
/// pid 供图标与关闭操作。appKey = 分组键（App bundle 路径或可执行路径）
struct ProcessEntry: Identifiable, Hashable {
    var id: String { appKey }
    let appKey: String
    /// 显示名：App 名（去 .app）或可执行名
    let name: String
    /// 主进程可执行完整路径（图标回退：NSWorkspace 文件图标）
    let executablePath: String
    /// 组内全部 pid（pids[0] = 主进程）
    let pids: [Int32]
    /// 瞬时 CPU 占用（单核口径 %，同活动监视器/CleanMyMac：100% = 跑满
    /// 1 个核心，与机器核数无关）
    let cpuPercent: Double
    /// 组内累计 CPU 时间求和（秒；开机以来）——电池页能耗排行的
    /// 代理指标（无 root 拿不到 powermetrics 的 Energy Impact）
    let cpuSeconds: Double
    /// 组内内存求和（字节；展示端做单位换算）
    let memoryBytes: Int64

    var mainPID: Int32 { pids.first ?? -1 }
    var processCount: Int { pids.count }
    /// 是否为 .app bundle 应用组（区分 GUI 应用与系统守护进程）
    var isApp: Bool { appKey.hasSuffix(".app/") }
    /// bundle 目录路径（仅 isApp 有值；appKey 去掉尾斜杠）
    var bundlePath: String? {
        isApp ? String(appKey.dropLast()) : nil
    }
    /// 显示名替换副本（本地化名在品牌归并之后统一套用，其余字段原样）
    func withDisplayName(_ newName: String) -> ProcessEntry {
        ProcessEntry(
            appKey: appKey, name: newName, executablePath: executablePath,
            pids: pids, cpuPercent: cpuPercent, cpuSeconds: cpuSeconds,
            memoryBytes: memoryBytes
        )
    }
}

/// 消费者要哪一档的数据（MetricsCollector.addConsumer）。归还必须与持有时
/// 用同一档配对，否则对应档的计数会越还越多
enum MetricsTier: Int {
    /// 只要 2s 系统指标（仪表盘：看曲线，不看进程）
    case metrics
    /// + 4s 进程榜（面板的 Top 列表）
    case processes
    /// + 全量进程与附加读数（监控中心：线程 / 用户 / 磁盘 / 能耗 / 唤醒）
    case detail
}

/// 给监控面板用的采集器「转接头」：读数原样转发，变更通知只在面板可见期间转发。
///
/// 面板关掉后窗口只是 orderOut、视图树还在。视图要是直接观察采集器，监控维护中心
/// 开着的时候（采集器在逐拍通知）藏着的面板会跟着每拍重画一遍——同一个实例上实测，
/// 仪表盘页的主线程因此从 1.5% 涨到 3% 左右、监控中心页从 2.9% 涨到 5.7%，而没有任何
/// 人看得见。面板的视图只用到下面这几个读数，原样转发，视图里成员访问的写法不用变；
/// 要整个采集器的地方（趋势窗口、电量合并）走 `source`
@MainActor
final class MetricsFeed: ObservableObject {
    /// 背后的采集器。视图里要把它整个交给别的函数（趋势窗口、电量合并）时用这个
    let source = MetricsCollector.shared
    private var subscription: AnyCancellable?

    /// 可见才转发。重复调用没有副作用
    func setVisible(_ visible: Bool) {
        if visible {
            guard subscription == nil else { return }
            subscription = source.objectWillChange.sink { [weak self] _ in self?.objectWillChange.send() }
        } else {
            subscription = nil
        }
    }

    var latest: MetricsSnapshot { source.latest }
    var topProcesses: [ProcessEntry] { source.topProcesses }
    var history: [MetricsSnapshot] { source.history }
    var historyDates: [Date] { source.historyDates }
    var latestUpdates: CurrentValueSubject<MetricsSnapshot, Never> { source.latestUpdates }
}

/// 统一指标采集调度器：面板可见 2s / 后台 15s / 停用即停（性能需求 7.6）。
@MainActor
final class MetricsCollector: ObservableObject {
    static let shared = MetricsCollector()

    /// 最新一次快照。
    ///
    /// 为什么不是 @Published：ObservableObject 的变更通知是整个对象的，发一次
    /// 观察它的全部视图都要重算——包括面板关掉后仍常驻在隐藏窗口里的那些。
    /// 后台 15 秒一拍，藏着的监控面板和仪表盘每拍都要整页重画（约 0.3 秒
    /// CPU），没有任何人看得到。现在快照照常更新，要不要通知 SwiftUI 由
    /// notifyViews 按「有没有可见的消费者」决定
    private(set) var latest = MetricsSnapshot()
    /// 每一轮采样后的新快照（后台采样也发）。给托盘标题这类按值消费、不画
    /// SwiftUI 视图的订阅者；原先是 `$latest`
    let latestUpdates = CurrentValueSubject<MetricsSnapshot, Never>(MetricsSnapshot())
    private(set) var topProcesses: [ProcessEntry] = []
    /// 全量进程 + 附加读数（监控中心用）：只在有 detail 消费者时更新
    private(set) var census = ProcessCensus.empty
    /// 历史环形缓冲（约 24h @10s 间隔 + 后台 15s 混合，保留 8640 点）
    private(set) var history: [MetricsSnapshot] = []
    /// 与 history 平行的时间轴（供压力图时间刻度）
    private(set) var historyDates: [Date] = []
    private let maxHistory = 8640

    /// UI 可见性引用计数（面板/子面板打开 +1，关闭 -1）
    private var visibleConsumerCount = 0
    /// 各档的消费者数（下标是 MetricsTier.rawValue）。ps 全量扫描一次
    /// fork ≈ 90ms CPU：仪表盘这类只看系统指标的页不计入进程榜
    private var tierCounts = [Int](repeating: 0, count: 3)
    private var timer: Timer?
    private var backgroundTimer: Timer?
    /// 前台 2s 定时器的跳数：奇数跳才采进程榜（进程榜实际 4s 一轮）
    private var foregroundTickCount: Int = 0
    /// 低电量模式通知的观察者句柄：保存它是为了反注册（NotificationCenter
    /// 对 block 型观察者是强持有，不移除就永久泄漏一个 self 引用周期）
    private var powerStateObserver: Any?
    /// 进程退出通知的观察者句柄（同 powerStateObserver，需显式反注册）
    private var terminationObserver: Any?
    /// 内存压力源句柄（压力告警时清缓存/裁历史）
    private var memoryPressureSource: DispatchSourceMemoryPressure?
    /// 是否已完成跨会话历史恢复（只做一次）
    private var didRestoreHistory = false

    // 采样基线（差分计算）
    private var lastTotalTicks: UInt64 = 0
    private var lastIdleTicks: UInt64 = 0
    private var lastUserTicks: UInt64 = 0
    private var lastSystemTicks: UInt64 = 0
    /// 每核基线成对存储：total ticks + idle ticks（每核占用 = 两差分相除，
    /// 与总量占用同一公式——不再用魔法常数/总量缩放凑）
    private var lastCoreTotals: [UInt64] = []
    private var lastCoreIdles: [UInt64] = []
    private var lastNetBytes: (down: UInt64, up: UInt64) = (0, 0)
    private var lastSampleTime: Date?
    /// 每进程 CPU 累计时间基线（秒；pid → cputime）——排行用两次采样
    /// 差分算瞬时占用，ps 的 pcpu 是生命周期平均（Chrome 休眠后仍高，
    /// 与实际瞬时占用差一个量级）
    private var lastProcCPU: [Int32: Double] = [:]
    private var lastProcTime: Date?
    /// 每进程累计用量（磁盘 / 能耗 / 唤醒）的基线（pid → 用量），与配套时间戳——
    /// 速率用差分算。只在 detail 轮次（监控中心可见）前进
    private var lastUsage: [Int32: ProcessUsage] = [:]
    private var lastUsageTime: Date?
    /// 模块是否处于启用状态（start 置位，shutdown 清零）
    private var isRunning = false

    private init() {
        installPowerStateObserver()
        installTerminationObserver()
        installMemoryPressureObserver()
    }

    // MARK: - 调度

    /// 后台低速采样间隔：低电量模式下放宽到 60s。
    ///
    /// 为什么是计算属性而非构造期快照：用户可以在运行时随时开关低电量模式
    /// （控制中心/菜单栏），缓存成实例值会一直沿用启动时的旧档位。
    private static var backgroundInterval: TimeInterval {
        ProcessInfo.processInfo.isLowPowerModeEnabled ? 60 : 15
    }

    func addConsumer(_ tier: MetricsTier = .processes) {
        let becameVisible = visibleConsumerCount == 0
        visibleConsumerCount += 1
        tierCounts[tier.rawValue] += 1
        startForegroundSampling()
        // 面板 / 窗口打开（或从别的页切回仪表盘）时先按最近一次后台快照重算一遍：
        // 没有可见消费者的那段时间里视图是停在旧值上的，等首拍新采样要 2 秒
        notifyViews()
        // 后台模式已停采进程榜；首个消费者出现立即补一轮，
        // 面板打开即可见数据（否则要等 2s 定时器首跳）
        if becameVisible { sample() }
    }

    func removeConsumer(_ tier: MetricsTier = .processes) {
        visibleConsumerCount = max(0, visibleConsumerCount - 1)
        tierCounts[tier.rawValue] = max(0, tierCounts[tier.rawValue] - 1)
        // 消费者全没了，各档计数不该还有残留（不对称归还的兜底）
        if visibleConsumerCount == 0 {
            tierCounts = [0, 0, 0]
            stopForegroundSampling()
        }
    }

    /// 通知 SwiftUI 观察者「数据变了」。只在有可见消费者（面板开着、监控维护
    /// 中心停在要读数的页）时发；都关着的时候藏着的视图不必重算，快照与历史
    /// 在采集器里照常更新，下次打开时 addConsumer 会先补一次通知
    private func notifyViews() {
        guard visibleConsumerCount > 0 else { return }
        objectWillChange.send()
    }

    /// 有没有可见消费者要进程榜 / 全量进程
    private var needsProcesses: Bool {
        tierCounts[MetricsTier.processes.rawValue] + tierCounts[MetricsTier.detail.rawValue] > 0
    }
    private var needsDetail: Bool { tierCounts[MetricsTier.detail.rawValue] > 0 }

    private func startForegroundSampling() {
        guard timer == nil else { return }
        stopBackgroundSampling()
        let t = Timer(timeInterval: 2, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                // 进程榜隔帧采（4s 一次）：一次 ps fork ≈ 90ms CPU，每 2s
                // 一次在面板常开时 ≈ 4.5% 平均占用；4s 摊薄到 ≈ 2%，榜单
                // 数字本身也是 4s 窗口的均值，观感没有差别
                self.foregroundTickCount &+= 1
                self.sample(includeProcesses: self.foregroundTickCount % 2 == 1)
            }
        }
        RunLoop.main.add(t, forMode: .common)
        timer = t
    }

    private func stopForegroundSampling() {
        timer?.invalidate()
        timer = nil
        // 后台低速采集（保历史曲线连续）。模块停用后不再起：停用后若有残留的
        // 消费者归还，这里会把 15s 采样（连同告警、落盘）重新拉起来
        guard isRunning, backgroundTimer == nil else { return }
        let t = Timer(timeInterval: Self.backgroundInterval, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.sample() }
        }
        RunLoop.main.add(t, forMode: .common)
        backgroundTimer = t
    }

    private func stopBackgroundSampling() {
        backgroundTimer?.invalidate()
        backgroundTimer = nil
    }

    /// 模块启用时调用：恢复后台采集，并装回 shutdown() 拆掉的监听
    /// （低电量换挡、退出前落盘、内存压力响应——它们原来只在 init() 里装一次）
    func start() {
        isRunning = true
        installPowerStateObserver()
        installTerminationObserver()
        if memoryPressureSource == nil { installMemoryPressureObserver() }
        startBackground()
    }

    func shutdown() {
        isRunning = false
        timer?.invalidate(); timer = nil
        backgroundTimer?.invalidate(); backgroundTimer = nil
        removePowerStateObserver()
        removeTerminationObserver()
        memoryPressureSource?.cancel()
        memoryPressureSource = nil
        // 同步写：派发到后台队列的落盘任务，在进程/模块走完之后就没机会跑了
        MonitorHistoryBridge.shared.flushSync()
    }

    // MARK: - 进程退出

    /// Cmd+Q / 关机前的最后一次落盘。
    ///
    /// 为什么必须单独挂这个通知：`shutdown()` 只在用户在设置里关掉监控模块
    /// 时才会被调用，平时退出压根走不到它——而节流窗口是 2 分钟，等于每次
    /// 退出都白白丢掉最后一段采样。willTerminateNotification 是同步投递的
    /// （系统会等通知处理完再真正结束进程），所以这里可以放心用同步写盘
    private func installTerminationObserver() {
        guard terminationObserver == nil else { return }
        terminationObserver = NotificationCenter.default.addObserver(
            forName: NSApplication.willTerminateNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.flushHistorySync() }
        }
    }

    private func removeTerminationObserver() {
        if let terminationObserver {
            NotificationCenter.default.removeObserver(terminationObserver)
            self.terminationObserver = nil
        }
    }

    /// 立即把节流窗口内尚未落盘的点补上（同步，见 MonitorHistoryStore.saveSync）
    private func flushHistorySync() {
        MonitorHistoryBridge.shared.flushSync()
    }

    /// 模块启动即进入后台低速采集（保历史曲线与告警监控连续）
    func startBackground() {
        // 历史恢复要异步读盘，越早发起越可能赶在首轮后台采样之前完成；
        // 即便落在首轮采样之后也不会错——restorePersistedHistory 会按时间
        // 戳去重并始终把恢复点插到最前面
        Task { await self.restorePersistedHistory() }
        guard backgroundTimer == nil, timer == nil else { return }
        let t = Timer(timeInterval: Self.backgroundInterval, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.sample() }
        }
        RunLoop.main.add(t, forMode: .common)
        backgroundTimer = t
    }

    // MARK: - 低电量模式

    /// 监听低电量模式开关：开着时把后台采样从 15s 放宽到 60s。
    ///
    /// 为什么只改后台档：前台 2s 是给「正打开面板看数据」的用户用的，
    /// 降频会让曲线肉眼可见地卡住；而后台采样的唯一目的是让跨会话曲线
    /// 不断线，60s 一点对 7 天窗口的图形几乎无损，却能省下 3/4 的唤醒。
    private func installPowerStateObserver() {
        removePowerStateObserver()
        powerStateObserver = NotificationCenter.default.addObserver(
            forName: Notification.Name.NSProcessInfoPowerStateDidChange,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            // 通知回调在主队列，但闭包本身是非隔离的 @Sendable，
            // 本类又是 @MainActor —— 用 assumeIsolated 接回主 actor
            MainActor.assumeIsolated {
                guard let self else { return }
                // 只有「当前确实在后台低速采集」才需要立刻换挡；前台采样
                // 不动（前台结束时 stopForegroundSampling 会用新间隔重建）
                guard self.timer == nil, self.backgroundTimer != nil else { return }
                self.backgroundTimer?.invalidate()
                self.backgroundTimer = nil
                self.startBackground()
            }
        }
    }

    private func removePowerStateObserver() {
        if let powerStateObserver {
            NotificationCenter.default.removeObserver(powerStateObserver)
            self.powerStateObserver = nil
        }
    }

    // MARK: - 内存压力

    /// 系统内存吃紧时主动瘦身：图标缓存全清（下次打开重新生成）、内存里
    /// 的历史环形缓冲裁到近 2 小时（磁盘归档不受影响，跨会话曲线靠落盘
    /// 恢复）。常驻菜单栏应用不响应压力告警会被系统直接杀掉重启
    private func installMemoryPressureObserver() {
        let source = DispatchSource.makeMemoryPressureSource(
            eventMask: [.warning, .critical],
            queue: .main
        )
        source.setEventHandler { [weak self] in
            MainActor.assumeIsolated { self?.handleMemoryPressure() }
        }
        source.resume()
        memoryPressureSource = source
    }

    private func handleMemoryPressure() {
        ProcessIconCache.purge()
        AppIndex.iconCache.removeAllObjects()
        // 平行数组按同一个 firstKept 裁剪（对 dates 再夹一层上限防错位）
        let cutoff = Date().addingTimeInterval(-2 * 3600)
        if let firstKept = historyDates.firstIndex(where: { $0 >= cutoff }), firstKept > 0 {
            history.removeFirst(min(firstKept, history.count))
            historyDates.removeFirst(min(firstKept, historyDates.count))
        }
    }

    // MARK: - 跨会话历史恢复

    /// 冷启动恢复：把磁盘上保留的历史点补进环形缓冲，让趋势曲线跨会话连续。
    /// 必须在首轮 sample() 之前调用一次。
    ///
    /// 为什么是「补在最前面」而不是替换：history 同时服务于实时曲线和
    /// 恢复曲线，恢复点一定比内存里的点更老，前置插入既保持升序，也保证
    /// 两个平行数组下标不错位。
    func restorePersistedHistory() async {
        guard !didRestoreHistory else { return }
        didRestoreHistory = true

        let samples = await MonitorHistoryBridge.shared.loadIfNeeded()
        guard !samples.isEmpty else { return }

        // 防御性去重：本方法预期先于任何采样调用，但调用时序由外部决定；
        // 一旦内存里已经有更新的点，与它们重叠的那段恢复点会在折线图上
        // 画出一段自交，必须整段丢掉
        let cutoff = historyDates.first?.timeIntervalSince1970

        var restored: [MetricsSnapshot] = []
        var restoredDates: [Date] = []
        restored.reserveCapacity(samples.count)
        restoredDates.reserveCapacity(samples.count)
        for sample in samples {
            if let cutoff, sample.t >= cutoff { continue }
            // 换算交给桥接层：Sample ⇄ MetricsSnapshot 的字段映射只应有
            // 一处定义，否则加字段时容易只改落盘、忘了恢复
            let snapshot = MonitorHistoryBridge.snapshot(from: sample)
            restored.append(snapshot)
            restoredDates.append(snapshot.timestamp)
        }
        guard !restored.isEmpty else { return }

        history.insert(contentsOf: restored, at: 0)
        historyDates.insert(contentsOf: restoredDates, at: 0)

        // 超上限时从头部丢（留更新的）：老尾巴信息量最低，而尾部正是用户
        // 打开面板第一眼看到的区间
        if history.count > maxHistory {
            let excess = history.count - maxHistory
            history.removeFirst(excess)
            historyDates.removeFirst(excess)
        }
    }

    // MARK: - 采样（重活放后台线程）

    func sample(includeProcesses: Bool = true) {
        // 主线程先取走差分基线，再派发后台采样
        let baseline = Baseline(
            total: lastTotalTicks, idle: lastIdleTicks,
            user: lastUserTicks, system: lastSystemTicks,
            coreTotals: lastCoreTotals, coreIdles: lastCoreIdles,
            net: lastNetBytes, time: lastSampleTime
        )
        let procBaseline = lastProcCPU
        let procElapsed = lastProcTime.map { max(1, Date().timeIntervalSince($0)) } ?? 0
        // 进程榜只在有需要它的可见消费者时采（前台 4s 模式，见 startForegroundSampling）：
        // 后台 15s 只保历史曲线与告警，快照全是轻量 syscall；ps 全量扫描
        // 只服务面板/监控中心的进程列表，后台空跑没有收益
        let wantsProcesses = includeProcesses && needsProcesses
        let wantsDetail = wantsProcesses && needsDetail
        let usageBaseline = lastUsage
        let usageElapsed = lastUsageTime.map { max(1, Date().timeIntervalSince($0)) } ?? 0
        Task.detached(priority: .utility) {
            let result = Self.takeSnapshot(baseline: baseline)
            let processSample = wantsProcesses
                ? Self.sampleProcesses(
                    cpuBaseline: procBaseline,
                    elapsed: procElapsed,
                    detail: wantsDetail,
                    usageBaseline: usageBaseline,
                    usageElapsed: usageElapsed
                )
                : nil
            await MainActor.run { [weak self] in
                guard let self else { return }
                self.latest = result.snapshot
                self.latestUpdates.send(result.snapshot)
                self.lastTotalTicks = result.newTotal
                self.lastIdleTicks = result.newIdle
                self.lastUserTicks = result.newUser
                self.lastSystemTicks = result.newSystem
                self.lastCoreTotals = result.newCoreTotals
                self.lastCoreIdles = result.newCoreIdles
                self.lastNetBytes = result.newNet
                self.lastSampleTime = Date()
                if let sample = processSample {
                    self.lastProcCPU = sample.cpuBaseline
                    // lastProcTime 只在真实采过进程榜时前进：它是 cputime 基线
                    // 的配套时间戳，若后台（未采榜）也刷新，重开面板时 elapsed
                    // 只有几秒而 cputime 差是几小时 → 进程 CPU 算出天文数字
                    self.lastProcTime = Date()
                    // 只在真实采到进程榜的轮次更新：隔帧空采轮要是把空数组
                    // 写进去，列表每 4s 闪一次"暂无数据"
                    self.topProcesses = Self.topEntries(sample.groups)
                    if let extras = sample.extras, let usageNow = sample.usage {
                        self.lastUsage = usageNow
                        self.lastUsageTime = Date()
                        self.census = ProcessCensus(groups: sample.groups, extras: extras)
                    }
                }
                self.history.append(result.snapshot)
                self.historyDates.append(Date())
                if self.history.count > self.maxHistory {
                    let excess = self.history.count - self.maxHistory
                    self.history.removeFirst(excess)
                    // 平行数组按**同一个** excess 裁剪，且对 dates 再夹一层
                    // 上限：万一两数组长度因任何原因不齐，各自算各自的差额会把
                    // 偏差逐轮放大，最终某个 removeFirst 收到负数直接崩。
                    // 这里宁可让曲线短暂退化（切片函数有等长守卫），也不崩
                    self.historyDates.removeFirst(min(excess, self.historyDates.count))
                }
                // 一轮采样只通知一次（快照、进程榜、历史都落定之后）：原先 latest /
                // topProcesses / census 三个 @Published 各发各的，一拍最多三次变更通知
                self.notifyViews()
                // 告警评估（含节流）
                MonitorAlerts.shared.evaluate(snapshot: result.snapshot)
                // 低频落盘（桥接层内部按 ~2 分钟节流，这里无条件调）
                MonitorHistoryBridge.shared.record(result.snapshot)
            }
        }
    }

    /// 差分基线。灵动岛收起态的常驻图标（网速 / CPU / 内存…）只借 `takeSnapshot` 这个纯采样函数，
    /// 自己攒基线——不走 `sample()`，所以不会触发监控告警和历史落盘
    struct Baseline {
        var total: UInt64
        var idle: UInt64
        var user: UInt64
        var system: UInt64
        var coreTotals: [UInt64]
        var coreIdles: [UInt64]
        var net: (down: UInt64, up: UInt64)
        var time: Date?
    }

    // MARK: - 静态采样实现

    /// 只读系统计数、不碰采集器任何状态的一次采样（重活在调用方给的后台上下文里跑）。
    /// 调用方自己保存返回的 `new*` 当下一次的 `baseline`
    nonisolated static func takeSnapshot(baseline: Baseline?) -> (snapshot: MetricsSnapshot, newTotal: UInt64, newIdle: UInt64, newUser: UInt64, newSystem: UInt64, newCoreTotals: [UInt64], newCoreIdles: [UInt64], newNet: (UInt64, UInt64)) {
        var snapshot = MetricsSnapshot()

        // ---- CPU 总占用（HOST_CPU_LOAD_INFO 差分）----
        var cpuLoad = host_cpu_load_info()
        var count = mach_msg_type_number_t(MemoryLayout<host_cpu_load_info>.size / MemoryLayout<integer_t>.size)
        var size = count
        let result = withUnsafeMutablePointer(to: &cpuLoad) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                host_statistics(mach_host_self(), HOST_CPU_LOAD_INFO, $0, &size)
            }
        }
        var user: UInt64 = 0
        var system: UInt64 = 0
        if result == KERN_SUCCESS {
            // 注意直接赋值给外层变量（差分基线要用）——写成 let 会遮蔽，
            // 返回值恒 0 → 基线永远 0 → 增量=开机累计值 → 用户/系统恒 100%
            user = UInt64(cpuLoad.cpu_ticks.0)
            system = UInt64(cpuLoad.cpu_ticks.1)
            let idle = UInt64(cpuLoad.cpu_ticks.2)
            let nice = UInt64(cpuLoad.cpu_ticks.3)
            let total = user + system + idle + nice
            if let baseline, baseline.total > 0, total > baseline.total {
                let deltaTotal = total - baseline.total
                let deltaIdle = idle - baseline.idle
                if deltaTotal > 0 {
                    snapshot.cpuUsage = min(1, Double(deltaTotal - deltaIdle) / Double(deltaTotal))
                    // 用户/系统态差分（曲线双线与统计块用真实值，替代旧 70/30 估比）
                    let deltaUser = user > baseline.user ? user - baseline.user : 0
                    let deltaSystem = system > baseline.system ? system - baseline.system : 0
                    snapshot.cpuUserUsage = min(1, Double(deltaUser) / Double(deltaTotal))
                    snapshot.cpuSystemUsage = min(1, Double(deltaSystem) / Double(deltaTotal))
                }
            }
            snapshot.cpuTotalTicks = total
            snapshot.cpuIdleTicks = idle
        }

        // ---- 每核占用（PROCESSOR_CPU_LOAD_INFO）----
        var coreCount: natural_t = 0
        var coreInfo: processor_info_array_t?
        var coreInfoCount = mach_msg_type_number_t(0)
        let coreResult = host_processor_info(
            mach_host_self(), PROCESSOR_CPU_LOAD_INFO, &coreCount, &coreInfo, &coreInfoCount
        )
        var newCoreTotals: [UInt64] = []
        var newCoreIdles: [UInt64] = []
        if coreResult == KERN_SUCCESS, let coreInfo {
            let ticksPerCore = Int(coreInfoCount) / Int(max(1, coreCount))
            let stateCount = min(Int(CPU_STATE_MAX), ticksPerCore)
            for core in 0..<Int(coreCount) {
                var total: UInt64 = 0
                for tick in 0..<stateCount {
                    total += UInt64(coreInfo[core * ticksPerCore + tick])
                }
                newCoreTotals.append(total)
                // CPU_STATE_IDLE = 2：每核空闲 tick 单独留作差分
                if ticksPerCore > Int(CPU_STATE_IDLE) {
                    newCoreIdles.append(UInt64(coreInfo[core * ticksPerCore + Int(CPU_STATE_IDLE)]))
                } else {
                    newCoreIdles.append(0)
                }
            }
            // 每核占用 = (Δtotal - Δidle) / Δtotal，与总量占用同一公式
            if let baseTotals = baseline?.coreTotals, baseTotals.count == newCoreTotals.count,
               let baseIdles = baseline?.coreIdles, baseIdles.count == newCoreIdles.count {
                snapshot.perCoreUsage = zip(zip(newCoreTotals, newCoreIdles), zip(baseTotals, baseIdles))
                    .map { current, base in
                        let dTotal = current.0 > base.0 ? current.0 - base.0 : 0
                        let dIdle = current.1 > base.1 ? current.1 - base.1 : 0
                        return dTotal > 0 ? min(1, Double(dTotal - dIdle) / Double(dTotal)) : 0
                    }
            }
            // 释放 vm 分配的内存
            let vmSize = vm_size_t(coreInfoCount) * vm_size_t(MemoryLayout<integer_t>.size)
            vm_deallocate(mach_task_self_, vm_address_t(UInt(bitPattern: coreInfo)), vmSize)
        }

        // ---- 内存 ----
        var vmStats = vm_statistics64()
        var vmCount = mach_msg_type_number_t(MemoryLayout<vm_statistics64_data_t>.size / MemoryLayout<integer_t>.size)
        let pageSize = UInt64(vm_kernel_page_size)
        let vmResult = withUnsafeMutablePointer(to: &vmStats) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(vmCount)) {
                host_statistics64(mach_host_self(), HOST_VM_INFO64, $0, &vmCount)
            }
        }
        var totalMemory: UInt64 = 0
        var size64 = MemoryLayout<UInt64>.size
        sysctlbyname("hw.memsize", &totalMemory, &size64, nil, 0)
        if vmResult == KERN_SUCCESS {
            let active = UInt64(vmStats.active_count) * pageSize
            let wired = UInt64(vmStats.wire_count) * pageSize
            let compressed = UInt64(vmStats.compressor_page_count) * pageSize
            let free = UInt64(vmStats.free_count) * pageSize
            let speculative = UInt64(vmStats.speculative_count) * pageSize
            let inactive = UInt64(vmStats.inactive_count) * pageSize
            let used = totalMemory - free - speculative - inactive
            snapshot.memoryTotal = Int64(totalMemory)
            snapshot.memoryUsed = min(Int64(totalMemory), Int64(used))
            snapshot.memoryWired = Int64(wired)
            snapshot.memoryCompressed = Int64(compressed)
            _ = active
        }
        var pressure: Int32 = 1
        var pressureSize = MemoryLayout<Int32>.size
        sysctlbyname("kern.memorystatus_vm_pressure_level", &pressure, &pressureSize, nil, 0)
        snapshot.memoryPressureLevel = Int(pressure)
        var swapUsed: UInt64 = 0, swapTotal: UInt64 = 0
        var xswUsage = xsw_usage()
        var swapSize = MemoryLayout<xsw_usage>.size
        sysctlbyname("vm.swapusage", &xswUsage, &swapSize, nil, 0)
        swapUsed = xswUsage.xsu_used
        swapTotal = xswUsage.xsu_total
        snapshot.swapUsed = Int64(swapUsed)
        _ = swapTotal

        // ---- 网络（getifaddrs 差分）----
        // 实测（对照 netstat）：Darwin getifaddrs 的 ifa_data 按 if_data
        // 布局读取 in/out 正确（if_data64 布局反而不对，勿改）。计数器
        // 是 32 位、每 4GB 回绕一次——差分按 2^32 取模容忍单次回绕
        var ifaddr: UnsafeMutablePointer<ifaddrs>?
        var totalDown: UInt64 = 0
        var totalUp: UInt64 = 0
        if getifaddrs(&ifaddr) == 0 {
            var pointer: UnsafeMutablePointer<ifaddrs>? = ifaddr
            while let current = pointer {
                defer { pointer = current.pointee.ifa_next }
                let interface = current.pointee
                guard let ifaData = interface.ifa_data,
                      String(cString: interface.ifa_name).hasPrefix("en")
                else { continue }
                let data = UnsafeRawPointer(ifaData).assumingMemoryBound(to: if_data.self).pointee
                totalDown += UInt64(data.ifi_ibytes)
                totalUp += UInt64(data.ifi_obytes)
            }
            freeifaddrs(ifaddr)
        }
        if let baseline, let lastTime = baseline.time {
            let elapsed = max(0.5, Date().timeIntervalSince(lastTime))
            // (new - old) mod 2^32：回绕周期内差值仍正确
            let downDelta = UInt64(UInt32(truncatingIfNeeded: totalDown &- baseline.net.down))
            let upDelta = UInt64(UInt32(truncatingIfNeeded: totalUp &- baseline.net.up))
            snapshot.networkDownBytesPerSec = Double(downDelta) / elapsed
            snapshot.networkUpBytesPerSec = Double(upDelta) / elapsed
        }

        // ---- 磁盘（启动卷容量）----
        if let volume = URL(string: "file:///") {
            let values = try? volume.resourceValues(forKeys: [
                .volumeTotalCapacityKey,
                .volumeAvailableCapacityForImportantUsageKey,
            ])
            if let totalCapacity = values?.volumeTotalCapacity {
                snapshot.diskTotal = Int64(totalCapacity)
            }
            if let freeCapacity = values?.volumeAvailableCapacityForImportantUsage {
                snapshot.diskFree = Int64(freeCapacity)
            }
        }

        // ---- 电池 ----
        snapshot.batteryPercent = Self.batteryPercent(charging: &snapshot.batteryCharging, source: &snapshot.batteryPowerSource)
        Self.fillBatteryDetails(&snapshot)
        let timeRemaining = IOPSGetTimeRemainingEstimate()
        snapshot.batteryTimeRemainingMinutes = timeRemaining >= 0 ? Int(timeRemaining) : -1

        // ---- SMC：CPU 温度 + 风扇（IOKit 直读，微秒级）----
        if let temperature = SMCSensors.cpuTemperature() {
            snapshot.cpuTemperature = temperature
        }
        snapshot.fanSpeeds = SMCSensors.fans().map(\.rpm)
        // 蓝牙 HID 电量（IORegistry 读取，轻量）
        var batteries: [String: Int] = [:]
        for reading in BluetoothBatteryReader.batteries() {
            batteries[reading.name] = reading.percent
        }
        snapshot.bluetoothBatteries = batteries

        snapshot.timestamp = Date()
        return (snapshot, snapshot.cpuTotalTicks, snapshot.cpuIdleTicks, user, system, newCoreTotals, newCoreIdles, (totalDown, totalUp))
    }

    // MARK: - 电池

    nonisolated private static func batteryPercent(charging: inout Bool, source: inout String) -> Double {
        guard let info = IOPSCopyPowerSourcesInfo()?.takeRetainedValue(),
              let sources = IOPSCopyPowerSourcesList(info)?.takeRetainedValue() as? [CFTypeRef]
        else { return -1 }
        for ps in sources {
            guard let description = IOPSGetPowerSourceDescription(info, ps)?.takeUnretainedValue() as? [String: Any]
            else { continue }
            if let percent = description[kIOPSCurrentCapacityKey] as? Double,
               let max = description[kIOPSMaxCapacityKey] as? Double, max > 0 {
                charging = (description[kIOPSIsChargingKey] as? Bool) ?? false
                if let powerSource = description[kIOPSPowerSourceStateKey] as? String {
                    source = powerSource == "AC Power" ? "电源适配器" : "电池"
                }
                return percent / max * 100
            }
        }
        return -1
    }

    nonisolated private static func fillBatteryDetails(_ snapshot: inout MetricsSnapshot) {
        let service = IOServiceGetMatchingService(
            kIOMainPortDefault, IOServiceMatching("AppleSmartBattery")
        )
        guard service != IO_OBJECT_NULL else { return }
        defer { IOObjectRelease(service) }

        if let cycles = IORegistryEntryCreateCFProperty(service, "CycleCount" as CFString, kCFAllocatorDefault, 0)?
            .takeRetainedValue() as? Int {
            snapshot.batteryCycleCount = cycles
        }
        // 容量键的口径陷阱：Apple Silicon 服务层 MaxCapacity/CurrentCapacity
        // 是百分数（0–100），真实 mAh 在 AppleRaw* 键；Intel 无 AppleRaw*
        // 且旧键就是 mAh（恒 >100）。曾直接拿百分数 MaxCapacity 除以
        // mAh 的 DesignCapacity → 健康度 1%、误报"建议更换"
        if let rawMax = IORegistryEntryCreateCFProperty(service, "AppleRawMaxCapacity" as CFString, kCFAllocatorDefault, 0)?
            .takeRetainedValue() as? Int {
            snapshot.batteryMaxCapacity = rawMax
        } else if let maxCap = IORegistryEntryCreateCFProperty(service, "MaxCapacity" as CFString, kCFAllocatorDefault, 0)?
            .takeRetainedValue() as? Int, maxCap > 100 {
            snapshot.batteryMaxCapacity = maxCap
        }
        if let rawCur = IORegistryEntryCreateCFProperty(service, "AppleRawCurrentCapacity" as CFString, kCFAllocatorDefault, 0)?
            .takeRetainedValue() as? Int {
            snapshot.batteryCurrentCapacity = rawCur
        } else if let curCap = IORegistryEntryCreateCFProperty(service, "CurrentCapacity" as CFString, kCFAllocatorDefault, 0)?
            .takeRetainedValue() as? Int, curCap > 100 {
            snapshot.batteryCurrentCapacity = curCap
        }
        if let designCap = IORegistryEntryCreateCFProperty(service, "DesignCapacity" as CFString, kCFAllocatorDefault, 0)?
            .takeRetainedValue() as? Int {
            snapshot.batteryDesignCapacity = designCap
        }
        if let temp = IORegistryEntryCreateCFProperty(service, "Temperature" as CFString, kCFAllocatorDefault, 0)?
            .takeRetainedValue() as? Int {
            snapshot.batteryTemperature = Double(temp) / 100
        }
        // 功率 = 电压(mV) × 电流(mA) / 1e6 → W；Amperage 负值=充电（Apple 约定放电为正）
        // 电流：InstantAmperage 是实时值（AS 上 Amperage 可能恒 0），
        // 放电为正、充电为负（Apple 约定）
        let amperage = (IORegistryEntryCreateCFProperty(service, "InstantAmperage" as CFString, kCFAllocatorDefault, 0)?
            .takeRetainedValue() as? Int)
            ?? (IORegistryEntryCreateCFProperty(service, "Amperage" as CFString, kCFAllocatorDefault, 0)?
                .takeRetainedValue() as? Int ?? 0)
        if let voltage = IORegistryEntryCreateCFProperty(service, "Voltage" as CFString, kCFAllocatorDefault, 0)?
            .takeRetainedValue() as? Int {
            snapshot.batteryWatts = Double(voltage) * Double(amperage) / 1_000_000
            snapshot.batteryAmperage = amperage
        }
    }

    // MARK: - 进程采样（ps 累计 CPU 时间差分 + 同程序进程合并）

    /// 一轮进程采样：全量进程组（未截断）+ CPU 基线；detail 轮次另带附加读数
    struct ProcessSample {
        var groups: [ProcessEntry]
        var cpuBaseline: [Int32: Double]
        /// 线程 / 用户 / 磁盘 / 能耗 / 唤醒（按进程组），只在 detail 轮次有值
        var extras: [String: ProcessExtras]?
        /// 新的每 pid 累计用量基线，只在 detail 轮次有值
        var usage: [Int32: ProcessUsage]?
    }

    /// ps 全量采样 → 按"程序"分组（App bundle 路径 / 可执行路径）合并：
    /// Chrome 的十几个 Helper 合成一条"Google Chrome"。CPU 占用（单核
    /// 口径，同活动监视器：100% = 跑满 1 核）= 两次采样间每进程 cputime
    /// 增量 / 间隔——ps 的 pcpu 是生命周期平均，Chrome 空闲后仍显高。
    /// 返回全量进程组（面板的 Top 榜经 topEntries 截断，监控中心用全量）
    ///
    /// CPU 时间必须 shell 出 ps（fork ≈ 90ms，由采样端降频到 4s 摊薄）：
    /// 真实每进程 cputime 要读任务端口，/bin/ps 是 setuid root + 私有
    /// entitlement（com.apple.system-task-ports.read）才有资格；普通进程
    /// 拿的 PROC_PIDTASKINFO/proc_pid_rusage 的"累计时间"不随实际运行
    /// 增长（满核进程 2s 只涨 0.05s，实测）——榜单会几乎全 0。
    /// 中文进程名乱码（企业微信 → M-dM-<M^A…）的根因是 GUI 进程环境
    /// 没有 LC_CTYPE，ps 输出走 cat -v 式转义：给子进程显式注入即可。
    nonisolated static func sampleProcesses(
        cpuBaseline: [Int32: Double],
        elapsed: Double,
        detail: Bool,
        usageBaseline: [Int32: ProcessUsage],
        usageElapsed: Double
    ) -> ProcessSample {
        let empty = ProcessSample(groups: [], cpuBaseline: cpuBaseline, extras: nil, usage: nil)
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/ps")
        // cputime = 进程累计 CPU 时间（[[dd-]hh:]mm:ss.cc）——差分用；
        // rss = 常驻内存（KB），任务信息拿不到的 root 进程靠它兜底
        process.arguments = ["-axwwwxo", "pid,user,cputime,pmem,rss,comm"]
        var environment = ProcessInfo.processInfo.environment
        environment["LC_CTYPE"] = "UTF-8"
        process.environment = environment
        guard let output = try? process.runAndWait(),
              !output.isEmpty
        else { return empty }

        let physicalMemory = Double(ProcessInfo.processInfo.physicalMemory)
        struct Row {
            var pid: Int32
            var cpuPercent: Double
            var cpuSeconds: Double
            var memoryBytes: Int64
            var rssBytes: Int64?
            var user: String
            var path: String
            var appKey: String
            var displayName: String
            var isAppBundle: Bool
        }
        var rows: [Row] = []
        var newCPU: [Int32: Double] = [:]
        for line in output.split(separator: "\n").dropFirst() {
            let columns = line.split(maxSplits: 5, whereSeparator: \.isWhitespace)
            guard columns.count == 6,
                  let pid = Int32(columns[0]),
                  let cpuSeconds = parseCPUTime(String(columns[2]))
            else { continue }
            let user = String(columns[1])
            let memPercent = Double(columns[3]) ?? 0
            let rssBytes = Int64(columns[4]).map { $0 * 1024 }
            let path = String(columns[5]).trimmingCharacters(in: .whitespaces)
            guard !path.isEmpty else { continue }
            newCPU[pid] = cpuSeconds

            // 瞬时占用（单核口径 %，与活动监视器/CleanMyMac/主流工具一致）：
            // 基线增量 / 间隔；100% = 跑满 1 个核心，与核数无关——跨机器
            // 天然一致，无需检测核心数。无基线（新进程/首采）计 0，下一
            // 周期起有值
            var cpuPercent = 0.0
            if elapsed > 0, let last = cpuBaseline[pid] {
                cpuPercent = max(0, (cpuSeconds - last) / elapsed * 100)
            }

            // 内存：proc_pidinfo 精确常驻字节（Activity Monitor 同源）；
            // ps pmem 只有 0.1% 粒度（64GB 机 ±32MB/进程，合并组误差累积）。
            // 任务信息拿不到（root 进程 / 进程刚退出）先回退 ps rss，再不行
            // 才用 pmem 估算
            let memoryBytes = Self.residentSize(pid: pid)
                ?? rssBytes
                ?? Int64(memPercent / 100 * physicalMemory)

            // 归组键：可执行路径在 .app bundle 内 → bundle 路径；
            // 否则按可执行路径（同目录同名才同组，系统守护进程互不混）
            if let bundlePath = Self.appBundlePath(of: path) {
                let bundleName = bundlePath
                    .split(separator: "/").last.map { String($0) } ?? bundlePath
                rows.append(Row(
                    pid: pid, cpuPercent: cpuPercent, cpuSeconds: cpuSeconds,
                    memoryBytes: memoryBytes, rssBytes: rssBytes, user: user,
                    path: path, appKey: bundlePath,
                    displayName: bundleName.hasSuffix(".app")
                        ? String(bundleName.dropLast(4)) : bundleName,
                    isAppBundle: true
                ))
            } else {
                let exeName = path.split(separator: "/").last.map { String($0) } ?? path
                rows.append(Row(
                    pid: pid, cpuPercent: cpuPercent, cpuSeconds: cpuSeconds,
                    memoryBytes: memoryBytes, rssBytes: rssBytes, user: user,
                    path: path, appKey: path,
                    displayName: Self.prettifyName(exeName),
                    isAppBundle: false
                ))
            }
        }

        // 分组合并：CPU/内存求和；主进程 = bundle 内主可执行（名字与 bundle
        // 名一致），否则取组内最小 pid（最老进程，多为父进程）
        struct Group {
            var cpu: Double = 0
            var cpuSeconds: Double = 0
            var memory: Int64 = 0
            var pids: [Int32] = []
            var mainCandidate: (pid: Int32, path: String)?
            var fallbackPID: Int32 = Int32.max
            var anyPath: String = ""
        }
        var groups: [String: Group] = [:]
        var names: [String: String] = [:]
        for row in rows {
            names[row.appKey] = row.displayName
            var group = groups[row.appKey] ?? Group()
            group.cpu += row.cpuPercent
            group.cpuSeconds += row.cpuSeconds
            group.memory += row.memoryBytes
            group.pids.append(row.pid)
            group.fallbackPID = min(group.fallbackPID, row.pid)
            if group.anyPath.isEmpty { group.anyPath = row.path }
            let exeBase = row.path.split(separator: "/").last.map { String($0) } ?? ""
            if row.isAppBundle,
               exeBase.compare(row.displayName, options: .caseInsensitive) == .orderedSame {
                group.mainCandidate = (row.pid, row.path)
            }
            groups[row.appKey] = group
        }

        let merged: [ProcessEntry] = groups.map { key, group in
            let main = group.mainCandidate ?? (group.fallbackPID != Int32.max ? (group.fallbackPID, group.anyPath) : (-1, group.anyPath))
            return ProcessEntry(
                appKey: key,
                name: names[key] ?? key,
                executablePath: main.path,
                pids: [main.pid] + group.pids.filter { $0 != main.pid },
                cpuPercent: group.cpu,
                cpuSeconds: group.cpuSeconds,
                memoryBytes: group.memory
            )
        }
        // 二次归并（品牌级）：同产品族的独立可执行并入主组——如
        // zcode-cli / zcode-host-* / 裸名 ZCode 全并进 "ZCode"（.app 组）
        let branded = Self.brandTokenMerge(merged)
        // 显示名本地化：放在品牌归并**之后**——归并依赖英文名做词边界
        // 前缀匹配（WeChatAppEx 并入 WeChat），提前替换会拆散归并。
        // WeChat.app 的中文显示名"微信"在 zh-Hans.lproj/InfoPlist.strings
        // 里，Info.plist 原值是英文
        let localized = branded.map { entry in
            guard let bundlePath = entry.bundlePath else { return entry }
            return entry.withDisplayName(
                localizedAppName(bundlePath: bundlePath, fallback: entry.name)
            )
        }
        guard detail else {
            return ProcessSample(groups: localized, cpuBaseline: newCPU, extras: nil, usage: nil)
        }

        // 附加读数：线程数（ps -M，root 进程也在内）+ 累计用量（本用户进程：
        // 磁盘 / 能耗 / 唤醒，速率按两轮差分）
        let threadCounts = ProcessDetailReader.threadCounts()
        let usageNow = ProcessDetailReader.usage(pids: rows.map(\.pid))
        var users: [Int32: String] = [:]
        for row in rows { users[row.pid] = row.user }
        var extras: [String: ProcessExtras] = [:]
        extras.reserveCapacity(localized.count)
        for entry in localized {
            var threads = 0
            var threadsKnown = false
            var readPerSecond = 0.0
            var writePerSecond = 0.0
            var readTotal: UInt64 = 0
            var writtenTotal: UInt64 = 0
            var power = 0.0
            var energy: UInt64 = 0
            var wakeupsPerSecond = 0.0
            var usageKnown = false
            for pid in entry.pids {
                if let count = threadCounts[pid] {
                    threads += count
                    threadsKnown = true
                }
                if let usage = usageNow[pid] {
                    usageKnown = true
                    readTotal += usage.disk.read
                    writtenTotal += usage.disk.written
                    energy += usage.energyNanoJoules
                    // 速率只在两轮都见得到的 pid 上有；首轮与新进程先记 0
                    if usageElapsed > 0, let base = usageBaseline[pid] {
                        readPerSecond += usage.disk.read >= base.disk.read
                            ? Double(usage.disk.read - base.disk.read) / usageElapsed : 0
                        writePerSecond += usage.disk.written >= base.disk.written
                            ? Double(usage.disk.written - base.disk.written) / usageElapsed : 0
                        // 纳焦 / 秒 = 纳瓦 → 毫瓦
                        if usage.energyNanoJoules >= base.energyNanoJoules {
                            power += Double(usage.energyNanoJoules - base.energyNanoJoules) / usageElapsed / 1e6
                        }
                        if usage.wakeups >= base.wakeups {
                            wakeupsPerSecond += Double(usage.wakeups - base.wakeups) / usageElapsed
                        }
                    }
                }
            }
            extras[entry.appKey] = ProcessExtras(
                threads: threadsKnown ? threads : nil,
                user: users[entry.mainPID] ?? "",
                diskReadPerSec: usageKnown ? readPerSecond : nil,
                diskWritePerSec: usageKnown ? writePerSecond : nil,
                diskReadBytes: usageKnown ? readTotal : nil,
                diskWriteBytes: usageKnown ? writtenTotal : nil,
                powerMilliwatts: usageKnown ? power : nil,
                energyJoules: usageKnown ? Double(energy) / 1e9 : nil,
                wakeupsPerSec: usageKnown ? wakeupsPerSecond : nil
            )
        }
        return ProcessSample(groups: localized, cpuBaseline: newCPU, extras: extras, usage: usageNow)
    }

    /// 数据源截断：CPU 前 80 ∪ 内存前 80（排行都够用，数组有界）
    nonisolated static func topEntries(_ groups: [ProcessEntry]) -> [ProcessEntry] {
        let byCPU = groups.sorted { $0.cpuPercent > $1.cpuPercent }.prefix(80)
        let byMem = groups.sorted { $0.memoryBytes > $1.memoryBytes }.prefix(80)
        var seen = Set<String>()
        return Array((byCPU + byMem).filter { seen.insert($0.appKey).inserted })
    }

    /// 解析 ps cputime：[[dd-]hh:]mm:ss[.cc] → 累计秒（double）
    nonisolated private static func parseCPUTime(_ text: String) -> Double? {
        var str = text
        var days = 0.0
        if let dash = str.firstIndex(of: "-") {
            days = Double(str[..<dash]) ?? 0
            str = String(str[str.index(after: dash)...])
        }
        let parts = str.split(separator: ":", omittingEmptySubsequences: false)
        guard !parts.isEmpty else { return nil }
        let multipliers: [Double] = [1, 60, 3600] // ss(.cc) / mm / hh
        var seconds = 0.0
        for (index, part) in parts.reversed().enumerated() {
            guard index < multipliers.count, let value = Double(part) else { return nil }
            seconds += value * multipliers[index]
        }
        return days * 86400 + seconds
    }

    /// 进程精确常驻内存（字节）：PROC_PIDTASKINFO 的 pti_resident_size，
    /// 与 Activity Monitor 同源；失败（进程退出/权限）返回 nil
    nonisolated private static func residentSize(pid: Int32) -> Int64? {
        var info = proc_taskinfo()
        let size = proc_pidinfo(
            pid, PROC_PIDTASKINFO, 0, &info, Int32(MemoryLayout<proc_taskinfo>.size)
        )
        guard size > 0 else { return nil }
        return Int64(info.pti_resident_size)
    }

    /// 品牌级归并：规范化名（小写、非字母数字→"-"）互为**词边界前缀**的
    /// 组并成一条——zcode ⊂ zcode-cli ⊂ zcode-host-local-1、
    /// zcode ⊂ zcode-computer-use。无分隔边界不并（googleupdater 不会
    /// 并进 google-chrome；login ⊄ loginwindow）。.app 组优先提供
    /// 显示名/图标/主进程；无 .app 时取最短名做品牌名。
    nonisolated private static func brandTokenMerge(_ entries: [ProcessEntry]) -> [ProcessEntry] {
        func normalize(_ name: String) -> String {
            let mapped = name.lowercased().map { ch -> Character in
                (ch.isLetter || ch.isNumber) ? ch : "-"
            }
            return String(mapped).trimmingCharacters(in: CharacterSet(charactersIn: "-"))
        }

        // 预计算规范化名；规范化为空（纯符号名）回退 appKey，保证不丢数据
        var normalized: [(norm: String, entry: ProcessEntry)] = entries.map {
            let norm = normalize($0.name)
            return (norm.isEmpty ? "key:\($0.appKey)" : norm, $0)
        }
        // 短名在前：品牌先落座，长名随后认前缀归入
        normalized.sort { $0.norm.count < $1.norm.count }
        var result: [(norm: String, entry: ProcessEntry)] = []
        // 原来对每个 item 线性扫全部品牌做 hasPrefix（O(n²)＋每次比较都
        // 拼一次 "brand-"，600 组在 Debug 构建下 ≈150ms/轮，面板常开就是
        // 持续几个百分点 CPU）。改查哈希：item 的全部 "-" 边界前缀逐个
        // 查表。语义等价——result 内任意两个品牌互不为前缀（是前缀的话
        // 后者处理时必已并入前者），所以命中若存在则唯一
        var indexByNorm: [String: Int] = [:]
        for item in normalized {
            var matchedIndex: Int?
            var prefix = item.norm
            while true {
                if let idx = indexByNorm[prefix] {
                    matchedIndex = idx
                    break
                }
                guard let lastDash = prefix.lastIndex(of: "-") else { break }
                prefix = String(prefix[..<lastDash])
            }
            if let idx = matchedIndex {
                let brand = result[idx]
                let pids = brand.entry.pids + item.entry.pids
                // .app 身份优先（真实应用名 + 图标 + 可优雅退出的主进程）
                let preferApp = item.entry.isApp && !brand.entry.isApp
                let mainPID = preferApp ? item.entry.mainPID : brand.entry.mainPID
                result[idx].entry = ProcessEntry(
                    appKey: preferApp ? item.entry.appKey : brand.entry.appKey,
                    name: preferApp ? item.entry.name : brand.entry.name,
                    executablePath: preferApp ? item.entry.executablePath : brand.entry.executablePath,
                    pids: [mainPID] + pids.filter { $0 != mainPID },
                    cpuPercent: brand.entry.cpuPercent + item.entry.cpuPercent,
                    cpuSeconds: brand.entry.cpuSeconds + item.entry.cpuSeconds,
                    memoryBytes: brand.entry.memoryBytes + item.entry.memoryBytes
                )
            } else {
                indexByNorm[item.norm] = result.count
                result.append(item)
            }
        }
        return result.map(\.entry)
    }

    /// 反向域名风格的可执行名转可读显示名：
    /// com.apple.WebKit.WebContent → "WebKit WebContent"、
    /// com.apple.audio.SandboxHelper → "SandboxHelper"、
    /// com.apple.xpc.launchd → "Xpc Launchd"。
    /// 规则：剥掉开头的全小写域名段（com/apple/tencent…），其余按点
    /// 拆开空格连接（保留各自大小写——WebKit 不能拆成 Web Kit），
    /// 小写开头的段首字母大写。非反向域名风格（coreaudiod/python/
    /// loginwindow）原样返回
    nonisolated static func prettifyName(_ raw: String) -> String {
        let parts = raw.split(separator: ".", omittingEmptySubsequences: false).map(String.init)
        guard parts.count >= 2, parts[0].count >= 2,
              parts[0].allSatisfy({ $0.isLowercase && $0.isLetter })
        else { return raw }
        // 剥掉开头连续的全小写域名段（com/apple/tencent…）；整串都是
        // 小写（com.apple.xpc.launchd 这类真守护进程）则只留最后两段，
        // 避免名字被剥空、也避免把域名段全堆进显示名
        let firstKeep = parts.firstIndex { !$0.allSatisfy { $0.isLowercase } }
            ?? max(1, parts.count - 2)
        let meaningful = parts[firstKeep...]
        let tokens = meaningful.map { token in
            token.prefix(1).uppercased() + token.dropFirst()
        }
        let joined = tokens.joined(separator: " ")
        return joined.isEmpty ? raw : joined
    }

    /// 可执行路径若位于 .app bundle 内，返回**最外层** bundle 完整路径。
    /// 必须取左起第一个 ".app/"：Chrome/Electron 类应用的 Helper 自带
    /// 嵌套 .app（…/Chrome.app/…/Helper.app/…），反向匹配会把 Helper
    /// 单独归组，Chrome 主程序与 Helper 就合不到一起了
    nonisolated private static func appBundlePath(of executablePath: String) -> String? {
        guard let range = executablePath.range(of: ".app/") else { return nil }
        return String(executablePath[executablePath.startIndex..<range.upperBound]) // 含 .app/
    }

    // MARK: 应用本地化显示名

    /// 应用 bundle 的本地化显示名（WeChat.app → "微信"）：按系统首选语言取，
    /// 和 Finder 一致。实现与缓存在 AppDisplayName——启动台的应用索引
    /// 用的是同一份，别在这里再写一遍
    nonisolated static func localizedAppName(bundlePath: String, fallback: String) -> String {
        AppDisplayName.localized(bundlePath: bundlePath, fallback: fallback)
    }
}

// MARK: - Process 输出读取

private extension Process {
    func runAndWait() throws -> String {
        let pipe = Pipe()
        standardOutput = pipe
        standardError = FileHandle.nullDevice
        try run()
        // 必须先读到 EOF 再 waitUntilExit：完整路径版 ps 输出 ~100KB，
        // 超过管道缓冲（64KB）时 ps 会阻塞在写上——先等退出再读 =
        // 双方互等死锁（曾致采样全部卡死、面板零数据、ps 进程堆积）
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        waitUntilExit()
        guard terminationStatus == 0 else { return "" }
        return String(data: data, encoding: .utf8) ?? ""
    }
}
