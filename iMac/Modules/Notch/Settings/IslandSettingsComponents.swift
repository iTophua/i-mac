import SwiftUI

/// 刘海的哪一侧
enum IslandWingSide: String, CaseIterable, Identifiable {
    case leading
    case trailing

    var id: String { rawValue }

    var title: String { self == .leading ? "左侧" : "右侧" }
}

/// 岛预览看哪一种状态
enum IslandPreviewState: String, CaseIterable, Identifiable {
    case closed
    case open

    var id: String { rawValue }

    var title: String { self == .closed ? "收起" : "展开" }
}

/// 常驻图标的圆形格选（对标 NookX 的「左侧图标 / 右侧图标」）：头一枚是「不显示」，
/// 悬停有名字提示，选中的那枚填强调色
struct IslandIconGrid: View {
    @Binding var selection: String
    /// 这是不是正在编辑的那一侧（点预览的左 / 右半边选的）：是的话正常亮度，另一侧压暗
    var isActive = true

    private let columns = [GridItem(.adaptive(minimum: 38), spacing: 8)]

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            LazyVGrid(columns: columns, alignment: .leading, spacing: 8) {
                cell(symbol: "slash.circle", title: "不显示", rawValue: "", isSelected: selection.isEmpty)
                ForEach(IslandResidentIcon.allCases) { icon in
                    cell(symbol: icon.symbolName, title: icon.title, rawValue: icon.rawValue, isSelected: selection == icon.rawValue)
                }
            }
            .opacity(isActive ? 1 : 0.55)

            Text(caption)
                .font(.caption)
                .foregroundStyle(.secondary)
        }
        .animation(.smooth(duration: 0.2), value: selection)
        .animation(.smooth(duration: 0.2), value: isActive)
    }

    private var caption: String {
        guard let icon = IslandResidentIcon.named(selection) else {
            return isActive ? "尚未选择" : "尚未选择 · 点上方预览的这一侧来编辑"
        }
        return icon.title + (isActive ? "" : " · 点上方预览的这一侧来编辑")
    }

    private func cell(symbol: String, title: String, rawValue: String, isSelected: Bool) -> some View {
        Button {
            selection = rawValue
        } label: {
            Image(systemName: symbol)
                .font(.system(size: 14, weight: .semibold))
                .foregroundStyle(isSelected ? Color.white : Color.secondary)
                .frame(width: 34, height: 34)
                .background(Circle().fill(isSelected ? Color.accentColor : Ink.pill.color))
                .overlay(Circle().strokeBorder(Ink.hairline.color, lineWidth: 1))
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .help(title)
    }
}

/// 开关带上的一格
struct IslandToggleStripItem: Identifiable {
    let title: String
    let isOn: Binding<Bool>
    /// 搜索跳转用的高亮标识（见 `settingsHighlight`），和别的页里同一行的标识一致
    var highlightID: String?
    /// 关掉时这一格变灰、拨不动
    var isEnabled = true

    var id: String { title }
}

/// 一排「名字 + 开关」的小格子（对标 NookX 外观页顶部的那条开关带）
struct IslandToggleStrip: View {
    let items: [IslandToggleStripItem]

    var body: some View {
        HStack(alignment: .top, spacing: 0) {
            ForEach(Array(items.enumerated()), id: \.element.id) { index, item in
                VStack(spacing: 8) {
                    Text(item.title)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .minimumScaleFactor(0.8)
                    Toggle(item.title, isOn: item.isOn)
                        .labelsHidden()
                        .toggleStyle(.switch)
                        .controlSize(.small)
                }
                .frame(maxWidth: .infinity)
                .disabled(!item.isEnabled)
                .settingsHighlightIfPresent(item.highlightID)

                if index < items.count - 1 {
                    Divider()
                        .frame(height: 30)
                }
            }
        }
        .padding(.vertical, 2)
    }
}
