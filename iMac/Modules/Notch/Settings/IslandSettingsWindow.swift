import AppKit
import Defaults
import SwiftUI

// MARK: - 页面

/// 灵动岛主窗口左栏的一页。入口的名字、顺序、分组、图标、磁贴颜色都对着 NookX 的侧栏；
/// NookX 的「剪贴板」我们不收（iMac 有专门的剪贴板模块），「快捷键与手势」是 iMac 自己多出来的
enum IslandPage: String, CaseIterable, Identifiable {
    case dashboard
    case theme
    case appLauncher
    case fileShelf
    case smartAI
    case agents
    case soundDevices
    case flowSound
    case todo
    case pomodoro
    case quickLaunch
    case shortcuts
    case realtime
    case enhancements
    case keysGestures
    case general
    case help
    case guide

    var id: String { rawValue }

    /// 左栏里的分组，组与组之间留 10
    static let groups: [[IslandPage]] = [
        [.dashboard, .theme],
        [.appLauncher, .fileShelf, .smartAI, .agents, .soundDevices],
        [.flowSound, .todo, .pomodoro, .quickLaunch, .shortcuts],
        [.realtime, .enhancements],
        [.keysGestures, .general, .help, .guide],
    ]

    var title: String {
        switch self {
        case .dashboard: "主页"
        case .theme: "主题"
        case .appLauncher: "应用启动台"
        case .fileShelf: "文件暂存"
        case .smartAI: "智能协作"
        case .agents: "AI Agent"
        case .soundDevices: "声音与设备"
        case .flowSound: "流光声域"
        case .todo: "待办"
        case .pomodoro: "番茄钟"
        case .quickLaunch: "快捷启动"
        case .shortcuts: "快捷指令"
        case .realtime: "实时活动"
        case .enhancements: "功能增强"
        case .keysGestures: "快捷键与手势"
        case .general: "通用设置"
        case .help: "帮助与排查"
        case .guide: "新手引导"
        }
    }

    var symbol: String {
        switch self {
        case .dashboard: "house.fill"
        case .theme: "paintpalette.fill"
        case .appLauncher: "square.grid.3x3.fill"
        case .fileShelf: "folder.fill"
        case .smartAI: "wand.and.stars"
        case .agents: "cpu"
        case .soundDevices: "speaker.wave.3.fill"
        case .flowSound: "music.note.list"
        case .todo: "checklist"
        case .pomodoro: "timer"
        case .quickLaunch: "paperplane.fill"
        case .shortcuts: "bolt.fill"
        case .realtime: "bell.fill"
        case .enhancements: "puzzlepiece.fill"
        case .keysGestures: "keyboard"
        case .general: "gearshape.fill"
        case .help: "questionmark.circle.fill"
        case .guide: "book.fill"
        }
    }

    var tint: IslandTile.Tint {
        switch self {
        case .dashboard: .blue
        case .theme: .purple
        case .appLauncher: .teal
        case .fileShelf: .tan
        case .smartAI: .pink
        case .agents: .sky
        case .soundDevices: .coral
        case .flowSound: .magenta
        case .todo: .amber
        case .pomodoro: .tomato
        case .quickLaunch: .purple
        case .shortcuts: .indigo
        case .realtime: .bronze
        case .enhancements: .steel
        case .keysGestures: .aqua
        case .general: .gray
        case .help: .lavender
        case .guide: .mint
        }
    }

    var tile: IslandTile {
        IslandTile(symbol, tint: tint, size: 20, radius: 6)
    }
}

/// 还是上游表单样式的设置页（没换装的那些）。从新页面的列表点进去，左栏仍高亮它所属的页
struct IslandLegacyPage: Hashable {
    let tab: SettingsTab
    let title: String
    let symbol: String
    let tint: IslandTile.Tint
    let owner: IslandPage

    static let shelfDetails = IslandLegacyPage(tab: .shelf, title: "共享服务与 LocalSend", symbol: "tray.full", tint: .tan, owner: .fileShelf)
    /// 上游通用页里「刘海上的一行开关」那一节：悬停区外扩、悬浮胶囊的顶边距、空闲时隐藏、隐藏后悬停直接展开
    static let behaviourDetails = IslandLegacyPage(tab: .behaviour, title: "展开方式的更多设置", symbol: "cursorarrow.click", tint: .blue, owner: .dashboard)
    static let devicesDetails = IslandLegacyPage(tab: .devices, title: "设备提示的样式", symbol: "speaker.wave.2.fill", tint: .coral, owner: .soundDevices)

    /// 还没换装的三页。其余上游页签都搬成了新样式的子页（IslandDetailPage）
    static let all: [IslandLegacyPage] = [shelfDetails, behaviourDetails, devicesDetails]

    /// 某一页能进的旧式页（搜索跳转用）
    static func legacyPages(for tab: SettingsTab, owner: IslandPage) -> [IslandLegacyPage] {
        all.filter { $0.tab == tab && $0.owner == owner }
    }

    var tile: IslandTile {
        IslandTile(symbol, tint: tint, size: 26, radius: 7)
    }
}

