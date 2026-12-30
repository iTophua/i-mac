import AppKit
import Defaults
import KeyboardShortcuts
import SwiftUI

// MARK: - 主页

/// 主页（对标 NookX 的主页页）：带壁纸的岛预览，下面的一半跟着预览在「紧凑态」还是「展开态」走——
/// 紧凑态是常驻图标的格选，展开态是「展开态组件」（岛上有哪些组件、怎么排）；
/// 再往下是各态共用的一段：外形 / 显示 / 展开与动画 / 动画与反馈 / 常驻图标 / 实时交互
struct IslandHomePage: View {
    @ObservedObject private var router = IslandSettingsRouter.shared
    @ObservedObject private var widgets = IslandWidgetRegistry.shared
    @ObservedObject private var highlight = IslandHighlight.shared

    @Default(.islandResidentIconLeading) private var leadingRaw
    @Default(.islandResidentIconTrailing) private var trailingRaw
    @Default(.externalDisplayStyle) private var displayStyle
    @Default(.islandBackgroundStyle) private var backgroundStyle
    /// 选背景样式时顺手关掉主题（主题开着时展开态被主题盖住，背景样式就看不到效果）
    @Default(.islandThemeEnabled) private var themeEnabled
    @Default(.islandWidthSymmetricWings) private var symmetricWings
    @Default(.islandWidthSlack) private var widthSlack
    @Default(.islandDisplayBuiltInOnly) private var displayBuiltInOnly
    @Default(.islandAllowHorizontalDrag) private var allowHorizontalDrag
    @Default(.islandHideWhenIdle) private var hideWhenIdle
    @Default(.islandHorizontalOffsets) private var horizontalOffsets
    @Default(.islandTeachingHintMode) private var teachingHintMode
    @Default(.islandWeatherCloudAnimation) private var weatherCloudAnimation
    @Default(.islandFrontAppInfoKind) private var frontAppInfoKind
    @Default(.islandFrontAppInfoDuration) private var frontAppInfoDuration
    // 音乐与 Agent 同时进行
    @Default(.islandCompactCoexistPolicy) private var coexistPolicy
    @Default(.islandCompactCoexistStyle) private var coexistStyle
    @Default(.islandCompactCoexistSide) private var coexistSide
    @Default(.islandCompactCoexistTap) private var coexistTap
    @Default(.islandCompactCoexistHold) private var coexistHold
    @Default(.islandCompactCoexistPausedYields) private var coexistPausedYields
    @Default(.islandCompactCoexistHidePausedMusic) private var coexistHidePausedMusic
    @Default(.islandCompactCoexistSongChangeAlert) private var coexistSongChangeAlert
    // 小组件样式
    @Default(.islandPhotoStyle) private var photoStyle
    @Default(.islandSystemPanelStyle) private var systemPanelStyle
    // 吉祥物
    @Default(.islandMascotStrollEnabled) private var mascotStrollEnabled
    @Default(.islandMascotStrollCharacter) private var mascotStrollCharacter
    @Default(.islandMascotRopeEnabled) private var mascotRopeEnabled
    @Default(.islandMascotRopeCharacter) private var mascotRopeCharacter
    @Default(.islandMascotRopeFrequency) private var mascotRopeFrequency
    @Default(.islandMascotAnimationSpeed) private var mascotAnimationSpeed
    // 这三个键的行绑的是带连带动作的 Binding，视图自己也得观察它们，分段控件才会跟着重绘
    @Default(.showOnAllDisplays) private var showOnAllDisplays
    @Default(.openNotchOnHover) private var openOnHover
    @Default(.notchAnimationSpeed) private var animationSpeed
    @Default(.hideNotchOption) private var hideNotchOption
    @Default(.minimumHoverDuration) private var hoverDelay
    @Default(.islandShowsLockButton) private var showsLockButton
    @Default(.enableHaptics) private var enableHaptics
    @Default(.enableMinimalisticUI) private var enableMinimalisticUI
    @Default(.islandResidentIconsEnabled) private var residentIconsEnabled
    // 「展开宽度」：固定宽度 / 随组件撑开
    @Default(.islandExpandWidthFollowsContent) private var expandWidthFollowsContent
    @Default(.islandNotchBounce) private var notchBounce: IslandNotchBounce
    // 绑的是带连带动作的 Binding，视图自己也要观察它，重置后开关才跟着复位
    @Default(.islandKeepExpanded) private var keepExpanded
    @Default(.islandFrontAppLink) private var frontAppLink
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    @State private var editingSide: IslandWingSide = .trailing
    @State private var iconFilter: IslandIconCategory = .all
    /// 「展开态组件」标题后面的小页签里正在看哪一个
    @State private var watchedWidgetID: String?
    /// 搜索落到「展开态组件」时补发高亮的凭据：到了点发现预览已经不是展开态、或者又来了更新的请求，就不补了
    @State private var pendingReveal: UUID?

