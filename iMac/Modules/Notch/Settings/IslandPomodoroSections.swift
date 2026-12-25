import Defaults
import SwiftUI

// MARK: - 番茄钟

/// 番茄钟页（对标 NookX 的番茄钟页）。段和行照 NookX：时长 → 进行中 → 统计 → 专注记录；
/// NookX 有的行在前，iMac 多出来的（翅膀、计时器入口）跟在后面。每一段是一个独立的 struct。
///
/// 「专注记录」是 NookX 统计页（逐日 / 逐周图表）在这里的那一节：最近 7 天 / 最近 8 周的柱状图，
/// 数据是 `PomodoroStats` 的逐日历史。番茄钟是主页上的小组件，开没开在主页「展开态组件」里管，这一页不放重复的开关
struct IslandPomodoroPage: View {
    @ObservedObject private var router = IslandSettingsRouter.shared

    var body: some View {
        VStack(alignment: .leading, spacing: 25) {
            IslandPomodoroDurationSection()
            IslandPomodoroRunningSection()
            IslandPomodoroStatsSection()
            IslandPomodoroHistorySection()
            IslandLabeledSection("timer", "更多") {
                IslandCard {
                    IslandNavRow(tile: IslandTile("timer", tint: .amber, size: 26, radius: 7),
                                 title: "计时器与闹钟",
                                 subtitle: "一次一个的倒计时、秒表、闹钟和预设") {
                        router.go(to: .detail(.timerDetails))
                    }
                }
            }
        }
    }
}

/// 「时长」：专注 / 短休息 / 长休息各多久、每几轮专注后进长休息。都是弹出选择，改了下一段就按新时长来
private struct IslandPomodoroDurationSection: View {
    @Default(.islandPomodoroFocusMinutes) private var focusMinutes
    @Default(.islandPomodoroShortBreakMinutes) private var shortBreakMinutes
    @Default(.islandPomodoroLongBreakMinutes) private var longBreakMinutes
    @Default(.islandPomodoroLongBreakInterval) private var longBreakInterval

    private static let focusOptions = [5, 10, 15, 20, 25, 30, 45, 60]
    private static let shortBreakOptions = [1, 3, 5, 10, 15]
    private static let longBreakOptions = [5, 10, 15, 20, 30, 45, 60]
    private static let intervalOptions = [2, 3, 4, 5, 6, 8]

    var body: some View {
        IslandSection("时长", icon: "timer", reset: IslandReset([
            .init(.islandPomodoroFocusMinutes), .init(.islandPomodoroShortBreakMinutes),
            .init(.islandPomodoroLongBreakMinutes), .init(.islandPomodoroLongBreakInterval),
        ])) {
            IslandPopupRow(title: "专注时长", selection: $focusMinutes,
                           options: Self.with(focusMinutes, in: Self.focusOptions), titles: Self.minutes,
                           width: 120)
            IslandPopupRow(title: "短休息时长", selection: $shortBreakMinutes,
                           options: Self.with(shortBreakMinutes, in: Self.shortBreakOptions), titles: Self.minutes,
                           width: 120)
            IslandPopupRow(title: "长休息时长", selection: $longBreakMinutes,
                           options: Self.with(longBreakMinutes, in: Self.longBreakOptions), titles: Self.minutes,
                           width: 120)
            IslandPopupRow(title: "每几轮长休息",
                           info: "完成这么多轮专注后，短休息换成长休息",
                           selection: $longBreakInterval,
                           options: Self.with(longBreakInterval, in: Self.intervalOptions),
                           titles: { "\($0) 轮" }, width: 120)
        }
    }

    /// 现在设的值不在候选里时也列上，不然设过的值选不回去
    private static func with(_ current: Int, in options: [Int]) -> [Int] {
        options.contains(current) ? options : (options + [current]).sorted()
    }

    private static func minutes(_ value: Int) -> String {
        value < 60 ? "\(value) 分钟" : "\(value / 60) 小时"
    }
}

