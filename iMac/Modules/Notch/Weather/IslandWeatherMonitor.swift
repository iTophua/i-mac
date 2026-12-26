import AppKit
import Combine
import Defaults
import Foundation
import SwiftUI

// 天气提醒的偏好键（键名一律不带点，见需求文档 §3.8.14）
extension Defaults.Keys {
    /// 降雨提醒：按下面勾选的时机在灵动岛上提醒。默认关：要联网取天气，得用户自己打开
    static let islandWeatherRainEnabled = Key<Bool>("islandWeatherRainEnabled", default: false)
    /// 降雨提醒时机（多选）：今天有雨 / 一小时内下雨 / 降雨概率超过阈值
    static let islandWeatherRainConditions = Key<[String]>(
        "islandWeatherRainConditions",
        default: [
            IslandWeatherRainCondition.todayRain.rawValue,
            IslandWeatherRainCondition.nextHourRain.rawValue,
            IslandWeatherRainCondition.probabilityThreshold.rawValue,
        ]
    )
    /// 降雨概率阈值（%），只给「降雨概率超过阈值」这一项用
    static let islandWeatherRainThreshold = Key<Int>("islandWeatherRainThreshold", default: 30)
    /// 恶劣天气提醒（强降雨 / 大风 / 高温 / 雨雪冰冻 / 雷电 / 其他）。默认关，和降雨提醒一样
    static let islandWeatherSevereEnabled = Key<Bool>("islandWeatherSevereEnabled", default: false)
    /// 恶劣天气类型（多选）
    static let islandWeatherSevereCategories = Key<[String]>(
        "islandWeatherSevereCategories",
        default: IslandWeatherSevereCategory.allCases.map(\.rawValue)
    )
    /// 日落倒计时：日落前半小时在收起态两侧倒计时。默认关（和上面两项一样要天气数据）
    static let islandWeatherSunsetEnabled = Key<Bool>("islandWeatherSunsetEnabled", default: false)
    /// 后台多久检查一次天气（分钟）
    static let islandWeatherCheckMinutes = Key<Int>("islandWeatherCheckMinutes", default: 30)
    /// 天气提醒的呈现方式；`follow` 是跟统一通知设置走
    static let islandWeatherPresentation = Key<IslandWeatherPresentation>(
        "islandWeatherPresentation", default: .follow
    )
    /// 最近一次发天气提醒的时刻（秒）；短时间不连发（对标 NookX 的 120 秒冷却）
    static let islandWeatherLastNotified = Key<Double>("islandWeatherLastNotified", default: 0)
    /// 发过的天气提醒键（逻辑键 → 记下的时刻）：按天 / 按降雨时段 / 按恶劣天气过程去重
    static let islandWeatherNotified = Key<[String: Double]>("islandWeatherNotified", default: [:])
}

/// 天气提醒走哪种呈现方式。NookX 是「下拉卡片 / 文字通知」，这里映射到统一通知的三种呈现，
/// 另加「跟随通知设置」——默认跟统一通知的总呈现走，不另立一套
enum IslandWeatherPresentation: String, CaseIterable, Defaults.Serializable, Identifiable {
    case follow
    case card
    case wings
    case capsule

    var id: String { rawValue }

    var title: String {
        switch self {
        case .follow: return "跟随通知设置"
        case .card: return "下拉卡片"
        case .wings: return "刘海两侧"
        case .capsule: return "文字胶囊"
        }
    }

    /// 给 `IslandNotification` 的呈现方式；nil = 跟统一通知设置走
    var notificationPresentation: IslandNotification.Presentation? {
        switch self {
        case .follow: return nil
        case .card: return .card
        case .wings: return .wings
        case .capsule: return .capsule
        }
    }
}

/// 降雨提醒的三个时机（多选）。原始值和 NookX 的 `RainNotificationSelection` 一致
enum IslandWeatherRainCondition: String, CaseIterable, Identifiable {
    case todayRain
    case nextHourRain
    case probabilityThreshold

    var id: String { rawValue }

    var title: String {
        switch self {
        case .todayRain: return "今天有雨"
        case .nextHourRain: return "一小时内下雨"
        case .probabilityThreshold: return "降雨概率超过阈值"
        }
    }
}

/// 恶劣天气的六类（多选）。原始值和 NookX 的 `ExtremeWeatherNotificationCategories` 一致；
/// 我们拿不到官方预警，按天气数据里的天气代码、气温、风速推出来
enum IslandWeatherSevereCategory: String, CaseIterable, Identifiable {
    case heavyRain
    case windTyphoon
    case heat
    case coldSnow
    case thunderHail
    case other

    var id: String { rawValue }

    var title: String {
        switch self {
        case .heavyRain: return "强降雨 / 积水"
        case .windTyphoon: return "大风 / 台风"
        case .heat: return "高温"
        case .coldSnow: return "寒潮 / 雨雪冰冻"
        case .thunderHail: return "雷电 / 冰雹"
        case .other: return "其他严重天气"
        }
    }

    var symbolName: String {
        switch self {
        case .heavyRain: return "cloud.rain.fill"
        case .windTyphoon: return "wind"
        case .heat: return "thermometer.sun.fill"
        case .coldSnow: return "cloud.snow.fill"
        case .thunderHail: return "cloud.bolt.rain.fill"
        case .other: return "cloud.fog.fill"
        }
    }

    var notificationTitle: String {
        switch self {
        case .heavyRain: return "强降雨提醒"
        case .windTyphoon: return "大风提醒"
        case .heat: return "高温提醒"
        case .coldSnow: return "雨雪冰冻提醒"
        case .thunderHail: return "雷电冰雹提醒"
        case .other: return "恶劣天气提醒"
        }
    }

