import Combine
import Defaults
import Foundation
import SwiftUI

// 番茄钟的偏好键。键名一律不带点（见需求文档 §3.8.14：带点的键 KVO 监听不到）
extension Defaults.Keys {
    /// 专注时长（分钟）
    static let islandPomodoroFocusMinutes = Key<Int>("islandPomodoroFocusMinutes", default: 25)
    /// 短休息时长（分钟）
    static let islandPomodoroShortBreakMinutes = Key<Int>("islandPomodoroShortBreakMinutes", default: 5)
    /// 长休息时长（分钟）
    static let islandPomodoroLongBreakMinutes = Key<Int>("islandPomodoroLongBreakMinutes", default: 15)
    /// 每完成几轮专注后进长休息
    static let islandPomodoroLongBreakInterval = Key<Int>("islandPomodoroLongBreakInterval", default: 4)
    /// 一段结束后不等点播放，自动开始下一段
    static let islandPomodoroAutoStartNext = Key<Bool>("islandPomodoroAutoStartNext", default: false)
    /// 一段结束时出提示音（音色和音量跟「实时活动 › 通知与声音」里的那一套）。卡片上的「静音」拨的就是它
    static let islandPomodoroSoundEnabled = Key<Bool>("islandPomodoroSoundEnabled", default: true)
    /// 进行中时收起态的两侧翅膀显示「专注中」和倒计时
    static let islandPomodoroWingEnabled = Key<Bool>("islandPomodoroWingEnabled", default: true)
}

/// 番茄钟的一段
enum PomodoroPhase: String {
    case focus
    case shortBreak
    case longBreak

    var title: String {
        switch self {
        case .focus: "专注"
        case .shortBreak: "短休息"
        case .longBreak: "长休息"
        }
    }

    /// 翅膀上、大圆环底下那几个字
    var statusWord: String {
        switch self {
        case .focus: "专注中"
        case .shortBreak: "休息中"
        case .longBreak: "长休息"
        }
    }

    var isBreak: Bool { self != .focus }
}

/// 番茄钟的会话状态机（对标 NookX 灵动岛的番茄钟）：专注 → 短休息 →（每 N 轮）长休息 → 专注……
/// 可以暂停 / 继续、跳过当前这一段、放弃整轮。
///
/// 和上游的 `TimerManager`（一次一个的手动倒计时，时钟桥接也在里面）是两回事，互不相干。
/// 到点提醒走统一通知中心（`IslandNotificationCenter`）：弹不弹、怎么弹、免打扰、锁屏时怎么办
/// 都由那一套规矩定，这里不自己弹窗；声音也走那一套提示音，这里不自己播
@MainActor
final class PomodoroManager: ObservableObject {
    static let shared = PomodoroManager()

    /// 此刻在哪一段；nil 是空闲（没开、或已经放弃）
    @Published private(set) var phase: PomodoroPhase?
    /// 这一段停着（还没开始，或者被暂停了）
    @Published private(set) var isPaused = false
    /// 这一段的总时长
    private(set) var phaseDuration: TimeInterval = 0
    /// 还剩几秒（向上取整，25:00 开始而不是 24:59）
    @Published private(set) var remaining: TimeInterval = 0
    /// 这一轮里已经完成的专注次数（决定下一次是短休息还是长休息）
    @Published private(set) var completedFocusCount = 0
    /// 统计：今日完成的专注数、今日专注秒数、累计专注秒数与次数、连续天数
    @Published private(set) var stats = PomodoroStats()

    /// 这一段的结束时刻（按墙钟算，定时器晚一拍也不会累积误差；睡醒之后这一拍直接判到没到点）
    private var endDate: Date?
    private var timer: Timer?
    private var cancellables = Set<AnyCancellable>()

    /// 读时长设置的地方、记统计的地方、到点要不要真的发提醒。平时都是真的；自测拿一份空的偏好
    /// 和「不发」把它们隔开（见 `PomodoroStats.debugSelfTest`）
    private let defaults: UserDefaults
    private let statsDefaults: UserDefaults
    private let postsReminders: Bool

