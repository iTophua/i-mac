import AppKit
import Combine
import CoreGraphics
import Defaults
import SwiftUI

// MARK: - 灵动岛尺寸编辑器的偏好键

extension Defaults.Keys {
    /// 尺寸编辑器：展开宽度 / 高度的增量（0 = 默认；宽度负数会缩到内容所需最小宽为止；高度只加不减）
    static let islandSizeWidthOffset = Key<Int>("islandSizeWidthOffset", default: 0)
    static let islandSizeHeightOffset = Key<Int>("islandSizeHeightOffset", default: 0)

    // MARK: 主页其余细分设置（对标 NookX 主页 外形 / 显示 / 展开与动画 / 实时交互）

    /// 两侧宽度：true = 两侧对称（黑面以刘海为中心、两侧按较宽的一侧留位）；
    /// false = 按内容（更窄，岛随内容偏一侧）
    static let islandWidthSymmetricWings = Key<Bool>("islandWidthSymmetricWings", default: false)
    /// 两侧内容之外多留的宽度（合计；左右各一半）。把岛挤窄时先减掉这一段，再裁内容
    static let islandWidthSlack = Key<Double>("islandWidthSlack", default: 20)
    /// 显示策略里「仅内建屏」单独存一格：`showOnAllDisplays` 仍是窗口层的引擎开关
    ///（所有屏幕 = true；仅主屏 / 仅内建屏 = false，再由这个键把单窗口钉在内建屏上）
    static let islandDisplayBuiltInOnly = Key<Bool>("islandDisplayBuiltInOnly", default: false)
    /// 教学引导提示：一次 / 持续 / 关闭
    static let islandTeachingHintMode = Key<IslandTeachingHintMode>("islandTeachingHintMode", default: .once)
    /// 「一次」模式下已经提示过（或用户已经会了）的种类（`IslandTeachingTip.rawValue`）
    static let islandTeachingHintsSeen = Key<[String]>("islandTeachingHintsSeen", default: [])
    /// 前台应用联动时右侧显示的信息：应用名 / 占用内存
    static let islandFrontAppInfoKind = Key<IslandFrontAppInfoKind>("islandFrontAppInfoKind", default: .appName)
    /// 右侧联动信息常驻多少秒：换前台应用时出现，到点退回其它内容
    static let islandFrontAppInfoDuration = Key<Double>("islandFrontAppInfoDuration", default: 1.0)
    /// 天气小云动画：天气卡片里那只随天气换装的像素小云
    static let islandWeatherCloudAnimation = Key<Bool>("islandWeatherCloudAnimation", default: true)
    /// 允许水平拖动：按住收起态的灵动岛左右拖，位置按屏幕分别记住
    static let islandAllowHorizontalDrag = Key<Bool>("islandAllowHorizontalDrag", default: false)
    /// 空闲时隐藏：收起态没有内容（空刘海）时隐去岛体，悬停或来内容再出现
    static let islandHideWhenIdle = Key<Bool>("islandHideWhenIdle", default: false)
    /// 每块屏的水平拖动位置：键是屏幕标识（内建屏 `builtin`，外接屏 `display-厂商-型号-序列号`），值是相对屏幕中线的点数
    static let islandHorizontalOffsets = Key<[String: Double]>("islandHorizontalOffsets", default: [:])

    // MARK: 音乐与 Agent 同时进行（对标 NookX 主页 / 流光声域）

    /// 主岛优先：智能（需要处理或出错时 Agent 优先）/ 音乐 / Agent
    static let islandCompactCoexistPolicy = Key<IslandCompactCoexistPolicy>("islandCompactCoexistPolicy", default: .smart)
    /// 另一方显示为：分离小岛 / 封面徽标 / 隐藏
    static let islandCompactCoexistStyle = Key<IslandCompactCoexistStyle>("islandCompactCoexistStyle", default: .separateIsland)
    /// 分离小岛 / 音乐文字小岛出现在哪一侧
    static let islandCompactCoexistSide = Key<IslandCompactCoexistSide>("islandCompactCoexistSide", default: .leading)
    /// 点击分离小岛：打开详情 / 交换位置
    static let islandCompactCoexistTap = Key<IslandCompactCoexistTap>("islandCompactCoexistTap", default: .openDetail)
    /// 提醒停留：完成任务或切歌时占据主岛的时长（3 / 4 / 6 秒）
    static let islandCompactCoexistHold = Key<Double>("islandCompactCoexistHold", default: 4)
    /// 暂停音乐时让位：音乐暂停后主岛交给 Agent
    static let islandCompactCoexistPausedYields = Key<Bool>("islandCompactCoexistPausedYields", default: true)
    /// 暂停时隐藏音乐：音乐暂停后不在小岛或徽标里显示
    static let islandCompactCoexistHidePausedMusic = Key<Bool>("islandCompactCoexistHidePausedMusic", default: false)
    /// 切歌提醒：切歌时短暂显示新歌（停留秒数见「提醒停留」）
    static let islandCompactCoexistSongChangeAlert = Key<Bool>("islandCompactCoexistSongChangeAlert", default: true)
    /// 歌名与歌词位置：主岛两侧 / 主岛左侧 / 主岛右侧 / 左侧小岛 / 右侧小岛
    static let islandCompactMusicTextPlacement = Key<IslandCompactMusicTextPlacement>("islandCompactMusicTextPlacement", default: .mainSides)
    /// 收起态显示歌名（歌词由「显示歌词 + 收起时翅膀显示当前一句」管）
    static let islandCompactShowSongName = Key<Bool>("islandCompactShowSongName", default: false)
}

// MARK: - 音乐与 Agent 同时进行

enum IslandCompactCoexistPolicy: String, CaseIterable, Defaults.Serializable, Identifiable {
    case smart
    case music
    case agent

    var id: String { rawValue }

    var title: String {
        switch self {
        case .smart: return "智能"
        case .music: return "音乐"
        case .agent: return "Agent"
        }
    }
}

enum IslandCompactCoexistStyle: String, CaseIterable, Defaults.Serializable, Identifiable {
    case separateIsland
    case coverBadge
    case hidden

    var id: String { rawValue }

    var title: String {
        switch self {
        case .separateIsland: return "分离小岛"
        case .coverBadge: return "封面徽标"
        case .hidden: return "隐藏"
        }
    }
}

enum IslandCompactCoexistSide: String, CaseIterable, Defaults.Serializable, Identifiable {
    case leading
    case trailing

    var id: String { rawValue }

    var title: String {
        switch self {
        case .leading: return "左侧"
        case .trailing: return "右侧"
        }
    }
}

enum IslandCompactCoexistTap: String, CaseIterable, Defaults.Serializable, Identifiable {
    case openDetail
    case swap

    var id: String { rawValue }

    var title: String {
        switch self {
        case .openDetail: return "打开详情"
        case .swap: return "交换位置"
        }
    }
}

/// 主岛此刻归谁（音乐 / Agent）
enum IslandCompactOwner: String, Equatable {
    case music
    case agent

    var title: String {
        switch self {
        case .music: return "音乐"
        case .agent: return "Agent"
        }
    }
}

/// 歌名与歌词位置（对标 NookX 流光声域「歌名与歌词位置」）
enum IslandCompactMusicTextPlacement: String, CaseIterable, Defaults.Serializable, Identifiable {
    case mainSides
    case mainLeading
    case mainTrailing
    case leadingIsland
    case trailingIsland

    var id: String { rawValue }

    var title: String {
        switch self {
        case .mainSides: return "主岛两侧"
        case .mainLeading: return "主岛左侧"
        case .mainTrailing: return "主岛右侧"
        case .leadingIsland: return "左侧小岛"
        case .trailingIsland: return "右侧小岛"
        }
    }

    /// 文字落在主岛翅膀上的哪一侧（nil = 放在分离小岛，不走翅膀）
    var wingsSides: (leading: Bool, trailing: Bool)? {
        switch self {
        case .mainSides: return (true, true)
        case .mainLeading: return (true, false)
        case .mainTrailing: return (false, true)
        case .leadingIsland, .trailingIsland: return nil
        }
    }

    var smallIslandSide: IslandCompactCoexistSide? {
        switch self {
        case .leadingIsland: return .leading
        case .trailingIsland: return .trailing
        default: return nil
        }
    }
}

/// 提醒停留可选秒数（NookX：3 / 4 / 6 秒）
enum IslandCompactCoexistHold {
    static let options: [Double] = [3, 4, 6]
    static let range = 3.0...6.0

    static func clamp(_ value: Double) -> Double {
        min(max(value, range.lowerBound), range.upperBound)
    }

    static func title(_ value: Double) -> String {
        "\(Int(value.rounded())) 秒"
    }
}

/// 「谁占主岛」的纯规则（自测直接调）：两边都在时按优先级 / 暂停让位 / 提醒停留 / 交换位置算出归属
enum IslandCompactCoexistRules {
    struct Inputs: Equatable {
        var musicPresent: Bool
        var musicPlaying: Bool
        var agentActive: Bool
        var agentNeedsAttention: Bool
        var agentAlertActive: Bool
        var musicAlertActive: Bool
        var policy: IslandCompactCoexistPolicy
        var pausedYields: Bool
        var songChangeAlert: Bool
        var swapFlipped: Bool
    }

    struct Outputs: Equatable {
        var bothActive: Bool
        var owner: IslandCompactOwner?
        var secondary: IslandCompactOwner?
    }

    static func resolve(_ input: Inputs) -> Outputs {
        let agentPresent = input.agentActive || input.agentAlertActive
        guard input.musicPresent, agentPresent else {
            return Outputs(bothActive: false, owner: nil, secondary: nil)
        }
        var owner: IslandCompactOwner
        switch input.policy {
        case .music:
            owner = .music
        case .agent:
            owner = .agent
        case .smart:
            owner = (input.agentNeedsAttention || input.agentAlertActive) ? .agent : .music
        }
        // 音乐暂停时让位给 Agent（Agent 正在等审批时本来也该它占着）
        if input.pausedYields && !input.musicPlaying {
            owner = .agent
        }
        // 切歌提醒：Agent 占着主岛、且不是等处理 / 出错时，把主岛短暂让给新歌
        if owner == .agent, input.songChangeAlert, input.musicAlertActive, !input.agentNeedsAttention {
            owner = .music
        }
        // 完成任务 / 出错提醒：音乐占着主岛时，Agent 在停留期内把主岛接过去
        if owner == .music, input.agentAlertActive {
            owner = .agent
        }
        // 点击「交换位置」：在两个都活跃期间翻转归属
        if input.swapFlipped {
            owner = owner == .music ? .agent : .music
        }
        return Outputs(bothActive: true, owner: owner, secondary: owner == .music ? .agent : .music)
    }
}

