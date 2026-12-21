import AppKit
import Defaults
import Foundation
import SwiftUI

/// 灵动岛面板的尺寸动效（对标 NookX 实拍的展开动画）：
/// 面板尺寸变化（进出编辑模式、加 / 移除组件、放大卡片、番茄钟大圆环……）时，窗口和 SwiftUI 内容
/// 用同一套时长和曲线一起变。`DynamicIslandApp.resizeWindow` 的 `NSAnimationContext` 也取这里的值——
/// 两边对齐了，窗口边缘和面板形状才同步：窗口不会先收窄把正在缩回去的内容裁一截，也不会先撑开
/// 露一段透明。切页签、日历模式、极简界面这类「点了就该立刻到位」的切换不走它（窗口和内容都立即换）
enum IslandPanelMotion {
    /// 窗口和内容一起改尺寸时用的时长（秒）
    static let resizeDuration: TimeInterval = 0.25

    /// 面板尺寸变化配套的 SwiftUI 动画（`.easeInOut` 对应窗口的 `CAMediaTimingFunction(name: .easeInEaseOut)`）。
    /// 系统开着「减少动态效果」时不做动画（窗口那边 `resizeWindow` 看的是同一个开关）
    static var resizeAnimation: Animation? {
        if NSWorkspace.shared.accessibilityDisplayShouldReduceMotion { return nil }
        return .easeInOut(duration: resizeDuration)
    }
}

/// 展开 / 收起的弹动幅度（对标 NookX 的「弹动幅度」三档：轻微 / 常规 / 弹动）。
/// 弹的是展开 / 收起那一下的弹簧：阻尼比越小回弹越明显
enum IslandNotchBounce: String, CaseIterable, Defaults.Serializable, Identifiable {
    case subtle
    case regular
    case bouncy

    var id: String { rawValue }

    var title: String {
        switch self {
        case .subtle: "轻微"
        case .regular: "常规"
        case .bouncy: "弹动"
        }
    }

    /// 弹簧的阻尼比：1 不过冲（直接停住），越小回弹越明显
    var dampingFraction: Double {
        switch self {
        case .subtle: 1.0
        case .regular: 0.82
        case .bouncy: 0.62
        }
    }
}
