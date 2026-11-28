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
    case spotlight        // 聚光灯：区域外压暗（C4）
    case stamp(String)    // Emoji 戳（C5）

    var isText: Bool {
        if case .text = self { return true }
        return false
    }
}

/// 箭头样式（C1）：单线（默认）/ 双头（两端箭头）/ 粗旗（尾部加粗渐缩）
enum ArrowStyle: Int, CaseIterable {
    case single = 0
    case double = 1
    case banner = 2

    var label: String {
        switch self {
        case .single: return "单线"
        case .double: return "双头"
        case .banner: return "粗旗"
        }
    }
}

/// 文字对齐（C2）
enum TextAlign: Int, CaseIterable {
    case leading = 0, center = 1, trailing = 2

    var label: String {
        switch self {
        case .leading: return "左"
        case .center: return "中"
        case .trailing: return "右"
        }
    }
}

/// 序号格式（C3）：1 / I / A / a 四种递增
enum NumberStyle: Int, CaseIterable {
    case numeric = 0
    case romanUpper = 1
    case letterUpper = 2
    case letterLower = 3

    var label: String {
        switch self {
        case .numeric: return "1"
        case .romanUpper: return "I"
        case .letterUpper: return "A"
        case .letterLower: return "a"
        }
    }

    /// 序数值 → 当前格式显示文本（罗马数字/字母为 26 进制递增）
    func format(_ n: Int) -> String {
        switch self {
        case .numeric:
            return "\(n)"
        case .romanUpper:
            let pairs: [(Int, String)] = [
                (1000, "M"), (900, "CM"), (500, "D"), (400, "CD"),
                (100, "C"), (90, "XC"), (50, "L"), (40, "XL"),
                (10, "X"), (9, "IX"), (5, "V"), (4, "IV"), (1, "I"),
            ]
            var value = max(1, n)
            var out = ""
            for (v, s) in pairs where value >= v {
                repeat {
                    out += s
                    value -= v
                } while value >= v
            }
            return out.isEmpty ? "I" : out
        case .letterUpper, .letterLower:
            var value = max(1, n)
            var out = ""
            while value > 0 {
                value -= 1
                if let scalar = UnicodeScalar(65 + value % 26) {
                    out = String(Character(scalar)) + out
                }
                value /= 26
            }
            return self == .letterUpper ? out : out.lowercased()
        }
    }
}

/// 线条样式
enum LineStyle: Int, CaseIterable {
    case solid = 0       // 实线
    case dashed = 1      // 虚线（短划）
    case longDash = 2    // 长虚线
    case dotted = 3      // 点线
    case dashDot = 4     // 点划线

    var label: String {
        switch self {
        case .solid: return "实线"
        case .dashed: return "虚线"
        case .longDash: return "长虚线"
        case .dotted: return "点线"
        case .dashDot: return "点划线"
        }
    }

    /// dash 参数（与线宽成比例，预览/导出同公式；点类依赖 round cap）
    func dash(for lineWidth: CGFloat) -> [CGFloat] {
        switch self {
        case .solid: return []
        case .dashed: return [lineWidth * 3, lineWidth * 2]
        case .longDash: return [lineWidth * 7, lineWidth * 3]
        case .dotted: return [0.01, lineWidth * 2.2]
        case .dashDot: return [lineWidth * 4, lineWidth * 2, 0.01, lineWidth * 2]
        }
    }
}

/// 单个标注（归一化到 0–1 图片坐标系，导出时按图片像素还原）
struct Annotation: Identifiable, Equatable {
    /// var 以支持"整体拷贝再换 id"式的复制（duplicateSelected）
    var id = UUID()
    var kind: AnnotationKind
    var color: NSColor
    var lineWidth: CGFloat
    /// 包围盒（归一化）
    var rect: CGRect
    /// 填充颜色（nil = 不填充；矩形/椭圆半透明填充，文字色块底）
    var fillColor: NSColor? = nil
    /// 线条样式（矩形/椭圆/箭头/直线/画笔）
    var lineStyle: LineStyle = .solid
    /// 文字是否描边（仅文字标注）
    var stroked: Bool = false
    /// 箭头样式（仅箭头，C1）
    var arrowStyle: ArrowStyle = .single
    /// 文字样式（C2）：默认不加粗（曾默认 true"与历史一致"——用户反馈
    /// 默认就粗，改 false；旧渲染兼容无意义：标注不跨会话持久）
    var textBold: Bool = false
    var textItalic: Bool = false
    var textUnderline: Bool = false
    var textStrikethrough: Bool = false
    var textAlign: TextAlign = .leading
    /// 序号格式（C3）
    var numberStyle: NumberStyle = .numeric
    /// 箭头/直线的两端（归一化，左上原点；箭头 startPoint = 尾、endPoint = 头）。
    /// nil = 退回「包围盒左上 → 右下」的对角线。此前只存包围盒：不管朝哪个方向
    /// 拖，箭头永远指向右下；命中检测查的还是另一条对角线，只有中点附近点得中
    var startPoint: CGPoint? = nil
    var endPoint: CGPoint? = nil

