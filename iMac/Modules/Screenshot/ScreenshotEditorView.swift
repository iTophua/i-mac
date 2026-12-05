import AppKit
import SwiftUI

/// 截图编辑器主体（流程步骤3）：区域确定后自动进入——全屏冻结帧 + 暗遮罩
/// 挖洞（区域内原样还原画面），工具栏固定在右下角（纯图标 + 提示）；
/// 工具栏常驻期间区域仍可移动（拖空白）/调整（边沿 8pt 热区 + 手柄）。
///
/// 按流程步骤拆分的文件：
/// - AnnotationCanvas.swift     步骤4 标注渲染 + 选中态手柄/删除
/// - EditorToolbar.swift        步骤3-4 工具栏 + 工具设置入口
/// - ToolSettingsPanel.swift    步骤4 工具样式内联面板
/// - EditorCompletion.swift     步骤5 完成动作（复制/保存/贴图/OCR）
/// - AnnotationModels.swift     标注数据模型与视图模型
struct ScreenshotEditorView: View {
    // MARK: 输入（模块层传入）

    /// 全屏冻结帧（遮罩式编辑的底层：屏幕内容固定，选区=挖洞）
    let frozenImage: NSImage
    /// 冻结帧在屏幕上的 rect（SwiftUI 全局左上原点）
    let frozenFrame: CGRect
    /// 初始选区 rect（SwiftUI 全局左上原点，原大）
    let initialCanvas: CGRect
    /// 全屏窗口在 SwiftUI 全局坐标的原点（恒定；position 换算）
    let windowSwiftOrigin: CGPoint
    /// 全屏窗口尺寸（= 所在屏 frame 尺寸；选区 clamp 用）
    let windowSwiftSize: CGSize
    let onDismiss: () -> Void
    /// 选区变化通知（模块更新贴图尺寸基准）
    var onRegionDidChange: ((CGRect) -> Void)?
    let onPin: (NSImage) -> Void

    // MARK: 共享状态（拆分文件均会读写，模块内 internal）

    @ObservedObject var viewModel = AnnotationViewModel()
    @State var ocrRunning = false
    /// 图内取词态（浮层窗口铺在选区上：高亮/拖选/右键复制）
    @State var ocrActive = false
    /// 效果瓦片缓存（马赛克/模糊）。引用类型：Canvas 渲染闭包内只改对象内部，
    /// 不触碰 SwiftUI state（渲染期写 @State 会触发 view-update 警告）。
    @State var effectCache = EffectTileCache()
    /// 冻结帧 CGImage 单次换算缓存（previewPixelScale / 效果瓦片共用，
    /// 见 AnnotationCanvas 的 FrozenCGCache）
    @State var frozenCGCache = FrozenCGCache()
    /// 无工具态 hover 到的标注（高亮提示可点选/可删除）
    @State var hoverAnnotationID: UUID?
    /// 标注 resize 拖动中：开始时的 rect 快照（锚定对边/对角用）
    @State var resizeOriginal: CGRect?
    /// 选中标注边框整边拉伸中：拖的轴（手柄点拖走 AnnotationCanvas 自己的
    /// 手柄手势；这是边框环带起手的整边拉伸，与选区边框同语义）
    @State var annotationResizeAxes: (h: AnnotationViewModel.ResizeAxisH, v: AnnotationViewModel.ResizeAxisV)?
    /// 工具栏按钮悬停的即时提示（不等系统 tooltip 的秒级延迟）
    @State var hoverHint: String?
    /// D1 美化导出：开关 + 渐变预设/边距/圆角/阴影（设置持久化）
    @AppStorage("screenshot.beautify.on") var beautifyOn = false
    @AppStorage("screenshot.beautify.gradient") var beautifyGradient = 0
    @AppStorage("screenshot.beautify.padding") var beautifyPadding = 24.0
    @AppStorage("screenshot.beautify.radius") var beautifyRadius = 16.0
    @AppStorage("screenshot.beautify.shadow") var beautifyShadow = true
    /// 工具设置内联面板（hover 三角即弹）
    @State var settingsTool: AnnotationViewModel.Tool?
    @State var settingsChevronHover = false
    @State var settingsPanelHover = false
    @State var settingsDismissTask: Task<Void, Never>?
    /// 各工具三角在编辑器坐标系的位置（面板水平对齐到触发三角正上方）
    @State var chevronFrames: [AnnotationViewModel.Tool: CGRect] = [:]
    /// 工具栏选中高亮的滑动空间（选中胶囊在工具按钮之间滑过去）
    @Namespace var shotToolHighlight
    /// 工具栏 / 设置面板的主题外壳注入的调色板（只在工具栏子树里读）
    @Environment(\.appPalette) var shotPalette
    /// 动效「生动」档（系统「减弱动态效果」或设置选了精简时为 false）
    @Environment(\.dsExpressive) var shotExpressive

    // MARK: 主体状态（遮罩布局 + 区域调整 + 文字输入）

    /// 文字输入中的内容（nil = 未输入；AnnotationCanvas 手柄光标也读它）
    @State var textInput: String?
    @State private var textInputPosition: CGPoint?
    /// 双击编辑中的文字标注 id（nil = 新建输入）；确认时更新而非新建
    @State private var editingTextID: UUID?
    @FocusState private var textFocused: Bool
    /// 样式面板「下一个」序号输入框是否持有键盘焦点（键盘监控据此让行，
    /// 不靠 firstResponder 判断——点回画布后字段编辑器可能仍是 firstResponder）
    @FocusState var numberFieldFocused: Bool
    /// 完成动作防重入：复制/保存/贴图任一开始即置位——双击按钮或
    /// 按钮+⌘↩ 连发时只执行一次（此前每次点击都全套重活+重复入库，
    /// 卡顿中连点还会"点了没反应"）
    @State var isCompleting = false
    /// 选区 rect（SwiftUI 全局左上原点，原大显示）。
    /// 遮罩式：移动/调整只改此 rect——洞动、冻结帧固定、
    /// 框内内容=对应位置的原画面（零重裁剪零重采样）
    /// （EditorCompletion 成图裁剪 / AnnotationCanvas 效果瓦片也按它定位）
    @State var regionRect: CGRect = .zero
    /// 拖画布（移动整个区域框）：起始 rect
    @State private var canvasPanStart: CGRect?
    /// 区域手柄拖动：轴 + 原全局 rect（拖动的每一步都从快照+位移实时算新框）
    @State private var regionH: AnnotationViewModel.ResizeAxisH?
    @State private var regionV: AnnotationViewModel.ResizeAxisV?
    @State private var regionDragOrigin: CGRect = .zero
    /// 区域拖动（移动/拉伸）起始时的全局鼠标锚点：位移一律用鼠标全局增量，
    /// 不用 SwiftUI DragGesture 的 translation——画布 frame 随 regionRect 实时
    /// 移动时，SwiftUI 会把已移动量从 translation 里扣掉，导致区域"拖一下
    /// 就锁死/回弹"，全局鼠标增量则永远与手 1:1
    @State private var dragMouseAnchor: CGPoint?
    /// 工具栏实测尺寸（右下角跟随选区锚点、样式面板叠放用）
    @State var toolbarSize: CGSize = CGSize(width: 480, height: 46)
    /// 样式面板实测尺寸（叠在工具栏上方，垂直居中计算 + 横向收边用）。
    /// 初值必须是**真实宽度**：面板 = content settingsPanelWidth(320)
    /// + 前后各 12pt padding = 344；首帧量到真值前也按 344 收边，
    /// 否则靠屏边时右侧会被窗口切掉 6pt
    @State private var settingsPanelSize: CGSize = CGSize(
        width: ScreenshotEditorView.settingsPanelWidth + 24,
        height: 200
    )
    /// 美化面板实测尺寸（同上；与样式面板同样 +24 padding）
    @State private var beautifyPanelSize: CGSize = CGSize(
        width: ScreenshotEditorView.settingsPanelWidth + 24,
        height: 132
    )
    /// 无工具拖动选中标注时的目标与上次位置（归一化）
    @State private var annotationDragID: UUID?
    @State private var annotationDragPoint: CGPoint?
    /// 选区边框颜色（与遮罩阶段一致；默认模块品红）
    @AppStorage("screenshot.selectionBorderColor") private var borderColorHex = ShotBorder.defaultHex
    private var selectionBorderColor: Color {
        Color(hex: borderColorHex) ?? ModuleIdentity.screenshot.dark.halo
    }
    /// Esc 兜底监听（onKeyPress 依赖焦点链，按钮/滑杆持焦时可能收不到）
    @State private var escMonitor: Any?
    /// 鼠标抬起兜底监听（区域拖动状态自愈，见 onAppear 注释）
    @State private var mouseUpMonitor: Any?
    /// 右键退出监听（编辑器画布右键无既有功能，右键=退出截图；
    /// 工具栏/设置面板区域右键不当退出）
    @State private var rightClickMonitor: Any?
    /// 键盘监控就绪回调：模块用它撤掉"编辑器出现前"的临时 Esc 监控
    /// （覆盖选区确认→onAppear 之间的空窗，期间 Esc 也能退出）
    var onKeyboardReady: (() -> Void)? = nil
    /// 从编辑器发起长截图 / 录屏（截图热键一个入口覆盖两个功能）。
    /// 参数 = 当前选区，AppKit 全局坐标（左下原点）
    var onScrollCapture: ((CGRect) -> Void)? = nil
    var onRecord: ((CGRect) -> Void)? = nil

