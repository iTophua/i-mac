import AppKit
import Combine
import Defaults
import SwiftUI

/// 收起态的翅膀：刘海两侧长出来的那两块，放常驻图标和当前一句歌词。
///
/// 这里只决定「此刻左右两侧各显示什么」；画到刘海上、给菜单让位是
/// `IslandClosedWingLayout` 和 ContentView 的事。同一个优先级：歌词 > 常驻图标——
/// 歌词默认长在右侧，右侧选了图标而左侧空着时改长在左侧，两边都有东西时歌词顶掉右侧的
@MainActor
final class IslandWings: ObservableObject {
    static let shared = IslandWings()

    @Published private(set) var leading: IslandWingContent?
    @Published private(set) var trailing: IslandWingContent?

    /// 歌词翅膀最长到哪，再长的句子截断（常驻图标自己就短，不受它限）
    static let maxLyricWidth: CGFloat = 220
    /// 系统指标多久采一次（和监控模块的前台采集一个节奏）
    private static let metricsInterval: TimeInterval = 2

    private var metrics: MetricsSnapshot?
    private var metricsTimer: Timer?
    private var metricsBaseline: MetricsCollector.Baseline?
    /// 上一拍还没采完就不再叠一拍
    private var isSampling = false
    /// 网速 / CPU 是两拍差出来的，第一拍只有基线、没有数。有数之前那两只翅膀不长（别先挂一个 0）
    private var hasRateSample = false
    private var minuteTimer: Timer?
    private var cancellables = Set<AnyCancellable>()
    private var isRunning = false
    /// 上次窗口按它留宽度时的状态；变了要让窗口重量一次
    private var windowSizedForEnabled: Bool?

    /// 自测用的临时覆盖（不写偏好，进程退出即失效）
    private(set) var debugLeadingIcon: IslandResidentIcon?
    private(set) var debugTrailingIcon: IslandResidentIcon?
    private(set) var debugLyric: String?
    private(set) var debugLyricsEnabled: Bool?
    /// 自测：顶替真实菜单——假设刘海两侧到最近的菜单各剩这么宽（inf = 那一侧没菜单）。nil = 量真实菜单。
    /// 翅膀内容没变时落位也会变，所以要发布出去，ContentView 才会重画
    @Published private(set) var debugRooms: (leading: CGFloat, trailing: CGFloat)?

    private init() {}

    // MARK: 选择

    var leadingIcon: IslandResidentIcon? {
        debugLeadingIcon ?? IslandResidentIcon.named(Defaults[.islandResidentIconLeading])
    }

    var trailingIcon: IslandResidentIcon? {
        debugTrailingIcon ?? IslandResidentIcon.named(Defaults[.islandResidentIconTrailing])
    }

    private var lyricsEnabled: Bool {
        debugLyricsEnabled ?? Defaults[.islandWingLyrics]
    }

    /// 有没有哪种翅膀可能长出来。收起态的窗口宽度按它留（见 `windowWidthFloor`）
    var isEnabled: Bool {
        leadingIcon != nil || trailingIcon != nil || debugLyric != nil || (lyricsEnabled && Defaults[.enableLyrics])
    }

    /// 窗口至少这么宽才装得下翅膀：刘海居中，两侧各留「上游的封面 / 频谱 + 最长的那只翅膀」。
    /// 极简界面下不长翅膀，也就不留
    func windowWidthFloor(notchWidth: CGFloat) -> CGFloat {
        guard isEnabled, !Defaults[.enableMinimalisticUI] else { return 0 }
        // 180 = 上游自己那对翅膀最长的时候（封面 32、计时倒计时约 100）+ 悬停长出来的 8 + 余量；
        // 28 是窗口给阴影留的边（addShadowPadding），算在窗口宽里
        let sideAllowance = Self.maxLyricWidth + 180
        return notchWidth + sideAllowance * 2 + 28
    }

    // MARK: 起停（跟着引擎）

