import Defaults
import SwiftUI

/// 关怀提醒与免打扰的完整设置（喝水 / 久坐 / 入睡 / 下班）与统一通知的呈现、提示音：从灵动岛主窗口
///「实时活动 › 更多 › 关怀提醒与免打扰」点进来的旧式页；四个开关和通知停留 / 提示音在主窗口里也有新式的行
struct IslandRemindersSettingsView: View {
    @Default(.islandNotificationsEnabled) private var enabled
    @Default(.islandNotificationPresentation) private var presentation
    @Default(.islandNotificationDuration) private var duration
    @Default(.islandNotificationSound) private var sound
    @Default(.islandNotificationVolume) private var volume
    @Default(.islandDoNotDisturbManual) private var doNotDisturbManual
    @Default(.islandDoNotDisturbScheduleEnabled) private var doNotDisturbScheduled
    @Default(.islandDoNotDisturbStart) private var doNotDisturbStart
    @Default(.islandDoNotDisturbEnd) private var doNotDisturbEnd
    @ObservedObject private var care = CareReminderScheduler.shared
    /// 免打扰的状态（手动开关 + 每日时段）：开着时「发一条试试」灰掉
    @ObservedObject private var doNotDisturb = IslandDoNotDisturb.shared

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

    /// 系统自带的提示音（/System/Library/Sounds 里的那些）
    private static let systemSounds = [
        "Basso", "Blow", "Bottle", "Frog", "Funk", "Glass", "Hero", "Morse",
        "Ping", "Pop", "Purr", "Sosumi", "Submarine", "Tink",
    ]

    /// 行高亮的标识。页签枚举在 SettingsView 里是私有的，这里按它的规则拼（"<页 id>-<行标题>"），
    /// 搜索条目的 highlightID 用的也是这个
    private func highlightID(_ title: String) -> String {
        "reminders-\(title)"
    }