    var body: some View {
        VStack(alignment: .leading, spacing: 25) {
            IslandHeroPreview(
                // 停在紧凑态还是展开态记在路由上：离开主页再回来、重开 app 都还在
                expanded: $router.previewExpanded,
                leadingName: leadingName,
                trailingName: IslandResidentIcon.named(trailingRaw)?.title,
                editingSide: $editingSide
            )
            // 「紧凑态 / 展开态」切换在预览自己的竖排里（卡下 10、切换 28 高），下面的段接着排

            // 预览在紧凑态：下面是常驻图标的格选；在展开态：换成「展开态组件」
            if router.previewExpanded {
                IslandExpandedWidgetsSection(selectedID: $watchedWidgetID, reset: widgetReset)
            } else {
                IslandResidentIconCard(editingSide: $editingSide, filter: $iconFilter)
            }

            shapeSection
            displaySection
            expansionSection
            feedbackSection
            residentSection
            coexistSection
            frontAppSection
            widgetStyleSection
        }
        // 组件的顺序和开关两态都要报给页头。展开态那一段自己也报，汇合时按名字去重；
        // 只在展开态报的话，紧凑态点页头的「重置」不动组件，切到展开态页头的「重置」又亮起来
        .preference(key: IslandSectionKeysKey.self, value: widgetReset.keys)
        // 搜索落到「展开态组件」的某一行时预览多半还在紧凑态：那一半这时才建出来，要先把预览切过去
        .onChange(of: highlight.request) { _, request in
            if let request { revealWidgetRow(for: request) }
        }
        #if DEBUG
        // 自测（settings.preview）：切预览看的是收起态还是展开态。命令那边照旧发通知，这里写进路由
        .onReceive(NotificationCenter.default.publisher(for: Notification.Name("iMac.debug.islandPreview"))) { note in
            let info = note.userInfo as? [String: String] ?? [:]
            if let state = info["state"] {
                withAnimation(.smooth(duration: 0.28)) { router.previewExpanded = state == "open" }
            }
            if let side = info["side"], let parsed = IslandWingSide(rawValue: side) {
                editingSide = parsed
            }
        }
        #endif
    }

    /// 预览里写「左侧 · 某某」用的：前台应用联动开着时左侧是前台应用
    private var leadingName: String? {
        if frontAppLink, residentIconsEnabled, !enableMinimalisticUI {
            return "前台应用"
        }
        return IslandResidentIcon.named(leadingRaw)?.title
    }

    // MARK: 外形

    private var shapeSection: some View {
        IslandSection("外形", icon: "rectangle.topthird.inset.filled", reset: IslandReset([
            .init(.externalDisplayStyle, afterReset: Self.notifyWindowsResized),
            .init(.islandBackgroundStyle),
            .init(.islandSizeWidthOffset),
            .init(.islandSizeHeightOffset),
            .init(.islandWidthSymmetricWings),
            .init(.islandWidthSlack),
        ])) {
            IslandStackedRow(title: "灵动岛形态", info: "没有刘海的外接屏上，岛是贴着菜单栏顶边还是悬在下面。内建屏有真刘海，始终是贴顶的") {
                HStack(spacing: 4) {
                    shapeCard(.notch, "贴顶刘海")
                    shapeCard(.dynamicIsland, "悬浮胶囊")
                }
            }
            IslandStackedRow(title: "背景样式", info: "岛体的底色：纯黑最稳；毛玻璃和液态玻璃透出后面的桌面；仿液态用高光与渐变近似液态玻璃的光泽。点选会关掉「灵动岛主题」，展开和收起都按这里的材质显示；想用主题请到「主题」页选") {
                HStack(spacing: 6) {
                    ForEach(IslandBackgroundStyle.allCases) { style in
                        backgroundStyleCard(style)
                    }
                }
            }
            IslandSizeEditorRow()
            IslandSegmentRow(
                title: "两侧宽度",
                info: "对称时以刘海为中心，两侧按较宽的一侧留位；按内容时更窄，灵动岛会随内容略微偏向一侧",
                selection: $symmetricWings,
                options: [true, false],
                titles: { $0 ? "两侧对称" : "按内容" }
            )
            IslandSliderRow(
                title: "内容留白",
                info: "两侧内容之外多留的宽度；把灵动岛调窄时先减掉这一段，内容总放得下",
                value: $widthSlack,
                range: 0...60,
                step: 1
            ) { "\(Int($0.rounded())) pt" }
            IslandNavRow(tile: IslandTile("slider.horizontal.3", tint: .purple, size: 26, radius: 7), title: "更多外形设置", subtitle: "圆角、阴影、背景样式、尺寸与空闲动画") {
                router.go(to: .page(.theme))
            }
        }
    }