/// 已经换成新样式、但从某一页的列表点进来的设置页（不在左栏里）。上游那一节一行一行搬过来的
struct IslandDetailPage: Hashable {
    let id: String
    let title: String
    let symbol: String
    let tint: IslandTile.Tint
    /// 从左栏哪一页进来（左栏高亮它）
    let owner: IslandPage

    static let hudDetails = IslandDetailPage(id: "hud", title: "HUD 与屏幕提示", symbol: "speaker.wave.2.fill", tint: .coral, owner: .soundDevices)
    static let appearanceDetails = IslandDetailPage(id: "appearance", title: "外形与尺寸", symbol: "paintpalette", tint: .purple, owner: .theme)
    static let batteryDetails = IslandDetailPage(id: "battery", title: "电池", symbol: "battery.100percent", tint: .green, owner: .enhancements)
    static let downloadsDetails = IslandDetailPage(id: "downloads", title: "下载进度", symbol: "arrow.down.circle.fill", tint: .teal, owner: .realtime)
    static let calendarDetails = IslandDetailPage(id: "calendar", title: "日历", symbol: "calendar", tint: .amber, owner: .enhancements)
    static let liveActivityDetails = IslandDetailPage(id: "liveActivities", title: "实时活动卡片", symbol: "bolt.badge.clock", tint: .bronze, owner: .realtime)
    static let timerDetails = IslandDetailPage(id: "timer", title: "计时器与闹钟", symbol: "timer", tint: .tomato, owner: .enhancements)
    static let notesDetails = IslandDetailPage(id: "notes", title: "笔记", symbol: "note.text", tint: .indigo, owner: .enhancements)
    static let lockScreenDetails = IslandDetailPage(id: "lockScreen", title: "锁屏", symbol: "lock.display", tint: .indigo, owner: .enhancements)
    static let screenAssistantDetails = IslandDetailPage(id: "screenAssistant", title: "屏幕助手", symbol: "rectangle.on.rectangle", tint: .aqua, owner: .enhancements)
    static let extensionsDetails = IslandDetailPage(id: "extensions", title: "第三方扩展", symbol: "puzzlepiece.extension", tint: .steel, owner: .enhancements)

    static let all = [
        hudDetails, appearanceDetails, batteryDetails, downloadsDetails, calendarDetails, liveActivityDetails,
        timerDetails, notesDetails, lockScreenDetails, screenAssistantDetails, extensionsDetails,
    ]

    /// 每个子页的内容（从上游表单一行一行搬来的那些段）
    @MainActor
    @ViewBuilder
    static func content(for page: IslandDetailPage) -> some View {
        switch page.id {
        case hudDetails.id: IslandHUDSections()
        case appearanceDetails.id: IslandAppearanceSections()
        case batteryDetails.id: IslandBatterySections()
        case downloadsDetails.id: IslandDownloadsSections()
        case calendarDetails.id: IslandCalendarSections()
        case liveActivityDetails.id: IslandLiveActivitySections()
        case timerDetails.id: IslandTimerSections()
        case notesDetails.id: IslandNotesSections()
        case lockScreenDetails.id: IslandLockScreenSections()
        case screenAssistantDetails.id: IslandScreenAssistantSections()
        case extensionsDetails.id: IslandExtensionsSections()
        default: EmptyView()
        }
    }

    /// 每个子页的搜索条目（各文件末尾的 searchEntries）
    static let searchSources: [(page: IslandDetailPage, entries: [(title: String, keywords: [String])])] = [
        (hudDetails, IslandHUDSections.searchEntries),
        (appearanceDetails, IslandAppearanceSections.searchEntries),
        (batteryDetails, IslandBatterySections.searchEntries),
        (downloadsDetails, IslandDownloadsSections.searchEntries),
        (calendarDetails, IslandCalendarSections.searchEntries),
        (liveActivityDetails, IslandLiveActivitySections.searchEntries),
        (timerDetails, IslandTimerSections.searchEntries),
        (notesDetails, IslandNotesSections.searchEntries),
        (lockScreenDetails, IslandLockScreenSections.searchEntries),
        (screenAssistantDetails, IslandScreenAssistantSections.searchEntries),
        (extensionsDetails, IslandExtensionsSections.searchEntries),
    ]
}

/// 主窗口此刻显示什么：左栏的一页、从某页点进来的一个新样式设置页，或一个旧式设置页
enum IslandRoute: Hashable {
    case page(IslandPage)
    case detail(IslandDetailPage)
    case legacy(IslandLegacyPage)

    var owner: IslandPage {
        switch self {
        case .page(let page): page
        case .detail(let detail): detail.owner
        case .legacy(let legacy): legacy.owner
        }
    }

    var title: String {
        switch self {
        case .page(let page): page.title
        case .detail(let detail): detail.title
        case .legacy(let legacy): legacy.title
        }
    }

    var symbol: String {
        switch self {
        case .page(let page): page.symbol
        case .detail(let detail): detail.symbol
        case .legacy(let legacy): legacy.symbol
        }
    }

    var tint: IslandTile.Tint {
        switch self {
        case .page(let page): page.tint
        case .detail(let detail): detail.tint
        case .legacy(let legacy): legacy.tint
        }
    }