    var notificationBody: String {
        switch self {
        case .heavyRain: return "未来一段时间可能出现强降雨，出门记得带伞，并尽量避开积水路段。"
        case .windTyphoon: return "所在地区风力较大，出门注意安全，远离广告牌和临时搭建物。"
        case .heat: return "未来一段时间气温较高，注意防暑降温、多喝水，尽量避开午后外出。"
        case .coldSnow: return "未来一段时间有雨雪冰冻，注意保暖，路面湿滑小心出行。"
        case .thunderHail: return "未来一段时间有雷电或冰雹，尽量待在室内，远离树下和空旷地带。"
        case .other: return "所在地区可能出现大雾等恶劣天气，留意最新预报，出行注意安全。"
        }
    }

    /// 同一时刻命中好几种时先提醒更紧急的
    var urgencyRank: Int {
        switch self {
        case .thunderHail: return 0
        case .heavyRain: return 1
        case .windTyphoon: return 2
        case .coldSnow: return 3
        case .heat: return 4
        case .other: return 9
        }
    }
}

/// 天气提醒总开关（降雨 / 恶劣天气 / 日落倒计时）
enum IslandWeatherPreferences {
    static var isAnyEnabled: Bool {
        Defaults[.islandWeatherRainEnabled]
            || Defaults[.islandWeatherSevereEnabled]
            || Defaults[.islandWeatherSunsetEnabled]
    }
}

/// 日落倒计时在收起态两侧显示的内容（由 `IslandWeatherMonitor` 交给 `IslandWings`）
enum IslandWeatherWingPhase: Equatable, Hashable {
    case sunset
}

struct IslandWeatherWing: Equatable {
    let phase: IslandWeatherWingPhase
    let title: String
    let symbolName: String
    let tint: Color
    /// 右侧那一格（倒计时 m:ss）
    let trailingText: String
    /// 悬停时两边显示的那一行
    let detail: String
    /// 右侧会变的数字按这个垫宽
    let reserveText: String
}

// MARK: - 纯规则（可自测）

/// 天气提醒的判断规则：输入逐小时预报和时间就能算出该提醒什么、日落倒计时该不该出。
/// 不碰网络、不碰偏好（`debugSelfTest` 直接喂假预报验）
enum IslandWeatherPlanner {
    struct Context {
        var rainEnabled: Bool
        var rainConditions: Set<IslandWeatherRainCondition>
        var rainThreshold: Int
        var severeEnabled: Bool
        var severeCategories: Set<IslandWeatherSevereCategory>
    }

    /// 日落倒计时提前多久开始（和 NookX 一样半小时）
    static let sunsetLead: TimeInterval = 30 * 60

    /// 一条该发的天气提醒
    struct Reminder: Equatable {
        enum Kind: Equatable {
            case rain(IslandWeatherRainCondition)
            case severe(IslandWeatherSevereCategory)
        }

        let kind: Kind
        /// 去重键：今天有雨按天，一小时内下雨按降雨时段，概率阈值按天 + 阈值，恶劣天气按天气过程
        let key: String
        let title: String
        let body: String
        let symbolName: String
        /// 这件事最早什么时候发生（排序用；正在发生的算 now）
        let startsAt: Date
        /// 同一时刻命中多条时的先后
        let urgencyRank: Int
        /// 发了它之后顺便把「今天有雨」也记上（一小时内有雨 / 概率超阈值已经替今天说过雨了）
        let marksTodayRain: Bool
    }

    struct Episode: Equatable {
        let hours: [LockScreenWeatherSnapshot.HourlyForecast]
        var start: Date { hours.first?.date ?? .distantPast }
        var end: Date { (hours.last?.date ?? .distantPast).addingTimeInterval(3600) }
    }

    /// 逐小时预报用的日历（按地点时区）：没有时区信息退回设备当前时区
    static func calendar(for forecast: LockScreenWeatherSnapshot.ForecastInfo) -> Calendar {
        var calendar = Calendar(identifier: .gregorian)
        if let identifier = forecast.timezoneIdentifier, let zone = TimeZone(identifier: identifier) {
            calendar.timeZone = zone
        } else if let offset = forecast.utcOffsetSeconds, let zone = TimeZone(secondsFromGMT: offset) {
            calendar.timeZone = zone
        } else {
            calendar.timeZone = .current
        }
        return calendar
    }

    /// 地点时区的 yyyy-MM-dd
    static func dayKey(_ date: Date, calendar: Calendar) -> String {
        let parts = calendar.dateComponents([.year, .month, .day], from: date)
        return String(format: "%04d-%02d-%02d", parts.year ?? 0, parts.month ?? 0, parts.day ?? 0)
    }

    static func todayRainKey(now: Date, calendar: Calendar) -> String {
        "todayRain|\(dayKey(now, calendar: calendar))"
    }

    /// 下雨的天气代码（毛毛雨、雨、阵雨、雷雨；冻毛毛雨 / 冻雨归「雨雪冰冻」，不算普通降雨）
    static func isRainCode(_ code: Int) -> Bool {
        switch code {
        case 51...55, 61...65, 80...82, 95...99: return true
        default: return false
        }
    }

    /// 这一小时算不算有雨：降水概率到线，或者天气代码本身是雨
    static func isRainy(_ hour: LockScreenWeatherSnapshot.HourlyForecast, probabilityFloor: Int) -> Bool {
        if let probability = hour.precipitationProbability, probability >= probabilityFloor { return true }
        if let code = hour.weatherCode, isRainCode(code) { return true }
        return false
    }

