import AppKit

/// Dock 动态显隐策略管理：引用计数，任何宿主（终端普通窗口/监控维护中心）存在时显示 Dock，
/// 全部关闭后回到 LSUIElement 无图标形态。
@MainActor
final class DockPolicyManager {
    static let shared = DockPolicyManager()

    private var consumers = 0

    /// 有可见宿主窗口（计数 +1 → 显示 Dock）
    func push() {
        consumers += 1
        apply()
    }

    /// 宿主窗口关闭（计数 -1，归零 → 隐藏 Dock）
    func pop() {
        consumers = max(0, consumers - 1)
        apply()
    }

    var isDockVisible: Bool { consumers > 0 }

    /// 外部临时切过激活策略（截图编辑器开编辑期间切 .regular）之后的还原口：
    /// 按当前宿主计数回到应有形态——直接写 .accessory 会在设置/终端窗口
    /// 还开着时把 Dock 图标一并藏掉
    func restore() {
        apply()
    }

    private func apply() {
        let target: NSApplication.ActivationPolicy = consumers > 0 ? .regular : .accessory
        guard NSApp.activationPolicy() != target else { return }
        NSApp.setActivationPolicy(target)
    }
}
