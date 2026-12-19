import AppKit
import CoreLocation
import Defaults
import EventKit
import SwiftUI

// MARK: - 页面

/// 「功能增强 › 锁屏」整页：锁屏上的实时活动、Siri 检测、预览、玻璃材质、媒体面板、计时、天气、提醒、
/// 电池、专注、日历、位置与宽度。行来自上游的 `LockScreenSettings`，
/// 每一行出不出来、灰不灰、改了之后连带做什么，都照上游来。
/// 整页的 body 只负责把各段排起来（每段单独一个结构体，防 SwiftUI 泛型嵌套太深爆栈）
struct IslandLockScreenSections: View {
    var body: some View {
        VStack(alignment: .leading, spacing: 25) {
            IslandLockScreenLiveActivitySection()
            IslandLockScreenSiriSection()
            IslandLockScreenPreviewSection()
            IslandLockScreenGlassSection()
            IslandLockScreenMediaPanelSection()
            IslandLockScreenPlayerSection()
            IslandLockScreenTimerSection()
            IslandLockScreenWeatherSection()
            IslandLockScreenWeatherDataSection()
            IslandLockScreenReminderSection()
            // 没有电池的机器（台式机）上游也不出这一段
            if BatteryActivityManager.shared.hasBattery() {
                IslandLockScreenBatterySection()
            }
            IslandLockScreenFocusSection()
            IslandLockScreenCalendarSection()
            IslandLockScreenPositioningSection()
        }
    }
}

// MARK: - 共用的小件

/// 卡片里的说明小字：跟在相关的那一行下面
private struct LockScreenNote: View {
    let text: String
    var dimmed = false

    var body: some View {
        Text(text)
            .font(IslandTheme.Typography.subtitle)
            .foregroundStyle(IslandTheme.Palette.secondaryText)
            .fixedSize(horizontal: false, vertical: true)
            .padding(.top, 2)
            .padding(.bottom, IslandTheme.Metric.rowPadding)
            .opacity(dimmed ? 0.5 : 1)
    }
}

/// 行右边的当前值（上下位置那一类只读的数）
private struct LockScreenValueText: View {
    let text: String

    var body: some View {
        Text(text)
            .font(IslandTheme.Typography.rowStrong)
            .foregroundStyle(IslandTheme.Palette.text)
            .padding(.trailing, 4)
    }
}

/// 「需要「xxx」权限」+「打开系统设置」（隐私与安全性里对应的那一页）。还没问过系统时再多一个「请求访问」，
/// 走上游日历页的那两个申请调用；跳转用的是上游日历页那一行 `x-apple.systempreferences` 的写法
private func lockScreenPermissionRow(
    _ permission: String,
    pane: String,
    info: String? = nil,
    request: (() -> Void)? = nil
) -> some View {
    IslandInlineRow(title: "需要「\(permission)」权限", info: info) {
        if let request {
            IslandPillButton(title: "请求访问", style: .gray, action: request)
        }
        IslandPillButton(title: "打开系统设置", systemImage: "gearshape", style: .gray) {
            if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?\(pane)") {
                NSWorkspace.shared.open(url)
            }
        }
    }
}

// MARK: - 实时活动与反馈

/// 锁屏时灵动岛里的锁定图标、用哪个图标、锁屏 / 解锁的提示音
private struct IslandLockScreenLiveActivitySection: View {
    @Default(.enableLockScreenLiveActivity) private var enabled
    @Default(.lockScreenLiveActivityIconStyle) private var iconStyle
    @Default(.enableLockSounds) private var playSounds

    var body: some View {
        IslandSection("实时活动与反馈", icon: "lock.fill", reset: IslandReset([
            .init(.enableLockScreenLiveActivity),
            .init(.lockScreenLiveActivityIconStyle),
            .init(.enableLockSounds),
        ])) {
            IslandToggleRow(
                title: "启用锁屏实时活动",
                info: "锁屏时灵动岛展开，里面显示锁定图标",
                isOn: $enabled
            )
            IslandStackedRow(
                title: "实时活动图标",
                info: "可以选锁定、指纹或者两个都要；选了指纹时，实时活动会多停一会儿，等解锁动画播完"
            ) {
                HStack(spacing: 16) {
                    // 上游的图标样式卡，原样装进来。一个都没选时点哪个都是「两个都显示」；两个都选着时点了就只剩另一个
                    LockScreenIconStyleCard(title: "锁定", systemImage: "lock.fill", isSelected: iconStyle.showsLock) {
                        if iconStyle.showsLock {
                            if iconStyle.showsFingerprint {
                                iconStyle = .fingerprint
                            }
                        } else {
                            iconStyle = .both
                        }
                    }
                    LockScreenIconStyleCard(title: "指纹", systemImage: "touchid", isSelected: iconStyle.showsFingerprint) {
                        if iconStyle.showsFingerprint {
                            if iconStyle.showsLock {
                                iconStyle = .lock
                            }
                        } else {
                            iconStyle = .both
                        }
                    }
                }
                .frame(maxWidth: .infinity)
            }
            IslandToggleRow(title: "播放锁屏/解锁提示音", isOn: $playSounds)
        }
    }
}

// MARK: - Siri 检测

/// 呼出 Siri 时锁屏组件多快让开
private struct IslandLockScreenSiriSection: View {
    @Default(.siriResponsivenessMode) private var mode

    var body: some View {
        IslandSection("Siri 检测", icon: "waveform", reset: IslandReset([.init(.siriResponsivenessMode)])) {
            IslandSegmentRow(
                title: "Siri 检测速度",
                info: "检测速度越快，呼出 Siri 时组件隐藏得越及时，但使用电池时可能增加耗电",
                selection: $mode,
                options: SiriResponsivenessMode.allCases,
                titles: \.displayName
            )
            LockScreenNote(text: mode.description)
        }
    }
}

// MARK: - 预览

/// 开 / 关锁屏小组件的预览窗口（没有可重置的键）
private struct IslandLockScreenPreviewSection: View {
    @ObservedObject private var previewManager = LockScreenWidgetPreviewManager.shared

    var body: some View {
        IslandLabeledSection("eye", "预览") {
            IslandCard {
                IslandInlineRow(
                    title: "预览锁屏小组件",
                    info: "打开一个透明的预览窗口，用模拟数据照着现在的锁屏小组件配置画一遍，调上面这些设置时开着它实时看"
                ) {
                    IslandPillButton(
                        title: previewManager.isPreviewVisible ? "隐藏锁屏预览" : "预览锁屏小组件",
                        systemImage: previewManager.isPreviewVisible ? "eye.slash" : "play.rectangle",
                        style: .gray
                    ) {
                        previewManager.togglePreview()
                    }
                }
            }
        }
    }
}

