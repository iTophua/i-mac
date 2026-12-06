import Foundation
import SwiftUI

/// Mac 健康度与「今日建议」的数据层：把一次指标快照翻译成「待处理问题清单」
/// 与可点击执行的建议列表。
///
/// 设计口径（对标 CleanMyMac 的健康度 + 待处理项）：
/// - 本文件是纯计算层，不含任何 View，也不做磁盘/内存的实际操作；
///   动作以 `Action` 描述，由视图层映射到具体模块调用。
/// - 判定阈值集中在下方常量里，并写明取值理由：健康度必须可解释，
///   否则用户点进来只看到分数而不知道该做什么。
/// - 输入只有一次 `MetricsSnapshot`（瞬时快照），因此判定是"当前状态"
///   而非趋势；趋势相关的判断交给 `MonitorTrend` 的时间窗口切片。
enum MonitorHealth {

    // MARK: - 阈值常量

    /// 启动盘可用空间占比下限（10%）。低于此值时 APFS 的写入放大、
    /// Spotlight 索引与 swap 扩张都会明显掉速，且系统更新无法进行——
    /// 10% 是 macOS 长期沿用的"空间不足"提示档位。
    private static let diskFreeRatioFloor = 0.10

    /// swap 占用告警线（512MB）。macOS 有 swap 是正常的，但超过数百 MB
    /// 说明物理内存已经不够用，随机读写延迟会被磁盘换页放大，体感卡顿。
    private static let swapHeavyBytes: Int64 = 512 << 20

    /// CPU 占用告警线（85%）。取整档 100% 太迟钝（满载瞬间才会命中），
    /// 85% 意味着已经没有调度余量，UI 响应开始受影响。
    private static let cpuUsageCeiling = 0.85

    /// CPU 温度告警线（95°C）。Apple Silicon 的降频阈值在 100°C 附近，
    /// 95°C 留出预警余量，让用户先排查风道而不是等到性能掉一半。
    private static let cpuTemperatureCeiling = 95.0

    /// 电池健康度下限（80%）。Apple 官方"建议维修"的分界线：
    /// 低于此值续航与峰值性能都不可预期。
    private static let batteryHealthFloor = 0.80

    /// 低电量提醒线（20%）。与 macOS 首次低电量弹窗同档。
    private static let batteryLowPercent = 20.0

    /// 清单最多显示几条。健康度面板空间有限，超过 3 条会挤掉图表区域，
    /// 且与 CleanMyMac 的建议卡片数量一致（首屏即可读完）。
    static let issueDisplayLimit = 3

    // MARK: - 模型

    /// 问题严重度：决定清单排序与整体评级颜色。rawValue 递增即严重度递增。
    enum Severity: Int, Comparable {
        case low = 1
        case medium = 2
        case high = 3

        static func < (lhs: Self, rhs: Self) -> Bool { lhs.rawValue < rhs.rawValue }
    }

    /// 点击问题/建议后要执行的动作；由视图层映射到具体模块调用
    enum Action: Equatable {
        case smartScan
        case junkClean
        case purgeMemory
        case openBattery
        case none
    }

    /// 一条待处理问题。`kind` 是稳定标识（同一类问题跨刷新不变），
    /// 视图层可用它做展开态记忆与 Diff 动画。
    struct Issue: Identifiable {
        let kind: String          // 稳定标识，如 "diskLow"
        let title: String
        let detail: String
        let severity: Severity
        let action: Action
        var id: String { kind }
    }

    /// 今日建议卡片。与 Issue 同源（复用标题与说明），因此 `id` 直接取
    /// title——下游 `suggestions` 已按 action 去重，同一 action 只保留
    /// 严重度最高的一条，title 不会重复，ForEach 的渲染才稳定。
    struct Suggestion: Identifiable {
        let title: String
        let detail: String
        let action: Action
        var id: String { title }
    }

    // MARK: - 问题清单

