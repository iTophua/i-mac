import AppKit
import Combine
import Defaults
import EventKit
import Foundation
import SwiftUI

// 日程与提醒的偏好键（键名一律不带点，见需求文档 §3.8.14）
extension Defaults.Keys {
    /// 日程倒计时：开会前在收起态两侧倒计时，带视频会议链接的日程可一键加入
    static let islandCalendarCountdownEnabled = Key<Bool>("islandCalendarCountdownEnabled", default: true)
    /// 只为带有视频会议链接的日程倒计时
    static let islandCalendarLinkOnly = Key<Bool>("islandCalendarLinkOnly", default: false)
    /// 提前多少分钟开始倒计时
    static let islandCalendarLeadMinutes = Key<Int>("islandCalendarLeadMinutes", default: 15)
    /// 开会前 1 分钟自动弹出日程卡片
    static let islandCalendarAutoCard = Key<Bool>("islandCalendarAutoCard", default: true)
    /// 会中免打扰：点了「加入会议」后到会议结束，暂停实时提醒
    static let islandMeetingQuietEnabled = Key<Bool>("islandMeetingQuietEnabled", default: true)
    /// 提醒事项到期：系统「提醒事项」里带时间的项目，到期时弹通知（完成 / 推迟 10 分钟）
    static let islandReminderDueEnabled = Key<Bool>("islandReminderDueEnabled", default: true)

    /// 会中免打扰的截止时刻（timeIntervalSince1970）、对应的日程标识、是否被临时关闭
    static let islandMeetingQuietUntil = Key<Double>("islandMeetingQuietUntil", default: 0)
    static let islandMeetingQuietEventID = Key<String>("islandMeetingQuietEventID", default: "")
    static let islandMeetingQuietSuspended = Key<Bool>("islandMeetingQuietSuspended", default: false)
}

/// 日程倒计时 / 会议进行中在翅膀上的阶段
enum IslandSchedulePhase: Equatable {
    case countdown
    case meeting
}

/// 收起态两侧要显示的日程内容（由 `IslandScheduleMonitor` 交给 `IslandWings`）
struct IslandScheduleWing: Equatable {
    let eventID: String
    let phase: IslandSchedulePhase
    let title: String
    let symbolName: String
    let tint: Color
    /// 右侧那一格（倒计时 m:ss / 会议结束的钟点）
    let trailingText: String
    /// 悬停时两边显示的那一行
    let detail: String
    /// 右侧会变的数字按这个垫宽
    let reserveText: String
}

// MARK: - 纯规则（可自测）

/// 日程倒计时 / 会议免打扰 / 提醒事项到期的判断规则。不碰 EventKit、不碰定时器，
/// 输入事件列表和时间就能算出该显示什么（`debugSelfTest` 直接喂假事件验）
enum IslandSchedulePlanner {
    struct Context {
        var countdownEnabled: Bool
        var linkOnly: Bool
        var leadMinutes: Int
        var autoCard: Bool
        var meetingQuietEnabled: Bool
        var reminderDueEnabled: Bool
        var quietUntil: Date
        var quietEventID: String
        var quietSuspended: Bool
    }

    /// 这一段会议免打扰 / 会议进行中还在不在（不管有没有被临时关闭：被临时关闭时两侧仍显示会议）
    static func isMeetingSessionActive(_ context: Context, now: Date) -> Bool {
        context.countdownEnabled && context.meetingQuietEnabled
            && !context.quietEventID.isEmpty && context.quietUntil > now
    }

    /// 算不算「日程倒计时」该管的一条：普通日程、不是全天、没拒绝
    static func isScheduleEvent(_ event: EventModel, linkOnly: Bool) -> Bool {
        guard event.type.isEvent, !event.isAllDay else { return false }
        if event.attendance == .declined { return false }
        if linkOnly, event.conferenceURL == nil { return false }
        return true
    }

    /// 算不算「到期要提醒」的提醒事项：未完成、带具体时间
    static func isDueReminder(_ event: EventModel) -> Bool {
        guard !event.isAllDay, case .reminder(let completed) = event.type, !completed else { return false }
        return true
    }