    /// 工具栏中心（窗口坐标，y 向下）。Snipaste 式贴选区右下角，且**不遮选区
    /// 内容**，按优先级找位置：
    /// 1. 选区右下外侧（右缘对齐选区、贴选区下缘）→ 2. 选区右上外侧
    ///    （放不下时翻到选区上方）→ 3. 选区右下内侧（上下都放不下，
    ///    即全屏选区——此时才允许叠在画面右下角内）。始终 clamp 窗口内。
    private var toolbarCenterInWindow: CGPoint {
        let winW = windowSwiftSize.width, winH = windowSwiftSize.height
        let W = toolbarSize.width, H = toolbarSize.height
        let gap: CGFloat = 6, pad: CGFloat = 12
        // 收边边距：**按可用空间自适应**。工具栏的自绘投影（radius 24 /
        // y 10）必须完整落在 EditorWindow 里，否则被窗口矩形裁成硬边——
        // 全屏选区时工具栏就在屏右下内侧，旧的固定 12pt 边距远不够。
        // 空间足够（ "> 投影半径 + y 偏移" ）就按 34pt 收边，小屏放不下
        // 再退回原来的小边距（gap/pad），避免把工具栏挤出可视区
        let shadowMargin = DS.floatShadow.radius + DS.floatShadow.y
        let marginX = max(gap, min(shadowMargin, (winW - W) / 2))
        let marginY = max(gap, min(shadowMargin, (winH - H) / 2))
        let regionRight = min(regionRect.maxX, windowSwiftOrigin.x + winW) - windowSwiftOrigin.x
        let regionBottom = min(regionRect.maxY, windowSwiftOrigin.y + winH) - windowSwiftOrigin.y
        let regionTop = max(regionRect.minY - windowSwiftOrigin.y, 0)
        var rightEdge = regionRight
        // 默认：整条工具栏在选区**下方外侧**（顶边贴选区下缘 +gap，绝不遮内容）
        var bottomEdge = regionBottom + gap + H
        if bottomEdge > winH - 6 {
            if regionTop - gap - H >= 6 {
                // 下方放不下：翻到选区上方外侧（底边贴选区上缘 -gap）
                bottomEdge = regionTop - gap
            } else {
                // 上下都放不下（全屏选区等）→ 右下内侧（屏右下角内）。
                // 此时工具栏四边都在屏内，边距按 max(pad, 自适应边距) 取：
                // 够就留足投影、不够保原样
                rightEdge = regionRight - max(pad, marginX)
                bottomEdge = regionBottom - max(pad, marginY)
            }
        }
        rightEdge = min(max(rightEdge, W + marginX), winW - marginX)
        bottomEdge = min(max(bottomEdge, H + marginY), winH - marginY)
        return CGPoint(x: rightEdge - W / 2, y: bottomEdge - H / 2)
    }

    /// 样式面板中心 x：对齐触发工具的 ▸ 三角（窗口坐标），clamp 窗口内
    private var settingsPanelCenterX: CGFloat {
        guard let tool = settingsTool, let frame = chevronFrames[tool] else {
            return toolbarCenterInWindow.x
        }
        // clamp 边界必须用**实测宽度**而非 settingsPanelWidth：后者只是
        // content 宽度（320），真实面板还带前后各 12pt padding（344）——
        // 少算 24pt 会让靠屏边时的面板右侧被窗口切掉 6pt
        let half = settingsPanelSize.width / 2
        return min(max(frame.midX, half + 6), windowSwiftSize.width - half - 6)
    }

    /// 美化面板中心 x：与样式面板同款 x 收边（按实测宽度 clamp 在窗口内）。
    /// 此前只给了 y，窄屏或工具栏被推到最左时面板会横向出屏
    private var beautifyPanelCenterX: CGFloat {
        let half = beautifyPanelSize.width / 2
        return min(max(toolbarCenterInWindow.x, half + 6), windowSwiftSize.width - half - 6)
    }

    /// 叠在工具栏旁的浮层面板通用 y 定位：紧贴工具栏上方 6pt；上方放不下
    /// 时翻到工具栏下方（面板永远紧挨工具栏，不再悬空）。
    /// 样式面板与美化面板共用同一份公式——此前两处逐行重复且互不知情，
    /// 同 zIndex 下两个面板会叠在同一档互相穿插
    private func panelCenterY(panelHeight: CGFloat) -> CGFloat {
        let half = panelHeight / 2
        let toolbarTop = toolbarCenterInWindow.y - toolbarSize.height / 2
        let y = toolbarTop - 6 - half
        if y >= half + 6 {
            return min(y, windowSwiftSize.height - half - 6)
        }
        let below = toolbarTop + toolbarSize.height + 6 + half
        return min(max(below, half + 6), windowSwiftSize.height - half - 6)
    }

    /// 样式面板中心 y（见 panelCenterY）
    private var settingsPanelCenterY: CGFloat {
        panelCenterY(panelHeight: settingsPanelSize.height)
    }

    /// 美化面板中心 y（实测尺寸，见 panelCenterY）
    private var beautifyPanelCenterY: CGFloat {
        panelCenterY(panelHeight: beautifyPanelSize.height)
    }

    /// 即时提示条中心 y：紧贴工具栏下方 8pt（跟随工具栏翻转位置）；
    /// 工具栏贴屏底放不下时翻到工具栏上方
    private var hintBarCenterY: CGFloat {
        let toolbarTop = toolbarCenterInWindow.y - toolbarSize.height / 2
        let toolbarBottom = toolbarTop + toolbarSize.height
        let half: CGFloat = 10 // caption2 + 上下 padding 的半高估值
        if toolbarBottom + 8 + half * 2 <= windowSwiftSize.height - 6 {
            return toolbarBottom + 8 + half
        }
        return toolbarTop - 8 - half
    }

    var canvasSize: CGSize {
        regionRect.size
    }

    // MARK: - 布局（冻结帧 → 遮罩 → 画布 → 工具栏）

