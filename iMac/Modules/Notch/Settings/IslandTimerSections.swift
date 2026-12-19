import AppKit
import Defaults
import SwiftUI
import UniformTypeIdentifiers

// MARK: - 计时器与闹钟

/// 「计时器与闹钟」页：从「功能增强 › 计时器与闹钟」和「番茄钟 › 查看计时器与闹钟」点进来。
/// 上游 `TimerSettings` 的七节换成新式的行，顺序照旧；计时器功能关着时只剩第一节（和上游一致）。
/// 里面不是 `Form`，自己不会滚，由主窗口的内容面板带着滚
struct IslandTimerSections: View {
    @Default(.enableTimerFeature) private var enableTimerFeature

    var body: some View {
        VStack(alignment: .leading, spacing: 25) {
            IslandTimerFeatureSection()
            if enableTimerFeature {
                IslandTimerLockScreenSection()
                IslandTimerCustomSection()
                IslandTimerAppearanceSection()
                IslandTimerPresetsSection()
                IslandTimerSoundSection()
                IslandTimerAlertSection()
            }
        }
    }
}

// MARK: 计时器功能

/// 计时器功能：总开关、实时活动、同步系统时钟、计时器控件放在哪
private struct IslandTimerFeatureSection: View {
    @ObservedObject private var coordinator = DynamicIslandViewCoordinator.shared
    /// 协调器上的 @AppStorage 不发变更通知：段里自己观察同一个键，重置之后开关才跟着翻回去（绑定仍走协调器）
    @AppStorage("timerLiveActivityEnabled") private var timerLiveActivityObserved = true
    @Default(.enableTimerFeature) private var enableTimerFeature
    @Default(.mirrorSystemTimer) private var mirrorSystemTimer
    @Default(.timerDisplayMode) private var timerDisplayMode

    /// 「计时器控制显示为」的说明跟着选中的那一档换（上游是按档位换 help）
    private var displayModeInfo: String {
        switch timerDisplayMode {
        case .tab: "计时器是展开后的刘海里单独的一页"
        case .popover: "不占一页，刘海旁边留一个弹出计时器的按钮"
        }
    }

    var body: some View {
        IslandSection("计时器功能", icon: "timer", reset: IslandReset([
            .init(.enableTimerFeature),
            // 实时活动的开关不是 Defaults 的键，是协调器上的 @AppStorage（UserDefaults.standard）
            .init(
                name: "timerLiveActivityEnabled",
                isDefault: { UserDefaults.standard.object(forKey: "timerLiveActivityEnabled") as? Bool ?? true },
                reset: { UserDefaults.standard.set(true, forKey: "timerLiveActivityEnabled") }
            ),
            .init(.mirrorSystemTimer),
            .init(.timerDisplayMode),
        ])) {
            IslandIconRow(
                tile: IslandTile("timer", tint: .tomato, size: 26, radius: 7),
                title: "启用计时器功能",
                subtitle: "倒计时、秒表、闹钟和预设；关掉后下面的设置都收起"
            ) {
                IslandToggle(isOn: $enableTimerFeature, label: "启用计时器功能")
            }
            if enableTimerFeature {
                IslandToggleRow(title: "启用计时器实时活动", info: "计时跑着的时候，收起的刘海里也显示计时", isOn: $coordinator.timerLiveActivityEnabled)
                IslandToggleRow(title: "同步 macOS 时钟计时器", info: "系统「时钟」app 里的计时器也显示在刘海里；读它的菜单栏图标要辅助功能权限", isOn: $mirrorSystemTimer)
                IslandSegmentRow(title: "计时器控制显示为", info: displayModeInfo, selection: $timerDisplayMode, options: TimerDisplayMode.allCases, titles: islandTimerDisplayModeTitle)
            }
        }
    }
}

// MARK: 锁屏上的计时器

