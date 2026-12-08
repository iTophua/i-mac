import AppKit
import SwiftUI

// MARK: - 步骤3-4 编辑工具栏：区域确定后自动出现，标注工具 + 撤销/清除 + 完成动作
//
// 主体见 ScreenshotEditorView.swift；样式内联面板见 ToolSettingsPanel.swift。

extension ScreenshotEditorView {
    /// 工具条（右下角固定常驻，纯图标 + hover/help 提示；样式走内联面板）
    var toolbar: some View {
        // themedPanel 挂在 toolbar 外壳上，需经内层 AppThemeReader 读取注入的
        // .screenshot 调色板与动效档（写在 ScreenshotEditorView 上会读到 defaultValue）
        AppThemeReader { palette, expressive in
            HStack(spacing: DS.Space.s1) {
                // 标注工具组（首位"选择模式"= 无工具态：不落笔，只点选/
                // 拖动/删除标注、拖空白移动区域。选择能力已融合进各工具
                //（工具态点/拖标注=选中编辑，空白落笔），此按钮用于纯改图；
                // 再次点击已选中工具取消；选中工具/对应类型标注时，
                // 按钮右侧出现 ▸ 级联设置入口）
                toolGroup(palette: palette) {
                    selectModeButton(palette: palette)
                    ForEach(AnnotationViewModel.Tool.allCases, id: \.rawValue) { tool in
                        HStack(spacing: 0) {
                            toolButton(tool, palette: palette)
                            // 马赛克/模糊也要有 ▸：面板里有「强度」一行，此前这两个
                            // 工具不显示入口，强度永远调不到
                            if propertyContextTool == tool {
                                toolStyleChevron(for: tool)
                            }
                        }
                    }
                }
                // 选中高亮胶囊在工具按钮之间滑动：动画挂整组——matchedGeometry 的
                // 插入 / 移除要落在同一个动画事务里
                .animation(expressive ? DS.Motion.glide : nil, value: viewModel.currentTool)

                groupDivider

                // 撤销重做组；清除全部=橡皮图标，仅在已有标注时出现
                //（空画布常驻一个"清除"只占位无意义）
                toolGroup(palette: palette) {
                    toolbarIcon("arrow.uturn.backward", help: "撤销 (⌘Z)", palette: palette) { viewModel.undo() }
                        .foregroundStyle(viewModel.canUndo ? .primary : .tertiary)
                    toolbarIcon("arrow.uturn.forward", help: "重做 (⇧⌘Z)", palette: palette) { viewModel.redo() }
                        .foregroundStyle(viewModel.canRedo ? .primary : .tertiary)
                    if !viewModel.annotations.isEmpty {
                        toolbarIcon("eraser", help: "清除全部标注", palette: palette) {
                            viewModel.clearAnnotations()
                        }
                        .foregroundStyle(Color.red.opacity(0.8))
                    }
                }

                groupDivider

                // 长截图 / 录屏：截图热键一个入口覆盖两个功能——选区（可先在编辑器里
                // 调整）确定后从这里发起，不必另记入口
                toolGroup(palette: palette) {
                    toolbarButton(help: "长截图 · 自动滚动拼接当前区域，拼完回到编辑器", palette: palette) {
                        scrollCaptureAction()
                    } label: {
                        // 自绘：SF Symbols 里没有合用的「竖向选框 + 下箭头」（见 LongScreenshotIcon）
                        LongScreenshotIcon()
                    }
                    toolbarIcon("record.circle", help: "录屏 · 录制当前区域（含系统声音）", palette: palette) {
                        recordAction()
                    }
                }

                groupDivider

                // 动作组（纯图标，hover 即时提示；复制在最末=最高频动作）
                toolGroup(palette: palette) {
                    toolbarIcon("square.and.arrow.down", help: "保存（PNG / JPEG）(⌘S)", palette: palette) {
                        saveAction()
                    }
                    toolbarIcon("pin", help: "直接钉在屏幕上置顶显示 (⌘P)", palette: palette) {
                        pinAction()
                    }
                    // D1 美化导出开关（面板随开关出现在工具栏上方）
                    toolbarIcon(
                        "wand.and.stars",
                        help: "美化导出 · 渐变背景/边距/圆角/阴影（作用于复制·保存·贴图）",
                        tint: beautifyOn ? Color.accentColor : .primary,
                        palette: palette
                    ) {
                        withAnimation(.easeInOut(duration: 0.12)) { beautifyOn.toggle() }
                    }
                    toolbarIcon(
                        "text.viewfinder",
                        help: ocrActive
                            ? "退出文字识别（Esc）· 图中可直接拖选文字"
                            : "识别截图中的文字（图内高亮取词·可拖选/右键复制）",
                        disabled: ocrRunning,
                        tint: ocrActive ? Color.accentColor : .primary,
                        palette: palette
                    ) {
                        ocrAction()
                    }
                    toolbarIcon("xmark", help: "退出截图 (Esc / 右键)", tint: .red, palette: palette) {
                        shotLog("✕ 按钮点击：onDismiss 即将调用")
                        onDismiss()
                    }
                    // 最高频动作 = 主按钮：模块色渐变胶囊 + 同色光晕
                    toolbarButton(help: "复制到剪贴板 (⌘↩ / Enter)", prominent: true, palette: palette) {
                        shotLog("toolbar：复制按钮点击")
                        copyAction()
                    } label: {
                        Image(systemName: "doc.on.doc")
                            .font(.system(size: 13))
                    }
                }
            }
        }
        .padding(.horizontal, DS.Space.s2)
        .padding(.vertical, 4)
        // 主题外壳（截图模块的浅色面孔）：墨纸底 + 品红色晕 + 发光描边，顺带
        // 把模块色注入子树（选中工具 / 开关态图标 / 焦点环跟着变品红）。
        // 不用 material：macOS 的材质只采样背后像素亮度、**无视
        // .colorScheme(.light)**——工具栏底下常垫 0.55 暗遮罩，材质再亮也透出
        // 暗色（"工具栏发暗"的根因）；绘制的实色底 + 浅色环境，任何背景上都
        // 一眼可读。色晕压到半档以下：小浮岛整个落在色晕最浓的顶部
        .themedPanel(.screenshot, chrome: .float, breathing: false, radius: DS.Radius.card, haloStrength: 0.45)
        // 浮岛：宽度只包内容，由主体的 .position 以选区下方锚点居中定位
        // （旧版 maxWidth: .infinity + trailing 在全屏窗口下会把岛推到
        // 屏幕右缘——工具栏"位置不对"的根因）
        .onGeometryChange(for: CGSize.self) { proxy in
            proxy.size
        } action: { size in
            toolbarSize = size
        }
        // 工具栏固定浅色外观：它常悬在 0.55 暗遮罩上，深色材质会把黑底透出
        // 显得发暗——强制 light 后材质呈亮白、图标自动转深色，对比清晰
        .environment(\.colorScheme, .light)
    }

