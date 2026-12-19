import AppKit
import Defaults
import EventKit
import SwiftUI

// MARK: - 页面

/// 「功能增强 › 日历」点进来的页面：上游 `CalendarSettings` 那张旧式表单换成的行。
/// 段落顺序、键、禁用条件、连带动作都照上游；每段一个结构体，免得整页的泛型嵌套太深
struct IslandCalendarSections: View {
    var body: some View {
        VStack(alignment: .leading, spacing: 25) {
            IslandCalendarPermissionSection()
            IslandCalendarHomeSection()
            IslandCalendarEventListSection()
            IslandCalendarAllDaySection()
            IslandCalendarReminderSection()
            IslandCalendarReminderChipSection()
            IslandCalendarWidgetSection()
            IslandCalendarThirdPartySection()
            IslandCalendarSelectionSection()
        }
    }
}

// MARK: - 权限

/// 上游是「日历或提醒事项没授权，整页换成一段红字加两个按钮；都授权了才显示一张权限状态表」。
/// 这里不整页拦：没授权的那一项在第一行给「需要「xx」权限」+ 打开系统设置，其余的设置照常能看能改
private struct IslandCalendarPermissionSection: View {
    @ObservedObject private var calendarManager = CalendarManager.shared

    var body: some View {
        IslandLabeledSection("lock.shield", "权限") {
            IslandCard {
                if !calendarManager.hasCalendarAccess {
                    IslandInlineRow(title: "需要「日历」权限", info: "读日程要它；没授权时岛上和锁屏都不显示日程") {
                        IslandPillButton(title: "打开系统设置") {
                            Self.openPrivacyPane("Privacy_Calendars")
                        }
                    }
                }
                if !calendarManager.hasReminderAccess {
                    IslandInlineRow(title: "需要「提醒事项」权限", info: "读提醒要它；没授权时岛上不显示提醒，提醒实时活动也不出") {
                        IslandPillButton(title: "打开系统设置") {
                            Self.openPrivacyPane("Privacy_Reminders")
                        }
                    }
                }
                IslandInlineRow(title: "日历权限") {
                    status(calendarManager.calendarAuthorizationStatus)
                }
                IslandInlineRow(title: "提醒事项权限") {
                    status(calendarManager.reminderAuthorizationStatus)
                }
            }
        }
        // 上游一进页面就各查一次授权；系统还没问过的，这一步会弹出授权窗
        .onAppear {
            Task {
                await calendarManager.checkCalendarAuthorization()
                await calendarManager.checkReminderAuthorization()
            }
        }
    }

    /// 上游的「打开系统设置」：隐私与安全性里日历那一格（提醒事项那一格是同一个写法）
    private static func openPrivacyPane(_ pane: String) {
        if let settingsURL = URL(string: "x-apple.systempreferences:com.apple.preference.security?\(pane)") {
            NSWorkspace.shared.open(settingsURL)
        }
    }

    /// 一行里右边那段状态：一个圆点 + 一句话，已授权是绿的
    private func status(_ authorization: EKAuthorizationStatus) -> some View {
        let tint = Self.tint(for: authorization)
        return HStack(spacing: 5) {
            Circle().fill(tint).frame(width: 6, height: 6)
            Text(Self.text(for: authorization))
                .font(IslandTheme.Typography.rowStrong)
                .foregroundStyle(tint)
                .lineLimit(1)
        }
        .frame(height: IslandTheme.Metric.labelHeight)
    }

    private static func text(for authorization: EKAuthorizationStatus) -> String {
        switch authorization {
        case .fullAccess, .authorized: "完全访问"
        case .writeOnly: "仅写入"
        case .denied: "已拒绝"
        case .restricted: "受限"
        case .notDetermined: "未确定"
        @unknown default: "未知"
        }
    }

    private static func tint(for authorization: EKAuthorizationStatus) -> Color {
        switch authorization {
        case .fullAccess, .authorized: IslandCalendarStatusColor.green
        case .writeOnly: IslandCalendarStatusColor.yellow
        case .denied, .restricted: IslandCalendarStatusColor.red
        case .notDetermined: IslandTheme.Palette.secondaryText
        @unknown default: IslandTheme.Palette.secondaryText
        }
    }
}

