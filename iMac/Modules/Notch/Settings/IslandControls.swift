import SwiftUI

// MARK: - 分段控件

/// 灰胶囊轨道 + 蓝色胶囊选中块的分段控件（选中块在格间滑动）。
/// 选中块是饱和蓝的芯、上下渐隐的柔光药丸（对 NookX 实测复刻，见 `IslandTheme.segmentGradient`）。
/// 默认撑满一行等分；`fillsWidth: false` 时每格按文字自适应宽（筛选条那种）。
/// 带轨道时高 35、选中块 30；不带轨道（`showsTrack: false`）时选中块满高（预览的「紧凑态 / 展开态」28 那颗）
struct IslandSegmented<Option: Hashable, Label: View>: View {
    @Binding var selection: Option
    let options: [Option]
    var fillsWidth = true
    /// 画不画灰色的轨道（直接悬在面板上的那种分段不画，比如预览的「紧凑态 / 展开态」切换）
    var showsTrack = true
    var height: CGFloat = IslandTheme.Metric.segmentedHeight
    @ViewBuilder let label: (Option) -> Label

    @Namespace private var namespace
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var hovering: Option?

    var body: some View {
        HStack(spacing: 0) {
            ForEach(options, id: \.self) { option in
                segment(option)
            }
        }
        // 带轨道时选中块离轨道上下各 2.5、左右各不到 2；不带轨道时贴满
        .padding(.vertical, showsTrack ? 2.5 : 0)
        .padding(.horizontal, showsTrack ? 2 : 0)
        .frame(maxWidth: fillsWidth ? .infinity : nil)
        .frame(height: height)
        .background {
            if showsTrack {
                Capsule().fill(IslandTheme.Palette.track)
            }
        }
    }

    private func segment(_ option: Option) -> some View {
        let isSelected = option == selection
        let pillHeight = showsTrack ? height - 5 : height
        return Button {
            guard !isSelected else { return }
            withAnimation(reduceMotion ? nil : .smooth(duration: 0.24)) {
                selection = option
            }
        } label: {
            label(option)
                .font(IslandTheme.Typography.segment)
                .foregroundStyle(isSelected ? IslandTheme.Palette.segmentText : (hovering == option ? IslandTheme.Palette.text.opacity(0.85) : IslandTheme.Palette.secondaryText))
                .lineLimit(1)
                .padding(.horizontal, fillsWidth ? 0 : 15)
                .frame(maxWidth: fillsWidth ? .infinity : nil)
                .frame(height: pillHeight)
                .background {
                    if isSelected {
                        Capsule()
                            .fill(IslandTheme.segmentGradient)
                            .matchedGeometryEffect(id: "selection", in: namespace)
                    }
                }
                .contentShape(Rectangle())
        }
        .buttonStyle(IslandPressStyle())
        .onHover { entered in
            // 从一格挪到相邻一格时退出的回调可能晚于进入：只有「离开的正是自己」才清掉
            if entered {
                hovering = option
            } else if hovering == option {
                hovering = nil
            }
        }
        .animation(.easeOut(duration: 0.12), value: hovering)
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }
}

extension IslandSegmented where Label == Text {
    init(selection: Binding<Option>, options: [Option], fillsWidth: Bool = true, titles: @escaping (Option) -> String) {
        self.init(selection: selection, options: options, fillsWidth: fillsWidth) { Text(titles($0)) }
    }
}

// MARK: - 滑杆

/// 蓝色点阵轨道 + 白色圆钮的滑杆。拖动实时生效；聚焦后键盘左右键（按住连走）和辅助功能的增减都能用
struct IslandSlider: View {
    @Binding var value: Double
    var range: ClosedRange<Double> = 0...1
    /// 每次的步进；nil 表示不限
    var step: Double?
    /// 读给辅助功能听的名字（行标题）和当前值
    var label: String = "滑杆"
    var accessibilityText: String = ""

    @State private var isDragging = false

