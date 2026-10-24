import Foundation

/// 监控历史的磁盘持久化。
///
/// 为什么单独抽一层：`MetricsCollector.history` 只是内存环形缓冲（上限 8640 点），
/// 进程一退数据就没了 —— 而趋势曲线真正的价值是跨会话对比（今天上午
/// vs 昨天同一时段）。这里把「画图需要的那几个数字」落到磁盘，冷启动时
/// 读回来补到曲线上，用户感知是一条连续的线而不是从零开始。
///
/// 为什么整读整写而不用数据库：数据量有恒定上限（5040 条 × 11 个数字
/// ≈ 几百 KB），没有任何查询需求，每次都是全量读写。JSON + 原子替换
/// 是这里最省心的组合，而且文件格式可读，出问题时肉眼就能看。
///
/// 为什么不标 @MainActor：写入要走后台队列；标了主 actor 反而会把
/// 序列化开销压到 UI 线程上，影响面板掉帧。线程安全由内部那把串行队列
/// 保证，load/save 从任意线程调都安全。
final class MonitorHistoryStore {
    static let shared = MonitorHistoryStore()

    /// 精简采样点（落盘只存图表需要的字段，不存进程名/路径等任何隐私信息）
    ///
    /// 为什么字段名这么短：JSON 的每个 key 会在 5040 条里重复出现一次，
    /// 短 key 能把文件体积压掉近一半；可读性由 Swift 侧的属性名兜底。
    ///
    /// 为什么不直接复用 MetricsSnapshot：它带着 perCoreUsage、
    /// bluetoothBatteries（含蓝牙设备名）等隐私或易变字段，既放大文件，
    /// 也让人不敢长期留盘。磁盘上只留「画趋势图必须的那几个标量」。
    ///
    /// 为什么全部字段都有默认值：以后新增字段时，旧版本写出的文件仍能
    /// 整体 decode 成功（缺失键取 0），而不是因为一个 key 不存在导致
    /// 整份历史被判为损坏、直接丢弃。
    struct Sample: Codable, Equatable {
        var t: TimeInterval = 0        // UNIX 时间戳（秒）
        var cpu: Double = 0            // 总占用 0–1
        var cpuU: Double = 0           // 用户态 0–1
        var cpuS: Double = 0           // 系统态 0–1
        var memUsed: Int64 = 0
        var memTotal: Int64 = 0
        var diskFree: Int64 = 0
        var diskTotal: Int64 = 0
        var dn: Double = 0             // 下行 B/s
        var up: Double = 0             // 上行 B/s
        var batt: Double = -1          // 电量百分比，-1 = 无电池
        var temp: Double = 0           // CPU 温度 °C，0 = 读不到
    }

    /// 保留窗口（超过即丢弃）：7 天 —— 再长对用户没有决策价值，
    /// 但会让文件和内存线性膨胀
    static let retention: TimeInterval = 7 * 24 * 3600

    /// 条数上限：约 2 分钟一个点 × 7 天 = 5040。
    ///
    /// 为什么是这个数：history 加到历史的是「低频采样点」（后台 15s 一轮
    /// 里再降频到 ~2 分钟一点），7×24×30 = 5040 刚好覆盖一周；上限本身
    /// 也是防御——哪怕将来忘了降频（每点 2s），文件也不会无限增长，
    /// 到顶就把最老的点扔掉。
    static let maxCount = 5040

    private let fileManager = FileManager.default
    /// 唯一的一把串行队列：所有磁盘写入都序列化在它上面，
    /// 多次快速调用 save（比如 app 退出前连着触发几处）不会互相覆盖，
    /// 也不会有两个线程同时摸同一个临时文件
    private let queue = DispatchQueue(label: "imac.monitor.history", qos: .utility)
    private let directoryURL: URL
    private let fileURL: URL

    init(rootDirectory: URL? = nil) {
        let root = rootDirectory ?? Self.defaultRoot()
        directoryURL = root
        fileURL = root.appendingPathComponent("monitor-history.json", isDirectory: false)
        // 目录不存在要先建；失败（只读沙箱等）静默忽略，后续写入也会失败，
        // 但绝不能因此崩掉启动流程
        try? fileManager.createDirectory(at: root, withIntermediateDirectories: true)
    }

    /// 默认落盘位置：Application Support/iMac/
    static func defaultRoot() -> URL {
        let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        return support.appendingPathComponent("iMac", isDirectory: true)
    }

    /// 读取（首次/文件损坏返回空数组，绝不抛错）
    ///
    /// 可以直接从任意线程调用：和 save 并发也不会读到半个文件 ——
    /// save 用原子替换， reader 看到的要么是旧完整文件，要么是新完整文件。
    func load() -> [Sample] {
        guard let data = try? Data(contentsOf: fileURL),
              let decoded = try? JSONDecoder().decode([Sample].self, from: data)
        else { return [] }
        // 兜底过滤过期点：用户可能一个月没开 app，磁盘上还留着窗口外的
        // 旧数据，交给每个调用方裁一遍太容易漏，这里统一做一次
        let cutoff = Date().timeIntervalSince1970 - Self.retention
        return decoded.filter { $0.t >= cutoff }
    }