    init(defaults: UserDefaults = .standard, statsDefaults: UserDefaults = .standard, postsReminders: Bool = true) {
        self.defaults = defaults
        self.statsDefaults = statsDefaults
        self.postsReminders = postsReminders
        self.stats = PomodoroStats.load(defaults: statsDefaults)
    }

    /// 读一个时长的分钟数。没登记过默认值的偏好域（自测用的那份）里读出来是 0，按内置默认算
    private func minutesSetting(_ key: Defaults.Keys.Key<Int>) -> Int {
        let value = defaults.integer(forKey: key.name)
        return value > 0 ? value : key.defaultValue
    }

    private var autoStartsNext: Bool {
        defaults.object(forKey: Defaults.Keys.islandPomodoroAutoStartNext.name) as? Bool
            ?? Defaults.Keys.islandPomodoroAutoStartNext.defaultValue
    }

    private var isMuted: Bool {
        #if DEBUG
        if let debugMuted { return debugMuted }
        #endif
        return defaults.object(forKey: Defaults.Keys.islandPomodoroSoundEnabled.name) as? Bool
            ?? Defaults.Keys.islandPomodoroSoundEnabled.defaultValue
    }

    // MARK: 读

    /// 有会话在进行（含暂停着、等着点播放的）
    var isActive: Bool { phase != nil }

    /// 「有没有会话」变了才发一次（每秒的倒计时、暂停 / 继续都不发）：主页要不要换成大圆环、
    /// 收起态的窗口要不要给翅膀留宽度，只看这一位
    var isActiveDrop: AnyPublisher<Bool, Never> {
        $phase.map { $0 != nil }.removeDuplicates().eraseToAnyPublisher()
    }

    var isFocusing: Bool { phase == .focus }

    /// 此刻在倒计时
    var isRunning: Bool { isActive && !isPaused }

    /// 倒计时字：分:秒。超过一小时也还是分:秒（90 分钟就写 90:00）
    var remainingText: String { Self.clock(remaining) }

    /// 此刻这一段的名字，空闲时是「番茄钟」
    var title: String { phase?.title ?? "番茄钟" }

    /// 这次是第几轮（从 1 起）：这一轮里已经完成的专注数 + 1，长休息之后不归零，一直往上数
    var roundNumber: Int { completedFocusCount + 1 }

    /// 每完成几轮专注后进长休息（下限 1，和 `phaseAfter` 同一个口径）
    private var longBreakInterval: Int {
        max(minutesSetting(.islandPomodoroLongBreakInterval), 1)
    }

    /// 显示用的轮数：这一组里的第几轮（1 到「每几轮长休息」，长休息之后回 1）。
    /// `completedFocusCount` 是这一轮里累计的专注数，统计和「下一段是不是长休息」都靠它，不能归零；
    /// 所以只在这里换算。休息段里写的是刚数完的那一轮（第 4 轮专注完进长休息还是 4），下一段专注才是 1
    var roundInSet: Int {
        let done = completedFocusCount % longBreakInterval
        return phase?.isBreak == true ? (done == 0 ? longBreakInterval : done) : done + 1
    }

    /// 大圆环小字里「/」后面的那个数：一组几轮（`roundInSet` 的分母，给界面读）
    var longBreakIntervalDisplay: Int { longBreakInterval }

    static func clock(_ seconds: TimeInterval) -> String {
        let total = Int(seconds.rounded(.up))
        return String(format: "%d:%02d", total / 60, total % 60)
    }

    static func minutesText(_ seconds: TimeInterval) -> String {
        let minutes = Int((seconds / 60).rounded())
        return minutes < 60 ? "\(minutes) 分钟" : "\(minutes / 60) 小时 \(minutes % 60) 分"
    }

    /// 下一段是休息还是专注：专注完了看轮数，休息完了回专注
    private func phaseAfter(_ current: PomodoroPhase) -> PomodoroPhase {
        guard current == .focus else { return .focus }
        return completedFocusCount % longBreakInterval == 0 ? .longBreak : .shortBreak
    }