/// 锁屏上的计时器：开关和「锁屏」页共用；样式分经典和玻璃，玻璃再分材质，液态玻璃还能挑变体
private struct IslandTimerLockScreenSection: View {
    @Default(.enableLockScreenTimerWidget) private var enableLockScreenTimerWidget
    @Default(.lockScreenTimerWidgetUsesBlur) private var timerGlassModeIsGlass
    @Default(.lockScreenTimerGlassStyle) private var lockScreenTimerGlassStyle
    @Default(.lockScreenTimerGlassCustomizationMode) private var lockScreenTimerGlassCustomizationMode
    @Default(.lockScreenTimerLiquidGlassVariant) private var lockScreenTimerLiquidGlassVariant

    /// 「玻璃 / 经典」在上游记在一个叫 UsesBlur 的布尔键里
    private var timerSurfaceBinding: Binding<LockScreenTimerSurfaceMode> {
        Binding(
            get: { timerGlassModeIsGlass ? .glass : .classic },
            set: { mode in timerGlassModeIsGlass = (mode == .glass) }
        )
    }

    private var liquidVariantRange: ClosedRange<Double> {
        Double(LiquidGlassVariant.supportedRange.lowerBound)...Double(LiquidGlassVariant.supportedRange.upperBound)
    }

    private var timerVariantBinding: Binding<Double> {
        Binding(
            get: { Double(lockScreenTimerLiquidGlassVariant.rawValue) },
            set: { newValue in
                let raw = Int(newValue.rounded())
                lockScreenTimerLiquidGlassVariant = LiquidGlassVariant.clamped(raw)
            }
        )
    }

    var body: some View {
        IslandSection("锁屏上的计时器", icon: "lock.display", reset: IslandReset([
            .init(.enableLockScreenTimerWidget),
            .init(.lockScreenTimerWidgetUsesBlur),
            .init(.lockScreenTimerGlassStyle),
            .init(.lockScreenTimerGlassCustomizationMode),
            .init(.lockScreenTimerLiquidGlassVariant),
        ])) {
            IslandToggleRow(title: "显示锁屏计时器小组件", info: "和「锁屏」页里的是同一个开关", isOn: $enableLockScreenTimerWidget)
            IslandSegmentRow(
                title: "计时器样式",
                info: "经典是原来的半透明黑底；玻璃用系统的玻璃材质",
                selection: timerSurfaceBinding,
                options: LockScreenTimerSurfaceMode.allCases,
                titles: islandTimerSurfaceTitle,
                enabled: enableLockScreenTimerWidget
            )
            if timerGlassModeIsGlass {
                glassRows
            } else {
                // 关着小组件时这行说明跟着变淡（和上游一致）
                note("经典模式保留原来的半透明黑底", dimmed: !enableLockScreenTimerWidget)
            }
        }
    }

    /// 选了玻璃之后的几行：材质；液态玻璃再分标准 / 自定义，自定义才能拖变体
    @ViewBuilder
    private var glassRows: some View {
        IslandPopupRow(
            title: "玻璃材质",
            selection: $lockScreenTimerGlassStyle,
            options: LockScreenGlassStyle.allCases,
            titles: islandTimerGlassStyleTitle,
            enabled: enableLockScreenTimerWidget
        )
        if lockScreenTimerGlassStyle == .liquid {
            IslandSegmentRow(
                title: "液态玻璃样式",
                info: "标准用系统挑好的那一款；自定义自己挑变体",
                selection: $lockScreenTimerGlassCustomizationMode,
                options: LockScreenGlassCustomizationMode.allCases,
                titles: islandTimerGlassModeTitle,
                enabled: enableLockScreenTimerWidget
            )
            if lockScreenTimerGlassCustomizationMode == .customLiquid {
                IslandSliderRow(
                    title: "小组件变体",
                    info: "苹果没说每个编号长什么样，自己一个一个试着挑",
                    value: timerVariantBinding,
                    range: liquidVariantRange,
                    step: 1,
                    enabled: enableLockScreenTimerWidget
                ) { "v\(Int($0.rounded()))" }
            }
        } else {
            note("磨砂玻璃：一层磨砂模糊的效果")
        }
    }

