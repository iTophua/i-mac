import Defaults
import SwiftUI

// MARK: - 页面

/// 「HUD 与屏幕提示」整页（上游 HUDAndOSDSettingsView）：按音量、亮度、键盘背光键时弹出来的提示长什么样、在哪。
/// 顶上四张卡片选一种样式——四个开关互斥，点卡片就换；下面只列选中那一种的段落，和上游按页签切着显示一样
struct IslandHUDSections: View {
    /// 选中的样式；刚进页面时照上游的次序找第一个开着的
    @State private var style: IslandHUDStyle = IslandHUDStyle.initialStyle()
    @ObservedObject private var highlight = IslandHighlight.shared

    var body: some View {
        VStack(alignment: .leading, spacing: 25) {
            IslandHUDStyleSection(style: $style)
            switch style {
            case .hud: IslandHUDSystemSections()
            case .osd: IslandHUDOSDSections()
            case .vertical: IslandHUDVerticalSections()
            case .circular: IslandHUDCircularSections()
            }
        }
        .onChange(of: highlight.request) { _, request in
            // 搜索到的是别的样式里的行（下面只列着选中那一种样式的段落）：先把样式切过去，高亮才找得到那一行
            guard let request, request.owner == IslandDetailPage.hudDetails.owner,
                  let target = Self.style(forSearchTitle: request.title), target != style else { return }
            style = target
            IslandHUDStyle.apply(target)
        }
        .onAppear {
            // 上游：26 以前没有液态玻璃，存成了液态玻璃的垂直条材质退回磨砂
            if #unavailable(macOS 26.0), Defaults[.verticalHUDMaterial] == .liquid {
                Defaults[.verticalHUDMaterial] = .frosted
                Defaults[.verticalHUDLiquidGlassCustomizationMode] = .standard
            }
        }
    }
}

// MARK: - 提示样式

/// 系统提示的四种样式（上游 HUDAndOSDSettingsView 的页签）。四个开关互斥，开着哪个就显示哪个的段落
enum IslandHUDStyle {
    case hud
    case osd
    case vertical
    case circular

    var title: String {
        switch self {
        case .hud: "灵动岛"
        case .osd: "自定义 OSD"
        case .vertical: "垂直条"
        case .circular: "圆形"
        }
    }

    /// 刚进页面时显示哪一种：照上游的次序找第一个开着的，都没开算内置 HUD
    static func initialStyle() -> IslandHUDStyle {
        if Defaults[.enableSystemHUD] { return .hud }
        if Defaults[.enableCustomOSD] { return .osd }
        if Defaults[.enableVerticalHUD] { return .vertical }
        if Defaults[.enableCircularHUD] { return .circular }
        return .hud
    }

    /// 上游点卡片的动作：四个开关只留选中的这一个开着
    static func apply(_ target: IslandHUDStyle) {
        Defaults[.enableSystemHUD] = target == .hud
        Defaults[.enableCustomOSD] = target == .osd
        Defaults[.enableVerticalHUD] = target == .vertical
        Defaults[.enableCircularHUD] = target == .circular
    }
}

/// 顶上的样式卡：上游的四张 HUDSelectionCard 原样装进一行，跟着真实的音量 / 亮度 / 键盘背光变化走
private struct IslandHUDStyleSection: View {
    @Binding var style: IslandHUDStyle
    @StateObject private var previewModel = HUDPreviewViewModel()
    @Default(.enableSystemHUD) private var enableSystemHUD
    @Default(.enableCustomOSD) private var enableCustomOSD
    @Default(.enableVerticalHUD) private var enableVerticalHUD
    @Default(.enableCircularHUD) private var enableCircularHUD

    var body: some View {
        IslandSection("提示样式", icon: "dial.medium.fill", reset: IslandReset([
            // 默认是内置 HUD 开着；重置之后页面也得跟着切回它的段落
            .init(.enableSystemHUD) { style = .hud },
            .init(.enableCustomOSD) { style = .hud },
            .init(.enableVerticalHUD) { style = .hud },
            .init(.enableCircularHUD) { style = .hud },
        ])) {
            IslandStackedRow(title: "系统提示的样式", info: "按音量、亮度、键盘背光键时弹出来的那种提示；一次只开一种，点卡片就换") {
                // 卡片一张 110 宽（上游控件自带的尺寸），窗口缩到最窄时四张也刚好挤在卡片里，所以间距比上游的 16 收紧
                HStack(spacing: 8) {
                    card(.hud)
                    card(.osd)
                    card(.vertical)
                    card(.circular)
                }
                .frame(maxWidth: .infinity)
            }
        }
    }

    private func card(_ target: IslandHUDStyle) -> some View {
        HUDSelectionCard(title: target.title, isSelected: style == target, action: { select(target) }) {
            IslandHUDStylePreview(style: target, iconName: previewModel.iconName, level: previewModel.level)
        }
    }

    /// 上游点卡片的动作：记住选中的页签，四个开关只留它这一个开着
    private func select(_ target: IslandHUDStyle) {
        style = target
        IslandHUDStyle.apply(target)
    }
}

/// 四张卡里的小样（上游写在 HUDAndOSDSettingsView 里的四段预览，样子和尺寸照搬）
private struct IslandHUDStylePreview: View {
    let style: IslandHUDStyle
    let iconName: String
    let level: Float

    var body: some View {
        switch style {
        case .hud: islandPreview
        case .osd: osdPreview
        case .vertical: verticalPreview
        case .circular: circularPreview
        }
    }