    private func duration(of phase: PomodoroPhase) -> TimeInterval {
        let minutes: Int
        switch phase {
        case .focus: minutes = minutesSetting(.islandPomodoroFocusMinutes)
        case .shortBreak: minutes = minutesSetting(.islandPomodoroShortBreakMinutes)
        case .longBreak: minutes = minutesSetting(.islandPomodoroLongBreakMinutes)
        }
        // 0 分钟的一段点下去就完了，没有意义：下限 1 分钟
        return TimeInterval(max(minutes, 1) * 60)
    }

    // MARK: 起停（跟着引擎）

    func start() {
        guard timer == nil, cancellables.isEmpty else { return }
        stats = PomodoroStats.load(defaults: statsDefaults)
        // 时长设置改了：还没开始的那一段按新时长等着；正跑着的不动（结尾时刻已经定了）
        let minutes = Publishers.Merge4(
            Defaults.publisher(.islandPomodoroFocusMinutes, options: []).map { _ in () }.eraseToAnyPublisher(),
            Defaults.publisher(.islandPomodoroShortBreakMinutes, options: []).map { _ in () }.eraseToAnyPublisher(),
            Defaults.publisher(.islandPomodoroLongBreakMinutes, options: []).map { _ in () }.eraseToAnyPublisher(),
            Defaults.publisher(.islandPomodoroLongBreakInterval, options: []).map { _ in () }.eraseToAnyPublisher()
        )
        Publishers.Merge(
            minutes,
            NotificationCenter.default.publisher(for: Notification.Name.NSCalendarDayChanged).map { _ in () }.eraseToAnyPublisher()
        )
        .receive(on: RunLoop.main)
        .sink { [weak self] _ in self?.settingsOrDayChanged() }
        .store(in: &cancellables)
        // 正跑着就把拍子接上；空闲时不起定时器
        if isRunning { startTimer() }
    }

    /// 灵动岛关掉 / 窗口拆掉：正在跑的这一段放弃（没有岛就没有地方看它、也没有地方停它）
    func stop() {
        timer?.invalidate()
        timer = nil
        cancellables.removeAll()
        endDate = nil
        phase = nil
        isPaused = false
        remaining = 0
        completedFocusCount = 0
    }

    private func settingsOrDayChanged() {
        stats = PomodoroStats.load(defaults: statsDefaults)
        // 等着点播放的那一段按新时长重置；跑着的、暂停着的保留已经走过的进度
        if isActive, isPaused, remaining == phaseDuration {
            phaseDuration = duration(of: phase ?? .focus)
            remaining = phaseDuration
        }
    }

    // MARK: 会话

    /// 开始一轮：从专注开始（空闲时）。已经在会话里点它等于「继续」
    func startSession() {
        guard !isActive else { return }
        // 主页从卡片排换成大圆环（面板尺寸跟着变）：和窗口尺寸过渡共用同一个动画
        withAnimation(IslandPanelMotion.resizeAnimation) {
            completedFocusCount = 0
            IslandBoardState.shared.pomodoroSessionStarted()
            enter(.focus, started: true)
        }
    }

    /// 暂停 / 继续
    func togglePause() {
        guard isActive else { return startSession() }
        if isPaused {
            resume()
        } else {
            pause()
        }
    }

    func pause() {
        guard isRunning else { return }
        isPaused = true
        endDate = nil
        stopTimer()
    }

    func resume() {
        guard isActive, isPaused else { return }
        isPaused = false
        endDate = Date().addingTimeInterval(remaining)
        startTimer()
    }

    /// 跳过当前这一段：专注没做完不算数，进一段短休息（跳过的专注挣不来长休息，不然「跳过专注 → 又是长休息」
    /// 会转不出去）；休息跳过了就回专注
    func skip() {
        guard let current = phase else { return }
        if current == .focus {
            enter(.shortBreak, started: autoStartsNext)
        } else {
            enter(.focus, started: autoStartsNext)
        }
    }

    /// 放弃这一轮：回到空闲
    func abandon() {
        guard isActive else { return }
        // 大圆环换回卡片排：和窗口尺寸过渡共用同一个动画
        withAnimation(IslandPanelMotion.resizeAnimation) {
            stopTimer()
            endDate = nil
            phase = nil
            isPaused = false
            remaining = 0
            completedFocusCount = 0
        }
    }

