import SwiftUI

// MARK: - 监控维护中心各页共用的组件
//
// 智能扫描 / 重复文件 / 快照空间 / 应用卸载四个页面各画过一份「底部大圆钮」
// 「页头」「筛选胶囊」，颜色写死成深紫主题的白透明色。收成三个组件后只改一处，
// 浅色 / 深色都从调色板（CMM）取色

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

/// 文字动作（重新扫描 / 重试 / 重新检测）。系统的 `.link` 样式恒为系统蓝、
/// 不跟主题走（tint 和 accentColor 都管不到），换成模块色，按下时压淡
struct CareLinkButtonStyle: ButtonStyle {
    @Environment(\.isEnabled) private var isEnabled

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .foregroundStyle(isEnabled ? CMM.accent : CMM.textDim)
            .opacity(configuration.isPressed ? 0.6 : 1)
            .contentShape(Rectangle())
    }
}
