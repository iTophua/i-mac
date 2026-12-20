import AppKit
import SwiftUI

/// 投放大厅的拖放面：大厅开着的时候盖在岛前面的一个透明视图，只认文件拖动。
///
/// 用 AppKit 的拖放目标而不用 SwiftUI 的 `onDrop`，是因为要的两样东西 `onDrop` 不给：
/// 悬停阶段拖着的是哪些文件（「0 → 1 项」和三块用不用得上都靠它），和每一次移动时指针的位置
///（指针落在哪一块，哪一块高亮）。这两样分别来自拖放协议交给接收方的粘贴板和 `draggingLocation`，
/// 拖的源不是文件时这里不接管，松手仍落在上游刘海底下的探测器上。
///
/// 它的范围和上游那个探测器一样宽（根视图框），不会比探测器更贪。所有回调都在主线程
struct IslandDropLobbySurface: NSViewRepresentable {
    func makeNSView(context: Context) -> IslandLobbyDropView {
        IslandLobbyDropView()
    }

    func updateNSView(_ nsView: IslandLobbyDropView, context: Context) {}
}

final class IslandLobbyDropView: NSView {
    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        registerForDraggedTypes([.fileURL])
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation {
        let lobby = IslandDropLobby.shared
        guard lobby.isActive else { return [] }
        lobby.surfaceEntered(IslandDraggedFiles.fileURLs(on: sender.draggingPasteboard), from: self)
        reportLocation(sender)
        return .copy
    }

    override func draggingUpdated(_ sender: NSDraggingInfo) -> NSDragOperation {
        reportLocation(sender)
        return .copy
    }

    override func draggingExited(_ sender: NSDraggingInfo?) {
        // 指针离开了岛，或者拖动被取消。松手被接住之后的那次收尾走 concludeDragOperation
        IslandDropLobby.shared.surfaceEnded()
    }

    override func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
        IslandDropLobby.shared.surfaceDropped(IslandDraggedFiles.fileURLs(on: sender.draggingPasteboard))
        return true
    }

    override func concludeDragOperation(_ sender: NSDraggingInfo?) {
        IslandDropLobby.shared.surfaceConcluded()
    }

    override func draggingEnded(_ sender: NSDraggingInfo) {
        // 拖放会话整个结束了（松手成功或没成功都会到这儿）：手上要是还攥着一次松手就在这儿执行，否则只收尾
        let lobby = IslandDropLobby.shared
        lobby.surfaceConcluded()
        lobby.surfaceEnded()
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        // 被从窗口里拿掉了（切显示器、关模块、窗口拆了）而会话还开着：没人会再来报结束，会话到这儿作废
        if window == nil {
            IslandDropLobby.shared.surfaceRemoved(self)
        }
    }

    /// 把拖放回调给的指针位置换到 SwiftUI 的全局坐标里——大厅的各块记的就是这个坐标
    ///（窗口内容视图的左上角是原点，y 向下）。
    ///
    /// `draggingLocation` 是窗口坐标（左下角是原点、y 向上）。窗口的内容视图是 `NSHostingView`，它自己的
    /// 坐标本来就是「左上角是原点、y 向下」，和 SwiftUI 的全局坐标是同一种，所以换到它的坐标系就够了：
    /// 上游的框选（`ShelfMarqueeSelectionView`）也是这么直接用的。这里不再按「高度减 y」翻一次，那是把
    /// 它当成了不翻转的普通视图，多翻一次之后块的下半都对不上。万一哪天内容视图不是翻转的，才需要翻
    static func globalPoint(fromDraggingLocation location: NSPoint, in content: NSView) -> CGPoint {
        let point = content.convert(location, from: nil)
        if content.isFlipped {
            return point
        }
        return CGPoint(x: point.x, y: content.bounds.height - point.y)
    }

    private func reportLocation(_ sender: NSDraggingInfo) {
        guard let content = window?.contentView else { return }
        let point = Self.globalPoint(fromDraggingLocation: sender.draggingLocation, in: content)
        IslandDropLobby.shared.surfaceMoved(to: point)
    }
}
