import Combine
import Defaults
import EventKit
import SwiftUI

// MARK: - 流光声域（音乐）

/// 没在播时流光声域卡片上那一排图标：这台机器上装了的播放器。NookX 那排是 Apple Music、Spotify、
/// QQ 音乐，照它。「装没装」问的是 LaunchServices——上游取 app 图标用的就是同一个判断
///（`AppIconAsNSImage`，找不到就是没装），不另写探测
enum IslandMusicSource: CaseIterable, Identifiable {
    case appleMusic
    case spotify
    case qqMusic

    var id: Self { self }

    /// 上游各个媒体控制器自己登记的 bundle id
    var bundleIdentifier: String {
        switch self {
        case .appleMusic: AppleMusicFavoriting.bundleIdentifier
        case .spotify: SpotifyController.bundleIdentifier
        case .qqMusic: QQMusicController.bundleIdentifier
        }
    }

    var name: String {
        switch self {
        case .appleMusic: "Apple Music"
        case .spotify: "Spotify"
        case .qqMusic: "QQ 音乐"
        }
    }

    /// 一个已装的播放器和它的图标。找图标要问 LaunchServices（每个来源两次往返），只在卡片建出来时问一次，
    /// 之后 body 里只读
    struct Item: Identifiable {
        let source: IslandMusicSource
        let icon: NSImage

        var id: IslandMusicSource { source }
    }

    /// 问 LaunchServices 的结果留一小会儿：视图的结构体每次父视图重算都会重新建一遍，不能每回都去问。
    /// 装 / 卸一个播放器是难得一遇的事，一分钟内不变就还用上回的
    private static var cachedInstalled: (at: Date, items: [Item])?

    /// 这台机器上装了的
    static var installed: [Item] {
        let now = Date()
        if let cached = cachedInstalled, now.timeIntervalSince(cached.at) < 60 {
            return cached.items
        }
        let items = allCases.compactMap { source in
            AppIconAsNSImage(for: source.bundleIdentifier).map { Item(source: source, icon: $0) }
        }
        cachedInstalled = (now, items)
        return items
    }

    /// 打开这个播放器：没在运行就启动，在运行就调到前台
    @MainActor
    func open() {
        guard let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleIdentifier) else { return }
        NSWorkspace.shared.openApplication(at: url, configuration: NSWorkspace.OpenConfiguration()) { _, _ in }
    }
}

/// 主页上的流光声域卡片（对标 NookX 的「流光声域」）。有曲目（暂停着的也算）是播放器：
/// 左边 68×68 的封面，右边歌名、歌手和三个圆钮（上一首 / 播放暂停 / 下一首），卡片底部一条进度条。
/// 没在播是「或许一首歌会刚刚好。」两句、下面一排已装的播放器图标，点图标打开那个播放器。
/// 控制逻辑沿用上游的播放器
struct IslandMusicCard: View {
    @ObservedObject private var music = MusicManager.shared
    @Default(.musicSkipBehavior) private var musicSkipBehavior

