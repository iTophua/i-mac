/*
 * iMac 定制（非上游 Atoll 代码）
 */

import SwiftUI

extension View {
    /// 从刘海弹出的 popover 统一固定为深色外观。
    ///
    /// 刘海是不激活 app 的浮层，从它弹出的 popover 窗口拿不到 key 状态，AppKit 会按「非激活窗口」
    /// 把内容压暗。深色模式下是暗底 + 压暗的白字，仍然可读；浅色模式下系统给的是浅色材质，
    /// 压暗的黑字落在浅底上几乎看不见（电量、音量输出等面板）。
    ///
    /// 固定为深色后两种系统外观下效果一致，等同于深色模式下的样子。只作用于 popover 自己的窗口，
    /// 不影响刘海窗口和 app 的其它窗口。注意必须加在 popover 的内容上：加在 `.popover { … }`
    /// 外面作用到的是挂着它的刘海本身。
    func notchPopoverStyle() -> some View {
        preferredColorScheme(.dark)
    }
}
