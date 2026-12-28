import AppKit
import Carbon
import Combine
import Defaults
import Foundation
import IOKit.ps
import Network
import SwiftUI

/// 灵动岛统一通知的中心：收通知、排队、计时、重复提醒，交给 `IslandNotificationPanel` 显示；
/// 呈现方式是「刘海两侧」的那一条不进面板，交给 `IslandWings` 画在收起态的翅膀里（一次一条）
@MainActor
final class IslandNotificationCenter: ObservableObject {
    static let shared = IslandNotificationCenter()

    /// 同时最多显示几条，多的排队
    static let maxVisible = 3

    /// 此刻在面板上的
    @Published private(set) var visible: [IslandNotification] = []
    /// 鼠标停在面板上：自动收起的计时暂停，让人把字看完、把按钮点到
    @Published private(set) var isPausedByHover = false

    /// 此刻占着翅膀的那条（呈现方式是「刘海两侧」的通知）。翅膀里同一时刻只放一条，多的排在
    /// `wingQueue` 里。它不在 `visible` 里：胶囊 / 卡片的面板照常出，互不影响
    private(set) var wing: IslandNotification?
    private var wingQueue: [IslandNotification] = []
    /// 鼠标停在翅膀通知上：它的自动收起先停一停
    private(set) var isWingPausedByHover = false
    /// 翅膀通知此刻画没画出来（`IslandWings` 汇总各块屏的回报）：画不了的那条改用胶囊出
    private var wingPresence: AnyCancellable?
    /// 翅膀报「画不了」之后推迟核对的那一下（见 `wingPresenceDidChange`）
    private var wingFallbackCheck: Task<Void, Never>?

    private var queue: [IslandNotification] = []
    private var remainingSeconds: [String: TimeInterval] = [:]
    private var repeatsLeft: [String: Int] = [:]
    /// 到点没被理会、等着再提醒一次的
    private var reShows: [(date: Date, notification: IslandNotification)] = []
    private var tick: AnyCancellable?
    private var recentSounds: [NSSound] = []

    /// 延后建：面板反过来订阅这里，不在 init 里互相抓
    private(set) lazy var panel = IslandNotificationPanel(center: self)

    @Default(.islandNotificationsEnabled) private var isEnabled
    /// 设置里的「不出声」：空字符串
    @Default(.islandNotificationSound) private var allowedSoundName
    @Default(.islandNotificationVolume) private var soundVolume

    private init() {
        // 隔一轮再处理：回报是翅膀视图更新的时候送来的，别在人家更新到一半时反过来改它画的内容
        wingPresence = IslandWings.shared.$notificationPresence
            .receive(on: RunLoop.main)
            .sink { [weak self] presence in self?.wingPresenceDidChange(presence) }
    }

    // MARK: 发通知

    /// 发一条通知。返回它有没有被收下（显示或排队）——被总开关或免打扰拦下时返回 false，
    /// 调用方据此决定要不要记「已经提醒过」
    @discardableResult
    func post(_ notification: IslandNotification) -> Bool {
        guard isEnabled else { return false }
        // 免打扰期间直接拦下（计时、闹钟这类标了照常打断的除外）
        guard !IslandDoNotDisturb.shared.suppresses(notification) else { return false }
        var notification = notification
        // 没指定呈现方式的按设置里选的来
        if notification.usesDefaultPresentation {
            notification.presentation = Defaults[.islandNotificationPresentation]
        }
        // 带两个以上动作的不进翅膀：翅膀上只有「点一下 = 主动作」，次要动作（喝水提醒的「稍后」）会没处点
        if notification.presentation == .wings, notification.actions.count > 1 {
            notification.presentation = .capsule
        }
        // 极简界面把收起态的翅膀关了，「刘海两侧」放都没处放：不等翅膀来回报，直接按胶囊出
        if notification.presentation == .wings, Defaults[.enableMinimalisticUI] {
            notification.presentation = .capsule
        }
        playSound(notification.sound)
        repeatsLeft[notification.id] = notification.repeatCount
        present(notification)
        return true
    }

    /// 点了胶囊 / 卡片 / 翅膀通知：有主动作就执行，没有就收起
    func activate(_ notification: IslandNotification) {
        if let primary = notification.primaryAction {
            perform(primary, on: notification)
        } else {
            dismiss(id: notification.id)
        }
    }

    /// 点了翅膀上那条通知（`IslandWingView` 报上来的）：点的就是此刻占着翅膀的那一条
    func activateWingNotification() {
        guard let notification = wing else { return }
        activate(notification)
    }

    func perform(_ action: IslandNotification.Action, on notification: IslandNotification) {
        action.handler()
        dismiss(id: notification.id)
    }

    /// 收起并停止它的重复提醒（在面板上的、在翅膀里的、排着队的都算）
    func dismiss(id: String) {
        // 排在翅膀里还没出的那一条也要收得掉：被「一直留着直到被点」的那条顶回队列之后，发送方照样会来收它
        if wingQueue.contains(where: { $0.id == id }) {
            wingQueue.removeAll { $0.id == id }
            remainingSeconds[id] = nil
            repeatsLeft[id] = nil
            reShows.removeAll { $0.notification.id == id }
            return
        }
        // 排队等面板空位的也要收得掉：会中免打扰那张一直留着的卡片收走时，别等前面的通知清完又冒出来
        if queue.contains(where: { $0.id == id }) {
            queue.removeAll { $0.id == id }
            remainingSeconds[id] = nil
            repeatsLeft[id] = nil
            reShows.removeAll { $0.notification.id == id }
            return
        }
        let target = visible.first { $0.id == id } ?? wing.flatMap { $0.id == id ? $0 : nil }
        guard let notification = target else { return }
        remove(notification)
    }

    /// 灵动岛关掉 / 拆窗口时清场
    func clearAll() {
        queue.removeAll()
        wingQueue.removeAll()
        reShows.removeAll()
        remainingSeconds.removeAll()
        repeatsLeft.removeAll()
        visible.removeAll()
        wing = nil
        wingFallbackCheck?.cancel()
        wingFallbackCheck = nil
        IslandWings.shared.clearNotification()
        tick = nil
        isPausedByHover = false
        isWingPausedByHover = false
        panel.teardown()
    }

    func setPausedByHover(_ paused: Bool) {
        isPausedByHover = paused
    }

    func setWingPausedByHover(_ paused: Bool) {
        isWingPausedByHover = paused
    }

    /// 该上屏了：按呈现方式进翅膀或进面板
    private func present(_ notification: IslandNotification) {
        if notification.presentation == .wings {
            enqueueWing(notification)
        } else if visible.count >= Self.maxVisible {
            queue.append(notification)
        } else {
            show(notification)
        }
    }

    private func show(_ notification: IslandNotification) {
        withAnimation(.spring(response: 0.42, dampingFraction: 0.82)) {
            visible.append(notification)
        }
        // 停留 0 秒 = 一直留着：不进倒计时
        remainingSeconds[notification.id] = notification.duration > 0 ? notification.duration : nil
        panel.sync()
        startTick()
    }