/// 水平拖动：每块屏存一个相对屏幕中线的水平位移，窗口整体留在屏幕内
enum IslandHorizontalOffset {
    /// 屏幕标识：内建屏固定 `builtin`，外接屏按厂商-型号-序列号（和 NookX 的 `DynamicIslandScreenLayouts` 同口径）
    static func screenKey(_ screen: NSScreen) -> String {
        if screen.isBuiltInDisplay { return "builtin" }
        let displayID = (screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?.uint32Value ?? 0
        if displayID != 0 {
            let serial = CGDisplaySerialNumber(displayID)
            let vendor = CGDisplayVendorNumber(displayID)
            let model = CGDisplayModelNumber(displayID)
            if serial != 0 || vendor != 0 || model != 0 {
                return "display-\(vendor)-\(model)-\(serial)"
            }
            return "display-\(displayID)"
        }
        return "name-\(screen.localizedName)"
    }

    /// 这块屏记着的位移（还没按当前窗口宽钳过）
    static func storedOffset(for screen: NSScreen) -> CGFloat {
        CGFloat(Defaults[.islandHorizontalOffsets][screenKey(screen)] ?? 0)
    }

    static func maxAbsoluteOffset(screenWidth: CGFloat, windowWidth: CGFloat) -> CGFloat {
        max(0, (screenWidth - windowWidth) / 2)
    }

    static func clamp(_ offset: CGFloat, screenWidth: CGFloat, windowWidth: CGFloat) -> CGFloat {
        let limit = maxAbsoluteOffset(screenWidth: screenWidth, windowWidth: windowWidth)
        return min(max(offset, -limit), limit)
    }

    static func clampedOffset(for screen: NSScreen, windowWidth: CGFloat) -> CGFloat {
        clamp(storedOffset(for: screen), screenWidth: screen.frame.width, windowWidth: windowWidth)
    }

    static func setOffset(_ offset: CGFloat, for screen: NSScreen) {
        var offsets = Defaults[.islandHorizontalOffsets]
        let key = screenKey(screen)
        if abs(offset) < 0.5 {
            offsets.removeValue(forKey: key)
        } else {
            offsets[key] = Double(offset.rounded())
        }
        Defaults[.islandHorizontalOffsets] = offsets
    }

    static func clearAll() {
        Defaults[.islandHorizontalOffsets] = [:]
    }
}

/// 空闲时隐藏的判定（纯函数，自测直接调）
enum IslandIdleHide {
    static func shouldHide(
        enabled: Bool,
        closed: Bool,
        notchIdle: Bool,
        hovering: Bool,
        locked: Bool,
        hasWingContent: Bool,
        hasOverlay: Bool,
        pinnedLyrics: Bool,
        dropLobby: Bool
    ) -> Bool {
        enabled && closed && notchIdle && !hovering && !locked
            && !hasWingContent && !hasOverlay && !pinnedLyrics && !dropLobby
    }
}

/// 尺寸编辑器的取值范围与钳位
enum IslandSizeLimits {
    static let widthOffset = -180...240
    static let heightOffset = 0...160

    static func clampWidth(_ value: Int) -> Int {
        min(max(value, widthOffset.lowerBound), widthOffset.upperBound)
    }

    static func clampHeight(_ value: Int) -> Int {
        min(max(value, heightOffset.lowerBound), heightOffset.upperBound)
    }
}

/// 灵动岛「该操作哪块屏的视图模型」的统一入口。
///
/// 单屏模式：窗口挂在常驻的 `AppDelegate.vm` 上；
/// 开了「在所有显示器上显示」时：每块屏各自一套，藏在 `AppDelegate.viewModels[screen]`
///（此时 `AppDelegate.vm` 没有绑定任何窗口，调它的 `open` / `close` 不会有任何可见效果）。
/// iMac 自己按需展开 / 收起灵动岛的代码（审批自动展开、右键菜单新建计时、托盘切换）都走这里，
/// 不要再直接拿 `delegate.vm`。
@MainActor
enum IslandNotchAccess {
    /// 全部正在用的视图模型（多屏时每块屏一套；单屏时就是常驻的 `vm`）
    static func allViewModels() -> [DynamicIslandViewModel] {
        guard let delegate = NSApp.delegate as? AppDelegate else { return [] }
        if !delegate.viewModels.isEmpty {
            return Array(delegate.viewModels.values)
        }
        return [delegate.vm]
    }

    /// 指针所在那块屏的视图模型。多屏时按鼠标位置找，找不到退回主屏那套
    static func pointerViewModel() -> DynamicIslandViewModel? {
        guard let delegate = NSApp.delegate as? AppDelegate else { return nil }
        guard !delegate.viewModels.isEmpty else { return delegate.vm }
        let location = NSEvent.mouseLocation
        if let screen = NSScreen.screens.first(where: { $0.frame.contains(location) }),
           let viewModel = delegate.viewModels[screen] {
            return viewModel
        }
        return primaryViewModel()
    }

    /// 主屏那套视图模型（通知面板挂靠的那块屏同一个口径：`NSScreen.main`，找不到取第一套）
    static func primaryViewModel() -> DynamicIslandViewModel? {
        guard let delegate = NSApp.delegate as? AppDelegate else { return nil }
        guard !delegate.viewModels.isEmpty else { return delegate.vm }
        if let main = NSScreen.main, let viewModel = delegate.viewModels[main] {
            return viewModel
        }
        if let first = NSScreen.screens.first, let viewModel = delegate.viewModels[first] {
            return viewModel
        }
        return delegate.viewModels.values.first
    }
}

// MARK: - 显示策略（仅内建屏 / 仅主屏 / 所有屏幕）

/// 对标 NookX 主页「显示 › 灵动岛显示策略」三档。窗口层仍只认 `showOnAllDisplays`（多窗口开关）：
/// 「所有屏幕」= 多窗口（true）；「仅主屏」= 单窗口，按指定屏幕 / 跟随主屏；
/// 「仅内建屏」= 单窗口，无视指定屏幕，钉在内建屏上
enum IslandDisplayMode: String, CaseIterable, Identifiable {
    case builtInOnly
    case mainOnly
    case allScreens

    var id: String { rawValue }

    var title: String {
        switch self {
        case .builtInOnly: return "仅内建屏"
        case .mainOnly: return "仅主屏"
        case .allScreens: return "所有屏幕"
        }
    }

    static var current: IslandDisplayMode {
        if Defaults[.islandDisplayBuiltInOnly] { return .builtInOnly }
        return Defaults[.showOnAllDisplays] ? .allScreens : .mainOnly
    }

    static var builtInScreen: NSScreen? {
        NSScreen.screens.first(where: \.isBuiltInDisplay)
    }

    /// 切到某一档，返回要不要让窗口层重建多屏 / 单屏窗口（只有跨过「所有屏幕」边界才要）
    @discardableResult
    static func apply(_ mode: IslandDisplayMode) -> Bool {
        let old = current
        Defaults[.islandDisplayBuiltInOnly] = mode == .builtInOnly
        Defaults[.showOnAllDisplays] = mode == .allScreens
        return (old == .allScreens) != (mode == .allScreens)
    }

    /// 单窗口模式下窗口该落在哪块屏：仅内建屏强制内建屏（没有内建屏就照旧退回主屏）
    static func singleWindowPreferredScreen(_ preferred: NSScreen?) -> NSScreen? {
        if current == .builtInOnly, let builtIn = builtInScreen { return builtIn }
        return preferred
    }
}

// MARK: - 教学引导提示

/// 对标 NookX 主页「展开与动画 › 教学引导提示」三档
enum IslandTeachingHintMode: String, CaseIterable, Defaults.Serializable, Identifiable {
    case once
    case always
    case off

    var id: String { rawValue }

    var title: String {
        switch self {
        case .once: return "一次"
        case .always: return "持续"
        case .off: return "关闭"
        }
    }
}

/// 各块屏此刻是不是因为「空闲时隐藏」把岛体隐去了（岛视图报，教学提示据此不在看不见的岛下面出字）
@MainActor
final class IslandIdleVisibility: ObservableObject {
    static let shared = IslandIdleVisibility()

    @Published private(set) var hiddenScreens: Set<String> = []

    func setHidden(_ hidden: Bool, for screen: String) {
        if hidden {
            hiddenScreens.insert(screen)
        } else {
            hiddenScreens.remove(screen)
        }
    }

    func clear(_ screen: String) {
        hiddenScreens.remove(screen)
    }

    func isHidden(_ screen: String) -> Bool {
        hiddenScreens.contains(screen)
    }
}

/// 音乐与 Agent 同时进行：谁占主岛、另一方怎么显示、完成任务 / 切歌时的提醒停留
@MainActor
final class IslandCompactCoexistence: ObservableObject {
    static let shared = IslandCompactCoexistence()

    struct Snapshot {
        var bothActive = false
        var owner: IslandCompactOwner?
        var secondary: IslandCompactOwner?
        var style: IslandCompactCoexistStyle = .separateIsland
        var side: IslandCompactCoexistSide = .leading
        var tap: IslandCompactCoexistTap = .openDetail
        var secondaryVisible = false
        var musicPaused = false
        var musicTitle = ""
        var musicArtist = ""
        var agentTitle = ""
        var agentStatusText = ""
        var agentSymbolName = "cpu"
        var agentDetail = ""
        var agentTint: Color = .white
        var agentIsAlert = false
    }

    @Published private(set) var snapshot = Snapshot()

    private struct AgentAlert {
        let title: String
        let statusText: String
        let symbolName: String
        let detail: String
        let tint: Color
        let until: Date
    }

    private var cancellables = Set<AnyCancellable>()
    private var started = false
    private var lastSessionStatuses: [String: IslandAgentSessionStatus] = [:]
    private var lastSongTitle = ""
    private var agentAlert: AgentAlert?
    private var agentAlertTask: Task<Void, Never>?
    private var musicAlertUntil: Date?
    private var musicAlertTask: Task<Void, Never>?
    private var swapFlipped = false
    private var lastSignature = ""

    private init() {}

