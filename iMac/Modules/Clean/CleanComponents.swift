import SwiftUI

// MARK: - 监控维护中心各页共用的组件
//
// 智能扫描 / 重复文件 / 快照空间 / 应用卸载四个页面各画过一份「底部大圆钮」
// 「页头」「筛选胶囊」，颜色写死成深紫主题的白透明色。收成共用组件后只改一处，
// 浅色 / 深色都从调色板（CMM）取色。「小动作按钮」是后来加的第四个：
// 各页的「重新扫描 / 重试 / 全选」原先是裸文字

/// 底部大圆钮（扫描 / 清理 / 卸载）：模块色渐变 + 白色内环 + 同色光晕。
/// 不可用时退成中性灰圆、整体压到半透明——调用方的 `.disabled` 负责拦截点击
struct CareOrb<Label: View>: View {
    /// false = 没有可执行的动作：退成中性圆
    var enabled = true
    /// 圆钮渐变；nil = 模块色（卸载这类不可逆动作传 CMM 的警示红）
    var colors: [Color]? = nil
    @ViewBuilder let label: () -> Label

    var body: some View {
        let active = enabled
        ZStack {
            Circle()
                .fill(LinearGradient(
                    colors: active ? (colors ?? CMM.gradient) : [CMM.pillHover, CMM.pill],
                    startPoint: .topLeading, endPoint: .bottomTrailing
                ))
            Circle()
                .strokeBorder(active ? Color.white.opacity(0.5) : CMM.trackStrong, lineWidth: 2)
            label()
                .foregroundStyle(active ? Color.white : CMM.textSub)
        }
        .frame(width: 92, height: 92)
        .shadow(color: active ? (colors?.first ?? CMM.halo).opacity(0.6) : .clear, radius: 20, y: 4)
    }
}

/// 页头：模块色磁贴 + 大标题 + 一句说明
struct CarePageHeader: View {
    let symbol: String
    let title: String
    let subtitle: String

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 14) {
                Image(systemName: symbol)
                    .font(.system(size: 26, weight: .medium))
                    .foregroundStyle(.white)
                    .frame(width: 52, height: 52)
                    .background(
                        RoundedRectangle(cornerRadius: 14, style: .continuous)
                            .fill(LinearGradient(colors: CMM.gradient, startPoint: .topLeading, endPoint: .bottomTrailing))
                    )
                    .shadow(color: CMM.halo.opacity(0.45), radius: 12, y: 3)
                    .accessibilityHidden(true)
                Text(title)
                    .font(.system(size: 34, weight: .bold))
            }
            Text(subtitle)
                .font(.system(size: 14))
                .foregroundStyle(CMM.textSub)
        }
    }
}

/// 筛选 / 模式切换的胶囊选项：选中 = 模块色渐变 + 白字，未选中 = 中性胶囊，
/// 悬停时底色加深
struct CareChip: View {
    let title: String
    let isSelected: Bool
    var fontSize: CGFloat = 12
    /// 水平内边距：模式切换这类大一号的选项给 16，行内筛选给 10
    var horizontalPadding: CGFloat = 10
    /// 垂直内边距：模式切换给 7，行内筛选用默认的 4
    var verticalPadding: CGFloat = 4
    /// 选中块的颜色；nil = 模块色
    var tint: [Color]? = nil
    let action: () -> Void

    @Environment(\.dsExpressive) private var expressive
    @State private var hover = false

    var body: some View {
        Button(action: action) {
            Text(title)
                .font(.system(size: fontSize, weight: isSelected ? .semibold : .regular))
                .foregroundStyle(isSelected ? Color.white : Color.primary)
                .padding(.horizontal, horizontalPadding)
                .padding(.vertical, verticalPadding)
                .background(
                    // 注意不能用 `.opacity` 调浓度：Color.opacity 是「改写」不透明度，
                    // 叠在本身就是半透明的中性色上会直接变成实心
                    Capsule().fill(
                        isSelected
                            ? AnyShapeStyle(LinearGradient(colors: tint ?? CMM.gradient, startPoint: .top, endPoint: .bottom))
                            : AnyShapeStyle(hover ? CMM.pillHover : CMM.pill)
                    )
                )
                .contentShape(Capsule())
        }
        .buttonStyle(DSPressButtonStyle(scale: 0.95))
        .onHover { hover = $0 }
        .animation(expressive ? DS.Motion.quick : nil, value: hover)
        .accessibilityAddTraits(isSelected ? .isSelected : AccessibilityTraits())
    }
}