    /// 内置 HUD：一条带图标的音量条
    private var islandPreview: some View {
        VStack {
            Capsule()
                .fill(Color.black)
                .frame(width: 64, height: 20)
                .shadow(color: .black.opacity(0.3), radius: 4, y: 2)
                .overlay {
                    HStack(spacing: 6) {
                        Image(systemName: iconName)
                            .font(.system(size: 9, weight: .semibold))
                            .foregroundStyle(.white)
                            .frame(width: 12)

                        GeometryReader { geo in
                            Capsule()
                                .fill(Color.white.opacity(0.2))
                                .overlay(alignment: .leading) {
                                    Capsule()
                                        .fill(Color.white)
                                        .frame(width: geo.size.width * CGFloat(level))
                                }
                                .animation(.spring(response: 0.3), value: level)
                        }
                        .frame(height: 4)
                    }
                    .padding(.horizontal, 8)
                }
        }
    }

    /// 自定义 OSD：一小块圆角玻璃，上面一个图标、下面一条进度
    private var osdPreview: some View {
        RoundedRectangle(cornerRadius: 12)
            .fill(.ultraThinMaterial)
            .overlay {
                RoundedRectangle(cornerRadius: 12)
                    .stroke(IslandTheme.Palette.hairline, lineWidth: 1)
            }
            .shadow(color: .black.opacity(0.1), radius: 3, y: 1)
            .overlay {
                VStack(spacing: 6) {
                    Image(systemName: iconName)
                        .font(.system(size: 16))
                        .foregroundStyle(.secondary)
                        .symbolRenderingMode(.hierarchical)
                        .contentTransition(.symbolEffect(.replace))

                    GeometryReader { geo in
                        Capsule()
                            .fill(Color.secondary.opacity(0.2))
                            .overlay(alignment: .leading) {
                                Capsule()
                                    .fill(Color.primary)
                                    .frame(width: geo.size.width * CGFloat(level))
                                    .animation(.spring(response: 0.3), value: level)
                            }
                    }
                    .frame(width: 36, height: 4)
                }
            }
            .frame(width: 44, height: 44)
    }

    /// 垂直条：竖着的一根，从下往上灌满，底下带图标
    private var verticalPreview: some View {
        RoundedRectangle(cornerRadius: 8)
            .fill(.ultraThinMaterial)
            .overlay {
                RoundedRectangle(cornerRadius: 8)
                    .stroke(IslandTheme.Palette.hairline, lineWidth: 1)
            }
            .shadow(color: .black.opacity(0.1), radius: 3, y: 1)
            .overlay {
                VStack {
                    GeometryReader { geo in
                        VStack {
                            Spacer()
                            RoundedRectangle(cornerRadius: 6, style: .continuous)
                                .fill(Color.primary)
                                .frame(height: max(0, geo.size.height * CGFloat(level)))
                                .animation(.spring(response: 0.3), value: level)
                        }
                    }
                    .mask(RoundedRectangle(cornerRadius: 6, style: .continuous))
                    .padding(.bottom, 2)

                    Image(systemName: iconName)
                        .font(.system(size: 9))
                        // 图标在条下面、压在玻璃底上（不是压在条上）：用主文字色，深浅色都看得清
                        .foregroundStyle(.primary)
                        .symbolRenderingMode(.hierarchical)
                        .contentTransition(.symbolEffect(.replace))
                }
                .padding(4)
            }
            .frame(width: 22, height: 54)
    }

    /// 圆形：一圈进度环，中间一个图标
    private var circularPreview: some View {
        ZStack {
            Circle()
                .stroke(Color.secondary.opacity(0.2), lineWidth: 4)
            Circle()
                .trim(from: 0, to: CGFloat(level))
                .stroke(Color.accentColor, style: StrokeStyle(lineWidth: 4, lineCap: .round))
                .rotationEffect(.degrees(-90))
                .animation(.spring(response: 0.3), value: level)
            Image(systemName: iconName)
                .font(.system(size: 16))
                .foregroundStyle(.primary)
                .symbolRenderingMode(.hierarchical)
                .contentTransition(.symbolEffect(.replace))
        }
        .frame(width: 44, height: 44)
    }
}

// MARK: - 四种样式各自的段落

/// 灵动岛（内置 HUD）：上游的 HUD + ExternalDisplayIntegrationsSection
private struct IslandHUDSystemSections: View {
    var body: some View {
        VStack(alignment: .leading, spacing: 25) {
            IslandHUDControlsSection(style: .hud)
            IslandHUDAudioFeedbackSection()
            IslandHUDProgressSection()
            IslandHUDAppearanceSection()
            IslandHUDStepSizeSection()
            IslandHUDExternalAppSection()
        }
    }
}

/// 自定义 OSD：上游的 CustomOSDSettings + ExternalDisplayIntegrationsSection
private struct IslandHUDOSDSections: View {
    @ObservedObject private var accessibilityPermission = AccessibilityPermissionStore.shared
    @Default(.enableThirdPartyDDCIntegration) private var ddcIntegration
    /// 实时预览用的数值和类型：外观那一段换了材质 / 颜色会拨它一下，预览那一段拿它画
    @State private var previewValue: CGFloat = 0.65
    @State private var previewType: SneakContentType = .volume

    var body: some View {
        VStack(alignment: .leading, spacing: 25) {
            IslandHUDControlsSection(style: .osd)
            // 上游：有辅助功能权限（或者接了外接屏应用）才显示外观和预览
            if accessibilityPermission.isAuthorized || ddcIntegration {
                IslandHUDOSDAppearanceSection(previewValue: $previewValue)
                IslandHUDOSDPreviewSection(previewValue: $previewValue, previewType: $previewType)
            }
            IslandHUDStepSizeSection()
            IslandHUDExternalAppSection()
        }
        .onAppear {
            // 上游：26 以前没有液态玻璃，存成了液态玻璃的 OSD 材质退回磨砂
            if #unavailable(macOS 26.0), Defaults[.osdMaterial] == .liquid {
                Defaults[.osdMaterial] = .frosted
                Defaults[.osdLiquidGlassCustomizationMode] = .standard
            }
        }
    }
}