    var body: some View {
        GeometryReader { proxy in
            let knob = IslandTheme.Metric.sliderKnob
            let travel = max(0, proxy.size.width - knob)
            let x = travel * fraction
            let filled = x + knob / 2
            ZStack(alignment: .leading) {
                Capsule().fill(IslandTheme.Palette.offTrack)
                Capsule().fill(IslandTheme.accentGradient).frame(width: filled)
                dots(width: proxy.size.width, filled: filled)
                Circle()
                    .fill(.white)
                    .overlay(Circle().strokeBorder(IslandTheme.Palette.knobRim, lineWidth: 1))
                    .shadow(color: .black.opacity(0.18), radius: 2, y: 1)
                    .frame(width: knob, height: knob)
                    .offset(x: x)
                    .scaleEffect(isDragging ? 1.08 : 1)
            }
            .frame(height: IslandTheme.Metric.sliderHeight)
            .contentShape(Rectangle())
            .gesture(
                DragGesture(minimumDistance: 0, coordinateSpace: .local)
                    .onChanged { drag in
                        isDragging = true
                        value = snapped(range.lowerBound + (range.upperBound - range.lowerBound) * clamp((drag.location.x - knob / 2) / travel))
                    }
                    .onEnded { _ in isDragging = false }
            )
        }
        .frame(height: IslandTheme.Metric.sliderHeight)
        .animation(.smooth(duration: 0.16), value: isDragging)
        .focusable()
        .onKeyPress(.leftArrow, phases: [.down, .repeat]) { _ in nudge(-1); return .handled }
        .onKeyPress(.rightArrow, phases: [.down, .repeat]) { _ in nudge(1); return .handled }
        .accessibilityElement()
        .accessibilityLabel(Text(label))
        .accessibilityValue(Text(accessibilityText))
        .accessibilityAdjustableAction { direction in
            let delta = step ?? max((range.upperBound - range.lowerBound) / 40, 0.01)
            switch direction {
            case .increment: value = snapped(min(range.upperBound, value + delta))
            case .decrement: value = snapped(max(range.lowerBound, value - delta))
            @unknown default: break
            }
        }
    }

    private func nudge(_ direction: Double) {
        let delta = step ?? max((range.upperBound - range.lowerBound) / 40, 0.01)
        value = snapped(min(max(value + direction * delta, range.lowerBound), range.upperBound))
    }

    private var fraction: Double {
        guard range.upperBound > range.lowerBound else { return 0 }
        return clamp((value - range.lowerBound) / (range.upperBound - range.lowerBound))
    }

    private func clamp(_ raw: Double) -> Double {
        min(max(raw.isFinite ? raw : 0, 0), 1)
    }

    private func snapped(_ raw: Double) -> Double {
        let bounded = min(max(raw, range.lowerBound), range.upperBound)
        guard let step, step > 0 else { return bounded }
        return min(max(range.lowerBound + ((bounded - range.lowerBound) / step).rounded() * step, range.lowerBound), range.upperBound)
    }

    /// 轨道上的点阵：走过的那段是浅点，没走过的是深点
    private func dots(width: CGFloat, filled: CGFloat) -> some View {
        Canvas { context, size in
            func draw(upTo limit: CGFloat, color: Color) {
                for x in stride(from: 5.0 as CGFloat, to: min(width, limit) - 4, by: 4.5) {
                    for y in stride(from: 6.5 as CGFloat, to: size.height - 4, by: 5.5) {
                        let dot = CGRect(x: x, y: y, width: 1.4, height: 1.4)
                        context.fill(Path(ellipseIn: dot), with: .color(color))
                    }
                }
            }
            draw(upTo: width, color: .black.opacity(0.16))
            draw(upTo: filled, color: .white.opacity(0.30))
        }
        .clipShape(Capsule())
        .allowsHitTesting(false)
    }
}

// MARK: - 弹出选择

/// 圆角块的弹出选择（140×28），右边一对上下小箭头
struct IslandMenuPicker<Option: Hashable>: View {
    let title: String
    @Binding var selection: Option
    let options: [Option]
    let label: (Option) -> String
    var width: CGFloat = IslandTheme.Metric.popupWidth
    var enabled = true

    var body: some View {
        Menu {
            ForEach(options, id: \.self) { option in
                Button {
                    selection = option
                } label: {
                    if option == selection {
                        Label(label(option), systemImage: "checkmark")
                    } else {
                        Text(label(option))
                    }
                }
            }
        } label: {
            HStack(spacing: 6) {
                Text(label(selection))
                    .lineLimit(1)
                    .truncationMode(.tail)
                Spacer(minLength: 4)
                Image(systemName: "chevron.up.chevron.down")
                    .font(.system(size: 9, weight: .bold))
                    .foregroundStyle(IslandTheme.Palette.secondaryText)
            }
            .font(IslandTheme.Typography.rowStrong)
            .foregroundStyle(enabled ? IslandTheme.Palette.buttonText : IslandTheme.Palette.secondaryText)
            .padding(.horizontal, 10)
            .frame(width: width, height: IslandTheme.Metric.popupHeight)
            .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(IslandTheme.Palette.popup))
            .contentShape(Rectangle())
        }
        // macOS 26 的 Menu 会自带一层液态玻璃外壳；这样写只剩我们的标签
        .menuStyle(.button)
        .buttonStyle(.plain)
        .menuIndicator(.hidden)
        .fixedSize()
        .disabled(!enabled)
        .accessibilityLabel(Text(title))
    }
}