    func start() {
        guard !isRunning else { return }
        isRunning = true
        let music = MusicManager.shared
        Publishers.MergeMany(
            Defaults.publisher(.islandResidentIconLeading, options: []).map { _ in () }.eraseToAnyPublisher(),
            Defaults.publisher(.islandResidentIconTrailing, options: []).map { _ in () }.eraseToAnyPublisher(),
            Defaults.publisher(.islandWingLyrics, options: []).map { _ in () }.eraseToAnyPublisher(),
            Defaults.publisher(.enableLyrics, options: []).map { _ in () }.eraseToAnyPublisher(),
            Defaults.publisher(.careOffWorkTime, options: []).map { _ in () }.eraseToAnyPublisher(),
            music.$currentLyrics.map { _ in () }.eraseToAnyPublisher(),
            music.$lyricsAvailability.map { _ in () }.eraseToAnyPublisher(),
            music.$isPlaying.map { _ in () }.eraseToAnyPublisher(),
            music.$isPlayerIdle.map { _ in () }.eraseToAnyPublisher(),
            LockScreenWeatherManager.shared.$snapshot.map { _ in () }.eraseToAnyPublisher()
        )
        .receive(on: RunLoop.main)
        .sink { [weak self] _ in self?.refresh() }
        .store(in: &cancellables)
        // 睡醒之后整分钟的拍子可能已经偏了：重新对一次表
        NSWorkspace.shared.notificationCenter
            .publisher(for: NSWorkspace.didWakeNotification)
            .receive(on: RunLoop.main)
            .sink { [weak self] _ in
                self?.stopMinuteTick()
                self?.syncMinuteTick()
            }
            .store(in: &cancellables)
        refresh()
    }

    func stop() {
        isRunning = false
        cancellables.removeAll()
        stopMetricsSampling()
        stopMinuteTick()
        stopWeatherRefresh()
        metrics = nil
        publish(leading: nil, trailing: nil)
    }

    // MARK: 自测

    func debugOverride(
        leading: IslandResidentIcon?, trailing: IslandResidentIcon?, lyric: String?, lyricsEnabled: Bool?,
        rooms: (leading: CGFloat, trailing: CGFloat)? = nil
    ) {
        debugLeadingIcon = leading
        debugTrailingIcon = trailing
        debugLyric = lyric
        debugLyricsEnabled = lyricsEnabled
        debugRooms = rooms
        refresh()
    }

    func debugClearOverrides() {
        debugOverride(leading: nil, trailing: nil, lyric: nil, lyricsEnabled: nil, rooms: nil)
    }

    /// 自测用：此刻的采样读数
    var debugMetrics: MetricsSnapshot? { metrics }

    #if DEBUG
    /// 自测用：ContentView 按屏幕报上来的落位决策（有没有给菜单让位、两侧还剩多少）。键是屏幕名
    var debugPlans: [String: String] = [:]
    #endif

    // MARK: 每次有变化

    private func refresh() {
        guard isRunning else { return }
        syncMetricsSampling()
        syncMinuteTick()
        syncWeatherRefresh()
        // 翅膀开了或关了，窗口留的宽度不一样
        if windowSizedForEnabled != isEnabled {
            windowSizedForEnabled = isEnabled
            AppDelegate.shared?.refreshWindowSize()
        }
        refreshContents()
    }

    private func refreshContents() {
        var left = leadingIcon.flatMap(residentContent)
        var right = trailingIcon.flatMap(residentContent)
        if let lyric = lyricContent() {
            if right == nil {
                right = lyric
            } else if left == nil {
                left = lyric
            } else {
                right = lyric
            }
        }
        publish(leading: left, trailing: right)
    }

    private func publish(leading newLeading: IslandWingContent?, trailing newTrailing: IslandWingContent?) {
        guard newLeading != leading || newTrailing != trailing else { return }
        // 哪一侧长了东西 / 换了东西、歌词换了句子：带着动画；只是数字变了就直接换
        let animated = !newLeading.isSameSlot(as: leading)
            || !newTrailing.isSameSlot(as: trailing)
            || newLeading?.kind == .lyric || newTrailing?.kind == .lyric
        let apply = {
            self.leading = newLeading
            self.trailing = newTrailing
        }
        if animated {
            withAnimation(.smooth(duration: 0.28), apply)
        } else {
            apply()
        }
    }

