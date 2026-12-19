import Defaults
import SwiftUI

/// 灵动岛设置的一页（左边窄图标竖栏的一格）。对标 NookX 主窗口的侧栏：外观 · 小组件 · 实时通知 ·
/// 音乐 · 声音与设备 · 计时 · 日历 · 文件暂存 · 快捷键 · 通用 · 扩展。
/// 页内再分段，分段的 id 就是上游 `SettingsTab` 的原始值——搜索索引、深链、自测命令都按它找
enum IslandSettingsPage: String, CaseIterable, Identifiable {
    case appearance
    case widgets
    case notifications
    case music
    case devices
    case timer
    case calendar
    case shelf
    case shortcuts
    case general
    case extensions

    var id: String { rawValue }

    var title: String {
        switch self {
        case .appearance: return "外观"
        case .widgets: return "小组件"
        case .notifications: return "实时通知"
        case .music: return "音乐"
        case .devices: return "声音与设备"
        case .timer: return "计时"
        case .calendar: return "日历"
        case .shelf: return "文件暂存"
        case .shortcuts: return "快捷键"
        case .general: return "通用"
        case .extensions: return "扩展"
        }
    }

    var symbolName: String {
        switch self {
        case .appearance: return "paintpalette"
        case .widgets: return "square.grid.2x2"
        case .notifications: return "bell.badge"
        case .music: return "music.note"
        case .devices: return "speaker.wave.2"
        case .timer: return "timer"
        case .calendar: return "calendar"
        case .shelf: return "tray.full"
        case .shortcuts: return "keyboard"
        case .general: return "gearshape"
        case .extensions: return "puzzlepiece.extension"
        }
    }

    /// 页内分段。没写标题的用上游页签自己的标题
    var sections: [IslandSettingsSection] {
        switch self {
        case .appearance:
            return [
                .init(tab: .appearanceOverview, title: "概览"),
                .init(tab: .appearance, title: "外形与尺寸"),
                .init(tab: .behaviour, title: "展开与行为"),
            ]
        case .widgets:
            return [.init(tab: .widgets, title: "主页小组件"), .init(tab: .notes, title: "笔记")]
        case .notifications:
            return [
                .init(tab: .reminders, title: "日常关怀"),
                .init(tab: .liveActivities, title: "实时活动"),
                .init(tab: .battery, title: "电池"),
                .init(tab: .lockScreen, title: "锁屏"),
                .init(tab: .downloads, title: "下载"),
            ]
        case .music:
            return [.init(tab: .media)]
        case .devices:
            return [.init(tab: .devices), .init(tab: .hudAndOSD, title: "控制与 OSD")]
        case .timer:
            return [.init(tab: .timer)]
        case .calendar:
            return [.init(tab: .calendar)]
        case .shelf:
            return [.init(tab: .shelf)]
        case .shortcuts:
            return [.init(tab: .shortcuts, title: "快捷键"), .init(tab: .gestures, title: "手势")]
        case .general:
            return [.init(tab: .general)]
        case .extensions:
            return [.init(tab: .extensions), .init(tab: .screenAssistant, title: "屏幕助手")]
        }
    }

    /// 某个上游页签在哪一页里
    static func page(containing tab: SettingsTab) -> IslandSettingsPage? {
        allCases.first { page in page.sections.contains { $0.tab == tab } }
    }
}

/// 页内的一段：一个上游的设置页
struct IslandSettingsSection: Identifiable, Hashable {
    let tab: SettingsTab
    var title: String

    init(tab: SettingsTab, title: String? = nil) {
        self.tab = tab
        self.title = title ?? tab.title
    }

    var id: SettingsTab { tab }
}

/// 灵动岛设置的外壳：左边窄图标竖栏选页，页顶一条搜索，右边是当前页的内容。
/// 各页的内容还是上游的设置页（按 NookX 的分组重新归了页），外观页的概览是 iMac 自己的
struct IslandSettingsView: View {
    @State private var selectedPage: IslandSettingsPage = .appearance
    /// 每一页停在第几段（切走再回来还在原处）
    @State private var sectionByPage: [IslandSettingsPage: SettingsTab] = [:]
    @State private var searchText = ""
    @FocusState private var searchFocused: Bool
    @StateObject private var highlightCoordinator = SettingsHighlightCoordinator()
    @Default(.enableMinimalisticUI) private var enableMinimalisticUI

