import AppKit
import Combine
import Defaults
import Foundation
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