    /// 「静音」：这一轮的到点提示出不出声（写偏好，设置页里那一行和它同一条真相）
    func toggleMuted() {
        Defaults[.islandPomodoroSoundEnabled].toggle()
    }

    /// 进到某一段。`started` 为 false 时这一段等着（显示整段的时长，点播放才开始）
    private func enter(_ newPhase: PomodoroPhase, started: Bool) {
        phase = newPhase
        phaseDuration = duration(of: newPhase)
        remaining = phaseDuration
        isPaused = !started
        stopTimer()
        if started {
            endDate = Date().addingTimeInterval(phaseDuration)
            startTimer()
        } else {
            endDate = nil
        }
    }

    private func startTimer() {
        guard timer == nil else { return }
        let timer = Timer(timeInterval: 0.5, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.tick() }
        }
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
        tick()
    }

    private func stopTimer() {
        timer?.invalidate()
        timer = nil
    }

    private func tick() {
        guard isRunning, let endDate else { return }
        let left = endDate.timeIntervalSince(Date())
        if left <= 0 {
            complete()
        } else {
            // 向上取整：开跑那一刻显示 25:00，最后一秒走完才到 0
            remaining = min(left.rounded(.up), phaseDuration)
        }
    }

    /// 这一段走完了：专注记一笔统计，提醒一声，按设置自动进下一段或者等着
    private func complete() {
        guard let finished = phase else { return }
        stopTimer()
        endDate = nil
        remaining = 0
        var counts = completedFocusCount
        if finished == .focus {
            counts += 1
            completedFocusCount = counts
            stats = PomodoroStats.recordFocus(seconds: phaseDuration, defaults: statsDefaults)
        }
        // 下一段按「已经数上这一轮」算：第 4 轮专注完了才轮到长休息
        let next = phaseAfter(finished)
        let autoStart = autoStartsNext
        postReminder(finished: finished, next: next, autoStarted: autoStart)
        enter(next, started: autoStart)
    }

    // MARK: 提醒

    /// 到点提醒走统一通知中心（呈现方式、停留时长、免打扰、锁屏时不出都是那一套规矩）。
    /// 免打扰期间和别的提醒一样被拦下，不学手动计时器那样照常打断
    private func postReminder(finished: PomodoroPhase, next: PomodoroPhase, autoStarted: Bool) {
        guard postsReminders else { return }
        let sound: IslandNotification.Sound = isMuted ? .none : .system("Glass")
        var actions: [IslandNotification.Action] = []
        let title: String
        let body: String
        if autoStarted {
            title = "\(finished.title)结束，\(next.title)开始了"
            body = next.isBreak ? "离开屏幕歇一会儿" : "下一轮专注，\(Self.clock(duration(of: next)))"
        } else {
            title = "\(finished.title)结束"
            body = "下一段是\(next.title)，\(Self.minutesText(duration(of: next)))"
            actions.append(IslandNotification.Action(id: "start", title: "开始\(next.title)") { [weak self] in
                guard let self, self.isPaused, self.phase == next else { return }
                self.resume()
            })
        }
        IslandNotificationCenter.shared.post(IslandNotification(
            category: .reminder,
            title: title,
            body: body,
            symbolName: finished == .focus ? "checkmark.circle" : "cup.and.saucer",
            duration: 10,
            sound: sound,
            actions: actions
        ))
    }

    // MARK: 自测（干跑）

    #if DEBUG
    /// 自测用：临时静音（notch.pomodoro name=mute 切换）。nil = 看偏好
    private(set) var debugMuted: Bool?

    /// 自测用：直接压成静音（调试命令 `notch.pomodoro name=start` 起一轮前调，不写偏好；`mute` 再切回去）
    func debugForceMuted() {
        debugMuted = true
    }

    /// 自测用：切一层「不出声」的覆盖，不动偏好
    func debugToggleMuted() {
        debugMuted = !(debugMuted ?? isMuted)
    }

    /// 自测用（notch.pomodoro name=advance:<秒>）：把时间往前拨——正在跑的段把结束时刻提前这么多秒，
    /// 当场按新的结束时刻算一遍（到点就直接走完这一段）；暂停着的、空闲的不动。不用真等 25 分钟
    func debugAdvance(seconds: TimeInterval) {
        guard isRunning, let endDate else { return }
        self.endDate = endDate.addingTimeInterval(-seconds)
        tick()
    }

    /// 自测用：此刻的会话状态，一行字
    var debugState: String {
        "phase=\(phase?.rawValue ?? "idle") paused=\(isPaused) remaining=\(Int(remaining)) "
            + "round=\(completedFocusCount)/set\(roundInSet) today=\(stats.todayCount)/\(Int(stats.todaySeconds))s "
            + "streak=\(stats.streakDays) total=\(stats.totalCount)/\(Int(stats.totalSeconds))s"
    }
    #endif
}

