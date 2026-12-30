import AppKit
import AVFoundation
import Defaults
import LottieUI
import SwiftUI
import UniformTypeIdentifiers

// MARK: - 外形与尺寸

/// 「外形与尺寸」页（主题 › 打开外形与尺寸、主页 › 更多外形设置点进来的那页）：
/// 上游 Appearance 页签的各段，一行一行换成灵动岛设置的卡片式行。
/// 上游的「主屏幕样式」一节没搬——它就是主页「外形」段里的「灵动岛形态」
struct IslandAppearanceSections: View {
    var body: some View {
        VStack(alignment: .leading, spacing: 25) {
            IslandAppearanceGeneralSection()
            IslandAppearanceTabBarSection()
            IslandAppearanceWidthSection()
            IslandAppearanceGlassSection()
            IslandAppearanceMediaSection()
            IslandAppearanceLiveAnimationSection()
            IslandAppearanceLottieSection()
            IslandAppearanceExtrasSection()
            IslandAppearanceIdleSection()
            IslandAppearanceAppIconSection()
        }
    }
}

// MARK: - 卡片里的小字说明

/// 卡片里的一行小字说明（上游表单的脚注）。自己不带上下留白，摆在哪由调用处给
private struct IslandAppearanceFootnote: View {
    let text: String

    init(_ text: String) {
        self.text = text
    }

    var body: some View {
        Text(text)
            .font(IslandTheme.Typography.subtitle)
            .foregroundStyle(IslandTheme.Palette.secondaryText)
            .fixedSize(horizontal: false, vertical: true)
    }
}

// MARK: - 通用

/// 通用：页签常驻、刘海里的设置入口、阴影、圆角、收起动画
private struct IslandAppearanceGeneralSection: View {
    @ObservedObject private var coordinator = DynamicIslandViewCoordinator.shared
    /// 协调器上的 @AppStorage 不发变更通知：段里自己观察同一个键，重置之后开关才跟着翻回去
    @AppStorage("alwaysShowTabs") private var alwaysShowTabsObserved = true
    @Default(.settingsIconInNotch) private var settingsIconInNotch
    @Default(.enableShadow) private var enableShadow
    @Default(.cornerRadiusScaling) private var cornerRadiusScaling
    @Default(.useModernCloseAnimation) private var useModernCloseAnimation

    var body: some View {
        IslandSection("通用", icon: "slider.horizontal.3", reset: IslandReset([
            // 「总是显示页签」不是 Defaults 键，是协调器上的 AppStorage（默认开）
            .init(
                name: "alwaysShowTabs",
                isDefault: { coordinator.alwaysShowTabs },
                reset: { coordinator.alwaysShowTabs = true }
            ),
            .init(.settingsIconInNotch),
            .init(.enableShadow),
            .init(.cornerRadiusScaling),
            .init(.useModernCloseAnimation),
        ])) {
            IslandToggleRow(
                title: "总是显示页签",
                info: "收起时刘海里也留着页签图标；关掉后只在展开时才显示",
                isOn: $coordinator.alwaysShowTabs
            )
            IslandToggleRow(
                title: "刘海中的设置图标",
                info: "展开后页眉的右边放一个齿轮，点一下打开灵动岛的设置",
                isOn: $settingsIconInNotch
            )
            IslandToggleRow(title: "启用窗口阴影", info: "展开或鼠标停在刘海上时，给岛加一圈投影", isOn: $enableShadow)
            IslandToggleRow(title: "圆角缩放", info: "展开后用更大的圆角，收起时用小的", isOn: $cornerRadiusScaling)
            IslandToggleRow(title: "使用更简单的关闭动画", info: "收起时换一种更简单的动画", isOn: $useModernCloseAnimation)
        }
    }
}

// MARK: - 页签栏

/// 页签栏：放在哪、要不要悬停就切
private struct IslandAppearanceTabBarSection: View {
    @Default(.tabBarPosition) private var tabBarPosition
    @Default(.tabSwitchOnHover) private var tabSwitchOnHover

    var body: some View {
        IslandSection("页签栏", icon: "rectangle.split.3x1", reset: IslandReset([
            .init(.tabBarPosition) { enforceMinimumNotchWidth() },
            .init(.tabSwitchOnHover),
        ])) {
            IslandSegmentRow(
                title: "页签栏位置",
                info: tabBarPosition.description,
                selection: positionBinding,
                options: TabBarPosition.allCases,
                titles: { $0 == .top ? "顶部" : "左侧" }
            )
            IslandToggleRow(title: "悬停时切换页签", info: "指针停在页签上就切过去，不用点击", isOn: $tabSwitchOnHover)
        }
    }

    /// 左侧栏与顶栏需要的宽度不同：换了位置，展开宽度的下限也跟着变（和上游一致）
    private var positionBinding: Binding<TabBarPosition> {
        Binding(
            get: { tabBarPosition },
            set: { tabBarPosition = $0; enforceMinimumNotchWidth() }
        )
    }
}

// MARK: - 大小

/// 大小：收起时、展开后各多宽
private struct IslandAppearanceWidthSection: View {
    @Default(.openNotchWidth) private var openNotchWidth
    @Default(.closedNotchWidth) private var closedNotchWidth
    @Default(.customizePhysicalNotchWidth) private var customizePhysicalNotchWidth
    @Default(.enableMinimalisticUI) private var enableMinimalisticUI
    // 「随组件撑开」时展开宽度不看这个滑杆（主页 › 展开与动画里那一档）
    @Default(.islandExpandWidthFollowsContent) private var expandWidthFollowsContent