// MARK: - 玻璃材质

/// 锁屏小组件共用的材质和玻璃模式。上游在整页上挂的两个连带动作（材质和模式要一致）跟着这一段走
private struct IslandLockScreenGlassSection: View {
    @Default(.lockScreenGlassStyle) private var style
    @Default(.lockScreenGlassCustomizationMode) private var mode

    var body: some View {
        IslandSection("玻璃材质", icon: "circle.lefthalf.filled", reset: IslandReset([
            .init(.lockScreenGlassStyle),
            .init(.lockScreenGlassCustomizationMode),
        ])) {
            IslandPopupRow(
                title: "材质",
                info: "锁屏小组件共用的材质",
                selection: $style,
                options: LockScreenGlassStyle.allCases,
                titles: \.localizedName
            )
            if style == .liquid {
                IslandSegmentRow(
                    title: "玻璃模式",
                    info: "「标准」只用经典的磨砂 / 液态；「自定义液态玻璃」可以给每个小组件各挑一种变体",
                    selection: $mode,
                    options: LockScreenGlassCustomizationMode.allCases,
                    titles: \.localizedName
                )
                if mode == .customLiquid {
                    LockScreenNote(text: "「播放器与封面」「计时器小组件」两段里各有一根变体滑杆，可以分别挑一种 Apple 液态玻璃变体")
                }
            } else {
                LockScreenNote(text: "自定义液态玻璃要先把材质设成液态玻璃")
            }
            LockScreenNote(text: "这里是锁屏小组件共用的材质。选「自定义液态玻璃」后，每个小组件的变体滑杆才可用；「标准」就用经典的磨砂 / 液态")
        }
        .onAppear(perform: enforceConsistency)
        .onChange(of: style) { _, _ in enforceConsistency() }
        .onChange(of: mode) { _, _ in enforceConsistency() }
    }

    /// 上游的 enforceLockScreenGlassConsistency：磨砂只能配标准，自定义液态玻璃要液态玻璃材质
    private func enforceConsistency() {
        if style == .frosted, mode != .standard {
            mode = .standard
        }
        if mode == .customLiquid, style != .liquid {
            style = .liquid
        }
    }
}

// MARK: - 媒体面板

/// 锁屏时钟上方的播放控件：开不开、要不要应用图标、边框、音量滑块
private struct IslandLockScreenMediaPanelSection: View {
    @Default(.enableLockScreenMediaWidget) private var enabled
    @Default(.lockScreenShowAppIcon) private var showsAppIcon
    @Default(.lockScreenMusicMergedAirPlayOutput) private var mergedAirPlay
    @Default(.lockScreenPanelShowsBorder) private var showsBorder
    @Default(.alwaysShowLockScreenVolume) private var alwaysShowsVolume
    // 不是这一段的行，但「始终显示音量控件」靠它决定能不能用
    @Default(.showMediaOutputControl) private var showsOutputControl
    @Default(.showStandardMediaControls) private var standardControls
    @ObservedObject private var musicManager = MusicManager.shared

    /// 正在用「音乐」放歌时才出「隔空播放」那一行
    private var isAppleMusicActive: Bool {
        musicManager.bundleIdentifier == "com.apple.Music"
    }

    var body: some View {
        IslandSection("媒体面板", icon: "play.rectangle", reset: IslandReset([
            .init(.enableLockScreenMediaWidget),
            .init(.lockScreenShowAppIcon),
            .init(.lockScreenMusicMergedAirPlayOutput),
            .init(.lockScreenPanelShowsBorder),
            .init(.alwaysShowLockScreenVolume),
        ])) {
            IslandIconRow(
                tile: IslandTile("play.rectangle.on.rectangle", tint: .pink, size: 26, radius: 7),
                title: "显示锁屏媒体面板",
                subtitle: "锁屏时在系统时钟上方显示的播放控件、封面和音量"
            ) {
                IslandToggle(isOn: $enabled, label: "显示锁屏媒体面板")
            }
            IslandToggleRow(title: "显示媒体应用图标", isOn: $showsAppIcon, enabled: enabled)
            if isAppleMusicActive {
                IslandToggleRow(title: "显示合并的隔空播放和输出设备", isOn: $mergedAirPlay, enabled: enabled)
            }
            IslandToggleRow(title: "显示面板边框", isOn: $showsBorder, enabled: enabled)
            IslandToggleRow(title: "始终显示音量控件", isOn: $alwaysShowsVolume, enabled: enabled && showsOutputControl)
            LockScreenNote(text: showsOutputControl
                ? "在锁屏的播放控件下方保留一个音量滑块，而不必将它藏在输出按钮后面。Mac 锁定时刘海无法绘制，此时音量键会直接控制这个滑块。"
                : "要先在「音乐与歌词设置」里打开『显示「更改媒体输出」控制』，锁屏面板的音量滑块用的就是它。")
        }
        // 灵动岛的媒体控制关着时这一整段管不了锁屏面板，整段变灰（和上游一致）
        .disabled(!standardControls)
        .opacity(standardControls ? 1 : 0.5)
    }
}

// MARK: - 播放器与封面

/// 媒体面板那一段的后半部分：玻璃边框 / 模糊、大封面播放器、右键全屏封面。上游和「媒体面板」是同一段，
// 行太多才拆开；整段变灰的条件也和上游那一段一样
private struct IslandLockScreenPlayerSection: View {
    @Default(.enableLockScreenMediaWidget) private var enabled
    @Default(.lockScreenGlassStyle) private var glassStyle
    @Default(.lockScreenGlassCustomizationMode) private var glassMode
    @Default(.lockScreenMusicUsesEnhancedLiquidBorder) private var enhancedBorder
    @Default(.lockScreenMusicLiquidGlassVariant) private var musicVariant
    @Default(.lockScreenPanelUsesBlur) private var panelUsesBlur
    @Default(.lockScreenMusicOpensExpanded) private var opensExpanded
    @Default(.lockScreenMusicFullscreenArtworkEnabled) private var fullscreenArtwork
    @Default(.lockScreenUseArtworkLayoutOverFullscreenCanvas) private var artworkLayoutOverCanvas
    @Default(.lockScreenKeepAlbumArtVisibleDuringFullscreenArtwork) private var keepsAlbumArt
    @Default(.showStandardMediaControls) private var standardControls