/// 页头行 / 空状态 / 工具条里的小动作按钮（重新扫描 / 重试 / 全选 / 移到废纸篓）。
/// 此前是裸文字：系统的 `.link` 样式恒为系统蓝，换成模块紫之后又轻得像个标签，
/// 看不出能点。统一成胶囊——着色字 + 淡染底，悬停加深，按下回弹
struct CareActionButton: View {
    /// accent = 模块色字 + 模块色淡染底；neutral = 墨色字 + 中性底（全选这类）；
    /// danger = 警示红（移到废纸篓这类不该误点的动作）
    enum Tint { case accent, neutral, danger }
    /// small 给页头行（11pt）；regular 给空状态与工具条（13pt）；
    /// large 给页底的主后续动作（14pt）
    enum Size { case small, regular, large }

    let title: String
    var systemImage: String? = nil
    var tint: Tint = .accent
    var size: Size = .small
    var enabled = true
    /// 右半边的「▾」菜单：次要的相关动作（移到废纸篓 ▾ → 永久删除）。nil = 普通按钮
    var menuItems: (() -> AnyView)? = nil
    let action: () -> Void

    @Environment(\.dsExpressive) private var expressive
    @State private var hover = false

    init(
        _ title: String, systemImage: String? = nil, tint: Tint = .accent, size: Size = .small,
        enabled: Bool = true, menuItems: (() -> AnyView)? = nil, action: @escaping () -> Void
    ) {
        self.title = title
        self.systemImage = systemImage
        self.tint = tint
        self.size = size
        self.enabled = enabled
        self.menuItems = menuItems
        self.action = action
    }

    var body: some View {
        Group {
            if let menuItems {
                // 分体：左半边是主动作，右半边的「▾」拉开次要的相关动作。
                // 胶囊画在两个按钮外面共用，按下时只有字和图标回弹
                HStack(spacing: 0) {
                    Button(action: action) {
                        label
                            .padding(.leading, horizontalPadding)
                            .padding(.trailing, DS.Space.s1 + 2)
                            .padding(.vertical, verticalPadding)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(DSPressButtonStyle(scale: 0.95))
                    Menu { menuItems() } label: {
                        Image(systemName: "chevron.down")
                            .font(.system(size: isSmall ? 8 : 9, weight: .bold))
                            .foregroundStyle(enabled ? foreground : CMM.textDim)
                            .frame(width: isSmall ? 16 : 20)
                            .padding(.vertical, verticalPadding)
                            .contentShape(Rectangle())
                    }
                    // 这台系统上 borderlessButton 样式不认自定义标签，用 app 里通行的写法
                    .menuStyle(.button)
                    .buttonStyle(.plain)
                    .menuIndicator(.hidden)
                    .disabled(!enabled)
                    .accessibilityLabel("更多操作")
                }
                // 胶囊只包着内容：别让「▾」在竖方向上撑开
                .fixedSize(horizontal: false, vertical: true)
                .background(Capsule().fill(background))
            } else {
                Button(action: action) {
                    label
                        .padding(.horizontal, horizontalPadding)
                        .padding(.vertical, verticalPadding)
                        .background(Capsule().fill(background))
                        .contentShape(Capsule())
                }
                .buttonStyle(DSPressButtonStyle(scale: 0.95))
            }
        }
        .disabled(!enabled)
        .onHover { hover = $0 }
        .animation(expressive ? DS.Motion.quick : nil, value: hover)
    }

    private var label: some View {
        HStack(spacing: 4) {
            if let systemImage {
                Image(systemName: systemImage)
            }
            Text(title)
        }
        .font(.system(size: fontSize, weight: isSmall ? .medium : .semibold))
        .foregroundStyle(enabled ? foreground : CMM.textDim)
    }

    private var isSmall: Bool { size == .small }
    private var fontSize: CGFloat {
        switch size {
        case .small: return 11
        case .regular: return 13
        case .large: return 14
        }
    }
    private var horizontalPadding: CGFloat {
        switch size {
        case .small: return 8
        case .regular: return 14
        case .large: return 24
        }
    }
    private var verticalPadding: CGFloat {
        switch size {
        case .small: return 3.5
        case .regular: return 6
        case .large: return 9
        }
    }

    private var foreground: Color {
        switch tint {
        case .accent: return CMM.accent
        case .neutral: return .primary
        case .danger: return CMM.danger
        }
    }

    private var background: Color {
        switch tint {
        case .accent: return hover ? CMM.tintFillHover : CMM.tintFill
        case .neutral: return hover ? CMM.pillHover : CMM.pill
        case .danger: return hover ? CMM.dangerFillHover : CMM.dangerFill
        }
    }
}
