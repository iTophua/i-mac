import Defaults
import SwiftUI

// 实时活动页的各个段落，搬自旧式页 IslandRemindersSettingsView（「关怀提醒与免打扰」）：
// 日常关怀（喝水 / 久坐 / 入睡 / 下班的完整设置）、通知与声音、免打扰、快捷指令与链接；最底下留着这一页原有的「更多」入口

/// 实时活动页：日常关怀 + 通知与声音 + 免打扰 + 快捷指令与链接 + 更多
struct IslandRealtimeSections: View {
    var body: some View {
        VStack(alignment: .leading, spacing: 25) {
            ReminderCareSection()
            ReminderNotificationSection()
            ReminderDoNotDisturbSection()
            ReminderLiveAPISection()
            ReminderMoreSection()
        }
    }
}

// MARK: - 日常关怀

/// 喝水 / 久坐 / 入睡 / 下班：每一项是一个带磁贴的行，开着时右边多出间隔 / 时长 / 时间，下面跟着它自己的细项
private struct ReminderCareSection: View {
    /// 「今天已喝」的杯数记在这里（点通知上的「喝了一杯」累加，过了当天清零）
    @ObservedObject private var care = CareReminderScheduler.shared

    @Default(.careWaterEnabled) private var waterEnabled
    @Default(.careWaterInterval) private var waterInterval
    @Default(.careWaterStart) private var waterStart
    @Default(.careWaterEnd) private var waterEnd
    @Default(.careSedentaryEnabled) private var sedentaryEnabled
    @Default(.careSedentaryMinutes) private var sedentaryMinutes
    @Default(.careSleepEnabled) private var sleepEnabled
    @Default(.careSleepTime) private var sleepTime
    @Default(.careOffWorkEnabled) private var offWorkEnabled
    @Default(.careOffWorkTime) private var offWorkTime

    /// 上游给的几档分钟数：喝水间隔和久坐时长都是这几档
    private static let minuteChoices = [30, 45, 60, 90, 120]

    var body: some View {
        IslandSection("日常关怀", icon: "cup.and.saucer.fill", reset: IslandReset([
            .init(.careWaterEnabled), .init(.careWaterInterval), .init(.careWaterStart), .init(.careWaterEnd),
            .init(.careSedentaryEnabled), .init(.careSedentaryMinutes),
            .init(.careSleepEnabled), .init(.careSleepTime),
            .init(.careOffWorkEnabled), .init(.careOffWorkTime),
        ])) {
            ReminderCareRow(
                tile: IslandTile("cup.and.saucer.fill", tint: .sky, size: 26, radius: 7),
                title: "喝水提醒",
                subtitle: "按时隔提醒喝水，点通知上的「喝了一杯」会记数",
                isOn: $waterEnabled
            ) {
                IslandMenuPicker(
                    title: "喝水间隔",
                    selection: $waterInterval,
                    options: Self.withCurrent(Self.minuteChoices, current: waterInterval),
                    label: { "\($0) 分钟" },
                    width: 110
                )
            }
            waterDetails
            ReminderCareRow(
                tile: IslandTile("chair.lounge.fill", tint: .green, size: 26, radius: 7),
                title: "久坐提醒",
                subtitle: "键鼠一直在动就算连续坐着，离开 5 分钟以上重新计时",
                isOn: $sedentaryEnabled
            ) {
                ReminderStepper(
                    title: "连续坐下超过",
                    choices: Self.withCurrent(Self.minuteChoices, current: sedentaryMinutes),
                    value: $sedentaryMinutes
                )
            }
            ReminderCareRow(
                tile: IslandTile("moon.zzz.fill", tint: .indigo, size: 26, radius: 7),
                title: "入睡提醒",
                subtitle: "到点提醒该睡了",
                isOn: $sleepEnabled
            ) {
                ReminderTimePicker("提醒时间", minutes: $sleepTime)
            }
            ReminderCareRow(
                tile: IslandTile("briefcase.fill", tint: .amber, size: 26, radius: 7),
                title: "下班提醒",
                subtitle: "下班前半小时和到点各提醒一次",
                isOn: $offWorkEnabled
            ) {
                ReminderTimePicker("下班时间", minutes: $offWorkTime)
            }
            ReminderFootnote(text: "都走下面的通知设置（胶囊、卡片或贴在刘海两侧），也受免打扰约束")
        }
    }