    var saveName: String {
        switch self {
        case .page(let page): page.rawValue
        case .detail(let detail): "detail:" + detail.id
        case .legacy(let legacy): "legacy:" + legacy.tab.rawValue
        }
    }
}

// MARK: - 路由

extension Defaults.Keys {
    static let islandSettingsRoute = Key<String>("island.settings.route", default: IslandPage.dashboard.rawValue)
    static let islandSettingsSidebarCollapsed = Key<Bool>("island.settings.sidebarCollapsed", default: false)
}

/// 主窗口的路由：现在在哪一页、后退 / 前进各有哪些、左栏收没收起
@MainActor
final class IslandSettingsRouter: ObservableObject {
    static let shared = IslandSettingsRouter()

    @Published private(set) var route: IslandRoute
    @Published private(set) var backStack: [IslandRoute] = []
    @Published private(set) var forwardStack: [IslandRoute] = []
    @Published var sidebarCollapsed: Bool {
        didSet { Defaults[.islandSettingsSidebarCollapsed] = sidebarCollapsed }
    }
    @Published var searchText = "" {
        // 左栏收着的时候没法打字；有字进来（自测、粘贴）就先展开
        didSet {
            if !searchText.isEmpty, sidebarCollapsed {
                sidebarCollapsed = false
            }
        }
    }

    private init() {
        let saved = Defaults[.islandSettingsRoute]
        if let restored = Self.route(fromSavedName: saved) {
            route = restored
        } else {
            route = .page(.dashboard)
        }
        sidebarCollapsed = Defaults[.islandSettingsSidebarCollapsed]
    }

    var canGoBack: Bool { !backStack.isEmpty }
    var canGoForward: Bool { !forwardStack.isEmpty }

    /// 请求把内容滚回最顶上（引导页的「重新查看引导」用）；值本身没意义，变了就滚
    @Published var scrollTopRequest = 0

    /// 点左栏、点列表里的跳转、搜索选结果：记进历史（最多记 50 步）
    func go(to newRoute: IslandRoute) {
        guard newRoute != route else { return }
        backStack.append(route)
        if backStack.count > 50 { backStack.removeFirst() }
        forwardStack.removeAll()
        set(newRoute)
    }

    func back() {
        guard let previous = backStack.popLast() else { return }
        forwardStack.append(route)
        set(previous)
    }

    func forward() {
        guard let next = forwardStack.popLast() else { return }
        backStack.append(route)
        set(next)
    }

    var searchResults: [IslandSearchEntry] {
        IslandSearchIndex.results(for: searchText)
    }

    /// 上次停在哪：认 `IslandRoute.saveName` 的三种写法；再认几个已经换掉了的旧式页名，别让它们落回主页
    static func route(fromSavedName saved: String) -> IslandRoute? {
        if saved.hasPrefix("legacy:"), let legacy = IslandLegacyPage.all.first(where: { "legacy:" + $0.tab.rawValue == saved }) {
            return .legacy(legacy)
        }
        if saved.hasPrefix("detail:"), let detail = IslandDetailPage.all.first(where: { "detail:" + $0.id == saved }) {
            return .detail(detail)
        }
        // 已经换装的旧式页名：落到它的新去处
        if saved.hasPrefix("legacy:"), let tab = SettingsTab(rawValue: String(saved.dropFirst("legacy:".count))) {
            switch tab {
            case .hudAndOSD: return .detail(.hudDetails)
            case .appearance: return .detail(.appearanceDetails)
            case .battery: return .detail(.batteryDetails)
            case .downloads: return .detail(.downloadsDetails)
            case .calendar: return .detail(.calendarDetails)
            case .liveActivities: return .detail(.liveActivityDetails)
            case .timer: return .detail(.timerDetails)
            case .notes: return .detail(.notesDetails)
            case .lockScreen: return .detail(.lockScreenDetails)
            case .screenAssistant: return .detail(.screenAssistantDetails)
            case .extensions: return .detail(.extensionsDetails)
            case .media: return .page(.flowSound)
            case .general: return .page(.general)
            case .reminders: return .page(.realtime)
            default: break
            }
        }
        return IslandPage(rawValue: saved).map { IslandRoute.page($0) }
    }

    /// 按名字找一条路由：左栏页的原始值、`legacy:<上游页签>` 开头的旧式页，或 `detail:<id>` 开头的新样式子页
    func route(named name: String) -> IslandRoute? {
        if name.hasPrefix("legacy:") {
            let tab = String(name.dropFirst("legacy:".count))
            return IslandLegacyPage.all.first { $0.tab.rawValue == tab }.map { IslandRoute.legacy($0) }
        }
        if name.hasPrefix("detail:") {
            let id = String(name.dropFirst("detail:".count))
            return IslandDetailPage.all.first { $0.id == id }.map { IslandRoute.detail($0) }
        }
        return IslandPage(rawValue: name).map { IslandRoute.page($0) }
    }

