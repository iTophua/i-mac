import AppKit
import Defaults
import EventKit
import SwiftUI

// 实时活动页的各个段落，搬自旧式页 IslandRemindersSettingsView（「关怀提醒与免打扰」）：
// 日常关怀（喝水 / 久坐 / 入睡 / 下班的完整设置）、通知与声音、免打扰、天气、日程与计时、快捷指令与链接；最底下留着这一页原有的「更多」入口

/// 实时活动页：日常关怀 + 通知与声音 + 免打扰 + 天气 + 日程与计时 + 快捷指令与链接 + 更多
struct IslandRealtimeSections: View {
    var body: some View {
        VStack(alignment: .leading, spacing: 25) {
            ReminderCareSection()
            ReminderNotificationSection()
            ReminderDoNotDisturbSection()
            ReminderWeatherSection()
            ReminderDeviceStatusSection()
            ReminderScheduleSection()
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
    @Default(.careWaterGoal) private var waterGoal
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
            .init(.careWaterGoal),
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
                Text("\(care.glassesToday) / \(waterGoal) 杯")
                    .font(IslandTheme.Typography.rowStrong)
                    .foregroundStyle(IslandTheme.Palette.text)
                    .monospacedDigit()
            }
            IslandPopupRow(
                title: "每日目标",
                info: "每天喝够多少杯算完成目标；通知和上面的「今天已喝」都按它写 x/目标 杯",
                selection: $waterGoal,
                options: waterGoalOptions,
                titles: { "\($0) 杯" },
                width: 90
            )
        }
    }

    /// 每日目标几档；旧值不在档里也列上
    private var waterGoalOptions: [Int] {
        let base = [4, 6, 8, 10, 12]
        return base.contains(waterGoal) ? base : (base + [waterGoal]).sorted()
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

// MARK: - 天气

/// 「天气」：降雨提醒（多选时机 + 概率阈值）、恶劣天气提醒（多选类别）、日落倒计时、检查频率、显示方式。
/// 对标 NookX 的实时通知 › 天气；天气数据共用「锁屏天气」那套（随同一趟请求带回逐小时预报，不另发请求）
private struct ReminderWeatherSection: View {
    @Default(.islandWeatherRainEnabled) private var rainEnabled
    @Default(.islandWeatherRainConditions) private var rainConditions
    @Default(.islandWeatherRainThreshold) private var rainThreshold
    @Default(.islandWeatherSevereEnabled) private var severeEnabled
    @Default(.islandWeatherSevereCategories) private var severeCategories
    @Default(.islandWeatherSunsetEnabled) private var sunsetEnabled
    @Default(.islandWeatherCheckMinutes) private var checkMinutes
    @Default(.islandWeatherPresentation) private var presentation

    private static let thresholdChoices = [20, 30, 40, 50, 60, 70, 80]
    private static let checkChoices = [15, 30, 60, 120]

    var body: some View {
        IslandSection("天气", icon: "cloud.sun.fill", reset: IslandReset([
            .init(.islandWeatherRainEnabled), .init(.islandWeatherRainConditions),
            .init(.islandWeatherRainThreshold), .init(.islandWeatherSevereEnabled),
            .init(.islandWeatherSevereCategories), .init(.islandWeatherSunsetEnabled),
            .init(.islandWeatherCheckMinutes), .init(.islandWeatherPresentation),
        ])) {
            IslandIconRow(
                tile: IslandTile("cloud.rain.fill", tint: .sky, size: 26, radius: 7),
                title: "降雨提醒",
                subtitle: "按勾选的时机在灵动岛上提醒，出门前记得带伞"
            ) {
                IslandToggle(isOn: $rainEnabled, label: "降雨提醒")
            }
            if rainEnabled {
                ReminderMultiSelectRow(
                    title: "提醒时机",
                    info: "可多选；会按时机优先提醒更紧急的降雨情况",
                    selection: rainConditionSelection,
                    options: IslandWeatherRainCondition.allCases,
                    label: \.title
                )
                IslandPopupRow(
                    title: "降雨概率阈值",
                    info: "用于「降雨概率超过阈值」这一项：未来 12 小时内有任一时段超过它就提醒",
                    selection: $rainThreshold,
                    options: Self.withCurrent(Self.thresholdChoices, current: rainThreshold),
                    titles: { "\($0)%" },
                    enabled: rainConditions.contains(IslandWeatherRainCondition.probabilityThreshold.rawValue),
                    width: 90
                )
            }
            IslandIconRow(
                tile: IslandTile("exclamationmark.triangle.fill", tint: .amber, size: 26, radius: 7),
                title: "恶劣天气提醒",
                subtitle: "出现强降雨、大风、高温、雨雪冰冻、雷电等恶劣天气时提醒"
            ) {
                IslandToggle(isOn: $severeEnabled, label: "恶劣天气提醒")
            }
            if severeEnabled {
                ReminderMultiSelectRow(
                    title: "提醒范围",
                    info: "可多选；未勾选的天气情况不会提醒你",
                    selection: severeCategorySelection,
                    options: IslandWeatherSevereCategory.allCases,
                    label: \.title
                )
            }
            IslandToggleRow(
                title: "日落倒计时",
                info: "日落前半小时在收起态两侧倒计时，到点自动收起；和天气组件共用同一份天气数据",
                isOn: $sunsetEnabled
            )
            IslandPopupRow(
                title: "天气检查频率",
                info: "多久检查一次天气变化；越频繁越及时，也会更耗电",
                selection: $checkMinutes,
                options: Self.withCurrent(Self.checkChoices, current: checkMinutes),
                titles: { $0 % 60 == 0 ? "\($0 / 60) 小时" : "\($0) 分钟" },
                width: 100
            )
            IslandPopupRow(
                title: "天气显示方式",
                info: "下拉卡片：刘海弹开成卡片；刘海两侧：收起时贴在刘海两侧；文字胶囊：从岛下边缘掉出一句",
                selection: $presentation,
                options: IslandWeatherPresentation.allCases,
                titles: { $0.title },
                width: 120
            )
            ReminderFootnote(
                text: "降雨提醒用逐小时降水概率和天气代码判断：今天有雨 = 今天任一时段 ≥30% 或预报有雨；一小时内下雨 = 接下来 60 分钟 ≥50% 或预报有雨；概率阈值 = 未来 12 小时最高概率超过阈值。"
                    + "恶劣天气按预报里的天气代码、气温和风速判断（强降雨 = 暴雨代码或 ≥10mm/h，大风 = 平均 ≥42km/h 或阵风 ≥75km/h，高温 = ≥35°C，雨雪冰冻 = 雪 / 冻雨代码，其他 = 大雾），不是气象台发布的预警信号；候选看未来 12 小时，临近 2 小时内才提醒。"
                    + "数据来自「锁屏天气」那套天气来源（Open-Meteo 的逐小时预报，随同一趟请求取回，不另发请求）；两次天气提醒至少隔 2 分钟，同一场雨 / 同一个天气过程只提醒一次。"
                    + "已经由「一小时内下雨」或「概率阈值」提醒过当天雨情时，「今天有雨」不再重复发。"
                    + "打开天气提醒时也会开始取天气数据（和天气组件共用位置与天气来源）；天气来源切到 wttr.in 或拿不到定位又没设自定义城市时没有逐小时预报，这一轮不提醒。"
            )
        }
    }

    private var rainConditionSelection: Binding<[IslandWeatherRainCondition]> {
        Binding(
            get: { Defaults[.islandWeatherRainConditions].compactMap(IslandWeatherRainCondition.init(rawValue:)) },
            set: { newValue in
                // 按 allCases 的固定顺序写回：取消再勾选同一个选项也还是默认的数组，「重置」按钮才不会误亮
                let picked = Set(newValue)
                Defaults[.islandWeatherRainConditions] = IslandWeatherRainCondition.allCases
                    .filter(picked.contains)
                    .map(\.rawValue)
            }
        )
    }

    private var severeCategorySelection: Binding<[IslandWeatherSevereCategory]> {
        Binding(
            get: { Defaults[.islandWeatherSevereCategories].compactMap(IslandWeatherSevereCategory.init(rawValue:)) },
            set: { newValue in
                let picked = Set(newValue)
                Defaults[.islandWeatherSevereCategories] = IslandWeatherSevereCategory.allCases
                    .filter(picked.contains)
                    .map(\.rawValue)
            }
        )
    }

    /// 档位之外把现值也列上（旧值不在档里时还能显示）
    private static func withCurrent(_ choices: [Int], current: Int) -> [Int] {
        choices.contains(current) ? choices : (choices + [current]).sorted()
    }
}

// MARK: - 设备状态

/// 设备状态实时通知：低电量 / 充满前 / 存储不足 / 网络断开与恢复 / 发热。
/// 对标 NookX 实时通知里的「设备状态」集中区（蓝牙连接、耳机电量在「声音与设备」页，这里不重复）
private struct ReminderDeviceStatusSection: View {
    @Default(.islandDeviceStatusLowBatteryEnabled) private var lowBatteryEnabled
    @Default(.islandDeviceStatusLowBatteryThreshold) private var lowBatteryThreshold
    @Default(.islandDeviceStatusChargeFullEnabled) private var chargeFullEnabled
    @Default(.islandDeviceStatusChargeFullThreshold) private var chargeFullThreshold
    @Default(.islandDeviceStatusStorageEnabled) private var storageEnabled
    @Default(.islandDeviceStatusStorageThresholdGB) private var storageThresholdGB
    @Default(.islandDeviceStatusNetworkEnabled) private var networkEnabled
    @Default(.islandDeviceStatusThermalEnabled) private var thermalEnabled
    @Default(.islandDeviceStatusCPUEnabled) private var cpuEnabled
    @Default(.islandDeviceStatusCPUThreshold) private var cpuThreshold
    @Default(.islandDeviceStatusOfflineTimerEnabled) private var offlineTimerEnabled
    @Default(.islandDeviceStatusBatteryLifeEnabled) private var batteryLifeEnabled
    @Default(.islandDeviceStatusBatteryLifeThreshold) private var batteryLifeThreshold
    @Default(.islandDeviceStatusInputSourceEnabled) private var inputSourceEnabled
    @Default(.islandDeviceStatusPresentation) private var presentation

    private static let lowChoices = [10, 15, 20, 25, 30]
    private static let fullChoices = [80, 90, 95]
    private static let storageChoices = [5, 10, 20, 30]
    private static let cpuChoices = [70, 80, 90, 95]
    private static let batteryLifeChoices = [10, 20, 30, 40, 50]

    var body: some View {
        IslandSection("设备状态", icon: "desktopcomputer", reset: IslandReset([
            .init(.islandDeviceStatusLowBatteryEnabled), .init(.islandDeviceStatusLowBatteryThreshold),
            .init(.islandDeviceStatusChargeFullEnabled), .init(.islandDeviceStatusChargeFullThreshold),
            .init(.islandDeviceStatusStorageEnabled), .init(.islandDeviceStatusStorageThresholdGB),
            .init(.islandDeviceStatusNetworkEnabled), .init(.islandDeviceStatusOfflineTimerEnabled),
            .init(.islandDeviceStatusBatteryLifeEnabled), .init(.islandDeviceStatusBatteryLifeThreshold),
            .init(.islandDeviceStatusInputSourceEnabled),
            .init(.islandDeviceStatusThermalEnabled),
            .init(.islandDeviceStatusCPUEnabled), .init(.islandDeviceStatusCPUThreshold),
            .init(.islandDeviceStatusPresentation),
        ])) {
            IslandIconRow(
                tile: IslandTile("battery.25percent", tint: .green, size: 26, radius: 7),
                title: "低电量提醒",
                subtitle: "电量掉到阈值以下且没在充电时提醒一次，充电或电量回升后重新计数"
            ) {
                IslandToggle(isOn: $lowBatteryEnabled, label: "低电量提醒")
            }
            if lowBatteryEnabled {
                IslandPopupRow(
                    title: "低电量阈值",
                    info: "剩余电量低于或等于这个值时提醒",
                    selection: $lowBatteryThreshold,
                    options: Self.withCurrent(Self.lowChoices, current: lowBatteryThreshold),
                    titles: { "\($0)%" },
                    width: 90
                )
            }
            IslandIconRow(
                tile: IslandTile("battery.100percent", tint: .green, size: 26, radius: 7),
                title: "充满前提醒",
                subtitle: "插着电充到阈值时提醒一次，拔电或电量明显掉下去后重新计数"
            ) {
                IslandToggle(isOn: $chargeFullEnabled, label: "充满前提醒")
            }
            if chargeFullEnabled {
                IslandPopupRow(
                    title: "充满前阈值",
                    info: "电量充到这个百分比时提醒可以拔电源了",
                    selection: $chargeFullThreshold,
                    options: Self.withCurrent(Self.fullChoices, current: chargeFullThreshold),
                    titles: { "\($0)%" },
                    width: 90
                )
            }
            IslandIconRow(
                tile: IslandTile("internaldrive.fill", tint: .amber, size: 26, radius: 7),
                title: "存储空间不足",
                subtitle: "启动磁盘剩余空间低于阈值时提醒，同一天只提醒一次"
            ) {
                IslandToggle(isOn: $storageEnabled, label: "存储空间不足")
            }
            if storageEnabled {
                IslandPopupRow(
                    title: "剩余空间阈值",
                    info: "启动磁盘可用空间低于这个值时提醒",
                    selection: $storageThresholdGB,
                    options: Self.withCurrent(Self.storageChoices, current: storageThresholdGB),
                    titles: { "\($0) GB" },
                    width: 100
                )
            }
            IslandIconRow(
                tile: IslandTile("wifi.slash", tint: .sky, size: 26, radius: 7),
                title: "网络断开与恢复",
                subtitle: "断网时提醒一次，恢复时带上断了多久"
            ) {
                IslandToggle(isOn: $networkEnabled, label: "网络断开与恢复")
            }
            IslandIconRow(
                tile: IslandTile("timer", tint: .sky, size: 26, radius: 7),
                title: "断网计时",
                subtitle: "断网 4 秒以上在两侧计时，恢复时告诉你断了多久"
            ) {
                IslandToggle(isOn: $offlineTimerEnabled, label: "断网计时")
            }
            IslandIconRow(
                tile: IslandTile("battery.75percent", tint: .green, size: 26, radius: 7),
                title: "电池续航",
                subtitle: "用电池且电量不高于阈值，或开着低电量模式时，在两侧显示还能用多久；插上电源后收起"
            ) {
                IslandToggle(isOn: $batteryLifeEnabled, label: "电池续航")
            }
            if batteryLifeEnabled {
                IslandPopupRow(
                    title: "电池续航阈值",
                    info: "用电池且电量不高于这个值时在两侧显示还能用多久；开着低电量模式时不看电量也显示",
                    selection: $batteryLifeThreshold,
                    options: Self.withCurrent(Self.batteryLifeChoices, current: batteryLifeThreshold),
                    titles: { "\($0)%" },
                    width: 90
                )
            }
            IslandIconRow(
                tile: IslandTile("thermometer.sun.fill", tint: .tomato, size: 26, radius: 7),
                title: "设备发热",
                subtitle: "系统报告温度偏高或过高时提醒一次，恢复后重新计数"
            ) {
                IslandToggle(isOn: $thermalEnabled, label: "设备发热")
            }
            IslandIconRow(
                tile: IslandTile("cpu", tint: .indigo, size: 26, radius: 7),
                title: "CPU 占用过高",
                subtitle: "系统 CPU 占用连续两次采样都在阈值以上时提醒一次，明显回落后重新计数"
            ) {
                IslandToggle(isOn: $cpuEnabled, label: "CPU 占用过高")
            }
            if cpuEnabled {
                IslandPopupRow(
                    title: "CPU 占用阈值",
                    info: "全系统 CPU 占用达到这个百分比并持续约 30 秒以上时提醒",
                    selection: $cpuThreshold,
                    options: Self.withCurrent(Self.cpuChoices, current: cpuThreshold),
                    titles: { "\($0)%" },
                    width: 90
                )
            }
            IslandIconRow(
                tile: IslandTile("keyboard", tint: .lavender, size: 26, radius: 7),
                title: "输入法闪现",
                subtitle: "换了输入法时在两侧闪一下输入法名；同一个输入法里的中英文切换系统不通知，不会闪"
            ) {
                IslandToggle(isOn: $inputSourceEnabled, label: "输入法闪现")
            }
            IslandPopupRow(
                title: "设备状态显示方式",
                info: "下拉卡片：刘海弹开成卡片；刘海两侧：收起时贴在刘海两侧；文字胶囊：从岛下边缘掉出一句",
                selection: $presentation,
                options: IslandDeviceStatusPresentation.allCases,
                titles: { $0.title },
                width: 120
            )
            ReminderFootnote(
                text: "低电量 / 充满前只在有电池的机器上生效（台式机没有电池，不提醒）；充电中不提醒低电量；"
                    + "充满前阈值默认 80%，拔电或电量比阈值低 5% 以上才重新计数。"
                    + "存储空间看家目录所在卷的可用容量，同一天只提醒一次。"
                    + "网络断开与恢复用系统网络状态监测：断网时提醒一次，恢复时如果断了 5 秒以上会带上断网时长。"
                    + "断网计时同样用系统网络状态监测，断了 4 秒以上才在刘海两侧出现计时，恢复时也会带上断网时长。"
                    + "电池续航读系统的剩余续航时间（拿不到时收起），只在没插电时显示。"
                    + "输入法闪现只读当前输入法的名称和语言（系统通知切了输入法才闪），不读按了哪些键。"
                    + "发热跟随系统热状态（偏高 / 过高两档）。"
                    + "CPU 占用过高每 30 秒差分采一次全系统 CPU 占用，连续两次到线才提醒；回落到比阈值低 10 个百分点以上才重新计数。"
            )
        }
    }

    /// 档位之外把现值也列上（旧值不在档里时还能显示）
    private static func withCurrent(_ choices: [Int], current: Int) -> [Int] {
        choices.contains(current) ? choices : (choices + [current]).sorted()
    }
}

/// 多选：标签 + 说明在上，下面一排能换行的药丸（选中画实心对勾、垫一档亮底）。
/// 选中的原始值按 `selection` 里的先后写回（`RainNotificationSelection` 那种字符串数组）
private struct ReminderMultiSelectRow<Option: Hashable & Identifiable>: View {
    let title: String
    var info: String?
    @Binding var selection: [Option]
    let options: [Option]
    let label: (Option) -> String

    var body: some View {
        IslandStackedRow(title: title, info: info) {
            LazyVGrid(
                columns: [GridItem(.adaptive(minimum: 134), spacing: 8, alignment: .leading)],
                alignment: .leading,
                spacing: 8
            ) {
                ForEach(options) { option in
                    let isOn = selection.contains(option)
                    Button {
                        if isOn {
                            selection.removeAll { $0 == option }
                        } else {
                            selection.append(option)
                        }
                    } label: {
                        HStack(spacing: 5) {
                            Image(systemName: isOn ? "checkmark.circle.fill" : "circle")
                                .font(.system(size: 12, weight: .semibold))
                                .foregroundStyle(isOn ? IslandTheme.Palette.accent : IslandTheme.Palette.secondaryText)
                            Text(label(option))
                                .font(IslandTheme.Typography.subtitle.weight(.medium))
                                .foregroundStyle(IslandTheme.Palette.text)
                                .lineLimit(1)
                                .minimumScaleFactor(0.85)
                            Spacer(minLength: 0)
                        }
                        .padding(.horizontal, 9)
                        .frame(height: IslandTheme.Metric.popupHeight)
                        .background(
                            RoundedRectangle(cornerRadius: 8, style: .continuous)
                                .fill(isOn ? IslandTheme.Palette.button : IslandTheme.Palette.popup.opacity(0.45))
                        )
                        .overlay(
                            RoundedRectangle(cornerRadius: 8, style: .continuous)
                                .strokeBorder(isOn ? IslandTheme.Palette.accent.opacity(0.55) : Color.clear, lineWidth: 1)
                        )
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(IslandPressStyle())
                    .accessibilityLabel(Text(label(option)))
                    .accessibilityValue(Text(isOn ? "已选" : "未选"))
                    .accessibilityAddTraits(isOn ? .isSelected : [])
                }
            }
        }
    }
}

// MARK: - 日程与计时

/// 「日程与计时」：日程倒计时（两侧倒计时 / 会议链接可一键加入 / 开会前 1 分钟弹卡片）、
/// 会中免打扰、提醒事项到期（完成 / 推迟 10 分钟写回系统）。对标 NookX 的同名几项
private struct ReminderScheduleSection: View {
    @ObservedObject private var calendarManager = CalendarManager.shared
    @Default(.islandCalendarCountdownEnabled) private var countdownEnabled
    @Default(.islandCalendarLinkOnly) private var linkOnly
    @Default(.islandCalendarLeadMinutes) private var leadMinutes
    @Default(.islandCalendarAutoCard) private var autoCard
    @Default(.islandMeetingQuietEnabled) private var meetingQuiet
    @Default(.islandReminderDueEnabled) private var reminderDue

    /// 提前量几档之外，把现在设的那个也列上（旧值不在档里时还能显示）
    private var leadOptions: [Int] {
        let base = [1, 5, 10, 15, 30, 60]
        return base.contains(leadMinutes) ? base : (base + [leadMinutes]).sorted()
    }

    var body: some View {
        IslandSection("日程与计时", icon: "calendar.badge.clock", reset: IslandReset([
            .init(.islandCalendarCountdownEnabled), .init(.islandCalendarLinkOnly),
            .init(.islandCalendarLeadMinutes), .init(.islandCalendarAutoCard),
            .init(.islandMeetingQuietEnabled), .init(.islandReminderDueEnabled),
        ])) {
            IslandIconRow(
                tile: IslandTile("calendar.badge.clock", tint: .amber, size: 26, radius: 7),
                title: "日程倒计时",
                subtitle: "开会前在灵动岛两侧倒计时，日程里有视频会议链接时可一键加入。只在本机读取日历"
            ) {
                IslandToggle(isOn: $countdownEnabled, label: "日程倒计时")
            }
            IslandToggleRow(
                title: "只为带有视频会议链接的日程倒计时",
                info: "打开后只有带会议链接的日程才倒计时",
                isOn: $linkOnly,
                enabled: countdownEnabled
            )
            IslandPopupRow(
                title: "提前多久开始倒计时",
                info: "到会议开始前这段时间里两侧显示倒计时",
                selection: $leadMinutes,
                options: leadOptions,
                titles: { "\($0) 分钟" },
                enabled: countdownEnabled,
                width: 110
            )
            IslandToggleRow(
                title: "开会前 1 分钟自动显示日程卡片",
                info: "开会前 1 分钟弹出日程卡片，没人理会时几秒后收回",
                isOn: $autoCard,
                enabled: countdownEnabled
            )
            IslandToggleRow(
                title: "会中免打扰",
                info: "点了「加入会议」后到会议结束，暂停喝水、天气、设备等实时提醒，会后自动恢复；卡片里可临时关闭",
                isOn: $meetingQuiet,
                enabled: countdownEnabled
            )
            IslandToggleRow(
                title: "提醒事项到期",
                info: "系统「提醒事项」里带时间的项目，到期时弹出通知，可完成或推迟 10 分钟，改动写回系统",
                isOn: $reminderDue
            )
            if countdownEnabled, !calendarManager.hasCalendarAccess {
                permissionRow(
                    title: "需要「日历」权限",
                    info: "读日程要它；没授权时两侧倒计时和日程卡片都不出",
                    status: calendarManager.calendarAuthorizationStatus,
                    request: { Task { await calendarManager.checkCalendarAuthorization() } },
                    openSettings: { Self.openPrivacyPane("Privacy_Calendars") }
                )
            }
            if reminderDue, !calendarManager.hasReminderAccess {
                permissionRow(
                    title: "需要「提醒事项」权限",
                    info: "读到期的提醒要它；没授权时到点通知不出，也写不回完成 / 推迟",
                    status: calendarManager.reminderAuthorizationStatus,
                    request: { Task { await calendarManager.checkReminderAuthorization() } },
                    openSettings: { Self.openPrivacyPane("Privacy_Reminders") }
                )
            }
            ReminderFootnote(
                text: "日程倒计时按上面的提前量；日程和提醒都按「功能增强 › 日历」里勾选的日历 / 列表读，那边没勾的不会倒计时也不会提醒。"
                    + "提醒事项到期前的倒计时在「功能增强 › 日历 › 提醒实时活动」里。"
                    + "会中免打扰和手动 / 定时免打扰一样拦通知（计时器与闹钟照常提醒，除非「免打扰」里勾了「一并静音」）；"
                    + "「完成 / 推迟」会直接改系统「提醒事项」。"
            )
        }
        // 启动后 CalendarManager 的授权状态还是 notDetermined，这里只读一次现况（不弹窗），权限行才不会是错的
        .onAppear {
            Task { await calendarManager.refreshAuthorizationIfChanged() }
        }
    }

    /// 没授权时那一行：还能向系统要授权的（没问过 / 仅写入）给「授权」（会弹系统授权窗），拒绝过给「打开系统设置」
    @ViewBuilder
    private func permissionRow(
        title: String,
        info: String,
        status: EKAuthorizationStatus,
        request: @escaping () -> Void,
        openSettings: @escaping () -> Void
    ) -> some View {
        IslandInlineRow(title: title, info: info) {
            if CalendarAccess.canRequest(status) {
                IslandPillButton(title: "授权", style: .gray, action: request)
            } else {
                IslandPillButton(title: "打开系统设置", style: .gray, action: openSettings)
            }
        }
    }

    private static func openPrivacyPane(_ pane: String) {
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?\(pane)") {
            NSWorkspace.shared.open(url)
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
        (title: "每日目标", keywords: ["喝水", "关怀", "目标", "每日", "杯", "喝够"]),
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
        // 天气（「提醒时机」「降雨概率阈值」开着降雨提醒才出来，「提醒范围」开着恶劣天气提醒才出来）
        (title: "降雨提醒", keywords: ["天气", "降雨", "下雨", "带伞", "提醒", "rain", "雨"]),
        (title: "提醒时机", keywords: ["天气", "降雨", "时机", "今天有雨", "一小时内下雨", "概率阈值", "带伞"]),
        (title: "降雨概率阈值", keywords: ["天气", "降雨", "概率", "阈值", "百分比", "12 小时", "rain"]),
        (title: "恶劣天气提醒", keywords: ["天气", "恶劣天气", "极端天气", "暴雨", "台风", "高温", "寒潮", "雷电", "冰雹", "预警"]),
        (title: "提醒范围", keywords: ["天气", "恶劣天气", "类别", "多选", "强降雨", "大风", "高温", "雨雪", "雷电", "大雾"]),
        (title: "日落倒计时", keywords: ["天气", "日落", "倒计时", "日落前", "半小时", "sunset"]),
        (title: "天气检查频率", keywords: ["天气", "检查", "频率", "间隔", "刷新", "分钟"]),
        (title: "天气显示方式", keywords: ["天气", "显示方式", "下拉卡片", "刘海两侧", "文字胶囊", "呈现"]),
        // 设备状态
        (title: "低电量提醒", keywords: ["设备状态", "电量", "低电量", "电池", "提醒", "battery"]),
        (title: "低电量阈值", keywords: ["设备状态", "电量", "低电量", "阈值", "百分比", "电池"]),
        (title: "充满前提醒", keywords: ["设备状态", "电量", "充满", "充电", "电池", "提醒"]),
        (title: "充满前阈值", keywords: ["设备状态", "电量", "充满", "阈值", "百分比", "电池"]),
        (title: "存储空间不足", keywords: ["设备状态", "存储", "磁盘", "空间", "硬盘", "disk", "storage"]),
        (title: "剩余空间阈值", keywords: ["设备状态", "存储", "磁盘", "空间", "阈值", "GB"]),
        (title: "网络断开与恢复", keywords: ["设备状态", "网络", "断网", "恢复", "wifi", "network"]),
        (title: "断网计时", keywords: ["设备状态", "网络", "断网", "计时", "wifi", "offline"]),
        (title: "电池续航", keywords: ["设备状态", "电池", "续航", "电量", "低电量模式", "battery"]),
        (title: "电池续航阈值", keywords: ["设备状态", "电池", "续航", "阈值", "电量", "battery"]),
        (title: "输入法闪现", keywords: ["设备状态", "输入法", "键盘", "切换", "input", "keyboard"]),
        (title: "设备发热", keywords: ["设备状态", "发热", "温度", "散热", "thermal"]),
        (title: "CPU 占用过高", keywords: ["设备状态", "CPU", "占用", "过高", "卡", "进程", "cpu"]),
        (title: "CPU 占用阈值", keywords: ["设备状态", "CPU", "占用", "阈值", "百分比"]),
        (title: "设备状态显示方式", keywords: ["设备状态", "显示方式", "下拉卡片", "刘海两侧", "文字胶囊", "呈现"]),
        // 日程与计时
        (title: "日程倒计时", keywords: ["日程", "会议", "倒计时", "日历", "会议链接", "开始前"]),
        (title: "只为带有视频会议链接的日程倒计时", keywords: ["日程", "会议", "视频会议", "会议链接", "只看"]),
        (title: "提前多久开始倒计时", keywords: ["日程", "会议", "提前", "分钟", "倒计时"]),
        (title: "开会前 1 分钟自动显示日程卡片", keywords: ["日程", "会议", "卡片", "自动", "展开"]),
        (title: "会中免打扰", keywords: ["会议", "免打扰", "勿扰", "加入会议", "实时提醒"]),
        (title: "提醒事项到期", keywords: ["提醒事项", "到期", "完成", "推迟", "提醒"]),
        // 快捷指令与链接（开放接口）
        (title: "启用快捷指令与链接", keywords: ["实时活动", "快捷指令", "链接", "开放接口", "API", "imac://live", "进度", "倒计时"]),
        (title: "正在显示", keywords: ["实时活动", "快捷指令", "链接", "正在显示", "进度", "倒计时"]),
        (title: "试一试", keywords: ["实时活动", "快捷指令", "链接", "演示", "试一试", "进度", "倒计时"]),
        // 更多
        (title: "实时活动卡片", keywords: ["实时活动", "卡片", "日程", "提醒事项", "计时"]),
        (title: "下载进度", keywords: ["下载", "进度", "实时活动"]),
    ]
}