    var body: some View {
        ZStack {
            // 底层：全屏冻结帧（固定不动）
            Image(nsImage: frozenImage)
                .resizable()
                .frame(width: frozenFrame.width, height: frozenFrame.height)
                .position(
                    x: frozenFrame.midX - windowSwiftOrigin.x,
                    y: frozenFrame.midY - windowSwiftOrigin.y
                )
                .allowsHitTesting(false)

            // 暗遮罩 + 选区挖洞
            dimMask
                .allowsHitTesting(false)
                .ignoresSafeArea()
                // 切走文字工具 = 结束本次输入：草稿立即上画布（Snipaste 式），
                // 否则草稿悬空漂浮到下一次画布点击才提交
                .onChange(of: viewModel.currentTool) { _, newTool in
                    if textInput != nil, newTool != .text {
                        commitTextInput()
                    }
                }

            // 选区外扩 8pt 的透明抓取带：贴边框外侧按住即可拖边调整
            // （配合区内 8pt 热区，四周大小编辑起手更自由）
            regionResizeApron
                .frame(width: regionRect.width + 16, height: regionRect.height + 16)
                .position(
                    x: regionRect.midX - windowSwiftOrigin.x,
                    y: regionRect.midY - windowSwiftOrigin.y
                )

            // D1 美化预览环：选区外圈按当前设置绘制渐变边距，改为真正的
            // "环"（even-odd 挖洞）——此前是实心圆角矩形，盖在冻结帧之上、
            // 透明画布之下，把洞里透出的截图内容整个盖成渐变底色（用户可见
            // "开美化后内容不可见"）。外矩形=导出卡片（方形，beautified()
            // 的成图就是矩形卡片）、内洞圆角=图片圆角，所见即导出
            if beautifyOn {
                // 边距与渐变方向跟导出一致：导出（beautified）的阴影余量是 20pt、
                // 渐变用 draw(angle: 90)（自下而上），此前预览画的是对角渐变 + 6pt
                let pad = beautifyPadding + (beautifyShadow ? 20 : 0)
                let preset = Self.beautifyGradients[min(max(beautifyGradient, 0), Self.beautifyGradients.count - 1)]
                BeautifyPreviewRing(innerSize: regionRect.size, innerRadius: beautifyRadius)
                    .fill(
                        LinearGradient(
                            colors: preset.colors,
                            startPoint: .bottom,
                            endPoint: .top
                        ),
                        style: FillStyle(eoFill: true)
                    )
                    .frame(
                        width: regionRect.width + pad * 2,
                        height: regionRect.height + pad * 2
                    )
                    .shadow(color: .black.opacity(beautifyShadow ? 0.35 : 0), radius: 12, y: 3)
                    .position(
                        x: regionRect.midX - windowSwiftOrigin.x,
                        y: regionRect.midY - windowSwiftOrigin.y
                    )
                    .allowsHitTesting(false)
            }

            // 选区编辑区（手势+标注，位置=选区 rect，裁剪在洞内）
            editorCanvas
                .frame(width: regionRect.width, height: regionRect.height)
                .position(
                    x: regionRect.midX - windowSwiftOrigin.x,
                    y: regionRect.midY - windowSwiftOrigin.y
                )
                .clipped()

            // 选区手柄：必须放在画布的 .clipped() **之外**——手柄圆心在
            // 边框线上，画布裁剪会把每个点的外半圈裁掉（"只能看见一半"）。
            // 识别态藏起手柄：区域尺寸已定，避免误拖导致识别坐标错位
            if textInput == nil, !ocrActive {
                canvasRegionHandles(size: regionRect.size)
                    .frame(width: regionRect.width, height: regionRect.height)
                    .position(
                        x: regionRect.midX - windowSwiftOrigin.x,
                        y: regionRect.midY - windowSwiftOrigin.y
                    )
                    .allowsHitTesting(false)
            }
        }
        .overlay(alignment: .topLeading) {
            // 覆盖层以窗口为坐标系：工具栏跟随选区右下角（Snipaste 式），
            // 样式面板叠工具栏上方、水平对齐触发工具的 ▸ 三角
            ZStack {
                Color.clear
                    .frame(width: windowSwiftSize.width, height: windowSwiftSize.height)
                    .allowsHitTesting(false)
                toolbar
                    .position(toolbarCenterInWindow)
                    .zIndex(8)
                if let tool = settingsTool {
                    toolSettingsPanel(for: tool)
                        // 尺寸必须量在 .position 之前：position 会把组合视图
                        // 撑满整个提案空间，挂在之后量到的是整窗大小——
                        // half≈半屏 → clamp 把面板中心钉在屏幕正中、
                        // 离工具栏老远（实测根因）
                        .onGeometryChange(for: CGSize.self) { proxy in
                            proxy.size
                        } action: { size in
                            settingsPanelSize = size
                        }
                        .position(x: settingsPanelCenterX, y: settingsPanelCenterY)
                        .transition(.opacity)
                        .zIndex(9)
                }
                // D1 美化设置面板（开关打开时常驻工具栏上方居中；尺寸实测）。
                // 与工具设置面板互斥：两者同 zIndex(9)、y 都贴工具栏同一
                // 档，同时显示会叠在一起互相穿插——样式面板优先（正要调
                // 当前工具的样式），关掉它美化面板自动回来
                if beautifyOn, settingsTool == nil {
                    beautifySettingsPanel
                        .onGeometryChange(for: CGSize.self) { proxy in
                            proxy.size
                        } action: { size in
                            beautifyPanelSize = size
                        }
                        // x 与 y 都按实测尺寸 clamp：只用 y 会在窄屏/工具栏
                        // 贴最左时把面板顶出窗口
                        .position(x: beautifyPanelCenterX, y: beautifyPanelCenterY)
                        .transition(.opacity)
                        .zIndex(9)
                }
                // 即时提示条：紧贴工具栏**下方**居中（跟随工具栏）——悬停
                // 按钮的说明 / 当前工具用法都在这；工具贴屏底放不下翻上方。
                // 设置面板开着时隐藏（注意力在面板上，且面板也在工具栏上方
                // 会与翻上去的提示条叠字）。系统式 .help tooltip 延迟长且
                // 位置跟着鼠标漂，工具栏已弃用
                if settingsTool == nil {
                    HStack(spacing: 5) {
                        // 提示条前的模块色小点：与工具栏的品红色晕同源
                        Circle()
                            .fill(ModuleIdentity.screenshot.dark.halo)
                            .frame(width: 4, height: 4)
                        Text(statusHint)
                    }
                    .font(.caption2)
                    .foregroundStyle(.white)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 3)
                    .background(Capsule().fill(.black.opacity(0.6)))
                        .position(x: toolbarCenterInWindow.x, y: hintBarCenterY)
                        .allowsHitTesting(false)
                        .animation(.easeInOut(duration: 0.12), value: statusHint)
                        .zIndex(10)
                }
            }
        }
        .coordinateSpace(name: "editor")
        .onPreferenceChange(ChevronFramePreference.self) { frames in
            chevronFrames = frames
        }
        .onAppear {
            if regionRect == .zero {
                regionRect = initialCanvas
            }
            shotLog("editor onAppear：region=\(Int(regionRect.width))×\(Int(regionRect.height))@(\(Int(regionRect.minX)),\(Int(regionRect.minY)))")
            // 兜底：SwiftUI 树建好后再幂等重抬一次窗口+responder——强制
            // AppKit 重新评估 tracking/事件挂载（"上屏但事件系统未挂"的
            // 偶发僵死兜底；已 key 已 responder 时为无害空操作）。
            // 只作用于当前 key 窗口——绝不能用 first(where:) 全局找编辑器
            // 窗口：退出窗口被监控闭包强引用不释放，全局搜索会命中历史
            // 孤儿并 makeKeyAndOrderFront 把它拉回屏幕（"截图完成后又
            // 重新进入截图页"的元凶，孤儿是死状态且无法退出）
            DispatchQueue.main.async {
                if let win = NSApp.keyWindow,
                   win.contentView is NSHostingView<ScreenshotEditorView> {
                    win.makeKeyAndOrderFront(nil)
                    if let hosting = win.contentView {
                        win.makeFirstResponder(hosting)
                    }
                }
            }
            // 键盘统一走 NSEvent monitor（SwiftUI onKeyPress 依赖焦点链，
            // 焦点在滑杆/按钮/输入框时收不到——空格曾因此失效）
            escMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
                guard let window = event.window,
                      window.contentView is NSHostingView<ScreenshotEditorView>
                else {
                    if event.keyCode == 53 {
                        shotLog("editor esc：窗口守卫不匹配 window=\(String(describing: event.window?.contentView))")
                    }
                    return event
                }
                if event.keyCode == 53 {
                    shotLog("editor esc：收到（hoveredPin=\(PinWindowManager.shared.hoveredPin() != nil)）")
                }
                // 识别态：只认 Esc（退回编辑态）与 ⌘C/⌘A（取词层没有焦点时
                // 也能复制/全选），其它按键交给 Live Text
                if ocrActive {
                    if event.keyCode == 53 {
                        handleEscape()
                        return nil
                    }
                    let cmdOnly = event.modifierFlags
                        .intersection([.command, .shift, .option, .control]) == .command
                    if cmdOnly, event.keyCode == 8 { // ⌘C
                        LiveTextSession.copySelection()
                        return nil
                    }
                    if cmdOnly, event.keyCode == 0 { // ⌘A
                        LiveTextSession.selectAll()
                        return nil
                    }
                    return event
                }
                let flags = event.modifierFlags.intersection([.command, .shift, .option, .control])
                let cmd = flags == .command
                let cmdShift = flags == [.command, .shift]
                let noMod = flags.isEmpty
                // 焦点在文本控件里：Return、⌫、⌘C 归文本编辑。样式面板的「下一个」
                // 数字框——此前改完数字按回车会直接复制并退出截图，⌘C 同样，⌫
                // 删掉的是选中的序号标注；画布文字输入框里的 ⌘C 此前也是复制整张
                // 截图，选中的文字复制不了
                // Esc 不在其中：焦点在数字框里按 Esc 仍按原语义退出/取消，不被字段吃掉
                if event.keyCode != 53,
                   numberFieldFocused || (textInput != nil && cmd && event.keyCode == 8) {
                    return event
                }
                // B4 工具字母快捷键（无修饰、非文字输入；macshot 惯例键位）：
                // R矩形 O椭圆 A箭头 L直线 P画笔 T文字 N序号 M马赛克 B模糊 S选择
                if noMod, textInput == nil {
                    if event.keyCode == 1 { // S = 选择模式（再次按回无工具）
                        viewModel.selectTool(nil)
                        return nil
                    }
                    if let tool = Self.tool(forLetterKey: event.keyCode) {
                        viewModel.selectTool(viewModel.currentTool == tool ? nil : tool)
                        return nil
                    }
                }
                switch event.keyCode {
                case 6 where cmd && textInput == nil: // ⌘Z 撤销（工具栏提示里标了，此前没接）
                    viewModel.undo()
                    return nil
                case 6 where cmdShift && textInput == nil: // ⇧⌘Z 重做
                    viewModel.redo()
                    return nil
                case 43 where cmd: // ⌘, 直达截图设置
                    // 先退出截图：编辑器盖满全屏且在 screenSaver 层，设置窗口开在
                    // 它后面看不见、点不着，还会把键盘焦点抢走（之后 Esc/⌘S 全哑）
                    onDismiss()
                    ModuleSettingsShortcut.open(moduleID: "screenshot")
                    return nil
                case 1 where cmd: // ⌘S 保存
                    saveAction()
                    return nil
                case 8 where cmd: // ⌘C 复制（B5，与 ⌘↩ 等价）
                    copyAction()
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
                case 36 where noMod && textInput == nil: // 裸 Enter = 复制退出（B5）
                    copyAction()
                    return nil
                case 51 where textInput == nil && viewModel.selectedAnnotation != nil:
                    // ⌫ 删除选中标注（须有选中才拦——输入态/无选中一律
                    // 放行，此前无选中时也拦截会吃掉正常退格）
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
            // 鼠标抬起兜底：区域移动/拉伸是"实时改 frame"型拖动，SwiftUI 的
            // DragGesture.onEnded 在视图 frame 随拖动持续变化时可能被丢弃——
            // 残留的 pan/resize 状态会把下一次拖动锁死（"拖一次后拖不动"）。
            // 任意 leftMouseUp 做一次幂等收尾，状态自愈（onEnded 随后再跑
            // 一次也是 no-op，不会重复通知）
            mouseUpMonitor = NSEvent.addLocalMonitorForEvents(matching: .leftMouseUp) { event in
                // 识别态：拖的是文字选择，不做区域拖动收尾
                guard !ocrActive else { return event }
                endAnyRegionDragOnMouseUp()
                return event
            }
            // 右键退出截图（画布右键此前无任何功能）：与 Esc 同语义——
            // 文字输入中=取消本次输入，否则退出整个截图。工具栏与
            // 设置/美化面板区域内的右键放行（保留给未来的控件菜单）
            rightClickMonitor = NSEvent.addLocalMonitorForEvents(matching: .rightMouseDown) { event in
                guard let window = event.window,
                      window.contentView is NSHostingView<ScreenshotEditorView>
                else { return event }
                // 识别态：右键是 Live Text 的复制/翻译菜单，不能退出截图
                if ocrActive { return event }
                // NSEvent locationInWindow（左下原点）→ SwiftUI 左上原点
                let loc = event.locationInWindow
                let p = CGPoint(x: loc.x, y: windowSwiftSize.height - loc.y)
                if toolbarExclusionRect.contains(p) || panelExclusionRects.contains(where: { $0.contains(p) }) {
                    return event
                }
                handleEscape()
                return nil
            }
            onKeyboardReady?()
        }
        .onDisappear {
            // 取词浮层是独立窗口：编辑器收场必须先关掉，避免残留孤儿窗口
            LiveTextPanelController.shared.dismiss()
            if let escMonitor {
                NSEvent.removeMonitor(escMonitor)
            }
            escMonitor = nil
            if let mouseUpMonitor {
                NSEvent.removeMonitor(mouseUpMonitor)
            }
            mouseUpMonitor = nil
            if let rightClickMonitor {
                NSEvent.removeMonitor(rightClickMonitor)
            }
            rightClickMonitor = nil
        }
    }

