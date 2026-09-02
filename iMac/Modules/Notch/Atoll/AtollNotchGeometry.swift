import AppKit
import Foundation
import SwiftUI

// Atoll 移植（WP33）：刘海几何与开合尺寸计算。
// 算法源自 reference/Atoll/DynamicIsland/sizing/matters.swift（GPL-3.0），
// 裁剪掉未移植功能的开关分支，保留物理刘海匹配与展开尺寸的核心逻辑。

// MARK: - 尺寸偏好（UserDefaults 直存；WP34 接 Defaults 包后迁移 Atoll 键表）

func notchPref(_ key: String, default value: CGFloat) -> CGFloat {
    let raw = UserDefaults.standard.object(forKey: key) as? Double
    return raw.map { CGFloat($0) } ?? value
}

/// 灵动岛行为设置（Atoll 设置页绑定；WP34 迁移到 Defaults 键表）
enum NotchSettings {
    /// 展开宽度（pt）
    static var openWidth: CGFloat {
        get { notchPref("openNotch.width", default: 760) }
        set { UserDefaults.standard.set(Double(newValue), forKey: "openNotch.width") }
    }
    /// 闭合态额外宽度（药丸加宽）
    static var extraClosedWidth: CGFloat {
        get { notchPref("openNotch.extraWidth", default: 0) }
        set { UserDefaults.standard.set(Double(newValue), forKey: "openNotch.extraWidth") }
    }
    /// 底部圆角（展开）
    static var bottomCornerRadius: CGFloat {
        get { notchPref("openNotch.cornerRadius", default: 20) }
        set { UserDefaults.standard.set(Double(newValue), forKey: "openNotch.cornerRadius") }
    }
    /// 开合动画时长（秒；0 = 关）
    static var animationDuration: Double {
        get { notchPref("openNotch.animationDuration", default: 0.42) }
        set { UserDefaults.standard.set(Double(newValue), forKey: "openNotch.animationDuration") }
    }
    /// 悬停展开延时（秒）
    static var hoverOpenDelay: Double {
        get { notchPref("openNotch.hoverDelay", default: 0) }
        set { UserDefaults.standard.set(Double(newValue), forKey: "openNotch.hoverDelay") }
    }
    /// 移出收起延时（秒）
    static var closeDelay: Double {
        get { notchPref("openNotch.closeDelay", default: 0.6) }
        set { UserDefaults.standard.set(Double(newValue), forKey: "openNotch.closeDelay") }
    }
    /// 悬停展开总开关（Atoll openNotchOnHover 同款）
    static var hoverToOpen: Bool {
        get { UserDefaults.standard.object(forKey: "openNotch.hoverToOpen") == nil ? true : UserDefaults.standard.bool(forKey: "openNotch.hoverToOpen") }
        set { UserDefaults.standard.set(newValue, forKey: "openNotch.hoverToOpen") }
    }
    /// 阴影（展开态投影）
    static var enableShadow: Bool {
        get { UserDefaults.standard.object(forKey: "openNotch.enableShadow") == nil ? true : UserDefaults.standard.bool(forKey: "openNotch.enableShadow") }
        set { UserDefaults.standard.set(newValue, forKey: "openNotch.enableShadow") }
    }
    /// 默认展开 tab（media/stats/clipboard）
    static var defaultTab: String {
        get { UserDefaults.standard.string(forKey: "openNotch.defaultTab") ?? "media" }
        set { UserDefaults.standard.set(newValue, forKey: "openNotch.defaultTab") }
    }
}

// MARK: - 几何计算

enum AtollNotchGeometry {
    /// 闭合尺寸：物理刘海匹配（Atoll getClosedNotchSize 同源算法）
    static func closedSize(on screen: NSScreen) -> CGSize {
        let extraWidth = notchPref("openNotch.extraWidth", default: 0)

        // 有物理刘海：辅助区之间即刘海
        if screen.safeAreaInsets.top > 0,
           let topLeft = screen.auxiliaryTopLeftArea,
           let topRight = screen.auxiliaryTopRightArea {
            let width = topRight.minX - topLeft.maxX + extraWidth
            let height = screen.safeAreaInsets.top
            return CGSize(width: max(width, 180), height: max(height, 28))
        }

        // 无刘海屏（药丸模式）：固定小药丸
        return CGSize(width: 170 + extraWidth, height: 28)
    }

    /// 展开尺寸（Atoll getOpenNotchSize 简化：媒体+统计+剪贴板三 tab）
    static func openSize(on screen: NSScreen) -> CGSize {
        let closed = closedSize(on: screen)
        let width = max(notchPref("openNotch.width", default: 760), closed.width + 120)
        // 高度：屏幕高度的 38%（Atoll 同比例），下限 320
        let height = min(max(screen.frame.height * 0.38, 320), screen.frame.height * 0.72)
        return CGSize(width: width, height: height)
    }

    /// 窗口 frame（顶部居中贴刘海；AppKit 全局坐标）
    static func frame(for state: NotchOpenState, on screen: NSScreen) -> CGRect {
        let size = state == .closed ? closedSize(on: screen) : openSize(on: screen)
        let frame = screen.frame
        // 展开时以闭合宽度为顶边锚点居中（Atoll 从刘海向下展开）
        let anchorWidth = closedSize(on: screen).width
        let x = frame.midX - anchorWidth / 2
        let y: CGFloat
        switch state {
        case .closed:
            y = frame.maxY - size.height
        case .open:
            y = frame.maxY - size.height // 顶边对齐刘海顶部
        }
        return CGRect(
            x: x,
            y: y,
            width: state == .closed ? size.width : size.width,
            height: size.height
        )
    }
}

enum NotchOpenState {
    case closed
    case open
}