    private var groupDivider: some View {
        Capsule()
            .fill(DS.hairline)
            .frame(width: 1, height: 20)
    }

    private func toolGroup<Content: View>(palette: AppPalette, @ViewBuilder _ content: () -> Content) -> some View {
        HStack(spacing: -4) {
            // 负间距 + 按钮命中框 32 宽（原 28）：命中区互叠 4pt 且布局
            // 总宽不变（32-4 == 28+4）——点击范围扩大，工具栏/图标视觉
            // 尺寸零变化（重叠缝的点击归右钮/上层视图）
            content()
        }
        .padding(.horizontal, DS.Space.s1)
        .padding(.vertical, 2)
        // 分组 = 浮在色晕上的纸片（主题卡片：浅底 + 发丝描边）
        .background {
            Capsule()
                .fill(palette.cardFill)
                .overlay { Capsule().strokeBorder(palette.cardBorder, lineWidth: 1) }
        }
    }

    private func toolbarIcon(_ icon: String, help: String, disabled: Bool = false, tint: Color = .primary, palette: AppPalette, action: @escaping () -> Void) -> some View {
        toolbarButton(help: help, disabled: disabled, tint: tint, palette: palette, action: action) {
            Image(systemName: icon)
                .font(.system(size: 13))
        }
    }

