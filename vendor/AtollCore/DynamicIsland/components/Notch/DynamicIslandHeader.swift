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

import Defaults
import SwiftUI

struct DynamicIslandHeader: View {
    @EnvironmentObject var vm: DynamicIslandViewModel
    @EnvironmentObject var webcamManager: WebcamManager
    @ObservedObject var batteryModel = BatteryStatusViewModel.shared
    @ObservedObject var coordinator = DynamicIslandViewCoordinator.shared
    @ObservedObject var shelfState = ShelfStateViewModel.shared
    @ObservedObject var timerManager = TimerManager.shared
    @ObservedObject var doNotDisturbManager = DoNotDisturbManager.shared
    @ObservedObject private var board = IslandBoardState.shared
    @State private var showTimerPopover = false
    @Default(.enableTimerFeature) var enableTimerFeature
    @Default(.timerDisplayMode) var timerDisplayMode
    @Default(.showBatteryIndicator) var showBatteryIndicator
    @Default(.showBatteryPercentInside) var showBatteryPercentInside
    @Default(.showMinimalisticBatteryIndicator) var showMinimalisticBatteryIndicator
    @Default(.enableMinimalisticUI) var enableMinimalisticUI
    @Default(.showKeepAwakeHeaderToggle) var showKeepAwakeHeaderToggle
    @Default(.keepAwakeEnabled) var keepAwakeEnabled
    @State private var showPerAppVolumePopover = false
    @Default(.enablePerAppVolume) var enablePerAppVolume
    @Default(.showPerAppVolumeIcon) var showPerAppVolumeIcon
    @Default(.tabBarPosition) var tabBarPosition
    
    /// Point size per symbol, so the row reads as one size.
    ///
    /// Equal point size is equal *cap height*, which is not equal optical size.
    /// Measured at 15pt medium: `gearshape` covers 289pt² of ink against
    /// `web.camera`'s 208 — 39% more. These sizes were solved so every glyph
    /// lands on the same ink height, which is what actually makes a mixed row
    /// look even.
    private static let headerGlyphSizes: [String: CGFloat] = [
        "web.camera": 14.5,
        "timer": 14.4,
        "gearshape": 14.2,
        // Not solved against measured ink the way the others were: the three
        // sliders stand slightly taller than `timer`, so this trims to match.
        "slider.vertical.3": 13.8,
        "cup.and.saucer": 14.0,
        "cup.and.saucer.fill": 14.0
    ]

    /// One glyph in the header row, on a common centre.
    ///
    /// The 20pt box clears the largest frame any of these symbols asks for,
    /// so none of them is clipped — a smaller box silently cuts the tall ones.
    private func headerGlyph(_ name: String, color: Color = .white) -> some View {
        Image(systemName: name)
            .foregroundColor(color)
            .font(.system(size: Self.headerGlyphSizes[name] ?? 14.4, weight: .medium))
            .frame(width: 20, height: 20)
    }
    
