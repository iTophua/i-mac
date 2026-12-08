import CoreGraphics
import Foundation

/// 监控面板的选屏与滑动几何：纯函数，不碰 NSScreen / NSWindow——离线测试用合成的
/// 屏幕排布（单屏 / 右边有屏 / 左边有屏 / 上下有屏）逐条核对。
enum MonitorPanelGeometry {
    /// 一块屏：物理显示器的编号 + 它在全局坐标里的整块范围
    struct ScreenBox: Equatable {
        let id: CGDirectDisplayID
        let frame: CGRect
    }

    /// 一次滑动的布局。滑动期间窗口 frame 固定不动，动的是窗口里的画布（宿主视图）：
    /// - 静止位（restingHostX）：画布右上角贴着窗口右上角，卡片离屏边一段边距；
    /// - 滑出位（hiddenHostX）：整张卡片挪到窗口右缘之外，被窗口边界裁得一点不剩。
    struct SlideLayout: Equatable {
        /// 滑动期间的窗口 frame：左缘 / 下缘 / 高度同静止态，右边一直垫到屏边
        let windowFrame: CGRect
        let canvasWidth: CGFloat
        let restingHostX: CGFloat
        let hiddenHostX: CGFloat

        /// 画布在容器里某个 x 时的 frame（顶对齐窗口；画布比窗口高，y 为负）
        func hostFrame(x: CGFloat, canvasHeight: CGFloat) -> CGRect {
            CGRect(x: x, y: windowFrame.height - canvasHeight, width: canvasWidth, height: canvasHeight)
        }
    }

    /// 面板开在哪块屏：鼠标所在的那块；鼠标不在任何屏上时用 fallback，再不行第一块
    static func pickScreen(
        screens: [ScreenBox],
        mouseLocation: CGPoint,
        fallbackScreenID: CGDirectDisplayID?
    ) -> ScreenBox? {
        // 先按 AppKit 标准口径 NSMouseInRect（左/上闭区间、右/下开区间：菜单栏最顶 1px 命中，
        // 两屏交界处 x == 1512 归右屏，与 ScreenPicker 一致）；再补闭区间兜住屏底边 1px
        if let under = screens.first(where: { NSMouseInRect(mouseLocation, $0.frame, false) }) {
            return under
        }
        if let under = screens.first(where: { frame($0.frame, contains: mouseLocation) }) {
            return under
        }
        return screens.first { $0.id == fallbackScreenID } ?? screens.first
    }

    /// 按静止态窗口 frame 和它所在屏算滑动布局。
    ///
    /// 滑入 / 滑出不能靠整扇窗口越出屏边：右边挨着别的显示器时，窗口会整个跑到那边去
    /// （滑入的起点在屏边之外），滑完还停在那块屏的坐标范围里。改为窗口右边垫出到
    /// 屏边为止——windowFrame.maxX 不会超过屏边，越出屏边的只有画布，被窗口裁掉。
    static func slideLayout(
        restingWindowFrame: CGRect,
        screenFrame: CGRect,
        canvasWidth: CGFloat
    ) -> SlideLayout {
        // 垫宽 = 窗口右缘到屏边的那段（就是卡片离屏边留的边距）；已经顶到屏边就不垫
        let padding = max(0, screenFrame.maxX - restingWindowFrame.maxX)
        // 滑动期间窗口的宽度，也是画布从静止位到滑出位挪的距离
        let travel = restingWindowFrame.width + padding
        let restingHostX = restingWindowFrame.width - canvasWidth
        return SlideLayout(
            windowFrame: CGRect(
                x: restingWindowFrame.minX,
                y: restingWindowFrame.minY,
                width: travel,
                height: restingWindowFrame.height
            ),
            canvasWidth: canvasWidth,
            restingHostX: restingHostX,
            hiddenHostX: restingHostX + travel
        )
    }

    /// 闭区间版的「点在矩形里」：CGRect.contains 不含上边 / 右边，贴边的点要算进去
    private static func frame(_ rect: CGRect, contains point: CGPoint) -> Bool {
        rect.minX <= point.x && point.x <= rect.maxX && rect.minY <= point.y && point.y <= rect.maxY
    }
}