    /// 这一小时算不算某类恶劣天气。阈值对应常见预警口径：
    /// 强降雨 = 暴雨代码或 10mm/h 以上；高温 = 35°C 以上；大风 = 平均 42km/h 或阵风 75km/h 以上；
    /// 雨雪冰冻 = 雪 / 冻雨 / 冻毛毛雨代码；其他 = 大雾
    static func isSevere(_ hour: LockScreenWeatherSnapshot.HourlyForecast, category: IslandWeatherSevereCategory) -> Bool {
        switch category {
        case .heavyRain:
            if let code = hour.weatherCode, code == 65 || code == 82 { return true }
            if let precipitation = hour.precipitation, precipitation >= 10 { return true }
            return false
        case .thunderHail:
            if let code = hour.weatherCode, code == 95 || code == 96 || code == 99 { return true }
            return false
        case .coldSnow:
            if let code = hour.weatherCode, [56, 57, 66, 67, 71, 73, 75, 77, 85, 86].contains(code) { return true }
            return false
        case .heat:
            if let temperature = hour.temperatureCelsius, temperature >= 35 { return true }
            return false
        case .windTyphoon:
            if let gusts = hour.windGusts, gusts >= 75 { return true }
            if let wind = hour.windSpeed, wind >= 42 { return true }
            return false
        case .other:
            if let code = hour.weatherCode, code == 45 || code == 48 { return true }
            return false
        }
    }

    /// 连续命中的小时归成一段：中间空了一小时以上就断开
    static func episodes(
        in hourly: [LockScreenWeatherSnapshot.HourlyForecast],
        where matches: (LockScreenWeatherSnapshot.HourlyForecast) -> Bool
    ) -> [Episode] {
        let sorted = hourly.sorted { $0.date < $1.date }
        var result: [Episode] = []
        var current: [LockScreenWeatherSnapshot.HourlyForecast] = []
        for hour in sorted where matches(hour) {
            if let last = current.last, hour.date.timeIntervalSince(last.date) > 3600 * 1.5 {
                result.append(Episode(hours: current))
                current = []
            }
            current.append(hour)
        }
        if !current.isEmpty { result.append(Episode(hours: current)) }
        return result
    }

    /// 所有该发的提醒，按（发生时间，紧急程度）排好。同一时刻只发第一条，其余等下一次检查
    static func reminders(
        hourly: [LockScreenWeatherSnapshot.HourlyForecast],
        now: Date,
        calendar: Calendar,
        context: Context
    ) -> [Reminder] {
        let sorted = hourly.sorted { $0.date < $1.date }
        guard !sorted.isEmpty else { return [] }
        var result: [Reminder] = []

        // 今天有雨：从现在到今晚结束，任一时段降雨概率到 30% 或预报是雨
        if context.rainEnabled, context.rainConditions.contains(.todayRain) {
            let tomorrow = calendar.date(byAdding: .day, value: 1, to: calendar.startOfDay(for: now)) ?? now
            if let match = sorted.first(where: { hour in
                let end = hour.date.addingTimeInterval(3600)
                return end > now && hour.date < tomorrow && isRainy(hour, probabilityFloor: 30)
            }) {
                result.append(Reminder(
                    kind: .rain(.todayRain),
                    key: todayRainKey(now: now, calendar: calendar),
                    title: "今天有雨",
                    body: "今天有降雨安排，出门记得带伞，也可以提前避开容易淋雨的时段。",
                    symbolName: "umbrella.fill",
                    startsAt: max(match.date, now),
                    urgencyRank: 7,
                    marksTodayRain: false
                ))
            }
        }

        // 一小时内下雨：接下来 60 分钟里有一段 50% 以上或预报有雨的时段
        if context.rainEnabled, context.rainConditions.contains(.nextHourRain) {
            let windowEnd = now.addingTimeInterval(3600)
            let episodes = episodes(in: sorted) { isRainy($0, probabilityFloor: 50) }
            if let episode = episodes.first(where: { $0.start <= windowEnd && $0.end > now }) {
                let hour = episode.hours.first { $0.date.addingTimeInterval(3600) > now } ?? episode.hours[0]
                let upcoming = hour.date > now
                let minutes = upcoming
                    ? max(1, min(60, Int((hour.date.timeIntervalSince(now) / 60).rounded(.up))))
                    : 0
                let probability = episode.hours.compactMap(\.precipitationProbability).max()
                let body: String
                if upcoming {
                    let chance = probability.map { "（降水概率 \($0)%）" } ?? ""
                    body = "约 \(minutes) 分钟后可能下雨\(chance)，出门前记得带伞，路上也可以提前留意天气变化。"
                } else {
                    body = "外面可能正在下雨，接下来一小时仍有雨，出门记得带伞。"
                }
                result.append(Reminder(
                    kind: .rain(.nextHourRain),
                    key: "nextHourRain|\(Int(episode.start.timeIntervalSince1970))",
                    title: upcoming ? "一小时内可能下雨" : "正在下雨",
                    body: body,
                    symbolName: upcoming ? "cloud.rain.fill" : "umbrella.fill",
                    startsAt: upcoming ? hour.date : now,
                    urgencyRank: 5,
                    marksTodayRain: true
                ))
            }
        }

        // 未来 12 小时里任一时段降雨概率超过阈值
        if context.rainEnabled, context.rainConditions.contains(.probabilityThreshold) {
            let threshold = min(max(context.rainThreshold, 1), 99)
            let windowEnd = now.addingTimeInterval(12 * 3600)
            let matches = sorted.filter { hour in
                let end = hour.date.addingTimeInterval(3600)
                guard end > now, hour.date <= windowEnd, let probability = hour.precipitationProbability else { return false }
                return probability > threshold
            }
            if let match = matches.first {
                result.append(Reminder(
                    kind: .rain(.probabilityThreshold),
                    key: "probabilityThreshold|\(dayKey(now, calendar: calendar))|\(threshold)",
                    title: "降雨概率较高",
                    body: "未来十二小时内部分时段降雨概率可能超过 \(threshold)%，记得根据天气安排出行。",
                    symbolName: "cloud.rain.fill",
                    startsAt: max(match.date, now),
                    urgencyRank: 6,
                    marksTodayRain: calendar.isDate(match.date, inSameDayAs: now)
                ))
            }
        }

        // 恶劣天气：按勾选的类别各找落在未来 12 小时里的每一段（同一类可能有好几段，各自记键）
        if context.severeEnabled {
            let windowEnd = now.addingTimeInterval(12 * 3600)
            for category in context.severeCategories {
                let episodes = episodes(in: sorted) { isSevere($0, category: category) }
                for episode in episodes where episode.start <= windowEnd && episode.end > now {
                    result.append(Reminder(
                        kind: .severe(category),
                        key: "severe|\(category.rawValue)|\(Int(episode.start.timeIntervalSince1970))",
                        title: category.notificationTitle,
                        body: category.notificationBody,
                        symbolName: category.symbolName,
                        startsAt: max(episode.start, now),
                        urgencyRank: category.urgencyRank,
                        marksTodayRain: category == .heavyRain || category == .thunderHail
                    ))
                }
            }
        }

        return result.sorted { lhs, rhs in
            if lhs.startsAt != rhs.startsAt { return lhs.startsAt < rhs.startsAt }
            return lhs.urgencyRank < rhs.urgencyRank
        }
    }

