/*
 * Atoll (DynamicIsland)
 * Copyright (C) 2024-2026 Atoll Contributors
 *
 * This program is free software: you can redistribute it and/or modify
 * it under the terms of the GNU General Public License as published by
 * the Free Software Foundation, either version 3 of the License, or
 * (at your option) any later version.
 *
 * This program is distributed in the hope that it will be useful,
 * but WITHOUT ANY WARRANTY; without even the implied warranty of
 * MERCHANTABILITY or FITNESS FOR A PARTICULAR PURPOSE. See the
 * GNU General Public License for more details.
 *
 * You should have received a copy of the GNU General Public License
 * along with this program. If not, see <https://www.gnu.org/licenses/>.
 */

import Combine
import Defaults
import SwiftUI

@MainActor
class DynamicIslandViewModel: NSObject, ObservableObject {
    @ObservedObject var coordinator = DynamicIslandViewCoordinator.shared
    @ObservedObject var detector = FullscreenMediaDetector.shared

    let animationLibrary: DynamicIslandAnimations = .init()
    let animation: Animation?

    @Published var contentType: ContentType = .normal
    @Published private(set) var notchState: NotchState = .closed

    @Published var dragDetectorTargeting: Bool = false
    @Published var dropZoneTargeting: Bool = false
    @Published var dropEvent: Bool = false
    @Published var anyDropZoneTargeting: Bool = false
    var cancellables: Set<AnyCancellable> = []

    /// Teardown hook ContentView registers in `onAppear`; the window-cleanup path
    /// invokes it before closing the panel since `.onDisappear` is unreliable for
    /// borderless panels, preventing leaked hover-polling Tasks from accumulating.
    var onViewTeardown: (() -> Void)?
    
    @Published var hideOnClosed: Bool = true
    @Published var isHoveringCalendar: Bool = false
    /// The pointer is over the tab bar while swiping between tabs is on, so a horizontal
    /// swipe there switches tabs instead of skipping tracks (#794).
    @Published var isHoveringSwipeableTabBar: Bool = false
    /// iMac：指针正停在这块屏的岛上（ContentView 的悬停态原样递过来）。停着期间每 60ms 看一眼
    /// 岛是不是开着、修饰键按着没有（下面的 `shortcutKeyTask`），出来就停
    @Published var isPointerInside: Bool = false {
        didSet { syncShortcutTracking() }
    }
    /// 页签右上角的数字提示画不画：岛展开着、指针在岛上、数字键切页签没关、并且修饰键正按着
    @Published private(set) var showsShortcutBadges = false
    /// iMac：这块屏的主页待办卡片正在录一条新待办——录的时候这个窗口要能收键盘
    ///（`DynamicIslandWindow.canBecomeKey` 看这一位）。按屏记：别的屏的窗口不受影响
    var isAddingTodo = false
    private var shortcutKeyTask: Task<Void, Never>?
    private let shortcutOwner = UUID()

    /// 悬停期间轮询：`flagsChanged` 只在 app 自己是前台时才送得到，而岛多半是悬停唤出的、
    /// 没有键盘焦点，所以直接读 `NSEvent.modifierFlags`。只在指针停着时跑，一秒不到 20 次
    private func syncShortcutTracking() {
        shortcutKeyTask?.cancel()
        shortcutKeyTask = nil
        guard isPointerInside else {
            IslandTabShortcuts.setActive(false, owner: shortcutOwner)
            if showsShortcutBadges { showsShortcutBadges = false }
            return
        }
        shortcutKeyTask = Task { [weak self] in
            while !Task.isCancelled {
                // 视图模型没了就别再问了（destroy 之外的路径，比如窗口被直接拆掉）
                guard let self else { return }
                let open = notchState == .open
                IslandTabShortcuts.setActive(open, owner: shortcutOwner)
                let shows = open && IslandTabShortcuts.isModifierHeld
                if showsShortcutBadges != shows { showsShortcutBadges = shows }
                try? await Task.sleep(for: .milliseconds(60))
            }
        }
    }

