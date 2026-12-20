import SwiftUI

/// 投放大厅（拖着文件进入灵动岛时展开的那一屏）的颜色和尺寸。
///
/// 数值是对着 NookX 2026-12-20 的真机实拍量的（2 倍图 `drag-lobby-1.png`，逐像素量的亮度和位置）：
/// - 高亮的目标块：圆角 16、实底、白描边 1.5pt；大的一块 331×104（含描边），小的 101×102
/// - 虚线块：没有底色，灰色虚线 1pt，一段线一段空各约 3.5pt
/// - 提示行靠左，灰字；四块之间空 4–7pt；每块里是图标、标题、副标题三行，三行的中心线在四块里齐平
///
/// 只借结构、尺寸和取色，图标用 SF Symbol。主页那套令牌在 `IslandBoardStyle`，这里不往那边加
enum IslandLobbyStyle {
    private static func gray(_ value: Int) -> Color {
        Color(white: CGFloat(value) / 255)
    }

    // MARK: 颜色（实拍取色）

    /// 高亮目标块的底色（实拍 `#2F2F2F`）
    static let targetFill = gray(0x2F)
    /// 高亮目标块的描边
    static let targetStroke = Color.white
    /// 虚线块的描边（实拍亮度 79）
    static let dashStroke = gray(79)
    /// 提示行、虚线块的副标题（实拍亮度 107）
    static let hintTint = gray(107)
    /// 虚线块的标题（实拍亮度 163——没被高亮时不是纯白）
    static let idleTitleTint = gray(163)
    /// 高亮块里的标题
    static let activeTitleTint = Color.white
    /// 高亮块里的副标题（实拍亮度 165）
    static let activeSubtitleTint = gray(165)
    /// 暂存区现有数量那一行（「0 → 1 项」里的两个数）
    static let countTint = activeSubtitleTint
    /// 用不上的块整块压暗到这个不透明度
    static let disabledOpacity: Double = 0.38

    // MARK: 四块

    /// 四块的圆角（实拍 16）
    static let cornerRadius: CGFloat = 16
    /// 四块的高（实拍 102，取整 100）
    static let tileHeight: CGFloat = 100
    /// 块里的三行离块顶多远。原先三行在块里是居中的（上留 16）；「转换格式」那一块的副标题改成两行之后
    /// 改成从顶上排，这个数照原先居中时的落点减 2——再大第二行就贴到下沿的虚线了
    static let tileContentTop: CGFloat = 14
    /// 默认目标「放进暂存」最窄多少；面板更宽时它撑满剩下的地方（面板正好放得下四块时就是实拍的 330）
    static let primaryMinWidth: CGFloat = 330
    /// 右边三块各多宽（实拍 99–101）
    static let quickWidth: CGFloat = 100
    /// 四块之间的间距（实拍 4–7）
    static let spacing: CGFloat = 7
    /// 高亮块的描边宽
    static let targetLineWidth: CGFloat = 1.5
    /// 虚线块的线宽
    static let dashLineWidth: CGFloat = 1
    /// 虚线的节奏：一段线、一段空
    static let dashPattern: [CGFloat] = [3.5, 3.5]

    // MARK: 纵向（从页眉底边往下）

    /// 大厅内容区的左右内边距，和主页小组件板同一个数（卡片离面板可见的左右边也是 8）
    static let horizontalInset: CGFloat = 8
    /// 页眉底边到提示行。实拍是页眉（28）底下 25pt 到提示行的字，这里连上游 VStack 的行距一起算
    static let topInset: CGFloat = 10
    /// 提示行的行高
    static let hintHeight: CGFloat = 16
    /// 提示行到四块（实拍 9）
    static let hintToTiles: CGFloat = 8
    /// 四块到内容底边。实拍四块底下到面板底边留 13pt，其中 12pt 是上游展开态固定垫在面板底部的
    ///（`padding(.bottom, 12)`，主页和暂存页签底下那一截都是它），所以大厅自己不再留
    static let bottomInset: CGFloat = 0

    // MARK: 字与图标

    /// 提示行
    static let hintFont = Font.system(size: 13)
    /// 高亮块和小块里的标题
    static let titleFont = Font.system(size: 15, weight: .semibold)
    static let quickTitleFont = Font.system(size: 13, weight: .medium)
    /// 副标题
    static let subtitleFont = Font.system(size: 11)
    /// 默认目标里「0 → 1 项」那一行
    static let countFont = Font.system(size: 12)
    /// 默认目标里托盘图标的大小（实拍可见约 19pt，SF Symbol 的框比可见部分大一圈）
    static let primarySymbolSize: CGFloat = 22
    /// 右边三块里图标的大小
    static let quickSymbolSize: CGFloat = 13

    // MARK: 算出来的尺寸

    /// 四块连间距一共多宽（默认目标按最窄算）
    static var tilesWidth: CGFloat {
        primaryMinWidth + quickWidth * 3 + spacing * 3
    }

    /// 不显示快捷动作时只剩的一块多宽
    static var primaryOnlyWidth: CGFloat {
        primaryMinWidth
    }

    /// 内容区最窄要多宽才放得下
    static func contentWidth(showsQuickActions: Bool) -> CGFloat {
        (showsQuickActions ? tilesWidth : primaryOnlyWidth) + horizontalInset * 2
    }

    /// 大厅在暂存页签上要刘海至少多宽；0 表示不用加宽。
    /// 做法同主页小组件板：只在现在这个宽度放不下时才要，放得下就和文件暂存页签平时一样宽。
    /// 两侧不归内容的那部分直接用主页板量好的那个数（`IslandWidgetBoard.horizontalInsets`）
    @MainActor
    static func requiredNotchWidth(showsQuickActions: Bool) -> CGFloat {
        contentWidth(showsQuickActions: showsQuickActions) + IslandWidgetBoard.horizontalInsets
    }

    /// 大厅在暂存页签上要的高度：页眉一段加大厅自己从页眉底边到内容底边的那一截。
    ///
    /// 没有再另加余量，是按 2026-12-20 的冒烟实测定下来的：这块屏上窗口高 = 这个数 + 22，面板一直画到
    /// 窗口底；四块的下沿落在 175pt 处。这样四块底下正好留 13pt，和实拍一样（之前多给的那截全都变成
    /// 四块底下的空白）
    static func notchHeight(headerHeight: CGFloat) -> CGFloat {
        max(24, headerHeight)
            + topInset + hintHeight + hintToTiles + tileHeight + bottomInset
    }
}