    /// 日落倒计时：只在日落前半小时到日落这一刻之间出（到点就收起）
    static func sunsetWing(sunset: Date?, now: Date) -> IslandWeatherWing? {
        guard let sunset else { return nil }
        let remaining = sunset.timeIntervalSince(now)
        guard remaining > 0, remaining <= sunsetLead else { return nil }
        let minutes = max(1, Int((remaining / 60).rounded(.up)))
        return IslandWeatherWing(
            phase: .sunset,
            title: "日落",
            symbolName: "sunset.fill",
            tint: Color(red: 1.0, green: 0.62, blue: 0.30),
            trailingText: IslandLiveActivityFormat.countdown(remaining),
            detail: "\(IslandWingFormat.clock(sunset)) 日落 · 还有 \(minutes) 分",
            reserveText: "88:88"
        )
    }
}

// MARK: - 中心

/// 天气提醒的总管（对标 NookX 的降雨 / 恶劣天气 / 日落倒计时）：
/// - 天气数据共用 `LockScreenWeatherManager` 那一份（Open-Meteo 同一趟请求带回逐小时预报，不另发请求）；
/// - 按检查频率重取天气、按勾选的时机弹统一通知（降雨 / 恶劣天气），发过的键按天 / 按过程去重，两次通知至少隔 120 秒；
/// - 日落前半小时在收起态两侧倒计时（左日落 + 右 `m:ss`），到点自动收起；
/// - 跟着灵动岛模块启停，停掉就不再看、不再请求。
@MainActor
final class IslandWeatherMonitor: ObservableObject {
    static let shared = IslandWeatherMonitor()

    /// 收起态两侧此刻该显示的天气内容（`IslandWings` 订阅它）
    @Published private(set) var wing: IslandWeatherWing?

    /// 两次天气提醒之间至少隔多久（和 NookX 的 `WeatherNotificationCooldown` 一样 120 秒）
    static let notificationCooldown: TimeInterval = 120
    /// 恶劣天气提前多久开始提醒：候选先看未来 12 小时，但临近 2 小时内才发
    ///（远期过程不在这一轮连着弹；检查频率最高 2 小时一次，进窗口后至少会赶上一次）
    static let severeLead: TimeInterval = 2 * 3600
    /// 提醒记录留多久：跨天 / 重启还算数
    static let historyRetention: TimeInterval = 7 * 24 * 3600

    private var timer: Timer?
    private var cancellables = Set<AnyCancellable>()
    private var isRunning = false
    private var isChecking = false
    private var nextCheckAt: Date?
    /// 冷却结束后只看手里的快照再判断一次的时刻（同一轮还有候选等着发；不重取天气）
    private var pendingReminderCheckAt: Date?
    private var checkTask: Task<Void, Never>?
    /// 每次起停加一：停掉时还在飞的刷新回来发现代数变了就不写状态
    private var checkGeneration = 0
    private var notified: [String: Double] = [:]
    private var lastNotified: TimeInterval = 0

    #if DEBUG
    /// 自测：监控器被建出来几次（`notch.weather name=<文件>` 的 `selftest` 不会建它）
    static var debugInstantiations = 0
    #endif

    private init() {
        #if DEBUG
        Self.debugInstantiations += 1
        #endif
    }

    // MARK: 起停