    @Published var isBatteryPopoverActive: Bool = false
    @Published var isReminderPopoverActive: Bool = false
    /// Whether any output picker popover is open.
    ///
    /// Four separate views can present one of these -- the media output and
    /// AirPlay pickers, in both the standard and minimalistic players -- and they
    /// all used to assign this directly. Whichever ran last won, so closing one
    /// picker cleared the flag while another was still open and let the notch
    /// auto-close underneath it. Presenters register instead, and the flag stays
    /// true while any of them is still open.
    @Published private(set) var isMediaOutputPopoverActive: Bool = false

    private var activeMediaOutputPopovers: Set<UUID> = []

    /// Registers or withdraws one presenter, identified by a token that is stable
    /// for the lifetime of the view holding it.
    func setMediaOutputPopoverActive(_ isActive: Bool, token: UUID) {
        if isActive {
            activeMediaOutputPopovers.insert(token)
        } else {
            activeMediaOutputPopovers.remove(token)
        }

        let isAnyActive = !activeMediaOutputPopovers.isEmpty
        if isMediaOutputPopoverActive != isAnyActive {
            isMediaOutputPopoverActive = isAnyActive
        }
    }
    @Published var isTimerPopoverActive: Bool = false
    @Published var isPerAppVolumePopoverActive: Bool = false
    @Published var shouldRecheckHover: Bool = false
    @Published var isScrollGestureActive: Bool = false
    private var scrollGestureSuppressionTokens: Set<UUID> = []
    @Published private(set) var isAutoCloseSuppressed: Bool = false
    private var autoCloseSuppressionTokens: Set<UUID> = []

    func setScrollGestureSuppression(_ active: Bool, token: UUID) {
        if active {
            let inserted = scrollGestureSuppressionTokens.insert(token).inserted
            if inserted {
                isScrollGestureActive = true
            }
        } else {
            if scrollGestureSuppressionTokens.remove(token) != nil {
                isScrollGestureActive = !scrollGestureSuppressionTokens.isEmpty
            }
        }
    }

    private func resetScrollGestureSuppression() {
        scrollGestureSuppressionTokens.removeAll()
        isScrollGestureActive = false
    }

    func setAutoCloseSuppression(_ active: Bool, token: UUID) {
        if active {
            let inserted = autoCloseSuppressionTokens.insert(token).inserted
            if inserted {
                isAutoCloseSuppressed = true
            }
        } else if autoCloseSuppressionTokens.remove(token) != nil {
            isAutoCloseSuppressed = !autoCloseSuppressionTokens.isEmpty
        }
    }

    private func resetAutoCloseSuppression() {
        autoCloseSuppressionTokens.removeAll()
        isAutoCloseSuppressed = false
    }
    
    let webcamManager = WebcamManager.shared
    @Published var isCameraExpanded: Bool = false
    @Published var isRequestingAuthorization: Bool = false

    @Published var screen: String?

    @Published var notchSize: CGSize = getClosedNotchSize()
    @Published var closedNotchSize: CGSize = getClosedNotchSize()
    
    /// This notch's claim on the shared arrow-key monitor. A value rather than
    /// a reference to `self`, so teardown can release it from `deinit`.
    private let seekMonitorOwner = UUID()

    /// The app that was frontmost when the notch opened, given the keyboard back on close (#386).
    private var appToRestoreOnClose: NSRunningApplication?

    @MainActor
    deinit {
        // A view model can be thrown away while its notch is still open --
        // window cleanup removes one without going through close() -- and the
        // seek monitor is process-wide, so release this notch's claim. Hopping
        // to the main actor keeps this valid if deinit runs nonisolated under
        // Swift 6; releasing a claim that was never made does nothing.
        let seekMonitorOwner = seekMonitorOwner
        Task { @MainActor in
            NotchSeekKeyMonitor.shared.stop(owner: seekMonitorOwner)
        }
        destroy()
    }

    func destroy() {
        isAddingTodo = false
        // 修饰键的轮询跟着视图模型一起收（不然它每 60ms 空转下去）；全局监听也交回去
        shortcutKeyTask?.cancel()
        shortcutKeyTask = nil
        // 同 seek 监听那一条：deinit 可能不在主线程上收尾，跳回主线程交还；多交一次没有副作用
        let shortcutOwner = shortcutOwner
        Task { @MainActor in
            IslandTabShortcuts.setActive(false, owner: shortcutOwner)
        }
        onViewTeardown?()
        onViewTeardown = nil
        cancellables.forEach { $0.cancel() }
        cancellables.removeAll()
    }