/// 「进行中」：自动开始下一段、提醒声音（NookX 有的）；后面是 iMac 多出来的「收起时在翅膀显示」
private struct IslandPomodoroRunningSection: View {
    @Default(.islandPomodoroAutoStartNext) private var autoStartNext
    @Default(.islandPomodoroSoundEnabled) private var soundEnabled
    @Default(.islandPomodoroWingEnabled) private var wingEnabled
    @Default(.enableMinimalisticUI) private var enableMinimalisticUI

    var body: some View {
        IslandSection("进行中", icon: "play.circle", reset: IslandReset([
            .init(.islandPomodoroAutoStartNext), .init(.islandPomodoroSoundEnabled), .init(.islandPomodoroWingEnabled),
        ])) {
            IslandToggleRow(title: "自动开始下一段",
                            info: "一段结束后不等点播放，直接进下一段；到点照样提醒",
                            isOn: $autoStartNext)
            IslandToggleRow(title: "提醒声音",
                            info: "音色和音量跟「实时活动 › 通知与声音」里的提示音；主页卡片上的「静音」也是它",
                            isOn: $soundEnabled)
            IslandToggleRow(title: "收起时在翅膀显示",
                            info: "灵动岛收起后，刘海左侧「专注中」、右侧倒计时；通知来了照旧先给通知让位",
                            // 极简界面下不长翅膀，这个开关没有作用，置灰
                            isOn: $wingEnabled, enabled: !enableMinimalisticUI)
        }
    }
}

/// 「统计」：今日完成数、连续天数、累计。只记完成的专注（跳过、放弃的不算），只记在本机
private struct IslandPomodoroStatsSection: View {
    @ObservedObject private var pomodoro = PomodoroManager.shared

    var body: some View {
        IslandLabeledSection("chart.bar.fill", "统计") {
            IslandCard {
                statRow(tile: IslandTile("checkmark.circle.fill", tint: .tomato, size: 26, radius: 7),
                        title: "今日专注",
                        detail: pomodoro.stats.todayCount == 0
                            ? "今天还没有完成过专注"
                            : "\(pomodoro.stats.todayCount) 个番茄 · 共 \(PomodoroManager.minutesText(pomodoro.stats.todaySeconds))")
                statRow(tile: IslandTile("flame.fill", tint: .amber, size: 26, radius: 7),
                        title: "连续天数",
                        detail: pomodoro.stats.streakDays == 0
                            ? "完成一个番茄就开始连续"
                            : "连续 \(pomodoro.stats.streakDays) 天完成了专注")
                statRow(tile: IslandTile("hourglass", tint: .bronze, size: 26, radius: 7),
                        title: "累计专注",
                        detail: pomodoro.stats.totalCount == 0
                            ? "还没有记录"
                            : "\(pomodoro.stats.totalCount) 个番茄 · 共 \(PomodoroManager.minutesText(pomodoro.stats.totalSeconds))",
                        separatedBelow: false)
            }
        }
    }

    /// 统计的一行：磁贴 + 名字 + 现在的数。`separatedBelow` 为 false 的是卡里最后一行，下面不画分隔线
    private func statRow(tile: IslandTile, title: String, detail: String, separatedBelow: Bool = true) -> some View {
        HStack(spacing: 13) {
            tile
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(IslandTheme.Typography.rowStrong)
                    .foregroundStyle(IslandTheme.Palette.text)
                    .lineLimit(1)
                Text(detail)
                    .font(IslandTheme.Typography.subtitle)
                    .foregroundStyle(IslandTheme.Palette.secondaryText)
                    .lineLimit(1)
            }
            Spacer(minLength: 12)
        }
        .padding(.leading, 1)
        .frame(minHeight: IslandTheme.Metric.iconRowHeight)
        .contentShape(Rectangle())
        .islandRowAnchor(alwaysSeparatedBelow: separatedBelow)
        .islandSearchable(title)
    }
}

/// 「专注记录」：最近 7 天 / 最近 8 周的柱状图（NookX 的统计页逐日 / 逐周）。柱子高低按完成数，
/// 只记完成的专注（`PomodoroStats.dailyHistory` / `weeklyHistory`，逐日历史存在 `islandPomodoroDailyLog`）
private struct IslandPomodoroHistorySection: View {
    enum Range: String, CaseIterable, Identifiable {
        case daily
        case weekly