    // MARK: 各块内容

    private func lyricContent() -> IslandWingContent? {
        if let debugLyric {
            return Self.lyric(debugLyric)
        }
        guard lyricsEnabled, Defaults[.enableLyrics] else { return nil }
        let music = MusicManager.shared
        guard music.isPlaying, !music.isPlayerIdle, music.lyricsAvailability == .timed else { return nil }
        let text = music.currentLyrics.trimmingCharacters(in: .whitespacesAndNewlines)
        // 加载中 / 没找到 / 作词作曲那几行都不算
        guard LyricTextSemantics.isLyric(text) else { return nil }
        return Self.lyric(text)
    }

    private static func lyric(_ text: String) -> IslandWingContent {
        IslandWingContent(
            kind: .lyric,
            symbolName: "music.quarternote.3",
            text: text,
            detail: text,
            tint: .white.opacity(0.92),
            reserveText: nil
        )
    }

    private func residentContent(_ icon: IslandResidentIcon) -> IslandWingContent? {
        let now = Date()
        let white = Color.white.opacity(0.88)
        switch icon {
        case .networkSpeed:
            // 第一拍只有基线，差不出网速
            guard hasRateSample else { return nil }
            let snapshot = metrics ?? MetricsSnapshot()
            return IslandWingContent(
                kind: .resident(icon),
                symbolName: "arrow.down",
                text: IslandWingFormat.bytesPerSecond(snapshot.networkDownBytesPerSec),
                detail: "↓ \(IslandWingFormat.bytesPerSecond(snapshot.networkDownBytesPerSec))/s   ↑ \(IslandWingFormat.bytesPerSecond(snapshot.networkUpBytesPerSec))/s",
                tint: white,
                reserveText: "888.8M"
            )

        case .battery:
            let percent = metrics?.batteryPercent ?? -1
            // 没有电池（台式机）就不显示
            guard percent >= 0 else { return nil }
            let charging = metrics?.batteryCharging ?? false
            let level = percent >= 95 ? "100" : percent >= 70 ? "75" : percent >= 40 ? "50" : percent >= 15 ? "25" : "0"
            let remaining = metrics?.batteryTimeRemainingMinutes ?? -1
            let detail: String
            if charging {
                detail = "正在充电 · \(Int(percent))%"
            } else if remaining >= 0 {
                detail = "还能用 \(IslandWingFormat.remaining(minutes: remaining)) · \(Int(percent))%"
            } else {
                detail = "\(Int(percent))%"
            }
            return IslandWingContent(
                kind: .resident(icon),
                symbolName: "battery.\(level)percent" + (charging ? ".bolt" : ""),
                text: "\(Int(percent))%",
                detail: detail,
                tint: percent < 20 && !charging ? Color(red: 1.0, green: 0.56, blue: 0.46) : white,
                reserveText: "100%"
            )

        case .bluetooth:
            guard let devices = metrics?.bluetoothBatteries, !devices.isEmpty,
                  let device = devices.sorted(by: { $0.key.localizedCaseInsensitiveCompare($1.key) == .orderedAscending }).first
            else { return nil }
            return IslandWingContent(
                kind: .resident(icon),
                symbolName: "bluetooth",
                text: "\(device.value)%",
                detail: "\(device.key) · \(device.value)%",
                tint: Color(red: 0.40, green: 0.72, blue: 1.0),
                reserveText: "100%"
            )

        case .clock:
            return IslandWingContent(
                kind: .resident(icon),
                symbolName: "clock",
                text: IslandWingFormat.clock(now),
                detail: IslandWingFormat.date(now),
                tint: white,
                reserveText: "00:00"
            )

        case .weather:
            guard let snapshot = LockScreenWeatherManager.shared.snapshot, snapshot.showsWeather else { return nil }
            // `temperatureText` 自带度数符号，取不到数时是 "--"；有的数据源另给数值型的那份
            let temperature: String
            if let info = snapshot.temperatureInfo {
                temperature = info.displayCurrent + "°"
            } else if snapshot.temperatureText.hasSuffix("°") {
                temperature = snapshot.temperatureText
            } else if snapshot.temperatureText == "--" {
                return nil
            } else {
                temperature = snapshot.temperatureText + "°"
            }
            var detail = WeatherWidgetView.chineseCondition(for: snapshot.symbolName) ?? snapshot.description
            if let high = snapshot.temperatureInfo?.displayMaximum, let low = snapshot.temperatureInfo?.displayMinimum {
                detail += " · 最高 \(high)° 最低 \(low)°"
            }
            return IslandWingContent(
                kind: .resident(icon),
                symbolName: snapshot.symbolName,
                text: temperature,
                detail: detail,
                tint: Color(red: 1.0, green: 0.76, blue: 0.30),
                reserveText: "−88°"
            )

        case .calendar:
            let day = Calendar.current.component(.day, from: now)
            return IslandWingContent(
                kind: .resident(icon),
                symbolName: "calendar",
                text: "\(day)",
                detail: IslandWingFormat.date(now),
                tint: Color(red: 1.0, green: 0.42, blue: 0.42),
                reserveText: "88"
            )

        case .offWork:
            let nowMinutes = IslandDoNotDisturb.minutesSinceMidnight(now)
            let target = Defaults[.careOffWorkTime]
            var delta = target - nowMinutes
            // 下班时间设在凌晨：前半夜算的是「今天下班」还是「明天下班」，按离得近的那个算
            if delta < -12 * 60 { delta += 24 * 60 }
            let clock = String(format: "%d:%02d", target / 60, target % 60)
            return IslandWingContent(
                kind: .resident(icon),
                symbolName: delta <= 0 ? "checkmark.circle.fill" : "briefcase",
                text: delta <= 0 ? "下班" : IslandWingFormat.countdown(minutes: delta),
                detail: delta <= 0 ? "\(clock) 下班 · 到点了" : "\(clock) 下班 · 还有 \(IslandWingFormat.remaining(minutes: delta))",
                tint: Color(red: 1.0, green: 0.64, blue: 0.30),
                reserveText: "88:88"
            )

        case .cpu:
            // 第一拍只有基线，差不出占用
            guard hasRateSample else { return nil }
            let snapshot = metrics ?? MetricsSnapshot()
            return IslandWingContent(
                kind: .resident(icon),
                symbolName: "cpu",
                text: "\(Int((snapshot.cpuUsage * 100).rounded()))%",
                detail: "用户 \(Int((snapshot.cpuUserUsage * 100).rounded()))% · 系统 \(Int((snapshot.cpuSystemUsage * 100).rounded()))%",
                tint: white,
                reserveText: "100%"
            )

        case .memory:
            let snapshot = metrics ?? MetricsSnapshot()
            guard snapshot.memoryTotal > 0 else { return nil }
            return IslandWingContent(
                kind: .resident(icon),
                symbolName: "memorychip",
                text: IslandWingFormat.bytes(snapshot.memoryUsed),
                detail: "已用 \(IslandWingFormat.bytesLong(snapshot.memoryUsed)) · 共 \(IslandWingFormat.bytesLong(snapshot.memoryTotal))",
                tint: white,
                reserveText: "888.8G"
            )

        case .disk:
            let snapshot = metrics ?? MetricsSnapshot()
            guard snapshot.diskTotal > 0 else { return nil }
            let freeRatio = Double(snapshot.diskFree) / Double(snapshot.diskTotal)
            return IslandWingContent(
                kind: .resident(icon),
                symbolName: "internaldrive",
                text: IslandWingFormat.bytes(snapshot.diskFree),
                detail: "剩余 \(IslandWingFormat.bytesLong(snapshot.diskFree)) · 共 \(IslandWingFormat.bytesLong(snapshot.diskTotal))",
                tint: freeRatio < 0.1 ? Color(red: 1.0, green: 0.56, blue: 0.46) : white,
                reserveText: "888.8G"
            )
        }
    }