    /// 写入（后台队列 + 原子替换；内部会按时长与条数裁剪）
    ///
    /// 便于调用方增量保存：load() → append → save()。空荡荡的、有一点脏的
    /// 都没关系，这里会重新排序并去重。
    ///
    /// 异步是常态：几百 KB 的 JSON 在 UI 线程上序列化会掉帧，日常落盘不该
    /// 让用户感觉到。退出前要用 `saveSync`——见那里的说明
    func save(_ samples: [Sample]) {
        // 入参是值类型数组，跨线程是安全的拷贝；后续所有裁剪都在队列上做
        queue.async { [self] in
            commit(samples)
        }
    }

    /// 同步写入：等这次提交真的落盘了才返回。
    ///
    /// 为什么必须有它：`save` 派发到后台队列就立刻返回了，而进程不会等
    /// 那个队列——退出时用它写，很可能还没排上队 app 就没了。退出是唯一
    /// 一次可以接受在主线程上做序列化的时机（几十毫秒，且界面马上就要没
    /// 了），换来的是"最近这一段的点确实写到了磁盘上"
    func saveSync(_ samples: [Sample]) {
        queue.sync { commit(samples) }
    }

    // MARK: - 内部

    /// 排序 → 去重 → 按时间与条数裁剪 → 编码 → 原子替换
    private func commit(_ samples: [Sample]) {
        let cutoff = Date().timeIntervalSince1970 - Self.retention

        // 1) 升序：调用方是 append 进来的，理论上已有序，但重启恢复拼接
        //    内存 history 与磁盘结果时顺序可能打乱，统一排一次最省心
        let ascending = samples.sorted { $0.t < $1.t }

        // 2) 去重：同一时间戳可能来自「磁盘旧点 + 内存新点」两条来源，
        //    重了会在曲线上画出一个自交的折线段
        var unique: [Sample] = []
        unique.reserveCapacity(ascending.count)
        var seen = Set<TimeInterval>()
        for sample in ascending where seen.insert(sample.t).inserted {
            unique.append(sample)
        }

        // 3) 裁掉窗口外的：以 t 升序找到第一个还在窗口里的点，
        //    整段前缀一起删（找不到说明全部过期 → 清空）
        if let firstValid = unique.firstIndex(where: { $0.t >= cutoff }) {
            unique.removeSubrange(unique.startIndex..<firstValid)
        } else {
            unique.removeAll()
        }

        // 4) 条数上限：超出部分一律丢最老的（曲线的老尾巴信息量最低）
        if unique.count > Self.maxCount {
            unique.removeFirst(unique.count - Self.maxCount)
        }

        guard let data = try? JSONEncoder().encode(unique) else { return }
        try? fileManager.createDirectory(at: directoryURL, withIntermediateDirectories: true)

        // 临时文件必须和目标文件同目录：replaceItemAt 走的是 rename(2)，
        // 跨目录（跨卷）会退化成复制甚至失败。加 UUID 后缀是为了避免
        // 并发的两次写入争同一个临时名
        let temporaryURL = directoryURL
            .appendingPathComponent("monitor-history.\(UUID().uuidString).tmp", isDirectory: false)
        // 为什么必须原子替换而不是直接 write(to:)：写盘是「先截断、再逐
        // 字节写」的过程，而用户随时可能按 Cmd+Q —— 写到一半退出会留下
        // 被截断的 JSON，下次 decode 失败 → 整份历史清零。replaceItemAt
        // 把「换文件」变成一次 rename(2)，读者看到的要么是旧完整文件，
        // 要么是新的完整文件，绝不可能是半成品。
        do {
            try data.write(to: temporaryURL)
            if fileManager.fileExists(atPath: fileURL.path) {
                _ = try fileManager.replaceItemAt(fileURL, withItemAt: temporaryURL)
            } else {
                // 首次写入没有「原文件」可替换，直接改名到位
                try fileManager.moveItem(at: temporaryURL, to: fileURL)
            }
        } catch {
            // 走到这里说明这一步没成功，目标文件仍是上一次的完整版本，
            // 无需回滚；只需清掉临时文件（UUID 后缀也意味着留着会堆积）
            try? fileManager.removeItem(at: temporaryURL)
        }
    }
}

// why @unchecked：本类所有磁盘访问都序列化在内部那把串行队列上，load/save
// 从任意线程调用都是安全的、不需要调用方额外同步。标注 Sendable 是为了让
// 共享实例可以合法地进入 Task.detached —— 否则从后台任务访问 shared 会被
// 并发检查判为「非 Sendable 全局」并持续报 warning，逼迫调用方绕道。
extension MonitorHistoryStore: @unchecked Sendable {}