    /// 收起态两侧显示什么：会议免打扰优先，其次开会前的倒计时窗口；都不沾是 nil
    static func wing(events: [EventModel], now: Date, context: Context) -> IslandScheduleWing? {
        if isMeetingSessionActive(context, now: now) {
            let event = events.first { $0.id == context.quietEventID }
            let rawTitle = event?.title.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            let title = rawTitle.isEmpty ? "会议进行中" : rawTitle
            let tint = event.map { Color(nsColor: $0.calendar.color).ensureMinimumBrightness(factor: 0.7) }
                ?? Color(red: 0.52, green: 0.78, blue: 1.0)
            let status = context.quietSuspended ? "会中免打扰已临时关闭" : "会中免打扰：实时提醒已暂停"
            let detail = rawTitle.isEmpty ? "\(status) · 会后自动恢复" : "\(rawTitle) · \(status) · 会后自动恢复"
            return IslandScheduleWing(
                eventID: context.quietEventID,
                phase: .meeting,
                title: title,
                symbolName: event?.conferenceURL != nil ? "video.fill" : "video",
                tint: tint,
                trailingText: clock(context.quietUntil),
                detail: detail,
                reserveText: "88:88"
            )
        }
        guard context.countdownEnabled else { return nil }
        let lead = TimeInterval(max(1, context.leadMinutes) * 60)
        let next = events
            .filter {
                isScheduleEvent($0, linkOnly: context.linkOnly)
                    && $0.start > now
                    && $0.start.timeIntervalSince(now) <= lead
            }
            .min { $0.start < $1.start }
        guard let event = next else { return nil }
        let rawTitle = event.title.trimmingCharacters(in: .whitespacesAndNewlines)
        let remaining = event.start.timeIntervalSince(now)
        let minutes = max(1, Int((remaining / 60).rounded(.up)))
        var parts = ["\(clock(event.start)) 开始", "还有 \(IslandWingFormat.remaining(minutes: minutes))"]
        if let location = event.location?.trimmingCharacters(in: .whitespacesAndNewlines), !location.isEmpty {
            parts.append(location)
        }
        if event.conferenceURL != nil { parts.append("可一键加入") }
        return IslandScheduleWing(
            eventID: event.id,
            phase: .countdown,
            title: rawTitle.isEmpty ? "未命名日程" : rawTitle,
            symbolName: event.conferenceURL != nil ? "video.fill" : "calendar",
            tint: Color(nsColor: event.calendar.color).ensureMinimumBrightness(factor: 0.7),
            trailingText: IslandLiveActivityFormat.countdown(remaining),
            detail: parts.joined(separator: " · "),
            reserveText: lead >= 10 * 3600 ? "888:88:88" : (lead >= 3600 ? "8:88:88" : "88:88")
        )
    }

    /// 开会前 1 分钟该弹卡片的那条日程（没有就是 nil）
    static func cardEvent(events: [EventModel], now: Date, linkOnly: Bool) -> EventModel? {
        events
            .filter {
                isScheduleEvent($0, linkOnly: linkOnly)
                    && $0.start > now
                    && $0.start.timeIntervalSince(now) <= 60
            }
            .min { $0.start < $1.start }
    }

    /// 到点了该弹「完成 / 推迟」通知的提醒事项（含过点 1 小时内，超过就不补发了）
    static func dueReminders(events: [EventModel], now: Date, within: TimeInterval = 3600) -> [EventModel] {
        events
            .filter {
                isDueReminder($0)
                    && $0.start <= now
                    && now.timeIntervalSince($0.start) <= within
            }
            .sorted { $0.start < $1.start }
    }

    /// 一条日程 / 提醒在这次到期里的键（同一标识改了到期时间算新的一次）
    static func firingKey(for event: EventModel) -> String {
        "\(event.id)#\(Int(event.start.timeIntervalSince1970))"
    }

    static func clock(_ date: Date) -> String {
        IslandWingFormat.clock(date)
    }
}

// MARK: - 中心

/// 日程与提醒的总管（对标 NookX 的日程倒计时 / 会中免打扰 / 提醒事项到期）：
/// - 开会前若干分钟在收起态两侧倒计时（只带会议链接的可选），到 T-1 分钟弹日程卡片（加入会议 / 知道了）；
/// - 点了加入会议 → 到会议结束前「会中免打扰」，期间统一通知里非计时的提醒一律拦下，卡片里可临时关闭 / 重新打开；
/// - 系统「提醒事项」里带时间的项目到期时弹卡片，完成 / 推迟 10 分钟都写回系统。
/// 跟着灵动岛模块启停；定时器每秒看一次（不联网，只在有授权时读 EventKit）
@MainActor
final class IslandScheduleMonitor: ObservableObject {
    static let shared = IslandScheduleMonitor()

    /// 收起态两侧此刻该显示的东西（`IslandWings` 订阅它）
    @Published private(set) var wing: IslandScheduleWing?
    /// 会中免打扰此刻生效着没有（被临时关闭时是 false）
    @Published private(set) var isQuietActive = false

