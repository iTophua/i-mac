import Defaults
import SwiftUI

/// 主题页：主题开关 / 随时令 / 跟随时间 / 浓度 / 指针互动 / 边缘装饰 + 分类胶囊 + 两列主题卡。
/// 对标 NookX 的主题页；场景全部是程序化画的（见 `IslandThemeSceneView`），不抄它的插画
struct IslandThemeSections: View {
    @ObservedObject private var manager = IslandThemeManager.shared
    @Default(.islandThemeEnabled) private var enabled
    @Default(.islandThemeID) private var manualThemeID
    @Default(.islandThemeFollowSeason) private var followSeason
    @Default(.islandThemeDaylight) private var daylight
    @Default(.islandThemeDensity) private var density
    @Default(.islandThemePointerInteraction) private var pointerInteraction
    @Default(.islandThemeEdgeDecorations) private var edgeDecorations
    @State private var category: IslandThemeCategory?
    @State private var now = Date()

    private static let densityChoices = [0, 1, 2, 3]
    private static let previewDate = Date(timeIntervalSinceReferenceDate: 1000)

    var body: some View {
        VStack(alignment: .leading, spacing: 25) {
            controls
            library
        }
        // 页面开着跨天 / 跨时段时「当前主题」「当令」角标也跟着换（模块关着时管理器不跑，这里自己走）
        .onReceive(Timer.publish(every: 60, on: .main, in: .common).autoconnect()) { date in
            now = date
        }
    }

    // MARK: 控件