    /// 背景样式卡：壁纸底 + 一块按该样式画的迷你岛体 + 名字；选中的描蓝边
    private func backgroundStyleCard(_ style: IslandBackgroundStyle) -> some View {
        let selected = backgroundStyle == style
        return Button {
            backgroundStyle = style
            // 主题开着时展开态盖着背景样式，点这里的卡就是要看这个材质：顺手关掉主题
            if themeEnabled { themeEnabled = false }
        } label: {
            ZStack(alignment: .bottom) {
                ZStack {
                    IslandWallpaper()
                    IslandBackgroundSurface(
                        shape: AnyShape(RoundedRectangle(cornerRadius: 10, style: .continuous)),
                        style: style
                    )
                    .frame(width: 84, height: 36)
                    .overlay {
                        VStack(spacing: 4) {
                            Capsule().fill(Color.white.opacity(0.72)).frame(width: 34, height: 4)
                            Capsule().fill(Color.white.opacity(0.32)).frame(width: 52, height: 4)
                        }
                    }
                }
                LinearGradient(colors: [.clear, .black.opacity(0.58)], startPoint: .top, endPoint: .bottom)
                    .frame(height: 36)
                Text(style.title)
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(.white)
                    .shadow(color: .black.opacity(0.45), radius: 1.5, y: 0.5)
                    .padding(.bottom, 5)
                    .lineLimit(1)
                    .minimumScaleFactor(0.78)
            }
            .frame(height: 64)
            .frame(maxWidth: .infinity)
            .clipShape(RoundedRectangle(cornerRadius: 9, style: .continuous))
            .overlay {
                RoundedRectangle(cornerRadius: 9, style: .continuous)
                    .strokeBorder(
                        selected ? IslandTheme.Palette.accent : Color.white.opacity(0.10),
                        lineWidth: selected ? 2 : 1
                    )
            }
            .overlay(alignment: .topTrailing) {
                if selected {
                    Image(systemName: "checkmark.circle.fill")
                        .font(.system(size: 12, weight: .semibold))
                        .symbolRenderingMode(.palette)
                        .foregroundStyle(.white, IslandTheme.Palette.accent)
                        .padding(4)
                }
            }
            .contentShape(RoundedRectangle(cornerRadius: 9, style: .continuous))
        }
        .buttonStyle(IslandPressStyle())
        .accessibilityLabel(Text(style.title))
        .accessibilityAddTraits(selected ? .isSelected : [])
    }

    /// 形态变了窗口的尺寸要跟着变：窗口层只认这个通知
    private static func notifyWindowsResized() {
        DispatchQueue.main.async {
            NotificationCenter.default.post(name: Notification.Name.notchHeightChanged, object: nil)
        }
    }

    private func shapeCard(_ style: ExternalDisplayStyle, _ title: String) -> some View {
        let selected = displayStyle == style
        return Button {
            withAnimation(.smooth(duration: 0.2)) { displayStyle = style }
            Self.notifyWindowsResized()
        } label: {
            ZStack(alignment: .bottom) {
                ShapeThumbnail(style: style)
                Text(title)
                    .font(IslandTheme.Typography.rowStrong)
                    .foregroundStyle(.white)
                    .padding(.bottom, 12)
                    .frame(maxWidth: .infinity)
                    .background(
                        LinearGradient(colors: [.clear, .black.opacity(0.55)], startPoint: .top, endPoint: .bottom)
                            .frame(height: 44)
                    )
            }
            .frame(height: 125)
            .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
            .overlay {
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .strokeBorder(.white.opacity(selected ? 0.75 : 0.10), lineWidth: selected ? 1.5 : 1)
            }
            .overlay(alignment: .bottomTrailing) {
                if selected {
                    Image(systemName: "checkmark")
                        .font(.system(size: 10, weight: .bold))
                        .foregroundStyle(.white)
                        .padding(5)
                        .background(Circle().fill(Color(islandHex: 0x8E8E93)))
                        .padding(6)
                }
            }
            .contentShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
        }
        .buttonStyle(IslandPressStyle())
        .accessibilityLabel(Text(title))
        .accessibilityAddTraits(selected ? .isSelected : [])
    }

    // MARK: 显示

    private var displaySection: some View {
        IslandSection("显示", icon: "display", reset: IslandReset([
            .init(
                name: "islandDisplayPolicy",
                isDefault: { !showOnAllDisplays && !displayBuiltInOnly },
                reset: {
                    let wasAll = Defaults[.showOnAllDisplays]
                    Defaults[.islandDisplayBuiltInOnly] = false
                    Defaults[.showOnAllDisplays] = false
                    // 从多屏回到单屏要重建窗口；本来就在单屏（仅内建屏 → 仅主屏）只需重新选屏，
                    // 不能再发 showOnAllDisplaysChanged（窗口层会再建一个单窗口）
                    DispatchQueue.main.async {
                        let name = wasAll ? Notification.Name.showOnAllDisplaysChanged : Notification.Name.selectedScreenChanged
                        NotificationCenter.default.post(name: name, object: nil)
                    }
                }
            ),
            .init(.islandAllowHorizontalDrag),
            .init(.islandHideWhenIdle),
            .init(
                name: "islandHorizontalOffsets",
                isDefault: { horizontalOffsets.isEmpty },
                reset: { Defaults[.islandHorizontalOffsets] = [:] },
                afterReset: {
                    // 窗口层按新位移（清空 = 回正中）重新摆一次窗口
                    DispatchQueue.main.async {
                        NotificationCenter.default.post(name: Notification.Name.notchHeightChanged, object: nil)
                    }
                }
            ),
            .init(.hideNotchOption),
            .init(.enableFullscreenMediaDetection),
        ])) {
            IslandSegmentRow(
                title: "灵动岛显示策略", info: "仅内建屏：只挂在带刘海的内建屏上；仅主屏：只在主屏；所有屏幕：每块屏都长一个",
                selection: IslandSettingBindings.displayMode,
                options: IslandDisplayMode.allCases,
                titles: \.title
            )
            IslandToggleRow(title: "允许水平拖动", info: "按住收起态的灵动岛左右拖动；每块屏幕各记各的位置", isOn: $allowHorizontalDrag)
            IslandToggleRow(title: "空闲时隐藏", info: "收起态的岛空着、没有任何内容时自动隐去；鼠标移上去或来了音乐 / 通知 / 计时再出现", isOn: $hideWhenIdle)
            IslandSegmentRow(title: "全屏时隐藏", selection: hideOptionBinding, options: [.always, .nowPlayingOnly, .never], titles: { $0.title })
            IslandNavRow(tile: IslandTile("gearshape", tint: .steel, size: 26, radius: 7), title: "更多显示设置", subtitle: "指定屏幕、跟随主屏、截图录屏时隐藏") {
                router.go(to: .page(.general))
            }
        }
    }