    // MARK: 系统指标采样

    private var needsMetrics: Bool {
        [leadingIcon, trailingIcon].compactMap { $0 }.contains { $0.needsMetrics }
    }

    private func syncMetricsSampling() {
        if needsMetrics {
            guard metricsTimer == nil else { return }
            let timer = Timer(timeInterval: Self.metricsInterval, repeats: true) { [weak self] _ in
                MainActor.assumeIsolated { self?.sampleMetrics() }
            }
            RunLoop.main.add(timer, forMode: .common)
            metricsTimer = timer
            sampleMetrics()
        } else {
            stopMetricsSampling()
        }
    }

    private func stopMetricsSampling() {
        metricsTimer?.invalidate()
        metricsTimer = nil
        metricsBaseline = nil
        hasRateSample = false
    }

    /// 只借监控模块的纯采样函数（不碰它的采集器状态：不评估告警、不记历史），
    /// 差分基线自己攒；重活照旧放后台
    private func sampleMetrics() {
        guard !isSampling else { return }
        let baseline = metricsBaseline
        isSampling = true
        Task.detached(priority: .utility) {
            let result = MetricsCollector.takeSnapshot(baseline: baseline)
            await MainActor.run { [weak self] in
                guard let self else { return }
                self.isSampling = false
                guard self.metricsTimer != nil else { return }
                self.metricsBaseline = MetricsCollector.Baseline(
                    total: result.newTotal,
                    idle: result.newIdle,
                    user: result.newUser,
                    system: result.newSystem,
                    coreTotals: result.newCoreTotals,
                    coreIdles: result.newCoreIdles,
                    net: result.newNet,
                    // 本拍的时间：下一拍拿它算间隔（计数器也是这一拍的，两边要对得上）
                    time: Date()
                )
                self.hasRateSample = baseline != nil
                self.metrics = result.snapshot
                self.refreshContents()
            }
        }
    }