    /// 卡片里的一行说明小字
    private func note(_ text: String, dimmed: Bool = false) -> some View {
        Text(text)
            .font(IslandTheme.Typography.subtitle)
            .foregroundStyle(IslandTheme.Palette.secondaryText)
            .fixedSize(horizontal: false, vertical: true)
            .padding(.top, 10)
            .padding(.bottom, 16)
            .opacity(dimmed ? 0.5 : 1)
    }
}

// MARK: 自定义计时器

/// 自定义计时器：弹出窗口里「自定义」那一项默认的时长（时 / 分 / 秒三个步进器是上游的 `TimerDurationStepperRow`）
private struct IslandTimerCustomSection: View {
    /// 上游存在 UserDefaults.standard 的 "customTimerDuration" 里，不是 Defaults 的键；默认 600 秒
    @AppStorage("customTimerDuration") private var customTimerDuration: Double = 600
    @State private var customHours = 0
    @State private var customMinutes = 10
    @State private var customSeconds = 0

    var body: some View {
        IslandSection("自定义计时器", icon: "dial.min", reset: IslandReset([
            // 写回 600.0：和 @AppStorage 自己写 Double 存进去的是同一种数
            .init(
                name: "customTimerDuration",
                isDefault: { (UserDefaults.standard.object(forKey: "customTimerDuration") as? Double ?? 600) == 600 },
                reset: { UserDefaults.standard.set(600.0, forKey: "customTimerDuration") }
            ),
        ])) {
            // 右边的当前值就是上游那行「当前默认：10:00」；三个步进器连间距都照上游
            IslandStackedRow(title: "默认时长", info: "计时器弹出窗口里「自定义」那一项用的就是它", valueText: customDurationDisplay) {
                VStack(alignment: .leading, spacing: 12) {
                    TimerDurationStepperRow(title: "小时", value: $customHours, range: 0...23)
                    TimerDurationStepperRow(title: "分钟", value: $customMinutes, range: 0...59)
                    TimerDurationStepperRow(title: "秒", value: $customSeconds, range: 0...59)
                }
            }
        }
        .onAppear { syncCustomDuration() }
        .onChange(of: customTimerDuration) { _, newValue in syncCustomDuration(newValue) }
        .onChange(of: customHours) { _, _ in updateCustomDuration() }
        .onChange(of: customMinutes) { _, _ in updateCustomDuration() }
        .onChange(of: customSeconds) { _, _ in updateCustomDuration() }
    }

    private var customDurationDisplay: String {
        let formatter = DateComponentsFormatter()
        formatter.allowedUnits = customTimerDuration >= 3600 ? [.hour, .minute, .second] : [.minute, .second]
        formatter.zeroFormattingBehavior = [.pad]
        return formatter.string(from: customTimerDuration) ?? "0:00"
    }

    private func syncCustomDuration(_ value: Double? = nil) {
        let baseValue = value ?? customTimerDuration
        let components = TimerPreset.components(for: baseValue)
        customHours = components.hours
        customMinutes = components.minutes
        customSeconds = components.seconds
    }

    private func updateCustomDuration() {
        let duration = TimeInterval(customHours * 3600 + customMinutes * 60 + customSeconds)
        customTimerDuration = duration
    }
}

// MARK: 外观

/// 计时器在收起的刘海里长什么样：着色、定时长的方式、显示什么、进度怎么画
private struct IslandTimerAppearanceSection: View {
    @Default(.timerIconColorMode) private var colorMode
    @Default(.timerSolidColor) private var solidColor
    @Default(.timerInputStyle) private var timerInputStyle
    @Default(.timerShowsLabel) private var showsLabel
    @Default(.timerShowsCountdown) private var showsCountdown
    @Default(.timerShowsProgress) private var showsProgress
    @Default(.timerProgressStyle) private var progressStyle
    @Default(.showTimerPresetsInNotchTab) private var showTimerPresetsInNotchTab
    @Default(.timerControlWindowEnabled) private var controlWindowEnabled

