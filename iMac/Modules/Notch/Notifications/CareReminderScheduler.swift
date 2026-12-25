import AppKit
import Combine
import CoreGraphics
import Defaults
import Foundation

// 关怀提醒的偏好键
extension Defaults.Keys {
    /// 喝水：每隔多少分钟提醒一次，只在当天的这个时段里
    static let careWaterEnabled = Key<Bool>("islandCareWaterEnabled", default: false)
    static let careWaterInterval = Key<Int>("islandCareWaterInterval", default: 45)
    static let careWaterStart = Key<Int>("islandCareWaterStart", default: 10 * 60)
    static let careWaterEnd = Key<Int>("islandCareWaterEnd", default: 22 * 60)
    /// 每天喝够多少杯算完成目标（通知和「今天已喝」按它写 x/目标 杯）
    static let careWaterGoal = Key<Int>("islandCareWaterGoal", default: 8)

    /// 久坐：连续坐着超过多少分钟就提醒起来活动
    static let careSedentaryEnabled = Key<Bool>("islandCareSedentaryEnabled", default: false)
    static let careSedentaryMinutes = Key<Int>("islandCareSedentaryMinutes", default: 60)

    /// 入睡：到点提醒准备睡觉
    static let careSleepEnabled = Key<Bool>("islandCareSleepEnabled", default: false)
    static let careSleepTime = Key<Int>("islandCareSleepTime", default: 23 * 60)

    /// 下班：下班前半小时与到点各提醒一次
    static let careOffWorkEnabled = Key<Bool>("islandCareOffWorkEnabled", default: false)
    static let careOffWorkTime = Key<Int>("islandCareOffWorkTime", default: 18 * 60)
}

/// 距上一次键鼠输入过了多久（不需要辅助功能权限）
enum HIDIdle {
    static var seconds: TimeInterval {
        CGEventSource.secondsSinceLastEventType(.combinedSessionState, eventType: CGEventType(rawValue: ~0)!)
    }
}

/// 关怀提醒：喝水、久坐、入睡、下班。每 20 秒看一眼到没到点，到了就往统一通知中心发一条
@MainActor
final class CareReminderScheduler: ObservableObject {
    static let shared = CareReminderScheduler()

    /// 今天喝了几杯（点通知上的「喝了一杯」累加，过了当天清零）
    @Published private(set) var glassesToday = 0

    private var tick: AnyCancellable?
    private var cancellables = Set<AnyCancellable>()
    private var lastWaterReminder: Date?
    /// 这一段连续坐着的起点；人离开（键鼠空闲超过 5 分钟）就清掉
    private var sittingSince: Date?
    private var awaitingBreak = false
    /// 当天已经提醒过的（按「日期 + 类型」记，跨天清掉）
    private var firedToday: Set<String> = []
    private var firedDay = ""