    func start() {
        guard !started else { return }
        started = true
        let music = MusicManager.shared
        let agent = IslandAgentBridge.shared
        lastSongTitle = music.songTitle
        lastSessionStatuses = Dictionary(uniqueKeysWithValues: agent.sessions.map { ($0.id, $0.status) })

        let defaultsPublishers: [AnyPublisher<Void, Never>] = [
            Defaults.publisher(.islandCompactCoexistPolicy, options: []).map { _ in () }.eraseToAnyPublisher(),
            Defaults.publisher(.islandCompactCoexistStyle, options: []).map { _ in () }.eraseToAnyPublisher(),
            Defaults.publisher(.islandCompactCoexistSide, options: []).map { _ in () }.eraseToAnyPublisher(),
            Defaults.publisher(.islandCompactCoexistTap, options: []).map { _ in () }.eraseToAnyPublisher(),
            Defaults.publisher(.islandCompactCoexistHold, options: []).map { _ in () }.eraseToAnyPublisher(),
            Defaults.publisher(.islandCompactCoexistPausedYields, options: []).map { _ in () }.eraseToAnyPublisher(),
            Defaults.publisher(.islandCompactCoexistHidePausedMusic, options: []).map { _ in () }.eraseToAnyPublisher(),
            Defaults.publisher(.islandCompactCoexistSongChangeAlert, options: []).map { _ in () }.eraseToAnyPublisher(),
        ]
        Publishers.MergeMany(defaultsPublishers)
            .receive(on: RunLoop.main)
            .sink { [weak self] _ in self?.recompute() }
            .store(in: &cancellables)

        Publishers.MergeMany([
            music.$isPlaying.map { _ in () }.eraseToAnyPublisher(),
            music.$isPlayerIdle.map { _ in () }.eraseToAnyPublisher(),
            music.$songTitle.map { _ in () }.eraseToAnyPublisher(),
            music.$artistName.map { _ in () }.eraseToAnyPublisher(),
            agent.$wing.map { _ in () }.eraseToAnyPublisher(),
        ])
        .receive(on: RunLoop.main)
        .sink { [weak self] _ in self?.recompute() }
        .store(in: &cancellables)

        // 切歌：歌名一变（而且在播）记一段提醒停留，让新歌能短暂占主岛
        music.$songTitle
            .receive(on: RunLoop.main)
            .sink { [weak self] newTitle in
                guard let self else { return }
                let old = self.lastSongTitle
                self.lastSongTitle = newTitle
                let trimmed = newTitle.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !trimmed.isEmpty, trimmed != old, music.isPlaying,
                      Defaults[.islandCompactCoexistSongChangeAlert] else { return }
                let hold = IslandCompactCoexistHold.clamp(Defaults[.islandCompactCoexistHold])
                self.musicAlertUntil = Date().addingTimeInterval(hold)
                self.musicAlertTask?.cancel()
                self.musicAlertTask = Task { @MainActor [weak self] in
                    try? await Task.sleep(for: .seconds(hold))
                    guard !Task.isCancelled, let self else { return }
                    self.musicAlertUntil = nil
                    self.recompute()
                }
                self.recompute()
            }
            .store(in: &cancellables)

        // Agent 完成任务 / 出错：记一段提醒停留，主岛可以短暂让给 Agent，之后交还
        agent.$sessions
            .receive(on: RunLoop.main)
            .sink { [weak self] sessions in
                guard let self else { return }
                var next: [String: IslandAgentSessionStatus] = [:]
                for session in sessions {
                    next[session.id] = session.status
                    if let old = self.lastSessionStatuses[session.id], old != session.status,
                       session.status == .completed || session.status == .failed {
                        self.noteAgentAlert(session)
                    }
                }
                self.lastSessionStatuses = next
                self.recompute()
            }
            .store(in: &cancellables)

        recompute()
    }

    func stop() {
        started = false
        cancellables.removeAll()
        agentAlertTask?.cancel()
        agentAlertTask = nil
        musicAlertTask?.cancel()
        musicAlertTask = nil
        agentAlert = nil
        musicAlertUntil = nil
        swapFlipped = false
        lastSignature = ""
    }

    /// 点击「分离小岛」且设为交换位置时调用：在两个都活跃期间翻转主岛归属
    func swapOwners() {
        guard snapshot.bothActive else { return }
        swapFlipped.toggle()
        recompute()
    }

    private func noteAgentAlert(_ session: IslandAgentSession) {
        let hold = IslandCompactCoexistHold.clamp(Defaults[.islandCompactCoexistHold])
        let success = session.status == .completed
        let alert = AgentAlert(
            title: session.title.isEmpty ? session.agent.title : session.title,
            statusText: success ? "已完成" : "出错",
            symbolName: success ? "checkmark.circle.fill" : "exclamationmark.triangle.fill",
            detail: session.detail,
            tint: success ? Color(red: 0.36, green: 0.82, blue: 0.52) : Color(red: 1.0, green: 0.56, blue: 0.46),
            until: Date().addingTimeInterval(hold)
        )
        agentAlert = alert
        agentAlertTask?.cancel()
        agentAlertTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .seconds(hold))
            guard !Task.isCancelled, let self else { return }
            if self.agentAlert?.until == alert.until {
                self.agentAlert = nil
            }
            self.recompute()
        }
    }

    private func recompute() {
        guard started else { return }
        let music = MusicManager.shared
        let wing = IslandAgentBridge.shared.wing
        let now = Date()
        let trimmedTitle = music.songTitle.trimmingCharacters(in: .whitespacesAndNewlines)
        let trimmedArtist = music.artistName.trimmingCharacters(in: .whitespacesAndNewlines)
        let musicPresent = music.isPlaying
            || (!music.isPlayerIdle && (!trimmedTitle.isEmpty || !trimmedArtist.isEmpty))
        if !musicPresent { musicAlertUntil = nil }
        let activeAgentAlert = agentAlert.flatMap { $0.until > now ? $0 : nil }
        if activeAgentAlert == nil, agentAlert != nil { agentAlert = nil }
        let musicAlertActive = (musicAlertUntil ?? .distantPast) > now
        let style = Defaults[.islandCompactCoexistStyle]
        let side = Defaults[.islandCompactCoexistSide]
        let tap = Defaults[.islandCompactCoexistTap]
        let hidePausedMusic = Defaults[.islandCompactCoexistHidePausedMusic]
        let output = IslandCompactCoexistRules.resolve(IslandCompactCoexistRules.Inputs(
            musicPresent: musicPresent,
            musicPlaying: music.isPlaying,
            agentActive: wing != nil,
            agentNeedsAttention: wing?.status == .needsApproval,
            agentAlertActive: activeAgentAlert != nil,
            musicAlertActive: musicAlertActive,
            policy: Defaults[.islandCompactCoexistPolicy],
            pausedYields: Defaults[.islandCompactCoexistPausedYields],
            songChangeAlert: Defaults[.islandCompactCoexistSongChangeAlert],
            swapFlipped: swapFlipped
        ))
        if !output.bothActive { swapFlipped = false }
        var next = Snapshot()
        next.bothActive = output.bothActive
        next.owner = output.owner
        next.secondary = output.secondary
        next.style = style
        next.side = side
        next.tap = tap
        next.musicPaused = !music.isPlaying
        next.musicTitle = trimmedTitle
        next.musicArtist = trimmedArtist
        next.secondaryVisible = output.bothActive && output.secondary != nil && style != .hidden
            && !(output.secondary == .music && !music.isPlaying && hidePausedMusic)
        if let wing {
            next.agentTitle = wing.title
            next.agentStatusText = wing.trailingText
            next.agentSymbolName = wing.symbolName
            next.agentDetail = wing.detail
            next.agentTint = wing.tint
            next.agentIsAlert = false
        } else if let alert = activeAgentAlert {
            next.agentTitle = alert.title
            next.agentStatusText = alert.statusText
            next.agentSymbolName = alert.symbolName
            next.agentDetail = alert.detail
            next.agentTint = alert.tint
            next.agentIsAlert = true
        }
        let signature = [
            "both=\(next.bothActive)", "owner=\(next.owner?.rawValue ?? "-")",
            "secondary=\(next.secondary?.rawValue ?? "-")", "style=\(style.rawValue)",
            "side=\(side.rawValue)", "tap=\(tap.rawValue)", "visible=\(next.secondaryVisible)",
            "paused=\(next.musicPaused)", "music=\(next.musicTitle)|\(next.musicArtist)",
            "agent=\(next.agentTitle)|\(next.agentStatusText)|\(next.agentSymbolName)|\(next.agentIsAlert)",
        ].joined(separator: "\u{1F}")
        guard signature != lastSignature else { return }
        lastSignature = signature
        snapshot = next
    }
}

/// 收起态音乐文字（歌名 / 当前一句歌词）此刻有什么、该放哪儿
struct IslandCompactMusicTextState {
    var placement: IslandCompactMusicTextPlacement = .mainSides
    var songTitle: String?
    var lyric: String?
    var artist: String = ""

    var isEmpty: Bool { songTitle == nil && lyric == nil }

    /// 拼在主岛单侧翅膀里的一行（主岛左侧 / 主岛右侧用）
    var combinedLine: String? {
        let parts = [songTitle, lyric].compactMap { $0 }
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }

    /// 小岛里显示的一行
    var sideIslandLine: String? {
        combinedLine
    }
}

/// 音乐文字内容的统一来源（`IslandWings` 与分离小岛 / 徽标覆盖层共用）
@MainActor
enum IslandCompactMusicText {
    static func current(debugLyric: String? = nil, debugLyricsEnabled: Bool? = nil) -> IslandCompactMusicTextState {
        let music = MusicManager.shared
        var state = IslandCompactMusicTextState(placement: Defaults[.islandCompactMusicTextPlacement])
        state.artist = music.artistName

        if Defaults[.islandCompactShowSongName] {
            let title = music.songTitle.trimmingCharacters(in: .whitespacesAndNewlines)
            if !title.isEmpty, music.isPlaying || !music.isPlayerIdle {
                state.songTitle = title
            }
        }

        if let debugLyric {
            let trimmed = debugLyric.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmed.isEmpty { state.lyric = trimmed }
        } else {
            let lyricsEnabled = debugLyricsEnabled ?? Defaults[.islandWingLyrics]
            if lyricsEnabled, Defaults[.enableLyrics],
               music.isPlaying, !music.isPlayerIdle, music.lyricsAvailability == .timed {
                let text = music.currentLyrics.trimmingCharacters(in: .whitespacesAndNewlines)
                if LyricTextSemantics.isLyric(text) { state.lyric = text }
            }
        }
        return state
    }
}

/// 两条功能提示：收起时教怎么展开、展开时教小锁
enum IslandTeachingTip: String, Hashable {
    case expand
    case lock

    var text: String {
        switch self {
        case .expand: return "点一下刘海，展开灵动岛"
        case .lock: return "点小锁，保持展开"
        }
    }
}

/// 「灵动岛下方的功能提示」的调度：收起一段时间教展开；展开后教小锁。
/// 一次 = 每类只在头一回（或用户还没会之前）出现一次；持续 = 每次场景出现都提示，带冷却不刷屏；关闭 = 不出。
@MainActor
final class IslandTeachingTips: ObservableObject {
    static let shared = IslandTeachingTips()

