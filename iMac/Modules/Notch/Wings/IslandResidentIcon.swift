import AppKit
import Defaults
import Foundation
import SwiftUI

// 收起态常驻图标的偏好键
extension Defaults.Keys {
    /// 刘海左侧常驻显示哪一枚（IslandResidentIcon 的 rawValue；空字符串是不显示）
    static let islandResidentIconLeading = Key<String>("islandResidentIconLeading", default: "")
    /// 刘海右侧常驻显示哪一枚
    static let islandResidentIconTrailing = Key<String>("islandResidentIconTrailing", default: "")
    /// 放歌时翅膀显示当前一句歌词（没有逐字歌词的歌不显示）
    static let islandWingLyrics = Key<Bool>("islandWingLyrics", default: true)
    /// 常驻图标总开关：关掉后两侧选了图标也不长（选了什么照旧留着）
    static let islandResidentIconsEnabled = Key<Bool>("islandResidentIconsEnabled", default: true)
    /// 歌词翅膀长在哪一侧（IslandWingLyricSide 的 rawValue）
    static let islandWingLyricSide = Key<String>("islandWingLyricSide", default: IslandWingLyricSide.auto.rawValue)
    /// 收起时点一下刘海就展开。和「悬停展开」是两个独立的开关（对标 NookX 的展开模式）；
    /// 都关掉的话只能靠手势或快捷键展开
    static let islandClickToExpand = Key<Bool>("islandClickToExpand", default: true)
    /// 前台应用联动（对标 NookX 的「紧凑态左侧显示前台应用」）：开着时左侧翅膀不看选的图标，
    /// 直接换成前台应用的名字和图标
    static let islandFrontAppLink = Key<Bool>("islandFrontAppLink", default: false)
}

/// 歌词翅膀长在哪一侧
enum IslandWingLyricSide: String, CaseIterable, Identifiable {
    /// 右侧优先；右侧选了图标而左侧空着时改到左侧；两侧都有图标时顶掉右侧
    case auto
    case leading
    case trailing

    var id: String { rawValue }