// MARK: - 统计

/// 某一天完成的专注：几次、共多少秒（统计页的逐日 / 逐周图表用）
struct PomodoroDailyLog: Codable, Equatable {
    var count: Int = 0
    var seconds: TimeInterval = 0
}

extension PomodoroDailyLog {
    enum CodingKeys: String, CodingKey {
        case count, seconds
    }

    /// 缺字段的老记录按 0 读，不因为一个字段读不出来把整份历史扔掉
    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        count = try container.decodeIfPresent(Int.self, forKey: .count) ?? 0
        seconds = try container.decodeIfPresent(TimeInterval.self, forKey: .seconds) ?? 0
    }
}

/// 统计页柱状图的一根柱子：某一天 / 某一周
struct PomodoroHistoryEntry: Equatable, Identifiable {
    let id: String
    let date: Date
    let count: Int
    let seconds: TimeInterval
}

/// 番茄钟的统计。只记完成的专注（休息不算）：今日完成数与专注秒数、累计、连续天数，
/// 外加一份逐日历史（`islandPomodoroDailyLog`，图表用）。
/// 是用户的数据不是设置，直接走 UserDefaults 的裸键（同样不带点）；设置页的「重置」不碰它们
struct PomodoroStats: Equatable {
    var todayCount = 0
    var todaySeconds: TimeInterval = 0
    var totalCount = 0
    var totalSeconds: TimeInterval = 0
    /// 连续专注天数（今天还没专注过的话，昨天为止的连续也算数）
    var streakDays = 0

    private static let todayKey = "islandPomodoroStatToday"
    private static let todayCountKey = "islandPomodoroStatTodayCount"
    private static let todaySecondsKey = "islandPomodoroStatTodaySeconds"
    private static let totalCountKey = "islandPomodoroStatTotalCount"
    private static let totalSecondsKey = "islandPomodoroStatTotalSeconds"
    private static let lastDayKey = "islandPomodoroStatLastDay"
    private static let streakKey = "islandPomodoroStatStreak"
    /// 逐日历史（JSON：[dayKey: PomodoroDailyLog]）
    private static let dailyLogKey = "islandPomodoroDailyLog"

    static let keys = [todayKey, todayCountKey, todaySecondsKey, totalCountKey, totalSecondsKey, lastDayKey, streakKey, dailyLogKey]

    private static func dayKey(_ date: Date, calendar: Calendar = .current) -> String {
        let parts = calendar.dateComponents([.year, .month, .day], from: date)
        return String(format: "%04d%02d%02d", parts.year ?? 0, parts.month ?? 0, parts.day ?? 0)
    }

    private static func yesterdayKey(of date: Date, calendar: Calendar = .current) -> String {
        dayKey(calendar.date(byAdding: .day, value: -1, to: date) ?? date, calendar: calendar)
    }