    /// 「全屏时隐藏」三档；第三档靠的全屏检测开关跟着它走
    private var hideOptionBinding: Binding<HideNotchOption> {
        Binding(
            get: { hideNotchOption },
            set: { option in
                hideNotchOption = option
                Defaults[.enableFullscreenMediaDetection] = option != .never
            }
        )
    }

    // MARK: 展开与动画

    private var expansionSection: some View {
        IslandSection("展开与动画", icon: "sparkles", reset: IslandReset([
            .init(.openNotchOnHover), .init(.islandClickToExpand),
            .init(.minimumHoverDuration) { Self.notifyWindowsResized() },
            .init(.islandKeepExpanded) { IslandBoardState.shared.keepExpanded = false },
            .init(.islandShowsLockButton),
            .init(.islandExpandWidthFollowsContent),
            .init(.islandTeachingHintMode),
            .init(.islandWeatherCloudAnimation),
            .init(.islandMascotStrollEnabled), .init(.islandMascotStrollCharacter),
            .init(.islandMascotRopeEnabled), .init(.islandMascotRopeCharacter),
            .init(.islandMascotRopeFrequency), .init(.islandMascotAnimationSpeed),
        ])) {
            IslandSegmentRow(
                title: "灵动岛展开模式", selection: IslandSettingBindings.expandsOnHoverOrClick,
                options: [false, true], titles: { $0 ? "鼠标悬浮展开" : "点击展开" }
            )
            IslandSliderRow(title: "悬停触发延迟", info: "鼠标停到刘海上多久算想展开", value: $hoverDelay, range: 0...1, step: 0.1, enabled: openOnHover) { String(format: "%.1f 秒", $0) }
                // 上游：悬停时长变了要让窗口层重量一次。只在过了档的时候发（滑杆拖动中每个事件都写绑定，不能挂在绑定的 set 上）
                .onChange(of: hoverDelay) { _, _ in
                    NotificationCenter.default.post(name: Notification.Name.notchHeightChanged, object: nil)
                }
            IslandToggleRow(title: "移出后保持展开", info: "展开后鼠标移走也不收，要收起点面板右下角的小锁", isOn: IslandSettingBindings.keepsExpanded, enabled: !enableMinimalisticUI)
            IslandInlineRow(title: "展开 / 收起快捷键", info: "在任何 app 里按它都能展开或收起灵动岛；在「快捷键与手势」里改") {
                IslandPillButton(title: Self.shortcutText(.toggleNotchOpen), style: .gray) {
                    router.go(to: .page(.keysGestures))
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) {
                        IslandHighlight.shared.highlight(owner: .keysGestures, title: "切换刘海展开")
                    }
                }
            }
            // 对标 NookX 的「展开宽度」：随组件撑开 = 宽度跟着主页这一排组件要多宽走（不读外形与尺寸里的滑杆）；
            // 固定宽度 = 按那颗滑杆来
            IslandSegmentRow(
                title: "展开宽度",
                info: "随组件撑开：宽度跟着主页这一排组件走，组件多就宽；固定宽度：按「外形与尺寸」里的展开宽度滑杆",
                selection: $expandWidthFollowsContent,
                options: [false, true],
                titles: { $0 ? "随组件撑开" : "固定宽度" },
                enabled: !enableMinimalisticUI
            )
            IslandSegmentRow(
                title: "教学引导提示",
                info: "灵动岛下方的功能提示：一次（每类只提示一次）/ 持续（每次遇到都提示）/ 关闭",
                selection: $teachingHintMode,
                options: IslandTeachingHintMode.allCases,
                titles: \.title
            )
            IslandToggleRow(title: "显示固定展开按钮", info: "展开后面板右下角的外沿有一颗小锁；保持展开开着时它一定显示", isOn: $showsLockButton, enabled: !enableMinimalisticUI)
            IslandToggleRow(title: "天气小云动画", info: "天气卡片里那只随天况换装的像素小云；关掉退回原来的天气图标", isOn: $weatherCloudAnimation)
            IslandToggleRow(title: "吉祥物散步", info: "展开后，像素角色沿着岛内底边走走停停（主页；Agent 与智能协作页除外）；悬停时停下来看着你，单击它会跳起来翻个跟头。「吉祥物动画速度」设为 0% 时静止", isOn: $mascotStrollEnabled)
            if mascotStrollEnabled {
                IslandPopupRow(
                    title: "散步角色",
                    info: "在岛内底边散步的那只像素角色",
                    selection: Binding(
                        get: { IslandMascotCharacter.named(mascotStrollCharacter) },
                        set: { mascotStrollCharacter = $0.rawValue }
                    ),
                    options: IslandMascotCharacter.allCases,
                    titles: \.title,
                    width: 110
                )
            }
            IslandToggleRow(title: "吊绳吉祥物", info: "收起时吉祥物顺绳垂到岛下，关闭后留在岛内；划过拨开、按住拖甩、单击让它缩回去探个头。「吉祥物动画速度」设为 0% 时不出现", isOn: $mascotRopeEnabled)
            if mascotRopeEnabled {
                IslandPopupRow(
                    title: "出场角色",
                    info: "顺绳垂下来的那只像素角色",
                    selection: Binding(
                        get: { IslandMascotCharacter.named(mascotRopeCharacter) },
                        set: { mascotRopeCharacter = $0.rawValue }
                    ),
                    options: IslandMascotCharacter.allCases,
                    titles: \.title,
                    width: 110
                )
                IslandPopupRow(
                    title: "出现频率",
                    info: "收起时多久垂下来一次",
                    selection: $mascotRopeFrequency,
                    options: IslandMascotRopeFrequency.allCases,
                    titles: \.title,
                    width: 100
                )
            }
            IslandSliderRow(
                title: "吉祥物动画速度",
                info: "0% 时散步吉祥物静止、吊绳吉祥物不出现；100% 最快",
                value: $mascotAnimationSpeed,
                range: 0...1,
                step: 0.05
            ) { "\(Int(($0 * 100).rounded()))%" }
            IslandNavRow(tile: IslandTile("cursorarrow.click", tint: .blue, size: 26, radius: 7), title: "展开方式的更多设置", subtitle: "悬停区外扩、记住上一个页签、悬浮胶囊的顶边距、没有刘海的屏幕上藏到悬停") {
                router.go(to: .detail(.behaviourDetails))
            }
        }
    }

    private static func shortcutText(_ name: KeyboardShortcuts.Name) -> String {
        name.shortcut?.description ?? "未设置"
    }

    // MARK: 动画与反馈

    /// 动画速度在上游是 1–2 倍的连续值，1 倍就是默认速度；这里归成三档，取离现在最近的一档。
    /// 档位的名字对着 NookX（它那一行是「非常慢 / 适中 / 非常快」）
    private enum SpeedStep: CaseIterable, Hashable {
        case normal, fast, fastest

        var value: Double {
            switch self {
            case .normal: 1.0
            case .fast: 1.5
            case .fastest: 2.0
            }
        }

        var title: String {
            switch self {
            case .normal: "适中"
            case .fast: "快"
            case .fastest: "非常快"
            }
        }
    }

    private var speedStep: Binding<SpeedStep> {
        Binding(
            get: {
                SpeedStep.allCases.min { abs($0.value - animationSpeed) < abs($1.value - animationSpeed) } ?? .normal
            },
            set: { Defaults[.notchAnimationSpeed] = $0.value }
        )
    }

    private var feedbackSection: some View {
        IslandSection("动画与反馈", icon: "sparkles", reset: IslandReset([.init(.notchAnimationSpeed), .init(.islandNotchBounce), .init(.enableHaptics)])) {
            IslandSegmentRow(title: "展开 / 收缩速度", selection: speedStep, options: SpeedStep.allCases, titles: \.title)
            // 对标 NookX 的「弹动幅度」：展开 / 收起那一下弹簧的回弹量
            IslandSegmentRow(title: "弹动幅度", selection: $notchBounce, options: IslandNotchBounce.allCases, titles: \.title)
            // 上游：系统开着「减少动态效果」时动画速度不起作用，跟一句说明
            if reduceMotion {
                Text("关闭系统的「减少动态效果」后，动画速度才会生效")
                    .font(IslandTheme.Typography.subtitle)
                    .foregroundStyle(IslandTheme.Palette.secondaryText)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.bottom, IslandTheme.Metric.stackedBottom)
            }
            IslandToggleRow(title: "触控板震动反馈", info: "展开、收起时触控板轻轻震一下（支持的机型才有）", isOn: $enableHaptics)
        }
    }

    // MARK: 常驻图标 / 歌词 / 前台应用

    private var residentSection: some View {
        IslandSection("常驻图标", icon: "pin", reset: IslandReset([.init(.islandResidentIconsEnabled)])) {
            IslandToggleRow(title: "常驻图标显示", info: "收起时刘海两侧长出的翅膀；选哪一枚在最上面的图标格里", isOn: $residentIconsEnabled, enabled: !enableMinimalisticUI)
        }
    }

    // MARK: 音乐与 Agent 同时进行

    private var coexistSection: some View {
        IslandSection("音乐与 Agent 同时进行", icon: "music.note.list", reset: IslandReset([
            .init(.islandCompactCoexistPolicy),
            .init(.islandCompactCoexistStyle),
            .init(.islandCompactCoexistSide),
            .init(.islandCompactCoexistTap),
            .init(.islandCompactCoexistHold),
            .init(.islandCompactCoexistPausedYields),
            .init(.islandCompactCoexistHidePausedMusic),
            .init(.islandCompactCoexistSongChangeAlert),
        ])) {
            IslandSegmentRow(
                title: "主岛优先",
                info: "音乐和 Agent 同时进行时谁占主岛：智能是在需要处理或出错时 Agent 优先，其余时候音乐优先；也可以固定给音乐或 Agent",
                selection: $coexistPolicy,
                options: IslandCompactCoexistPolicy.allCases,
                titles: \.title
            )
            IslandSegmentRow(
                title: "另一方显示为",
                info: "不占主岛的那一方怎么显示：分离小岛在岛旁单独长一颗；封面徽标缩成主岛角上的小徽标；隐藏则不显示",
                selection: $coexistStyle,
                options: IslandCompactCoexistStyle.allCases,
                titles: \.title
            )
            IslandSegmentRow(
                title: "小岛位置",
                info: "分离小岛出现在主岛的哪一侧；放左侧更不容易挡住菜单栏图标",
                selection: $coexistSide,
                options: IslandCompactCoexistSide.allCases,
                titles: \.title,
                enabled: coexistStyle == .separateIsland
            )
            IslandSegmentRow(
                title: "点击分离小岛",
                info: "点一下小岛：打开详情（音乐回主页播放器，Agent 打开会话页）或与主岛交换位置",
                selection: $coexistTap,
                options: IslandCompactCoexistTap.allCases,
                titles: \.title,
                enabled: coexistStyle == .separateIsland
            )
            IslandSegmentRow(
                title: "提醒停留",
                info: "完成任务或切歌时占据主岛的时长；到点交还主岛",
                selection: $coexistHold,
                options: IslandCompactCoexistHold.options,
                titles: IslandCompactCoexistHold.title
            )
            IslandToggleRow(
                title: "暂停音乐时让位",
                info: "音乐暂停后主岛交给 Agent",
                isOn: $coexistPausedYields
            )
            IslandToggleRow(
                title: "暂停时隐藏音乐",
                info: "音乐暂停后不在小岛或徽标里显示",
                isOn: $coexistHidePausedMusic
            )
            IslandToggleRow(
                title: "切歌提醒",
                info: "切歌时短暂显示新歌，到点交还主岛",
                isOn: $coexistSongChangeAlert
            )
        }
    }

    private var frontAppSection: some View {
        IslandSection("实时交互", icon: "cursorarrow.motionlines", reset: IslandReset([
            .init(.islandFrontAppLink), .init(.islandFrontAppInfoKind), .init(.islandFrontAppInfoDuration),
        ])) {
            IslandToggleRow(title: "前台应用联动", info: "左侧翅膀换成前台应用的名字和图标，换了应用跟着换；iMac 自己在前台时退回选的图标", isOn: $frontAppLink, enabled: !enableMinimalisticUI && residentIconsEnabled)
            IslandSegmentRow(
                title: "联动显示信息（右侧）",
                info: "换前台应用时，右侧翅膀短暂显示应用名或它的占用内存",
                selection: $frontAppInfoKind,
                options: IslandFrontAppInfoKind.allCases,
                titles: \.title
            )
            IslandSliderRow(
                title: "常驻时间",
                info: "联动信息在右侧停留多久；到点退回歌词或常驻图标",
                value: $frontAppInfoDuration,
                range: IslandFrontAppInfoLimits.duration,
                step: 0.1
            ) { String(format: "%.1fs", $0) }
        }
    }

    // MARK: 小组件样式

    private var widgetStyleSection: some View {
        IslandSection("小组件样式", icon: "paintpalette", reset: IslandReset([
            .init(.islandSystemPanelStyle), .init(.islandPhotoStyle),
        ])) {
            IslandPopupRow(
                title: "系统面板样式",
                info: "条形：读数加进度条；环形：三个环形仪表；简洁：只显示百分比和容量",
                selection: $systemPanelStyle,
                options: IslandSystemPanelStyle.allCases,
                titles: { $0.title },
                width: 100
            )
            IslandPopupRow(
                title: "照片样式",
                info: "圆角：直接铺满卡片；拍立得：白边相纸；胶片：黑边齿孔；明信片：米白纸边",
                selection: $photoStyle,
                options: IslandPhotoStyle.allCases,
                titles: { $0.title },
                width: 100
            )
        }
    }

    // MARK: 展开态组件

    /// 「展开态组件」那一段的「重置」：顺序回注册顺序，没有独立开关的组件回各自的默认开 / 关，
    /// 带开关的组件（日历、镜子）就是它们开关的默认值。这一段管到的只有这些，别的设置不碰
    private var widgetReset: IslandReset {
        IslandReset([
            .init(.showCalendar),
            .init(.showMirror),
            .init(
                name: "notch.widgets",
                isDefault: {
                    widgets.order == widgets.descriptors.map(\.id)
                        && widgets.enabledIDs == Set(widgets.descriptors.filter(\.enabledByDefault).map(\.id))
                },
                reset: { widgets.reset() }
            ),
        ])
    }

    /// 搜索落到「展开态组件」的某一行、而预览还在紧凑态：那一半是切过去这一刻才建出来的，收不到刚才那次
    /// 高亮请求。先把预览切到展开态，等这一段上了屏再补发一次（滚动和闪烁都靠那一次）。
    /// 补之前对一遍凭据：这 0.4 秒里预览又被切回去了，或者已经来了更新的请求，这一次就不补
    private func revealWidgetRow(for request: IslandHighlight.Request) {
        guard request.owner == .dashboard, !router.previewExpanded,
              IslandWidgetEntry.searchableTitles.contains(request.title) else { return }
        pendingReveal = request.token
        withAnimation(.smooth(duration: 0.28)) { router.previewExpanded = true }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) {
            guard pendingReveal == request.token else { return }
            pendingReveal = nil
            guard router.previewExpanded, IslandHighlight.shared.request?.token == request.token else { return }
            IslandHighlight.shared.highlight(owner: request.owner, title: request.title)
        }
    }
}