    /// 翅膀里一次只放一条：空着就进，不然排在那一条后面。占着翅膀的那条是「一直留着直到被点」的话
    /// 给新来的让位（它回队首等着）——不然后面排着的全都出不来；新来的收走了，原来那条再回来
    private func enqueueWing(_ notification: IslandNotification) {
        if let current = wing {
            if current.duration <= 0 {
                wingQueue.insert(current, at: 0)
                showInWing(notification)
            } else {
                wingQueue.append(notification)
            }
        } else {
            showInWing(notification)
        }
    }

    private func showInWing(_ notification: IslandNotification) {
        wing = notification
        remainingSeconds[notification.id] = notification.duration > 0 ? notification.duration : nil
        IslandWings.shared.showNotification(notification)
        startTick()
    }

    private func remove(_ notification: IslandNotification) {
        remainingSeconds[notification.id] = nil
        repeatsLeft[notification.id] = nil
        reShows.removeAll { $0.notification.id == notification.id }
        withAnimation(.spring(response: 0.36, dampingFraction: 0.92)) {
            visible.removeAll { $0.id == notification.id }
        }
        // 是翅膀里的那条：排着的下一条直接顶上（翅膀不收回去重长），没有就把翅膀让出来
        if wing?.id == notification.id {
            if wingQueue.isEmpty {
                wing = nil
                IslandWings.shared.clearNotification()
            } else {
                showInWing(wingQueue.removeFirst())
            }
        }
        panel.sync()
        if visible.count < Self.maxVisible, !queue.isEmpty {
            show(queue.removeFirst())
        }
    }

    /// 翅膀报了处境变了。回报隔了一轮才送到：翅膀里兴许已经换了下一条，只认还是这一条的。
    /// 「画不了」不当场信：翅膀刚换内容的那一两帧里，ContentView 给的余量还是按上一块内容算的，
    /// 等落位稳住了还是放不下，再退回胶囊（见 `fallbackFromWing`）
    private func wingPresenceDidChange(_ presence: IslandWingPresence?) {
        wingFallbackCheck?.cancel()
        wingFallbackCheck = nil
        guard let presence, presence.presence == .blocked,
              let current = wing, current.id == presence.notificationID else { return }
        let id = current.id
        wingFallbackCheck = Task { @MainActor [weak self] in
            // 等得比岛收起的动画还长一点：收起那一刻两侧的余量还是按展开态那一块算的，会短暂地报「画不了」
            try? await Task.sleep(for: .milliseconds(650))
            guard !Task.isCancelled, let self else { return }
            guard let current = self.wing, current.id == id,
                  let presence = IslandWings.shared.notificationPresence,
                  presence.notificationID == id, presence.presence == .blocked else { return }
            self.fallbackFromWing()
        }
    }

    /// 翅膀通知画不了（两侧连最窄的样子都放不下）：改用胶囊从岛的下边缘出，不能丢。
    /// 排在它后面的那几条本来也要进翅膀，一样没处放，一并改走面板；停留时长按整的重新算
    private func fallbackFromWing() {
        wingFallbackCheck = nil
        guard let current = wing else { return }
        let rest = wingQueue
        wingQueue.removeAll()
        wing = nil
        IslandWings.shared.clearNotification()
        for notification in [current] + rest {
            var capsule = notification
            capsule.presentation = .capsule
            if visible.count >= Self.maxVisible {
                queue.append(capsule)
            } else {
                show(capsule)
            }
        }
    }

    // MARK: 计时

    /// 有要倒计时的、或等着再提醒一次的才走计时。全是「一直留着」的通知时不空转
    private var needsTick: Bool {
        !reShows.isEmpty
            || visible.contains { remainingSeconds[$0.id] != nil }
            || wing.map { remainingSeconds[$0.id] != nil } == true
    }

    private func startTick() {
        guard tick == nil, needsTick else { return }
        tick = Timer.publish(every: 0.25, on: .main, in: .common).autoconnect()
            .sink { [weak self] _ in self?.tickFired() }
    }

    private func tickFired() {
        let now = Date()
        while let index = reShows.firstIndex(where: { $0.date <= now }) {
            let entry = reShows.remove(at: index)
            present(entry.notification)
        }

        // 鼠标停在面板上，或者面板这会儿根本没显示（锁屏、全屏下岛被藏起来）：倒计时先不走，
        // 不然通知在看不见的时候就悄悄过期了
        // 遍历的是数组的一份拷贝，循环里改 visible 不受影响
        if !isPausedByHover, panel.isPresenting {
            for notification in visible {
                guard let remaining = remainingSeconds[notification.id] else { continue }
                let updated = remaining - 0.25
                remainingSeconds[notification.id] = updated
                if updated <= 0 {
                    autoDismiss(notification)
                }
            }
        }
        // 翅膀里那条同理：画着才走（岛展开着、速览占着刘海、锁屏时它不在屏上），鼠标停在它上面先不走
        if !isWingPausedByHover, IslandWings.shared.isNotificationPresented,
           let notification = wing, let remaining = remainingSeconds[notification.id] {
            let updated = remaining - 0.25
            remainingSeconds[notification.id] = updated
            if updated <= 0 {
                autoDismiss(notification)
            }
        }
        if !needsTick {
            tick = nil
        }
    }

    /// 到点自己收起。标了重复提醒的，隔一会儿再出来一次
    private func autoDismiss(_ notification: IslandNotification) {
        let repeats = repeatsLeft[notification.id] ?? 0
        remove(notification)
        guard repeats > 0, let interval = notification.repeatInterval else { return }
        repeatsLeft[notification.id] = repeats - 1
        reShows.append((Date().addingTimeInterval(interval), notification))
    }

    // MARK: 提示音

    private func playSound(_ sound: IslandNotification.Sound) {
        guard case .system(let requested) = sound, !allowedSoundName.isEmpty else { return }
        // 设置里选的提示音优先；它不存在了（系统升级删了）才退回这条通知自己要的那一声
        let clip = NSSound(named: allowedSoundName) ?? NSSound(named: requested) ?? NSSound(named: "Glass")
        guard let clip else { return }
        clip.volume = Float(min(max(soundVolume, 0), 1))
        clip.play()
        // 播放期间得有人攥着它；留最近三声，连着来几条也不互相掐
        recentSounds.append(clip)
        if recentSounds.count > 3 { recentSounds.removeFirst() }
    }
}

#if DEBUG
extension IslandNotificationCenter {
    /// 自测用（notch.wings name=dump）：翅膀里那条的现状。空着时 `shown` 是 false；
    /// `remaining` 是还剩几秒（一直留着的是 nil）；`queued` 是翅膀里还排着几条
    var debugWingState: (shown: Bool, remaining: TimeInterval?, queued: Int) {
        (wing != nil, wing.flatMap { remainingSeconds[$0.id] }, wingQueue.count)
    }