    /// 右键退出的排除区：工具栏（含少量余量）
    private var toolbarExclusionRect: CGRect {
        CGRect(
            x: toolbarCenterInWindow.x - toolbarSize.width / 2 - 8,
            y: toolbarCenterInWindow.y - toolbarSize.height / 2 - 8,
            width: toolbarSize.width + 16,
            height: toolbarSize.height + 16
        )
    }

    /// 右键退出的排除区：可见的设置/美化面板（估算矩形）
    private var panelExclusionRects: [CGRect] {
        var rects: [CGRect] = []
        // 排除矩形一律用**实测尺寸**（content 320 + 前后各 12pt padding
        // = 344）：沿用 settingsPanelWidth 常量会少算 24pt，面板贴屏边时
        // 右侧一段不算排除区，在那儿右键会误退出截图
        if settingsTool != nil {
            rects.append(CGRect(
                x: settingsPanelCenterX - settingsPanelSize.width / 2 - 6,
                y: settingsPanelCenterY - settingsPanelSize.height / 2 - 6,
                width: settingsPanelSize.width + 12,
                height: settingsPanelSize.height + 12
            ))
        }
        if beautifyOn, settingsTool == nil {
            rects.append(CGRect(
                x: beautifyPanelCenterX - beautifyPanelSize.width / 2 - 6,
                y: beautifyPanelCenterY - beautifyPanelSize.height / 2 - 6,
                width: beautifyPanelSize.width + 12,
                height: beautifyPanelSize.height + 12
            ))
        }
        return rects
    }

    /// 字母键 → 标注工具（B4 快捷键表；nil = 非工具键。S=选择模式在调用处特判）
    private static func tool(forLetterKey keyCode: UInt16) -> AnnotationViewModel.Tool? {
        switch keyCode {
        case 15: return .rectangle  // R
        case 31: return .ellipse    // O
        case 0: return .arrow       // A
        case 37: return .line       // L
        case 35: return .pen        // P
        case 17: return .text       // T
        case 45: return .number     // N
        case 46: return .mosaic     // M
        case 11: return .blur       // B
        default: return nil
        }
    }

    /// D1 美化导出的渐变背景预设（8 组；导出 NSGradient 同色）
    struct BeautifyPreset {
        let name: String
        let hexes: (String, String)
        var colors: [Color] { [Color(hex: hexes.0)!, Color(hex: hexes.1)!] }
        var nsColors: [NSColor] { [NSColor(hex: hexes.0), NSColor(hex: hexes.1)] }
    }

    static let beautifyGradients: [BeautifyPreset] = [
        BeautifyPreset(name: "纯白", hexes: ("FFFFFF", "E9EDF2")),
        BeautifyPreset(name: "浅灰", hexes: ("F1F3F6", "C7D0DC")),
        BeautifyPreset(name: "天蓝", hexes: ("8FC6F5", "3D6FB4")),
        BeautifyPreset(name: "紫罗兰", hexes: ("CBA9F7", "7B5BF6")),
        BeautifyPreset(name: "樱粉", hexes: ("FAC9DA", "E56C9F")),
        BeautifyPreset(name: "落日", hexes: ("FCD9A6", "EB8A4B")),
        BeautifyPreset(name: "青草", hexes: ("BCE7CC", "4CAF7D")),
        BeautifyPreset(name: "暗夜", hexes: ("3C4454", "20242F")),
    ]

    /// Esc：识别态先退识别；输入中仅取消本次输入；否则退出截图（步骤5）
    private func handleEscape() {
        if ocrActive {
            exitOCRAction()
            return
        }
        if textInput != nil {
            textInput = nil
            textInputPosition = nil
            editingTextID = nil
        } else {
            onDismiss()
        }
    }

    // MARK: - 选区画布（洞内：内容=冻结帧对应位置 + 标注层）