    /// 收起时的宽度能调的范围
    private static let closedRange = 80.0...400.0

    var body: some View {
        let recommendedMin = currentRecommendedMinimumNotchWidth()
        let tabCount = enabledStandardTabCount()
        return IslandSection("大小", icon: "ruler", reset: IslandReset([
            .init(.customizePhysicalNotchWidth) {
                DispatchQueue.main.async { Self.postWindowsResized() }
            },
            .init(.closedNotchWidth) {
                DispatchQueue.main.async { Self.postWindowsResized() }
            },
            // 展开宽度的「默认」是推荐的最小值（跟着页签数变），不是键里写死的 640——
            // 和上游那颗「重置宽度」一个意思；页签栏在左侧时最小值是 682，按 640 算重置键会一直亮着。
            // 「随组件撑开」时宽度不看这个值（滑杆也置灰），存着的旧值不算「改过」
            .init(
                name: "openNotchWidth",
                isDefault: {
                    expandWidthFollowsContent
                        || abs(Defaults[.openNotchWidth] - currentRecommendedMinimumNotchWidth()) < 0.5
                },
                reset: { Defaults[.openNotchWidth] = currentRecommendedMinimumNotchWidth() }
            ),
        ])) {
            IslandToggleRow(
                title: "自定义实体刘海宽度",
                info: "有实体刘海的屏幕上，收起时的宽度默认照着真刘海来；打开后才用下面这个数",
                isOn: customizeWidthBinding
            )
            IslandSliderRow(
                title: "收起时的宽度",
                info: "收起时那道黑有多宽；没有刘海的屏幕上就是胶囊的宽度",
                value: closedWidthBinding, range: Self.closedRange, step: 5
            ) { "\(Int($0)) px" }
            IslandSliderRow(
                title: "展开后的宽度",
                info: enableMinimalisticUI
                    ? "极简界面下展开后的宽度是固定的，关掉「极简界面」才能改"
                    : (expandWidthFollowsContent
                        ? "现在选的是「随组件撑开」，宽度跟着主页这一排组件走；在主页 › 展开与动画里改成「固定宽度」才能调"
                        : "最小不能低于下面那行的推荐值"),
                value: widthBinding(minimum: Double(recommendedMin)),
                range: Double(recommendedMin)...900,
                step: 10,
                enabled: !enableMinimalisticUI && !expandWidthFollowsContent
            ) { "\(Int($0)) px" }
            IslandInlineRow(title: "推荐宽度", info: "展开后的宽度最小能到多少，跟着启用的页签数自动变") {
                HStack(spacing: 8) {
                    Text("\(tabCount) 个页签 · 最小 \(Int(recommendedMin)) px")
                        .font(IslandTheme.Typography.subtitle)
                        .foregroundStyle(IslandTheme.Palette.secondaryText)
                    IslandPillButton(title: "恢复推荐宽度", enabled: abs(openNotchWidth - recommendedMin) >= 0.5 && !expandWidthFollowsContent) {
                        openNotchWidth = recommendedMin
                    }
                }
            }
        }
        .onAppear {
            enforceMinimumNotchWidth()
        }
    }

    private var customizeWidthBinding: Binding<Bool> {
        Binding(
            get: { customizePhysicalNotchWidth },
            set: { customizePhysicalNotchWidth = $0; Self.postWindowsResized() }
        )
    }

    private var closedWidthBinding: Binding<Double> {
        Binding(
            get: { Double(closedNotchWidth) },
            set: { newValue in
                let value = CGFloat(min(max(newValue, Self.closedRange.lowerBound), Self.closedRange.upperBound))
                if closedNotchWidth != value {
                    closedNotchWidth = value
                    Self.postWindowsResized()
                }
            }
        )
    }

    private func widthBinding(minimum: Double) -> Binding<Double> {
        Binding(
            get: { Double(openNotchWidth) },
            set: { newValue in
                let value = CGFloat(min(max(newValue, minimum), 900))
                if openNotchWidth != value {
                    openNotchWidth = value
                }
            }
        )
    }

    /// 收起时的宽度变了，窗口的尺寸要跟着变：窗口层只认这个通知
    private static func postWindowsResized() {
        NotificationCenter.default.post(name: Notification.Name.notchHeightChanged, object: nil)
    }
}

// MARK: - 锁屏玻璃

/// 锁屏玻璃：锁屏上那些卡片用什么材质，液态玻璃再用哪一种
private struct IslandAppearanceGlassSection: View {
    @Default(.lockScreenGlassStyle) private var glassStyle
    @Default(.lockScreenGlassCustomizationMode) private var glassMode
    @Default(.lockScreenMusicLiquidGlassVariant) private var musicVariant
    @Default(.lockScreenTimerLiquidGlassVariant) private var timerVariant
    @Default(.enableLockScreenMediaWidget) private var mediaWidgetEnabled
    @Default(.enableLockScreenTimerWidget) private var timerWidgetEnabled