    /// 引擎起来时调（灵动岛模块 activate）
    func start() {
        guard !isRunning else { return }
        isRunning = true
        checkGeneration &+= 1
        pendingReminderCheckAt = nil
        loadHistory()
        let settings = Publishers.MergeMany(
            Defaults.publisher(.islandWeatherRainEnabled, options: []).map { _ in () }.eraseToAnyPublisher(),
            Defaults.publisher(.islandWeatherRainConditions, options: []).map { _ in () }.eraseToAnyPublisher(),
            Defaults.publisher(.islandWeatherRainThreshold, options: []).map { _ in () }.eraseToAnyPublisher(),
            Defaults.publisher(.islandWeatherSevereEnabled, options: []).map { _ in () }.eraseToAnyPublisher(),
            Defaults.publisher(.islandWeatherSevereCategories, options: []).map { _ in () }.eraseToAnyPublisher(),
            Defaults.publisher(.islandWeatherSunsetEnabled, options: []).map { _ in () }.eraseToAnyPublisher(),
            Defaults.publisher(.islandWeatherCheckMinutes, options: []).map { _ in () }.eraseToAnyPublisher()
        )
        .receive(on: RunLoop.main)
        .sink { [weak self] _ in self?.handleSettingsChange() }
        .store(in: &cancellables)

        // 天气数据更新（自己重取的、别的组件触发的都算）：顺手把日落倒计时和提醒对一遍。
        // 订阅时 @Published 会立刻把当前值送一次——那会儿引擎还没起完（窗口没上屏、免打扰还没 start），
        // 不在这时候判断提醒；start 末尾自己会把日落倒计时摆好，提醒等下一次检查 / 新快照
        LockScreenWeatherManager.shared.$snapshot
            .receive(on: RunLoop.main)
            .dropFirst()
            .sink { [weak self] snapshot in
                guard let self, self.isRunning else { return }
                let now = Date()
                self.evaluateSunset(snapshot: snapshot, now: now)
                self.evaluateReminders(snapshot: snapshot, now: now)
            }
            .store(in: &cancellables)
        NSWorkspace.shared.notificationCenter
            .publisher(for: NSWorkspace.didWakeNotification)
            .receive(on: RunLoop.main)
            .sink { [weak self] _ in self?.requestCheckSoon() }
            .store(in: &cancellables)

        let timer = Timer(timeInterval: 1, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.tick() }
        }
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
        // 管理器第一次被建出来时自己会取一趟天气；已经有快照就立刻按设置重取，还没有就等它取回来
        //（快照订阅会接着判断），60 秒后再兜底检查一次
        let snapshot = LockScreenWeatherManager.shared.snapshot
        nextCheckAt = snapshot?.forecast == nil ? Date().addingTimeInterval(60) : Date()
        evaluateSunset(snapshot: snapshot, now: Date())
        tick()
    }

    /// 灵动岛关掉 / 拆窗口时调
    func stop() {
        isRunning = false
        checkGeneration &+= 1
        checkTask?.cancel()
        checkTask = nil
        isChecking = false
        timer?.invalidate()
        timer = nil
        cancellables.removeAll()
        nextCheckAt = nil
        pendingReminderCheckAt = nil
        if wing != nil { wing = nil }
    }

    // MARK: 每次有变化

    private func handleSettingsChange() {
        guard isRunning else { return }
        let now = Date()
        let snapshot = LockScreenWeatherManager.shared.snapshot
        // 日落倒计时跟着开关立刻出 / 收；提醒不拿手里可能过期的快照当场发，等下一拍的检查重取天气再判断
        evaluateSunset(snapshot: snapshot, now: now)
        pendingReminderCheckAt = nil
        nextCheckAt = IslandWeatherPreferences.isAnyEnabled ? Date() : nil
    }

    /// 睡醒 / 手动刷新：下一拍就去重取
    private func requestCheckSoon() {
        guard isRunning, IslandWeatherPreferences.isAnyEnabled else { return }
        nextCheckAt = Date()
    }

    private func tick() {
        guard isRunning else { return }
        let now = Date()
        evaluateSunset(snapshot: LockScreenWeatherManager.shared.snapshot, now: now)
        guard IslandWeatherPreferences.isAnyEnabled else {
            nextCheckAt = nil
            pendingReminderCheckAt = nil
            return
        }
        // 冷却到点的补判断：用手里的快照把同一批候选里还没发的接着发，不用等下一个检查周期
        if let retry = pendingReminderCheckAt, now >= retry {
            pendingReminderCheckAt = nil
            evaluateReminders(snapshot: LockScreenWeatherManager.shared.snapshot, now: now)
        }
        if nextCheckAt == nil { nextCheckAt = now }
        if let due = nextCheckAt, now >= due, !isChecking {
            performCheck(now: now)
        }
    }

    /// 按检查频率重取天气。只取天气、更新快照：不刷蓝牙耳机电量、不往锁屏面板上投
    private func performCheck(now: Date) {
        let interval = TimeInterval(max(1, Defaults[.islandWeatherCheckMinutes]) * 60)
        nextCheckAt = now.addingTimeInterval(interval)
        isChecking = true
        let generation = checkGeneration
        checkTask?.cancel()
        checkTask = Task { @MainActor [weak self] in
            _ = await LockScreenWeatherManager.shared.refresh(force: true, includesLockScreenAccessories: false)
            guard let self, self.isRunning, self.checkGeneration == generation else { return }
            self.isChecking = false
            self.checkTask = nil
            let after = Date()
            let snapshot = LockScreenWeatherManager.shared.snapshot
            self.evaluateSunset(snapshot: snapshot, now: after)
            self.evaluateReminders(snapshot: snapshot, now: after)
        }
    }

    // MARK: 日落倒计时

    private func evaluateSunset(snapshot: LockScreenWeatherSnapshot?, now: Date) {
        let newWing = Defaults[.islandWeatherSunsetEnabled]
            ? IslandWeatherPlanner.sunsetWing(sunset: snapshot?.sunCycle?.sunset, now: now)
            : nil
        if wing != newWing { wing = newWing }
    }

    // MARK: 提醒

    private func evaluateReminders(snapshot: LockScreenWeatherSnapshot?, now: Date) {
        guard Defaults[.islandWeatherRainEnabled] || Defaults[.islandWeatherSevereEnabled] else {
            pendingReminderCheckAt = nil
            return
        }
        guard let forecast = snapshot?.forecast else {
            pendingReminderCheckAt = nil
            return
        }
        pruneHistory(now: now)
        let calendar = IslandWeatherPlanner.calendar(for: forecast)
        let context = IslandWeatherPlanner.Context(
            rainEnabled: Defaults[.islandWeatherRainEnabled],
            rainConditions: Set(Defaults[.islandWeatherRainConditions].compactMap(IslandWeatherRainCondition.init(rawValue:))),
            rainThreshold: Defaults[.islandWeatherRainThreshold],
            severeEnabled: Defaults[.islandWeatherSevereEnabled],
            severeCategories: Set(Defaults[.islandWeatherSevereCategories].compactMap(IslandWeatherSevereCategory.init(rawValue:)))
        )
        let candidates = IslandWeatherPlanner.reminders(
            hourly: forecast.hourly, now: now, calendar: calendar, context: context
        )
        let unsettled = candidates.filter { notified[$0.key] == nil }
        // 恶劣天气里远期的过程先留着，等临近 2 小时内再发；降雨的三个时机生成时就在自己的窗口里
        let actionable = unsettled.filter { isActionable($0, now: now) }
        guard !actionable.isEmpty else {
            pendingReminderCheckAt = nil
            return
        }
        let nowStamp = now.timeIntervalSince1970
        if nowStamp - lastNotified < Self.notificationCooldown {
            // 冷却中还有没发出去的：冷却一到就只看手里的快照再判断一次
            pendingReminderCheckAt = Date(timeIntervalSince1970: lastNotified + Self.notificationCooldown)
            return
        }
        for candidate in actionable {
            guard post(candidate) else {
                // 被总开关 / 免打扰拦下：下一次检查再试，不排冷却重试（免得两分钟一戳）
                pendingReminderCheckAt = nil
                return
            }
            let stamp = nowStamp
            var keysToMark: Set<String> = [candidate.key]
            if candidate.marksTodayRain {
                keysToMark.insert(IslandWeatherPlanner.todayRainKey(now: now, calendar: calendar))
            }
            if case .rain(.nextHourRain) = candidate.kind {
                // 雨马上要下了：同一时段的「概率超过阈值」不用再补一遍；当天更晚的另一场雨照常提醒
                for other in candidates {
                    guard case .rain(.probabilityThreshold) = other.kind else { continue }
                    if abs(other.startsAt.timeIntervalSince(candidate.startsAt)) <= 3600 {
                        keysToMark.insert(other.key)
                    }
                }
            }
            for key in keysToMark { notified[key] = stamp }
            lastNotified = stamp
            saveHistory()
            // 同一轮还有临近的发得出去的候选：冷却一过再看手里的快照，不重取天气、也不等下一个检查周期
            let hasMore = candidates.contains { notified[$0.key] == nil && isActionable($0, now: now) }
            pendingReminderCheckAt = hasMore
                ? Date(timeIntervalSince1970: stamp + Self.notificationCooldown)
                : nil
            return
        }
    }

    /// 这条候选现在该不该发：降雨在自己窗口里都该发；恶劣天气只看临近 2 小时内的
    private func isActionable(_ reminder: IslandWeatherPlanner.Reminder, now: Date) -> Bool {
        switch reminder.kind {
        case .severe:
            return reminder.startsAt.timeIntervalSince(now) <= Self.severeLead
        case .rain:
            return true
        }
    }

    /// 发一条天气通知。返回有没有被通知中心收下（总开关关着 / 免打扰时返回 false，下一次检查再试）
    private func post(_ reminder: IslandWeatherPlanner.Reminder) -> Bool {
        let notification = IslandNotification(
            id: "weather-\(reminder.key)",
            category: .weather,
            title: reminder.title,
            body: reminder.body,
            symbolName: reminder.symbolName,
            presentation: Defaults[.islandWeatherPresentation].notificationPresentation,
            duration: max(8, Defaults[.islandNotificationDuration])
        )
        return IslandNotificationCenter.shared.post(notification)
    }

    // MARK: 发过的记录

    private func loadHistory() {
        notified = Defaults[.islandWeatherNotified]
        lastNotified = Defaults[.islandWeatherLastNotified]
        pruneHistory(now: Date())
    }

    private func pruneHistory(now: Date) {
        let cutoff = now.timeIntervalSince1970 - Self.historyRetention
        let kept = notified.filter { $0.value >= cutoff }
        if kept.count != notified.count {
            notified = kept
            Defaults[.islandWeatherNotified] = kept
        }
        if lastNotified > 0, lastNotified < cutoff {
            lastNotified = 0
            Defaults[.islandWeatherLastNotified] = 0
        }
    }

    private func saveHistory() {
        Defaults[.islandWeatherNotified] = notified
        Defaults[.islandWeatherLastNotified] = lastNotified
    }
}