/// 垂直条：上游 .vertical 页签的四个分区 + ExternalDisplayIntegrationsSection
private struct IslandHUDVerticalSections: View {
    var body: some View {
        VStack(alignment: .leading, spacing: 25) {
            IslandHUDControlsSection(style: .vertical)
            IslandHUDVerticalStyleSection()
            IslandHUDVerticalPositionSection()
            IslandHUDVerticalSizeSection()
            IslandHUDStepSizeSection()
            IslandHUDExternalAppSection()
        }
    }
}

/// 圆形：上游 .circular 页签的三个分区 + ExternalDisplayIntegrationsSection
private struct IslandHUDCircularSections: View {
    var body: some View {
        VStack(alignment: .leading, spacing: 25) {
            IslandHUDControlsSection(style: .circular)
            IslandHUDCircularStyleSection()
            IslandHUDCircularSizeSection()
            IslandHUDStepSizeSection()
            IslandHUDExternalAppSection()
        }
    }
}

// MARK: - 显示哪些提示

/// 音量 / 亮度 / 键盘背光三个开关，四种样式共用同一组键。
/// 没有辅助功能权限、也没接外接屏应用时，上游这里是一个权限提示块；按指南换成第一行放一条「需要权限」
private struct IslandHUDControlsSection: View {
    let style: IslandHUDStyle
    @ObservedObject private var accessibilityPermission = AccessibilityPermissionStore.shared
    @Default(.enableSystemHUD) private var enableSystemHUD
    @Default(.enableCustomOSD) private var enableCustomOSD
    @Default(.enableThirdPartyDDCIntegration) private var ddcIntegration
    @Default(.enableVolumeHUD) private var enableVolumeHUD
    @Default(.enableBrightnessHUD) private var enableBrightnessHUD
    @Default(.enableKeyboardBacklightHUD) private var enableKeyboardBacklightHUD

    /// 上游挂在键盘背光那一行上的说明（disabledWhileExternalAppOwnsKeys）
    private static let backlightTakenOverHint = "外部显示器应用运行期间已禁用——键盘背光键由该应用接管。"

    private var permitted: Bool {
        accessibilityPermission.isAuthorized || ddcIntegration
    }

    private var showsControls: Bool {
        guard permitted else { return false }
        // 内置 HUD 那一页上游还多两个条件：内置 HUD 开着、自定义 OSD 没开
        return style != .hud || (enableSystemHUD && !enableCustomOSD)
    }

    /// 上游这三个开关在 OSD 页签叫 OSD，别的页签叫 HUD
    private var suffix: String { style == .osd ? "OSD" : "HUD" }

    var body: some View {
        IslandSection("显示哪些提示", icon: "speaker.wave.2.fill", reset: showsControls ? IslandReset([
            .init(.enableVolumeHUD), .init(.enableBrightnessHUD), .init(.enableKeyboardBacklightHUD),
        ]) : nil) {
            if !permitted {
                IslandInlineRow(title: "需要「辅助功能」权限", info: "灵动岛要靠它拦下音量、亮度、键盘背光键，才能换掉系统自带的提示") {
                    IslandPillButton(title: "请求访问") {
                        accessibilityPermission.requestAuthorizationPrompt()
                    }
                    IslandPillButton(title: "打开系统设置") {
                        accessibilityPermission.openSystemSettings()
                    }
                }
            }
            if showsControls {
                IslandHUDExternalState { ownership in
                    IslandToggleRow(title: "音量 \(suffix)", info: "按音量、亮度、键盘背光键时要不要弹提示", isOn: $enableVolumeHUD)
                    IslandToggleRow(title: "亮度 \(suffix)", isOn: $enableBrightnessHUD)
                    IslandToggleRow(title: "键盘背光 \(suffix)", isOn: $enableKeyboardBacklightHUD, enabled: !ownership.ownsBrightness)
                        .disabledWhileExternalAppOwnsKeys(Self.backlightTakenOverHint)
                }
            }
        }
        .onAppear {
            // 上游只有内置 HUD 和自定义 OSD 这两页进来时看一眼权限
            if style == .hud || style == .osd {
                accessibilityPermission.refreshStatus()
            }
        }
        .onChange(of: accessibilityPermission.isAuthorized) { _, granted in
            // 上游：权限被收回时，内置 HUD / 自定义 OSD 顺手把自己的总开关关掉（垂直条、圆形不管）
            guard !granted else { return }
            switch style {
            case .hud: enableSystemHUD = false
            case .osd: enableCustomOSD = false
            case .vertical, .circular: break
            }
        }
    }
}

// MARK: - 灵动岛（内置 HUD）

/// 上游「Audio feedback」
private struct IslandHUDAudioFeedbackSection: View {
    @Default(.playVolumeChangeFeedback) private var playFeedback

    var body: some View {
        IslandSection("音频反馈", icon: "speaker.wave.1.fill", reset: IslandReset([.init(.playVolumeChangeFeedback)])) {
            IslandToggleRow(
                title: "调整音量时播放反馈音",
                info: "按硬件音量键时响一声自带的反馈音；要辅助功能权限灵动岛才拦得到音量键",
                isOn: $playFeedback
            )
        }
    }
}

/// 上游「Dynamic Island Progress Bars」
private struct IslandHUDProgressSection: View {
    @Default(.progressBarStyle) private var progressBarStyle
    @Default(.useColorCodedVolumeDisplay) private var colorCodedVolume
    @Default(.useColorCodedBatteryDisplay) private var colorCodedBattery
    @Default(.useSmoothColorGradient) private var smoothGradient
    @Default(.showProgressPercentages) private var showPercentages

    private var colorCodingDisabled: Bool {
        progressBarStyle == .segmented
    }