    var body: some View {
        HStack(spacing: 0) {
            HStack {
                // With the tab bar on the left it is drawn beside the content
                // instead, so the header keeps only its trailing controls.
                if !enableMinimalisticUI && tabBarPosition == .top {
                    let shouldShowTabs = coordinator.alwaysShowTabs || vm.notchState == .open || !shelfState.items.isEmpty
                    if shouldShowTabs {
                        TabSelectionView()
                    }
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .opacity(vm.notchState == .closed ? 0 : 1)
            .blur(radius: vm.notchState == .closed ? 20 : 0)
            .animation(.smooth.delay(0.1), value: vm.notchState)
            .zIndex(2)
            .padding(8)

            if vm.notchState == .open {
                let spacerWidth = min(vm.closedNotchSize.width, 300)
                Rectangle()
                    .fill(enableMinimalisticUI ? .clear : (NSScreen.screen(named: coordinator.selectedScreen)?.safeAreaInsets.top ?? 0 > 0 ? .black : .clear))
                    .frame(width: spacerWidth)
                    .mask {
                        NotchShape()
                    }
            }

            // 30pt targets sitting 4pt apart read as one run of buttons rather
            // than as separate ones; 8 is the gap Apple leaves between controls
            // of this size.
            HStack(spacing: 8) {
                if vm.notchState == .open && !enableMinimalisticUI {
                    if Defaults[.showMirror] {
                        Button(action: {
                            vm.toggleCameraPreview()
                        }) {
                            Capsule()
                                .fill(.black)
                                .frame(width: 30, height: 30)
                                .overlay {
                                    headerGlyph("web.camera")
                                }
                        }
                        .buttonStyle(PlainButtonStyle())
                    }
                    
                    // Per-app 音量混音器（上游 #805）：按应用调音量/静音
                    // （iMac：这里原有的剪贴板按钮已随灵动岛自带的剪贴板一起删除）
                    if enablePerAppVolume && showPerAppVolumeIcon {
                        Button(action: {
                            withAnimation(.smooth) {
                                showPerAppVolumePopover.toggle()
                            }
                        }) {
                            Capsule()
                                .fill(.black)
                                .frame(width: 30, height: 30)
                                .overlay {
                                    headerGlyph("slider.vertical.3")
                                }
                        }
                        .buttonStyle(PlainButtonStyle())
                        .popover(isPresented: $showPerAppVolumePopover, arrowEdge: .bottom) {
                            PerAppVolumePopover()
                            .notchPopoverStyle()
                        }
                        .onChange(of: showPerAppVolumePopover) { isActive in
                            vm.isPerAppVolumePopoverActive = isActive

                            if !isActive {
                                DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) {
                                    vm.shouldRecheckHover.toggle()
                                }
                            }
                        }
                    }

                    // 快捷开关：防休眠（点亮 = 断言生效中）
                    if showKeepAwakeHeaderToggle {
                        Button {
                            // 先落局部再写 Defaults：@Default 包装在赋值后同步翻新，
                            // 闭包内再读 keepAwakeEnabled 拿到的已是新值，反馈会反向
                            let enabling = !keepAwakeEnabled
                            Defaults[.keepAwakeEnabled] = enabling
                            CaffeineManager.shared.refresh()
                            coordinator.toggleSneakPeek(
                                status: true,
                                type: .caffeine,
                                duration: 2.0,
                                value: enabling ? 1 : 0
                            )
                        } label: {
                            Capsule()
                                .fill(keepAwakeEnabled ? Color.green.opacity(0.28) : .black)
                                .frame(width: 30, height: 30)
                                .overlay {
                                    headerGlyph("cup.and.saucer.fill", color: keepAwakeEnabled ? .green : .white)
                                }
                        }
                        .buttonStyle(PlainButtonStyle())
                        .help(keepAwakeEnabled ? "防休眠：已开启（点按关闭）" : "防休眠：已关闭（点按开启）")
                    }

                    if Defaults[.enableTimerFeature] && timerDisplayMode == .popover {
                        Button(action: {
                            withAnimation(.smooth) {
                                showTimerPopover.toggle()
                            }
                        }) {
                            Capsule()
                                .fill(.black)
                                .frame(width: 30, height: 30)
                                .overlay {
                                    headerGlyph("timer")
                                }
                        }
                        .buttonStyle(PlainButtonStyle())
                        .popover(isPresented: $showTimerPopover, arrowEdge: .bottom) {
                            TimerPopover()
                            .notchPopoverStyle()
                        }
                        .onChange(of: showTimerPopover) { isActive in
                            vm.isTimerPopoverActive = isActive
                            if !isActive {
                                DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) {
                                    vm.shouldRecheckHover.toggle()
                                }
                            }
                        }
                    }
                    
                    // iMac：小组件板的两个按钮。小锁（点了保持展开，鼠标移走不收）在主页上出现，
                    // 锁着期间切到别的页签也在——不然没处解锁；编辑（添加 / 移除 / 排序小组件）
                    // 只在主页上，而且不绑「组件板正在显示」：进编辑本身就会把板子叫出来，
                    // 绑上的话移除卡片退回上游布局后这个入口就没了，岛上再也加不回来
                    let onHome = coordinator.currentView == .home && !enableMinimalisticUI
                    // iMac：小锁可以在设置里藏掉，但锁着的时候一定得有——不然没处解锁。
                    // 解锁后让岛复查一次悬停：在设置里关掉「保持展开」时指针不在岛上，不复查它就一直开着。
                    // 挂在一个看不见的占位视图上（不随着小锁按钮一起出没）
                    Color.clear
                        .frame(width: 0, height: 0)
                        .onChange(of: board.keepExpanded) { _, locked in
                            if !locked { vm.shouldRecheckHover.toggle() }
                        }
                    if onHome || board.keepExpanded {
                        let locked = board.keepExpanded
                        if Defaults[.islandShowsLockButton] || board.keepExpanded {
                            Button {
                                board.keepExpanded.toggle()
                            } label: {
                                Capsule()
                                    .fill(locked ? Color.white.opacity(0.22) : .black)
                                    .frame(width: 30, height: 30)
                                    .overlay {
                                        headerGlyph(locked ? "lock.fill" : "lock.open")
                                    }
                            }
                            .buttonStyle(PlainButtonStyle())
                            .help(locked ? "保持展开：已开启（点按取消）" : "保持展开：点按后鼠标移走也不收起")
                        }

                        if onHome {
                            Button {
                                withAnimation(.easeOut(duration: 0.15)) {
                                    board.isEditing.toggle()
                                    // 进编辑前先退出放大：放大态下其余卡片都不在板上，没法排
                                    if board.isEditing { board.expandedID = nil }
                                }
                            } label: {
                                Capsule()
                                    .fill(board.isEditing ? Color.white.opacity(0.22) : .black)
                                    .frame(width: 30, height: 30)
                                    .overlay {
                                        headerGlyph(board.isEditing ? "checkmark" : "slider.horizontal.3")
                                    }
                                }
                                .buttonStyle(PlainButtonStyle())
                                .help(board.isEditing ? "完成编辑" : "编辑小组件")
                        }
                    }

                    if Defaults[.settingsIconInNotch] {
                        Button(action: {
                            // iMac：岛内的设置入口直达「灵动岛」模块设置页（与其它模块面板一致），
                            // 不只是打开设置中心
                            ModuleSettingsShortcut.open(moduleID: "notch")
                        }) {
                            Capsule()
                                .fill(.black)
                                .frame(width: 30, height: 30)
                                .overlay {
                                    headerGlyph("gearshape")
                                }
                        }
                        .buttonStyle(PlainButtonStyle())
                    }
                    
                    // Screen Recording Indicator
                    if Defaults[.enableScreenRecordingDetection] && Defaults[.showRecordingIndicator] {
                        RecordingIndicator()
                            .frame(width: 30, height: 30) // Same size as other header elements
                    }

                    if Defaults[.enableDoNotDisturbDetection]
                        && Defaults[.showDoNotDisturbIndicator]
                        && doNotDisturbManager.isDoNotDisturbActive {
                        FocusIndicator()
                            .frame(width: 30, height: 30)
                            .transition(.opacity)
                    }
                }

                if vm.notchState == .open && showBatteryIndicator {
                    if enableMinimalisticUI {
                        // In minimalistic notch mode, show the battery pill only when
                        // showMinimalisticBatteryIndicator is enabled (and not DI mode).
                        if !shouldUseDynamicIslandMode(for: vm.screen) && showMinimalisticBatteryIndicator {
                            MinimalisticBatteryView(
                                levelBattery: batteryModel.levelBattery,
                                isPluggedIn: batteryModel.isPluggedIn,
                                isCharging: batteryModel.isCharging,
                                isInLowPowerMode: batteryModel.isInLowPowerMode,
                                bodyWidth: 28,
                                bodyHeight: 14,
                                isForNotification: false,
                                showPercentInside: showBatteryPercentInside
                            )
                            .padding(.trailing, 4)
                            .transition(.opacity.combined(with: .scale(scale: 0.85)))
                        }
                    } else {
                        DynamicIslandBatteryView(
                            batteryWidth: 30,
                            isCharging: batteryModel.isCharging,
                            isInLowPowerMode: batteryModel.isInLowPowerMode,
                            isPluggedIn: batteryModel.isPluggedIn,
                            levelBattery: batteryModel.levelBattery,
                            maxCapacity: batteryModel.maxCapacity,
                            timeToFullCharge: batteryModel.timeToFullCharge,
                            isForNotification: false
                        )
                    }
                }
            }
            .font(.system(.headline, design: .rounded))
            .frame(maxWidth: .infinity, alignment: .trailing)
            .opacity(vm.notchState == .closed ? 0 : 1)
            .blur(radius: vm.notchState == .closed ? 20 : 0)
            .animation(.smooth.delay(0.1), value: vm.notchState)
            .zIndex(2)
        }
        .foregroundColor(.gray)
        .environmentObject(vm)
        .onChange(of: enablePerAppVolume) { _, newValue in
            if !newValue {
                showPerAppVolumePopover = false
                vm.isPerAppVolumePopoverActive = false
            }
        }
        .onChange(of: enableTimerFeature) { _, newValue in
            if !newValue {
                showTimerPopover = false
                vm.isTimerPopoverActive = false
            }
        }
        .onChange(of: timerDisplayMode) { _, mode in
            if mode == .tab {
                showTimerPopover = false
                vm.isTimerPopoverActive = false
            }
        }
    }
}

#Preview {
    DynamicIslandHeader()
        .environmentObject(DynamicIslandViewModel())
        .environmentObject(WebcamManager.shared)
}
