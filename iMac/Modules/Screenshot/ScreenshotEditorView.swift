import AppKit
import SwiftUI

/// 截图编辑器：原选区位置的无边框窗口，图片 + 标注画布 + 即时工具条。
struct ScreenshotEditorView: View {
    let shot: SelectionController.CapturedShot
    /// 显示缩放状态（module 的 hosting 事件驱动：滚轮/触控板捏合）
    @ObservedObject var scaleModel: EditorScaleModel
    /// 画布初始显示 rect（SwiftUI 全局左上原点 = 原选区位置）
    let initialCanvas: CGRect
    /// 全屏窗口在 SwiftUI 全局坐标的原点（恒定；画布 position 换算）
    let windowSwiftOrigin: CGPoint
    /// 全屏窗口尺寸（= 所在屏 frame 尺寸；画布拖动 clamp 用）
    let windowSwiftSize: CGSize
    /// 全屏窗口 AppKit 原点（hosting 坐标判定换算）
    let windowAppKitOrigin: CGPoint
    let onDismiss: () -> Void
    /// 区域手柄调整/拖画布移动：module 从冻结帧重裁剪，
    /// 返回新 shot（失败 nil）。rect 为 SwiftUI 全局坐标（左上原点）
    var onRegionChange: ((CGRect) async -> SelectionController.CapturedShot?)?
    let onPin: (NSImage) -> Void

    /// 重裁剪后的 shot（截图区域调整；nil = 未调整过）
    @State private var regionShot: SelectionController.CapturedShot?
    /// 当前生效 shot（区域调整后以重裁剪结果为准）
    private var activeShot: SelectionController.CapturedShot {
        regionShot ?? shot
    }

    @ObservedObject private var viewModel = AnnotationViewModel()
    @State private var textInput: String?
    @State private var textInputPosition: CGPoint?
    @FocusState private var textFocused: Bool
    @State private var ocrRunning = false
    @State private var ocrResult: String?
    /// 效果瓦片缓存（马赛克/模糊）。引用类型：Canvas 渲染闭包内只改对象内部，
    /// 不触碰 SwiftUI state（渲染期写 @State 会触发 view-update 警告）。
    @State private var effectCache = EffectTileCache()
    /// 无工具拖动选中标注时的目标与上次位置（归一化）
    @State private var annotationDragID: UUID?
    @State private var annotationDragPoint: CGPoint?
    /// 工具栏按钮悬停的即时提示（不等系统 tooltip 的秒级延迟）
    @State private var hoverHint: String?
    /// 自定义粗细浮层（级联菜单「自定义…」打开）
    /// 工具设置内联面板（hover 三角即弹；系统级联菜单两种 API 实测
    /// hover 会话下 submenu 均不展开，改为自绘面板，交互完全可控）
    @State private var settingsTool: AnnotationViewModel.Tool?
    @State private var settingsChevronHover = false
    @State private var settingsPanelHover = false
    @State private var settingsDismissTask: Task<Void, Never>?
    /// 各工具三角在编辑器坐标系的位置（面板水平对齐到触发三角正上方）
    @State private var chevronFrames: [AnnotationViewModel.Tool: CGRect] = [:]
    private static let settingsPanelWidth: CGFloat = 320
    /// 无工具态 hover 到的标注（高亮提示可点选/可删除）
    @State private var hoverAnnotationID: UUID?
    /// resize 拖动中：开始时的 rect 快照（锚定对边/对角用）
    @State private var resizeOriginal: CGRect?
    /// 画布显示 rect（SwiftUI 全局左上原点；scale 已应用）。
    /// 自由布局：拖画布只改此 rect（工具栏锚定不动），重裁剪后更新
    @State private var canvasScreenRect: CGRect = .zero
    /// 拖画布（移动整个区域框）：起始 rect
    @State private var canvasPanStart: CGRect?
    /// 工具栏屏幕锚点（画布下方；拖画布期间不跟随，重裁剪后更新）
    @State private var toolbarAnchorPos: CGPoint = .zero
    /// 工具栏锚点 = 当前画布正下方（贴边 10pt；clamp 屏内——
    /// 整屏截图时画布底部+间距会超出屏幕，工具栏被推到屏外不可见）
    private var toolbarAnchorBelowCanvas: CGPoint {
        let screenMaxX = windowSwiftOrigin.x + windowSwiftSize.width
        let screenMaxY = windowSwiftOrigin.y + windowSwiftSize.height
        return CGPoint(
            x: min(max(canvasScreenRect.midX, windowSwiftOrigin.x + 200), screenMaxX - 200),
            y: min(canvasScreenRect.maxY + toolbarHeight / 2 + 10, screenMaxY - toolbarHeight / 2 - 6)
        )
    }
    /// didMove/旧布局残留 state 已废弃
    /// 截图区域手柄拖动：轴 + 原全局 rect + 预览框（画布局部）+ 新全局 rect
    @State private var regionH: AnnotationViewModel.ResizeAxisH?
    @State private var regionV: AnnotationViewModel.ResizeAxisV?
    @State private var regionDragOrigin: CGRect = .zero
    @State private var regionPreview: CGRect?
    @State private var regionNewRect: CGRect?
    /// 工具栏实际高度（hosting 的 AppKit 坐标（左下原点）判定画布区域用）
    @State private var toolbarHeight: CGFloat = 46
    /// 导出圆角设置（仅作用于导出；编辑期画布直角完整显示）
    @AppStorage("screenshot.cornerRadius") private var cornerRadius = 16.0
    /// 选区边框颜色（与遮罩阶段一致）
    @AppStorage("screenshot.selectionBorderColor") private var borderColorHex = "3478F6"
    private var selectionBorderColor: Color {
        Color(hex: borderColorHex) ?? .blue
    }
    /// Esc 兜底监听（onKeyPress 依赖焦点链，按钮/滑杆持焦时可能收不到）
    @State private var escMonitor: Any?
    /// 窗口移动监听（拖画布=移动整个区域框：松手重裁剪到新位置）
    @State private var windowMoveObserver: NSObjectProtocol?

