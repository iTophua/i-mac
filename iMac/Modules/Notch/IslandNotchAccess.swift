import AppKit

/// 灵动岛「该操作哪块屏的视图模型」的统一入口。
///
/// 单屏模式：窗口挂在常驻的 `AppDelegate.vm` 上；
/// 开了「在所有显示器上显示」时：每块屏各自一套，藏在 `AppDelegate.viewModels[screen]`
///（此时 `AppDelegate.vm` 没有绑定任何窗口，调它的 `open` / `close` 不会有任何可见效果）。
/// iMac 自己按需展开 / 收起灵动岛的代码（审批自动展开、右键菜单新建计时、托盘切换）都走这里，
/// 不要再直接拿 `delegate.vm`。
@MainActor
enum IslandNotchAccess {
    /// 全部正在用的视图模型（多屏时每块屏一套；单屏时就是常驻的 `vm`）
    static func allViewModels() -> [DynamicIslandViewModel] {
        guard let delegate = NSApp.delegate as? AppDelegate else { return [] }
        if !delegate.viewModels.isEmpty {
            return Array(delegate.viewModels.values)
        }
        return [delegate.vm]
    }

    /// 指针所在那块屏的视图模型。多屏时按鼠标位置找，找不到退回主屏那套
    static func pointerViewModel() -> DynamicIslandViewModel? {
        guard let delegate = NSApp.delegate as? AppDelegate else { return nil }
        guard !delegate.viewModels.isEmpty else { return delegate.vm }
        let location = NSEvent.mouseLocation
        if let screen = NSScreen.screens.first(where: { $0.frame.contains(location) }),
           let viewModel = delegate.viewModels[screen] {
            return viewModel
        }
        return primaryViewModel()
    }

    /// 主屏那套视图模型（通知面板挂靠的那块屏同一个口径：`NSScreen.main`，找不到取第一套）
    static func primaryViewModel() -> DynamicIslandViewModel? {
        guard let delegate = NSApp.delegate as? AppDelegate else { return nil }
        guard !delegate.viewModels.isEmpty else { return delegate.vm }
        if let main = NSScreen.main, let viewModel = delegate.viewModels[main] {
            return viewModel
        }
        if let first = NSScreen.screens.first, let viewModel = delegate.viewModels[first] {
            return viewModel
        }
        return delegate.viewModels.values.first
    }
}
