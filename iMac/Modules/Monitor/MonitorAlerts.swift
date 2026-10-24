import Foundation
import UserNotifications

/// 监控告警：阈值触发系统通知，同类型 10 分钟内不重复。
///
/// 为什么要自己记录一份 `recent`：系统通知发完就和本 app 无关了，而
/// 「最近触发过什么」是判断机器是否稳定的直接依据。面板从这里读列表，
/// 通知只负责打扰用户那一半。
@MainActor
final class MonitorAlerts: ObservableObject {
    static let shared = MonitorAlerts()

    private var lastFired: [AlertType: Date] = [:]
    private let throttle: TimeInterval = 600

    /// 面板内「最近告警」列表的数据源。
    ///
    /// 为什么需要在进程内再留一份：系统通知发出去就跟本 app 无关了（用户
    /// 可以在通知中心清掉，也可能压根没授权通知），而「刚才触发过什么」是
    /// 复盘机器状态最有用的信息之一。这里只留最近 20 条。
    struct Record: Identifiable {
        let id = UUID()
        let type: AlertType
        let date: Date
        let body: String
    }

    @Published private(set) var recent: [Record] = []

    /// 静音截止时间（默认 .distantPast = 未静音）
    private var mutedUntil: Date = .distantPast

    /// 是否处于静音窗口内
    var isMuted: Bool { Date() < mutedUntil }

    static let recentLimit = 20

    /// 容量格式化器复用：ByteCountFormatter 不是 Sendable，本类整体
    /// @MainActor，静态常量只在主线程访问
    private static let byteFormatter: ByteCountFormatter = {
        let formatter = ByteCountFormatter()
        formatter.countStyle = .file
        return formatter
    }()

    enum AlertType: String, CaseIterable {
        case cpuHot = "cpu"
        case memoryCritical = "memory"
        case batteryLow = "battery"
        case diskLow = "disk"

        var title: String {
            switch self {
            case .cpuHot: return "CPU 持续高占用"
            case .memoryCritical: return "内存压力达到临界"
            case .batteryLow: return "电量偏低"
            case .diskLow: return "磁盘空间不足"
            }
        }
    }

    private var consecutiveHighCPU = 0

    private init() {
        requestAuthorization()
    }

    private func requestAuthorization() {
        UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound]) { _, _ in }
    }

    func evaluate(snapshot: MetricsSnapshot) {
        // CPU 持续高温（5 次采样 >90%）
        if snapshot.cpuUsage > 0.9 {
            consecutiveHighCPU += 1
            if consecutiveHighCPU >= 5 {
                fire(.cpuHot, body: "CPU 占用连续 \(consecutiveHighCPU) 次超过 90%，点开监控面板查看占用大户")
                consecutiveHighCPU = 0
            }
        } else {
            consecutiveHighCPU = 0
        }

        // 内存压力临界（kern.memorystatus_vm_pressure_level: 4 = critical）
        if snapshot.memoryPressureLevel >= 4 {
            fire(.memoryCritical, body: "内存压力达到临界，可从监控面板「释放内存」退出高占用后台应用")
        }

        // 电量 <20% 且未在充电
        if snapshot.batteryPercent >= 0, snapshot.batteryPercent < 20, !snapshot.batteryCharging {
            fire(.batteryLow, body: String(format: "当前电量 %.0f%%，请连接电源", snapshot.batteryPercent))
        }

        // 磁盘剩余 <10%
        if snapshot.diskTotal > 0 {
            let freeRatio = Double(snapshot.diskFree) / Double(snapshot.diskTotal)
            if freeRatio < 0.1 {
                fire(.diskLow, body: String(
                    format: "磁盘剩余 %.0f%%（%@），建议运行智能扫描清理",
                    freeRatio * 100,
                    Self.byteFormatter.string(fromByteCount: snapshot.diskFree)
                ))
            }
        }
    }

    private func fire(_ type: AlertType, body: String) {
        if let last = lastFired[type], Date().timeIntervalSince(last) < throttle {
            return
        }
        lastFired[type] = Date()

        // 记录日志与是否推送解耦：静音只是「别打扰我」，不代表用户不想知道
        // 发生过什么。二者分开，静音后列表依然能回答「这段时间出过事吗」
        recent.insert(Record(type: type, date: Date(), body: body), at: 0)
        if recent.count > Self.recentLimit { recent.removeLast(recent.count - Self.recentLimit) }

        guard !isMuted else { return }

        let content = UNMutableNotificationContent()
        content.title = type.title
        content.body = body
        content.sound = .default
        let request = UNNotificationRequest(
            identifier: "imac.monitor.\(type.rawValue)",
            content: content,
            trigger: nil
        )
        UNUserNotificationCenter.current().add(request)
    }

    // MARK: - 静音

    /// 静音一段时间（默认 1 小时）。为什么把时长留给调用方：面板里以后若
    /// 要提供「静音到明天」，不必为此再加一个方法。
    func mute(hours: TimeInterval = 1) {
        mutedUntil = Date().addingTimeInterval(hours * 3600)
    }

    func unmute() {
        mutedUntil = .distantPast
    }

    func toggleMute() {
        isMuted ? unmute() : mute()
    }

    /// 清空「最近告警」列表（用户手动处理完所有条目后复位用）
    func clearRecent() {
        recent = []
    }
}