    @Published private(set) var tip: IslandTeachingTip?

    private var showTask: Task<Void, Never>?
    private var hideTask: Task<Void, Never>?
    private var lastShown: [IslandTeachingTip: Date] = [:]
    private var isOpen = false
    private var cancellables = Set<AnyCancellable>()

    private static let expandDelay: Duration = .milliseconds(1400)
    private static let lockDelay: Duration = .milliseconds(650)
    private static let expandVisible: Duration = .seconds(6)
    private static let lockVisible: Duration = .seconds(4.5)
    /// 持续模式下同一类提示的最短间隔，岛快速开合时不至于一直闪
    static let cooldown: TimeInterval = 30

    private init() {
        Defaults.publisher(.islandTeachingHintMode, options: [])
            .sink { [weak self] _ in self?.modeChanged() }
            .store(in: &cancellables)
        Defaults.publisher(.islandKeepExpanded, options: [])
            .sink { [weak self] change in
                guard change.newValue else { return }
                self?.markSeen(.lock)
                if self?.tip == .lock { self?.hide() }
            }
            .store(in: &cancellables)
    }

    func islandStateChanged(open: Bool) {
        isOpen = open
        showTask?.cancel()
        showTask = nil
        if tip != nil { hide() }
        if open {
            // 用户已经会展开了：一次模式下不必再教（提示关着时不记，回头打开还能看到）
            if Defaults[.islandTeachingHintMode] != .off {
                markSeen(.expand)
            }
            guard shouldShow(.lock) else { return }
            showTask = Task { [weak self] in
                try? await Task.sleep(for: Self.lockDelay)
                guard !Task.isCancelled, let self, self.isOpen else { return }
                self.show(.lock, duration: Self.lockVisible)
            }
        } else {
            guard shouldShow(.expand) else { return }
            showTask = Task { [weak self] in
                try? await Task.sleep(for: Self.expandDelay)
                guard !Task.isCancelled, let self, !self.isOpen else { return }
                self.show(.expand, duration: Self.expandVisible)
            }
        }
    }

    private func shouldShow(_ kind: IslandTeachingTip) -> Bool {
        Self.shouldShow(
            kind,
            mode: Defaults[.islandTeachingHintMode],
            seen: Defaults[.islandTeachingHintsSeen],
            lastShown: lastShown[kind],
            now: Date(),
            minimalistic: Defaults[.enableMinimalisticUI],
            showsLockButton: Defaults[.islandShowsLockButton],
            keepExpanded: Defaults[.islandKeepExpanded]
        )
    }

    /// 纯规则：这一刻该不该出某一类提示（自测直接调它，不碰真实偏好）
    nonisolated static func shouldShow(
        _ kind: IslandTeachingTip,
        mode: IslandTeachingHintMode,
        seen: [String],
        lastShown: Date?,
        now: Date,
        minimalistic: Bool,
        showsLockButton: Bool,
        keepExpanded: Bool
    ) -> Bool {
        guard mode != .off else { return false }
        if kind == .lock {
            guard !minimalistic, showsLockButton, !keepExpanded else { return false }
        }
        if mode == .once, seen.contains(kind.rawValue) { return false }
        if mode == .always, let lastShown, now.timeIntervalSince(lastShown) < cooldown { return false }
        return true
    }

    private func show(_ kind: IslandTeachingTip, duration: Duration) {
        hideTask?.cancel()
        withAnimation(.smooth(duration: 0.25)) { tip = kind }
        lastShown[kind] = Date()
        markSeen(kind)
        hideTask = Task { [weak self] in
            try? await Task.sleep(for: duration)
            guard !Task.isCancelled, let self, self.tip == kind else { return }
            self.hide()
        }
    }

    private func hide() {
        hideTask?.cancel()
        hideTask = nil
        withAnimation(.smooth(duration: 0.2)) { tip = nil }
    }

    private func markSeen(_ kind: IslandTeachingTip) {
        var seen = Defaults[.islandTeachingHintsSeen]
        guard !seen.contains(kind.rawValue) else { return }
        seen.append(kind.rawValue)
        Defaults[.islandTeachingHintsSeen] = seen
    }

    private func modeChanged() {
        showTask?.cancel()
        showTask = nil
        if Defaults[.islandTeachingHintMode] == .off {
            hide()
            return
        }
        islandStateChanged(open: isOpen)
    }
}

/// 挂在根内容视图上的那行小字：收起时在刘海下方，展开时在面板最底下那溜阴影留白里
struct IslandTeachingTipOverlay: View {
    @EnvironmentObject private var vm: DynamicIslandViewModel
    @ObservedObject private var tips = IslandTeachingTips.shared
    @ObservedObject private var coordinator = DynamicIslandViewCoordinator.shared
    @ObservedObject private var idleVisibility = IslandIdleVisibility.shared

    var body: some View {
        GeometryReader { proxy in
            if let tip = tips.tip, isShowing(tip) {
                Text(tip.text)
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(.white.opacity(0.86))
                    .shadow(color: .black.opacity(0.55), radius: 2, y: 0.5)
                    .lineLimit(1)
                    .fixedSize()
                    .position(x: proxy.size.width / 2, y: y(for: tip, in: proxy.size))
                    .transition(.opacity.combined(with: .offset(y: -2)))
            }
        }
        .allowsHitTesting(false)
        .onChange(of: vm.notchState, initial: true) { _, state in
            IslandTeachingTips.shared.islandStateChanged(open: state == .open)
        }
    }

    /// 多屏时每块屏各挂一份：展开的提示只跟着这张展开的面板，收起的提示只跟在收起的刘海上；
    /// 空闲时隐藏的岛下面不出字
    private func isShowing(_ tip: IslandTeachingTip) -> Bool {
        switch tip {
        case .expand:
            let screen = vm.screen ?? coordinator.selectedScreen
            return vm.notchState == .closed && !idleVisibility.isHidden(screen)
        case .lock: return vm.notchState == .open
        }
    }

    private func y(for tip: IslandTeachingTip, in size: CGSize) -> CGFloat {
        if vm.notchState == .open {
            // 展开态窗口最底下是 18pt 阴影留白：贴着底边居中，正好落在面板下方
            return size.height - 9
        }
        let islandTop = shouldUseDynamicIslandMode(for: vm.screen) ? dynamicIslandTopOffset : 0
        return islandTop + vm.effectiveClosedNotchHeight + 11
    }
}

// MARK: - 前台应用联动的右侧信息

/// 对标 NookX 主页「实时交互 › 联动显示信息（右侧）」
enum IslandFrontAppInfoKind: String, CaseIterable, Defaults.Serializable, Identifiable {
    case appName
    case memory

    var id: String { rawValue }

    var title: String {
        switch self {
        case .appName: return "应用名"
        case .memory: return "占用内存"
        }
    }
}

/// 联动信息的「常驻时间」范围：0～3 秒（NookX 滑杆默认 1.0s）
enum IslandFrontAppInfoLimits {
    static let duration = 0.0...3.0

    static func clampDuration(_ value: Double) -> Double {
        min(max(value, duration.lowerBound), duration.upperBound)
    }
}

// MARK: - 收起态翅膀的内容留白

/// 翅膀左右内边距的算式：`islandWidthSlack` 是两侧合计的留白，每侧分一半；
/// 被菜单 / 窗口挤窄时先把留白减掉，内容还放不下才裁字
enum IslandWingPadding {
    /// 每侧的基础留白（0…40）
    static func base(slack: Double) -> CGFloat {
        min(max(CGFloat(slack), 0), 80) / 2
    }

    static func effective(base: CGFloat, naturalWidth: CGFloat, cap: CGFloat?) -> CGFloat {
        guard let cap, naturalWidth > 0, cap < naturalWidth else { return base }
        let contentWidth = max(0, naturalWidth - base * 2)
        return max(0, min(base, (cap - contentWidth) / 2))
    }
}

// MARK: - 主页细分设置自测

