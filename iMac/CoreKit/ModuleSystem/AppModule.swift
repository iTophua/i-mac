import AppKit
import SwiftUI

/// 功能模块协议——iMac 的每个功能（剪贴板/截图/翻译/终端/启动台/清洁/监控…）都是一个 AppModule。
/// 模块由 ModuleRegistry 统一注册，向菜单栏、设置窗口、启动台命令面板暴露自身。
@MainActor
protocol AppModule: AnyObject {
    /// 唯一标识（同时用作设置存储与命令注册的命名空间）
    var id: String { get }
    /// 展示名称
    var displayName: String { get }
    /// SF Symbol 图标名
    var symbolName: String { get }
    /// 模块是否需要辅助功能权限（回贴/取词/菜单栏管理等）
    var requiresAccessibility: Bool { get }
    /// 模块是否需要屏幕录制权限（截图/菜单栏预览等）
    var requiresScreenRecording: Bool { get }
    /// 模块菜单项（返回空数组则不展示）
    func menuItems() -> [NSMenuItem]
    /// 模块启动时执行（注册热键、开启采集等）
    func activate()
    /// 模块停用（注销热键、停止采集）
    func deactivate()
    /// 模块专属设置页（nil 则设置窗口不显示该模块的分页）
    var settingsView: AnyView? { get }
    /// 设置页想要多大的正文（自带一整套布局、不跟着伸缩的页才声明）：
    /// 设置窗口切到这一页时地方不够会长到放得下
    var settingsDetailSize: CGSize? { get }
}

extension AppModule {
    var requiresAccessibility: Bool { false }
    var requiresScreenRecording: Bool { false }
    func menuItems() -> [NSMenuItem] { [] }
    func activate() {}
    func deactivate() {}
    var settingsView: AnyView? { nil }
    var settingsDetailSize: CGSize? { nil }
}
