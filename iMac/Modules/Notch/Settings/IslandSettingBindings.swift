import Defaults
import Foundation
import SwiftUI

/// 右键快切菜单和设置页「外观 › 概览」的开关带共用的几个开关：改这些偏好时带着各自需要的连带动作，
/// 两处的读法也一样，不会出现菜单里是「开」、设置里是「关」（保持展开只在设置页用，放一起是因为它也要带动作）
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

    /// 「点击展开」
    static var clicksToExpand: Binding<Bool> {
        Binding(
            get: { Defaults[.islandClickToExpand] },
            set: { Defaults[.islandClickToExpand] = $0 }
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
                Defaults[.showOnAllDisplays] = value
                DispatchQueue.main.async {
                    NotificationCenter.default.post(name: Notification.Name.showOnAllDisplaysChanged, object: nil)
                }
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