// MARK: - 展开态

/// 展开后主页上的日历（上游没有标题的那一段）
private struct IslandCalendarHomeSection: View {
    @Default(.showCalendar) private var showCalendar
    @Default(.showCalendarBesideMusicPlayer) private var besidePlayer
    @Default(.showCalendarDatePicker) private var showDatePicker
    @Default(.calendarViewMode) private var viewMode
    @Default(.enableLyrics) private var enableLyrics

    var body: some View {
        IslandSection("展开态", icon: "calendar", reset: IslandReset([
            .init(.showCalendar), .init(.showCalendarBesideMusicPlayer),
            .init(.showCalendarDatePicker), .init(.calendarViewMode),
        ])) {
            IslandIconRow(
                tile: IslandTile("calendar", tint: .amber, size: 26, radius: 7),
                title: "显示日历",
                subtitle: "展开灵动岛后，主页上放一块日历"
            ) {
                IslandToggle(isOn: $showCalendar, label: "显示日历")
            }
            IslandToggleRow(
                title: "显示在播放器旁边",
                info: "关闭后整个主页都留给播放器；播放器隐藏时，日历仍会显示在这里",
                isOn: $besidePlayer,
                enabled: showCalendar
            )
            // 歌词和日历一起挤在主页时的一句提醒（条件照上游）
            if enableLyrics && besidePlayer {
                IslandCalendarCaption.underRow("歌词也已开启，因此两者共用刘海，歌词会缩到艺人名称下方的一行。")
            }
            IslandToggleRow(
                title: "显示日期选择器",
                info: "当主页只显示日历时，关闭后只显示当天的事件",
                isOn: $showDatePicker,
                enabled: showCalendar
            )
            // 三档视图，下面跟一句当前这一档的说明（上游的分段控件 + 说明）
            IslandStackedRow(title: "日历视图", enabled: showCalendar && showDatePicker) {
                VStack(alignment: .leading, spacing: 8) {
                    IslandSegmented(selection: $viewMode, options: CalendarViewMode.allCases, titles: \.displayName)
                    IslandCalendarCaption(text: viewMode.description)
                }
            }
        }
    }
}

// MARK: - 事件列表 / 全天事件

private struct IslandCalendarEventListSection: View {
    @Default(.hideCompletedReminders) private var hideCompleted
    @Default(.showFullEventTitles) private var showFullTitles
    @Default(.autoScrollToNextEvent) private var autoScroll

    var body: some View {
        IslandSection("事件列表", icon: "list.bullet", reset: IslandReset([
            .init(.hideCompletedReminders), .init(.showFullEventTitles), .init(.autoScrollToNextEvent),
        ])) {
            IslandToggleRow(title: "隐藏已完成的提醒", info: "做完打勾的提醒不再列在日程里", isOn: $hideCompleted)
            IslandToggleRow(title: "显示完整事件标题", info: "默认标题最多两行；开着就不限行数", isOn: $showFullTitles)
            IslandToggleRow(title: "自动滚动到下一个事件", info: "打开日历时自动滚到正在进行或下一个开始的日程", isOn: $autoScroll)
        }
    }
}

private struct IslandCalendarAllDaySection: View {
    @Default(.showCalendar) private var showCalendar
    @Default(.hideAllDayEvents) private var hideAllDay

    var body: some View {
        IslandSection("全天事件", icon: "sun.max", reset: IslandReset([.init(.hideAllDayEvents)])) {
            IslandToggleRow(
                title: "隐藏全天事件",
                info: "关掉它，全天的事件也会列进岛上的日历和提醒实时活动",
                isOn: $hideAllDay,
                enabled: showCalendar
            )
        }
    }
}

// MARK: - 提醒实时活动 / 锁屏提醒小组件