    var body: some View {
        Group {
            if music.hasActiveSession {
                IslandMusicNowPlaying(seeksInsteadOfSkipping: musicSkipBehavior == .tenSecond)
            } else {
                IslandMusicIdlePrompt()
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .animation(.easeOut(duration: 0.2), value: music.hasActiveSession)
    }
}

// MARK: 没在播

/// 没在播那几句提示的尺寸，对着 NookX 真机实拍量的：两行 12pt 的字、图标位 42×42、中心距 54。
/// 两行字加图标一共 86（15 + 3 + 15 + 11 + 42），正好是紧凑卡片的内容区——比 NookX 那张卡（85）
/// 多的那 1 个点摊在上下，看不出来
private enum IslandMusicPromptMetrics {
    static let fontSize: CGFloat = 12
    /// 两行字各占的高（字的自然行高比它高，压到这么多：字形本身不会被切到）
    static let lineHeight: CGFloat = 15
    /// 两行字之间
    static let lineGap: CGFloat = 3
    /// 第二行到图标位
    static let iconsTopGap: CGFloat = 11
    /// 一个播放器图标的位置。app 图标自带一圈留白，看得见的方块约 33×33（NookX 实拍也是）
    static let iconSize: CGFloat = 42
    /// 图标之间（中心距 54）
    static let iconGap: CGFloat = 12
    /// 图标位的圆角，只用来定点击的形状
    static let iconCornerRadius: CGFloat = 12
}

/// 没在播：两行居中的字（灰的问句、白的粗体），下面一排已装的播放器图标。
/// 一个来源都没装就只有两行字
private struct IslandMusicIdlePrompt: View {
    private typealias M = IslandMusicPromptMetrics

    /// 已装的来源，建卡片时同步问好——第一帧就带着图标，不会先只有两行字、下一拍才多出一排图标
    @State private var sources: [IslandMusicSource.Item] = IslandMusicSource.installed

    var body: some View {
        VStack(spacing: 0) {
            Text("或许一首歌会刚刚好。")
                .font(.system(size: M.fontSize))
                .foregroundStyle(IslandBoardStyle.hintTint)
                .lineLimit(1)
                .frame(height: M.lineHeight)
            Text("要不要唤醒音符？")
                .font(.system(size: M.fontSize, weight: .bold))
                .foregroundStyle(.white)
                .lineLimit(1)
                .frame(height: M.lineHeight)
                .padding(.top, M.lineGap)
            if !sources.isEmpty {
                HStack(spacing: M.iconGap) {
                    ForEach(sources) { source in
                        IslandMusicSourceButton(item: source)
                    }
                }
                .padding(.top, M.iconsTopGap)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

/// 一个播放器的图标（就用它的 app 图标，图标自带的留白照旧），点了打开它
private struct IslandMusicSourceButton: View {
    let item: IslandMusicSource.Item

    private var source: IslandMusicSource { item.source }

    private typealias M = IslandMusicPromptMetrics

    @State private var isHovering = false

    var body: some View {
        Button {
            source.open()
        } label: {
            Group {
                Image(nsImage: item.icon)
                    .resizable()
                    .scaledToFit()
            }
            .frame(width: M.iconSize, height: M.iconSize)
            .contentShape(RoundedRectangle(cornerRadius: M.iconCornerRadius, style: .continuous))
            .scaleEffect(isHovering ? 1.06 : 1)
        }
        .buttonStyle(PlainButtonStyle())
        .onHover { isHovering = $0 }
        .animation(.easeOut(duration: 0.12), value: isHovering)
        .help("打开 \(source.name)")
        .accessibilityLabel("打开 \(source.name)")
    }
}

// MARK: 在播

/// 播放器：封面 68 + 间距 6 + 进度条一行 12 = 紧凑卡片的内容区高度
private struct IslandMusicNowPlaying: View {
    @ObservedObject private var music = MusicManager.shared
    @Default(.playerColorTinting) private var playerColorTinting
    /// 「跳过行为」设成快进 / 后退十秒时，两边的圆钮换成十秒
    let seeksInsteadOfSkipping: Bool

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
                    seeksInsteadOfSkipping: seeksInsteadOfSkipping,
                    togglePlay: { MusicManager.shared.togglePlay() },
                    backward: {
                        if seeksInsteadOfSkipping {
                            MusicManager.shared.seek(by: -10)
                        } else {
                            MusicManager.shared.previousTrack()
                        }
                    },
                    forward: {
                        if seeksInsteadOfSkipping {
                            MusicManager.shared.seek(by: 10)
                        } else {
                            MusicManager.shared.nextTrack()
                        }
                    }
                )
            }
            IslandMusicProgress(
                isPlaying: music.isPlaying,
                isLiveStream: music.isLiveStream,
                artworkColors: playerColorTinting ? artworkColors : nil
            )
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }

    /// 封面提出来的主色和副色，给进度条用。都提到至少能看清的亮度——岛是纯黑底，封面再暗也得看得见
    private var artworkColors: [Color] {
        [
            Color(nsColor: music.avgColor).ensureMinimumBrightness(factor: 0.6),
            Color(nsColor: music.secondaryColor).ensureMinimumBrightness(factor: 0.6),
        ]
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
                // 唱针画在裁剪之外：它要伸出封面的角
                .overlay(alignment: .topTrailing) {
                    IslandMusicStylus()
                }
                .contentShape(RoundedRectangle(cornerRadius: Self.cornerRadius, style: .continuous))
        }
        .buttonStyle(PlainButtonStyle())
        .help("打开正在播放的 App")
    }
}

/// 封面右上角的唱针（NookX 的装饰，这边自己画）：一个白点落在封面里靠右上角的地方，一根白线从它
/// 斜着伸到角外。画布 20×20 贴在封面的右上角上；它画在封面的裁剪之外，线才伸得出去
private struct IslandMusicStylus: View {
    var body: some View {
        ZStack {
            Path { path in
                path.move(to: CGPoint(x: 9, y: 11))
                path.addLine(to: CGPoint(x: 26, y: -6))
            }
            .stroke(.white, style: StrokeStyle(lineWidth: 1.5, lineCap: .round))
            Circle()
                .fill(.white)
                .frame(width: 5, height: 5)
                .position(x: 9, y: 11)
        }
        .frame(width: 20, height: 20)
        .accessibilityHidden(true)
    }
}

/// 歌名（13pt 粗体，后面跟一个小三柱图标）、歌手（11pt 灰），下面三个 22pt 的圆钮贴着封面的底边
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
                    .font(.system(size: 13, weight: .bold))
                    .foregroundStyle(.white)
                    .lineLimit(1)
                    .truncationMode(.tail)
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

/// 播放控制圆钮：22pt，深灰的底、白的图标（NookX 真机速览里三颗都是这样）；
/// 播放 / 暂停那颗底色亮一档，悬停再亮一档
private struct IslandMusicControl: View {
    let symbol: String
    var prominent = false
    let help: String
    let action: () -> Void

    @State private var isHovering = false

    var body: some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 10, weight: .semibold))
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
    /// 已播的那一段用封面的两色（「播放器着色」关着时是 nil，用白的）
    let artworkColors: [Color]?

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
                                       duration: MusicManager.shared.songDuration,
                                       artworkColors: artworkColors)
            }
        }
    }
}