    /// 喝水开着时才出来的两行：提醒的时段、今天喝了几杯
    @ViewBuilder private var waterDetails: some View {
        if waterEnabled {
            IslandInlineRow(title: "提醒时段", info: "喝水提醒只在这个时段里出；结束早于开始就是跨夜，起止相同算一整天") {
                ReminderTimeRange("提醒时段", start: $waterStart, end: $waterEnd)
            }
            IslandInlineRow(title: "今天已喝", info: "点通知上的「喝了一杯」加一，过了当天自动清零") {
                Text("\(care.glassesToday) 杯")
                    .font(IslandTheme.Typography.rowStrong)
                    .foregroundStyle(IslandTheme.Palette.text)
                    .monospacedDigit()
            }
        }
    }

    /// 固定几档之外，把现在设的那个也列上（旧页能设的值不一定在档里），不然设过的值回不去
    private static func withCurrent(_ choices: [Int], current: Int) -> [Int] {
        choices.contains(current) ? choices : (choices + [current]).sorted()
    }
}

/// 关怀的一项：磁贴 + 名字 + 说明，右边是开着时才出来的控件（间隔 / 时长 / 时间）和开关。
/// 单独成一个视图，别让整段的泛型嵌得太深（太深了 SwiftUI 实例化类型时会爆栈）
private struct ReminderCareRow<Trailing: View>: View {
    let tile: IslandTile
    let title: String
    let subtitle: String
    @Binding var isOn: Bool
    @ViewBuilder let control: () -> Trailing

    var body: some View {
        IslandIconRow(tile: tile, title: title, subtitle: subtitle) {
            if isOn {
                control()
                    .padding(.trailing, 4)
            }
            IslandToggle(isOn: $isOn, label: title)
        }
    }
}

/// 步进器：28 高的深灰圆角块（和弹出块一个样子），两端是「−」「+」，中间是当前值。
/// 只在 `choices` 给的几档里上下走，走到头那一端的按钮灰掉
private struct ReminderStepper: View {
    /// 读给辅助功能听的名字
    let title: String
    let choices: [Int]
    @Binding var value: Int

    var body: some View {
        HStack(spacing: 0) {
            stepButton("minus", help: "调短", enabled: index > 0, delta: -1)
            Text("\(value) 分钟")
                .font(IslandTheme.Typography.rowStrong)
                .foregroundStyle(IslandTheme.Palette.text)
                .monospacedDigit()
                .lineLimit(1)
                .frame(minWidth: 54)
            stepButton("plus", help: "调长", enabled: index < choices.count - 1, delta: 1)
        }
        .frame(height: IslandTheme.Metric.popupHeight)
        .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(IslandTheme.Palette.popup))
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text(title))
        .accessibilityValue(Text("\(value) 分钟"))
        .accessibilityAdjustableAction { direction in
            switch direction {
            case .increment: nudge(1)
            case .decrement: nudge(-1)
            @unknown default: break
            }
        }
    }

    /// 现值在第几档；不在档里（调用方会把现值补进档里，这里只是兜底）当最底下那档
    private var index: Int {
        choices.firstIndex(of: value) ?? 0
    }

    private func nudge(_ delta: Int) {
        let next = index + delta
        guard choices.indices.contains(next) else { return }
        value = choices[next]
    }

    private func stepButton(_ symbol: String, help: String, enabled: Bool, delta: Int) -> some View {
        Button {
            nudge(delta)
        } label: {
            Image(systemName: symbol)
                .font(.system(size: 11, weight: .bold))
                .foregroundStyle(enabled ? IslandTheme.Palette.buttonText : IslandTheme.Palette.secondaryText)
                .frame(width: 26, height: IslandTheme.Metric.popupHeight)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(!enabled)
        .help(help)
        .accessibilityHidden(true)
    }
}

/// 「HH:mm 至 HH:mm」：两个只挑小时分钟的日期选择器，中间一个「至」。两头存的都是当天的分钟数
private struct ReminderTimeRange: View {
    /// 读给辅助功能听的名字（这一行的标题）
    let label: String
    @Binding var start: Int
    @Binding var end: Int