    init(screen: String? = nil) {
        animation = animationLibrary.animation

        super.init()
        
        self.screen = screen
        notchSize = getClosedNotchSize(screen: screen)
        closedNotchSize = notchSize

        Publishers.CombineLatest($dropZoneTargeting, $dragDetectorTargeting)
            .map { value1, value2 in
                value1 || value2
            }
            .assign(to: \.anyDropZoneTargeting, on: self)
            .store(in: &cancellables)
        
        setupDetectorObserver()

        ReminderLiveActivityManager.shared.$activeWindowReminders
            .removeDuplicates()
            .receive(on: RunLoop.main)
            .sink { [weak self] _ in
                guard let self else { return }
                let updatedTarget = self.calculateDynamicNotchSize()
                guard self.notchState == .open else { return }
                guard self.notchSize != updatedTarget else { return }
                withAnimation(IslandPanelMotion.resizeAnimation) {
                    self.notchSize = updatedTarget
                }
                if let delegate = AppDelegate.shared {
                    delegate.ensureWindowSize(
                        addShadowPadding(to: updatedTarget, isMinimalistic: Defaults[.enableMinimalisticUI]),
                        animated: true,
                        force: false
                    )
                }
            }
            .store(in: &cancellables)

        // Observe settings + lyrics changes to dynamically resize the notch
        let enableLyricsPublisher = Defaults.publisher(.enableLyrics).map { $0.newValue }

        enableLyricsPublisher
            .combineLatest(MusicManager.shared.$currentLyrics)
            .removeDuplicates { $0.0 == $1.0 && $0.1 == $1.1 }
            .receive(on: RunLoop.main)
            .sink { [weak self] _ in
                guard let self else { return }
                guard Defaults[.enableMinimalisticUI] else { return }
                let updatedTarget = self.calculateDynamicNotchSize()
                guard self.notchState == .open else { return }
                guard self.notchSize != updatedTarget else { return }
                withAnimation(IslandPanelMotion.resizeAnimation) {
                    self.notchSize = updatedTarget
                }
                if let delegate = AppDelegate.shared {
                    delegate.ensureWindowSize(
                        addShadowPadding(to: updatedTarget, isMinimalistic: Defaults[.enableMinimalisticUI]),
                        animated: true,
                        force: false
                    )
                }
            }
            .store(in: &cancellables)

        TimerManager.shared.$activeSource
            .combineLatest(TimerManager.shared.$isTimerActive)
            .receive(on: RunLoop.main)
            .sink { [weak self] _, _ in
                self?.handleMinimalisticTimerHeightChange()
            }
            .store(in: &cancellables)

        // The tab decides the height, so the size has to be recomputed when the
        // tab changes. Without this `notchSize` keeps whatever the previous tab
        // resolved to, and the views that measure their content against it --
        // NotchTimerView, the calendar -- lay out for the tab you left.
        //
        // Applied without animation and without touching the window, matching
        // AppDelegate's tab-switch resize, which is immediate and already owns
        // the window. Animating this while the window jumped left the two
        // disagreeing for the length of the animation, and a pointer inside the
        // notch but outside the shrunken content shape reads as a hover exit,
        // which closes the notch.
        //
        // `@Published` fires on willSet, so `currentView` still holds the old
        // value at emission time; `receive(on:)` hops a run loop tick so the
        // new one is read.
        // Same reasoning as the tab-switch sink below, including the lack of an
        // animation: the mode changes the height, so notchSize has to follow it,
        // and it has to land on the same frame the window does. Tweening this
        // while the window moved separately left the container sized for one
        // mode around content laid out for the other, and the old grid painted
        // on over the new one. The window is left to AppDelegate's observer.
        Defaults.publisher(.calendarViewMode, options: [])
            .map { $0.newValue }
            .removeDuplicates()
            .receive(on: RunLoop.main)
            .sink { [weak self] _ in
                guard let self else { return }
                guard self.notchState == .open else { return }
                let updatedTarget = self.calculateDynamicNotchSize()
                guard self.notchSize != updatedTarget else { return }
                self.notchSize = updatedTarget
            }
            .store(in: &cancellables)

        coordinator.$currentView
            .removeDuplicates()
            .receive(on: RunLoop.main)
            .sink { [weak self] _ in
                guard let self else { return }
                guard self.notchState == .open else { return }
                let updatedTarget = self.calculateDynamicNotchSize()
                guard self.notchSize != updatedTarget else { return }
                self.notchSize = updatedTarget
            }
            .store(in: &cancellables)

        coordinator.$notesLayoutState
            .removeDuplicates()
            .receive(on: RunLoop.main)
            .sink { [weak self] _ in
                guard let self else { return }
                guard self.notchState == .open else { return }
                let updatedTarget = self.calculateDynamicNotchSize()
                guard self.notchSize != updatedTarget else { return }
                withAnimation(IslandPanelMotion.resizeAnimation) {
                    self.notchSize = updatedTarget
                }
                if let delegate = AppDelegate.shared {
                    delegate.ensureWindowSize(
                        addShadowPadding(to: updatedTarget, isMinimalistic: Defaults[.enableMinimalisticUI]),
                        animated: true,
                        force: false
                    )
                }
            }
            .store(in: &cancellables)

        Defaults.publisher(.openNotchWidth, options: [])
            .map { $0.newValue }
            .removeDuplicates()
            .receive(on: RunLoop.main)
            .sink { [weak self] _ in
                guard let self else { return }
                guard self.notchState == .open else { return }
                guard !Defaults[.enableMinimalisticUI] else { return }
                let updatedTarget = self.calculateDynamicNotchSize()
                guard self.notchSize != updatedTarget else { return }
                withAnimation(IslandPanelMotion.resizeAnimation) {
                    self.notchSize = updatedTarget
                }
                if let delegate = AppDelegate.shared {
                    delegate.ensureWindowSize(
                        addShadowPadding(to: updatedTarget, isMinimalistic: false),
                        animated: true,
                        force: false
                    )
                }
            }
            .store(in: &cancellables)

        // iMac：尺寸编辑器拖宽 / 拖高（`islandSizeWidthOffset` / `islandSizeHeightOffset`）：
        // 展开着就立刻按新尺寸重排面板和窗口，不等下次开关
        Publishers.Merge(
            Defaults.publisher(.islandSizeWidthOffset, options: []).map { _ in () }.eraseToAnyPublisher(),
            Defaults.publisher(.islandSizeHeightOffset, options: []).map { _ in () }.eraseToAnyPublisher()
        )
        .receive(on: RunLoop.main)
        .sink { [weak self] _ in
            guard let self else { return }
            guard self.notchState == .open else { return }
            guard !Defaults[.enableMinimalisticUI] else { return }
            let updatedTarget = self.calculateDynamicNotchSize()
            guard self.notchSize != updatedTarget else { return }
            withAnimation(IslandPanelMotion.resizeAnimation) {
                self.notchSize = updatedTarget
            }
            if let delegate = AppDelegate.shared {
                delegate.ensureWindowSize(
                    addShadowPadding(to: updatedTarget, isMinimalistic: false),
                    animated: true,
                    force: false
                )
            }
        }
        .store(in: &cancellables)

        Publishers.MergeMany(
            Defaults.publisher(.enableLyrics, options: []).map { _ in () }.eraseToAnyPublisher(),
            Defaults.publisher(.showCalendar, options: []).map { _ in () }.eraseToAnyPublisher(),
            Defaults.publisher(.showCalendarBesideMusicPlayer, options: []).map { _ in () }.eraseToAnyPublisher(),
            Defaults.publisher(.showCalendarDatePicker, options: []).map { _ in () }.eraseToAnyPublisher(),
            Defaults.publisher(.showStandardMediaControls, options: []).map { _ in () }.eraseToAnyPublisher(),
            Defaults.publisher(.autoHideInactiveNotchMediaPlayer, options: []).map { _ in () }.eraseToAnyPublisher(),
            Defaults.publisher(.showMirror, options: []).map { _ in () }.eraseToAnyPublisher(),
            Defaults.publisher(.lyricsPanelWidth, options: []).map { _ in () }.eraseToAnyPublisher(),
            Defaults.publisher(.lyricsPanelOffset, options: []).map { _ in () }.eraseToAnyPublisher(),
            MusicManager.shared.$isPlaying.map { _ in () }.eraseToAnyPublisher(),
            MusicManager.shared.$songTitle.map { _ in () }.eraseToAnyPublisher(),
            MusicManager.shared.$artistName.map { _ in () }.eraseToAnyPublisher(),
            WebcamManager.shared.$cameraAvailable.map { _ in () }.eraseToAnyPublisher(),
            // iMac：便签 / 计时器卡片跟着这两个开关出没，设置里改了主页要的宽高也跟着变
            Defaults.publisher(.enableNotes, options: []).map { _ in () }.eraseToAnyPublisher(),
            Defaults.publisher(.enableTimerFeature, options: []).map { _ in () }.eraseToAnyPublisher(),
            // iMac：主页小组件板的卡片增减、排序、编辑与放大都会改主页要的宽高
            IslandWidgetRegistry.shared.objectWillChange.map { _ in () }.eraseToAnyPublisher(),
            IslandBoardState.shared.objectWillChange.map { _ in () }.eraseToAnyPublisher(),
            // iMac：番茄钟一轮开始 / 放弃时主页在大圆环和卡片之间换
            // iMac：投放大厅出没时暂存页签要的高度宽度跟着变（只看「在不在显示」，指针停在
            // 哪一块那些不动尺寸的不管，免得拖着文件挪一下就重量一次）
            // iMac：「展开宽度」在固定宽度 / 随组件撑开之间换档，宽度跟着变
            // （这几条并成一条再并进来：MergeMany 的参数再多一个，类型检查就超时了）
            Publishers.Merge4(
                IslandDropLobby.shared.$isActive.dropFirst().map { _ in () }.eraseToAnyPublisher(),
                PomodoroManager.shared.isActiveDrop.map { _ in () }.eraseToAnyPublisher(),
                Defaults.publisher(.islandExpandWidthFollowsContent, options: []).map { _ in () }.eraseToAnyPublisher(),
                // iMac：这几个开关会改页签数量 / 页签栏位置 →「随组件撑开」时推荐的最小宽度跟着变，
                // 面板和窗口都要重量。它们本来只靠 `enforceMinimumNotchWidth` 写 openNotchWidth 间接触发，
                // 存的宽度已经够大时就不写了
                Publishers.Merge4(
                    Defaults.publisher(.dynamicShelf, options: []).map { _ in () }.eraseToAnyPublisher(),
                    Defaults.publisher(.timerDisplayMode, options: []).map { _ in () }.eraseToAnyPublisher(),
                    Defaults.publisher(.islandSoundTabEnabled, options: []).map { _ in () }.eraseToAnyPublisher(),
                    Defaults.publisher(.tabBarPosition, options: []).map { _ in () }.eraseToAnyPublisher()
                ).eraseToAnyPublisher()
            ).eraseToAnyPublisher(),
            // iMac：声音与设备页签的高度跟着输出设备的行数走（插拔耳机、连上 AirPods 时设备增减）。
            // 自测用的假设备变了也重算一次
            AudioRouteManager.shared.$devices.dropFirst().map { _ in () }.eraseToAnyPublisher(),
            IslandSoundTab.debugDeviceListChanges
        )
            .receive(on: RunLoop.main)
            .sink { [weak self] _ in
                self?.updateSideLyricsNotchSizeIfNeeded()
            }
            .store(in: &cancellables)
    }