    static func == (lhs: Annotation, rhs: Annotation) -> Bool { lhs.id == rhs.id }
}

extension Annotation {
    /// 箭头/直线的尾、头（归一化，左上原点）。没有端点记录时取包围盒
    /// 左上 → 右下的对角线——预览、导出、命中检测三处共用，不会再各画各的
    var lineEndpoints: (tail: CGPoint, head: CGPoint) {
        if let startPoint, let endPoint {
            return (startPoint, endPoint)
        }
        return (CGPoint(x: rect.minX, y: rect.minY), CGPoint(x: rect.maxX, y: rect.maxY))
    }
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
        case spotlight = "聚光灯"
        case stamp = "Emoji"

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
            case .spotlight: return "light.beacon.max"
            case .stamp: return "face.smiling"
            }
        }

        /// 状态条/悬停提示文案
        var hint: String {
            switch self {
            case .rectangle: return "矩形 · 拖拽绘制（⇧ 正方形，可填充）"
            case .ellipse: return "椭圆 · 拖拽绘制（⇧ 正圆，可填充）"
            case .arrow: return "箭头 · 从起点拖向终点（⇧ 锁定角度；面板可换单线/双头/粗旗）"
            case .line: return "直线 · 拖拽绘制（⇧ 锁定角度）"
            case .pen: return "画笔 · 按住自由绘制"
            case .text: return "文字 · 点击画面输入；双击文字标注可修改；Enter 换行，⌘Enter/点击空白确认，Esc 取消"
            case .mosaic: return "马赛克 · 拖选区域；粗细=粒度"
            case .blur: return "模糊 · 拖选区域；粗细=强度"
            case .number: return "序号 · 点击放置递增数字；面板可改起始值与格式（1/I/A/a）"
            case .spotlight: return "聚光灯 · 拖选区域，区域外压暗突出局部；粗细=压暗强度"
            case .stamp: return "Emoji · 点击放置；面板选表情，粗细=大小"
            }
        }
    }

    // 快捷色板已并入编辑器级联菜单（colorOptions），此处不再单独维护

    /// 各工具的样式快照（按工具隔离：改矩形的颜色不影响文字）
    struct ToolStyle {
        var color: NSColor = .systemRed
        var lineWidth: CGFloat = 2
        var fillColor: NSColor? = nil
        var lineStyle: LineStyle = .solid
        var stroked = false
        // C1–C5 批次新增样式
        var arrowStyle: ArrowStyle = .single
        var textBold = false
        var textItalic = false
        var textUnderline = false
        var textStrikethrough = false
        var textAlign: TextAlign = .leading
        var numberStyle: NumberStyle = .numeric
        var stampEmoji = "⭐️"
    }

    @Published var toolStyles: [Tool: ToolStyle] = [:]

    init() {
        // 文字工具默认：字号档 4（字号 = 粗细×5 = 20pt）+ 不加粗
        toolStyles[.text] = { var s = ToolStyle(); s.lineWidth = 4; s.textBold = false; return s }()
        // 用户上次调过的样式优先于出厂默认
        loadStyles()
    }

    /// 读某工具的样式（无记录时给默认）
    func style(for tool: Tool) -> ToolStyle {
        toolStyles[tool] ?? ToolStyle()
    }

    private func mutateStyle(for tool: Tool, _ body: (inout ToolStyle) -> Void) {
        var style = style(for: tool)
        body(&style)
        toolStyles[tool] = style
        persistStyles() // 记住上次选择：跨截图会话保留每个工具的样式
    }

    // MARK: - 样式持久化（记住上次选择）

    private static let styleStorageKey = "screenshot.toolStyles"

    /// 持久化条目（NSColor 不 Codable → hex 字符串；枚举存 rawValue）
    private struct StoredStyle: Codable {
        var colorHex: String
        var lineWidth: CGFloat
        var fillHex: String?
        var lineStyle: Int
        var stroked: Bool
        var arrowStyle: Int
        var textBold: Bool
        var textItalic: Bool
        var textUnderline: Bool
        var textStrikethrough: Bool
        var textAlign: Int
        var numberStyle: Int
        var stampEmoji: String

        init(_ s: ToolStyle) {
            colorHex = s.color.hexString
            lineWidth = s.lineWidth
            fillHex = s.fillColor?.hexString
            lineStyle = s.lineStyle.rawValue
            stroked = s.stroked
            arrowStyle = s.arrowStyle.rawValue
            textBold = s.textBold
            textItalic = s.textItalic
            textUnderline = s.textUnderline
            textStrikethrough = s.textStrikethrough
            textAlign = s.textAlign.rawValue
            numberStyle = s.numberStyle.rawValue
            stampEmoji = s.stampEmoji
        }

        var style: ToolStyle {
            var s = ToolStyle()
            s.color = NSColor(hex: colorHex)
            s.lineWidth = lineWidth
            s.fillColor = fillHex.map { NSColor(hex: $0) }
            s.lineStyle = LineStyle(rawValue: lineStyle) ?? .solid
            s.stroked = stroked
            s.arrowStyle = ArrowStyle(rawValue: arrowStyle) ?? .single
            s.textBold = textBold
            s.textItalic = textItalic
            s.textUnderline = textUnderline
            s.textStrikethrough = textStrikethrough
            s.textAlign = TextAlign(rawValue: textAlign) ?? .leading
            s.numberStyle = NumberStyle(rawValue: numberStyle) ?? .numeric
            s.stampEmoji = stampEmoji
            return s
        }
    }

    private func persistStyles() {
        let dict = Dictionary(
            uniqueKeysWithValues: toolStyles.map { ($0.rawValue, StoredStyle($1)) }
        )
        if let data = try? JSONEncoder().encode(dict) {
            UserDefaults.standard.set(data, forKey: Self.styleStorageKey)
        }
    }

    private func loadStyles() {
        guard let data = UserDefaults.standard.data(forKey: Self.styleStorageKey),
              let dict = try? JSONDecoder().decode([String: StoredStyle].self, from: data)
        else { return }
        for (raw, stored) in dict {
            if let tool = Tool(rawValue: raw) {
                toolStyles[tool] = stored.style
            }
        }
    }

    @Published var annotations: [Annotation] = []

    /// 撤销/重做历史：结构化操作记录（新增/删除/清空/复制），每种操作可逆，
    /// redo 与 undo 严格对称——撤销删除=原位恢复，撤销清空=整体还原
    /// （旧实现"撤销永远弹最后一个标注"会在 删除/移动 后撤销错对象）。
    private enum HistoryOp {
        case add(Annotation)                            // 新增（画完/文字/序号/⌥复制）
        case remove(Int, Annotation)                    // 删除（记原位）
        case clear(removed: [Annotation], number: Int)  // 清空
        case textEdit(before: Annotation, after: Annotation) // 文字标注双击改字（按 id 定位）
    }
    private var undoStack: [HistoryOp] = []
    private var redoStack: [HistoryOp] = []
    /// 当前工具；nil = 无工具（默认），画布拖动用于移动编辑器窗口，
    /// 不会误画标注。再次点击已选中的工具也会回到 nil。
    @Published var currentTool: Tool?
    /// 选中的标注（nil = 未选中）。选中后颜色/线型/粗细/填充的修改
    /// 直接作用于该标注，否则作用于当前工具的样式（按工具隔离）
    @Published var selectedID: UUID?

    var selectedIndex: Int? { annotations.firstIndex(where: { $0.id == selectedID }) }
    var selectedAnnotation: Annotation? { selectedIndex.map { annotations[$0] } }

    /// 命中检测（后绘制的优先）；返回是否命中并更新选中态
    @discardableResult
    /// 点是否命中标注：线类（箭头/直线/画笔）按"点到线段距离"判定
    /// （包围盒对水平/垂直线一边≈0，盒判定几乎点不中）；其余用包围盒
    private func hitTest(_ annotation: Annotation, at point: CGPoint) -> Bool {
        func distanceToSegment(_ p: CGPoint, _ a: CGPoint, _ b: CGPoint) -> CGFloat {
            let abx = b.x - a.x, aby = b.y - a.y
            let apx = p.x - a.x, apy = p.y - a.y
            let ab2 = abx * abx + aby * aby
            guard ab2 > 0 else { return sqrt(apx * apx + apy * apy) }
            let t = max(0, min(1, (apx * abx + apy * aby) / ab2))
            let cx = a.x + t * abx - p.x
            let cy = a.y + t * aby - p.y
            return sqrt(cx * cx + cy * cy)
        }
        switch annotation.kind {
        case .arrow, .line:
            // 沿箭头本体的线段判定。此前查的是包围盒的另一条对角线（把导出端
            // AppKit 坐标的公式照搬到了左上原点的归一化坐标）——斜向箭头只有
            // 中点附近点得中，两个空着的角反而算命中
            let endpoints = annotation.lineEndpoints
            return distanceToSegment(point, endpoints.tail, endpoints.head) < 0.012
        case .pen(let points):
            guard points.count > 1 else {
                return annotation.rect.insetBy(dx: -0.01, dy: -0.01).contains(point)
            }
            for i in 0..<(points.count - 1) where distanceToSegment(point, points[i], points[i + 1]) < 0.01 {
                return true
            }
            return false
        default:
            return annotation.rect.insetBy(dx: -0.006, dy: -0.006).contains(point)
        }
    }

    func select(at point: CGPoint) -> Bool {
        for annotation in annotations.reversed() {
            if hitTest(annotation, at: point) {
                selectedID = annotation.id
                return true
            }
        }
        selectedID = nil
        return false
    }

    func deselect() { selectedID = nil }

    /// 无副作用命中检测（供 NSView 层决定 mouseDown 走拖窗还是传给 SwiftUI）
    func containsAnnotation(at point: CGPoint) -> Bool {
        annotations.contains { hitTest($0, at: point) }
    }

    /// hover 命中测试（仅返回 id，不改选中状态；无工具态高亮提示用）
    func hoverTest(at point: CGPoint) -> UUID? {
        annotations.last { hitTest($0, at: point) }?.id
    }

    /// 截图区域调整后的标注迁移：归一化坐标从旧选区换算到新选区
    /// （标注在屏幕上的绝对位置不变，画布变了重新归一化）
    func migrateAnnotations(from oldRect: CGRect, to newRect: CGRect) {
        let oldW = max(oldRect.width, 1), oldH = max(oldRect.height, 1)
        let newW = max(newRect.width, 1), newH = max(newRect.height, 1)
        for i in annotations.indices {
            var a = annotations[i]
            a.rect = CGRect(
                x: (oldRect.minX + a.rect.minX * oldW - newRect.minX) / newW,
                y: (oldRect.minY + a.rect.minY * oldH - newRect.minY) / newH,
                width: a.rect.width * oldW / newW,
                height: a.rect.height * oldH / newH
            )
            if case .pen(let points) = a.kind {
                a.kind = .pen(points.map {
                    CGPoint(
                        x: (oldRect.minX + $0.x * oldW - newRect.minX) / newW,
                        y: (oldRect.minY + $0.y * oldH - newRect.minY) / newH
                    )
                })
            }
            // 箭头/直线端点随包围盒一起迁移
            a.startPoint = a.startPoint.map {
                CGPoint(x: (oldRect.minX + $0.x * oldW - newRect.minX) / newW,
                        y: (oldRect.minY + $0.y * oldH - newRect.minY) / newH)
            }
            a.endPoint = a.endPoint.map {
                CGPoint(x: (oldRect.minX + $0.x * oldW - newRect.minX) / newW,
                        y: (oldRect.minY + $0.y * oldH - newRect.minY) / newH)
            }
            annotations[i] = a
        }
    }

    /// 清空全部标注（工具栏"清除"按钮；可撤销——撤销整体还原）
    func clearAnnotations() {
        guard !annotations.isEmpty else { return }
        push(.clear(removed: annotations, number: nextNumber))
        annotations.removeAll()
        selectedID = nil
        nextNumber = 1
    }

    /// 记录一步可撤销操作（任何新操作使重做分支失效）
    private func push(_ op: HistoryOp) {
        undoStack.append(op)
        redoStack.removeAll()
    }

    // 属性显示/应用：选中标注优先；无选中时读写当前工具的独立样式
    private var contextTool: Tool? {
        if let selected = selectedAnnotation {
            switch selected.kind {
            case .rectangle: return .rectangle
            case .ellipse: return .ellipse
            case .arrow: return .arrow
            case .line: return .line
            case .pen: return .pen
            case .text: return .text
            case .mosaic: return .mosaic
            case .blur: return .blur
            case .number: return .number
            case .spotlight: return .spotlight
            case .stamp: return .stamp
            }
        }
        return currentTool
    }

    private var contextStyle: ToolStyle {
        guard let tool = contextTool else { return ToolStyle() }
        return style(for: tool)
    }

    var effectiveColor: NSColor { selectedAnnotation?.color ?? contextStyle.color }
    var effectiveLineWidth: CGFloat { selectedAnnotation?.lineWidth ?? contextStyle.lineWidth }
    var effectiveFillColor: NSColor? { selectedAnnotation?.fillColor ?? contextStyle.fillColor }
    var effectiveLineStyle: LineStyle { selectedAnnotation?.lineStyle ?? contextStyle.lineStyle }
    var effectiveTextStroke: Bool { selectedAnnotation?.stroked ?? contextStyle.stroked }

    func applyColor(_ newColor: NSColor) {
        if let index = selectedIndex {
            annotations[index].color = newColor
        } else if let tool = contextTool {
            mutateStyle(for: tool) { $0.color = newColor }
        }
    }

    func applyLineWidth(_ value: CGFloat) {
        if let index = selectedIndex {
            annotations[index].lineWidth = value
        } else if let tool = contextTool {
            mutateStyle(for: tool) { $0.lineWidth = value }
        }
    }

    func applyLineStyle(_ newStyle: LineStyle) {
        if let index = selectedIndex {
            annotations[index].lineStyle = newStyle
        } else if let tool = contextTool {
            mutateStyle(for: tool) { $0.lineStyle = newStyle }
        }
    }

    /// 填充颜色（nil = 取消填充）
    func applyFillColor(_ newColor: NSColor?) {
        if let index = selectedIndex {
            annotations[index].fillColor = newColor
        } else if let tool = contextTool {
            mutateStyle(for: tool) { $0.fillColor = newColor }
        }
    }

    func toggleTextStroke() {
        if let index = selectedIndex {
            annotations[index].stroked.toggle()
        } else if let tool = contextTool {
            mutateStyle(for: tool) { $0.stroked.toggle() }
        }
    }

    // MARK: C1–C5 批次样式（选中标注优先，否则作用于当前工具样式）

    var effectiveArrowStyle: ArrowStyle { selectedAnnotation?.arrowStyle ?? contextStyle.arrowStyle }

    func applyArrowStyle(_ value: ArrowStyle) {
        if let index = selectedIndex {
            annotations[index].arrowStyle = value
        } else if let tool = contextTool {
            mutateStyle(for: tool) { $0.arrowStyle = value }
        }
    }

    var effectiveTextBold: Bool { selectedAnnotation?.textBold ?? contextStyle.textBold }
    var effectiveTextItalic: Bool { selectedAnnotation?.textItalic ?? contextStyle.textItalic }
    var effectiveTextUnderline: Bool { selectedAnnotation?.textUnderline ?? contextStyle.textUnderline }
    var effectiveTextStrikethrough: Bool { selectedAnnotation?.textStrikethrough ?? contextStyle.textStrikethrough }
    var effectiveTextAlign: TextAlign { selectedAnnotation?.textAlign ?? contextStyle.textAlign }

    func toggleTextTrait(_ trait: WritingDirection) {
        // trait 用枚举区分四个开关，避免四个几乎相同的函数
        if let index = selectedIndex {
            switch trait {
            case .bold: annotations[index].textBold.toggle()
            case .italic: annotations[index].textItalic.toggle()
            case .underline: annotations[index].textUnderline.toggle()
            case .strike: annotations[index].textStrikethrough.toggle()
            }
        } else if let tool = contextTool {
            mutateStyle(for: tool) {
                switch trait {
                case .bold: $0.textBold.toggle()
                case .italic: $0.textItalic.toggle()
                case .underline: $0.textUnderline.toggle()
                case .strike: $0.textStrikethrough.toggle()
                }
            }
        }
    }

    /// 文字样式开关标识（toggleTextTrait 参数）
    enum WritingDirection { case bold, italic, underline, strike }

    func applyTextAlign(_ value: TextAlign) {
        if let index = selectedIndex {
            annotations[index].textAlign = value
        } else if let tool = contextTool {
            mutateStyle(for: tool) { $0.textAlign = value }
        }
    }

    var effectiveNumberStyle: NumberStyle { selectedAnnotation?.numberStyle ?? contextStyle.numberStyle }

    func applyNumberStyle(_ value: NumberStyle) {
        if let index = selectedIndex {
            annotations[index].numberStyle = value
        } else if let tool = contextTool {
            mutateStyle(for: tool) { $0.numberStyle = value }
        }
    }

    var effectiveStampEmoji: String {
        if let selected = selectedAnnotation, case .stamp(let emoji) = selected.kind {
            return emoji
        }
        return contextStyle.stampEmoji
    }

    func applyStampEmoji(_ emoji: String) {
        if let index = selectedIndex, case .stamp = annotations[index].kind {
            annotations[index].kind = .stamp(emoji)
        } else if let tool = contextTool {
            mutateStyle(for: tool) { $0.stampEmoji = emoji }
        }
    }

    func deleteSelected() {
        guard let index = selectedIndex else { return }
        let removed = annotations.remove(at: index)
        push(.remove(index, removed))
        if case .number(let n) = removed.kind {
            nextNumber = max(1, n)
        }
        selectedID = nil
    }

    /// 可调尺寸的标注（文字/序号尺寸由字号决定，走面板调节）
    func isResizable(_ annotation: Annotation) -> Bool {
        switch annotation.kind {
        case .rectangle, .ellipse, .arrow, .line, .mosaic, .blur, .pen, .spotlight:
            return true
        default:
            return false
        }
    }

    /// 手柄方位：该轴上拖动哪条边（none = 此轴不动）
    enum ResizeAxisH { case leading, trailing, none }
    enum ResizeAxisV { case top, bottom, none }

    /// 调整选中标注尺寸。point = 拖动到的归一化点；original = 拖动开始
    /// 时的 rect 快照（锚取 original 的对边/对角）。矩形/椭圆/箭头/直线/
    /// 马赛克/模糊直接改 rect（箭头直线端点由 rect 推导自动跟随）；
    /// 画笔轨迹点按包围盒重映射；⇧ 拖角等比
    func resizeSelected(
        to point: CGPoint,
        from original: CGRect,
        horizontal: ResizeAxisH,
        vertical: ResizeAxisV
    ) {
        guard let index = selectedIndex else { return }
        var annotation = annotations[index]
        let minSize: CGFloat = 0.004

        var minX = original.minX, maxX = original.maxX
        var minY = original.minY, maxY = original.maxY
        switch horizontal {
        case .leading: minX = min(point.x, original.maxX - minSize)
        case .trailing: maxX = max(point.x, original.minX + minSize)
        case .none: break
        }
        switch vertical {
        case .top: minY = min(point.y, original.maxY - minSize)
        case .bottom: maxY = max(point.y, original.minY + minSize)
        case .none: break
        }

        // ⇧ 拖角：等比（以对角为锚保持原宽高比，宽度主导）
        if NSEvent.modifierFlags.contains(.shift),
           horizontal != .none, vertical != .none,
           original.height > 0 {
            let aspect = original.width / original.height
            let height = (maxX - minX) / aspect
            if vertical == .top { minY = maxY - height } else { maxY = minY + height }
        }

        let newRect = CGRect(x: minX, y: minY, width: maxX - minX, height: maxY - minY)

        let sx = original.width > 0 ? newRect.width / original.width : 1
        let sy = original.height > 0 ? newRect.height / original.height : 1
        let remap = { (point: CGPoint) in
            CGPoint(
                x: newRect.minX + (point.x - original.minX) * sx,
                y: newRect.minY + (point.y - original.minY) * sy
            )
        }
        if case .pen(let points) = annotation.kind {
            annotation.kind = .pen(points.map(remap))
        }
        // 箭头/直线端点随包围盒等比缩放（整边拉伸时箭头方向跟着变）
        annotation.startPoint = annotation.startPoint.map(remap)
        annotation.endPoint = annotation.endPoint.map(remap)
        annotation.rect = newRect
        annotations[index] = annotation
    }

    /// 复制选中标注（⌥ 拖动 = 拖出副本）并选中新副本
    func duplicateSelected() {
        guard let selected = selectedAnnotation else { return }
        // 整体拷贝再挪位：显式逐字段构造会在新增样式字段时漏拷（副本样式
        // 被重置为默认）——曾因 C1–C5 新字段漏掉 arrowStyle 等丢样式
        var copy = selected
        copy.id = UUID()
        copy.rect = copy.rect.offsetBy(dx: 0.01, dy: 0.01)
        annotations.append(copy)
        push(.add(copy))
        selectedID = copy.id
    }

    /// 平移选中标注（delta 归一化坐标；画笔需平移全部轨迹点；
    /// ⇧ 按住锁水平/垂直主轴）
    func moveSelected(by delta: CGPoint) {
        guard let index = selectedIndex else { return }
        var delta = delta
        if NSEvent.modifierFlags.contains(.shift) {
            if abs(delta.x) > abs(delta.y) { delta.y = 0 } else { delta.x = 0 }
        }
        var annotation = annotations[index]
        annotation.rect.origin.x += delta.x
        annotation.rect.origin.y += delta.y
        if case .pen(var points) = annotation.kind {
            points = points.map { CGPoint(x: $0.x + delta.x, y: $0.y + delta.y) }
            annotation.kind = .pen(points)
        }
        annotation.startPoint = annotation.startPoint.map { CGPoint(x: $0.x + delta.x, y: $0.y + delta.y) }
        annotation.endPoint = annotation.endPoint.map { CGPoint(x: $0.x + delta.x, y: $0.y + delta.y) }
        annotations[index] = annotation
    }
    /// 下一个序号（默认自动递增；面板可改，实现"从任意数字开始标"）
    @Published var nextNumber = 1

    // 拖拽中的预览
    @Published var draftAnnotation: Annotation?
    var draftStart: CGPoint?

    var canUndo: Bool { !undoStack.isEmpty }
    var canRedo: Bool { !redoStack.isEmpty }

    func undo() {
        guard let op = undoStack.popLast() else { return }
        apply(op, redo: false)
        redoStack.append(op)
    }

    func redo() {
        guard let op = redoStack.popLast() else { return }
        apply(op, redo: true)
        undoStack.append(op)
    }

    /// 应用一步操作的撤销/重做效果（互逆，序号计数同步回退/前进）
    private func apply(_ op: HistoryOp, redo: Bool) {
        switch op {
        case .add(let annotation):
            if redo {
                annotations.append(annotation)
                if case .number(let n) = annotation.kind {
                    nextNumber = max(1, n + 1)
                }
            } else {
                annotations.removeAll { $0.id == annotation.id }
                if selectedID == annotation.id { selectedID = nil }
                if case .number(let n) = annotation.kind {
                    nextNumber = max(1, n)
                }
            }
        case .remove(let index, let annotation):
            if redo {
                annotations.removeAll { $0.id == annotation.id }
                if selectedID == annotation.id { selectedID = nil }
                if case .number(let n) = annotation.kind {
                    nextNumber = max(1, n)
                }
            } else {
                annotations.insert(annotation, at: min(index, annotations.count))
            }
        case .clear(let removed, let number):
            if redo {
                annotations.removeAll()
                selectedID = nil
                nextNumber = 1
            } else {
                annotations = removed
                nextNumber = number
            }
        case .textEdit(let before, let after):
            if let index = annotations.firstIndex(where: { $0.id == before.id }) {
                annotations[index] = redo ? after : before
            }
        }
    }

    /// 切换工具（选中标注取消——设置三角/样式作用域跟随当前工具；
    /// 画完即选中的标注在切走工具时不再占用面板）
    func selectTool(_ tool: Tool?) {
        currentTool = tool
        if tool != nil { selectedID = nil }
    }

    /// 开始拖拽（归一化点）；无工具时不产生标注。
    /// 样式取当前工具的独立快照（按工具隔离）
    func beginDraft(at point: CGPoint) {
        guard let tool = currentTool else { return }
        let style = style(for: tool)
        let kind: AnnotationKind
        switch tool {
        case .pen: kind = .pen([point])
        case .text: kind = .text("")
        default:
            // 序号 / Emoji 是「点一下放置」：按下拖动不起草稿。此前拖一下（≥1pt）
            // 会落一个用工具色画的矩形，或一个命中框只有几像素大的序号
            guard let shape = shapeKind(for: tool) else { return }
            kind = shape
        }
        // 状态在确定要起草稿之后再动（上面提前 return 时不能留下 draftStart）
        selectedID = nil
        draftStart = point
        draftAnnotation = Annotation(
            kind: kind,
            color: style.color,
            lineWidth: style.lineWidth,
            rect: CGRect(origin: point, size: .zero),
            fillColor: style.fillColor,
            lineStyle: style.lineStyle,
            stroked: style.stroked,
            arrowStyle: style.arrowStyle,
            textBold: style.textBold,
            textItalic: style.textItalic,
            textUnderline: style.textUnderline,
            textStrikethrough: style.textStrikethrough,
            textAlign: style.textAlign,
            numberStyle: style.numberStyle
        )
    }

    /// 拖拽落笔的标注类型；点放型（序号 / Emoji）与选择模式返回 nil
    private func shapeKind(for tool: Tool) -> AnnotationKind? {
        switch tool {
        case .rectangle: return .rectangle
        case .ellipse: return .ellipse
        case .arrow: return .arrow
        case .line: return .line
        case .mosaic: return .mosaic
        case .blur: return .blur
        case .spotlight: return .spotlight
        default: return nil
        }
    }

    /// 收掉拖拽中的草稿（不提交）：文字工具拖出落点后由视图调用
    func cancelDraft() {
        draftAnnotation = nil
        draftStart = nil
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
            // ⇧ 约束：矩形/椭圆 → 正方形/圆；箭头/直线 → 45° 角度吸附
            let shift = NSEvent.modifierFlags.contains(.shift)
            switch draft.kind {
            case .rectangle, .ellipse:
                if shift {
                    let side = max(abs(point.x - start.x), abs(point.y - start.y))
                    draft.rect = CGRect(
                        x: point.x >= start.x ? start.x : start.x - side,
                        y: point.y >= start.y ? start.y : start.y - side,
                        width: side,
                        height: side
                    )
                    draftAnnotation = draft
                    return
                }
            case .arrow, .line:
                if shift {
                    let dx = point.x - start.x
                    let dy = point.y - start.y
                    let length = sqrt(dx * dx + dy * dy)
                    let rawAngle = atan2(dy, dx)
                    let snapped = (rawAngle / (.pi / 4)).rounded() * (.pi / 4)
                    draft.rect = CGRect(
                        x: min(start.x, start.x + length * cos(snapped)),
                        y: min(start.y, start.y + length * sin(snapped)),
                        width: abs(length * cos(snapped)),
                        height: abs(length * sin(snapped))
                    )
                    draft.startPoint = start
                    draft.endPoint = CGPoint(x: start.x + length * cos(snapped), y: start.y + length * sin(snapped))
                    draftAnnotation = draft
                    return
                }
            default:
                break
            }
            draft.rect = CGRect(
                x: min(start.x, point.x),
                y: min(start.y, point.y),
                width: abs(point.x - start.x),
                height: abs(point.y - start.y)
            )
            // 箭头/直线记下真正的起止点（包围盒丢了方向）
            if draft.kind == .arrow || draft.kind == .line {
                draft.startPoint = start
                draft.endPoint = point
            }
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

        // 过滤误触的小框（pen/number 点击型不过滤）
        if case .pen = draft.kind {
            commit(draft)
            return true
        }
        if case .number = draft.kind {
            commit(draft)
            return true
        }
        // 箭头/直线是一维的，只看长度：此前宽高都要 > 0.5%——水平/垂直箭头
        // （⇧ 锁 0°/90° 画出来的一定是）一律被当成误触丢掉
        if draft.kind == .arrow || draft.kind == .line {
            guard max(draft.rect.width, draft.rect.height) > 0.005 else { return false }
        } else {
            guard draft.rect.width > 0.005, draft.rect.height > 0.005 else { return false }
        }
        commit(draft)
        return true
    }

    func commit(_ annotation: Annotation) {
        if case .number(let n) = annotation.kind {
            nextNumber = max(1, n + 1)
        }
        annotations.append(annotation)
        push(.add(annotation))
        // 画完即选中（Snipaste 式：立即可拖动/调大小/删除）
        selectedID = annotation.id
    }

    /// 点击放置序号（number 工具主路径：点一下放一个自动递增数字）。
    /// rect 为以点击点为中心、直径归一化的正方形——渲染端用 rect 中心
    /// 作圆心（预览/导出一致），命中判定直接复用 rect 框
    func addNumber(at point: CGPoint, canvasSize: CGSize) {
        guard canvasSize.width > 0, canvasSize.height > 0 else { return }
        let style = style(for: .number)
        let diameter = max(22, style.lineWidth * 7)
        let size = CGSize(
            width: diameter / canvasSize.width,
            height: diameter / canvasSize.height
        )
        commit(
            Annotation(
                kind: .number(nextNumber),
                color: style.color,
                lineWidth: style.lineWidth,
                rect: CGRect(
                    x: point.x - size.width / 2,
                    y: point.y - size.height / 2,
                    width: size.width,
                    height: size.height
                ),
                fillColor: nil,
                lineStyle: .solid,
                stroked: false,
                numberStyle: style.numberStyle
            )
        )
    }

    /// 点击放置 Emoji 戳（C5：stamp 工具主路径）。字号 = lineWidth × 8，
    /// rect 以点击点为中心（渲染用 rect 中心，与序号一致）
    func addStamp(at point: CGPoint, canvasSize: CGSize) {
        guard canvasSize.width > 0, canvasSize.height > 0 else { return }
        let style = style(for: .stamp)
        let fontSize = max(20, style.lineWidth * 8)
        let textSize = NSAttributedString(
            string: style.stampEmoji,
            attributes: [.font: NSFont.systemFont(ofSize: fontSize)]
        ).size()
        let size = CGSize(
            width: textSize.width / canvasSize.width,
            height: textSize.height / canvasSize.height
        )
        commit(
            Annotation(
                kind: .stamp(style.stampEmoji),
                color: style.color,
                lineWidth: style.lineWidth,
                rect: CGRect(
                    x: point.x - size.width / 2,
                    y: point.y - size.height / 2,
                    width: size.width,
                    height: size.height
                ),
                fillColor: nil,
                lineStyle: .solid,
                stroked: false
            )
        )
    }

    /// 添加文本标注（多行）。字号 = lineWidth × 5（画布坐标），
    /// rect 携带色块/文本尺寸，预览/导出按同公式还原，保证一致。
    func addText(_ text: String, at point: CGPoint, canvasSize: CGSize) {
        guard !text.isEmpty, canvasSize.width > 0, canvasSize.height > 0 else { return }
        let style = style(for: .text)
        let fontSize = max(13, style.lineWidth * 5)
        let font = NSFont.systemFont(ofSize: fontSize, weight: style.textBold ? .bold : .regular)
        let textSize = NSAttributedString(string: text, attributes: [.font: font]).size()
        let pad: CGFloat = 7
        commit(
            Annotation(
                kind: .text(text),
                color: style.color,
                lineWidth: style.lineWidth,
                rect: CGRect(
                    x: point.x,
                    y: point.y,
                    width: (textSize.width + pad * 2) / canvasSize.width,
                    height: (textSize.height + pad * 2) / canvasSize.height
                ),
                fillColor: style.fillColor,
                lineStyle: .solid,
                stroked: style.stroked,
                // 文字工具的粗体/斜体/下划线/删除线/对齐要带进标注。此前漏传：
                // 输入框里按工具样式显示，提交后回到默认——面板上刚设的开关随即熄灭
                textBold: style.textBold,
                textItalic: style.textItalic,
                textUnderline: style.textUnderline,
                textStrikethrough: style.textStrikethrough,
                textAlign: style.textAlign
            )
        )
    }

    /// 双击编辑既有文字标注：更新内容并按新文字重算包围框（左上角
    /// 不动）；文字清空 = 删除该标注。可撤销（textEdit 一步）
    func updateText(_ id: UUID, to text: String, canvasSize: CGSize) {
        guard let index = annotations.firstIndex(where: { $0.id == id }),
              case .text = annotations[index].kind else { return }
        guard !text.isEmpty, canvasSize.width > 0, canvasSize.height > 0 else {
            let removed = annotations.remove(at: index)
            push(.remove(index, removed))
            if selectedID == id { selectedID = nil }
            return
        }
        let before = annotations[index]
        var after = before
        after.kind = .text(text)
        let fontSize = max(13, after.lineWidth * 5)
        let font = NSFont.systemFont(ofSize: fontSize, weight: after.textBold ? .bold : .regular)
        let textSize = NSAttributedString(string: text, attributes: [.font: font]).size()
        let pad: CGFloat = 7
        after.rect = CGRect(
            x: before.rect.minX,
            y: before.rect.minY,
            width: (textSize.width + pad * 2) / canvasSize.width,
            height: (textSize.height + pad * 2) / canvasSize.height
        )
        annotations[index] = after
        push(.textEdit(before: before, after: after))
    }

    func clearAll() {
        annotations.removeAll()
        undoStack.removeAll()
        redoStack.removeAll()
        nextNumber = 1
    }
}