    /// 液态玻璃要 macOS 26
    private static var hasLiquidGlass: Bool {
        if #available(macOS 26.0, *) {
            return true
        } else {
            return false
        }
    }

    /// 液态玻璃一共 20 种（v0–v19）
    private static let variantRange = Double(LiquidGlassVariant.supportedRange.lowerBound)...Double(LiquidGlassVariant.supportedRange.upperBound)

    var body: some View {
        IslandSection("锁屏玻璃", icon: "lock.display", reset: IslandReset(
            [
                .init(.lockScreenGlassStyle), .init(.lockScreenGlassCustomizationMode),
                .init(.lockScreenMusicLiquidGlassVariant), .init(.lockScreenTimerLiquidGlassVariant),
            ],
            afterReset: { enforceLockScreenGlassConsistency() }
        )) {
            IslandSegmentRow(
                title: "材质",
                info: "锁屏上音乐、计时这些卡片的底是什么材质",
                selection: $glassStyle,
                options: LockScreenGlassStyle.allCases,
                titles: \.localizedName,
                enabled: Self.hasLiquidGlass
            )
            if !Self.hasLiquidGlass {
                IslandAppearanceFootnote("液态玻璃需要 macOS 26 或更高版本")
                    .padding(.bottom, 4)
            }
            if glassStyle == .liquid {
                IslandSegmentRow(
                    title: "锁屏玻璃模式",
                    selection: $glassMode,
                    options: LockScreenGlassCustomizationMode.allCases,
                    titles: \.localizedName
                )
                if glassMode == .customLiquid {
                    IslandAppearanceFootnote("在下面给音乐面板和计时器各挑一种液态玻璃；改了会同步到「锁屏」页")
                    musicVariantRow
                    timerVariantRow
                }
            } else {
                IslandAppearanceFootnote("自定义液态玻璃要先把材质选成「液态玻璃」")
                    .padding(.bottom, 4)
            }
        }
        .onAppear(perform: enforceLockScreenGlassConsistency)
        .onChange(of: glassStyle) { _, _ in
            enforceLockScreenGlassConsistency()
        }
        .onChange(of: glassMode) { _, _ in
            enforceLockScreenGlassConsistency()
        }
    }

    /// 音乐面板的液态玻璃变体：滑杆下面带一块预览（上游的预览块，原样装进来）
    private var musicVariantRow: some View {
        IslandStackedRow(
            title: "音乐面板变体",
            info: "一共 20 种，没有名字，滑到哪个看哪个",
            valueText: "v\(musicVariant.rawValue)",
            enabled: mediaWidgetEnabled
        ) {
            VStack(alignment: .leading, spacing: 6) {
                IslandSlider(
                    value: musicVariantBinding,
                    range: Self.variantRange,
                    step: 1,
                    label: "音乐面板变体",
                    accessibilityText: "v\(musicVariant.rawValue)"
                )
                LockScreenGlassVariantPreviewCell(variant: $musicVariant)
            }
        }
    }

    private var timerVariantRow: some View {
        IslandSliderRow(
            title: "计时器小组件变体",
            info: "一共 20 种，没有名字，滑到哪个看哪个",
            value: timerVariantBinding,
            range: Self.variantRange,
            step: 1,
            enabled: timerWidgetEnabled
        ) { "v\(Int($0))" }
    }

    private var musicVariantBinding: Binding<Double> {
        Binding(
            get: { Double(musicVariant.rawValue) },
            set: { musicVariant = LiquidGlassVariant.clamped(Int($0.rounded())) }
        )
    }

    private var timerVariantBinding: Binding<Double> {
        Binding(
            get: { Double(timerVariant.rawValue) },
            set: { timerVariant = LiquidGlassVariant.clamped(Int($0.rounded())) }
        )
    }

    /// 磨砂玻璃没有「自定义」；选了自定义液态就一定得是液态玻璃（和上游一致）
    private func enforceLockScreenGlassConsistency() {
        if glassStyle == .frosted, glassMode != .standard {
            glassMode = .standard
        }
        if glassMode == .customLiquid, glassStyle != .liquid {
            glassStyle = .liquid
        }
    }
}

// MARK: - 媒体

/// 媒体：频谱和播放器的颜色
private struct IslandAppearanceMediaSection: View {
    @Default(.coloredSpectrogram) private var coloredSpectrogram
    @Default(.playerColorTinting) private var playerColorTinting
    @Default(.lightingEffect) private var lightingEffect
    @Default(.sliderColor) private var sliderColor

    var body: some View {
        IslandSection("媒体", icon: "music.note.list", reset: IslandReset([
            .init(.coloredSpectrogram), .init(.playerColorTinting), .init(.lightingEffect), .init(.sliderColor),
        ])) {
            IslandToggleRow(title: "彩色谱图", info: "频谱用专辑封面的颜色，关了是灰的", isOn: $coloredSpectrogram)
            IslandToggleRow(title: "播放器用封面取色", info: "播放器上的文字和图标跟着专辑封面的颜色变", isOn: $playerColorTinting)
            IslandToggleRow(title: "封面后的模糊效果", info: "专辑封面后面铺一层模糊的光", isOn: $lightingEffect)
            IslandPopupRow(title: "进度条颜色", selection: $sliderColor, options: SliderColorEnum.allCases, titles: \.localizedName)
        }
    }
}

// MARK: - 自定义音乐实时活动动画

/// 自定义音乐实时活动动画（上游标着「即将推出」：总开关锁死在开，下面的选择器默认不出现）
private struct IslandAppearanceLiveAnimationSection: View {
    @Default(.useMusicVisualizer) private var useMusicVisualizer
    @Default(.customVisualizers) private var customVisualizers
    @Default(.selectedVisualizer) private var selectedVisualizer