    init(_ label: String, start: Binding<Int>, end: Binding<Int>) {
        self.label = label
        self._start = start
        self._end = end
    }

    var body: some View {
        HStack(spacing: 8) {
            ReminderTimePicker("\(label)从", minutes: $start)
            Text("至")
                .font(IslandTheme.Typography.row)
                .foregroundStyle(IslandTheme.Palette.secondaryText)
            ReminderTimePicker("\(label)到", minutes: $end)
        }
    }
}

/// 只挑小时分钟的日期选择器（上游原来的控件，标签藏起来）。值是当天的分钟数，按系统的写法显示成 HH:mm
private struct ReminderTimePicker: View {
    let label: String
    @Binding var minutes: Int

    init(_ label: String, minutes: Binding<Int>) {
        self.label = label
        self._minutes = minutes
    }

    var body: some View {
        DatePicker(
            label,
            selection: Binding(
                get: { Self.date(fromMinutes: minutes) },
                set: { minutes = IslandDoNotDisturb.minutesSinceMidnight($0) }
            ),
            displayedComponents: .hourAndMinute
        )
            .labelsHidden()
            .datePickerStyle(.compact)
            .fixedSize()
    }

    /// 分钟数 → 日期选择器要的 Date：拿今天当那天，避开固定参考日的夏令时空档（照上游）。
    /// 存的值满了一天（旧页能选的 24:00 存成 1440）就折回当天的钟点
    private static func date(fromMinutes minutes: Int) -> Date {
        let calendar = Calendar.current
        let total = minutes % (24 * 60)
        return calendar.date(
            bySettingHour: total / 60,
            minute: total % 60,
            second: 0,
            of: calendar.startOfDay(for: Date())
        ) ?? Date()
    }
}

/// 卡片底下的那句说明（上游分区的页脚）
private struct ReminderFootnote: View {
    let text: String

    var body: some View {
        Text(text)
            .font(IslandTheme.Typography.subtitle)
            .foregroundStyle(IslandTheme.Palette.secondaryText)
            .fixedSize(horizontal: false, vertical: true)
            .padding(.top, 12)
            .padding(.bottom, 16)
    }
}

// MARK: - 通知与声音

/// 统一通知的总开关、呈现方式、停留、提示音、音量和试发
private struct ReminderNotificationSection: View {
    @Default(.islandNotificationsEnabled) private var enabled
    @Default(.islandNotificationPresentation) private var presentation
    @Default(.islandNotificationDuration) private var duration
    @Default(.islandNotificationSound) private var sound
    @Default(.islandNotificationVolume) private var volume
    /// 免打扰的状态（每日时段在这里，手动开关是个偏好键）：开着时「发一条试试」灰掉
    @ObservedObject private var doNotDisturb = IslandDoNotDisturb.shared
    /// `IslandDoNotDisturb` 读手动开关时直接读偏好、不发变更通知；这一段自己观察这个键，手动开了 / 关了才重绘
    @Default(.islandDoNotDisturbManual) private var doNotDisturbManual

    /// 系统自带的提示音（/System/Library/Sounds 里的那些）
    private static let systemSounds = [
        "Basso", "Blow", "Bottle", "Frog", "Funk", "Glass", "Hero", "Morse",
        "Ping", "Pop", "Purr", "Sosumi", "Submarine", "Tink",
    ]
    private static let durations: [Double] = [4, 6, 8, 12]

