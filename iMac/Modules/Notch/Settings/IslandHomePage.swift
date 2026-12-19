import Defaults
import KeyboardShortcuts
import SwiftUI

// MARK: - 主页

/// 主页（对标 NookX 的主页页）：带壁纸的岛预览、常驻图标格，往下是外形 / 显示 / 展开与动画 /
/// 动画与反馈 / 常驻图标 / 歌词翅膀 / 实时交互 / 小组件
struct IslandHomePage: View {
    @ObservedObject private var router = IslandSettingsRouter.shared
    @ObservedObject private var widgets = IslandWidgetRegistry.shared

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
    // 绑的是带连带动作的 Binding，视图自己也要观察它，重置后开关才跟着复位
    @Default(.islandKeepExpanded) private var keepExpanded
    @Default(.islandFrontAppLink) private var frontAppLink
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    @State private var previewExpanded = false
    @State private var editingSide: IslandWingSide = .trailing
    @State private var iconFilter: IslandIconCategory = .all
    @State private var dropTargetID: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 25) {
            IslandHeroPreview(
                expanded: $previewExpanded,
                leadingName: leadingName,
                trailingName: IslandResidentIcon.named(trailingRaw)?.title,
                editingSide: $editingSide
            )
            // 页签凸出卡片 4，再留出 SPEC 量的 23
            .padding(.bottom, 2)

            IslandResidentIconCard(editingSide: $editingSide, filter: $iconFilter)

            shapeSection
            displaySection
            expansionSection
            feedbackSection
            residentSection
            frontAppSection
            widgetSection
        }
        #if DEBUG
        // 自测（settings.preview）：切预览看的是收起态还是展开态
        .onReceive(NotificationCenter.default.publisher(for: Notification.Name("iMac.debug.islandPreview"))) { note in
            let info = note.userInfo as? [String: String] ?? [:]
            if let state = info["state"] {
                withAnimation(.smooth(duration: 0.28)) { previewExpanded = state == "open" }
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
            IslandToggleRow(title: "移出后保持展开", info: "展开后鼠标移走也不收，要收起点页眉的小锁", isOn: IslandSettingBindings.keepsExpanded, enabled: !enableMinimalisticUI)
            IslandInlineRow(title: "展开 / 收起快捷键", info: "在任何 app 里按它都能展开或收起灵动岛；在「快捷键与手势」里改") {
                IslandPillButton(title: Self.shortcutText(.toggleNotchOpen), style: .gray) {
                    router.go(to: .page(.keysGestures))
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) {
                        IslandHighlight.shared.highlight(owner: .keysGestures, title: "切换刘海展开")
                    }
                }
            }
            IslandToggleRow(title: "显示固定展开按钮", info: "展开后的页眉右侧有一颗小锁；保持展开开着时它一定显示", isOn: $showsLockButton, enabled: !enableMinimalisticUI)
            IslandNavRow(tile: IslandTile("cursorarrow.click", tint: .blue, size: 26, radius: 7), title: "展开方式的更多设置", subtitle: "悬停区外扩、记住上一个页签、悬浮胶囊的顶边距、没有刘海的屏幕上藏到悬停") {
                router.go(to: .detail(.behaviourDetails))
            }
        }
    }

    private static func shortcutText(_ name: KeyboardShortcuts.Name) -> String {
        name.shortcut?.description ?? "未设置"
    }

    // MARK: 动画与反馈

    /// 动画速度在上游是 1–2 倍的连续值，1 倍就是默认速度；这里归成三档，取离现在最近的一档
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
            case .normal: "标准"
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
        IslandSection("动画与反馈", icon: "sparkles", reset: IslandReset([.init(.notchAnimationSpeed), .init(.enableHaptics)])) {
            IslandSegmentRow(title: "展开 / 收缩速度", selection: speedStep, options: SpeedStep.allCases, titles: \.title)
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

    // MARK: 小组件

    private static let widgetTints: [IslandTile.Tint] = [.blue, .green, .coral, .purple, .amber, .teal, .pink, .indigo, .mint, .tomato]

    private var orderedWidgets: [IslandWidgetDescriptor] {
        widgets.order.compactMap { widgets.descriptor(id: $0) }
    }

    private var widgetSection: some View {
        IslandSection("小组件", icon: "square.grid.2x2", reset: IslandReset([
            .init(
                name: "notch.widgets",
                isDefault: {
                    widgets.order == widgets.descriptors.map(\.id)
                        && widgets.enabledIDs == Set(widgets.descriptors.filter(\.enabledByDefault).map(\.id))
                },
                reset: { widgets.reset() }
            ),
        ])) {
            ForEach(Array(orderedWidgets.enumerated()), id: \.element.id) { index, descriptor in
                widgetRow(descriptor, tint: Self.widgetTints[index % Self.widgetTints.count])
            }
            Text("拖动行调顺序；也可以在岛上点右上角的编辑按钮拖卡片。取不到数的组件（比如没授权的日历）打开了也不显示。")
                .font(IslandTheme.Typography.subtitle)
                .foregroundStyle(IslandTheme.Palette.secondaryText)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.top, 12)
                .padding(.bottom, 16)
        }
    }

    private func widgetRow(_ descriptor: IslandWidgetDescriptor, tint: IslandTile.Tint) -> some View {
        let available = descriptor.isAvailable()
        let enabled = descriptor.isEnabled(in: widgets)
        let index = widgets.order.firstIndex(of: descriptor.id)
        return IslandIconRow(
            tile: IslandTile(descriptor.symbolName, tint: tint, size: 26, radius: 7),
            title: descriptor.title,
            subtitle: available ? nil : descriptor.unavailableHint,
            enabled: available
        ) {
            if available && enabled {
                Image(systemName: "line.3.horizontal")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(IslandTheme.Palette.secondaryText)
                    .padding(.trailing, 2)
                    .help("拖着调顺序")
                    .accessibilityHidden(true)
            }
            if available, enabled, let index, index > 0 {
                smallArrow("chevron.up", "上移") { widgets.move(id: descriptor.id, offset: -1) }
            }
            if available, enabled, let index, index < widgets.order.count - 1 {
                smallArrow("chevron.down", "下移") { widgets.move(id: descriptor.id, offset: 1) }
            }
            IslandToggle(isOn: Binding(
                get: { enabled },
                set: { widgets.setEnabled(id: descriptor.id, $0) }
            ), label: "显示\(descriptor.title)")
            .disabled(!available)
        }
        .background(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .fill(IslandTheme.Palette.accent.opacity(dropTargetID == descriptor.id ? 0.18 : 0))
        )
        .padding(.horizontal, -8)
        .draggable(descriptor.id) {
            IslandTile(descriptor.symbolName, tint: tint, size: 26, radius: 7).opacity(0.85)
        }
        .dropDestination(for: String.self) { items, _ in
            guard let dragged = items.first, let from = widgets.order.firstIndex(of: dragged), let to = widgets.order.firstIndex(of: descriptor.id) else { return false }
            widgets.move(id: dragged, beside: descriptor.id, side: from > to ? .before : .after)
            return true
        } isTargeted: { targeted in
            dropTargetID = targeted ? descriptor.id : nil
        }
    }

    private func smallArrow(_ symbol: String, _ help: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 10, weight: .semibold))
                .foregroundStyle(IslandTheme.Palette.secondaryText)
                .frame(width: 18, height: 24)
                .contentShape(Rectangle())
        }
        .buttonStyle(IslandPressStyle())
        .help(help)
        .accessibilityLabel(Text(help))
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

