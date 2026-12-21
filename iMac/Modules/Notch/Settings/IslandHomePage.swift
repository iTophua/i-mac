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
            // 页签凸出卡片 4，再留出 SPEC 量的 23
            .padding(.bottom, 2)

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
            frontAppSection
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
        ])) {
            IslandStackedRow(title: "灵动岛形态", info: "没有刘海的外接屏上，岛是贴着菜单栏顶边还是悬在下面。内建屏有真刘海，始终是贴顶的") {
                HStack(spacing: 4) {
                    shapeCard(.notch, "贴顶刘海")
                    shapeCard(.dynamicIsland, "悬浮胶囊")
                }
            }
            IslandNavRow(tile: IslandTile("slider.horizontal.3", tint: .purple, size: 26, radius: 7), title: "更多外形设置", subtitle: "圆角、阴影、岛体颜色、尺寸与空闲动画") {
                router.go(to: .page(.theme))
            }
        }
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
            .init(.showOnAllDisplays) {
                DispatchQueue.main.async {
                    NotificationCenter.default.post(name: Notification.Name.showOnAllDisplaysChanged, object: nil)
                }
            },
            .init(.hideNotchOption),
            .init(.enableFullscreenMediaDetection),
        ])) {
            IslandSegmentRow(
                title: "灵动岛显示策略", info: "外接屏上要不要也长一个岛",
                selection: IslandSettingBindings.showsOnAllDisplays,
                options: [false, true],
                titles: { $0 ? "所有屏幕" : "仅主屏" }
            )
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
            IslandToggleRow(title: "显示固定展开按钮", info: "展开后面板右下角的外沿有一颗小锁；保持展开开着时它一定显示", isOn: $showsLockButton, enabled: !enableMinimalisticUI)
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

    private var frontAppSection: some View {
        IslandSection("实时交互", icon: "cursorarrow.motionlines", reset: IslandReset([.init(.islandFrontAppLink)])) {
            IslandToggleRow(title: "前台应用联动", info: "左侧翅膀换成前台应用的名字和图标，换了应用跟着换；iMac 自己在前台时退回选的图标", isOn: $frontAppLink, enabled: !enableMinimalisticUI && residentIconsEnabled)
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