    var body: some View {
        // 全屏透明窗口 + 自由布局：画布与工具栏独立定位
        // （拖画布=只移画布，工具栏原地不动）
        ZStack {
            editorCanvas
                .frame(width: canvasSize.width, height: canvasSize.height)
                .position(
                    x: canvasScreenRect.midX - windowSwiftOrigin.x,
                    y: canvasScreenRect.midY - windowSwiftOrigin.y
                )

            toolbar
                .position(
                    x: toolbarAnchorPos.x - windowSwiftOrigin.x,
                    y: toolbarAnchorPos.y - windowSwiftOrigin.y
                )
                .onGeometryChange(for: CGFloat.self) { proxy in
                    proxy.size.height
                } action: { height in
                    toolbarHeight = height
                }
        }
        .overlay(alignment: .bottomLeading) {
            // 工具设置内联面板（水平对齐触发三角的正上方，盖在画布底层上层）
            if let tool = settingsTool {
                toolSettingsPanel(for: tool)
                    .padding(.bottom, 46)
                    .padding(.leading, settingsPanelLeading)
                    .transition(.opacity.combined(with: .move(edge: .bottom)))
                    .zIndex(9)
            }
        }
        .coordinateSpace(name: "editor")
        .onPreferenceChange(ChevronFramePreference.self) { frames in
            chevronFrames = frames
        }
        .onAppear {
            if canvasScreenRect == .zero {
                canvasScreenRect = initialCanvas
            }
            if toolbarAnchorPos == .zero {
                canvasScreenRect = initialCanvas
                toolbarAnchorPos = toolbarAnchorBelowCanvas
            }
            // 键盘统一走 NSEvent monitor（SwiftUI onKeyPress 依赖焦点链，
            // 焦点在滑杆/按钮/输入框时收不到——空格曾因此失效）
            escMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
                guard let window = event.window,
                      window.contentView is NSHostingView<ScreenshotEditorView>
                else { return event }
                let cmd = event.modifierFlags.intersection([.command, .shift, .option, .control]) == .command
                switch event.keyCode {
                case 43 where cmd: // ⌘, 直达截图设置
                    ModuleSettingsShortcut.open(moduleID: "screenshot")
                    return nil
                case 1 where cmd: // ⌘S 保存
                    saveAction()
                    return nil
                case 35 where cmd: // ⌘P 贴图
                    pinAction()
                    return nil
                case 36 where cmd: // ⌘↩ 确认文字/复制
                    if textInput != nil {
                        commitTextInput()
                    } else {
                        copyAction()
                    }
                    return nil
                case 51 where textInput == nil: // ⌫ 删除选中标注
                    viewModel.deleteSelected()
                    return nil
                case 53: // VK.escape
                    // 鼠标悬停贴图时 Esc 只关贴图（global monitor 处理）
                    guard PinWindowManager.shared.hoveredPin() == nil else { return event }
                    handleEscape()
                    return nil
                default:
                    return event
                }
            }
        }
        .onDisappear {
            if let escMonitor {
                NSEvent.removeMonitor(escMonitor)
            }
            escMonitor = nil
            if let windowMoveObserver {
                NotificationCenter.default.removeObserver(windowMoveObserver)
            }
            windowMoveObserver = nil
        }
    }

    private func handleEscape() {
        if textInput != nil {
            // 输入中 Esc 仅取消本次输入
            textInput = nil
            textInputPosition = nil
        } else {
            // Esc 直接退出截图（不逐级回退）
            onDismiss()
        }
    }

    // MARK: - 画布（图片 + 标注）

    /// 画布尺寸 = 原选区尺寸 × 显示缩放（滚轮/捏合可调；大图初始自动缩小 fit）
    private var canvasSize: CGSize {
        CGSize(
            width: activeShot.rect.size.width * scaleModel.scale,
            height: activeShot.rect.size.height * scaleModel.scale
        )
    }

    private var editorCanvas: some View {
        GeometryReader { geometry in
            ZStack(alignment: .bottom) {
                Image(nsImage: activeShot.image)
                    .resizable()
                    .interpolation(.high) // 高质插值：完整还原原区域内容
                    .frame(width: geometry.size.width, height: geometry.size.height)
                    // 选区边框（设置色；不裁圆角——编辑期完整直角显示，
                    // 圆角仅作用于导出）
                    .overlay {
                        Rectangle()
                            .strokeBorder(selectionBorderColor, lineWidth: 1.5)
                    }

                annotationLayer(geometry: geometry)

                // 选中标注的浮动删除按钮 + 尺寸调整手柄
                if let selected = viewModel.selectedAnnotation {
                    deleteHandle(for: selected.rect, geometrySize: geometry.size)
                    if viewModel.isResizable(selected) {
                        resizeHandles(for: selected.rect, geometrySize: geometry.size)
                    }
                }

                // 截图区域调整手柄（永久存在，与标注编辑互不干扰；
                // 拖动=从冻结帧重裁剪；文字输入中隐藏）
                if textInput == nil {
                    canvasRegionHandles(geometrySize: geometry.size)
                }

                // 区域调整预览虚线框（拖动中，画布局部坐标，可越出画布）
                if let preview = regionPreview {
                    Rectangle()
                        .strokeBorder(Color.accentColor, style: StrokeStyle(lineWidth: 1.5, dash: [6, 4]))
                        .frame(width: max(preview.width, 1), height: max(preview.height, 1))
                        .position(x: preview.midX, y: preview.midY)
                        .allowsHitTesting(false)
                    Text("\(Int(preview.width / max(scaleModel.scale, 0.01))) × \(Int(preview.height / max(scaleModel.scale, 0.01)))")
                        .font(.caption2.monospacedDigit())
                        .foregroundStyle(.white)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2)
                        .background(Capsule().fill(.black.opacity(0.6)))
                        .position(x: preview.midX, y: preview.minY - 14)
                        .allowsHitTesting(false)
                }

                if let textInput, let position = textInputPosition {
                    textEntryField(text: textInput, position: position, geometrySize: geometry.size)
                }

                if ocrRunning || ocrResult != nil {
                    ocrOverlay
                }

                // 即时提示条：悬停按钮的说明 / 当前工具用法（不依赖系统 tooltip 的长延迟）
                Text(statusHint)
                    .font(.caption2)
                    .foregroundStyle(.white)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 3)
                    .background(Capsule().fill(.black.opacity(0.55)))
                    .padding(.bottom, 6)
                    .allowsHitTesting(false)
                    .animation(.easeInOut(duration: 0.12), value: statusHint)

                // 缩放比例读数（右上角常驻小标签）
                Text("\(Int((scaleModel.scale * 100).rounded()))%")
                    .font(.caption2.monospacedDigit())
                    .foregroundStyle(.white)
                    .padding(.horizontal, 7)
                    .padding(.vertical, 2)
                    .background(Capsule().fill(.black.opacity(0.45)))
                    .padding(8)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topTrailing)
                    .allowsHitTesting(false)
                    .animation(.easeInOut(duration: 0.15), value: scaleModel.scale)
                    .opacity(scaleModel.scale >= 0.999 && scaleModel.scale <= 1.001 ? 0 : 1)
            }
            .clipped()
            .contentShape(Rectangle())
            .onTapGesture(count: 2) { location in
                // 双击（文字工具且有输入中文字）：确认当前文字并在双击处
                // 继续输入（Snipaste 式；双击复制已去除避免冲突）
                if viewModel.currentTool == .text, textInput != nil {
                    commitTextInput()
                    openTextInput(at: normalize(location, in: geometry.size))
                }
            }
            .onChange(of: scaleModel.scale) { _, newScale in
                // 自由布局：缩放只改画布显示 rect 尺寸（左上角保持），
                // 工具栏跟随新画布底部
                canvasScreenRect = CGRect(
                    origin: canvasScreenRect.origin,
                    size: CGSize(
                        width: activeShot.rect.width * newScale,
                        height: activeShot.rect.height * newScale
                    )
                )
                toolbarAnchorPos = toolbarAnchorBelowCanvas
            }
            .gesture(
                DragGesture(minimumDistance: 1)
                    .onChanged { value in
                        guard textInput == nil else { return }
                        if viewModel.currentTool == nil {
                            // 无工具：命中标注 → 拖动标注；未命中空白 →
                            // 拖动整个区域框（只移画布，工具栏不动）
                            if annotationDragID == nil, canvasPanStart == nil {
                                let start = normalize(value.startLocation, in: geometry.size)
                                if viewModel.select(at: start) {
                                    if NSEvent.modifierFlags.contains(.option) {
                                        // ⌥ 拖动 = 拖出副本（原件留在原地）
                                        viewModel.duplicateSelected()
                                    }
                                    annotationDragID = viewModel.selectedID
                                    annotationDragPoint = start
                                } else if viewModel.selectedID != nil {
                                    viewModel.deselect()
                                } else {
                                    canvasPanStart = canvasScreenRect
                                }
                            }
                            if annotationDragID != nil, viewModel.selectedID == annotationDragID {
                                let current = normalize(value.location, in: geometry.size)
                                if let last = annotationDragPoint {
                                    viewModel.moveSelected(by: CGPoint(
                                        x: current.x - last.x,
                                        y: current.y - last.y
                                    ))
                                }
                                annotationDragPoint = current
                            }
                        } else {
                            let start = normalize(value.startLocation, in: geometry.size)
                            let current = normalize(value.location, in: geometry.size)
                            if viewModel.draftStart == nil {
                                viewModel.beginDraft(at: start)
                            }
                            viewModel.updateDraft(to: current)
                        }
                        // 拖画布：只移画布显示 rect（工具栏不动）；
                        // clamp 在屏幕内（拖出屏会导致重裁剪越界）
                        if let panStart = canvasPanStart {
                            let screenSwift = CGRect(
                                origin: windowSwiftOrigin,
                                size: windowSwiftSize
                            )
                            var moved = panStart.offsetBy(
                                dx: value.translation.width,
                                dy: value.translation.height
                            )
                            moved.origin.x = min(
                                max(moved.minX, screenSwift.minX),
                                max(screenSwift.maxX - moved.width, screenSwift.minX)
                            )
                            moved.origin.y = min(
                                max(moved.minY, screenSwift.minY),
                                max(screenSwift.maxY - moved.height, screenSwift.minY)
                            )
                            canvasScreenRect = moved
                        }
                    }
                    .onEnded { _ in
                        annotationDragID = nil
                        annotationDragPoint = nil
                        // 松手：画布新位置 → 冻结帧重裁剪（内容/标注跟随）
                        if let panStart = canvasPanStart {
                            canvasPanStart = nil
                            let moved = canvasScreenRect
                            guard abs(moved.minX - panStart.minX) + abs(moved.minY - panStart.minY) > 1
                            else { return }
                            let oldRect = activeShot.rect
                            Task { @MainActor in
                                if let newShot = await onRegionChange?(moved) {
                                    viewModel.migrateAnnotations(from: oldRect, to: newShot.rect)
                                    regionShot = newShot
                                    effectCache.removeAll()
                                    // 工具栏移动到新画布下方（画布已在拖动位置）
                                    toolbarAnchorPos = toolbarAnchorBelowCanvas
                                }
                            }
                            return
                        }
                        guard viewModel.currentTool != nil else { return }
                        if viewModel.currentTool == .text {
                            openTextInput(at: viewModel.draftStart)
                        } else {
                            _ = viewModel.endDraft()
                        }
                    }
            )
            .onTapGesture { location in
                let normalized = normalize(location, in: geometry.size)
                if viewModel.currentTool == .text {
                    if textInput != nil {
                        // 单击（有输入中文字）= 仅确认（双击才"确认并下一个"）
                        commitTextInput()
                    } else {
                        // 首次放置文字 = 单击开输入框
                        openTextInput(at: normalized)
                    }
                } else if viewModel.currentTool == .number {
                    // 序号工具：点一下放置一个自动递增数字
                    viewModel.addNumber(at: normalized, canvasSize: geometry.size)
                } else if viewModel.currentTool == nil {
                    // 无工具：点选标注（空白处取消选中）
                    viewModel.select(at: normalized)
                }
            }
            .onContinuousHover { phase in
                // 无工具态：hover 标注高亮提示可点选（其余状态清除）
                guard viewModel.currentTool == nil, textInput == nil else {
                    if hoverAnnotationID != nil { hoverAnnotationID = nil }
                    return
                }
                switch phase {
                case .active(let location):
                    hoverAnnotationID = viewModel.hoverTest(at: normalize(location, in: geometry.size))
                case .ended:
                    hoverAnnotationID = nil
                @unknown default:
                    break
                }
            }
        }
        .frame(width: canvasSize.width, height: canvasSize.height)
    }

    /// 选中标注的浮动删除按钮（选中框右上角，clamp 在画布内）
    private func deleteHandle(for rect: CGRect, geometrySize: CGSize) -> some View {
        Button {
            viewModel.deleteSelected()
        } label: {
            Image(systemName: "xmark")
                .font(.system(size: 9, weight: .bold))
                .foregroundStyle(.white)
                .frame(width: 18, height: 18)
                .background(Circle().fill(.red.opacity(0.9)))
                .overlay {
                    Circle().strokeBorder(.white.opacity(0.6), lineWidth: 0.5)
                }
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .help("删除此标注（⌫）")
        .position(
            x: min(max(rect.maxX * geometrySize.width + 2, 12), geometrySize.width - 4),
            y: min(max(rect.minY * geometrySize.height - 12, 12), geometrySize.height - 4)
        )
        .zIndex(6)
    }

    // MARK: - 截图区域调整（画布边缘手柄，永久存在）

    /// 截图区域手柄：画布四角 + 四边中点（蓝实心圆点，区别于标注手柄）
    private func canvasRegionHandles(geometrySize: CGSize) -> some View {
        let w = geometrySize.width, h = geometrySize.height
        let points: [(x: CGFloat, y: CGFloat, h: AnnotationViewModel.ResizeAxisH?, v: AnnotationViewModel.ResizeAxisV?)] = [
            (0, 0, .leading, .top), (w / 2, 0, nil, .top), (w, 0, .trailing, .top),
            (0, h / 2, .leading, nil), (w, h / 2, .trailing, nil),
            (0, h, .leading, .bottom), (w / 2, h, nil, .bottom), (w, h, .trailing, .bottom),
        ]
        return ZStack {
            ForEach(0..<8, id: \.self) { i in
                let p = points[i]
                Circle()
                    .fill(Color.accentColor)
                    .frame(width: 10, height: 10)
                    .overlay {
                        Circle().strokeBorder(.white, lineWidth: 1.5)
                    }
                    .padding(5)
                    .contentShape(Circle())
                    .position(x: p.x, y: p.y)
                    .gesture(regionDragGesture(h: p.h, v: p.v))
            }
        }
        .zIndex(8)
    }

    /// 拖动区域手柄：预览新边界，松手从冻结帧重裁剪并迁移标注。
    /// 全程 SwiftUI 全局坐标（屏幕左上原点，y 向下）
    private func regionDragGesture(
        h: AnnotationViewModel.ResizeAxisH?,
        v: AnnotationViewModel.ResizeAxisV?
    ) -> some Gesture {
        DragGesture(minimumDistance: 2)
            .onChanged { value in
                if regionH == nil && regionV == nil {
                    regionH = h
                    regionV = v
                    regionDragOrigin = canvasScreenRect
                }
                let dx = value.translation.width
                let dy = value.translation.height
                var rect = regionDragOrigin
                let minSide: CGFloat = 16
                if h == .leading {
                    let nx = min(regionDragOrigin.minX + dx, regionDragOrigin.maxX - minSide)
                    rect.origin.x = nx
                    rect.size.width = regionDragOrigin.maxX - nx
                }
                if h == .trailing {
                    rect.size.width = max(minSide, regionDragOrigin.maxX + dx - regionDragOrigin.minX)
                }
                if v == .top {
                    let ny = min(regionDragOrigin.minY + dy, regionDragOrigin.maxY - minSide)
                    rect.origin.y = ny
                    rect.size.height = regionDragOrigin.maxY - ny
                }
                if v == .bottom {
                    rect.size.height = max(minSide, regionDragOrigin.maxY + dy - regionDragOrigin.minY)
                }
                regionNewRect = rect
                regionPreview = CGRect(
                    x: rect.minX - canvasScreenRect.minX,
                    y: rect.minY - canvasScreenRect.minY,
                    width: rect.width,
                    height: rect.height
                )
            }
            .onEnded { _ in
                let dispRect = regionNewRect
                let origin = canvasScreenRect
                regionH = nil
                regionV = nil
                regionPreview = nil
                regionNewRect = nil
                guard let dispRect, dispRect.width > 8, dispRect.height > 8 else { return }
                // 显示 rect（含 scale）→ 真实截图区域：以画布左上为基准换算
                let scale = max(scaleModel.scale, 0.01)
                let realRect = CGRect(
                    x: origin.minX + (dispRect.minX - origin.minX) / scale,
                    y: origin.minY + (dispRect.minY - origin.minY) / scale,
                    width: dispRect.width / scale,
                    height: dispRect.height / scale
                )
                let oldRect = activeShot.rect
                guard abs(realRect.width - oldRect.width) > 1 || abs(realRect.height - oldRect.height) > 1
                    || abs(realRect.minX - oldRect.minX) > 1 || abs(realRect.minY - oldRect.minY) > 1
                else { return }
                Task { @MainActor in
                    if let newShot = await onRegionChange?(realRect) {
                        viewModel.migrateAnnotations(from: oldRect, to: newShot.rect)
                        regionShot = newShot
                        effectCache.removeAll()
                        // 画布落到手柄松手位置（显示 rect），工具栏跟随
                        canvasScreenRect = dispRect
                        toolbarAnchorPos = toolbarAnchorBelowCanvas
                    }
                }
            }
    }

    /// 选中标注的尺寸手柄：4 角 + 4 边中点（⇧ 拖角等比）
    private func resizeHandles(for rect: CGRect, geometrySize: CGSize) -> some View {
        ZStack {
            resizeHandle(
                at: CGPoint(x: rect.minX * geometrySize.width, y: rect.minY * geometrySize.height),
                horizontal: .leading, vertical: .top, geometrySize: geometrySize
            )
            resizeHandle(
                at: CGPoint(x: rect.maxX * geometrySize.width, y: rect.minY * geometrySize.height),
                horizontal: .trailing, vertical: .top, geometrySize: geometrySize
            )
            resizeHandle(
                at: CGPoint(x: rect.minX * geometrySize.width, y: rect.maxY * geometrySize.height),
                horizontal: .leading, vertical: .bottom, geometrySize: geometrySize
            )
            resizeHandle(
                at: CGPoint(x: rect.maxX * geometrySize.width, y: rect.maxY * geometrySize.height),
                horizontal: .trailing, vertical: .bottom, geometrySize: geometrySize
            )
            resizeHandle(
                at: CGPoint(x: rect.midX * geometrySize.width, y: rect.minY * geometrySize.height),
                horizontal: .none, vertical: .top, geometrySize: geometrySize
            )
            resizeHandle(
                at: CGPoint(x: rect.midX * geometrySize.width, y: rect.maxY * geometrySize.height),
                horizontal: .none, vertical: .bottom, geometrySize: geometrySize
            )
            resizeHandle(
                at: CGPoint(x: rect.minX * geometrySize.width, y: rect.midY * geometrySize.height),
                horizontal: .leading, vertical: .none, geometrySize: geometrySize
            )
            resizeHandle(
                at: CGPoint(x: rect.maxX * geometrySize.width, y: rect.midY * geometrySize.height),
                horizontal: .trailing, vertical: .none, geometrySize: geometrySize
            )
        }
        .zIndex(7)
    }

    /// 单个尺寸手柄（白底蓝边小方块，热区外扩）
    private func resizeHandle(
        at point: CGPoint,
        horizontal: AnnotationViewModel.ResizeAxisH,
        vertical: AnnotationViewModel.ResizeAxisV,
        geometrySize: CGSize
    ) -> some View {
        RoundedRectangle(cornerRadius: 2)
            .fill(Color.white)
            .frame(width: 9, height: 9)
            .overlay {
                RoundedRectangle(cornerRadius: 2)
                    .strokeBorder(Color.accentColor, lineWidth: 1.5)
            }
            .padding(4) // 热区外扩
            .contentShape(Rectangle())
            .position(point)
            .gesture(
                DragGesture(minimumDistance: 1)
                    .onChanged { value in
                        // 首次回调快照原 rect（锚 = original 的对边/对角）
                        if resizeOriginal == nil, let selected = viewModel.selectedAnnotation {
                            resizeOriginal = selected.rect
                        }
                        guard let original = resizeOriginal else { return }
                        viewModel.resizeSelected(
                            to: normalize(value.location, in: geometrySize),
                            from: original,
                            horizontal: horizontal,
                            vertical: vertical
                        )
                    }
                    .onEnded { _ in
                        resizeOriginal = nil
                    }
            )
    }

    /// 开启文字输入（归一化位置）
    private func openTextInput(at point: CGPoint?) {
        guard let point else { return }
        textInputPosition = point
        textInput = ""
        DispatchQueue.main.async { textFocused = true }
    }

    /// 确认当前文字输入（⌘Enter / 点击别处时调用）
    private func commitTextInput() {
        defer {
            textInput = nil
            textInputPosition = nil
        }
        guard let text = textInput, !text.isEmpty, let position = textInputPosition else { return }
        viewModel.addText(text, at: position, canvasSize: canvasSize)
    }

    /// 滚轮/捏合缩放命中判定：仅画布区域生效（工具栏区域还给系统处理滚动）。
    /// point 为窗口内容坐标（AppKit 左下原点）：画布位于工具栏上方
    func isZoomPoint(_ point: CGPoint) -> Bool {
        // 全屏窗口：内容坐标（AppKit 左下）→ SwiftUI 全局 → 画布 rect 判定
        let mainMaxY = NSScreen.screens.first?.frame.maxY ?? 0
        let global = CGPoint(
            x: windowAppKitOrigin.x + point.x,
            y: mainMaxY - (windowAppKitOrigin.y + point.y)
        )
        return canvasScreenRect.insetBy(dx: -2, dy: -2).contains(global)
    }

    /// 提示条文案：悬停中的按钮优先，否则显示当前工具用法
    private var statusHint: String {
        if let hoverHint { return hoverHint }
        if textInput != nil {
            return "Enter 换行 · ⌘Enter 或点击空白确认 · Esc 取消"
        }
        if viewModel.selectedAnnotation != nil {
            return "已选中 · 拖动移动（⇧锁轴/⌥复制）· 手柄调大小（⇧等比）· ⌫ 删除 · 点空白取消"
        }
        if let tool = viewModel.currentTool {
            return "\(tool.hint) · 再次点击工具取消"
        }
        return "⌘滚轮缩放 · 拖动空白移动 · 点选标注可编辑 · ⌘↩ 复制 · Esc 退出"
    }

    // MARK: - 工具设置级联菜单（选中工具/标注时出现在工具栏）

    /// 级联菜单的上下文类型：选中标注的类型优先，否则当前工具
    private var propertyContextTool: AnnotationViewModel.Tool? {
        if let selected = viewModel.selectedAnnotation {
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
            }
        }
        return viewModel.currentTool
    }

    /// 常用颜色（级联菜单用，带名字）
    private static let colorOptions: [(name: String, color: NSColor)] = [
        ("红色", .systemRed), ("橙色", .systemOrange), ("黄色", .systemYellow),
        ("绿色", .systemGreen), ("蓝色", .systemBlue), ("紫色", .systemPurple),
        ("黑色", .black), ("白色", .white),
    ]

    /// 粗细档位
    private static let weightOptions: [CGFloat] = [2, 4, 7, 11]

    /// 面板左缘 x：触发三角中心 - 面板半宽，clamp 在编辑器可视范围内
    private var settingsPanelLeading: CGFloat {
        guard let tool = settingsTool, let frame = chevronFrames[tool] else { return 6 }
        let editorWidth = max(canvasSize.width, Self.settingsPanelWidth + 12)
        let x = frame.midX - Self.settingsPanelWidth / 2
        return min(max(x, 6), editorWidth - Self.settingsPanelWidth - 6)
    }

    /// 挂在工具按钮右侧的设置入口：小圆角箭头，hover 直接弹出内联设置面板；
    /// 上报自身在编辑器坐标系的位置（面板水平对齐到三角正上方）
    private func toolStyleChevron(for tool: AnnotationViewModel.Tool) -> some View {
        Image(systemName: "chevron.right")
            .font(.system(size: 9, weight: .semibold))
            .foregroundStyle(settingsTool != nil ? Color.accentColor : Color.primary.opacity(0.45))
            .frame(width: 14, height: 26)
            .contentShape(Rectangle())
            .onHover { hovering in
                settingsChevronHover = hovering
                if hovering {
                    settingsTool = tool
                    settingsDismissTask?.cancel()
                    hoverHint = styleTargetHint("工具设置 · 颜色/线型/粗细/填充")
                } else {
                    scheduleSettingsDismiss()
                    hoverHint = nil
                }
            }
            .help("工具设置（颜色 · 线型 · 粗细 · 填充）")
            .background(
                GeometryReader { geo in
                    Color.clear.preference(
                        key: ChevronFramePreference.self,
                        value: [tool: geo.frame(in: .named("editor"))]
                    )
                }
            )
    }

    // MARK: - 工具设置内联面板

    /// 三角与面板之间的移动间隙去抖关闭
    private func scheduleSettingsDismiss() {
        settingsDismissTask?.cancel()
        settingsDismissTask = Task { @MainActor in
            try? await Task.sleep(nanoseconds: 180_000_000)
            guard !Task.isCancelled else { return }
            if settingsTool != nil && !settingsChevronHover && !settingsPanelHover {
                withAnimation(.easeOut(duration: 0.12)) { settingsTool = nil }
            }
        }
    }

    private func toolSettingsPanel(for tool: AnnotationViewModel.Tool) -> some View {
        VStack(alignment: .leading, spacing: 9) {
            settingsColorRow(for: tool)
            settingsLineStyleRow(for: tool)
            settingsWeightRow(for: tool)
            settingsNextNumberRow(for: tool)
            settingsCustomRow
            settingsFillRow(for: tool)
        }
        .frame(width: Self.settingsPanelWidth, alignment: .leading)
        .padding(EdgeInsets(top: 10, leading: 12, bottom: 10, trailing: 12))
        .background(.ultraThickMaterial, in: RoundedRectangle(cornerRadius: 12))
        .overlay {
            RoundedRectangle(cornerRadius: 12).strokeBorder(DS.hairline)
        }
        .shadow(color: DS.floatShadow.color, radius: 10, y: 4)
        .onHover { hovering in
            settingsPanelHover = hovering
            if hovering {
                settingsDismissTask?.cancel()
            } else {
                scheduleSettingsDismiss()
            }
        }
    }

    /// 颜色行（马赛克/模糊无颜色属性，只有强度）
    @ViewBuilder
    private func settingsColorRow(for tool: AnnotationViewModel.Tool) -> some View {
        if tool != .mosaic && tool != .blur {
            panelRow("颜色") {
                HStack(spacing: 3) {
                    ForEach(Self.colorOptions, id: \.name) { option in
                        panelSwatch(option.color, name: option.name, selected: isColorSelected(option.color)) {
                            viewModel.applyColor(option.color)
                        }
                    }
                }
            }
        }
    }

    /// 线型行（形状类，真实绘制的示例线）
    @ViewBuilder
    private func settingsLineStyleRow(for tool: AnnotationViewModel.Tool) -> some View {
        if [.rectangle, .ellipse, .arrow, .line, .pen].contains(tool) {
            panelRow("线型") {
                HStack(spacing: 3) {
                    ForEach(LineStyle.allCases, id: \.rawValue) { style in
                        lineStyleSample(style, selected: viewModel.effectiveLineStyle == style) {
                            viewModel.applyLineStyle(style)
                        }
                    }
                }
            }
        }
    }

    /// 粗细/字号/强度档位行
    private func settingsWeightRow(for tool: AnnotationViewModel.Tool) -> some View {
        let label = tool == .text ? "字号" : (tool == .mosaic || tool == .blur) ? "强度" : "粗细"
        return panelRow(label) {
            ForEach(Self.weightOptions, id: \.self) { weight in
                weightSample(weight, selected: abs(viewModel.effectiveLineWidth - weight) < 0.5) {
                    viewModel.applyLineWidth(weight)
                }
            }
        }
    }

    /// 序号工具：下一个数字（自动递增，可手动改/直接输入）
    @ViewBuilder
    private func settingsNextNumberRow(for tool: AnnotationViewModel.Tool) -> some View {
        if tool == .number {
            panelRow("下一个") {
                TextField(
                    "",
                    value: Binding<Int>(
                        get: { max(1, viewModel.nextNumber) },
                        set: { viewModel.nextNumber = max(1, $0) }
                    ),
                    format: .number
                )
                .textFieldStyle(.roundedBorder)
                .multilineTextAlignment(.center)
                .font(.system(size: 12, design: .monospaced))
                .frame(width: 54)
                Stepper(
                    "",
                    value: Binding(
                        get: { max(1, viewModel.nextNumber) },
                        set: { viewModel.nextNumber = max(1, $0) }
                    )
                )
                .frame(width: 56)
                .help("下一个序号；放置后自动 +1，撤销/删除自动回退")
            }
        }
    }

    /// 自定义滑杆行（拖动实时生效；示例线颜色/粗细实时跟随）
    private var settingsCustomRow: some View {
        panelRow("自定义") {
            ZStack {
                Capsule()
                    .fill(Color.primary.opacity(0.1))
                    .frame(width: 44, height: 22)
                Capsule()
                    .fill(Color(nsColor: viewModel.effectiveColor))
                    .frame(width: 44, height: min(viewModel.effectiveLineWidth, 20))
            }
            .frame(width: 44, height: 22)
            Slider(
                value: Binding(
                    get: { viewModel.effectiveLineWidth },
                    set: { viewModel.applyLineWidth($0) }
                ),
                in: 2...24,
                step: 1
            )
            .frame(width: 130)
            Text("\(Int(viewModel.effectiveLineWidth))")
                .font(.system(size: 11, design: .monospaced))
                .foregroundStyle(.secondary)
                .frame(width: 26, alignment: .trailing)
        }
    }

    /// 填充行（矩形/椭圆）或 色块底+描边（文字）
    @ViewBuilder
    private func settingsFillRow(for tool: AnnotationViewModel.Tool) -> some View {
        if tool == .rectangle || tool == .ellipse {
            panelRow("填充") {
                HStack(spacing: 3) {
                    noFillSample(selected: viewModel.effectiveFillColor == nil) {
                        viewModel.applyFillColor(nil)
                    }
                    ForEach(Self.colorOptions, id: \.name) { option in
                        panelSwatch(option.color, name: option.name, selected: viewModel.effectiveFillColor == option.color) {
                            viewModel.applyFillColor(option.color)
                        }
                    }
                }
            }
        } else if tool == .text {
            panelRow("色块底") {
                HStack(spacing: 3) {
                    noFillSample(selected: viewModel.effectiveFillColor == nil) {
                        viewModel.applyFillColor(nil)
                    }
                    ForEach(Self.colorOptions, id: \.name) { option in
                        panelSwatch(option.color, name: option.name, selected: viewModel.effectiveFillColor == option.color) {
                            viewModel.applyFillColor(option.color)
                        }
                    }
                }
                Button {
                    viewModel.toggleTextStroke()
                } label: {
                    Image(systemName: viewModel.effectiveTextStroke ? "checkmark.square.fill" : "square")
                        .font(.system(size: 13))
                        .foregroundStyle(viewModel.effectiveTextStroke ? Color.accentColor : Color.secondary)
                        .frame(width: 20, height: 20)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help("文字描边开关")
            }
        }
    }

    /// 面板行：左侧固定宽度标题 + 内容横排
    private func panelRow<Content: View>(_ title: String, @ViewBuilder content: () -> Content) -> some View {
        HStack(spacing: 10) {
            Text(title)
                .font(.system(size: 11))
                .foregroundStyle(.secondary)
                .frame(width: 34, alignment: .leading)
            content()
        }
    }

    /// 颜色色块（选中带外圈高亮；外扩 4pt 热区整块可点）
    private func panelSwatch(_ color: NSColor, name: String, selected: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            RoundedRectangle(cornerRadius: 4)
                .fill(Color(nsColor: color))
                .frame(width: 16, height: 16)
                .overlay {
                    if selected {
                        RoundedRectangle(cornerRadius: 4)
                            .strokeBorder(Color.accentColor, lineWidth: 2)
                            .padding(-3)
                    } else {
                        RoundedRectangle(cornerRadius: 4)
                            .strokeBorder(Color.primary.opacity(0.22), lineWidth: 0.5)
                    }
                }
                .padding(3)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(name)
    }

    /// 线型示例（Canvas 真实绘制点/划线；外扩热区整块可点）
    private func lineStyleSample(_ style: LineStyle, selected: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Canvas { context, size in
                var path = Path()
                path.move(to: CGPoint(x: 4, y: size.height / 2))
                path.addLine(to: CGPoint(x: size.width - 4, y: size.height / 2))
                let width: CGFloat = style == .solid ? 2.5 : 2
                context.stroke(
                    path,
                    with: .color(.primary),
                    style: StrokeStyle(lineWidth: width, lineCap: .round, dash: style.dash(for: width))
                )
            }
            .frame(width: 40, height: 16)
            .padding(EdgeInsets(top: 6, leading: 2, bottom: 6, trailing: 2))
            .contentShape(Rectangle())
            .background {
                if selected { Capsule().fill(Color.accentColor.opacity(0.16)) }
            }
            .overlay {
                if selected { Capsule().strokeBorder(Color.accentColor, lineWidth: 1) }
            }
        }
        .buttonStyle(.plain)
        .help(style.label)
    }

    /// 粗细示例条（高度随档位变化，下方标注数值；整块热区可点，
    /// 不必精确点到示例条或数字）
    private func weightSample(_ weight: CGFloat, selected: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            VStack(spacing: 3) {
                RoundedRectangle(cornerRadius: min(weight, 13) / 2)
                    .fill(Color.primary.opacity(0.8))
                    .frame(width: 22, height: min(weight, 13))
                Text("\(Int(weight))")
                    .font(.system(size: 9, design: .monospaced))
                    .foregroundStyle(.secondary)
            }
            .frame(width: 34, height: 32)
            .contentShape(Rectangle())
            .background {
                if selected { Capsule().fill(Color.accentColor.opacity(0.16)) }
            }
            .overlay {
                if selected { Capsule().strokeBorder(Color.accentColor, lineWidth: 1) }
            }
        }
        .buttonStyle(.plain)
        .help("粗细 \(Int(weight))")
    }

    /// 无填充按钮（外扩热区）
    private func noFillSample(selected: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: "slash.circle")
                .font(.system(size: 12))
                .foregroundStyle(selected ? Color.accentColor : Color.secondary)
                .frame(width: 16, height: 16)
                .padding(3)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help("无填充")
    }

    @ViewBuilder
    private func annotationLayer(geometry: GeometryProxy) -> some View {
        Canvas { context, size in
            for annotation in viewModel.annotations + (viewModel.draftAnnotation.map { [$0] } ?? []) {
                draw(annotation, in: &context, canvasSize: size)
            }
            // 选中标注的虚线包围框（提示属性修改/拖动/删除目标）
            if let selected = viewModel.selectedAnnotation {
                let rect = CGRect(
                    x: selected.rect.minX * size.width - 3,
                    y: selected.rect.minY * size.height - 3,
                    width: selected.rect.width * size.width + 6,
                    height: selected.rect.height * size.height + 6
                )
                context.stroke(
                    Path(rect),
                    with: .color(.accentColor),
                    style: StrokeStyle(lineWidth: 1.5, dash: [5, 3])
                )
            }
            // hover 标注的浅色提示框（无工具态，未选中的）
            if let hoverID = hoverAnnotationID,
               hoverID != viewModel.selectedID,
               let hovered = viewModel.annotations.first(where: { $0.id == hoverID }) {
                let rect = CGRect(
                    x: hovered.rect.minX * size.width - 2,
                    y: hovered.rect.minY * size.height - 2,
                    width: hovered.rect.width * size.width + 4,
                    height: hovered.rect.height * size.height + 4
                )
                context.stroke(
                    Path(rect),
                    with: .color(.white.opacity(0.9)),
                    style: StrokeStyle(lineWidth: 1.2, dash: [4, 3])
                )
            }
        }
        .allowsHitTesting(false)
    }

    private func draw(_ annotation: Annotation, in context: inout GraphicsContext, canvasSize: CGSize) {
        let rect = CGRect(
            x: annotation.rect.origin.x * canvasSize.width,
            y: annotation.rect.origin.y * canvasSize.height,
            width: annotation.rect.width * canvasSize.width,
            height: annotation.rect.height * canvasSize.height
        )
        let color = Color(nsColor: annotation.color)
        let fillColor = annotation.fillColor.map { Color(nsColor: $0) }
        let lineWidth = max(1.5, annotation.lineWidth * (canvasSize.width / activeShot.image.size.width))
        let dash = annotation.lineStyle.dash(for: lineWidth)

        switch annotation.kind {
        case .rectangle:
            if let fillColor {
                context.fill(Path(rect), with: .color(fillColor.opacity(0.35)))
            }
            let path = Path(rect.insetBy(dx: lineWidth / 2, dy: lineWidth / 2))
            context.stroke(path, with: .color(color), style: StrokeStyle(lineWidth: lineWidth, lineCap: .round, dash: dash))

        case .ellipse:
            if let fillColor {
                context.fill(Path(ellipseIn: rect), with: .color(fillColor.opacity(0.35)))
            }
            let path = Path(ellipseIn: rect.insetBy(dx: lineWidth / 2, dy: lineWidth / 2))
            context.stroke(path, with: .color(color), style: StrokeStyle(lineWidth: lineWidth, lineCap: .round, dash: dash))

        case .arrow:
            var path = Path()
            path.move(to: CGPoint(x: rect.minX, y: rect.minY))
            path.addLine(to: CGPoint(x: rect.maxX, y: rect.maxY))
            context.stroke(path, with: .color(color), style: StrokeStyle(lineWidth: lineWidth, lineCap: .round, dash: dash))
            drawPreviewArrowHead(&context, head: CGPoint(x: rect.maxX, y: rect.maxY),
                                 tail: CGPoint(x: rect.minX, y: rect.minY), color: color, width: lineWidth)

        case .line:
            var path = Path()
            path.move(to: CGPoint(x: rect.minX, y: rect.minY))
            path.addLine(to: CGPoint(x: rect.maxX, y: rect.maxY))
            context.stroke(path, with: .color(color), style: StrokeStyle(lineWidth: lineWidth, lineCap: .round, dash: dash))

        case .pen(let points):
            var path = Path()
            guard let first = points.first else { break }
            path.move(to: denormalize(first, canvasSize))
            for point in points.dropFirst() {
                path.addLine(to: denormalize(point, canvasSize))
            }
            context.stroke(path, with: .color(color), style: StrokeStyle(lineWidth: lineWidth, lineCap: .round, lineJoin: .round, dash: dash))

        case .text(let text):
            // 字号 = lineWidth×5（导出同公式）；fillColor = 色块+白字，否则纯色字；
            // stroked = 8 向偏移描边（近似 NSAttributedString 外描边）
            let fontSize = max(11, annotation.lineWidth * 5 * (canvasSize.width / activeShot.image.size.width))
            let pad: CGFloat = 7
            if let fillColor {
                let box = Path(roundedRect: rect, cornerRadius: 5)
                context.fill(box, with: .color(fillColor.opacity(0.92)))
            }
            let textColor: Color = fillColor != nil ? .white : color
            let resolved = context.resolve(
                Text(text)
                    .font(.system(size: fontSize, weight: .bold))
                    .foregroundColor(textColor)
            )
            // 宽裕 proposal：仅在文字自身含 \n 处换行（多行）
            let textSize = resolved.measure(in: CGSize(width: 10_000, height: 10_000))
            let center = CGPoint(x: rect.minX + pad + textSize.width / 2, y: rect.minY + pad + textSize.height / 2)
            if annotation.stroked {
                let strokeColor: Color = fillColor != nil ? .black : .white
                let strokeText = context.resolve(
                    Text(text)
                        .font(.system(size: fontSize, weight: .bold))
                        .foregroundColor(strokeColor)
                )
                for (dx, dy) in [(-1.0, 0.0), (1.0, 0.0), (0.0, -1.0), (0.0, 1.0), (-1.0, -1.0), (1.0, -1.0), (-1.0, 1.0), (1.0, 1.0)] {
                    context.draw(
                        strokeText,
                        at: CGPoint(x: center.x + dx * 1.2, y: center.y + dy * 1.2)
                    )
                }
            }
            context.draw(resolved, at: center)

        case .mosaic, .blur:
            if let tile = effectTile(for: annotation) {
                context.draw(Image(nsImage: tile), in: rect)
            } else {
                context.fill(Path(rect), with: .color(.gray.opacity(0.5)))
            }

        case .number(let number):
            let diameter = max(22, lineWidth * 7)
            // 锚点 = rect 中心（addNumber 放的框以点击点为中心）
            let center = CGPoint(x: rect.midX, y: rect.midY)
            let circle = CGRect(
                x: center.x - diameter / 2,
                y: center.y - diameter / 2,
                width: diameter,
                height: diameter
            )
            context.fill(Path(ellipseIn: circle), with: .color(color))
            context.draw(
                Text("\(number)")
                    .font(.system(size: diameter * 0.5, weight: .bold))
                    .foregroundColor(.white),
                at: CGPoint(x: circle.midX, y: circle.midY)
            )
        }
    }

    private func drawPreviewArrowHead(
        _ context: inout GraphicsContext,
        head: CGPoint,
        tail: CGPoint,
        color: Color,
        width: CGFloat
    ) {
        let angle = atan2(head.y - tail.y, head.x - tail.x)
        let length = max(8, width * 3.5)
        var path = Path()
        path.move(to: head)
        path.addLine(to: CGPoint(x: head.x - length * cos(angle - .pi / 6), y: head.y - length * sin(angle - .pi / 6)))
        path.addLine(to: CGPoint(x: head.x - length * cos(angle + .pi / 6), y: head.y - length * sin(angle + .pi / 6)))
        path.closeSubpath()
        context.fill(path, with: .color(color))
    }

    /// 马赛克/模糊瓦片：裁剪原图区域 → 与导出同一套 ImageEffects，所见即所得
    /// 强度 = lineWidth（面板可调），缓存键含强度
    private func effectTile(for annotation: Annotation) -> NSImage? {
        let key = "\(annotation.id.uuidString)|\(annotation.rect)|\(annotation.lineWidth)"
        if let cached = effectCache.image(key: key) {
            return cached
        }
        guard let cgImage = activeShot.image.cgImage(forProposedRect: nil, context: nil, hints: nil) else { return nil }
        let pixelWidth = CGFloat(cgImage.width)
        let pixelHeight = CGFloat(cgImage.height)
        let cropRect = CGRect(
            x: annotation.rect.minX * pixelWidth,
            y: (1 - annotation.rect.maxY) * pixelHeight,
            width: max(1, annotation.rect.width * pixelWidth),
            height: max(1, annotation.rect.height * pixelHeight)
        )
        guard let cropped = cgImage.cropping(to: cropRect.integral) else { return nil }
        let processed = annotation.kind == .mosaic
            ? ImageEffects.pixelated(cropped, factor: max(3, annotation.lineWidth))
            : ImageEffects.blurred(cropped, radius: max(3, annotation.lineWidth))
        guard let processed else { return nil }
        let tile = NSImage(cgImage: processed, size: cropRect.size)
        effectCache.store(image: tile, key: key)
        return tile
    }

    // MARK: - 工具条（截图下方，纯图标 + 悬停提示，整体靠右；样式走上拉面板）

    private var toolbar: some View {
        HStack(spacing: DS.Space.s2) {
                // 标注工具组（首位"选择模式"= 无工具态：点选/拖动/删除标注；
                // 再次点击已选中工具取消；选中工具/对应类型标注时，
                // 按钮右侧出现 ▸ 级联设置入口）
                toolGroup {
                    selectModeButton
                    ForEach(AnnotationViewModel.Tool.allCases, id: \.rawValue) { tool in
                        HStack(spacing: 0) {
                            toolButton(tool)
                            if propertyContextTool == tool, tool != .mosaic, tool != .blur {
                                toolStyleChevron(for: tool)
                            }
                        }
                    }
                }

                groupDivider

                // 撤销重做 + 清空标注组
                toolGroup {
                    toolbarIcon("arrow.uturn.backward", help: "撤销") { viewModel.undo() }
                        .foregroundStyle(viewModel.canUndo ? .primary : .tertiary)
                    toolbarIcon("arrow.uturn.forward", help: "重做") { viewModel.redo() }
                        .foregroundStyle(viewModel.canRedo ? .primary : .tertiary)
                    toolbarIcon("trash", help: "清除全部标注") { viewModel.clearAnnotations() }
                        .foregroundStyle(viewModel.annotations.isEmpty ? Color.primary.opacity(0.25) : Color.red.opacity(0.8))
                }

            groupDivider

            // 动作组（图标 + 文字，直读不猜）
            toolGroup {
                toolbarLabeledIcon("doc.on.doc", "复制", help: "复制到剪贴板 (⌘↩)", tint: .accentColor) {
                    copyAction()
                }
                toolbarLabeledIcon("square.and.arrow.down", "保存", help: "保存为 PNG (⌘S)") {
                    saveAction()
                }
                toolbarLabeledIcon("pin", "贴图", help: "直接钉在屏幕上置顶显示 (⌘P)") {
                    pinAction()
                }
                toolbarLabeledIcon("text.viewfinder", "识别", help: "识别截图中的文字", disabled: ocrRunning) {
                    ocrAction()
                }
                toolbarLabeledIcon("xmark", "退出", help: "退出截图 (Esc)", tint: .red) { onDismiss() }
            }
        }
        .padding(.horizontal, DS.Space.s2)
        .padding(.vertical, 4)
        .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: DS.Radius.card, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: DS.Radius.card, style: .continuous)
                .strokeBorder(DS.hairline, lineWidth: 1)
        }
        .shadow(color: DS.floatShadow.color, radius: DS.floatShadow.radius, y: DS.floatShadow.y)
        // 浮岛：背景只包住内容本身，外层 HStack 负责靠右（不横跨窗口全宽）
        .frame(maxWidth: .infinity, alignment: .trailing)
        .padding(.trailing, DS.Space.s2)
        .padding(.bottom, 2)
    }

    private func isColorSelected(_ paletteColor: NSColor) -> Bool {
        Color(nsColor: viewModel.effectiveColor) == Color(nsColor: paletteColor)
    }

    /// 样式提示前缀：作用于选中标注 / 作用于新标注
    private func styleTargetHint(_ text: String) -> String {
        viewModel.selectedAnnotation != nil ? "选中标注 · \(text)" : text
    }

    private var groupDivider: some View {
        Capsule()
            .fill(DS.hairline)
            .frame(width: 1, height: 20)
    }

    private func toolGroup<Content: View>(@ViewBuilder _ content: () -> Content) -> some View {
        HStack(spacing: DS.Space.s1) {
            content()
        }
        .padding(.horizontal, DS.Space.s1)
        .padding(.vertical, 2)
        .background(
            Capsule().fill(Color.primary.opacity(0.045))
        )
    }

    private func toolbarIcon(_ icon: String, help: String, disabled: Bool = false, tint: Color = .primary, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: icon)
                .font(.system(size: 13))
                .foregroundStyle(disabled ? AnyShapeStyle(Color.primary.opacity(0.35)) : AnyShapeStyle(tint))
                .frame(width: 26, height: 24)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(disabled)
        .help(help)
        .onHover { hovering in
            hoverHint = hovering ? help : nil
        }
    }

    /// 带文字的动作按钮（图标 + 小字直读）
    private func toolbarLabeledIcon(_ icon: String, _ title: String, help: String, disabled: Bool = false, tint: Color = .primary, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 3) {
                Image(systemName: icon)
                    .font(.system(size: 12))
                Text(title)
                    .font(.system(size: 12))
            }
            .foregroundStyle(disabled ? AnyShapeStyle(Color.primary.opacity(0.35)) : AnyShapeStyle(tint))
            .padding(.horizontal, 6)
            .frame(height: 24)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(disabled)
        .help(help)
        .onHover { hovering in
            hoverHint = hovering ? help : nil
        }
    }

    /// 选择/移动模式按钮（无工具态）：点选标注 → 拖动/调大小/✕删除
    private var selectModeButton: some View {
        let isSelected = viewModel.currentTool == nil
        return Button {
            viewModel.selectTool(nil)
        } label: {
            Image(systemName: "cursorarrow.click")
                .font(.system(size: 13))
                .foregroundStyle(isSelected ? Color.white : Color.primary)
                .frame(width: 28, height: 26)
                .background(
                    RoundedRectangle(cornerRadius: DS.Radius.control)
                        .fill(isSelected ? AnyShapeStyle(Color.accentColor) : AnyShapeStyle(Color.clear))
                )
        }
        .buttonStyle(.plain)
        .help("选择模式 · 点选标注编辑（拖动/调大小/删除），拖动空白移动截图")
        .onHover { hovering in
            hoverHint = hovering ? "选择模式 · 点选标注编辑 · 拖动空白移动截图" : nil
        }
        .animation(.easeInOut(duration: 0.12), value: viewModel.currentTool)
    }

    private func toolButton(_ tool: AnnotationViewModel.Tool) -> some View {
        let isSelected = viewModel.currentTool == tool
        let numberColor = Color(nsColor: viewModel.style(for: .number).color)
        return Button {
            // 再次点击已选中工具 → 取消选中（回到无工具的选择模式）
            viewModel.selectTool(isSelected ? nil : tool)
        } label: {
            Group {
                switch tool {
                case .number:
                    Text("\(viewModel.nextNumber)")
                        .font(.caption.bold())
                        .frame(width: 18, height: 18)
                        .background(Circle().fill(isSelected ? Color.white : numberColor))
                        .foregroundStyle(isSelected ? numberColor : .white)
                case .text:
                    // 标注工具惯例的 T 字图标
                    Text("T")
                        .font(.system(size: 14, weight: .bold))
                        .foregroundStyle(isSelected ? Color.white : Color.primary)
                case .blur:
                    Image(systemName: "drop.fill")
                        .font(.system(size: 13))
                        .foregroundStyle(isSelected ? Color.white : Color.primary)
                default:
                    Image(systemName: tool.symbolName)
                        .font(.system(size: 13))
                        .foregroundStyle(isSelected ? Color.white : Color.primary)
                }
            }
            .frame(width: 28, height: 26)
            .background(
                RoundedRectangle(cornerRadius: DS.Radius.control)
                    .fill(isSelected ? AnyShapeStyle(Color.accentColor) : AnyShapeStyle(Color.clear))
            )
        }
        .buttonStyle(.plain)
        .help(tool.hint + "（再次点击取消）")
        .onHover { hovering in
            hoverHint = hovering ? tool.hint : nil
        }
        .animation(.easeInOut(duration: 0.12), value: viewModel.currentTool)
    }

    // MARK: - 文本输入浮层（多行：Enter 换行，⌘Enter/点击别处确认，Esc 取消）

    private func textEntryField(text: String, position: CGPoint, geometrySize: CGSize) -> some View {
        let fontSize = max(13, viewModel.effectiveLineWidth * 5)
        let fillColor = viewModel.effectiveFillColor
        return TextEditor(text: $textInput ?? "")
            .font(.system(size: fontSize, weight: .bold))
            .foregroundStyle(fillColor != nil ? .white : Color(nsColor: viewModel.effectiveColor))
            .scrollContentBackground(.hidden)
            .frame(width: 220, height: fontSize + 34)
            .fixedSize(horizontal: false, vertical: true)
            .padding(.horizontal, 4)
            .padding(.vertical, 2)
            .background(
                RoundedRectangle(cornerRadius: 5)
                    .fill(
                        fillColor != nil
                            ? Color(nsColor: fillColor!).opacity(0.92)
                            : Color.black.opacity(0.25)
                    )
            )
            .overlay {
                RoundedRectangle(cornerRadius: 5)
                    .strokeBorder(Color.accentColor.opacity(0.8), lineWidth: 1.5)
            }
            .focused($textFocused)
            .position(
                x: min(max(110, position.x * geometrySize.width), geometrySize.width - 110),
                y: min(position.y * geometrySize.height, geometrySize.height - (fontSize + 34) / 2)
            )
    }

    // MARK: - OCR 浮层

    private var ocrOverlay: some View {
        VStack(spacing: 10) {
            if ocrRunning {
                ProgressView("识别中…")
            } else if let ocrResult {
                ScrollView {
                    Text(ocrResult)
                        .textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(8)
                }
                .frame(maxHeight: 160)
                HStack {
                    Button {
                        ClipboardMonitor.shared.performProgrammaticWrite {
                            let pasteboard = NSPasteboard.general
                            pasteboard.clearContents()
                            pasteboard.setString(ocrResult, forType: .string)
                        }
                    } label: {
                        Label("复制文字", systemImage: "doc.on.doc")
                    }
                    Button("关闭") {
                        self.ocrResult = nil
                    }
                }
            }
        }
        .padding(12)
        .frame(maxWidth: 320)
        .background(RoundedRectangle(cornerRadius: 10).fill(.ultraThickMaterial))
        .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(.primary.opacity(0.1)))
        .padding(DS.Space.s2)
    }

    // MARK: - 动作实现

    /// 导出圆角（设置项，未设置时默认 16，0 = 关闭）
    private var exportCornerRadius: CGFloat {
        if let stored = UserDefaults.standard.object(forKey: "screenshot.cornerRadius") as? Double {
            return CGFloat(stored)
        }
        return 16
    }

    private var finalImage: NSImage {
        AnnotationExporter.render(
            base: activeShot.image,
            annotations: viewModel.annotations,
            cornerRadius: exportCornerRadius
        )
    }

    private func copyAction() {
        let image = finalImage
        ShotHistoryStore.shared.record(image)
        // 写剪贴板（旁路，避免马上被记为"复制"来源混淆）→ 显式入库标记为截图来源
        ClipboardMonitor.shared.performProgrammaticWrite {
            let pasteboard = NSPasteboard.general
            pasteboard.clearContents()
            pasteboard.writeObjects([image])
        }
        if let tiff = image.tiffRepresentation,
           let rep = NSBitmapImageRep(data: tiff),
           let png = rep.representation(using: .png, properties: [:]) {
            let draft = ClipboardDraft(
                type: .image,
                text: "",
                imageData: png,
                rtfData: nil,
                contentHash: ContentHasher.hash(png),
                sizeBytes: Int64(png.count)
            )
            _ = ClipboardStore.shared.insert(draft, sourceApp: "com.itophua.imac.screenshot")
        }
        onDismiss()
    }

    private func saveAction() {
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.png]
        panel.nameFieldStringValue = "截图 \(Self.timestamp()).png"
        panel.directoryURL = FileManager.default.urls(
            for: .picturesDirectory, in: .userDomainMask
        ).first
        guard panel.runModal() == .OK, let url = panel.url else { return }
        let image = finalImage
        ShotHistoryStore.shared.record(image)
        if let tiff = image.tiffRepresentation,
           let rep = NSBitmapImageRep(data: tiff),
           let png = rep.representation(using: .png, properties: [:]) {
            try? png.write(to: url)
        }
        onDismiss()
    }

    private func pinAction() {
        let image = finalImage
        ShotHistoryStore.shared.record(image)
        onPin(image)
        onDismiss()
    }

    private func ocrAction() {
        ocrRunning = true
        let image = finalImage
        Task {
            let text = await OCRService.recognizeText(in: image)
            await MainActor.run {
                ocrRunning = false
                ocrResult = text ?? "未识别到文字"
            }
        }
    }

    private static func timestamp() -> String {
        let formatter = DateFormatter()
        formatter.dateFormat = "yyyyMMdd_HHmmss"
        return formatter.string(from: Date())
    }

    // MARK: - 坐标

    private func normalize(_ point: CGPoint, in size: CGSize) -> CGPoint {
        guard size.width > 0, size.height > 0 else { return .zero }
        return CGPoint(x: point.x / size.width, y: point.y / size.height)
    }

    private func denormalize(_ point: CGPoint, _ size: CGSize) -> CGPoint {
        CGPoint(x: point.x * size.width, y: point.y * size.height)
    }
}