// MARK: - 开关

/// 自绘的拨动开关，照 NookX 实拍的尺寸：轨道 34×22、白色圆钮 18、离边 2（系统的 .switch 是 54×24，在 44 高的行里显得大）。
/// 辅助功能仍是 Toggle（AXToggle / 开关值），`label` 就是这一行的标题
struct IslandSwitchStyle: ToggleStyle {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    static let trackSize = CGSize(width: 34, height: 22)
    static let knob: CGFloat = 18
    static let inset: CGFloat = 2

    func makeBody(configuration: Configuration) -> some View {
        let isOn = configuration.isOn
        Button {
            withAnimation(reduceMotion ? nil : .smooth(duration: 0.22)) {
                configuration.isOn.toggle()
            }
        } label: {
            Capsule()
                .fill(isOn ? IslandTheme.Palette.accent : IslandTheme.Palette.offTrack)
                .overlay(alignment: .leading) {
                    Circle()
                        .fill(.white)
                        .overlay(Circle().strokeBorder(IslandTheme.Palette.knobRim.opacity(isOn ? 1 : 0), lineWidth: 1))
                        .shadow(color: .black.opacity(0.16), radius: 1.5, y: 1)
                        .frame(width: Self.knob, height: Self.knob)
                        .padding(.leading, Self.inset)
                        .offset(x: isOn ? Self.trackSize.width - Self.knob - Self.inset * 2 : 0)
                }
                .frame(width: Self.trackSize.width, height: Self.trackSize.height)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }
}

/// 行尾的拨动开关；`label` 是读给辅助功能听的名字（就是这一行的标题）
struct IslandToggle: View {
    @Binding var isOn: Bool
    var label: String

    init(isOn: Binding<Bool>, label: String) {
        self._isOn = isOn
        self.label = label
    }

    var body: some View {
        Toggle(label, isOn: $isOn)
            .labelsHidden()
            .toggleStyle(IslandSwitchStyle())
    }
}

// MARK: - 点状分隔线

struct IslandDottedLine: View {
    var body: some View {
        GeometryReader { proxy in
            Path { path in
                path.move(to: CGPoint(x: 0, y: proxy.size.height / 2))
                path.addLine(to: CGPoint(x: proxy.size.width, y: proxy.size.height / 2))
            }
            .stroke(
                IslandTheme.Palette.dotted,
                style: StrokeStyle(lineWidth: 1.6, lineCap: .round, dash: [0.01, 4.4])
            )
        }
    }
}

// MARK: - 两侧

/// 收起态左右两侧的哪一侧（常驻图标、歌词位置都用它说）
enum IslandWingSide: String, CaseIterable, Identifiable {
    case leading
    case trailing

    var id: String { rawValue }

    var title: String { self == .leading ? "左侧" : "右侧" }

    var other: IslandWingSide { self == .leading ? .trailing : .leading }
}

// MARK: - 悬停与按压

/// 按下去稍微一沉：整块淡一点、缩一点点。列表行、按钮、磁贴都用它（`.plain` 按下去没有任何反应）
struct IslandPressStyle: ButtonStyle {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .opacity(configuration.isPressed ? 0.62 : 1)
            .scaleEffect(configuration.isPressed && !reduceMotion ? 0.97 : 1)
            .animation(.easeOut(duration: 0.1), value: configuration.isPressed)
    }
}

/// 鼠标停上来时垫一层淡淡的底：能点的行、磁贴用
struct IslandHoverHighlightModifier: ViewModifier {
    var cornerRadius: CGFloat
    var active: Bool
    @State private var hovering = false

    func body(content: Content) -> some View {
        content
            .background(
                RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                    .fill(IslandTheme.Palette.hover.opacity(hovering && active ? 1 : 0))
            )
            .onHover { hovering = $0 }
            .animation(.easeOut(duration: 0.12), value: hovering)
    }
}

extension View {
    func islandHoverHighlight(cornerRadius: CGFloat = 8, active: Bool = true) -> some View {
        modifier(IslandHoverHighlightModifier(cornerRadius: cornerRadius, active: active))
    }
}
