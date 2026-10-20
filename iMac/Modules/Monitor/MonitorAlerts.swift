import Foundation
import UserNotifications

/// 监控告警：阈值触发系统通知，同类型 10 分钟内不重复。
@MainActor
final class MonitorAlerts {
    static let shared = MonitorAlerts()

    private var lastFired: [AlertType: Date] = [:]
    private let throttle: TimeInterval = 600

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
}
