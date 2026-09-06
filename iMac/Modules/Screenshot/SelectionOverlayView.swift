import AppKit
import SwiftUI

/// 选区覆盖视图：全屏变暗、拖拽选区、悬停窗口高亮、尺寸标签、操作提示。
/// 本屏内的拖拽坐标转换到全局。
struct SelectionOverlayView: View {
    let screen: NSScreen
    @ObservedObject var state: SelectionState
    let controller: SelectionController
    let completion: (Result<SelectionController.CapturedShot, SelectionController.SelectionError>) -> Void

    @State private var isDragging = false

    /// 已有选区的微调模式（首帧判定）：边缘/角调整大小、内部移动、外部重画
    private enum AdjustKind {
        case newDraw
        case move
        case resize(h: AdjustEdge?, v: AdjustEdge?)
    }
    private enum AdjustEdge { case leading, trailing, top, bottom }
    @State private var adjustKind: AdjustKind?
    @State private var adjustOrigin: CGRect = .zero

    /// 本视图局部坐标（SwiftUI，左上原点）→ 全局 AppKit（左下原点）。
    /// 两个坐标系 y 轴方向相反，必须翻转；之前直加导致窗口高亮框随窗口
    /// 屏幕位置上下偏移（越靠上偏得越多）。
    private func toGlobal(_ point: CGPoint) -> NSPoint {
        NSPoint(
            x: screen.frame.minX + point.x,
            y: screen.frame.maxY - point.y
        )
    }

    /// 按鼠标位置切换微调光标（边缘热区与手势层 adjustKind 判定一致 8pt）
    private func updateAdjustCursor(at p: NSPoint) {
        guard let rect = state.selectionRect, state.fullScreenFrame == nil else {
            NSCursor.arrow.set()
            return
        }
        let tol: CGFloat = 8
        let nearMinX = abs(p.x - rect.minX) <= tol
        let nearMaxX = abs(p.x - rect.maxX) <= tol
        let nearMaxY = abs(p.y - rect.maxY) <= tol // AppKit y 向上：maxY 是视觉上边
        let nearMinY = abs(p.y - rect.minY) <= tol
        let h = nearMinX ? -1 : nearMaxX ? 1 : 0
        let v = nearMaxY ? 1 : nearMinY ? -1 : 0
        switch (h, v) {
        case (1, 1), (-1, -1): // 视觉右上↔左下（↗↙）
            Self.diagCursor("arrow.up.right.and.arrow.left").set()
        case (1, -1), (-1, 1): // 视觉右下↔左上（↘↖）
            Self.diagCursor("arrow.up.left.and.arrow.down.right").set()
        case (1, 0), (-1, 0):
            NSCursor.resizeLeftRight.set()
        case (0, 1), (0, -1):
            NSCursor.resizeUpDown.set()
        case (0, 0) where rect.insetBy(dx: -tol, dy: -tol).contains(p):
            Self.diagCursor("move").set()
        default:
            NSCursor.arrow.set()
        }
    }

    /// 自制方向光标（NSCursor 无对角/移动系统属性；SF Symbol 渲染，缓存）
    private static let diagCursorCache = NSCache<NSString, NSCursor>()
    private static func diagCursor(_ symbolName: String) -> NSCursor {
        if let cached = diagCursorCache.object(forKey: symbolName as NSString) {
            return cached
        }
        let size = NSSize(width: 24, height: 24)
        let image = NSImage(size: size)
        image.lockFocus()
        NSImage(systemSymbolName: symbolName, accessibilityDescription: nil)?
            .draw(in: NSRect(origin: .zero, size: size))
        image.unlockFocus()
        let cursor = NSCursor(image: image, hotSpot: NSPoint(x: 12, y: 12))
        diagCursorCache.setObject(cursor, forKey: symbolName as NSString)
        return cursor
    }

