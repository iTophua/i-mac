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

/// 展开态的页眉。iMac：结构对标 NookX——左边是品牌徽标（点它回主页）、启动台和只画图标的页签，
/// 中间给物理刘海留一段黑的占位，右边只留电池、⋯、编辑小组件、设置齿轮。
/// 上游原先摆在页眉上的几个快捷入口（镜像、按应用音量、防休眠、计时器弹窗）收在 ⋯ 的弹出菜单里。
/// 小锁不在页眉上了：它贴在展开面板的右下角（`IslandLockOverlay`，挂在 ContentView 里）
///
/// iMac：这个文件的页眉、⋯ 菜单、页眉左边那一行都是对着 NookX 重写的，和上游差别很大——
/// 以后同步上游时不要整文件覆盖，按需摘
struct DynamicIslandHeader: View {
    @EnvironmentObject var vm: DynamicIslandViewModel
    @EnvironmentObject var webcamManager: WebcamManager
    @ObservedObject var batteryModel = BatteryStatusViewModel.shared
    @ObservedObject var coordinator = DynamicIslandViewCoordinator.shared
    @ObservedObject var shelfState = ShelfStateViewModel.shared
    @ObservedObject var doNotDisturbManager = DoNotDisturbManager.shared
    @ObservedObject private var board = IslandBoardState.shared
    @Default(.showBatteryIndicator) var showBatteryIndicator
    @Default(.showBatteryPercentInside) var showBatteryPercentInside
    @Default(.showMinimalisticBatteryIndicator) var showMinimalisticBatteryIndicator
    @Default(.enableMinimalisticUI) var enableMinimalisticUI
    @Default(.showMirror) var showMirror
    @Default(.enablePerAppVolume) var enablePerAppVolume
    @Default(.showPerAppVolumeIcon) var showPerAppVolumeIcon
    @Default(.showKeepAwakeHeaderToggle) var showKeepAwakeHeaderToggle
    @Default(.enableTimerFeature) var enableTimerFeature
    @Default(.timerDisplayMode) var timerDisplayMode
    @Default(.tabBarPosition) var tabBarPosition

    /// ⋯ 菜单弹出着没有；弹出的是第一页还是「按应用音量」「计时器」那一页
    @State private var showHeaderMenu = false
    @State private var headerMenuPage: IslandHeaderMenuPage = .root
    /// 菜单是另一个窗口，指针一进去岛就报「移出」：开着期间拿它拦住自动收起（和右键菜单一样的做法）
    @State private var headerMenuToken = UUID()

    /// 右边图标的字号：和页签 / 启动台统一 15pt 中等粗、实心字形（NookX 实拍的样子；24pt 点击区不变）
    private static let controlPointSize: CGFloat = 15
    /// 右边图标之间的间距（上游的数：Apple 给这一档控件留的间隙）
    private static let controlSpacing: CGFloat = 8

    var body: some View {
        HStack(spacing: 0) {
            leading
            if vm.notchState == .open {
                notchSpacer
            }
            trailing
        }
        .foregroundColor(.gray)
        .environmentObject(vm)
        .onChange(of: enablePerAppVolume) { _, newValue in
            if !newValue { leaveHeaderMenuPage(.volume) }
        }
        .onChange(of: showPerAppVolumeIcon) { _, newValue in
            if !newValue { leaveHeaderMenuPage(.volume) }
        }
        .onChange(of: enableTimerFeature) { _, newValue in
            if !newValue { leaveHeaderMenuPage(.timer) }
        }
        .onChange(of: timerDisplayMode) { _, mode in
            if mode == .tab { leaveHeaderMenuPage(.timer) }
        }
        .onChange(of: hasHeaderMenuEntries) { _, hasEntries in
            // 菜单里一项都不剩了（比如把这几个功能都关了）：弹窗收掉。收掉时挂在上面的令牌才会还回去
            if !hasEntries { showHeaderMenu = false }
        }
    }

    // MARK: 左边