    /// 从一次快照推导待处理问题（按严重度降序）。
    /// 同一时刻最多产生 7 类问题，无 Yes/No 之外的中间态——有就是有，
    /// 便于用户对照阈值复核。
    static func issues(from snapshot: MetricsSnapshot) -> [Issue] {
        var found: [Issue] = []

        if let issue = diskIssue(from: snapshot) { found.append(issue) }
        if let issue = memoryPressureIssue(from: snapshot) { found.append(issue) }
        if let issue = swapIssue(from: snapshot) { found.append(issue) }
        if let issue = cpuIssue(from: snapshot) { found.append(issue) }
        if let issue = thermalIssue(from: snapshot) { found.append(issue) }
        // 无电池（batteryPercent < 0，台式机/台灯模式）时下面两类的内部
        // 守卫会返回 nil，不会产生"电池 0%"这类伪问题
        if let issue = batteryHealthIssue(from: snapshot) { found.append(issue) }
        if let issue = batteryLowIssue(from: snapshot) { found.append(issue) }

        // 严重度降序：用户首屏看到的第一个问题就是最该处理的那个
        return found.sorted { $0.severity > $1.severity }
    }

    // MARK: - 兜底建议

    /// 系统一切正常时也要给一个正向动作，否则清单会空一块，用户不知道
    /// 这个区域是"没问题"还是"没加载出数据"。
    ///
    /// 为什么是这样的形态而不是一份"建议列表"：清单在有问题时直接列出
    /// 问题（每条都带可执行动作），只剩"没问题"这一种情况需要它，那么
    /// 唯一一条兜底条目就该是唯一的真相来源——视图层不必再抄一份
    static var defaultSuggestion: Suggestion {
        Suggestion(
            title: "运行一次智能扫描",
            detail: "对系统做一次智能扫描，清理垃圾、排查大文件，保持最佳状态。",
            action: .smartScan
        )
    }

    // MARK: - 评级

    /// 健康度文案 + 颜色：无问题=出色/green，仅 low=良好/cyan，
    /// 含 medium=一般/orange，含 high=较差/red。
    ///
    /// 评级由"是否出现某档问题"决定而非分数加权：加权分数会让两条 low
    /// 折抵掉一条 high，掩盖真正需要马上处理的事情。
    static func grade(for issues: [Issue]) -> (String, Color) {
        if issues.isEmpty { return ("出色", CMM.green) }
        if issues.contains(where: { $0.severity == .high }) { return ("较差", CMM.red) }
        if issues.contains(where: { $0.severity == .medium }) { return ("一般", CMM.orange) }
        return ("良好", CMM.cyan)
    }

    // MARK: - 单项判定

    private static func diskIssue(from snapshot: MetricsSnapshot) -> Issue? {
        // diskTotal 为 0 表示容量读取失败（卷不存在/权限），不能参与除法
        guard snapshot.diskTotal > 0 else { return nil }
        let freeRatio = Double(snapshot.diskFree) / Double(snapshot.diskTotal)
        guard freeRatio < diskFreeRatioFloor else { return nil }
        return Issue(
            kind: "diskLow",
            title: "磁盘空间不足",
            detail: "启动盘可用空间仅剩 \(humanBytes(snapshot.diskFree))（\(Int(freeRatio * 100))%），建议清理系统垃圾、卸载不常用的应用。",
            severity: .high,
            action: .junkClean
        )
    }

    private static func memoryPressureIssue(from snapshot: MetricsSnapshot) -> Issue? {
        switch snapshot.memoryPressureLevel {
        case 4...:
            // 临界：系统已在强制换页/压缩，响应延迟肉眼可见
            return Issue(
                kind: "memoryPressure",
                title: "内存压力危急",
                detail: "系统已处于临界内存压力，正在频繁压缩与换页，建议立即释放内存以恢复响应速度。",
                severity: .high,
                action: .purgeMemory
            )
        case 2:
            return Issue(
                kind: "memoryPressure",
                title: "内存压力偏高",
                detail: "系统内存压力处于警告级别，建议释放非活跃内存，避免进一步恶化。",
                severity: .medium,
                action: .purgeMemory
            )
        default:
            // 1 正常；0 出现在 sysctl 读取失败时，宁可不报也不误报
            return nil
        }
    }