    var title: String {
        switch self {
        case .auto: return "自动"
        case .leading: return "左侧"
        case .trailing: return "右侧"
        }
    }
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
    case cpuMemory
    case temperature
    case fan
    case dayProgress
    case weekProgress
    case monthProgress
    case yearProgress
    case frontmostApp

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
        case .cpuMemory: return "处理器与内存"
        case .temperature: return "处理器温度"
        case .fan: return "风扇"
        case .dayProgress: return "今日进度"
        case .weekProgress: return "本周进度"
        case .monthProgress: return "本月进度"
        case .yearProgress: return "今年进度"
        case .frontmostApp: return "前台应用"
        }
    }

    /// 图标格和翅膀上用的
    var symbolName: String {
        switch self {
        case .networkSpeed: return "arrow.up.arrow.down"
        case .battery: return "battery.75"
        case .bluetooth: return "dot.radiowaves.left.and.right"
        case .clock: return "clock"
        case .weather: return "cloud.sun"
        case .calendar: return "calendar"
        case .offWork: return "briefcase"
        case .cpu: return "cpu"
        case .memory: return "memorychip"
        case .disk: return "internaldrive"
        case .cpuMemory: return "circle.hexagongrid"
        case .temperature: return "thermometer.medium"
        case .fan: return "fan.fill"
        case .dayProgress: return "sun.max"
        case .weekProgress: return "calendar.day.timeline.leading"
        case .monthProgress: return "calendar.badge.clock"
        case .yearProgress: return "globe"
        case .frontmostApp: return "app"
        }
    }

    /// 靠系统指标采样（2 秒一拍）出数的
    var needsMetrics: Bool {
        switch self {
        case .networkSpeed, .battery, .bluetooth, .cpu, .memory, .disk, .cpuMemory, .temperature, .fan: return true
        case .clock, .weather, .calendar, .offWork, .dayProgress, .weekProgress, .monthProgress, .yearProgress, .frontmostApp: return false
        }
    }

    var needsWeather: Bool { self == .weather }

    /// 跟着分钟走的
    var needsMinuteTick: Bool {
        switch self {
        case .clock, .calendar, .offWork, .dayProgress, .weekProgress, .monthProgress, .yearProgress: return true
        default: return false
        }
    }

    /// 偏好里的名字对应的图标；没设或设了个不认识的都算不显示
    static func named(_ rawValue: String) -> IslandResidentIcon? {
        rawValue.isEmpty ? nil : IslandResidentIcon(rawValue: rawValue)
    }

    /// 设置页的岛预览用：拿一份像样的示例内容（和平时排版一样，数字是编的）
    func sampleContent(now: Date = Date()) -> IslandWingContent {
        let white = Color.white.opacity(0.88)
        switch self {
        case .networkSpeed:
            return IslandWingContent(kind: .resident(self), symbolName: "arrow.down", text: "12.4M", detail: "↓ 12.4M/s   ↑ 1.2M/s", tint: white, reserveText: "888.8M")
        case .battery:
            return IslandWingContent(kind: .resident(self), symbolName: "battery.75", text: "86%", detail: "还能用 5 小时 12 分 · 86%", tint: white, reserveText: "100%")
        case .bluetooth:
            return IslandWingContent(kind: .resident(self), symbolName: "headphones", text: "72%", detail: "AirPods Pro · 72%", tint: Color(red: 0.40, green: 0.72, blue: 1.0), reserveText: "100%")
        case .clock:
            return IslandWingContent(kind: .resident(self), symbolName: "clock", text: IslandWingFormat.clock(now), detail: IslandWingFormat.date(now), tint: white, reserveText: "00:00")
        case .weather:
            return IslandWingContent(kind: .resident(self), symbolName: "cloud.sun", text: "18°", detail: "多云 · 最高 21° 最低 12°", tint: Color(red: 1.0, green: 0.76, blue: 0.30), reserveText: "−88°")
        case .calendar:
            return IslandWingContent(kind: .resident(self), symbolName: "calendar", text: "\(Calendar.current.component(.day, from: now))", detail: IslandWingFormat.date(now), tint: Color(red: 1.0, green: 0.42, blue: 0.42), reserveText: "88")
        case .offWork:
            return IslandWingContent(kind: .resident(self), symbolName: "briefcase", text: "1:23", detail: "18:30 下班 · 还有 1 小时 23 分", tint: Color(red: 1.0, green: 0.64, blue: 0.30), reserveText: "88:88")
        case .cpu:
            return IslandWingContent(kind: .resident(self), symbolName: "cpu", text: "23%", detail: "用户 15% · 系统 8%", tint: white, reserveText: "100%")
        case .memory:
            return IslandWingContent(kind: .resident(self), symbolName: "memorychip", text: "18G", detail: "已用 18.2 GB · 共 51.5 GB", tint: white, reserveText: "888.8G")
        case .disk:
            return IslandWingContent(kind: .resident(self), symbolName: "internaldrive", text: "412G", detail: "剩余 412 GB · 共 994 GB", tint: white, reserveText: "888.8G")
        case .cpuMemory:
            return IslandWingContent(kind: .resident(self), symbolName: "circle.hexagongrid", text: "23%·18G", detail: "处理器 23% · 内存 18.2 GB / 51.5 GB", tint: white, reserveText: "100%·888G")
        case .temperature:
            return IslandWingContent(kind: .resident(self), symbolName: "thermometer.medium", text: "45°", detail: "处理器 45°", tint: white, reserveText: "188°")
        case .fan:
            return IslandWingContent(kind: .resident(self), symbolName: "fan.fill", text: "1720", detail: "风扇 1720 转/分", tint: white, reserveText: "8888")
        case .frontmostApp:
            let safari = NSWorkspace.shared.urlForApplication(withBundleIdentifier: "com.apple.Safari")
            return IslandWingContent(
                kind: .resident(self), symbolName: "app", text: "Safari", detail: "com.apple.Safari", tint: white, reserveText: nil,
                appIcon: safari.map { NSWorkspace.shared.icon(forFile: $0.path) }
            )
        case .dayProgress, .weekProgress, .monthProgress, .yearProgress:
            let percent = Self.periodProgress(of: self, now: now)
            return IslandWingContent(
                kind: .resident(self), symbolName: symbolName,
                text: "\(percent)%",
                detail: "\(periodTitle)已过 \(percent)% · \(IslandWingFormat.remaining(minutes: Int(Self.periodRemaining(of: self, now: now) / 60)))",
                tint: white, reserveText: "100%"
            )
        }
    }

    /// 今日 / 本周 / 本月 / 今年过了百分之几（取整）
    static func periodProgress(of icon: IslandResidentIcon, now: Date = Date(), calendar: Calendar = .current) -> Int {
        let total = periodLength(of: icon, now: now, calendar: calendar)
        guard total > 0 else { return 100 }
        let start = periodStart(of: icon, now: now, calendar: calendar)
        let elapsed = now.timeIntervalSince(start)
        return max(0, min(100, Int((elapsed / total * 100).rounded())))
    }

    /// 这一程还剩多少秒
    static func periodRemaining(of icon: IslandResidentIcon, now: Date = Date(), calendar: Calendar = .current) -> TimeInterval {
        max(0, periodLength(of: icon, now: now, calendar: calendar) - now.timeIntervalSince(periodStart(of: icon, now: now, calendar: calendar)))
    }

    /// 「今天 / 本周 / 本月 / 今年」，详情行用
    var periodTitle: String {
        switch self {
        case .dayProgress: return "今天"
        case .weekProgress: return "本周"
        case .monthProgress: return "本月"
        default: return "今年"
        }
    }

    private static func periodStart(of icon: IslandResidentIcon, now: Date, calendar: Calendar) -> Date {
        switch icon {
        case .dayProgress: return calendar.startOfDay(for: now)
        case .weekProgress: return calendar.date(from: calendar.dateComponents([.yearForWeekOfYear, .weekOfYear], from: now)) ?? now
        case .monthProgress: return calendar.date(from: calendar.dateComponents([.year, .month], from: now)) ?? now
        default: return calendar.date(from: calendar.dateComponents([.year], from: now)) ?? now
        }
    }

    private static func periodLength(of icon: IslandResidentIcon, now: Date, calendar: Calendar) -> TimeInterval {
        let start = periodStart(of: icon, now: now, calendar: calendar)
        let component: Calendar.Component
        switch icon {
        case .dayProgress: component = .day
        case .weekProgress: component = .weekOfYear
        case .monthProgress: component = .month
        default: component = .year
        }
        guard let end = calendar.date(byAdding: component, value: 1, to: start) else { return 0 }
        return end.timeIntervalSince(start)
    }
}