    /// 工具栏按钮的公共部分（着色 / 命中区 / hover 提示）；图标由调用方给。
    /// prominent = 主按钮（模块色渐变胶囊 + 白色图标）
    private func toolbarButton<Label: View>(
        help: String,
        disabled: Bool = false,
        tint: Color = .primary,
        prominent: Bool = false,
        palette: AppPalette,
        action: @escaping () -> Void,
        @ViewBuilder label: () -> Label
    ) -> some View {
        Button {
            #if DEBUG
            ScreenshotModule.debugProbeButtonClicks[help, default: 0] += 1
            #endif
            action()
        } label: {
            label()
                .foregroundStyle(disabled ? AnyShapeStyle(Color.primary.opacity(0.35)) : AnyShapeStyle(prominent ? Color.white : tint))
                // 命中区 32×30（原 26×24 太小易点偏；40×34 又让图标间距
                // 视觉过宽——取中），图标居中
                .frame(width: 32, height: 30)
                .background {
                    if prominent {
                        Capsule()
                            .fill(LinearGradient(colors: palette.gradient, startPoint: .top, endPoint: .bottom))
                            .shadow(color: palette.halo.opacity(0.5), radius: 7, y: 2)
                            .padding(.horizontal, 3)
                            .padding(.vertical, 4)
                    }
                }
                .contentShape(Rectangle())
        }
        // 悬停薄底 + 按压回弹（主按钮自带底色，不再叠悬停底）
        .buttonStyle(ShotToolbarButtonStyle(highlightOnHover: !prominent))
        .disabled(disabled)
        #if DEBUG
        .background {
            GeometryReader { geo in
                Color.clear.onGeometryChange(for: CGRect.self) { proxy in
                    proxy.frame(in: .named("editor"))
                } action: { frame in
                    ScreenshotModule.debugProbeButtonFrames[help] = frame
                }
            }
        }
        #endif
        // 不用 .help（系统 tooltip 延迟长、跟着鼠标漂）——说明统一走
        // 工具栏下方的即时提示条（hoverHint）
        .onHover { hovering in
            if help.contains("复制") {
                shotLog("hover 复制按钮：\(hovering)（hover 是否到达按钮的诊断）")
            }
            #if DEBUG
            if hovering {
                ScreenshotModule.debugProbeButtonHovers[help, default: 0] += 1
            }
            #endif
            hoverHint = hovering ? help : nil
        }
    }

    /// 选择/移动模式按钮（无工具态）：点选标注 → 拖动/调大小/✕删除。
    /// 选中态 = 滑动高亮胶囊 + 图标染模块色（与右侧各工具同一套）
    private func selectModeButton(palette: AppPalette) -> some View {
        let isSelected = viewModel.currentTool == nil
        return Button {
            viewModel.selectTool(nil)
        } label: {
            toolHighlightBackground(isSelected: isSelected, palette: palette) {
                Image(systemName: "cursorarrow.click")
                    .font(.system(size: 13))
                    .foregroundStyle(isSelected ? Color.accentColor : Color.primary)
            }
        }
        .buttonStyle(ShotToolbarButtonStyle(highlightOnHover: false))
        .onHover { hovering in
            hoverHint = hovering ? "选择模式 · 不落笔 · 点选标注 · 拖空白移动截图" : nil
        }
    }

    /// 工具按钮的选中高亮：模块色薄底 + 描边的胶囊，在工具之间滑过去
    ///（matchedGeometry，动画挂在整个工具组上）。
    /// contentShape 必须：否则可点/hover 区域只有图标字形像素（SF Symbol
    /// 线条），周边点击无效、hover 串到相邻按钮
    private func toolHighlightBackground<Content: View>(
        isSelected: Bool,
        palette: AppPalette,
        @ViewBuilder _ content: () -> Content
    ) -> some View {
        content()
            .frame(width: 32, height: 28)
            .background {
                if isSelected {
                    Capsule()
                        .fill(palette.halo.opacity(0.18))
                        .overlay { Capsule().strokeBorder(palette.halo.opacity(0.55), lineWidth: 1) }
                        .padding(.horizontal, 1)
                        .padding(.vertical, 1)
                        .matchedGeometryEffect(id: "shot-tool-highlight", in: shotToolHighlight)
                }
            }
            .contentShape(Rectangle())
    }

