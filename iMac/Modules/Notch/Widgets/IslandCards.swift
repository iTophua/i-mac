import Combine
import Defaults
import EventKit
import SwiftUI

// MARK: - 流光声域（音乐）

/// 主页上的音乐卡片（对标 NookX 的「流光声域」）：左边 68×68 的封面，右边歌名、歌手和
/// 三个圆钮（上一首 / 播放暂停 / 下一首），卡片底部一条进度条。控制逻辑沿用上游的播放器
struct IslandMusicCard: View {
    @ObservedObject private var music = MusicManager.shared
    @Default(.musicSkipBehavior) private var musicSkipBehavior

    /// 封面 68 + 间距 6 + 进度条一行 12 = 紧凑卡片的内容区高度
    private static let coverSize: CGFloat = 68

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .top, spacing: 10) {
                IslandMusicCover(isPlaying: music.isPlaying, size: Self.coverSize) {
                    MusicManager.shared.openMusicApp()
                }
                IslandMusicInfo(
                    title: music.songTitle,
                    artist: music.artistName,
                    isPlaying: music.isPlaying,
                    isLiveStream: music.isLiveStream,
                    seeksInsteadOfSkipping: musicSkipBehavior == .tenSecond,
                    togglePlay: { MusicManager.shared.togglePlay() },
                    backward: {
                        if musicSkipBehavior == .tenSecond {
                            MusicManager.shared.seek(by: -10)
                        } else {
                            MusicManager.shared.previousTrack()
                        }
                    },
                    forward: {
                        if musicSkipBehavior == .tenSecond {
                            MusicManager.shared.seek(by: 10)
                        } else {
                            MusicManager.shared.nextTrack()
                        }
                    }
                )
            }
            IslandMusicProgress(
                isPlaying: music.isPlaying,
                isLiveStream: music.isLiveStream
            )
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }
}

/// 封面：圆角 12，点一下打开播放器 App。没有封面时上游会换成 App 的图标；暂停时压一层暗
private struct IslandMusicCover: View {
    let isPlaying: Bool
    let size: CGFloat
    let action: () -> Void

    private static let cornerRadius: CGFloat = 12

    var body: some View {
        Button(action: action) {
            DynamicIslandArtworkSourceView(cornerRadius: Self.cornerRadius, contentMode: .fill)
                .frame(width: size, height: size)
                .overlay {
                    if !isPlaying {
                        RoundedRectangle(cornerRadius: Self.cornerRadius, style: .continuous)
                            .fill(Color.black.opacity(0.38))
                    }
                }
                .clipShape(RoundedRectangle(cornerRadius: Self.cornerRadius, style: .continuous))
                .contentShape(RoundedRectangle(cornerRadius: Self.cornerRadius, style: .continuous))
        }
        .buttonStyle(PlainButtonStyle())
        .help("打开正在播放的 App")
    }
}

/// 歌名（13pt 半粗）和右边的小三柱图标、歌手（11pt 灰），下面三个 22pt 的圆钮贴着封面的底边
private struct IslandMusicInfo: View {
    let title: String
    let artist: String
    let isPlaying: Bool
    let isLiveStream: Bool
    /// 「跳过行为」设成快进 / 后退十秒时，两边的圆钮换成十秒
    let seeksInsteadOfSkipping: Bool
    let togglePlay: () -> Void
    let backward: () -> Void
    let forward: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                Text(title)
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(.white)
                    .lineLimit(1)
                    .truncationMode(.tail)
                Spacer(minLength: 0)
                Image(systemName: "waveform")
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(isPlaying ? Color.white.opacity(0.85) : IslandBoardStyle.hintTint)
                    .accessibilityHidden(true)
            }
            Text(artist)
                .font(.system(size: 11))
                .foregroundStyle(.white.opacity(0.55))
                .lineLimit(1)
                .truncationMode(.tail)
                .padding(.top, 2)
            Spacer(minLength: 0)
            HStack(spacing: 8) {
                IslandMusicControl(symbol: seeksInsteadOfSkipping ? "gobackward.10" : "backward.fill",
                                   help: seeksInsteadOfSkipping ? "后退 10 秒" : "上一首", action: backward)
                IslandMusicControl(
                    symbol: isPlaying ? (isLiveStream ? "stop.fill" : "pause.fill") : "play.fill",
                    prominent: true,
                    help: isLiveStream ? "停止" : (isPlaying ? "暂停" : "播放"),
                    action: togglePlay
                )
                IslandMusicControl(symbol: seeksInsteadOfSkipping ? "goforward.10" : "forward.fill",
                                   help: seeksInsteadOfSkipping ? "前进 10 秒" : "下一首", action: forward)
            }
            .padding(.top, 4)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomLeading)
    }
}