    private static let awayAfter: TimeInterval = 5 * 60
    nonisolated static let waterLogKey = "islandCareWaterLog"
    nonisolated static let firedLogKey = "islandCareFired"
    private static let dayFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.dateFormat = "yyyy-MM-dd"
        formatter.locale = Locale(identifier: "en_US_POSIX")
        return formatter
    }()

    private init() {}

    // MARK: 起停

    /// 引擎起来时调；没有开着任何一种关怀提醒时不计时
    func start() {
        loadTodayState()
        // 睡醒时清掉久坐的计时：睡眠期间的「一直坐着」不算数
        NSWorkspace.shared.notificationCenter
            .publisher(for: NSWorkspace.didWakeNotification)
            .receive(on: RunLoop.main)
            .sink { [weak self] _ in self?.noteSystemWoke() }
            .store(in: &cancellables)
        Publishers.MergeMany(
            Defaults.publisher(.careWaterEnabled, options: []).map { _ in () }.eraseToAnyPublisher(),
            Defaults.publisher(.careSedentaryEnabled, options: []).map { _ in () }.eraseToAnyPublisher(),
            Defaults.publisher(.careSleepEnabled, options: []).map { _ in () }.eraseToAnyPublisher(),
            Defaults.publisher(.careOffWorkEnabled, options: []).map { _ in () }.eraseToAnyPublisher()
        )
        .receive(on: RunLoop.main)
        .sink { [weak self] _ in self?.refreshTick() }
        .store(in: &cancellables)
        refreshTick()
    }

    func stop() {
        tick = nil
        cancellables.removeAll()
    }

    var hasEnabledReminder: Bool {
        Defaults[.careWaterEnabled] || Defaults[.careSedentaryEnabled]
            || Defaults[.careSleepEnabled] || Defaults[.careOffWorkEnabled]
    }

    /// 自测：计时的 Timer 此刻在不在跑（「一种都没开 → 打开一种」后应该从 false 变 true，不用重启）
    var debugTickActive: Bool { tick != nil }

    private func refreshTick() {
        if hasEnabledReminder {
            guard tick == nil else { return }
            tick = Timer.publish(every: 20, on: .main, in: .common).autoconnect()
                .sink { [weak self] _ in self?.evaluate() }
        } else {
            tick = nil
        }
    }

    // MARK: 动作

    /// 通知上点了「喝了一杯」
    func noteWaterDrunk() {
        glassesToday += 1
        saveTodayState()
    }

    /// 通知上点了「稍后」：隔 15 分钟再提
    func snoozeWater(minutes: Int = 15) {
        lastWaterReminder = Date().addingTimeInterval(TimeInterval(-max(Defaults[.careWaterInterval] - minutes, 0) * 60))
    }

    /// 自测：当成到点了，立刻发某一种
    func debugFire(_ kind: String) {
        loadTodayState()
        switch kind {
        case "water": fireWater()
        case "sedentary": fireSedentary()
        case "sleep": fireSleep()
        case "offworkSoon": fireOffWork(soon: true)
        default: fireOffWork(soon: false)
        }
    }

    // MARK: 每次检查

    private func evaluate() {
        rolloverDayIfNeeded()
        let now = Date()
        let minute = IslandDoNotDisturb.minutesSinceMidnight(now)

        if Defaults[.careWaterEnabled] {
            let interval = TimeInterval(Defaults[.careWaterInterval]) * 60
            let inWindow = IslandDoNotDisturb.isContained(minute, start: Defaults[.careWaterStart], end: Defaults[.careWaterEnd])
            let due = lastWaterReminder.map { now.timeIntervalSince($0) >= interval } ?? true
            if inWindow, due {
                lastWaterReminder = now
                fireWater()
            }
        }

        if Defaults[.careSedentaryEnabled] {
            let idle = HIDIdle.seconds
            if idle >= Self.awayAfter {
                // 人离开了：这一段坐着结束，回来重新计时
                sittingSince = nil
                awaitingBreak = false
            } else if sittingSince == nil {
                sittingSince = now
            } else if !awaitingBreak,
                      now.timeIntervalSince(sittingSince ?? now) >= TimeInterval(Defaults[.careSedentaryMinutes]) * 60 {
                awaitingBreak = true
                fireSedentary()
            }
        }

        // 入睡、下班按「刚到点」发：过点超过一小时才启动 app 的不补发（不然每天晚上开机
        // 都会被提醒「下班」）。提醒过的记在偏好里，同一天重启 app 也不再发
        if Defaults[.careSleepEnabled], Self.isRecentlyReached(minute, at: Defaults[.careSleepTime]) {
            fireOnceToday("sleep") { fireSleep() }
        }

        if Defaults[.careOffWorkEnabled] {
            let offWork = Defaults[.careOffWorkTime]
            if Self.isRecentlyReached(minute, at: max(offWork - 30, 0), until: offWork) {
                fireOnceToday("offworkSoon") { fireOffWork(soon: true) }
            }
            if Self.isRecentlyReached(minute, at: offWork) {
                fireOnceToday("offwork") { fireOffWork(soon: false) }
            }
        }
    }

    /// `target` 这一刻在最近一小时内到过（且还没过 `until`）
    private static func isRecentlyReached(_ minute: Int, at target: Int, until: Int? = nil) -> Bool {
        let since = minute - target
        return (0...60).contains(since) && (until.map { minute < $0 } ?? true)
    }

    /// 当天只发一次。通知中心没收下（免打扰期间被拦了、总开关关着）就不算发过，
    /// 下一个 tick 再试——不然开着免打扰的时候入睡提醒每天都被吞掉
    private func fireOnceToday(_ kind: String, _ fire: () -> Bool) {
        guard !firedToday.contains(kind) else { return }
        guard fire() else { return }
        firedToday.insert(kind)
        saveFiredToday()
    }

    /// 系统睡醒：这一段坐着结束，回来重新计时
    private func noteSystemWoke() {
        sittingSince = nil
        awaitingBreak = false
    }

    // MARK: 各条通知

    private func fireWater() {
        let ordinal = glassesToday + 1
        let goal = max(1, Defaults[.careWaterGoal])
        let body: String
        if glassesToday < goal {
            body = "今天目标 \(goal) 杯，已喝 \(glassesToday) 杯"
        } else if glassesToday == goal {
            body = "今天已达成目标 \(goal) 杯"
        } else {
            body = "今天已喝 \(glassesToday) 杯，超过目标 \(goal) 杯了"
        }
        IslandNotificationCenter.shared.post(IslandNotification(
            category: .care,
            title: ordinal == 1 ? "喝杯水吧，开始今天的第一杯" : "该喝水了，今天是第 \(ordinal) 杯",
            body: body,
            symbolName: "drop",
            duration: Defaults[.islandNotificationDuration],
            repeatInterval: 10 * 60,
            repeatCount: 2,
            actions: [
                IslandNotification.Action(id: "drink", title: "喝了一杯") {
                    CareReminderScheduler.shared.noteWaterDrunk()
                },
                IslandNotification.Action(id: "later", title: "稍后") {
                    CareReminderScheduler.shared.snoozeWater()
                },
            ]
        ))
    }

    private func fireSedentary() {
        let minutes = Defaults[.careSedentaryMinutes]
        IslandNotificationCenter.shared.post(IslandNotification(
            category: .care,
            title: "已经坐了 \(minutes) 分钟，起来活动一下",
            body: "接杯水、看看远处，走两分钟就够",
            duration: Defaults[.islandNotificationDuration],
            repeatInterval: 15 * 60,
            repeatCount: 2,
            actions: [
                IslandNotification.Action(id: "stretch", title: "去活动一下") {
                    // 真的离开了才会重新开始计时（见 evaluate），这里只收通知
                },
            ]
        ))
    }

    @discardableResult
    private func fireSleep() -> Bool {
        IslandNotificationCenter.shared.post(IslandNotification(
            category: .care,
            title: "到点了，准备睡觉",
            body: "定的是 \(Self.clockText(Defaults[.careSleepTime]))，明天才有精神",
            symbolName: "moon.zzz",
            duration: Defaults[.islandNotificationDuration],
            repeatInterval: 15 * 60,
            repeatCount: 3
        ))
    }

    @discardableResult
    private func fireOffWork(soon: Bool) -> Bool {
        let time = Self.clockText(Defaults[.careOffWorkTime])
        return IslandNotificationCenter.shared.post(IslandNotification(
            category: .care,
            title: soon ? "再有半小时就下班了" : "\(time) 了，下班",
            body: soon ? "手头的活可以收收尾了" : "记得站起来走走，别坐太晚",
            symbolName: soon ? "bag" : "figure.walk",
            duration: Defaults[.islandNotificationDuration],
            repeatInterval: soon ? nil : 15 * 60,
            repeatCount: soon ? 0 : 2
        ))
    }

    // MARK: 当天的状态

    private func rolloverDayIfNeeded() {
        let today = Self.dayFormatter.string(from: Date())
        guard today != firedDay else { return }
        firedDay = today
        firedToday = []
        glassesToday = 0
        lastWaterReminder = nil
        UserDefaults.standard.set("\(today) 0", forKey: Self.waterLogKey)
        saveFiredToday()
    }

    private func saveFiredToday() {
        UserDefaults.standard.set(firedDay + " " + firedToday.sorted().joined(separator: ","), forKey: Self.firedLogKey)
    }

    /// 启动时把今天的状态接上：喝了几杯、哪些到点的提醒已经发过（只在同一天内有效）
    private func loadTodayState() {
        let today = Self.dayFormatter.string(from: Date())
        let water = (UserDefaults.standard.string(forKey: Self.waterLogKey) ?? "").split(separator: " ")
        if water.count == 2, String(water[0]) == today, let count = Int(water[1]) {
            glassesToday = count
            // 刚启动不立刻提：从现在开始计时
            lastWaterReminder = Date()
        } else {
            glassesToday = 0
        }
        let fired = (UserDefaults.standard.string(forKey: Self.firedLogKey) ?? "").split(separator: " ", maxSplits: 1)
        if fired.count == 2, String(fired[0]) == today {
            firedToday = Set(fired[1].split(separator: ",").map(String.init))
        } else {
            firedToday = []
        }
        firedDay = today
    }

    private func saveTodayState() {
        let today = Self.dayFormatter.string(from: Date())
        UserDefaults.standard.set("\(today) \(glassesToday)", forKey: Self.waterLogKey)
    }

    private static func clockText(_ minutes: Int) -> String {
        String(format: "%d:%02d", minutes / 60, minutes % 60)
    }
}