    /// 打开一条搜索结果：换到那一页，把那一行滚到眼前并闪一下。旧式页的高亮走上游那套协调器
    func open(entry: IslandSearchEntry) {
        searchText = ""
        if let legacy = entry.legacy {
            go(to: .legacy(legacy))
            if let rowTitle = entry.rowTitle {
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.45) {
                    NotificationCenter.default.post(
                        name: SettingsHighlightCoordinator.highlightRequestNotification,
                        object: "\(legacy.tab.rawValue)|\(rowTitle)"
                    )
                }
            }
        } else {
            go(to: entry.detail.map { IslandRoute.detail($0) } ?? .page(entry.owner))
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) {
                IslandHighlight.shared.highlight(owner: entry.owner, title: entry.title)
            }
        }
    }

    private func set(_ newRoute: IslandRoute) {
        withAnimation(.easeInOut(duration: 0.18)) {
            route = newRoute
        }
        Defaults[.islandSettingsRoute] = newRoute.saveName
    }
}

// MARK: - 搜索与高亮

/// 请求「把某一页的某一行滚到眼前并闪一下」
@MainActor
final class IslandHighlight: ObservableObject {
    static let shared = IslandHighlight()

    struct Request: Equatable {
        let owner: IslandPage
        let title: String
        let token = UUID()
    }

    @Published var request: Request?

    func highlight(owner: IslandPage, title: String) {
        request = Request(owner: owner, title: title)
    }
}

/// 给一行挂上搜索高亮：标题就是它在页里的锚点
struct IslandSearchableModifier: ViewModifier {
    let title: String
    @ObservedObject private var highlight = IslandHighlight.shared
    @State private var flashing = false

    func body(content: Content) -> some View {
        content
            .id(title)
            .background(
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .fill(IslandTheme.Palette.accent.opacity(flashing ? 0.22 : 0))
            )
            .onChange(of: highlight.request) { _, request in
                guard let request, request.title == title else { return }
                flashing = true
                Task { @MainActor in
                    try? await Task.sleep(for: .seconds(1.8))
                    flashing = false
                }
            }
    }
}

extension View {
    func islandSearchable(_ title: String) -> some View {
        modifier(IslandSearchableModifier(title: title))
    }
}

/// 主窗口搜索的一条：写在哪个页（或哪个旧式页）、叫什么、还能按什么词搜到
struct IslandSearchEntry: Identifiable {
    let owner: IslandPage
    /// 在旧式页里时这是那一个旧式页
    let legacy: IslandLegacyPage?
    /// 行在新样式的子页里时这是那一个子页；左栏页上的行这里是 nil
    var detail: IslandDetailPage? = nil
    let title: String
    let keywords: [String]
    /// 在旧式页里时：那一行在上游表单里的英文标题（高亮请求按它找）
    let rowTitle: String?

    var id: String { "\(legacy?.tab.rawValue ?? detail?.id ?? owner.rawValue)-\(title)" }
}

enum IslandSearchIndex {
    /// 新式的行：标题就是页里那一行的标题。左栏各页自己写的那批在 IslandPageSearchEntries，
    /// 整页搬过来的那几页各自带一份 searchEntries（每条带着它所在的页），这里一起摊开
    static let newStyleEntries: [IslandSearchEntry] =
        IslandPageSearchEntries.entries
        + IslandRealtimeSections.searchEntries.map {
            IslandSearchEntry(owner: .realtime, legacy: nil, title: $0.title, keywords: $0.keywords, rowTitle: nil)
        }
        + IslandFlowSoundSections.searchEntries.map {
            IslandSearchEntry(owner: .flowSound, legacy: nil, title: $0.title, keywords: $0.keywords, rowTitle: nil)
        }
        + IslandGeneralSections.searchEntries.map {
            IslandSearchEntry(owner: .general, legacy: nil, title: $0.title, keywords: $0.keywords, rowTitle: nil)
        }
        + IslandDetailPage.searchSources.flatMap { source in
            source.entries.map {
                // 外形与尺寸那几段就嵌在主题页里，搜索直接落到主题页；它的子页只留给旧页签名的迁移
                IslandSearchEntry(owner: source.page.owner, legacy: nil, detail: source.page == .appearanceDetails ? nil : source.page, title: $0.title, keywords: $0.keywords, rowTitle: nil)
            }
        }

    /// 上游表单里的行，原样带过来，只留还在旧式页里的那些
    static let legacyEntries: [IslandSearchEntry] = SettingsSearchIndex.entries.compactMap { entry in
        guard let owner = legacyOwner(for: entry.tab) else { return nil }
        let legacy = IslandLegacyPage.legacyPages(for: entry.tab, owner: owner).first
        return IslandSearchEntry(
            owner: owner, legacy: legacy, title: entry.localizedTitle,
            keywords: entry.keywords + [entry.title], rowTitle: entry.title
        )
    }

    private static let allEntries: [IslandSearchEntry] = newStyleEntries + legacyEntries