private struct IslandCalendarReminderSection: View {
    @Default(.enableReminderLiveActivity) private var enabled
    @Default(.reminderPresentationStyle) private var style
    @Default(.reminderLeadTime) private var leadMinutes
    @Default(.reminderSneakPeekDuration) private var sneakPeekDuration

    var body: some View {
        IslandSection("提醒实时活动", icon: "bell.badge", reset: IslandReset([
            .init(.enableReminderLiveActivity), .init(.reminderPresentationStyle),
            .init(.reminderLeadTime), .init(.reminderSneakPeekDuration),
        ])) {
            IslandIconRow(
                tile: IslandTile("bell.badge", tint: .coral, size: 26, radius: 7),
                title: "启用提醒实时活动",
                subtitle: "提醒快到点时，收起的刘海里出一张倒计时卡片"
            ) {
                IslandToggle(isOn: $enabled, label: "启用提醒实时活动")
            }
            IslandSegmentRow(
                title: "倒计时样式",
                info: "卡片上的倒计时画成圆环、数字，还是只写还剩几分钟",
                selection: $style,
                options: ReminderPresentationStyle.allCases,
                titles: \.displayName,
                enabled: enabled
            )
            IslandSliderRow(title: "提前通知", info: "提前多久开始提示", value: leadTime, range: 1...60, step: 1, enabled: enabled) {
                "\(Int($0)) 分钟"
            }
            IslandSliderRow(title: "快速预览时长", info: "提醒的速览在刘海下面停几秒", value: $sneakPeekDuration, range: 3...20, step: 1, enabled: enabled) {
                "\(Int($0)) 秒"
            }
        }
    }

    /// 上游这一根滑杆是 1–60 的整数（键是 Int），包成滑杆要的 Double
    private var leadTime: Binding<Double> {
        Binding(
            get: { Double(leadMinutes) },
            set: { leadMinutes = Int($0) }
        )
    }
}

private struct IslandCalendarReminderChipSection: View {
    @Default(.enableLockScreenReminderWidget) private var widgetEnabled
    @Default(.enableReminderLiveActivity) private var activityEnabled
    @Default(.lockScreenReminderChipStyle) private var chipStyle

    var body: some View {
        IslandSection("锁屏提醒小组件", icon: "lock.display", reset: IslandReset([
            .init(.enableLockScreenReminderWidget), .init(.lockScreenReminderChipStyle),
        ])) {
            IslandIconRow(
                tile: IslandTile("lock.display", tint: .indigo, size: 26, radius: 7),
                title: "显示锁屏提醒",
                subtitle: "锁屏上用一个小标签显示接下来的提醒"
            ) {
                IslandToggle(isOn: $widgetEnabled, label: "显示锁屏提醒")
            }
            // 上游叫 Chip color：这个标签用日程自己的颜色，还是一律白色
            IslandSegmentRow(
                title: "标签颜色",
                selection: $chipStyle,
                options: LockScreenReminderChipStyle.allCases,
                titles: \.localizedName,
                enabled: widgetEnabled && activityEnabled
            )
        }
    }
}

// MARK: - 日历小组件

/// 锁屏上天气胶囊旁边那一条日程（上游的 Calendar Widget 段）
private struct IslandCalendarWidgetSection: View {
    @ObservedObject private var calendarManager = CalendarManager.shared
    @Default(.lockScreenShowCalendarEvent) private var showEvent
    @Default(.lockScreenCalendarEventLookaheadWindow) private var lookahead
    @Default(.lockScreenCalendarSelectionMode) private var selectionMode
    @Default(.lockScreenSelectedCalendarIDs) private var selectedCalendarIDs
    @Default(.lockScreenShowCalendarCountdown) private var showCountdown
    @Default(.lockScreenShowCalendarEventEntireDuration) private var entireDuration
    @Default(.lockScreenShowCalendarEventAfterStartEnabled) private var afterStartEnabled
    @Default(.lockScreenShowCalendarEventAfterStartWindow) private var afterStartWindow
    @Default(.lockScreenShowCalendarTimeRemaining) private var showTimeRemaining
    @Default(.lockScreenShowCalendarStartTimeAfterBegins) private var showStartTimeAfterBegins