/// Optional<String> 的 Binding 辅助
private func ?? <T>(lhs: Binding<T?>, rhs: T) -> Binding<T> {
    Binding(
        get: { lhs.wrappedValue ?? rhs },
        set: { lhs.wrappedValue = $0 }
    )
}

/// 效果瓦片缓存盒（引用类型，见 effectCache 注释）
final class EffectTileCache {
    private var storage: [String: NSImage] = [:]

    func image(key: String) -> NSImage? {
        storage[key]
    }

    func store(image: NSImage, key: String) {
        // 防御上限：正常编辑会话远达不到
        if storage.count > 400 {
            storage.removeAll()
        }
        storage[key] = image
    }

    /// 截图区域重裁剪后底图变化：全部瓦片失效
    func removeAll() {
        storage.removeAll()
    }
}
// MARK: - 工具三角位置上报

/// 各工具三角在编辑器坐标系（"editor"）的 frame（面板水平定位用）
struct ChevronFramePreference: PreferenceKey {
    static var defaultValue: [AnnotationViewModel.Tool: CGRect] = [:]

    static func reduce(value: inout [AnnotationViewModel.Tool: CGRect], nextValue: () -> [AnnotationViewModel.Tool: CGRect]) {
        value.merge(nextValue(), uniquingKeysWith: { $1 })
    }
}