    private func toolButton(_ tool: AnnotationViewModel.Tool, palette: AppPalette) -> some View {
        let isSelected = viewModel.currentTool == tool
        let numberColor = Color(nsColor: viewModel.style(for: .number).color)
        return Button {
            #if DEBUG
            ScreenshotModule.debugProbeButtonClicks[tool.hint, default: 0] += 1
            #endif
            // 再次点击已选中工具 → 取消选中（回到无工具的选择模式）
            viewModel.selectTool(isSelected ? nil : tool)
        } label: {
            toolHighlightBackground(isSelected: isSelected, palette: palette) {
                switch tool {
                case .number:
                    // 序号圆片：选中态由滑动高亮胶囊表达（不再另加 accent 外圈）
                    Text("\(viewModel.nextNumber)")
                        .font(.caption.bold())
                        .frame(width: 18, height: 18)
                        .background(Circle().fill(numberColor))
                        .foregroundStyle(.white)
                case .stamp:
                    // C5：Emoji 按钮直接显示当前表情
                    Text(viewModel.style(for: .stamp).stampEmoji)
                        .font(.system(size: 14))
                case .text:
                    // 标注工具惯例的 T 字图标
                    Text("T")
                        .font(.system(size: 14, weight: .bold))
                        .foregroundStyle(isSelected ? Color.accentColor : Color.primary)
                case .blur:
                    Image(systemName: "drop.fill")
                        .font(.system(size: 13))
                        .foregroundStyle(isSelected ? Color.accentColor : Color.primary)
                default:
                    Image(systemName: tool.symbolName)
                        .font(.system(size: 13))
                        .foregroundStyle(isSelected ? Color.accentColor : Color.primary)
                }
            }
        }
        .buttonStyle(ShotToolbarButtonStyle(highlightOnHover: false))
        .onHover { hovering in
            #if DEBUG
            if hovering {
                ScreenshotModule.debugProbeButtonHovers[tool.hint, default: 0] += 1
            }
            #endif
            hoverHint = hovering ? tool.hint + " · 再次点击取消" : nil
        }
        #if DEBUG
        .background {
            GeometryReader { geo in
                Color.clear.onGeometryChange(for: CGRect.self) { proxy in
                    proxy.frame(in: .named("editor"))
                } action: { frame in
                    ScreenshotModule.debugProbeButtonFrames[tool.hint] = frame
                }
            }
        }
        #endif
    }

    // MARK: - 工具设置入口（内联面板见 ToolSettingsPanel.swift）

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
            case .spotlight: return .spotlight
            case .stamp: return .stamp
            }
        }
        return viewModel.currentTool
    }

    /// 样式提示前缀：作用于选中标注 / 作用于新标注
    private func styleTargetHint(_ text: String) -> String {
        viewModel.selectedAnnotation != nil ? "选中标注 · \(text)" : text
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
            .background(
                GeometryReader { geo in
                    Color.clear.preference(
                        key: ChevronFramePreference.self,
                        value: [tool: geo.frame(in: .named("editor"))]
                    )
                }
            )
    }
}

/// 各工具三角在编辑器坐标系（"editor"）的 frame（面板水平定位用）
struct ChevronFramePreference: PreferenceKey {
    static var defaultValue: [AnnotationViewModel.Tool: CGRect] = [:]

    static func reduce(value: inout [AnnotationViewModel.Tool: CGRect], nextValue: () -> [AnnotationViewModel.Tool: CGRect]) {
        value.merge(nextValue(), uniquingKeysWith: { $1 })
    }
}