    /// 「事件开始后显示」的几档（上游是写死在选择器里的八个选项）
    private static let afterStartOptions: [(raw: String, title: String)] = [
        ("1m", "1 分钟"), ("5m", "5 分钟"), ("10m", "10 分钟"), ("15m", "15 分钟"),
        ("30m", "30 分钟"), ("45m", "45 分钟"), ("1h", "1 小时"), ("2h", "2 小时"),
    ]

    var body: some View {
        IslandSection("日历小组件", icon: "rectangle.on.rectangle", reset: IslandReset([
            .init(.lockScreenShowCalendarEvent),
            .init(.lockScreenCalendarEventLookaheadWindow),
            .init(.lockScreenCalendarSelectionMode),
            .init(.lockScreenSelectedCalendarIDs),
            .init(.lockScreenShowCalendarCountdown),
            .init(.lockScreenShowCalendarEventEntireDuration),
            .init(.lockScreenShowCalendarEventAfterStartEnabled),
            .init(.lockScreenShowCalendarEventAfterStartWindow),
            .init(.lockScreenShowCalendarTimeRemaining),
            .init(.lockScreenShowCalendarStartTimeAfterBegins),
        ])) {
            IslandIconRow(
                tile: IslandTile("rectangle.on.rectangle", tint: .sky, size: 26, radius: 7),
                title: "显示下一个日历事件",
                subtitle: "在锁屏的天气胶囊上面或下面显示下一个日程"
            ) {
                IslandToggle(isOn: $showEvent, label: "显示下一个日历事件")
            }
            IslandPopupRow(
                title: "显示接下来的事件",
                info: "只看这段时间内开始的日程",
                selection: $lookahead,
                options: calendarLookaheadOptions(IslandCalendarLookahead.allCases.map(\.rawValue), lookahead),
                titles: { IslandCalendarLookahead(rawValue: $0)?.title ?? $0 },
                enabled: showEvent
            )
            IslandToggleRow(
                title: "显示所有日历的事件",
                info: "关掉后只显示下面勾选的日历；这里的筛选和岛上日历的互不影响",
                isOn: usesAllCalendars,
                enabled: showEvent
            )
            if selectionMode != "all" {
                // 上游的「取消全选」是个链接样式的按钮，不受下面那几行的禁用影响
                IslandInlineRow(title: "要显示的日历") {
                    IslandPillButton(title: "取消全选") {
                        selectedCalendarIDs = []
                    }
                }
                ForEach(calendarManager.eventCalendars) { calendar in
                    IslandCalendarPickRow(
                        title: calendar.title,
                        dot: Color(calendar.color),
                        isOn: Binding(
                            get: { selectedCalendarIDs.contains(calendar.id) },
                            set: { isOn in
                                if isOn {
                                    selectedCalendarIDs.insert(calendar.id)
                                } else {
                                    selectedCalendarIDs.remove(calendar.id)
                                }
                            }
                        ),
                        enabled: showEvent
                    )
                }
            }
            detailRows
        }
    }

    /// 后面六行单独拆出来：一个 ViewBuilder 闭包里最多十个子视图
    @ViewBuilder
    private var detailRows: some View {
        IslandToggleRow(title: "显示倒计时", isOn: $showCountdown, enabled: showEvent)
        IslandToggleRow(
            title: "在整个持续时间内显示事件",
            info: "日程从开始到结束一直显示，不提前换成下一个",
            isOn: $entireDuration,
            enabled: showEvent
        )
        // 连带动作照上游：打开它就把「隐藏当前事件」关掉
        .onChange(of: entireDuration) { _, newValue in
            if newValue {
                Defaults[.lockScreenShowCalendarEventAfterStartEnabled] = false
            }
        }
        IslandToggleRow(
            title: "隐藏当前事件并显示下一个即将到来的事件",
            info: "正在进行的不占位置，直接显示下一个",
            isOn: $afterStartEnabled,
            enabled: showEvent && !entireDuration
        )
        IslandPopupRow(
            title: "事件开始后显示",
            info: "日程开始后还显示多久；要先关掉「在整个持续时间内显示事件」",
            selection: $afterStartWindow,
            options: Self.afterStartOptions.map(\.raw),
            titles: Self.afterStartTitle,
            enabled: showEvent && !entireDuration && afterStartEnabled
        )
        IslandToggleRow(title: "显示剩余时间", isOn: $showTimeRemaining, enabled: showEvent)
        IslandToggleRow(title: "事件开始后显示开始时间", isOn: $showStartTimeAfterBegins, enabled: showEvent)
    }