    var body: some View {
        IslandSection("灵动岛进度条", icon: "chart.bar.fill", reset: IslandReset([
            .init(.useColorCodedVolumeDisplay), .init(.useSmoothColorGradient), .init(.showProgressPercentages),
        ])) {
            IslandToggleRow(
                title: "彩色音量显示",
                info: "音量条按音量大小变色：绿、黄、红；「分段」样式的进度条调不了",
                isOn: $colorCodedVolume, enabled: !colorCodingDisabled
            )
            if colorCodingDisabled {
                IslandHUDCaption(Text("分段样式下不能按大小着色；把进度条样式换成「分级」或「渐变」就能调了"))
            }
            // 上游：分段样式下调不了；音量或电池有一个开着按大小着色，才列出这一行
            if !colorCodingDisabled && (colorCodedBattery || colorCodedVolume) {
                IslandToggleRow(
                    title: "平滑颜色过渡",
                    info: "绿（0–60%）、黄（60–85%）、红（85–100%）整条渐变过去；关了是到点直接换色",
                    isOn: $smoothGradient
                )
            }
            IslandToggleRow(title: "进度条旁显示百分比", isOn: $showPercentages)
        }
    }
}

/// 上游「Appearance」
private struct IslandHUDAppearanceSection: View {
    @Default(.inlineHUD) private var inlineHUD
    @Default(.progressBarStyle) private var progressBarStyle
    @Default(.systemEventIndicatorShadow) private var glowing
    @Default(.systemEventIndicatorUseAccent) private var useAccent

    var body: some View {
        IslandSection("外观", icon: "paintbrush.fill", reset: IslandReset([
            .init(.inlineHUD), .init(.progressBarStyle), .init(.systemEventIndicatorShadow), .init(.systemEventIndicatorUseAccent),
        ])) {
            IslandSegmentRow(
                title: "HUD 样式",
                info: "「内嵌」把提示画在收起的刘海里；「默认」是从刘海下面掉出来的提示块",
                selection: $inlineHUD, options: [false, true], titles: { $0 ? "内嵌" : "默认" }
            )
            .onChange(of: inlineHUD) { _, isInline in
                // 上游：换成内嵌时，连带关掉发光、进度条样式换成「分级」
                guard isInline else { return }
                withAnimation {
                    Defaults[.systemEventIndicatorShadow] = false
                    Defaults[.progressBarStyle] = .hierarchical
                }
            }
            IslandSegmentRow(title: "进度条样式", selection: $progressBarStyle, options: ProgressBarStyle.allCases, titles: \.hudTitle)
            IslandToggleRow(title: "发光效果", info: "进度条亮着的那几格带一圈发光（分段样式下最明显）", isOn: $glowing)
            IslandToggleRow(title: "使用强调色", info: "进度条亮着的那段用系统的强调色，不是白色", isOn: $useAccent)
        }
    }
}

// MARK: - 自定义 OSD

/// 上游 CustomOSDSettings 的「Appearance」
private struct IslandHUDOSDAppearanceSection: View {
    @Binding var previewValue: CGFloat
    @Default(.osdMaterial) private var osdMaterial
    @Default(.osdLiquidGlassCustomizationMode) private var glassMode
    @Default(.osdLiquidGlassVariant) private var liquidVariant
    @Default(.osdIconColorStyle) private var iconColorStyle

    var body: some View {
        IslandSection("外观", icon: "paintbrush.fill", reset: IslandReset([
            .init(.osdMaterial), .init(.osdLiquidGlassCustomizationMode), .init(.osdLiquidGlassVariant), .init(.osdIconColorStyle),
        ])) {
            IslandPopupRow(
                title: "材质", info: IslandHUDMaterials.hint,
                selection: $osdMaterial, options: IslandHUDMaterials.available, titles: \.hudTitle
            )
            .onChange(of: osdMaterial) { _, _ in nudgePreview() }
            if osdMaterial == .liquid {
                if #available(macOS 26.0, *) {
                    IslandSegmentRow(title: "玻璃模式", selection: $glassMode, options: LockScreenGlassCustomizationMode.allCases, titles: \.hudTitle)
                    if glassMode == .customLiquid {
                        IslandPopupRow(
                            title: "液态玻璃变体",
                            info: "20 种液态玻璃的样子，Apple 没说每一种长什么样，挑个顺眼的",
                            selection: $liquidVariant, options: LiquidGlassVariant.allCases, titles: \.hudTitle
                        )
                    }
                } else {
                    IslandHUDCaption(Text("自定义液态玻璃仅在 macOS 26 或更高版本可用。"))
                }
            }
            IslandPopupRow(
                title: "图标和进度颜色", info: "管图标和进度条的颜色；「自动」跟着系统的深浅色走",
                selection: $iconColorStyle, options: OSDIconColorStyle.allCases, titles: \.hudTitle
            )
            .onChange(of: iconColorStyle) { _, _ in nudgePreview() }
        }
    }

    /// 上游：换了材质 / 颜色，把预览的数值在 0.65 和 0.651 之间拨一下，逼下面的实时预览重画
    private func nudgePreview() {
        previewValue = previewValue == 0.65 ? 0.651 : 0.65
    }
}

/// 上游 CustomOSDSettings 的「Preview」：真的 CustomOSDView 画在卡片里，能切三种提示、拖数值。
/// 只有预览自己的一段临时状态，不给「重置」
private struct IslandHUDOSDPreviewSection: View {
    @Binding var previewValue: CGFloat
    @Binding var previewType: SneakContentType

    var body: some View {
        IslandLabeledSection("eye", "预览") {
            IslandCard {
                IslandStackedRow(title: "实时预览") {
                    VStack(spacing: 14) {
                        CustomOSDView(type: .constant(previewType), value: .constant(previewValue), icon: .constant(""))
                            .frame(width: 200, height: 200)
                        IslandSegmented(selection: previewKind, options: IslandHUDOSDPreviewType.allCases, titles: \.title)
                    }
                    .frame(maxWidth: .infinity)
                }
                IslandSliderRow(title: "预览数值", value: $previewValue.islandHUDDouble, range: 0...1) { "\(Int($0 * 100))%" }
                IslandHUDCaption(Text("改上面的设置，预览马上跟着变。真正的 OSD 显示在屏幕底部正中。"))
            }
        }
    }