    /// 自测用：面板上此刻几条、面板里还排着几条（核对退回胶囊）
    var debugPanelState: (visible: Int, queued: Int) {
        (visible.count, queue.count)
    }
}
#endif

// MARK: - 设备状态实时通知（低电量 / 充满前 / 存储不足 / 断网与恢复 / 发热）

extension Defaults.Keys {
    static let islandDeviceStatusLowBatteryEnabled = Key<Bool>("islandDeviceStatusLowBatteryEnabled", default: false)
    static let islandDeviceStatusLowBatteryThreshold = Key<Int>("islandDeviceStatusLowBatteryThreshold", default: 20)
    static let islandDeviceStatusChargeFullEnabled = Key<Bool>("islandDeviceStatusChargeFullEnabled", default: false)
    static let islandDeviceStatusChargeFullThreshold = Key<Int>("islandDeviceStatusChargeFullThreshold", default: 80)
    static let islandDeviceStatusStorageEnabled = Key<Bool>("islandDeviceStatusStorageEnabled", default: false)
    static let islandDeviceStatusStorageThresholdGB = Key<Int>("islandDeviceStatusStorageThresholdGB", default: 10)
    static let islandDeviceStatusNetworkEnabled = Key<Bool>("islandDeviceStatusNetworkEnabled", default: false)
    static let islandDeviceStatusThermalEnabled = Key<Bool>("islandDeviceStatusThermalEnabled", default: false)
    static let islandDeviceStatusCPUEnabled = Key<Bool>("islandDeviceStatusCPUEnabled", default: false)
    static let islandDeviceStatusCPUThreshold = Key<Int>("islandDeviceStatusCPUThreshold", default: 90)
    /// 断网计时：断网 4 秒以上在两侧计时，恢复时告诉你断了多久
    static let islandDeviceStatusOfflineTimerEnabled = Key<Bool>("islandDeviceStatusOfflineTimerEnabled", default: false)
    /// 电池续航：用电池且电量不高于阈值，或开着低电量模式时在两侧显示还能用多久；插电收起
    static let islandDeviceStatusBatteryLifeEnabled = Key<Bool>("islandDeviceStatusBatteryLifeEnabled", default: false)
    static let islandDeviceStatusBatteryLifeThreshold = Key<Int>("islandDeviceStatusBatteryLifeThreshold", default: 30)
    /// 输入法闪现：换输入法时在两侧闪一下输入法名和语言
    static let islandDeviceStatusInputSourceEnabled = Key<Bool>("islandDeviceStatusInputSourceEnabled", default: false)
    static let islandDeviceStatusPresentation = Key<IslandDeviceStatusPresentation>(
        "islandDeviceStatusPresentation", default: .follow
    )
    /// 已提醒过的状态：low / full / storageDay / thermal（重启后不重复提醒）
    static let islandDeviceStatusState = Key<[String: String]>("islandDeviceStatusState", default: [:])
}

/// 设备状态通知的呈现方式，和天气提醒一套映射
enum IslandDeviceStatusPresentation: String, CaseIterable, Defaults.Serializable, Identifiable {
    case follow
    case card
    case wings
    case capsule

    var id: String { rawValue }

    var title: String {
        switch self {
        case .follow: return "跟随通知设置"
        case .card: return "下拉卡片"
        case .wings: return "刘海两侧"
        case .capsule: return "文字胶囊"
        }
    }

    var notificationPresentation: IslandNotification.Presentation? {
        switch self {
        case .follow: return nil
        case .card: return .card
        case .wings: return .wings
        case .capsule: return .capsule
        }
    }
}

/// 设备状态的纯判断规则：自测直接调这些，不碰系统接口
enum IslandDeviceStatusRules {
    static func lowBattery(level: Int, isCharging: Bool, threshold: Int, notified: Bool) -> Bool {
        !isCharging && level <= threshold && !notified
    }

    static func shouldRearmLowBattery(level: Int, isCharging: Bool, threshold: Int) -> Bool {
        isCharging || level > threshold + 5
    }

    /// 充满前：插着电、电量到线了还没提醒过
    static func chargeFull(level: Int, isCharging: Bool, threshold: Int, notified: Bool) -> Bool {
        isCharging && level >= threshold && !notified
    }

    static func shouldRearmChargeFull(level: Int, isCharging: Bool, threshold: Int) -> Bool {
        !isCharging || level < threshold - 5
    }

    static func storageLow(freeBytes: Int64, thresholdGB: Int, notifiedDay: String?, today: String) -> Bool {
        let limit = Int64(max(thresholdGB, 0)) * 1024 * 1024 * 1024
        return freeBytes < limit && notifiedDay != today
    }

    static func thermalAlert(state: ProcessInfo.ThermalState) -> Bool {
        state == .serious || state == .critical
    }

    /// CPU 占用过线（按百分比阈值）
    static func cpuHigh(usage: Double, threshold: Int) -> Bool {
        usage >= Double(threshold) / 100
    }

    /// 回落到比阈值低 10 个百分点以上才重新上膛，避免在阈值边上反复报
    static func shouldRearmCPU(usage: Double, threshold: Int) -> Bool {
        usage <= Double(threshold) / 100 - 0.10
    }

    /// 「网络已恢复（断网 2 分 5 秒）」
    static func restoredBody(offlineSeconds: TimeInterval) -> String {
        let total = Int(max(offlineSeconds, 0).rounded())
        if total < 60 { return "网络已恢复（断网 \(max(total, 1)) 秒）" }
        let minutes = total / 60
        let seconds = total % 60
        if seconds == 0 { return "网络已恢复（断网 \(minutes) 分钟）" }
        return "网络已恢复（断网 \(minutes) 分 \(seconds) 秒）"
    }

    static func dayKey(_ date: Date, calendar: Calendar = .current) -> String {
        let parts = calendar.dateComponents([.year, .month, .day], from: date)
        return String(format: "%04d-%02d-%02d", parts.year ?? 0, parts.month ?? 0, parts.day ?? 0)
    }

    /// 断网计时：断网 4 秒以上才在两侧计时
    static let offlineTimerDelay: TimeInterval = 4

    static func offlineTimerVisible(elapsed: TimeInterval) -> Bool {
        elapsed >= offlineTimerDelay
    }

    /// 断网计时的计时文字：0:12 / 1:02:03（不足 1 小时 m:ss，超过 1 小时 h:mm:ss）
    static func offlineElapsedText(seconds: TimeInterval) -> String {
        let total = Int(max(seconds, 0))
        let hours = total / 3600
        let minutes = (total % 3600) / 60
        let secs = total % 60
        if hours > 0 { return String(format: "%d:%02d:%02d", hours, minutes, secs) }
        return String(format: "%d:%02d", minutes, secs)
    }

    /// 电池续航：没插电，而且（开着低电量模式 或 电量不高于阈值）时显示还能用多久
    static func batteryLifeVisible(level: Int, onExternalPower: Bool, lowPowerMode: Bool, threshold: Int) -> Bool {
        !onExternalPower && (lowPowerMode || level <= threshold)
    }