extension HideNotchOption {
    var title: String {
        switch self {
        case .always: "总是"
        case .nowPlayingOnly: "播放时"
        case .never: "永不"
        }
    }
}

/// 「灵动岛形态」两张卡上的小样
private struct ShapeThumbnail: View {
    let style: ExternalDisplayStyle

    var body: some View {
        IslandWallpaper()
            .overlay {
                GeometryReader { proxy in
                    if style == .notch {
                        NotchShape(topCornerRadius: 0, bottomCornerRadius: 9)
                            .fill(.black)
                            .frame(width: 92, height: 26)
                            .position(x: proxy.size.width / 2, y: 13)
                        ForEach(0..<2, id: \.self) { side in
                            RoundedRectangle(cornerRadius: 6, style: .continuous)
                                .fill(.black.opacity(0.8))
                                .frame(width: 34, height: 18)
                                .position(x: side == 0 ? proxy.size.width / 2 - 72 : proxy.size.width / 2 + 72, y: 17)
                        }
                    } else {
                        DynamicIslandPillShape(cornerRadius: 12)
                            .fill(.black)
                            .frame(width: 96, height: 24)
                            .position(x: proxy.size.width / 2, y: 20)
                    }
                }
            }
    }
}

// MARK: - 灵动岛尺寸编辑器