    /// SneakContentType 不是 Hashable，分段控件要 Hashable 的选项：中间转一手
    private var previewKind: Binding<IslandHUDOSDPreviewType> {
        Binding(
            get: { IslandHUDOSDPreviewType(previewType) },
            set: { previewType = $0.contentType }
        )
    }
}

// MARK: - 垂直条

/// 上游 .vertical 页签的「Behavior & Style」
private struct IslandHUDVerticalStyleSection: View {
    @Default(.verticalHUDShowValue) private var showValue
    @Default(.verticalHUDUseAccentColor) private var useAccent
    @Default(.verticalHUDInteractive) private var interactive
    @Default(.verticalHUDMaterial) private var material
    @Default(.verticalHUDLiquidGlassCustomizationMode) private var glassMode
    @Default(.verticalHUDLiquidGlassVariant) private var liquidVariant
    @Default(.useColorCodedVolumeDisplay) private var colorCodedVolume
    @Default(.useSmoothColorGradient) private var smoothGradient

    var body: some View {
        IslandSection("行为与样式", icon: "slider.horizontal.3", reset: IslandReset([
            .init(.verticalHUDShowValue), .init(.verticalHUDUseAccentColor), .init(.verticalHUDInteractive), .init(.verticalHUDMaterial),
            .init(.verticalHUDLiquidGlassCustomizationMode), .init(.verticalHUDLiquidGlassVariant),
            .init(.useColorCodedVolumeDisplay), .init(.useSmoothColorGradient),
        ])) {
            IslandToggleRow(title: "显示百分比", isOn: $showValue)
            IslandToggleRow(title: "使用强调色", isOn: $useAccent)
            IslandToggleRow(title: "可以拖着调整", info: "按住垂直条上下拖，直接改音量或亮度", isOn: $interactive)
            IslandPopupRow(
                title: "材质", info: IslandHUDMaterials.hint,
                selection: $material, options: IslandHUDMaterials.available, titles: \.hudTitle
            )
            if material == .liquid {
                if #available(macOS 26.0, *) {
                    IslandSegmentRow(title: "玻璃模式", selection: $glassMode, options: LockScreenGlassCustomizationMode.allCases, titles: \.hudTitle)
                    if glassMode == .customLiquid {
                        IslandPopupRow(
                            title: "液态玻璃变体",
                            info: "20 种液态玻璃的样子，Apple 没说每一种长什么样，挑个顺眼的",
                            selection: $liquidVariant, options: LiquidGlassVariant.allCases, titles: \.hudTitle
                        )
                    }
                } else {
                    IslandHUDCaption(Text("自定义液态玻璃仅在 macOS 26 或更高版本可用。"))
                }
            }
            IslandToggleRow(title: "彩色音量显示", info: "音量条按音量大小变色：绿、黄、红", isOn: $colorCodedVolume)
            if colorCodedVolume {
                IslandToggleRow(
                    title: "平滑颜色过渡",
                    info: "绿（0–60%）、黄（60–85%）、红（85–100%）整条渐变过去；关了是到点直接换色",
                    isOn: $smoothGradient
                )
            }
        }
    }
}

/// 上游 .vertical 页签的「Position」
private struct IslandHUDVerticalPositionSection: View {
    @Default(.verticalHUDPosition) private var position
    @Default(.verticalHUDPadding) private var padding

    var body: some View {
        IslandSection("位置", icon: "arrow.left.and.right", reset: IslandReset([.init(.verticalHUDPosition), .init(.verticalHUDPadding)])) {
            IslandSegmentRow(
                title: "显示位置", info: "垂直条贴着屏幕的哪一边出现",
                selection: $position, options: ["left", "right"], titles: { $0 == "left" ? "左" : "右" }
            )
            IslandSliderRow(
                title: "离屏幕边的距离", info: "垂直条离屏幕左边缘或右边缘有多远",
                value: $padding.islandHUDDouble, range: 0...100, step: 4
            ) { "\(Int($0)) px" }
        }
    }
}

/// 上游 .vertical 页签的「Dimensions」
private struct IslandHUDVerticalSizeSection: View {
    @Default(.verticalHUDWidth) private var width
    @Default(.verticalHUDHeight) private var height

    var body: some View {
        IslandSection("尺寸", icon: "ruler", reset: IslandReset([.init(.verticalHUDWidth), .init(.verticalHUDHeight)])) {
            IslandSliderRow(title: "宽度", value: $width.islandHUDDouble, range: 24...80, step: 2) { "\(Int($0)) px" }
            IslandSliderRow(title: "高度", value: $height.islandHUDDouble, range: 100...500, step: 10) { "\(Int($0)) px" }
        }
    }
}

// MARK: - 圆形

/// 上游 .circular 页签的「Style」
private struct IslandHUDCircularStyleSection: View {
    @Default(.circularHUDShowValue) private var showValue
    @Default(.circularHUDUseAccentColor) private var useAccent
    @Default(.useColorCodedVolumeDisplay) private var colorCodedVolume
    @Default(.useSmoothColorGradient) private var smoothGradient

    var body: some View {
        IslandSection("样式", icon: "paintbrush.fill", reset: IslandReset([
            .init(.circularHUDShowValue), .init(.circularHUDUseAccentColor), .init(.useColorCodedVolumeDisplay), .init(.useSmoothColorGradient),
        ])) {
            IslandToggleRow(title: "显示百分比", isOn: $showValue)
            IslandToggleRow(title: "使用强调色", isOn: $useAccent)
            IslandToggleRow(title: "彩色音量显示", info: "音量条按音量大小变色：绿、黄、红", isOn: $colorCodedVolume)
            if colorCodedVolume {
                IslandToggleRow(
                    title: "平滑颜色过渡",
                    info: "绿（0–60%）、黄（60–85%）、红（85–100%）整条渐变过去；关了是到点直接换色",
                    isOn: $smoothGradient
                )
            }
        }
    }
}