/// 播放控制圆钮：22pt，播放 / 暂停那颗底色亮一档
private struct IslandMusicControl: View {
    let symbol: String
    var prominent = false
    let help: String
    let action: () -> Void

    @State private var isHovering = false

    var body: some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 9, weight: .semibold))
                .foregroundStyle(.white.opacity(0.88))
                .frame(width: 22, height: 22)
                .background(
                    Circle()
                        .fill(isHovering
                              ? IslandBoardStyle.chromeFillHover
                              : (prominent ? IslandBoardStyle.chromeFill : IslandBoardStyle.pillFill))
                )
                .contentShape(Circle())
        }
        .buttonStyle(PlainButtonStyle())
        .onHover { isHovering = $0 }
        .animation(.easeOut(duration: 0.1), value: isHovering)
        .help(help)
    }
}

/// 进度条一行（12pt）：左端小图标和已播时间，中间一条细轨，右端总时长。
/// 只看不拖：卡片上横向拖动是切歌手势的事，进度要调去放大后的完整播放器
private struct IslandMusicProgress: View {
    let isPlaying: Bool
    let isLiveStream: Bool

    var body: some View {
        if isLiveStream {
            HStack(spacing: 5) {
                Image(systemName: "dot.radiowaves.left.and.right")
                    .font(.system(size: 8, weight: .semibold))
                Text("直播")
                    .font(.system(size: 9, weight: .medium))
                    .foregroundStyle(IslandBoardStyle.hintTint)
                Spacer(minLength: 0)
            }
            .frame(height: 12)
        } else {
            // 播放中每秒走一格，暂停时停表
            TimelineView(.animation(minimumInterval: 1.0, paused: !isPlaying)) { timeline in
                IslandMusicProgressRow(position: MusicManager.shared.estimatedPlaybackPosition(at: timeline.date),
                                       duration: MusicManager.shared.songDuration)
            }
        }
    }
}

private struct IslandMusicProgressRow: View {
    let position: TimeInterval
    let duration: TimeInterval

    private static func text(_ interval: TimeInterval) -> String {
        let seconds = max(0, Int(interval.rounded(.down)))
        let hours = seconds / 3600
        let minutes = (seconds % 3600) / 60
        let remainder = seconds % 60
        return hours > 0
            ? String(format: "%d:%02d:%02d", hours, minutes, remainder)
            : String(format: "%d:%02d", minutes, remainder)
    }

    private var fraction: Double {
        guard duration > 0 else { return 0 }
        return min(max(position / duration, 0), 1)
    }

    var body: some View {
        HStack(spacing: 6) {
            Image(systemName: "music.note")
                .font(.system(size: 8, weight: .semibold))
                .foregroundStyle(IslandBoardStyle.hintTint)
                .accessibilityHidden(true)
            Text(Self.text(position))
            GeometryReader { geometry in
                let width = max(0, geometry.size.width - 3)
                ZStack(alignment: .leading) {
                    Capsule().fill(Color.white.opacity(0.18))
                    Capsule()
                        .fill(Color.white.opacity(0.85))
                        .frame(width: max(3, width * fraction))
                }
                .transaction { $0.animation = nil }
            }
            .frame(height: 3)
            Text(Self.text(duration))
        }
        .font(.system(size: 9, weight: .medium).monospacedDigit())
        .foregroundStyle(IslandBoardStyle.hintTint)
        .lineLimit(1)
        .fixedSize(horizontal: false, vertical: true)
        .frame(height: 12)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("已播 \(Self.text(position))，共 \(Self.text(duration))")
    }
}

// MARK: - 日历天气

#if DEBUG
extension Notification.Name {
    /// 自测：日历天气卡片里的示例日程放 / 拿掉了，重新算一遍
    static let iMacDebugCalendarSampleChanged = Notification.Name("iMacDebugCalendarSampleChanged")
}
#endif