    var body: some View {
        IslandSection("外观", icon: "paintpalette", reset: IslandReset([
            .init(.timerIconColorMode),
            .init(.timerSolidColor),
            .init(.timerInputStyle),
            .init(.timerShowsLabel),
            .init(.timerShowsCountdown),
            .init(.timerShowsProgress),
            .init(.timerProgressStyle),
            .init(.showTimerPresetsInNotchTab),
            .init(.timerControlWindowEnabled),
        ])) {
            IslandSegmentRow(title: "计时器着色", info: "计时器图标和进度的颜色：自适应是渐变，纯色自己挑一个", selection: $colorMode, options: TimerIconColorMode.allCases, titles: islandTimerColorModeTitle)
            if colorMode == .solid {
                // 上游的颜色选择器原样放进行里（它自带的文字标签藏掉，左边有行的标题）
                IslandInlineRow(title: "纯色") {
                    ColorPicker("纯色", selection: $solidColor, supportsOpacity: false)
                        .labelsHidden()
                }
            }
            IslandSegmentRow(title: "自定义计时器样式", info: "定时长时是拨滚轮还是直接填数字", selection: $timerInputStyle, options: TimerInputStyle.allCases, titles: islandTimerInputStyleTitle)
            IslandToggleRow(title: "显示计时器名称", isOn: $showsLabel)
            IslandToggleRow(title: "显示倒计时", isOn: $showsCountdown)
            IslandToggleRow(title: "显示进度", isOn: $showsProgress)
            IslandToggleRow(title: "在计时器标签页中显示预设列表", isOn: $showTimerPresetsInNotchTab)
            IslandToggleRow(title: "在刘海内显示暂停/停止按钮", info: "计时器跑着的时候，暂停和停止按钮就在刘海里", isOn: $controlWindowEnabled)
            IslandSegmentRow(title: "进度样式", info: "进度画成图标外面的一圈，或者一根横条", selection: $progressStyle, options: TimerProgressStyle.allCases, titles: islandTimerProgressStyleTitle, enabled: showsProgress)
        }
    }
}

// MARK: 计时器预设

/// 计时器预设：每一条是名字、时长和强调色（上游的 `TimerPresetEditorRow` 整块放进卡片），能上下挪、删，能加新的、恢复默认
private struct IslandTimerPresetsSection: View {
    @Default(.timerPresets) private var timerPresets
    @State private var showingResetConfirmation = false

