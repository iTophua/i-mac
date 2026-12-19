import Defaults
import SwiftUI

/// 外观 › 概览：岛预览、开关带、收起态的常驻图标与歌词翅膀（对标 NookX 主页页的上半截）
struct IslandAppearanceOverviewPage: View {
    @Default(.islandResidentIconsEnabled) private var residentIconsEnabled
    @Default(.islandWingLyrics) private var wingLyrics
    @Default(.islandWingLyricSide) private var lyricSideRaw
    @Default(.enableLyrics) private var enableLyrics
    @Default(.islandResidentIconLeading) private var leadingRaw
    @Default(.islandResidentIconTrailing) private var trailingRaw
    @Default(.enableMinimalisticUI) private var enableMinimalisticUI
    @Default(.islandShowsLockButton) private var showsLockButton
    @Default(.islandKeepExpanded) private var keepExpanded

    @State private var previewState: IslandPreviewState = .closed
    /// 预览看第几块屏（按序号记：两台同型号的显示器名字一样，按名字记会串）
    @State private var previewScreenIndex = 0
    /// 正在编辑哪一侧的图标：点预览的左 / 右半边切换
    @State private var editingSide: IslandWingSide = .trailing

    private static func highlight(_ title: String) -> String {
        SettingsTab.appearanceOverview.highlightID(for: title)
    }

    private var screens: [NSScreen] { NSScreen.screens }

    private var previewScreen: String? {
        guard !screens.isEmpty else { return nil }
        return screens[min(max(previewScreenIndex, 0), screens.count - 1)].localizedName
    }