    /// 哪些上游页签还是旧式页（搜索跳过去时直接开那一页）
    private static func legacyOwner(for tab: SettingsTab) -> IslandPage? {
        switch tab {
        case .shelf: .fileShelf
        case .behaviour: .dashboard
        case .devices: .soundDevices
        // 其余页签都已换成新样式的行（各页自带搜索条目），上游索引里它们的条目不再要
        case .appearance, .lockScreen, .media, .general, .extensions, .timer, .calendar, .hudAndOSD, .battery,
             .screenAssistant, .downloads, .shortcuts, .notes, .reminders, .liveActivities,
             .appearanceOverview, .gestures, .widgets, .imac, .about:
            nil
        }
    }

    static func results(for rawQuery: String) -> [IslandSearchEntry] {
        let query = rawQuery.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !query.isEmpty else { return [] }
        // 按「在哪 + 叫什么」去重；新式的行排在前面，同名的旧式行不会被挤掉
        var seen = Set<String>()
        return Array(allEntries.filter { entry in
            guard seen.insert(entry.id).inserted else { return false }
            return entry.title.localizedCaseInsensitiveContains(query)
                || entry.keywords.contains { $0.localizedCaseInsensitiveContains(query) }
        }.prefix(12))
    }
}

// MARK: - 窗口根

/// 灵动岛主窗口：左边栏（搜索 + 分组的入口 + 页脚），右边圆角面板（头部 + 滚动的内容）。
/// 恒深色，尺寸和布局对着 NookX 的主窗口
struct IslandSettingsWindowView: View {
    @ObservedObject private var router = IslandSettingsRouter.shared
    @Default(.islandSettingsWindowOpaque) private var windowOpaque
    @Default(.islandSettingsWindowFog) private var windowFog

    var body: some View {
        HStack(spacing: 0) {
            IslandSidebar()
            IslandPanel()
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .ignoresSafeArea(.container, edges: .top)
        // 「不透明背景」开着是纯色；关着是窗口底下的雾层材质，上面盖一层黑：
        // 雾层 0 时留一点底色免得什么都看不清，雾层 1 时和纯色一样实
        .background(
            windowOpaque
                ? IslandTheme.Palette.window
                : Color(islandHex: 0x161616).opacity(0.68 + 0.32 * min(max(windowFog, 0), 1))
        )
        .preferredColorScheme(.dark)
        .tint(IslandTheme.Palette.accent)
        .formStyle(.grouped)
        .animation(.smooth(duration: 0.24), value: router.sidebarCollapsed)
    }
}

// MARK: - 左栏

private struct IslandSidebar: View {
    @ObservedObject private var router = IslandSettingsRouter.shared
    @FocusState private var searchFocused: Bool

    private var collapsed: Bool { router.sidebarCollapsed }
    private var results: [IslandSearchEntry] { router.searchResults }

    var body: some View {
        VStack(spacing: 0) {
            top
            if router.searchText.isEmpty {
                navigation
            } else {
                searchResults
            }
            footer
        }
        .frame(width: collapsed ? IslandTheme.Metric.sidebarRailWidth : IslandTheme.Metric.sidebarWidth)
        .clipped()
    }

    // 搜索：红绿灯下面那一格。收起时只剩一个放大镜，点了展开并聚焦
    private var top: some View {
        Group {
            if collapsed {
                Button {
                    router.sidebarCollapsed = false
                    searchFocused = true
                } label: {
                    Image(systemName: "magnifyingglass")
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(IslandTheme.Palette.secondaryText)
                        .frame(width: 40, height: 30)
                        .background(Capsule().fill(IslandTheme.Palette.chrome))
                }
                .buttonStyle(IslandPressStyle())
                .frame(maxWidth: .infinity)
                .help("搜索")
                .accessibilityLabel("搜索")
                .padding(.top, 44)
            } else {
                HStack(spacing: 6) {
                    Image(systemName: "magnifyingglass")
                        .font(.system(size: 13))
                        .foregroundStyle(IslandTheme.Palette.secondaryText)
                    TextField("搜索", text: $router.searchText)
                        .textFieldStyle(.plain)
                        .font(IslandTheme.Typography.row)
                        .foregroundStyle(IslandTheme.Palette.text)
                        .focused($searchFocused)
                        .onSubmit { if let first = results.first { select(first) } }
                        .onExitCommand { if !router.searchText.isEmpty { router.searchText = "" } }
                    if !router.searchText.isEmpty {
                        Button {
                            router.searchText = ""
                        } label: {
                            Image(systemName: "xmark")
                                .font(.system(size: 9, weight: .bold))
                                .foregroundStyle(IslandTheme.Palette.secondaryText)
                                .frame(width: 17, height: 17)
                        }
                        .buttonStyle(IslandPressStyle())
                        .help("清除搜索")
                        .accessibilityLabel("清除搜索")
                    }
                }
                .padding(.horizontal, 8)
                .frame(height: 29)
                .background(RoundedRectangle(cornerRadius: 9, style: .continuous).fill(IslandTheme.Palette.field))
                .padding(.horizontal, 10)
                .padding(.top, 44)
                .accessibilityIdentifier("island.settings.search")
            }
        }
    }