    var body: some View {
        IslandSection("自定义音乐实时活动动画", icon: "waveform.path.ecg", reset: nil) {
            IslandToggleRow(title: "使用音乐可视化器谱图", info: "这项还在做，现在固定开着；只在有播放器真的在出声时才采集音频，没在放歌时不占麦克风", isOn: $useMusicVisualizer, enabled: false)
            if !useMusicVisualizer {
                if customVisualizers.count > 0 {
                    IslandPopupRow<CustomVisualizer?>(
                        title: "所选动画",
                        selection: $selectedVisualizer,
                        options: customVisualizers.map { Optional($0) },
                        titles: { $0?.name ?? "" },
                        width: 220
                    )
                } else {
                    IslandInlineRow(title: "所选动画") {
                        Text("没有可用的自定义动画")
                            .font(IslandTheme.Typography.subtitle)
                            .foregroundStyle(IslandTheme.Palette.secondaryText)
                    }
                }
            }
        }
    }
}

// MARK: - 自定义可视化器

/// 自定义可视化器（Lottie）：一列可视化器，加号添加、减号删掉点选的那个
private struct IslandAppearanceLottieSection: View {
    @Default(.customVisualizers) private var customVisualizers
    @Default(.selectedVisualizer) private var selectedVisualizer
    @State private var selectedListVisualizer: CustomVisualizer?
    @State private var isPresented = false
    @State private var name = ""
    @State private var url = ""
    @State private var speed: Double = 1.0

    var body: some View {
        IslandSection("自定义可视化器（Lottie）", icon: "wand.and.stars", reset: IslandReset([.init(.selectedVisualizer)])) {
            if customVisualizers.isEmpty {
                Text("没有自定义可视化器")
                    .font(IslandTheme.Typography.row)
                    .foregroundStyle(IslandTheme.Palette.secondaryText)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 30)
            } else {
                VStack(spacing: 0) {
                    ForEach(customVisualizers, id: \.self) { visualizer in
                        visualizerRow(visualizer)
                    }
                }
            }
            IslandInlineRow(
                title: "添加 / 删除可视化器",
                info: "「添加」填一个 Lottie JSON 的链接；先在列表里点一下选中，再用「删除」移走"
            ) {
                HStack(spacing: 8) {
                    IslandPillButton(title: "添加", systemImage: "plus", style: .gray) {
                        name = ""
                        url = ""
                        speed = 1.0
                        isPresented.toggle()
                    }
                    IslandPillButton(title: "删除", systemImage: "minus", style: .gray, enabled: selectedListVisualizer != nil, action: removeMarked)
                }
            }
        }
        .sheet(isPresented: $isPresented) {
            IslandAppearanceVisualizerSheet(name: $name, url: $url, speed: $speed) {
                isPresented.toggle()
            } onAdd: {
                addVisualizer()
            }
        }
    }

    /// 列表里的一行：缩略图 + 名字；点一下选中（准备删除），再点取消
    private func visualizerRow(_ visualizer: CustomVisualizer) -> some View {
        let marked = selectedListVisualizer == visualizer
        return HStack(spacing: 10) {
            LottieView(state: LUStateData(type: .loadedFrom(visualizer.url), speed: visualizer.speed, loopMode: .loop))
                .frame(width: 30, height: 30)
            Text(visualizer.name)
                .font(IslandTheme.Typography.row)
                .foregroundStyle(IslandTheme.Palette.text)
                .lineLimit(1)
            Spacer(minLength: 12)
            if selectedVisualizer == visualizer {
                Text("已选择")
                    .font(IslandTheme.Typography.subtitle)
                    .foregroundStyle(IslandTheme.Palette.secondaryText)
            }
        }
        .padding(.horizontal, 6)
        .frame(height: IslandTheme.Metric.rowPadding * 2 + IslandTheme.Metric.labelHeight)
        .background(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .fill(IslandTheme.Palette.accent.opacity(marked ? 0.18 : 0))
        )
        .contentShape(Rectangle())
        .onTapGesture {
            selectedListVisualizer = marked ? nil : visualizer
        }
        .islandRowAnchor()
    }

    private func addVisualizer() {
        // 上游这里是 `URL(string: url)!`：链接填错会直接崩。改成不合法的链接不加
        guard let target = URL(string: url) else { return }
        let visualizer = CustomVisualizer(UUID: UUID(), name: name, url: target, speed: CGFloat(speed))
        if !customVisualizers.contains(visualizer) {
            customVisualizers.append(visualizer)
        }
        isPresented.toggle()
    }

    /// 删掉列表里点选的那个；它正好是「所选动画」的话，改选第一个
    private func removeMarked() {
        guard let visualizer = selectedListVisualizer else { return }
        selectedListVisualizer = nil
        if let index = customVisualizers.firstIndex(of: visualizer) {
            customVisualizers.remove(at: index)
        }
        if visualizer == selectedVisualizer, !customVisualizers.isEmpty {
            selectedVisualizer = customVisualizers[0]
        }
    }
}

/// 「添加新的可视化器」的小面板
private struct IslandAppearanceVisualizerSheet: View {
    @Binding var name: String
    @Binding var url: String
    @Binding var speed: Double
    let onCancel: () -> Void
    let onAdd: () -> Void