/// 上游 .circular 页签的「Dimensions」
private struct IslandHUDCircularSizeSection: View {
    @Default(.circularHUDSize) private var size
    @Default(.circularHUDStrokeWidth) private var strokeWidth

    var body: some View {
        IslandSection("尺寸", icon: "ruler", reset: IslandReset([.init(.circularHUDSize), .init(.circularHUDStrokeWidth)])) {
            IslandSliderRow(title: "大小", value: $size.islandHUDDouble, range: 40...200, step: 5) { "\(Int($0)) px" }
            IslandSliderRow(title: "线宽", value: $strokeWidth.islandHUDDouble, range: 2...16, step: 1) { "\(Int($0)) px" }
        }
    }
}

// MARK: - 步长与外接屏应用（四种样式共用）

/// 上游 ExternalDisplayIntegrationsSection 的「Step size」。上游是四个 Stepper（1–25 整数），这里换成 25 档的弹出块，能选到的值一样
private struct IslandHUDStepSizeSection: View {
    @Default(.volumeStepPercent) private var volumeStep
    @Default(.volumeFineStepPercent) private var volumeFineStep
    @Default(.brightnessStepPercent) private var brightnessStep
    @Default(.brightnessFineStepPercent) private var brightnessFineStep

    private static let steps = Array(1...25)
    private static let percent: (Int) -> String = { "\($0)%" }

    var body: some View {
        IslandSection("步长", icon: "plus.forwardslash.minus", reset: IslandReset([
            .init(.volumeStepPercent), .init(.volumeFineStepPercent), .init(.brightnessStepPercent), .init(.brightnessFineStepPercent),
        ])) {
            IslandHUDExternalState { ownership in
                IslandPopupRow(
                    title: "音量步长", info: "每按一次键调多少；按住 ⇧⌥ 时走微调步长",
                    selection: $volumeStep, options: Self.steps, titles: Self.percent, enabled: !ownership.ownsVolume
                )
                IslandPopupRow(title: "音量微调步长", selection: $volumeFineStep, options: Self.steps, titles: Self.percent, enabled: !ownership.ownsVolume)
                if ownership.ownsVolume {
                    IslandHUDCaption(Text("外接屏应用在管音量，这两项先由它定"))
                }
                IslandPopupRow(title: "亮度步长", selection: $brightnessStep, options: Self.steps, titles: Self.percent, enabled: !ownership.ownsBrightness)
                IslandPopupRow(title: "亮度微调步长", selection: $brightnessFineStep, options: Self.steps, titles: Self.percent, enabled: !ownership.ownsBrightness)
                if ownership.ownsBrightness {
                    IslandHUDCaption(Text("外接屏应用在管亮度，这两项先由它定"))
                }
            }
        }
    }
}

/// 上游 ExternalDisplayIntegrationsSection 的第二个分区（第三方 DDC 应用集成）
private struct IslandHUDExternalAppSection: View {
    @Default(.enableThirdPartyDDCIntegration) private var integrationEnabled
    @Default(.thirdPartyDDCProvider) private var provider
    @Default(.enableExternalVolumeControlListener) private var externalVolumeListener

    var body: some View {
        IslandSection("外接屏工具", icon: "display", reset: IslandReset([
            .init(.enableThirdPartyDDCIntegration), .init(.thirdPartyDDCProvider), .init(.enableExternalVolumeControlListener),
        ])) {
            IslandToggleRow(
                title: "启用第三方 DDC 应用集成",
                info: "BetterDisplay 或 Lunar 调外接屏的亮度（和音量）时，也用灵动岛的提示显示",
                isOn: $integrationEnabled
            )
            if integrationEnabled {
                IslandPopupRow(title: "提供商", selection: $provider, options: ThirdPartyDDCProvider.allCases, titles: \.displayName)
                IslandToggleRow(
                    title: "启用外部音量控制监听",
                    info: "亮度事件始终接入；音量事件开了它才接入",
                    isOn: $externalVolumeListener
                )
                IslandHUDExternalState { ownership in
                    IslandHUDCaption(Text(externalVolumeListener
                        ? "开着时灵动岛不再自己拦音量键，音量提示跟着 \(provider.displayName) 的数据走"
                        : "关着时灵动岛自己拦音量键，\(provider.displayName) 的音量数据不采用"))
                    IslandInlineRow(title: "状态") {
                        Text(ownership.statusText)
                            .font(IslandTheme.Typography.rowStrong)
                            .foregroundStyle(ownership.statusColor)
                    }
                    IslandHUDCaption(ownership.statusDescription)
                    IslandInlineRow(title: "刷新检测") {
                        IslandPillButton(title: "刷新检测", systemImage: "arrow.clockwise", style: .gray) {
                            ownership.refresh()
                        }
                    }
                }
            } else {
                IslandHUDCaption(Text("打开后，BetterDisplay 或 Lunar 的显示调整会用灵动岛当前的提示样式显示"))
            }
        }
    }
}

// MARK: - 外接屏应用的接入状态

/// 四个段落都要看「是不是外接屏应用在管按键」：三个键 + 两个管理器的观察只放在这一个容器里，
/// 往下递一份算好的状态，各段不用各自再观察一遍
private struct IslandHUDExternalState<Content: View>: View {
    @Default(.enableThirdPartyDDCIntegration) private var integrationEnabled
    @Default(.thirdPartyDDCProvider) private var provider
    @Default(.enableExternalVolumeControlListener) private var volumeListener
    @ObservedObject private var betterDisplayManager = BetterDisplayManager.shared
    @ObservedObject private var lunarManager = LunarManager.shared
    @ViewBuilder let content: (IslandHUDExternalOwnership) -> Content