/// `notch.home name=selftest`：只跑纯规则（不改真实偏好），结果写 /tmp/imac_debug_home_selftest.txt
enum IslandHomeSettingsSelfTest {
    static func run() -> [String] {
        var failures: [String] = []
        func expect(_ condition: Bool, _ message: String) {
            if !condition { failures.append(message) }
        }

        // 显示策略三档
        expect(IslandDisplayMode.allCases.map(\.title) == ["仅内建屏", "仅主屏", "所有屏幕"], "显示策略三档标题不对")
        expect(IslandDisplayMode(rawValue: "builtInOnly") == .builtInOnly, "显示策略 rawValue 回读失败")

        // 教学引导提示
        expect(IslandTeachingHintMode.allCases.map(\.title) == ["一次", "持续", "关闭"], "教学引导提示三档标题不对")
        let now = Date()
        expect(
            !IslandTeachingTips.shouldShow(
                .expand, mode: .off, seen: [], lastShown: nil, now: now,
                minimalistic: false, showsLockButton: true, keepExpanded: false
            ),
            "关闭时不应出提示"
        )
        expect(
            !IslandTeachingTips.shouldShow(
                .expand, mode: .once, seen: ["expand"], lastShown: nil, now: now,
                minimalistic: false, showsLockButton: true, keepExpanded: false
            ),
            "一次模式下看过的提示不应再出"
        )
        expect(
            IslandTeachingTips.shouldShow(
                .expand, mode: .once, seen: ["lock"], lastShown: nil, now: now,
                minimalistic: false, showsLockButton: true, keepExpanded: false
            ),
            "一次模式下没看过的提示应出"
        )
        expect(
            !IslandTeachingTips.shouldShow(
                .expand, mode: .always, seen: [], lastShown: now.addingTimeInterval(-10), now: now,
                minimalistic: false, showsLockButton: true, keepExpanded: false
            ),
            "持续模式冷却中不应出提示"
        )
        expect(
            IslandTeachingTips.shouldShow(
                .expand, mode: .always, seen: [], lastShown: now.addingTimeInterval(-40), now: now,
                minimalistic: false, showsLockButton: true, keepExpanded: false
            ),
            "持续模式冷却过了应出提示"
        )
        expect(
            !IslandTeachingTips.shouldShow(
                .lock, mode: .always, seen: [], lastShown: nil, now: now,
                minimalistic: false, showsLockButton: true, keepExpanded: true
            ),
            "已保持展开时不应出小锁提示"
        )
        expect(
            !IslandTeachingTips.shouldShow(
                .lock, mode: .always, seen: [], lastShown: nil, now: now,
                minimalistic: false, showsLockButton: false, keepExpanded: false
            ),
            "小锁按钮关着时不应出小锁提示"
        )
        expect(
            !IslandTeachingTips.shouldShow(
                .lock, mode: .always, seen: [], lastShown: nil, now: now,
                minimalistic: true, showsLockButton: true, keepExpanded: false
            ),
            "极简界面不应出小锁提示"
        )

        // 联动显示信息
        expect(IslandFrontAppInfoKind.allCases.map(\.title) == ["应用名", "占用内存"], "联动显示信息标题不对")
        expect(IslandFrontAppInfoLimits.clampDuration(-1) == 0, "常驻时间负数未钳到 0")
        expect(IslandFrontAppInfoLimits.clampDuration(1.0) == 1.0, "常驻时间 1.0 不应被改")
        expect(IslandFrontAppInfoLimits.clampDuration(99) == 3.0, "常驻时间超上限未钳到 3")

        // 内容留白
        expect(IslandWingPadding.base(slack: 20) == 10, "留白 20 应每侧 10")
        expect(IslandWingPadding.base(slack: -5) == 0, "留白负数应钳到 0")
        expect(IslandWingPadding.base(slack: 500) == 40, "留白上限应钳到每侧 40")
        expect(IslandWingPadding.effective(base: 10, naturalWidth: 100, cap: nil) == 10, "不限宽时应保留下全留白")
        expect(IslandWingPadding.effective(base: 10, naturalWidth: 100, cap: 120) == 10, "有余量时应保留下全留白")
        expect(IslandWingPadding.effective(base: 10, naturalWidth: 100, cap: 90) == 5, "挤窄 10 应先减一半留白")
        expect(IslandWingPadding.effective(base: 10, naturalWidth: 100, cap: 80) == 0, "挤到内容宽应把留白减完")
        expect(IslandWingPadding.effective(base: 10, naturalWidth: 100, cap: 60) == 0, "比内容还窄时留白为 0（交给裁字）")

        // 水平拖动：钳位
        expect(IslandHorizontalOffset.clamp(0, screenWidth: 1512, windowWidth: 640) == 0, "水平位移 0 应原样")
        expect(IslandHorizontalOffset.clamp(500, screenWidth: 1512, windowWidth: 640) == 436, "水平位移超右界应钳到 (屏宽-窗宽)/2")
        expect(IslandHorizontalOffset.clamp(-500, screenWidth: 1512, windowWidth: 640) == -436, "水平位移超左界应钳到 -(屏宽-窗宽)/2")
        expect(IslandHorizontalOffset.clamp(120, screenWidth: 1512, windowWidth: 640) == 120, "界内位移不应改")
        expect(IslandHorizontalOffset.clamp(120, screenWidth: 500, windowWidth: 640) == 0, "窗口比屏幕宽时位移钳到 0")

        // 空闲时隐藏：开启 / 收起 / 空刘海 / 不悬停 / 无翅膀无浮层才隐藏
        expect(IslandIdleHide.shouldHide(
            enabled: true, closed: true, notchIdle: true, hovering: false, locked: false,
            hasWingContent: false, hasOverlay: false, pinnedLyrics: false, dropLobby: false
        ), "空闲且无内容时应隐藏")
        expect(!IslandIdleHide.shouldHide(
            enabled: false, closed: true, notchIdle: true, hovering: false, locked: false,
            hasWingContent: false, hasOverlay: false, pinnedLyrics: false, dropLobby: false
        ), "开关关着不应隐藏")
        expect(!IslandIdleHide.shouldHide(
            enabled: true, closed: true, notchIdle: true, hovering: true, locked: false,
            hasWingContent: false, hasOverlay: false, pinnedLyrics: false, dropLobby: false
        ), "悬停时应显示")
        expect(!IslandIdleHide.shouldHide(
            enabled: true, closed: true, notchIdle: true, hovering: false, locked: false,
            hasWingContent: true, hasOverlay: false, pinnedLyrics: false, dropLobby: false
        ), "有翅膀内容时不应隐藏")
        expect(!IslandIdleHide.shouldHide(
            enabled: true, closed: true, notchIdle: false, hovering: false, locked: false,
            hasWingContent: false, hasOverlay: false, pinnedLyrics: false, dropLobby: false
        ), "有实时活动时不应隐藏")
        expect(!IslandIdleHide.shouldHide(
            enabled: true, closed: false, notchIdle: true, hovering: false, locked: false,
            hasWingContent: false, hasOverlay: false, pinnedLyrics: false, dropLobby: false
        ), "展开态不应隐藏")

        // 音乐与 Agent 同时进行
        expect(IslandCompactCoexistPolicy.allCases.map(\.title) == ["智能", "音乐", "Agent"], "主岛优先标题不对")
        expect(IslandCompactCoexistStyle.allCases.map(\.title) == ["分离小岛", "封面徽标", "隐藏"], "另一方显示标题不对")
        expect(IslandCompactCoexistSide.allCases.map(\.title) == ["左侧", "右侧"], "小岛位置标题不对")
        expect(IslandCompactCoexistTap.allCases.map(\.title) == ["打开详情", "交换位置"], "点击分离小岛标题不对")
        expect(IslandCompactCoexistHold.options == [3, 4, 6], "提醒停留选项不对")
        expect(IslandCompactCoexistHold.clamp(1) == 3 && IslandCompactCoexistHold.clamp(9) == 6 && IslandCompactCoexistHold.clamp(4) == 4, "提醒停留钳位不对")
        expect(IslandCompactMusicTextPlacement.allCases.map(\.title) == ["主岛两侧", "主岛左侧", "主岛右侧", "左侧小岛", "右侧小岛"], "歌名与歌词位置选项不对")
        expect(IslandCompactMusicTextPlacement.mainSides.wingsSides?.leading == true && IslandCompactMusicTextPlacement.mainSides.wingsSides?.trailing == true, "主岛两侧映射不对")
        expect(IslandCompactMusicTextPlacement.mainLeading.wingsSides?.leading == true && IslandCompactMusicTextPlacement.mainLeading.wingsSides?.trailing == false, "主岛左侧映射不对")
        expect(IslandCompactMusicTextPlacement.mainTrailing.wingsSides?.leading == false && IslandCompactMusicTextPlacement.mainTrailing.wingsSides?.trailing == true, "主岛右侧映射不对")
        expect(IslandCompactMusicTextPlacement.leadingIsland.wingsSides == nil && IslandCompactMusicTextPlacement.leadingIsland.smallIslandSide == .leading, "左侧小岛映射不对")
        expect(IslandCompactMusicTextPlacement.trailingIsland.wingsSides == nil && IslandCompactMusicTextPlacement.trailingIsland.smallIslandSide == .trailing, "右侧小岛映射不对")
        func rules(
            musicPresent: Bool = true, musicPlaying: Bool = true,
            agentActive: Bool = true, agentNeedsAttention: Bool = false, agentAlertActive: Bool = false,
            musicAlertActive: Bool = false, policy: IslandCompactCoexistPolicy = .smart,
            pausedYields: Bool = true, songChangeAlert: Bool = true, swapFlipped: Bool = false
        ) -> IslandCompactCoexistRules.Outputs {
            IslandCompactCoexistRules.resolve(.init(
                musicPresent: musicPresent, musicPlaying: musicPlaying, agentActive: agentActive,
                agentNeedsAttention: agentNeedsAttention, agentAlertActive: agentAlertActive,
                musicAlertActive: musicAlertActive, policy: policy, pausedYields: pausedYields,
                songChangeAlert: songChangeAlert, swapFlipped: swapFlipped
            ))
        }
        expect(rules().owner == .music && rules().secondary == .agent, "智能：普通同时进行应音乐占主岛")
        expect(rules(agentNeedsAttention: true).owner == .agent, "智能：Agent 待审批应 Agent 优先")
        expect(rules(agentAlertActive: true).owner == .agent, "智能：Agent 完成提醒期应 Agent 优先")
        expect(rules(policy: .agent).owner == .agent && rules(policy: .agent).secondary == .music, "固定 Agent 优先")
        expect(rules(musicPlaying: false, policy: .music, pausedYields: false).owner == .music, "固定音乐且关掉让位仍应音乐")
        expect(rules(musicPlaying: false).owner == .agent, "暂停音乐时让位应交给 Agent")
        expect(rules(musicAlertActive: true, policy: .agent).owner == .music, "切歌提醒应短暂把主岛给音乐")
        expect(rules(musicAlertActive: true, policy: .agent, songChangeAlert: false).owner == .agent, "关掉切歌提醒不应让位")
        expect(rules(agentNeedsAttention: true, musicAlertActive: true, policy: .agent).owner == .agent, "待审批时不被切歌抢主岛")
        expect(rules(swapFlipped: true).owner == .agent, "交换位置应翻转主岛归属")
        expect(!rules(musicPresent: false).bothActive, "只有音乐时不算同时进行")
        expect(!rules(agentActive: false).bothActive, "只有 Agent 时不算同时进行")

        return failures
    }
}

// MARK: - 灵动岛吉祥物（散步 / 吊绳）

extension Defaults.Keys {
    /// 吉祥物散步：展开后像素角色沿岛内底边走走停停（主页；Agent / 智能协作页除外）
    static let islandMascotStrollEnabled = Key<Bool>("islandMascotStrollEnabled", default: false)
    /// 散步角色（IslandMascotCharacter 的 rawValue）
    static let islandMascotStrollCharacter = Key<String>("islandMascotStrollCharacter", default: IslandMascotCharacter.dango.rawValue)
    /// 吊绳吉祥物：收起时像素角色顺绳垂到岛下；关掉就留在岛内（不垂绳）
    static let islandMascotRopeEnabled = Key<Bool>("islandMascotRopeEnabled", default: false)
    /// 吊绳出场角色
    static let islandMascotRopeCharacter = Key<String>("islandMascotRopeCharacter", default: IslandMascotCharacter.dango.rawValue)
    /// 吊绳出现频率
    static let islandMascotRopeFrequency = Key<IslandMascotRopeFrequency>("islandMascotRopeFrequency", default: .normal)
    /// 吉祥物动画速度 0…1（0 = 散步静止、吊绳不出现）
    static let islandMascotAnimationSpeed = Key<Double>("islandMascotAnimationSpeed", default: 1.0)
}

/// 吊绳吉祥物的出现频率
enum IslandMascotRopeFrequency: String, CaseIterable, Defaults.Serializable, Identifiable {
    case occasional
    case normal
    case frequent

    var id: String { rawValue }

    var title: String {
        switch self {
        case .occasional: return "偶尔"
        case .normal: return "有时"
        case .frequent: return "经常"
        }
    }

    /// 两次出场之间等多久（秒）
    var interval: ClosedRange<TimeInterval> {
        switch self {
        case .occasional: return 45...85
        case .normal: return 22...48
        case .frequent: return 9...22
        }
    }