    init(name: Binding<String>, url: Binding<String>, speed: Binding<Double>, onCancel: @escaping () -> Void, onAdd: @escaping () -> Void) {
        self._name = name
        self._url = url
        self._speed = speed
        self.onCancel = onCancel
        self.onAdd = onAdd
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("添加新的可视化器")
                .font(IslandTheme.Typography.pageTitle)
                .foregroundStyle(IslandTheme.Palette.text)
            TextField("名称", text: $name)
                .textFieldStyle(.roundedBorder)
            TextField("Lottie JSON 链接", text: $url)
                .textFieldStyle(.roundedBorder)
            IslandSliderRow(title: "速度", value: $speed, range: 0...2, step: 0.1) { String(format: "%.1f×", $0) }
            HStack {
                IslandPillButton(title: "取消", style: .gray, action: onCancel)
                Spacer()
                IslandPillButton(title: "添加", style: .gray, enabled: URL(string: url) != nil, action: onAdd)
            }
        }
        .padding(20)
        .frame(width: 380)
        .background(IslandTheme.Palette.panel)
    }
}

// MARK: - 其他功能

/// 其他功能：动态镜像（形状、用哪个摄像头）和空闲动画的开关
private struct IslandAppearanceExtrasSection: View {
    @ObservedObject private var webcamManager = WebcamManager.shared
    @Default(.showMirror) private var showMirror
    @Default(.mirrorShape) private var mirrorShape
    @Default(.selectedCameraID) private var selectedCameraID
    @Default(.showNotHumanFace) private var showNotHumanFace

    var body: some View {
        IslandSection("其他功能", icon: "ellipsis.circle", reset: IslandReset([
            .init(.showMirror),
            .init(.mirrorShape),
            .init(.selectedCameraID) { restartMirrorIfShowing() },
            .init(.showNotHumanFace),
        ])) {
            IslandToggleRow(
                title: "启用动态镜像",
                info: "展开后的主页里放一块摄像头画面，可以当镜子照",
                isOn: $showMirror,
                enabled: hasCamera
            )
            IslandSegmentRow(
                title: "镜像形状",
                selection: $mirrorShape,
                options: [MirrorShapeEnum.circle, .rectangle],
                titles: { $0 == .circle ? "圆形" : "方形" }
            )
            if webcamManager.cameraAvailable {
                IslandPopupRow(
                    title: "镜像摄像头",
                    selection: cameraBinding,
                    options: webcamManager.availableCameras.map(\.uniqueID),
                    titles: self.cameraName,
                    width: 220
                )
            }
            IslandToggleRow(
                title: "空闲动画",
                info: "没在放歌、收起的时候，刘海里播放一个小动画",
                isOn: $showNotHumanFace
            )
        }
    }

    /// 没有摄像头就不能开镜像（和上游一致）
    private var hasCamera: Bool {
        AVCaptureDevice.default(for: .video) != nil
    }

    private var cameraBinding: Binding<String> {
        Binding(
            get: { selectedCameraID },
            set: { selectedCameraID = $0; restartMirrorIfShowing() }
        )
    }

    /// 摄像头名字；还没选过时（存的是空串）显示第一个，上游这里是留空的
    private func cameraName(_ id: String) -> String {
        let cameras = webcamManager.availableCameras
        if let camera = cameras.first(where: { $0.uniqueID == id }) {
            return camera.localizedName
        }
        return id.isEmpty ? (cameras.first?.localizedName ?? "默认摄像头") : id
    }

    /// 换了摄像头：镜像正开着的话重开一次会话
    private func restartMirrorIfShowing() {
        if Defaults[.showMirror] {
            webcamManager.stopSession()
            webcamManager.startSession()
        }
    }
}

// MARK: - 空闲动画样式

/// 空闲动画样式：一排能横着滑的预览卡。卡片、「+」卡、从链接添加的面板、编辑器都是上游的，原样装进来；
/// 导入、删除、编辑那一套状态和连带动作也照上游
private struct IslandAppearanceIdleSection: View {
    @Default(.customIdleAnimations) private var customIdleAnimations
    @Default(.selectedIdleAnimation) private var selectedIdleAnimation
    @Default(.showNotHumanFace) private var showNotHumanFace

    @State private var showingFilePicker = false
    @State private var showingURLSheet = false
    @State private var urlInput = ""
    @State private var nameInput = ""
    @State private var selectedForDeletion: CustomIdleAnimation?
    @State private var showingDeleteAlert = false
    @State private var importError: String?
    @State private var showingError = false
    // 编辑器的状态
    @State private var showingEditor = false
    @State private var editorSourceURL: URL?
    @State private var editorIsRemote = false
    @State private var editedAnimation: CustomIdleAnimation?
    @State private var editingExistingAnimation: CustomIdleAnimation?

    /// 正在打开编辑器的那一份（sheet(item:) 用）
    private struct EditorItem: Identifiable {
        let id = UUID()
        let url: URL?
        let isRemote: Bool
        let existingAnimation: CustomIdleAnimation?
    }

    private var editorItemBinding: Binding<EditorItem?> {
        Binding(
            get: {
                showingEditor
                    ? EditorItem(url: editorSourceURL, isRemote: editorIsRemote, existingAnimation: editingExistingAnimation)
                    : nil
            },
            set: { newValue in
                showingEditor = newValue != nil
                if newValue == nil {
                    // 关掉编辑器时收拾干净
                    editorSourceURL = nil
                    editingExistingAnimation = nil
                }
            }
        )
    }