/// 对标 NookX 主页「外形 › 灵动岛尺寸」：壁纸上一只小岛，拖左右边改宽度、拖下边改高度，
/// 双击复位；聚焦后方向键微调（按住 ⇧ 每次 10 点）。读写的是 `islandSizeWidthOffset` /
/// `islandSizeHeightOffset` 两个增量（0 = 默认），实际尺寸在 `notchTabContentSize` 里统一生效。
private struct IslandSizeEditorRow: View {
    @Default(.islandSizeWidthOffset) private var widthOffset
    @Default(.islandSizeHeightOffset) private var heightOffset
    @Default(.enableMinimalisticUI) private var minimalisticUI
    @FocusState private var focused: Bool
    @State private var widthDragStart: Int?
    @State private var heightDragStart: Int?
    /// 拖把手过程中先改这里的临时值，松手才写偏好（避免每个鼠标事件都触发一次窗口过渡）
    @State private var dragWidth: Int?
    @State private var dragHeight: Int?

    private static let basePreviewWidth: CGFloat = 280
    private static let widthScale: CGFloat = 0.5
    private static let basePreviewHeight: CGFloat = 46
    private static let heightScale: CGFloat = 0.26
    private static let editorHeight: CGFloat = 100
    private static let baseInfo = "拖左右边改宽度，拖下边改高度，双击复位；聚焦后用方向键微调，按住 ⇧ 每次 10 点。宽度会缩到内容所需最小宽为止，高度只加不减"

