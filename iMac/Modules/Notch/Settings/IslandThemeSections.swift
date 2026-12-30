import Defaults
import SwiftUI

/// 主题页：主题开关 / 随时令 / 跟随时间 / 浓度 / 指针互动 / 边缘装饰 + 分类胶囊 + 两列主题卡 + 天光 / 画风。
/// 对标 NookX 的主题页；场景全部是程序化画的（见 `IslandThemeSceneView`），不抄它的插画。
/// 预览一律读本页的绑定（不读 `IslandThemeManager` 的缓存值），模块关着时排版和选中态也准
struct IslandThemeSections: View {
    @Default(.islandThemeEnabled) private var enabled
    @Default(.islandThemeID) private var manualThemeID
    @Default(.islandThemeFollowSeason) private var followSeason
    @Default(.islandThemeDaylight) private var daylight
    @Default(.islandThemeDensity) private var density
    @Default(.islandThemePointerInteraction) private var pointerInteraction
    @Default(.islandThemeEdgeDecorations) private var edgeDecorations
    @Default(.islandThemeArtStyle) private var artStyle
    @State private var category: IslandThemeCategory?
    @State private var now = Date()

    private static let densityChoices = [0, 1, 2, 3]
    private static let previewDate = Date(timeIntervalSinceReferenceDate: 1000)
    private static let daylightOptions: [ThemeDaylightOption] = [
        ThemeDaylightOption(period: .dawn, title: "晨", caption: "雾里透进第一道光"),
        ThemeDaylightOption(period: .day, title: "昼", caption: "天光亮，影子淡"),
        ThemeDaylightOption(period: .dusk, title: "暮", caption: "余晖贴着地平线"),
        ThemeDaylightOption(period: .night, title: "夜", caption: "月亮升起，灯亮了"),
    ]