    var body: some View {
        IslandSection("空闲动画样式", icon: "face.smiling", reset: IslandReset([.init(.selectedIdleAnimation)])) {
            if showNotHumanFace {
                IslandStackedRow(
                    title: "空闲动画样式",
                    info: "点一张卡选中；鼠标移上去点右上角的 × 删掉自己加的，右键可以编辑",
                    valueText: "\(customIdleAnimations.count) 个动画"
                ) {
                    ScrollView(.horizontal, showsIndicators: false) {
                        LazyHStack(spacing: 16) {
                            ForEach(customIdleAnimations) { animation in
                                AnimationPreviewCard(
                                    animation: animation,
                                    isSelected: selectedIdleAnimation?.id == animation.id,
                                    onSelect: {
                                        withAnimation(.easeInOut(duration: 0.2)) {
                                            selectedIdleAnimation = animation
                                        }
                                    },
                                    onDelete: animation.isBuiltIn ? nil : {
                                        selectedForDeletion = animation
                                        showingDeleteAlert = true
                                    },
                                    onEdit: { startEditing(animation) }
                                )
                            }
                            AddAnimationCard {
                                showingFilePicker = true
                            } onAddURL: {
                                urlInput = ""
                                nameInput = ""
                                showingURLSheet = true
                            }
                        }
                        .padding(.vertical, 12)
                        .padding(.horizontal, 4)
                    }
                    .frame(height: 140)
                }
            } else {
                IslandAppearanceFootnote("打开上面的「空闲动画」开关后，在这里挑一个空闲时显示的动画")
                    .padding(.vertical, 14)
            }
        }
        .fileImporter(isPresented: $showingFilePicker, allowedContentTypes: [UTType.json], allowsMultipleSelection: false) { result in
            handleFileImport(result)
        }
        .sheet(isPresented: $showingURLSheet) {
            URLImportSheet(
                urlInput: $urlInput,
                nameInput: $nameInput,
                onImport: { handleURLImport() },
                onCancel: { showingURLSheet = false }
            )
        }
        .sheet(item: editorItemBinding) { item in
            AnimationEditorView(
                sourceURL: item.url ?? URL(string: "builtin://face")!,
                isRemoteURL: item.isRemote,
                animation: $editedAnimation,
                existingAnimation: item.existingAnimation
            )
            .interactiveDismissDisabled(false)
            .onChange(of: editedAnimation) { _, newValue in
                if let animation = newValue {
                    // 编辑器里导入 / 编辑成功了
                    if let existingAnim = editingExistingAnimation {
                        // 编辑已有的：换掉它
                        var animations = Defaults[.customIdleAnimations]
                        if let index = animations.firstIndex(where: { $0.id == existingAnim.id }) {
                            animations[index] = animation
                            Defaults[.customIdleAnimations] = animations

                            // 被编辑的正好是选中的那个，选中项跟着换
                            if selectedIdleAnimation?.id == existingAnim.id {
                                Defaults[.selectedIdleAnimation] = animation
                            }
                        }
                    } else {
                        // 新导入的：直接选中它
                        withAnimation {
                            selectedIdleAnimation = animation
                        }
                    }
                    showingEditor = false
                    editorSourceURL = nil
                    editedAnimation = nil
                    editingExistingAnimation = nil
                }
            }
        }
        .alert("删除动画", isPresented: $showingDeleteAlert) {
            Button("取消", role: .cancel) { }
            Button("删除", role: .destructive) {
                if let animation = selectedForDeletion {
                    _ = IdleAnimationManager.shared.deleteAnimation(animation)
                }
            }
        } message: {
            if let animation = selectedForDeletion {
                Text("确定要删除「\(animation.name)」吗？")
            }
        }
        .alert("导入错误", isPresented: $showingError) {
            Button("好的") { }
        } message: {
            Text(importError ?? "发生了未知错误")
        }
    }

    /// 右键「编辑动画」：带着它原来的来源进编辑器
    private func startEditing(_ animation: CustomIdleAnimation) {
        editingExistingAnimation = animation
        switch animation.source {
        case .lottieFile(let url):
            editorSourceURL = url
            editorIsRemote = false
        case .lottieURL(let url):
            editorSourceURL = url
            editorIsRemote = true
        }
        // 等状态都落下再开编辑器（和上游一样延后一点）
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) {
            showingEditor = true
        }
    }

    private func handleFileImport(_ result: Result<[URL], Error>) {
        switch result {
        case .success(let urls):
            guard let url = urls.first else { return }
            // 不直接入库：先进编辑器调一下
            editorSourceURL = url
            editorIsRemote = false
            editedAnimation = nil
            editingExistingAnimation = nil
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) {
                showingEditor = true
            }
        case .failure(let error):
            importError = error.localizedDescription
            showingError = true
        }
    }

    private func handleURLImport() {
        guard let url = URL(string: urlInput), !nameInput.isEmpty else {
            importError = "请填写有效的链接和名称"
            showingError = true
            return
        }
        editorSourceURL = url
        editorIsRemote = true
        editedAnimation = nil
        editingExistingAnimation = nil
        showingURLSheet = false
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) {
            showingEditor = true
        }
    }
}

// MARK: - 应用图标

/// 应用图标：一格一格的图标卡，点一下换上；能把图片文件直接拖进来
private struct IslandAppearanceAppIconSection: View {
    @Default(.customAppIcons) private var customAppIcons
    @Default(.selectedAppIconID) private var selectedAppIconID
    @State private var isIconImporterPresented = false
    @State private var isIconDropTarget = false
    @State private var iconImportError: String?