    /// 液态玻璃变体可选的范围（上游的 liquidVariantRange）
    private static var variantRange: ClosedRange<Double> {
        Double(LiquidGlassVariant.supportedRange.lowerBound)...Double(LiquidGlassVariant.supportedRange.upperBound)
    }

    /// 变体在 Defaults 里存的是整数，滑杆走的是 Double：写回时取整并夹回范围内（上游的 musicVariantBinding）
    private var musicVariantBinding: Binding<Double> {
        Binding(
            get: { Double(musicVariant.rawValue) },
            set: { newValue in
                musicVariant = LiquidGlassVariant.clamped(Int(newValue.rounded()))
            }
        )
    }

    var body: some View {
        IslandSection("播放器与封面", icon: "music.note", reset: IslandReset([
            .init(.lockScreenMusicUsesEnhancedLiquidBorder),
            .init(.lockScreenMusicLiquidGlassVariant),
            .init(.lockScreenPanelUsesBlur),
            .init(.lockScreenMusicOpensExpanded),
            .init(.lockScreenMusicFullscreenArtworkEnabled),
            .init(.lockScreenUseArtworkLayoutOverFullscreenCanvas),
            .init(.lockScreenKeepAlbumArtVisibleDuringFullscreenArtwork),
        ])) {
            if glassMode == .customLiquid {
                IslandToggleRow(title: "使用增强型液态玻璃边框", isOn: $enhancedBorder, enabled: enabled)
                IslandSliderRow(
                    title: "音乐面板变体",
                    info: "从 Apple 的 20 种液态玻璃变体里挑一个给音乐面板；苹果没有说明每一种长什么样，滑一滑看效果",
                    value: musicVariantBinding,
                    range: Self.variantRange,
                    step: 1,
                    enabled: enabled
                ) { "v\(Int($0))" }
            } else if glassStyle == .frosted {
                IslandToggleRow(title: "启用媒体面板模糊", isOn: $panelUsesBlur, enabled: enabled)
            } else {
                // 液态玻璃 + 标准：模糊没有开关可用，只留一行说明（上游也是这样）
                IslandInlineRow(title: "启用媒体面板模糊", enabled: false) {
                    Text("仅磨砂玻璃材质时可用")
                        .font(IslandTheme.Typography.row)
                        .foregroundStyle(IslandTheme.Palette.secondaryText)
                }
            }
            IslandToggleRow(
                title: "以大封面形式打开播放器",
                info: "Mac 一锁定就显示展开的播放器，壁纸保持不变；点击封面可以切换大小",
                isOn: $opensExpanded,
                enabled: enabled
            )
            IslandToggleRow(title: "右键点按显示全屏封面", isOn: $fullscreenArtwork, enabled: enabled)
            IslandToggleRow(title: "在全屏动态画布上使用专辑封面布局", isOn: $artworkLayoutOverCanvas, enabled: enabled && fullscreenArtwork)
            IslandToggleRow(title: "显示全屏封面时保留专辑封面", isOn: $keepsAlbumArt, enabled: enabled && fullscreenArtwork)
            LockScreenNote(text: "在锁屏上右键点击专辑封面可以把它设成壁纸，再右键一次或者点背景就换回原来的壁纸。如果有动态画布可用，灵动岛还可以在它上面保留同样的专辑封面和播放器布局。")
            if !standardControls {
                LockScreenNote(text: "要先启用灵动岛的媒体控制，才能管理锁屏面板。")
            }
        }
        .disabled(!standardControls)
        .opacity(standardControls ? 1 : 0.5)
    }
}

// MARK: - 计时器小组件

/// 浮在媒体面板上方的计时器小组件：表面是经典还是玻璃，玻璃的话用哪种
private struct IslandLockScreenTimerSection: View {
    @Default(.enableLockScreenTimerWidget) private var enabled
    @Default(.lockScreenTimerWidgetUsesBlur) private var glassSurface
    @Default(.lockScreenTimerGlassStyle) private var glassStyle
    @Default(.lockScreenTimerGlassCustomizationMode) private var glassMode
    @Default(.lockScreenTimerLiquidGlassVariant) private var variant

    private static var variantRange: ClosedRange<Double> {
        Double(LiquidGlassVariant.supportedRange.lowerBound)...Double(LiquidGlassVariant.supportedRange.upperBound)
    }

    /// 「经典 / 玻璃」两档对应上游的一个布尔键（上游的 timerSurfaceBinding）
    private var surfaceBinding: Binding<LockScreenTimerSurfaceMode> {
        Binding(
            get: { glassSurface ? .glass : .classic },
            set: { mode in glassSurface = mode == .glass }
        )
    }

    private var variantBinding: Binding<Double> {
        Binding(
            get: { Double(variant.rawValue) },
            set: { newValue in
                variant = LiquidGlassVariant.clamped(Int(newValue.rounded()))
            }
        )
    }

    var body: some View {
        IslandSection("计时器小组件", icon: "timer", reset: IslandReset([
            .init(.enableLockScreenTimerWidget),
            .init(.lockScreenTimerWidgetUsesBlur),
            .init(.lockScreenTimerGlassStyle),
            .init(.lockScreenTimerGlassCustomizationMode),
            .init(.lockScreenTimerLiquidGlassVariant),
        ])) {
            IslandIconRow(
                tile: IslandTile("timer", tint: .tomato, size: 26, radius: 7),
                title: "显示锁屏计时器",
                subtitle: "浮在媒体面板上方的计时器，表面可以单独选经典或玻璃，和上面的全局材质各管各的"
            ) {
                IslandToggle(isOn: $enabled, label: "显示锁屏计时器")
            }
            IslandSegmentRow(
                title: "计时器表面",
                selection: surfaceBinding,
                options: LockScreenTimerSurfaceMode.allCases,
                titles: \.localizedName,
                enabled: enabled
            )
            if glassSurface {
                IslandPopupRow(
                    title: "计时器玻璃材质",
                    selection: $glassStyle,
                    options: LockScreenGlassStyle.allCases,
                    titles: \.localizedName,
                    enabled: enabled
                )
                if glassStyle == .liquid {
                    IslandSegmentRow(
                        title: "计时器液态模式",
                        selection: $glassMode,
                        options: LockScreenGlassCustomizationMode.allCases,
                        titles: \.localizedName,
                        enabled: enabled
                    )
                    if glassMode == .customLiquid {
                        IslandSliderRow(
                            title: "计时器小组件变体",
                            value: variantBinding,
                            range: Self.variantRange,
                            step: 1,
                            enabled: enabled
                        ) { "v\(Int($0))" }
                    }
                } else {
                    LockScreenNote(text: "启用玻璃模式时使用磨砂模糊效果。")
                }
            } else {
                LockScreenNote(text: "经典模式保持原始半透明黑色背景。", dimmed: !enabled)
            }
        }
    }
}

