import AppKit
import Combine
import Defaults
import SwiftUI

/// 收起态的翅膀：刘海两侧长出来的那两块，放常驻图标、当前一句歌词、番茄钟进行中的两只，
/// 和呈现方式是「刘海两侧」的那条通知。
///
/// 这里只决定「此刻左右两侧各显示什么」；画到刘海上、给菜单让位是
/// `IslandClosedWingLayout` 和 ContentView 的事。同一个优先级：通知 > 日程倒计时 / 会议 > AI Agent > 番茄钟 > 实时活动 > 天气（日落倒计时）> 歌词 > 常驻图标。
/// 通知一次只放一条，默认长在左侧；它只管画，计时、重复提醒、收走都在通知中心
///（见 `IslandNotificationCenter`）。
///
/// 日程倒计时 / 会中免打扰（见 `IslandScheduleMonitor`）占两侧，排在番茄钟之前——会议要开了是最要紧的事；
/// 左边图标 + 标题，右边倒计时（或会议结束的钟点）。到会议结束 / 不在提前窗口里就不长
///
/// 开放接口塞进来的实时活动（`imac://live/…` / 快捷指令，见 `IslandLiveActivityCenter`）占两侧：
/// 左边图标 + 标题，右边右侧文字 / 倒计时 / 进度 / 说明。它排在番茄钟之后、歌词和常驻图标之前——
/// 是用户（或外部的工具）正在跑的一段进度 / 倒计时，比被动的歌词要紧。同一时刻只显示最近开始的一条
///
/// 天气的日落倒计时（见 `IslandWeatherMonitor`）占两侧：左边日落图标 + 「日落」，右边 `m:ss`。
/// 只在日落前半小时到日落这一刻之间出；排在实时活动之后、歌词和常驻图标之前
///
/// AI Agent 的会话状态（见 `IslandAgentBridge`）占两侧：左边 Agent 图标 + 会话标题，右边「待审批 / 运行中」。
/// 待审批优先于运行中；排在日程 / 会议之后、番茄钟之前
///
/// 番茄钟排在歌词前面、常驻图标后面都说不通，所以放在两者之间：
/// - 它是用户主动开的一段专注，还剩多久是这段时间里最要紧的一个数，不能被常驻图标（电量、网速）挤掉；
/// - 歌词是被动的装饰、一句一换，番茄钟进行时让它一让是应该的；通知是外面来的事，永远最优先。
/// 它要占两侧（左「专注中」、右倒计时），所以两边原来长的东西（含前台应用联动、歌词）都先让开；
/// 通知来了照旧顶掉一侧（默认左侧），另一侧的倒计时还在。会话一结束，让开的东西都回来。
/// 「番茄钟 › 收起时在翅膀显示」关着就不长，也不给窗口留宽度
///（见 `pomodoroContents`）
///
/// 歌词长在哪一侧看「歌词位置」（自动 / 左侧 / 右侧）：自动是右侧优先，右侧选了图标而左侧空着时改长在左侧，
/// 两边都有东西时歌词顶掉右侧的
@MainActor
final class IslandWings: ObservableObject {
    static let shared = IslandWings()

    @Published private(set) var leading: IslandWingContent?
    @Published private(set) var trailing: IslandWingContent?

    /// 此刻占着翅膀的那条通知（通知中心交过来的，见 `showNotification`）
    private(set) var notification: IslandNotification?
    /// 翅膀通知此刻在岛上的处境：各块屏的翅膀各报一份（见 `IslandWingView`），这里汇总。
    /// 通知中心拿它决定停留计时走不走、要不要退回胶囊。没承载通知时是 nil
    @Published private(set) var notificationPresence: IslandWingPresence?
    private var presenceReports: [UUID: IslandWingPresenceReport] = [:]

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
    /// 翅膀刚不用留宽度时，推迟缩窗口的那一下（见 `syncWindowWidth`）
    private var windowShrinkTask: Task<Void, Never>?
    /// 窗口刚长开时，推迟换两侧内容的那一下（见 `refresh`）
    private var windowSettleTask: Task<Void, Never>?
    /// 上一次看到的日程翅膀签名（日程标识 + 阶段）：变了才走完整的 `refresh`
    private var scheduleWingSignature: String?
    /// 上一次看到的天气翅膀签名（日落）：变了才走完整的 `refresh`，每秒只换文字
    private var weatherWingSignature: String?
    /// 上一次看到的 Agent 翅膀签名（会话标识 + 状态）：变了才走完整的 `refresh`
    private var agentWingSignature: String?
    /// 断网计时翅膀 / 电池续航翅膀此刻在不在（变了才走完整的 `refresh`；数字变了只重排两侧）
    private var offlineWingVisible = false
    private var batteryLifePresent = false

    /// 前台应用联动右侧信息的临时状态：换前台应用时出现，常驻时间到了收走
    private struct FrontAppInfoState {
        let id: String
        let appName: String
        let bundleID: String?
        let pid: pid_t
        let icon: NSImage?
        let expiresAt: Date
    }
    private var frontAppInfo: FrontAppInfoState?
    private var frontAppInfoClearTask: Task<Void, Never>?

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

    /// 有没有哪种翅膀可能长出来。收起态的窗口宽度按它留（见 `windowWidthFloor`）
    var isEnabled: Bool {
        leadingIcon != nil || trailingIcon != nil || debugLyric != nil || (lyricsEnabled && Defaults[.enableLyrics])
            || Defaults[.islandCompactShowSongName]
            || (Defaults[.islandFrontAppLink] && !Defaults[.enableMinimalisticUI] && Defaults[.islandResidentIconsEnabled])
        // 番茄钟的翅膀不算在这里：它的键默认开着，算上的话没加卡片、没开会话的用户收起态窗口也常年留宽。
        // 有会话时由 `wantsWindowRoom` 自己加上
    }