#if DEBUG
extension IslandWeatherMonitor {
    /// 自测用：把状态做成 JSON 能直接写出去的样子
    var debugState: [String: Any] {
        var state: [String: Any] = [
            "running": isRunning,
            "checking": isChecking,
            "rainEnabled": Defaults[.islandWeatherRainEnabled],
            "rainConditions": Defaults[.islandWeatherRainConditions],
            "rainThreshold": Defaults[.islandWeatherRainThreshold],
            "severeEnabled": Defaults[.islandWeatherSevereEnabled],
            "severeCategories": Defaults[.islandWeatherSevereCategories],
            "sunsetEnabled": Defaults[.islandWeatherSunsetEnabled],
            "checkMinutes": Defaults[.islandWeatherCheckMinutes],
            "presentation": Defaults[.islandWeatherPresentation].rawValue,
            "notifiedCount": notified.count,
            "lastNotified": lastNotified,
            "forecastHours": LockScreenWeatherManager.shared.snapshot?.forecast?.hourly.count ?? 0,
            "sunset": LockScreenWeatherManager.shared.snapshot?.sunCycle?.sunset?.timeIntervalSince1970 ?? 0,
        ]
        if let nextCheckAt { state["nextCheckAt"] = nextCheckAt.timeIntervalSince1970 }
        if let wing {
            state["wing"] = [
                "phase": "sunset",
                "title": wing.title,
                "symbol": wing.symbolName,
                "trailing": wing.trailingText,
                "detail": wing.detail,
                "reserve": wing.reserveText,
            ] as [String: Any]
        }
        return state
    }

    /// 自测：立刻重取一遍天气
    func debugRefresh() {
        requestCheckSoon()
    }