// MARK: - 岛预览

/// 主页顶上的岛预览：一张壁纸卡，中间贴顶画着岛，左右两块深色的是翅膀的位置；
/// 点左半边 / 右半边选要编辑哪一侧的常驻图标。卡片下沿正中挂一个「紧凑态 / 展开态」的页签
struct IslandHeroPreview: View {
    @Binding var expanded: Bool
    var leadingName: String?
    var trailingName: String?
    @Binding var editingSide: IslandWingSide

    /// 预览里的岛横向放大 1.5 倍，纵向压到 0.92 倍（和 NookX 一样是又宽又扁的一道），看得清又像
    private static let scale: CGFloat = 1.5
    private static let heightScale: CGFloat = 0.92
    private static let height: CGFloat = 176

    var body: some View {
        card
            .overlay(alignment: .bottom) { tab.offset(y: 4) }
    }

    private var card: some View {
        ZStack(alignment: .top) {
            IslandWallpaper()
            if expanded {
                openScene
            } else {
                closedScene
            }
        }
        .frame(height: Self.height)
        .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
        .padding(.horizontal, -IslandTheme.Metric.cardBleed)
        .accessibilityIdentifier("island.preview")
    }

    private var closedScene: some View {
        GeometryReader { proxy in
            let size = getClosedNotchSize(screen: nil)
            let notch = CGSize(width: size.width * Self.scale, height: size.height * Self.heightScale)
            let inset: CGFloat = 12
            let wingWidth = max(0, (proxy.size.width - inset * 2 - notch.width - 14) / 2)
            let wingHeight: CGFloat = 152
            let pill = shouldUseDynamicIslandMode(for: nil)
            let selectedName = editingSide == .leading ? leadingName : trailingName
            ZStack(alignment: .top) {
                HStack(alignment: .top, spacing: 7) {
                    wingZone(side: .leading, width: wingWidth, height: wingHeight)
                    Color.clear.frame(width: notch.width)
                    wingZone(side: .trailing, width: wingWidth, height: wingHeight)
                }
                .padding(.top, inset)
                coreShape(pill: pill)
                    .fill(.black)
                    .frame(width: notch.width, height: notch.height)
                    .position(x: proxy.size.width / 2, y: inset + notch.height / 2)
                Text("\(editingSide.title) · \(selectedName ?? "未选择")")
                    .font(IslandTheme.Typography.subtitle)
                    .foregroundStyle(Color(islandHex: 0x2C3138))
                    .position(x: proxy.size.width / 2, y: inset + notch.height + 22)
                // 左右两半都能点：点哪半边就在编辑哪一侧的图标
                HStack(spacing: 0) {
                    tapHalf(.leading)
                    tapHalf(.trailing)
                }
            }
        }
    }