    /// 输入法语言的显示名（碳 TIS 给的是语言代码）
    static func languageDisplayName(_ code: String) -> String {
        switch code {
        case "zh-Hans": return "简体中文"
        case "zh-Hant": return "繁體中文"
        case "en": return "English"
        case "ja": return "日本語"
        case "ko": return "한국어"
        default: return Locale.current.localizedString(forIdentifier: code) ?? code
        }
    }
}

/// 断网计时的状态：从哪一刻开始断、已经断了多少秒（每秒刷新）
struct IslandOfflineState: Equatable {
    var since: Date
    var elapsed: TimeInterval
}

/// 电池续航的状态：还剩多少分钟、当前电量、是否低电量模式
struct IslandBatteryLifeState: Equatable {
    var minutes: Int
    var level: Int
    var lowPowerMode: Bool
}

/// 输入法闪现：换了输入法时两侧闪一下名称和语言，到时自己消失
struct IslandInputSourceFlash: Equatable, Identifiable {
    let id: String
    let name: String
    let language: String
    let until: Date
}

/// 设备状态通知的监控：每 30 秒读一次电池 / 存储 / 温度，网络用 NWPathMonitor 跟状态变化；
/// 跟着灵动岛引擎启停（`NotchModule.activate` / `teardownNotchWindows`）
@MainActor
final class IslandDeviceStatusMonitor: ObservableObject {
    static let shared = IslandDeviceStatusMonitor()

    private(set) var isRunning = false
    private var cancellables = Set<AnyCancellable>()
    private var timer: Timer?
    private var pathMonitor: NWPathMonitor?
    private var pathQueue: DispatchQueue?

    private var lowNotified = false
    private var fullNotified = false
    private var storageNotifiedDay: String?
    private var thermalAlerted = false
    private var cpuAlerted = false
    private var cpuHighStreak = 0
    private var cpuBaseline: (total: UInt64, idle: UInt64)?
    private var offlineTimer: Timer?
    private var inputFlashTask: Task<Void, Never>?
    private var lastNetworkSatisfied: Bool?
    /// 输入法闪现停留多久
    static let inputFlashDuration: TimeInterval = 1.8

    /// 断网计时（每秒更新；显不显示看开关和 elapsed >= 4）
    @Published private(set) var offline: IslandOfflineState?
    /// 电池续航（开关开着且条件满足时非空）
    @Published private(set) var batteryLife: IslandBatteryLifeState?
    /// 输入法闪现（短暂非空）
    @Published private(set) var inputSourceFlash: IslandInputSourceFlash?
    #if DEBUG
    private var debugOfflineHold = false
    private var debugBatteryLifeHold = false
    #endif

    private(set) var lastBatteryLevel: Int?
    private(set) var lastBatteryCharging = false
    private(set) var lastFreeBytes: Int64?
    private(set) var lastThermalState: ProcessInfo.ThermalState = .nominal
    private(set) var lastCPUUsage: Double?

    private init() {}