    /// 提醒事项到期通知记过的键（裸键，当天有效；重启不重复通知）
    nonisolated static let reminderNotifiedKey = "islandReminderDueNotified"
    private static let dayFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.dateFormat = "yyyy-MM-dd"
        formatter.locale = Locale(identifier: "en_US_POSIX")
        return formatter
    }()

    private var timer: Timer?
    private var cancellables = Set<AnyCancellable>()
    private var isRunning = false
    private var events: [EventModel] = []
    private var lastFetch = Date.distantPast
    private var isFetching = false
    private var pendingForceRefresh = false
    /// 每次起停 / 重取加一：停掉时还在飞的取数任务回来发现代数变了就不写状态
    private var fetchGeneration = 0
    private var fetchTask: Task<Void, Never>?
    private var firedCardKeys: Set<String> = []
    private var notifiedReminderKeys: Set<String> = []
    private var notifiedDay = ""
    private var notifiedDayStart: Date?
    /// 这次会议免打扰的卡片贴的是哪一张（通知 id：active / suspended 两张不同）：
    /// 重启后要在第一轮取完日程把「临时关闭 / 重新打开」补回来，替换失败时清掉好下一拍再试
    private var presentedQuietCardID: String?

    private init() {}

    // MARK: 起停

    /// 引擎起来时调（灵动岛模块 activate）
    func start() {
        guard !isRunning else { return }
        isRunning = true
        fetchGeneration &+= 1
        presentedQuietCardID = nil
        loadReminderNotified()
        let settings = Publishers.MergeMany(
            Defaults.publisher(.islandCalendarCountdownEnabled, options: []).map { _ in () }.eraseToAnyPublisher(),
            Defaults.publisher(.islandCalendarLinkOnly, options: []).map { _ in () }.eraseToAnyPublisher(),
            Defaults.publisher(.islandCalendarLeadMinutes, options: []).map { _ in () }.eraseToAnyPublisher(),
            Defaults.publisher(.islandCalendarAutoCard, options: []).map { _ in () }.eraseToAnyPublisher(),
            Defaults.publisher(.islandMeetingQuietEnabled, options: []).map { _ in () }.eraseToAnyPublisher(),
            Defaults.publisher(.islandReminderDueEnabled, options: []).map { _ in () }.eraseToAnyPublisher()
        )
        .receive(on: RunLoop.main)
        .sink { [weak self] _ in self?.handleSettingsChange() }
        .store(in: &cancellables)

        // 事件库变了（别的 app 加了日程、授权下来了、换了自己的日历）：上游的 CalendarManager 会发变更，跟着重取
        CalendarManager.shared.objectWillChange
            .debounce(for: .seconds(0.8), scheduler: RunLoop.main)
            .sink { [weak self] _ in self?.requestRefresh() }
            .store(in: &cancellables)
        NSWorkspace.shared.notificationCenter
            .publisher(for: NSWorkspace.didWakeNotification)
            .receive(on: RunLoop.main)
            .sink { [weak self] _ in self?.requestRefresh() }
            .store(in: &cancellables)
        // 从系统设置授权回来 / 前台回来：不弹窗地重读一次授权状态（有变化才重载日历列表），再接着刷新
        NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)
            .receive(on: RunLoop.main)
            .sink { [weak self] _ in
                Task { @MainActor [weak self] in
                    await CalendarManager.shared.refreshAuthorizationIfChanged()
                    self?.requestRefresh()
                }
            }
            .store(in: &cancellables)

        let timer = Timer(timeInterval: 1, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.tick() }
        }
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
        refreshQuietState()
        requestRefresh()
        evaluate()
    }

    /// 灵动岛关掉 / 拆窗口时调
    func stop() {
        isRunning = false
        fetchGeneration &+= 1
        fetchTask?.cancel()
        fetchTask = nil
        timer?.invalidate()
        timer = nil
        cancellables.removeAll()
        clearMeetingQuiet()
        if wing != nil { wing = nil }
        if isQuietActive { isQuietActive = false }
        events = []
        lastFetch = .distantPast
        isFetching = false
        pendingForceRefresh = false
        presentedQuietCardID = nil
    }

    // MARK: 每次有变化

    private func handleSettingsChange() {
        guard isRunning else { return }
        let countdown = Defaults[.islandCalendarCountdownEnabled]
        if !countdown || !Defaults[.islandMeetingQuietEnabled] {
            clearMeetingQuiet()
        }
        if !countdown, wing != nil {
            wing = nil
        }
        requestRefresh()
        evaluate()
    }

    private func requestRefresh() {
        guard isRunning else { return }
        lastFetch = .distantPast
        fetchEventsIfNeeded(force: true)
    }

    private func tick() {
        guard isRunning else { return }
        fetchEventsIfNeeded()
        evaluate()
    }

    private func fetchEventsIfNeeded(force: Bool = false) {
        let now = Date()
        if !force, now.timeIntervalSince(lastFetch) < 60 { return }
        if isFetching {
            if force { pendingForceRefresh = true }
            return
        }
        let manager = CalendarManager.shared
        let needsCalendar = Defaults[.islandCalendarCountdownEnabled]
        let needsReminders = Defaults[.islandReminderDueEnabled]
        // 授权看 EKEventStore 的现况，不看 CalendarManager 那两个 @Published（启动后要等刷新才有值）
        let calendarAuthorized = CalendarAccess.canRead(EKEventStore.authorizationStatus(for: .event))
        let reminderAuthorized = CalendarAccess.canRead(EKEventStore.authorizationStatus(for: .reminder))
        guard (needsCalendar && calendarAuthorized) || (needsReminders && reminderAuthorized) else {
            if !events.isEmpty { events = [] }
            lastFetch = now
            evaluate(now: now)
            return
        }
        isFetching = true
        let leadMinutes = max(1, Defaults[.islandCalendarLeadMinutes])
        // 往回取 8 小时：正在开的会（加入会议后要显示它）、过点 1 小时内的提醒都在里面
        let start = now.addingTimeInterval(-8 * 3600)
        let end = now.addingTimeInterval(TimeInterval(max(leadMinutes, 60) * 60 + 3600))
        let generation = fetchGeneration
        fetchTask = Task { @MainActor [weak self] in
            let fetched = await manager.eventsInRange(from: start, to: end)
            guard let self, self.isRunning, self.fetchGeneration == generation else { return }
            self.fetchTask = nil
            self.isFetching = false
            self.events = fetched
            self.lastFetch = Date()
            self.evaluate()
            if self.pendingForceRefresh {
                self.pendingForceRefresh = false
                self.fetchEventsIfNeeded(force: true)
            }
        }
    }

    private func context() -> IslandSchedulePlanner.Context {
        IslandSchedulePlanner.Context(
            countdownEnabled: Defaults[.islandCalendarCountdownEnabled],
            linkOnly: Defaults[.islandCalendarLinkOnly],
            leadMinutes: Defaults[.islandCalendarLeadMinutes],
            autoCard: Defaults[.islandCalendarAutoCard],
            meetingQuietEnabled: Defaults[.islandMeetingQuietEnabled],
            reminderDueEnabled: Defaults[.islandReminderDueEnabled],
            quietUntil: Date(timeIntervalSince1970: Defaults[.islandMeetingQuietUntil]),
            quietEventID: Defaults[.islandMeetingQuietEventID],
            quietSuspended: Defaults[.islandMeetingQuietSuspended]
        )
    }

    private func evaluate(now: Date = Date()) {
        guard isRunning else { return }
        rolloverDayIfNeeded(now: now)
        let current = context()
        let sessionActive = IslandSchedulePlanner.isMeetingSessionActive(current, now: now)
        if !sessionActive, hasMeetingQuietState {
            clearMeetingQuiet()
        }
        refreshQuietState()

        let newWing = IslandSchedulePlanner.wing(events: events, now: now, context: current)
        if newWing != wing { wing = newWing }

        // 重启时会议免打扰还在：等第一轮日程取回来再把「临时关闭 / 重新打开」那张卡片补回来
        //（没取完就用真的日程名；取不到才拿占位；取数失败 / 没授权也会把 lastFetch 设上，不会卡着不补）
        if sessionActive, lastFetch != .distantPast,
           presentedQuietCardID != quietCardID(eventID: current.quietEventID, suspended: current.quietSuspended),
           let event = quietCardEvent(for: current.quietEventID) {
            _ = presentQuietCard(event: event, suspended: current.quietSuspended)
        }

        // 开会前 1 分钟自动弹一次日程卡片（同一条日程只弹一次；通知中心没收下下一拍再试）
        if current.countdownEnabled, current.autoCard,
           let event = IslandSchedulePlanner.cardEvent(events: events, now: now, linkOnly: current.linkOnly) {
            let key = IslandSchedulePlanner.firingKey(for: event)
            if !firedCardKeys.contains(key), presentScheduleCard(event) {
                firedCardKeys.insert(key)
            }
        }

        // 提醒事项到点弹卡片（通知中心没收下就下一拍再试；过点 1 小时以上不补）
        if current.reminderDueEnabled {
            for reminder in IslandSchedulePlanner.dueReminders(events: events, now: now) {
                let key = IslandSchedulePlanner.firingKey(for: reminder)
                guard !notifiedReminderKeys.contains(key) else { continue }
                if presentReminderDue(reminder) {
                    notifiedReminderKeys.insert(key)
                    saveReminderNotified()
                }
            }
        }
    }

    private var hasMeetingQuietState: Bool {
        Defaults[.islandMeetingQuietUntil] != 0
            || !Defaults[.islandMeetingQuietEventID].isEmpty
            || Defaults[.islandMeetingQuietSuspended]
    }

    private func refreshQuietState() {
        let active = Defaults[.islandCalendarCountdownEnabled]
            && Defaults[.islandMeetingQuietEnabled]
            && !Defaults[.islandMeetingQuietEventID].isEmpty
            && Defaults[.islandMeetingQuietUntil] > Date().timeIntervalSince1970
            && !Defaults[.islandMeetingQuietSuspended]
        if active != isQuietActive { isQuietActive = active }
    }

    // MARK: 日程卡片

    @discardableResult
    private func presentScheduleCard(_ event: EventModel) -> Bool {
        let rawTitle = event.title.trimmingCharacters(in: .whitespacesAndNewlines)
        var bodyParts = ["\(IslandSchedulePlanner.clock(event.start)) 开始"]
        if let location = event.location?.trimmingCharacters(in: .whitespacesAndNewlines), !location.isEmpty {
            bodyParts.append(location)
        }
        if event.conferenceURL != nil { bodyParts.append("可一键加入") }
        var actions: [IslandNotification.Action] = []
        if let url = event.conferenceURL {
            actions.append(IslandNotification.Action(id: "join", title: "加入会议") { [weak self] in
                self?.join(event, url: url)
            })
        }
        actions.append(IslandNotification.Action(id: "ok", title: "知道了") {})
        let notification = IslandNotification(
            id: "schedule-card-\(IslandSchedulePlanner.firingKey(for: event))",
            category: .schedule,
            title: rawTitle.isEmpty ? "未命名日程" : rawTitle,
            body: bodyParts.joined(separator: " · "),
            symbolName: event.conferenceURL != nil ? "video.fill" : "calendar",
            presentation: .card,
            duration: max(8, Defaults[.islandNotificationDuration]),
            actions: actions
        )
        return IslandNotificationCenter.shared.post(notification)
    }

    // MARK: 会中免打扰

    /// 卡片上点了「加入会议」：打开链接，开会议免打扰到会议结束
    private func join(_ event: EventModel, url: URL) {
        NSWorkspace.shared.open(url)
        guard Defaults[.islandCalendarCountdownEnabled], Defaults[.islandMeetingQuietEnabled] else { return }
        let now = Date()
        let end = max(event.end, now.addingTimeInterval(60))
        Defaults[.islandMeetingQuietUntil] = end.timeIntervalSince1970
        Defaults[.islandMeetingQuietEventID] = event.id
        Defaults[.islandMeetingQuietSuspended] = false
        IslandDoNotDisturb.shared.refresh()
        refreshQuietState()
        presentQuietCard(event: event, suspended: false)
        evaluate()
    }

    private func quietCardID(eventID: String, suspended: Bool) -> String {
        "meeting-quiet-\(suspended ? "suspended" : "active")-\(eventID)"
    }

    /// 会议期间那张卡片：可临时关闭 / 重新打开；开完会由 `clearMeetingQuiet` 收走
    @discardableResult
    private func presentQuietCard(event: EventModel, suspended: Bool) -> Bool {
        let id = quietCardID(eventID: event.id, suspended: suspended)
        let action: IslandNotification.Action = suspended
            ? IslandNotification.Action(id: "resume", title: "重新打开") { [weak self] in
                Defaults[.islandMeetingQuietSuspended] = false
                IslandDoNotDisturb.shared.refresh()
                self?.refreshQuietState()
                self?.presentQuietCard(event: event, suspended: false)
                self?.evaluate()
            }
            : IslandNotification.Action(id: "suspend", title: "临时关闭") { [weak self] in
                Defaults[.islandMeetingQuietSuspended] = true
                IslandDoNotDisturb.shared.refresh()
                self?.refreshQuietState()
                self?.presentQuietCard(event: event, suspended: true)
                self?.evaluate()
            }
        let rawTitle = event.title.trimmingCharacters(in: .whitespacesAndNewlines)
        let notification = IslandNotification(
            id: id,
            category: .schedule,
            title: suspended ? "会中免打扰已临时关闭" : "会中免打扰：实时提醒已暂停",
            body: "\(rawTitle.isEmpty ? "会议进行中" : rawTitle) · 会后自动恢复",
            symbolName: suspended ? "bell" : "moon.fill",
            presentation: .card,
            duration: 0,
            sound: IslandNotification.Sound.none,
            breaksThroughDoNotDisturb: true,
            actions: [action]
        )
        let posted = IslandNotificationCenter.shared.post(notification)
        // 替换（临时关闭 / 重新打开）时旧的那张会被通知中心收走；新卡片没贴成也记成 nil，下一拍再试
        presentedQuietCardID = posted ? id : nil
        return posted
    }

    /// 会议免打扰卡片要的那条日程：还在已取到的列表里就用真的，取不到（重启后还没取回来 / 日程被删）造一条占位的
    private func quietCardEvent(for eventID: String) -> EventModel? {
        if let event = events.first(where: { $0.id == eventID }) { return event }
        let now = Date()
        let end = Date(timeIntervalSince1970: Defaults[.islandMeetingQuietUntil])
        guard end > now else { return nil }
        let placeholder = CalendarModel(
            accountName: "", id: "meeting-quiet", title: "", color: .systemBlue,
            isSubscribed: false, isReminder: false
        )
        return EventModel(
            id: eventID, start: now, end: end, title: "会议进行中", location: nil, notes: nil,
            url: nil, isAllDay: false, type: .event(.accepted), calendar: placeholder,
            participants: [], timeZone: nil, hasRecurrenceRules: false, priority: nil, conferenceURL: nil
        )
    }

    private func clearMeetingQuiet() {
        let eventID = Defaults[.islandMeetingQuietEventID]
        if !eventID.isEmpty {
            IslandNotificationCenter.shared.dismiss(id: quietCardID(eventID: eventID, suspended: false))
            IslandNotificationCenter.shared.dismiss(id: quietCardID(eventID: eventID, suspended: true))
        }
        if Defaults[.islandMeetingQuietUntil] != 0 { Defaults[.islandMeetingQuietUntil] = 0 }
        if !eventID.isEmpty { Defaults[.islandMeetingQuietEventID] = "" }
        if Defaults[.islandMeetingQuietSuspended] { Defaults[.islandMeetingQuietSuspended] = false }
        IslandDoNotDisturb.shared.refresh()
        if isQuietActive { isQuietActive = false }
        presentedQuietCardID = nil
    }

    // MARK: 提醒事项到期

    @discardableResult
    private func presentReminderDue(_ reminder: EventModel) -> Bool {
        let rawTitle = reminder.title.trimmingCharacters(in: .whitespacesAndNewlines)
        var bodyParts = ["到期了", IslandSchedulePlanner.clock(reminder.start)]
        let listName = reminder.calendar.title.trimmingCharacters(in: .whitespacesAndNewlines)
        if !listName.isEmpty { bodyParts.append(listName) }
        let notification = IslandNotification(
            id: "reminder-due-\(IslandSchedulePlanner.firingKey(for: reminder))",
            category: .reminder,
            title: rawTitle.isEmpty ? "未命名提醒" : rawTitle,
            body: bodyParts.joined(separator: " · "),
            symbolName: "checklist",
            presentation: .card,
            duration: max(10, Defaults[.islandNotificationDuration]),
            // 「完成」有副作用（写回提醒事项）：点卡片本体只收起，别一点就帮人勾了
            autoPromotesFirstAction: false,
            actions: [
                IslandNotification.Action(id: "done", title: "完成") { [weak self] in
                    Task { @MainActor in
                        await CalendarManager.shared.setReminderCompleted(reminderID: reminder.id, completed: true)
                        self?.refreshAfterWrite()
                    }
                },
                IslandNotification.Action(id: "postpone", title: "推迟 10 分钟") { [weak self] in
                    Task { @MainActor in
                        await CalendarManager.shared.postponeReminder(reminderID: reminder.id, minutes: 10)
                        self?.refreshAfterWrite()
                    }
                },
            ]
        )
        return IslandNotificationCenter.shared.post(notification)
    }

    private func refreshAfterWrite() {
        guard isRunning else { return }
        lastFetch = .distantPast
        fetchEventsIfNeeded(force: true)
    }

    // MARK: 当天的提醒记录

    private func rolloverDayIfNeeded(now: Date) {
        let dayStart = Calendar.current.startOfDay(for: now)
        guard notifiedDayStart != dayStart else { return }
        notifiedDayStart = dayStart
        notifiedDay = Self.dayFormatter.string(from: now)
        // 跨午夜时把过点 1 小时内（还在补发窗口里）的记过键留着，免得 23:55 到期的提醒 00:00 又弹一次
        notifiedReminderKeys = Self.pruneNotifiedReminderKeys(notifiedReminderKeys, now: now)
        // 卡片键同理：跨午夜还在 1 分钟窗口里的日程，已经弹过的别再弹
        firedCardKeys = Self.pruneFiringKeys(firedCardKeys, now: now)
        saveReminderNotified()
    }

    private static func pruneFiringKeys(_ keys: Set<String>, now: Date) -> Set<String> {
        let nowStamp = now.timeIntervalSince1970
        return Set(keys.filter { key in
            guard let raw = key.split(separator: "#").last, let stamp = TimeInterval(raw) else { return false }
            // 卡片窗口在开始前 60 秒内；开始后过 2 分钟的键不会再命中，可以清掉
            return nowStamp - stamp <= 120
        })
    }

    private func loadReminderNotified() {
        let now = Date()
        notifiedDay = Self.dayFormatter.string(from: now)
        notifiedDayStart = Calendar.current.startOfDay(for: now)
        let parts = (UserDefaults.standard.string(forKey: Self.reminderNotifiedKey) ?? "").split(separator: " ", maxSplits: 1)
        if parts.count == 2 {
            // 不按存下来的日期一刀切：过点 1 小时内还没出窗口的键留着（跨午夜 / 重启不重复通知）
            let keys = parts[1].split(separator: ",").map(String.init)
            notifiedReminderKeys = Self.pruneNotifiedReminderKeys(Set(keys), now: now)
        } else {
            notifiedReminderKeys = []
        }
    }

    private static func pruneNotifiedReminderKeys(_ keys: Set<String>, now: Date) -> Set<String> {
        let nowStamp = now.timeIntervalSince1970
        return Set(keys.filter { key in
            guard let raw = key.split(separator: "#").last, let stamp = TimeInterval(raw) else { return false }
            return nowStamp - stamp <= 3600
        })
    }

    private func saveReminderNotified() {
        UserDefaults.standard.set(
            notifiedDay + " " + notifiedReminderKeys.sorted().joined(separator: ","),
            forKey: Self.reminderNotifiedKey
        )
    }
}

