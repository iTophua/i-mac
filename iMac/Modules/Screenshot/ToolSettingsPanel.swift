import AppKit
import SwiftUI

// MARK: - 步骤4 工具样式内联面板：颜色 / 线型 / 粗细 / 序号 / 填充
//
// hover 工具按钮右侧 ▸ 三角弹出；系统级联菜单两种 API 在 hover 会话下
// submenu 均不展开，改为自绘面板，交互完全可控。
// 主体见 ScreenshotEditorView.swift；三角触发入口见 EditorToolbar.swift。

extension ScreenshotEditorView {
    static let settingsPanelWidth: CGFloat = 320

    /// 常用颜色（带名字）
    private static let colorOptions: [(name: String, color: NSColor)] = [
        ("红色", .systemRed), ("橙色", .systemOrange), ("黄色", .systemYellow),
        ("绿色", .systemGreen), ("蓝色", .systemBlue), ("紫色", .systemPurple),
        ("黑色", .black), ("白色", .white),
    ]

    /// 粗细档位
    private static let weightOptions: [CGFloat] = [2, 4, 7, 11]

    /// 面板定位：ScreenshotEditorView 内以窗口坐标 .position 放置
    /// （settingsPanelCenterX/Y：叠工具栏上方、水平对齐触发三角）

    /// 三角与面板之间的移动间隙去抖关闭
    func scheduleSettingsDismiss() {
        settingsDismissTask?.cancel()
        settingsDismissTask = Task { @MainActor in
            try? await Task.sleep(nanoseconds: 180_000_000)
            guard !Task.isCancelled else { return }
            if settingsTool != nil && !settingsChevronHover && !settingsPanelHover {
                withAnimation(.easeOut(duration: 0.12)) { settingsTool = nil }
            }
        }
    }

    func toolSettingsPanel(for tool: AnnotationViewModel.Tool) -> some View {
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
        // 同工具栏：不用 material（macOS 材质无视 light 环境、透暗遮罩），
        // 用不透明白底保证悬在暗遮罩上依然浅色可读
        .background(Color.white.opacity(0.97), in: RoundedRectangle(cornerRadius: 12))
        .overlay {
            RoundedRectangle(cornerRadius: 12).strokeBorder(Color.black.opacity(0.08))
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
        // 与工具栏一致：悬在暗遮罩上时仍保持浅色可读
        .environment(\.colorScheme, .light)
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

    // MARK: - 面板基础件

    private func isColorSelected(_ paletteColor: NSColor) -> Bool {
        Color(nsColor: viewModel.effectiveColor) == Color(nsColor: paletteColor)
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
}
