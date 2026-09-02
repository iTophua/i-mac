import AppKit

/// 屏幕选择工具：容器定位统一入口。
/// NSScreen.main 在多屏下不可靠（可能是外接屏）——优先鼠标所在屏，
/// 其次带键盘窗口的屏，最后内置主屏（有刘海者）。
enum ScreenPicker {
    static func preferred() -> NSScreen? {
        let screens = NSScreen.screens
        // 1. 鼠标所在屏
        let mouse = NSEvent.mouseLocation
        if let containing = screens.first(where: { NSMouseInRect(mouse, $0.frame, false) }) {
            return containing
        }
        // 2. 键盘窗口所在屏
        if let keyWindow = NSApp.keyWindow,
           let containing = screens.first(where: { NSMouseInRect(keyWindow.frame.origin, $0.frame, false) }) {
            return containing
        }
        // 3. 内置屏（带刘海），否则第一块
        return screens.first { $0.safeAreaInsets.top > 0 } ?? screens.first
    }
}