    private static func swapIssue(from snapshot: MetricsSnapshot) -> Issue? {
        guard snapshot.swapUsed > swapHeavyBytes else { return nil }
        return Issue(
            kind: "swapHeavy",
            title: "交换空间占用过高",
            detail: "已使用 \(humanBytes(snapshot.swapUsed)) 交换空间，磁盘换页会明显拖慢响应，建议释放内存。",
            severity: .medium,
            action: .purgeMemory
        )
    }

    private static func cpuIssue(from snapshot: MetricsSnapshot) -> Issue? {
        guard snapshot.cpuUsage > cpuUsageCeiling else { return nil }
        return Issue(
            kind: "cpuHot",
            title: "CPU 占用持续偏高",
            detail: "当前 CPU 占用 \(Int(snapshot.cpuUsage * 100))%，已接近满载，留意是否有进程异常占用。",
            severity: .medium,
            action: .none
        )
    }

    private static func thermalIssue(from snapshot: MetricsSnapshot) -> Issue? {
        // 0 表示读不到传感器（无 SMC 读数/虚拟机），不能当成 0°C 判定
        guard snapshot.cpuTemperature > cpuTemperatureCeiling else { return nil }
        return Issue(
            kind: "thermal",
            title: "CPU 温度过高",
            detail: "CPU 温度 \(Int(snapshot.cpuTemperature))°C，已接近降频阈值，建议检查散热风道与高负载进程。",
            severity: .medium,
            action: .none
        )
    }

    private static func batteryHealthIssue(from snapshot: MetricsSnapshot) -> Issue? {
        // maxCapacity 为 0 = 本次没读到 mAh（Apple Silicon 上可能落在
        // 百分数键上导致取值失败），此时算出的健康度会是 0%，必须拦掉
        guard snapshot.batteryPercent >= 0,
              snapshot.batteryDesignCapacity > 0,
              snapshot.batteryMaxCapacity > 0
        else { return nil }
        let health = Double(snapshot.batteryMaxCapacity) / Double(snapshot.batteryDesignCapacity)
        guard health < batteryHealthFloor else { return nil }
        return Issue(
            kind: "batteryHealth",
            title: "电池健康度下降",
            detail: "电池最大容量仅为设计容量的 \(Int(health * 100))%，已低于 80%，可考虑更换电池。",
            severity: .medium,
            action: .openBattery
        )
    }

    private static func batteryLowIssue(from snapshot: MetricsSnapshot) -> Issue? {
        // percent < 0 = 无电池；充电中不提示，否则每次插电都会弹一条建议
        guard snapshot.batteryPercent >= 0,
              snapshot.batteryPercent < batteryLowPercent,
              !snapshot.batteryCharging
        else { return nil }
        return Issue(
            kind: "batteryLow",
            title: "电量偏低",
            detail: "剩余电量 \(Int(snapshot.batteryPercent))%，当前未充电，建议接入电源以维持性能。",
            severity: .low,
            action: .none
        )
    }

    // MARK: - 格式化

    /// 字节 → 人类可读字符串。不用 ByteCountFormatter：它并非 Sendable，
    /// 而本层可能被非主线程调用；同时它的十进制档位（GB=10^9）与磁盘
    /// 容量页常用的二进制口径不一致，自算避免跨页口径打架。
    private static func humanBytes(_ bytes: Int64) -> String {
        let gigabytes = Double(max(0, bytes)) / 1_073_741_824
        if gigabytes >= 1024 {
            return String(format: "%.1f TB", gigabytes / 1024)
        }
        return String(format: "%.1f GB", gigabytes)
    }
}
