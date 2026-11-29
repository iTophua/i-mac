import Foundation

/// `MetricsCollector`（内存环形缓冲）与 `MonitorHistoryStore`（磁盘持久化的那一侧）
/// 之间的薄桥接层。
///
/// 为什么不让 MetricsCollector 直接调 store：store 的 `save` 是**整份覆盖**
/// 而不是增量追加，所以调用方必须自己维持一份完整列表。这份「内存镜像」
/// 加上下面的节流策略，正是这里存在的全部理由——Collector 只该关心采样，
/// 不该知道磁盘上有 5040 条上限，也不该知道「多久写一次合适」。
///
/// 为什么整体 @MainActor：镜像数组只在主线程被读改，天然串行；
/// 真正阻塞的文件 I/O 已经下沉到 store 自己的后台队列里了。
@MainActor
final class MonitorHistoryBridge {
    static let shared = MonitorHistoryBridge()

    private let store: MonitorHistoryStore

    /// 磁盘内容的内存镜像。首次读盘后建立，之后 append + 整份写出。
    private var cached: [MonitorHistoryStore.Sample] = []
    private var didLoad = false
    /// 读盘进行中：此刻内存镜像还是空的，写出去会把磁盘上的历史盖掉
    private var isLoading = false

    /// 上次真正写盘的时刻（冷启动按 .distantPast 处理，首条即触发一次写入）
    private(set) var lastWriteAt: Date = .distantPast

    private init() {
        store = MonitorHistoryStore.shared
    }

    #if DEBUG
    /// 离线测试用：指向临时目录的 store
    init(store: MonitorHistoryStore) {
        self.store = store
    }
    #endif

    // MARK: - 读取

    /// 首次调用会读盘，之后直接返回内存镜像。
    ///
    /// 读盘走后台 Task：一次 `load()` 是几百 KB 的文件读 + JSON decode，
    /// 而调用方（面板冷启动）就在主线程上等着续关系列，直接同步读会把首帧拖住。
    func loadIfNeeded() async -> [MonitorHistoryStore.Sample] {
        if didLoad { return cached }
        didLoad = true
        isLoading = true
        defer { isLoading = false }
        let store = self.store
        let loaded = await Task.detached(priority: .utility) { store.load() }.value
        // store 内部已排过序，这里再排一次是防御：万一将来换了写入通道，
        // 恢复出来的点必须严格升序才能安全地前插到 Collector 的环形缓冲上
        cached = loaded.sorted { $0.t < $1.t }
        return cached
    }

    // MARK: - 写入

    /// 追加一个采样点，并按节流窗口决定是否真正落盘。
    ///
    /// 节流 120s 的取舍：曲线的最小时间粒度是 5 分钟窗口（见 MonitorTrendRange），
    /// 比这更密的落盘点对跨会话分析没有增量价值，却要每 2 分钟重写一份几百 KB
    /// 的文件。120s 既能保证「关掉 App 也不丢太久的数据」，又把写盘次数压到
    /// 每小时 30 次这个量级。
    func record(_ snapshot: MetricsSnapshot, throttle: TimeInterval = 120) {
        guard didLoad, !isLoading else { return }
        // 约两分钟落一个点（MonitorHistoryStore.maxCount 就是按这个粒度定的 7 天）。
        // 每个采样都往里塞的话 5040 条只够 21 小时，重启后「24 小时」曲线拼不回来
        guard Date().timeIntervalSince(lastWriteAt) >= throttle else { return }
        cached.append(Self.sample(from: snapshot))
        trimCache()
        flush()
    }

    /// 无条件落盘（异步，日常节流窗口到期时用）
    func flush() {
        guard didLoad, !isLoading else { return }
        lastWriteAt = Date()
        store.save(cached)
    }

    /// 无条件**同步**落盘：等写盘完成才返回。
    /// 只在进程即将退出/模块被关闭时调用——那时异步派发已经没有意义了，
    /// 队列上的任务还没排上队进程可能就没了
    func flushSync() {
        // 没读过盘就没有可信的镜像可写：启动时模块是停用状态的话，register 会直接
        // 走到 deactivate → 这里，拿一份空数组把磁盘上的历史整个盖掉
        guard didLoad, !isLoading else { return }
        lastWriteAt = Date()
        store.saveSync(cached)
    }

    // MARK: - 转换

    /// 内存镜像不必比 store 保留得多：里面能装下的上限也就是 maxCount，
    /// 多留一点余量是为了让 save 内部的去重/排序有空间，超出的丢最老的
    private func trimCache() {
        let limit = MonitorHistoryStore.maxCount + 64
        guard cached.count > limit else { return }
        cached.removeFirst(cached.count - limit)
    }

    /// MetricsSnapshot → 落盘样本（只保留画趋势图必需的标量）
    static func sample(from snapshot: MetricsSnapshot) -> MonitorHistoryStore.Sample {
        var sample = MonitorHistoryStore.Sample()
        sample.t = snapshot.timestamp.timeIntervalSince1970
        sample.cpu = snapshot.cpuUsage
        sample.cpuU = snapshot.cpuUserUsage
        sample.cpuS = snapshot.cpuSystemUsage
        sample.memUsed = snapshot.memoryUsed
        sample.memTotal = snapshot.memoryTotal
        sample.diskFree = snapshot.diskFree
        sample.diskTotal = snapshot.diskTotal
        sample.dn = snapshot.networkDownBytesPerSec
        sample.up = snapshot.networkUpBytesPerSec
        // -1 表示无电池，这条语义必须原样穿透——落成 0 会让恢复出来的
        // 曲线在台式机上画出一条「电量 0%」的假线
        sample.batt = snapshot.batteryPercent
        sample.temp = snapshot.cpuTemperature
        return sample
    }

    /// 落盘样本 → MetricsSnapshot（冷启动恢复用）
    ///
    /// 只回填当初落盘的那些字段：perCoreUsage / bluetoothBatteries 这些
    /// 既没存也不该存（蓝牙设备名属于隐私），恢复后留空。
    /// UI 图表只消费落盘的那几个标量，不会有可见差异。
    static func snapshot(from sample: MonitorHistoryStore.Sample) -> MetricsSnapshot {
        var snapshot = MetricsSnapshot()
        snapshot.timestamp = Date(timeIntervalSince1970: sample.t)
        snapshot.cpuUsage = sample.cpu
        snapshot.cpuUserUsage = sample.cpuU
        snapshot.cpuSystemUsage = sample.cpuS
        snapshot.memoryUsed = sample.memUsed
        snapshot.memoryTotal = sample.memTotal
        snapshot.diskFree = sample.diskFree
        snapshot.diskTotal = sample.diskTotal
        snapshot.networkDownBytesPerSec = sample.dn
        snapshot.networkUpBytesPerSec = sample.up
        snapshot.batteryPercent = sample.batt
        snapshot.cpuTemperature = sample.temp
        return snapshot
    }
}