    private var navigation: some View {
        ScrollView(.vertical) {
            VStack(alignment: .leading, spacing: 0) {
                ForEach(Array(IslandPage.groups.enumerated()), id: \.offset) { index, group in
                    VStack(spacing: 0) {
                        ForEach(group) { page in
                            row(page)
                        }
                    }
                    if index < IslandPage.groups.count - 1 {
                        Color.clear.frame(height: 10)
                    }
                }
            }
            .padding(.horizontal, 10)
            .padding(.top, 12)
            .padding(.bottom, 6)
        }
        .scrollIndicators(.hidden)
        .frame(maxHeight: .infinity)
    }

    private func row(_ page: IslandPage) -> some View {
        let selected = router.route.owner == page
        return Button {
            router.go(to: .page(page))
        } label: {
            HStack(spacing: 8) {
                if collapsed {
                    Spacer(minLength: 0)
                    page.tile
                    Spacer(minLength: 0)
                } else {
                    page.tile
                    Text(page.title)
                        .font(IslandTheme.Typography.sidebar)
                        .foregroundStyle(IslandTheme.Palette.text)
                        .lineLimit(1)
                    Spacer(minLength: 0)
                }
            }
            .padding(.horizontal, collapsed ? 0 : 10)
            .frame(height: 28)
            .frame(maxWidth: .infinity)
            .background(
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .fill(selected ? IslandTheme.Palette.selectedRow : Color.white.opacity(hoveringPage == page ? 0.06 : 0))
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(IslandPressStyle())
        .onHover { entered in
            if entered {
                hoveringPage = page
            } else if hoveringPage == page {
                hoveringPage = nil
            }
        }
        .animation(.easeOut(duration: 0.12), value: hoveringPage == page)
        .help(page.title)
        .accessibilityLabel(Text(page.title))
        .accessibilityAddTraits(selected ? .isSelected : [])
        .accessibilityIdentifier("island.nav.\(page.rawValue)")
    }

    @State private var hoveringPage: IslandPage?
    @State private var hoveringEntry: String?

    /// 搜索结果：换掉入口列表。磁贴 + 设置名（可两行）+ 它在哪一页
    private var searchResults: some View {
        ScrollView(.vertical) {
            VStack(alignment: .leading, spacing: 2) {
                ForEach(results) { entry in
                    Button {
                        select(entry)
                    } label: {
                        HStack(alignment: .top, spacing: 8) {
                            entry.owner.tile.padding(.top, 1)
                            VStack(alignment: .leading, spacing: 2) {
                                Text(entry.title)
                                    .font(IslandTheme.Typography.rowStrong)
                                    .foregroundStyle(IslandTheme.Palette.text)
                                    .fixedSize(horizontal: false, vertical: true)
                                Text(entry.legacy?.title ?? entry.detail?.title ?? entry.owner.title)
                                    .font(IslandTheme.Typography.caption)
                                    .foregroundStyle(IslandTheme.Palette.secondaryText)
                                    .lineLimit(1)
                            }
                            Spacer(minLength: 0)
                        }
                        .padding(.horizontal, 10)
                        .padding(.vertical, 6)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(
                            RoundedRectangle(cornerRadius: 8, style: .continuous)
                                .fill(Color.white.opacity(hoveringEntry == entry.id ? 0.06 : 0))
                        )
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(IslandPressStyle())
                    .onHover { entered in
                        if entered {
                            hoveringEntry = entry.id
                        } else if hoveringEntry == entry.id {
                            hoveringEntry = nil
                        }
                    }
                    .animation(.easeOut(duration: 0.12), value: hoveringEntry == entry.id)
                }
                if results.isEmpty {
                    Text("没有找到相关设置")
                        .font(IslandTheme.Typography.subtitle)
                        .foregroundStyle(IslandTheme.Palette.secondaryText)
                        .padding(.horizontal, 10)
                        .padding(.vertical, 10)
                }
            }
            .padding(.top, 12)
        }
        .scrollIndicators(.hidden)
        .frame(maxHeight: .infinity)
    }

    private func select(_ entry: IslandSearchEntry) {
        searchFocused = false
        router.open(entry: entry)
    }

    // 页脚：iMac 图标、名字、版本
    private var footer: some View {
        HStack(spacing: 8) {
            Image(nsImage: NSApp.applicationIconImage)
                .resizable()
                .frame(width: 32, height: 32)
            if !collapsed {
                VStack(alignment: .leading, spacing: 2) {
                    Text("iMac")
                        .font(.system(size: 13, weight: .bold))
                        .foregroundStyle(IslandTheme.Palette.text)
                    Text(Self.versionText)
                        .font(IslandTheme.Typography.caption)
                        .foregroundStyle(IslandTheme.Palette.secondaryText)
                        .lineLimit(1)
                }
            }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 16)
        .padding(.top, 14)
        .padding(.bottom, 10)
    }

    private static let versionText: String = {
        let info = Bundle.main.infoDictionary
        let version = info?["CFBundleShortVersionString"] as? String ?? ""
        let build = info?["CFBundleVersion"] as? String ?? ""
        return "v\(version) (\(build))"
    }()
}

// MARK: - 内容面板

private struct IslandPanel: View {
    @ObservedObject private var router = IslandSettingsRouter.shared
    @ObservedObject private var highlight = IslandHighlight.shared
    @StateObject private var legacyHighlight = SettingsHighlightCoordinator()
    /// 这一页的各段往上报的键：页头的「重置」用
    @State private var pageKeys: [IslandResetKey] = []

    var body: some View {
        ZStack(alignment: .top) {
            content
            // 内容从头下面滚过，在头的下沿渐隐
            LinearGradient(
                stops: [
                    .init(color: IslandTheme.Palette.panel, location: 0),
                    .init(color: IslandTheme.Palette.panel, location: 0.84),
                    .init(color: IslandTheme.Palette.panel.opacity(0), location: 1),
                ],
                startPoint: .top, endPoint: .bottom
            )
            .frame(height: IslandTheme.Metric.headerHeight + 12)
            .allowsHitTesting(false)
            header
        }
        .onPreferenceChange(IslandSectionKeysKey.self) { pageKeys = $0 }
        .background(
            RoundedRectangle(cornerRadius: IslandTheme.Metric.panelRadius, style: .continuous)
                .fill(IslandTheme.Palette.panel)
        )
        .clipShape(RoundedRectangle(cornerRadius: IslandTheme.Metric.panelRadius, style: .continuous))
        .padding(.top, IslandTheme.Metric.panelInset)
        .padding(.bottom, IslandTheme.Metric.panelInset)
        .padding(.trailing, IslandTheme.Metric.panelInset)
        .padding(.leading, router.sidebarCollapsed ? IslandTheme.Metric.panelInset : 0)
    }

    @ViewBuilder
    private var content: some View {
        switch router.route {
        case .page, .detail:
            // 换页就重头滚：整个滚动视图跟着路由换身份
            ScrollViewReader { proxy in
                ScrollView(.vertical) {
                    IslandScrollContent(route: router.route)
                        .id(IslandPageTopMarker.id)
                        .padding(.top, IslandTheme.Metric.contentTop)
                        .padding(.bottom, IslandTheme.Metric.contentBottom)
                        .padding(.horizontal, IslandTheme.Metric.columnInset)
                        .frame(maxWidth: .infinity, alignment: .topLeading)
                }
                .scrollIndicators(.visible, axes: .vertical)
                .id(router.route)
                .onChange(of: router.scrollTopRequest) { _, _ in
                    withAnimation(.smooth(duration: 0.3)) {
                        proxy.scrollTo(IslandPageTopMarker.id, anchor: .top)
                    }
                }
                .onChange(of: highlight.request) { _, request in
                    guard let request, request.owner == router.route.owner else { return }
                    withAnimation(.smooth(duration: 0.3)) {
                        proxy.scrollTo(request.title, anchor: .center)
                    }
                }
            }
        case .legacy(let legacy):
            // 上游的表单自己会滚，不能再包一层
            NavigationStack {
                SettingsForm(tab: legacy.tab) {
                    IslandLegacySectionContent(tab: legacy.tab)
                }
                .padding(.top, IslandTheme.Metric.headerHeight)
            }
            .id(legacy)
            .environmentObject(legacyHighlight)
            .scrollContentBackground(.hidden)
            .background(IslandTheme.Palette.panel)
        }
    }

    private var header: some View {
        HStack(spacing: 0) {
            navigationPill
            Spacer().frame(width: 12)
            IslandTile(router.route.symbol, tint: router.route.tint, size: 22, radius: 6)
            Spacer().frame(width: 10.5)
            Text(router.route.title)
                .font(IslandTheme.Typography.pageTitle)
                .foregroundStyle(IslandTheme.Palette.text)
                .lineLimit(1)
            Spacer(minLength: 12)
            IslandPageActions(route: router.route, keys: pageKeys, legacyHighlight: legacyHighlight)
        }
        .padding(.leading, 16)
        .padding(.trailing, 14)
        // 22 是从窗口顶边量的；面板自己离窗口顶 10，所以这里只留 12
        .padding(.top, 12)
        .frame(height: IslandTheme.Metric.headerHeight, alignment: .top)
        // 头部这一条的空白处把点击吃掉：不然会点穿到渐隐掉的那些行上
        .background(Color.clear.contentShape(Rectangle()))
    }


    /// [收起侧边栏 | 后退 | 前进]
    private var navigationPill: some View {
        HStack(spacing: 0) {
            pillButton("sidebar.leading", help: router.sidebarCollapsed ? "展开侧边栏" : "收起侧边栏") {
                router.sidebarCollapsed.toggle()
            }
            pillDivider
            pillButton("chevron.left", help: "后退", enabled: router.canGoBack) { router.back() }
                .keyboardShortcut("[", modifiers: .command)
            pillDivider
            pillButton("chevron.right", help: "前进", enabled: router.canGoForward) { router.forward() }
                .keyboardShortcut("]", modifiers: .command)
        }
        .frame(height: 31)
        .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(IslandTheme.Palette.chrome))
    }

    private func pillButton(_ symbol: String, help: String, enabled: Bool = true, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(enabled ? Color.white : Color(islandHex: 0x828284))
                .frame(width: 33.5, height: 31)
                .contentShape(Rectangle())
        }
        .buttonStyle(IslandPressStyle())
        .disabled(!enabled)
        .help(help)
        .accessibilityLabel(Text(help))
    }

    /// 一条 12 高的竖点线：先横着画再转 90°
    private var pillDivider: some View {
        IslandDottedLine()
            .frame(width: 12, height: 1)
            .rotationEffect(.degrees(90))
            .frame(width: 1, height: 12)
    }
}

// MARK: - 窗口

/// 灵动岛主窗口的宿主。岛上的齿轮、右键菜单、设置中心里的模块页、⌘, 都开它
@MainActor
final class IslandSettingsWindowController: NSWindowController, NSWindowDelegate {
    static let shared = IslandSettingsWindowController()