// MARK: - 天气小组件

/// 锁屏上的天气胶囊：开不开、明暗外观、内嵌还是圆形、屏保时藏不藏。
/// 主页的天气卡片也用这一套设置，所以锁屏天气和主页天气卡片只要有一个开着，下面几行就在
private struct IslandLockScreenWeatherSection: View {
    @Default(.enableLockScreenWeatherWidget) private var enabled
    @Default(.lockScreenWidgetAppearance) private var appearance
    @Default(.lockScreenWeatherWidgetStyle) private var style
    @Default(.lockScreenHideWidgetsDuringScreenSaver) private var hidesDuringScreenSaver
    @ObservedObject private var widgets = IslandWidgetRegistry.shared

    private var showsSettings: Bool {
        enabled || IslandWidgets.weather.isEnabled(in: widgets)
    }

    /// 没授权定位、也没填城市：Open-Meteo 没有位置就取不到天气（和主页天气卡片的判断一致）。
    /// macOS 上授权了就是「总是允许」那一档
    private var missingLocation: Bool {
        CLLocationManager().authorizationStatus != .authorizedAlways && LockScreenWeatherManager.customLocation == nil
    }

    var body: some View {
        IslandSection("天气小组件", icon: "cloud.sun.fill", reset: IslandReset([
            .init(.enableLockScreenWeatherWidget),
            .init(.lockScreenWidgetAppearance),
            .init(.lockScreenWeatherWidgetStyle),
            .init(.lockScreenHideWidgetsDuringScreenSaver),
        ])) {
            if showsSettings, missingLocation {
                lockScreenPermissionRow("定位", pane: "Privacy_LocationServices", info: "天气靠定位知道你在哪；也可以在下面的「天气数据」里填一个城市")
            }
            IslandIconRow(
                tile: IslandTile("cloud.sun.fill", tint: .sky, size: 26, radius: 7),
                title: "显示锁屏天气",
                subtitle: "天气胶囊：布局、数据源、单位，再加上电量和空气质量"
            ) {
                IslandToggle(isOn: $enabled, label: "显示锁屏天气")
            }
            if showsSettings {
                IslandSegmentRow(
                    title: "小组件外观",
                    info: "整个状态小组件都按这个外观画；壁纸比较亮时选浅色才看得清",
                    selection: $appearance,
                    options: LockScreenWidgetAppearance.allCases,
                    titles: \.localizedName
                )
                IslandSegmentRow(title: "布局", selection: $style, options: LockScreenWeatherWidgetStyle.allCases, titles: \.localizedName)
                IslandToggleRow(title: "屏幕保护期间隐藏小组件", isOn: $hidesDuringScreenSaver)
            }
        }
    }
}

// MARK: - 天气数据

/// 天气小组件的数据那一半：数据源、位置、单位、空气质量。上游和「天气小组件」是同一段，行太多才拆开；
/// 出不出来的条件也一样（锁屏天气或主页天气卡片开着）
private struct IslandLockScreenWeatherDataSection: View {
    @Default(.enableLockScreenWeatherWidget) private var enabled
    @Default(.lockScreenWeatherWidgetStyle) private var style
    @Default(.lockScreenWeatherProviderSource) private var provider
    @Default(.lockScreenWeatherUsesCustomLocation) private var usesCustomLocation
    @Default(.lockScreenWeatherTemperatureUnit) private var unit
    @Default(.lockScreenWeatherShowsLocation) private var showsLocation
    @Default(.lockScreenWeatherShowsSunrise) private var showsSunrise
    @Default(.lockScreenWeatherShowsAQI) private var showsAQI
    @Default(.lockScreenWeatherAQIScale) private var aqiScale
    @Default(.lockScreenWeatherUsesGaugeTint) private var coloredGauges
    @ObservedObject private var widgets = IslandWidgetRegistry.shared

    private var showsSettings: Bool {
        enabled || IslandWidgets.weather.isEnabled(in: widgets)
    }

    var body: some View {
        if showsSettings {
            IslandSection("天气数据", icon: "thermometer.medium", reset: IslandReset([
                .init(.lockScreenWeatherProviderSource),
                .init(.lockScreenWeatherUsesCustomLocation),
                // 城市那三项是填城市时上游一起写进去的，重置时一并清掉
                .init(.lockScreenWeatherCustomLocationName),
                .init(.lockScreenWeatherCustomLatitude),
                .init(.lockScreenWeatherCustomLongitude),
                .init(.lockScreenWeatherTemperatureUnit),
                .init(.lockScreenWeatherShowsLocation),
                .init(.lockScreenWeatherShowsSunrise),
                .init(.lockScreenWeatherShowsAQI),
                .init(.lockScreenWeatherAQIScale),
                .init(.lockScreenWeatherUsesGaugeTint),
            ])) {
                IslandSegmentRow(title: "天气数据源", selection: $provider, options: LockScreenWeatherProviderSource.allCases, titles: \.displayName)
                IslandToggleRow(
                    title: "使用自定义位置",
                    info: "天气将显示填写的城市，而不再使用定位服务",
                    isOn: $usesCustomLocation
                )
                if usesCustomLocation {
                    IslandStackedRow(title: "城市", info: "输入城市名后点「设置」，会联网查这个城市并记住它") {
                        LockScreenWeatherCustomLocationField()
                    }
                }
                IslandSegmentRow(title: "温度单位", selection: $unit, options: LockScreenWeatherTemperatureUnit.allCases, titles: \.localizedName)
                IslandToggleRow(title: "显示位置标签", isOn: $showsLocation, enabled: style != .circular)
                IslandToggleRow(title: "显示日出时间", isOn: $showsSunrise, enabled: style == .inline)
                IslandToggleRow(title: "显示空气质量小组件", isOn: $showsAQI, enabled: provider.supportsAirQuality)
                if showsAQI, provider.supportsAirQuality {
                    IslandSegmentRow(title: "空气质量量表", selection: $aqiScale, options: LockScreenWeatherAirQualityScale.allCases, titles: \.displayName)
                }
                if !provider.supportsAirQuality {
                    LockScreenNote(text: "空气质量需要 Open Meteo 数据源。")
                }
                IslandToggleRow(title: "使用彩色仪表", isOn: $coloredGauges)
            }
        }
    }
}