    /// 收起态中间那道黑：上沿是直的（贴着卡片里侧），下面两个角是圆的
    private func coreShape(pill: Bool) -> AnyShape {
        pill
            ? AnyShape(DynamicIslandPillShape(cornerRadius: 14))
            : AnyShape(UnevenRoundedRectangle(bottomLeadingRadius: 12, bottomTrailingRadius: 12, style: .continuous))
    }

    /// 翅膀的位置：深色的一块，正在编辑的那一侧描一圈浅边
    private func wingZone(side: IslandWingSide, width: CGFloat, height: CGFloat) -> some View {
        RoundedRectangle(cornerRadius: 14, style: .continuous)
            .fill(.black.opacity(0.82))
            .overlay {
                RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .strokeBorder(.white.opacity(editingSide == side ? 0.75 : 0), lineWidth: 1.5)
            }
            .frame(width: width, height: height)
    }

    private func tapHalf(_ side: IslandWingSide) -> some View {
        Color.clear
            .contentShape(Rectangle())
            .onTapGesture {
                withAnimation(.smooth(duration: 0.2)) { editingSide = side }
            }
            .help(editingSide == side ? "正在编辑\(side.title)图标，从下面的格子里选" : "点这里改为编辑\(side.title)图标")
    }

    private var tab: some View {
        IslandSegmented(selection: $expanded, options: [false, true], fillsWidth: false, showsTrack: false, height: 40) { isExpanded in
            Text(isExpanded ? "展开态" : "紧凑态")
                .frame(width: 78)
        }
        .frame(width: 162, height: 40)
        .background(
            UnevenRoundedRectangle(bottomLeadingRadius: 12, bottomTrailingRadius: 12, style: .continuous)
                .fill(IslandTheme.Palette.panel)
        )
    }