    var body: some View {
        Form {
            Section {
                IslandPreview(
                    state: previewState,
                    screenName: previewScreen,
                    leading: previewContents.leading,
                    trailing: previewContents.trailing,
                    editingSide: editingSide,
                    onPick: { editingSide = $0 }
                )
                .frame(height: IslandPreview.height(for: previewState))
                .listRowInsets(EdgeInsets())
                .animation(.smooth(duration: 0.28), value: previewState)

                HStack {
                    Picker("预览", selection: $previewState) {
                        ForEach(IslandPreviewState.allCases) { Text($0.title).tag($0) }
                    }
                    .pickerStyle(.segmented)
                    .labelsHidden()
                    .frame(maxWidth: 200)

                    Spacer(minLength: 12)

                    if screens.count > 1 {
                        Picker("屏幕", selection: $previewScreenIndex) {
                            ForEach(Array(screens.enumerated()), id: \.offset) { index, screen in
                                Text(Self.shortName(of: screen)).tag(index)
                            }
                        }
                        .pickerStyle(.segmented)
                        .labelsHidden()
                        .frame(maxWidth: 280)
                    }
                }

                Text("按这块屏的真实尺寸画的。点预览的左半边或右半边，选要编辑哪一侧的常驻图标。")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            Section {
                IslandToggleStrip(items: [
                    // 前四个开关和右键快切菜单共用同一组绑定，连带动作（通知窗口层建 / 拆刘海、
                    // 关悬停时打开势、写三档选择器、解锁后让岛复查悬停）写在 IslandSettingBindings 里。
                    // 保持展开和小锁在极简界面下没有意义（页眉不出小锁），拨不动
                    IslandToggleStripItem(title: "悬停展开", isOn: IslandSettingBindings.opensOnHover),
                    IslandToggleStripItem(title: "点击展开", isOn: IslandSettingBindings.clicksToExpand, highlightID: Self.highlight("点击展开")),
                    IslandToggleStripItem(title: "多屏显示", isOn: IslandSettingBindings.showsOnAllDisplays, highlightID: Self.highlight("多屏显示")),
                    IslandToggleStripItem(title: "全屏时隐藏", isOn: IslandSettingBindings.hidesInFullscreen, highlightID: Self.highlight("全屏时隐藏")),
                    IslandToggleStripItem(title: "保持展开", isOn: IslandSettingBindings.keepsExpanded, highlightID: Self.highlight("保持展开"), isEnabled: !enableMinimalisticUI),
                    IslandToggleStripItem(title: "常驻图标", isOn: $residentIconsEnabled, highlightID: Self.highlight("常驻图标显示")),
                ])

                Toggle("页眉显示小锁按钮", isOn: $showsLockButton)
                    .disabled(enableMinimalisticUI)
                    .settingsHighlight(id: Self.highlight("小锁按钮"))
            } footer: {
                Text(stripFooter)
            }

            Section {
                IslandIconGrid(selection: iconSelection(.leading), isActive: editingSide == .leading)
                    .settingsHighlight(id: Self.highlight("左侧常驻图标"))
                    .onTapGesture { editingSide = .leading }
            } header: {
                Text("左侧常驻图标")
            }

            Section {
                IslandIconGrid(selection: iconSelection(.trailing), isActive: editingSide == .trailing)
                    .settingsHighlight(id: Self.highlight("右侧常驻图标"))
                    .onTapGesture { editingSide = .trailing }
            } header: {
                Text("右侧常驻图标")
            } footer: {
                Text("平时一枚图标加一两个数（数字变了翅膀不抖），鼠标停上去换成一行详情，点一下展开岛。取不到数的那种不显示、不占地方。前台 app 的菜单挤过来时翅膀按剩下的地方截短，连最窄的样子都放不下才挪到另一侧或不长。没有辅助功能权限时不量菜单")
            }

            Section {
                Toggle("播放时显示当前歌词", isOn: $wingLyrics)
                    .disabled(!enableLyrics)
                    .settingsHighlight(id: Self.highlight("播放时显示当前歌词"))
                Picker("歌词位置", selection: $lyricSideRaw) {
                    ForEach(IslandWingLyricSide.allCases) { side in
                        Text(side.title).tag(side.rawValue)
                    }
                }
                .disabled(!wingLyrics || !enableLyrics)
                .settingsHighlight(id: Self.highlight("歌词位置"))
            } header: {
                Text("歌词翅膀")
            } footer: {
                Text(lyricFooter)
            }
        }
        .formStyle(.grouped)
        .onAppear {
            // 默认看鼠标所在的屏
            if let main = NSScreen.main,
               let index = screens.firstIndex(where: { $0.localizedName == main.localizedName }) {
                previewScreenIndex = index
            }
        }
        #if DEBUG
        // 自测（settings.preview）：切预览的状态和屏幕
        .onReceive(NotificationCenter.default.publisher(for: Notification.Name("iMac.debug.islandPreview"))) { note in
            let info = note.userInfo as? [String: String] ?? [:]
            if let state = info["state"], let parsed = IslandPreviewState(rawValue: state) { previewState = parsed }
            if let screen = info["screen"],
               let index = screens.firstIndex(where: { $0.localizedName == screen }) {
                previewScreenIndex = index
            }
        }
        #endif
    }

    /// 开关带下面的说明：两个展开方式都关掉时提醒一下
    private var stripFooter: String {
        if !Defaults[.openNotchOnHover] && !Defaults[.islandClickToExpand] {
            return "悬停展开和点击展开都关着：只能用两指在刘海上滑动（手势）或快捷键展开。"
        }
        if Defaults[.hideNotchOption] == .nowPlayingOnly {
            return "全屏时隐藏现在是「仅当前正在播放的全屏 app」才隐藏，另外两档在通用页里选。"
        }
        if keepExpanded && !showsLockButton {
            return "保持展开开着的时候小锁按钮一定显示（要能点开），关掉它只是平时不显示。"
        }
        return "悬停展开：鼠标移到刘海上就展开；点击展开：点一下刘海才展开。保持展开：展开后鼠标移走也不收，点小锁才收。多屏显示管刘海出现在哪些屏幕上。"
    }

    /// 一侧的图标选择：点哪一格选图标，顺便把这一侧切成正在编辑的（预览跟着亮那一侧）
    private func iconSelection(_ side: IslandWingSide) -> Binding<String> {
        Binding(
            get: { side == .leading ? leadingRaw : trailingRaw },
            set: { rawValue in
                editingSide = side
                if side == .leading { leadingRaw = rawValue } else { trailingRaw = rawValue }
            }
        )
    }

    private var lyricFooter: String {
        if !enableLyrics {
            return "设置 → 音乐里的「显示歌词」关着，没有词可显示。"
        }
        if !wingLyrics {
            return "开着后，放着带逐字歌词的歌时长出一只翅膀显示当前一句，逐句换，太长截断。"
        }
        return "放着带逐字歌词的歌时长出一只翅膀显示当前一句，逐句换，太长截断。「自动」是右侧优先：右侧选了图标而左侧空着时改长在左侧，两侧都有图标时顶掉右侧。设置 → 音乐里的「显示歌词」是总开关"
    }

    // MARK: 预览里的内容

    /// 有刘海的叫「内建屏」，别的照屏幕名
    private static func shortName(of screen: NSScreen) -> String {
        screen.safeAreaInsets.top > 0 ? "内建屏" : screen.localizedName
    }

    /// 预览里两侧各画什么：和 `IslandWings.refreshContents` 同一套规矩，内容换成示例。
    /// 常驻图标总开关关着、或者极简界面下（岛上不长翅膀）两侧都不画
    private var previewContents: (leading: IslandWingContent?, trailing: IslandWingContent?) {
        var left = residentIconsEnabled && !enableMinimalisticUI ? previewLeadingIcon : nil
        var right = residentIconsEnabled && !enableMinimalisticUI ? previewTrailingIcon : nil
        if enableMinimalisticUI { return (nil, nil) }
        if let lyric = previewLyric {
            switch lyricSide {
            case .leading:
                left = lyric
            case .trailing:
                right = lyric
            case .auto:
                if right == nil {
                    right = lyric
                } else if left == nil {
                    left = lyric
                } else {
                    right = lyric
                }
            }
        }
        return (left, right)
    }

    private var lyricSide: IslandWingLyricSide {
        IslandWingLyricSide(rawValue: lyricSideRaw) ?? .auto
    }

    private var previewLyric: IslandWingContent? {
        guard wingLyrics, enableLyrics else { return nil }
        return IslandWingContent(
            kind: .lyric, symbolName: "music.quarternote.3",
            text: "过完整个夏天", detail: "过完整个夏天",
            tint: .white.opacity(0.92), reserveText: nil
        )
    }

    private var previewLeadingIcon: IslandWingContent? {
        IslandResidentIcon.named(leadingRaw)?.sampleContent()
    }

    private var previewTrailingIcon: IslandWingContent? {
        IslandResidentIcon.named(trailingRaw)?.sampleContent()
    }
}