// MARK: - 提醒小组件

/// 锁屏上的提醒标签：颜色、左右对齐、上下位置。要读提醒事项
private struct IslandLockScreenReminderSection: View {
    @Default(.enableLockScreenReminderWidget) private var enabled
    @Default(.lockScreenReminderChipStyle) private var chipStyle
    @Default(.lockScreenReminderWidgetHorizontalAlignment) private var alignment
    @Default(.lockScreenReminderWidgetVerticalOffset) private var verticalOffset
    @ObservedObject private var calendarManager = CalendarManager.shared

    /// 对齐方式在 Defaults 里存的是上游的原始值；万一存了个不认识的值也把它列进去，免得选了回不去
    private var alignmentOptions: [String] {
        let options = ["leading", "center", "trailing"]
        return options.contains(alignment) ? options : options + [alignment]
    }

    private static func alignmentTitle(_ raw: String) -> String {
        switch raw {
        case "leading": return "左"
        case "center": return "居中"
        case "trailing": return "右"
        default: return raw
        }
    }

    private var requestAccess: (() -> Void)? {
        CalendarAccess.canRequest(calendarManager.reminderAuthorizationStatus)
            ? { Task { await calendarManager.checkReminderAuthorization() } }
            : nil
    }

    var body: some View {
        IslandSection("提醒小组件", icon: "checklist", reset: IslandReset([
            .init(.enableLockScreenReminderWidget),
            .init(.lockScreenReminderChipStyle),
            .init(.lockScreenReminderWidgetHorizontalAlignment),
            .init(.lockScreenReminderWidgetVerticalOffset),
        ])) {
            if !calendarManager.hasReminderAccess {
                lockScreenPermissionRow("提醒事项", pane: "Privacy_Reminders", info: "提醒标签显示的是「提醒事项」里到期的条目", request: requestAccess)
            }
            IslandIconRow(
                tile: IslandTile("checklist", tint: .lavender, size: 26, radius: 7),
                title: "显示锁屏提醒",
                subtitle: "锁屏上的提醒标签，可以调颜色和位置"
            ) {
                IslandToggle(isOn: $enabled, label: "显示锁屏提醒")
            }
            IslandSegmentRow(title: "标签颜色", selection: $chipStyle, options: LockScreenReminderChipStyle.allCases, titles: \.localizedName, enabled: enabled)
            IslandSegmentRow(title: "对齐", selection: $alignment, options: alignmentOptions, titles: Self.alignmentTitle, enabled: enabled)
            IslandSliderRow(
                title: "垂直偏移",
                info: "往上拖是抬高提醒标签，往下拖是压低",
                value: $verticalOffset,
                range: -160...160,
                step: 2,
                enabled: enabled
            ) { "\(Int($0)) px" }
        }
    }
}

// MARK: - 电池小组件

/// 锁屏上的电池胶囊（只有带电池的机器才出这一段）
private struct IslandLockScreenBatterySection: View {
    @Default(.lockScreenBatteryShowsBatteryGauge) private var enabled
    @Default(.lockScreenBatteryUsesLaptopSymbol) private var laptopSymbol
    @Default(.lockScreenBatteryShowsCharging) private var showsCharging
    @Default(.lockScreenBatteryShowsChargingPercentage) private var chargingPercentage
    @Default(.lockScreenBatteryShowsBluetooth) private var bluetoothBattery

    var body: some View {
        IslandSection("电池小组件", icon: "battery.100percent", reset: IslandReset([
            .init(.lockScreenBatteryShowsBatteryGauge),
            .init(.lockScreenBatteryUsesLaptopSymbol),
            .init(.lockScreenBatteryShowsCharging),
            .init(.lockScreenBatteryShowsChargingPercentage),
            .init(.lockScreenBatteryShowsBluetooth),
        ])) {
            IslandIconRow(
                tile: IslandTile("battery.100percent", tint: .green, size: 26, radius: 7),
                title: "显示电池指示器",
                subtitle: "电池胶囊：电量、充电状态和蓝牙设备的电量"
            ) {
                IslandToggle(isOn: $enabled, label: "显示电池指示器")
            }
            if enabled {
                IslandToggleRow(title: "使用电池时显示 MacBook 图标", isOn: $laptopSymbol)
                IslandToggleRow(title: "显示充电状态", isOn: $showsCharging)
                if showsCharging {
                    IslandToggleRow(title: "显示充电百分比", isOn: $chargingPercentage)
                }
                IslandToggleRow(title: "显示蓝牙电池", isOn: $bluetoothBattery)
            }
        }
    }
}

// MARK: - 专注小组件

/// 开着专注模式时，在天气胶囊上方显示当前专注状态
private struct IslandLockScreenFocusSection: View {
    @Default(.enableLockScreenFocusWidget) private var enabled

    var body: some View {
        IslandSection("专注小组件", icon: "moon.fill", reset: IslandReset([.init(.enableLockScreenFocusWidget)])) {
            IslandIconRow(
                tile: IslandTile("moon.fill", tint: .indigo, size: 26, radius: 7),
                title: "显示专注小组件",
                subtitle: "开着专注模式时，在天气胶囊上方显示当前专注状态"
            ) {
                IslandToggle(isOn: $enabled, label: "显示专注小组件")
            }
        }
    }
}

// MARK: - 日历小组件

/// 在天气胶囊上方或下方显示下一个日程：看多久以内的、哪些日历、怎么显示。要读日历
private struct IslandLockScreenCalendarSection: View {
    @Default(.lockScreenShowCalendarEvent) private var enabled
    @Default(.lockScreenCalendarEventLookaheadWindow) private var lookahead
    @Default(.lockScreenCalendarSelectionMode) private var selectionMode
    @Default(.lockScreenSelectedCalendarIDs) private var selectedIDs
    @Default(.lockScreenShowCalendarEventAfterStartEnabled) private var afterStartEnabled
    @Default(.lockScreenShowCalendarCountdown) private var countdown
    @Default(.lockScreenShowCalendarEventEntireDuration) private var entireDuration
    @Default(.lockScreenShowCalendarEventAfterStartWindow) private var afterStartWindow
    @Default(.lockScreenShowCalendarTimeRemaining) private var timeRemaining
    @Default(.lockScreenShowCalendarStartTimeAfterBegins) private var startTimeAfterBegins
    @ObservedObject private var calendarManager = CalendarManager.shared

