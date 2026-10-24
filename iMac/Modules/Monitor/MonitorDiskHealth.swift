import Foundation

/// 磁盘健康（SMART / 介质类型 / 卷容量）+ 容量分类聚合。
///
/// 为什么单独抽一层：以前磁盘页只有「目录占用」，用户看不到这盘本身的
/// 状态 —— CleanMyMac 那类工具首屏就有 SMART 健康与 SSD/硬盘区分，
/// 这是我们补齐这块的数据层，纯静态、无状态、不碰 UI。
enum MonitorDiskHealth {

    /// SMART / 介质健康状态
    ///
    /// 为什么要四态而不是 Bool：SMART 在很多机器上压根不可用（虚拟机、
    /// 部分外置盘、缺少驱动），把「不支持」和「读失败」都压成 false 会让
    /// UI 显示误导性的绿色对勾 —— 用户以为盘是健康的，其实我们从没读到过。
    enum Status: String {
        case verified = "Verified"
        case failing = "Failing"
        case unsupported = "不支持"
        case unknown = "未知"
        /// 供 UI 选色：true = 需要注意（红/橙），false = 正常或未知（用中性色）
        var needsAttention: Bool { self == .failing }
        var isAvailable: Bool { self == .verified || self == .failing }
    }

    struct Report {
        let status: Status
        /// 介质类型描述，如 "SSD（内置）" / "硬盘"；读不到为 nil
        let medium: String?
        let volumeFree: Int64
        let volumeTotal: Int64
    }

    /// 读取磁盘健康（异步；diskutil 是外部进程，不能在 UI 线程等）
    ///
    /// 失败/无 SMART 信息时返回 .unsupported 或 .unknown，绝不返回 nil ——
    /// 磁盘页不该因为一次 diskutil 失败就整块消失。
    static func report() async -> Report {
        // diskutil 要 spawn 进程 + 扫-IORegistry，几十毫秒起步；放到
        // 后台 Task 里，调用方 await 到结果，UI 线程不被拖住
        let probe = await Task.detached(priority: .utility) { Self.probe() }.value
        let capacity = Self.volumeCapacity()
        return Report(
            status: probe.status,
            medium: probe.medium,
            volumeFree: capacity.free,
            volumeTotal: capacity.total
        )
    }

    // MARK: - 内部实现

    /// 后台 Task 回来的中间结果：只放基本类型（天然 Sendable），
    /// 免得把 [String: Any] 这种非 Sendable 的 plist 字典跨隔离区搬运
    /// 而触发并发告警 —— 解析在子线程做完，只把结论带回来
    private struct Probe {
        var status: Status = .unknown
        var medium: String?
    }

    /// 跑 `/usr/sbin/diskutil info -plist /` 并解析出 SMART 状态与介质类型
    private static func probe() -> Probe {
        guard let info = plistFromDiskutil() else {
            // diskutil 压根没跑起来（系统限制/二进制缺失）→ 状态未知，
            // 而不是「不支持」：后者听起来像设备本身的结论
            return Probe(status: .unknown, medium: nil)
        }

        var result = Probe()
        result.status = Self.smartStatus(from: info)
        result.medium = Self.mediumDescription(from: info)
        return result
    }

    /// 用 Process 取 diskutil 的 plist 输出（同步，只在后台队列调用）
    private static func plistFromDiskutil() -> [String: Any]? {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/sbin/diskutil")
        process.arguments = ["info", "-plist", "/"]
        let pipe = Pipe()
        process.standardOutput = pipe
        // stderr 直接丢弃：这里的每个失败分支都有兜底值，控制台噪音没必要留
        process.standardError = FileHandle.nullDevice
        do {
            try process.run()
        } catch {
            return nil
        }
        // 必须**先读管道到 EOF 再 waitUntilExit**：diskutil/du 这类输出的
        // plist 轻松超过管道缓冲（64KB），子进程会阻塞在 write 上等我们读，
        // 而我们若先 waitUntilExit 等它退 —— 双方互等，死锁（本项目
        // StorageScanStore 里踩过这个坑，曾导致扫描永久卡死进程堆积）
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        guard process.terminationStatus == 0, !data.isEmpty else { return nil }
        guard let plist = try? PropertyListSerialization.propertyList(from: data, format: nil),
              let dictionary = plist as? [String: Any]
        else { return nil }
        return dictionary
    }

    private static func smartStatus(from info: [String: Any]) -> Status {
        guard let raw = info["SMARTStatus"] as? String else {
            // 没有这个键 = 设备不提供 SMART（虚拟机镜像、部分 USB 桥接盘）
            return .unsupported
        }
        switch raw {
        case "Verified": return .verified
        case "Failing": return .failing
        case "Not Supported": return .unsupported
        default: return .unknown
        }
    }

    /// 介质描述：「固态与否」+「内置还是外置」拼成一行展示文案
    private static func mediumDescription(from info: [String: Any]) -> String? {
        // SolidState 缺失时不敢猜 SSD：APFS 卷几乎都在 SSD 上（Fusion
        // Drive/HDD 上也能建），但 UI 上「SSD」是硬件结论，宁可不显示
        guard let isSolidState = optionalBool(info["SolidState"]) else { return nil }
        let kind = isSolidState ? "SSD" : "硬盘"

        // 位置优先看布尔式的 Removable，退回 DeviceLocation 字符串
        // （"Internal" / "External"）；两者都没有就只给介质类型，不编造位置
        if let removable = optionalBool(info["Removable"]) {
            return "\(kind)（\(removable ? "外置" : "内置")）"
        }
        if let location = info["DeviceLocation"] as? String, !location.isEmpty {
            switch location {
            case "Internal": return "\(kind)（内置）"
            case "External": return "\(kind)（外置）"
            default: break
            }
        }
        return kind
    }