    var body: some View {
        ZStack {
            // 冻结帧垫底：开始截图瞬间定格画面（抓帧完成前透出实时内容）
            if let frozen = state.frozenImage(for: screen) {
                Image(nsImage: frozen)
                    .resizable()
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }

            // 变暗遮罩（选区/悬停窗口挖空）
            dimMask

            // 边框 + 尺寸标签 / 悬停窗口高亮 + 应用名标签
            windowHighlight

            // 选区操作条（框选松手即出现：编辑进标注器，其余快捷输出）
            if !isDragging, !state.locked, let rect = state.effectiveRect {
                selectionActionBar(for: rect)
            }

            // 底部提示
            VStack {
                Spacer()
                Text("拖拽选区 · 拖边缘/角微调 · 拖内部移动 · ↩ 编辑 · 空格全屏 · Esc 取消")
                    .font(.caption)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 6)
                    .background(Capsule().fill(.ultraThinMaterial))
                    .padding(.bottom, 48)
            }
            .allowsHitTesting(false)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .contentShape(Rectangle())
        .gesture(
            DragGesture(minimumDistance: 2)
                .onChanged { value in
                    guard !state.locked else { return }
                    isDragging = true
                    state.fullScreenFrame = nil
                    let start = toGlobal(value.startLocation)
                    let current = toGlobal(value.location)

                    // 首次回调判定微调模式（对已有选区）：
                    // 边缘(≤8pt)/四角 → 调整大小；内部 → 整体移动；外部 → 重新画
                    if adjustKind == nil {
                        if let existing = state.selectionRect {
                            let tol: CGFloat = 8
                            let nearMinX = abs(start.x - existing.minX) <= tol
                            let nearMaxX = abs(start.x - existing.maxX) <= tol
                            // AppKit y 向上：maxY 是视觉上边
                            let nearMaxY = abs(start.y - existing.maxY) <= tol
                            let nearMinY = abs(start.y - existing.minY) <= tol
                            if nearMinX || nearMaxX || nearMaxY || nearMinY {
                                adjustKind = .resize(
                                    h: nearMinX ? .leading : nearMaxX ? .trailing : nil,
                                    v: nearMaxY ? .top : nearMinY ? .bottom : nil
                                )
                            } else if existing.contains(start) {
                                adjustKind = .move
                            } else {
                                adjustKind = .newDraw
                            }
                            adjustOrigin = existing
                        } else {
                            adjustKind = .newDraw
                        }
                    }

                    switch adjustKind {
                    case .move:
                        state.selectionRect = adjustOrigin.offsetBy(
                            dx: current.x - start.x,
                            dy: current.y - start.y
                        )
                    case .resize(let h, let v):
                        var rect = adjustOrigin
                        let minSide: CGFloat = 8
                        if h == .leading {
                            rect.origin.x = min(current.x, adjustOrigin.maxX - minSide)
                            rect.size.width = adjustOrigin.maxX - rect.minX
                        } else if h == .trailing {
                            rect.size.width = max(minSide, current.x - adjustOrigin.minX)
                        }
                        if v == .top {
                            let top = max(current.y, adjustOrigin.minY + minSide)
                            rect.size.height = top - adjustOrigin.minY
                        } else if v == .bottom {
                            rect.origin.y = min(current.y, adjustOrigin.maxY - minSide)
                            rect.size.height = adjustOrigin.maxY - rect.minY
                        }
                        state.selectionRect = rect
                    case .newDraw, nil, .none:
                        var rect = CGRect(
                            x: min(start.x, current.x),
                            y: min(start.y, current.y),
                            width: abs(current.x - start.x),
                            height: abs(current.y - start.y)
                        )
                        // 磁吸：选区边接近窗口边（≤8pt）时吸附，参考 Snipaste。
                        // 整屏伪窗口除外：贴屏幕边拖选区会被逐步吸成整屏，
                        // 最终命中"≥90% 屏 = 整屏"判定导致区域截图变整屏
                        if let target = state.hoveredWindowFrame,
                           target.width < screen.frame.width * 0.98
                            || target.height < screen.frame.height * 0.98 {
                            rect = SelectionController.magnetized(rect, to: target)
                        }
                        state.selectionRect = rect
                    }
                }
                .onEnded { _ in
                    isDragging = false
                    state.dragStart = nil
                    adjustKind = nil
                    adjustOrigin = .zero
                }
        )
        .onHover { hovering in
            guard hovering else {
                state.hoveredWindow = nil
                return
            }
        }
        .onContinuousHover { phase in
            // 选区边缘/角 → 方向调整光标（内部 → 移动光标）；
            // 编辑锁定期间恢复箭头
            switch phase {
            case .active(let location):
                guard !state.locked else {
                    NSCursor.arrow.set()
                    return
                }
                updateAdjustCursor(at: toGlobal(location))
            case .ended:
                NSCursor.arrow.set()
            @unknown default:
                break
            }
        }
        .onTapGesture(count: 2) {
            guard !state.locked else { return }
            // 双击 → 全屏
            captureFullScreen()
        }
        .onTapGesture {
            guard !state.locked else { return }
            // 已有拖拽选区：单击 = 确认该选区（此前误走"截悬停窗口"，
            // 悬停桌面时直接输出整屏）
            if let rect = state.effectiveRect, state.fullScreenFrame == nil {
                Task { await complete(rect: rect) }
                return
            }
            // 无选区：单击 = 截取悬停窗口；整屏伪窗口除外
            // （单击桌面误触整屏；整屏走双击/空格专属入口）
            if let frame = state.hoveredWindowFrame,
               frame.width < screen.frame.width * 0.98
                || frame.height < screen.frame.height * 0.98 {
                Task { await complete(rect: frame) }
            }
        }
        .onChange(of: state.selectionRect) { _, _ in
            updateHover()
        }
        .background {
            HoverTrackerRepresentable(screen: screen, state: state, controller: controller)
        }
        .onKeyPress(.space) {
            guard !state.locked else { return .ignored }
            captureFullScreen()
            return .handled
        }
        .onKeyPress(.return) {
            guard !state.locked else { return .ignored }
            if let rect = state.effectiveRect {
                Task { await complete(rect: rect) }
            }
            return .handled
        }
    }