    private var controls: some View {
        IslandSection("主题", icon: "paintpalette.fill", reset: IslandReset([
            .init(.islandThemeEnabled), .init(.islandThemeID), .init(.islandThemeFollowSeason),
            .init(.islandThemeDaylight), .init(.islandThemeDensity),
            .init(.islandThemePointerInteraction), .init(.islandThemeEdgeDecorations),
        ])) {
            IslandIconRow(
                tile: IslandTile("paintpalette.fill", tint: .purple, size: 26, radius: 7),
                title: "灵动岛主题",
                subtitle: "展开灵动岛时显示主题背景；收起时仍是纯黑"
            ) {
                IslandToggle(isOn: $enabled, label: "灵动岛主题")
            }
            IslandToggleRow(
                title: "随时令",
                info: "按日期自动换：节日、节气、季节；手动选一个主题会关闭它",
                isOn: $followSeason,
                enabled: enabled
            )
            IslandInlineRow(title: "当前主题", info: "随时令开着时按日期自动选；关掉后用手动选的主题") {
                Text(currentTheme.name)
                    .font(IslandTheme.Typography.rowStrong)
                    .foregroundStyle(IslandTheme.Palette.text)
                    .lineLimit(1)
            }
            IslandPopupRow(
                title: "跟随时间",
                info: "光跟着这台 Mac 的时间走：清晨薄雾，傍晚余晖，入夜亮灯；也可以固定用晨 / 昼 / 暮 / 夜",
                selection: $daylight,
                options: IslandThemeDaylight.allCases,
                titles: { $0.title },
                enabled: enabled,
                width: 150
            )
            IslandPopupRow(
                title: "浓度",
                info: "主题背景的浓淡：越浓颜色和粒子越明显",
                selection: $density,
                options: densityOptions,
                titles: { Self.densityTitle($0) },
                enabled: enabled,
                width: 90
            )
            IslandToggleRow(
                title: "指针互动",
                info: "鼠标划过时，光晕和粒子跟着指针动",
                isOn: $pointerInteraction,
                enabled: enabled
            )
            IslandToggleRow(
                title: "边缘装饰",
                info: "在岛的上沿和下沿加一圈雪花、花瓣或星点",
                isOn: $edgeDecorations,
                enabled: enabled
            )
            Text("主题背景只在展开灵动岛时显示，收起时仍是纯黑；随时令按日期自动换（固定节日 > 农历节日 > 节气交节起 5 天 > 季节），手动选一个主题会关闭随时令；跟随时间按这台 Mac 的钟点调光；每日一色按一年里的第几天换色相；指针互动和边缘装饰可以单独关。主题全部是程序化画的，不加载图片。")
                .font(IslandTheme.Typography.subtitle)
                .foregroundStyle(IslandTheme.Palette.secondaryText)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.top, 12)
                .padding(.bottom, 16)
        }
    }

    private var currentTheme: IslandSceneTheme {
        let id = followSeason ? IslandThemeCatalog.autoThemeID(for: now) : manualThemeID
        return IslandThemeCatalog.theme(id: id)
    }

    private var densityOptions: [Int] {
        Self.densityChoices.contains(density) ? Self.densityChoices : (Self.densityChoices + [density]).sorted()
    }

    private static func densityTitle(_ level: Int) -> String {
        switch level {
        case 0: return "淡"
        case 1: return "适中"
        case 2: return "浓"
        case 3: return "很浓"
        default: return "\(level)"
        }
    }

    // MARK: 主题库

    private var library: some View {
        let autoID = IslandThemeCatalog.autoThemeID(for: now)
        return IslandLabeledSection("square.grid.2x2.fill", "主题库") {
            VStack(alignment: .leading, spacing: 12) {
                categoryBar
                LazyVGrid(
                    columns: [
                        GridItem(.flexible(), spacing: 12),
                        GridItem(.flexible(), spacing: 12),
                    ],
                    spacing: 12
                ) {
                    ForEach(IslandThemeCatalog.themes(in: category)) { theme in
                        themeCard(theme, autoID: autoID, now: now)
                    }
                }
            }
        }
    }

    private var categoryBar: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 6) {
                categoryPill(nil, title: "全部 \(IslandThemeCatalog.themes.count)")
                ForEach(IslandThemeCategory.allCases) { item in
                    categoryPill(item, title: "\(item.title) \(IslandThemeCatalog.count(in: item))")
                }
            }
            .padding(.vertical, 1)
        }
    }

    private func categoryPill(_ value: IslandThemeCategory?, title: String) -> some View {
        let selected = category == value
        return Button {
            category = value
        } label: {
            Text(title)
                .font(IslandTheme.Typography.subtitle.weight(.semibold))
                .foregroundStyle(selected ? Color.white : IslandTheme.Palette.text)
                .padding(.horizontal, 10)
                .frame(height: 26)
                .background(
                    Capsule().fill(selected ? IslandTheme.Palette.accent : IslandTheme.Palette.popup.opacity(0.55))
                )
                .contentShape(Capsule())
        }
        .buttonStyle(IslandPressStyle())
        .accessibilityAddTraits(selected ? .isSelected : [])
    }

    private func themeCard(_ theme: IslandSceneTheme, autoID: String, now: Date) -> some View {
        let isAuto = followSeason && theme.id == autoID
        let isSelected = followSeason ? isAuto : theme.id == manualThemeID
        let palette = IslandThemeCatalog.palette(for: theme, date: now)
        return Button {
            Defaults[.islandThemeID] = theme.id
            Defaults[.islandThemeFollowSeason] = false
            if !Defaults[.islandThemeEnabled] { Defaults[.islandThemeEnabled] = true }
        } label: {
            ZStack(alignment: .bottomLeading) {
                IslandThemeSceneView(
                    theme: theme,
                    palette: palette,
                    timeOfDay: manager.timeOfDay,
                    density: manager.density,
                    pointer: nil,
                    edgeDecorations: true,
                    time: Self.previewDate,
                    animated: false
                )
                LinearGradient(
                    colors: [.clear, .black.opacity(0.72)],
                    startPoint: .center,
                    endPoint: .bottom
                )
                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 5) {
                        Text(theme.name)
                            .font(.system(size: 13, weight: .semibold))
                            .foregroundStyle(.white)
                        if isAuto {
                            Text("当令")
                                .font(.system(size: 9, weight: .bold))
                                .foregroundStyle(.white)
                                .padding(.horizontal, 5)
                                .padding(.vertical, 2)
                                .background(Capsule().fill(Color.white.opacity(0.22)))
                        }
                        if isSelected {
                            Image(systemName: "checkmark.circle.fill")
                                .font(.system(size: 12, weight: .semibold))
                                .foregroundStyle(.white)
                        }
                    }
                    Text(theme.subtitle)
                        .font(.system(size: 10))
                        .foregroundStyle(.white.opacity(0.78))
                        .lineLimit(1)
                }
                .padding(10)
            }
            .frame(height: 132)
            .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .strokeBorder(
                        isSelected ? IslandTheme.Palette.accent : Color.white.opacity(0.08),
                        lineWidth: isSelected ? 2 : 1
                    )
            )
            .contentShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
        }
        .buttonStyle(IslandPressStyle())
        .islandSearchable(theme.name)
        .accessibilityLabel(Text("\(theme.name)，\(theme.subtitle)"))
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }
}