    var body: some View {
        IslandSection("通知与声音", icon: "bell.fill", reset: IslandReset([
            .init(.islandNotificationsEnabled), .init(.islandNotificationPresentation),
            .init(.islandNotificationDuration), .init(.islandNotificationSound), .init(.islandNotificationVolume),
        ])) {
            IslandToggleRow(title: "在灵动岛上显示通知", info: "关掉后岛上一个通知都不出", isOn: $enabled)
            IslandPopupRow(
                title: "呈现方式",
                info: "胶囊、卡片从岛的下边缘掉出来；刘海两侧：收起时贴在刘海两侧，展开时不显示，两侧都放不下时改用胶囊",
                selection: $presentation, options: IslandNotification.Presentation.allCases,
                titles: { $0.title }, enabled: enabled
            )
            IslandPopupRow(title: "停留时长", selection: $duration, options: durationOptions, titles: { "\(Int($0)) 秒" }, enabled: enabled)
            IslandPopupRow(
                title: "提示音", info: "macOS 自带的系统提示音", selection: $sound, options: soundOptions,
                titles: { $0.isEmpty ? "不出声" : $0 }, enabled: enabled
            )
            IslandSliderRow(title: "音量", value: $volume, range: 0...1, enabled: enabled && !sound.isEmpty) { "\(Int($0 * 100))%" }
            testRow
            ReminderFootnote(text: footnote)
        }
    }

    /// 「发一条试试」：照上游的调用，按设置里的默认值发一条。
    /// 免打扰开着时发出去也会被拦下，所以按钮直接灰掉，原因写在页脚里
    private var testRow: some View {
        IslandInlineRow(title: "测试通知", info: "按现在的呈现方式和停留时长发一条，看看通知的样子") {
            IslandPillButton(
                title: "发一条试试", systemImage: "paperplane.fill", style: .gray,
                enabled: enabled && !doNotDisturbActive
            ) {
                IslandNotificationCenter.shared.post(defaultsSample())
            }
        }
    }

    /// 此刻免打扰开着没有（手动 + 每日时段）
    private var doNotDisturbActive: Bool {
        // 读一下是为了让这一段订阅这个键
        _ = doNotDisturbManual
        return doNotDisturb.isActive
    }

    /// 上游这一节的页脚，按呈现方式换一句；免打扰开着时多一句，说明试发为什么灰着
    private var footnote: String {
        "日程、提醒事项、关怀提醒、设备、下载与计时都从这里出来："
            + (presentation == .wings
                ? "收起时贴在刘海两侧，一次一条，图标加一句标题；岛展开时先收起，收起后还没到点再出来。"
                : "从岛的下边缘掉出来，停留一会儿再收回。")
            + "鼠标停在通知上时，自动收起先停一停；点一下执行它的主动作，没有动作就收起"
            + (doNotDisturbActive ? "。免打扰开着，试发也不会弹出" : "")
    }

    private var durationOptions: [Double] {
        Self.durations.contains(duration) ? Self.durations : (Self.durations + [duration]).sorted()
    }

    /// 不出声（空字符串）排头；偏好里存着一个不在名单里的名字（自己放进 ~/Library/Sounds 的）时也把它列上
    private var soundOptions: [String] {
        var options = [""] + Self.systemSounds
        if !sound.isEmpty, !options.contains(sound) {
            options.append(sound)
        }
        return options
    }

    /// 按设置里的默认值造一条，试的就是平时的样子
    private func defaultsSample() -> IslandNotification {
        IslandNotification(
            category: .system,
            title: "这是一条测试通知",
            body: presentation == .wings
                ? "贴在刘海两侧，停 \(Int(duration)) 秒后收回；鼠标停上去看这一行"
                : "从岛的下边缘掉出来，停 \(Int(duration)) 秒后收回",
            presentation: presentation,
            duration: duration
        )
    }
}

// MARK: - 免打扰

/// 免打扰的手动开关、每日时段，和「计时器、闹钟要不要一起静音」
private struct ReminderDoNotDisturbSection: View {
    @Default(.islandDoNotDisturbManual) private var manual
    @Default(.islandDoNotDisturbScheduleEnabled) private var scheduled
    @Default(.islandDoNotDisturbStart) private var start
    @Default(.islandDoNotDisturbEnd) private var end
    @Default(.islandDoNotDisturbIncludesTimers) private var includesTimers