    /// 设置里让不让番茄钟长翅膀（自测的临时覆盖不算）
    private var pomodoroWingEnabled: Bool {
        Defaults[.islandPomodoroWingEnabled]
    }

    /// 番茄钟的翅膀此刻能不能长：开关开着，而且不是极简界面（极简下什么都不长）
    private var showsPomodoroWing: Bool {
        pomodoroWingEnabled && !Defaults[.enableMinimalisticUI]
    }

    /// 前台应用联动开着时左侧翅膀显示的东西（拿不到前台应用就没有）
    private var frontAppContent: IslandWingContent? {
        // 自测给了临时覆盖（哪一侧都算）就不掺进前台应用，免得盖掉用户真实的偏好
        guard debugLeadingIcon == nil, debugTrailingIcon == nil,
              Defaults[.islandFrontAppLink], Defaults[.islandResidentIconsEnabled], !Defaults[.enableMinimalisticUI]
        else { return nil }
        return residentContent(.frontmostApp)
    }

    // MARK: 前台应用联动右侧信息

    /// 换到新的前台应用：记下这一次的联动信息并排一个「常驻时间」后收走的闹钟
    private func frontAppDidActivate() {
        updateFrontAppInfo()
        refreshContents()
    }

    private func updateFrontAppInfo() {
        frontAppInfoClearTask?.cancel()
        frontAppInfoClearTask = nil
        guard debugLeadingIcon == nil, debugTrailingIcon == nil,
              Defaults[.islandFrontAppLink], Defaults[.islandResidentIconsEnabled], !Defaults[.enableMinimalisticUI],
              let app = NSWorkspace.shared.frontmostApplication,
              app.processIdentifier != ProcessInfo.processInfo.processIdentifier
        else {
            frontAppInfo = nil
            return
        }
        let duration = IslandFrontAppInfoLimits.clampDuration(Defaults[.islandFrontAppInfoDuration])
        guard duration > 0 else {
            frontAppInfo = nil
            return
        }
        let name = app.localizedName ?? app.bundleIdentifier ?? "应用"
        let id = "\(app.bundleIdentifier ?? "")|\(app.processIdentifier)"
        frontAppInfo = FrontAppInfoState(
            id: id, appName: name, bundleID: app.bundleIdentifier, pid: app.processIdentifier,
            icon: Self.appIcon(for: app), expiresAt: Date().addingTimeInterval(duration)
        )
        frontAppInfoClearTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .seconds(duration))
            guard !Task.isCancelled, let self, let info = self.frontAppInfo, info.id == id else { return }
            self.frontAppInfo = nil
            guard self.windowSettleTask == nil else { return }
            self.refreshContents()
        }
    }

    /// 右侧那只「联动显示信息」：常驻时间内有效，按设置显示应用名或占用内存
    private func frontAppInfoContent() -> IslandWingContent? {
        guard debugLeadingIcon == nil, debugTrailingIcon == nil,
              Defaults[.islandFrontAppLink], Defaults[.islandResidentIconsEnabled], !Defaults[.enableMinimalisticUI],
              let info = frontAppInfo, info.expiresAt > Date()
        else { return nil }
        let kind = Defaults[.islandFrontAppInfoKind]
        switch kind {
        case .appName:
            let shortName = info.appName.count > 14 ? String(info.appName.prefix(13)) + "…" : info.appName
            return IslandWingContent(
                kind: .frontAppInfo(id: "\(info.id)|name", kind: kind),
                symbolName: "app", text: shortName,
                detail: info.bundleID ?? info.appName, tint: Color.white.opacity(0.88),
                reserveText: "应用名", appIcon: info.icon
            )
        case .memory:
            let bytes = LoginItemsReader.memoryBytes(pid: info.pid)
            return IslandWingContent(
                kind: .frontAppInfo(id: "\(info.id)|memory", kind: kind),
                symbolName: "memorychip",
                text: bytes.map { IslandWingFormat.bytes($0) } ?? "—",
                detail: bytes.map { "\(info.appName) 占用内存 \(IslandWingFormat.bytesLong($0))" } ?? "\(info.appName) 占用内存读不到",
                tint: Color.white.opacity(0.88), reserveText: "888.8G"
            )
        }
    }

    /// 此刻要不要给翅膀留窗口宽度：设置上可能长的（见 `isEnabled`），设置里的默认呈现方式是「刘海两侧」
    ///（通知随时会来，宽度常留着，来的时候不用现长窗口），加上这会儿正占着翅膀的通知——
    /// 是发通知的一方自己指定要翅膀、窗口本来不宽的话，通知长出来才要地方，收走了再缩回去
    private var wantsWindowRoom: Bool {
        isEnabled || notification != nil || Defaults[.islandNotificationPresentation] == .wings
            // 番茄钟进行中、而且「收起时在翅膀显示」开着：窗口本来不宽，翅膀长出来才要地方，会话结束再缩回去。
            // 开关关着时会话不长翅膀，也就不该撑宽窗口
            || (Defaults[.islandPomodoroWingEnabled] && PomodoroManager.shared.isActive)
            // 开放接口的实时活动：有一条在显示就要两侧的地方，结束 / 收走后缩回去
            || IslandLiveActivityCenter.shared.hasVisibleActivity
            // 日程倒计时 / 会议进行中：在提前窗口里（或会议中）要两侧的地方，收起后缩回去
            || IslandScheduleMonitor.shared.wing != nil
            // 天气（日落倒计时）：在日落前半小时里要两侧的地方，到点收走后缩回去
            || IslandWeatherMonitor.shared.wing != nil
            // AI Agent：有运行中 / 待审批的会话要两侧的地方，会话结束 / 清空后缩回去
            || IslandAgentBridge.shared.wing != nil
            // 音乐与 Agent 同时进行：分离小岛 / 徽标要窗口宽度兜着；
            // Agent 完成 / 出错后的提醒停留（wing 已空、还显示最后状态）也要两侧地方
            || IslandCompactCoexistence.shared.snapshot.bothActive
            || IslandCompactCoexistence.shared.snapshot.agentIsAlert
            // 设备状态：断网计时 / 电池续航 / 输入法闪现要两侧地方
            || IslandDeviceStatusMonitor.shared.offlineWing != nil
            || (Defaults[.islandDeviceStatusBatteryLifeEnabled] && IslandDeviceStatusMonitor.shared.batteryLife != nil)
            || IslandDeviceStatusMonitor.shared.inputSourceFlash != nil
    }

    /// 窗口至少这么宽才装得下翅膀：刘海居中，两侧各留「上游的封面 / 频谱 + 最长的那只翅膀」。
    /// 极简界面下不长翅膀，也就不留
    func windowWidthFloor(notchWidth: CGFloat) -> CGFloat {
        guard wantsWindowRoom, !Defaults[.enableMinimalisticUI] else { return 0 }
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
        let pomodoro = PomodoroManager.shared
        IslandCompactCoexistence.shared.start()
        Publishers.MergeMany(
            Defaults.publisher(.islandResidentIconLeading, options: []).map { _ in () }.eraseToAnyPublisher(),
            Defaults.publisher(.islandResidentIconTrailing, options: []).map { _ in () }.eraseToAnyPublisher(),
            Defaults.publisher(.islandResidentIconsEnabled, options: []).map { _ in () }.eraseToAnyPublisher(),
            Defaults.publisher(.islandWingLyrics, options: []).map { _ in () }.eraseToAnyPublisher(),
            Defaults.publisher(.islandWingLyricSide, options: []).map { _ in () }.eraseToAnyPublisher(),
            Defaults.publisher(.islandFrontAppLink, options: []).map { _ in () }.eraseToAnyPublisher(),
            Defaults.publisher(.islandFrontAppInfoKind, options: []).map { _ in () }.eraseToAnyPublisher(),
            Defaults.publisher(.islandFrontAppInfoDuration, options: []).map { _ in () }.eraseToAnyPublisher(),
            Defaults.publisher(.islandCompactMusicTextPlacement, options: []).map { _ in () }.eraseToAnyPublisher(),
            Defaults.publisher(.islandCompactShowSongName, options: []).map { _ in () }.eraseToAnyPublisher(),
            Defaults.publisher(.islandDeviceStatusOfflineTimerEnabled, options: []).map { _ in () }.eraseToAnyPublisher(),
            Defaults.publisher(.islandDeviceStatusBatteryLifeEnabled, options: []).map { _ in () }.eraseToAnyPublisher(),
            Defaults.publisher(.islandDeviceStatusBatteryLifeThreshold, options: []).map { _ in () }.eraseToAnyPublisher(),
            Defaults.publisher(.islandDeviceStatusInputSourceEnabled, options: []).map { _ in () }.eraseToAnyPublisher(),
            IslandCompactCoexistence.shared.$snapshot.map { _ in () }.eraseToAnyPublisher(),
            music.$songTitle.map { _ in () }.eraseToAnyPublisher(),
            music.$artistName.map { _ in () }.eraseToAnyPublisher(),
            Defaults.publisher(.enableMinimalisticUI, options: []).map { _ in () }.eraseToAnyPublisher(),
            Defaults.publisher(.enableLyrics, options: []).map { _ in () }.eraseToAnyPublisher(),
            Defaults.publisher(.careOffWorkTime, options: []).map { _ in () }.eraseToAnyPublisher(),
            Defaults.publisher(.islandNotificationPresentation, options: []).map { _ in () }.eraseToAnyPublisher(),
            music.$currentLyrics.map { _ in () }.eraseToAnyPublisher(),
            music.$lyricsAvailability.map { _ in () }.eraseToAnyPublisher(),
            music.$isPlaying.map { _ in () }.eraseToAnyPublisher(),
            music.$isPlayerIdle.map { _ in () }.eraseToAnyPublisher(),
            LockScreenWeatherManager.shared.$snapshot.map { _ in () }.eraseToAnyPublisher(),
            Defaults.publisher(.islandPomodoroWingEnabled, options: []).map { _ in () }.eraseToAnyPublisher(),
            // 番茄钟：有会话 / 没会话、换段、暂停 / 继续要走一遍 refresh（窗口留不留宽度看它）；
            // 每秒的倒计时只换两侧的内容。「收起时在翅膀显示」关着、或极简界面下不长翅膀，那两只没有内容可换，
            // 倒计时就不过来了（不然会话进行中每秒白走一遍完整的 refresh）；开关一拨，上面两个键的订阅会补刷一次
            pomodoro.$phase.map { _ in () }.eraseToAnyPublisher(),
            pomodoro.$isPaused.map { _ in () }.eraseToAnyPublisher(),
            pomodoro.$remaining
                .filter { [weak self] _ in self?.showsPomodoroWing != false }
                .map { _ in () }.eraseToAnyPublisher()
        )
        .receive(on: RunLoop.main)
        .sink { [weak self] _ in self?.refresh() }
        .store(in: &cancellables)
        // 实时活动开放接口：开始了 / 更新了 / 结束了 / 倒计时到点收走了都要重排两侧（窗口要不要留宽也看它）；
        // 有倒计时时中心每 0.5 秒跳一下，只刷新文字（窗口宽度不变）
        let liveActivities = IslandLiveActivityCenter.shared
        liveActivities.$activities
            .receive(on: RunLoop.main)
            .sink { [weak self] _ in self?.refresh() }
            .store(in: &cancellables)
        liveActivities.ticker.$tick
            .receive(on: RunLoop.main)
            .sink { [weak self] _ in
                // 窗口刚长开、还在等重新居中那一帧（windowSettleTask 没完）时先别换，等排着的那一下到
                guard let self, self.windowSettleTask == nil else { return }
                self.refreshContents()
            }
            .store(in: &cancellables)
        // 日程倒计时 / 会议进行中：出现 / 收起 / 换日程 / 换阶段才走完整的 refresh（窗口留宽）；
        // 只剩倒计时数字每秒变时只重排两侧文字，别每秒重起采样 / 对表
        IslandScheduleMonitor.shared.$wing
            .receive(on: RunLoop.main)
            .sink { [weak self] newWing in
                guard let self else { return }
                let signature = newWing.map { "\($0.eventID)|\($0.phase == .meeting ? "meeting" : "countdown")" }
                if signature != self.scheduleWingSignature {
                    self.scheduleWingSignature = signature
                    self.refresh()
                } else if self.windowSettleTask == nil {
                    self.refreshContents()
                }
            }
            .store(in: &cancellables)
        // 天气（日落倒计时）：出现 / 收起才走完整的 refresh（窗口留宽）；每秒只换倒计时文字时只重排两侧
        IslandWeatherMonitor.shared.$wing
            .receive(on: RunLoop.main)
            .sink { [weak self] newWing in
                guard let self else { return }
                let signature = newWing.map { "\($0.phase)" }
                if signature != self.weatherWingSignature {
                    self.weatherWingSignature = signature
                    self.refresh()
                } else if self.windowSettleTask == nil {
                    self.refreshContents()
                }
            }
            .store(in: &cancellables)
        // 设备状态：输入法闪现出现 / 消失要走完整 refresh；断网计时出现 / 收起走完整 refresh，
        // 计时数字每秒变时只重排两侧；电池续航出现 / 收起走完整 refresh，数字变了只重排两侧
        let deviceStatus = IslandDeviceStatusMonitor.shared
        deviceStatus.$inputSourceFlash
            .receive(on: RunLoop.main)
            .sink { [weak self] _ in self?.refresh() }
            .store(in: &cancellables)
        deviceStatus.$offline
            .receive(on: RunLoop.main)
            .sink { [weak self] state in
                guard let self else { return }
                let visible = state.map { Defaults[.islandDeviceStatusOfflineTimerEnabled] && IslandDeviceStatusRules.offlineTimerVisible(elapsed: $0.elapsed) } ?? false
                if visible != self.offlineWingVisible {
                    self.offlineWingVisible = visible
                    self.refresh()
                } else if visible, self.windowSettleTask == nil {
                    self.refreshContents()
                }
            }
            .store(in: &cancellables)
        deviceStatus.$batteryLife
            .receive(on: RunLoop.main)
            .sink { [weak self] life in
                guard let self else { return }
                let present = life != nil && Defaults[.islandDeviceStatusBatteryLifeEnabled]
                if present != self.batteryLifePresent {
                    self.batteryLifePresent = present
                    self.refresh()
                } else if self.windowSettleTask == nil {
                    self.refreshContents()
                }
            }
            .store(in: &cancellables)
        // AI Agent：会话出现 / 状态变化 / 收起才走完整的 refresh（窗口留宽）
        IslandAgentBridge.shared.$wing
            .receive(on: RunLoop.main)
            .sink { [weak self] newWing in
                guard let self else { return }
                let signature = newWing.map { "\($0.sessionID)|\($0.status.rawValue)" }
                if signature != self.agentWingSignature {
                    self.agentWingSignature = signature
                    self.refresh()
                } else if self.windowSettleTask == nil {
                    self.refreshContents()
                }
            }
            .store(in: &cancellables)
        // 前台应用联动：换了个应用在前台就换显示，并让右侧的联动信息出现一会儿（常驻时间）。
        // 单独订阅：它只要重排两侧内容，不用重起采样 / 对表
        NSWorkspace.shared.notificationCenter
            .publisher(for: NSWorkspace.didActivateApplicationNotification)
            .receive(on: RunLoop.main)
            .sink { [weak self] _ in self?.frontAppDidActivate() }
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
        IslandCompactCoexistence.shared.stop()
        stopMetricsSampling()
        stopMinuteTick()
        stopWeatherRefresh()
        windowShrinkTask?.cancel()
        windowShrinkTask = nil
        windowSettleTask?.cancel()
        windowSettleTask = nil
        frontAppInfoClearTask?.cancel()
        frontAppInfoClearTask = nil
        frontAppInfo = nil
        metrics = nil
        // 翅膀视图随窗口一起拆了，它们的回报一并作废（拆窗口时 onDisappear 不一定送得到）
        presenceReports.removeAll()
        setNotificationPresence(nil)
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

    /// 自测：偏好订阅一共触发过多少次 refresh（写键之后应该 +1，证明订阅收到了通知）
    private(set) var debugRefreshCount = 0

    private func refresh() {
        guard isRunning else { return }
        debugRefreshCount += 1
        syncMetricsSampling()
        syncMinuteTick()
        syncWeatherRefresh()
        // 翅膀开了或关了、翅膀通知来了或收走了，窗口留的宽度不一样
        if windowSizedForEnabled != wantsWindowRoom {
            windowSizedForEnabled = wantsWindowRoom
            if syncWindowWidth() {
                // 窗口这会儿刚长开：等 SwiftUI 把「内容在新窗口里重新居中」那一帧画完，再换两侧的内容。
                // 挤在同一轮里的话，重新居中会被长翅膀的动画带着走，屏幕上就是刘海往一边滑一下再回来
                windowSettleTask?.cancel()
                windowSettleTask = Task { @MainActor [weak self] in
                    try? await Task.sleep(for: .milliseconds(80))
                    guard !Task.isCancelled, let self, self.isRunning else { return }
                    self.windowSettleTask = nil
                    self.refreshContents()
                }
            }
        }
        // 窗口刚长开的那一轮里别抢跑：内容等上面排的那一下到了再换
        if windowSettleTask == nil {
            refreshContents()
        }
    }

    /// 窗口按翅膀要不要留宽度重量一次。要留：立刻长开，返回 true。
    /// 不留：等翅膀收回的动画走完再缩（不然收回到一半会被窗口边切掉一截），返回 false；
    /// 这中间又要留了，开头先把那一下取消
    private func syncWindowWidth() -> Bool {
        windowShrinkTask?.cancel()
        windowShrinkTask = nil
        if windowSizedForEnabled == true {
            AppDelegate.shared?.refreshWindowSize()
            return true
        }
        windowShrinkTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .milliseconds(600))
            guard !Task.isCancelled, let self, self.isRunning, self.windowSizedForEnabled == false else { return }
            AppDelegate.shared?.refreshWindowSize()
        }
        return false
    }

    private func refreshContents() {
        var left = leadingIcon.flatMap(residentContent)
        var right = trailingIcon.flatMap(residentContent)
        // 输入法闪现：换了输入法时在两侧闪一下名字 / 语言，压过其它翅膀（通知仍可占一侧）
        if let wings = inputSourceContents() {
            left = wings.leading
            right = wings.trailing
            overlayNotification(&left, &right)
            publish(leading: left, trailing: right)
            return
        }
        // 日程倒计时 / 会中免打扰：排在番茄钟之前、通知之后
        if let wings = scheduleContents() {
            left = wings.leading
            right = wings.trailing
            overlayNotification(&left, &right)
            publish(leading: left, trailing: right)
            return
        }
        // AI Agent：排在日程 / 会议之后、番茄钟之前。音乐和 Agent 同时进行、主岛归音乐时，
        // Agent 退到分离小岛 / 徽标 / 隐藏（见 `IslandCompactCoexistence`），不再占主岛翅膀
        let coexist = IslandCompactCoexistence.shared.snapshot
        if !(coexist.bothActive && coexist.owner == .music), let wings = agentContents() {
            left = wings.leading
            right = wings.trailing
            overlayNotification(&left, &right)
            publish(leading: left, trailing: right)
            return
        }
        // 番茄钟进行中：两侧都归它，常驻图标、前台应用联动、歌词都先让开（理由见类注释）
        if let wings = pomodoroContents() {
            left = wings.label
            right = wings.countdown
            overlayNotification(&left, &right)
            publish(leading: left, trailing: right)
            return
        }
        // 开放接口的实时活动：占两侧，排在番茄钟之后、歌词 / 常驻图标之前
        if let wings = liveActivityContents() {
            left = wings.leading
            right = wings.trailing
            overlayNotification(&left, &right)
            publish(leading: left, trailing: right)
            return
        }
        // 天气（日落倒计时）：占两侧，排在实时活动之后、歌词 / 常驻图标之前
        if let wings = weatherContents() {
            left = wings.leading
            right = wings.trailing
            overlayNotification(&left, &right)
            publish(leading: left, trailing: right)
            return
        }
        // 设备状态：断网计时（断了 4 秒以上）/ 电池续航（用电池到阈值或低电量模式）占两侧，
        // 排在日落之后、前台应用联动 / 歌词 / 常驻图标之前
        if let wings = offlineTimerContents() {
            left = wings.leading
            right = wings.trailing
            overlayNotification(&left, &right)
            publish(leading: left, trailing: right)
            return
        }
        if let wings = batteryLifeContents() {
            left = wings.leading
            right = wings.trailing
            overlayNotification(&left, &right)
            publish(leading: left, trailing: right)
            return
        }
        // 前台应用联动：左侧不看选的图标，换成前台应用；拿不到时退回选的那枚
        if let app = frontAppContent {
            left = app
        }
        applyCompactMusicText(&left, &right, coexist: coexist)
        // 联动显示信息（右侧）：换应用后出现「应用名 / 占用内存」一会儿，压过歌词 / 常驻图标；
        // 通知优先于它（下面 overlayNotification）
        if let info = frontAppInfoContent() {
            right = info
        }
        // 翅膀通知：通知 > 歌词 > 常驻图标。默认长在左侧（歌词默认在右侧）；左侧有东西而右侧空着时
        // 改到右侧，谁的位子都不用让。两侧都有东西时还是左侧——它顶掉左侧的，和歌词顶掉右侧的对称。
        // 放不放得下是 ContentView 落位的事；通知收走后这一侧原来的内容回来
        overlayNotification(&left, &right)
        publish(leading: left, trailing: right)
    }

    /// 把翅膀通知放到一侧（上面那段规矩）。番茄钟进行中时也走这里：默认顶掉左侧的「专注中」，
    /// 右侧的倒计时留着
    private func overlayNotification(_ left: inout IslandWingContent?, _ right: inout IslandWingContent?) {
        guard let notice = notificationContent() else { return }
        if left != nil, right == nil {
            right = notice
        } else {
            left = notice
        }
    }

    private func publish(leading newLeading: IslandWingContent?, trailing newTrailing: IslandWingContent?) {
        guard newLeading != leading || newTrailing != trailing else { return }
        // 哪一侧长了东西 / 换了东西：带着动画；只是数字变了就直接换。歌词换了句子、通知换成下一条
        //（字变了、宽度跟着变）也带着动画
        let animated = !newLeading.isSameSlot(as: leading)
            || !newTrailing.isSameSlot(as: trailing)
            || Self.animatesTextChange(newLeading) || Self.animatesTextChange(newTrailing)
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

    /// 文字会换、宽度跟着变的那几种（歌词换句、通知换成另一条）：换了也带着动画
    private static func animatesTextChange(_ content: IslandWingContent?) -> Bool {
        switch content?.kind {
        case .lyric, .notification, .musicTitle: return true
        default: return false
        }
    }

    // MARK: 日程

    /// 日程倒计时 / 会议进行中的两只翅膀：左边图标 + 标题，右边倒计时或会议结束的钟点
    private func scheduleContents() -> (leading: IslandWingContent, trailing: IslandWingContent?)? {
        guard let wing = IslandScheduleMonitor.shared.wing else { return nil }
        let kind = IslandWingContent.Kind.schedule(eventID: wing.eventID, phase: wing.phase)
        let leading = IslandWingContent(
            kind: kind,
            symbolName: wing.symbolName,
            text: wing.title,
            detail: wing.detail,
            tint: wing.tint,
            reserveText: nil
        )
        let trailing = IslandWingContent(
            kind: kind,
            symbolName: "clock",
            text: wing.trailingText,
            detail: wing.detail,
            tint: wing.tint,
            reserveText: wing.reserveText
        )
        return (leading, trailing)
    }

    // MARK: AI Agent

    /// AI Agent 的两只翅膀：左边 Agent 图标 + 会话标题，右边「待审批 / 运行中」。
    /// 任务刚完成 / 出错时 wing 已经收起，但「提醒停留」期间仍用最后一条状态顶一段（见 `IslandCompactCoexistence`）
    private func agentContents() -> (leading: IslandWingContent, trailing: IslandWingContent?)? {
        if let wing = IslandAgentBridge.shared.wing {
            let kind = IslandWingContent.Kind.agent(sessionID: wing.sessionID, status: wing.status)
            let leading = IslandWingContent(
                kind: kind,
                symbolName: wing.symbolName,
                text: wing.title,
                detail: wing.detail,
                tint: wing.tint,
                reserveText: nil
            )
            let trailing = IslandWingContent(
                kind: kind,
                symbolName: wing.status == .needsApproval ? "exclamationmark.circle" : "ellipsis",
                text: wing.trailingText,
                detail: wing.detail,
                tint: wing.tint,
                reserveText: wing.reserveText
            )
            return (leading, trailing)
        }
        let snap = IslandCompactCoexistence.shared.snapshot
        guard snap.agentIsAlert, !snap.agentTitle.isEmpty else { return nil }
        let status: IslandAgentSessionStatus = snap.agentStatusText == "出错" ? .failed : .completed
        let kind = IslandWingContent.Kind.agent(sessionID: "alert|\(snap.agentTitle)|\(snap.agentStatusText)", status: status)
        let leading = IslandWingContent(
            kind: kind,
            symbolName: snap.agentSymbolName,
            text: snap.agentTitle,
            detail: snap.agentDetail,
            tint: snap.agentTint,
            reserveText: nil
        )
        let trailing = IslandWingContent(
            kind: kind,
            symbolName: snap.agentSymbolName,
            text: snap.agentStatusText,
            detail: snap.agentDetail,
            tint: snap.agentTint,
            reserveText: "已完成"
        )
        return (leading, trailing)
    }

    // MARK: 番茄钟

    /// 番茄钟进行中的两只翅膀：左侧「专注中」（专注段是 NookX 那种橙、休息段是绿），右侧倒计时。
    /// 暂停着、等着点播放的也算进行中（左翼写「已暂停」）。空闲、或设置里关了翅膀，是 nil
    private func pomodoroContents() -> (label: IslandWingContent, countdown: IslandWingContent)? {
        guard pomodoroWingEnabled else { return nil }
        let pomodoro = PomodoroManager.shared
        guard let phase = pomodoro.phase else { return nil }
        let tint = IslandPomodoroStyle.tint(for: phase)
        let label = IslandWingContent(
            kind: .pomodoro(phase),
            symbolName: phase.isBreak ? "cup.and.saucer" : "timer",
            text: pomodoro.isPaused ? "已暂停" : phase.statusWord,
            detail: pomodoro.isPaused
                ? "已暂停 · 还剩 \(PomodoroManager.minutesText(pomodoro.remaining))"
                : "\(phase.statusWord) · 第 \(pomodoro.roundInSet) 轮",
            tint: tint,
            // 「专注中」「休息中」「长休息」和「已暂停」宽度不一样：按最宽的「已暂停」垫着，暂停 / 继续时翅膀不跳
            reserveText: "已暂停"
        )
        let countdown = IslandWingContent(
            kind: .pomodoro(phase),
            symbolName: "clock",
            text: pomodoro.remainingText,
            detail: "还剩 \(PomodoroManager.minutesText(pomodoro.remaining))",
            tint: tint,
            // 会变的数字：按最宽的样子垫着，翅膀不抖
            reserveText: "88:88"
        )
        return (label, countdown)
    }

    // MARK: 实时活动

    /// 开放接口塞进来的那条实时活动（最近开始的一条）：左边图标 + 标题，右边右侧文字 / 倒计时 / 进度 / 说明。
    /// 右侧没有可显示的东西时只有左边一只；开关关着、没有活动时是 nil
    private func liveActivityContents() -> (leading: IslandWingContent, trailing: IslandWingContent?)? {
        let center = IslandLiveActivityCenter.shared
        guard center.isEnabled, let activity = center.displayActivity else { return nil }
        let now = Date()
        let tint = activity.color.tint
        let detail = activity.hoverDetail(at: now, others: center.activities.count - 1)
        let leading = IslandWingContent(
            kind: .liveActivity(id: activity.identifier),
            symbolName: activity.symbolName,
            text: activity.title,
            detail: detail,
            tint: tint,
            reserveText: nil
        )
        let trailing = activity.trailing(at: now).map { part in
            IslandWingContent(
                kind: .liveActivity(id: activity.identifier),
                symbolName: part.symbolName,
                text: part.text,
                detail: detail,
                tint: tint,
                reserveText: part.reserveText
            )
        }
        return (leading, trailing)
    }

    // MARK: 天气

    /// 天气（日落倒计时）的两只翅膀：左边日落图标 + 「日落」，右边 `m:ss` 倒计时
    private func weatherContents() -> (leading: IslandWingContent, trailing: IslandWingContent?)? {
        guard let wing = IslandWeatherMonitor.shared.wing else { return nil }
        let kind = IslandWingContent.Kind.weather(wing.phase)
        let leading = IslandWingContent(
            kind: kind,
            symbolName: wing.symbolName,
            text: wing.title,
            detail: wing.detail,
            tint: wing.tint,
            reserveText: nil
        )
        let trailing = IslandWingContent(
            kind: kind,
            symbolName: "clock",
            text: wing.trailingText,
            detail: wing.detail,
            tint: wing.tint,
            reserveText: wing.reserveText
        )
        return (leading, trailing)
    }

    // MARK: 设备状态

    /// 输入法闪现：左输入法名、右语言名，短暂闪一下（开关关着或没在闪时 nil）
    private func inputSourceContents() -> (leading: IslandWingContent, trailing: IslandWingContent)? {
        guard Defaults[.islandDeviceStatusInputSourceEnabled],
              let flash = IslandDeviceStatusMonitor.shared.inputSourceFlash else { return nil }
        let kind = IslandWingContent.Kind.inputSource
        let tint = Color(red: 0.72, green: 0.80, blue: 1.0)
        let leading = IslandWingContent(
            kind: kind, symbolName: "keyboard", text: flash.name,
            detail: "输入法 · \(flash.name)", tint: tint, reserveText: nil
        )
        let trailing = IslandWingContent(
            kind: kind, symbolName: "globe", text: flash.language,
            detail: "输入法语言 · \(flash.language)", tint: tint, reserveText: nil
        )
        return (leading, trailing)
    }

    /// 断网计时：断网 4 秒以上占两侧，左「断网」右已断时长（每秒换字）
    private func offlineTimerContents() -> (leading: IslandWingContent, trailing: IslandWingContent)? {
        guard let state = IslandDeviceStatusMonitor.shared.offlineWing else { return nil }
        let elapsed = IslandDeviceStatusRules.offlineElapsedText(seconds: state.elapsed)
        let kind = IslandWingContent.Kind.offlineTimer
        let tint = Color(red: 1.0, green: 0.56, blue: 0.46)
        let leading = IslandWingContent(
            kind: kind, symbolName: "wifi.slash", text: "断网",
            detail: "已断网 \(elapsed)", tint: tint, reserveText: "断网"
        )
        let trailing = IslandWingContent(
            kind: kind, symbolName: "timer", text: elapsed,
            detail: "已断网 \(elapsed)", tint: tint, reserveText: "00:00"
        )
        return (leading, trailing)
    }

    /// 电池续航：用电池且（电量不高于阈值 或 低电量模式）时占两侧，左「续航」右还能用多久
    private func batteryLifeContents() -> (leading: IslandWingContent, trailing: IslandWingContent)? {
        guard Defaults[.islandDeviceStatusBatteryLifeEnabled],
              let life = IslandDeviceStatusMonitor.shared.batteryLife else { return nil }
        let remaining = IslandWingFormat.remaining(minutes: max(life.minutes, 0))
        let detail = "还能用 \(remaining) · 电量 \(life.level)%" + (life.lowPowerMode ? " · 低电量模式" : "")
        let kind = IslandWingContent.Kind.batteryLife
        let tint = Color(red: 0.45, green: 0.85, blue: 0.65)
        let leading = IslandWingContent(
            kind: kind, symbolName: batterySymbol(level: life.level), text: "续航",
            detail: detail, tint: tint, reserveText: "续航"
        )
        let trailing = IslandWingContent(
            kind: kind, symbolName: "clock", text: remaining,
            detail: detail, tint: tint, reserveText: nil
        )
        return (leading, trailing)
    }

    private func batterySymbol(level: Int) -> String {
        switch level {
        case ...10: return "battery.0percent"
        case ...25: return "battery.25percent"
        case ...50: return "battery.50percent"
        case ...75: return "battery.75percent"
        default: return "battery.100percent"
        }
    }

    // MARK: 翅膀通知

    /// 此刻那条翅膀通知画出来了没有（通知中心的计时看着它）
    var isNotificationPresented: Bool {
        notificationPresence?.presence == .presented
    }

    /// 通知中心把一条「刘海两侧」的通知放进翅膀
    func showNotification(_ notification: IslandNotification) {
        self.notification = notification
        // 换了一条：旧那条的回报作废，等翅膀重新报
        presenceReports.removeAll()
        setNotificationPresence(nil)
        refresh()
    }

    /// 把翅膀里的通知收走（到点、被点了、清场）：那一侧原来的内容回来
    func clearNotification() {
        guard notification != nil else { return }
        notification = nil
        presenceReports.removeAll()
        setNotificationPresence(nil)
        refresh()
    }

    /// 一只翅膀报上来：翅膀通知在它那儿画出来了 / 还在等 / 画不了；没承载通知的翅膀报 nil。
    /// 每块屏的翅膀各报一份：有一只画着就算画着；都还在等就等；都画不了才算画不了
    func reportNotificationPresence(from viewID: UUID, _ report: IslandWingPresenceReport?) {
        presenceReports[viewID] = report
        refreshNotificationPresence()
    }

    /// 翅膀通知被点了（见 `IslandWingView`）：交给通知中心，有主动作就执行，没有就收起
    func activateNotification() {
        IslandNotificationCenter.shared.activateWingNotification()
    }

    /// 正停在翅膀通知上的那几只翅膀（多屏时每块屏各一只；同一时刻指针只在一块屏上，但旧屏的「离开」不一定送得到）
    private var notificationHoverers: Set<UUID> = []

    /// 鼠标是不是正停在某一侧的翅膀通知上。ContentView 的「悬停展开」和「点击展开」看到它要让路：
    /// 停在通知上是在看正文、让计时停一停，点一下是通知自己的主动作——不然悬停满一下岛就自己展开、
    /// 翅膀跟着没了，点下去也只会展开岛
    var isNotificationHovered: Bool {
        !notificationHoverers.isEmpty
    }

    /// 某一只翅膀报「鼠标停到了翅膀通知上 / 离开了」：停着的时候通知的停留计时先不走
    func setNotificationHovered(_ hovering: Bool, from viewID: UUID) {
        if hovering {
            notificationHoverers.insert(viewID)
        } else {
            notificationHoverers.remove(viewID)
        }
        IslandNotificationCenter.shared.setWingPausedByHover(isNotificationHovered)
    }

    private func refreshNotificationPresence() {
        guard let id = notification?.id else {
            setNotificationPresence(nil)
            return
        }
        let mine = presenceReports.values.filter { $0.notificationID == id }
        let presence: IslandWingNotificationPresence
        if mine.contains(where: { $0.presence == .presented }) {
            presence = .presented
        } else if mine.isEmpty || mine.contains(where: { $0.presence == .pending }) {
            // 还没有一只报过、或者还有在等的：先别当画不了（岛展开着、菜单还没量完都只是等）
            presence = .pending
        } else {
            presence = .blocked
        }
        setNotificationPresence(IslandWingPresence(notificationID: id, presence: presence))
    }

    private func setNotificationPresence(_ presence: IslandWingPresence?) {
        guard presence != notificationPresence else { return }
        notificationPresence = presence
    }

    private func notificationContent() -> IslandWingContent? {
        guard let notification else { return nil }
        return IslandWingContent(
            kind: .notification(id: notification.id),
            symbolName: notification.symbolName,
            text: notification.title,
            // 悬停出来的那一行：有正文给正文，没有就把标题再放一遍（看不出换了字）
            detail: notification.body.isEmpty ? notification.title : notification.body,
            tint: notification.category.tint,
            reserveText: nil
        )
    }

    // MARK: 各块内容

    /// 歌名 / 歌词按「歌名与歌词位置」放到主岛翅膀上（放在分离小岛时这里不占位）
    private func applyCompactMusicText(
        _ left: inout IslandWingContent?,
        _ right: inout IslandWingContent?,
        coexist: IslandCompactCoexistence.Snapshot
    ) {
        // 两边都在且主岛归 Agent：音乐文字不在主岛上（交给分离小岛 / 徽标 / 隐藏）
        if coexist.bothActive, coexist.owner == .agent { return }
        let state = IslandCompactMusicText.current(debugLyric: debugLyric, debugLyricsEnabled: debugLyricsEnabled)
        guard !state.isEmpty, let sides = state.placement.wingsSides else { return }
        switch state.placement {
        case .mainSides:
            if let title = state.songTitle {
                left = Self.songName(title, artist: state.artist)
            }
            if let lyric = state.lyric {
                if state.songTitle == nil, sides.leading, left == nil, right != nil {
                    // 只有歌词、右侧已有常驻图标：和老的「自动」一样让到左侧
                    left = Self.lyric(lyric)
                } else {
                    right = Self.lyric(lyric)
                }
            }
        case .mainLeading:
            left = Self.combinedMusicText(state)
        case .mainTrailing:
            right = Self.combinedMusicText(state)
        case .leadingIsland, .trailingIsland:
            break
        }
    }

    private static func songName(_ title: String, artist: String) -> IslandWingContent {
        IslandWingContent(
            kind: .musicTitle,
            symbolName: "music.note",
            text: title,
            detail: artist.isEmpty ? title : "\(title) — \(artist)",
            tint: .white.opacity(0.92),
            reserveText: nil
        )
    }

    private static func combinedMusicText(_ state: IslandCompactMusicTextState) -> IslandWingContent? {
        guard let line = state.combinedLine else { return nil }
        let hasLyric = state.lyric != nil
        let parts = [state.songTitle, state.lyric].compactMap { $0 }
        return IslandWingContent(
            kind: hasLyric ? .lyric : .musicTitle,
            symbolName: hasLyric ? "music.quarternote.3" : "music.note",
            text: line,
            detail: parts.joined(separator: " — "),
            tint: .white.opacity(0.92),
            reserveText: nil
        )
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

/// 翅膀通知此刻在岛上的处境。每块屏的翅膀各报一份（见 `IslandWingView`），`IslandWings` 汇总后
/// 交给通知中心：画着计时才走，画不了就退回胶囊
enum IslandWingNotificationPresence: Equatable {
    /// 还没画出来，但不是画不了：岛展开着、锁屏、菜单还没量完、速览占着刘海……等着就是
    case pending
    /// 画出来了
    case presented
    /// 画不了：这一侧连最窄的样子都放不下（ContentView 落位时另一侧也放不下），或者极简界面把翅膀关了
    case blocked
}

/// 一只翅膀报上来的处境。带通知的 id：换了通知，旧回报就不算数了
struct IslandWingPresenceReport: Equatable {
    let notificationID: String
    let presence: IslandWingNotificationPresence
}

/// `IslandWings` 汇总后的处境，连同它是为哪一条通知汇总的：通知中心隔一轮才收到，
/// 那会儿翅膀里兴许已经换了下一条，得认得出这份回报说的是谁
struct IslandWingPresence: Equatable {
    let notificationID: String
    let presence: IslandWingNotificationPresence
}

#if DEBUG
extension Notification.Name {
    /// iMac 自测：请 ContentView 把落位相关的内部状态写进 `IslandWings.shared.debugPlans`
    static let iMacDebugWingsReport = Notification.Name("iMac.debug.wingsReport")
}
#endif