    // MARK: 天气

    private var weatherTask: Task<Void, Never>?

    /// 选了天气图标就定时取（管理器自己还有一层按设置间隔的节流）。没选时不联网、不定位
    private func syncWeatherRefresh() {
        let wanted = [leadingIcon, trailingIcon].contains { $0?.needsWeather == true }
        if wanted {
            guard weatherTask == nil else { return }
            weatherTask = Task { @MainActor in
                // 任务句柄只由 stopWeatherRefresh 收：循环退出时这里顺手置空的话，
                // 可能刚好把 stop 之后新起的那一个的句柄清掉，之后 stop 就取消不到它了
                while !Task.isCancelled {
                    await LockScreenWeatherManager.shared.refresh()
                    try? await Task.sleep(for: .seconds(10 * 60))
                }
            }
        } else {
            stopWeatherRefresh()
        }
    }

    private func stopWeatherRefresh() {
        weatherTask?.cancel()
        weatherTask = nil
    }

    // MARK: 分钟

    private var needsMinuteTick: Bool {
        [leadingIcon, trailingIcon].compactMap { $0 }.contains { $0.needsMinuteTick }
    }

    /// 对着整分钟跳，别让「18:26」在 18:27 之后还挂几秒
    private func syncMinuteTick() {
        if needsMinuteTick {
            guard minuteTimer == nil else { return }
            let now = Date()
            let toNextMinute = 60 - now.timeIntervalSince1970.truncatingRemainder(dividingBy: 60)
            let timer = Timer(
                fire: now.addingTimeInterval(toNextMinute + 0.2),
                interval: 60,
                repeats: true
            ) { [weak self] _ in
                MainActor.assumeIsolated { self?.refreshContents() }
            }
            RunLoop.main.add(timer, forMode: .common)
            minuteTimer = timer
        } else {
            stopMinuteTick()
        }
    }

    private func stopMinuteTick() {
        minuteTimer?.invalidate()
        minuteTimer = nil
    }
}

#if DEBUG
extension Notification.Name {
    /// iMac 自测：请 ContentView 把落位相关的内部状态写进 `IslandWings.shared.debugPlans`
    static let iMacDebugWingsReport = Notification.Name("iMac.debug.wingsReport")
}
#endif