    /// 「显示接下来的事件」的几档（上游 CalendarLookaheadOption 的原始值）
    private static let lookaheadWindows = ["15m", "30m", "1h", "3h", "6h", "12h", "rest_of_day", "all_time"]
    /// 「事件开始后显示」的几档
    private static let afterStartWindows = ["1m", "5m", "10m", "15m", "30m", "45m", "1h", "2h"]

    /// 存的值不在固定几档里时也把它列进去，不然设过的值回不去
    private static func withCurrent(_ options: [String], _ current: String) -> [String] {
        options.contains(current) ? options : options + [current]
    }

    private static func lookaheadTitle(_ raw: String) -> String {
        switch raw {
        case "15m": return "15 分钟"
        case "30m": return "30 分钟"
        case "1h": return "1 小时"
        case "3h": return "3 小时"
        case "6h": return "6 小时"
        case "12h": return "12 小时"
        case "rest_of_day": return "今天余下时间"
        case "all_time": return "全部时间"
        default: return raw
        }
    }

    private static func afterStartTitle(_ raw: String) -> String {
        switch raw {
        case "1m": return "1 分钟"
        case "5m": return "5 分钟"
        case "10m": return "10 分钟"
        case "15m": return "15 分钟"
        case "30m": return "30 分钟"
        case "45m": return "45 分钟"
        case "1h": return "1 小时"
        case "2h": return "2 小时"
        default: return raw
        }
    }

    /// 「显示所有日历的事件」：关掉它时改成「只看选中的」，并把现在所有日历都先选上（上游的逻辑）
    private var showsAllCalendars: Binding<Bool> {
        Binding(
            get: { selectionMode == "all" },
            set: { useAll in
                if useAll {
                    selectionMode = "all"
                } else {
                    selectionMode = "selected"
                    selectedIDs = Set(calendarManager.eventCalendars.map(\.id))
                }
            }
        )
    }

    private var requestAccess: (() -> Void)? {
        CalendarAccess.canRequest(calendarManager.calendarAuthorizationStatus)
            ? { Task { await calendarManager.checkCalendarAuthorization() } }
            : nil
    }

    var body: some View {
        IslandSection("日历小组件", icon: "calendar", reset: IslandReset([
            .init(.lockScreenShowCalendarEvent),
            .init(.lockScreenCalendarEventLookaheadWindow),
            .init(.lockScreenCalendarSelectionMode),
            .init(.lockScreenSelectedCalendarIDs),
            .init(.lockScreenShowCalendarEventAfterStartEnabled),
            .init(.lockScreenShowCalendarCountdown),
            .init(.lockScreenShowCalendarEventEntireDuration),
            .init(.lockScreenShowCalendarEventAfterStartWindow),
            .init(.lockScreenShowCalendarTimeRemaining),
            .init(.lockScreenShowCalendarStartTimeAfterBegins),
        ])) {
            if !calendarManager.hasCalendarAccess {
                lockScreenPermissionRow("日历", pane: "Privacy_Calendars", info: "下一个日程来自「日历」", request: requestAccess)
            }
            IslandIconRow(
                tile: IslandTile("calendar", tint: .amber, size: 26, radius: 7),
                title: "显示下一个日历事件",
                subtitle: "在天气胶囊上方或下方显示下一个日程；这里选哪些日历，和灵动岛里日历的筛选各管各的"
            ) {
                IslandToggle(isOn: $enabled, label: "显示下一个日历事件")
            }
            IslandPopupRow(title: "显示接下来的事件", selection: $lookahead, options: Self.withCurrent(Self.lookaheadWindows, lookahead), titles: Self.lookaheadTitle, enabled: enabled)
            IslandToggleRow(title: "显示所有日历的事件", isOn: showsAllCalendars, enabled: enabled)
            if selectionMode != "all" {
                IslandInlineRow(title: "只显示选中的日历", info: "关掉上面的「显示所有日历的事件」后，只有这里打开的日历才上锁屏") {
                    IslandPillButton(title: "取消全选", style: .gray) {
                        selectedIDs = []
                    }
                }
                ForEach(calendarManager.eventCalendars) { calendar in
                    calendarRow(calendar)
                }
            }
            IslandToggleRow(title: "显示倒计时", isOn: $countdown, enabled: enabled)
            IslandToggleRow(title: "在整个持续时间内显示事件", isOn: $entireDuration, enabled: enabled)
                // 上游的连带动作：整个期间都显示时，「隐藏当前事件」自动关掉
                .onChange(of: entireDuration) { _, newValue in
                    if newValue {
                        afterStartEnabled = false
                    }
                }
            IslandToggleRow(
                title: "隐藏当前事件并显示下一个即将到来的事件",
                info: "要先关掉「在整个持续时间内显示事件」才能用",
                isOn: $afterStartEnabled,
                enabled: enabled && !entireDuration
            )
            IslandPopupRow(
                title: "事件开始后显示",
                info: "事件开始后还继续显示多久",
                selection: $afterStartWindow,
                options: Self.withCurrent(Self.afterStartWindows, afterStartWindow),
                titles: Self.afterStartTitle,
                enabled: enabled && !entireDuration && afterStartEnabled
            )
            IslandToggleRow(title: "显示剩余时间", isOn: $timeRemaining, enabled: enabled)
            IslandToggleRow(title: "事件开始后显示开始时间", isOn: $startTimeAfterBegins, enabled: enabled)
        }
    }

    /// 一个日历一行：左边是日历自己的颜色圆点，右边是开关
    private func calendarRow(_ calendar: CalendarModel) -> some View {
        HStack(spacing: 12) {
            Circle()
                .fill(Color(calendar.color))
                .frame(width: 8, height: 8)
            IslandRowLabel(title: calendar.title)
            Spacer(minLength: 12)
            IslandToggle(isOn: Binding(
                get: { selectedIDs.contains(calendar.id) },
                set: { isOn in
                    if isOn {
                        selectedIDs.insert(calendar.id)
                    } else {
                        selectedIDs.remove(calendar.id)
                    }
                }
            ), label: calendar.title)
        }
        .frame(height: IslandTheme.Metric.rowPadding * 2 + IslandTheme.Metric.labelHeight)
        .opacity(enabled ? 1 : 0.55)
        .disabled(!enabled)
        .islandRowAnchor()
    }
}

// MARK: - 位置与宽度