    /// 垂在下面停多久（秒）
    var hang: ClosedRange<TimeInterval> {
        switch self {
        case .occasional: return 2.8...4.4
        case .normal: return 3.0...4.8
        case .frequent: return 3.4...5.4
        }
    }
}

/// 吉祥物角色：原创像素小角色（不照搬 NookX 的美术）
enum IslandMascotCharacter: String, CaseIterable, Identifiable {
    case dango
    case cat
    case shiba
    case penguin
    case dino
    case ghost

    static let gridWidth = 9
    static let gridHeight = 9

    var id: String { rawValue }

    var title: String {
        switch self {
        case .dango: return "团子"
        case .cat: return "小猫"
        case .shiba: return "柴犬"
        case .penguin: return "企鹅"
        case .dino: return "小恐龙"
        case .ghost: return "小幽灵"
        }
    }

    /// 偏好里的 rawValue 对应的角色（空 / 不认识都落到团子）
    static func named(_ raw: String) -> IslandMascotCharacter {
        IslandMascotCharacter(rawValue: raw) ?? .dango
    }

    /// 像素画：9×9，每行 9 个字符。`o` 描边 / `b` 主色 / `l` 亮色 / `p` 腮红 /
    /// `e` 眼睛 / `w` 白 / `s` 点缀 / `.` 透明
    var pixels: [String] {
        switch self {
        case .dango:
            return [
                "..ooooo..",
                ".obbbbbo.",
                "oblllllbo",
                "obebbbebo",
                "obpblbpbo",
                "obblllbbo",
                "obbbbbbbo",
                ".obbbbbo.",
                "..ooooo..",
            ]
        case .cat:
            return [
                "ob.....bo",
                "obb...bbo",
                ".obbbbbo.",
                "oblllllbo",
                "obebbbebo",
                "obpbbbpbo",
                "obbbbbbbo",
                ".obbbbbo.",
                "..oo.oo..",
            ]
        case .shiba:
            return [
                "ob.....bo",
                "obb...bbo",
                ".obbbbbo.",
                "oblllllbo",
                "obebbbebo",
                "owwbbbwwo",
                "obbwwwbbo",
                ".obbbbbo.",
                "..oo.oo..",
            ]
        case .penguin:
            return [
                "..ooooo..",
                ".obbbbbo.",
                "obbbbbbbo",
                "obebbbebo",
                "obpbsbpbo",
                "obblllbbo",
                "obblllbbo",
                ".oblllbo.",
                "..ooooo..",
            ]
        case .dino:
            return [
                "..ooooo..",
                ".obbbbbo.",
                "oblllllbo",
                "obebbbebo",
                "obpblbpbo",
                "obblllbbo",
                "obbbbbbbo",
                ".obbbbbo.",
                "..oo.oo..",
            ]
        case .ghost:
            return [
                "..ooooo..",
                ".obbbbbo.",
                "obbbbbbbo",
                "obebbbebo",
                "obpbbbpbo",
                "obbbbbbbo",
                "obbbbbbbo",
                "obobobobo",
                ".o.o.o.o.",
            ]
        }
    }

    var palette: (outline: Color, body: Color, light: Color, cheek: Color, eye: Color, white: Color, accent: Color) {
        switch self {
        case .dango:
            return (Color(islandHex: 0x3F3338), Color(islandHex: 0xFAECD3), Color(islandHex: 0xFFFBF2),
                    Color(islandHex: 0xFF9AA8), Color(islandHex: 0x2C2226), Color(islandHex: 0xFFFFFF), Color(islandHex: 0xF4C97A))
        case .cat:
            return (Color(islandHex: 0x3A2A22), Color(islandHex: 0xEFA457), Color(islandHex: 0xF8CD92),
                    Color(islandHex: 0xFF8F9C), Color(islandHex: 0x2B1E19), Color(islandHex: 0xFFF6EA), Color(islandHex: 0xF6B56B))
        case .shiba:
            return (Color(islandHex: 0x3A2A22), Color(islandHex: 0xD8965A), Color(islandHex: 0xF3DCB8),
                    Color(islandHex: 0xF28F8B), Color(islandHex: 0x2B1D16), Color(islandHex: 0xFFF8EC), Color(islandHex: 0xC8783B))
        case .penguin:
            return (Color(islandHex: 0x111A24), Color(islandHex: 0x2C3B4E), Color(islandHex: 0xDCE8F2),
                    Color(islandHex: 0xFF9AA8), Color(islandHex: 0xF4FAFF), Color(islandHex: 0xF4FAFF), Color(islandHex: 0xFFB454))
        case .dino:
            return (Color(islandHex: 0x1F3528), Color(islandHex: 0x7CCB74), Color(islandHex: 0xC7F0B4),
                    Color(islandHex: 0xFF9AA8), Color(islandHex: 0x1B2A20), Color(islandHex: 0xFFFFFF), Color(islandHex: 0xF6D365))
        case .ghost:
            return (Color(islandHex: 0x3D345B), Color(islandHex: 0xC6B4F0), Color(islandHex: 0xE8DFFF),
                    Color(islandHex: 0xFF9AA8), Color(islandHex: 0x2B2445), Color(islandHex: 0xFFFFFF), Color(islandHex: 0x9F8BE0))
        }
    }

    func color(for token: Character) -> Color? {
        let p = palette
        switch token {
        case "o": return p.outline
        case "b": return p.body
        case "l": return p.light
        case "p": return p.cheek
        case "e": return p.eye
        case "w": return p.white
        case "s": return p.accent
        default: return nil
        }
    }
}

/// 吉祥物像素画（Canvas 逐格画；每个角色 9×9）
struct IslandMascotPixelView: View {
    let character: IslandMascotCharacter
    var pixel: CGFloat = 2
    var facingRight = true

    var body: some View {
        Canvas { context, _ in
            let grid = character.pixels
            for (row, line) in grid.enumerated() {
                for (col, token) in line.enumerated() {
                    guard let color = character.color(for: token) else { continue }
                    let rect = CGRect(
                        x: CGFloat(col) * pixel, y: CGFloat(row) * pixel,
                        width: pixel + 0.25, height: pixel + 0.25
                    )
                    context.fill(Path(rect), with: .color(color))
                }
            }
        }
        .frame(
            width: CGFloat(IslandMascotCharacter.gridWidth) * pixel,
            height: CGFloat(IslandMascotCharacter.gridHeight) * pixel
        )
        .scaleEffect(x: facingRight ? 1 : -1, y: 1)
    }
}

/// 散步轨迹：沿底边走来走去，中间和两头都停一停（纯函数，自测直接调）
enum IslandMascotStroll {
    struct Pose: Equatable {
        var progress: Double
        var facingRight: Bool
        var moving: Bool
        var bob: CGFloat
    }

    static let margin: CGFloat = 16

    struct Segment {
        let duration: TimeInterval
        let from: Double
        let to: Double
        let moving: Bool
        let facingRight: Bool
    }

    /// 0…1 的速度对应的节奏；0 是不走（静止）
    static func segments(speed: Double) -> [Segment] {
        let s = min(max(speed, 0), 1)
        guard s > 0.001 else { return [] }
        let pace = 0.35 + 0.65 * s
        let walk = 3.8 / pace
        let half = walk / 2
        let midPause: TimeInterval = 0.32
        let endPause: TimeInterval = 1.5 - 0.5 * s
        return [
            Segment(duration: half, from: 0, to: 0.5, moving: true, facingRight: true),
            Segment(duration: midPause, from: 0.5, to: 0.5, moving: false, facingRight: true),
            Segment(duration: half, from: 0.5, to: 1, moving: true, facingRight: true),
            Segment(duration: endPause, from: 1, to: 1, moving: false, facingRight: true),
            Segment(duration: half, from: 1, to: 0.5, moving: true, facingRight: false),
            Segment(duration: midPause, from: 0.5, to: 0.5, moving: false, facingRight: false),
            Segment(duration: half, from: 0.5, to: 0, moving: true, facingRight: false),
            Segment(duration: endPause, from: 0, to: 0, moving: false, facingRight: false),
        ]
    }

    static func cycleDuration(speed: Double) -> TimeInterval {
        segments(speed: speed).reduce(0) { $0 + $1.duration }
    }

    static func pose(elapsed: TimeInterval, speed: Double) -> Pose {
        let s = min(max(speed, 0), 1)
        guard s > 0.001 else { return Pose(progress: 0.5, facingRight: true, moving: false, bob: 0) }
        let segs = segments(speed: s)
        let total = segs.reduce(0) { $0 + $1.duration }
        guard total > 0 else { return Pose(progress: 0.5, facingRight: true, moving: false, bob: 0) }
        var t = elapsed.truncatingRemainder(dividingBy: total)
        if t < 0 { t += total }
        for seg in segs {
            if t < seg.duration {
                let u = seg.duration > 0 ? max(0, min(1, t / seg.duration)) : 1
                let eased = seg.moving ? smoothstep(u) : 0
                let progress = seg.from + (seg.to - seg.from) * eased
                let bob: CGFloat = seg.moving ? CGFloat(sin(u * .pi * 6)) * 1.3 : 0
                return Pose(progress: progress, facingRight: seg.facingRight, moving: seg.moving, bob: bob)
            }
            t -= seg.duration
        }
        return Pose(progress: 0, facingRight: false, moving: false, bob: 0)
    }

    static func x(for progress: Double, in width: CGFloat) -> CGFloat {
        let usable = max(width - margin * 2, 0)
        return margin + usable * CGFloat(min(max(progress, 0), 1))
    }

    private static func smoothstep(_ u: Double) -> Double {
        let c = min(max(u, 0), 1)
        return c * c * (3 - 2 * c)
    }
}

/// 吊绳吉祥物的状态机与摆动（30fps；只在垂着的时候跑 Timer）
@MainActor
final class IslandMascotRopeController: ObservableObject {
    static let shared = IslandMascotRopeController()

    enum Phase: Equatable {
        case hidden
        case dropping
        case hanging
        case climbing
    }

    @Published private(set) var phase: Phase = .hidden
    /// 吊点落在主岛核心宽度里的位置（0…1）
    @Published private(set) var pivot: Double = 0.5
    /// 绳长（到角色头顶，pt）
    @Published private(set) var length: CGFloat = 0
    /// 摆角（弧度，正 = 往右）
    @Published private(set) var angle: Double = 0
    @Published private(set) var character: IslandMascotCharacter = .dango