    /// 自测：只验不碰网络 / 偏好的判断规则（提醒候选、排序、过程分段、日落窗口）
    static func debugSelfTest() -> [String] {
        var failures: [String] = []
        func check(_ condition: Bool, _ message: String) {
            if !condition { failures.append(message) }
        }

        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 0) ?? .current
        // 整点、UTC 08:00（2027-01-15 08:00）；这一天还剩 16 小时
        let t0 = Date(timeIntervalSince1970: 1_800_000_000)
        func hour(_ offset: TimeInterval) -> Date { t0.addingTimeInterval(offset) }
        func entry(
            _ offset: TimeInterval,
            probability: Int? = nil,
            code: Int? = nil,
            temperature: Double? = nil,
            wind: Double? = nil,
            gust: Double? = nil,
            precipitation: Double? = nil
        ) -> LockScreenWeatherSnapshot.HourlyForecast {
            LockScreenWeatherSnapshot.HourlyForecast(
                date: hour(offset), precipitationProbability: probability, weatherCode: code,
                temperatureCelsius: temperature, windSpeed: wind, windGusts: gust, precipitation: precipitation
            )
        }
        let allRain = IslandWeatherPlanner.Context(
            rainEnabled: true,
            rainConditions: [.todayRain, .nextHourRain, .probabilityThreshold],
            rainThreshold: 30, severeEnabled: false, severeCategories: []
        )
        let allSevere = IslandWeatherPlanner.Context(
            rainEnabled: false, rainConditions: [], rainThreshold: 30,
            severeEnabled: true, severeCategories: Set(IslandWeatherSevereCategory.allCases)
        )

        // 今天有雨：今天晚些时候有一段 30% 以上 -> 出「今天有雨」，带伞文案
        let todayRain = IslandWeatherPlanner.reminders(
            hourly: [entry(0, probability: 0, code: 0), entry(5 * 3600, probability: 40, code: 61)],
            now: t0, calendar: calendar, context: IslandWeatherPlanner.Context(
                rainEnabled: true, rainConditions: [.todayRain], rainThreshold: 30,
                severeEnabled: false, severeCategories: []
            )
        )
        check(todayRain.count == 1, "今天有雨应该只出一条提醒")
        check(todayRain.first?.kind == .rain(.todayRain), "应该是今天有雨")
        check(todayRain.first?.title == "今天有雨", "今天有雨的标题")
        check(todayRain.first?.body.contains("带伞") == true, "今天有雨正文应该提示带伞")
        check(todayRain.first?.key == IslandWeatherPlanner.todayRainKey(now: t0, calendar: calendar),
              "今天有雨按天去重")
        check(todayRain.first?.marksTodayRain == false, "今天有雨自己不用再记今天键")
        check(todayRain.first?.startsAt == hour(5 * 3600), "今天有雨从最早那段雨算起")

        // 概率阈值：35% 超过 30 出，超过 40 不出；文案带阈值
        let thresholdHit = IslandWeatherPlanner.reminders(
            hourly: [entry(3 * 3600, probability: 35, code: 61)], now: t0, calendar: calendar,
            context: IslandWeatherPlanner.Context(
                rainEnabled: true, rainConditions: [.probabilityThreshold], rainThreshold: 30,
                severeEnabled: false, severeCategories: []
            )
        )
        check(thresholdHit.count == 1, "概率超过阈值应该出提醒")
        check(thresholdHit.first?.body.contains("超过 30%") == true, "正文里写阈值")
        check(thresholdHit.first?.marksTodayRain == true, "今天晚些时候的概率提醒顺手记今天有雨")
        let thresholdMiss = IslandWeatherPlanner.reminders(
            hourly: [entry(3 * 3600, probability: 35, code: 61)], now: t0, calendar: calendar,
            context: IslandWeatherPlanner.Context(
                rainEnabled: true, rainConditions: [.probabilityThreshold], rainThreshold: 40,
                severeEnabled: false, severeCategories: []
            )
        )
        check(thresholdMiss.isEmpty, "没超过阈值不该出")

        // 一小时内下雨：下一小时 60% -> 出；同一场雨连续两个小时键不变
        let nextHour = IslandWeatherPlanner.reminders(
            hourly: [entry(3600, probability: 60, code: 61), entry(7200, probability: 70, code: 63)],
            now: t0, calendar: calendar, context: allRain
        )
        check(nextHour.first?.kind == .rain(.nextHourRain), "一小时内下雨应该排在最前")
        check(nextHour.first?.title == "一小时内可能下雨", "一小时内下雨的标题")
        check(nextHour.first?.body.contains("约 60 分钟后可能下雨") == true, "正文写几分钟后可能下雨")
        check(nextHour.first?.body.contains("降水概率 70%") == true, "正文带这一场雨的最高概率")
        check(nextHour.first?.key == "nextHourRain|\(Int(hour(3600).timeIntervalSince1970))",
              "一小时内下雨按这场雨的起始去重")
        let nextHourLater = IslandWeatherPlanner.reminders(
            hourly: [entry(3600, probability: 60, code: 61), entry(7200, probability: 70, code: 63)],
            now: hour(1800), calendar: calendar, context: allRain
        )
        check(nextHourLater.first(where: { $0.kind == .rain(.nextHourRain) })?.key == nextHour.first?.key,
              "同一场雨下一拍键应该不变")
        // 现在这一小时就在下：出「正在下雨」
        let rainingNow = IslandWeatherPlanner.reminders(
            hourly: [entry(0, probability: 80, code: 63)], now: hour(1800), calendar: calendar, context: allRain
        )
        let rainingCandidate = rainingNow.first(where: { $0.kind == .rain(.nextHourRain) })
        check(rainingCandidate?.title == "正在下雨", "当前小时在下雨时说正在下雨")
        check(rainingCandidate?.body.contains("正在下雨") == true, "正文说明正在下雨")

