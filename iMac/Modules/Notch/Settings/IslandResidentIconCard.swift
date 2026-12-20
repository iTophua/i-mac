import Defaults
import SwiftUI

// MARK: - 常驻图标格

/// 常驻图标的分类（筛选条上的那几格）
enum IslandIconCategory: String, CaseIterable, Identifiable {
    case all
    case timeDate
    case system
    case weather
    case progress
    case apps

    var id: String { rawValue }

    var title: String {
        switch self {
        case .all: "全部"
        case .timeDate: "时间日期"
        case .system: "系统"
        case .weather: "天气"
        case .progress: "进度"
        case .apps: "应用"
        }
    }

    /// 这个类里有几枚；「全部」是所有
    var icons: [IslandResidentIcon] {
        self == .all ? IslandResidentIcon.allCases : IslandResidentIcon.allCases.filter { $0.category == self }
    }
}

extension IslandResidentIcon {
    var category: IslandIconCategory {
        switch self {
        case .clock, .calendar: .timeDate
        case .networkSpeed, .battery, .bluetooth, .cpu, .memory, .disk, .cpuMemory, .temperature, .fan: .system
        case .weather: .weather
        case .offWork, .dayProgress, .weekProgress, .monthProgress, .yearProgress: .progress
        case .frontmostApp: .apps
        }
    }

    /// 格子里值下面带一条小进度条的（百分比那几种）
    var showsProgressInGrid: Bool {
        switch self {
        case .dayProgress, .weekProgress, .monthProgress, .yearProgress: true
        default: false
        }
    }
}

/// 图标格里的一枚磁贴：黑胶囊里是图标和值（百分比几种下面一条小进度条），下面一行小字。
/// 单独成一个视图：每枚各有一份悬停状态，停到哪枚哪枚亮边
private struct ResidentIconTile: View {
    let icon: IslandResidentIcon
    let selected: Bool
    let action: () -> Void
    @State private var hovering = false

    var body: some View {
        let content = icon.sampleContent()
        Button(action: action) {
            VStack(spacing: 1) {
                VStack(spacing: 3) {
                    HStack(spacing: 5) {
                        if let appIcon = content.appIcon {
                            Image(nsImage: appIcon).resizable().frame(width: 14, height: 14)
                        } else {
                            Image(systemName: content.symbolName)
                                .font(.system(size: 13, weight: .semibold))
                        }
                        Text(content.text)
                            .lineLimit(1)
                            .minimumScaleFactor(0.6)
                    }
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(content.tint)
                    // 百分比那几种：值下面一条小进度条（和 NookX 的格子一样）
                    if icon.showsProgressInGrid {
                        progress(fraction: Self.percent(content.text), tint: content.tint)
                    }
                }
                .padding(.horizontal, 8)
                .frame(minWidth: 75)
                .frame(maxWidth: .infinity, minHeight: 33)
                .background(Capsule().fill(.black))
                .overlay {
                    Capsule().strokeBorder(Color.white.opacity(hovering ? 0.45 : 0), lineWidth: 1)
                }
                .overlay(alignment: .topTrailing) {
                    if selected {
                        Circle()
                            .fill(Color(islandHex: 0xDCE8F6))
                            .overlay(Circle().strokeBorder(Color(islandHex: 0x5A9CF8), lineWidth: 2.5))
                            .frame(width: 10, height: 10)
                            .offset(x: 7, y: -5)
                    }
                }
                Text(icon.title)
                    .font(IslandTheme.Typography.caption)
                    .foregroundStyle(IslandTheme.Palette.secondaryText)
                    .lineLimit(1)
            }
            .padding(.horizontal, 2)
            .contentShape(Rectangle())
        }
        .buttonStyle(IslandPressStyle())
        .onHover { hovering = $0 }
        .animation(.easeOut(duration: 0.12), value: hovering)
        .help("\(icon.title)\(selected ? "，再点一次取消" : "")")
        .accessibilityLabel(Text(icon.title))
        .accessibilityAddTraits(selected ? .isSelected : [])
    }

    private func progress(fraction: Double, tint: Color) -> some View {
        Capsule()
            .fill(Color.white.opacity(0.22))
            .overlay(alignment: .leading) {
                Capsule().fill(tint).frame(width: max(2, 28 * fraction))
            }
            .frame(width: 28, height: 2.5)
    }