/// 月历格上的一个日程
struct IslandAgendaItem: Equatable {
    let start: Date
    let end: Date
    let title: String
    /// 日历的颜色（已经提亮到深底上看得清）
    let color: Color
    let isAllDay: Bool
}

/// 主页日历天气卡片的月视图数据：这张月历格覆盖的日子里有哪些日程
///（本月，加上首尾补齐的相邻月份的日子）。走上游同一个事件库和取数限流；
/// 没有日历授权时什么都不取，也不会弹授权框
@MainActor
final class IslandMonthEventStore: ObservableObject {
    static let shared = IslandMonthEventStore()

    @Published private(set) var events: [EventModel] = []

    private var coveredRange: DateInterval?
    private var lastFetch: Date?
    private var generation = 0
    /// 这么久之内不重复取
    private let throttle: TimeInterval = 20

    #if DEBUG
    /// 自测：往卡片里放几条示例日程（不依赖这台机器上的日历授权和真实日程）
    var debugSampleEnabled = false
    #endif

    private init() {}

    /// 这张月历格覆盖的日期范围：从 1 号所在那一周的头一天，到月末那天所在那一周的最后一夜
    static func gridRange(containing date: Date, calendar: Calendar = .current) -> DateInterval? {
        guard let month = calendar.dateInterval(of: .month, for: date),
              let firstWeek = calendar.dateInterval(of: .weekOfYear, for: month.start),
              let lastDay = calendar.date(byAdding: .day, value: -1, to: month.end),
              let lastWeek = calendar.dateInterval(of: .weekOfYear, for: lastDay)
        else { return nil }
        return DateInterval(start: firstWeek.start, end: lastWeek.end)
    }

    func refresh(force: Bool = false) async {
        let now = Date()
        guard let range = Self.gridRange(containing: now) else { return }
        if !force, range == coveredRange, let lastFetch, now.timeIntervalSince(lastFetch) < throttle {
            return
        }
        generation += 1
        let myGeneration = generation
        let fetched = await CalendarManager.shared.eventsInRange(from: range.start, to: range.end)
        // 取数的工夫里又来了一次更新的请求：这次的结果过时了，不要
        guard myGeneration == generation else { return }
        events = fetched
        coveredRange = range
        lastFetch = Date()
    }
}

/// 日历天气卡片的数据：哪几天有日程、下一个日程是哪条
@MainActor
final class IslandCalendarCardModel: ObservableObject {
    /// 有日程的日子（取当天零点当键）→ 点亮的颜色
    @Published private(set) var eventColors: [Date: Color] = [:]
    /// 下一个（或正在进行中的）日程
    @Published private(set) var nextEvent: IslandAgendaItem?

    private let calendar = Calendar.current
    private var cancellables = Set<AnyCancellable>()
    private var lastSelection: Set<String> = []
    private var lastStatuses: (EKAuthorizationStatus, EKAuthorizationStatus)?

    init() {
        // 先记下此刻的授权和选中的日历：之后变了才算「换了要看哪些日历」
        recordSelection()

        // 事件库有变化（别的 app 加了日程、授权下来了、换了自己的日历）：上游的管理器会重取并发布，
        // 跟着重取月视图。授权或选中的日历变了就立刻取，其余的按节流来
        CalendarManager.shared.objectWillChange
            .debounce(for: .seconds(0.8), scheduler: RunLoop.main)
            .sink { [weak self] in
                Task { @MainActor in
                    let force = self?.selectionChanged() ?? true
                    await IslandMonthEventStore.shared.refresh(force: force)
                    self?.recompute()
                }
            }
            .store(in: &cancellables)

        let filters = Defaults.publisher(.hideAllDayEvents, options: []).map { _ in () }
            .merge(with: Defaults.publisher(.hideCompletedReminders, options: []).map { _ in () })
        filters
            .receive(on: RunLoop.main)
            .sink { [weak self] in self?.recompute() }
            .store(in: &cancellables)

        IslandMonthEventStore.shared.$events
            .receive(on: RunLoop.main)
            .sink { [weak self] _ in self?.recompute() }
            .store(in: &cancellables)

        // 「下一个日程」跟着时间走：上一条结束了要换下一条
        Timer.publish(every: 30, on: .main, in: .common)
            .autoconnect()
            .sink { [weak self] _ in self?.recompute() }
            .store(in: &cancellables)

        #if DEBUG
        // 自测：示例日程放 / 拿掉了
        NotificationCenter.default.publisher(for: .iMacDebugCalendarSampleChanged)
            .sink { [weak self] _ in self?.recompute() }
            .store(in: &cancellables)
        #endif

        Task { [weak self] in
            await IslandMonthEventStore.shared.refresh()
            self?.recompute()
        }
    }