    private var angleVelocity: Double = 0
    private var targetLength: CGFloat = 46
    private var fromLength: CGFloat = 0
    private var toLength: CGFloat = 0
    private var phaseStart = Date()
    private var phaseDuration: TimeInterval = 0.5
    private var hangRemaining: TimeInterval = 0
    private var peekHold: TimeInterval = 0
    private var isPeek = false
    private var quickClimb = false
    private var dragging = false
    private var timer: Timer?
    private var lastTick = Date()
    private var scheduleTask: Task<Void, Never>?
    private var peekTask: Task<Void, Never>?
    private var enabled = false
    private var speed: Double = 1

    private init() {}

    private var timeScale: Double { 0.35 + 0.65 * min(max(speed, 0), 1) }

    /// 由岛上的覆盖层按「此刻能不能垂绳」调（收起 + 开关 + 速度 > 0）；不满足就收起并停表
    func update(enabled: Bool, speed: Double) {
        let wasEnabled = self.enabled
        self.enabled = enabled
        self.speed = min(max(speed, 0), 1)
        if !enabled {
            cancel()
        } else if !wasEnabled || (phase == .hidden && scheduleTask == nil && peekTask == nil) {
            scheduleNext(initial: true)
        }
    }

    /// 调试：立刻垂下来
    func triggerNow() {
        guard phase == .hidden else { return }
        scheduleTask?.cancel()
        scheduleTask = nil
        peekTask?.cancel()
        peekTask = nil
        beginDrop()
    }

    /// 调试 / 关开关：立刻收起并停表
    func cancel() {
        scheduleTask?.cancel()
        scheduleTask = nil
        peekTask?.cancel()
        peekTask = nil
        stopTimer()
        phaseStart = Date()
        phase = .hidden
        length = 0
        angle = 0
        angleVelocity = 0
        dragging = false
        isPeek = false
        quickClimb = false
    }

    private func scheduleNext(initial: Bool = false) {
        scheduleTask?.cancel()
        guard enabled, speed > 0.001 else { return }
        let range = Defaults[.islandMascotRopeFrequency].interval
        let delay: TimeInterval = initial ? TimeInterval.random(in: 5...12) : TimeInterval.random(in: range)
        scheduleTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .seconds(delay))
            guard !Task.isCancelled, let self, self.enabled, self.speed > 0.001 else { return }
            self.scheduleTask = nil
            self.beginDrop()
        }
    }

    private func beginDrop() {
        guard enabled, speed > 0.001 else { return }
        character = IslandMascotCharacter.named(Defaults[.islandMascotRopeCharacter])
        pivot = Double.random(in: 0.18...0.82)
        targetLength = CGFloat.random(in: 32...50)
        angle = 0
        angleVelocity = 0
        fromLength = 0
        toLength = targetLength
        isPeek = false
        quickClimb = false
        startPhase(.dropping, duration: 0.55 / timeScale)
    }

    private func startPhase(_ next: Phase, duration: TimeInterval) {
        phase = next
        phaseStart = Date()
        phaseDuration = max(duration, 0.05)
        ensureTimer()
    }

    private func ensureTimer() {
        guard timer == nil else { return }
        lastTick = Date()
        let t = Timer(timeInterval: 1.0 / 30.0, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.tick() }
        }
        RunLoop.main.add(t, forMode: .common)
        timer = t
    }

    private func stopTimer() {
        timer?.invalidate()
        timer = nil
    }

    private func tick() {
        guard phase != .hidden else {
            stopTimer()
            return
        }
        let now = Date()
        let dt = min(max(now.timeIntervalSince(lastTick), 0), 0.05)
        lastTick = now
        let elapsed = now.timeIntervalSince(phaseStart)
        let p = min(max(elapsed / phaseDuration, 0), 1)

        switch phase {
        case .hidden:
            break
        case .dropping:
            // 垂下来：先快后慢
            length = toLength * CGFloat(1 - pow(1 - p, 3))
            if p >= 1 {
                length = toLength
                if isPeek {
                    hangRemaining = peekHold
                } else {
                    let hangRange = Defaults[.islandMascotRopeFrequency].hang
                    hangRemaining = TimeInterval.random(in: hangRange) / timeScale
                }
                phase = .hanging
                phaseStart = now
            }
        case .hanging:
            length = toLength
            hangRemaining -= dt
            if hangRemaining <= 0 {
                fromLength = length
                toLength = 0
                if isPeek {
                    isPeek = false
                    startPhase(.climbing, duration: 0.35 / timeScale)
                } else {
                    startPhase(.climbing, duration: 0.5 / timeScale)
                }
            }
        case .climbing:
            let eased = p * p * (3 - 2 * p)
            length = fromLength * CGFloat(1 - eased)
            if p >= 1 {
                length = 0
                if quickClimb {
                    quickClimb = false
                    stopTimer()
                    phase = .hidden
                    angle = 0
                    angleVelocity = 0
                    schedulePeek()
                } else {
                    endAppearance()
                }
            }
        }

        // 摆动：单摆 + 阻尼（按住拖动时不走物理）
        if phase != .hidden, !dragging {
            let pivotLength = max(Double(length), 14)
            angleVelocity += -(150.0 / pivotLength) * sin(angle) * dt
            angleVelocity *= exp(-1.7 * dt)
            angle += angleVelocity * dt
            angle = min(max(angle, -1.15), 1.15)
        }
    }

    private func endAppearance() {
        stopTimer()
        phase = .hidden
        length = 0
        angle = 0
        angleVelocity = 0
        isPeek = false
        quickClimb = false
        scheduleNext()
    }

    // MARK: 交互

    /// 划过拨开：给一个角速度冲量
    func nudge(_ direction: Double) {
        guard phase == .hanging || phase == .dropping else { return }
        angleVelocity += (direction >= 0 ? 1 : -1) * 2.6
    }

    /// 按住拖动：角度跟着横向位移走
    func dragChanged(translationX: CGFloat) {
        guard phase != .hidden else { return }
        dragging = true
        let pivotLength = max(Double(length), 20)
        angle = min(max(Double(translationX) / pivotLength, -1.0), 1.0)
        angleVelocity = 0
    }

    /// 松手甩出去：按预测落点算角速度
    func dragEnded(translationX: CGFloat, predictedEndX: CGFloat) {
        guard phase != .hidden else { return }
        dragging = false
        let pivotLength = max(Double(length), 20)
        let v = Double(predictedEndX - translationX) / 0.16
        angleVelocity = min(max(v / pivotLength, -7.0), 7.0)
        angle = min(max(Double(translationX) / pivotLength, -1.0), 1.0)
    }

    /// 单击：缩回去探个头（缩上去 → 停一下 → 探头 → 再缩回去）
    func tapHide() {
        guard phase == .hanging, !isPeek, !quickClimb else { return }
        quickClimb = true
        fromLength = length
        toLength = 0
        startPhase(.climbing, duration: 0.18 / timeScale)
    }

    private func schedulePeek() {
        peekTask?.cancel()
        peekTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .seconds(0.45 / max(self?.timeScale ?? 1, 0.2)))
            guard !Task.isCancelled, let self, self.enabled, self.speed > 0.001, self.phase == .hidden else { return }
            self.peekTask = nil
            self.isPeek = true
            self.peekHold = 0.55 / self.timeScale
            self.fromLength = 0
            self.toLength = min(10, self.targetLength)
            self.angle = 0
            self.angleVelocity = 0
            self.startPhase(.dropping, duration: 0.22 / self.timeScale)
        }
    }

    #if DEBUG
    var debugState: [String: Any] {
        [
            "phase": "\(phase)", "pivot": pivot, "length": Double(length), "angle": angle,
            "character": character.rawValue, "enabled": enabled, "speed": speed,
            "scheduled": scheduleTask != nil, "peeking": isPeek,
        ]
    }
    #endif
}

/// 展开态：吉祥物沿岛内底边散步（只在主页、非极简、开关开着时）
struct IslandMascotStrollOverlay: View {
    let size: CGSize
    @Default(.islandMascotAnimationSpeed) private var speed
    @Default(.islandMascotStrollCharacter) private var characterRaw
    @State private var hovering = false
    @State private var hoverSince: TimeInterval?
    @State private var jumpStart: TimeInterval?
    @State private var jumpTask: Task<Void, Never>?

    private let pixel: CGFloat = 2.0
    private var mascotWidth: CGFloat { CGFloat(IslandMascotCharacter.gridWidth) * pixel }
    private var mascotHeight: CGFloat { CGFloat(IslandMascotCharacter.gridHeight) * pixel }

    var body: some View {
        let character = IslandMascotCharacter.named(characterRaw)
        Group {
            if speed <= 0.001, jumpStart == nil {
                // 0%：静止，不用 30fps 定时刷新
                strollView(character: character, now: Date().timeIntervalSinceReferenceDate)
            } else {
                TimelineView(.animation(minimumInterval: 1.0 / 30.0)) { timeline in
                    strollView(character: character, now: timeline.date.timeIntervalSinceReferenceDate)
                }
            }
        }
        .onDisappear {
            jumpTask?.cancel()
            jumpTask = nil
            jumpStart = nil
        }
    }

    private func strollView(character: IslandMascotCharacter, now: TimeInterval) -> some View {
        let elapsed = hovering ? (hoverSince ?? now) : now
        var pose = IslandMascotStroll.pose(elapsed: elapsed, speed: speed)
        // 坐标是面板本身（含 12pt 内边距）：左右各留 margin，脚踩面板底边往上 2pt
        let x = IslandMascotStroll.x(for: CGFloat(pose.progress), in: max(size.width - mascotWidth, 0)) + mascotWidth / 2
        if hovering {
            pose.moving = false
            pose.bob = 0
            // 停下来看着你：面朝岛中间
            pose.facingRight = x < size.width / 2
        }
        var jumpLift: CGFloat = 0
        var jumpProgress: Double = 0
        if let jumpStart {
            let raw = (now - jumpStart) / 0.62
            if raw >= 0, raw < 1 {
                jumpProgress = raw
                jumpLift = CGFloat(sin(raw * .pi)) * 15
            }
        }
        let centerY = size.height - mascotHeight / 2 - 2
        // 手势和悬停挂在 28×28 的吉祥物本体上再 `.position`：`.position` 之后的视图占满整块面板，
        // 挂在那上面会变成整块面板都在接悬停 / 点击（悬停会半路把人定住、按钮被抢）
        return IslandMascotPixelView(character: character, pixel: pixel, facingRight: pose.facingRight)
            .rotation3DEffect(.degrees(jumpProgress * 360), axis: (x: 1, y: 0, z: 0), perspective: 0.35)
            .offset(y: pose.bob - jumpLift)
            .frame(width: mascotWidth + 10, height: mascotHeight + 10)
            .contentShape(Rectangle())
            .onHover { inside in
                hovering = inside
                hoverSince = inside ? now : nil
            }
            // 和吊绳吉祥物一样用 minimumDistance 0 的 DragGesture（onTapGesture 和 onHover 叠在一起时不稳）
            .gesture(
                DragGesture(minimumDistance: 0)
                    .onEnded { value in
                        let moved = hypot(value.translation.width, value.translation.height)
                        if moved <= 4 { triggerJump() }
                    }
            )
            .position(x: x, y: centerY)
    }