    private var shownWidth: Int {
        dragWidth ?? IslandSizeLimits.clampWidth(widthOffset)
    }

    private var shownHeight: Int {
        dragHeight ?? IslandSizeLimits.clampHeight(heightOffset)
    }

    private var sizeInfo: String {
        minimalisticUI ? Self.baseInfo + "。极简界面下尺寸固定，关掉「极简界面」才能调" : Self.baseInfo
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 9) {
            HStack(spacing: 6) {
                IslandRowLabel(title: "灵动岛尺寸", info: sizeInfo)
                Spacer(minLength: 8)
                Text("宽 \(shownWidth)　高 \(shownHeight)")
                    .font(IslandTheme.Typography.subtitle.monospacedDigit())
                    .foregroundStyle(IslandTheme.Palette.secondaryText)
                    .lineLimit(1)
                IslandSmallButton(
                    title: "恢复默认",
                    systemImage: nil,
                    enabled: !minimalisticUI && (shownWidth != 0 || shownHeight != 0)
                ) {
                    reset()
                }
            }
            .frame(height: IslandTheme.Metric.labelHeight)
            editor
            HStack(spacing: 12) {
                Text(minimalisticUI ? "极简界面下尺寸固定，关掉「极简界面」才能调" : "拖左右边改宽度，拖下边改高度，双击复位")
                Spacer(minLength: 8)
                Text("聚焦后用方向键微调，按住 ⇧ 每次 10 点")
                    .opacity(minimalisticUI ? 0 : 1)
            }
            .font(.system(size: 10.5))
            .foregroundStyle(IslandTheme.Palette.secondaryText)
            .lineLimit(1)
            .minimumScaleFactor(0.8)
        }
        .padding(.top, IslandTheme.Metric.rowPadding)
        .padding(.bottom, IslandTheme.Metric.stackedBottom)
        .islandRowAnchor()
        .islandSearchable("灵动岛尺寸")
    }

    private var editor: some View {
        GeometryReader { proxy in
            let gw = proxy.size.width
            let baseW = min(Self.basePreviewWidth, max(150, gw - 96))
            let minW = max(130, baseW - 90)
            let maxW = max(minW, gw - 28)
            let pillW = min(maxW, max(minW, baseW + CGFloat(shownWidth) * Self.widthScale))
            let pillH = min(Self.editorHeight - 12, Self.basePreviewHeight + CGFloat(shownHeight) * Self.heightScale)
            ZStack {
                IslandWallpaper()
                pill(width: pillW, height: pillH)
            }
            .frame(width: gw, height: Self.editorHeight)
            .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .strokeBorder(focused ? IslandTheme.Palette.accent : Color.white.opacity(0.10), lineWidth: focused ? 2 : 1)
            )
            .contentShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
            .focusable()
            .focused($focused)
            .focusEffectDisabled()
            .onKeyPress { press in handleKey(press) }
            .onTapGesture(count: 2) { reset() }
            .simultaneousGesture(TapGesture().onEnded { focused = true })
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(Text("灵动岛尺寸"))
            .accessibilityValue(Text("宽 \(shownWidth) 高 \(shownHeight)"))
        }
        .frame(height: Self.editorHeight)
        .opacity(minimalisticUI ? 0.55 : 1)
        .disabled(minimalisticUI)
    }

    private func pill(width: CGFloat, height: CGFloat) -> some View {
        RoundedRectangle(cornerRadius: 15, style: .continuous)
            .fill(Color.black.opacity(0.82))
            .overlay(
                RoundedRectangle(cornerRadius: 15, style: .continuous)
                    .strokeBorder(Color.white.opacity(0.12), lineWidth: 1)
            )
            .frame(width: width, height: height)
            .overlay(alignment: .leading) {
                handle(vertical: true)
                    .offset(x: -7)
                    .gesture(widthDrag(edge: -1))
            }
            .overlay(alignment: .trailing) {
                handle(vertical: true)
                    .offset(x: 7)
                    .gesture(widthDrag(edge: 1))
            }
            .overlay(alignment: .bottom) {
                handle(vertical: false)
                    .offset(y: 7)
                    .gesture(heightDrag)
            }
    }

    private func handle(vertical: Bool) -> some View {
        Capsule()
            .fill(Color.white.opacity(0.92))
            .frame(width: vertical ? 4 : 24, height: vertical ? 22 : 4)
            .shadow(color: .black.opacity(0.4), radius: 1.5, y: 0.5)
            .padding(6)
            .contentShape(Rectangle())
            .onHover { hovering in
                if hovering {
                    (vertical ? NSCursor.resizeLeftRight : NSCursor.resizeUpDown).set()
                } else {
                    NSCursor.arrow.set()
                }
            }
    }

    private func widthDrag(edge: CGFloat) -> some Gesture {
        DragGesture(minimumDistance: 0)
            .onChanged { value in
                if widthDragStart == nil { widthDragStart = shownWidth }
                let start = widthDragStart ?? shownWidth
                let delta = Int((value.translation.width * edge / Self.widthScale).rounded())
                let next = IslandSizeLimits.clampWidth(start + delta)
                if dragWidth != next { dragWidth = next }
            }
            .onEnded { _ in
                if let dragWidth { widthOffset = dragWidth }
                widthDragStart = nil
                dragWidth = nil
            }
    }

    private var heightDrag: some Gesture {
        DragGesture(minimumDistance: 0)
            .onChanged { value in
                if heightDragStart == nil { heightDragStart = shownHeight }
                let start = heightDragStart ?? shownHeight
                let delta = Int((value.translation.height / Self.heightScale).rounded())
                let next = IslandSizeLimits.clampHeight(start + delta)
                if dragHeight != next { dragHeight = next }
            }
            .onEnded { _ in
                if let dragHeight { heightOffset = dragHeight }
                heightDragStart = nil
                dragHeight = nil
            }
    }

    private func handleKey(_ press: KeyPress) -> KeyPress.Result {
        guard !minimalisticUI else { return .ignored }
        let step = press.modifiers.contains(.shift) ? 10 : 1
        switch press.key {
        case .leftArrow:
            widthOffset = IslandSizeLimits.clampWidth(widthOffset - step)
            return .handled
        case .rightArrow:
            widthOffset = IslandSizeLimits.clampWidth(widthOffset + step)
            return .handled
        case .downArrow:
            heightOffset = IslandSizeLimits.clampHeight(heightOffset + step)
            return .handled
        case .upArrow:
            heightOffset = IslandSizeLimits.clampHeight(heightOffset - step)
            return .handled
        default:
            return .ignored
        }
    }

    private func reset() {
        widthOffset = 0
        heightOffset = 0
        dragWidth = nil
        dragHeight = nil
    }
}