    /// diskutil plist 里同一个字段可能是 Bool 也可能是 "Yes"/"No" 字符串
    /// （不同 macOS 版本输出不统一），统一在这里收敛
    private static func optionalBool(_ value: Any?) -> Bool? {
        switch value {
        case let flag as Bool: return flag
        case let text as String:
            switch text.lowercased() {
            case "yes", "true", "1": return true
            case "no", "false", "0": return false
            default: return nil
            }
        default: return nil
        }
    }

    /// 根卷容量。
    ///
    /// 为什么用 volumeAvailableCapacityForImportantUsage 而不是裸
    /// volumeAvailableCapacity：APFS 卷上躺着 Time Machine 本地快照、
    /// 可自动回收的缓存/换页文件，裸值会把「系统随时能吐出来」的那部分
    /// 也算成可用，显示偏大；ImportantUsage 口径与系统「存储空间」设置页
    /// 一致，是用户真正能消耗的空间。拿不到时退回裸值，总比显示 0 好。
    private static func volumeCapacity() -> (free: Int64, total: Int64) {
        guard let values = try? URL(fileURLWithPath: "/").resourceValues(forKeys: [
            .volumeTotalCapacityKey,
            .volumeAvailableCapacityForImportantUsageKey,
            .volumeAvailableCapacityKey,
        ]) else { return (0, 0) }
        let total = values.volumeTotalCapacity.map { Int64($0) } ?? 0
        // 两个键类型不同（ImportantUsage 是 Int64、裸值是 Int），
        // 各自转一次再兜底，不能直接用 ?? 串
        if let important = values.volumeAvailableCapacityForImportantUsage {
            return (important, total)
        }
        return (values.volumeAvailableCapacity.map { Int64($0) } ?? 0, total)
    }
}

/// 容量分类中的一个展示分组。
///
/// 为什么要存 paths：UI 的详情/下钻（点「开发」看具体是哪些目录）需要它，
/// 而 already scanned 的结果在展示时通常已经丢了上下文。
struct DiskCategory: Identifiable, Hashable {
    var id: String { name }
    let name: String        // 应用 / 文稿与桌面 / 下载 / 媒体 / 开发 / 缓存 / 废纸篓 / 系统与其他
    let bytes: Int64
    let paths: [String]
}

extension MonitorDiskHealth {
    /// 把「路径 → 字节」的扫描结果归类成展示分组。
    ///
    /// unknownBytes 用来兜底「系统与其他」= 已用空间 − 已扫描之和（可为 0）：
    /// 没有它的话，扫描不到的系统目录（/System、受权限保护的目录）会被漏掉，
    /// 各组加起来对不上「已用」，条形图看着像丢了几百 GB。
    ///
    /// 返回按字节降序；bytes == 0 的组不返回（空组占位只会让图变啰嗦）。
    static func categories(sizes: [String: Int64], home: String, unknownBytes: Int64) -> [DiskCategory] {
        // 规则顺序即优先级：命中第一条就不再往下比。home 用绝对路径拼，
        // 保证跟调用方传进来的 NSHomeDirectory() 口径完全一致
        let prefix = home.hasSuffix("/") ? home : home + "/"
        let rules: [(name: String, prefixes: [String])] = [
            ("应用", ["/Applications", "\(prefix)Applications"]),
            ("文稿与桌面", ["\(prefix)Documents", "\(prefix)Desktop"]),
            ("下载", ["\(prefix)Downloads"]),
            ("媒体", ["\(prefix)Movies", "\(prefix)Pictures", "\(prefix)Music"]),
            ("开发", ["\(prefix)Library/Developer"]),
            ("缓存", ["\(prefix)Library/Caches"]),
            ("废纸篓", ["\(prefix).Trash"]),
        ]

        var buckets: [String: (bytes: Int64, paths: [String])] = [:]
        for rule in rules { buckets[rule.name] = (0, []) }

        for (path, bytes) in sizes {
            guard let name = rules.first(where: { rule in
                rule.prefixes.contains { isPath(path, under: $0) }
            })?.name else { continue }
            var bucket = buckets[name] ?? (0, [])
            bucket.bytes += bytes
            bucket.paths.append(path)
            buckets[name] = bucket
        }

        // 字典迭代顺序不稳定 → 组内路径排个序，保证同一份输入的输出稳定
        var result: [DiskCategory] = rules.compactMap { rule in
            guard let bucket = buckets[rule.name], bucket.bytes > 0 else { return nil }
            return DiskCategory(name: rule.name, bytes: bucket.bytes, paths: bucket.paths.sorted())
        }
        if unknownBytes > 0 {
            result.append(DiskCategory(name: "系统与其他", bytes: unknownBytes, paths: []))
        }
        return result.sorted { $0.bytes > $1.bytes }
    }

    /// 前缀匹配：必须命中完整的一段路径分量，避免 "/Applications" 误吃掉
    /// "/ApplicationsBackup" 这类名字挨着的目录
    private static func isPath(_ path: String, under prefix: String) -> Bool {
        path == prefix || path.hasPrefix(prefix.hasSuffix("/") ? prefix : prefix + "/")
    }
}