    var body: some View {
        VStack(alignment: .leading, spacing: 25) {
            controls
            library
            skySection
            styleSection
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
            .init(.islandThemeArtStyle),
        ])) {
            IslandIconRow(
                tile: IslandTile("paintpalette.fill", tint: .purple, size: 26, radius: 7),
                title: "灵动岛主题",
                subtitle: "展开灵动岛时显示主题背景；主题画在岛体底色之上，避开刘海两侧（选纯黑时和刘海连成一体）"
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
            Text("主题背景只在展开灵动岛时显示，收起时显示主页里选的背景样式；主题内容画在底色之上，刘海屏上避开刘海两侧那一条（那一条留底色，选纯黑时和刘海连成一体）；随时令按日期自动换（固定节日 > 农历节日 > 母亲节 / 感恩节 > 节气交节起 5 天 > 季节），手动选一个主题会关闭随时令；天光的「跟随时间」按这台 Mac 的钟点调光，关掉就固定用选中的晨 / 昼 / 暮 / 夜；画风套在所有主题上（电影 / 素夜 / 拓墨 / 点阵）；每日一色按一年里的第几天换色相；指针互动和边缘装饰可以单独关。主题全部是程序化画的，不加载图片。")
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

    // MARK: 天光 / 画风

    /// 此刻生效的那一档天光（跟随时间开着就按钟点选，关着用固定的那一档）
    private var currentPeriod: IslandThemeTimeOfDay {
        daylight.resolved(now: now)
    }

    /// 「跟随时间」：开 = auto；关 = 固定到此刻那一档（画面不跳）
    private var followTime: Binding<Bool> {
        Binding {
            daylight == .auto
        } set: { follow in
            if follow {
                daylight = .auto
            } else if daylight == .auto {
                daylight = fixedDaylight(for: daylight.resolved(now: now))
            }
        }
    }

    private func fixedDaylight(for period: IslandThemeTimeOfDay) -> IslandThemeDaylight {
        switch period {
        case .dawn: return .dawn
        case .day: return .day
        case .dusk: return .dusk
        case .night: return .night
        }
    }

    private var skySection: some View {
        let previewTheme = IslandThemeCatalog.theme(id: "lotusPond")
        return IslandSection("天光", icon: "sun.max", accessory: {
            HStack(spacing: 0) {
                Spacer(minLength: 0)
                Text("荷塘，以及「节气」「自然」「远方」「童话」里的场景")
                    .font(.system(size: 10))
                    .foregroundStyle(IslandTheme.Palette.secondaryText)
                    .lineLimit(1)
                    .minimumScaleFactor(0.72)
            }
        }) {
            IslandToggleRow(
                title: "跟随时间",
                info: "光跟着这台 Mac 的一天走：清晨薄雾、白天透亮、傍晚余晖、入夜亮灯；关掉就固定用选中的那一档",
                isOn: followTime,
                enabled: enabled
            )
            HStack(spacing: 8) {
                ForEach(Self.daylightOptions) { option in
                    daylightCard(option, previewTheme: previewTheme)
                }
            }
            .padding(.bottom, 14)
        }
        .islandSearchable("天光")
    }

    private func daylightCard(_ option: ThemeDaylightOption, previewTheme: IslandSceneTheme) -> some View {
        let active = currentPeriod == option.period
        return Button {
            daylight = fixedDaylight(for: option.period)
            if !enabled { enabled = true }
        } label: {
            VStack(spacing: 5) {
                previewTile(
                    theme: previewTheme,
                    palette: previewTheme.palette,
                    timeOfDay: option.period,
                    style: artStyle,
                    active: active
                ) {
                    Text(option.title)
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(.white)
                        .shadow(color: .black.opacity(0.55), radius: 2, y: 1)
                }
                Text(option.caption)
                    .font(.system(size: 9.5))
                    .foregroundStyle(IslandTheme.Palette.secondaryText)
                    .lineLimit(1)
                    .minimumScaleFactor(0.7)
                    .frame(maxWidth: .infinity)
            }
        }
        .buttonStyle(IslandPressStyle())
        .accessibilityLabel(Text("\(option.title)，\(option.caption)"))
        .accessibilityAddTraits(active ? .isSelected : [])
        .islandSearchable(option.title)
    }

    private var styleSection: some View {
        let theme = currentTheme
        let palette = IslandThemeCatalog.palette(for: theme, date: now)
        return IslandSection("画风", icon: "paintbrush.fill", accessory: {
            HStack(spacing: 0) {
                Spacer(minLength: 0)
                Text("所有主题共用")
                    .font(.system(size: 10))
                    .foregroundStyle(IslandTheme.Palette.secondaryText)
                    .lineLimit(1)
            }
        }) {
            HStack(spacing: 8) {
                ForEach(IslandThemeArtStyle.allCases) { style in
                    styleCard(style, theme: theme, palette: palette)
                }
            }
            .padding(.vertical, 14)
        }
        .islandSearchable("画风")
    }

    private func styleCard(_ style: IslandThemeArtStyle, theme: IslandSceneTheme, palette: IslandThemePalette) -> some View {
        let selected = artStyle == style
        return Button {
            artStyle = style
            if !enabled { enabled = true }
        } label: {
            VStack(spacing: 5) {
                previewTile(
                    theme: theme,
                    palette: palette,
                    timeOfDay: currentPeriod,
                    style: style,
                    active: selected
                ) {
                    Text(style.title)
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(.white)
                        .shadow(color: .black.opacity(0.55), radius: 2, y: 1)
                }
                Text(style.subtitle)
                    .font(.system(size: 9.5))
                    .foregroundStyle(IslandTheme.Palette.secondaryText)
                    .lineLimit(1)
                    .minimumScaleFactor(0.68)
                    .frame(maxWidth: .infinity)
            }
        }
        .buttonStyle(IslandPressStyle())
        .accessibilityLabel(Text("\(style.title)，\(style.subtitle)"))
        .accessibilityAddTraits(selected ? .isSelected : [])
        .islandSearchable(style.title)
    }

    /// 天光 / 画风共用的小预览卡：场景画面 + 底部居中的名字 + 选中描边 / 勾
    private func previewTile<Label: View>(
        theme: IslandSceneTheme,
        palette: IslandThemePalette,
        timeOfDay: IslandThemeTimeOfDay,
        style: IslandThemeArtStyle,
        active: Bool,
        @ViewBuilder label: () -> Label
    ) -> some View {
        ZStack(alignment: .topTrailing) {
            IslandThemeSceneView(
                theme: theme,
                palette: palette,
                timeOfDay: timeOfDay,
                density: IslandThemeManager.densityValue(density),
                pointer: nil,
                edgeDecorations: false,
                time: Self.previewDate,
                animated: false,
                artStyle: style
            )
            .frame(height: 62)
            .frame(maxWidth: .infinity)
            .clipShape(RoundedRectangle(cornerRadius: 9, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 9, style: .continuous)
                    .strokeBorder(
                        active ? IslandTheme.Palette.accent : Color.white.opacity(0.08),
                        lineWidth: active ? 2 : 1
                    )
            )
            label()
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottom)
                .padding(.bottom, 6)
                .padding(.horizontal, 4)
                .lineLimit(1)
                .minimumScaleFactor(0.8)
            if active {
                Image(systemName: "checkmark.circle.fill")
                    .font(.system(size: 13, weight: .semibold))
                    .symbolRenderingMode(.palette)
                    .foregroundStyle(.white, IslandTheme.Palette.accent)
                    .padding(5)
            }
        }
    }

    private func themeCard(_ theme: IslandSceneTheme, autoID: String, now: Date) -> some View {
        let isAuto = followSeason && theme.id == autoID
        let isSelected = followSeason ? isAuto : theme.id == IslandThemeCatalog.theme(id: manualThemeID).id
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
                    timeOfDay: currentPeriod,
                    density: IslandThemeManager.densityValue(density),
                    pointer: nil,
                    edgeDecorations: true,
                    time: Self.previewDate,
                    animated: false,
                    artStyle: artStyle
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

/// 天光那一排四张小卡（晨 / 昼 / 暮 / 夜）
private struct ThemeDaylightOption: Identifiable {
    let period: IslandThemeTimeOfDay
    let title: String
    let caption: String

    var id: String { period.rawValue }
}