    var body: some View {
        IslandSection("免打扰", icon: "moon.fill", reset: IslandReset([
            .init(.islandDoNotDisturbManual), .init(.islandDoNotDisturbScheduleEnabled),
            .init(.islandDoNotDisturbStart), .init(.islandDoNotDisturbEnd), .init(.islandDoNotDisturbIncludesTimers),
        ])) {
            IslandToggleRow(title: "现在开启", info: "手动开着免打扰；拨回去才恢复通知", isOn: $manual)
            IslandToggleRow(title: "每日定时", info: "每天到了时段自动开，过了自动关", isOn: $scheduled)
            if scheduled {
                IslandInlineRow(title: "每日时段", info: "结束早于开始就是跨夜（比如 22:00 到 8:00）；起止相同算一整天") {
                    ReminderTimeRange("每日时段", start: $start, end: $end)
                }
            }
            IslandToggleRow(
                title: "计时器、闹钟也一并静音", info: "默认关着：免打扰期间计时和闹钟照常提醒；开了就一起不出",
                isOn: $includesTimers
            )
            ReminderFootnote(
                text: "免打扰期间通知不弹出、不出声；计时器与闹钟默认照常提醒。锁屏时不弹通知（锁屏有自己的小组件），全屏 app 下灵动岛隐藏时也不弹"
            )
        }
    }
}

// MARK: - 快捷指令与链接

/// 「快捷指令与链接」：实时活动开放接口（对标 NookX 的「快捷指令与链接」）——
/// 链接 `imac://live/start|update|end` 和系统「快捷指令」里的三个同名动作都能往岛上放进度 / 倒计时。
/// 这里只管开关、看现在显示着什么、试一下；参数说明写在卡片下面
private struct ReminderLiveAPISection: View {
    @Default(.islandLiveActivityEnabled) private var enabled
    @ObservedObject private var center = IslandLiveActivityCenter.shared
    /// 跟着模块开关重画：模块关着时「正在显示」写「灵动岛模块未开启」、试一试灰掉，打开后跟着回来
    @ObservedObject private var modules = ModuleRegistry.shared

    private var moduleEnabled: Bool { modules.isEnabled(NotchModule.shared.id) }

    var body: some View {
        IslandSection("快捷指令与链接", icon: "bolt.badge.clock", reset: IslandReset([.init(.islandLiveActivityEnabled)])) {
            IslandIconRow(
                tile: IslandTile("bolt.badge.clock", tint: .bronze, size: 26, radius: 7),
                title: "启用快捷指令与链接",
                subtitle: "快捷指令、命令行或插件打开 imac://live/… 链接，就能在灵动岛两侧显示进度、倒计时或一行字"
            ) {
                IslandToggle(isOn: $enabled, label: "启用快捷指令与链接")
            }
            IslandInlineRow(title: "正在显示", info: "收起时两侧那条最近开始的实时活动；同一时刻只显示一条") {
                Text(summary)
                    .font(IslandTheme.Typography.rowStrong)
                    .foregroundStyle(hasActive ? IslandTheme.Palette.text : IslandTheme.Palette.secondaryText)
                    .lineLimit(1)
            }
            IslandInlineRow(title: "试一试", info: "开始一条 15 秒的倒计时演示，到点自动收起") {
                IslandPillButton(title: "开始演示", style: .gray, enabled: enabled && moduleEnabled) {
                    _ = center.start(
                        identifier: "demo", title: "iMac 实时活动演示", detail: "这是一条演示用的倒计时",
                        progress: 0.4, seconds: 15, color: .blue
                    )
                }
            }
            ReminderFootnote(
                text: "快捷指令里是「开始实时活动」「更新实时活动」「结束实时活动」三个动作；链接写 "
                    + "imac://live/start?title=构建&progress=0.4 这样就行。只显示传入的文字和数字，不执行任何东西。"
                    + "参数：title 标题、detail 说明、progress 进度（0–1）、seconds 倒计时（秒）、value 右侧文字、"
                    + "color 颜色（粉 / 蓝 / 薄荷 / 琥珀 / 紫 / 红 / 绿 / 白）、identifier 标识（默认 default）。"
                    + "同一个标识再开始一次会替换原来的；倒计时最长 7 天、到点自动收起；内容只记在内存里，关掉灵动岛就清空。"
            )
        }
    }

    private var hasActive: Bool { enabled && moduleEnabled && !center.activities.isEmpty }