    /// 「显示所有日历的事件」：关掉时把现在读得到的事件日历先全部勾上（上游的写法）
    private var usesAllCalendars: Binding<Bool> {
        Binding(
            get: { selectionMode == "all" },
            set: { useAll in
                if useAll {
                    selectionMode = "all"
                } else {
                    selectionMode = "selected"
                    selectedCalendarIDs = Set(calendarManager.eventCalendars.map(\.id))
                }
            }
        )
    }

    /// 存的值不在八档里（旧版本留下的）时原样显示，不至于空白
    private static func afterStartTitle(_ raw: String) -> String {
        afterStartOptions.first { $0.raw == raw }?.title ?? raw
    }
}

// MARK: - 第三方日历

private struct IslandCalendarThirdPartySection: View {
    @Default(.enableThirdPartyCalendarApp) private var enabled
    @Default(.selectedCalendarApp) private var selectedApp
    @Default(.fantasticalDefaultView) private var fantasticalView

    var body: some View {
        IslandSection("第三方日历", icon: "arrow.up.forward.app", reset: IslandReset([
            .init(.enableThirdPartyCalendarApp), .init(.selectedCalendarApp), .init(.fantasticalDefaultView),
        ])) {
            IslandIconRow(
                tile: IslandTile("arrow.up.forward.app", tint: .purple, size: 26, radius: 7),
                title: "启用第三方日历应用启动",
                subtitle: "启用后，点击日程会用选定的第三方日历应用打开，而不是 Apple 日历"
            ) {
                IslandToggle(isOn: $enabled, label: "启用第三方日历应用启动")
            }
            if enabled {
                IslandPopupRow(
                    title: "日历应用",
                    info: "点了日程以后打开哪个日历应用",
                    selection: $selectedApp,
                    options: ThirdPartyCalendarApp.allCases,
                    titles: \.displayName
                )
                if selectedApp == .fantastical {
                    IslandPopupRow(
                        title: "默认视图",
                        info: "Fantastical 打开时进迷你视图还是完整日历",
                        selection: $fantasticalView,
                        options: FantasticalViewStyle.allCases,
                        titles: \.displayName
                    )
                }
            }
        }
    }
}

// MARK: - 选择日历

/// 岛上日历读哪些日历（和提醒列表）。按账户分组：账户那一行带一个「全选」开关，下面每个日历一行
private struct IslandCalendarSelectionSection: View {
    @ObservedObject private var calendarManager = CalendarManager.shared
    @Default(.showCalendar) private var showCalendar

    /// 按账户分组，账户名排序（上游的写法）
    private var accounts: [(name: String, calendars: [CalendarModel])] {
        let grouped = Dictionary(grouping: calendarManager.allCalendars, by: \.accountName)
        return grouped.keys.sorted().map { (name: $0, calendars: grouped[$0] ?? []) }
    }