    /// 授权状态和选中的日历跟上次比有没有变；顺手记下这次的
    private func selectionChanged() -> Bool {
        let manager = CalendarManager.shared
        let statuses = (manager.calendarAuthorizationStatus, manager.reminderAuthorizationStatus)
        let changed = manager.selectedCalendarIDs != lastSelection
            || lastStatuses.map { $0 != statuses } ?? true
        recordSelection()
        return changed
    }

    private func recordSelection() {
        let manager = CalendarManager.shared
        lastSelection = manager.selectedCalendarIDs
        lastStatuses = (manager.calendarAuthorizationStatus, manager.reminderAuthorizationStatus)
    }

    private func recompute() {
        let shown = EventListView.filteredEvents(
            events: IslandMonthEventStore.shared.events,
            hideCompletedReminders: Defaults[.hideCompletedReminders],
            hideAllDayEvents: Defaults[.hideAllDayEvents]
        )
        var items = shown.map { Self.item(for: $0) }
        #if DEBUG
        if IslandMonthEventStore.shared.debugSampleEnabled {
            items += Self.debugSampleItems(now: Date(), calendar: calendar)
        }
        #endif

        var colors: [Date: Color] = [:]
        for item in items.sorted(by: { $0.start < $1.start }) {
            let key = calendar.startOfDay(for: item.start)
            if colors[key] == nil { colors[key] = item.color }
        }
        eventColors = colors

        let now = Date()
        // 优先下一个有具体时间的；一整天的排在它后面（不然今天的一条全天日程会占一整天）
        let upcoming = items.filter { $0.end > now }.sorted { $0.start < $1.start }
        nextEvent = upcoming.first { !$0.isAllDay } ?? upcoming.first
    }

    private static func item(for event: EventModel) -> IslandAgendaItem {
        IslandAgendaItem(
            start: event.start,
            end: event.end,
            title: event.title,
            color: Color(nsColor: event.calendar.color).ensureMinimumBrightness(factor: 0.7),
            isAllDay: event.isAllDay
        )
    }

    #if DEBUG
    /// 示例日程：今晚一条、后天一条、五天后一条全天
    private static func debugSampleItems(now: Date, calendar: Calendar) -> [IslandAgendaItem] {
        func day(_ offset: Int, _ hour: Int, _ minute: Int) -> Date? {
            guard let base = calendar.date(byAdding: .day, value: offset, to: calendar.startOfDay(for: now)) else { return nil }
            return calendar.date(bySettingHour: hour, minute: minute, second: 0, of: base)
        }
        var items: [IslandAgendaItem] = []
        if let start = day(0, 23, 30), let end = calendar.date(byAdding: .hour, value: 1, to: start) {
            items.append(IslandAgendaItem(start: start, end: end, title: "示例日程 · 晚间复盘", color: .orange, isAllDay: false))
        }
        if let start = day(2, 10, 0), let end = calendar.date(byAdding: .hour, value: 1, to: start) {
            items.append(IslandAgendaItem(start: start, end: end, title: "示例日程 · 产品评审", color: .green, isAllDay: false))
        }
        if let start = day(5, 0, 0), let end = calendar.date(byAdding: .day, value: 1, to: start) {
            items.append(IslandAgendaItem(start: start, end: end, title: "示例日程 · 出差", color: .blue, isAllDay: true))
        }
        return items
    }
    #endif
}