/// 翅膀上要显示的一块内容：图标 + 平时的字 + 悬停后的详情
struct IslandWingContent: Equatable {
    enum Kind: Equatable {
        case resident(IslandResidentIcon)
        case lyric
        /// 翅膀通知。带的是通知的 id：同一时刻最多一条（见 `IslandWings.notification`），
        /// 翅膀视图回报「画没画出来」时按它认，别的通知的旧回报不算数
        case notification(id: String)
        /// 番茄钟进行中的那两只（左「专注中」、右倒计时）。带的是此刻在哪一段：换段时翅膀带着动画换字
        case pomodoro(PomodoroPhase)
        /// 开放接口塞进来的实时活动（`imac://live/…` / 快捷指令）。带的是它的标识：
        /// 同一条更新进度 / 倒计时不换位子，换了一条才带着动画换
        case liveActivity(id: String)
        /// 日程倒计时 / 会议进行中（`IslandScheduleMonitor`）。带的是日程标识和阶段：
        /// 同一条日程每秒变倒计时不换位子，从倒计时换成会议中 / 换了一条才带着动画换
        case schedule(eventID: String, phase: IslandSchedulePhase)
        /// 天气（`IslandWeatherMonitor`）：日落倒计时。倒计时每秒变不换位子，出现 / 收起才带
        /// 动画长出来 / 收回去
        case weather(IslandWeatherWingPhase)
        /// AI Agent（`IslandAgentBridge`）：运行中 / 待审批的会话。带会话标识和状态：
        /// 同一会话状态变了才换槽
        case agent(sessionID: String, status: IslandAgentSessionStatus)
        /// 前台应用联动的右侧信息（应用名 / 占用内存）。换前台应用时出现，常驻时间到点收走；
        /// 带应用标识和显示哪一项：换应用 / 换信息种类才带着动画换槽
        case frontAppInfo(id: String, kind: IslandFrontAppInfoKind)
        /// 收起态的音乐歌名（「歌名与歌词位置」放在主岛翅膀上时）。宽度跟着歌名走，同槽不抖动
        case musicTitle
        /// 断网计时的两只翅膀（左「断网」、右已断时长）。每秒只换字，槽位不变
        case offlineTimer
        /// 电池续航的两只翅膀（左「续航」、右还能用多久）
        case batteryLife
        /// 输入法闪现的两只翅膀（左输入法名、右语言名），短暂闪一下
        case inputSource
    }