    /// 外部请求切到某个页签（object = SettingsTab 的原始值）：右键菜单、深链、自测命令都发它
    private static let selectTabNotification = Notification.Name("iMac.selectSettingsTab")

    var body: some View {
        HStack(spacing: 0) {
            rail
            Divider()
            VStack(spacing: 0) {
                searchField
                    .padding(.horizontal, 14)
                    .padding(.vertical, 10)
                Divider()
                ZStack(alignment: .top) {
                    content
                    searchOverlay
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .formStyle(.grouped)
        .environmentObject(highlightCoordinator)
        // 外部请求切页（object = 上游页签的原始值，或新外壳的页 id）：右键菜单、深链、自测命令都发它
        .onReceive(NotificationCenter.default.publisher(for: Self.selectTabNotification)) { note in
            guard let raw = note.object as? String else { return }
            if let tab = SettingsTab(rawValue: raw) {
                show(tab)
            } else if let page = IslandSettingsPage(rawValue: raw) {
                selectedPage = page
            }
        }
        #if DEBUG
        // 自测（settings.search / settings.searchpick）：往搜索框填字、选第一条结果
        .onReceive(NotificationCenter.default.publisher(for: Notification.Name("iMac.debug.islandSettingsSearch"))) { note in
            guard let query = note.object as? String else { return }
            searchText = query
            searchFocused = true
        }
        .onReceive(NotificationCenter.default.publisher(for: Notification.Name("iMac.debug.islandSettingsSearchPick"))) { _ in
            if let first = results.first { select(first) }
        }
        // 搜索框上有字时按 Esc 清空（下拉跟着收起）
        .onExitCommand {
            if !searchText.isEmpty { searchText = "" }
        }
        #endif
        // 外部请求高亮某一行的同时，也得先把那一页切出来
        .onReceive(NotificationCenter.default.publisher(for: SettingsHighlightCoordinator.highlightRequestNotification)) { note in
            guard let text = note.object as? String,
                  let separator = text.firstIndex(of: "|"),
                  let tab = SettingsTab(rawValue: String(text[..<separator])) else { return }
            show(tab)
        }
    }

    // MARK: 竖栏

    private var rail: some View {
        // 窗口不够高时竖栏自己滚（默认窗口高度放不下 11 页），滚动条要让人看得见还有底下还有
        ScrollView {
            VStack(spacing: 3) {
                ForEach(visiblePages) { page in
                    railItem(page)
                }
            }
            .padding(.vertical, 8)
            .padding(.horizontal, 6)
        }
        .scrollIndicators(.visible, axes: .vertical)
        .frame(width: 72)
    }

    private func railItem(_ page: IslandSettingsPage) -> some View {
        let isSelected = page == selectedPage
        return Button {
            selectedPage = page
        } label: {
            VStack(spacing: 5) {
                Image(systemName: page.symbolName)
                    .font(.system(size: 16, weight: .medium))
                Text(page.title)
                    .font(.system(size: 10))
                    .lineLimit(1)
                    .minimumScaleFactor(0.7)
            }
            .foregroundStyle(isSelected ? Color.accentColor : Color.secondary)
            .frame(maxWidth: .infinity)
            .frame(height: 46)
            .background(
                RoundedRectangle(cornerRadius: 9, style: .continuous)
                    .fill(Color.accentColor.opacity(isSelected ? 0.16 : 0))
            )
            .contentShape(RoundedRectangle(cornerRadius: 9, style: .continuous))
        }
        .buttonStyle(.plain)
        .help(page.title)
    }

    /// 极简界面下没有的页（计时 / 暂存 / 笔记 / 屏幕助手）不显示；一页里一段都不剩就整页不出
    private var visiblePages: [IslandSettingsPage] {
        IslandSettingsPage.allCases.filter { !visibleSections(of: $0).isEmpty }
    }

    private func visibleSections(of page: IslandSettingsPage) -> [IslandSettingsSection] {
        page.sections.filter { isTabVisible($0.tab) }
    }

    /// 极简界面下这几页不显示（和原来上游的设置窗口同一条规矩）
    private func isTabVisible(_ tab: SettingsTab) -> Bool {
        switch tab {
        case .timer, .screenAssistant, .shelf, .notes: return !enableMinimalisticUI
        default: return true
        }
    }

    // MARK: 内容

    @ViewBuilder
    private var content: some View {
        // 选中的页一页都不剩（极简界面一开）就退到第一页
        let page = visiblePages.contains(selectedPage) ? selectedPage : (visiblePages.first ?? .appearance)
        let sections = visibleSections(of: page)
        let current = sectionByPage[page].flatMap { tab in sections.first { $0.tab == tab } } ?? sections.first
        VStack(spacing: 0) {
            if let current, sections.count > 1 {
                Picker("分段", selection: Binding(
                    get: { current.tab },
                    set: { sectionByPage[page] = $0 }
                )) {
                    ForEach(sections) { section in
                        Text(section.title).tag(section.tab)
                    }
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .frame(maxWidth: 480)
                .padding(.vertical, 10)
                Divider()
            }
            if let current {
                // 自己的 NavigationStack：上游页面的 navigationTitle 留在这块内容里，
                // 不然会顶掉设置窗口标题栏上的「灵动岛」
                NavigationStack {
                    SettingsForm(tab: current.tab) {
                        IslandSettingsPageContent(tab: current.tab)
                    }
                }
                .id(current.tab)
            }
        }
    }

    // MARK: 搜索

    private var searchField: some View {
        HStack(spacing: 6) {
            Image(systemName: "magnifyingglass")
                .foregroundStyle(.secondary)
            TextField("搜索灵动岛设置", text: $searchText)
                .textFieldStyle(.plain)
                .focused($searchFocused)
                .onSubmit { if let first = results.first { select(first) } }
            if !searchText.isEmpty {
                Button {
                    searchText = ""
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .foregroundStyle(.secondary)
                }
                .buttonStyle(.plain)
                .help("清除搜索")
            }
        }
        .padding(.horizontal, 8)
        .frame(height: 26)
        .background(RoundedRectangle(cornerRadius: 7, style: .continuous).fill(Ink.pill.color))
        .overlay {
            RoundedRectangle(cornerRadius: 7, style: .continuous)
                .strokeBorder(searchFocused ? Color.accentColor.opacity(0.6) : Ink.hairline.color, lineWidth: 1)
        }
    }

    /// 按标题、当前语言的译文、关键字搜；只留当前界面上找得到的页签
    private var results: [SettingsSearchEntry] {
        let query = searchText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !query.isEmpty else { return [] }
        return Array(SettingsSearchIndex.entries
            .filter { entry in isTabVisible(entry.tab) }
            .filter { entry in
                entry.title.localizedCaseInsensitiveContains(query)
                    || entry.localizedTitle.localizedCaseInsensitiveContains(query)
                    || entry.keywords.contains { $0.localizedCaseInsensitiveContains(query) }
            }
            .prefix(10))
    }

    /// 有搜索结果时：一层透明的罩子盖住设置内容（点它收起下拉），上面浮着结果列表。
    /// 结果只算一次再传下去，不然每画一行都要把 270 多条索引重新过滤一遍
    @ViewBuilder
    private var searchOverlay: some View {
        let items = results
        if !items.isEmpty {
            ZStack(alignment: .top) {
                Color.clear
                    .contentShape(Rectangle())
                    .onTapGesture { searchText = "" }
                searchResults(items)
            }
        }
    }

    private func searchResults(_ items: [SettingsSearchEntry]) -> some View {
        ScrollView {
            VStack(spacing: 0) {
                ForEach(Array(items.enumerated()), id: \.element.id) { index, entry in
                    Button {
                        select(entry)
                    } label: {
                        HStack(spacing: 10) {
                            Image(systemName: entry.tab.systemImage)
                                .font(.system(size: 12, weight: .semibold))
                                .foregroundStyle(.secondary)
                                .frame(width: 18)
                            VStack(alignment: .leading, spacing: 2) {
                                Text(entry.localizedTitle)
                                    .lineLimit(1)
                                Text(resultsPath(of: entry))
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                                    .lineLimit(1)
                            }
                            Spacer(minLength: 0)
                        }
                        .padding(.horizontal, 12)
                        .padding(.vertical, 7)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    if index < items.count - 1 {
                        Divider()
                            .padding(.leading, 40)
                    }
                }
            }
        }
        // 窗口再矮也放得下：超出就滚
        .frame(maxHeight: 360)
        // 系统标准的浮层质感：压在设置内容上也读得清
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .strokeBorder(Ink.hairline.color, lineWidth: 1)
        }
        .shadow(color: Ink.cardShadow.color, radius: 12, y: 6)
        .padding(.horizontal, 14)
        .padding(.top, 4)
        .zIndex(1)
    }

    /// 搜索结果里标出来它在哪：「页 › 分段」
    private func resultsPath(of entry: SettingsSearchEntry) -> String {
        guard let page = IslandSettingsPage.page(containing: entry.tab),
              let section = page.sections.first(where: { $0.tab == entry.tab }) else { return "" }
        return page.sections.count > 1 ? "\(page.title) › \(section.title)" : page.title
    }

    private func select(_ entry: SettingsSearchEntry) {
        highlightCoordinator.focus(on: entry)
        show(entry.tab)
        searchText = ""
        searchFocused = false
    }

    private func show(_ tab: SettingsTab) {
        guard let page = IslandSettingsPage.page(containing: tab) else { return }
        selectedPage = page
        sectionByPage[page] = tab
    }
}

/// 外观 › 展开与行为：上游通用页里「刘海上的一行开关」那一节（悬停展开 / 悬停时长 / 动画速度 /
/// 触感 / 外接屏形态 / 顶边距…），对标 NookX 的「展开与动画」，放在外观页里比埋在通用页里好找
struct IslandBehaviourSettingsPage: View {
    var body: some View {
        Form {
            AtollGeneralSettings(embedded: true, highlightTab: .behaviour).NotchBehaviour()
        }
        .formStyle(.grouped)
    }
}

/// 快捷键 › 手势：上游通用页里的手势那一节，和键盘快捷键放在一起
struct IslandGesturesSettingsPage: View {
    var body: some View {
        Form {
            AtollGeneralSettings(embedded: true, highlightTab: .gestures).gestureControls()
        }
        .formStyle(.grouped)
    }
}

/// 某一段的内容：外观概览 / 展开与行为 / 手势是 iMac 自己的页（后两页里装的是上游通用页的两节），
/// 其余是上游的设置页
struct IslandSettingsPageContent: View {
    let tab: SettingsTab

    var body: some View {
        switch tab {
        case .appearanceOverview:
            IslandAppearanceOverviewPage()
        case .behaviour:
            IslandBehaviourSettingsPage()
        case .gestures:
            IslandGesturesSettingsPage()
        case .widgets:
            IslandWidgetsSettingsPage()
        case .general:
            AtollGeneralSettings(embedded: true)
        case .liveActivities:
            LiveActivitiesSettings()
        case .appearance:
            Appearance()
        case .lockScreen:
            LockScreenSettings()
        case .media:
            Media()
        case .devices:
            DevicesSettingsView()
        case .extensions:
            ExtensionsSettingsView()
        case .timer:
            TimerSettings()
        case .calendar:
            CalendarSettings()
        case .hudAndOSD:
            HUDAndOSDSettingsView()
        case .battery:
            Charge()
        case .screenAssistant:
            ScreenAssistantSettings()
        case .downloads:
            Downloads()
        case .shelf:
            Shelf()
        case .shortcuts:
            Shortcuts()
        case .notes:
            NotesSettingsView()
        case .reminders:
            IslandRemindersSettingsView()
        case .imac, .about:
            // iMac 的工作台和关于页由设置窗口自己的「通用」「关于与更新」承担
            EmptyView()
        }
    }
}