/// 主页的日历天气卡片（对标 NookX 的「日历天气」）：左边系统时间、日期，右边当月的小格子
///（今天描边、有日程的日子按日历色点亮），底部有下一个日程时出一行。
/// 没有日程时什么都不显示——不再有「今天无日程」的空状态。
///
/// 那一行天气（温度 + 天况）不是默认就有的：这张卡片默认就在主页上，不能替用户决定联网。
/// 只有别处已经把天气打开了（锁屏天气开着、天气卡片开着、收起态的常驻图标选了天气）才显示、才取，
/// 取也只取天气，不带锁屏那一套的连带动作；否则只显示日期和时钟，不发任何请求
struct IslandCalendarWeatherCard: View {
    @StateObject private var model = IslandCalendarCardModel()
    // 闸门的三头变了要跟着变：天气卡片的开关注册表知道；锁屏天气的开关、收起态常驻图标选没选天气，Defaults 知道
    @ObservedObject private var registry = IslandWidgetRegistry.shared
    @Default(.enableLockScreenWeatherWidget) private var lockScreenWeatherEnabled
    @Default(.islandResidentIconsEnabled) private var residentIconsEnabled
    @Default(.islandResidentIconLeading) private var residentIconLeading
    @Default(.islandResidentIconTrailing) private var residentIconTrailing

    private static let clockFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "HH:mm"
        return formatter
    }()

    /// 此刻显不显示那一行天气（见类型说明）
    private var showsWeather: Bool {
        LockScreenWeatherManager.isWantedElsewhere
    }

    var body: some View {
        // 每分钟走一格：时钟、日期（跨过零点）和「今天」都跟着对
        TimelineView(.everyMinute) { timeline in
            let now = timeline.date
            IslandCalendarWeatherLayout(
                today: Calendar.current.startOfDay(for: now),
                now: now,
                clockText: Self.clockFormatter.string(from: now),
                dateText: now.formatted(.dateTime.month().day().weekday(.abbreviated)),
                showsWeather: showsWeather,
                eventColors: model.eventColors,
                nextEvent: model.nextEvent
            )
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        // 别处已经要了天气才取：展开时取一次（管理器自己有按设置间隔的节流），之后每 10 分钟再看一眼。
        // 闸门关着就什么都不做——`.shared` 都不碰
        .task(id: showsWeather) {
            guard showsWeather else { return }
            await LockScreenWeatherManager.shared.refreshForCard()
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(10 * 60))
                guard !Task.isCancelled else { return }
                await LockScreenWeatherManager.shared.refreshForCard()
            }
        }
    }
}

/// 「5° 多云」：温度 + 中文天况（和天气卡片同一套翻译）。一建这个视图才会去碰天气管理器，
/// 所以只在上面的闸门放行时才建
private struct IslandCalendarWeatherLine: View {
    @ObservedObject private var weather = LockScreenWeatherManager.shared

    var body: some View {
        if let line {
            Text(line)
                .font(.system(size: 11))
                .foregroundStyle(IslandBoardStyle.iconTint)
                .lineLimit(1)
        }
    }

    private var line: String? {
        guard let snapshot = weather.snapshot, snapshot.showsWeather,
              let temperature = snapshot.temperatureInfo else { return nil }
        let condition = WeatherWidgetView.chineseCondition(for: snapshot.symbolName) ?? snapshot.description
        return "\(temperature.displayCurrent)° \(condition)"
    }
}

private struct IslandCalendarWeatherLayout: View {
    let today: Date
    let now: Date
    let clockText: String
    let dateText: String
    let showsWeather: Bool
    let eventColors: [Date: Color]
    let nextEvent: IslandAgendaItem?

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(alignment: .top, spacing: 12) {
                VStack(alignment: .leading, spacing: 3) {
                    Text(clockText)
                        .font(.system(size: 22, weight: .semibold, design: .rounded))
                        .monospacedDigit()
                        .foregroundStyle(.white)
                    Text(dateText)
                        .font(.system(size: 11))
                        .foregroundStyle(IslandBoardStyle.iconTint)
                        .lineLimit(1)
                    if showsWeather {
                        IslandCalendarWeatherLine()
                    }
                }
                .fixedSize()
                Spacer(minLength: 12)
                IslandMonthGrid(today: today, eventColors: eventColors)
            }
            Spacer(minLength: 0)
            if let nextEvent {
                IslandNextEventLine(event: nextEvent, now: now, today: today)
            }
        }
    }
}

private struct IslandMonthGrid: View {
    let today: Date
    let eventColors: [Date: Color]

    private static let dot: CGFloat = 8
    private static let gap: CGFloat = 3
    private let calendar = Calendar.current