        var id: String { rawValue }
        var title: String { self == .daily ? "按日" : "按周" }
    }

    @ObservedObject private var pomodoro = PomodoroManager.shared
    @State private var range: Range = .daily

    private static let dailyDays = 7
    private static let weeklyWeeks = 8
    /// 柱子最高这么多；上面一行数是计数，下面一行是日期
    private static let barHeight: CGFloat = 58

    var body: some View {
        // 一帧只读一次逐日历史：说明和柱子用的是同一份
        let entries = entries
        IslandLabeledSection("chart.bar.fill", "专注记录") {
            IslandCard {
                VStack(alignment: .leading, spacing: 12) {
                    HStack(spacing: 10) {
                        IslandSegmented(selection: $range, options: Range.allCases, fillsWidth: false, height: 28) {
                            Text($0.title)
                        }
                        .accessibilityLabel("统计范围")
                        Spacer(minLength: 8)
                        Text(summary(for: entries))
                            .font(IslandTheme.Typography.subtitle)
                            .foregroundStyle(IslandTheme.Palette.secondaryText)
                            .lineLimit(1)
                    }
                    chart(entries)
                }
                .padding(.top, 14)
                .padding(.bottom, 12)
            }
        }
    }

    private var entries: [PomodoroHistoryEntry] {
        switch range {
        case .daily: PomodoroStats.dailyHistory(days: Self.dailyDays)
        case .weekly: PomodoroStats.weeklyHistory(weeks: Self.weeklyWeeks)
        }
    }

    private func summary(for entries: [PomodoroHistoryEntry]) -> String {
        let span = range == .daily ? "最近 7 天" : "最近 8 周"
        let total = entries.reduce(0) { $0 + $1.count }
        return total == 0 ? "\(span)还没有完成的专注" : "\(span) · 共 \(total) 个"
    }

    private func chart(_ entries: [PomodoroHistoryEntry]) -> some View {
        let peak = max(entries.map(\.count).max() ?? 0, 1)
        return HStack(alignment: .bottom, spacing: 6) {
            ForEach(Array(entries.enumerated()), id: \.element.id) { index, entry in
                VStack(spacing: 4) {
                    Text(entry.count > 0 ? "\(entry.count)" : " ")
                        .font(.system(size: 9.5, weight: .medium))
                        .monospacedDigit()
                        .foregroundStyle(IslandTheme.Palette.secondaryText)
                        .frame(height: 11)
                    RoundedRectangle(cornerRadius: 3, style: .continuous)
                        .fill(entry.count > 0 ? IslandPomodoroStyle.focusTint : IslandTheme.Palette.offTrack.opacity(0.55))
                        .frame(height: max(4, Self.barHeight * CGFloat(entry.count) / CGFloat(peak)))
                    Text(label(for: entry, index: index, count: entries.count))
                        .font(.system(size: 9.5))
                        .foregroundStyle(index == entries.count - 1
                                         ? IslandTheme.Palette.text
                                         : IslandTheme.Palette.secondaryText)
                        .lineLimit(1)
                        .minimumScaleFactor(0.8)
                }
                .frame(maxWidth: .infinity)
                .accessibilityElement(children: .ignore)
                .accessibilityLabel("\(label(for: entry, index: index, count: entries.count))，\(entry.count) 个")
            }
        }
        .frame(height: Self.barHeight + 11 + 12 + 8, alignment: .bottom)
    }

    private func label(for entry: PomodoroHistoryEntry, index: Int, count: Int) -> String {
        let isLast = index == count - 1
        switch range {
        case .daily:
            return isLast ? "今天" : weekday(entry.date)
        case .weekly:
            return isLast ? "本周" : shortDate(entry.date)
        }
    }

    private func weekday(_ date: Date) -> String {
        let calendar = Calendar.current
        let symbols = calendar.shortStandaloneWeekdaySymbols
        let index = calendar.component(.weekday, from: date) - 1
        return symbols.indices.contains(index) ? symbols[index] : ""
    }

    private func shortDate(_ date: Date) -> String {
        let calendar = Calendar.current
        return "\(calendar.component(.month, from: date))/\(calendar.component(.day, from: date))"
    }
}