    let kind: Kind
    let symbolName: String
    let text: String
    /// 鼠标停上去换成这一行
    let detail: String
    let tint: Color
    /// 会变的数字（网速、CPU…）平时按这个占位字符串的宽度排版，数字变了翅膀不抖；
    /// 它同时也是这只翅膀「最窄的样子」的那一行（`IslandWingView` 拿它量）。歌词、通知和前台应用的
    /// 名字按内容宽，nil（它们的最窄样子的量法见 `IslandWingFace.minimumPlaceholder`）
    let reserveText: String?
    /// 图标位上画的不是 SF Symbol 而是一张图（前台应用的图标）时给它
    var appIcon: NSImage? = nil
}

extension IslandWingContent {
    /// 这一块是不是翅膀通知（统一通知里呈现方式选了「刘海两侧」的那一条）
    var isNotification: Bool {
        if case .notification = kind { return true }
        return false
    }

    /// 这一块是不是番茄钟的那只翅膀
    var isPomodoro: Bool {
        if case .pomodoro = kind { return true }
        return false
    }
}

extension Optional where Wrapped == IslandWingContent {
    /// 这一块是换了还是只是内容变了——换了要做出现 / 消失的动画，数字变了直接换。
    /// 两边都没有也算「没换」
    func isSameSlot(as other: IslandWingContent?) -> Bool {
        switch (self?.kind, other?.kind) {
        case (nil, nil): return true
        case (.resident(let a), .resident(let b)): return a == b
        case (.lyric, .lyric): return true
        // 前一条通知收走、排着的下一条顶上：位子没换，翅膀不收回去重长
        case (.notification, .notification): return true
        // 番茄钟：同一段里倒计时每秒在变，翅膀不抖；换了段（专注 → 休息）带着动画换
        case (.pomodoro(let a), .pomodoro(let b)): return a == b
        // 实时活动：同一条更新进度 / 倒计时不换位子；换了一条（标识不同）带着动画换
        case (.liveActivity(let a), .liveActivity(let b)): return a == b
        // 日程：同一条日程倒计时每秒在变不换位子；换成会议中 / 换了日程带着动画换
        case (.schedule(let aID, let aPhase), .schedule(let bID, let bPhase)):
            return aID == bID && aPhase == bPhase
        // 天气：日落倒计时每秒在变不换位子
        case (.weather(let a), .weather(let b)):
            return a == b
        // Agent：同一会话状态变了才换槽
        case (.agent(let aID, let aStatus), .agent(let bID, let bStatus)):
            return aID == bID && aStatus == bStatus
        // 前台应用联动右侧信息：同一个应用、同一种信息不换槽
        case (.frontAppInfo(let aID, let aKind), .frontAppInfo(let bID, let bKind)):
            return aID == bID && aKind == bKind
        // 音乐歌名：换歌只换字，槽位不变
        case (.musicTitle, .musicTitle): return true
        // 断网计时 / 电池续航 / 输入法闪现：字变了槽位不变
        case (.offlineTimer, .offlineTimer): return true
        case (.batteryLife, .batteryLife): return true
        case (.inputSource, .inputSource): return true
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

    /// 还有多久：2 天 3 小时 / 1 小时 23 分 / 23 分 / 不到 1 分钟
    static func remaining(minutes: Int) -> String {
        if minutes >= 24 * 60 {
            let days = minutes / (24 * 60)
            let hours = (minutes % (24 * 60)) / 60
            return hours == 0 ? "\(days) 天" : "\(days) 天 \(hours) 小时"
        }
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
