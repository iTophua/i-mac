import Foundation
import SwiftUI

/// 标注类型
enum AnnotationKind: Equatable {
    case rectangle
    case ellipse
    case arrow
    case line
    case pen([CGPoint])   // 归一化坐标（0–1，相对图片）
    case text(String)
    case mosaic
    case blur
    case number(Int)

    var isText: Bool {
        if case .text = self { return true }
        return false
    }
}

/// 单个标注（归一化到 0–1 图片坐标系，导出时按图片像素还原）
struct Annotation: Identifiable, Equatable {
    let id = UUID()
    var kind: AnnotationKind
    var color: NSColor
    var lineWidth: CGFloat
    /// 包围盒（归一化）
    var rect: CGRect
    /// 矩形/椭圆是否带半透明填充（创建时的开关状态随之固化）
    var filled: Bool = false
    /// 线条是否虚线（矩形/椭圆/箭头/直线/画笔；dash 长度与线宽成比例，
    /// 预览与导出自动保持一致）
    var dashed: Bool = false
    /// 文字是否描边（仅文字标注）
    var stroked: Bool = false

    static func == (lhs: Annotation, rhs: Annotation) -> Bool { lhs.id == rhs.id }
}

/// 标注编辑器视图模型
@MainActor
final class AnnotationViewModel: ObservableObject {
    enum Tool: String, CaseIterable {
        case rectangle = "矩形"
        case ellipse = "椭圆"
        case arrow = "箭头"
        case line = "直线"
        case pen = "画笔"
        case text = "文字"
        case mosaic = "马赛克"
        case blur = "模糊"
        case number = "序号"

        var symbolName: String {
            switch self {
            case .rectangle: return "rectangle"
            case .ellipse: return "circle"
            case .arrow: return "arrow.up.right"
            case .line: return "line.diagonal"
            case .pen: return "scribble"
            case .text: return "textformat"
            case .mosaic: return "checkerboard.rectangle"
            case .blur: return "drop.halffull" // fallback 由视图处理
            case .number: return "1.circle"
            }
        }

        /// 状态条/悬停提示文案
        var hint: String {
            switch self {
            case .rectangle: return "矩形 · 拖拽绘制边框（可开关填充）"
            case .ellipse: return "椭圆 · 拖拽绘制（可开关填充）"
            case .arrow: return "箭头 · 从起点拖向终点"
            case .line: return "直线 · 拖拽绘制"
            case .pen: return "画笔 · 按住自由绘制"
            case .text: return "文字 · 点击画面输入；Enter 换行，⌘Enter/点击空白确认，Esc 取消；粗细决定字号"
            case .mosaic: return "马赛克 · 拖选要打码的区域"
            case .blur: return "模糊 · 拖选要虚化的区域"
            case .number: return "序号 · 点击画面放置自动递增数字"
            }
        }
    }

    /// 快捷色板（常用标注色，一键切换）
    static let palette: [NSColor] = [
        .systemRed, .systemOrange, .systemYellow,
        .systemGreen, .systemBlue, .systemPurple,
    ]

    @Published var annotations: [Annotation] = []
    @Published var redoStack: [Annotation] = []
    /// 当前工具；nil = 无工具（默认），画布拖动用于移动编辑器窗口，
    /// 不会误画标注。再次点击已选中的工具也会回到 nil。
    @Published var currentTool: Tool?
    @Published var color: NSColor = .systemRed
    @Published var lineWidth: CGFloat = 4
    /// 矩形/椭圆填充开关（Snipaste 式：默认纯边框，需要时开半透明填充）
    @Published var fillShapes = false
    /// 虚线开关（矩形/椭圆/箭头/直线/画笔生效）
    @Published var dashedLines = false
    /// 文字描边开关（仅文字标注）
    @Published var textStroke = false
    /// 选中的标注（nil = 未选中）。选中后颜色/线型/粗细/填充的修改
    /// 直接作用于该标注，否则作用于新建默认值
    @Published var selectedID: UUID?

    var selectedIndex: Int? { annotations.firstIndex(where: { $0.id == selectedID }) }
    var selectedAnnotation: Annotation? { selectedIndex.map { annotations[$0] } }

    /// 命中检测（后绘制的优先）；返回是否命中并更新选中态
    @discardableResult
    func select(at point: CGPoint) -> Bool {
        for annotation in annotations.reversed() {
            if annotation.rect.insetBy(dx: -0.006, dy: -0.006).contains(point) {
                selectedID = annotation.id
                return true
            }
        }
        selectedID = nil
        return false
    }

    func deselect() { selectedID = nil }

    // 属性显示/应用：选中标注优先，无选中时读写全局默认
    var effectiveColor: NSColor { selectedAnnotation?.color ?? color }
    var effectiveLineWidth: CGFloat { selectedAnnotation?.lineWidth ?? lineWidth }
    var effectiveFilled: Bool { selectedAnnotation?.filled ?? fillShapes }
    var effectiveDashed: Bool { selectedAnnotation?.dashed ?? dashedLines }
    var effectiveTextStroke: Bool { selectedAnnotation?.stroked ?? textStroke }

    func applyColor(_ newColor: NSColor) {
        if let index = selectedIndex { annotations[index].color = newColor } else { color = newColor }
    }

    func applyLineWidth(_ value: CGFloat) {
        if let index = selectedIndex { annotations[index].lineWidth = value } else { lineWidth = value }
    }

    func toggleFill() {
        if let index = selectedIndex { annotations[index].filled.toggle() } else { fillShapes.toggle() }
    }

