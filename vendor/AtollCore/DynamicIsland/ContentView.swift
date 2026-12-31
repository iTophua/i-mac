/*
 * Atoll (DynamicIsland)
 * Copyright (C) 2024-2026 Atoll Contributors
 *
 * Originally from boring.notch project
 * Modified and adapted for Atoll (DynamicIsland)
 * See NOTICE for details.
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

import AVFoundation
import Combine
import Defaults
import Foundation
import KeyboardShortcuts
import SwiftUI
import SwiftUIIntrospect
import AtollExtensionKit
#if canImport(AppKit)
import AppKit
#elseif canImport(UIKit)
import UIKit
#endif

/// 水平拖动收起态灵动岛时的过程状态
private struct IslandHorizontalDragState {
    let screen: NSScreen
    /// 按下时的指针 x（屏幕坐标）
    let startMouseX: CGFloat
    /// 按下时窗口中心相对屏幕中线的位移
    let startOffset: CGFloat
    var moved: Bool
}

@MainActor
struct ContentView: View {
    @Default(.pinnedLyricContext) private var pinnedLyricContext
    @Default(.pinLyricsWhenClosed) private var pinLyricsWhenClosed
    @Default(.enableLyrics) private var enableLyrics
    @Default(.islandBackgroundStyle) private var islandBackgroundStyle
    // 两侧宽度：对称 / 按内容。@Default 让 body 跟着重算表面形状和悬停区
    @Default(.islandWidthSymmetricWings) private var islandWidthSymmetricWings
    // 尺寸编辑器的增量：这里只用来让 body 随拖宽 / 拖高重算 `dynamicNotchSize`
    // （它读 `notchTabContentSize`，那处才是真正加偏移的地方）
    @Default(.islandSizeWidthOffset) private var islandSizeWidthOffset
    @Default(.islandSizeHeightOffset) private var islandSizeHeightOffset
    // 显示组：允许水平拖动 / 空闲时隐藏（每块屏记一个水平位移，dragging 时实时挪窗口）
    @Default(.islandAllowHorizontalDrag) private var islandAllowHorizontalDrag
    @Default(.islandHideWhenIdle) private var islandHideWhenIdle
    @Default(.islandHorizontalOffsets) private var islandHorizontalOffsets
    @EnvironmentObject var vm: DynamicIslandViewModel
    @EnvironmentObject var webcamManager: WebcamManager

    @ObservedObject var coordinator = DynamicIslandViewCoordinator.shared
    @ObservedObject var musicManager = MusicManager.shared
    @ObservedObject var timerManager = TimerManager.shared
    @ObservedObject var reminderManager = ReminderLiveActivityManager.shared
    @ObservedObject var batteryModel = BatteryStatusViewModel.shared
    @ObservedObject var recordingManager = ScreenRecordingManager.shared
    @ObservedObject var privacyManager = PrivacyIndicatorManager.shared
    @ObservedObject var doNotDisturbManager = DoNotDisturbManager.shared
    @ObservedObject var lockScreenManager = LockScreenManager.shared
    @ObservedObject private var networkConnectivityManager = NetworkConnectivityManager.shared
    @ObservedObject private var menuBarLayout = MenuBarLayout.shared
    /// Width of the closed-notch content, measured so its left edge can be
    /// compared against the frontmost app's menus. Only the *size* is read --
    /// the offset that follows does not change it, so there is no feedback.
    @State private var closedContentWidth: CGFloat = 0
    /// Whether this view holds one of `MenuBarLayout`'s tracking counts.
    @State private var isTrackingMenuBar = false
    /// Closed content width that menu-bar placement is decided on; see
    /// `recordClosedContentWidth`.
    @State private var closedPlacementWidth: CGFloat = 0
    /// Whether the closed activity can gather its wings on one side.
    @State private var closedWingsGatherable = false
    // iMac：收起态的翅膀（常驻图标 / 当前歌词，见 IslandClosedWingLayout）
    /// 两只翅膀的尺子：想占多宽、最窄多宽、此刻画出来多宽（见 `IslandWingMetrics`）。
    /// 落位只看前两把——它们不随限宽变，不然「限宽 → 落位 → 又限宽」会来回抖
    @State private var islandWingMetrics = IslandWingMetrics.zero
    /// 翅膀这一刻有没有内容（不管此刻放没放得下）：菜单要为它一直量着，见 `needsMenuBarTracking`
    @ObservedObject private var islandWings = IslandWings.shared
    /// iMac：音乐与 Agent 同时进行时谁占主岛（主岛归 Agent 时收起态不画音乐中心）
    @ObservedObject private var compactCoexist = IslandCompactCoexistence.shared
    /// 上游此刻显示的是不是「空着的刘海」（没有别的实时活动）
    @State private var islandNotchIsIdle = false
    /// 上游内容自己的宽（不含翅膀），见 `recordClosedCoreWidth`
    @State private var islandCoreWidth: CGFloat = 0
    @ObservedObject var capsLockManager = CapsLockManager.shared
    @ObservedObject var extensionLiveActivityManager = ExtensionLiveActivityManager.shared
    @ObservedObject var extensionNotchExperienceManager = ExtensionNotchExperienceManager.shared
    @ObservedObject var localSendService = LocalSendService.shared
    @State private var downloadManager = DownloadManager.shared
    @ObservedObject var shelfState = ShelfStateViewModel.shared
    /// iMac：投放大厅（拖着文件进来时暂存页签换成的样子）。出没会改暂存页签要的高宽，body 得跟着重算
    @ObservedObject private var islandDropLobby = IslandDropLobby.shared
    
    @Default(.tabBarPosition) var tabBarPosition
    @Default(.enableReminderLiveActivity) var enableReminderLiveActivity
    @Default(.enableTimerFeature) var enableTimerFeature
    @Default(.timerDisplayMode) var timerDisplayMode
    @Default(.enableHorizontalMusicGestures) var enableHorizontalMusicGestures
    @Default(.reminderPresentationStyle) var reminderPresentationStyle
    @Default(.timerShowsCountdown) var timerShowsCountdown
    @Default(.timerShowsProgress) var timerShowsProgress
    @Default(.timerProgressStyle) var timerProgressStyle
    @Default(.timerIconColorMode) var timerIconColorMode
    @Default(.timerSolidColor) var timerSolidColor
    @Default(.timerPresets) var timerPresets
    @Default(.showCapsLockLabel) var showCapsLockLabel
    @Default(.capsLockIndicatorTintMode) var capsLockTintMode
    @Default(.enableDoNotDisturbDetection) var enableDoNotDisturbDetection
    @Default(.showDoNotDisturbIndicator) var showDoNotDisturbIndicator
    @Default(.enableScreenRecordingDetection) var enableScreenRecordingDetection
    @Default(.showRecordingIndicator) var showRecordingIndicator
    @Default(.recordingHoverStyle) var recordingHoverStyle
    @Default(.recordingControlMode) var recordingControlMode
    @Default(.enableCapsLockIndicator) var enableCapsLockIndicator
    @Default(.enableExtensionLiveActivities) var enableExtensionLiveActivities
    @Default(.showStandardMediaControls) var showStandardMediaControls
    @Default(.externalDisplayStyle) var externalDisplayStyle
    @Default(.hideNonNotchUntilHover) var hideNonNotchUntilHover
    @Default(.openFullNotchFromHidden) var openFullNotchFromHidden
    
    // Battery settings reactivity
    @Default(.showPowerStatusNotifications) var showPowerStatusNotifications
    @Default(.showChargingBatteryHUD) var showChargingBatteryHUD
    @Default(.showLowBatteryHUD) var showLowBatteryHUD
    @Default(.showFullBatteryHUD) var showFullBatteryHUD
    @Default(.showOnAllDisplays) var showOnAllDisplays
    @Default(.lowBatteryHUDStyle) var lowBatteryHUDStyle
    @Default(.fullBatteryHUDStyle) var fullBatteryHUDStyle
    
    // Dynamic sizing based on view type and graph count with smooth transitions
    var dynamicNotchSize: CGSize {
        let baseSize = Defaults[.enableMinimalisticUI] ? minimalisticOpenNotchSize(isDynamicIslandMode: isDynamicIslandMode) : openNotchSize

        if isConnectivityHUDVisible,
           let connectivitySize = NetworkConnectivityHUDMetrics.size(
               for: networkConnectivityManager.hudState,
               closedNotchSize: vm.closedNotchSize,
               effectiveClosedNotchHeight: vm.effectiveClosedNotchHeight
           ) {
            return connectivitySize
        }
        
        // When inline sneak peek is active in closed notch, use the wider inline width
        // so the outer maxWidth frame doesn't clip the expanded content
        let airPodsListeningModeSneakActive = vm.notchState == .closed
            && coordinator.sneakPeek.show
            && coordinator.sneakPeek.type == .bluetoothAudio
            && coordinator.sneakPeek.value < 0
            && AirPodsListeningMode.fromHUDSymbol(coordinator.sneakPeek.icon) != nil
        let inlineSneakPeekActive = vm.notchState == .closed
            && (
                coordinator.expandingView.show
                    && (coordinator.expandingView.type == .music || coordinator.expandingView.type == .timer)
                    && Defaults[.sneakPeekStyles] == .inline
                || airPodsListeningModeSneakActive
            )
            && Defaults[.enableSneakPeek]
        if inlineSneakPeekActive {
            let inlineWidth: CGFloat = airPodsListeningModeSneakActive
                ? InlineHUD.airPodsListeningModeWidth(
                    closedNotchWidth: vm.closedNotchSize.width,
                    gestureProgress: gestureProgress,
                    minimalistic: Defaults[.enableMinimalisticUI]
                ) + notchHorizontalPadding * 2
                : 460
            return CGSize(width: max(baseSize.width, inlineWidth), height: baseSize.height)
        }

        if let size = recordingHUDLayout.size(
            closedNotchSize: vm.closedNotchSize,
            effectiveClosedNotchHeight: vm.effectiveClosedNotchHeight
        ) {
            return size
        }
        
        // Handle battery HUD expansion sizing
        if vm.notchState == .closed && 
           coordinator.expandingView.show && 
           coordinator.expandingView.type == .battery &&
           isBatteryHUDVisibleOnCurrentScreen {
            
            if let kind = batteryModel.activeTemporaryHUDKind {
                let style: BatteryNotificationStyle = {
                    switch kind {
                    case .charging: return .compact
                    case .lowBattery: return Defaults[.lowBatteryHUDStyle]
                    case .fullBattery: return Defaults[.fullBatteryHUDStyle]
                    }
                }()
                
                let hudSize = kind.hudSize(
                    style: style,
                    closedNotchWidth: vm.closedNotchSize.width,
                    baseHeight: vm.effectiveClosedNotchHeight
                )
                return CGSize(
                    width: hudSize.width + closedHUDWindowAllowance.width,
                    height: hudSize.height + closedHUDWindowAllowance.height
                )
            }
        }
        
        return notchTabContentSize(
            from: baseSize,
            view: coordinator.currentView,
            isNotchOpen: vm.notchState == .open,
            closedNotchHeight: vm.effectiveClosedNotchHeight
        )
    }
    

    @State private var hoverTask: Task<Void, Never>?
    @State private var isHovering: Bool = false
    /// 水平拖动收起态灵动岛的过程状态（nil = 没在拖）
    @State private var islandHorizontalDrag: IslandHorizontalDragState?
    @State private var isDraggingIslandHorizontally = false
    /// 刚松手的时间：防止拖完那一下被当成点击展开
    @State private var lastIslandDragEnd = Date.distantPast
    @State private var lastHapticTime: Date = Date()
    @State private var hoverClickMonitor: Any?
    @State private var hoverClickLocalMonitor: Any?
    @State private var hiddenEdgeHoverPollingTask: Task<Void, Never>?
    @State private var fullscreenPointerMonitor: Any?
    @State private var retainedHoverExitWatchdogTask: Task<Void, Never>?
    @State private var retainedHoverExitWatchdogGeneration: Int = 0
    @State private var isHoveringClosedMusicWaveformControl: Bool = false

    @State private var gestureProgress: CGFloat = .zero
    @State private var skipGestureActiveDirection: MusicManager.SkipDirection?
    @State private var isMusicControlWindowVisible = false
    @State private var pendingMusicControlTask: Task<Void, Never>?
    @State private var musicControlHideTask: Task<Void, Never>?
    @State private var musicControlVisibilityDeadline: Date?
    @State private var isMusicControlWindowSuppressed = false
    @State private var hasPendingMusicControlSync = false
    @State private var pendingMusicControlForceRefresh = false
    @State private var musicControlSuppressionTask: Task<Void, Never>?

    @State private var haptics: Bool = false

    @Namespace var albumArtNamespace

    @Default(.useMusicVisualizer) var useMusicVisualizer
    @Default(.selectedVisualizer) private var selectedVisualizer
    @Default(.musicControlWindowEnabled) var musicControlWindowEnabled
    @Default(.showNotHumanFace) var showNotHumanFace
    @Default(.useModernCloseAnimation) var useModernCloseAnimation
    @Default(.notchAnimationSpeed) private var notchAnimationSpeed
    // iMac：展开 / 收起的弹动幅度（轻微 / 常规 / 弹动）——决定下面那两根弹簧的阻尼
    @Default(.islandNotchBounce) private var notchBounce
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Default(.enableMinimalisticUI) var enableMinimalisticUI

    private static let musicControlLogFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.dateFormat = "HH:mm:ss.SSS"
        return formatter
    }()

    private func logMusicControlEvent(_ message: String) {
#if DEBUG
        let timestamp = Self.musicControlLogFormatter.string(from: Date())
        print("[MusicControl] \(timestamp): \(message)")
#endif
    }

    private func runAfter(_ delay: TimeInterval, _ action: @escaping @Sendable @MainActor () -> Void) {
        guard delay >= 0 else { return }
        Task { @MainActor in
            let nanoseconds = UInt64(delay * 1_000_000_000)
            try? await Task.sleep(nanoseconds: nanoseconds)
            action()
        }
    }

    private func requestMusicControlWindowSyncIfHidden(forceRefresh: Bool = false, delay: TimeInterval = 0) {
        guard !isMusicControlWindowVisible else { return }
        enqueueMusicControlWindowSync(forceRefresh: forceRefresh, delay: delay)
    }
    private var dynamicNotchResizeAnimation: Animation? {
        nil
    }
    
    private let zeroHeightHoverPadding: CGFloat = 10
    private let musicControlPauseGrace: TimeInterval = 5
    private let musicControlResumeDelay: TimeInterval = 0.24

    // MARK: - Tab switch direction for smooth transitions
    
    private var tabSwitchTransition: AnyTransition {
        if reduceMotion {
            return .opacity
        }
        if coordinator.tabSwitchForward {
            return .asymmetric(
                insertion: .move(edge: .trailing).combined(with: .opacity),
                removal: .move(edge: .leading).combined(with: .opacity)
            )
        } else {
            return .asymmetric(
                insertion: .move(edge: .leading).combined(with: .opacity),
                removal: .move(edge: .trailing).combined(with: .opacity)
            )
        }
    }
    
    private var standardMediaControlsActive: Bool {
        showStandardMediaControls && !enableMinimalisticUI
    }

    private var closedMusicContentEnabled: Bool {
        enableMinimalisticUI || showStandardMediaControls
    }

    private var isMusicHUDDeferredAfterUnlock: Bool {
        lockScreenManager.shouldDelayPostUnlockMusicHUD
    }

    private var interactionsEnabled: Bool {
        !lockScreenManager.isLocked
    }

    private var isIslandMode: Bool {
        isDynamicIslandMode
    }

    private var notchHorizontalPadding: CGFloat {
        guard vm.notchState == .open else {
            return activeCornerRadiusInsets.closed.bottom
        }
        if Defaults[.cornerRadiusScaling] {
            return activeCornerRadiusInsets.opened.top - 5
        }
        return activeCornerRadiusInsets.opened.bottom - 5
    }

    private var bodyHoverAreaPadding: CGFloat {
        if vm.notchState == .open && Defaults[.extendHoverArea] {
            return 0
        }
        return vm.effectiveClosedNotchHeight == 0 ? zeroHeightHoverPadding : 0
    }

    private var notchBottomPadding: CGFloat {
        currentShadowPadding + bodyHoverAreaPadding
    }

    private var pillTopOffset: CGFloat {
        isIslandMode ? dynamicIslandTopOffset : 0
    }

    private func closedMusicPairingEligible(hasActiveMusicSnapshot: Bool) -> Bool {
        isClosedMusicPairingEligible(
            notchState: vm.notchState,
            hasActiveMusicSnapshot: hasActiveMusicSnapshot,
            musicLiveActivityEnabled: coordinator.musicLiveActivityEnabled,
            closedMusicContentEnabled: closedMusicContentEnabled,
            hideOnClosed: vm.hideOnClosed,
            isLocked: lockScreenManager.isLocked,
            isDeferredAfterUnlock: isMusicHUDDeferredAfterUnlock
        )
    }

    private var closedLiveActivitySwapTransition: AnyTransition {
        .asymmetric(
            insertion: .opacity
                .combined(with: .scale(scale: 0.965, anchor: .center))
                .animation(.spring(response: 0.34, dampingFraction: 0.88)),
            removal: .opacity
                .combined(with: .scale(scale: 0.92, anchor: .center))
                .animation(.smooth(duration: 0.22))
        )
    }
    
    // Use minimalistic corner radius ONLY when opened, keep normal when closed
    private var activeCornerRadiusInsets: (opened: (top: CGFloat, bottom: CGFloat), closed: (top: CGFloat, bottom: CGFloat)) {
        if enableMinimalisticUI {
            // Keep normal closed corner radius, use minimalistic when opened
            return (opened: minimalisticCornerRadiusInsets.opened, closed: cornerRadiusInsets.closed)
        }
        return cornerRadiusInsets
    }
    
    private var currentShadowPadding: CGFloat {
        notchShadowPaddingValue(isMinimalistic: enableMinimalisticUI)
    }

    private var currentNotchShape: NotchShape {
        let scaledOpen = vm.notchState == .open && Defaults[.cornerRadiusScaling]
        let topRadius = scaledOpen ? activeCornerRadiusInsets.opened.top : activeCornerRadiusInsets.closed.top
        // iMac：展开态底边用更圆润的大圆角（36）；收起仍按 closed.bottom
        let bottomRadius = scaledOpen ? expandedNotchBottomCornerRadius : activeCornerRadiusInsets.closed.bottom
        return NotchShape(topCornerRadius: topRadius, bottomCornerRadius: bottomRadius)
    }

    /// Whether the current screen should render as a Dynamic Island pill
    /// rather than the standard notch shape. Always false on physical notch screens.
    private var isDynamicIslandMode: Bool {
        shouldUseDynamicIslandMode(for: currentScreenName)
    }

    private var currentScreenName: String {
        vm.screen ?? coordinator.selectedScreen
    }

    /// The screen this notch is drawn on.
    private var currentScreen: NSScreen? {
        NSScreen.screen(named: currentScreenName)
    }

    /// Whether the current screen lacks a physical notch.
    private var isNonNotchScreen: Bool {
        guard let screen = currentScreen else {
            return true
        }
        return screen.safeAreaInsets.top <= 0
    }

    /// Whether the global sneak peek is visible on this specific screen.
    private var isSneakPeekVisibleOnCurrentScreen: Bool {
        guard coordinator.sneakPeek.show else { return false }
        guard Defaults[.showOnAllDisplays] else { return true }
        guard let targetScreenName = coordinator.sneakPeek.targetScreenName else { return true }
        return currentScreenName == targetScreenName
    }

    /// Whether the notch/island should hide off-screen when closed on a non-notch display.
    /// Temporarily reveals the notch when a sneakPeek HUD (volume, brightness, music, etc.) is active.
    private var shouldHideUntilHover: Bool {
        hideNonNotchUntilHover
            && isNonNotchScreen
            && vm.notchState == .closed
            && !isSneakPeekVisibleOnCurrentScreen
            && !isConnectivityHUDVisible
    }

    private var isConnectivityHUDVisible: Bool {
        NetworkConnectivityHUDMetrics.isPresented(
            state: networkConnectivityManager.hudState,
            notchState: vm.notchState,
            hideOnClosed: vm.hideOnClosed,
            isLocked: lockScreenManager.isLocked
        )
    }

    /// Whether hovering reveals the hidden closed notch. With "Open the full notch
    /// when hovered" it stays hidden until hover opens it, so the small notch is
    /// never shown first (#577).
    private var isRevealedByHover: Bool {
        isHovering && !(openFullNotchFromHidden && Defaults[.openNotchOnHover])
    }

    /// Whether the fallback top-edge hover detector should run.
    /// This is only needed when the notch is fully hidden off-screen and
    /// regular `.onHover` hit-testing may not trigger reliably.
    private var shouldUseHiddenEdgeHoverPolling: Bool {
        // iMac：空闲时隐藏的岛体是透明的，命中测试不可靠——同样用指针位置轮询把悬停找回来
        (shouldHideUntilHover || isIslandIdleHidden) && !lockScreenManager.isLocked
    }
    
    /// Whether the LocalSend live activity should be shown
    private var localSendLiveActivityActive: Bool {
        localSendService.isSending || 
        localSendService.transferState == .completed ||
        isLocalSendFailedOrRejected
    }
    
    private var isLocalSendFailedOrRejected: Bool {
        if case .failed = localSendService.transferState { return true }
        if case .rejected = localSendService.transferState { return true }
        return false
    }

    /// Pill shape for Dynamic Island mode with animated corner radius transitions.
    private var currentPillShape: DynamicIslandPillShape {
        let radius: CGFloat
        if vm.notchState == .open {
            radius = enableMinimalisticUI
                ? minimalisticCornerRadiusInsets.opened.top
                : dynamicIslandPillCornerRadiusInsets.opened
        } else {
            // Use half the closed height for a true capsule shape
            radius = max(vm.closedNotchSize.height / 2, dynamicIslandPillCornerRadiusInsets.closed.standard)
        }
        return DynamicIslandPillShape(cornerRadius: radius)
    }

    private var isBatteryHUDVisibleOnCurrentScreen: Bool {
        guard coordinator.expandingView.show, coordinator.expandingView.type == .battery else { return false }
        guard showPowerStatusNotifications else { return false }
        guard batteryModel.activeTemporaryHUDKind != nil else { return false }
        if showOnAllDisplays { return true }
        guard let targetScreenName = batteryModel.activeTemporaryHUDTargetScreenName else { return true }
        return currentScreenName == targetScreenName
    }

    private var isCurrentScreenExpansionVisible: Bool {
        guard coordinator.expandingView.show else { return false }
        if coordinator.expandingView.type == .battery {
            return isBatteryHUDVisibleOnCurrentScreen
        }
        return true
    }

    private var currentScreenExpansionType: SneakContentType? {
        isCurrentScreenExpansionVisible ? coordinator.expandingView.type : nil
    }

    private var hasActiveMusicSnapshotForClosedPairing: Bool {
        if musicManager.isPlaying { return true }

        let hasMusicMetadata = !musicManager.songTitle.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            || !musicManager.artistName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        return !musicManager.isPlayerIdle && hasMusicMetadata
    }

    private var recordingLiveActivityVisibleOnClosedNotch: Bool {
        recordingHUDLayout.isVisible
    }

    private var recordingHUDLayout: RecordingHUDLayout {
        makeRecordingHUDLayout(
            notchState: vm.notchState,
            screenRecordingDetectionEnabled: enableScreenRecordingDetection,
            showRecordingIndicator: showRecordingIndicator,
            hideOnClosed: vm.hideOnClosed,
            isRecording: recordingManager.isRecording,
            closedMusicPairingEligible: closedMusicPairingEligible(
                hasActiveMusicSnapshot: hasActiveMusicSnapshotForClosedPairing
            ),
            recordingControlMode: recordingControlMode,
            canStopFromHUD: recordingManager.shouldShowStopControlsInHUD,
            enableMinimalisticUI: enableMinimalisticUI,
            recordingHoverStyle: recordingHoverStyle,
            suppressHoverExpansion: recordingManager.isScreenSharingAppActive,
            expanded: isHovering
        )
    }

    private var recordingHUDDefaultExpandedOnHover: Bool {
        recordingHUDLayout.showsDefaultExpansion
    }

    private var recordingHUDInlineExpandedOnHover: Bool {
        recordingHUDLayout.showsInlineExpansion
    }

    private var recordingHUDExtraWidth: CGFloat {
        recordingHUDLayout.extraWidth
    }

    private var recordingHUDExtraHeight: CGFloat {
        recordingHUDLayout.extraHeight
    }

    private var displayedBatteryHUDLevel: Int {
        let resolvedLevel = batteryModel.activeTemporaryHUDLevelOverride
            ?? Int(batteryModel.levelBattery.rounded())
        return min(max(resolvedLevel, 0), 100)
    }

    private var displayedBatteryHUDUsesLowPowerMode: Bool {
        batteryModel.activeTemporaryHUDLowPowerModeOverride ?? batteryModel.isInLowPowerMode
    }


    private var activeClosedBatterySurfaceShape: AnyShape? {
        guard vm.notchState == .closed else { return nil }
        guard isBatteryHUDVisibleOnCurrentScreen else { return nil }
        guard let kind = batteryModel.activeTemporaryHUDKind else { return nil }

        if isDynamicIslandMode {
            let radius = dynamicIslandPillCornerRadiusInsets.opened
            return AnyShape(DynamicIslandPillShape(cornerRadius: radius))
        } else {
            let topRadius = activeCornerRadiusInsets.closed.top
            let bottomRadius: CGFloat = {
                switch resolvedBatteryNotificationStyle(for: kind) {
                case .compact:
                    return activeCornerRadiusInsets.closed.bottom
                case .standard:
                    return kind == .fullBattery ? 36 : 40
                }
            }()
            return AnyShape(NotchShape(topCornerRadius: topRadius, bottomCornerRadius: bottomRadius))
        }
    }

    private var activeClosedRecordingSurfaceShape: AnyShape? {
        guard recordingHUDDefaultExpandedOnHover else { return nil }

        if isDynamicIslandMode {
            return AnyShape(DynamicIslandPillShape(cornerRadius: dynamicIslandPillCornerRadiusInsets.opened))
        }

        return AnyShape(
            NotchShape(
                topCornerRadius: activeCornerRadiusInsets.closed.top,
                bottomCornerRadius: 40
            )
        )
    }

    private func resolvedBatteryNotificationStyle(for kind: BatteryTemporaryHUDKind) -> BatteryNotificationStyle {
        switch kind {
        case .charging:
            return .compact
        case .lowBattery:
            return lowBatteryHUDStyle
        case .fullBattery:
            return fullBatteryHUDStyle
        }
    }


    /// Resolves the clip/content shape per-screen: pill on non-notch screens
    /// when dynamic island mode is active, standard notch shape otherwise.
    private var resolvedClipShape: AnyShape {
        if isConnectivityHUDVisible {
            if isDynamicIslandMode {
                let radius: CGFloat = networkConnectivityManager.hudState == .noConnection ? 40 : 24
                return AnyShape(DynamicIslandPillShape(cornerRadius: radius))
            }
            let bottomRadius: CGFloat = networkConnectivityManager.hudState == .noConnection ? 40 : 20
            return AnyShape(
                NotchShape(
                    topCornerRadius: activeCornerRadiusInsets.closed.top,
                    bottomCornerRadius: bottomRadius
                )
            )
        }
        if let activeClosedRecordingSurfaceShape {
            return activeClosedRecordingSurfaceShape
        }
        if let activeClosedBatterySurfaceShape {
            return activeClosedBatterySurfaceShape
        }
        if isDynamicIslandMode {
            return islandWingSurface(currentPillShape)
        }
        return islandWingSurface(currentNotchShape)
    }

    /// iMac：收起态长了翅膀（常驻图标 / 当前歌词）时，整块表面只盖「中间 + 此刻实际长着的翅膀」
    /// （见 `IslandWingSurfaceShape`）；没长翅膀时就是上游原来的形状
    private func islandWingSurface<Base: Shape>(_ base: Base) -> AnyShape {
        guard vm.notchState == .closed, islandWingMetrics.renderedSpan > 0 else { return AnyShape(base) }
        return AnyShape(IslandWingSurfaceShape(
            base: AnyShape(base),
            coreWidth: islandCoreSlotWidth,
            leadingWing: islandWingMetrics.leading.rendered,
            trailingWing: islandWingMetrics.trailing.rendered,
            horizontalPadding: notchHorizontalPadding,
            placement: closedActivityPlacement,
            symmetricWings: islandWidthSymmetricWings
        ))
    }

    /// iMac：中间那一块在翅膀布局里占的宽，和 `IslandClosedWingLayout` 用同一个算式
    private var islandCoreSlotWidth: CGFloat {
        IslandClosedWingLayout.coreSlotWidth(
            natural: islandCoreWidth,
            coreMinWidth: closedMusicCenterWidth,
            reach: islandWingMetrics.renderedSpan / 2
        )
    }

    /// iMac：收起态主岛表面（中间 + 两侧翅膀 + 留边）从窗口中心往一侧最远到哪儿；
    /// 旁边的分离小岛从它外面开始摆，免得压住音乐封面 / 频谱 / 翅膀文字
    private var closedSurfaceHalfExtent: CGFloat {
        let layoutHalf = max(closedContentWidth, islandCoreSlotWidth + islandWingMetrics.renderedSpan) / 2
        return max(layoutHalf, max(vm.closedNotchSize.width, 96) / 2) + notchHorizontalPadding + 4
    }

    var body: some View {
        #if DEBUG
        // iMac 自测：把「鼠标在不在展开的岛上」的两个判定各留一份调用入口给自测通道
        //（`notch.board` name=lockcheck|<文件>）。闭包里拿的是这一回重算 body 时的状态，所以每次都重新挂
        let _ = registerDebugProbes()
        #endif
        return installRootLifecycleHandlers(on: rootBodyView)
    }

    private var isNotchShadowVisible: Bool {
        (vm.notchState == .open || isHovering) && Defaults[.enableShadow]
    }

    /// The notch's opaque black surface (plus the anti-gap fill above it) with
    /// the notch shadow. Laid out in the same frame as the clipped content.
    /// iMac：底色跟 `islandBackgroundStyle` 走（纯黑 / 毛玻璃 / 液态玻璃 / 仿液态）
    private var notchSilhouette: some View {
        IslandBackgroundSurface(shape: resolvedClipShape, style: islandBackgroundStyle)
            .padding(.top, isIslandMode ? 0 : notchTopScreenBleedAmount)
            .overlay(alignment: .top) {
                if !isIslandMode {
                    Rectangle()
                        .fill(.black)
                        .frame(height: notchTopScreenBleedAmount)
                }
            }
            .compositingGroup()
            .shadow(
                color: isNotchShadowVisible ? .black.opacity(vm.notchState == .open ? 0.42 : 0.6) : .clear,
                // A clear shadow still rasterizes and blurs the silhouette on
                // every frame; zero radius lets SwiftUI skip the blur pass.
                // iMac：展开态阴影收轻一点（半径 8 / 浓度 0.42），和收窄的底部留白配起来不再像一条灰边
                radius: isNotchShadowVisible
                    ? (vm.notchState == .open ? 8 : (Defaults[.cornerRadiusScaling] ? 10 : 5))
                    : 0
            )
    }

    /// iMac：刘海屏上主题内容要避开的高度。物理刘海占着屏幕顶边这一条（左右两侧那两截），
    /// 主题从这条下面淡入，那一条留岛体底色——选纯黑时就和刘海连成一体（外接屏 / 无刘海屏为 0）
    private var themeNotchAvoidHeight: CGFloat {
        guard !isIslandMode, let screen = currentScreen, screen.safeAreaInsets.top > 0 else { return 0 }
        return screen.safeAreaInsets.top
    }

    private var mainLayoutBase: some View {
        NotchLayout()
            .frame(alignment: .top)
            // Connectivity HUD metrics already describe the complete surface.
            // Applying the regular closed-notch inset here makes that surface
            // wider than both the root view and its NSWindow, clipping both sides.
            .padding(.horizontal, isConnectivityHUDVisible ? 0 : notchHorizontalPadding)
            .padding([.horizontal, .bottom], vm.notchState == .open ? 12 : 0)
            // iMac：展开态主题背景（岛体主题）。挂在裁剪之前，跟着刘海形状一起裁；收起时透明，露出岛体底色。
            // 主题画在底色之上，刘海屏上避开刘海那一条（两侧留底色）
            .background {
                IslandThemeBackdrop(isOpen: vm.notchState == .open, notchAvoidTop: themeNotchAvoidHeight)
            }
            // iMac：展开态散步吉祥物。挂在这一层（坐标 = 面板本身，含 12pt 内边距），
            // 跟着后面的 clipShape 一起裁，不会沿窗口宽度走出岛外
            .overlay {
                IslandMascotStrollHost()
            }
            .clipShape(resolvedClipShape)
            // iMac：量一下面板自己的框（裁剪形状所在的这一层），小锁按面板的右下角定位用
            .background {
                GeometryReader { geometry in
                    Color.clear
                        .onChange(of: geometry.frame(in: .global), initial: true) { _, frame in
                            islandPanelFrame = frame
                        }
                }
            }
            // Keep the anti-gap fill outside the clipped notch. The window sits
            // this far above screen.maxY, so placing the spacer after clipShape
            // leaves the notch's top corners anchored to the visible screen edge.
            .padding(.top, isIslandMode ? 0 : notchTopScreenBleedAmount)
            .overlay(alignment: .top) {
                if !isIslandMode {
                    Rectangle()
                        .fill(.black)
                        .frame(height: notchTopScreenBleedAmount)
                }
            }
            // The black surface and its shadow come from the bare silhouette.
            // Shadowing the composited notch instead re-rendered all of its
            // content offscreen on every frame the content changed, which held
            // open/close animations to 60 Hz on a 120 Hz display.
            .background { notchSilhouette }
            // Extra horizontal inset for Dynamic Island mode so the shadow
            // is not clipped by the outer frame constraint
            .padding(.horizontal, isIslandMode ? dynamicIslandShadowInset : 0)
            .padding(.bottom, isIslandMode ? dynamicIslandShadowInset : 0)
            .padding(.top, pillTopOffset)
            // iMac：小锁贴在展开面板的右下角外侧（对标 NookX）。挂在裁剪之外——面板形状会把它裁掉；
            // 但留在悬停和点击的判定范围之内：下面的 `islandHitShape` 把这颗圆并了进去，
            // 指针停在它上面根视图照样报「在岛上」，按钮也点得到
            .overlay(alignment: .bottomTrailing) {
                IslandLockOverlay { frame in
                    islandLockScreenFrame = islandScreenFrame(forGlobal: frame)
                }
                .padding(.trailing, islandLockTrailingInset)
                .padding(.bottom, islandLockBottomInset)
            }
            .accessibilityIdentifier("AtollNotch")
            .background {
                // 量一下悬停判定形状所在的框：小锁的定位（面板框到这一层多出来的量）从这里扣；
                // Debug 下 lockcheck 自测也读它
                GeometryReader { geometry in
                    Color.clear
                        .onChange(of: geometry.frame(in: .global), initial: true) { _, frame in
                            lockContainerFrame = frame
                            #if DEBUG
                            IslandBoardState.shared.debugHitShapeFrames[currentScreenName] = frame
                            #endif
                        }
                }
            }
    }

    private var configuredMainLayout: some View {
        let speed = notchAnimationSpeed.isFinite ? min(max(notchAnimationSpeed, 1), 2) : 1
        // iMac：展开 / 收起的弹簧——对标 NookX 实拍（约 0.1–0.2 秒弹开、带过冲再回弹）：
        // 响应收短到 0.3 左右，回弹量由设置里的「弹动幅度」定（轻微不过冲 / 常规一点 / 弹动更弹）
        let bounce = reduceMotion ? 1.0 : notchBounce.dampingFraction
        return mainLayoutBase
            .conditionalModifier(!useModernCloseAnimation) { view in
                let hoverAnimation = reduceMotion ? Animation.easeOut(duration: 0.15) : Animation.bouncy.speed(1.2 * speed)
                let notchStateAnimation = reduceMotion ? Animation.easeOut(duration: 0.15) : Animation.spring(response: 0.30, dampingFraction: bounce, blendDuration: 0).speed(speed)
                return view
                    .animation(hoverAnimation, value: isHovering)
                    .animation(notchStateAnimation, value: vm.notchState)
                    .animation(.smooth, value: gestureProgress)
                    .transition(.blurReplace.animation(reduceMotion ? .easeOut(duration: 0.15) : .interactiveSpring(dampingFraction: 1.2).speed(speed)))
            }
            .conditionalModifier(useModernCloseAnimation) { view in
                let hoverAnimation = reduceMotion ? Animation.easeOut(duration: 0.15) : Animation.bouncy.speed(1.2 * speed)
                let openAnimation = reduceMotion ? Animation.easeOut(duration: 0.15) : Animation.spring(response: 0.30, dampingFraction: bounce, blendDuration: 0).speed(speed)
                let closeAnimation = reduceMotion ? Animation.easeOut(duration: 0.15) : Animation.spring(response: 0.32, dampingFraction: bounce, blendDuration: 0).speed(speed)
                let notchAnimation = vm.notchState == .open ? openAnimation : closeAnimation
                return view
                    .animation(hoverAnimation, value: isHovering)
                    .animation(notchAnimation, value: vm.notchState)
                    .animation(.smooth, value: gestureProgress)
            }
            .conditionalModifier(interactionsEnabled) { view in
                view
                    .contentShape(islandHitShape)
                    .onHover { hovering in
                        handleHover(hovering)
                    }
                    .onTapGesture {
                        // iMac：刚拖完松手那一下别当成点击展开
                        guard Date().timeIntervalSince(lastIslandDragEnd) > 0.35 else { return }
                        guard !isConnectivityHUDVisible else { return }
                        guard !recordingOpenGestureLocked else { return }
                        if handleClosedMusicWaveformTapIfNeeded() {
                            return
                        }
                        // iMac：「点击展开」是和悬停展开并列的开关（都关了只能靠手势 / 快捷键）；
                        // 关掉它不影响点封面频谱上的播放 / 暂停
                        guard Defaults[.islandClickToExpand] else { return }
                        if vm.notchState == .closed && Defaults[.enableHaptics] {
                            triggerHapticIfAllowed()
                        }
                        openNotch()
                    }
                    .conditionalModifier(Defaults[.enableGestures]) { view in
                        view
                            .panGesture(direction: .down) { translation, phase in
                                handleDownGesture(translation: translation, phase: phase)
                            }
                            .panGesture(direction: .left) { translation, phase in
                                handleSkipGesture(direction: .forward, translation: translation, phase: phase)
                            }
                            .panGesture(direction: .right) { translation, phase in
                                handleSkipGesture(direction: .backward, translation: translation, phase: phase)
                            }
                    }
            }
            .conditionalModifier((Defaults[.closeGestureEnabled] || Defaults[.reverseScrollGestures]) && Defaults[.enableGestures] && interactionsEnabled) { view in
                view
                    .panGesture(direction: .up) { translation, phase in
                        handleUpGesture(translation: translation, phase: phase)
                    }
            }
            // iMac：允许水平拖动——收起态按住左右拖，窗口跟着走，松手才写偏好。
            // 用高优先级手势压过内层常驻的 panGesture（它 minimumDistance 0，会把外层 simultaneous 吃掉）；
            // minimumDistance 4 保证普通点击仍然落到 onTapGesture
            .conditionalModifier(islandAllowHorizontalDrag && interactionsEnabled && vm.notchState == .closed) { view in
                view
                    .highPriorityGesture(
                        DragGesture(minimumDistance: 4)
                            .onChanged { value in
                                handleIslandHorizontalDrag(value)
                            }
                            .onEnded { _ in
                                endIslandHorizontalDrag()
                            }
                    )
            }
            // Shadow bottom padding and hide-until-hover offset applied AFTER
            // interaction modifiers so .contentShape / .onHover only covers
            // the actual notch content, not the shadow clearance below it.
            .padding(.bottom, notchBottomPadding)
            .offset(y: shouldHideUntilHover && !isRevealedByHover
                ? -(vm.closedNotchSize.height + pillTopOffset + currentShadowPadding + 10)
                : 0
            )
            // Gathered wings: the whole surface moves so its middle stays on
            // the notch. Applied after the interaction modifiers, like the
            // offset above, so the hover and tap shape moves with it.
            .offset(x: closedSurfaceOffset)
            .animation(.smooth(duration: 0.25), value: closedSurfaceOffset)
            .onAppear(perform: {
                if coordinator.firstLaunch && !isConnectivityHUDVisible {
                    // Single open during first launch; closeHello() handles the timed close.
                    runAfter(1) {
                        openNotch()
                    }
                }
            })
            .onChange(of: vm.notchState) { _, newState in
                // Reset hover state when notch state changes
                if newState == .closed && isHovering {
                    withAnimation {
                        isHovering = false
                    }
                }
                if newState != .closed {
                    isHoveringClosedMusicWaveformControl = false
                    // iMac：拖动途中岛被别的路径展开（拖动手势随状态卸掉）——把当前位置记下来别丢
                    cancelIslandHorizontalDrag()
                }
                if newState == .closed {
                    stopRetainedHoverExitWatchdog()
                }
            }
            .onChange(of: vm.isBatteryPopoverActive) { _, newPopoverState in
                runAfter(0.1) {
                    if !newPopoverState && !isHovering && vm.notchState == .open && !shouldPreventAutoClose() {
                        vm.close()
                    }
                }
            }
            .onChange(of: vm.shouldRecheckHover) { _, _ in
                // Recheck hover state when popovers are closed
                runAfter(0.1) {
                    if vm.notchState == .open && !shouldPreventAutoClose() && !isHovering {
                        vm.close()
                    }
                }
            }
            .onReceive(NotificationCenter.default.publisher(for: .sharingDidFinish)) { _ in
                runAfter(0.1) {
                    if vm.notchState == .open && !isHovering && !shouldPreventAutoClose() {
                        vm.close()
                    }
                }
            }
            .onChange(of: coordinator.sneakPeek.show) { _, sneakPeekShowing in
                // When sneak peek finishes, check if user is still hovering and open notch if needed
                if !sneakPeekShowing {
                    runAfter(0.2) {
                        if isHovering && vm.notchState == .closed && !coordinator.isHoverOpenSuppressed {
                            openNotch()
                        }
                    }
                }
            }
            .sensoryFeedback(.alignment, trigger: haptics)
            // iMac：右键快切菜单（设置入口、展开方式、多屏、外接屏形态、外观…）。
            // 上游这里只有一项「设置」和一段注释掉的「编辑」（作者标了不管用）
            .contextMenu {
                IslandQuickMenu(viewModel: vm)
            }
            // 菜单是另一个窗口：鼠标移到菜单项上不能当成「移出刘海」把岛收了，否则展开态下
            // 菜单一出来岛就没了。NSMenu 开始 / 结束跟踪时各发一次通知（按文档是主菜单各发
            // 一次）；这里按层数记，子菜单如果也发同样配得平。通知万一没发出来就退回上游的
            // 行为：岛在菜单出来后收起，菜单本身照常可用
            .onReceive(NotificationCenter.default.publisher(for: NSMenu.didBeginTrackingNotification)) { _ in
                if menuTrackingDepth == 0 {
                    vm.setAutoCloseSuppression(true, token: menuTrackingToken)
                }
                menuTrackingDepth += 1
            }
            .onReceive(NotificationCenter.default.publisher(for: NSMenu.didEndTrackingNotification)) { _ in
                menuTrackingDepth = max(0, menuTrackingDepth - 1)
                if menuTrackingDepth == 0 {
                    vm.setAutoCloseSuppression(false, token: menuTrackingToken)
                    // 菜单开着期间指针可能已经离开刘海，关掉后补一次悬停复查
                    vm.shouldRecheckHover.toggle()
                }
            }
    }

    /// iMac：正在被跟踪的菜单层数
    @State private var menuTrackingDepth = 0
    @State private var menuTrackingToken = UUID()

    private var rootBodyView: some View {
        ZStack(alignment: .top) {
            configuredMainLayout
        }
        // iMac：空闲时隐藏——收起态空着的时候整块隐去（仍在原处接悬停和点击，鼠标移上来就回来）
        .opacity(isIslandIdleHidden ? 0 : 1)
        .animation(.smooth(duration: 0.22), value: isIslandIdleHidden)
        .frame(
            maxWidth: (dynamicNotchSize.width + (vm.notchState == .open ? 24 : 0) + (isDynamicIslandMode ? dynamicIslandShadowInset * 2 : 0)).rounded(),
            maxHeight: (dynamicNotchSize.height + (vm.notchState == .open ? 12 : 0) + (isIslandMode ? 0 : notchTopScreenBleedAmount) + (isDynamicIslandMode ? dynamicIslandTopOffset + dynamicIslandShadowInset * 2 : currentShadowPadding)).rounded(),
            alignment: .top
        )
        .animation(nil, value: vm.notchState)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .environmentObject(privacyManager)
        // iMac：投放大厅的拖放面。大厅开着的时候盖在岛的前面，范围和下面那个探测器一样宽（不比它更贪），
        // 只认文件拖动：悬停在哪一块、松手落在哪一块都由它报给 IslandDropLobby。大厅一收它就没了，
        // 平时不占任何事件
        .overlay {
            if islandDropLobby.isActive {
                IslandDropLobbySurface()
                    .frame(maxWidth: dynamicNotchSize.width + (vm.notchState == .open ? 24 : 0))
            }
        }
        .background(dragDetector)
        .environmentObject(vm)
        .environmentObject(webcamManager)
        // iMac：音乐与 Agent 同时进行——分离小岛 / 封面徽标（收起态才有）
        .overlay {
            IslandCompactCoexistOverlay(surfaceHalfWidth: closedSurfaceHalfExtent)
        }
        // iMac：「教学引导提示」那行小字：收起时在刘海下方，展开时在面板最底下
        .overlay {
            IslandTeachingTipOverlay()
        }
        // iMac：吉祥物（展开态在岛内底边散步 / 收起态顺绳垂下）
        .overlay {
            IslandMascotOverlay()
        }
        .onChange(of: isIslandIdleHidden, initial: true) { _, hidden in
            IslandIdleVisibility.shared.setHidden(hidden, for: currentScreenName)
        }
        .onChange(of: islandAllowHorizontalDrag) { _, enabled in
            if !enabled { cancelIslandHorizontalDrag() }
        }
        .onDisappear {
            IslandIdleVisibility.shared.clear(currentScreenName)
        }
    }

    /// iMac：小锁这一颗圆在 `mainLayoutBase` 那一层里的位置（见那儿的 overlay）。
    /// 展开态按面板自己的右下角定位（`islandPanelFrame`，裁剪形状所在的那一层）：圆心落在底角弧 45° 点
    /// 的正下方、圆的下半截探出面板底边 8pt——一半在面板里、一半探在外面，贴着弧（NookX 的样子）。
    /// 横向离面板右缘 `radius × (1 − cos 45°)`（弧在那里开始收；刘海形 `expandedNotchBottomCornerRadius`、
    /// 悬浮胶囊 `dynamicIslandPillCornerRadiusInsets.opened`）。挂着它的这一层（窗口留边、阴影带、胶囊的
    /// 阴影圈）比面板多出来的量从量到的两个框里扣掉，所以刘海屏 / 外接屏、胶囊 / 刘海形都在同一处。
    /// 以前按「阴影带 − 8」对着外层算，刘海屏整颗圆掉到面板外面、胶囊屏又整个在里面
    private var islandLockTrailingInset: CGFloat {
        let shadowInset = isIslandMode ? dynamicIslandShadowInset : 0
        if vm.notchState == .open {
            let extra = lockFramesMeasured ? max(0, lockContainerFrame.maxX - islandPanelFrame.maxX) : shadowInset + notchHorizontalPadding + 12
            return extra + islandLockCornerOffset + IslandLockOverlay.diameter / 2
        }
        // 和 `currentNotchShape` 同一个式子（那个形状的圆角是私有的，取不到）
        let shapeInset = isIslandMode ? 0
            : (vm.notchState == .open && Defaults[.cornerRadiusScaling]
               ? activeCornerRadiusInsets.opened.top
               : activeCornerRadiusInsets.closed.top)
        return shadowInset + shapeInset + 2
    }

    private var islandLockBottomInset: CGFloat {
        let shadowInset = isIslandMode ? dynamicIslandShadowInset : 0
        guard vm.notchState == .open else {
            return shadowInset + bodyHoverAreaPadding - 8
        }
        // 纵向：圆的下半截探到面板底边下面 8pt（刘海屏窗口底边离面板底边只有 10，再往下会被窗口裁掉）
        let extra = lockFramesMeasured ? max(0, lockContainerFrame.maxY - islandPanelFrame.maxY) : 0
        return extra - 8
    }

    /// 展开态底角弧 45° 点离面板右缘的距离
    private var islandLockCornerOffset: CGFloat {
        let radius = isIslandMode ? dynamicIslandPillCornerRadiusInsets.opened : expandedNotchBottomCornerRadius
        return radius * (1 - CGFloat(2.0.squareRoot()) / 2)
    }

    private var lockFramesMeasured: Bool {
        islandPanelFrame != .zero && lockContainerFrame != .zero
    }

    /// 面板自己的框（全局坐标）；小锁定位用
    @State private var islandPanelFrame: CGRect = .zero
    /// 挂小锁那一层的框（全局坐标）；小锁定位 + Debug 下 lockcheck 用
    @State private var lockContainerFrame: CGRect = .zero

    /// 悬停和点击的判定形状：面板自己的形状，并上露在面板外面的小锁圆钮（小锁不显示时就是面板的形状）
    private var islandHitShape: AnyShape {
        guard IslandLockOverlay.isVisible(notchOpen: vm.notchState == .open) else {
            return resolvedClipShape
        }
        return AnyShape(IslandNotchHitShape(
            base: resolvedClipShape,
            lockTrailingInset: islandLockTrailingInset,
            lockBottomInset: islandLockBottomInset
        ))
    }

    /// iMac：小锁圆钮在屏幕上的位置——它自己量出来报上来的
    @State private var islandLockScreenFrame: CGRect = .zero

    /// 「鼠标在不在岛上」的矩形复查里要把小锁算进去：这颗圆，往外放 2pt
    private var islandLockHitCircle: CGRect {
        guard IslandLockOverlay.isVisible(notchOpen: vm.notchState == .open), islandLockScreenFrame != .zero else {
            return .zero
        }
        return islandLockScreenFrame.insetBy(dx: -2, dy: -2)
    }

    private func isInsideIslandLockCircle(_ location: CGPoint) -> Bool {
        let circle = islandLockHitCircle
        guard circle != .zero else { return false }
        let dx = location.x - circle.midX
        let dy = location.y - circle.midY
        return dx * dx + dy * dy <= pow(circle.width / 2, 2)
    }

    /// SwiftUI 的全局坐标（这块窗口内容视图的左上角是原点，y 向下）换到屏幕坐标（y 向上）。
    /// 刘海窗口是无边框的，内容视图铺满窗口
    private func islandScreenFrame(forGlobal frame: CGRect) -> CGRect {
        guard let window = islandWindow else { return .zero }
        return CGRect(
            x: window.frame.minX + frame.minX,
            y: window.frame.maxY - frame.maxY,
            width: frame.width,
            height: frame.height
        )
    }

    private var islandWindow: DynamicIslandWindow? {
        NSApp.windows
            .compactMap { $0 as? DynamicIslandWindow }
            .first { $0.notchViewModel === vm }
    }

    #if DEBUG
    /// iMac 自测：给 lockcheck 留的两个判定的调用入口——矩形复查（`isMouseOverOpenNotchHitArea`，
    /// 复查悬停和每 100ms 的轮询用的都是它）和悬停判定形状（`islandHitShape` 的路径）
    private func registerDebugProbes() {
        let state = IslandBoardState.shared
        let screenName = currentScreenName
        state.debugHoverProbes[screenName] = { [self] point in
            isMouseOverOpenNotchHitArea(point)
        }
        state.debugHitShapeProbes[screenName] = { [self] point in
            islandHitShapeContainsScreenPoint(point)
        }
        if islandLockScreenFrame != .zero {
            state.debugLockFrames[screenName] = islandLockScreenFrame
        } else {
            state.debugLockFrames[screenName] = nil
        }
        if let window = islandWindow {
            state.debugWindowFrames[screenName] = window.frame
        } else {
            state.debugWindowFrames[screenName] = nil
        }
    }

    /// 屏幕上的一个点换到判定形状自己的框里，问形状路径包不包含它
    private func islandHitShapeContainsScreenPoint(_ point: NSPoint) -> Bool {
        guard let window = islandWindow,
              let frame = IslandBoardState.shared.debugHitShapeFrames[currentScreenName],
              frame != .zero else { return false }
        let local = CGPoint(
            x: point.x - window.frame.minX - frame.minX,
            y: window.frame.maxY - point.y - frame.minY
        )
        return islandHitShape
            .path(in: CGRect(origin: .zero, size: frame.size))
            .contains(local)
    }
    #endif

    private func installRootLifecycleHandlers<Content: View>(on view: Content) -> some View {
        installSecondaryRootLifecycleHandlers(
            on: installPrimaryRootLifecycleHandlers(on: view)
        )
    }

    private func installPrimaryRootLifecycleHandlers<Content: View>(on view: Content) -> some View {
        view
            .onAppear {
                isMusicControlWindowSuppressed = vm.notchState != .closed
                    || lockScreenManager.isLocked
                    || isMusicHUDDeferredAfterUnlock
                if musicManager.isPlaying || !musicManager.isPlayerIdle {
                    clearMusicControlVisibilityDeadline()
                }
                if let deadline = musicControlVisibilityDeadline, Date() > deadline {
                    clearMusicControlVisibilityDeadline()
                }
                enqueueMusicControlWindowSync(forceRefresh: true)
                startHiddenEdgeHoverPolling()
                // Deterministic teardown for borderless panels (`.onDisappear` is
                // unreliable); the window-cleanup path calls this before closing.
                vm.onViewTeardown = { performViewTeardown() }
            }
            .onChange(of: vm.notchState) { _, state in
                if state == .open {
                    suppressMusicControlWindowUpdates()
                    cancelMusicControlWindowSync()
                    hideMusicControlWindow()
                } else {
                    releaseMusicControlWindowUpdates(after: musicControlResumeDelay)
                    enqueueMusicControlWindowSync(forceRefresh: true, delay: 0.05)
                }
            }
            .onChange(of: musicControlWindowEnabled) { _, enabled in
                if enabled {
                    if musicManager.isPlaying || !musicManager.isPlayerIdle {
                        clearMusicControlVisibilityDeadline()
                    }
                    enqueueMusicControlWindowSync(forceRefresh: true)
                } else {
                    cancelMusicControlWindowSync()
                    hideMusicControlWindow()
                    clearMusicControlVisibilityDeadline()
                    hasPendingMusicControlSync = false
                    pendingMusicControlForceRefresh = false
                }
            }
            .onChange(of: coordinator.musicLiveActivityEnabled) { _, enabled in
                if enabled {
                    enqueueMusicControlWindowSync(forceRefresh: true)
                } else {
                    cancelMusicControlWindowSync()
                    hideMusicControlWindow()
                    clearMusicControlVisibilityDeadline()
                    hasPendingMusicControlSync = false
                    pendingMusicControlForceRefresh = false
                }
            }
            .onChange(of: vm.hideOnClosed) { _, hidden in
                if hidden {
                    cancelMusicControlWindowSync()
                    hideMusicControlWindow()
                } else {
                    enqueueMusicControlWindowSync(forceRefresh: true, delay: 0.05)
                }
            }
            .onChange(of: lockScreenManager.isLocked) { _, locked in
                if locked {
                    suppressMusicControlWindowUpdates()
                    cancelMusicControlWindowSync()
                    hideMusicControlWindow()
                } else {
                    releaseMusicControlWindowUpdates(after: musicControlResumeDelay)
                    enqueueMusicControlWindowSync(forceRefresh: true, delay: 0.05)
                }
            }
            .onChange(of: lockScreenManager.shouldDelayPostUnlockMusicHUD) { _, deferred in
                if deferred {
                    suppressMusicControlWindowUpdates()
                    cancelMusicControlWindowSync()
                    hideMusicControlWindow()
                } else {
                    releaseMusicControlWindowUpdates(after: 0)
                    enqueueMusicControlWindowSync(forceRefresh: true, delay: 0.05)
                }
            }
    }

    private func installSecondaryRootLifecycleHandlers<Content: View>(on view: Content) -> some View {
        view
            .onChange(of: showStandardMediaControls) { _, _ in
                handleStandardMediaControlsAvailabilityChange()
            }
            .onChange(of: enableMinimalisticUI) { _, _ in
                handleStandardMediaControlsAvailabilityChange()
            }
            .onChange(of: gestureProgress) { _, _ in
                if shouldShowMusicControlWindow() {
                    enqueueMusicControlWindowSync(forceRefresh: true, delay: 0.05)
                }
            }
            .onChange(of: isHovering) { _, hovering in
                vm.isPointerInside = hovering
                if hovering {
                    startHiddenEdgeHoverPolling()
                }
                if shouldShowMusicControlWindow() {
                    enqueueMusicControlWindowSync(forceRefresh: true, delay: hovering ? 0.05 : 0.12)
                }
            }
            .onChange(of: shouldUseHiddenEdgeHoverPolling) { _, shouldPoll in
                if shouldPoll {
                    startHiddenEdgeHoverPolling()
                }
            }
            .onChange(of: recordingManager.isRecording) { _, isRecording in
                if isRecording {
                    stopHoverClickMonitor()
                } else if isHovering && Defaults[.openNotchOnHover] {
                    startHoverClickMonitor()
                }
            }
            .onChange(of: musicManager.isPlaying) { _, isPlaying in
                handleMusicControlPlaybackChange(isPlaying: isPlaying)
            }
            .onChange(of: musicManager.isPlayerIdle) { _, isIdle in
                handleMusicControlIdleChange(isIdle: isIdle)
            }
            .onChange(of: vm.closedNotchSize) { _, _ in
                if shouldShowMusicControlWindow() {
                    enqueueMusicControlWindowSync(forceRefresh: true)
                }
            }
            .onChange(of: vm.effectiveClosedNotchHeight) { _, _ in
                if shouldShowMusicControlWindow() {
                    enqueueMusicControlWindowSync(forceRefresh: true)
                }
            }
            .onAppear {
                syncMenuBarTracking()
            }
            .onChange(of: needsMenuBarTracking) { _, _ in
                syncMenuBarTracking()
            }
            .onChange(of: vm.notchState) { _, _ in
                resetGestureProgress()
            }
            // Follows every input (notch state, hide-on-closed, lock state, screen), so
            // the monitor comes back after unlocking with the notch hidden in fullscreen.
            .onChange(of: needsFullscreenPointerMonitor) { _, _ in
                syncFullscreenPointerMonitor()
            }
            .onAppear {
                syncFullscreenPointerMonitor()
            }
            .onDisappear {
                performViewTeardown()
            }
    }

    /// Width of the closed music activity's middle section, the part drawn on
    /// the notch itself (`MusicLiveActivity` uses the same figure).
    private var closedMusicCenterWidth: CGFloat {
        max(vm.closedNotchSize.width + (isHovering ? 8 : 0), 96)
    }

    /// Whether the frontmost app's menus need measuring: only while a closed
    /// activity has wings reaching into the menu bar. An open notch covers the
    /// menu bar wholesale and is the user's own doing, and an idle notch or the
    /// floating island cover nothing, so the menu scan (a cross-process
    /// accessibility walk every few seconds) stays off then.
    private var needsMenuBarTracking: Bool {
        vm.notchState == .closed
            && !vm.hideOnClosed
            && !isIslandMode
            && (closedContentWidth > vm.closedNotchSize.width || islandWingsWantRoom)
    }

    /// iMac：这块屏上刘海窗口的半宽（窗口中心和刘海中心是同一个点）。拿不到就是 nil，翅膀只按菜单限宽
    private var islandWindowHalfWidth: CGFloat? {
        guard let screen = currentScreen, let delegate = AppDelegate.shared else { return nil }
        let window = Defaults[.showOnAllDisplays] ? delegate.windows[screen] : delegate.window
        guard let window, window.frame.width > 0 else { return nil }
        return window.frame.width / 2
    }

    /// iMac：翅膀最外沿到窗口边至少留这么多（阴影 + 一点余量）
    private static let islandWindowMargin: CGFloat = 14

    /// iMac：常驻图标 / 歌词翅膀这会儿有东西要长。它们按前台 app 的菜单限宽，所以菜单得一直量着。
    /// 按画出来的宽度判断会来回：被菜单挤掉 → 不量了 → 又长出来 → 又被挤掉。这里只看有没有内容
    private var islandWingsWantRoom: Bool {
        !lockScreenManager.isLocked && (islandWings.leading != nil || islandWings.trailing != nil)
    }

    /// iMac：翅膀要给菜单让位，菜单却还没量出来（刚起引擎那一下）。不用让位的时候不算：
    /// 浮动岛形态、没给辅助功能权限的机器上菜单量不量都一样
    private var islandMenusPending: Bool {
        islandWingsWantRoom && needsMenuBarTracking && !menuBarLayout.hasMeasured
    }

    private func syncMenuBarTracking() {
        let needed = needsMenuBarTracking
        guard needed != isTrackingMenuBar else { return }
        isTrackingMenuBar = needed
        if needed {
            menuBarLayout.startTracking()
        } else {
            menuBarLayout.stopTracking()
        }
    }

    /// The physical notch on `screen`, in global x. A screen without one gets
    /// a zero-width line at its centre, where the drawn notch stands in for it.
    /// iMac：允许水平拖动后，岛的中心是窗口中心（窗口按这块屏记的位移挪过），不是屏幕中线
    private func physicalNotchSpan(on screen: NSScreen) -> ClosedRange<CGFloat> {
        let centerX = islandWindow?.frame.midX ?? (screen.frame.midX + storedHorizontalOffset(for: screen))
        if let left = screen.auxiliaryTopLeftArea, let right = screen.auxiliaryTopRightArea,
           left.maxX <= right.minX {
            let half = (right.minX - left.maxX) / 2
            return (centerX - half)...(centerX + half)
        }
        return centerX...centerX
    }

    /// iMac：这块屏记着的水平位移（钳在窗口还能整条留在屏幕内的范围）
    private func storedHorizontalOffset(for screen: NSScreen) -> CGFloat {
        let saved = CGFloat(islandHorizontalOffsets[IslandHorizontalOffset.screenKey(screen)] ?? 0)
        let width = islandWindow?.frame.width ?? 0
        guard width > 0 else { return saved }
        return IslandHorizontalOffset.clamp(saved, screenWidth: screen.frame.width, windowWidth: width)
    }

    /// iMac：当前这块岛实际的水平位移（拖动过程中读窗口真实位置，松手后和记的一致）
    private var currentIslandHorizontalOffset: CGFloat {
        guard let screen = currentScreen else { return 0 }
        return (islandWindow?.frame.midX ?? screen.frame.midX) - screen.frame.midX
    }

    /// iMac：空闲时隐藏——收起态、空刘海、没悬停、没有翅膀 / 浮层 / 固定歌词 / 投放大厅
    private var isIslandIdleHidden: Bool {
        IslandIdleHide.shouldHide(
            enabled: islandHideWhenIdle,
            closed: vm.notchState == .closed,
            notchIdle: islandNotchIsIdle,
            hovering: isHovering,
            locked: lockScreenManager.isLocked,
            hasWingContent: islandWings.leading != nil || islandWings.trailing != nil,
            hasOverlay: isSneakPeekVisibleOnCurrentScreen || isConnectivityHUDVisible || isCurrentScreenExpansionVisible,
            pinnedLyrics: pinnedLyricsVisible,
            dropLobby: islandDropLobby.isActive
        )
    }

    // MARK: 水平拖动

    private func handleIslandHorizontalDrag(_ value: DragGesture.Value) {
        guard islandAllowHorizontalDrag, interactionsEnabled else { return }
        if islandHorizontalDrag == nil {
            guard vm.notchState == .closed, let screen = currentScreen else { return }
            let startOffset = currentIslandHorizontalOffset
            let mouseX = NSEvent.mouseLocation.x
            islandHorizontalDrag = IslandHorizontalDragState(
                screen: screen,
                startMouseX: mouseX - value.translation.width,
                startOffset: startOffset,
                moved: false
            )
        }
        guard var drag = islandHorizontalDrag else { return }
        if !drag.moved {
            // 横向为主才认作拖动；明显的竖向手势（下滑展开等）让给原逻辑
            if abs(value.translation.width) < 4 || abs(value.translation.width) < abs(value.translation.height) {
                if abs(value.translation.height) >= 8 { islandHorizontalDrag = nil }
                return
            }
            drag.moved = true
            islandHorizontalDrag = drag
            isDraggingIslandHorizontally = true
            hoverTask?.cancel()
        }
        let dx = NSEvent.mouseLocation.x - drag.startMouseX
        let width = islandWindow?.frame.width ?? 0
        let offset = IslandHorizontalOffset.clamp(
            drag.startOffset + dx,
            screenWidth: drag.screen.frame.width,
            windowWidth: width
        )
        AppDelegate.shared?.moveIslandHorizontally(for: drag.screen, offset: offset)
    }

    private func endIslandHorizontalDrag() {
        guard let drag = islandHorizontalDrag else { return }
        islandHorizontalDrag = nil
        isDraggingIslandHorizontally = false
        guard drag.moved else { return }
        lastIslandDragEnd = Date()
        let dx = NSEvent.mouseLocation.x - drag.startMouseX
        let width = islandWindow?.frame.width ?? 0
        var offset = IslandHorizontalOffset.clamp(
            drag.startOffset + dx,
            screenWidth: drag.screen.frame.width,
            windowWidth: width
        ).rounded()
        if abs(offset) < 1 { offset = 0 }
        IslandHorizontalOffset.setOffset(offset, for: drag.screen)
        AppDelegate.shared?.moveIslandHorizontally(for: drag.screen, offset: offset)
    }

    /// 拖动被打断（岛被展开 / 开关被关掉）：结束拖动状态，把窗口此刻的位置记下来
    private func cancelIslandHorizontalDrag() {
        guard islandHorizontalDrag != nil || isDraggingIslandHorizontally else { return }
        let wasMoved = islandHorizontalDrag?.moved ?? false
        islandHorizontalDrag = nil
        isDraggingIslandHorizontally = false
        guard wasMoved, let screen = currentScreen, let window = islandWindow else { return }
        lastIslandDragEnd = Date()
        var offset = (window.frame.midX - screen.frame.midX).rounded()
        if abs(offset) < 1 { offset = 0 }
        IslandHorizontalOffset.setOffset(offset, for: screen)
    }

    /// Where the closed live activity goes so it does not cover the frontmost
    /// app's menus.
    ///
    /// Its wings draw into the strips of menu bar beside the notch, which is
    /// where the app's own menus live -- on both sides when the app has more
    /// menus than fit on the left. macOS lays those out against the auxiliary
    /// areas and there is no way to tell it some of that strip is spoken for,
    /// so the activity makes way instead of the menus.
    ///
    /// Centred unless something is actually being covered: an open notch, the
    /// floating island, no accessibility permission or a full-screen app all
    /// leave it where it belongs.
    private var closedActivityPlacement: ClosedActivityPlacement {
        closedSurfacePlan?.placement ?? .centered
    }

    /// iMac：悬停和点击的判定形状。上游只用面板的形状；小锁有一半露在面板外面，这里把它的圆并进来
    private struct IslandNotchHitShape: Shape {
        let base: AnyShape
        let lockTrailingInset: CGFloat
        let lockBottomInset: CGFloat

        func path(in rect: CGRect) -> Path {
            var path = base.path(in: rect)
            let circle = IslandLockOverlay.circleRect(
                in: rect,
                trailingInset: lockTrailingInset,
                bottomInset: lockBottomInset
            ).insetBy(dx: -2, dy: -2)
            // 这颗圆必须和底下的形状同向绕。两条子路径一正一反的话，重叠的那一块（小锁压在面板里的上半截）
            // 绕数互相抵消，按非零环绕规则就成了个洞——指针停在那儿反而被判成「不在岛上」。
            // 上游的刘海形状在屏幕上是逆时针绕的（有向面积为负），`addEllipse` 是顺时针，所以不能直接加。
            //
            // 注意 SwiftUI 的 `addArc(clockwise:)` 是按数学坐标（y 向上）说的：传 true，画到屏幕上（y 向下）
            // 是逆时针。所以「和底下的形状同向」要传 `!isClockwise`。拿上游的 NotchShape 实测过：
            // 传 true，上缘 / 圆心 / 下缘三个点都在形状里；传 false 或用 `addEllipse`，上缘那个点就成了洞
            path.addArc(
                center: CGPoint(x: circle.midX, y: circle.midY),
                radius: circle.width / 2,
                startAngle: .degrees(0),
                endAngle: .degrees(360),
                clockwise: !Self.isClockwise(path)
            )
            return path
        }

        /// 这条路径在屏幕上（y 向下）是顺时针还是逆时针绕的：按有向面积算，曲线段拿终点当直线段
        ///（只要环的主流方向不变，符号就是对的）
        private static func isClockwise(_ path: Path) -> Bool {
            var area: CGFloat = 0
            var start: CGPoint?
            var current: CGPoint?
            path.cgPath.applyWithBlock { pointer in
                let element = pointer.pointee
                let points = UnsafeRawPointer(element.points).assumingMemoryBound(to: CGPoint.self)
                func edge(_ from: CGPoint?, _ to: CGPoint) {
                    guard let from else { return }
                    area += from.x * to.y - to.x * from.y
                }
                switch element.type {
                case .moveToPoint:
                    start = points[0]
                    current = points[0]
                case .addLineToPoint:
                    edge(current, points[0])
                    current = points[0]
                case .addQuadCurveToPoint:
                    edge(current, points[1])
                    current = points[1]
                case .addCurveToPoint:
                    edge(current, points[2])
                    current = points[2]
                case .closeSubpath:
                    edge(current, start ?? .zero)
                    current = start
                @unknown default:
                    break
                }
            }
            // y 向下的坐标系里，屏幕上顺时针的环有向面积为正
            return area > 0
        }
    }

    /// iMac：收起态这一整块的落位，连同两侧还给翅膀剩多少地方（见 `IslandClosedWingLayout`）。
    ///
    /// 上游内容的位置照上游原来的规矩定，iMac 的翅膀不参与——翅膀放不放得下是它自己的事：
    /// 剩的地方够就长，不够就把歌词截短，连最窄的样子都放不下就不长。反过来（让翅膀把上游的
    /// 封面 / 频谱一起挤没）不划算：那是正在放歌的标志，翅膀只是锦上添花
    private struct ClosedSurfacePlan: Equatable {
        var placement: ClosedActivityPlacement
        /// 各侧去掉上游内容之后还能长翅膀的宽度；收拢时两只都算在那一侧
        var wingRoomLeading: CGFloat
        var wingRoomTrailing: CGFloat
    }

    /// `nil` = 不用给菜单让位（没给辅助功能权限、浮动岛形态、展开态……），翅膀也就不限宽
    private var closedSurfacePlan: ClosedSurfacePlan? {
        // A connectivity HUD must remain centred on the physical notch: its
        // middle transparent lane is what keeps both wings visible. Moving or
        // folding it would put that lane underneath the camera housing and clip
        // one of the two content areas. Sneak peeks and other HUDs likewise keep
        // their full width; see `MenuBarLayout.yieldsToMenus`.
        guard MenuBarLayout.yieldsToMenus(
                  isNotchClosed: vm.notchState == .closed,
                  isHiddenOnClosed: vm.hideOnClosed,
                  isIslandMode: isIslandMode,
                  isConnectivityHUDVisible: isConnectivityHUDVisible,
                  isSneakPeekVisible: isSneakPeekVisibleOnCurrentScreen,
                  isExpansionVisible: isCurrentScreenExpansionVisible
              ),
              closedPlacementWidth > 0,
              let screen = currentScreen
        else { return nil }

        let notch = physicalNotchSpan(on: screen)
        // 自测（notch.wings rooms=左,右）：用给定的两侧余量顶替真实菜单，后面走同一条路
        let screenSpans: [ClosedRange<CGFloat>]
        if let rooms = islandWings.debugRooms {
            var spans: [ClosedRange<CGFloat>] = []
            if rooms.leading.isFinite { spans.append(0...(notch.lowerBound - rooms.leading - MenuBarLayout.clearanceGap)) }
            if rooms.trailing.isFinite { spans.append((notch.upperBound + rooms.trailing + MenuBarLayout.clearanceGap)...screen.frame.maxX) }
            screenSpans = spans
        } else {
            guard let menus = menuBarLayout.appMenuBar else { return nil }
            screenSpans = menus.spans(
                onScreen: screen.frame,
                primaryScreenMaxY: NSScreen.screens.first?.frame.maxY ?? screen.frame.maxY
            )
        }
        let padding = notchHorizontalPadding * 2
        // `closedPlacementWidth` 是上游内容自己的宽，不含 iMac 的翅膀（见 recordClosedCoreWidth）
        let surfaceWidth = closedPlacementWidth + padding
        let coreWidth = closedWingsGatherable
            ? min(surfaceWidth, max(vm.closedNotchSize.width, 96) + padding)
            : surfaceWidth
        let upstreamWings = surfaceWidth - coreWidth
        var placement = MenuBarLayout.placement(
            notch: notch,
            coreWidth: coreWidth,
            wingsWidth: upstreamWings,
            menuSpans: screenSpans,
            canGatherWings: closedWingsGatherable,
            gap: MenuBarLayout.clearanceGap
        )

        // 翅膀还剩多少地方：这一侧到最近的菜单为止，去掉上游内容伸出来的那一段。
        // 再以窗口边为界——收拢后两只都在窗口中心的一侧，离中心比居中时远，窗口没那么宽的话
        // 就截短，不能让窗口边把翅膀裁掉一截
        var rooms = MenuBarLayout.rooms(notch: notch, menuSpans: screenSpans, gap: MenuBarLayout.clearanceGap)
        if let windowHalf = islandWindowHalfWidth {
            let bound = windowHalf - (notch.upperBound - notch.lowerBound) / 2 - Self.islandWindowMargin
            rooms.leading = min(rooms.leading, bound)
            rooms.trailing = min(rooms.trailing, bound)
        }
        let coreReach = max(0, (coreWidth - (notch.upperBound - notch.lowerBound)) / 2)

        // iMac：空着的刘海上（没有别的实时活动）再给自己的两只翅膀定位置——上游这时总是居中，
        // 翅膀放不放得下、要不要收拢到另一侧见 `IslandWingPlacement.idle`。
        // 用的是翅膀「想占多宽 / 最窄多宽」的尺子：它们不随这一侧的限宽变，判断才有稳定的结论
        if placement == .centered, islandNotchIsIdle {
            placement = IslandWingPlacement.idle(
                coreReach: coreReach,
                upstreamWings: upstreamWings,
                leading: islandWingMetrics.leading,
                trailing: islandWingMetrics.trailing,
                rooms: rooms
            )
        }

        // The pointer on the notch means the user is reaching for the activity,
        // not the menus: unfold it so its hover controls (the recording stop
        // button, for one) can be reached. Gathered wings stay put, since
        // re-centring them would move them out from under the pointer.
        if placement == .retracted && isHovering { placement = .centered }

        var roomLeading: CGFloat
        var roomTrailing: CGFloat
        switch placement {
        case .centered:
            roomLeading = rooms.leading - coreReach - upstreamWings / 2
            roomTrailing = rooms.trailing - coreReach - upstreamWings / 2
        case .trailing:
            // 两只都在右侧：本来就在右侧的那只先占（想占多少给多少，放不下截短），另一只用剩下的
            let total = rooms.trailing - coreReach - upstreamWings
            roomTrailing = total
            roomLeading = total - min(islandWingMetrics.trailing.natural, max(total, 0))
        case .leading:
            // 两只都在左侧，镜像
            let total = rooms.leading - coreReach - upstreamWings
            roomLeading = total
            roomTrailing = total - min(islandWingMetrics.leading.natural, max(total, 0))
        case .retracted:
            roomLeading = 0
            roomTrailing = 0
        }
        return ClosedSurfacePlan(
            placement: placement,
            wingRoomLeading: max(roomLeading, 0),
            wingRoomTrailing: max(roomTrailing, 0)
        )
    }

    /// Sideways shift of the whole closed surface. Gathered wings make the
    /// content lopsided; moving it by half their width puts its middle section
    /// back on the notch.
    private var closedSurfaceOffset: CGFloat {
        let wings = max(0, closedContentWidth - closedMusicCenterWidth)
        switch closedActivityPlacement {
        case .trailing: return wings / 2
        case .leading: return -wings / 2
        case .centered, .retracted: return 0
        }
    }

    /// Width of the closed content while its wings are folded away.
    private var retractedClosedContentWidth: CGFloat {
        vm.closedNotchSize.width - 20
    }

    /// Records the closed content's width for `closedActivityPlacement`.
    ///
    /// Held while the pointer is over the notch, whose hover growth would
    /// otherwise move the activity under the pointer, and during a sneak peek
    /// or expansion, which pass. While retracted, content that stretches to
    /// fill what it is offered reports exactly the folded width; taking that
    /// as its size would unfold it, and the next measurement would fold it
    /// again, so only a width beyond the folded one is news.
    ///
    /// iMac：量到的总宽含收起态的翅膀（悬停命中区、收拢后的居中偏移要按它算）；给位置用的
    /// `closedPlacementWidth` 却只取上游内容自己的宽——没有翅膀时两者是同一个数
    private func recordClosedContentWidth(_ width: CGFloat) {
        closedContentWidth = width
        recordClosedCoreWidth(islandCoreWidth)
    }

    private func recordClosedCoreWidth(_ coreWidth: CGFloat) {
        guard coreWidth > 0 else { return }
        guard !isHovering, !isSneakPeekVisibleOnCurrentScreen, !isCurrentScreenExpansionVisible else { return }
        if closedActivityPlacement == .retracted, coreWidth <= retractedClosedContentWidth + 0.5 { return }
        closedPlacementWidth = coreWidth
    }

    /// iMac：翅膀和上游的封面 / 频谱翅膀同高（不悬停时比刘海矮 12pt，悬停时长回去）
    private var islandWingHeight: CGFloat {
        max(0, vm.effectiveClosedNotchHeight - (isHovering ? 0 : 12))
    }

    /// iMac：此刻能不能长翅膀——只在收起、没被藏起来、没有速览 / 展开中的临时内容时。
    /// 速览（音量 / 亮度）自己也占着刘海两侧，NookX 这时也是把别的翅膀收掉只留 HUD
    private var islandWingsAllowed: Bool {
        vm.notchState == .closed
            && !vm.hideOnClosed
            && !lockScreenManager.isLocked
            && !isSneakPeekVisibleOnCurrentScreen
            && !isCurrentScreenExpansionVisible
            && !enableMinimalisticUI
            && !islandMenusPending
    }

    #if DEBUG
    /// iMac 自测：落位相关的内部状态一览（为什么给 / 不给菜单让位）
    private func islandDebugReport() -> String {
        let plan = closedSurfacePlan
        let yields = MenuBarLayout.yieldsToMenus(
            isNotchClosed: vm.notchState == .closed,
            isHiddenOnClosed: vm.hideOnClosed,
            isIslandMode: isIslandMode,
            isConnectivityHUDVisible: isConnectivityHUDVisible,
            isSneakPeekVisible: isSneakPeekVisibleOnCurrentScreen,
            isExpansionVisible: isCurrentScreenExpansionVisible
        )
        let placement = plan.map { "\($0.placement)" } ?? "nil"
        // 没有菜单的那一侧剩余空间是无穷大
        func width(_ value: CGFloat) -> String {
            value.isFinite ? String(format: "%.1f", value) : "inf"
        }
        func room(_ value: CGFloat?) -> String {
            guard let value else { return "-1" }
            return width(value)
        }
        return "placement=\(placement) roomLeading=\(room(plan?.wingRoomLeading)) roomTrailing=\(room(plan?.wingRoomTrailing))"
            + " | coreWidth=\(width(islandCoreWidth)) slot=\(width(islandCoreSlotWidth)) placementWidth=\(width(closedPlacementWidth))"
            + " contentWidth=\(width(closedContentWidth))"
            + " wings=\(width(islandWingMetrics.leading.rendered))/\(width(islandWingMetrics.trailing.rendered))"
            + " natural=\(width(islandWingMetrics.leading.natural))/\(width(islandWingMetrics.trailing.natural))"
            + " minimum=\(width(islandWingMetrics.leading.minimum))/\(width(islandWingMetrics.trailing.minimum))"
            + " gatherable=\(closedWingsGatherable) idle=\(islandNotchIsIdle) tracking=\(isTrackingMenuBar)"
            + " menus=\(menuBarLayout.appMenuBar != nil) measured=\(menuBarLayout.hasMeasured) yields=\(yields) hover=\(isHovering)"
    }
    #endif

    @ViewBuilder
      func NotchLayout() -> some View {
          VStack(alignment: .leading) {
              VStack(alignment: .leading) {
                  if isConnectivityHUDVisible {
                      NetworkConnectivityHUD(
                          state: networkConnectivityManager.hudState,
                          closedNotchSize: vm.closedNotchSize,
                          effectiveClosedNotchHeight: vm.effectiveClosedNotchHeight
                      )
                  } else if coordinator.firstLaunch {
                      Spacer()
                      HelloAnimation().frame(width: 200, height: 80).onAppear(perform: {
                          vm.closeHello()
                      })
                      .padding(.top, 40)
                      Spacer()
                  } else {
                        let hasMusicMetadata = !musicManager.songTitle.trimmingCharacters(in: CharacterSet.whitespacesAndNewlines).isEmpty
                            || !musicManager.artistName.trimmingCharacters(in: CharacterSet.whitespacesAndNewlines).isEmpty
                      let hasActiveMusicSnapshot: Bool = {
                          if musicManager.isPlaying { return true }
                          return !musicManager.isPlayerIdle && hasMusicMetadata
                      }()
                      let musicPairingEligible = closedMusicPairingEligible(hasActiveMusicSnapshot: hasActiveMusicSnapshot)
                      // iMac：音乐和 Agent 同时进行、主岛优先归 Agent 时，收起态的音乐中心让位（只剩 Agent 的翅膀）
                      let musicSuppressedByCoexist = vm.notchState == .closed
                          && compactCoexist.snapshot.bothActive && compactCoexist.snapshot.owner == .agent
                      let musicSecondary = resolveMusicSecondaryLiveActivity(isMusicPairingEligible: musicPairingEligible)
                      let extensionSecondaryPayloadID = extensionSecondaryPayloadID(for: musicSecondary)
                      let extensionStandalonePayload = resolvedExtensionStandalonePayload(excluding: extensionSecondaryPayloadID)
                      let activeSneakPeekStyle = resolvedSneakPeekStyle()
                      let expansionMatchesSecondary: Bool = {
                          guard let musicSecondary else { return false }
                          switch musicSecondary {
                          case .timer:
                              return currentScreenExpansionType == .timer
                          case .reminder:
                              return currentScreenExpansionType == .reminder
                          case .recording:
                              return currentScreenExpansionType == .recording
                          case .focus:
                              return currentScreenExpansionType == .doNotDisturb
                          case .capsLock:
                              return false
                          case .extensionPayload:
                              return false
                          case .shelf:
                              return false
                          }
                      }()
                      let canShowMusicDuringExpansion = !isCurrentScreenExpansionVisible
                          || currentScreenExpansionType == .music
                          || expansionMatchesSecondary
                      let isAirPodsListeningModeSneak = coordinator.sneakPeek.type == .bluetoothAudio
                          && coordinator.sneakPeek.value < 0
                          && AirPodsListeningMode.fromHUDSymbol(coordinator.sneakPeek.icon) != nil

                      // iMac：收起态的翅膀（常驻图标 / 当前歌词）长在上游内容的两侧。
                      // 没有翅膀时这个布局原样透传，展开态不受影响
                      let islandPlan = closedSurfacePlan
                      IslandClosedWingLayout(placement: islandPlan?.placement ?? .centered, coreMinWidth: closedMusicCenterWidth) {
                      IslandWingView(isLeading: true, height: islandWingHeight, isVisible: islandWingsAllowed, maxWidth: islandPlan?.wingRoomLeading)
                      Group {
                      if currentScreenExpansionType == .battery
                            && isBatteryHUDVisibleOnCurrentScreen
                            && vm.notchState == .closed
                            && Defaults[.showPowerStatusNotifications]
                            && batteryModel.activeTemporaryHUDKind != nil {
                        BatteryTemporaryActivityView(
                            kind: batteryModel.activeTemporaryHUDKind ?? .charging,
                            batteryLevel: displayedBatteryHUDLevel,
                            isLowPowerMode: displayedBatteryHUDUsesLowPowerMode,
                            closedNotchWidth: vm.closedNotchSize.width + (isHovering ? 8 : 0),
                            baseHeight: vm.effectiveClosedNotchHeight + (isHovering ? 8 : 0),
                            isDynamicIslandMode: isDynamicIslandMode,
                            topCornerRadius: activeCornerRadiusInsets.closed.top,
                            styleOverride: batteryModel.activeTemporaryHUDKind.map { resolvedBatteryNotificationStyle(for: $0) }
                        )
                        .id(batteryModel.activeTemporaryHUDToken)
                      } else if isSneakPeekVisibleOnCurrentScreen && (Defaults[.inlineHUD] || isAirPodsListeningModeSneak) && (coordinator.sneakPeek.type != .music) && (coordinator.sneakPeek.type != .battery) && (coordinator.sneakPeek.type != .timer) && (coordinator.sneakPeek.type != .reminder) && !coordinator.sneakPeek.type.isExtensionPayload && ((coordinator.sneakPeek.type != .volume && coordinator.sneakPeek.type != .brightness && coordinator.sneakPeek.type != .backlight) || vm.notchState == .closed) {
                          InlineHUD(type: $coordinator.sneakPeek.type, value: $coordinator.sneakPeek.value, icon: $coordinator.sneakPeek.icon, hoverAnimation: $isHovering, gestureProgress: $gestureProgress)
                              .transition(
                                  coordinator.sneakPeek.type == .capsLock
                                      ? AnyTransition.move(edge: .trailing).combined(with: .opacity)
                                      : AnyTransition.opacity
                              )
                      } else if vm.notchState == .closed && capsLockManager.isCapsLockActive && Defaults[.enableCapsLockIndicator] && !vm.hideOnClosed && !lockScreenManager.isLocked {
                          InlineHUD(type: .constant(.capsLock), value: .constant(1.0), icon: .constant(""), hoverAnimation: $isHovering, gestureProgress: $gestureProgress)
                              .transition(AnyTransition.move(edge: .trailing).combined(with: .opacity))
                      } else if canShowMusicDuringExpansion && musicPairingEligible && !musicSuppressedByCoexist {
                          MusicLiveActivity(secondary: musicSecondary)
                              .id("closed-music-live-activity")
                              .transition(closedLiveActivitySwapTransition)
                      } else if (!isCurrentScreenExpansionVisible || currentScreenExpansionType == .timer) && vm.notchState == .closed && timerManager.isTimerActive && coordinator.timerLiveActivityEnabled && !vm.hideOnClosed {
                          TimerLiveActivity()
                      } else if (!isCurrentScreenExpansionVisible || currentScreenExpansionType == .reminder) && vm.notchState == .closed && reminderManager.isActive && enableReminderLiveActivity && !vm.hideOnClosed {
                          ReminderLiveActivity()
                      } else if (!isCurrentScreenExpansionVisible || currentScreenExpansionType == .recording) && vm.notchState == .closed && recordingManager.isRecording && Defaults[.enableScreenRecordingDetection] && Defaults[.showRecordingIndicator] && !vm.hideOnClosed && !musicPairingEligible {
                          RecordingLiveActivity(hoverAnimation: $isHovering, gestureProgress: $gestureProgress)
                      } else if (!isCurrentScreenExpansionVisible || currentScreenExpansionType == .download) && vm.notchState == .closed && downloadManager.isDownloading && Defaults[.enableDownloadListener] && !vm.hideOnClosed {
                          DownloadLiveActivity()
                              .transition(.blurReplace.animation(.interactiveSpring(dampingFraction: 1.2)))
                      } else if !isCurrentScreenExpansionVisible && vm.notchState == .closed && localSendLiveActivityActive && !vm.hideOnClosed {
                          LocalSendLiveActivity()
                              .transition(.blurReplace.animation(.interactiveSpring(dampingFraction: 1.2)))
                      } else if (!isCurrentScreenExpansionVisible || currentScreenExpansionType == .doNotDisturb) && vm.notchState == .closed && Defaults[.enableDoNotDisturbDetection] && Defaults[.showDoNotDisturbIndicator] && (doNotDisturbManager.isDoNotDisturbActive || doNotDisturbManager.isFocusToastDismissing) && !vm.hideOnClosed && !lockScreenManager.isLocked {
                          DoNotDisturbLiveActivity()
                    } else if (!isCurrentScreenExpansionVisible || currentScreenExpansionType == .privacy) && vm.notchState == .closed && privacyManager.hasAnyIndicator && (Defaults[.enableCameraDetection] || Defaults[.enableMicrophoneDetection]) && !vm.hideOnClosed {
                        PrivacyLiveActivity()
                      } else if let extensionPayload = extensionStandalonePayload {
                          let layout = extensionStandaloneLayout(
                              for: extensionPayload,
                              notchHeight: vm.effectiveClosedNotchHeight,
                              isHovering: isHovering
                          )
                          ExtensionLiveActivityStandaloneView(
                              payload: extensionPayload,
                              layout: layout,
                              isHovering: isHovering
                          )
                      } else if !coordinator.expandingView.show && vm.notchState == .closed && !shelfState.isEmpty && !vm.hideOnClosed && !lockScreenManager.isLocked && !enableMinimalisticUI {
                          ShelfInlineLiveActivity()
                              .transition(.opacity.animation(.smooth(duration: 0.25)))
                      } else if !isCurrentScreenExpansionVisible && vm.notchState == .closed && (!musicManager.isPlaying && musicManager.isPlayerIdle) && Defaults[.showNotHumanFace] && !vm.hideOnClosed  {
                          DynamicIslandFaceAnimation().animation(.interactiveSpring, value: musicManager.isPlayerIdle)
                      } else if vm.notchState == .open {
                          DynamicIslandHeader()
                              .frame(height: (Defaults[.enableMinimalisticUI] && isDynamicIslandMode) ? nil : max(24, vm.effectiveClosedNotchHeight))
                       } else {
                           Rectangle().fill(.clear)
                               .frame(width: vm.closedNotchSize.width - 20, height: vm.effectiveClosedNotchHeight)
                               // iMac：告诉外面这是「空着的刘海」——这时自己的两只翅膀可以收拢到一侧
                               .preference(key: IslandIdleNotchKey.self, value: true)
                       }
                      }
                      // 上游内容自己的宽（不含翅膀），位置按它定
                      .background {
                          GeometryReader { geometry in
                              Color.clear.preference(key: IslandCoreWidthKey.self, value: geometry.size.width)
                          }
                      }
                      IslandWingView(isLeading: false, height: islandWingHeight, isVisible: islandWingsAllowed, maxWidth: islandPlan?.wingRoomTrailing)
                      }
                      
                      if isSneakPeekVisibleOnCurrentScreen {
                          if (coordinator.sneakPeek.type != .music) && (coordinator.sneakPeek.type != .battery) && (coordinator.sneakPeek.type != .timer) && (coordinator.sneakPeek.type != .reminder) && (coordinator.sneakPeek.type != .capsLock) && !coordinator.sneakPeek.type.isExtensionPayload && !Defaults[.inlineHUD] && !isAirPodsListeningModeSneak && ((coordinator.sneakPeek.type != .volume && coordinator.sneakPeek.type != .brightness && coordinator.sneakPeek.type != .backlight) || vm.notchState == .closed) {
                              SystemEventIndicatorModifier(eventType: $coordinator.sneakPeek.type, value: $coordinator.sneakPeek.value, icon: $coordinator.sneakPeek.icon, sendEventBack: { _ in
                                  //
                              })
                              .padding(.bottom, 10)
                              .padding(.leading, 4)
                              .padding(.trailing, 8)
                          }
                          // Old sneak peek music
                          else if coordinator.sneakPeek.type == .music {
                              if vm.notchState == .closed && !vm.hideOnClosed && activeSneakPeekStyle == .standard {
                                  HStack(alignment: .center) {
                                      Image(systemName: "music.note")
                                      GeometryReader { geo in
                                          MarqueeText(.constant(musicManager.songTitle + " - " + musicManager.artistName), textColor: .gray, minDuration: 1, frameWidth: geo.size.width)
                                      }
                                  }
                                  .foregroundStyle(.gray)
                                  .padding(.bottom, 10)
                              }
                          }
                          // Timer sneak peek
                          else if coordinator.sneakPeek.type == .timer {
                              if !vm.hideOnClosed && activeSneakPeekStyle == .standard {
                                  HStack(alignment: .center) {
                                      Image(systemName: "timer")
                                      GeometryReader { geo in
                                          MarqueeText(.constant(timerManager.timerName + " - " + timerManager.formattedRemainingTime()), textColor: timerManager.timerColor, minDuration: 1, frameWidth: geo.size.width)
                                      }
                                  }
                                  .foregroundStyle(timerManager.timerColor)
                                  .padding(.bottom, 10)
                              }
                          }
                          else if coordinator.sneakPeek.type == .reminder {
                              if !vm.hideOnClosed && activeSneakPeekStyle == .standard, let reminder = reminderManager.activeReminder {
                                  GeometryReader { geo in
                                      let chipColor = Color(nsColor: reminder.event.calendar.color).ensureMinimumBrightness(factor: 0.7)
                                      HStack(spacing: 6) {
                                          RoundedRectangle(cornerRadius: 2)
                                              .fill(chipColor)
                                              .frame(width: 8, height: 12)
                                          MarqueeText(
                                              .constant(reminderSneakPeekText(for: reminder, now: reminderManager.currentDate)),
                                              textColor: reminderColor(for: reminder, now: reminderManager.currentDate),
                                              minDuration: 1,
                                              frameWidth: max(0, geo.size.width - 14)
                                          )
                                      }
                                  }
                                  .padding(.bottom, 10)
                              }
                          }
                          // Extension live activity sneak peek
                          else if case let .extensionLiveActivity(bundleID, activityID) = coordinator.sneakPeek.type {
                              if !vm.hideOnClosed && activeSneakPeekStyle == .standard {
                                  let payload = extensionLiveActivityManager.payload(bundleIdentifier: bundleID, activityID: activityID)
                                  let descriptor = payload?.descriptor
                                  let accent = (descriptor?.accentColor.swiftUIColor ?? coordinator.sneakPeek.accentColor ?? .gray)
                                      .ensureMinimumBrightness(factor: 0.7)
                                  GeometryReader { geo in
                                      HStack(spacing: 6) {
                                          RoundedRectangle(cornerRadius: 2)
                                              .fill(accent)
                                              .frame(width: 8, height: 12)
                                          MarqueeText(
                                              .constant(
                                                  extensionSneakPeekText(
                                                      preferredTitle: coordinator.sneakPeek.title,
                                                      preferredSubtitle: coordinator.sneakPeek.subtitle,
                                                      descriptor: descriptor
                                                  )
                                              ),
                                              textColor: accent,
                                              minDuration: 1,
                                              frameWidth: max(0, geo.size.width - 14)
                                          )
                                      }
                                  }
                                  .padding(.bottom, 10)
                              }
                          }
                      }
                  }
              }
              .conditionalModifier(shouldFixSizeForSneakPeek()) { view in
                  view
                      .fixedSize()
              }
              .background {
                  GeometryReader { geo in
                      Color.clear
                          .onAppear { recordClosedContentWidth(geo.size.width) }
                          .onChange(of: geo.size.width) { _, width in recordClosedContentWidth(width) }
                  }
              }
              .onPreferenceChange(ClosedWingsGatherableKey.self) { gatherable in
                  guard gatherable != closedWingsGatherable else { return }
                  closedWingsGatherable = gatherable
                  // A different activity: the held width described the old one.
                  // Forget it and measure again under the usual holds.
                  closedPlacementWidth = 0
                  recordClosedContentWidth(closedContentWidth)
              }
              .onPreferenceChange(IslandCoreWidthKey.self) { coreWidth in
                  guard coreWidth != islandCoreWidth else { return }
                  islandCoreWidth = coreWidth
                  recordClosedCoreWidth(coreWidth)
              }
              .onPreferenceChange(IslandWingMetricsKey.self) { metrics in
                  guard metrics != islandWingMetrics else { return }
                  islandWingMetrics = metrics
              }
              .onPreferenceChange(IslandIdleNotchKey.self) { idle in
                  islandNotchIsIdle = idle
              }
              #if DEBUG
              // iMac 自测：自测通道要读落位相关的内部状态时（notch.wings name=dump）写一份过去。
              // 两块屏各有一个 ContentView，按屏幕名各写各的
              .onReceive(NotificationCenter.default.publisher(for: .iMacDebugWingsReport)) { _ in
                  IslandWings.shared.debugPlans[currentScreen?.localizedName ?? "?"] = islandDebugReport()
              }
              #endif
              // Retracted: the surface keeps only its notch-sized middle. The
              // content still lays out at its own width and the notch's clip
              // shape trims the wings, so nothing inside has to know.
              .frame(width: closedActivityPlacement == .retracted ? retractedClosedContentWidth : nil)
              .animation(.smooth(duration: 0.25), value: closedActivityPlacement)
              .pinnedLyrics(isVisible: pinnedLyricsVisible,
                  isContentHidden: isSneakPeekVisibleOnCurrentScreen || isConnectivityHUDVisible)
              .zIndex(2)
              
              ZStack {
                  if vm.notchState == .open {
                      HStack(spacing: 0) {
                          // The tab rail, when the tab bar is set to the leading
                          // edge rather than the header.
                          if isLeadingTabRailActive() {
                              TabSelectionView()
                                  .padding(.trailing, 12)
                          }

                          Group {
                              switch coordinator.currentView {
                                  case .home:
                                      NotchHomeView(albumArtNamespace: albumArtNamespace)
                                  case .shelf:
                                      NotchShelfView()
                                  case .timer:
                                      NotchTimerView()
                                  case .llmUsage:
                                      NotchLLMUsageView()
                                  case .notes:
                                      NotchNotesView()
                                  // iMac：声音与设备（音量 / 输出设备 / 播放器），对标 NookX
                                  case .sound:
                                      IslandSoundTabView()
                                  case .extensionExperience:
                                      if let payload = currentExtensionTabPayload() {
                                          ExtensionNotchExperienceTabView(payload: payload)
                                      } else {
                                          NotchHomeView(albumArtNamespace: albumArtNamespace)
                                      }
                              }
                          }
                          .id(coordinator.currentView)
                          .transition(tabSwitchTransition)
                      }
                  }
              }
              .zIndex(1)
              .allowsHitTesting(vm.notchState == .open)
              .blur(radius: abs(gestureProgress) > 0.3 ? min(abs(gestureProgress), 8) : 0)
              .opacity(abs(gestureProgress) > 0.3 ? min(abs(gestureProgress * 2), 0.8) : 1)
              .animation(.smooth(duration: 0.3), value: coordinator.currentView)
          }
      }

    private func reminderColor(for reminder: ReminderLiveActivityManager.ReminderEntry, now: Date) -> Color {
        if isReminderCritical(reminder, now: now) {
            return .red
        }
        return Color(nsColor: reminder.event.calendar.color).ensureMinimumBrightness(factor: 0.7)
    }

    private func reminderSneakPeekText(for entry: ReminderLiveActivityManager.ReminderEntry, now: Date) -> String {
        let title = entry.event.title.isEmpty ? "Upcoming Reminder" : entry.event.title
        let remaining = max(entry.event.start.timeIntervalSince(now), 0)
        let window = TimeInterval(Defaults[.reminderSneakPeekDuration])

        if window > 0 && remaining <= window {
            return "\(title) • \(String(format: String(localized: "now")))"
        }

        let minutes = Int(ceil(remaining / 60))
        let timeString = reminderTimeFormatter.string(from: entry.event.start)

        if minutes <= 0 {
            return "\(title) • \(String(format: String(localized: "now"))) • \(timeString)"
        } else if minutes == 1 {
            return "\(title) • \(String(format: String(localized: "in %@"), String(localized: "1 min"))) • \(timeString)"
        } else {
            return "\(title) • \(String(format: String(localized: "in %lld"), (minutes))) \(String(format: String(localized: "min plural"))) • \(timeString)"
        }
    }

    private func extensionSneakPeekText(preferredTitle: String, preferredSubtitle: String?, descriptor: AtollLiveActivityDescriptor?) -> String {
        let trimmedPreferredTitle = preferredTitle.trimmingCharacters(in: .whitespacesAndNewlines)
        let descriptorTitle = descriptor?.title.trimmingCharacters(in: .whitespacesAndNewlines) ?? "Extension"
        let title = trimmedPreferredTitle.isEmpty ? descriptorTitle : trimmedPreferredTitle

        let trimmedPreferredSubtitle = preferredSubtitle?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let descriptorSubtitle = descriptor?.subtitle?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let subtitle = !trimmedPreferredSubtitle.isEmpty ? trimmedPreferredSubtitle : descriptorSubtitle

        guard !subtitle.isEmpty else { return title }
        return "\(title) • \(subtitle)"
    }

    private let reminderTimeFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.dateStyle = .none
        formatter.timeStyle = .short
        return formatter
    }()

    @ViewBuilder
    func DynamicIslandFaceAnimation() -> some View {
        let sideSize = max(0, vm.effectiveClosedNotchHeight - 12)
        HStack {
            HStack {
                Rectangle()
                    .fill(.clear)
                    .frame(width: sideSize, height: sideSize)
                Rectangle()
                    .fill(.black)
                    .frame(width: vm.closedNotchSize.width - 20)
                IdleAnimationView()
                    .frame(width: sideSize, height: sideSize)
            }
        }.frame(height: vm.effectiveClosedNotchHeight + (isHovering ? 8 : 0), alignment: .center)
    }

    @ViewBuilder
    private func MusicLiveActivity(secondary preResolvedSecondary: MusicSecondaryLiveActivity? = nil) -> some View {
        let secondary = preResolvedSecondary ?? resolveMusicSecondaryLiveActivity()
        let closedHeight = vm.effectiveClosedNotchHeight
        let outerHeight = closedHeight + (isHovering ? 8 : 0)
        let notchContentHeight = isHovering ? max(0, closedHeight) : max(0, closedHeight - 12)
        let wingBaseWidth = max(0, notchContentHeight + gestureProgress / 2)
        let artworkHeight = max(0, closedHeight - 12)
        let artworkSize = min(artworkHeight, wingBaseWidth)
        let rawCenterBaseWidth = vm.closedNotchSize.width + (isHovering ? 8 : 0)
        let centerBaseWidth = max(rawCenterBaseWidth, 96)
        let inlineSneakPeekActive = (
            coordinator.expandingView.show &&
            (coordinator.expandingView.type == .music || coordinator.expandingView.type == .timer) &&
            Defaults[.enableSneakPeek] &&
            Defaults[.sneakPeekStyles] == .inline
        )
        let rightWingWidth = resolvedRightWingWidth(
            for: secondary,
            baseWidth: wingBaseWidth,
            centerBaseWidth: centerBaseWidth,
            notchHeight: notchContentHeight
        )
        let effectiveCenterWidth = inlineSneakPeekActive ? 380 : centerBaseWidth
        let notchWidth = wingBaseWidth + effectiveCenterWidth + rightWingWidth
        let badgeBaseSize = max(13, artworkSize * 0.36)
        let badgeDisplaySize = badgeDisplaySize(for: secondary, baseSize: badgeBaseSize)
        let badgeOffset = badgeOverlayOffset(for: secondary, badgeSize: badgeDisplaySize)

        // When the menus leave room on one side only, both wings move there
        // (see `closedActivityPlacement`); the surface is shifted to match.
        let placement = closedActivityPlacement
        ClosedMusicSectionsLayout(placement: placement) {
            musicArtworkWing(for: secondary, artworkSize: artworkSize, wingWidth: wingBaseWidth, height: notchContentHeight, badgeSize: badgeDisplaySize, badgeOffset: badgeOffset)
            musicCenterSection(width: effectiveCenterWidth, height: notchContentHeight)
            musicTrailingWing(for: secondary, width: rightWingWidth, height: notchContentHeight)
        }
        // A new arrangement replaces the sections, as separate branches would.
        .id(ClosedMusicSectionsLayout.order(for: placement))
        // The inline sneak peek widens the middle to carry text across the
        // notch, which only reads with a wing on each side.
        .preference(key: ClosedWingsGatherableKey.self, value: !inlineSneakPeekActive)
        .frame(width: notchWidth, height: notchContentHeight)
        .frame(height: outerHeight, alignment: .center)
        .animation(.smooth(duration: 0.25), value: secondary?.id)
    }

    // The closed music activity's three sections, split out so they can be
    // placed in a different order when the wings gather on one side.

    @ViewBuilder
    private func musicArtworkWing(
        for secondary: MusicSecondaryLiveActivity?,
        artworkSize: CGFloat,
        wingWidth: CGFloat,
        height: CGFloat,
        badgeSize: CGFloat,
        badgeOffset: CGSize
    ) -> some View {
        ZStack(alignment: .bottomTrailing) {
            // Keep the matched-geometry source bounded to the closed
            // artwork square while the surrounding hover flap expands.
            ZStack(alignment: .bottomTrailing) {
                Color.clear
                    .frame(width: artworkSize, height: artworkSize)
                    .background(
                        Image(nsImage: musicManager.albumArt)
                            .resizable()
                            .aspectRatio(contentMode: .fit)
                            .clipShape(RoundedRectangle(cornerRadius: musicManager.albumArt.size.width/musicManager.albumArt.size.height > 1.0 ? MusicPlayerImageSizes.cornerRadiusInset.closed/3.0 : MusicPlayerImageSizes.cornerRadiusInset.closed))
                    )
                    .clipped()
                    .matchedGeometryEffect(id: "albumArt", in: albumArtNamespace)
                    .albumArtFlip(angle: musicManager.flipAngle)
                albumArtBadge(for: secondary, badgeSize: badgeSize)
                    .offset(x: badgeOffset.width, y: badgeOffset.height)
                    .id(secondary?.id ?? "music-badge")
                    .contentTransition(.symbolEffect(.replace))
            }
            .frame(width: artworkSize, height: artworkSize, alignment: .bottomTrailing)
        }
        .frame(width: wingWidth, height: height, alignment: .center)
    }

    @ViewBuilder
    private func musicCenterSection(width: CGFloat, height: CGFloat) -> some View {
        Rectangle()
            .fill(.black)
            .frame(width: width, height: height)
            .overlay(
                HStack(alignment: .top) {
                    if(coordinator.expandingView.show && coordinator.expandingView.type == .music) {
                        MusicTitleMarqueeView(
                            text: musicManager.songTitle,
                            isExplicit: musicManager.isCurrentTrackExplicit,
                            textColor: Defaults[.coloredSpectrogram] ? Color(nsColor: musicManager.avgColor) : Color.gray,
                            minDuration: 0.4,
                            frameWidth: max(0, (width - vm.closedNotchSize.width) / 2 - 12),
                            badgeHeight: 13
                        )
                        .padding(.leading, 8)
                        .opacity((coordinator.expandingView.show && Defaults[.enableSneakPeek] && Defaults[.sneakPeekStyles] == .inline) ? 1 : 0)
                        Spacer(minLength: vm.closedNotchSize.width)
                        Text(musicManager.artistName)
                            .lineLimit(1)
                            .truncationMode(.tail)
                            .foregroundStyle(Defaults[.coloredSpectrogram] ? Color(nsColor: musicManager.avgColor) : Color.gray)
                            .padding(.trailing, 8)
                            .opacity((coordinator.expandingView.show && coordinator.expandingView.type == .music && Defaults[.enableSneakPeek] && Defaults[.sneakPeekStyles] == .inline) ? 1 : 0)
                    } else if(coordinator.expandingView.show && coordinator.expandingView.type == .timer) {
                        MarqueeText(
                            .constant(timerManager.timerName),
                            textColor: timerManager.timerColor,
                            minDuration: 0.4,
                            frameWidth: max(0, (width - vm.closedNotchSize.width) / 2 - 12)
                        )
                        .padding(.leading, 8)
                        .opacity((coordinator.expandingView.show && Defaults[.enableSneakPeek] && Defaults[.sneakPeekStyles] == .inline) ? 1 : 0)
                        Spacer(minLength: vm.closedNotchSize.width)
                        Text(timerManager.formattedRemainingTime())
                            .lineLimit(1)
                            .truncationMode(.tail)
                            .foregroundStyle(timerManager.timerColor)
                            .padding(.trailing, 8)
                            .opacity((coordinator.expandingView.show && coordinator.expandingView.type == .timer && Defaults[.enableSneakPeek] && Defaults[.sneakPeekStyles] == .inline) ? 1 : 0)
                    } else if Defaults[.showSongMetadataInClosedNotch] && isNonNotchScreen && !musicManager.songTitle.isEmpty {
                        MarqueeText(
                            .constant("\(musicManager.songTitle) • \(musicManager.artistName)"),
                            textColor: Defaults[.coloredSpectrogram] ? Color(nsColor: musicManager.avgColor) : Color.gray,
                            minDuration: 3,
                            frameWidth: max(0, width - 16)
                        )
                        .padding(.horizontal, 8)
                    }
                }
                .clipped()
            )
    }

    @ViewBuilder
    private func musicTrailingWing(for secondary: MusicSecondaryLiveActivity?, width: CGFloat, height: CGFloat) -> some View {
        musicRightWing(for: secondary, notchHeight: height, trailingWidth: width)
            .frame(width: width, height: height, alignment: .center)
            .contentShape(Rectangle())
            .onHover { hovering in
                guard shouldShowClosedMusicWaveformPlayPauseOverlay(for: secondary) else {
                    if isHoveringClosedMusicWaveformControl {
                        isHoveringClosedMusicWaveformControl = false
                    }
                    return
                }
                withAnimation(.smooth(duration: 0.16)) {
                    isHoveringClosedMusicWaveformControl = hovering
                }
            }
            .id(secondary?.id ?? "music-spectrum")
            .contentTransition(.symbolEffect(.replace))
    }

    private func resolveMusicSecondaryLiveActivity(isMusicPairingEligible: Bool = true) -> MusicSecondaryLiveActivity? {
        if coordinator.timerLiveActivityEnabled && timerManager.isTimerActive {
            return .timer
        }

        if enableReminderLiveActivity, reminderManager.isActive, let reminder = reminderManager.activeReminder {
            return .reminder(reminder)
        }

        if enableScreenRecordingDetection && showRecordingIndicator && recordingManager.isRecording {
            return .recording
        }

        if enableDoNotDisturbDetection && showDoNotDisturbIndicator && doNotDisturbManager.isDoNotDisturbActive {
            let mode = FocusModeType.resolve(identifier: doNotDisturbManager.currentFocusModeIdentifier, name: doNotDisturbManager.currentFocusModeName)
            return .focus(mode)
        }

        if enableCapsLockIndicator && capsLockManager.isCapsLockActive {
            return .capsLock(showLabel: showCapsLockLabel)
        }

        if isMusicPairingEligible, let extensionPayload = resolvedExtensionMusicPayload() {
            return .extensionPayload(extensionPayload)
        }

        // Shelf: show file count as lowest-priority secondary
        if !shelfState.isEmpty && !lockScreenManager.isLocked && !enableMinimalisticUI {
            return .shelf(count: shelfState.items.count)
        }

        return nil
    }

    private func resolvedRightWingWidth(for secondary: MusicSecondaryLiveActivity?, baseWidth: CGFloat, centerBaseWidth: CGFloat, notchHeight: CGFloat) -> CGFloat {
        guard let secondary else { return baseWidth }

        switch secondary {
        case .timer:
            return timerRightWingWidth(baseWidth: baseWidth, centerBaseWidth: centerBaseWidth)
        case .reminder(let entry):
            return reminderRightWingWidth(for: entry, baseWidth: baseWidth, notchHeight: notchHeight, now: reminderManager.currentDate)
        case .capsLock(let showLabel):
            return showLabel ? scaledWingWidth(baseWidth: baseWidth, centerBaseWidth: centerBaseWidth, factor: 0.4, extra: 12) : baseWidth
        case .focus:
            return focusRightWingWidth(baseWidth: baseWidth)
        case .recording:
            return recordingRightWingWidth(baseWidth: baseWidth)
        case .extensionPayload(let payload):
            let maxWidth = baseWidth + centerBaseWidth * 0.6
            return ExtensionLayoutMetrics.trailingWidth(for: payload, baseWidth: baseWidth, maxWidth: maxWidth)
        case .shelf:
            return baseWidth
        }
    }

    private func timerRightWingWidth(baseWidth: CGFloat, centerBaseWidth: CGFloat) -> CGFloat {
        if timerShowsCountdown {
            return timerCountdownWingWidth(baseWidth: baseWidth)
        }

        let showsProgress = timerShowsProgress
        let usesRingProgress = timerProgressStyle == .ring

        switch (showsProgress, usesRingProgress) {
        case (true, true):
            return scaledWingWidth(baseWidth: baseWidth, centerBaseWidth: centerBaseWidth, factor: 0.46, extra: 18)
        case (true, false):
            return scaledWingWidth(baseWidth: baseWidth, centerBaseWidth: centerBaseWidth, factor: 0.52, extra: 24)
        case (false, _):
            return scaledWingWidth(baseWidth: baseWidth, centerBaseWidth: centerBaseWidth, factor: 0.38, extra: 12)
        }
    }

    private func timerCountdownWingWidth(baseWidth: CGFloat) -> CGFloat {
        let padding: CGFloat = 18
        let ringWidth: CGFloat = (timerShowsProgress && timerProgressStyle == .ring) ? 30 : 0
        let spacing: CGFloat = (ringWidth > 0) ? 8 : 0
        let countdownText = timerManager.formattedRemainingTime()
        let countdownWidth = TimerSupplementMetrics.countdownFrameWidth(for: countdownText)
        return max(baseWidth, padding + ringWidth + spacing + countdownWidth)
    }

    private func reminderRightWingWidth(for entry: ReminderLiveActivityManager.ReminderEntry, baseWidth: CGFloat, notchHeight: CGFloat, now: Date) -> CGFloat {
        let padding: CGFloat = 16
        switch reminderPresentationStyle {
        case .ringCountdown:
            let diameter = ReminderSupplementMetrics.ringDiameter(for: notchHeight)
            return max(baseWidth, padding + diameter)
        case .digital:
            let countdownText = ReminderSupplementMetrics.digitalCountdownText(for: entry, now: now)
            let width = ReminderSupplementMetrics.digitalFrameWidth(for: countdownText)
            return max(baseWidth, padding + width)
        case .minutes:
            let minutesText = ReminderSupplementMetrics.minutesCountdownText(for: entry, now: now)
            let width = ReminderSupplementMetrics.minutesFrameWidth(for: minutesText)
            return max(baseWidth, padding + width)
        }
    }

    private func focusRightWingWidth(baseWidth: CGFloat) -> CGFloat {
        // Focus pairings now mirror the default music spectrum width to keep the notch compact.
        return baseWidth
    }

    private func recordingRightWingWidth(baseWidth: CGFloat) -> CGFloat {
        // Keep recording pairings compact by reducing the width relative to the notch height.
        let absoluteMin: CGFloat = 38
        let preferredWidth = max(baseWidth * 0.6, 0)
        let maxWidth = min(baseWidth - 6, 52)
        let clampedPreferred = min(preferredWidth, maxWidth)
        return min(baseWidth, max(absoluteMin, clampedPreferred))
    }

    private func scaledWingWidth(baseWidth: CGFloat, centerBaseWidth: CGFloat, factor: CGFloat, extra: CGFloat) -> CGFloat {
        max(baseWidth, max(centerBaseWidth * factor, baseWidth + extra))
    }

    @ViewBuilder
    private func albumArtBadge(for secondary: MusicSecondaryLiveActivity?, badgeSize: CGFloat) -> some View {
        if let secondary, badgeSize > 0 {
            ZStack {
                Circle()
                    .fill(Color.black)

                switch secondary {
                case .timer:
                    Image(systemName: "timer")
                        .font(.system(size: badgeSize * 0.55, weight: .semibold))
                        .foregroundStyle(timerAccentColor)
                case .reminder(let entry):
                    let accent = reminderColor(for: entry, now: reminderManager.currentDate)
                    Image(systemName: "clock")
                        .font(.system(size: badgeSize * 0.55, weight: .semibold))
                        .foregroundStyle(accent)
                case .focus(let mode):
                    mode.resolvedActiveIcon(usePrivateSymbol: true)
                        .renderingMode(.template)
                        .font(.system(size: badgeSize * 0.5, weight: .semibold))
                        .foregroundStyle(mode.accentColor)
                case .recording:
                    Circle()
                        .fill(Color.red)
                        .frame(width: badgeSize * 0.45, height: badgeSize * 0.45)
                        .modifier(PulsingModifier())
                case .capsLock:
                    Image(systemName: "capslock.fill")
                        .font(.system(size: badgeSize * 0.5, weight: .semibold))
                        .foregroundStyle(capsLockTintMode.color)
                case .extensionPayload(let payload):
                    ExtensionBadgeIconView(
                        descriptor: payload.descriptor.leadingIcon,
                        accent: payload.descriptor.accentColor.swiftUIColor,
                        size: badgeSize
                    )
                case .shelf:
                    Image(systemName: "tray.and.arrow.down.fill")
                        .font(.system(size: badgeSize * 0.50, weight: .semibold))
                        .foregroundStyle(.white)
                }
            }
            .frame(width: badgeSize, height: badgeSize)
            .shadow(color: .black.opacity(0.35), radius: 3, x: 0, y: 1)
            .transition(.opacity.combined(with: .scale))
        } else {
            EmptyView()
        }
    }

    private func badgeDisplaySize(for secondary: MusicSecondaryLiveActivity?, baseSize: CGFloat) -> CGFloat {
        guard let secondary else { return baseSize }
        switch secondary {
        default:
            return baseSize
        }
    }

    private func badgeOverlayOffset(for secondary: MusicSecondaryLiveActivity?, badgeSize: CGFloat) -> CGSize {
        guard let secondary else { return CGSize(width: badgeSize * 0.2, height: badgeSize * 0.25) }
        switch secondary {
        default:
            return CGSize(width: badgeSize * 0.2, height: badgeSize * 0.25)
        }
    }

    @ViewBuilder
    private func musicRightWing(for secondary: MusicSecondaryLiveActivity?, notchHeight: CGFloat, trailingWidth: CGFloat) -> some View {
        switch secondary {
        case .timer:
            MusicTimerSupplementView(
                timerManager: timerManager,
                accentColor: timerAccentColor,
                showsCountdown: timerShowsCountdown,
                showsProgress: timerShowsProgress,
                progressStyle: timerProgressStyle,
                notchHeight: notchHeight
            )
        case .reminder(let entry):
            MusicReminderSupplementView(
                entry: entry,
                now: reminderManager.currentDate,
                style: reminderPresentationStyle,
                accent: reminderColor(for: entry, now: reminderManager.currentDate),
                notchHeight: notchHeight
            )
        case .capsLock(let showLabel):
            if showLabel {
                MusicCapsLockLabelView(color: capsLockTintMode.color)
            } else {
                spectrumView(forceSpectrum: true)
            }
        case .focus:
            spectrumView(forceSpectrum: true)
        case .recording:
            spectrumView(forceSpectrum: true, trailingInset: 6)
        case .extensionPayload(let payload):
            ExtensionMusicWingView(payload: payload, notchHeight: notchHeight, trailingWidth: trailingWidth)
        case .shelf(let count):
            // File count badge: bold white number, like a minimal pill
            Text("\(count)")
                .font(.system(.callout, design: .rounded, weight: .bold))
                .foregroundStyle(.white)
                .contentTransition(.numericText(countsDown: false))
                .animation(.smooth(duration: 0.3), value: count)
                .frame(alignment: .center)
        case .none:
            spectrumView(
                forceSpectrum: false,
                enableClosedPlayPauseOverlay: shouldShowClosedMusicWaveformPlayPauseOverlay(for: secondary)
            )
        }
    }

    @ViewBuilder
    private func SpectrumVisualizer(
        useMusicVisualizer: Bool,
        forceSpectrum: Bool
    ) -> some View {
        let width = CGFloat(Defaults[.visualizerBarCount]) * 4
        if useMusicVisualizer || forceSpectrum {
            Rectangle()
                .fill((Defaults[.coloredSpectrogram] ? Color(nsColor: musicManager.avgColor) : Color.gray).spectrogramGradient())
                .frame(width: 50, alignment: .center)
                .matchedGeometryEffect(id: "spectrum", in: albumArtNamespace)
                .mask {
                    AudioVisualizerView(isPlaying: $musicManager.isPlaying)
                        .frame(width: width, height: 12)
                }
        }
    }

    @ViewBuilder
    private func spectrumView(
        forceSpectrum: Bool,
        trailingInset: CGFloat = 0,
        enableClosedPlayPauseOverlay: Bool = false
    ) -> some View {
        // Without a custom animation to show, keep the spectrum rather than an empty slot.
        let showsSpectrum = useMusicVisualizer || selectedVisualizer == nil
        if showsSpectrum || forceSpectrum {
            SpectrumVisualizer(useMusicVisualizer: showsSpectrum, forceSpectrum: forceSpectrum)
                .blur(radius: (enableClosedPlayPauseOverlay && isHoveringClosedMusicWaveformControl) ? 2.4 : 0)
                .overlay {
                    if enableClosedPlayPauseOverlay {
                        ZStack {
                            RoundedRectangle(cornerRadius: 8)
                                .fill(Color.black.opacity(isHoveringClosedMusicWaveformControl ? 0.24 : 0.02))

                            Image(systemName: musicManager.isPlaying ? "pause.fill" : "play.fill")
                                .font(.system(size: 16, weight: .semibold))
                                .foregroundStyle(.white.opacity(isHoveringClosedMusicWaveformControl ? 0.98 : 0.0))
                                .contentTransition(.symbolEffect(.replace))
                        }
                        .padding(.horizontal, 14)
                        .padding(.vertical, 6)
                        .allowsHitTesting(false)
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .padding(.trailing, trailingInset)
                .animation(.smooth(duration: 0.16), value: isHoveringClosedMusicWaveformControl)
                .animation(.smooth(duration: 0.2), value: musicManager.isPlaying)
        } else {
            LottieAnimationView()
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    private var timerAccentColor: Color {
        switch timerIconColorMode {
        case .adaptive:
            if let presetId = timerManager.activePresetId,
               let preset = timerPresets.first(where: { $0.id == presetId }) {
                return preset.color
            }
            return timerManager.timerColor
        case .solid:
            return timerSolidColor
        }
    }

    private func reminderIconName(for reminder: ReminderLiveActivityManager.ReminderEntry, now: Date) -> String {
        isReminderCritical(reminder, now: now) ? ReminderLiveActivityManager.criticalIconName : ReminderLiveActivityManager.standardIconName
    }

    private func isReminderCritical(_ reminder: ReminderLiveActivityManager.ReminderEntry, now: Date) -> Bool {
        let window = TimeInterval(Defaults[.reminderSneakPeekDuration])
        guard window > 0 else { return false }
        let remaining = reminder.event.start.timeIntervalSince(now)
        return remaining > 0 && remaining <= window
    }

    private func extensionSecondaryPayloadID(for secondary: MusicSecondaryLiveActivity?) -> String? {
        guard case let .extensionPayload(payload) = secondary else { return nil }
        return payload.id
    }

    private func resolvedExtensionMusicPayload() -> ExtensionLiveActivityPayload? {
        let candidates = extensionLiveActivityManager.sortedActivities(for: true)
        guard let payload = candidates.first else {
            ExtensionRoutingDiagnostics.shared.logSuppression(
                .music,
                reason: "no eligible coexistence payloads",
                pendingCount: candidates.count
            )
            ExtensionRoutingDiagnostics.shared.reset(.music)
            return nil
        }

        guard enableExtensionLiveActivities else {
            ExtensionRoutingDiagnostics.shared.logSuppression(
                .music,
                reason: "feature toggle disabled",
                pendingCount: candidates.count
            )
            return nil
        }

        guard closedMusicContentEnabled else {
            ExtensionRoutingDiagnostics.shared.logSuppression(
                .music,
                reason: "music content disabled",
                pendingCount: candidates.count
            )
            return nil
        }

        guard vm.notchState == .closed else {
            ExtensionRoutingDiagnostics.shared.logSuppression(
                .music,
                reason: "notch is \(vm.notchState)",
                pendingCount: candidates.count
            )
            return nil
        }

        guard !vm.hideOnClosed else {
            ExtensionRoutingDiagnostics.shared.logSuppression(
                .music,
                reason: "hideOnClosed engaged (fullscreen)",
                pendingCount: candidates.count
            )
            return nil
        }

        guard !lockScreenManager.isLocked else {
            ExtensionRoutingDiagnostics.shared.logSuppression(
                .music,
                reason: "lock screen currently active",
                pendingCount: candidates.count
            )
            return nil
        }

        guard !isMusicHUDDeferredAfterUnlock else {
            ExtensionRoutingDiagnostics.shared.logSuppression(
                .music,
                reason: "waiting for lock screen unlock animation to finish",
                pendingCount: candidates.count
            )
            return nil
        }

        guard coordinator.musicLiveActivityEnabled else {
            ExtensionRoutingDiagnostics.shared.logSuppression(
                .music,
                reason: "music live activity disabled in settings",
                pendingCount: candidates.count
            )
            return nil
        }

        ExtensionRoutingDiagnostics.shared.logDisplay(.music, payload: payload)
        return payload
    }

    private func resolvedExtensionStandalonePayload(excluding musicPayloadID: String?) -> ExtensionLiveActivityPayload? {
        let baseCandidates = extensionLiveActivityManager.sortedActivities()
        guard !baseCandidates.isEmpty else {
            ExtensionRoutingDiagnostics.shared.logSuppression(
                .standalone,
                reason: "no active extension payloads",
                pendingCount: 0
            )
            ExtensionRoutingDiagnostics.shared.reset(.standalone)
            return nil
        }

        let candidates = baseCandidates.filter { $0.id != musicPayloadID }
        guard let payload = candidates.first else {
            if let musicPayloadID {
                ExtensionRoutingDiagnostics.shared.logSuppression(
                    .standalone,
                    reason: "all pending payloads are paired with music (\(musicPayloadID))",
                    pendingCount: baseCandidates.count
                )
            } else {
                ExtensionRoutingDiagnostics.shared.logSuppression(
                    .standalone,
                    reason: "no standalone payloads after filtering",
                    pendingCount: baseCandidates.count
                )
                ExtensionRoutingDiagnostics.shared.reset(.standalone)
            }
            return nil
        }

        guard enableExtensionLiveActivities else {
            ExtensionRoutingDiagnostics.shared.logSuppression(
                .standalone,
                reason: "feature toggle disabled",
                pendingCount: candidates.count
            )
            return nil
        }

        guard vm.notchState == .closed else {
            ExtensionRoutingDiagnostics.shared.logSuppression(
                .standalone,
                reason: "notch is \(vm.notchState)",
                pendingCount: candidates.count
            )
            return nil
        }

        guard !vm.hideOnClosed else {
            ExtensionRoutingDiagnostics.shared.logSuppression(
                .standalone,
                reason: "hideOnClosed engaged (fullscreen)",
                pendingCount: candidates.count
            )
            return nil
        }

        guard !lockScreenManager.isLocked else {
            ExtensionRoutingDiagnostics.shared.logSuppression(
                .standalone,
                reason: "lock screen currently active",
                pendingCount: candidates.count
            )
            return nil
        }

        guard vm.effectiveClosedNotchHeight > 0 else {
            ExtensionRoutingDiagnostics.shared.logSuppression(
                .standalone,
                reason: "effective notch height is \(vm.effectiveClosedNotchHeight)",
                pendingCount: candidates.count
            )
            return nil
        }

        guard !isCurrentScreenExpansionVisible else {
            ExtensionRoutingDiagnostics.shared.logSuppression(
                .standalone,
                reason: "expanding view \(String(describing: currentScreenExpansionType ?? coordinator.expandingView.type)) visible",
                pendingCount: candidates.count
            )
            return nil
        }

        ExtensionRoutingDiagnostics.shared.logDisplay(.standalone, payload: payload)
        return payload
    }

    private func extensionStandaloneLayout(for payload: ExtensionLiveActivityPayload, notchHeight: CGFloat, isHovering: Bool) -> ExtensionStandaloneLayout {
        let outerHeight = notchHeight
        let contentHeight = max(0, notchHeight - (isHovering ? 0 : 12))
        let leadingWidth = max(contentHeight, 44)
        let centerWidth: CGFloat = max(vm.closedNotchSize.width + (isHovering ? 8 : 0), 96)
        let trailingWidth = ExtensionLayoutMetrics.trailingWidth(
            for: payload,
            baseWidth: leadingWidth,
            maxWidth: leadingWidth + centerWidth * 0.6
        )
        let totalWidth = leadingWidth + centerWidth + trailingWidth
        return ExtensionStandaloneLayout(
            totalWidth: totalWidth,
            outerHeight: outerHeight,
            contentHeight: contentHeight,
            leadingWidth: leadingWidth,
            centerWidth: centerWidth,
            trailingWidth: trailingWidth
        )
    }

    @MainActor
    private final class ExtensionRoutingDiagnostics {
        static let shared = ExtensionRoutingDiagnostics()

        enum Channel: Hashable {
            case music
            case standalone

            var label: String {
                switch self {
                case .music:
                    return "music pairing"
                case .standalone:
                    return "standalone notch"
                }
            }
        }

        private var lastMessages: [Channel: String] = [:]

        func logSuppression(_ channel: Channel, reason: String, pendingCount: Int) {
            log("Extension \(channel.label) suppressed: \(reason) (pending: \(pendingCount))", channel: channel)
        }

        func logDisplay(_ channel: Channel, payload: ExtensionLiveActivityPayload) {
            log("Extension \(channel.label) showing \(payload.descriptor.id) from \(payload.bundleIdentifier)", channel: channel)
        }

        func reset(_ channel: Channel) {
            lastMessages.removeValue(forKey: channel)
        }

        private func log(_ message: String, channel: Channel) {
            guard Defaults[.extensionDiagnosticsLoggingEnabled] else { return }
            guard lastMessages[channel] != message else { return }
            lastMessages[channel] = message
            Logger.log(message, category: .extensions)
        }
    }
    
    @ViewBuilder
    var dragDetector: some View {
        if lockScreenManager.isLocked {
            EmptyView()
        } else if Defaults[.dynamicShelf] && !Defaults[.enableMinimalisticUI] {
            // iMac：收起态的翅膀会让窗口比展开态还宽（见 AppDelegate.applyingIslandWingFloor），
            // 拖放的命中区不跟着撑——还是只盖当前页签这一块，免得文件拖到菜单栏上就误开暂存
            Color.clear
                .frame(maxWidth: dynamicNotchSize.width + 24, maxHeight: .infinity)
                .contentShape(Rectangle())
                .onDrop(of: [.data], isTargeted: $vm.dragDetectorTargeting) { providers in
                    // iMac：投放大厅开着、可大厅的拖放面没接管这一次拖动（拖的不是文件）时，松手落在
                    // 这里：交给大厅按默认目标处理，走的还是「拖到刘海上松手就进暂存」那条路
                    if islandDropLobby.isActive {
                        islandDropLobby.detectorReceivedDrop(providers, on: vm)
                    }
                    return true
                }
                .onChange(of: vm.anyDropZoneTargeting) { _, isTargeted in
                    // iMac：投放大厅。拖着东西进来时它先接手（岛照旧由下面那句展开到暂存页，内容换成大厅）；
                    // 它开着的那段时间里探测器报的「离开」是它把手里的拖动交给了大厅的拖放面，不算结束——
                    // 收岛、还原都由大厅在拖动真正结束时自己做
                    if islandDropLobby.handleDetectorTargeting(isTargeted, on: vm) {
                        return
                    }
                    if isTargeted, vm.notchState == .closed {
                        openNotch(target: .shelf)
                    } else if !isTargeted {
                        if vm.dropEvent {
                            vm.dropEvent = false
                            return
                        }

                        vm.dropEvent = false
                        if !shouldPreventAutoClose() {
                            vm.close()
                        }
                    }
                }
        } else {
            EmptyView()
        }
    }

    // MARK: - Private Methods
    private func openNotch(target: NotchViews? = nil) {
        vm.open(target: target)
    }

    private func shouldShowClosedMusicWaveformPlayPauseOverlay(for secondary: MusicSecondaryLiveActivity?) -> Bool {
        guard secondary == nil else { return false }
        return isClosedMusicGestureContext && !Defaults[.openNotchOnHover]
    }

    private var isClosedMusicGestureContext: Bool {
        vm.notchState == .closed
            && coordinator.musicLiveActivityEnabled
            && closedMusicContentEnabled
            && !vm.hideOnClosed
            && !lockScreenManager.isLocked
            && !isMusicHUDDeferredAfterUnlock
            && !isCurrentScreenExpansionVisible
            && (!musicManager.isPlayerIdle || musicManager.bundleIdentifier != nil)
            && !coordinator.firstLaunch
    }

    private func handleClosedMusicWaveformTapIfNeeded() -> Bool {
        guard shouldShowClosedMusicWaveformPlayPauseOverlay(for: nil),
              isHoveringClosedMusicWaveformControl else {
            return false
        }

        if Defaults[.enableHaptics] {
            triggerHapticIfAllowed()
        }
        musicManager.playPause()
        return true
    }

    private func hiddenHoverActivationContainsMouse(_ location: NSPoint = NSEvent.mouseLocation) -> Bool {
        guard let screen = currentScreen else {
            return false
        }

        let horizontalPadding: CGFloat = 8
        let activationWidth = vm.closedNotchSize.width + horizontalPadding * 2
        let activationHeight = max(vm.closedNotchSize.height + zeroHeightHoverPadding, 14)

        // Centred on the notch whatever the menu-bar placement: every placement
        // keeps the surface's middle there.
        // iMac：水平拖动后悬停激活区跟着窗口中心
        let centerX = islandWindow?.frame.midX ?? screen.frame.midX
        let activationRect = CGRect(
            x: centerX - activationWidth / 2,
            y: screen.frame.maxY - activationHeight,
            width: activationWidth,
            height: activationHeight
        )

        return activationRect.contains(location)
    }

    /// Cancels every long-lived task / event monitor this view owns. Called from
    /// `.onDisappear` and from `vm.onViewTeardown` on window close. Idempotent.
    private func performViewTeardown() {
        if isTrackingMenuBar {
            isTrackingMenuBar = false
            menuBarLayout.stopTracking()
        }
        hoverTask?.cancel()
        stopHoverClickMonitor()
        stopHiddenEdgeHoverPolling()
        stopFullscreenPointerMonitor()
        stopRetainedHoverExitWatchdog()
        cancelMusicControlWindowSync()
        hideMusicControlWindow()
        cancelMusicControlVisibilityTimer()
        clearMusicControlVisibilityDeadline()
        musicControlSuppressionTask?.cancel()
        isHoveringClosedMusicWaveformControl = false
    }

    private func startHiddenEdgeHoverPolling() {
        guard hiddenEdgeHoverPollingTask == nil else { return }

        hiddenEdgeHoverPollingTask = Task { @MainActor in
            while !Task.isCancelled {
                if self.shouldUseHiddenEdgeHoverPolling {
                    let hovering = self.hiddenHoverActivationContainsMouse()
                    if hovering != self.isHovering {
                        self.handleHover(hovering)
                    }
                } else if self.isHovering && self.interactionsEnabled {
                    let stillInside = self.vm.notchState == .open
                        ? self.isMouseOverOpenNotchHitArea()
                        : self.isMouseOverClosedNotchHitArea()
                    if !stillInside {
                        self.hoverTask?.cancel()
                        self.stopHoverClickMonitor()
                        self.finishHoverExit()
                    }
                } else {
                    // Nothing to watch: stop instead of waking every second for
                    // the life of the app. Hovering or hide-until-hover start
                    // the poll again.
                    break
                }

                try? await Task.sleep(for: .milliseconds(self.hiddenEdgeHoverPollingIntervalMs()))
            }

            // A cancelled poll was already cleared by `stopHiddenEdgeHoverPolling`,
            // which may have started its replacement since.
            if !Task.isCancelled {
                self.hiddenEdgeHoverPollingTask = nil
            }
        }
    }

    private func hiddenEdgeHoverPollingIntervalMs() -> Int {
        shouldUseHiddenEdgeHoverPolling ? 50 : 100
    }

    private func stopHiddenEdgeHoverPolling() {
        hiddenEdgeHoverPollingTask?.cancel()
        hiddenEdgeHoverPollingTask = nil
    }

    /// Whether hover over the closed notch has to be followed from the pointer
    /// position. On macOS 27 a fullscreen Space keeps the top edge of a notched
    /// display for its own menu bar reveal, so the notch panel never receives
    /// hover there and could not be opened while hidden in fullscreen (#757).
    private var needsFullscreenPointerMonitor: Bool {
        guard #available(macOS 27, *) else { return false }
        return vm.hideOnClosed
            && vm.notchState == .closed
            && !isNonNotchScreen
            && interactionsEnabled
    }

    /// Follows pointer moves (event-driven, no polling) only while the closed
    /// notch is hidden in fullscreen. Once the notch opens, the regular hover
    /// handling and the hover-exit check of `startHiddenEdgeHoverPolling` take over.
    private func syncFullscreenPointerMonitor() {
        guard needsFullscreenPointerMonitor else {
            stopFullscreenPointerMonitor()
            return
        }
        guard fullscreenPointerMonitor == nil else { return }

        fullscreenPointerMonitor = NSEvent.addGlobalMonitorForEvents(matching: [.mouseMoved]) { _ in
            Task { @MainActor in
                guard self.needsFullscreenPointerMonitor else { return }
                let hovering = self.isMouseOverClosedNotchHitArea()
                if hovering != self.isHovering {
                    self.handleHover(hovering)
                }
            }
        }
    }

    private func stopFullscreenPointerMonitor() {
        if let fullscreenPointerMonitor {
            NSEvent.removeMonitor(fullscreenPointerMonitor)
            self.fullscreenPointerMonitor = nil
        }
    }

    private func startHoverClickMonitor() {
        guard Defaults[.openNotchOnHover] else { return }
        guard !isConnectivityHUDVisible else { return }
        guard !recordingLiveActivityVisibleOnClosedNotch else { return }
        guard hoverClickMonitor == nil else { return }

        let handleClick: @Sendable () -> Void = { [weak vm, weak lockScreenManager] in
            Task { @MainActor in
                guard let vm, let lockScreenManager else { return }
                guard !lockScreenManager.isLocked else { return }
                guard vm.notchState == .closed else { return }
                guard !self.isConnectivityHUDVisible else { return }
                guard !self.recordingOpenGestureLocked else { return }
                guard !self.coordinator.isHoverOpenSuppressed else { return }
                guard self.isHovering else { return }
                guard !self.handleClosedMusicWaveformTapIfNeeded() else { return }
                // iMac：这一下点在翅膀里的通知上——那是通知自己的主动作，不是「展开岛」
                guard !IslandWings.shared.isNotificationHovered else { return }
                if Defaults[.enableHaptics] {
                    self.triggerHapticIfAllowed()
                }
                self.openNotch()
            }
        }

        // Global monitor catches clicks outside the app window (e.g. when
        // the cursor is at the very top screen edge and the click goes to
        // the system rather than our panel).
        hoverClickMonitor = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown]) { _ in
            handleClick()
        }

        // Local monitor catches clicks that DO hit our window — at the
        // screen edge SwiftUI's .onTapGesture may not fire reliably, but
        // the NSEvent local monitor will.
        hoverClickLocalMonitor = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown]) { event in
            handleClick()
            return event
        }
    }

    private func stopHoverClickMonitor() {
        if let hoverClickMonitor {
            NSEvent.removeMonitor(hoverClickMonitor)
            self.hoverClickMonitor = nil
        }
        if let hoverClickLocalMonitor {
            NSEvent.removeMonitor(hoverClickLocalMonitor)
            self.hoverClickLocalMonitor = nil
        }
    }


    // MARK: - Hover Management
    
    /// Handle hover state changes with debouncing
    private func handleHover(_ hovering: Bool) {
        // iMac：水平拖动过程中窗口跟着指针走，悬停进出会抖；不展开也不收起，松手后再说
        if isDraggingIslandHorizontally {
            hoverTask?.cancel()
            return
        }
        // Ignore false hover-exit when the cursor is still on the panel: growing
        // the panel swaps its tracking area under a cursor that never moved, and
        // AppKit reports that as an exit without ever reporting the enter again.
        if !hovering, shouldRetainHoverExit() {
            startRetainedHoverExitWatchdog()
            return
        }

        hoverTask?.cancel()

        if hovering {
            if !recordingLiveActivityVisibleOnClosedNotch {
                startHoverClickMonitor()
            }
        } else {
            stopHoverClickMonitor()
            if isHoveringClosedMusicWaveformControl {
                withAnimation(.smooth(duration: 0.16)) {
                    isHoveringClosedMusicWaveformControl = false
                }
            }
        }

        if hovering {
            stopRetainedHoverExitWatchdog()
            withAnimation(.bouncy.speed(1.2)) {
                isHovering = true
            }

            if vm.notchState == .closed && Defaults[.enableHaptics] {
                triggerHapticIfAllowed()
            }

            let shouldFocusTimerTab = enableTimerFeature && timerDisplayMode == .tab && timerManager.isTimerActive && !enableMinimalisticUI

            guard vm.notchState == .closed,
                !isSneakPeekVisibleOnCurrentScreen,
                !isConnectivityHUDVisible,
                !recordingLiveActivityVisibleOnClosedNotch,
                (Defaults[.openNotchOnHover] || shouldFocusTimerTab) else { return }

            hoverTask = Task {
                try? await Task.sleep(for: .seconds(Defaults[.minimumHoverDuration]))
                guard !Task.isCancelled else { return }
                // iMac：指针正停在翅膀里的通知上时不展开（悬停是在看正文、让通知的计时停一停），
                // 挪开之后再往下走
                while IslandWings.shared.isNotificationHovered, !Task.isCancelled {
                    try? await Task.sleep(for: .milliseconds(80))
                }
                guard !Task.isCancelled else { return }

                await MainActor.run {
                    guard self.vm.notchState == .closed,
                          self.isHovering,
                          !self.isDraggingIslandHorizontally,
                          !self.recordingManager.isRecording,
                          !self.recordingLiveActivityVisibleOnClosedNotch,
                          !self.isSneakPeekVisibleOnCurrentScreen,
                          !self.isConnectivityHUDVisible,
                          !self.coordinator.isHoverOpenSuppressed else { return }

                    self.openNotch(target: shouldFocusTimerTab ? .timer : nil)
                }
            }
        } else {
            hoverTask = Task {
                try? await Task.sleep(for: .milliseconds(100))
                guard !Task.isCancelled else { return }

                await MainActor.run {
                    if self.shouldRetainHoverExit() {
                        self.startRetainedHoverExitWatchdog()
                        return
                    }
                    self.finishHoverExit()
                }
            }
        }
    }

    private func finishHoverExit() {
        withAnimation(.bouncy.speed(1.2)) {
            isHovering = false
        }

        if vm.notchState == .open && !shouldPreventAutoClose() {
            vm.close()
        }
    }

    /// Whether a hover-exit report should be ignored because the cursor is
    /// demonstrably still on the panel.
    ///
    /// `.onHover` is what closes the notch, so a false exit closes it right after
    /// it opened (see #457). The panel is only a few points tall while closed, so
    /// a cursor parked on the screen's top pixel counts as on it.
    private func shouldRetainHoverExit(_ location: NSPoint = NSEvent.mouseLocation) -> Bool {
        guard isHovering || vm.notchState == .open else { return false }

        if vm.notchState == .open {
            return isMouseOverOpenNotchHitArea(location)
        }

        guard let screen = currentScreen,
              location.y >= screen.frame.maxY - 1.5 else {
            return false
        }

        return isMouseOverClosedNotchHitArea(location)
    }

    /// Watches the cursor after a hover-exit report was retained, because AppKit
    /// will not report another exit for the tracking area that produced it. Two
    /// consecutive samples off the panel finish the exit for real.
    private func startRetainedHoverExitWatchdog() {
        guard retainedHoverExitWatchdogTask == nil else { return }

        retainedHoverExitWatchdogGeneration &+= 1
        let generation = retainedHoverExitWatchdogGeneration

        retainedHoverExitWatchdogTask = Task { @MainActor in
            var consecutiveOutsideSamples = 0

            while !Task.isCancelled {
                try? await Task.sleep(for: .milliseconds(80))
                guard !Task.isCancelled else { break }
                // A retained exit on the closed notch has to be finished too, or
                // `isHovering` stays set and the notch stays enlarged (or revealed
                // with "Hide until hovered") until it is opened and closed (#487).
                guard self.vm.notchState == .open || self.isHovering else { break }

                if self.shouldRetainHoverExit() {
                    consecutiveOutsideSamples = 0
                    continue
                }

                consecutiveOutsideSamples += 1
                guard consecutiveOutsideSamples >= 2 else { continue }

                self.stopHoverClickMonitor()
                self.finishHoverExit()
                break
            }

            if self.retainedHoverExitWatchdogGeneration == generation {
                self.retainedHoverExitWatchdogTask = nil
            }
        }
    }

    private func stopRetainedHoverExitWatchdog() {
        retainedHoverExitWatchdogGeneration &+= 1
        retainedHoverExitWatchdogTask?.cancel()
        retainedHoverExitWatchdogTask = nil
    }

    private func isMouseOverClosedNotchHitArea(_ location: NSPoint = NSEvent.mouseLocation) -> Bool {
        guard let screen = currentScreen else {
            return false
        }

        let closedHeight = vm.effectiveClosedNotchHeight + (isHovering ? 8 : 0)
        let closedWidth = max(vm.closedNotchSize.width + (isHovering ? 8 : 0), 96)
        let recordingSize = recordingHUDLayout.size(
            closedNotchSize: vm.closedNotchSize,
            effectiveClosedNotchHeight: vm.effectiveClosedNotchHeight
        )
        let height = max(closedHeight, recordingSize?.height ?? 0) + 6
            + PinnedLyricsView.reservedHeight(isEligible: pinnedLyricsVisible,
                availability: musicManager.lyricsAvailability, context: pinnedLyricContext)
        // The live activity's wings (album art, waveform, HUD text) reach well
        // past the physical notch. Measuring only the notch made a pointer
        // resting on a wing count as outside: the hover poll and the retained
        // exit then dropped the hover, the surface shrank, AppKit reported a
        // fresh enter and the activity shook in a loop (#444, #943).
        let placement = closedActivityPlacement
        let surfaceWidth = (placement == .retracted ? retractedClosedContentWidth : closedContentWidth)
            + notchHorizontalPadding * 2
        let baseWidth = max(max(closedWidth, recordingSize?.width ?? 0) + 24, 0)
        let width = max(baseWidth, surfaceWidth)
        // Gathered wings move the whole surface to one side (see
        // `closedSurfaceOffset`); the hit area moves with it.
        // iMac：水平拖动后的岛心 = 窗口中心（窗口会挪），再加收拢翅膀的整体偏移
        let centreX = (islandWindow?.frame.midX ?? screen.frame.midX) + closedSurfaceOffset
        var minX = centreX - width / 2
        var maxX = centreX + width / 2
        // iMac：翅膀左右不对称时布局照样按对称报宽（见 `IslandClosedWingLayout`），空出来的那一侧
        // 槽里什么都没画。它不算悬停区：鼠标一过中间那块的边就算离开，和看得见的黑面一致
        if placement != .retracted, islandWingMetrics.renderedSpan > 0 {
            let half = islandCoreSlotWidth / 2 + notchHorizontalPadding
            let leading = islandWingMetrics.leading.rendered
            let trailing = islandWingMetrics.trailing.rendered
            var barMinX = centreX - half
            var barMaxX = centreX + half
            switch placement {
            case .centered, .retracted:
                if islandWidthSymmetricWings {
                    let reach = max(leading, trailing)
                    barMinX -= reach
                    barMaxX += reach
                } else {
                    barMinX -= leading
                    barMaxX += trailing
                }
            case .trailing:
                barMaxX += trailing + leading
            case .leading:
                barMinX -= leading + trailing
            }
            // 刘海本体那一块照旧留余量
            minX = min(barMinX, centreX - baseWidth / 2)
            maxX = max(barMaxX, centreX + baseWidth / 2)
        }
        let minY = screen.frame.maxY - height

        return location.x >= minX && location.x <= maxX
            && location.y >= minY && location.y <= screen.frame.maxY
    }

    /// The visible open notch, not its window. The window is kept at the
    /// largest size the notch can take (plus shadow and HUD allowances) so it
    /// never resizes under the content; testing against it kept the notch open
    /// for seconds after the pointer had visibly left it.
    private func isMouseOverOpenNotchHitArea(_ location: NSPoint = NSEvent.mouseLocation) -> Bool {
        // iMac：露在面板右下角外面的小锁也算在岛上——整颗圆（含往外放的 2pt 余量）都算，
        // 按圆算，和悬停判定形状（`IslandNotchHitShape`）里的那颗圆一个口径
        if isInsideIslandLockCircle(location) {
            return true
        }
        guard let screen = currentScreen else { return isPointInsideNotchWindow(location) }
        let tolerance: CGFloat = 4
        // Same extents the open layout is framed with (see `rootBodyView`).
        let size = dynamicNotchSize
        let width = size.width + 24 + tolerance * 2
        let height = size.height + 12 + pillTopOffset + tolerance
        let centerX = islandWindow?.frame.midX ?? screen.frame.midX
        let rect = CGRect(x: centerX - width / 2,
                          y: screen.frame.maxY - height,
                          width: width,
                          height: height)
        return frameContainsPointIncludingTopEdge(rect, location)
    }

    private func isPointInsideNotchWindow(_ point: CGPoint = NSEvent.mouseLocation) -> Bool {
        if let appDelegate = AppDelegate.shared {
            if Defaults[.showOnAllDisplays] {
                return appDelegate.windows.values.contains(where: { frameContainsPointIncludingTopEdge($0.frame, point) })
            }
            if let window = appDelegate.window {
                return frameContainsPointIncludingTopEdge(window.frame, point)
            }
        }

        return NSApp.windows.contains(where: { frameContainsPointIncludingTopEdge($0.frame, point) })
    }

    /// `CGRect.contains` is half-open on max edges; the top pixel needs inclusive maxY.
    private func frameContainsPointIncludingTopEdge(_ frame: CGRect, _ point: CGPoint) -> Bool {
        point.x >= frame.minX && point.x <= frame.maxX
            && point.y >= frame.minY && point.y <= frame.maxY
    }
    
    /// Track-level reservation. A sneak peek hides only the overlaid words.
    private var pinnedLyricsVisible: Bool {
        PinnedLyricsView.shouldReserve(
            lyricsEnabled: enableLyrics,
            pinEnabled: pinLyricsWhenClosed,
            surfaceEligible: vm.notchState == .closed && !vm.hideOnClosed
                && !lockScreenManager.isLocked && musicManager.isPlaying,
            availability: musicManager.lyricsAvailability
        )
    }

    // Helper function to check if any popovers are active
    private func hasAnyActivePopovers() -> Bool {
     return vm.isBatteryPopoverActive || 
         vm.isTimerPopoverActive ||
         vm.isPerAppVolumePopoverActive ||
         vm.isMediaOutputPopoverActive ||
         vm.isReminderPopoverActive
    }

    private func shouldPreventAutoClose() -> Bool {
        // Dragging a shelf item out necessarily takes the cursor off the notch.
        // Without this, the hover-exit timer closes the panel mid-drag, tearing
        // down the NSView that is acting as the drag source and cancelling the
        // session — an independent second cause of "drag-out doesn't work".
        coordinator.firstLaunch || hasAnyActivePopovers() || vm.isAutoCloseSuppressed || ShelfSelectionModel.shared.isDragging || SharingStateManager.shared.preventNotchClose
            // iMac：小组件板的小锁、拖动卡片排序（指针会离开刘海）、编辑模式
            || IslandBoardState.shared.preventsAutoClose
    }
    
    // Helper to prevent rapid haptic feedback
    private func triggerHapticIfAllowed() {
        let now = Date()
        if now.timeIntervalSince(lastHapticTime) > 0.3 { // Minimum 300ms between haptics
            haptics.toggle()
            lastHapticTime = now
        }
    }
    
    // Estimate the height required for minimalistic overrides (notably web content) and clamp it to the notch bounds.
   
    // MARK: - Gesture Handling
    
    private func handleDownGesture(translation: CGFloat, phase: NSEvent.Phase) {
        handleScrollGesture(isDownward: true, translation: translation, phase: phase)
    }
    
    private func handleUpGesture(translation: CGFloat, phase: NSEvent.Phase) {
        handleScrollGesture(isDownward: false, translation: translation, phase: phase)
    }

    private func handleScrollGesture(isDownward: Bool, translation: CGFloat, phase: NSEvent.Phase) {
        guard !isDraggingIslandHorizontally else { return }
        // Reset before any guard: if the notch state, calendar hover or the
        // gesture settings change mid-scroll, the handlers below bail out and
        // would otherwise leave the content blurred until relaunch.
        if phase == .ended || phase == .cancelled {
            resetGestureProgress()
        }

        let reverse = Defaults[.reverseScrollGestures]
        let shouldOpen = isDownward ? !reverse : reverse

        if shouldOpen {
            handleOpenScrollGesture(translation: translation, phase: phase)
        } else {
            guard Defaults[.closeGestureEnabled] else { return }
            handleCloseScrollGesture(translation: translation, phase: phase)
        }
    }

    private func handleOpenScrollGesture(translation: CGFloat, phase: NSEvent.Phase) {
        guard vm.notchState == .closed else { return }
        guard !recordingOpenGestureLocked else { return }

        withAnimation(.smooth) {
            gestureProgress = (translation / Defaults[.gestureSensitivity]) * 20
        }

        if phase == .ended {
            withAnimation(.smooth) {
                gestureProgress = .zero
            }
        }

        if translation > Defaults[.gestureSensitivity] {
            if Defaults[.enableHaptics] {
                triggerHapticIfAllowed()
            }
            withAnimation(.smooth) {
                gestureProgress = .zero
            }
            openNotch()
        }
    }

    private func resetGestureProgress() {
        guard gestureProgress != .zero else { return }
        withAnimation(.smooth) {
            gestureProgress = .zero
        }
    }

    private var recordingOpenGestureLocked: Bool {
        recordingLiveActivityVisibleOnClosedNotch
    }

    private func handleCloseScrollGesture(translation: CGFloat, phase: NSEvent.Phase) {
        guard vm.notchState == .open, !vm.isHoveringCalendar, !vm.isScrollGestureActive else { return }

        withAnimation(.smooth) {
            gestureProgress = (translation / Defaults[.gestureSensitivity]) * -20
        }

        if phase == .ended {
            withAnimation(.smooth) {
                gestureProgress = .zero
            }
        }

        if translation > Defaults[.gestureSensitivity] {
            withAnimation(.smooth) {
                gestureProgress = .zero
                isHovering = false
            }
            vm.close()

            if Defaults[.enableHaptics] {
                triggerHapticIfAllowed()
            }
        }
    }

    private func handleSkipGesture(direction: MusicManager.SkipDirection, translation: CGFloat, phase: NSEvent.Phase) {
        if phase == .ended {
            skipGestureActiveDirection = nil
            return
        }

        guard canPerformSkipGesture() else {
            skipGestureActiveDirection = nil
            return
        }

        if skipGestureActiveDirection == nil && translation > Defaults[.gestureSensitivity] {
            let effectiveDirection: MusicManager.SkipDirection
            if Defaults[.reverseSwipeGestures] {
                effectiveDirection = direction == .forward ? .backward : .forward
            } else {
                effectiveDirection = direction
            }
            skipGestureActiveDirection = effectiveDirection

            if Defaults[.enableHaptics] {
                triggerHapticIfAllowed()
            }

            musicManager.handleSkipGesture(direction: effectiveDirection)
        }
    }

    private func canPerformSkipGesture() -> Bool {
        let canSkipInOpenHome = vm.notchState == .open && coordinator.currentView == .home
        let canSkipInClosedMusic = !Defaults[.openNotchOnHover] && isClosedMusicGestureContext

        return enableHorizontalMusicGestures
            && (canSkipInOpenHome || canSkipInClosedMusic)
            // iMac：开了水平拖动后，收起态的横向拖拽归拖动灵动岛（不然一边挪岛一边切歌）
            && !(islandAllowHorizontalDrag && vm.notchState == .closed)
            && (!musicManager.isPlayerIdle || musicManager.bundleIdentifier != nil)
            && !lockScreenManager.isLocked
            && !hasAnyActivePopovers()
            && !vm.isHoveringCalendar
            && !vm.isHoveringSwipeableTabBar
            && !vm.isScrollGestureActive
    }

    private func handleMusicControlPlaybackChange(isPlaying: Bool) {
        guard musicControlWindowEnabled else { return }

        if isPlaying {
            clearMusicControlVisibilityDeadline()
            requestMusicControlWindowSyncIfHidden()
        } else {
            extendMusicControlVisibilityAfterPause()
        }
    }

    private func handleMusicControlIdleChange(isIdle: Bool) {
        guard musicControlWindowEnabled else { return }

        if isIdle {
            if musicControlVisibilityDeadline == nil {
                extendMusicControlVisibilityAfterPause()
            }
        } else if musicManager.isPlaying {
            clearMusicControlVisibilityDeadline()
        }
    }

    private func handleStandardMediaControlsAvailabilityChange() {
        guard musicControlWindowEnabled else {
            hideMusicControlWindow()
            return
        }

        if standardMediaControlsActive {
            if musicManager.isPlaying || !musicManager.isPlayerIdle {
                clearMusicControlVisibilityDeadline()
            }
            enqueueMusicControlWindowSync(forceRefresh: true)
        } else {
            cancelMusicControlWindowSync()
            hideMusicControlWindow()
            clearMusicControlVisibilityDeadline()
            hasPendingMusicControlSync = false
            pendingMusicControlForceRefresh = false
        }
    }

    private func extendMusicControlVisibilityAfterPause() {
        let deadline = Date().addingTimeInterval(musicControlPauseGrace)
        musicControlVisibilityDeadline = deadline
        scheduleMusicControlVisibilityCheck(deadline: deadline)
        requestMusicControlWindowSyncIfHidden()
    }

    private func clearMusicControlVisibilityDeadline() {
        musicControlVisibilityDeadline = nil
        cancelMusicControlVisibilityTimer()
    }

    private func scheduleMusicControlVisibilityCheck(deadline: Date) {
        cancelMusicControlVisibilityTimer()

        let interval = max(0, deadline.timeIntervalSinceNow)

        musicControlHideTask = Task.detached(priority: .background) { [interval] in
            if interval > 0 {
                let nanoseconds = UInt64(interval * 1_000_000_000)
                try? await Task.sleep(nanoseconds: nanoseconds)
            }

            guard !Task.isCancelled else { return }

            await MainActor.run {
                if let currentDeadline = musicControlVisibilityDeadline, currentDeadline <= Date() {
                    musicControlVisibilityDeadline = nil
                }

                enqueueMusicControlWindowSync(forceRefresh: false)

                musicControlHideTask = nil
            }
        }
    }

    private func cancelMusicControlVisibilityTimer() {
        musicControlHideTask?.cancel()
        musicControlHideTask = nil
    }

    private func musicControlVisibilityIsActive() -> Bool {
        if musicManager.isPlaying {
            return true
        }

        guard let deadline = musicControlVisibilityDeadline else { return false }
        return Date() <= deadline
    }

    private func suppressMusicControlWindowUpdates() {
        isMusicControlWindowSuppressed = true
        musicControlSuppressionTask?.cancel()
        musicControlSuppressionTask = nil
    }

    private func releaseMusicControlWindowUpdates(after delay: TimeInterval) {
        musicControlSuppressionTask?.cancel()
        musicControlSuppressionTask = Task { [delay] in
            if delay > 0 {
                let nanoseconds = UInt64(delay * 1_000_000_000)
                try? await Task.sleep(nanoseconds: nanoseconds)
            }

            guard !Task.isCancelled else { return }

            await MainActor.run {
                if vm.notchState == .closed && !lockScreenManager.isLocked && !isMusicHUDDeferredAfterUnlock {
                    isMusicControlWindowSuppressed = false
                    triggerPendingMusicControlSyncIfNeeded()
                } else {
                    isMusicControlWindowSuppressed = true
                }
                musicControlSuppressionTask = nil
            }
        }
    }

    private func triggerPendingMusicControlSyncIfNeeded() {
        guard hasPendingMusicControlSync else { return }

        let shouldForce = pendingMusicControlForceRefresh
        hasPendingMusicControlSync = false
        pendingMusicControlForceRefresh = false

        logMusicControlEvent("Flushing pending floating window sync (force: \(shouldForce))")
        scheduleMusicControlWindowSync(forceRefresh: shouldForce, bypassSuppression: true)
    }

    private func shouldDeferMusicControlSync() -> Bool {
        vm.notchState != .closed
            || lockScreenManager.isLocked
            || isMusicHUDDeferredAfterUnlock
            || isMusicControlWindowSuppressed
    }

    private func enqueueMusicControlWindowSync(forceRefresh: Bool, delay: TimeInterval = 0) {
        if shouldDeferMusicControlSync() {
            hasPendingMusicControlSync = true
            if forceRefresh {
                pendingMusicControlForceRefresh = true
            }
            logMusicControlEvent("Queued floating window sync (force: \(forceRefresh)) while deferred")
            return
        }

        logMusicControlEvent("Scheduling floating window sync (force: \(forceRefresh), delay: \(delay))")
        scheduleMusicControlWindowSync(forceRefresh: forceRefresh, delay: delay)
    }

    private func shouldShowMusicControlWindow() -> Bool {
        guard musicControlWindowEnabled,
              coordinator.musicLiveActivityEnabled,
              standardMediaControlsActive,
              vm.notchState == .closed,
              !vm.hideOnClosed,
              !lockScreenManager.isLocked,
              !isMusicHUDDeferredAfterUnlock,
              !isMusicControlWindowSuppressed else {
            return false
        }

        return musicControlVisibilityIsActive()
    }

    private func scheduleMusicControlWindowSync(forceRefresh: Bool, delay: TimeInterval = 0, bypassSuppression: Bool = false) {
        #if os(macOS)
        cancelMusicControlWindowSync()

        guard shouldShowMusicControlWindow() else {
            hasPendingMusicControlSync = false
            pendingMusicControlForceRefresh = false
            hideMusicControlWindow()
            return
        }

        if !bypassSuppression && (isMusicControlWindowSuppressed || lockScreenManager.isLocked || isMusicHUDDeferredAfterUnlock) {
            hasPendingMusicControlSync = true
            if forceRefresh {
                pendingMusicControlForceRefresh = true
            }
            return
        }

        hasPendingMusicControlSync = false
        pendingMusicControlForceRefresh = false

        let syncDelay = max(0, delay)

        pendingMusicControlTask = Task.detached(priority: .userInitiated) { [forceRefresh, syncDelay] in
            if syncDelay > 0 {
                let nanoseconds = UInt64(syncDelay * 1_000_000_000)
                try? await Task.sleep(nanoseconds: nanoseconds)
            }

            guard !Task.isCancelled else { return }

            await MainActor.run {
                if shouldShowMusicControlWindow() {
                    logMusicControlEvent("Running floating window sync (force: \(forceRefresh))")
                    syncMusicControlWindow(forceRefresh: forceRefresh)
                } else {
                    logMusicControlEvent("Skipping floating window sync (conditions changed)")
                    hideMusicControlWindow()
                }

                pendingMusicControlTask = nil
            }
        }
        #endif
    }

    private func cancelMusicControlWindowSync() {
        pendingMusicControlTask?.cancel()
        pendingMusicControlTask = nil
    }

    #if os(macOS)
    private struct MusicControlWindowContentKey: Hashable {
        let isPlaying: Bool
        let isPlayerIdle: Bool
        let bundleIdentifier: String?
        let skipBehavior: String
        let skipGestureToken: Int?
    }

    private var musicControlWindowContentRevision: AnyHashable {
        AnyHashable(
            MusicControlWindowContentKey(
                isPlaying: musicManager.isPlaying,
                isPlayerIdle: musicManager.isPlayerIdle,
                bundleIdentifier: musicManager.bundleIdentifier,
                skipBehavior: Defaults[.musicSkipBehavior].rawValue,
                skipGestureToken: musicManager.skipGesturePulse?.token
            )
        )
    }

    private func currentMusicControlWindowMetrics() -> MusicControlWindowMetrics {
        MusicControlWindowMetrics(
            notchHeight: max(vm.closedNotchSize.height, vm.effectiveClosedNotchHeight),
            notchWidth: vm.closedNotchSize.width + (isHovering ? 8 : 0),
            rightWingWidth: max(0, vm.effectiveClosedNotchHeight - (isHovering ? 0 : 12) + gestureProgress / 2),
            cornerRadius: activeCornerRadiusInsets.closed.bottom,
            spacing: 36,
            contentRevision: musicControlWindowContentRevision
        )
    }

    private func syncMusicControlWindow(forceRefresh: Bool = false) {
        let notchAvailable = vm.effectiveClosedNotchHeight > 0 && vm.closedNotchSize.width > 0
        let targetVisible = shouldShowMusicControlWindow() && notchAvailable

        if targetVisible {
            let metrics = currentMusicControlWindowMetrics()
            if !isMusicControlWindowVisible {
                let didPresent = MusicControlWindowManager.shared.present(using: vm, metrics: metrics)
                isMusicControlWindowVisible = didPresent
            } else if forceRefresh {
                let didRefresh = MusicControlWindowManager.shared.refresh(using: vm, metrics: metrics)
                if !didRefresh {
                    MusicControlWindowManager.shared.hide()
                    isMusicControlWindowVisible = false
                }
            }
        } else if isMusicControlWindowVisible {
            MusicControlWindowManager.shared.hide()
            isMusicControlWindowVisible = false
        }
    }

    private func hideMusicControlWindow() {
        if isMusicControlWindowVisible {
            MusicControlWindowManager.shared.hide()
            isMusicControlWindowVisible = false
        }
    }
    #else
    private func syncMusicControlWindow(forceRefresh: Bool = false) {}

    private func hideMusicControlWindow() {}
    #endif

    private func shouldFixSizeForSneakPeek() -> Bool {
        guard isSneakPeekVisibleOnCurrentScreen else { return false }
        let style = resolvedSneakPeekStyle()
        
        // Check for extension sneak peek
        if case .extensionLiveActivity = coordinator.sneakPeek.type {
            return vm.notchState == .closed && style == .standard
        }
        
        // Original logic for other types
        let isMusicSneak = coordinator.sneakPeek.type == .music && vm.notchState == .closed && !vm.hideOnClosed && style == .standard
        let isTimerSneak = coordinator.sneakPeek.type == .timer && !vm.hideOnClosed && style == .standard
        let isReminderSneak = coordinator.sneakPeek.type == .reminder && !vm.hideOnClosed && style == .standard
        let isOtherSneak = coordinator.sneakPeek.type != .music && coordinator.sneakPeek.type != .timer && coordinator.sneakPeek.type != .reminder && vm.notchState == .closed
        
        return isMusicSneak || isTimerSneak || isReminderSneak || isOtherSneak
    }

    private func resolvedSneakPeekStyle() -> SneakPeekStyle {
        if case .extensionLiveActivity = coordinator.sneakPeek.type {
            return .standard
        }
        return coordinator.sneakPeek.styleOverride ?? Defaults[.sneakPeekStyles]
    }
}

private enum MusicSecondaryLiveActivity: Equatable {
    case timer
    case reminder(ReminderLiveActivityManager.ReminderEntry)
    case recording
    case focus(FocusModeType)
    case capsLock(showLabel: Bool)
    case extensionPayload(ExtensionLiveActivityPayload)
    case shelf(count: Int)

    var id: String {
        switch self {
        case .timer:
            return "timer"
        case .reminder(let entry):
            return "reminder-\(entry.id)"
        case .recording:
            return "recording"
        case .focus(let mode):
            return "focus-\(mode.rawValue)"
        case .capsLock(let showLabel):
            return showLabel ? "caps-lock-label" : "caps-lock-icon"
        case .extensionPayload(let payload):
            return "extension-\(payload.id)"
        case .shelf(let count):
            return "shelf-\(count)"
        }
    }
}

private struct MusicTimerSupplementView: View {
    @ObservedObject var timerManager: TimerManager
    let accentColor: Color
    let showsCountdown: Bool
    let showsProgress: Bool
    let progressStyle: TimerProgressStyle
    let notchHeight: CGFloat

    private var clampedProgress: Double {
        min(max(timerManager.progress, 0), 1)
    }

    private var showsRingProgress: Bool {
        showsProgress && progressStyle == .ring
    }

    private var showsBarProgress: Bool {
        showsProgress && progressStyle == .bar
    }

    private var countdownText: String {
        timerManager.formattedRemainingTime()
    }

    private var countdownTextWidth: CGFloat {
        max(1, TimerSupplementMetrics.countdownTextWidth(for: countdownText))
    }

    private var countdownFrameWidth: CGFloat {
        TimerSupplementMetrics.countdownFrameWidth(for: countdownText)
    }

    private var timerNameFrameWidth: CGFloat {
        TimerSupplementMetrics.timerNameFrameWidth(for: timerManager.timerName)
    }

    private var ringDiameter: CGFloat {
        max(min(notchHeight - 4, 26), 20)
    }

    var body: some View {
        HStack(spacing: showsRingProgress && showsCountdown ? 8 : 0) {
            if showsRingProgress {
                ringView
            }

            if showsCountdown {
                countdownStack
            } else if showsBarProgress {
                standaloneBarView
            } else {
                timerNameView
            }
        }
        .frame(maxWidth: .infinity, alignment: .trailing)
    }

    private var countdownStack: some View {
        VStack(alignment: .trailing, spacing: showsBarProgress ? 4 : 0) {
            Text(countdownText)
                .font(.system(size: 13, weight: .semibold, design: .monospaced))
                .foregroundColor(timerManager.isOvertime ? .red : .white)
                .lineLimit(1)
                .fixedSize(horizontal: true, vertical: false)
                .frame(width: countdownFrameWidth, alignment: .trailing)

            if showsBarProgress {
                barView(width: countdownTextWidth)
            }
        }
        .padding(.trailing, 2)
        .frame(maxWidth: .infinity, alignment: .trailing)
    }

    private var ringView: some View {
        ZStack {
            Circle()
                .stroke(Color.white.opacity(0.18), lineWidth: 3)
            Circle()
                .trim(from: 0, to: clampedProgress)
                .stroke(accentColor, style: StrokeStyle(lineWidth: 3, lineCap: .round))
                .rotationEffect(.degrees(-90))
                .animation(.smooth(duration: 0.25), value: clampedProgress)
        }
        .frame(width: ringDiameter, height: ringDiameter)
        .frame(width: max(ringDiameter + 4, 30), height: notchHeight, alignment: .center)
    }

    private var standaloneBarView: some View {
        barView(width: 68)
            .frame(maxWidth: .infinity, alignment: .trailing)
    }

    private var timerNameView: some View {
        Text(timerManager.timerName)
            .font(.system(size: 12, weight: .medium))
            .foregroundColor(.white)
            .lineLimit(1)
            .frame(width: timerNameFrameWidth, alignment: .trailing)
    }

    private func barView(width: CGFloat) -> some View {
        Capsule()
            .fill(Color.white.opacity(0.15))
            .frame(width: width, height: 4)
            .overlay(alignment: .leading) {
                Capsule()
                    .fill(accentColor)
                    .frame(width: width * max(0, CGFloat(clampedProgress)), height: 4)
                    .animation(.smooth(duration: 0.25), value: clampedProgress)
            }
    }

}

private struct MusicReminderSupplementView: View {
    let entry: ReminderLiveActivityManager.ReminderEntry
    let now: Date
    let style: ReminderPresentationStyle
    let accent: Color
    let notchHeight: CGFloat

    var body: some View {
        Group {
            switch style {
            case .ringCountdown:
                ringCountdownView
            case .digital:
                digitalCountdownView
            case .minutes:
                minutesCountdownView
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .trailing)
    }

    private var ringCountdownView: some View {
        ZStack {
            Circle()
                .stroke(Color.white.opacity(0.15), lineWidth: 3)
            Circle()
                .trim(from: 0, to: progressValue)
                .stroke(accent, style: StrokeStyle(lineWidth: 3, lineCap: .round))
                .rotationEffect(.degrees(-90))
                .animation(.smooth(duration: 0.25), value: progressValue)
        }
        .frame(width: ringDiameter, height: ringDiameter)
        .frame(width: max(ringDiameter + 4, 26), height: notchHeight, alignment: .center)
    }

    private var digitalCountdownView: some View {
        Text(digitalCountdownText)
            .font(.system(size: 15, weight: .semibold, design: .monospaced))
            .foregroundColor(accent)
            .contentTransition(.numericText())
            .animation(.smooth(duration: 0.25), value: digitalCountdownText)
            .frame(width: digitalFrameWidth, alignment: .trailing)
            .frame(height: notchHeight, alignment: .center)
    }

    private var minutesCountdownView: some View {
        Text(minutesCountdownText)
            .font(.system(size: 13, weight: .semibold))
            .foregroundColor(accent)
            .frame(width: minutesFrameWidth, alignment: .trailing)
            .frame(height: notchHeight, alignment: .center)
    }

    private var progressValue: Double {
        guard entry.leadTime > 0 else { return 1 }
        let remaining = max(entry.event.start.timeIntervalSince(now), 0)
        let elapsed = entry.leadTime - remaining
        return min(max(elapsed / entry.leadTime, 0), 1)
    }

    private var digitalCountdownText: String {
        ReminderSupplementMetrics.digitalCountdownText(for: entry, now: now)
    }

    private var minutesCountdownText: String {
        ReminderSupplementMetrics.minutesCountdownText(for: entry, now: now)
    }

    private var ringDiameter: CGFloat {
        ReminderSupplementMetrics.ringDiameter(for: notchHeight)
    }

    private var digitalFrameWidth: CGFloat {
        ReminderSupplementMetrics.digitalFrameWidth(for: digitalCountdownText)
    }

    private var minutesFrameWidth: CGFloat {
        ReminderSupplementMetrics.minutesFrameWidth(for: minutesCountdownText)
    }
}

private struct MusicCapsLockLabelView: View {
    let color: Color

    var body: some View {
        Text("Caps Lock")
            .font(.system(size: 13, weight: .semibold))
            .foregroundColor(color)
            .lineLimit(1)
            .frame(maxWidth: .infinity, alignment: .trailing)
            .contentTransition(.opacity)
    }
}

#if canImport(AppKit)
private typealias MusicSupplementFont = NSFont
#elseif canImport(UIKit)
private typealias MusicSupplementFont = UIFont
#endif

private enum TimerSupplementMetrics {
    static func countdownTextWidth(for text: String) -> CGFloat {
        // Measure with a fully monospaced font (matching the `.monospaced` design used
        // to render) so hour-format times like 1:00:00 aren't under-measured and clipped.
        musicMeasureText(text, font: MusicSupplementFont.monospacedSystemFont(ofSize: 13, weight: .semibold))
    }

    static func countdownFrameWidth(for text: String) -> CGFloat {
        max(countdownTextWidth(for: text) + 16, 72)
    }

    static func timerNameFrameWidth(for text: String) -> CGFloat {
        guard !text.isEmpty else { return 64 }
        let width = musicMeasureText(text, font: MusicSupplementFont.systemFont(ofSize: 12, weight: .medium))
        return max(width + 14, 64)
    }
}

private enum ReminderSupplementMetrics {
    static func digitalCountdownText(for entry: ReminderLiveActivityManager.ReminderEntry, now: Date) -> String {
        let remaining = max(entry.event.start.timeIntervalSince(now), 0)
        let totalSeconds = Int(remaining.rounded(.down))
        let minutes = totalSeconds / 60
        let seconds = totalSeconds % 60
        return String(format: "%02d:%02d", minutes, seconds)
    }

    static func minutesCountdownText(for entry: ReminderLiveActivityManager.ReminderEntry, now: Date) -> String {
        let remaining = max(entry.event.start.timeIntervalSince(now), 0)
        let minutes = max(1, Int(ceil(remaining / 60)))
        return minutes == 1 ? "in 1 min" : "in \(minutes) min"
    }

    static func digitalFrameWidth(for text: String) -> CGFloat {
        let width = musicMeasureText(text, font: MusicSupplementFont.monospacedDigitSystemFont(ofSize: 15, weight: .semibold))
        return max(width + 18, 76)
    }

    static func minutesFrameWidth(for text: String) -> CGFloat {
        let width = musicMeasureText(text, font: MusicSupplementFont.systemFont(ofSize: 13, weight: .semibold))
        return max(width + 18, 88)
    }

    static func ringDiameter(for notchHeight: CGFloat) -> CGFloat {
        max(min(notchHeight - 12, 22), 16)
    }
}

private func musicMeasureText(_ text: String, font: MusicSupplementFont) -> CGFloat {
    guard !text.isEmpty else { return 0 }
    let attributes: [NSAttributedString.Key: Any] = [.font: font]
    return CGFloat(ceil(NSAttributedString(string: text, attributes: attributes).size().width))
}

struct FullScreenDropDelegate: DropDelegate {
    @Binding var isTargeted: Bool
    let onDrop: () -> Void

    func dropEntered(info _: DropInfo) {
        isTargeted = true
    }

    func dropExited(info _: DropInfo) {
        isTargeted = false
    }

    func performDrop(info _: DropInfo) -> Bool {
        isTargeted = false
        onDrop()
        return true
    }
}