    private func updateSideLyricsNotchSizeIfNeeded() {
        guard notchState == .open, !Defaults[.enableMinimalisticUI] else { return }

        let updatedTarget = calculateDynamicNotchSize()
        guard notchSize != updatedTarget else { return }
        withAnimation(IslandPanelMotion.resizeAnimation) {
            notchSize = updatedTarget
        }
        AppDelegate.shared?.ensureWindowSize(
            addShadowPadding(to: updatedTarget, isMinimalistic: false),
            animated: true,
            force: false
        )
    }

    private func handleMinimalisticTimerHeightChange() {
        guard Defaults[.enableMinimalisticUI] else { return }
        guard notchState == .open else { return }
        let updatedTarget = calculateDynamicNotchSize()
        guard notchSize != updatedTarget else { return }
        withAnimation(IslandPanelMotion.resizeAnimation) {
            notchSize = updatedTarget
        }
        if let delegate = AppDelegate.shared {
            delegate.ensureWindowSize(
                addShadowPadding(to: updatedTarget, isMinimalistic: Defaults[.enableMinimalisticUI]),
                animated: true,
                force: false
            )
        }
    }
    
    private func setupDetectorObserver() {
        // 1) Publisher for the user’s fullscreen detection setting
        let enabledPublisher = Defaults
            .publisher(.enableFullscreenMediaDetection)
            .map(\.newValue)

        // 2) For each non‑nil screen name, map to a Bool publisher for that screen's status
        let statusPublisher = $screen
            .compactMap { $0 }
            .removeDuplicates()
            .map { screenName in
                self.detector.$fullscreenStatus
                    .map { $0[screenName] ?? false }
                    .removeDuplicates()
            }
            .switchToLatest()

        // 3) Combine enabled & status, animate only on changes
        Publishers.CombineLatest(statusPublisher, enabledPublisher)
            .map { status, enabled in enabled && status }
            .removeDuplicates()
            .receive(on: RunLoop.main)
            .sink { [weak self] shouldHide in
                withAnimation(.smooth) {
                    self?.hideOnClosed = shouldHide
                }
            }
            .store(in: &cancellables)
    }
    