    private static func percent(_ text: String) -> Double {
        let digits = text.prefix { $0.isNumber || $0 == "." }
        return min(max((Double(digits) ?? 0) / 100, 0.02), 1)
    }
}

/// 常驻图标格：标题行说明在编辑哪一侧，筛选条按类挑，下面一格一格的磁贴。点磁贴把它选给正在编辑的那一侧，
/// 再点一次取消；选中的磁贴右上角有个小圆环
struct IslandResidentIconCard: View {
    @Binding var editingSide: IslandWingSide
    @Binding var filter: IslandIconCategory
    @Default(.islandResidentIconLeading) private var leadingRaw
    @Default(.islandResidentIconTrailing) private var trailingRaw

    private static let columns = Array(repeating: GridItem(.flexible(), spacing: 8), count: 6)

    private var shownCategories: [IslandIconCategory] {
        filter == .all ? IslandIconCategory.allCases.filter { $0 != .all } : [filter]
    }

    private var selectedName: String? {
        IslandResidentIcon.named(editingSide == .leading ? leadingRaw : trailingRaw)?.title
    }

    var body: some View {
        IslandCard {
            VStack(alignment: .leading, spacing: 0) {
                header
                    .padding(.top, 23)
                    .padding(.bottom, 15)
                ScrollView(.horizontal, showsIndicators: false) {
                    IslandSegmented(selection: $filter, options: IslandIconCategory.allCases, fillsWidth: false) { category in
                        HStack(spacing: 6) {
                            Text(category.title)
                            Text("\(category.icons.count)")
                                .foregroundStyle(IslandTheme.Palette.secondaryText)
                        }
                        .padding(.horizontal, 2)
                    }
                }
                .padding(.horizontal, 3)
                ForEach(Array(shownCategories.enumerated()), id: \.element) { index, category in
                    categoryHeader(category)
                        .padding(.top, index == 0 ? 20 : 10)
                    LazyVGrid(columns: Self.columns, alignment: .center, spacing: 5) {
                        ForEach(category.icons) { icon in
                            tile(icon)
                        }
                    }
                    .padding(.top, 7)
                }
            }
            .padding(.bottom, 10)
        }
        .accessibilityIdentifier("island.icons")
    }

    private var header: some View {
        HStack(spacing: 10) {
            Text("\(editingSide.title)图标")
                .font(IslandTheme.Typography.rowStrong)
                .foregroundStyle(IslandTheme.Palette.text)
            if let selectedName {
                Text(selectedName)
                    .font(IslandTheme.Typography.subtitle)
                    .foregroundStyle(IslandTheme.Palette.secondaryText)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 2)
                    .background(Capsule().fill(Color.white.opacity(0.07)))
            } else {
                Text("尚未选择")
                    .font(IslandTheme.Typography.subtitle)
                    .foregroundStyle(IslandTheme.Palette.secondaryText)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 2)
                    .background(
                        Capsule().strokeBorder(
                            IslandTheme.Palette.dotted,
                            style: StrokeStyle(lineWidth: 1, dash: [2, 2.5])
                        )
                    )
                Text("点上方预览的\(editingSide.other.title)半边可切到\(editingSide.other.title)")
                    .font(IslandTheme.Typography.subtitle)
                    .foregroundStyle(IslandTheme.Palette.secondaryText)
                    .lineLimit(1)
            }
            Spacer(minLength: 0)
        }
        .frame(height: 16)
    }

    private func categoryHeader(_ category: IslandIconCategory) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Text(category.title)
                .font(IslandTheme.Typography.rowStrong)
                .foregroundStyle(IslandTheme.Palette.text)
            Text("\(category.icons.count)")
                .font(IslandTheme.Typography.subtitle)
                .foregroundStyle(IslandTheme.Palette.secondaryText)
        }
    }

    private func tile(_ icon: IslandResidentIcon) -> some View {
        ResidentIconTile(
            icon: icon,
            selected: leadingRaw == icon.rawValue || trailingRaw == icon.rawValue,
            action: { withAnimation(.smooth(duration: 0.2)) { select(icon) } }
        )
    }

    private func select(_ icon: IslandResidentIcon) {
        if editingSide == .leading {
            leadingRaw = leadingRaw == icon.rawValue ? "" : icon.rawValue
        } else {
            trailingRaw = trailingRaw == icon.rawValue ? "" : icon.rawValue
        }
    }
}