    private var summary: String {
        guard enabled else { return "未启用" }
        guard moduleEnabled else { return "灵动岛模块未开启" }
        guard let activity = center.displayActivity else { return "没有进行中的实时活动" }
        let others = center.activities.count - 1
        return others > 0 ? "\(activity.title) 等 \(center.activities.count) 条" : activity.title
    }
}

// MARK: - 更多

/// 这一页原来的「更多」：和关怀 / 通知无关的两条入口照旧留着；
/// 「免打扰与全部提醒设置」那一行不留了，它指的旧式页已经整页搬到上面
private struct ReminderMoreSection: View {
    @ObservedObject private var router = IslandSettingsRouter.shared

    var body: some View {
        IslandLabeledSection("square.grid.2x2", "更多") {
            IslandCard {
                IslandNavRow(
                    tile: IslandTile("bolt.badge.clock", tint: .bronze, size: 26, radius: 7),
                    title: "实时活动卡片",
                    subtitle: "日历日程、提醒事项、计时、下载这些放进岛里的卡片各开不开"
                ) {
                    router.go(to: .detail(.liveActivityDetails))
                }
                IslandNavRow(
                    tile: IslandTile("arrow.down.circle.fill", tint: .teal, size: 26, radius: 7),
                    title: "下载进度",
                    subtitle: "下载时在岛上显示进度"
                ) {
                    router.go(to: .detail(.downloadsDetails))
                }
            }
        }
    }
}

extension IslandRealtimeSections {
    /// 搜索用：每一行的标题（必须和行的 title 一字不差）和中文关键词
    static let searchEntries: [(title: String, keywords: [String])] = [
        // 日常关怀（「提醒时段」「今天已喝」开着喝水提醒才出来）
        (title: "喝水提醒", keywords: ["喝水", "关怀", "提醒", "间隔", "时段", "water"]),
        (title: "提醒时段", keywords: ["喝水", "关怀", "时段", "开始", "结束"]),
        (title: "今天已喝", keywords: ["喝水", "关怀", "杯", "记录", "喝了几杯"]),
        (title: "久坐提醒", keywords: ["久坐", "关怀", "提醒", "坐下", "活动", "分钟", "sedentary"]),
        (title: "入睡提醒", keywords: ["入睡", "睡觉", "睡眠", "关怀", "提醒", "sleep"]),
        (title: "下班提醒", keywords: ["下班", "关怀", "提醒", "下班时间", "off work"]),
        // 通知与声音
        (title: "在灵动岛上显示通知", keywords: ["通知", "总开关", "灵动岛", "实时活动", "notification"]),
        (title: "呈现方式", keywords: ["通知", "胶囊", "卡片", "刘海两侧", "翅膀", "呈现", "样式"]),
        (title: "停留时长", keywords: ["通知", "停留", "时长", "秒", "自动收起"]),
        (title: "提示音", keywords: ["通知", "提示音", "声音", "不出声", "sound"]),
        (title: "音量", keywords: ["通知", "提示音", "音量", "声音", "volume"]),
        (title: "测试通知", keywords: ["通知", "测试", "试发", "发一条试试"]),
        // 免打扰（「每日时段」开着每日定时才出来）
        (title: "现在开启", keywords: ["免打扰", "勿扰", "手动", "dnd"]),
        (title: "每日定时", keywords: ["免打扰", "勿扰", "定时", "dnd"]),
        (title: "每日时段", keywords: ["免打扰", "勿扰", "时段", "开始", "结束"]),
        (title: "计时器、闹钟也一并静音", keywords: ["免打扰", "勿扰", "计时器", "闹钟", "静音", "dnd"]),
        // 快捷指令与链接（开放接口）
        (title: "启用快捷指令与链接", keywords: ["实时活动", "快捷指令", "链接", "开放接口", "API", "imac://live", "进度", "倒计时"]),
        (title: "正在显示", keywords: ["实时活动", "快捷指令", "链接", "正在显示", "进度", "倒计时"]),
        (title: "试一试", keywords: ["实时活动", "快捷指令", "链接", "演示", "试一试", "进度", "倒计时"]),
        // 更多
        (title: "实时活动卡片", keywords: ["实时活动", "卡片", "日程", "提醒事项", "计时"]),
        (title: "下载进度", keywords: ["下载", "进度", "实时活动"]),
    ]
}