    static let windowIdentifier = "imac.island.settings"
    private var dockPolicyPushed = false

    private init() {
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: IslandTheme.Metric.windowWidth, height: IslandTheme.Metric.windowHeight),
            styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
            backing: .buffered,
            defer: false
        )
        super.init(window: window)
        window.title = "灵动岛设置"
        window.titlebarAppearsTransparent = true
        window.titleVisibility = .hidden
        window.appearance = NSAppearance(named: .darkAqua)
        // 不让「拖空白处」挪窗口：卡片行上的拖动排序要 mouseDown 落在行上（上游的设置窗口同理）。
        // 想挪窗口拖顶上红绿灯那一条
        window.isMovableByWindowBackground = false
        window.tabbingMode = .disallowed
        window.isReleasedWhenClosed = false
        window.collectionBehavior = [.managed, .participatesInCycle]
        window.minSize = NSSize(width: IslandTheme.Metric.minWindowWidth, height: IslandTheme.Metric.minWindowHeight)
        window.identifier = NSUserInterfaceItemIdentifier(Self.windowIdentifier)

        // 上游的通用 / HUD / 笔记等页声明了 @EnvironmentObject var vm，原版窗口也是这么注入的，缺了会崩
        let base = IslandSettingsWindowView()
        let root: AnyView
        if let delegate = NSApp.delegate as? AppDelegate {
            root = AnyView(base.environmentObject(delegate.vm))
        } else {
            root = AnyView(base)
        }
        let hosting = NSHostingView(rootView: root)
        hosting.translatesAutoresizingMaskIntoConstraints = true
        hosting.autoresizingMask = [.width, .height]
        // 雾层：系统材质垫在最底下，SwiftUI 的根视图在上面只盖一层半透明的黑
        let effect = NSVisualEffectView()
        effect.material = .hudWindow
        effect.state = .followsWindowActiveState
        effect.blendingMode = .behindWindow
        effect.wantsLayer = true
        effect.translatesAutoresizingMaskIntoConstraints = true
        effect.autoresizingMask = [.width, .height]
        effect.addSubview(hosting)
        window.contentView = effect
        hosting.frame = effect.bounds
        window.backgroundColor = .clear
        window.delegate = self
        // 窗口里按 ⌘, 还是开这个窗口（不然会开 iMac 的设置中心）；开「截图录屏时隐藏」时它也不该被截进去
        ModuleSettingsShortcut.install(for: window, moduleID: "notch")
        ScreenCaptureVisibilityManager.shared.register(window, scope: .panelsOnly)
        if !window.setFrameUsingName("IslandSettingsWindow") {
            window.center()
        }
        window.setFrameAutosaveName("IslandSettingsWindow")
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    /// 打开主窗口。给了页就先切过去
    func show(page: IslandPage? = nil) {
        if let page {
            IslandSettingsRouter.shared.go(to: .page(page))
        }
        guard let window else { return }
        // 设置窗口在的时候按常规 app 待遇：不然失焦后再点窗口会不响应。只压一次，关窗口时弹出来
        if !dockPolicyPushed {
            DockPolicyManager.shared.push()
            dockPolicyPushed = true
            if window.screen == nil { window.center() }
        }
        if window.isMiniaturized { window.deminiaturize(nil) }
        window.orderFrontRegardless()
        window.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
        // 别一打开就把光标搁进左栏的搜索框
        window.makeFirstResponder(window.contentView)
    }

    func windowWillClose(_ notification: Notification) {
        window?.saveFrame(usingName: "IslandSettingsWindow")
        // 搜索词留着的话，下次开着左栏收起的状态打开，会在图标栏里挤出结果行
        IslandSettingsRouter.shared.searchText = ""
        if dockPolicyPushed {
            DockPolicyManager.shared.pop()
            dockPolicyPushed = false
        }
    }
}

/// 滚动内容最顶上的那个锚点（内容根视图的 id）
enum IslandPageTopMarker {
    static let id = "island.page.top"
}

/// 滚动区里这一刻的内容：左栏的页，或从某页点进来的新样式子页
struct IslandScrollContent: View {
    let route: IslandRoute

    var body: some View {
        switch route {
        case .page(let page):
            IslandPageContent(page: page)
        case .detail(let page):
            IslandDetailContent(page: page)
        case .legacy:
            EmptyView()
        }
    }
}

/// 新样式子页的内容：上游那一节一行一行搬过来的
struct IslandDetailContent: View {
    let page: IslandDetailPage

    var body: some View {
        IslandDetailPage.content(for: page)
    }
}
