import AppKit
import Combine
import Defaults
import Foundation
import SwiftUI

/// 灵动岛统一通知的中心：收通知、排队、计时、重复提醒，交给 `IslandNotificationPanel` 显示
@MainActor
final class IslandNotificationCenter: ObservableObject {
    static let shared = IslandNotificationCenter()

    /// 同时最多显示几条，多的排队
    static let maxVisible = 3

    /// 此刻在面板上的
    @Published private(set) var visible: [IslandNotification] = []
    /// 鼠标停在面板上：自动收起的计时暂停，让人把字看完、把按钮点到
    @Published private(set) var isPausedByHover = false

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

    private init() {}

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
        playSound(notification.sound)
        repeatsLeft[notification.id] = notification.repeatCount
        if visible.count >= Self.maxVisible {
            queue.append(notification)
        } else {
            show(notification)
        }
        return true
    }

    /// 点了胶囊 / 卡片：有主动作就执行，没有就收起
    func activate(_ notification: IslandNotification) {
        if let primary = notification.primaryAction {
            perform(primary, on: notification)
        } else {
            dismiss(id: notification.id)
        }
    }

    func perform(_ action: IslandNotification.Action, on notification: IslandNotification) {
        action.handler()
        dismiss(id: notification.id)
    }

    /// 收起并停止它的重复提醒
    func dismiss(id: String) {
        guard let notification = visible.first(where: { $0.id == id }) else { return }
        remove(notification)
    }

    /// 灵动岛关掉 / 拆窗口时清场
    func clearAll() {
        queue.removeAll()
        reShows.removeAll()
        remainingSeconds.removeAll()
        repeatsLeft.removeAll()
        visible.removeAll()
        tick = nil
        isPausedByHover = false
        panel.teardown()
    }

    func setPausedByHover(_ paused: Bool) {
        isPausedByHover = paused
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

    private func remove(_ notification: IslandNotification) {
        remainingSeconds[notification.id] = nil
        repeatsLeft[notification.id] = nil
        reShows.removeAll { $0.notification.id == notification.id }
        withAnimation(.spring(response: 0.36, dampingFraction: 0.92)) {
            visible.removeAll { $0.id == notification.id }
        }
        panel.sync()
        if visible.count < Self.maxVisible, !queue.isEmpty {
            show(queue.removeFirst())
        }
    }

    // MARK: 计时

    /// 有要倒计时的、或等着再提醒一次的才走计时。全是「一直留着」的通知时不空转
    private var needsTick: Bool {
        !reShows.isEmpty || visible.contains { remainingSeconds[$0.id] != nil }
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
            if visible.count >= Self.maxVisible {
                queue.append(entry.notification)
            } else {
                show(entry.notification)
            }
        }

        // 鼠标停在面板上，或者面板这会儿根本没显示（锁屏、全屏下岛被藏起来）：倒计时先不走，
        // 不然通知在看不见的时候就悄悄过期了
        guard !isPausedByHover, panel.isPresenting else { return }
        // 遍历的是数组的一份拷贝，循环里改 visible 不受影响
        for notification in visible {
            guard let remaining = remainingSeconds[notification.id] else { continue }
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