/// 拖预览调天气 / 计时器 / 媒体面板的上下位置，滑杆调媒体面板和计时器的宽度。
/// 改了值要让对应的窗口跟着挪，上游是每次写键之后调一次 manager，这里照做
private struct IslandLockScreenPositioningSection: View {
    @Default(.lockScreenWeatherVerticalOffset) private var weatherOffset
    @Default(.lockScreenMusicVerticalOffset) private var musicOffset
    @Default(.lockScreenTimerVerticalOffset) private var timerOffset
    @Default(.lockScreenMusicPanelWidth) private var musicWidth
    @Default(.lockScreenTimerWidgetWidth) private var timerWidth

    private static let offsetRange: ClosedRange<Double> = -160...160
    // 上限高于默认值，面板仍可继续加宽（默认宽度已随上游调到 390）
    private static let musicWidthRange: ClosedRange<Double> = 320...460
    private static let timerWidthRange: ClosedRange<Double> = 320...LockScreenTimerWidget.defaultWidth

    // 上游的写法：上下位置那三个每次写都通知窗口（哪怕值没变），宽度两个只在变了时通知
    private var weatherOffsetBinding: Binding<Double> {
        clampedBinding($weatherOffset, to: Self.offsetRange, alwaysPropagates: true) { Self.refreshWeatherPanel(animated: false) }
    }

    private var timerOffsetBinding: Binding<Double> {
        clampedBinding($timerOffset, to: Self.offsetRange, alwaysPropagates: true) { Self.refreshTimerWidget(animated: false) }
    }

    private var musicOffsetBinding: Binding<Double> {
        clampedBinding($musicOffset, to: Self.offsetRange, alwaysPropagates: true) { Self.applyMusicPanel(animated: false) }
    }

    private var musicWidthBinding: Binding<Double> {
        clampedBinding($musicWidth, to: Self.musicWidthRange, alwaysPropagates: false) { Self.applyMusicPanel(animated: false) }
    }

    private var timerWidthBinding: Binding<Double> {
        clampedBinding($timerWidth, to: Self.timerWidthRange, alwaysPropagates: false) { Self.refreshTimerWidgetPanel(animated: false) }
    }

    var body: some View {
        IslandSection("位置与宽度", icon: "arrow.up.and.down", reset: IslandReset([
            .init(.lockScreenWeatherVerticalOffset, afterReset: { Self.refreshWeatherPanel(animated: true) }),
            .init(.lockScreenMusicVerticalOffset, afterReset: { Self.applyMusicPanel(animated: true) }),
            .init(.lockScreenTimerVerticalOffset, afterReset: { Self.refreshTimerWidget(animated: true) }),
            .init(.lockScreenMusicPanelWidth, afterReset: { Self.applyMusicPanel(animated: true) }),
            .init(.lockScreenTimerWidgetWidth, afterReset: { Self.refreshTimerWidgetPanel(animated: true) }),
        ])) {
            // 上游的位置预览：三块卡片能上下拖
            LockScreenPositioningPreview(
                weatherOffset: weatherOffsetBinding,
                timerOffset: timerOffsetBinding,
                musicOffset: musicOffsetBinding,
                musicWidth: musicWidthBinding,
                timerWidth: timerWidthBinding
            )
            .frame(height: 260)
            .padding(.vertical, 8)

            IslandInlineRow(title: "天气上下位置", info: "在上面的预览里上下拖对应的卡片；正数抬高，负数压低") {
                LockScreenValueText(text: Self.formattedPoints(weatherOffset))
            }
            IslandInlineRow(title: "计时器上下位置", info: "在上面的预览里上下拖对应的卡片；正数抬高，负数压低") {
                LockScreenValueText(text: Self.formattedPoints(timerOffset))
            }
            IslandInlineRow(title: "音乐面板上下位置", info: "在上面的预览里上下拖对应的卡片；正数抬高，负数压低") {
                LockScreenValueText(text: Self.formattedPoints(musicOffset))
            }
            IslandSliderRow(
                title: "媒体面板宽度",
                info: "缩小锁屏媒体面板，展开视图仍是全宽",
                value: musicWidthBinding,
                range: Self.musicWidthRange
            ) { Self.formattedWidth($0) }
            IslandSliderRow(
                title: "计时器小组件宽度",
                info: "调整锁屏计时器小组件的宽度，不影响按钮大小",
                value: timerWidthBinding,
                range: Self.timerWidthRange
            ) { Self.formattedWidth($0) }
        }
    }

    /// 上游 Binding 的 setter：先把值夹回范围内再写键，然后让窗口跟着挪
    private func clampedBinding(
        _ base: Binding<Double>,
        to range: ClosedRange<Double>,
        alwaysPropagates: Bool,
        propagate: @escaping () -> Void
    ) -> Binding<Double> {
        Binding<Double>(
            get: { base.wrappedValue },
            set: { newValue in
                let clampedValue = min(max(newValue, range.lowerBound), range.upperBound)
                if base.wrappedValue != clampedValue {
                    base.wrappedValue = clampedValue
                    if !alwaysPropagates {
                        propagate()
                    }
                }
                if alwaysPropagates {
                    propagate()
                }
            }
        )
    }

    private static func refreshWeatherPanel(animated: Bool) {
        Task { @MainActor in
            LockScreenWeatherPanelManager.shared.refreshPositionForOffsets(animated: animated)
        }
    }

    private static func refreshTimerWidget(animated: Bool) {
        Task { @MainActor in
            LockScreenTimerWidgetManager.shared.refreshPositionForOffsets(animated: animated)
        }
    }

    private static func applyMusicPanel(animated: Bool) {
        Task { @MainActor in
            LockScreenPanelManager.shared.applyOffsetAdjustment(animated: animated)
        }
    }

    private static func refreshTimerWidgetPanel(animated: Bool) {
        Task { @MainActor in
            LockScreenTimerWidgetPanelManager.shared.refreshPosition(animated: animated)
        }
    }

    /// 带正负号的点数（上游的 formattedPoints）
    private static func formattedPoints(_ value: Double) -> String {
        String(format: "%+.0f pt", value)
    }

    private static func formattedWidth(_ value: Double) -> String {
        String(format: "%.0f pt", value)
    }
}

// MARK: - 搜索

