import Combine
import Defaults
import Foundation

// 灵动岛统一通知的偏好键
extension Defaults.Keys {
    /// 总开关
    static let islandNotificationsEnabled = Key<Bool>("islandNotificationsEnabled", default: true)
    /// 默认呈现方式
    static let islandNotificationPresentation = Key<IslandNotification.Presentation>(
        "islandNotificationPresentation", default: .capsule)
    /// 默认停留秒数
    static let islandNotificationDuration = Key<Double>("islandNotificationDuration", default: 6)
    /// 系统提示音的名字，空字符串是不出声
    static let islandNotificationSound = Key<String>("islandNotificationSound", default: "Glass")
    static let islandNotificationVolume = Key<Double>("islandNotificationVolume", default: 0.6)

    /// 免打扰：手动开关、每日时段（当天的分钟数；起止跨过午夜也能表达）
    static let islandDoNotDisturbManual = Key<Bool>("islandDoNotDisturbManual", default: false)
    static let islandDoNotDisturbScheduleEnabled = Key<Bool>("islandDoNotDisturbScheduleEnabled", default: false)
    static let islandDoNotDisturbStart = Key<Int>("islandDoNotDisturbStart", default: 22 * 60)
    static let islandDoNotDisturbEnd = Key<Int>("islandDoNotDisturbEnd", default: 8 * 60)
    /// 免打扰连计时器、闹钟也一起憋掉（默认不：那种提醒憋掉就没了）
    static let islandDoNotDisturbIncludesTimers = Key<Bool>("islandDoNotDisturbIncludesTimers", default: false)
}

/// 灵动岛通知的免打扰：手动开关、每日时段、会中免打扰（点了「加入会议」后的会中时段）；
/// 锁屏时不弹（锁屏有自己的小组件）。计时与闹钟默认照常打断
@MainActor
final class IslandDoNotDisturb: ObservableObject {
    static let shared = IslandDoNotDisturb()

    // Defaults 的 @Default 包装只该用在 View 里；放在 ObservableObject 里它不会发变更通知。
    // 这里直接读写 Defaults，界面上要绑定的地方各用各的 @Default
    var isManual: Bool {
        get { Defaults[.islandDoNotDisturbManual] }
        set { Defaults[.islandDoNotDisturbManual] = newValue }
    }
    var isScheduled: Bool {
        get { Defaults[.islandDoNotDisturbScheduleEnabled] }
        set { Defaults[.islandDoNotDisturbScheduleEnabled] = newValue }
    }
    var scheduleStart: Int {
        get { Defaults[.islandDoNotDisturbStart] }
        set { Defaults[.islandDoNotDisturbStart] = newValue }
    }
    var scheduleEnd: Int {
        get { Defaults[.islandDoNotDisturbEnd] }
        set { Defaults[.islandDoNotDisturbEnd] = newValue }
    }
    var includesTimers: Bool {
        get { Defaults[.islandDoNotDisturbIncludesTimers] }
        set { Defaults[.islandDoNotDisturbIncludesTimers] = newValue }
    }

    /// 此刻在每日时段里
    @Published private(set) var inSchedule = false
    /// 此刻在会中免打扰里（界面用；真正的判断用 `isMeetingQuietActive` 现算）
    @Published private(set) var inMeetingQuiet = false

    private var clock: AnyCancellable?
    private var cancellables = Set<AnyCancellable>()

    private init() {}

    /// 引擎起来时调：每半分钟对一次表，设置改了立刻刷新
    func start() {
        guard clock == nil else { return }
        clock = Timer.publish(every: 30, on: .main, in: .common).autoconnect()
            .sink { [weak self] _ in self?.refresh() }
        Publishers.MergeMany(
            Defaults.publisher(.islandDoNotDisturbScheduleEnabled, options: []).map { _ in () }.eraseToAnyPublisher(),
            Defaults.publisher(.islandDoNotDisturbStart, options: []).map { _ in () }.eraseToAnyPublisher(),
            Defaults.publisher(.islandDoNotDisturbEnd, options: []).map { _ in () }.eraseToAnyPublisher(),
            Defaults.publisher(.islandMeetingQuietEnabled, options: []).map { _ in () }.eraseToAnyPublisher(),
            Defaults.publisher(.islandMeetingQuietUntil, options: []).map { _ in () }.eraseToAnyPublisher(),
            Defaults.publisher(.islandMeetingQuietSuspended, options: []).map { _ in () }.eraseToAnyPublisher(),
            Defaults.publisher(.islandMeetingQuietEventID, options: []).map { _ in () }.eraseToAnyPublisher()
        )
        .receive(on: RunLoop.main)
        .sink { [weak self] _ in self?.refresh() }
        .store(in: &cancellables)
        refresh()
    }

    func stop() {
        clock = nil
        cancellables.removeAll()
    }

    func refresh() {
        let now = Self.minutesSinceMidnight(Date())
        inSchedule = isScheduled && Self.isContained(now, start: scheduleStart, end: scheduleEnd)
        inMeetingQuiet = isMeetingQuietActive
    }

    /// 会中免打扰此刻生效着没有：点了「加入会议」后到会议结束；卡片里临时关闭时不算
    var isMeetingQuietActive: Bool {
        guard Defaults[.islandCalendarCountdownEnabled], Defaults[.islandMeetingQuietEnabled] else { return false }
        return !Defaults[.islandMeetingQuietEventID].isEmpty
            && Defaults[.islandMeetingQuietUntil] > Date().timeIntervalSince1970
            && !Defaults[.islandMeetingQuietSuspended]
    }

    /// 手动开着，或在每日时段 / 会中免打扰里
    var isActive: Bool {
        isManual || inSchedule || isMeetingQuietActive
    }

    /// 这条通知此刻该不该被拦下
    func suppresses(_ notification: IslandNotification) -> Bool {
        guard isActive else { return false }
        if notification.breaksThroughDoNotDisturb { return false }
        if notification.category == .timer, !includesTimers { return false }
        return true
    }

    static func minutesSinceMidnight(_ date: Date) -> Int {
        let components = Calendar.current.dateComponents([.hour, .minute], from: date)
        return (components.hour ?? 0) * 60 + (components.minute ?? 0)
    }

    /// 起止跨过午夜（比如 22:00–8:00）也成立；起止相同算全天
    static func isContained(_ minute: Int, start: Int, end: Int) -> Bool {
        if start == end { return true }
        if start < end { return start..<end ~= minute }
        return minute >= start || minute < end
    }
}