    var body: some View {
        content(
            IslandHUDExternalOwnership(
                integrationEnabled: integrationEnabled,
                provider: provider,
                volumeListener: volumeListener,
                betterDisplayDetected: betterDisplayManager.isDetected,
                betterDisplayRunning: betterDisplayManager.isRunning,
                lunarDetected: lunarManager.isDetected,
                lunarRunning: lunarManager.isRunning,
                lunarConnected: lunarManager.isConnected,
                refresh: {
                    switch provider {
                    case .betterDisplay: betterDisplayManager.refreshDetectionStatus()
                    case .lunar: lunarManager.refreshDetectionStatus()
                    }
                }
            )
        )
    }
}

/// 外接屏应用此刻接管到了哪一步。条件照上游 ExternalDisplayIntegrationsSection：
/// 只有「集成开着、而且选的那个应用正在运行」才算它接管了——应用一退出，键就还给灵动岛，存着的步长重新生效
private struct IslandHUDExternalOwnership {
    var integrationEnabled: Bool
    var provider: ThirdPartyDDCProvider
    var volumeListener: Bool
    var betterDisplayDetected: Bool
    var betterDisplayRunning: Bool
    var lunarDetected: Bool
    var lunarRunning: Bool
    var lunarConnected: Bool
    var refresh: () -> Void

    /// 上游的状态色：运行中是绿，装了没开是橙，没装是灰（浅色下压深一档）
    private static let running = IslandTheme.Status.ok
    private static let idle = IslandTheme.Status.warn

    private var providerRunning: Bool {
        switch provider {
        case .betterDisplay: betterDisplayRunning
        case .lunar: lunarRunning
        }
    }

    /// 亮度和键盘背光键归它管（和上游 disabledWhileExternalAppOwnsKeys 是同一个条件）
    var ownsBrightness: Bool {
        integrationEnabled && providerRunning
    }

    /// 音量键也归它管：上面成立，并且开了外部音量监听
    var ownsVolume: Bool {
        ownsBrightness && volumeListener
    }

    var statusText: String {
        switch provider {
        case .betterDisplay:
            if betterDisplayRunning { return "运行中" }
            if betterDisplayDetected { return "未运行" }
            return "未检测到"
        case .lunar:
            if lunarConnected { return "已连接" }
            if lunarRunning { return "运行中" }
            if lunarDetected { return "未运行" }
            return "未检测到"
        }
    }

    var statusColor: Color {
        switch provider {
        case .betterDisplay:
            if betterDisplayRunning { return Self.running }
            if betterDisplayDetected { return Self.idle }
            return IslandTheme.Palette.secondaryText
        case .lunar:
            if lunarConnected { return Self.running }
            // 上游：没连上就是「未检测到」，灰的（不是 BetterDisplay 那种「没在跑」的橙）
            return IslandTheme.Palette.secondaryText
        }
    }

    var statusDescription: Text {
        switch provider {
        case .betterDisplay:
            if !betterDisplayDetected {
                return Text("安装 [BetterDisplay](https://betterdisplay.pro) 后，就能通过灵动岛的提示调外接显示器的亮度（音量可选）")
            }
            if !betterDisplayRunning {
                return Text("BetterDisplay 已安装，但当前没在运行。打开它就能接入")
            }
            return Text("BetterDisplay 的提示会套用灵动岛当前的提示样式。亮度始终接入；音量要开了「启用外部音量控制监听」才接入。记得在 BetterDisplay 的「设置 › 应用程序 › 集成」里打开 OSD 集成")
        case .lunar:
            if !lunarDetected {
                return Text("安装 [Lunar](https://lunar.fyi) 后，就能通过 DDC 用灵动岛的提示调外接显示器的亮度、对比度（音量可选）")
            }
            if !lunarRunning {
                return Text("Lunar 已安装，但当前没在运行。打开它就能接入")
            }
            if lunarConnected {
                return Text("已连接到 Lunar 的 DDC 套接字。亮度和对比度的调整会用灵动岛的提示显示；音量要开了「启用外部音量控制监听」才同步显示")
            }
            return Text("Lunar 正在运行，但套接字连接还没建立。它会自动连上")
        }
    }
}

// MARK: - 这一篇自己用的小零件

/// 卡片里的一行小字说明：上游 Form 分区的 footer / caption 搬过来
private struct IslandHUDCaption: View {
    let text: Text

    init(_ text: Text) {
        self.text = text
    }

    var body: some View {
        text
            .font(IslandTheme.Typography.subtitle)
            .foregroundStyle(IslandTheme.Palette.secondaryText)
            .fixedSize(horizontal: false, vertical: true)
            .padding(.bottom, IslandTheme.Metric.stackedBottom)
    }
}

/// 材质列表和它的 ⓘ（内置 OSD、垂直条两处共用）
private enum IslandHUDMaterials {
    /// 上游 availableOSDMaterials / availableVerticalMaterials：26 以前没有液态玻璃，材质里不列它
    static var available: [OSDMaterial] {
        if #available(macOS 26.0, *) {
            return OSDMaterial.allCases
        }
        return OSDMaterial.allCases.filter { $0 != .liquid }
    }

    static let hint = "磨砂玻璃是半透明模糊；液态玻璃要 macOS 26；纯色是不透明底"
}

/// 实时预览能切的三种提示。SneakContentType 不是 Hashable，分段控件要 Hashable 的选项
private enum IslandHUDOSDPreviewType: CaseIterable, Hashable {
    case volume
    case brightness
    case backlight

    var contentType: SneakContentType {
        switch self {
        case .volume: .volume
        case .brightness: .brightness
        case .backlight: .backlight
        }
    }

    var title: String {
        switch self {
        case .volume: "音量"
        case .brightness: "亮度"
        case .backlight: "背光"
        }
    }

    init(_ contentType: SneakContentType) {
        switch contentType {
        case .brightness: self = .brightness
        case .backlight: self = .backlight
        default: self = .volume
        }
    }
}

