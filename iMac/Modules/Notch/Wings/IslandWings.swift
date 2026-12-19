import AppKit
import Combine
import Defaults
import SwiftUI

/// 收起态的翅膀：刘海两侧长出来的那两块，放常驻图标和当前一句歌词。
///
/// 这里只决定「此刻左右两侧各显示什么」；画到刘海上、给菜单让位是
/// `IslandClosedWingLayout` 和 ContentView 的事。同一个优先级：歌词 > 常驻图标。歌词长在哪一侧看
/// 「歌词位置」（自动 / 左侧 / 右侧）：自动是右侧优先，右侧选了图标而左侧空着时改长在左侧，
/// 两边都有东西时歌词顶掉右侧的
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
    /// 前台应用的图标，按 bundle id 缓存（取图标要走磁盘）
    private static var appIconCache: [String: NSImage] = [:]

    /// 自测：顶替真实菜单——假设刘海两侧到最近的菜单各剩这么宽（inf = 那一侧没菜单）。nil = 量真实菜单。
    /// 翅膀内容没变时落位也会变，所以要发布出去，ContentView 才会重画
    @Published private(set) var debugRooms: (leading: CGFloat, trailing: CGFloat)?

    private init() {}

    // MARK: 选择

    /// 两侧各选了哪枚常驻图标。总开关关着时都不长（选了什么照旧留着）；自测的临时覆盖不算在总开关里
    var leadingIcon: IslandResidentIcon? {
        if let debugLeadingIcon { return debugLeadingIcon }
        guard Defaults[.islandResidentIconsEnabled] else { return nil }
        return IslandResidentIcon.named(Defaults[.islandResidentIconLeading])
    }

    var trailingIcon: IslandResidentIcon? {
        if let debugTrailingIcon { return debugTrailingIcon }
        guard Defaults[.islandResidentIconsEnabled] else { return nil }
        return IslandResidentIcon.named(Defaults[.islandResidentIconTrailing])
    }

    private var lyricsEnabled: Bool {
        debugLyricsEnabled ?? Defaults[.islandWingLyrics]
    }

    private var lyricSide: IslandWingLyricSide {
        IslandWingLyricSide(rawValue: Defaults[.islandWingLyricSide]) ?? .auto
    }

    /// 有没有哪种翅膀可能长出来。收起态的窗口宽度按它留（见 `windowWidthFloor`）
    var isEnabled: Bool {
        leadingIcon != nil || trailingIcon != nil || debugLyric != nil || (lyricsEnabled && Defaults[.enableLyrics])
            || (Defaults[.islandFrontAppLink] && !Defaults[.enableMinimalisticUI] && Defaults[.islandResidentIconsEnabled])
    }

    /// 前台应用联动开着时左侧翅膀显示的东西（拿不到前台应用就没有）
    private var frontAppContent: IslandWingContent? {
        // 自测给了临时覆盖（哪一侧都算）就不掺进前台应用，免得盖掉用户真实的偏好
        guard debugLeadingIcon == nil, debugTrailingIcon == nil,
              Defaults[.islandFrontAppLink], Defaults[.islandResidentIconsEnabled], !Defaults[.enableMinimalisticUI]
        else { return nil }
        return residentContent(.frontmostApp)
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
            Defaults.publisher(.islandResidentIconsEnabled, options: []).map { _ in () }.eraseToAnyPublisher(),
            Defaults.publisher(.islandWingLyrics, options: []).map { _ in () }.eraseToAnyPublisher(),
            Defaults.publisher(.islandWingLyricSide, options: []).map { _ in () }.eraseToAnyPublisher(),
            Defaults.publisher(.islandFrontAppLink, options: []).map { _ in () }.eraseToAnyPublisher(),
            Defaults.publisher(.enableMinimalisticUI, options: []).map { _ in () }.eraseToAnyPublisher(),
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
        // 前台应用联动：换了个应用在前台就换显示。单独订阅：它只要重排两侧内容，不用重起采样 / 对表
        NSWorkspace.shared.notificationCenter
            .publisher(for: NSWorkspace.didActivateApplicationNotification)
            .receive(on: RunLoop.main)
            .sink { [weak self] _ in self?.refreshContents() }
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
        // 前台应用联动：左侧不看选的图标，换成前台应用；拿不到时退回选的那枚
        if let app = frontAppContent {
            left = app
        }
        if let lyric = lyricContent() {
            switch lyricSide {
            case .leading:
                // 歌词钉在左侧：左侧选了图标时顶掉它
                left = lyric
            case .trailing:
                right = lyric
            case .auto:
                // 右侧优先；右侧选了图标而左侧空着时改到左侧；两侧都有图标时顶掉右侧
                if right == nil {
                    right = lyric
                } else if left == nil {
                    left = lyric
                } else {
                    right = lyric
                }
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
            // 带闪电的电池符号只有 battery.100percent.bolt 一个（其余档位在这台系统的字库里没有），
            // 没充满时用不带闪电的档位符号，充没电看悬停出来的详情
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
                symbolName: charging && level == "100" ? "battery.100percent.bolt" : "battery.\(level)percent",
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
                symbolName: Self.bluetoothSymbol(for: device.key),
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

        case .cpuMemory:
            guard hasRateSample else { return nil }
            let snapshot = metrics ?? MetricsSnapshot()
            guard snapshot.memoryTotal > 0 else { return nil }
            return IslandWingContent(
                kind: .resident(icon),
                symbolName: "circle.hexagongrid",
                text: "\(Int((snapshot.cpuUsage * 100).rounded()))%·\(IslandWingFormat.bytes(snapshot.memoryUsed))",
                detail: "处理器 \(Int((snapshot.cpuUsage * 100).rounded()))% · 内存 \(IslandWingFormat.bytesLong(snapshot.memoryUsed)) / \(IslandWingFormat.bytesLong(snapshot.memoryTotal))",
                tint: white,
                reserveText: "100%·888G"
            )

        case .temperature:
            guard let temperature = metrics?.cpuTemperature, temperature > 0 else { return nil }
            return IslandWingContent(
                kind: .resident(icon),
                symbolName: "thermometer.medium",
                text: "\(Int(temperature.rounded()))°",
                detail: "处理器 \(Int(temperature.rounded()))°",
                tint: temperature >= 90 ? Color(red: 1.0, green: 0.56, blue: 0.46) : white,
                reserveText: "188°"
            )

        case .fan:
            guard let rpm = metrics?.fanSpeeds.first, rpm > 0 else { return nil }
            return IslandWingContent(
                kind: .resident(icon),
                symbolName: "fan.fill",
                text: "\(rpm)",
                detail: (metrics?.fanSpeeds.count ?? 1) > 1 ? "风扇 \((metrics?.fanSpeeds ?? []).map(String.init).joined(separator: " / ")) 转/分" : "风扇 \(rpm) 转/分",
                tint: white,
                reserveText: "8888"
            )

        case .frontmostApp:
            // 对标 NookX 的「前台应用联动」：平时显示前台应用的名字和图标，悬停看 bundle id。
            // iMac 自己在前台（比如设置窗口刚关掉那一下）不算，不然闪一下
            guard let app = NSWorkspace.shared.frontmostApplication,
                  app.processIdentifier != ProcessInfo.processInfo.processIdentifier,
                  let name = app.localizedName ?? app.bundleIdentifier else { return nil }
            let shortName = name.count > 14 ? String(name.prefix(13)) + "…" : name
            return IslandWingContent(
                kind: .resident(icon),
                symbolName: "app",
                text: shortName,
                detail: app.bundleIdentifier ?? name,
                tint: white,
                reserveText: nil,
                appIcon: Self.appIcon(for: app)
            )

        case .dayProgress, .weekProgress, .monthProgress, .yearProgress:
            let percent = IslandResidentIcon.periodProgress(of: icon, now: now)
            let remainingSeconds = IslandResidentIcon.periodRemaining(of: icon, now: now)
            let remainingMinutes = Int(remainingSeconds / 60)
            return IslandWingContent(
                kind: .resident(icon),
                symbolName: icon.symbolName,
                text: "\(percent)%",
                detail: "\(icon.periodTitle)已过 \(percent)% · \(IslandWingFormat.remaining(minutes: remainingMinutes))",
                tint: white,
                reserveText: "100%"
            )
        }
    }

    /// 前台应用的图标：按 bundle id 缓存；拿不到就 nil（画占位的 SF Symbol）
    private static func appIcon(for app: NSRunningApplication) -> NSImage? {
        let key = app.bundleIdentifier ?? String(app.processIdentifier)
        if let cached = appIconCache[key] { return cached }
        guard let bundleURL = app.bundleURL else { return nil }
        let icon = NSWorkspace.shared.icon(forFile: bundleURL.path)
        appIconCache[key] = icon
        return icon
    }

    /// 蓝牙设备的图标：从名字里认耳机 / 鼠标 / 键盘，认不出用无线的波点
    /// （SF Symbols 7 里没有「bluetooth」这个符号名了，写它出来是空的）
    static func bluetoothSymbol(for name: String) -> String {
        let lower = name.lowercased()
        if lower.contains("airpods") || lower.contains("耳机") || lower.contains("buds") || lower.contains("pods") { return "headphones" }
        if lower.contains("mouse") || lower.contains("鼠标") { return "computermouse" }
        if lower.contains("keyboard") || lower.contains("键盘") { return "keyboard" }
        return "dot.radiowaves.left.and.right"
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
