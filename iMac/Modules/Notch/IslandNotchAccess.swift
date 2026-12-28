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

        return failures
    }
}