    // MARK: - 遮罩

    /// 当前高亮区域（本屏局部坐标，SwiftUI 左上原点）
    private var highlightedRect: CGRect? {
        guard let global = state.effectiveRect else { return nil }
        let local = CGRect(
            x: global.minX - screen.frame.minX,
            y: screen.frame.maxY - global.maxY, // AppKit 左下 → SwiftUI 左上
            width: global.width,
            height: global.height
        )
        guard local.intersects(CGRect(origin: .zero, size: screen.frame.size)) else { return nil }
        return local
    }

    /// 命中窗口的 frame（本屏局部坐标，SwiftUI 左上原点）
    private var hoveredWindowLocal: CGRect? {
        guard let global = state.hoveredWindowFrame else { return nil }
        return CGRect(
            x: global.minX - screen.frame.minX,
            y: screen.frame.maxY - global.maxY,
            width: global.width,
            height: global.height
        )
    }

    @ViewBuilder
    private var dimMask: some View {
        // 变暗遮罩：单个 Canvas + even-odd 填充画出圆角洞
        // （比 mask 合成高效，又保留圆角观感）
        let hole = highlightedRect ?? hoveredWindowLocal
        let holeCoversScreen = hole.map {
            $0.width * $0.height > screen.frame.width * screen.frame.height * 0.95
        } ?? false
        Canvas { context, size in
            let bounds = CGRect(origin: .zero, size: size)
            if let hole, !holeCoversScreen {
                var path = Path(bounds)
                path.addRoundedRect(
                    in: hole,
                    cornerSize: CGSize(width: 3, height: 3),
                    style: .continuous
                )
                context.fill(
                    path,
                    with: .color(.black.opacity(0.55)),
                    style: FillStyle(eoFill: true)
                )
            } else {
                // 无选区 / 悬停整屏：保持基础暗度（避免悬停桌面时遮罩突变）
                context.fill(Path(bounds), with: .color(.black.opacity(0.3)))
            }
        }
        .allowsHitTesting(false)
    }