    func toggleDash() {
        if let index = selectedIndex { annotations[index].dashed.toggle() } else { dashedLines.toggle() }
    }

    func toggleTextStroke() {
        if let index = selectedIndex { annotations[index].stroked.toggle() } else { textStroke.toggle() }
    }

    func deleteSelected() {
        guard let index = selectedIndex else { return }
        let removed = annotations.remove(at: index)
        redoStack.append(removed)
        if case .number = removed.kind {
            nextNumber = max(1, nextNumber - 1)
        }
        selectedID = nil
    }

    /// 平移选中标注（delta 归一化坐标；画笔需平移全部轨迹点）
    func moveSelected(by delta: CGPoint) {
        guard let index = selectedIndex else { return }
        var annotation = annotations[index]
        annotation.rect.origin.x += delta.x
        annotation.rect.origin.y += delta.y
        if case .pen(var points) = annotation.kind {
            points = points.map { CGPoint(x: $0.x + delta.x, y: $0.y + delta.y) }
            annotation.kind = .pen(points)
        }
        annotations[index] = annotation
    }
    /// 下一个序号（number 工具自动递增）
    @Published private(set) var nextNumber = 1

    // 拖拽中的预览
    @Published var draftAnnotation: Annotation?
    var draftStart: CGPoint?

    var canUndo: Bool { !annotations.isEmpty }
    var canRedo: Bool { !redoStack.isEmpty }

    func undo() {
        guard let last = annotations.popLast() else { return }
        if case .number = last.kind {
            nextNumber = max(1, nextNumber - 1)
        }
        redoStack.append(last)
    }

    func redo() {
        guard let next = redoStack.popLast() else { return }
        if case .number = next.kind {
            nextNumber += 1
        }
        annotations.append(next)
    }

    /// 开始拖拽（归一化点）；无工具时不产生标注
    func beginDraft(at point: CGPoint) {
        guard let tool = currentTool else { return }
        draftStart = point
        let kind: AnnotationKind
        switch tool {
        case .pen: kind = .pen([point])
        case .text: kind = .text("")
        case .number: kind = .number(nextNumber)
        default: kind = shapeKind(for: tool)
        }
        draftAnnotation = Annotation(
            kind: kind,
            color: color,
            lineWidth: lineWidth,
            rect: CGRect(origin: point, size: .zero),
            filled: fillShapes && (tool == .rectangle || tool == .ellipse),
            dashed: dashedLines
        )
    }

    private func shapeKind(for tool: Tool) -> AnnotationKind {
        switch tool {
        case .rectangle: return .rectangle
        case .ellipse: return .ellipse
        case .arrow: return .arrow
        case .line: return .line
        case .mosaic: return .mosaic
        case .blur: return .blur
        default: return .rectangle
        }
    }

    /// 拖拽更新
    func updateDraft(to point: CGPoint) {
        guard var draft = draftAnnotation else { return }
        if case .pen(var points) = draft.kind {
            points.append(point)
            draft.kind = .pen(points)
            // 包围盒
            let minX = points.map(\.x).min() ?? 0
            let maxX = points.map(\.x).max() ?? 0
            let minY = points.map(\.y).min() ?? 0
            let maxY = points.map(\.y).max() ?? 0
            draft.rect = CGRect(x: minX, y: minY, width: maxX - minX, height: maxY - minY)
        } else if let start = draftStart {
            draft.rect = CGRect(
                x: min(start.x, point.x),
                y: min(start.y, point.y),
                width: abs(point.x - start.x),
                height: abs(point.y - start.y)
            )
        }
        draftAnnotation = draft
    }

    /// 结束：文本工具弹输入，其余直接提交
    func endDraft() -> Bool {
        defer { draftAnnotation = nil; draftStart = nil }
        guard let draft = draftAnnotation else { return false }

        if case .text = draft.kind {
            return false // 文本由视图的输入框流程处理
        }

        // 过滤误触的小框
        if case .pen = draft.kind {
            commit(draft)
            return true
        }
        guard draft.rect.width > 0.005, draft.rect.height > 0.005 else { return false }
        commit(draft)
        return true
    }

    func commit(_ annotation: Annotation) {
        if case .number = annotation.kind {
            nextNumber += 1
        }
        annotations.append(annotation)
        redoStack.removeAll()
    }

    /// 添加文本标注（多行）。字号 = lineWidth × 5（画布坐标），
    /// rect 携带色块/文本尺寸，预览/导出按同公式还原，保证一致。
    func addText(_ text: String, at point: CGPoint, canvasSize: CGSize) {
        guard !text.isEmpty, canvasSize.width > 0, canvasSize.height > 0 else { return }
        let fontSize = max(13, lineWidth * 5)
        let font = NSFont.boldSystemFont(ofSize: fontSize)
        let textSize = NSAttributedString(string: text, attributes: [.font: font]).size()
        let pad: CGFloat = 7
        commit(
            Annotation(
                kind: .text(text),
                color: color,
                lineWidth: lineWidth,
                rect: CGRect(
                    x: point.x,
                    y: point.y,
                    width: (textSize.width + pad * 2) / canvasSize.width,
                    height: (textSize.height + pad * 2) / canvasSize.height
                ),
                filled: fillShapes,
                dashed: false,
                stroked: textStroke
            )
        )
    }

    func clearAll() {
        annotations.removeAll()
        redoStack.removeAll()
        nextNumber = 1
    }
}