    // Computed property for effective notch height
    var effectiveClosedNotchHeight: CGFloat {
        let currentScreen = NSScreen.screen(named: screen)
        let noNotchAndFullscreen = hideOnClosed && (currentScreen?.safeAreaInsets.top ?? 0 <= 0 || currentScreen == nil)
        return noNotchAndFullscreen ? 0 : closedNotchSize.height
    }

    func isMouseHovering(position: NSPoint = NSEvent.mouseLocation) -> Bool {
        let screenFrame = getScreenFrame(screen)
        if let frame = screenFrame {
            
            let baseY = frame.maxY - notchSize.height
            let baseX = frame.midX - notchSize.width / 2
            
            return position.y >= baseY && position.x >= baseX && position.x <= baseX + notchSize.width
        }
        
        return false
    }

    func open(target: NotchViews? = nil) {
        // Chosen before sizing, so the notch opens at the height of that tab.
        if let target {
            coordinator.currentView = target
        } else if notchState == .closed {
            coordinator.selectOpenDestination()
        }
        let targetSize = calculateDynamicNotchSize()

        if notchState == .closed {
            let frontmost = NSWorkspace.shared.frontmostApplication
            let isAtoll = frontmost?.processIdentifier == NSRunningApplication.current.processIdentifier
            appToRestoreOnClose = isAtoll ? nil : frontmost
        }

        let applyWindowResize: () -> Void = {
            guard let delegate = AppDelegate.shared else { return }
            delegate.ensureWindowSize(
                addShadowPadding(to: targetSize, isMinimalistic: Defaults[.enableMinimalisticUI]),
                animated: false,
                force: true
            )
        }

        if Thread.isMainThread {
            applyWindowResize()
        } else {
            DispatchQueue.main.async(execute: applyWindowResize)
        }

        notchSize = targetSize
        notchState = .open

        NotchSeekKeyMonitor.shared.start(owner: seekMonitorOwner)

        // Force music information update when notch is opened
        MusicManager.shared.forceUpdate()
    }
    