private extension Binding where Value == CGFloat {
    /// 上游的几个尺寸键是 CGFloat 存的；滑杆行要 Binding<Double>
    var islandHUDDouble: Binding<Double> {
        Binding<Double>(
            get: { Double(wrappedValue) },
            set: { wrappedValue = CGFloat($0) }
        )
    }
}

// MARK: - 上游枚举的中文标题（照上游译文；只给这一页用）

private extension OSDMaterial {
    var hudTitle: String {
        switch self {
        case .frosted: "磨砂玻璃"
        case .liquid: "液态玻璃"
        case .solidDark: "纯色深色"
        case .solidLight: "纯色浅色"
        case .solidAuto: "纯色自动"
        }
    }
}

private extension OSDIconColorStyle {
    var hudTitle: String {
        switch self {
        case .white: "白色"
        case .whiteTransparent: "白色（透明）"
        case .lightGray: "浅灰色"
        case .darkGray: "深灰色"
        case .black: "黑色"
        case .blackTransparent: "黑色（透明）"
        case .auto: "自动"
        case .autoTransparent: "自动（透明）"
        }
    }
}

private extension LockScreenGlassCustomizationMode {
    var hudTitle: String {
        switch self {
        case .standard: "标准"
        case .customLiquid: "自定义液态玻璃"
        }
    }
}

private extension LiquidGlassVariant {
    /// 上游的叫法就是 v0…v19
    var hudTitle: String {
        "v\(rawValue)"
    }
}

private extension ProgressBarStyle {
    var hudTitle: String {
        switch self {
        case .hierarchical: "分级"
        case .gradient: "渐变"
        case .segmented: "分段"
        }
    }
}

// MARK: - 搜索

extension IslandHUDSections {
    /// 搜索到的行只在某一种样式下才显示：按标题认出它属于哪种。两边都有的行返回 nil（用现在的样式就行）
    static func style(forSearchTitle title: String) -> IslandHUDStyle? {
        switch title {
        case "音量 OSD", "亮度 OSD", "键盘背光 OSD", "材质", "图标和进度颜色", "实时预览", "预览数值":
            .osd
        case "调整音量时播放反馈音", "进度条旁显示百分比", "HUD 样式", "进度条样式", "发光效果",
             "音量 HUD", "亮度 HUD", "键盘背光 HUD":
            .hud
        case "可以拖着调整", "显示位置", "离屏幕边的距离", "宽度", "高度":
            .vertical
        case "大小", "线宽":
            .circular
        default:
            nil
        }
    }

    /// 搜索用：每一行的标题（必须和行的 title 一字不差）和中文关键词。
    /// 同一个键在不同样式下行标题不同的（HUD / OSD），两个标题都列；下面只显示选中那一种样式的行，搜别的样式里的行要先切过去
    static let searchEntries: [(title: String, keywords: [String])] = [
        // 提示样式
        ("系统提示的样式", ["提示样式", "hud", "osd", "灵动岛", "自定义 osd", "垂直条", "圆形", "内置 hud"]),
        // 显示哪些提示
        ("音量 HUD", ["提示", "音量", "控制"]),
        ("亮度 HUD", ["提示", "亮度", "控制"]),
        ("键盘背光 HUD", ["提示", "键盘背光", "控制"]),
        ("音量 OSD", ["提示", "音量", "osd", "控制"]),
        ("亮度 OSD", ["提示", "亮度", "osd", "控制"]),
        ("键盘背光 OSD", ["提示", "键盘背光", "osd", "控制"]),
        // 灵动岛（内置 HUD）
        ("调整音量时播放反馈音", ["反馈音", "音量", "声音"]),
        ("彩色音量显示", ["颜色", "音量", "着色", "渐变"]),
        ("平滑颜色过渡", ["颜色", "渐变", "平滑"]),
        ("进度条旁显示百分比", ["百分比", "进度条"]),
        ("HUD 样式", ["提示", "内嵌", "样式"]),
        ("进度条样式", ["进度条", "分级", "渐变", "分段"]),
        ("发光效果", ["发光", "光晕", "进度条"]),
        ("使用强调色", ["强调色", "颜色"]),
        // 自定义 OSD
        ("材质", ["材质", "磨砂", "液态玻璃", "纯色"]),
        ("玻璃模式", ["液态玻璃", "玻璃"]),
        ("液态玻璃变体", ["液态玻璃", "变体", "玻璃"]),
        ("图标和进度颜色", ["颜色", "图标", "白色", "黑色", "灰色"]),
        ("实时预览", ["预览", "osd"]),
        ("预览数值", ["预览", "osd"]),
        // 垂直条
        ("显示百分比", ["百分比", "数值"]),
        ("可以拖着调整", ["拖动", "交互", "拖拽"]),
        ("显示位置", ["位置", "左边", "右边", "垂直条"]),
        ("离屏幕边的距离", ["边距", "位置", "垂直条"]),
        ("宽度", ["宽度", "尺寸", "垂直条"]),
        ("高度", ["高度", "尺寸", "垂直条"]),
        // 圆形
        ("大小", ["大小", "尺寸", "圆形"]),
        ("线宽", ["线宽", "线条", "尺寸", "圆形"]),
        // 步长与外接屏工具
        ("音量步长", ["音量", "步长", "百分比"]),
        ("音量微调步长", ["音量", "微调", "步长"]),
        ("亮度步长", ["亮度", "步长", "百分比"]),
        ("亮度微调步长", ["亮度", "微调", "步长"]),
        ("启用第三方 DDC 应用集成", ["ddc", "第三方", "betterdisplay", "lunar", "外接屏", "外接显示器"]),
        ("提供商", ["提供商", "betterdisplay", "lunar", "ddc"]),
        ("启用外部音量控制监听", ["外部音量", "监听", "betterdisplay", "lunar", "ddc"]),
        ("状态", ["状态", "betterdisplay", "lunar", "运行"]),
        ("刷新检测", ["刷新", "检测", "betterdisplay", "lunar"]),
    ]
}