    private var editorCanvas: some View {
        GeometryReader { geometry in
            ZStack(alignment: .bottom) {
                // 画布透明：洞里已透出冻结帧（选区内容零重采样）；
                // 选区边框（设置色，2pt 圆角与选区阶段 selectionBorder 一致）
                Color.clear
                    .overlay {
                        RoundedRectangle(cornerRadius: 2)
                            .strokeBorder(selectionBorderColor, lineWidth: 2)
                            // 同色微光：与选区阶段的边框同一副样子
                            .shadow(color: selectionBorderColor.opacity(0.4), radius: 4)
                    }

                // 识别态：取词浮层是独立窗口（盖在选区上，事件不进 SwiftUI
                // 手势树）；这里隐藏标注层省一次渲染，也避免视觉重影
                if !ocrActive {
                    annotationLayer(geometry: geometry)

                    // 选中标注的浮动删除按钮 + 尺寸调整手柄
                    if let selected = viewModel.selectedAnnotation {
                        deleteHandle(for: selected.rect, geometrySize: geometry.size)
                        if viewModel.isResizable(selected) {
                            resizeHandles(for: selected.rect, geometrySize: geometry.size)
                        }
                    }
                }

                // （选区手柄已移到 body 里画布 .clipped() 之外——
                // 在边框线上的点会被裁掉外半圈）

                // 区域边/角拉伸中：实时尺寸浮签（拖动每步直接落盘 regionRect，
                // 边框/圆点/遮罩洞/工具栏全部即时跟随，无"预览+松手提交"中间态）
                if regionH != nil || regionV != nil {
                    Text("\(Int(regionRect.width)) × \(Int(regionRect.height))")
                        .font(.caption2.monospacedDigit())
                        .foregroundStyle(.white)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2)
                        .background(Capsule().fill(.black.opacity(0.6)))
                        .position(x: geometry.size.width / 2, y: 14)
                        .allowsHitTesting(false)
                }

                if !ocrActive, let textInput, let position = textInputPosition {
                    textEntryField(text: textInput, position: position, geometrySize: geometry.size)
                }

                // （即时提示条已移到工具栏正下方——见 overlay 里的 hintBar）

            }
            .clipped()
            .contentShape(Rectangle())
            // 双击手势同样可禁用：识别态把点击完全让给 Live Text
            //（onTapGesture 没有 including 掩码，改用 SpatialTapGesture）
            .gesture(
                SpatialTapGesture(count: 2)
                    .onEnded { value in
                        guard !ocrActive else { return }
                        let location = value.location
                        // 双击（文字工具且有输入中文字）：确认当前文字并在双击处
                        // 继续输入（Snipaste 式；双击复制已去除避免冲突）
                        if viewModel.currentTool == .text, textInput != nil {
                            commitTextInput()
                            viewModel.selectTool(.text) // 继续打字：保持文字工具
                            openTextInput(at: normalize(location, in: geometry.size))
                        } else if viewModel.select(at: normalize(location, in: geometry.size)),
                                  let selected = viewModel.selectedAnnotation,
                                  case .text = selected.kind {
                            // 双击文字标注 → 回填内容原位编辑（改完可继续双击再改）
                            beginEditTextEditing(selected)
                        }
                    },
                including: ocrActive ? .none : .all
            )
            .gesture(
                DragGesture(minimumDistance: 1)
                    .onChanged { value in
                        guard textInput == nil else { return }
                        if viewModel.currentTool == nil {
                            // 无工具：选中标注的边框环带 → 整边拉伸；命中标注
                            // 本体 → 拖动标注；未命中 → 区域边/角拉伸（8pt
                            // 热区，Snipaste 语义）或空白整体移动
                            if annotationDragID == nil, canvasPanStart == nil,
                               regionH == nil, regionV == nil, resizeOriginal == nil {
                                if let borderAxes = selectedAnnotationBorderAxes(
                                    at: value.startLocation,
                                    size: geometry.size
                                ) {
                                    // 与选区边框同语义：整条边可拖，不止 8 个手柄点
                                    resizeOriginal = viewModel.selectedAnnotation?.rect
                                    annotationResizeAxes = borderAxes
                                    shotLog("drag 起手：标注整边拉伸 h=\(borderAxes.h) v=\(borderAxes.v)")
                                } else {
                                    let start = normalize(value.startLocation, in: geometry.size)
                                    if viewModel.select(at: start) {
                                        if NSEvent.modifierFlags.contains(.option) {
                                            // ⌥ 拖动 = 拖出副本（原件留在原地）
                                            viewModel.duplicateSelected()
                                        }
                                        annotationDragID = viewModel.selectedID
                                        annotationDragPoint = start
                                    } else {
                                        // 空白：取消选中后按起点位置决定 移动/拉伸
                                        //（旧逻辑此处只取消选中，导致第一次拖动
                                        // 永远不生效——"区域拖不动"的根因之一）
                                        if viewModel.selectedID != nil {
                                            viewModel.deselect()
                                        }
                                        if let axes = regionResizeAxes(
                                            at: value.startLocation,
                                            size: geometry.size
                                        ) {
                                            regionH = axes.h
                                            regionV = axes.v
                                            regionDragOrigin = regionRect
                                            dragMouseAnchor = NSEvent.mouseLocation
                                            shotLog("drag 起手：拉伸 h=\(String(describing: axes.h)) v=\(String(describing: axes.v)) @(\(Int(value.startLocation.x)),\(Int(value.startLocation.y)))")
                                        } else {
                                            canvasPanStart = regionRect
                                            dragMouseAnchor = NSEvent.mouseLocation
                                            NSCursor.closedHand.set()
                                            shotLog("drag 起手：整体移动 @(\(Int(value.startLocation.x)),\(Int(value.startLocation.y)))")
                                        }
                                    }
                                }
                            }
                            // 区域边/角拉伸：实时落盘（每步随鼠标生效）
                            if regionH != nil || regionV != nil {
                                applyRegionResize(with: mouseDragDelta())
                            }
                        } else if annotationDragID == nil {
                            // 工具态（选择模式已融合进来）：选中标注的边框环带 →
                            // 整边拉伸（画完即调，不必切回选择模式）；起手在
                            // 已有标注本体上 = 选中并拖动它（⌥ 拖副本）；空白
                            // 才落笔画新标注——画与改不换模式（Snipaste 同款）
                            if resizeOriginal == nil,
                               let borderAxes = selectedAnnotationBorderAxes(
                                   at: value.startLocation,
                                   size: geometry.size
                               ) {
                                resizeOriginal = viewModel.selectedAnnotation?.rect
                                annotationResizeAxes = borderAxes
                                shotLog("drag 起手：标注整边拉伸(工具态) h=\(borderAxes.h) v=\(borderAxes.v)")
                            } else {
                                let start = normalize(value.startLocation, in: geometry.size)
                                if viewModel.draftStart == nil, viewModel.select(at: start) {
                                    if NSEvent.modifierFlags.contains(.option) {
                                        viewModel.duplicateSelected()
                                    }
                                    annotationDragID = viewModel.selectedID
                                    annotationDragPoint = start
                                } else {
                                    let current = normalize(value.location, in: geometry.size)
                                    if viewModel.draftStart == nil {
                                        viewModel.beginDraft(at: start)
                                    }
                                    viewModel.updateDraft(to: current)
                                }
                            }
                        }
                        // 拖动标注（选择/工具态共用）：按指针位移平移选中标注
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
                        // 选中标注整边拉伸（边框环带起手）：与手柄共用 resizeSelected
                        if let axes = annotationResizeAxes, let original = resizeOriginal {
                            viewModel.resizeSelected(
                                to: normalize(value.location, in: geometry.size),
                                from: original,
                                horizontal: axes.h,
                                vertical: axes.v
                            )
                        }
                        // 拖画布：整体移动区域框（大小不变，换截取内容）；
                        // clamp 在屏幕内（拖出屏会导致重取区域越界）。
                        // 标注按"内容锚定"每步实时迁移——拖动全程标注钉在
                        // 原画面上不跳变（松手无需再迁移/无回弹）
                        if let panStart = canvasPanStart {
                            let screenSwift = CGRect(
                                origin: windowSwiftOrigin,
                                size: windowSwiftSize
                            )
                            let delta = mouseDragDelta()
                            var moved = panStart.offsetBy(
                                dx: delta.width,
                                dy: delta.height
                            )
                            moved.origin.x = min(
                                max(moved.minX, screenSwift.minX),
                                max(screenSwift.maxX - moved.width, screenSwift.minX)
                            )
                            moved.origin.y = min(
                                max(moved.minY, screenSwift.minY),
                                max(screenSwift.maxY - moved.height, screenSwift.minY)
                            )
                            viewModel.migrateAnnotations(from: regionRect, to: moved)
                            regionRect = moved
                        }
                    }
                    .onEnded { _ in
                        // 工具态拖的是标注（非落笔）→ 收尾即止，不触发
                        // 文字落点/草稿提交
                        let draggedAnnotation = annotationDragID != nil
                        annotationDragID = nil
                        annotationDragPoint = nil
                        if annotationResizeAxes != nil {
                            annotationResizeAxes = nil
                            resizeOriginal = nil
                        }
                        dragMouseAnchor = nil
                        shotLog("drag onEnded：pan=\(canvasPanStart != nil) h=\(String(describing: regionH)) v=\(String(describing: regionV)) annot=\(draggedAnnotation)")
                        // 松手：整体移动区域框结束 → 通知模块基准跟随
                        //（标注已在拖动中实时迁移，无需再迁移）
                        if let panStart = canvasPanStart {
                            canvasPanStart = nil
                            guard abs(regionRect.minX - panStart.minX) + abs(regionRect.minY - panStart.minY) > 1
                            else { return }
                            onRegionDidChange?(regionRect)
                            return
                        }
                        // 松手：区域边/角拉伸结束（实时已落盘，此处只通知模块）
                        if endRegionResizeAndNotify() { return }
                        guard viewModel.currentTool != nil, !draggedAnnotation else { return }
                        if viewModel.currentTool == .text {
                            // 先把拖拽起的草稿收掉再在起笔处开输入框。此前不收：
                            // draftStart 一直留着，之后每次拖动都接着旧草稿画、
                            // 把输入框开在上一次的位置，已有标注也拖不动；
                            // 草稿 .text("") 还会以色块形式留在画布上
                            let anchor = viewModel.draftStart
                            viewModel.cancelDraft()
                            openTextInput(at: anchor)
                        } else {
                            // 工具常驻（Snipaste 式）：画完不回选择模式——连续
                            // 画同款标注不必重选工具；要改标注直接点它
                            //（工具态也能选中/拖动，见 onChanged 融合分支）
                            _ = viewModel.endDraft()
                        }
                    },
                // 识别态整条拖动手势停用：把鼠标完全让给 Live Text
                //（否则 SwiftUI 手势会抢走拖选文字的事件）
                including: ocrActive ? .none : .all
            )
            .gesture(
                SpatialTapGesture(count: 1)
                    .onEnded { value in
                        guard !ocrActive else { return }
                        let normalized = normalize(value.location, in: geometry.size)
                        // 双击再编辑的输入框开着、当前又不是文字工具：点别处 = 确认
                        //（提示语写的就是「⌘Enter 或点击空白确认」）。此前只有文字
                        // 工具分支会提交，别的工具下点空白只是取消选中，这次修改
                        // 随后还会被 Esc 丢掉。点在正在编辑的文字上不算「点别处」
                        if viewModel.currentTool != .text, textInput != nil,
                           viewModel.annotations.first(where: { $0.id == editingTextID })?.rect.contains(normalized) != true {
                            commitTextInput()
                            return
                        }
                        if viewModel.currentTool == .text {
                            if textInput != nil {
                                // 单击（有输入中文字）= 仅确认（双击才"确认并下一个"）
                                commitTextInput()
                            } else if !viewModel.select(at: normalized) {
                                // 首次放置文字 = 单击空白开输入框（点在标注上=选中它）
                                openTextInput(at: normalized)
                            }
                        } else if viewModel.currentTool == .number {
                            // 序号工具：点空白放置自动递增数字（工具常驻可连放）；
                            // 点在标注上 = 选中它编辑
                            if !viewModel.select(at: normalized) {
                                viewModel.addNumber(at: normalized, canvasSize: geometry.size)
                            }
                        } else if viewModel.currentTool == .stamp {
                            // C5 Emoji 工具：点空白放置当前表情（常驻可连放）；
                            // 点在标注上 = 选中它编辑
                            if !viewModel.select(at: normalized) {
                                viewModel.addStamp(at: normalized, canvasSize: geometry.size)
                            }
                        } else if viewModel.currentTool == nil {
                            // 无工具：点选标注（空白处取消选中）
                            viewModel.select(at: normalized)
                        } else {
                            // 形状类工具：单击不落笔；点在标注上 = 选中它编辑
                            viewModel.select(at: normalized)
                        }
                    },
                including: ocrActive ? .none : .all
            )
            .onContinuousHover { phase in
                // 识别态：光标交给 Live Text（文字上是 I-beam），不画
                // 区域拉伸/抓手光标，也不做标注 hover 高亮
                guard !ocrActive else { return }
                switch phase {
                case .active(let location):
                    // hover 高亮（选择/工具态都开——工具态也能点选标注）；
                    // 文字输入中不开（不干扰打字区视觉）
                    hoverAnnotationID = textInput == nil
                        ? viewModel.hoverTest(at: normalize(location, in: geometry.size))
                        : nil
                    // 区域边/角拉伸光标、工具十字、空白抓手（见 updateCanvasCursor）
                    updateCanvasCursor(at: location, in: geometry.size)
                case .ended:
                    hoverAnnotationID = nil
                    if textInput == nil { NSCursor.arrow.set() }
                @unknown default:
                    break
                }
            }
        }
        .frame(width: canvasSize.width, height: canvasSize.height)
    }

    /// 暗遮罩 + 选区挖洞（evenodd；选区外 0.55 黑）
    private var dimMask: some View {
        Canvas { context, size in
            let bounds = CGRect(origin: .zero, size: size)
            var path = Path(bounds)
            // 选区（窗口内坐标）
            let hole = CGRect(
                x: regionRect.minX - windowSwiftOrigin.x,
                y: regionRect.minY - windowSwiftOrigin.y,
                width: regionRect.width,
                height: regionRect.height
            ).intersection(bounds)
            // 圆角洞（3pt，与选区阶段 SelectionOverlayView.dimMask 一致）：
            // 此前 addRect 直角洞，选区时圆角、进编辑器突变直角
            path.addRoundedRect(in: hole, cornerSize: CGSize(width: 3, height: 3), style: .continuous)
            context.fill(path, with: .color(.black.opacity(0.55)), style: FillStyle(eoFill: true))
        }
    }

    private var statusHint: String {
        if let hoverHint { return hoverHint }
        if textInput != nil {
            return "Enter 换行 · ⌘Enter 或点击空白确认 · Esc 取消"
        }
        if viewModel.selectedAnnotation != nil {
            return viewModel.currentTool == nil
                ? "已选中 · 拖动移动（⇧锁轴/⌥复制）· 边框/手柄拉伸（⇧等比）· ⌫ 删除 · 点空白取消"
                : "已选中 · 拖动移动 · 边框拉伸 · ⌫ 删除 · 空白继续画 \(viewModel.currentTool?.hint ?? "")"
        }
        if let tool = viewModel.currentTool {
            return "\(tool.hint) · 点标注可选中编辑 · 空白落笔 · 再次点击取消"
        }
        return "拖动空白移动 · 点选标注可编辑 · ⌘↩ 复制 · ⌘S 保存 · Esc 退出"
    }

    // MARK: - 截图区域移动/调整（步骤3：工具栏出现后区域仍可编辑）

    /// 截图区域手柄：画布四角 + 四边中点（白底彩边圆点 + 描边阴影，
    /// 任何背景下都完整清晰；点在边框线上，绘制层在 .clipped() 之外，
    /// 不再被裁半）。
    /// 纯视觉提示——拉伸热区 = 区域四边 8pt，由画布统一拖动手势判定
    /// （regionResizeAxes），拖空白 = 整体移动区域框
    private func canvasRegionHandles(size: CGSize) -> some View {
        let w = size.width, h = size.height
        let points: [(CGFloat, CGFloat)] = [
            (0, 0), (w / 2, 0), (w, 0),
            (0, h / 2), (w, h / 2),
            (0, h), (w / 2, h), (w, h),
        ]
        return ZStack {
            ForEach(0..<8, id: \.self) { i in
                Circle()
                    .fill(Color.white)
                    .frame(width: 8, height: 8)
                    .overlay {
                        Circle().strokeBorder(selectionBorderColor, lineWidth: 1.5)
                    }
                    // 深色描边阴影：亮色画面上也有轮廓（纯白点在白背景会消失）
                    .shadow(color: .black.opacity(0.55), radius: 1, x: 0, y: 0.5)
                    .position(x: points[i].0, y: points[i].1)
            }
        }
        .zIndex(9)
        .allowsHitTesting(false)
    }

    /// 起点是否落在区域边 8pt 热区内（返回要拉伸的边；nil = 非边缘）。
    /// 画布坐标 y 向下：minY = 上边、maxY = 下边（与标注 resize 手柄的
    /// .top/.bottom 语义一致——曾把上下两轴写反：拖上边动的是下边，
    /// "方位拖动不对/不跟手"的根因）
    private func regionResizeAxes(
        at point: CGPoint,
        size: CGSize
    ) -> (h: AnnotationViewModel.ResizeAxisH?, v: AnnotationViewModel.ResizeAxisV?)? {
        guard size.width > 0, size.height > 0 else { return nil }
        let tol: CGFloat = 8
        let nearMinX = point.x <= tol
        let nearMaxX = point.x >= size.width - tol
        let nearMinY = point.y <= tol
        let nearMaxY = point.y >= size.height - tol
        guard nearMinX || nearMaxX || nearMinY || nearMaxY else { return nil }
        return (
            h: nearMinX ? .leading : nearMaxX ? .trailing : nil,
            v: nearMinY ? .top : nearMaxY ? .bottom : nil
        )
    }

    /// 选中标注的边框环带（边线 ±6pt）：落在环带上返回要拉伸的轴，
    /// nil = 不在边上（内部 = 移动标注，外部 = 其它交互）。
    /// 与选区边框热区同语义——整条边可拖可提示，不止 8 个手柄点
    private func selectedAnnotationBorderAxes(
        at point: CGPoint,
        size: CGSize
    ) -> (h: AnnotationViewModel.ResizeAxisH, v: AnnotationViewModel.ResizeAxisV)? {
        guard size.width > 0, size.height > 0,
              let selected = viewModel.selectedAnnotation,
              viewModel.isResizable(selected) else { return nil }
        let rect = CGRect(
            x: selected.rect.minX * size.width,
            y: selected.rect.minY * size.height,
            width: selected.rect.width * size.width,
            height: selected.rect.height * size.height
        )
        let band: CGFloat = 8.5
        // 只认环带：外扩矩形内 且 内缩矩形外（内缩为空 = 标注太小，整块算环带）。
        // 带宽与手柄热区（9pt 点 + 4pt padding = ±8.5）对齐——手柄覆盖的
        // 每个点环带都给得出同款轴向光标
        guard rect.insetBy(dx: -band, dy: -band).contains(point),
              !rect.insetBy(dx: band, dy: band).contains(point) else { return nil }
        var h = AnnotationViewModel.ResizeAxisH.none
        var v = AnnotationViewModel.ResizeAxisV.none
        if abs(point.x - rect.minX) <= band { h = .leading }
        else if abs(point.x - rect.maxX) <= band { h = .trailing }
        if abs(point.y - rect.minY) <= band { v = .top }
        else if abs(point.y - rect.maxY) <= band { v = .bottom }
        guard h != .none || v != .none else { return nil }
        return (h, v)
    }

    /// 区域边/角拉伸（拖动中实时生效）：以起点快照 + 平移量算新框 →
    /// clamp 屏内 → 标注按内容锚定增量迁移 → regionRect 直接落盘。
    /// 区域框/圆点/遮罩洞/工具栏每步即时跟随（Snipaste 手感，
    /// 无"虚线预览 + 松手提交"的跳变）
    private func applyRegionResize(with translation: CGSize) {
        guard regionH != nil || regionV != nil else { return }
        let dx = translation.width
        let dy = translation.height
        var rect = regionDragOrigin
        let minSide: CGFloat = 16
        if regionH == .leading {
            let nx = min(regionDragOrigin.minX + dx, regionDragOrigin.maxX - minSide)
            rect.origin.x = nx
            rect.size.width = regionDragOrigin.maxX - nx
        } else if regionH == .trailing {
            rect.size.width = max(minSide, regionDragOrigin.maxX + dx - regionDragOrigin.minX)
        }
        if regionV == .top {
            let ny = min(regionDragOrigin.minY + dy, regionDragOrigin.maxY - minSide)
            rect.origin.y = ny
            rect.size.height = regionDragOrigin.maxY - ny
        } else if regionV == .bottom {
            rect.size.height = max(minSide, regionDragOrigin.maxY + dy - regionDragOrigin.minY)
        }
        // clamp 在窗口（屏）内：只收越界边，不缩合法框
        let screenSwift = CGRect(origin: windowSwiftOrigin, size: windowSwiftSize)
        if rect.minX < screenSwift.minX {
            rect.size.width = rect.maxX - screenSwift.minX // 左/上边越界：不能只挪原点，否则对边跟着外扩
            rect.origin.x = screenSwift.minX
        }
        if rect.maxX > screenSwift.maxX { rect.size.width = screenSwift.maxX - rect.minX }
        if rect.minY < screenSwift.minY {
            rect.size.height = rect.maxY - screenSwift.minY
            rect.origin.y = screenSwift.minY
        }
        if rect.maxY > screenSwift.maxY { rect.size.height = screenSwift.maxY - rect.minY }
        guard rect.width >= minSide, rect.height >= minSide else { return }
        guard abs(rect.minX - regionRect.minX) > 0.5
                || abs(rect.minY - regionRect.minY) > 0.5
                || abs(rect.width - regionRect.width) > 0.5
                || abs(rect.height - regionRect.height) > 0.5
        else { return }
        viewModel.migrateAnnotations(from: regionRect, to: rect)
        regionRect = rect
    }

    /// 区域拉伸结束收尾：清拉伸态；确实发生尺寸/位置变化才通知模块（供
    /// 贴图尺寸/导出基准跟随）。返回是否有实际变化
    @discardableResult
    private func endRegionResizeAndNotify() -> Bool {
        guard regionH != nil || regionV != nil else { return false }
        let origin = regionDragOrigin
        regionH = nil
        regionV = nil
        guard abs(regionRect.minX - origin.minX) > 1
                || abs(regionRect.minY - origin.minY) > 1
                || abs(regionRect.width - origin.width) > 1
                || abs(regionRect.height - origin.height) > 1
        else { return false }
        onRegionDidChange?(regionRect)
        return true
    }

    /// 鼠标抬起幂等收尾（DragGesture.onEnded 可能被 SwiftUI 丢弃，此兜底
    /// 保证任何抬起都清理残留拖动态——否则下一次拖动起手就撞上残留状态，
    /// 表现为"拖一次后拖不动/区域乱跳"）。onEnded 随后再执行同一逻辑时
    /// 各分支均为 no-op，不会重复通知模块。
    private func endAnyRegionDragOnMouseUp() {
        guard canvasPanStart != nil || regionH != nil || regionV != nil
            || annotationResizeAxes != nil || resizeOriginal != nil else { return }
        shotLog("mouseup 自愈：pan=\(canvasPanStart != nil) h=\(String(describing: regionH)) v=\(String(describing: regionV)) annotResize=\(annotationResizeAxes != nil)")
        if let panStart = canvasPanStart {
            canvasPanStart = nil
            if abs(regionRect.minX - panStart.minX) + abs(regionRect.minY - panStart.minY) > 1 {
                onRegionDidChange?(regionRect)
            }
        }
        endRegionResizeAndNotify()
        annotationDragID = nil
        annotationDragPoint = nil
        annotationResizeAxes = nil
        resizeOriginal = nil
        dragMouseAnchor = nil
    }

    /// 选区外 8pt 透明抓取带：贴边框**外侧**按住即可拖边调整——
    /// 之前只能从边框内侧 8pt 起手，外侧抓到没反应（"四周边框不好拖"）。
    /// 只处理框外热区；框内事件仍由画布手势负责。
    /// 悬停光标与画布内侧同款（边=↔/↕、角=斜向），提示整条边可拖
    private var regionResizeApron: some View {
        Color.clear
            .contentShape(Rectangle())
            .onContinuousHover { phase in
                switch phase {
                case .active(let location):
                    guard textInput == nil else { return }
                    let canvasPoint = CGPoint(x: location.x - 8, y: location.y - 8)
                    if let axes = regionResizeAxes(at: canvasPoint, size: canvasSize) {
                        // 外层 nil = 该轴不参与 → 映射为枚举 .none
                        Self.handleCursor(h: axes.h ?? .none, v: axes.v ?? .none).set()
                    }
                case .ended:
                    if textInput == nil { NSCursor.arrow.set() }
                @unknown default:
                    break
                }
            }
            .gesture(
                DragGesture(minimumDistance: 1)
                    .onChanged { value in
                        guard textInput == nil else { return }
                        if regionH == nil, regionV == nil, canvasPanStart == nil {
                            // 带坐标 → 画布坐标（带 = 画布外扩 8pt）
                            let canvasPoint = CGPoint(
                                x: value.startLocation.x - 8,
                                y: value.startLocation.y - 8
                            )
                            guard let axes = regionResizeAxes(at: canvasPoint, size: canvasSize) else { return }
                            regionH = axes.h
                            regionV = axes.v
                            regionDragOrigin = regionRect
                            dragMouseAnchor = NSEvent.mouseLocation
                        }
                        if regionH != nil || regionV != nil {
                            applyRegionResize(with: mouseDragDelta())
                        }
                    }
                    .onEnded { _ in
                        dragMouseAnchor = nil
                        endRegionResizeAndNotify()
                    }
            )
    }

    /// AppKit 全局鼠标增量 → SwiftUI 全局增量（y 轴翻转，随 1:1 跟手）
    private func mouseDragDelta() -> CGSize {
        guard let anchor = dragMouseAnchor else { return .zero }
        let mouse = NSEvent.mouseLocation
        return CGSize(width: mouse.x - anchor.x, height: -(mouse.y - anchor.y))
    }

    /// 画布内悬停光标：
    /// - 区域角 → 斜向双头箭头（与拉伸方向一致；macOS 无内置斜向 resize，
    ///   用自绘 DiagonalCursor）
    /// - 区域边 → 标准 ↔ / ↕
    /// - 无工具空白 → 四向移动光标（整个区域可拖走）；拖住时闭合抓手
    /// - 工具激活 → 十字；文字输入中不动（字段编辑器自管 I-beam）
    private func updateCanvasCursor(at location: CGPoint, in size: CGSize) {
        guard textInput == nil else { return }
        // 标注手柄拖拽中：指针可能已滑出手柄视图，保持手柄光标不闪变
        if resizeOriginal != nil { return }
        // 拖动进行中（移动区域框/拖标注）：闭合抓手——"抓住了"的触觉反馈
        if canvasPanStart != nil || annotationDragID != nil {
            logCursor("closedHand")
            NSCursor.closedHand.set()
            return
        }
        // 选中标注的边框环带（选择/工具态均生效——工具粘滞下画完即想调
        // 大小是常态，不该先切回选择模式）：整边拉伸光标，角=斜向、
        // 边中段=↔/↕，整条边都有提示（不止 8 个手柄点）。光标一律按
        // 指针几何位置算——手柄视图的方形热区相邻会重叠，谁在上层谁
        // 说了算就会"角/中点打架"（角盖中点→边中段变斜向，反之亦然）
        if let axes = selectedAnnotationBorderAxes(at: location, size: size) {
            logCursor("border h=\(axes.h) v=\(axes.v)")
            Self.handleCursor(h: axes.h, v: axes.v).set()
            return
        }
        let overAnnotation = hoverAnnotationID != nil
        if viewModel.currentTool != nil {
            // 工具态画布内一律落笔十字——边缘 8pt 在工具态是画布不是
            // 拉伸热区（拖动=画标注）；区域拉伸走无工具态边缘/外扩带
            logCursor(overAnnotation ? "openHand(annot)" : "crosshair(tool)")
            if overAnnotation { NSCursor.openHand.set() } else { NSCursor.crosshair.set() }
            return
        }
        // 标注本体上（无工具）：张开抓手——可点选、按住即拖
        if overAnnotation {
            logCursor("openHand(body)")
            NSCursor.openHand.set()
            return
        }
        let tol: CGFloat = 8
        let nearMinX = location.x <= tol
        let nearMaxX = location.x >= size.width - tol
        let nearMinY = location.y <= tol
        let nearMaxY = location.y >= size.height - tol
        if nearMinX || nearMaxX || nearMinY || nearMaxY {
            if (nearMinX || nearMaxX) && (nearMinY || nearMaxY) {
                // 左上/右下角拉伸沿 ↖↘ 对角线；右上/左下沿 ↗↙
                if nearMinX == nearMinY {
                    logCursor("regionCorner nwse")
                    DiagonalCursor.nwse.set()
                } else {
                    logCursor("regionCorner nesw")
                    DiagonalCursor.nesw.set()
                }
            } else if nearMinX || nearMaxX {
                logCursor("regionEdge lr")
                NSCursor.resizeLeftRight.set()
            } else {
                logCursor("regionEdge ud")
                NSCursor.resizeUpDown.set()
            }
        } else {
            // 区域内空白（无工具）：任何位置都可拖动——四向移动光标
            logCursor("fourWay")
            DiagonalCursor.fourWayMove.set()
        }
    }

    /// 光标决策日志（去重：决策变化才写，诊断用）
    @State private var lastCursorLog = ""
    private func logCursor(_ decision: String) {
        if decision != lastCursorLog {
            lastCursorLog = decision
            shotLog("cursor: \(decision)")
            #if DEBUG
            // 自检探针：hover 活着的信号
            ScreenshotModule.debugProbeCursorLogs += 1
            #endif
        }
    }

    // MARK: - 文本输入浮层（多行：Enter 换行，⌘Enter/点击别处确认，Esc 取消）

    /// 开启文字输入（归一化位置）
    private func openTextInput(at point: CGPoint?) {
        guard let point else { return }
        textInputPosition = point
        textInput = ""
        editingTextID = nil
        DispatchQueue.main.async { textFocused = true }
    }

    /// 双击文字标注 → 原位重开输入框编辑（内容回填，确认后更新标注）
    private func beginEditTextEditing(_ annotation: Annotation) {
        guard case .text(let existing) = annotation.kind else { return }
        // 有未确认草稿先提交（非文字工具下双击进编辑时，旧草稿不上画布
        // 就会被下面 textInput = existing 直接覆盖丢弃）
        if textInput != nil {
            commitTextInput()
        }
        editingTextID = annotation.id
        textInput = existing
        // 输入框锚到标注左上角（两者同用归一化坐标）
        textInputPosition = CGPoint(x: annotation.rect.minX, y: annotation.rect.minY)
        DispatchQueue.main.async { textFocused = true }
    }

    /// 确认当前文字输入（⌘Enter / 点击别处时调用）：
    /// 双击编辑态 = 更新既有标注（清空文字 = 删除）；否则新建。
    /// 非 private：EditorCompletion 的导出动作（复制/保存/贴图/OCR）
    /// 开头也要先提交草稿——点工具栏按钮 = 点击别处，语义一致
    func commitTextInput() {
        let editingID = editingTextID
        let text = textInput?.trimmingCharacters(in: .whitespacesAndNewlines)
        let position = textInputPosition
        editingTextID = nil
        textInput = nil
        textInputPosition = nil
        guard let text, let position else { return }
        if let editingID {
            viewModel.updateText(editingID, to: text, canvasSize: canvasSize)
        } else if !text.isEmpty {
            viewModel.addText(text, at: position, canvasSize: canvasSize)
        }
        // 工具常驻：文字确认后保持文字工具（连续放多处文字不重选工具）
    }

    private func textEntryField(text: String, position: CGPoint, geometrySize: CGSize) -> some View {
        let fontSize = max(13, viewModel.effectiveLineWidth * 5)
        let fillColor = viewModel.effectiveFillColor
        return TextEditor(text: $textInput ?? "")
            .font(.system(size: fontSize, weight: viewModel.effectiveTextBold ? .bold : .regular))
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
                // 文字输入的焦点环：截图模块色（与选区边框 / 工具栏同源）
                RoundedRectangle(cornerRadius: 5)
                    .strokeBorder(ModuleIdentity.screenshot.dark.halo.opacity(0.9), lineWidth: 1.5)
            }
            .focused($textFocused)
            // 左上角对齐落点（.position 给的是中心）：提交后的文字从落点起排，
            // 输入框也该从那儿开始。此前把落点直接当中心——输入框比落点偏左约
            // 110pt、偏上约 27pt，文字一提交就往右下跳；双击重编辑时框也压不住原文字
            .position(
                x: min(max(114, position.x * geometrySize.width + 112), geometrySize.width - 114),
                y: min(position.y * geometrySize.height + 1 + (fontSize + 38) / 2,
                      geometrySize.height - (fontSize + 38) / 2)
            )
    }

    // MARK: - 坐标

    func normalize(_ point: CGPoint, in size: CGSize) -> CGPoint {
        guard size.width > 0, size.height > 0 else { return .zero }
        return CGPoint(x: point.x / size.width, y: point.y / size.height)
    }

    func denormalize(_ point: CGPoint, _ size: CGSize) -> CGPoint {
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

extension ScreenshotEditorView {
    /// 手柄/区域边缘的拉伸光标：角 = 斜向双头箭头（轴向对角），
    /// 边中点 = ↔/↕（`.none` = 该轴不参与）
    static func handleCursor(
        h: AnnotationViewModel.ResizeAxisH,
        v: AnnotationViewModel.ResizeAxisV
    ) -> NSCursor {
        if h != .none, v != .none {
            return (h == .leading) == (v == .top)
                ? DiagonalCursor.nwse
                : DiagonalCursor.nesw
        }
        if h != .none { return .resizeLeftRight }
        return .resizeUpDown
    }
}

/// 斜向拉伸光标：macOS 只内置水平/垂直 resize（↔/↕），四角需要沿
/// 45° 对角线的双头箭头（Snipaste/设计工具惯例）。自绘黑芯白晕双头箭头
/// 并整体旋转 ±45°，与系统 resize 光标同一视觉语言
enum DiagonalCursor {
    /// ↖↘（左上/右下角）：y-up 画布上 -45° 把水平双头箭头转到西北-东南
    static let nwse = make(rotation: -45)
    /// ↗↙（右上/左下角）：+45°（逆时针）转到东北-西南
    static let nesw = make(rotation: 45)

    private static func make(rotation: CGFloat) -> NSCursor {
        let side: CGFloat = 24
        let image = NSImage(size: NSSize(width: side, height: side))
        image.lockFocus()
        defer { image.unlockFocus() }

        let transform = NSAffineTransform()
        transform.translateX(by: side / 2, yBy: side / 2)
        transform.rotate(byDegrees: rotation)
        transform.concat()

        let half: CGFloat = 8.5 // 箭头总半长（pt）
        let shaft: CGFloat = 2.4
        let headW: CGFloat = 6
        let headL: CGFloat = 5

        func shaftRect(grow: CGFloat) -> NSRect {
            NSRect(
                x: -half + headL,
                y: -shaft / 2 - grow / 2,
                width: (half - headL) * 2,
                height: shaft + grow
            )
        }
        func headPath(dir: CGFloat, grow: CGFloat) -> NSBezierPath {
            let path = NSBezierPath()
            path.move(to: NSPoint(x: dir * half, y: 0))
            path.line(to: NSPoint(x: dir * (half - headL), y: headW / 2 + grow))
            path.line(to: NSPoint(x: dir * (half - headL), y: -headW / 2 - grow))
            path.close()
            return path
        }
        // 白晕垫底（深浅背景都清晰），黑芯叠上——与系统光标同款画法
        NSColor.white.setFill()
        NSBezierPath(rect: shaftRect(grow: 2.2)).fill()
        headPath(dir: 1, grow: 1.6).fill()
        headPath(dir: -1, grow: 1.6).fill()
        NSColor.black.setFill()
        NSBezierPath(rect: shaftRect(grow: 0)).fill()
        headPath(dir: 1, grow: 0).fill()
        headPath(dir: -1, grow: 0).fill()

        return NSCursor(image: image, hotSpot: NSPoint(x: side / 2, y: side / 2))
    }
}

extension DiagonalCursor {
    /// 四向移动光标（↔↕ 四头箭 + 中心点）：SDK 无 NSCursor.move，
    /// 自绘同款语义——区域内悬停提示"整个区域可拖走"
    static let fourWayMove: NSCursor = {
        let side: CGFloat = 24
        let image = NSImage(size: NSSize(width: side, height: side))
        image.lockFocus()
        defer { image.unlockFocus() }
        let c = side / 2

        func draw(grow: CGFloat, color: NSColor) {
            color.setFill()
            // 中心十字杆
            NSBezierPath(rect: NSRect(x: c - 5.5, y: c - 1.2 - grow / 2, width: 11, height: 2.4 + grow)).fill()
            NSBezierPath(rect: NSRect(x: c - 1.2 - grow / 2, y: c - 5.5, width: 2.4 + grow, height: 11)).fill()
            // 四个箭头
            for (dx, dy) in [(1.0, 0.0), (-1.0, 0.0), (0.0, 1.0), (0.0, -1.0)] {
                let tip = NSPoint(x: c + dx * 9, y: c + dy * 9)
                let base1 = NSPoint(x: c + dx * 4 + dy * 2.8 + dy * grow, y: c + dy * 4 + dx * 2.8 + dx * grow)
                let base2 = NSPoint(x: c + dx * 4 - dy * 2.8 - dy * grow, y: c + dy * 4 - dx * 2.8 - dx * grow)
                let p = NSBezierPath()
                p.move(to: tip)
                p.line(to: base1)
                p.line(to: base2)
                p.close()
                p.fill()
            }
        }
        draw(grow: 1.6, color: .white)
        draw(grow: 0, color: .black)
        return NSCursor(image: image, hotSpot: NSPoint(x: c, y: c))
    }()
}

/// 美化预览环：外矩形卡片（与导出成图同形）挖出内容洞（even-odd 填充
/// 即洞）。洞内透出下层冻结帧 = 截图内容，内洞圆角 = 导出图片圆角
private struct BeautifyPreviewRing: Shape {
    let innerSize: CGSize
    let innerRadius: CGFloat

    func path(in rect: CGRect) -> Path {
        var path = Path()
        path.addRect(rect)
        let inner = CGRect(
            x: rect.midX - innerSize.width / 2,
            y: rect.midY - innerSize.height / 2,
            width: innerSize.width,
            height: innerSize.height
        )
        path.addRoundedRect(
            in: inner,
            cornerSize: CGSize(width: innerRadius, height: innerRadius),
            style: .continuous
        )
        return path
    }
}