    func start() {
        guard !isRunning else { return }
        isRunning = true
        loadState()
        Publishers.MergeMany(
            Defaults.publisher(.islandDeviceStatusLowBatteryEnabled, options: []).map { _ in () }.eraseToAnyPublisher(),
            Defaults.publisher(.islandDeviceStatusLowBatteryThreshold, options: []).map { _ in () }.eraseToAnyPublisher(),
            Defaults.publisher(.islandDeviceStatusChargeFullEnabled, options: []).map { _ in () }.eraseToAnyPublisher(),
            Defaults.publisher(.islandDeviceStatusChargeFullThreshold, options: []).map { _ in () }.eraseToAnyPublisher(),
            Defaults.publisher(.islandDeviceStatusStorageEnabled, options: []).map { _ in () }.eraseToAnyPublisher(),
            Defaults.publisher(.islandDeviceStatusStorageThresholdGB, options: []).map { _ in () }.eraseToAnyPublisher(),
            Defaults.publisher(.islandDeviceStatusNetworkEnabled, options: []).map { _ in () }.eraseToAnyPublisher(),
            Defaults.publisher(.islandDeviceStatusThermalEnabled, options: []).map { _ in () }.eraseToAnyPublisher(),
            Defaults.publisher(.islandDeviceStatusCPUEnabled, options: []).map { _ in () }.eraseToAnyPublisher(),
            Defaults.publisher(.islandDeviceStatusCPUThreshold, options: []).map { _ in () }.eraseToAnyPublisher(),
            Defaults.publisher(.islandDeviceStatusOfflineTimerEnabled, options: []).map { _ in () }.eraseToAnyPublisher(),
            Defaults.publisher(.islandDeviceStatusBatteryLifeEnabled, options: []).map { _ in () }.eraseToAnyPublisher(),
            Defaults.publisher(.islandDeviceStatusBatteryLifeThreshold, options: []).map { _ in () }.eraseToAnyPublisher(),
            Defaults.publisher(.islandDeviceStatusInputSourceEnabled, options: []).map { _ in () }.eraseToAnyPublisher()
        )
        .receive(on: RunLoop.main)
        .sink { [weak self] _ in self?.evaluate() }
        .store(in: &cancellables)
        // 低电量模式开关（电池续航的条件之一）变了马上重判
        NotificationCenter.default.publisher(for: .NSProcessInfoPowerStateDidChange)
            .receive(on: RunLoop.main)
            .sink { [weak self] _ in self?.evaluate() }
            .store(in: &cancellables)
        // 系统输入法切换
        DistributedNotificationCenter.default()
            .publisher(for: Notification.Name("com.apple.Carbon.TISNotifySelectedKeyboardInputSourceChanged"))
            .receive(on: RunLoop.main)
            .sink { [weak self] _ in self?.handleInputSourceChange() }
            .store(in: &cancellables)
        let timer = Timer(timeInterval: 30, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.evaluate() }
        }
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
        startNetworkMonitor()
        evaluate()
    }

    func stop() {
        isRunning = false
        timer?.invalidate()
        timer = nil
        cancellables.removeAll()
        pathMonitor?.cancel()
        pathMonitor = nil
        pathQueue = nil
        lastNetworkSatisfied = nil
        stopOfflineTimer()
        inputFlashTask?.cancel()
        inputFlashTask = nil
        offline = nil
        batteryLife = nil
        inputSourceFlash = nil
        cpuBaseline = nil
        cpuHighStreak = 0
    }

    // MARK: 判断

    private func evaluate() {
        guard isRunning else { return }
        let now = Date()
        if let battery = Self.readBattery() {
            lastBatteryLevel = battery.level
            lastBatteryCharging = battery.isCharging
            let lowThreshold = Defaults[.islandDeviceStatusLowBatteryThreshold]
            if IslandDeviceStatusRules.shouldRearmLowBattery(
                level: battery.level, isCharging: battery.isCharging, threshold: lowThreshold
            ), lowNotified {
                lowNotified = false
                saveState()
            }
            if Defaults[.islandDeviceStatusLowBatteryEnabled],
               IslandDeviceStatusRules.lowBattery(
                   level: battery.level, isCharging: battery.isCharging,
                   threshold: lowThreshold, notified: lowNotified
               ),
               post(kind: "low", title: "电量不足", body: "剩余电量 \(battery.level)%，插上电源或开启低电量模式。", symbol: "battery.25percent") {
                lowNotified = true
                saveState()
            }
            let fullThreshold = Defaults[.islandDeviceStatusChargeFullThreshold]
            if IslandDeviceStatusRules.shouldRearmChargeFull(
                level: battery.level, isCharging: battery.isCharging, threshold: fullThreshold
            ), fullNotified {
                fullNotified = false
                saveState()
            }
            if Defaults[.islandDeviceStatusChargeFullEnabled],
               IslandDeviceStatusRules.chargeFull(
                   level: battery.level, isCharging: battery.isCharging,
                   threshold: fullThreshold, notified: fullNotified
               ),
               post(kind: "full", title: "即将充满", body: "电量已充到 \(battery.level)%，充满前可以拔掉电源。", symbol: "battery.100percent") {
                fullNotified = true
                saveState()
            }
        }
        lastFreeBytes = Self.readFreeDiskBytes()
        if Defaults[.islandDeviceStatusStorageEnabled], let free = lastFreeBytes {
            let today = IslandDeviceStatusRules.dayKey(now)
            let threshold = Defaults[.islandDeviceStatusStorageThresholdGB]
            if IslandDeviceStatusRules.storageLow(
                freeBytes: free, thresholdGB: threshold, notifiedDay: storageNotifiedDay, today: today
            ) {
                let gb = Double(free) / 1_073_741_824
                let text = String(format: "%.1f GB", gb)
                if post(kind: "storage", title: "存储空间不足", body: "启动磁盘只剩 \(text)，清理一下腾点空间。", symbol: "internaldrive.fill") {
                    storageNotifiedDay = today
                    saveState()
                }
            }
        }
        // CPU 占用：用和系统面板同一套 host_cpu_load_info 差分（每 30 秒一次）
        if let ticks = Self.readCPUTicks() {
            if let base = cpuBaseline, ticks.total > base.total {
                let total = ticks.total - base.total
                let idle = ticks.idle > base.idle ? ticks.idle - base.idle : 0
                lastCPUUsage = min(1, max(0, Double(total - idle) / Double(total)))
            }
            cpuBaseline = ticks
        }
        if let usage = lastCPUUsage {
            let threshold = Defaults[.islandDeviceStatusCPUThreshold]
            if IslandDeviceStatusRules.cpuHigh(usage: usage, threshold: threshold) {
                cpuHighStreak += 1
                if Defaults[.islandDeviceStatusCPUEnabled], !cpuAlerted, cpuHighStreak >= 2 {
                    let percent = Int((usage * 100).rounded())
                    if post(
                        kind: "cpu", title: "CPU 占用过高",
                        body: "系统 CPU 占用已持续在 \(percent)% 以上，看看是哪个程序在忙。",
                        symbol: "cpu"
                    ) {
                        cpuAlerted = true
                        saveState()
                    }
                }
            } else {
                cpuHighStreak = 0
                if cpuAlerted, IslandDeviceStatusRules.shouldRearmCPU(usage: usage, threshold: threshold) {
                    cpuAlerted = false
                    saveState()
                }
            }
        }
        let thermal = ProcessInfo.processInfo.thermalState
        lastThermalState = thermal
        if !IslandDeviceStatusRules.thermalAlert(state: thermal) {
            if thermalAlerted {
                thermalAlerted = false
                saveState()
            }
        } else if Defaults[.islandDeviceStatusThermalEnabled], !thermalAlerted {
            let body = thermal == .critical ? "系统温度过高，建议立刻暂停重负载任务。" : "系统提示温度较高，留意散热。"
            if post(kind: "thermal", title: "设备温度偏高", body: body, symbol: "thermometer.sun.fill") {
                thermalAlerted = true
                saveState()
            }
        }
        evaluateBatteryLife()
        reconcileNetworkSettings()
        // 断网状态原本没在跟（两个网络开关都关着）、用户刚打开其中一个：从此刻起开始记断网时长
        if lastNetworkSatisfied == false, offline == nil,
           Defaults[.islandDeviceStatusNetworkEnabled] || Defaults[.islandDeviceStatusOfflineTimerEnabled] {
            startOfflineTimer(since: now)
        }
    }

    /// 电池续航：用电池且电量不高于阈值，或开着低电量模式时非空；插电 / 高于阈值 / 拿不到剩余时间时清空
    private func evaluateBatteryLife() {
        #if DEBUG
        if debugBatteryLifeHold { return }
        #endif
        guard Defaults[.islandDeviceStatusBatteryLifeEnabled],
              let battery = Self.readBattery(), !battery.onExternalPower,
              let minutes = battery.minutesToEmpty, minutes > 0,
              IslandDeviceStatusRules.batteryLifeVisible(
                  level: battery.level, onExternalPower: battery.onExternalPower,
                  lowPowerMode: ProcessInfo.processInfo.isLowPowerModeEnabled,
                  threshold: Defaults[.islandDeviceStatusBatteryLifeThreshold]
              ) else {
            if batteryLife != nil { batteryLife = nil }
            return
        }
        let next = IslandBatteryLifeState(
            minutes: minutes, level: battery.level,
            lowPowerMode: ProcessInfo.processInfo.isLowPowerModeEnabled
        )
        if batteryLife != next { batteryLife = next }
    }

    /// 两个网络开关都关了：不再收集断网状态，收起计时
    private func reconcileNetworkSettings() {
        guard !Defaults[.islandDeviceStatusNetworkEnabled],
              !Defaults[.islandDeviceStatusOfflineTimerEnabled] else { return }
        #if DEBUG
        if debugOfflineHold { return }
        #endif
        stopOfflineTimer()
        if offline != nil { offline = nil }
    }

    private func startNetworkMonitor() {
        let monitor = NWPathMonitor()
        let queue = DispatchQueue(label: "com.itophua.imac.device-status-network")
        pathQueue = queue
        monitor.pathUpdateHandler = { [weak self] path in
            let satisfied = path.status == .satisfied
            Task { @MainActor [weak self] in self?.handleNetwork(satisfied: satisfied) }
        }
        monitor.start(queue: queue)
        pathMonitor = monitor
    }

    private func handleNetwork(satisfied: Bool) {
        guard isRunning else { return }
        let now = Date()
        defer { lastNetworkSatisfied = satisfied }
        #if DEBUG
        if debugOfflineHold { return }
        #endif
        let notifyEnabled = Defaults[.islandDeviceStatusNetworkEnabled]
        let timerEnabled = Defaults[.islandDeviceStatusOfflineTimerEnabled]
        guard notifyEnabled || timerEnabled else {
            // 两个都没开：只记当前网络状态，不记断网起点（免得刚打开开关就报一段没在看的断网时长）
            stopOfflineTimer()
            if offline != nil { offline = nil }
            return
        }
        if !satisfied {
            if lastNetworkSatisfied != false {
                // 刚断开：开始计时（开关只影响显示和恢复提醒，计时本身给断网计时和恢复时长用）
                startOfflineTimer(since: now)
                if notifyEnabled {
                    _ = post(kind: "offline", title: "网络已断开", body: "当前没有网络连接。", symbol: "wifi.slash")
                }
            } else if offline == nil {
                startOfflineTimer(since: now)
            }
        } else {
            let seconds = offline.map { now.timeIntervalSince($0.since) }
            stopOfflineTimer()
            if offline != nil { offline = nil }
            guard let seconds else { return }
            let recoveryByNotify = notifyEnabled
            let recoveryByTimer = timerEnabled && IslandDeviceStatusRules.offlineTimerVisible(elapsed: seconds)
            if recoveryByNotify || recoveryByTimer {
                _ = post(
                    kind: "online", title: "网络已恢复",
                    body: IslandDeviceStatusRules.restoredBody(offlineSeconds: seconds), symbol: "wifi"
                )
            }
        }
    }

    private func startOfflineTimer(since: Date) {
        offlineTimer?.invalidate()
        offline = IslandOfflineState(since: since, elapsed: max(0, Date().timeIntervalSince(since)))
        let timer = Timer(timeInterval: 1, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, self.isRunning, let current = self.offline else { return }
                self.offline = IslandOfflineState(since: current.since, elapsed: max(0, Date().timeIntervalSince(current.since)))
            }
        }
        RunLoop.main.add(timer, forMode: .common)
        offlineTimer = timer
    }

    private func stopOfflineTimer() {
        offlineTimer?.invalidate()
        offlineTimer = nil
    }

    /// 断网计时翅膀此刻该不该显示（开关开着、断了 4 秒以上）
    var offlineWing: IslandOfflineState? {
        guard Defaults[.islandDeviceStatusOfflineTimerEnabled], let offline,
              IslandDeviceStatusRules.offlineTimerVisible(elapsed: offline.elapsed) else { return nil }
        return offline
    }

    // MARK: 输入法闪现

    private func handleInputSourceChange() {
        guard isRunning, Defaults[.islandDeviceStatusInputSourceEnabled] else { return }
        guard let source = Self.currentInputSource() else { return }
        publishInputFlash(name: source.name, language: source.language)
    }

    private func publishInputFlash(name: String, language: String) {
        let flash = IslandInputSourceFlash(
            id: UUID().uuidString, name: name, language: language,
            until: Date().addingTimeInterval(Self.inputFlashDuration)
        )
        inputSourceFlash = flash
        inputFlashTask?.cancel()
        inputFlashTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .seconds(Self.inputFlashDuration))
            guard !Task.isCancelled, let self else { return }
            if self.inputSourceFlash?.id == flash.id { self.inputSourceFlash = nil }
        }
    }

    /// 当前键盘输入法的名称和语言（只读名称 / 语言，不读按键）
    static func currentInputSource() -> (name: String, language: String)? {
        guard let source = TISCopyCurrentKeyboardInputSource()?.takeRetainedValue() else { return nil }
        guard let namePtr = TISGetInputSourceProperty(source, kTISPropertyLocalizedName) else { return nil }
        let name = Unmanaged<CFString>.fromOpaque(namePtr).takeUnretainedValue() as String
        var language = ""
        if let langPtr = TISGetInputSourceProperty(source, kTISPropertyInputSourceLanguages) {
            let languages = Unmanaged<CFArray>.fromOpaque(langPtr).takeUnretainedValue() as? [String] ?? []
            if let code = languages.first {
                language = IslandDeviceStatusRules.languageDisplayName(code)
            }
        }
        return (name, language)
    }

    @discardableResult
    private func post(kind: String, title: String, body: String, symbol: String) -> Bool {
        let notification = IslandNotification(
            id: "device-\(kind)-\(Int(Date().timeIntervalSince1970))",
            category: .device,
            title: title,
            body: body,
            symbolName: symbol,
            presentation: Defaults[.islandDeviceStatusPresentation].notificationPresentation,
            duration: max(8, Defaults[.islandNotificationDuration])
        )
        return IslandNotificationCenter.shared.post(notification)
    }

    // MARK: 系统读数

    /// 电池电量（0–100）、在不在充电、接没接外接电源、还能用多少分钟；没有电池的机器（台式机）返回 nil
    static func readBattery() -> (level: Int, isCharging: Bool, onExternalPower: Bool, minutesToEmpty: Int?)? {
        guard let snapshot = IOPSCopyPowerSourcesInfo()?.takeRetainedValue(),
              let sources = IOPSCopyPowerSourcesList(snapshot)?.takeRetainedValue() as? [CFTypeRef] else { return nil }
        for source in sources {
            guard let info = IOPSGetPowerSourceDescription(snapshot, source)?.takeUnretainedValue() as? [String: Any] else { continue }
            guard (info[kIOPSIsPresentKey] as? Bool) ?? true else { continue }
            guard let current = info[kIOPSCurrentCapacityKey] as? Int,
                  let maxCapacity = info[kIOPSMaxCapacityKey] as? Int, maxCapacity > 0 else { continue }
            let percent = Int((Double(current) / Double(maxCapacity) * 100).rounded())
            let charging = (info[kIOPSIsChargingKey] as? Bool) ?? false
            let external = (info[kIOPSPowerSourceStateKey] as? String) == kIOPSACPowerValue
            let minutes = (info[kIOPSTimeToEmptyKey] as? Int).flatMap { $0 > 0 ? $0 : nil }
            return (min(max(percent, 0), 100), charging, external, minutes)
        }
        return nil
    }

    /// 全系统 CPU 累计节拍：总节拍和空闲节拍（差分算占用；和系统面板同口径）
    static func readCPUTicks() -> (total: UInt64, idle: UInt64)? {
        var load = host_cpu_load_info()
        let count = mach_msg_type_number_t(MemoryLayout<host_cpu_load_info>.size / MemoryLayout<integer_t>.size)
        var size = count
        let result = withUnsafeMutablePointer(to: &load) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                host_statistics(mach_host_self(), HOST_CPU_LOAD_INFO, $0, &size)
            }
        }
        guard result == KERN_SUCCESS else { return nil }
        let user = UInt64(load.cpu_ticks.0)
        let system = UInt64(load.cpu_ticks.1)
        let idle = UInt64(load.cpu_ticks.2)
        let nice = UInt64(load.cpu_ticks.3)
        return (user + system + idle + nice, idle)
    }

    /// 启动磁盘（家目录所在卷）剩余可用字节
    static func readFreeDiskBytes() -> Int64? {
        let home = URL(fileURLWithPath: NSHomeDirectory())
        if let values = try? home.resourceValues(forKeys: [.volumeAvailableCapacityKey]),
           let free = values.volumeAvailableCapacity {
            return Int64(free)
        }
        guard let attrs = try? FileManager.default.attributesOfFileSystem(forPath: NSHomeDirectory()),
              let free = attrs[.systemFreeSize] as? NSNumber else { return nil }
        return free.int64Value
    }

    // MARK: 状态持久化

    private func loadState() {
        let state = Defaults[.islandDeviceStatusState]
        lowNotified = state["low"] == "1"
        fullNotified = state["full"] == "1"
        storageNotifiedDay = state["storageDay"]
        thermalAlerted = state["thermal"] == "1"
        cpuAlerted = state["cpu"] == "1"
    }

    private func saveState() {
        var state: [String: String] = [:]
        if lowNotified { state["low"] = "1" }
        if fullNotified { state["full"] = "1" }
        if let storageNotifiedDay { state["storageDay"] = storageNotifiedDay }
        if thermalAlerted { state["thermal"] = "1" }
        if cpuAlerted { state["cpu"] = "1" }
        if Defaults[.islandDeviceStatusState] != state {
            Defaults[.islandDeviceStatusState] = state
        }
    }
}