    /// 从偏好里读出来。昨天以前的「今日」不算数
    static func load(defaults: UserDefaults = .standard, now: Date = Date()) -> PomodoroStats {
        let today = dayKey(now)
        var stats = PomodoroStats(
            todayCount: defaults.integer(forKey: todayCountKey),
            todaySeconds: defaults.double(forKey: todaySecondsKey),
            totalCount: defaults.integer(forKey: totalCountKey),
            totalSeconds: defaults.double(forKey: totalSecondsKey),
            streakDays: defaults.integer(forKey: streakKey)
        )
        if defaults.string(forKey: todayKey) != today {
            stats.todayCount = 0
            stats.todaySeconds = 0
        }
        // 上一次专注既不是今天也不是昨天：连续断了
        let last = defaults.string(forKey: lastDayKey)
        if last != today, last != yesterdayKey(of: now) {
            stats.streakDays = 0
        }
        return stats
    }

    // MARK: 逐日历史

    private static func loadDailyLog(defaults: UserDefaults) -> [String: PomodoroDailyLog] {
        guard let data = defaults.data(forKey: dailyLogKey),
              let decoded = try? JSONDecoder().decode([String: PomodoroDailyLog].self, from: data) else { return [:] }
        return decoded
    }

    /// `yyyyMMdd` 的 key 还原成那一天的零点
    private static func date(fromDayKey key: String, calendar: Calendar) -> Date? {
        guard key.count == 8, let value = Int(key) else { return nil }
        var components = DateComponents()
        components.year = value / 10000
        components.month = (value / 100) % 100
        components.day = value % 100
        return calendar.date(from: components)
    }

    /// 逐日历史：最近 `days` 天（含今天），从早到晚；没有记录的日子 count 是 0
    static func dailyHistory(days: Int, defaults: UserDefaults = .standard, now: Date = Date()) -> [PomodoroHistoryEntry] {
        let calendar = Calendar.current
        let log = loadDailyLog(defaults: defaults)
        let today = calendar.startOfDay(for: now)
        return (0..<max(days, 1)).reversed().compactMap { offset in
            guard let day = calendar.date(byAdding: .day, value: -offset, to: today) else { return nil }
            let key = dayKey(day, calendar: calendar)
            let record = log[key] ?? PomodoroDailyLog()
            return PomodoroHistoryEntry(id: "d-\(key)", date: day, count: record.count, seconds: record.seconds)
        }
    }

    /// 逐周历史：最近 `weeks` 周（含本周），从早到晚。一周按日历的 `firstWeekday` 起算
    static func weeklyHistory(weeks: Int, defaults: UserDefaults = .standard, now: Date = Date()) -> [PomodoroHistoryEntry] {
        let calendar = Calendar.current
        let log = loadDailyLog(defaults: defaults)
        var byWeek: [Date: PomodoroDailyLog] = [:]
        for (key, record) in log {
            guard let date = date(fromDayKey: key, calendar: calendar),
                  let week = calendar.dateInterval(of: .weekOfYear, for: date)?.start else { continue }
            var existing = byWeek[week] ?? PomodoroDailyLog()
            existing.count += record.count
            existing.seconds += record.seconds
            byWeek[week] = existing
        }
        // 每一周都从那一周里的某一天按 `dateInterval(of: .weekOfYear)` 求起点——和上面 `byWeek` 的键同一个算法；
        // 不用「本周起点往前减 N 周」，那种时区里夏令时换点不在零点时对不上键
        return (0..<max(weeks, 1)).reversed().compactMap { offset in
            guard let day = calendar.date(byAdding: .day, value: -7 * offset, to: now),
                  let week = calendar.dateInterval(of: .weekOfYear, for: day)?.start else { return nil }
            let record = byWeek[week] ?? PomodoroDailyLog()
            return PomodoroHistoryEntry(id: "w-\(dayKey(week, calendar: calendar))", date: week, count: record.count, seconds: record.seconds)
        }
    }