        // 排序：同一小时既命中一小时内下雨又命中今天有雨时，先发一小时内下雨
        let ordered = IslandWeatherPlanner.reminders(
            hourly: [entry(3600, probability: 60, code: 61)], now: t0, calendar: calendar, context: allRain
        )
        check(ordered.first?.kind == .rain(.nextHourRain), "一小时内下雨比今天有雨优先")
        check(ordered.contains(where: { $0.kind == .rain(.probabilityThreshold) }), "同一小时也能命中概率阈值")

        // 恶劣天气六类各测一条（未勾的不出）
        let severeSamples: [(IslandWeatherSevereCategory, LockScreenWeatherSnapshot.HourlyForecast)] = [
            (.heavyRain, entry(3600, probability: 90, code: 65)),
            (.thunderHail, entry(3600, probability: 90, code: 95)),
            (.coldSnow, entry(3600, probability: 80, code: 71)),
            (.heat, entry(3600, temperature: 36)),
            (.windTyphoon, entry(3600, wind: 20, gust: 80)),
            (.other, entry(3600, code: 45)),
        ]
        for (category, sample) in severeSamples {
            let found = IslandWeatherPlanner.reminders(
                hourly: [sample], now: t0, calendar: calendar, context: allSevere
            )
            check(found.contains(where: { $0.kind == .severe(category) }), "\(category.title)应该能识别出来")
            let onlyThis = IslandWeatherPlanner.Context(
                rainEnabled: false, rainConditions: [], rainThreshold: 30,
                severeEnabled: true, severeCategories: [category]
            )
            check(IslandWeatherPlanner.reminders(hourly: [sample], now: t0, calendar: calendar, context: onlyThis)
                .allSatisfy { $0.kind == .severe(category) }, "只勾了一类时不该出别的类")
        }
        let mild = entry(3600, probability: 0, code: 1, temperature: 22, wind: 5, gust: 12, precipitation: 0)
        check(IslandWeatherPlanner.reminders(hourly: [mild], now: t0, calendar: calendar, context: allSevere).isEmpty,
              "普通天气不该报恶劣天气")
        // 两段强降雨中间隔一小时 -> 两段过程，后一段键不同；连续两小时 -> 同一段
        let continuous = IslandWeatherPlanner.reminders(
            hourly: [entry(3600, code: 65), entry(7200, code: 65)], now: t0, calendar: calendar,
            context: IslandWeatherPlanner.Context(
                rainEnabled: false, rainConditions: [], rainThreshold: 30,
                severeEnabled: true, severeCategories: [.heavyRain]
            )
        )
        check(continuous.filter { $0.kind == .severe(.heavyRain) }.count == 1, "连续的强降雨算一段")
        let split = IslandWeatherPlanner.reminders(
            hourly: [entry(3600, code: 65), entry(10_800, code: 65)], now: t0, calendar: calendar,
            context: IslandWeatherPlanner.Context(
                rainEnabled: false, rainConditions: [], rainThreshold: 30,
                severeEnabled: true, severeCategories: [.heavyRain]
            )
        )
        let splitKeys = Set(split.filter { $0.kind == .severe(.heavyRain) }.map(\.key))
        check(splitKeys.count == 2, "中间空一小时算两段强降雨")

        // 日落倒计时：前半小时内出，30:00 / 1:30 写法，超过半小时 / 到点 / 没有日落都不出
        check(IslandWeatherPlanner.sunsetWing(sunset: nil, now: t0) == nil, "没有日落不出倒计时")
        check(IslandWeatherPlanner.sunsetWing(sunset: hour(31 * 60), now: t0) == nil, "离日落 31 分钟还不该出")
        let sunsetWing = IslandWeatherPlanner.sunsetWing(sunset: hour(30 * 60), now: t0)
        check(sunsetWing != nil, "离日落 30 分钟应该出倒计时")
        check(sunsetWing?.title == "日落", "左边写日落")
        check(sunsetWing?.symbolName == "sunset.fill", "日落用 sunset.fill")
        check(sunsetWing?.trailingText == "30:00", "半小时倒计时写 30:00")
        check(sunsetWing?.reserveText == "88:88", "倒计时按 88:88 垫宽")
        check(sunsetWing?.detail.contains("还有 30 分") == true, "悬停详情写还有几分钟")
        check(sunsetWing?.detail.contains(IslandWingFormat.clock(hour(30 * 60))) == true, "悬停详情写日落钟点")
        check(IslandWeatherPlanner.sunsetWing(sunset: hour(90), now: t0)?.trailingText == "1:30", "90 秒写 1:30")
        check(IslandWeatherPlanner.sunsetWing(sunset: t0, now: t0) == nil, "到日落那一刻收起")
        check(IslandWeatherPlanner.sunsetWing(sunset: hour(-60), now: t0) == nil, "日落过了不出")

        // 地点时区：优先时区标识，其次秒偏移
        let shanghai = LockScreenWeatherSnapshot.ForecastInfo(
            hourly: [], timezoneIdentifier: "Asia/Shanghai", utcOffsetSeconds: 28800
        )
        check(IslandWeatherPlanner.calendar(for: shanghai).timeZone.secondsFromGMT() == 8 * 3600,
              "日历按地点时区算")
        let offsetOnly = LockScreenWeatherSnapshot.ForecastInfo(
            hourly: [], timezoneIdentifier: nil, utcOffsetSeconds: 28800
        )
        check(IslandWeatherPlanner.calendar(for: offsetOnly).timeZone.secondsFromGMT() == 8 * 3600,
              "没有时区标识按秒偏移算")
        check(IslandWeatherPlanner.dayKey(t0, calendar: calendar) == "2027-01-15", "UTC 日期写成 yyyy-MM-dd")

        return failures
    }
}
#endif