extension IslandLockScreenSections {
    /// 搜索用：每一行的标题（必须和行的 title 一字不差）和中文关键词
    static let searchEntries: [(title: String, keywords: [String])] = [
        // 实时活动与反馈
        (title: "启用锁屏实时活动", keywords: ["锁屏", "实时活动", "锁定", "live activity"]),
        (title: "实时活动图标", keywords: ["锁屏", "图标", "锁定", "指纹", "fingerprint"]),
        (title: "播放锁屏/解锁提示音", keywords: ["锁屏", "解锁", "提示音", "声音"]),
        // Siri 检测
        (title: "Siri 检测速度", keywords: ["siri", "检测", "性能", "省电", "耗电"]),
        // 预览
        (title: "预览锁屏小组件", keywords: ["锁屏", "预览", "小组件"]),
        // 玻璃材质
        (title: "材质", keywords: ["锁屏", "材质", "玻璃", "液态玻璃", "磨砂", "liquid glass"]),
        (title: "玻璃模式", keywords: ["锁屏", "玻璃", "液态玻璃", "自定义"]),
        // 媒体面板
        (title: "显示锁屏媒体面板", keywords: ["锁屏", "媒体", "播放", "音乐", "面板"]),
        (title: "显示媒体应用图标", keywords: ["锁屏", "媒体", "应用图标"]),
        (title: "显示合并的隔空播放和输出设备", keywords: ["锁屏", "隔空播放", "airplay", "输出设备"]),
        (title: "显示面板边框", keywords: ["锁屏", "面板", "边框"]),
        (title: "始终显示音量控件", keywords: ["锁屏", "音量", "滑块"]),
        // 播放器与封面
        (title: "使用增强型液态玻璃边框", keywords: ["锁屏", "玻璃", "边框", "液态玻璃"]),
        (title: "音乐面板变体", keywords: ["锁屏", "玻璃", "变体", "液态玻璃", "音乐"]),
        (title: "启用媒体面板模糊", keywords: ["锁屏", "模糊", "磨砂", "媒体"]),
        (title: "以大封面形式打开播放器", keywords: ["锁屏", "封面", "播放器"]),
        (title: "右键点按显示全屏封面", keywords: ["锁屏", "封面", "全屏", "壁纸"]),
        (title: "在全屏动态画布上使用专辑封面布局", keywords: ["锁屏", "封面", "全屏", "画布"]),
        (title: "显示全屏封面时保留专辑封面", keywords: ["锁屏", "封面", "全屏"]),
        // 计时器小组件
        (title: "显示锁屏计时器", keywords: ["锁屏", "计时器", "计时"]),
        (title: "计时器表面", keywords: ["锁屏", "计时器", "经典", "玻璃"]),
        (title: "计时器玻璃材质", keywords: ["锁屏", "计时器", "材质", "玻璃"]),
        (title: "计时器液态模式", keywords: ["锁屏", "计时器", "液态玻璃"]),
        (title: "计时器小组件变体", keywords: ["锁屏", "计时器", "变体", "液态玻璃"]),
        // 天气小组件 / 天气数据
        (title: "需要「定位」权限", keywords: ["定位", "权限", "天气", "位置"]),
        (title: "显示锁屏天气", keywords: ["锁屏", "天气"]),
        (title: "小组件外观", keywords: ["锁屏", "天气", "外观", "深色", "浅色"]),
        (title: "布局", keywords: ["锁屏", "天气", "布局", "内嵌", "圆形"]),
        (title: "屏幕保护期间隐藏小组件", keywords: ["锁屏", "屏保", "屏幕保护", "小组件"]),
        (title: "天气数据源", keywords: ["天气", "数据源", "open meteo", "wttr"]),
        (title: "使用自定义位置", keywords: ["天气", "位置", "城市", "定位"]),
        (title: "城市", keywords: ["天气", "城市", "位置"]),
        (title: "温度单位", keywords: ["天气", "温度", "单位", "摄氏", "华氏"]),
        (title: "显示位置标签", keywords: ["天气", "位置", "标签"]),
        (title: "显示日出时间", keywords: ["天气", "日出", "日落"]),
        (title: "显示空气质量小组件", keywords: ["天气", "空气质量", "aqi"]),
        (title: "空气质量量表", keywords: ["天气", "空气质量", "aqi"]),
        (title: "使用彩色仪表", keywords: ["天气", "仪表", "颜色", "电量"]),
        // 提醒小组件
        (title: "需要「提醒事项」权限", keywords: ["提醒事项", "权限"]),
        (title: "显示锁屏提醒", keywords: ["锁屏", "提醒", "提醒事项"]),
        (title: "标签颜色", keywords: ["锁屏", "提醒", "颜色"]),
        (title: "对齐", keywords: ["锁屏", "提醒", "对齐", "左", "右"]),
        (title: "垂直偏移", keywords: ["锁屏", "提醒", "位置", "偏移"]),
        // 电池小组件
        (title: "显示电池指示器", keywords: ["锁屏", "电池", "电量"]),
        (title: "使用电池时显示 MacBook 图标", keywords: ["锁屏", "电池", "图标"]),
        (title: "显示充电状态", keywords: ["锁屏", "电池", "充电"]),
        (title: "显示充电百分比", keywords: ["锁屏", "电池", "充电", "百分比"]),
        (title: "显示蓝牙电池", keywords: ["锁屏", "电池", "蓝牙"]),
        // 专注小组件
        (title: "显示专注小组件", keywords: ["锁屏", "专注", "专注模式"]),
        // 日历小组件
        (title: "需要「日历」权限", keywords: ["日历", "权限"]),
        (title: "显示下一个日历事件", keywords: ["锁屏", "日历", "日程", "事件"]),
        (title: "显示接下来的事件", keywords: ["锁屏", "日历", "日程"]),
        (title: "显示所有日历的事件", keywords: ["锁屏", "日历", "日程"]),
        (title: "只显示选中的日历", keywords: ["锁屏", "日历", "日程"]),
        (title: "显示倒计时", keywords: ["锁屏", "日历", "倒计时"]),
        (title: "在整个持续时间内显示事件", keywords: ["锁屏", "日历", "日程", "事件"]),
        (title: "隐藏当前事件并显示下一个即将到来的事件", keywords: ["锁屏", "日历", "日程", "事件"]),
        (title: "事件开始后显示", keywords: ["锁屏", "日历", "日程", "事件"]),
        (title: "显示剩余时间", keywords: ["锁屏", "日历", "剩余时间"]),
        (title: "事件开始后显示开始时间", keywords: ["锁屏", "日历", "开始时间"]),
        // 位置与宽度
        (title: "天气上下位置", keywords: ["锁屏", "天气", "位置", "偏移"]),
        (title: "计时器上下位置", keywords: ["锁屏", "计时器", "位置", "偏移"]),
        (title: "音乐面板上下位置", keywords: ["锁屏", "媒体", "位置", "偏移"]),
        (title: "媒体面板宽度", keywords: ["锁屏", "媒体", "宽度"]),
        (title: "计时器小组件宽度", keywords: ["锁屏", "计时器", "宽度"]),
    ]
}