    /// 完成了一次专注：今日、累计各加一笔，连续天数按「昨天专注过就接着数、否则从 1 起」，逐日历史也记一笔
    @MainActor
    @discardableResult
    static func recordFocus(seconds: TimeInterval, defaults: UserDefaults = .standard, now: Date = Date()) -> PomodoroStats {
        var stats = load(defaults: defaults, now: now)
        let today = dayKey(now)
        defaults.set(today, forKey: todayKey)
        stats.todayCount += 1
        stats.todaySeconds += seconds
        stats.totalCount += 1
        stats.totalSeconds += seconds
        if defaults.string(forKey: lastDayKey) != today {
            // 同一天第二次专注不重复加一
            stats.streakDays = defaults.string(forKey: lastDayKey) == yesterdayKey(of: now) ? stats.streakDays + 1 : 1
            defaults.set(today, forKey: lastDayKey)
        }
        defaults.set(stats.todayCount, forKey: todayCountKey)
        defaults.set(stats.todaySeconds, forKey: todaySecondsKey)
        defaults.set(stats.totalCount, forKey: totalCountKey)
        defaults.set(stats.totalSeconds, forKey: totalSecondsKey)
        defaults.set(stats.streakDays, forKey: streakKey)
        recordDailyLog(seconds: seconds, today: today, defaults: defaults, now: now)
        return stats
    }

    /// 逐日历史记一笔；只留最近 400 天，别让偏好越积越大
    private static func recordDailyLog(seconds: TimeInterval, today: String, defaults: UserDefaults, now: Date) {
        var log = loadDailyLog(defaults: defaults)
        var record = log[today] ?? PomodoroDailyLog()
        record.count += 1
        record.seconds += seconds
        log[today] = record
        if let cutoff = Calendar.current.date(byAdding: .day, value: -399, to: now) {
            let cutoffKey = dayKey(cutoff)
            log = log.filter { $0.key >= cutoffKey }
        }
        if let data = try? JSONEncoder().encode(log) {
            defaults.set(data, forKey: dailyLogKey)
        }
    }

