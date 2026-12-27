import Defaults
import Foundation
import SwiftUI

/// 右键快切菜单和灵动岛设置共用的几个开关：改这些偏好时带着各自需要的连带动作，两处的读法也一样，
/// 不会出现菜单里是「开」、设置里是「关」（保持展开 / 跟随主屏 / 极简界面只在设置里用，放一起是因为它们都要带动作）
enum IslandSettingBindings {
    /// 「悬停展开」。关掉后手势要开着，否则没法用滑动收放
    static var opensOnHover: Binding<Bool> {
        Binding(
            get: { Defaults[.openNotchOnHover] },
            set: { value in
                Defaults[.openNotchOnHover] = value
                if !value { Defaults[.enableGestures] = true }
            }
        )
    }

    /// 「保持展开」：开了马上锁上（板子正显示着的话），关了马上解锁
    static var keepsExpanded: Binding<Bool> {
        Binding(
            get: { Defaults[.islandKeepExpanded] },
            set: { value in
                Defaults[.islandKeepExpanded] = value
                // Binding 的 setter 是 Sendable 闭包，板子状态在主线程上；开关只在主线程被拨
                MainActor.assumeIsolated { IslandBoardState.shared.keepExpanded = value }
            }
        )
    }

    /// 「展开方式」二选一（右键菜单用）：选「点按后展开」时点击展开也得是开着的，不然点了没反应
    static var expandsOnHoverOrClick: Binding<Bool> {
        Binding(
            get: { Defaults[.openNotchOnHover] },
            set: { value in
                opensOnHover.wrappedValue = value
                if !value { Defaults[.islandClickToExpand] = true }
            }
        )
    }

    /// 「多屏显示」。改了要通知窗口层按新的显示器数量建 / 拆刘海；通知里会关掉承载右键菜单的窗口，
    /// 不能在菜单动作的调用栈里同步发——排到下一轮
    static var showsOnAllDisplays: Binding<Bool> {
        Binding(
            get: { Defaults[.showOnAllDisplays] },
            set: { value in
                Defaults[.islandDisplayBuiltInOnly] = false
                Defaults[.showOnAllDisplays] = value
                DispatchQueue.main.async {
                    NotificationCenter.default.post(name: Notification.Name.showOnAllDisplaysChanged, object: nil)
                }
            }
        )
    }

    /// 「灵动岛显示策略」三档（仅内建屏 / 仅主屏 / 所有屏幕）。跨过「所有屏幕」边界要窗口层重建 / 拆多屏窗口；
    /// 「仅主屏 ↔ 仅内建屏」都在单窗口里，让窗口层重新选屏搬过去就行
    static var displayMode: Binding<IslandDisplayMode> {
        Binding(
            get: { IslandDisplayMode.current },
            set: { mode in
                let crossesMultiScreen = IslandDisplayMode.apply(mode)
                DispatchQueue.main.async {
                    if crossesMultiScreen {
                        NotificationCenter.default.post(name: Notification.Name.showOnAllDisplaysChanged, object: nil)
                    } else {
                        NotificationCenter.default.post(name: Notification.Name.selectedScreenChanged, object: nil)
                    }
                }
            }
        )
    }

    /// 「岛跟着主屏走」。改了要让窗口层重新摆位
    static var followsMainDisplay: Binding<Bool> {
        Binding(
            get: { Defaults[.automaticallySwitchDisplay] },
            set: { value in
                Defaults[.automaticallySwitchDisplay] = value
                DispatchQueue.main.async {
                    NotificationCenter.default.post(name: Notification.Name.automaticallySwitchDisplayChanged, object: nil)
                }
            }
        )
    }

    /// 「极简界面」。打开时上游会连带把收起动画换成新式（旧的收起动画在极简界面下不对）
    static var minimalisticUI: Binding<Bool> {
        Binding(
            get: { Defaults[.enableMinimalisticUI] },
            set: { value in
                Defaults[.enableMinimalisticUI] = value
                if value { Defaults[.useModernCloseAnimation] = true }
            }
        )
    }

    /// 「全屏时隐藏」。设置页里是个三档选择器（总是 / 仅当前播放的全屏 / 永不），开关带和右键菜单只放得下一档：
    /// 开 = 总是隐藏，关 = 永不隐藏；第三档去通用页选
    static var hidesInFullscreen: Binding<Bool> {
        Binding(
            get: { Defaults[.hideNotchOption] != .never },
            set: { value in
                Defaults[.hideNotchOption] = value ? .always : .never
                Defaults[.enableFullscreenMediaDetection] = value
            }
        )
    }
}