    private func triggerJump() {
        guard jumpStart == nil else { return }
        // 用当前时刻，不用渲染闭包里捕获的 now：静止档（速度 0）下 body 可能很久没重算，
        // 捕获的 now 已经过期，减出来 raw ≥ 1 就看不见翻跟头
        jumpStart = Date().timeIntervalSinceReferenceDate
        jumpTask?.cancel()
        jumpTask = Task { @MainActor in
            try? await Task.sleep(for: .seconds(0.66))
            guard !Task.isCancelled else { return }
            jumpStart = nil
        }
    }
}

/// 收起态：吊绳吉祥物（顺绳垂到岛下、停一会儿再爬上去；划过拨开、按住拖甩、单击缩回去探头）
struct IslandMascotRopeOverlay: View {
    let size: CGSize
    @EnvironmentObject private var vm: DynamicIslandViewModel
    @ObservedObject private var controller = IslandMascotRopeController.shared
    @Default(.islandMascotRopeEnabled) private var ropeEnabled
    @Default(.islandMascotAnimationSpeed) private var speed
    @Default(.enableMinimalisticUI) private var minimalistic
    @State private var hoverAccum: CGFloat = 0
    @State private var lastHoverX: CGFloat?

    private let pixel: CGFloat = 2.0
    private var mascotWidth: CGFloat { CGFloat(IslandMascotCharacter.gridWidth) * pixel }
    private var mascotHeight: CGFloat { CGFloat(IslandMascotCharacter.gridHeight) * pixel }

    private var active: Bool {
        vm.notchState == .closed && ropeEnabled && speed > 0.001 && !minimalistic
    }

    var body: some View {
        GeometryReader { proxy in
            let islandTop: CGFloat = shouldUseDynamicIslandMode(for: vm.screen) ? dynamicIslandTopOffset : 0
            let anchorY = islandTop + vm.effectiveClosedNotchHeight - 1
            let coreWidth = max(vm.closedNotchSize.width, 96)
            let pivotX = proxy.size.width / 2 + (CGFloat(controller.pivot) - 0.5) * (coreWidth - 30)
            let anchor = CGPoint(x: pivotX, y: anchorY)
            let ropeLength = controller.length + mascotHeight / 2
            let end = CGPoint(
                x: anchor.x + CGFloat(sin(controller.angle)) * ropeLength,
                y: anchor.y + CGFloat(cos(controller.angle)) * ropeLength
            )
            if controller.phase != .hidden {
                ZStack(alignment: .topLeading) {
                    Path { path in
                        path.move(to: anchor)
                        path.addLine(to: end)
                    }
                    .stroke(Color.white.opacity(0.55), style: StrokeStyle(lineWidth: 1.4, lineCap: .round))
                    IslandMascotPixelView(character: controller.character, pixel: pixel)
                        .rotationEffect(.radians(controller.angle))
                        .frame(width: mascotWidth + 12, height: mascotHeight + 12)
                        .contentShape(Rectangle())
                        .onContinuousHover { phase in
                            switch phase {
                            case .active(let point):
                                if let last = lastHoverX {
                                    hoverAccum += point.x - last
                                    if abs(hoverAccum) > 8 {
                                        controller.nudge(hoverAccum > 0 ? 1 : -1)
                                        hoverAccum = 0
                                    }
                                }
                                lastHoverX = point.x
                            case .ended:
                                lastHoverX = nil
                                hoverAccum = 0
                            }
                        }
                        .gesture(
                            DragGesture(minimumDistance: 0)
                                .onChanged { value in
                                    if hypot(value.translation.width, value.translation.height) > 3 {
                                        controller.dragChanged(translationX: value.translation.width)
                                    }
                                }
                                .onEnded { value in
                                    let moved = hypot(value.translation.width, value.translation.height)
                                    if moved <= 3 {
                                        controller.tapHide()
                                    } else {
                                        controller.dragEnded(
                                            translationX: value.translation.width,
                                            predictedEndX: value.predictedEndTranslation.width
                                        )
                                    }
                                }
                        )
                        .position(end)
                }
                .frame(width: proxy.size.width, height: proxy.size.height, alignment: .topLeading)
            }
        }
        .allowsHitTesting(true)
        .onAppear { controller.update(enabled: active, speed: speed) }
        .onDisappear { controller.update(enabled: false, speed: speed) }
        .onChange(of: active) { _, on in controller.update(enabled: on, speed: speed) }
        .onChange(of: speed) { _, s in controller.update(enabled: active, speed: s) }
        .onChange(of: vm.notchState) { _, _ in controller.update(enabled: active, speed: speed) }
    }
}

/// 展开态散步吉祥物的入口：挂在面板那一层（mainLayoutBase，裁剪之前），坐标就是面板本身，
/// 跟着面板形状一起被裁——不能挂在 rootBodyView 上，那里的坐标系是整扇窗口（1017 宽），
/// 面板（约 838 宽）居中在里面，按窗口宽走会从两侧走出去。
struct IslandMascotStrollHost: View {
    @EnvironmentObject private var vm: DynamicIslandViewModel
    @ObservedObject private var coordinator = DynamicIslandViewCoordinator.shared
    @Default(.islandMascotStrollEnabled) private var strollEnabled
    @Default(.islandMascotStrollCharacter) private var strollCharacter
    @Default(.enableMinimalisticUI) private var minimalistic

    var body: some View {
        if vm.notchState == .open, strollEnabled, !minimalistic, coordinator.currentView == .home {
            GeometryReader { proxy in
                IslandMascotStrollOverlay(size: proxy.size)
                    .id(strollCharacter)
            }
        }
    }
}

/// 吉祥物覆盖层：收起态画吊绳（挂在 rootBodyView 上，和主岛同一窗口；展开态散步见 IslandMascotStrollHost）
struct IslandMascotOverlay: View {
    @EnvironmentObject private var vm: DynamicIslandViewModel
    @Default(.islandMascotRopeEnabled) private var ropeEnabled
    @Default(.enableMinimalisticUI) private var minimalistic

    var body: some View {
        GeometryReader { proxy in
            ZStack(alignment: .topLeading) {
                if vm.notchState != .open, ropeEnabled, !minimalistic {
                    IslandMascotRopeOverlay(size: proxy.size)
                }
            }
            .frame(width: proxy.size.width, height: proxy.size.height, alignment: .topLeading)
        }
    }
}


/// `notch.mascot name=selftest`：吉祥物的像素画 / 散步轨迹 / 频率规则纯自测
enum IslandMascotSelfTest {
    static func run() -> [String] {
        var failures: [String] = []
        func expect(_ condition: Bool, _ message: String) {
            if !condition { failures.append(message) }
        }
        expect(IslandMascotCharacter.allCases.count == 6, "角色数应为 6")
        expect(IslandMascotCharacter.allCases.map(\.title) == ["团子", "小猫", "柴犬", "企鹅", "小恐龙", "小幽灵"], "角色标题不对")
        for character in IslandMascotCharacter.allCases {
            let rows = character.pixels
            expect(rows.count == IslandMascotCharacter.gridHeight, "\(character.title) 像素行数不对")
            expect(rows.allSatisfy { $0.count == IslandMascotCharacter.gridWidth }, "\(character.title) 像素列数不对")
            expect(rows.contains { $0.contains("e") }, "\(character.title) 缺眼睛像素")
            expect(rows.allSatisfy { row in row.allSatisfy { ".oblpews".contains($0) } }, "\(character.title) 有未定义像素字符")
            expect(IslandMascotCharacter.named(character.rawValue) == character, "\(character.title) rawValue 回读失败")
        }
        expect(IslandMascotCharacter.named("nope") == .dango, "未知角色应回退团子")

        let still = IslandMascotStroll.pose(elapsed: 12, speed: 0)
        expect(!still.moving && still.progress == 0.5, "速度 0 应静止在中间")
        expect(IslandMascotStroll.segments(speed: 0).isEmpty, "速度 0 不应有散步段")
        let cycle = IslandMascotStroll.cycleDuration(speed: 1)
        expect(cycle > 4, "100% 周期应大于 4 秒")
        expect(IslandMascotStroll.cycleDuration(speed: 0.2) > cycle, "慢速周期应更长")
        var sawMoving = false
        var sawPaused = false
        var sawRight = false
        var sawLeft = false
        for i in 0..<Int(cycle * 40) {
            let pose = IslandMascotStroll.pose(elapsed: Double(i) / 40, speed: 1)
            expect(pose.progress >= 0 && pose.progress <= 1, "progress 越界")
            if pose.moving { sawMoving = true } else { sawPaused = true }
            if pose.facingRight { sawRight = true } else { sawLeft = true }
        }
        expect(sawMoving && sawPaused, "散步应有走有停")
        expect(sawRight && sawLeft, "散步应来回走、朝向两边都有")
        let p0 = IslandMascotStroll.pose(elapsed: 0.01, speed: 1)
        let p1 = IslandMascotStroll.pose(elapsed: 0.4, speed: 1)
        expect(p1.progress >= p0.progress, "起步应往右走")
        expect(abs(IslandMascotStroll.x(for: 0, in: 400) - IslandMascotStroll.margin) < 0.01, "x(0) 应贴左边距")
        expect(abs(IslandMascotStroll.x(for: 1, in: 400) - (400 - IslandMascotStroll.margin)) < 0.01, "x(1) 应贴右边距")

        let titles = IslandMascotRopeFrequency.allCases.map(\.title)
        expect(titles == ["偶尔", "有时", "经常"], "出现频率标题不对")
        expect(IslandMascotRopeFrequency.occasional.interval.lowerBound > IslandMascotRopeFrequency.normal.interval.lowerBound, "偶尔应比有时间隔长")
        expect(IslandMascotRopeFrequency.normal.interval.lowerBound > IslandMascotRopeFrequency.frequent.interval.lowerBound, "有时应比经常间隔长")
        expect(IslandMascotRopeFrequency.normal.interval.lowerBound < IslandMascotRopeFrequency.normal.interval.upperBound, "间隔区间上下界不对")
        expect(IslandMascotRopeFrequency.normal.hang.lowerBound < IslandMascotRopeFrequency.normal.hang.upperBound, "停留区间上下界不对")
        return failures
    }
}