    private func calculateDynamicNotchSize() -> CGSize {
        let baseSize = Defaults[.enableMinimalisticUI] ? minimalisticOpenNotchSize(isDynamicIslandMode: shouldUseDynamicIslandMode(for: screen)) : openNotchSize

        // Always resolved as if open, because that is what every caller is
        // asking for. `open()` calls this to find the size to expand *to*, and
        // it runs before `notchState` flips -- reading the live state there
        // answered for the closed notch and opened the calendar at the short
        // height, leaving the month grid clipped until some later event
        // recomputed it. Every other caller guards on `.open` already.
        return notchTabContentSize(
            from: baseSize,
            view: coordinator.currentView,
            isNotchOpen: true,
            closedNotchHeight: effectiveClosedNotchHeight
        )
    }

    func close() {
        isAddingTodo = false
        returnKeyboardFocusIfNeeded()
        let targetSize = getClosedNotchSize(screen: screen)
        notchSize = targetSize
        // Usually unchanged; an unconditional set publishes and makes SwiftUI
        // update the whole notch an extra time at the start of every close.
        if closedNotchSize != targetSize { closedNotchSize = targetSize }
        notchState = .closed
        NotchSeekKeyMonitor.shared.stop(owner: seekMonitorOwner)
        resetScrollGestureSuppression()
        resetAutoCloseSuppression()

        // Set the current view to shelf if it contains files and the user enables openShelfByDefault
        // Otherwise, if the user has not enabled openLastShelfByDefault, set the view to home
        if coordinator.selectedOpenDestination.isFixed {
            return
        }
        if !ShelfStateViewModel.shared.isEmpty && Defaults[.openShelfByDefault] && !Defaults[.enableMinimalisticUI] {
            coordinator.currentView = .shelf
        } else if !coordinator.openLastTabByDefault {
            coordinator.currentView = .home
        }
    }