    var body: some View {
        // 这一段不给「重置」：预设是用户自己的数据，只经卡片里带确认框的「恢复默认预设」来还原
        IslandSection("计时器预设", icon: "list.bullet", reset: nil) {
            VStack(alignment: .leading, spacing: 0) {
                if timerPresets.isEmpty {
                    Text("还没有预设。添加一个，它就会出现在计时器的弹出窗口里")
                        .font(IslandTheme.Typography.subtitle)
                        .foregroundStyle(IslandTheme.Palette.secondaryText)
                        .fixedSize(horizontal: false, vertical: true)
                        .padding(.bottom, 14)
                } else {
                    ForEach(timerPresets.indices, id: \.self) { index in
                        presetRow(at: index)
                        if index != timerPresets.index(before: timerPresets.endIndex) {
                            IslandDottedLine()
                                .frame(height: 1)
                                .padding(.vertical, 6)
                        }
                    }
                }
                Text("预设带着名字、时长和强调色出现在计时器的弹出窗口里，这里的顺序就是那边的顺序")
                    .font(IslandTheme.Typography.subtitle)
                    .foregroundStyle(IslandTheme.Palette.secondaryText)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.bottom, 12)
                HStack(spacing: 8) {
                    IslandPillButton(title: "添加预设", systemImage: "plus", style: .gray) {
                        addPreset()
                    }
                    Spacer()
                    // 恢复默认会删掉自己加的预设，所以照上游先问一句
                    IslandPillButton(title: "恢复默认预设", systemImage: "arrow.counterclockwise", style: .gray) {
                        showingResetConfirmation = true
                    }
                    .confirmationDialog("恢复默认计时器预设？", isPresented: $showingResetConfirmation, titleVisibility: .visible) {
                        Button("恢复", role: .destructive, action: resetPresets)
                    }
                }
            }
            .padding(.vertical, 14)
            .islandSearchable("计时器预设")
        }
    }

    /// 不用上游的 `TimerPresetListView`：它硬要一个行高亮 id，那套高亮要环境里有旧式的协调器，新式的页里没有会崩。
    /// 这里直接排编辑器，高亮交给 `islandSearchable("计时器预设")`
    private func presetRow(at index: Int) -> some View {
        TimerPresetEditorRow(
            preset: $timerPresets[index],
            isFirst: index == timerPresets.startIndex,
            isLast: index == timerPresets.index(before: timerPresets.endIndex),
            highlightID: nil,
            moveUp: { movePresetUp(index) },
            moveDown: { movePresetDown(index) },
            remove: { removePreset(index) }
        )
    }

    private func addPreset() {
        let nextIndex = timerPresets.count + 1
        let defaultColor = Defaults[.accentColor]
        let newPreset = TimerPreset(name: "预设 \(nextIndex)", duration: 5 * 60, color: defaultColor)
        withAnimation(.smooth) {
            timerPresets.append(newPreset)
        }
    }

    private func movePresetUp(_ index: Int) {
        guard index > timerPresets.startIndex else { return }
        withAnimation(.smooth) {
            timerPresets.swapAt(index, index - 1)
        }
    }

    private func movePresetDown(_ index: Int) {
        guard index < timerPresets.index(before: timerPresets.endIndex) else { return }
        withAnimation(.smooth) {
            timerPresets.swapAt(index, index + 1)
        }
    }

    private func removePreset(_ index: Int) {
        guard timerPresets.indices.contains(index) else { return }
        _ = withAnimation(.smooth) {
            timerPresets.remove(at: index)
        }
    }

    private func resetPresets() {
        withAnimation(.smooth) {
            timerPresets = TimerPreset.defaultPresets
        }
    }
}

// MARK: 计时器声音

/// 计时结束时的声音：默认是内置的 dynamic.m4a，可以换成本机的音频文件。
/// 上游那个「恢复默认」按钮就是段头的「重置」（动作一样：去掉自定义文件的路径）
private struct IslandTimerSoundSection: View {
    /// 上游存在 UserDefaults.standard 的 "customTimerSoundPath" 里，没有这个值就是默认音。
    /// 读用 @AppStorage，选完文件、重置之后这一行马上跟着变；写还是上游原来那两句
    @AppStorage("customTimerSoundPath") private var customSoundPath: String?

    /// 挑好的文件叫什么：有自定义的就报文件名，没有就报默认的
    private var currentSoundText: String {
        if let customSoundPath {
            return "自定义：\(URL(fileURLWithPath: customSoundPath).lastPathComponent)"
        }
        return "默认：dynamic.m4a"
    }

    var body: some View {
        IslandSection("计时器声音", icon: "speaker.wave.2.fill", reset: IslandReset([
            .init(
                name: "customTimerSoundPath",
                isDefault: { UserDefaults.standard.string(forKey: "customTimerSoundPath") == nil },
                reset: { UserDefaults.standard.removeObject(forKey: "customTimerSoundPath") }
            ),
        ])) {
            IslandInlineRow(title: "计时器声音", info: "计时结束时播放的声音；MP3、M4A、WAV、AIFF 都行") {
                IslandPillButton(title: "选择文件", systemImage: "folder", style: .gray) {
                    selectCustomTimerSound()
                }
            }
            Text(currentSoundText)
                .font(IslandTheme.Typography.subtitle)
                .foregroundStyle(IslandTheme.Palette.secondaryText)
                .lineLimit(1)
                .truncationMode(.middle)
                .padding(.bottom, 14)
        }
    }

    private func selectCustomTimerSound() {
        let panel = NSOpenPanel()
        panel.title = "选择计时器声音"
        panel.allowedContentTypes = [.audio]
        panel.allowsMultipleSelection = false
        panel.canChooseDirectories = false
        panel.canChooseFiles = true

        if panel.runModal() == .OK {
            if let url = panel.url {
                UserDefaults.standard.set(url.path, forKey: "customTimerSoundPath")
            }
        }
    }
}