    #if DEBUG
    /// 自测用：拿给定偏好把状态机跑一遍，返回不通过的项。不碰真实偏好、不发真通知。
    /// `defaults` 是一份自测专用的偏好（`UserDefaults(suiteName:)`），时长设置和统计都记在它里面
    @MainActor
    static func debugSelfTest(defaults: UserDefaults) -> [String] {
        var failures: [String] = []
        func check(_ name: String, _ actual: String, _ expected: String) {
            if actual != expected { failures.append("\(name)：得到 \(actual)，应为 \(expected)") }
        }
        /// 状态行的开头对不对；不对时把整行状态报出来
        func checkState(_ name: String, _ prefix: String) {
            if !manager.debugState.hasPrefix(prefix) { failures.append("\(name)：得到〔\(manager.debugState)〕，应以〔\(prefix)〕开头") }
        }
        defaults.removeObject(forKey: todayKey)
        defaults.removeObject(forKey: dailyLogKey)
        defaults.set(1, forKey: Defaults.Keys.islandPomodoroFocusMinutes.name)
        defaults.set(1, forKey: Defaults.Keys.islandPomodoroShortBreakMinutes.name)
        defaults.set(1, forKey: Defaults.Keys.islandPomodoroLongBreakMinutes.name)
        defaults.set(2, forKey: Defaults.Keys.islandPomodoroLongBreakInterval.name)
        defaults.set(false, forKey: Defaults.Keys.islandPomodoroAutoStartNext.name)
        defer { PomodoroStats.debugClear(defaults) }
        let manager = PomodoroManager(defaults: defaults, statsDefaults: defaults, postsReminders: false)
        checkState("空闲", "phase=idle paused=false")

        manager.startSession()
        checkState("开始·在专注", "phase=focus paused=false remaining=60")
        manager.debugAdvance(seconds: 20)
        check("拨 20 秒", "\(Int(manager.remaining))", "40")
        manager.pause()
        checkState("暂停", "phase=focus paused=true")
        manager.debugAdvance(seconds: 600)
        check("暂停时拨时间不动", "\(Int(manager.remaining))", "40")
        manager.resume()
        manager.debugAdvance(seconds: 100)
        // 专注完成：记一笔、下一段是短休息、等着点播放
        checkState("专注完成·进短休息", "phase=shortBreak paused=true remaining=60")
        check("专注完成·今日一笔", "today=1/60s", "today=1/60s")
        manager.resume()
        manager.debugAdvance(seconds: 100)
        checkState("休息完成·回专注", "phase=focus paused=true")
        manager.resume()
        manager.debugAdvance(seconds: 100)
        // 第二轮专注完成：轮数到了 2，进长休息
        checkState("两轮后·进长休息", "phase=longBreak")
        check("两轮后·今日两笔", "today=2/120s", "today=2/120s")
        manager.skip()
        checkState("跳过休息·回专注", "phase=focus paused=true")
        manager.skip()
        checkState("跳过专注·不算数", "phase=shortBreak")
        check("跳过专注·今日还是两笔", "today=2/120s", "today=2/120s")
        manager.abandon()
        checkState("放弃·空闲", "phase=idle")

        // 连续天数：今天第一次 → 1；同日再专注不加；隔一天 → 2；断了 → 重来
        let base = Date(timeIntervalSince1970: 1_700_000_000)
        recordFocus(seconds: 60, defaults: defaults, now: base)
        check("连续·第一天", "\(load(defaults: defaults, now: base).streakDays)", "1")
        recordFocus(seconds: 60, defaults: defaults, now: base)
        check("连续·同日不加", "\(load(defaults: defaults, now: base).streakDays)", "1")
        let nextDay = base.addingTimeInterval(86_400)
        check("连续·次日早上读出来还是 1", "\(load(defaults: defaults, now: nextDay).streakDays)", "1")
        recordFocus(seconds: 60, defaults: defaults, now: nextDay)
        check("连续·次日 → 2", "\(load(defaults: defaults, now: nextDay).streakDays)", "2")
        // 逐日 / 逐周历史（统计页的图表）：base 那天两笔、nextDay 一笔
        let history = dailyHistory(days: 7, defaults: defaults, now: nextDay)
        check("逐日历史·长度", "\(history.count)", "7")
        check("逐日历史·最近两天", history.suffix(2).map { "\($0.count)" }.joined(separator: ","), "2,1")
        let weeks = weeklyHistory(weeks: 4, defaults: defaults, now: nextDay)
        check("逐周历史·长度", "\(weeks.count)", "4")
        check("逐周历史·本周", "\(weeks.last?.count ?? 0)", "3")
        let gap = base.addingTimeInterval(86_400 * 3)
        check("连续·断了读 0", "\(load(defaults: defaults, now: gap).streakDays)", "0")
        recordFocus(seconds: 60, defaults: defaults, now: gap)
        check("连续·断了重来 → 1", "\(load(defaults: defaults, now: gap).streakDays)", "1")
        check("连续·今日只算当天的", "\(load(defaults: defaults, now: gap).todayCount)", "1")
        // 长休息前后的轮数小字：新一轮 → 第 1 轮 → 第 2 轮 → 长休息（还是 2）→ 第 1 轮
        manager.startSession()
        manager.debugAdvance(seconds: 100)
        manager.resume()
        manager.debugAdvance(seconds: 100)
        check("第 2 轮专注·显示 2/2", "\(manager.phase?.rawValue ?? "idle"):\(manager.roundInSet)", "focus:2")
        manager.resume()
        manager.debugAdvance(seconds: 100)
        check("进长休息·显示的还是刚数完的 2", "\(manager.phase?.rawValue ?? "idle"):\(manager.roundInSet)", "longBreak:2")
        manager.skip()
        check("长休息后·显示的轮数回 1", "\(manager.roundInSet)", "1")
        check("长休息后·累计的专注数不归零", "\(manager.roundNumber)", "3")
        return failures
    }

    /// 自测用：把记在这份偏好里的统计清掉
    static func debugClear(_ defaults: UserDefaults) {
        for key in keys { defaults.removeObject(forKey: key) }
    }
    #endif
}

#if DEBUG
extension PomodoroManager {
    /// 自测用：清成空闲（不发通知、不记统计）。`debugSelfTest` 收尾和自测命令 `name=off` 用
    func debugReset() {
        stopTimer()
        endDate = nil
        phase = nil
        isPaused = false
        remaining = 0
        completedFocusCount = 0
    }
}
#endif