    var body: some View {
        // 没有可列的日历（多半是还没授权）就不出这一段，免得剩一张空卡片
        if !accounts.isEmpty {
            IslandSection("选择日历", icon: "checklist", reset: IslandReset([
                // 选中状态是一个带关联值的枚举（.all / .selected(一堆 id)），比不了等号，
                // 只能走自定义的重置项。默认是「全部」：先写回键，再让 CalendarManager 把
                // 选中的列表、日程、锁屏日程跟着刷新一遍
                .init(
                    name: "calendarSelectionState",
                    isDefault: {
                        if case .all = Defaults[.calendarSelectionState] {
                            return true
                        }
                        return false
                    },
                    reset: {
                        Defaults[.calendarSelectionState] = .all
                        Task {
                            await calendarManager.setCalendarsSelected(calendarManager.allCalendars, isSelected: true)
                        }
                    }
                ),
            ])) {
                ForEach(Array(accounts.enumerated()), id: \.element.name) { index, account in
                    IslandCalendarPickRow(
                        title: account.name,
                        isOn: accountBinding(account.calendars),
                        enabled: showCalendar
                    )
                    // 账户之间空一条，中间不画点线
                    .padding(.top, index == 0 ? 0 : 10)
                    ForEach(account.calendars) { calendar in
                        IslandCalendarPickRow(
                            title: calendar.title,
                            dot: Color(calendar.color),
                            isOn: calendarBinding(calendar),
                            enabled: showCalendar
                        )
                    }
                }
                IslandCalendarCaption.footer("岛上日历显示哪些日历和提醒列表的内容。账户名右边的开关一次选中或取消这个账户下的全部。")
            }
        }
    }

    /// 账户那一行的开关：这个账户下的日历全选中了才是开；拨一下整组一起改（上游的写法）
    private func accountBinding(_ calendars: [CalendarModel]) -> Binding<Bool> {
        Binding(
            get: { calendars.allSatisfy { calendarManager.getCalendarSelected($0) } },
            set: { isSelected in
                Task {
                    await calendarManager.setCalendarsSelected(calendars, isSelected: isSelected)
                }
            }
        )
    }

    private func calendarBinding(_ calendar: CalendarModel) -> Binding<Bool> {
        Binding(
            get: { calendarManager.getCalendarSelected(calendar) },
            set: { isSelected in
                Task {
                    await calendarManager.setCalendarSelected(calendar, isSelected: isSelected)
                }
            }
        )
    }
}

// MARK: - 本页自己用的小零件

/// 状态文字用的三个系统色（主题里只有灰字，红黄绿这里自己定）
private enum IslandCalendarStatusColor {
    static let green = Color(islandHex: 0x34C759)
    static let yellow = Color(islandHex: 0xFFD60A)
    static let red = Color(islandHex: 0xFF453A)
}

/// 卡片里的小字说明：上游表单里行下面、控件下面、段下面的那行脚注。
/// 行自带 14 的上下留白，所以跟在行后面时要往上贴一点，看着像这一行的注
private struct IslandCalendarCaption: View {
    let text: String
    var top: CGFloat = 0
    var bottom: CGFloat = 0

    /// 紧跟在一行后面
    static func underRow(_ text: String) -> Self {
        Self(text: text, top: -6)
    }

    /// 卡片的最后一条：下面补上和行一样的留白
    static func footer(_ text: String) -> Self {
        Self(text: text, top: -4, bottom: IslandTheme.Metric.rowPadding)
    }

    var body: some View {
        Text(text)
            .font(IslandTheme.Typography.subtitle)
            .foregroundStyle(IslandTheme.Palette.secondaryText)
            .fixedSize(horizontal: false, vertical: true)
            .padding(.top, top)
            .padding(.bottom, bottom)
            .padding(.trailing, 8)
    }
}

/// 「选日历」用的行，右边一个开关：账户那一行是加粗的账户名（没有圆点），
/// 每个日历一行是日历颜色的圆点 + 名字。高 44，和别的行内行一样
private struct IslandCalendarPickRow: View {
    let title: String
    /// 日历在系统里的颜色；账户行没有
    var dot: Color?
    @Binding var isOn: Bool
    var enabled = true

    var body: some View {
        HStack(spacing: 12) {
            HStack(spacing: 8) {
                if let dot {
                    Circle().fill(dot).frame(width: 8, height: 8)
                }
                Text(title)
                    .font(dot == nil ? IslandTheme.Typography.rowStrong : IslandTheme.Typography.row)
                    .foregroundStyle(IslandTheme.Palette.text)
                    .lineLimit(1)
            }
            .frame(height: IslandTheme.Metric.labelHeight)
            Spacer(minLength: 12)
            IslandToggle(isOn: $isOn, label: title)
        }
        .frame(height: IslandTheme.Metric.rowPadding * 2 + IslandTheme.Metric.labelHeight)
        .opacity(enabled ? 1 : 0.55)
        .disabled(!enabled)
        .islandRowAnchor()
    }
}