    private let columns = [GridItem(.adaptive(minimum: 90), spacing: 12)]

    var body: some View {
        IslandSection("应用图标", icon: "app.badge", reset: IslandReset([
            // 选回默认图标后要把 Dock 上的图标换回去
            .init(.selectedAppIconID) { applySelectedAppIcon() },
        ])) {
            IslandStackedRow(
                title: "图标库",
                info: "点一下换成这个图标；自己加的图标右键能移除，也可以把图片文件直接拖到这一块"
            ) {
                VStack(alignment: .leading, spacing: 12) {
                    iconGrid
                    HStack(spacing: 8) {
                        IslandPillButton(title: "添加图标", systemImage: "plus", style: .gray) {
                            iconImportError = nil
                            isIconImporterPresented = true
                        }
                        IslandPillButton(
                            title: "移除所选",
                            systemImage: "minus",
                            style: .gray,
                            enabled: selectedAppIconID != nil,
                            action: removeSelectedIcon
                        )
                    }
                    Text(iconImportError ?? "把 PNG、JPEG、TIFF 或 ICNS 图片拖到上面，或点「添加图标」")
                        .font(IslandTheme.Typography.subtitle)
                        .foregroundStyle(IslandTheme.Palette.secondaryText)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
        .fileImporter(isPresented: $isIconImporterPresented, allowedContentTypes: [.png, .jpeg, .tiff, .icns, .image]) { result in
            switch result {
            case .success(let url):
                importCustomIcon(from: url)
            case .failure:
                iconImportError = "图标导入已取消或失败。"
            }
        }
    }

    private var iconGrid: some View {
        LazyVGrid(columns: columns, spacing: 12) {
            appIconCard(title: "默认", image: defaultAppIconImage(), isSelected: selectedAppIconID == nil) {
                selectedAppIconID = nil
                applySelectedAppIcon()
            }
            ForEach(customAppIcons) { icon in
                appIconCard(
                    title: icon.name,
                    image: customIconImage(for: icon),
                    isSelected: selectedAppIconID == icon.id.uuidString
                ) {
                    selectedAppIconID = icon.id.uuidString
                    applySelectedAppIcon()
                }
                .contextMenu {
                    Button("移除") {
                        removeCustomIcon(icon)
                    }
                }
            }
        }
        .padding(8)
        .background(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .fill(Color.secondary.opacity(isIconDropTarget ? 0.18 : 0.1))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .strokeBorder(IslandTheme.Palette.accent.opacity(isIconDropTarget ? 0.8 : 0), lineWidth: 2)
        )
        .onDrop(of: [UTType.fileURL], isTargeted: $isIconDropTarget) { providers in
            handleIconDrop(providers)
        }
    }

    private func defaultAppIconImage() -> NSImage? {
        NSImage(named: Bundle.main.iconFileName ?? "AppIcon")
    }

    private func customIconImage(for icon: CustomAppIcon) -> NSImage? {
        NSImage(contentsOf: icon.fileURL)
    }

    /// 上游的图标卡，原样搬过来（只把语义色换成了灵动岛设置的调色板）
    private func appIconCard(title: String, image: NSImage?, isSelected: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            VStack(spacing: 6) {
                Group {
                    if let image {
                        Image(nsImage: image)
                            .resizable()
                            .aspectRatio(contentMode: .fit)
                    } else {
                        Image(systemName: "app.dashed")
                            .font(.system(size: 28, weight: .medium))
                            .foregroundStyle(IslandTheme.Palette.secondaryText)
                    }
                }
                .frame(width: 64, height: 64)
                .background(
                    RoundedRectangle(cornerRadius: 16, style: .continuous)
                        .fill(Color.black.opacity(0.08))
                )
                .overlay(
                    RoundedRectangle(cornerRadius: 16, style: .continuous)
                        .strokeBorder(isSelected ? IslandTheme.Palette.accent : Color.clear, lineWidth: 2)
                )

                Text(title)
                    .font(IslandTheme.Typography.subtitle)
                    .lineLimit(1)
                    .foregroundStyle(isSelected ? IslandTheme.Palette.segmentText : IslandTheme.Palette.secondaryText)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 3)
                    .background(
                        Capsule().fill(isSelected ? IslandTheme.Palette.accent : Color.clear)
                    )
            }
            .frame(maxWidth: .infinity)
        }
        .buttonStyle(.plain)
    }

    private func handleIconDrop(_ providers: [NSItemProvider]) -> Bool {
        let matching = providers.first { $0.hasItemConformingToTypeIdentifier(UTType.fileURL.identifier) }
        guard let provider = matching else { return false }
        provider.loadItem(forTypeIdentifier: UTType.fileURL.identifier, options: nil) { item, _ in
            let url: URL?
            if let directURL = item as? URL {
                url = directURL
            } else if let data = item as? Data {
                url = URL(dataRepresentation: data, relativeTo: nil)
            } else {
                url = nil
            }
            guard let url else { return }
            Task { @MainActor in importCustomIcon(from: url) }
        }
        return true
    }

    private func importCustomIcon(from url: URL) {
        guard let image = NSImage(contentsOf: url) else {
            iconImportError = "无法将该文件载入为图像。"
            return
        }
        let name = url.deletingPathExtension().lastPathComponent
        let ext = url.pathExtension.isEmpty ? "png" : url.pathExtension
        let id = UUID()
        let fileName = "custom-icon-\(id.uuidString).\(ext)"
        let destination = CustomAppIcon.iconDirectory.appendingPathComponent(fileName)

        do {
            let data = try Data(contentsOf: url)
            try data.write(to: destination, options: [.atomic])
        } catch {
            iconImportError = "无法存储图标文件。"
            return
        }

        let newIcon = CustomAppIcon(id: id, name: name.isEmpty ? "自定义图标" : name, fileName: fileName)
        if !customAppIcons.contains(newIcon) {
            customAppIcons.append(newIcon)
        }
        selectedAppIconID = newIcon.id.uuidString
        NSApp.applicationIconImage = image
        iconImportError = nil
    }

    private func removeCustomIcon(_ icon: CustomAppIcon) {
        if let index = customAppIcons.firstIndex(of: icon) {
            customAppIcons.remove(at: index)
        }
        if FileManager.default.fileExists(atPath: icon.fileURL.path) {
            try? FileManager.default.removeItem(at: icon.fileURL)
        }
        if selectedAppIconID == icon.id.uuidString {
            selectedAppIconID = nil
            applySelectedAppIcon()
        }
    }

    private func removeSelectedIcon() {
        if let id = selectedAppIconID,
           let icon = customAppIcons.first(where: { $0.id.uuidString == id }) {
            removeCustomIcon(icon)
        }
    }
}

// MARK: - 搜索索引

extension IslandAppearanceSections {
    /// 搜索用：每一行的标题（必须和行的 title 一字不差）和中文关键词
    static let searchEntries: [(title: String, keywords: [String])] = [
        // 通用
        (title: "总是显示页签", keywords: ["外形", "通用", "页签", "标签页", "页签栏", "收起", "tabs"]),
        (title: "刘海中的设置图标", keywords: ["外形", "通用", "设置", "图标", "齿轮", "入口", "settings"]),
        (title: "启用窗口阴影", keywords: ["外形", "通用", "阴影", "投影", "shadow"]),
        (title: "圆角缩放", keywords: ["外形", "通用", "圆角", "形状", "corner radius"]),
        (title: "使用更简单的关闭动画", keywords: ["外形", "通用", "动画", "收起", "关闭", "close animation"]),
        // 页签栏
        (title: "页签栏位置", keywords: ["外形", "页签", "页签栏", "标签页", "位置", "顶部", "左侧", "侧栏", "tabs"]),
        (title: "悬停时切换页签", keywords: ["外形", "页签", "页签栏", "悬停", "切换", "hover"]),
        // 大小
        (title: "自定义实体刘海宽度", keywords: ["外形", "尺寸", "大小", "宽度", "刘海", "实体刘海", "width"]),
        (title: "收起时的宽度", keywords: ["外形", "尺寸", "大小", "宽度", "收起", "胶囊", "pill"]),
        (title: "展开后的宽度", keywords: ["外形", "尺寸", "大小", "宽度", "展开", "width"]),
        (title: "推荐宽度", keywords: ["外形", "尺寸", "大小", "宽度", "最小", "推荐", "重置"]),
        // 锁屏玻璃
        (title: "材质", keywords: ["外形", "锁屏", "玻璃", "液态玻璃", "磨砂玻璃", "材质", "glass"]),
        (title: "锁屏玻璃模式", keywords: ["外形", "锁屏", "玻璃", "模式", "自定义液态玻璃", "标准", "glass"]),
        (title: "音乐面板变体", keywords: ["外形", "锁屏", "液态玻璃", "变体", "音乐面板", "variant"]),
        (title: "计时器小组件变体", keywords: ["外形", "锁屏", "液态玻璃", "变体", "计时器", "timer"]),
        // 媒体
        (title: "彩色谱图", keywords: ["外形", "媒体", "音乐", "频谱", "谱图", "颜色", "spectrogram"]),
        (title: "播放器用封面取色", keywords: ["外形", "媒体", "音乐", "播放器", "封面", "取色", "颜色", "tinting"]),
        (title: "封面后的模糊效果", keywords: ["外形", "媒体", "音乐", "模糊", "封面", "光晕", "blur"]),
        (title: "进度条颜色", keywords: ["外形", "媒体", "音乐", "进度条", "滑块", "颜色", "强调色", "slider"]),
        // 自定义音乐实时活动动画 / 自定义可视化器
        (title: "使用音乐可视化器谱图", keywords: ["外形", "音乐", "可视化", "频谱", "谱图", "实时活动", "动画"]),
        (title: "所选动画", keywords: ["外形", "音乐", "动画", "可视化器", "Lottie", "实时活动"]),
        (title: "添加 / 删除可视化器", keywords: ["外形", "可视化器", "Lottie", "动画", "添加", "删除"]),
        // 其他功能
        (title: "启用动态镜像", keywords: ["外形", "其他功能", "镜像", "摄像头", "镜子", "mirror"]),
        (title: "镜像形状", keywords: ["外形", "其他功能", "镜像", "形状", "圆形", "方形", "mirror"]),
        (title: "镜像摄像头", keywords: ["外形", "其他功能", "镜像", "摄像头", "相机", "camera"]),
        (title: "空闲动画", keywords: ["外形", "其他功能", "空闲", "动画", "表情", "脸", "idle"]),
        (title: "空闲动画样式", keywords: ["外形", "空闲", "动画", "样式", "表情", "脸", "idle"]),
        // 应用图标
        (title: "图标库", keywords: ["外形", "应用图标", "图标", "自定义图标", "Dock", "app icon"]),
    ]
}