#if DEBUG
extension IslandDeviceStatusMonitor {
    var debugState: [String: Any] {
        [
            "running": isRunning,
            "lowEnabled": Defaults[.islandDeviceStatusLowBatteryEnabled],
            "lowThreshold": Defaults[.islandDeviceStatusLowBatteryThreshold],
            "chargeFullEnabled": Defaults[.islandDeviceStatusChargeFullEnabled],
            "chargeFullThreshold": Defaults[.islandDeviceStatusChargeFullThreshold],
            "storageEnabled": Defaults[.islandDeviceStatusStorageEnabled],
            "storageThresholdGB": Defaults[.islandDeviceStatusStorageThresholdGB],
            "networkEnabled": Defaults[.islandDeviceStatusNetworkEnabled],
            "thermalEnabled": Defaults[.islandDeviceStatusThermalEnabled],
            "cpuEnabled": Defaults[.islandDeviceStatusCPUEnabled],
            "cpuThreshold": Defaults[.islandDeviceStatusCPUThreshold],
            "offlineTimerEnabled": Defaults[.islandDeviceStatusOfflineTimerEnabled],
            "batteryLifeEnabled": Defaults[.islandDeviceStatusBatteryLifeEnabled],
            "batteryLifeThreshold": Defaults[.islandDeviceStatusBatteryLifeThreshold],
            "inputSourceEnabled": Defaults[.islandDeviceStatusInputSourceEnabled],
            "cpuUsage": lastCPUUsage ?? -1,
            "cpuAlerted": cpuAlerted,
            "presentation": Defaults[.islandDeviceStatusPresentation].rawValue,
            "batteryLevel": lastBatteryLevel ?? -1,
            "batteryCharging": lastBatteryCharging,
            "freeBytes": lastFreeBytes ?? -1,
            "thermalState": Self.thermalName(lastThermalState),
            "lowNotified": lowNotified,
            "fullNotified": fullNotified,
            "storageNotifiedDay": storageNotifiedDay ?? "",
            "thermalAlerted": thermalAlerted,
            "offlineSeconds": offline?.elapsed ?? -1,
            "offlineWing": offlineWing != nil,
            "batteryLifeMinutes": batteryLife?.minutes ?? -1,
            "batteryLifeLevel": batteryLife?.level ?? -1,
            "batteryLifeLowPower": batteryLife?.lowPowerMode ?? false,
            "inputFlashName": inputSourceFlash?.name ?? "",
            "inputFlashLanguage": inputSourceFlash?.language ?? "",
        ]
    }