/// 「显示接下来的事件」往后看多远。rawValue 是上游存进偏好的值，不能改；
/// 上游的选项名没走本地化（表单里显示的是英文），这里给中文名
private enum IslandCalendarLookahead: String, CaseIterable, Identifiable {
    case mins15 = "15m"
    case mins30 = "30m"
    case hour1 = "1h"
    case hours3 = "3h"
    case hours6 = "6h"
    case hours12 = "12h"
    case restOfDay = "rest_of_day"
    case allTime = "all_time"

    var id: String { rawValue }

    var title: String {
        switch self {
        case .mins15: "15 分钟"
        case .mins30: "30 分钟"
        case .hour1: "1 小时"
        case .hours3: "3 小时"
        case .hours6: "6 小时"
        case .hours12: "12 小时"
        case .restOfDay: "今天余下时间"
        case .allTime: "全部时间"
        }
    }
}

// MARK: - 搜索

extension IslandCalendarSections {
    /// 搜索用：每一行的标题（必须和行的 title 一字不差）和中文关键词
    static let searchEntries: [(title: String, keywords: [String])] = [
        ("显示日历", ["日历", "日程", "小组件", "主页"]),
        ("显示在播放器旁边", ["日历", "播放器", "主页", "音乐"]),
        ("显示日期选择器", ["日历", "日期", "切换日期", "月", "周"]),
        ("日历视图", ["日历", "视图", "三天", "周视图", "月视图"]),
        ("隐藏已完成的提醒", ["提醒", "完成", "日程"]),
        ("显示完整事件标题", ["日历", "标题", "截断", "换行"]),
        ("自动滚动到下一个事件", ["日历", "滚动", "下一个", "日程"]),
        ("隐藏全天事件", ["全天", "日历", "生日", "假日"]),
        ("启用提醒实时活动", ["提醒", "实时活动", "倒计时"]),
        ("倒计时样式", ["提醒", "圆环", "数字", "分钟", "倒计时"]),
        ("提前通知", ["提醒", "提前", "通知", "分钟"]),
        ("快速预览时长", ["提醒", "速览", "快速预览", "秒"]),
        ("显示锁屏提醒", ["锁屏", "提醒", "小组件"]),
        ("标签颜色", ["锁屏", "提醒", "标签", "芯片颜色"]),
        ("显示下一个日历事件", ["锁屏", "日历", "小组件", "日程", "天气"]),
        ("显示接下来的事件", ["锁屏", "日历", "小组件", "范围", "选择日历"]),
        ("显示所有日历的事件", ["锁屏", "日历", "小组件", "筛选", "选择日历"]),
        ("显示倒计时", ["锁屏", "日历", "小组件", "倒计时"]),
        ("在整个持续时间内显示事件", ["锁屏", "日历", "小组件", "进行中", "持续时间"]),
        ("隐藏当前事件并显示下一个即将到来的事件", ["锁屏", "日历", "小组件", "进行中", "下一个"]),
        ("事件开始后显示", ["锁屏", "日历", "小组件", "开始后", "时长"]),
        ("显示剩余时间", ["锁屏", "日历", "小组件", "剩余", "倒计时"]),
        ("事件开始后显示开始时间", ["锁屏", "日历", "小组件", "开始时间"]),
        ("启用第三方日历应用启动", ["第三方", "日历", "Fantastical", "Notion", "打开日程"]),
        ("日历应用", ["第三方", "日历", "Fantastical", "Notion Calendar"]),
        ("默认视图", ["Fantastical", "Notion", "第三方", "日历", "视图"]),
    ]
}

/// 存了一个档位里没有的值（旧版本留下的）时也把它列进去，不然设过的值回不去
private func calendarLookaheadOptions(_ options: [String], _ current: String) -> [String] {
    options.contains(current) ? options : options + [current]
}
