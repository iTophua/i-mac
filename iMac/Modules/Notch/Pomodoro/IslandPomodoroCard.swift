import Defaults
import SwiftUI

// MARK: - 番茄钟卡片

/// 主页上的番茄钟小组件（对标 NookX 灵动岛的番茄钟卡）：棕橙色的圆环倒计时居中，四个角上各一颗小圆钮——
/// 左上「跳过」、右上「停止」、左下「播放 / 暂停」、右下「静音」。
///
/// 没在计时：环是空轨、字是这一段的全长，点播放开始一轮。
/// 一轮开始后主页上别的卡片收起，这张换成 `IslandPomodoroBigRing`（居中的大圆环），见 `IslandWidgetBoard`
struct IslandPomodoroCard: View {
    @ObservedObject private var pomodoro = PomodoroManager.shared
    @Default(.islandPomodoroFocusMinutes) private var focusMinutes
    @Default(.islandPomodoroSoundEnabled) private var soundEnabled

    private static let ringDiameter: CGFloat = 62
    private static let buttonDiameter: CGFloat = 18

    var body: some View {
        ZStack {
            IslandPomodoroRing(
                progress: progress,
                diameter: Self.ringDiameter,
                lineWidth: 5,
                tint: tint
            ) {
                VStack(spacing: 0) {
                    Text(pomodoro.isActive ? pomodoro.remainingText : PomodoroManager.clock(TimeInterval(max(focusMinutes, 1)) * 60))
                        .font(.system(size: 13, weight: .semibold, design: .rounded))
                        .monospacedDigit()
                        .foregroundStyle(textTint)
                        .lineLimit(1)
                        .contentTransition(.numericText())
                    Text(caption)
                        .font(.system(size: 9, weight: .medium))
                        .foregroundStyle(.white.opacity(0.5))
                        .lineLimit(1)
                }
            }
            // 四角的小圆钮
            VStack {
                HStack {
                    control("forward.end", help: "跳过这一段", enabled: pomodoro.isActive, prominent: false) { pomodoro.skip() }
                    Spacer(minLength: 0)
                    control("stop.fill", help: "停止，放弃这一轮", enabled: pomodoro.isActive, prominent: false) { pomodoro.abandon() }
                }
                Spacer(minLength: 0)
                HStack {
                    control(pomodoro.isRunning ? "pause.fill" : "play.fill",
                            help: pomodoro.isRunning ? "暂停" : (pomodoro.isActive ? "继续" : "开始专注"),
                            enabled: true, prominent: true) { pomodoro.togglePause() }
                    Spacer(minLength: 0)
                    control(soundEnabled ? "speaker.wave.2.fill" : "speaker.slash.fill",
                            help: soundEnabled ? "提示音开着，点了静音" : "已静音，点了恢复提示音",
                            enabled: true, prominent: false) { pomodoro.toggleMuted() }
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    /// 环画到哪：这一段已经走过的比例
    private var progress: Double {
        guard pomodoro.isActive, pomodoro.phaseDuration > 0 else { return 0 }
        return min(max(1 - pomodoro.remaining / pomodoro.phaseDuration, 0), 1)
    }

    private var tint: Color { IslandPomodoroStyle.tint(for: pomodoro.phase) }

    private var textTint: Color {
        pomodoro.isActive ? (pomodoro.isPaused ? .white.opacity(0.55) : .white) : .white.opacity(0.45)
    }

    /// 环底下那一行小字：空闲「番茄钟」；休息写「第 n 轮 · 短休息」；专注写「专注 · 第 n 轮」；暂停时前面点一下
    private var caption: String {
        guard let phase = pomodoro.phase else { return "番茄钟" }
        let round = "第 \(pomodoro.roundNumber) 轮"
        if pomodoro.isPaused { return "已暂停" }
        return phase.isBreak ? "\(round) · \(phase.title)" : "专注 · \(round)"
    }

    private func control(_ symbol: String, help: String, enabled: Bool, prominent: Bool, action: @escaping () -> Void) -> some View {
        IslandPomodoroControlButton(symbol: symbol, diameter: Self.buttonDiameter, pointSize: 7,
                                    enabled: enabled, prominent: prominent, help: help, action: action)
    }
}

/// 大圆环态（一轮开始后主页上只留它）：居中的大圆环，底下压着一层模糊的「专注中」，环下面一排四颗圆钮。
/// 圆环里的字是剩下的时间，换了数字滚动一下
struct IslandPomodoroBigRing: View {
    @ObservedObject private var pomodoro = PomodoroManager.shared
    @ObservedObject private var todoStore = IslandTodoStore.shared
    @Default(.islandPomodoroSoundEnabled) private var soundEnabled
    private static let ringDiameter: CGFloat = 104
    private static let buttonDiameter: CGFloat = 26

    /// 完整页左边大计时器、右边任务表（今天 + 已过期的未完成待办）
    var body: some View {
        let tint = IslandPomodoroStyle.tint(for: pomodoro.phase)
        HStack(spacing: 22) {
            VStack(spacing: 8) {
                ZStack {
                    // 背景里那几个模糊的大字
                    Text(pomodoro.phase?.statusWord ?? "番茄钟")
                        .font(.system(size: 64, weight: .bold))
                        .foregroundStyle(tint.opacity(0.32))
                        .blur(radius: 14)
                        .lineLimit(1)
                        .fixedSize()
                        .allowsHitTesting(false)
                    IslandPomodoroRing(
                        progress: progress,
                        diameter: Self.ringDiameter,
                        lineWidth: 7,
                        tint: tint
                    ) {
                        VStack(spacing: 1) {
                            Text(pomodoro.remainingText)
                                .font(.system(size: 28, weight: .semibold, design: .rounded))
                                .monospacedDigit()
                                .foregroundStyle(pomodoro.isPaused ? .white.opacity(0.55) : .white)
                                .lineLimit(1)
                                .contentTransition(.numericText())
                            Text(caption)
                                .font(.system(size: 10, weight: .medium))
                                .foregroundStyle(.white.opacity(0.5))
                                .lineLimit(1)
                        }
                    }
                }
                HStack(spacing: 10) {
                    IslandPomodoroControlButton(symbol: "forward.end", diameter: Self.buttonDiameter, pointSize: 11,
                                                enabled: true, prominent: false, help: "跳过这一段") { pomodoro.skip() }
                    IslandPomodoroControlButton(symbol: "stop.fill", diameter: Self.buttonDiameter, pointSize: 11,
                                                enabled: true, prominent: false, help: "停止，放弃这一轮") { pomodoro.abandon() }
                    IslandPomodoroControlButton(symbol: pomodoro.isRunning ? "pause.fill" : "play.fill",
                                                diameter: Self.buttonDiameter, pointSize: 11,
                                                enabled: true, prominent: true,
                                                help: pomodoro.isRunning ? "暂停" : "继续") { pomodoro.togglePause() }
                    IslandPomodoroControlButton(symbol: soundEnabled ? "speaker.wave.2.fill" : "speaker.slash.fill",
                                                diameter: Self.buttonDiameter, pointSize: 11,
                                                enabled: true, prominent: false,
                                                help: soundEnabled ? "提示音开着，点了静音" : "已静音，点了恢复提示音") {
                        pomodoro.toggleMuted()
                    }
                }
            }
            .frame(width: 232)
            Rectangle()
                .fill(Color.white.opacity(0.08))
                .frame(width: 1)
            taskTable
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private var focusTasks: [IslandTodoItem] {
        let now = Date()
        let calendar = Calendar.current
        let due = todoStore.items.filter {
            !$0.isDone && IslandTodoBoard.dayOffset(of: $0.dueDate, from: now, calendar: calendar) <= 0
        }
        return due.sorted { lhs, rhs in
            let leftOffset = IslandTodoBoard.dayOffset(of: lhs.dueDate, from: now, calendar: calendar)
            let rightOffset = IslandTodoBoard.dayOffset(of: rhs.dueDate, from: now, calendar: calendar)
            if leftOffset != rightOffset { return leftOffset < rightOffset }
            if lhs.isImportant != rhs.isImportant { return lhs.isImportant }
            if lhs.createdAt != rhs.createdAt { return lhs.createdAt < rhs.createdAt }
            return lhs.id.uuidString < rhs.id.uuidString
        }
    }

    private var taskTable: some View {
        let tasks = focusTasks
        return VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 5) {
                Text("任务表")
                    .font(.system(size: 10.5, weight: .semibold))
                    .foregroundStyle(.white.opacity(0.86))
                Text("\(tasks.count) 项")
                    .font(.system(size: 9.5, weight: .medium))
                    .monospacedDigit()
                    .foregroundStyle(.white.opacity(0.4))
                Spacer(minLength: 0)
            }
            .frame(height: 16)
            ScrollView(.vertical, showsIndicators: false) {
                VStack(alignment: .leading, spacing: 1) {
                    if tasks.isEmpty {
                        Text("今天没有待办")
                            .font(.system(size: 9.5))
                            .foregroundStyle(.white.opacity(0.32))
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(.top, 4)
                    } else {
                        ForEach(tasks) { item in
                            IslandTodoFullRow(item: item, showsDate: true)
                        }
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .frame(maxHeight: .infinity, alignment: .topLeading)
    }

    private var progress: Double {
        guard pomodoro.isActive, pomodoro.phaseDuration > 0 else { return 0 }
        return min(max(1 - pomodoro.remaining / pomodoro.phaseDuration, 0), 1)
    }

    /// 环里的小字：这一组里的第几轮、一组几轮（长休息之后回 1，口径见 `PomodoroManager.roundInSet`）；
    /// 暂停时写「已暂停 · 第 n/m 轮」
    private var caption: String {
        guard let phase = pomodoro.phase else { return "" }
        let inRound = "第 \(pomodoro.roundInSet)/\(pomodoro.longBreakIntervalDisplay) 轮"
        if pomodoro.isPaused { return "已暂停 · \(inRound)" }
        return phase.isBreak ? "\(phase.title) · \(inRound)" : inRound
    }
}

// MARK: - 零件

/// 番茄钟的配色。圆环是 NookX 那种棕橙色（实拍取不到精确色值，先定一个，待定）；休息段换绿色，
/// 一眼分得出是在专注还是在歇
enum IslandPomodoroStyle {
    /// 专注段的圆环（棕橙）
    static let focusTint = Color(.sRGB, red: 0.85, green: 0.52, blue: 0.28)
    /// 休息段的圆环（沿用日历月历格里「已过去的日子」那个绿）
    static let breakTint = IslandBoardStyle.calendarDayPast

    static func tint(for phase: PomodoroPhase?) -> Color {
        phase?.isBreak == true ? breakTint : focusTint
    }
}

/// 一颗圆钮（卡片四角的那四颗、大圆环下面那四颗共用）：平时底色 `#2A2A2A`，醒目的那颗 `#3A3A3A`，
/// 悬停亮一档；点不了的整颗淡下去
struct IslandPomodoroControlButton: View {
    let symbol: String
    let diameter: CGFloat
    let pointSize: CGFloat
    var enabled = true
    var prominent = false
    var help: String
    let action: () -> Void

    @State private var isHovering = false

    var body: some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: pointSize, weight: .semibold))
                .foregroundStyle(.white.opacity(enabled ? 0.9 : 0.3))
                .frame(width: diameter, height: diameter)
                .background(
                    Circle()
                        .fill(isHovering && enabled
                              ? IslandBoardStyle.chromeFillHover
                              : (prominent ? IslandBoardStyle.chromeFill : IslandBoardStyle.pillFill))
                )
                .contentShape(Circle())
        }
        .buttonStyle(PlainButtonStyle())
        .disabled(!enabled)
        .onHover { isHovering = $0 }
        .animation(.easeOut(duration: 0.1), value: isHovering)
        .help(help)
        .accessibilityLabel(help)
    }
}

/// 圆环倒计时：一圈底轨、一段按进度描的弧（从 12 点起顺时针），中间放字
struct IslandPomodoroRing<Content: View>: View {
    let progress: Double
    let diameter: CGFloat
    let lineWidth: CGFloat
    let tint: Color
    @ViewBuilder let content: () -> Content

    var body: some View {
        ZStack {
            // 环里压一层黑：大圆环底下那几个模糊的大字不穿过数字
            Circle()
                .fill(Color.black.opacity(0.82))
            Circle()
                .stroke(Color.white.opacity(0.10), lineWidth: lineWidth)
            Circle()
                .trim(from: 0, to: progress)
                .stroke(tint, style: StrokeStyle(lineWidth: lineWidth, lineCap: .round))
                .rotationEffect(.degrees(-90))
            content()
        }
        .frame(width: diameter, height: diameter)
        .animation(.linear(duration: 0.5), value: progress)
    }
}
