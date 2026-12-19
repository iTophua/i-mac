import Defaults
import Foundation
import SwiftUI

// 收起态常驻图标的偏好键
extension Defaults.Keys {
    /// 刘海左侧常驻显示哪一枚（IslandResidentIcon 的 rawValue；空字符串是不显示）
    static let islandResidentIconLeading = Key<String>("island.residentIcon.leading", default: "")
    /// 刘海右侧常驻显示哪一枚
    static let islandResidentIconTrailing = Key<String>("island.residentIcon.trailing", default: "")
    /// 放歌时右侧翅膀显示当前一句歌词（没有逐字歌词的歌不显示）
    static let islandWingLyrics = Key<Bool>("island.wing.lyrics", default: true)
}

/// 收起态挂在刘海两侧的常驻图标。平时一枚图标加一两个数，鼠标停上去换成一行详情
enum IslandResidentIcon: String, CaseIterable, Identifiable {
    case networkSpeed
    case battery
    case bluetooth
    case clock
    case weather
    case calendar
    case offWork
    case cpu
    case memory
    case disk

    var id: String { rawValue }

    var title: String {
        switch self {
        case .networkSpeed: return "网速"
        case .battery: return "电量"
        case .bluetooth: return "蓝牙设备"
        case .clock: return "时间"
        case .weather: return "天气"
        case .calendar: return "日历"
        case .offWork: return "下班倒计时"
        case .cpu: return "CPU"
        case .memory: return "内存"
        case .disk: return "磁盘剩余"
        }
    }

    /// 右键菜单和设置里图标格用的
    var symbolName: String {
        switch self {
        case .networkSpeed: return "arrow.down.arrow.up"
        case .battery: return "battery.75"
        case .bluetooth: return "bluetooth"
        case .clock: return "clock"
        case .weather: return "cloud.sun"
        case .calendar: return "calendar"
        case .offWork: return "briefcase"
        case .cpu: return "cpu"
        case .memory: return "memorychip"
        case .disk: return "internaldrive"
        }
    }

    /// 靠系统指标采样（2 秒一拍）出数的
    var needsMetrics: Bool {
        switch self {
        case .networkSpeed, .battery, .bluetooth, .cpu, .memory, .disk: return true
        case .clock, .weather, .calendar, .offWork: return false
        }
    }

    var needsWeather: Bool { self == .weather }

    /// 跟着分钟走的
    var needsMinuteTick: Bool {
        switch self {
        case .clock, .calendar, .offWork: return true
        default: return false
        }
    }

    /// 偏好里的名字对应的图标；没设或设了个不认识的都算不显示
    static func named(_ rawValue: String) -> IslandResidentIcon? {
        rawValue.isEmpty ? nil : IslandResidentIcon(rawValue: rawValue)
    }
}

/// 翅膀上要显示的一块内容：图标 + 平时的字 + 悬停后的详情
struct IslandWingContent: Equatable {
    enum Kind: Equatable {
        case resident(IslandResidentIcon)
        case lyric
    }

    let kind: Kind
    let symbolName: String
    let text: String
    /// 鼠标停上去换成这一行
    let detail: String
    let tint: Color
    /// 会变的数字（网速、CPU…）平时按这个占位字符串的宽度排版，数字变了翅膀不抖；
    /// 它同时也是这只翅膀「最窄的样子」的那一行（`IslandWingView` 拿它量）。歌词按内容宽，nil
    let reserveText: String?
}

extension Optional where Wrapped == IslandWingContent {
    /// 这一块是换了还是只是内容变了——换了要做出现 / 消失的动画，数字变了直接换。
    /// 两边都没有也算「没换」
    func isSameSlot(as other: IslandWingContent?) -> Bool {
        switch (self?.kind, other?.kind) {
        case (nil, nil): return true
        case (.resident(let a), .resident(let b)): return a == b
        case (.lyric, .lyric): return true
        default: return false
        }
    }
}

// MARK: - 格式化

enum IslandWingFormat {
    /// 字节数的紧凑写法：880M / 12.4G / 1.2T。10 以下留一位小数，再往上取整
    static func bytes(_ bytes: Int64) -> String {
        compact(Double(bytes))
    }

    static func bytesPerSecond(_ value: Double) -> String {
        compact(max(value, 0))
    }

    private static func compact(_ bytes: Double) -> String {
        let units = ["B", "K", "M", "G", "T"]
        var value = max(bytes, 0)
        var unit = 0
        while value >= 1000, unit + 1 < units.count {
            value /= 1000
            unit += 1
        }
        let digits = unit > 0 && value < 10 ? 1 : 0
        return String(format: "%.\(digits)f%@", value, units[unit])
    }

    /// 带单位的完整写法（详情行用）：12.4 GB
    static func bytesLong(_ bytes: Int64) -> String {
        ByteCountFormatter.string(fromByteCount: max(bytes, 0), countStyle: .decimal)
    }

    /// 24 小时制的 18:26
    static func clock(_ date: Date, calendar: Calendar = .current) -> String {
        let components = calendar.dateComponents([.hour, .minute], from: date)
        return String(format: "%02d:%02d", components.hour ?? 0, components.minute ?? 0)
    }

    /// 12月19日 周五
    static func date(_ date: Date, calendar: Calendar = .current) -> String {
        let components = calendar.dateComponents([.month, .day, .weekday], from: date)
        let weekday = calendar.weekdaySymbols[max(0, min(6, (components.weekday ?? 1) - 1))]
        return "\(components.month ?? 0)月\(components.day ?? 0)日 \(weekday)"
    }

    /// 还有多久：1 小时 23 分 / 23 分 / 不到 1 分钟
    static func remaining(minutes: Int) -> String {
        if minutes >= 60 {
            let hours = minutes / 60
            let rest = minutes % 60
            return rest == 0 ? "\(hours) 小时" : "\(hours) 小时 \(rest) 分"
        }
        return minutes <= 0 ? "不到 1 分钟" : "\(minutes) 分"
    }

    /// 倒计时的紧凑写法：1:23 / 23分
    static func countdown(minutes: Int) -> String {
        minutes >= 60 ? "\(minutes / 60):\(String(format: "%02d", minutes % 60))" : "\(minutes)分"
    }
}