    /// 展开态：展开后的岛按卡片宽度等比缩小，只看得到上面一截
    private var openScene: some View {
        GeometryReader { proxy in
            let open = openNotchSize
            let scale = min(1.35, (proxy.size.width - 24) / max(open.width, 1))
            ZStack(alignment: .top) {
                VStack(alignment: .leading, spacing: 14) {
                    HStack(spacing: 10) {
                        ForEach(0..<5, id: \.self) { index in
                            Capsule()
                                .fill(Color.white.opacity(index == 0 ? 0.55 : 0.18))
                                .frame(width: index == 0 ? 30 : 16, height: 8)
                        }
                        Spacer()
                        Circle().strokeBorder(Color.white.opacity(0.35), lineWidth: 1.2).frame(width: 14, height: 14)
                        Circle().strokeBorder(Color.white.opacity(0.35), lineWidth: 1.2).frame(width: 14, height: 14)
                    }
                    HStack(spacing: 12) {
                        cardPlaceholder(width: 170)
                        cardPlaceholder(width: 128)
                        cardPlaceholder(width: 96)
                        Spacer(minLength: 0)
                    }
                }
                .padding(.top, 14)
                .padding(.horizontal, 26)
                .padding(.bottom, 16)
            }
            .frame(width: open.width, height: open.height, alignment: .top)
            .background(Color.black)
            .clipShape(
                AnyShape(shouldUseDynamicIslandMode(for: nil)
                    ? AnyShape(DynamicIslandPillShape(cornerRadius: 24))
                    : AnyShape(NotchShape(topCornerRadius: cornerRadiusInsets.opened.top, bottomCornerRadius: cornerRadiusInsets.opened.bottom)))
            )
            .scaleEffect(scale, anchor: .top)
            .frame(width: proxy.size.width, alignment: .top)
            .padding(.top, 12)
            .position(x: proxy.size.width / 2, y: 12 + open.height * scale / 2)
        }
    }

    private func cardPlaceholder(width: CGFloat) -> some View {
        RoundedRectangle(cornerRadius: 12, style: .continuous)
            .fill(Color.white.opacity(0.07))
            .overlay {
                VStack(alignment: .leading, spacing: 8) {
                    Capsule().fill(Color.white.opacity(0.30)).frame(width: width * 0.45, height: 6)
                    HStack(spacing: 3) {
                        ForEach(0..<10, id: \.self) { index in
                            Capsule().fill(Color.white.opacity(0.38)).frame(width: 2, height: CGFloat(5 + (index * 7) % 15))
                        }
                    }
                    .frame(height: 18, alignment: .bottom)
                }
                .padding(12)
                .frame(width: width, height: 84, alignment: .topLeading)
            }
    }
}

/// 预览卡里的「桌面」：浅蓝灰的竖向渐变，上面撒一层细密、深浅不一的竖线。种子写死，每次画出来一样
struct IslandWallpaper: View {
    var body: some View {
        LinearGradient(
            colors: [Color(islandHex: 0xD6E0EC), Color(islandHex: 0xADBED2), Color(islandHex: 0x90A7C1)],
            startPoint: .top, endPoint: .bottom
        )
        .overlay {
            // 竖着的纹理：先是几条很淡的明暗带（两头渐隐），再撒一层疏密深浅都不匀的细竖线，偶尔一道粗的
            Canvas { context, size in
                // 两层各用一份种子：明暗带的条数随宽度变，细线不能跟着它重排（不然拖窗口时整幅竖线在跳）
                var bandSeed: UInt64 = 20_261_219
                var lineSeed: UInt64 = 19_261_220
                func next(_ seed: inout UInt64) -> Double {
                    seed = seed &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
                    return Double(seed >> 11) / Double(1 << 53)
                }
                var bandX: CGFloat = -30
                while bandX < size.width {
                    let width = 40 + next(&bandSeed) * 90
                    let tint = next(&bandSeed) < 0.5 ? Color.white : Color.black
                    let alpha = 0.04 + next(&bandSeed) * 0.07
                    let band = CGRect(x: bandX, y: 0, width: width, height: size.height)
                    context.fill(
                        Path(band),
                        with: .linearGradient(
                            Gradient(colors: [tint.opacity(0), tint.opacity(alpha), tint.opacity(alpha * 0.6), tint.opacity(0)]),
                            startPoint: CGPoint(x: band.minX, y: 0),
                            endPoint: CGPoint(x: band.maxX, y: 0)
                        )
                    )
                    bandX += width * (0.55 + next(&bandSeed) * 0.6)
                }
                var x: CGFloat = 0
                while x < size.width {
                    let roll = next(&lineSeed)
                    let width: CGFloat = roll < 0.07 ? 1.8 + next(&lineSeed) * 1.2 : (roll < 0.3 ? 1.1 : 0.6)
                    let alpha = roll < 0.07 ? 0.7 + next(&lineSeed) * 0.25 : 0.05 + next(&lineSeed) * next(&lineSeed) * 0.42
                    context.fill(Path(CGRect(x: x, y: 0, width: width, height: size.height)), with: .color(.black.opacity(alpha)))
                    x += width + 1.5 + next(&lineSeed) * next(&lineSeed) * 14
                }
            }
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
private struct IslandResidentIconCard: View {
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