/// 「长截图」图标（自绘）：竖向选框 + 向下的箭头，选框下半截是虚线——画面还在
/// 往下续。SF Symbols 里没有合用的：arrow.down.square 是方的，挨着「保存」读作
/// 下载；arrow.up.arrow.down 读作排序/滚动条；doc 系列读作文档。
/// 造型按 16×16 画、线宽 1.3，和 13pt 的 SF Symbol 一个粗细；颜色跟随前景色
struct LongScreenshotIcon: View {
    /// 造型边长（点）。16 时线宽 1.3
    var side: CGFloat = 16

    var body: some View {
        let k = side / 16
        let paths = Self.paths(scale: k)
        let solid = StrokeStyle(lineWidth: 1.3 * k, lineCap: .round, lineJoin: .round)
        let dashed = StrokeStyle(lineWidth: 1.3 * k, lineCap: .round, lineJoin: .round, dash: [1.7 * k, 1.5 * k])
        ZStack {
            paths.top.stroke(style: solid)
            paths.bottom.stroke(style: dashed)
            paths.arrow.stroke(style: solid)
        }
        .frame(width: side, height: side)
        .accessibilityLabel("长截图")
    }

    /// 三段笔画（按 16×16 的造型坐标，乘 k 缩放）
    private static func paths(scale k: CGFloat) -> (top: Path, bottom: Path, arrow: Path) {
        func p(_ x: CGFloat, _ y: CGFloat) -> CGPoint { CGPoint(x: x * k, y: y * k) }
        // 选框：x 3.25…12.75、y 1.25…14.75，圆角 2；上下两段在 y = 10.5 接上
        var top = Path()
        top.move(to: p(3.25, 10.5))
        top.addLine(to: p(3.25, 3.25))
        top.addQuadCurve(to: p(5.25, 1.25), control: p(3.25, 1.25))
        top.addLine(to: p(11.0, 1.25))
        top.addQuadCurve(to: p(12.75, 3.25), control: p(12.75, 1.25))
        top.addLine(to: p(12.75, 10.5))
        var bottom = Path()
        bottom.move(to: p(12.75, 10.5))
        bottom.addLine(to: p(12.75, 12.75))
        bottom.addQuadCurve(to: p(11.0, 14.75), control: p(12.75, 14.75))
        bottom.addLine(to: p(5.25, 14.75))
        bottom.addQuadCurve(to: p(3.25, 12.75), control: p(3.25, 14.75))
        bottom.addLine(to: p(3.25, 10.5))
        var arrow = Path()
        arrow.move(to: p(8, 5.2))
        arrow.addLine(to: p(8, 11.2))
        arrow.move(to: p(5.7, 8.9))
        arrow.addLine(to: p(8, 11.2))
        arrow.addLine(to: p(10.3, 8.9))
        return (top, bottom, arrow)
    }
}

// MARK: - 工具栏按钮的悬停 / 按压反馈

/// 截图工具栏按钮：悬停叠一层模块色薄底、按下缩到 0.88 松手回弹。
/// 标签的着色 / 尺寸 / 命中区全由调用方决定，这里只叠反馈
struct ShotToolbarButtonStyle: ButtonStyle {
    /// 选中态自带高亮胶囊的按钮（工具按钮）关掉悬停底，免得两层叠色
    var highlightOnHover = true

    func makeBody(configuration: Configuration) -> some View {
        // macOS 的 ButtonStyleConfiguration 不是泛型，标签以闭包传进带状态的子视图
        ShotToolbarButtonBody(
            isPressed: configuration.isPressed,
            highlightOnHover: highlightOnHover
        ) {
            configuration.label
        }
    }
}

private struct ShotToolbarButtonBody<Label: View>: View {
    let isPressed: Bool
    let highlightOnHover: Bool
    @ViewBuilder let label: () -> Label
    @State private var hovering = false
    @Environment(\.appPalette) private var palette
    @Environment(\.dsExpressive) private var expressive

    var body: some View {
        label()
            .background {
                if highlightOnHover {
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .fill(palette.halo.opacity(hovering ? 0.14 : 0))
                }
            }
            .scaleEffect(isPressed && expressive ? 0.88 : 1)
            .animation(DS.Motion.quick, value: hovering)
            .animation(isPressed ? DS.Motion.quick : DS.Motion.lively, value: isPressed)
            .onHover { hovering = $0 }
    }
}