    static func thermalName(_ state: ProcessInfo.ThermalState) -> String {
        switch state {
        case .nominal: return "nominal"
        case .fair: return "fair"
        case .serious: return "serious"
        case .critical: return "critical"
        @unknown default: return "unknown"
        }
    }

    static func debugSelfTest() -> [String] {
        var failures: [String] = []
        func expect(_ condition: Bool, _ message: String) {
            if !condition { failures.append(message) }
        }
        expect(IslandDeviceStatusRules.lowBattery(level: 20, isCharging: false, threshold: 20, notified: false), "低电量到线应提醒")
        expect(!IslandDeviceStatusRules.lowBattery(level: 21, isCharging: false, threshold: 20, notified: false), "低电量未到线不提醒")
        expect(!IslandDeviceStatusRules.lowBattery(level: 10, isCharging: true, threshold: 20, notified: false), "充电中不提醒")
        expect(!IslandDeviceStatusRules.lowBattery(level: 10, isCharging: false, threshold: 20, notified: true), "低电量不重复提醒")
        expect(IslandDeviceStatusRules.shouldRearmLowBattery(level: 26, isCharging: false, threshold: 20), "高于阈值 5 以上重新上膛")
        expect(!IslandDeviceStatusRules.shouldRearmLowBattery(level: 25, isCharging: false, threshold: 20 + 5), "阈值边界不回弹")
        expect(IslandDeviceStatusRules.shouldRearmLowBattery(level: 10, isCharging: true, threshold: 20), "插电重新上膛")
        expect(IslandDeviceStatusRules.chargeFull(level: 80, isCharging: true, threshold: 80, notified: false), "充满前到线应提醒")
        expect(!IslandDeviceStatusRules.chargeFull(level: 79, isCharging: true, threshold: 80, notified: false), "充满前未到线不提醒")
        expect(!IslandDeviceStatusRules.chargeFull(level: 90, isCharging: false, threshold: 80, notified: false), "没插电不提醒")
        expect(!IslandDeviceStatusRules.chargeFull(level: 90, isCharging: true, threshold: 80, notified: true), "充满前不重复提醒")
        expect(IslandDeviceStatusRules.shouldRearmChargeFull(level: 90, isCharging: false, threshold: 80), "拔电重新上膛")
        expect(IslandDeviceStatusRules.shouldRearmChargeFull(level: 74, isCharging: true, threshold: 80), "低于阈值 5 重新上膛")
        expect(!IslandDeviceStatusRules.shouldRearmChargeFull(level: 76, isCharging: true, threshold: 80), "阈值边界不回弹")
        let gb: Int64 = 1024 * 1024 * 1024
        expect(IslandDeviceStatusRules.storageLow(freeBytes: 5 * gb, thresholdGB: 10, notifiedDay: nil, today: "2026-12-28"), "存储不足应提醒")
        expect(!IslandDeviceStatusRules.storageLow(freeBytes: 5 * gb, thresholdGB: 10, notifiedDay: "2026-12-28", today: "2026-12-28"), "当天不重复提醒")
        expect(IslandDeviceStatusRules.storageLow(freeBytes: 5 * gb, thresholdGB: 10, notifiedDay: "2026-12-27", today: "2026-12-28"), "隔天再提醒")
        expect(!IslandDeviceStatusRules.storageLow(freeBytes: 12 * gb, thresholdGB: 10, notifiedDay: nil, today: "2026-12-28"), "存储够不提醒")
        expect(IslandDeviceStatusRules.cpuHigh(usage: 0.9, threshold: 90), "CPU 到线应提醒")
        expect(!IslandDeviceStatusRules.cpuHigh(usage: 0.89, threshold: 90), "CPU 未到线不提醒")
        expect(IslandDeviceStatusRules.shouldRearmCPU(usage: 0.8, threshold: 90), "回落到阈值 10 点以下重新上膛")
        expect(!IslandDeviceStatusRules.shouldRearmCPU(usage: 0.85, threshold: 90), "阈值边界不回弹")
        expect(IslandDeviceStatusRules.thermalAlert(state: .serious), "serious 应提醒")
        expect(IslandDeviceStatusRules.thermalAlert(state: .critical), "critical 应提醒")
        expect(!IslandDeviceStatusRules.thermalAlert(state: .nominal) && !IslandDeviceStatusRules.thermalAlert(state: .fair), "正常温度不提醒")
        expect(IslandDeviceStatusRules.restoredBody(offlineSeconds: 45) == "网络已恢复（断网 45 秒）", "断网时长秒")
        expect(IslandDeviceStatusRules.restoredBody(offlineSeconds: 125) == "网络已恢复（断网 2 分 5 秒）", "断网时长分秒")
        expect(IslandDeviceStatusRules.restoredBody(offlineSeconds: 120) == "网络已恢复（断网 2 分钟）", "断网时长整分")
        expect(IslandDeviceStatusPresentation.allCases.map(\.title) == ["跟随通知设置", "下拉卡片", "刘海两侧", "文字胶囊"], "显示方式标题")
        expect(IslandDeviceStatusPresentation.card.notificationPresentation == .card, "显示方式映射卡片")
        expect(IslandDeviceStatusPresentation.follow.notificationPresentation == nil, "显示方式跟随为空")
        expect(!IslandDeviceStatusRules.offlineTimerVisible(elapsed: 3.9), "断网不足 4 秒不计时")
        expect(IslandDeviceStatusRules.offlineTimerVisible(elapsed: 4), "断网满 4 秒计时")
        expect(IslandDeviceStatusRules.offlineElapsedText(seconds: 0) == "0:00", "断网计时 0 秒")
        expect(IslandDeviceStatusRules.offlineElapsedText(seconds: 65) == "1:05", "断网计时 1 分 5 秒")
        expect(IslandDeviceStatusRules.offlineElapsedText(seconds: 3725) == "1:02:05", "断网计时 1 小时 2 分 5 秒")
        expect(IslandDeviceStatusRules.batteryLifeVisible(level: 25, onExternalPower: false, lowPowerMode: false, threshold: 30), "电池续航到阈值显示")
        expect(!IslandDeviceStatusRules.batteryLifeVisible(level: 31, onExternalPower: false, lowPowerMode: false, threshold: 30), "电池续航高于阈值不显示")
        expect(!IslandDeviceStatusRules.batteryLifeVisible(level: 20, onExternalPower: true, lowPowerMode: false, threshold: 30), "插电不显示电池续航")
        expect(IslandDeviceStatusRules.batteryLifeVisible(level: 80, onExternalPower: false, lowPowerMode: true, threshold: 30), "低电量模式也显示")
        expect(IslandDeviceStatusRules.languageDisplayName("zh-Hans") == "简体中文", "语言名 简中")
        expect(IslandDeviceStatusRules.languageDisplayName("en") == "English", "语言名 英文")
        expect(IslandDeviceStatusRules.languageDisplayName("xx-YY") == "xx-YY", "未知语言代码原样")
        return failures
    }