    /// 选区/窗口高亮边框颜色（设置页可调，默认系统蓝）
    @AppStorage("screenshot.selectionBorderColor") private var borderColorHex = "3478F6"
    private var selectionBorderColor: Color {
        Color(hex: borderColorHex) ?? .blue
    }

    private func selectionBorder(_ rect: CGRect) -> some View {
        ZStack(alignment: .top) {
            RoundedRectangle(cornerRadius: 2)
                .strokeBorder(selectionBorderColor, lineWidth: 1.5)

            // 8 个拖动手柄（四角 + 四边中点，视觉提示可微调）
            selectionHandles(in: rect)

            Text("\(Int(rect.width)) × \(Int(rect.height))")
                .font(.caption2.monospacedDigit())
                .padding(.horizontal, 6)
                .padding(.vertical, 2)
                .background(Capsule().fill(.black.opacity(0.6)))
                .foregroundStyle(.white)
                .offset(y: -24)
        }
        .frame(width: rect.width, height: rect.height)
        .position(x: rect.midX, y: rect.midY)
        .allowsHitTesting(false)
    }

    /// 选区手柄（白底蓝边小方块；命中判定由手势层的 8pt 边缘热区负责）。
    /// position 相对手柄层布局空间（= 选区尺寸），必须用相对坐标
    private func selectionHandles(in rect: CGRect) -> some View {
        let points: [(CGFloat, CGFloat)] = [
            (0, 0), (rect.width / 2, 0), (rect.width, 0),
            (0, rect.height / 2), (rect.width, rect.height / 2),
            (0, rect.height), (rect.width / 2, rect.height), (rect.width, rect.height),
        ]
        return ZStack {
            ForEach(0..<8, id: \.self) { i in
                RoundedRectangle(cornerRadius: 2)
                    .fill(Color.white)
                    .frame(width: 8, height: 8)
                    .overlay {
                        RoundedRectangle(cornerRadius: 2)
                            .strokeBorder(selectionBorderColor, lineWidth: 1.5)
                    }
                    .position(x: points[i].0, y: points[i].1)
            }
        }
    }

    /// 选区操作条：编辑（进标注器）/ 复制 / 保存 / 贴图。
    /// 位置跟随选区（下方贴边；贴屏底时翻到选区上方）
    private func selectionActionBar(for globalRect: CGRect) -> some View {
        // 全局 AppKit → 本屏 SwiftUI 局部（左上原点）
        let localMinY = screen.frame.maxY - globalRect.minY // 选区视觉底边
        let localMaxY = screen.frame.maxY - globalRect.maxY // 视觉顶边
        let barHeight: CGFloat = 34
        let belowY = localMinY + barHeight / 2 + 10
        let aboveY = localMaxY - barHeight / 2 - 10
        let y = belowY + barHeight / 2 <= screen.frame.height ? belowY : aboveY

        return HStack(spacing: DS.Space.s2) {
            barButton("square.and.pencil", "编辑", {
                Task { await complete(rect: globalRect) }
            })
            barButton("doc.on.doc", "复制", {
                state.quickAction = .copy
                Task { await complete(rect: globalRect) }
            })
            barButton("square.and.arrow.down", "保存", {
                state.quickAction = .save
                Task { await complete(rect: globalRect) }
            })
            barButton("pin", "贴图", {
                state.quickAction = .pin
                Task { await complete(rect: globalRect) }
            })
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 5)
        .background(Capsule().fill(.ultraThinMaterial))
        .overlay {
            Capsule().strokeBorder(DS.hairline)
        }
        .shadow(color: .black.opacity(0.2), radius: 6, y: 2)
        .position(x: globalRect.midX - screen.frame.minX, y: y)
        .zIndex(5)
    }