    /// 星期首字母，从本周的第一天起（和上游完整日历的表头同一个排法）
    private var weekdaySymbols: [String] {
        let symbols = calendar.veryShortStandaloneWeekdaySymbols
        guard !symbols.isEmpty else { return symbols }
        let first = max(0, min(symbols.count - 1, calendar.firstWeekday - 1))
        return Array(symbols[first...]) + Array(symbols[..<first])
    }

    /// 月历格里的日子，按周分好：从 1 号所在那一周的头一天排到月末那天所在的那一周
    private var weeks: [[Date]] {
        guard let month = calendar.dateInterval(of: .month, for: today),
              let firstWeek = calendar.dateInterval(of: .weekOfYear, for: month.start)
        else { return [] }
        var days: [Date] = []
        var cursor = firstWeek.start
        while cursor < month.end {
            days.append(cursor)
            guard let next = calendar.date(byAdding: .day, value: 1, to: cursor) else { break }
            cursor = next
        }
        return stride(from: 0, to: days.count, by: 7).map { Array(days[$0..<min($0 + 7, days.count)]) }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: Self.gap) {
            HStack(spacing: Self.gap) {
                ForEach(weekdaySymbols, id: \.self) { symbol in
                    Text(symbol)
                        .font(.system(size: 7, weight: .semibold))
                        .foregroundStyle(IslandBoardStyle.hintTint)
                        .frame(width: Self.dot)
                }
            }
            ForEach(Array(weeks.enumerated()), id: \.offset) { _, week in
                HStack(spacing: Self.gap) {
                    ForEach(Array(week.enumerated()), id: \.offset) { _, day in
                        dot(for: day)
                    }
                }
            }
        }
        .accessibilityHidden(true)
    }

    /// 一格：不在本月的留空；今天白色描边；有日程的按日历色点亮；其余的日子是暗灰的方点
    @ViewBuilder
    private func dot(for day: Date) -> some View {
        let isToday = calendar.isDate(day, inSameDayAs: today)
        let inMonth = calendar.isDate(day, equalTo: today, toGranularity: .month)
        let eventColor = eventColors[calendar.startOfDay(for: day)]
        ZStack {
            if inMonth {
                RoundedRectangle(cornerRadius: 2, style: .continuous)
                    .fill(eventColor ?? Color.white.opacity(day < today ? 0.1 : 0.18))
                    .frame(width: Self.dot, height: Self.dot)
            }
            if isToday {
                RoundedRectangle(cornerRadius: 3, style: .continuous)
                    .stroke(Color.white, lineWidth: 1.5)
                    .frame(width: 11, height: 11)
                if eventColor == nil {
                    Circle().fill(Color.white).frame(width: 4, height: 4)
                }
            }
        }
        .frame(width: Self.dot, height: Self.dot)
    }
}

/// 卡片底部的下一个日程：日历色的小圆点、标题、时间
private struct IslandNextEventLine: View {
    let event: IslandAgendaItem
    let now: Date
    let today: Date

    private static let timeFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "HH:mm"
        return formatter
    }()

    var body: some View {
        HStack(spacing: 5) {
            Circle()
                .fill(event.color)
                .frame(width: 6, height: 6)
            Text(event.title.isEmpty ? "未命名日程" : event.title)
                .lineLimit(1)
                .truncationMode(.tail)
            Spacer(minLength: 6)
            Text(timeText)
                .monospacedDigit()
                .lineLimit(1)
                .fixedSize()
        }
        .font(.system(size: 11, weight: .medium))
        .foregroundStyle(.white.opacity(0.85))
        .padding(.top, 6)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("下一个日程：\(event.title)，\(timeText)")
    }

    /// 「23:30」「明天 10:00」「周三 全天」；已经开始还没结束的后面跟一句「进行中」
    private var timeText: String {
        let calendar = Calendar.current
        var parts: [String] = []
        if !calendar.isDate(event.start, inSameDayAs: today) {
            if let tomorrow = calendar.date(byAdding: .day, value: 1, to: today),
               calendar.isDate(event.start, inSameDayAs: tomorrow) {
                parts.append("明天")
            } else {
                parts.append(event.start.formatted(.dateTime.weekday(.abbreviated)))
            }
        }
        parts.append(event.isAllDay ? "全天" : Self.timeFormatter.string(from: event.start))
        if !event.isAllDay, event.start <= now { parts.append("· 进行中") }
        return parts.joined(separator: " ")
    }
}