    /// 品牌徽标 + 启动台 + 页签。极简界面没有页眉；页签栏设在左侧时页签画在内容区旁边的
    /// 竖排栏里（上游的做法），这里只留徽标和启动台
    private var leading: some View {
        Group {
            if vm.notchState == .open, !enableMinimalisticUI {
                let shouldShowTabs = coordinator.alwaysShowTabs || vm.notchState == .open || !shelfState.items.isEmpty
                IslandHeaderLeading(showsTabs: tabBarPosition == .top && shouldShowTabs)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .opacity(vm.notchState == .closed ? 0 : 1)
        .blur(radius: vm.notchState == .closed ? 20 : 0)
        .animation(.smooth.delay(0.1), value: vm.notchState)
        .zIndex(2)
    }

    /// 物理刘海的那一段：盖一块和刘海同形的黑，左右两组都不会画到摄像头底下
    private var notchSpacer: some View {
        let spacerWidth = min(vm.closedNotchSize.width, 300)
        return Rectangle()
            .fill(enableMinimalisticUI ? .clear : (NSScreen.screen(named: coordinator.selectedScreen)?.safeAreaInsets.top ?? 0 > 0 ? .black : .clear))
            .frame(width: spacerWidth)
            .mask {
                NotchShape()
            }
    }

    // MARK: 右边

    private var trailing: some View {
        HStack(spacing: Self.controlSpacing) {
            battery

            if vm.notchState == .open && !enableMinimalisticUI {
                headerMenuButton
                editButton
                settingsButton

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
        }
        .padding(.trailing, enableMinimalisticUI ? 0 : 12)
        .font(.system(.headline, design: .rounded))
        .frame(maxWidth: .infinity, alignment: .trailing)
        .opacity(vm.notchState == .closed ? 0 : 1)
        .blur(radius: vm.notchState == .closed ? 20 : 0)
        .animation(.smooth.delay(0.1), value: vm.notchState)
        .zIndex(2)
    }

    // MARK: ⋯ 菜单

    /// 菜单里此刻有没有东西可列。一项都没有时 ⋯ 不占位
    private var hasHeaderMenuEntries: Bool {
        showMirror
            || (enablePerAppVolume && showPerAppVolumeIcon)
            || showKeepAwakeHeaderToggle
            || (Defaults[.enableTimerFeature] && timerDisplayMode == .popover)
    }

    private var headerMenuButton: some View {
        Button {
            headerMenuPage = .root
            showHeaderMenu = true
        } label: {
            if hasHeaderMenuEntries {
                IslandHeaderIconLabel(symbol: "ellipsis", pointSize: Self.controlPointSize, weight: .regular,
                                      isActive: showHeaderMenu)
            } else {
                Color.clear.frame(width: 0, height: 0)
            }
        }
        .buttonStyle(PlainButtonStyle())
        .disabled(!hasHeaderMenuEntries)
        .help("更多")
        .popover(isPresented: headerMenuPresented, arrowEdge: .bottom) {
            IslandHeaderMenuContent(page: $headerMenuPage)
                .notchPopoverStyle()
        }
        .onChange(of: showHeaderMenu) { _, _ in
            syncHeaderMenuActivity()
        }
        .onChange(of: headerMenuPage) { _, _ in
            syncHeaderMenuActivity()
        }
        #if DEBUG
        // 自测：notch.board name=menu:<页> 直接弹到那一页（菜单开着的时候换页也认）
        .onChange(of: board.debugHeaderMenuOpen) { _, _ in applyDebugHeaderMenuPage() }
        .onChange(of: board.debugHeaderMenuPage) { _, _ in applyDebugHeaderMenuPage() }
        #endif
    }

    #if DEBUG
    private func applyDebugHeaderMenuPage() {
        guard board.debugHeaderMenuOpen else { return }
        switch board.debugHeaderMenuPage {
        case "volume": headerMenuPage = .volume
        case "timer": headerMenuPage = .timer
        default: headerMenuPage = .root
        }
    }
    #endif

    private var headerMenuPresented: Binding<Bool> {
        Binding(
            get: {
                #if DEBUG
                // 自测：notch.board name=menu 让菜单弹出来（真的鼠标点不到）
                if board.debugHeaderMenuOpen { return true }
                #endif
                return showHeaderMenu
            },
            set: { presented in
                showHeaderMenu = presented
                #if DEBUG
                if !presented { board.debugHeaderMenuOpen = false }
                #endif
            }
        )
    }

    /// 弹窗开着 / 换页之后对一遍旗标。「按应用音量」「计时器」那两页原来各是一块弹窗，
    /// 上游靠这两个旗标知道弹窗开着（拦住自动收起）；现在换成同一块弹窗里的两页，旗标照旧
    private func syncHeaderMenuActivity() {
        let shown = showHeaderMenu
        vm.isPerAppVolumePopoverActive = shown && headerMenuPage == .volume
        vm.isTimerPopoverActive = shown && headerMenuPage == .timer
        if shown {
            vm.setAutoCloseSuppression(true, token: headerMenuToken)
        } else {
            vm.setAutoCloseSuppression(false, token: headerMenuToken)
            // 收掉之后指针多半不在岛上了：补一次复查（和右键菜单收起时的做法一样）
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) {
                vm.shouldRecheckHover.toggle()
            }
        }
    }

    /// 某一页对应的功能被关掉了：弹窗正停在那一页就退回第一页
    private func leaveHeaderMenuPage(_ page: IslandHeaderMenuPage) {
        guard headerMenuPage == page else { return }
        headerMenuPage = .root
        syncHeaderMenuActivity()
    }

    @ViewBuilder
    private var battery: some View {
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

    /// 编辑小组件 / 完成。只在主页上，而且不绑「组件板正在显示」：进编辑本身就会把板子叫出来，
    /// 绑上的话移除卡片退回上游布局后这个入口就没了，岛上再也加不回来
    @ViewBuilder
    private var editButton: some View {
        if coordinator.currentView == .home {
            IslandHeaderIcon(
                symbol: board.isEditing ? "checkmark" : "slider.horizontal.3",
                pointSize: Self.controlPointSize,
                weight: .regular,
                isActive: board.isEditing,
                help: board.isEditing ? "完成编辑" : "编辑小组件",
                showsChrome: true
            ) {
                // 进 / 出编辑模式会让面板变宽加高：和窗口尺寸过渡共用同一个动画（`IslandPanelMotion`），
                // 形状和窗口边缘一起变，收窄时内容不会被窗口先裁一截
                withAnimation(IslandPanelMotion.resizeAnimation) {
                    board.isEditing.toggle()
                    // 进编辑前先退出放大：放大态下其余卡片都不在板上，没法排
                    if board.isEditing { board.expandedID = nil }
                }
                // 退出编辑时面板会从 960 收回原来的宽度，而这颗「完成」就贴着旧的右缘——窗口一收窄，鼠标
                // 多半已经在窗口外面。给面板一点时间把动画播完再让悬停复查去收岛，别在收到一半时就没影了
                if !board.isEditing { IslandBoardState.shared.suppressAutoClose(for: 0.5) }
            }
        }
    }

    /// 设置：直达设置中心的「灵动岛」模块页（与其它模块面板一致）
    @ViewBuilder
    private var settingsButton: some View {
        if Defaults[.settingsIconInNotch] {
            IslandHeaderIcon(symbol: "gearshape", pointSize: Self.controlPointSize, weight: .regular, help: "灵动岛设置", showsChrome: true) {
                ModuleSettingsShortcut.open(moduleID: "notch")
            }
        }
    }
}

/// ⋯ 菜单的弹出内容：第一页是一列快捷入口；「按应用音量」「计时器」换成上游原来那两块弹窗的内容
///（视图、尺寸都没动，只是从各自挂一颗按钮改成挂在这颗 ⋯ 上）
private enum IslandHeaderMenuPage {
    case root
    case volume
    case timer
}

private struct IslandHeaderMenuContent: View {
    @Binding var page: IslandHeaderMenuPage

    @EnvironmentObject private var vm: DynamicIslandViewModel
    @ObservedObject private var coordinator = DynamicIslandViewCoordinator.shared
    @Default(.showMirror) private var showMirror
    @Default(.enablePerAppVolume) private var enablePerAppVolume
    @Default(.showPerAppVolumeIcon) private var showPerAppVolumeIcon
    @Default(.showKeepAwakeHeaderToggle) private var showKeepAwakeHeaderToggle
    @Default(.keepAwakeEnabled) private var keepAwakeEnabled
    @Default(.enableTimerFeature) private var enableTimerFeature
    @Default(.timerDisplayMode) private var timerDisplayMode

    var body: some View {
        switch page {
        case .root:
            rootList
        case .volume:
            subPage(backAt: .topLeading) { PerAppVolumePopover() }
        case .timer:
            // 上游计时器弹窗的左上角放着自己的蓝色图标，返回钮挪到右上角
            subPage(backAt: .topTrailing) { TimerPopover() }
        }
    }

    /// 子页：角上压一颗「‹」小圆钮回到菜单第一页。上游这两块弹窗原样不动（它们以前各自是独立的弹窗，
    /// 没有返回的入口）；钮压在弹窗里面而不是挂到外面，免得被弹窗的容器裁掉半截
    private func subPage<Content: View>(backAt: Alignment, @ViewBuilder _ content: () -> Content) -> some View {
        content()
            .overlay(alignment: backAt) {
                IslandCircleButton(
                    symbol: "chevron.left",
                    diameter: 20,
                    pointSize: 9,
                    fill: Color.white.opacity(0.14),
                    help: "返回"
                ) {
                    page = .root
                }
                .padding(8)
            }
    }

    private var rootList: some View {
        VStack(alignment: .leading, spacing: 2) {
            if showMirror {
                IslandHeaderMenuRow(
                    symbol: "web.camera",
                    title: vm.isCameraExpanded ? "收起镜像" : "打开镜像",
                    isChecked: vm.isCameraExpanded
                ) {
                    vm.toggleCameraPreview()
                }
            }
            if enablePerAppVolume && showPerAppVolumeIcon {
                IslandHeaderMenuRow(symbol: "slider.vertical.3", title: "按应用音量", opensPage: true) {
                    page = .volume
                }
            }
            if showKeepAwakeHeaderToggle {
                IslandHeaderMenuRow(symbol: "cup.and.saucer.fill", title: "防休眠", isChecked: keepAwakeEnabled) {
                    toggleKeepAwake()
                }
            }
            if enableTimerFeature && timerDisplayMode == .popover {
                IslandHeaderMenuRow(symbol: "timer", title: "计时器", opensPage: true) {
                    page = .timer
                }
            }
        }
        .padding(6)
        .frame(width: 196)
        .background(
            VisualEffectView(material: .hudWindow, blendingMode: .behindWindow)
                .cornerRadius(12)
        )
    }

    /// 快捷开关：防休眠（点亮 = 断言生效中）
    private func toggleKeepAwake() {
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
    }
}

/// ⋯ 菜单里的一行：图标 + 中文名；开关类的开着时右边打勾，点开另一页的右边带一个 ›
private struct IslandHeaderMenuRow: View {
    let symbol: String
    let title: String
    var isChecked = false
    var opensPage = false
    let action: () -> Void

    @State private var isHovering = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: 9) {
                Image(systemName: symbol)
                    .font(.system(size: 12, weight: .medium))
                    .frame(width: 16)
                Text(title)
                    .font(.system(size: 12))
                    .lineLimit(1)
                Spacer(minLength: 10)
                if isChecked {
                    Image(systemName: "checkmark")
                        .font(.system(size: 10, weight: .semibold))
                } else if opensPage {
                    Image(systemName: "chevron.right")
                        .font(.system(size: 9, weight: .semibold))
                        .foregroundStyle(.white.opacity(0.45))
                }
            }
            .foregroundStyle(.white.opacity(0.9))
            .padding(.horizontal, 10)
            .frame(height: 28)
            .background(
                RoundedRectangle(cornerRadius: 7, style: .continuous)
                    .fill(Color.white.opacity(isHovering ? 0.1 : 0))
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(PlainButtonStyle())
        .onHover { isHovering = $0 }
        .animation(.easeOut(duration: 0.1), value: isHovering)
    }
}

/// 页眉左边的一行：品牌徽标、启动台、页签
private struct IslandHeaderLeading: View {
    let showsTabs: Bool

    @ObservedObject private var coordinator = DynamicIslandViewCoordinator.shared
    @EnvironmentObject private var vm: DynamicIslandViewModel

    /// 图标之间的间距，从宽到窄依次试：徽标和页签都得落在物理刘海左边，
    /// 面板窄、页签多的时候先收紧间距。12 是 NookX 实拍的间距（徽标到图标 10、图标之间 11）
    private static let gaps: [CGFloat] = [12, 10, 8, 6, 4]

    var body: some View {
        ViewThatFits(in: .horizontal) {
            ForEach(Self.gaps, id: \.self) { gap in
                row(gap: gap)
            }
        }
        .padding(.leading, 12)
    }

    private func row(gap: CGFloat) -> some View {
        HStack(spacing: gap) {
            IslandBrandBadge(isOnHome: coordinator.currentView == .home, showsShortcut: vm.showsShortcutBadges)
            // 启动台不是页签：点一下打开 iMac 自己的启动台面板（岛上不再做一个应用网格）
            IslandHeaderIcon(symbol: "square.grid.2x2.fill", pointSize: 15, weight: .medium, help: "打开启动台") {
                LauncherModule.shared.show()
            }
            if showsTabs {
                TabSelectionView(horizontalSpacing: gap)
            }
        }
    }
}

#Preview {
    DynamicIslandHeader()
        .environmentObject(DynamicIslandViewModel())
        .environmentObject(WebcamManager.shared)
}