// MARK: 计时器提醒

/// 计时器提醒：响多久、静音多久再响（上游把这一节放在页面很靠后的位置）。两个步进器是上游的 `TimerPresetComponentControl`
private struct IslandTimerAlertSection: View {
    @Default(.timerAlertDurationSeconds) private var alertDurationSeconds
    @Default(.timerAlertRepeatIntervalMinutes) private var alertRepeatIntervalMinutes

    /// 拿出来用的响铃时长：夹在 1 秒到 1 小时之间
    private var duration: Int {
        min(3600, max(1, alertDurationSeconds))
    }

    /// 改分钟时保留已经设的秒
    private var minutesBinding: Binding<Int> {
        Binding(
            get: { duration / 60 },
            set: { alertDurationSeconds = min(3600, max(1, $0 * 60 + duration % 60)) }
        )
    }

    /// 改秒时保留已经设的分钟
    private var secondsBinding: Binding<Int> {
        Binding(
            get: { duration % 60 },
            set: { alertDurationSeconds = min(3600, max(1, duration / 60 * 60 + $0)) }
        )
    }

    /// 静音间隔，整个分钟，夹在 1 到 1440 之间
    private var intervalBinding: Binding<Int> {
        Binding(
            get: { min(1440, max(1, alertRepeatIntervalMinutes)) },
            set: { alertRepeatIntervalMinutes = min(1440, max(1, $0)) }
        )
    }

    /// 响铃不能是 0 秒，也不能超过 1 小时：整 0 分钟时秒最少 1，整 60 分钟时秒只能是 0
    private var secondsRange: ClosedRange<Int> {
        if duration / 60 == 60 { return 0...0 }
        return duration / 60 == 0 ? 1...59 : 0...59
    }

    private var ringText: String {
        let minutes = duration / 60
        let seconds = duration % 60
        if minutes == 0 { return "\(seconds) 秒" }
        if seconds == 0 { return "\(minutes) 分钟" }
        return "\(minutes) 分 \(seconds) 秒"
    }

    var body: some View {
        IslandSection("计时器提醒", icon: "bell.and.waves.left.and.right", reset: IslandReset([
            .init(.timerAlertDurationSeconds),
            .init(.timerAlertRepeatIntervalMinutes),
        ])) {
            IslandStackedRow(
                title: "每次响铃时长",
                info: "计时结束后先响这么久，静音一阵再响，直到你停掉计时器；正在进行的提醒也跟着改",
                valueText: ringText
            ) {
                HStack(spacing: 16) {
                    TimerPresetComponentControl(title: "分钟", value: minutesBinding, range: 0...60)
                    TimerPresetComponentControl(title: "秒", value: secondsBinding, range: secondsRange)
                    Spacer(minLength: 0)
                }
            }
            IslandStackedRow(title: "静音后再次提醒的间隔", valueText: "\(intervalBinding.wrappedValue) 分钟") {
                HStack {
                    TimerPresetComponentControl(title: "分钟", value: intervalBinding, range: 1...1440)
                    Spacer(minLength: 0)
                }
            }
        }
    }
}

// MARK: 文案（上游分段的中文译文；用闭包不写 extension，别的页也可能给这些枚举加标题，免得撞名）

private func islandTimerDisplayModeTitle(_ mode: TimerDisplayMode) -> String {
    switch mode {
    case .tab: "标签页"
    case .popover: "弹出窗口"
    }
}

private func islandTimerSurfaceTitle(_ mode: LockScreenTimerSurfaceMode) -> String {
    switch mode {
    case .classic: "经典"
    case .glass: "玻璃"
    }
}

private func islandTimerGlassStyleTitle(_ style: LockScreenGlassStyle) -> String {
    switch style {
    case .liquid: "液态玻璃"
    case .frosted: "磨砂玻璃"
    }
}