    private func barButton(_ symbol: String, _ title: String, _ action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 4) {
                Image(systemName: symbol)
                    .font(.system(size: 12))
                Text(title)
                    .font(.system(size: 12))
            }
            .foregroundStyle(.primary)
            .padding(.horizontal, 8)
            .padding(.vertical, 4)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    /// 悬停窗口高亮框 + 应用·标题标签
    @ViewBuilder
    private var windowHighlight: some View {
        if state.locked {
            // 编辑阶段：遮罩只保留暗背景+挖洞（编辑器已就位），
            // 边框/标签/手柄/悬停高亮全部隐藏
        } else if let rect = highlightedRect {
            selectionBorder(rect)
        } else if let hovered = hoveredWindowLocal {
            // 圆角贴合：macOS 标准窗口圆角 10pt；全屏窗口（伪窗口）无圆角
            let coversScreen = hovered.width >= screen.frame.width * 0.995
                && hovered.height >= screen.frame.height * 0.995
            ZStack(alignment: .top) {
                RoundedRectangle(cornerRadius: coversScreen ? 0 : 10)
                    .strokeBorder(selectionBorderColor, lineWidth: 2)
                if let label = state.hoveredWindow?.label {
                    Text(label)
                        .font(.caption2)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 3)
                        .background(Capsule().fill(.black.opacity(0.65)))
                        .foregroundStyle(.white)
                        .offset(y: -26)
                        .lineLimit(1)
                }
            }
            .frame(width: hovered.width, height: hovered.height)
            .position(x: hovered.midX, y: hovered.midY)
            .allowsHitTesting(false)
        }
    }

    // MARK: - 动作

    private func captureFullScreen() {
        state.fullScreenFrame = screen.frame
    }

    private func updateHover() {
        // 拖拽中/编辑锁定时不更新悬停
        guard !isDragging, !state.locked, state.fullScreenFrame == nil else { return }
        let mouse = NSEvent.mouseLocation
        let local = CGPoint(x: mouse.x - screen.frame.minX, y: mouse.y - screen.frame.minY)
        guard local.x >= 0, local.y >= 0,
              local.x <= screen.frame.width, local.y <= screen.frame.height
        else { return }
        state.hoveredWindow = controller.windowHit(at: mouse)
    }

    private func complete(rect: CGRect) async {
        let result = await controller.capture(rect: rect)
        completion(result)
    }
}

// MARK: - 反向遮罩（挖洞）

extension View {
    /// 在视图上挖出 content 形状的透明区
    func reverseMask<Mask: View>(@ViewBuilder _ content: () -> Mask) -> some View {
        self.mask {
            ZStack {
                Rectangle().fill(.white)
                content().blendMode(.destinationOut)
            }
            .compositingGroup()
        }
    }
}

// MARK: - 悬停跟踪（NSView 层，SwiftUI onHover 在全屏窗口不可靠）

private final class HoverTracker: NSView {
    let screen: NSScreen
    let state: SelectionState
    let controller: SelectionController
    var trackingArea: NSTrackingArea?

    init(screen: NSScreen, state: SelectionState, controller: SelectionController) {
        self.screen = screen
        self.state = state
        self.controller = controller
        super.init(frame: .zero)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let trackingArea {
            removeTrackingArea(trackingArea)
        }
        let area = NSTrackingArea(
            rect: bounds,
            options: [.mouseMoved, .activeAlways],
            owner: self,
            userInfo: nil
        )
        addTrackingArea(area)
        trackingArea = area
    }

    override func mouseMoved(with event: NSEvent) {
        let global = NSPoint(
            x: screen.frame.minX + event.locationInWindow.x,
            y: screen.frame.minY + event.locationInWindow.y
        )
        state.hoveredWindow = controller.windowHit(at: global)
    }
}

/// HoverTracker 的 SwiftUI 包装
private struct HoverTrackerRepresentable: NSViewRepresentable {
    let screen: NSScreen
    let state: SelectionState
    let controller: SelectionController

    func makeNSView(context: Context) -> HoverTracker {
        HoverTracker(screen: screen, state: state, controller: controller)
    }

    func updateNSView(_ nsView: HoverTracker, context: Context) {}
}