    /// A typing tab made the notch key, and the notch activates Atoll. Hand both back to
    /// the app that was in front, so a full-screen app doesn't keep its title bar and
    /// the menu bar revealed (#386). Nothing happens if the user moved on to another window,
    /// or if Atoll itself (Settings) was in front.
    private func returnKeyboardFocusIfNeeded() {
        guard Thread.isMainThread else {
            DispatchQueue.main.async { [weak self] in self?.returnKeyboardFocusIfNeeded() }
            return
        }
        let app = appToRestoreOnClose
        appToRestoreOnClose = nil
        guard let app, !app.isTerminated,
              let keyWindow = NSApp.keyWindow as? DynamicIslandWindow,
              keyWindow.notchViewModel === self
        else { return }

        if NSApp.isActive {
            NSApp.yieldActivation(to: app)
        }
        app.activate()
    }

    func closeForLockScreen() {
        let targetSize = getClosedNotchSize(screen: screen)
        withAnimation(.none) {
            notchSize = targetSize
            closedNotchSize = targetSize
            notchState = .closed
            isAddingTodo = false
            NotchSeekKeyMonitor.shared.stop(owner: seekMonitorOwner)
            resetScrollGestureSuppression()
            resetAutoCloseSuppression()
        }
    }

    private var helloCloseScheduled = false

    func closeHello() {
        guard !helloCloseScheduled else { return }
        helloCloseScheduled = true
        DispatchQueue.main.asyncAfter(deadline: .now() + 3.5) { [weak self] in
            guard let self else { return }
            self.coordinator.firstLaunch = false
            withAnimation(self.animationLibrary.animation) {
                self.close()
            }
        }
    }
    
    func toggleCameraPreview() {
        if isRequestingAuthorization {
            return
        }

        switch webcamManager.authorizationStatus {
        case .authorized:
            if webcamManager.isSessionRunning {
                webcamManager.stopSession()
                isCameraExpanded = false
            } else if webcamManager.cameraAvailable {
                webcamManager.startSession()
                isCameraExpanded = true
            }

        case .denied, .restricted:
            DispatchQueue.main.async {
                NSApp.setActivationPolicy(.regular)
                NSApp.activate(ignoringOtherApps: true)

                let alert = NSAlert()
                alert.messageText = String(localized: "Camera Access Required")
                alert.informativeText = String(localized: "Please allow camera access in System Settings.")
                alert.addButton(withTitle: String(localized: "OK"))
                alert.runModal()

                NSApp.setActivationPolicy(.accessory)
                NSApp.deactivate()
            }

        case .notDetermined:
            isRequestingAuthorization = true
            webcamManager.checkAndRequestVideoAuthorization()
            DispatchQueue.main.asyncAfter(deadline: .now() + 2) {
                self.isRequestingAuthorization = false
            }

        default:
            break
        }
    }
}