private func islandTimerGlassModeTitle(_ mode: LockScreenGlassCustomizationMode) -> String {
    switch mode {
    case .standard: "标准"
    case .customLiquid: "自定义"
    }
}

private func islandTimerColorModeTitle(_ mode: TimerIconColorMode) -> String {
    switch mode {
    case .adaptive: "自适应渐变"
    case .solid: "纯色"
    }
}

private func islandTimerInputStyleTitle(_ style: TimerInputStyle) -> String {
    switch style {
    case .ruler: "标尺式"
    case .manual: "手动"
    }
}

private func islandTimerProgressStyleTitle(_ style: TimerProgressStyle) -> String {
    switch style {
    case .bar: "条形"
    case .ring: "圆环"
    }
}

// MARK: 搜索

extension IslandTimerSections {
    /// 搜索用：每一行的标题（必须和行的 title 一字不差）和中文关键词
    static let searchEntries: [(title: String, keywords: [String])] = [
        // 计时器功能
        (title: "启用计时器功能", keywords: ["计时器", "闹钟", "启用", "开关", "timer"]),
        (title: "启用计时器实时活动", keywords: ["计时器", "实时活动", "收起", "刘海", "timer", "live activity"]),
        (title: "同步 macOS 时钟计时器", keywords: ["时钟", "系统计时器", "计时器", "clock", "mirror"]),
        (title: "计时器控制显示为", keywords: ["计时器", "标签页", "页签", "弹出窗口", "tab", "popover"]),
        // 锁屏上的计时器
        (title: "显示锁屏计时器小组件", keywords: ["锁屏", "计时器", "小组件", "lock screen"]),
        (title: "计时器样式", keywords: ["锁屏", "计时器", "样式", "经典", "玻璃", "表面", "glass", "classic", "surface"]),
        (title: "玻璃材质", keywords: ["锁屏", "计时器", "玻璃", "液态玻璃", "磨砂", "材质", "liquid", "frosted"]),
        (title: "液态玻璃样式", keywords: ["计时器", "液态玻璃", "标准", "自定义", "liquid"]),
        (title: "小组件变体", keywords: ["计时器", "小组件", "变体", "液态玻璃", "variant"]),
        // 自定义计时器
        (title: "默认时长", keywords: ["自定义计时器", "自定义", "默认", "时长", "小时", "分钟", "秒", "custom timer"]),
        // 外观
        (title: "计时器着色", keywords: ["计时器", "颜色", "着色", "渐变", "tint", "colour"]),
        (title: "纯色", keywords: ["计时器", "颜色", "纯色", "solid"]),
        (title: "自定义计时器样式", keywords: ["计时器样式", "标尺", "滚轮", "手动", "ruler", "manual"]),
        (title: "显示计时器名称", keywords: ["计时器", "名称", "名字", "label"]),
        (title: "显示倒计时", keywords: ["计时器", "倒计时", "countdown"]),
        (title: "显示进度", keywords: ["计时器", "进度", "progress"]),
        (title: "在计时器标签页中显示预设列表", keywords: ["计时器", "预设", "列表", "标签页", "页签", "preset"]),
        (title: "在刘海内显示暂停/停止按钮", keywords: ["计时器", "暂停", "停止", "按钮", "刘海", "pause", "stop"]),
        (title: "进度样式", keywords: ["计时器", "进度", "圆环", "条形", "横条", "ring", "bar"]),
        // 计时器预设
        (title: "计时器预设", keywords: ["计时器", "预设", "强调色", "时长", "preset", "accent"]),
        // 计时器声音
        (title: "计时器声音", keywords: ["计时器", "声音", "响铃", "提示音", "选择文件", "sound", "dynamic.m4a"]),
        // 计时器提醒
        (title: "每次响铃时长", keywords: ["计时器", "提醒", "响铃", "时长", "分钟", "秒", "ring", "alert"]),
        (title: "静音后再次提醒的间隔", keywords: ["计时器", "提醒", "间隔", "重复", "静音", "分钟", "remind", "interval"]),
    ]
}