#if DEBUG
extension IslandScheduleMonitor {
    /// 自测用：把状态做成 JSON 能直接写出去的样子
    var debugState: [String: Any] {
        var state: [String: Any] = [
            "running": isRunning,
            "eventCount": events.count,
            "countdownEnabled": Defaults[.islandCalendarCountdownEnabled],
            "linkOnly": Defaults[.islandCalendarLinkOnly],
            "leadMinutes": Defaults[.islandCalendarLeadMinutes],
            "autoCard": Defaults[.islandCalendarAutoCard],
            "meetingQuietEnabled": Defaults[.islandMeetingQuietEnabled],
            "reminderDueEnabled": Defaults[.islandReminderDueEnabled],
            "quietActive": isQuietActive,
            "quietSuspended": Defaults[.islandMeetingQuietSuspended],
            "quietEventID": Defaults[.islandMeetingQuietEventID],
            "quietUntil": Defaults[.islandMeetingQuietUntil],
            "calendarAccess": CalendarAccess.canRead(EKEventStore.authorizationStatus(for: .event)),
            "reminderAccess": CalendarAccess.canRead(EKEventStore.authorizationStatus(for: .reminder)),
            "firedCardCount": firedCardKeys.count,
            "notifiedReminderCount": notifiedReminderKeys.count,
        ]
        if let wing {
            state["wing"] = [
                "eventID": wing.eventID,
                "phase": wing.phase == .meeting ? "meeting" : "countdown",
                "title": wing.title,
                "symbol": wing.symbolName,
                "trailing": wing.trailingText,
                "detail": wing.detail,
                "reserve": wing.reserveText,
            ] as [String: Any]
        }
        return state
    }