    var body: some View {
        Form {
            Section {
                Toggle(isOn: $waterEnabled) {
                    Text("喝水提醒")
                }
                .settingsHighlight(id: highlightID("喝水提醒"))
                if waterEnabled {
                    Picker(selection: $waterInterval) {
                        ForEach([30, 45, 60, 90, 120], id: \.self) { minutes in
                            Text("\(minutes) 分钟").tag(minutes)
                        }
                    } label: {
                        Text("每隔")
                    }
                    HStack {
                        DatePicker(
                            "从",
                            selection: minuteBinding($waterStart),
                            displayedComponents: .hourAndMinute
                        )
                        DatePicker(
                            "到",
                            selection: minuteBinding($waterEnd),
                            displayedComponents: .hourAndMinute
                        )
                    }
                    LabeledContent {
                        Text("\(care.glassesToday) 杯")
                            .foregroundStyle(.secondary)
                            .monospacedDigit()
                    } label: {
                        Text("今天已喝")
                    }
                }

                Toggle(isOn: $sedentaryEnabled) {
                    Text("久坐提醒")
                }
                .settingsHighlight(id: highlightID("久坐提醒"))
                if sedentaryEnabled {
                    Picker(selection: $sedentaryMinutes) {
                        ForEach([30, 45, 60, 90, 120], id: \.self) { minutes in
                            Text("\(minutes) 分钟").tag(minutes)
                        }
                    } label: {
                        Text("连续坐下超过")
                    }
                }

                Toggle(isOn: $sleepEnabled) {
                    Text("入睡提醒")
                }
                .settingsHighlight(id: highlightID("入睡提醒"))
                if sleepEnabled {
                    DatePicker(
                        "提醒时间",
                        selection: minuteBinding($sleepTime),
                        displayedComponents: .hourAndMinute
                    )
                }

                Toggle(isOn: $offWorkEnabled) {
                    Text("下班提醒")
                }
                .settingsHighlight(id: highlightID("下班提醒"))
                if offWorkEnabled {
                    DatePicker(
                        "下班时间",
                        selection: minuteBinding($offWorkTime),
                        displayedComponents: .hourAndMinute
                    )
                }
            } header: {
                Text("关怀提醒")
            } footer: {
                Text("都从灵动岛的下边缘掉出来，走上面的通知设置，也受免打扰约束。喝水只在当天的时段里按时隔提醒，点「喝了一杯」会记数；久坐按「键鼠一直在动」算连续坐着，离开 5 分钟以上重新计时；下班在到点前半小时和到点各提醒一次")
            }

            Section {
                Defaults.Toggle(key: .islandNotificationsEnabled) {
                    Text("在灵动岛上显示通知")
                }
                .settingsHighlight(id: highlightID("在灵动岛上显示通知"))

                Picker(selection: $presentation) {
                    Text("胶囊").tag(IslandNotification.Presentation.capsule)
                    Text("卡片").tag(IslandNotification.Presentation.card)
                } label: {
                    Text("呈现方式")
                }
                .settingsHighlight(id: highlightID("呈现方式"))
                .disabled(!enabled)

                Picker(selection: $duration) {
                    ForEach([4.0, 6.0, 8.0, 12.0], id: \.self) { seconds in
                        Text("\(Int(seconds)) 秒").tag(seconds)
                    }
                } label: {
                    Text("停留时长")
                }
                .disabled(!enabled)

                Picker(selection: $sound) {
                    Text("不出声").tag("")
                    ForEach(Self.systemSounds, id: \.self) { name in
                        Text(name).tag(name)
                    }
                } label: {
                    Text("提示音")
                }
                .settingsHighlight(id: highlightID("提示音"))
                .disabled(!enabled)

                HStack {
                    Text("音量")
                    Slider(value: $volume, in: 0...1)
                }
                .disabled(!enabled || sound.isEmpty)

                Button("发一条试试") {
                    IslandNotificationCenter.shared.post(defaultsSample())
                }
                // 免打扰开着时发出去也会被拦下：按钮直接灰掉，页脚里说明原因
                .disabled(!enabled || doNotDisturb.isActive)
            } header: {
                Text("通知")
            } footer: {
                Text(
                    "日程、提醒事项、关怀提醒、设备、下载与计时都从这里出来：从岛的下边缘掉出来，停留一会儿再收回。"
                        + "鼠标停在通知上时，自动收起先停一停；点一下执行它的主动作，没有动作就收起"
                        + (doNotDisturb.isActive ? "。免打扰开着，试发也不会弹出" : "")
                )
            }

            Section {
                Toggle(isOn: $doNotDisturbManual) {
                    Text("现在开启")
                }
                .settingsHighlight(id: highlightID("现在开启"))

                Toggle(isOn: $doNotDisturbScheduled) {
                    Text("每日定时")
                }
                .settingsHighlight(id: highlightID("每日定时"))

                if doNotDisturbScheduled {
                    DatePicker(
                        "从",
                        selection: minuteBinding($doNotDisturbStart),
                        displayedComponents: .hourAndMinute
                    )
                    DatePicker(
                        "到",
                        selection: minuteBinding($doNotDisturbEnd),
                        displayedComponents: .hourAndMinute
                    )
                }

                Defaults.Toggle(key: .islandDoNotDisturbIncludesTimers) {
                    Text("计时器、闹钟也一并静音")
                }
            } header: {
                Text("免打扰")
            } footer: {
                Text("免打扰期间通知不弹出、不出声；计时器与闹钟默认照常提醒。锁屏时不弹通知（锁屏有自己的小组件），全屏 app 下灵动岛隐藏时也不弹")
            }
        }
    }

    /// 分钟数 ↔ 日期选择器要的 Date（拿今天当那天，避开固定参考日的夏令时空档）
    private func minuteBinding(_ minutes: Binding<Int>) -> Binding<Date> {
        let calendar = Calendar.current
        return Binding(
            get: {
                calendar.date(
                    bySettingHour: minutes.wrappedValue / 60,
                    minute: minutes.wrappedValue % 60,
                    second: 0,
                    of: calendar.startOfDay(for: Date())
                ) ?? Date()
            },
            set: { date in
                minutes.wrappedValue = IslandDoNotDisturb.minutesSinceMidnight(date)
            }
        )
    }

    /// 按设置里的默认值造一条，试的就是平时的样子
    private func defaultsSample() -> IslandNotification {
        IslandNotification(
            category: .system,
            title: "这是一条测试通知",
            body: "从岛的下边缘掉出来，停 \(Int(duration)) 秒后收回",
            presentation: presentation,
            duration: duration
        )
    }
}