private struct IslandMusicProgressRow: View {
    let position: TimeInterval
    let duration: TimeInterval
    let artworkColors: [Color]?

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

    /// 已播的那一段：有封面的颜色就从主色渐变到副色（横向），没有就是白的
    private var playedFill: AnyShapeStyle {
        guard let artworkColors else { return AnyShapeStyle(Color.white.opacity(0.85)) }
        return AnyShapeStyle(LinearGradient(colors: artworkColors, startPoint: .leading, endPoint: .trailing))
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
                    Rectangle()
                        .fill(playedFill)
                        .frame(width: max(3, width * fraction))
                        // 渐变铺在整条轨道上，已播的那一段只是把它露出来；直接画在已播段上的话，
                        // 一开头主色到副色会被压在几个点里，快播完了才铺开
                        .mask {
                            HStack(spacing: 0) {
                                Capsule().frame(width: width)
                                Spacer(minLength: 0)
                            }
                        }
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

/// 主页的日历天气卡片（对标 NookX 的「日历天气」，排布和配色对着真机实拍）：左边一栏——顶上一行
/// 天况 + 日期、中间大时钟（小时白、分钟橙）、底下气温（▼ 最低 ▲ 最高）；右边当月的小格子
///（过去的绿、今天一圈浅绿的环、往后的深灰，有日程的格子中间一个日历色的点）；
/// 有下一个日程时出一行，贴在这一栏的底下。没有日程时什么都不显示——不再有「今天无日程」的空状态。
///
/// 那两样天气（天况、气温）不是默认就有的：这张卡片默认就在主页上，不能替用户决定联网。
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
    #if DEBUG
    /// 自测改了「假今天」（`IslandBoardState.debugCalendarDate`）要马上重画，别等到下一个整分。
    /// 平时这个对象不会为这张卡片变，没有多余的重画
    @ObservedObject private var debugBoard = IslandBoardState.shared
    #endif

    /// 此刻显不显示那两样天气（见类型说明）
    private var showsWeather: Bool {
        LockScreenWeatherManager.isWantedElsewhere
    }

    var body: some View {
        // 每分钟走一格：时钟、日期（跨过零点）和「今天」都跟着对
        TimelineView(.everyMinute) { timeline in
            let now = timeline.date
            // 自测：`notch.board` name=date:<yyyy-MM-dd> 只把「今天是哪天」换掉（日期行和月历格），
            // 用来截别的月份（4 行 / 6 行的）；时钟和日程的时间仍按真的算
            #if DEBUG
            let today = debugBoard.debugCalendarDate ?? now
            #else
            let today = now
            #endif
            IslandCalendarWeatherLayout(
                today: Calendar.current.startOfDay(for: today),
                now: now,
                dateText: today.formatted(.dateTime.month().day().weekday(.abbreviated)),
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

/// 日历天气卡片紧凑态的尺寸。月历格对着 NookX 真机实拍量的：一格 9×9，
/// 横向中心距 13.4、纵向 15（也就是辅助功能树里每格的 13×15）
enum IslandCalendarCardMetrics {
    /// 月历格的一格
    static let daySize: CGFloat = 9
    static let dayCornerRadius: CGFloat = 2.5
    /// 格与格之间：横向 4.4（中心距 13.4）、纵向 6（行距 15）
    static let dayColumnGap: CGFloat = 4.4
    static let dayRowGap: CGFloat = 6
    /// 今天那圈环的线宽：环里留 3×3 的空心
    static let todayRingWidth: CGFloat = 3
    /// 左边一栏和月历格之间
    static let columnSpacing: CGFloat = 8

    /// 行与行之间留多少。一个月最多六行（星期一行加上六行日子），紧凑卡片的内容区放不下时
    /// 把行间收紧——卡片的高度是定死的，放不下就得撑高整块板子
    static func rowGap(weekCount: Int, availableHeight: CGFloat) -> CGFloat {
        guard weekCount > 0 else { return dayRowGap }
        let rows = CGFloat(weekCount + 1)
        return min(dayRowGap, max(2, (availableHeight - daySize * rows) / CGFloat(weekCount)))
    }
}

/// 顶上那一行：左边天况（图标 + 中文），右边日期。天气行只在闸门放行时才建出来
private struct IslandCalendarTopLine: View {
    let dateText: String
    let showsWeather: Bool

    var body: some View {
        HStack(alignment: .center, spacing: 8) {
            if showsWeather {
                IslandCalendarWeatherLine()
            }
            Text(dateText)
                .font(.system(size: 9, weight: .medium))
                .foregroundStyle(IslandBoardStyle.iconTint)
                .lineLimit(1)
                .fixedSize()
                .layoutPriority(1)
        }
        .frame(height: 12, alignment: .leading)
    }
}

/// 「☀ 晴」：图标 + 中文天况（和天气卡片同一套翻译），粉色。一建这个视图才会去碰天气管理器，
/// 所以只在上面的闸门放行时才建；取不到数据时什么都不画，位置留着（不然时钟会上下跳）
private struct IslandCalendarWeatherLine: View {
    @ObservedObject private var weather = LockScreenWeatherManager.shared

    var body: some View {
        if let line {
            HStack(spacing: 4) {
                Image(systemName: line.symbol)
                    .font(.system(size: 9, weight: .semibold))
                Text(line.condition)
                    .font(.system(size: 9, weight: .medium))
            }
            .foregroundStyle(IslandBoardStyle.calendarWeatherTint)
            .lineLimit(1)
            .minimumScaleFactor(0.8)
        }
    }

    private var line: (symbol: String, condition: String)? {
        // 和气温行看同一个闸门：有温度才算拿到了天气，光有图标说明不算
        guard let snapshot = weather.snapshot, snapshot.showsWeather, snapshot.temperatureInfo != nil else { return nil }
        let condition = WeatherWidgetView.chineseCondition(for: snapshot.symbolName) ?? snapshot.description
        return (snapshot.symbolName, condition)
    }
}

/// 「▼ 2° ▲ 15°」：最低温浅蓝、最高温浅粉。只给得出当前温度时就只显示它。
/// 和天气行一样，只在闸门放行时才建
private struct IslandCalendarTemperatureLine: View {
    @ObservedObject private var weather = LockScreenWeatherManager.shared

    var body: some View {
        if let range {
            HStack(alignment: .firstTextBaseline, spacing: 10) {
                group(symbol: "arrowtriangle.down.fill", text: range.low, tint: IslandBoardStyle.calendarLowTemperatureTint)
                if let high = range.high {
                    group(symbol: "arrowtriangle.up.fill", text: high, tint: IslandBoardStyle.calendarHighTemperatureTint)
                }
            }
            .font(.system(size: 10, weight: .semibold))
            .monospacedDigit()
            .lineLimit(1)
            .fixedSize()
        }
    }

    private func group(symbol: String, text: String, tint: Color) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 4) {
            Image(systemName: symbol)
                .font(.system(size: 7, weight: .bold))
                // 三角形没有基线可言：把它的底边定在基线上，看着和数字的中心齐平
                .alignmentGuide(.firstTextBaseline) { $0[.bottom] }
            Text(text + "°")
                .foregroundStyle(tint)
        }
    }

    private var range: (low: String, high: String?)? {
        guard let snapshot = weather.snapshot, snapshot.showsWeather,
              let temperature = snapshot.temperatureInfo else { return nil }
        if let minimum = temperature.displayMinimum {
            return (minimum, temperature.displayMaximum)
        }
        return (temperature.displayCurrent, nil)
    }
}

/// 大时钟：小时和冒号白色、分钟橙色（NookX 真机实拍就是这样两色，不是整只橙）
private struct IslandCalendarClock: View {
    let now: Date

    var body: some View {
        let components = Calendar.current.dateComponents([.hour, .minute], from: now)
        let hour = String(format: "%02d", components.hour ?? 0)
        let minute = String(format: "%02d", components.minute ?? 0)
        HStack(alignment: .firstTextBaseline, spacing: 0) {
            Text(hour + ":")
                .foregroundStyle(.white)
            Text(minute)
                .foregroundStyle(IslandBoardStyle.calendarAccent)
        }
        .font(.system(size: 28, weight: .bold))
        .monospacedDigit()
        .lineLimit(1)
        .fixedSize()
        .frame(height: 30, alignment: .leading)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("现在 \(hour):\(minute)")
    }
}

private struct IslandCalendarWeatherLayout: View {
    let today: Date
    let now: Date
    let dateText: String
    let showsWeather: Bool
    let eventColors: [Date: Color]
    let nextEvent: IslandAgendaItem?

    var body: some View {
        HStack(alignment: .top, spacing: IslandCalendarCardMetrics.columnSpacing) {
            // 多出来的宽度都给左边一栏（下个日程的标题要用）
            IslandCalendarLeftColumn(
                today: today,
                now: now,
                dateText: dateText,
                showsWeather: showsWeather,
                nextEvent: nextEvent
            )
            IslandMonthGrid(today: today, eventColors: eventColors)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }
}

/// 左边一栏，从上到下：天况 + 日期、（空）时钟、（空）下个日程、气温。
/// 有富余的高度由两个 Spacer 均分——NookX 那张卡只有三样，时钟落在正中；这里多两行，
/// 天气和日程都在的时候只剩十来个点的空，哪一样没有就松一截
private struct IslandCalendarLeftColumn: View {
    let today: Date
    let now: Date
    let dateText: String
    let showsWeather: Bool
    let nextEvent: IslandAgendaItem?

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            IslandCalendarTopLine(dateText: dateText, showsWeather: showsWeather)
            Spacer(minLength: 4)
            IslandCalendarClock(now: now)
            Spacer(minLength: 4)
            if let nextEvent {
                IslandNextEventLine(event: nextEvent, now: now, today: today)
                    .frame(height: 12, alignment: .leading)
                if showsWeather {
                    Color.clear.frame(height: 3)
                }
            }
            if showsWeather {
                IslandCalendarTemperatureLine()
                    .frame(height: 11, alignment: .leading)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }
}

private struct IslandMonthGrid: View {
    let today: Date
    let eventColors: [Date: Color]

    private let calendar = Calendar.current
    private typealias M = IslandCalendarCardMetrics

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
        let weeks = self.weeks
        VStack(alignment: .leading, spacing: M.rowGap(weekCount: weeks.count, availableHeight: IslandWidgetBoard.compactContentHeight)) {
            HStack(spacing: M.dayColumnGap) {
                ForEach(Array(weekdaySymbols.enumerated()), id: \.offset) { index, symbol in
                    Text(symbol)
                        .font(.system(size: 6.5, weight: .semibold))
                        // 今天所在那一列的字是橙的，其余是灰的。NookX 真机实拍那天正好是周日，分不出它标的是
                        // 「周日」还是「今天所在列」；按今天所在列做——和格子里今天那圈描边是一个意思
                        .foregroundStyle(isTodayColumn(at: index) ? IslandBoardStyle.calendarAccent : IslandBoardStyle.hintTint)
                        .frame(width: M.daySize, height: M.daySize)
                }
            }
            ForEach(Array(weeks.enumerated()), id: \.offset) { _, week in
                HStack(spacing: M.dayColumnGap) {
                    ForEach(Array(week.enumerated()), id: \.offset) { _, day in
                        cell(for: day)
                    }
                }
            }
        }
        .accessibilityHidden(true)
    }

    /// 表头第 `index` 格是不是今天所在的那一列（月历永远画的是今天的月份）
    private func isTodayColumn(at index: Int) -> Bool {
        (calendar.component(.weekday, from: today) - calendar.firstWeekday + 7) % 7 == index
    }

    /// 一格：不在本月的留空；今天一圈浅绿的环；其余的日子过去是绿的、往后是深灰的。
    /// 有日程的格子中间点一个日历色的圆点（今天环里的空心只有 3 个点大，点也跟着小）
    @ViewBuilder
    private func cell(for day: Date) -> some View {
        let isToday = calendar.isDate(day, inSameDayAs: today)
        let inMonth = calendar.isDate(day, equalTo: today, toGranularity: .month)
        let eventColor = eventColors[calendar.startOfDay(for: day)]
        ZStack {
            if inMonth {
                if isToday {
                    RoundedRectangle(cornerRadius: M.dayCornerRadius, style: .continuous)
                        .strokeBorder(IslandBoardStyle.calendarDayToday, lineWidth: M.todayRingWidth)
                } else {
                    RoundedRectangle(cornerRadius: M.dayCornerRadius, style: .continuous)
                        .fill(day < today ? IslandBoardStyle.calendarDayPast : IslandBoardStyle.calendarDayFuture)
                }
            }
            // 只有本月的日子才点日程的圆点：首尾补齐的相邻月日子留空（它们的底色也是空的，单点一个彩点很怪）
            if inMonth, let eventColor {
                let diameter: CGFloat = isToday ? 3 : 5
                Circle()
                    .fill(eventColor)
                    .overlay(Circle().stroke(Color.black.opacity(0.35), lineWidth: 0.5))
                    .frame(width: diameter, height: diameter)
            }
        }
        .frame(width: M.daySize, height: M.daySize)
    }
}

/// 这一栏底部的下一个日程：日历色的小圆点、标题、时间。只有这一栏那么宽，标题放不下就截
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
        let timeText = self.timeText
        HStack(spacing: 5) {
            Circle()
                .fill(event.color)
                .frame(width: 5, height: 5)
            Text(event.title.isEmpty ? "未命名日程" : event.title)
                .lineLimit(1)
                .truncationMode(.tail)
            Spacer(minLength: 4)
            Text(timeText)
                .monospacedDigit()
                .lineLimit(1)
                .fixedSize()
        }
        .font(.system(size: 9.5, weight: .medium))
        .foregroundStyle(.white.opacity(0.85))
        .help(event.title.isEmpty ? "未命名日程，\(timeText)" : "\(event.title)，\(timeText)")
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