    /// 调试用：直接发一条对应状态的通知（不读真实系统状态）
    func debugPost(_ kind: String) {
        switch kind {
        case "low":
            _ = post(kind: "low", title: "电量不足", body: "剩余电量 15%，插上电源或开启低电量模式。", symbol: "battery.25percent")
        case "full":
            _ = post(kind: "full", title: "即将充满", body: "电量已充到 80%，充满前可以拔掉电源。", symbol: "battery.100percent")
        case "storage":
            _ = post(kind: "storage", title: "存储空间不足", body: "启动磁盘只剩 6.2 GB，清理一下腾点空间。", symbol: "internaldrive.fill")
        case "offline":
            _ = post(kind: "offline", title: "网络已断开", body: "当前没有网络连接。", symbol: "wifi.slash")
        case "online":
            _ = post(kind: "online", title: "网络已恢复", body: "网络已恢复（断网 1 分 15 秒）", symbol: "wifi")
        case "thermal":
            _ = post(kind: "thermal", title: "设备温度偏高", body: "系统提示温度较高，留意散热。", symbol: "thermometer.sun.fill")
        case "cpu":
            _ = post(kind: "cpu", title: "CPU 占用过高", body: "系统 CPU 占用已持续在 92% 以上，看看是哪个程序在忙。", symbol: "cpu")
        default:
            NSLog("[iMac][debugcmd] 设备状态：未知调试种类 %@", kind)
        }
    }

    /// 调试用：模拟断了多少秒（验证断网计时翅膀；不真的改网络）
    func debugStartOffline(secondsAgo: Double = 10) {
        #if DEBUG
        debugOfflineHold = true
        #endif
        startOfflineTimer(since: Date().addingTimeInterval(-secondsAgo))
    }

    /// 调试用：结束模拟断网，按恢复路径收尾（发不含通知中心的恢复样例）
    func debugEndOffline() {
        #if DEBUG
        debugOfflineHold = true
        #endif
        let seconds = offline.map { Date().timeIntervalSince($0.since) } ?? 0
        stopOfflineTimer()
        offline = nil
        if Defaults[.islandDeviceStatusNetworkEnabled] || Defaults[.islandDeviceStatusOfflineTimerEnabled] {
            if Defaults[.islandDeviceStatusNetworkEnabled] || IslandDeviceStatusRules.offlineTimerVisible(elapsed: seconds) {
                _ = post(
                    kind: "online", title: "网络已恢复",
                    body: IslandDeviceStatusRules.restoredBody(offlineSeconds: seconds), symbol: "wifi"
                )
            }
        }
    }

    /// 调试用：摆一个电池续航状态（用电池 32%、还剩 2 小时 15 分），不依赖真拔电源
    func debugSetBatteryLife(minutes: Int = 135, level: Int = 32, lowPowerMode: Bool = false) {
        #if DEBUG
        debugBatteryLifeHold = true
        #endif
        batteryLife = IslandBatteryLifeState(minutes: minutes, level: level, lowPowerMode: lowPowerMode)
    }

    func debugClearBatteryLife() {
        #if DEBUG
        debugBatteryLifeHold = false
        #endif
        batteryLife = nil
    }

    /// 调试用：模拟切换输入法（闪一下名字和语言）
    func debugFlashInputSource(name: String = "拼音", language: String = "简体中文") {
        publishInputFlash(name: name, language: language)
    }
}
#endif