    /// 自测：模拟点了一下「加入会议」（不打开链接）
    func debugStartQuiet(eventID: String = "debug-meeting", minutes: Int = 10) {
        Defaults[.islandMeetingQuietUntil] = Date().addingTimeInterval(TimeInterval(max(1, minutes) * 60)).timeIntervalSince1970
        Defaults[.islandMeetingQuietEventID] = eventID
        Defaults[.islandMeetingQuietSuspended] = false
        IslandDoNotDisturb.shared.refresh()
        refreshQuietState()
        evaluate()
    }

    func debugEndQuiet() {
        clearMeetingQuiet()
        evaluate()
    }

    /// 自测：立刻重取一遍日程 / 提醒
    func debugRefresh() {
        requestRefresh()
    }

    /// 自测：只验不碰 EventKit 的判断规则（显示哪条、什么时候弹卡片、哪些提醒到点）
    static func debugSelfTest() -> [String] {
        var failures: [String] = []
        func check(_ condition: Bool, _ message: String) {
            if !condition { failures.append(message) }
        }

        let calendar = CalendarModel(
            accountName: "iCloud", id: "cal-work", title: "工作",
            color: .systemBlue, isSubscribed: false, isReminder: false
        )
        func event(
            _ id: String,
            _ title: String,
            start: Date,
            duration: TimeInterval = 30 * 60,
            allDay: Bool = false,
            type: EventType = .event(.accepted),
            conference: String? = nil,
            location: String? = nil
        ) -> EventModel {
            EventModel(
                id: id, start: start, end: start.addingTimeInterval(duration), title: title,
                location: location, notes: nil, url: nil, isAllDay: allDay, type: type,
                calendar: calendar, participants: [], timeZone: nil, hasRecurrenceRules: false,
                priority: nil, conferenceURL: conference.flatMap { URL(string: $0) }
            )
        }
        let t0 = Date(timeIntervalSince1970: 1_800_000_000)
        func date(_ offset: TimeInterval) -> Date { t0.addingTimeInterval(offset) }
        let baseContext = IslandSchedulePlanner.Context(
            countdownEnabled: true, linkOnly: false, leadMinutes: 15, autoCard: true,
            meetingQuietEnabled: true, reminderDueEnabled: true,
            quietUntil: .distantPast, quietEventID: "", quietSuspended: false
        )

        // 筛选：全天 / 拒绝 / 提醒事项不算日程；linkOnly 只要带会议链接的
        let allDay = event("allday", "全天", start: date(600), allDay: true)
        let declined = event("declined", "不去的会", start: date(600), type: .event(.declined))
        let reminder = event("rem", "提醒", start: date(600), type: .reminder(completed: false))
        let plain = event("plain", "评审", start: date(600), location: "3 号会议室")
        let linked = event("linked", "周会", start: date(1200), conference: "https://meet.example.com/abc")
        check(!IslandSchedulePlanner.isScheduleEvent(allDay, linkOnly: false), "全天日程不该倒计时")
        check(!IslandSchedulePlanner.isScheduleEvent(declined, linkOnly: false), "拒绝的日程不该倒计时")
        check(!IslandSchedulePlanner.isScheduleEvent(reminder, linkOnly: false), "提醒事项不该当日程倒计时")
        check(IslandSchedulePlanner.isScheduleEvent(plain, linkOnly: false), "普通日程该倒计时")
        check(!IslandSchedulePlanner.isScheduleEvent(plain, linkOnly: true), "只看会议链接时普通日程不该倒计时")
        check(IslandSchedulePlanner.isScheduleEvent(linked, linkOnly: true), "带会议链接的日程该倒计时")

        // 倒计时窗口：提前 15 分钟以外不出，进了窗口出左侧标题 / 右侧倒计时
        check(IslandSchedulePlanner.wing(events: [linked], now: t0, context: baseContext) == nil,
              "离开始 20 分钟（还在窗口外）不该出翅膀")
        let inside = IslandSchedulePlanner.wing(events: [plain, linked], now: date(60), context: baseContext)
        check(inside?.phase == .countdown, "进了提前窗口应该显示倒计时")
        check(inside?.eventID == "plain", "两条都在窗口里应该选最早的一条")
        check(inside?.title == "评审", "左边应该是日程标题")
        check(inside?.trailingText == "9:00", "离开始 9 分钟应该显示 9:00")
        check(inside?.symbolName == "calendar", "没会议链接用日历图标")
        check(inside?.reserveText == "88:88", "15 分钟以内倒计时按 88:88 垫宽")
        check(inside?.detail.contains("还有 9 分") == true, "悬停详情应该写还剩多久")
        check(inside?.detail.contains("3 号会议室") == true, "悬停详情应该写地点")
        let linkedWing = IslandSchedulePlanner.wing(events: [linked], now: date(400), context: baseContext)
        check(linkedWing?.symbolName == "video.fill", "带会议链接用视频图标")
        check(linkedWing?.trailingText == "13:20", "离开始 800 秒应该显示 13:20")
        check(linkedWing?.detail.contains("可一键加入") == true, "带会议链接的悬停详情提示可加入")
        let longLead = IslandSchedulePlanner.Context(
            countdownEnabled: true, linkOnly: false, leadMinutes: 60, autoCard: true,
            meetingQuietEnabled: true, reminderDueEnabled: true,
            quietUntil: .distantPast, quietEventID: "", quietSuspended: false
        )
        let hourOut = event("hour", "一小时后", start: date(3600))
        let hourWing = IslandSchedulePlanner.wing(events: [hourOut], now: t0, context: longLead)
        check(hourWing?.trailingText == "1:00:00", "一小时倒计时应该写成 1:00:00")
        check(hourWing?.reserveText == "8:88:88", "提前 60 分钟按 8:88:88 垫宽")
        let linkOnlyContext = IslandSchedulePlanner.Context(
            countdownEnabled: true, linkOnly: true, leadMinutes: 15, autoCard: true,
            meetingQuietEnabled: true, reminderDueEnabled: true,
            quietUntil: .distantPast, quietEventID: "", quietSuspended: false
        )
        check(IslandSchedulePlanner.wing(events: [plain], now: date(60), context: linkOnlyContext) == nil,
              "只看会议链接时普通日程不出倒计时")
        let offContext = IslandSchedulePlanner.Context(
            countdownEnabled: false, linkOnly: false, leadMinutes: 15, autoCard: true,
            meetingQuietEnabled: true, reminderDueEnabled: true,
            quietUntil: .distantPast, quietEventID: "", quietSuspended: false
        )
        check(IslandSchedulePlanner.wing(events: [linked], now: date(60), context: offContext) == nil,
              "关掉日程倒计时不该再出翅膀")

        // 会中免打扰：优先于倒计时；恢复 / 临时关闭两种文案；到点自动不算
        let quietContext = IslandSchedulePlanner.Context(
            countdownEnabled: true, linkOnly: false, leadMinutes: 15, autoCard: true,
            meetingQuietEnabled: true, reminderDueEnabled: true,
            quietUntil: date(1800), quietEventID: "linked", quietSuspended: false
        )
        let meetingWing = IslandSchedulePlanner.wing(events: [linked], now: date(60), context: quietContext)
        check(meetingWing?.phase == .meeting, "会中免打扰时翅膀是会议阶段")
        check(meetingWing?.title == "周会", "会议翅膀左边是日程标题")
        check(meetingWing?.trailingText == IslandWingFormat.clock(date(1800)), "会议翅膀右边是会议结束的钟点")
        check(meetingWing?.detail.contains("会中免打扰：实时提醒已暂停") == true, "悬停详情写明提醒已暂停")
        let suspendedContext = IslandSchedulePlanner.Context(
            countdownEnabled: true, linkOnly: false, leadMinutes: 15, autoCard: true,
            meetingQuietEnabled: true, reminderDueEnabled: true,
            quietUntil: date(1800), quietEventID: "linked", quietSuspended: true
        )
        let suspendedWing = IslandSchedulePlanner.wing(events: [linked], now: date(60), context: suspendedContext)
        check(suspendedWing?.detail.contains("会中免打扰已临时关闭") == true, "临时关闭时悬停详情写明已关闭")
        check(IslandSchedulePlanner.isMeetingSessionActive(quietContext, now: date(1900)) == false,
              "过了会议结束时间会中免打扰不该再生效")
        check(IslandSchedulePlanner.wing(events: [linked], now: date(1900), context: quietContext) == nil,
              "过了会议结束时间翅膀应该收起")
        let quietOffContext = IslandSchedulePlanner.Context(
            countdownEnabled: true, linkOnly: false, leadMinutes: 15, autoCard: true,
            meetingQuietEnabled: false, reminderDueEnabled: true,
            quietUntil: date(1800), quietEventID: "linked", quietSuspended: false
        )
        check(IslandSchedulePlanner.isMeetingSessionActive(quietOffContext, now: date(60)) == false,
              "关掉会中免打扰时不该生效")
        let quietCountdownOffContext = IslandSchedulePlanner.Context(
            countdownEnabled: false, linkOnly: false, leadMinutes: 15, autoCard: true,
            meetingQuietEnabled: true, reminderDueEnabled: true,
            quietUntil: date(1800), quietEventID: "linked", quietSuspended: false
        )
        check(IslandSchedulePlanner.isMeetingSessionActive(quietCountdownOffContext, now: date(60)) == false,
              "关掉日程倒计时时会中免打扰也不该生效")

        // 开会前 1 分钟的卡片：只挑即将开始的那条，已经开始了的不弹
        check(IslandSchedulePlanner.cardEvent(events: [linked], now: date(1200 - 90), linkOnly: false) == nil,
              "离开始 90 秒还不弹卡片")
        check(IslandSchedulePlanner.cardEvent(events: [linked], now: date(1200 - 59), linkOnly: false)?.id == "linked",
              "离开始 59 秒该弹卡片")
        check(IslandSchedulePlanner.cardEvent(events: [linked], now: date(1201), linkOnly: false) == nil,
              "已经开始了不该再弹卡片")
        check(IslandSchedulePlanner.cardEvent(events: [plain], now: date(600 - 30), linkOnly: true) == nil,
              "只看会议链接时普通日程不弹卡片")
        let second = event("second", "第二个", start: date(1180))
        check(IslandSchedulePlanner.cardEvent(events: [second, linked], now: date(1150), linkOnly: false)?.id == "second",
              "两条都在 1 分钟内选先开始的")

        // 提醒事项到期：过点 1 小时内、未完成、带时间；完成 / 全天 / 未来 / 过久都不算
        let dueReminder = event("r1", "交周报", start: date(-300), type: .reminder(completed: false))
        let doneReminder = event("r2", "已完成的", start: date(-300), type: .reminder(completed: true))
        let futureReminder = event("r3", "还没到点", start: date(300), type: .reminder(completed: false))
        let oldReminder = event("r4", "过很久了", start: date(-7200), type: .reminder(completed: false))
        let allDayReminder = event("r5", "全天提醒", start: date(-300), allDay: true, type: .reminder(completed: false))
        let dueList = IslandSchedulePlanner.dueReminders(
            events: [dueReminder, doneReminder, futureReminder, oldReminder, allDayReminder, linked],
            now: t0
        )
        check(dueList.map(\.id) == ["r1"], "到点提醒应该只有未完成、带时间、1 小时内过点的那一条")
        check(IslandSchedulePlanner.firingKey(for: dueReminder) == "r1#\(Int(date(-300).timeIntervalSince1970))",
              "同一提醒改了到期时间应该算新的一次")

        return failures
    }
}
#endif
