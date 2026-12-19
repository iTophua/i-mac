import AppKit
import Defaults
import KeyboardShortcuts
import SwiftUI

// MARK: - 页面分发

/// 左栏某一页的内容（旧式页不经过这里，面板单独渲染它们）
struct IslandPageContent: View {
    let page: IslandPage

    var body: some View {
        switch page {
        case .dashboard: IslandHomePage()
        case .theme: IslandThemePage()
        case .appLauncher: IslandLauncherPage()
        case .fileShelf: IslandShelfPage()
        case .smartAI:
            IslandUnavailablePage(
                symbol: "globe", tint: .pink, title: "iMac 还没有接入 AI",
                message: "「智能协作」是和 AI 对话、划词处理文字的地方。iMac 的翻译模块现在走的是系统翻译，还没有接大模型；接上以后这一页才有内容。"
            )
        case .agents:
            IslandUnavailablePage(
                symbol: "cpu", tint: .sky, title: "iMac 还没有接入 AI",
                message: "「AI Agent」是让编程助手把等待处理的请求投到灵动岛上的地方。它要和大模型服务一起做，现在还没有。"
            )
        case .soundDevices: IslandSoundDevicesPage()
        case .flowSound: IslandFlowSoundPage()
        case .todo:
            IslandUnavailablePage(
                symbol: "checklist", tint: .amber, title: "待办还在制作中",
                message: "带日期、看板和到期提醒的待办是接下来要做的功能，做完会出现在灵动岛的展开态和实时活动里。"
            )
        case .pomodoro: IslandPomodoroPage()
        case .quickLaunch:
            IslandUnavailablePage(
                symbol: "paperplane", tint: .purple, title: "快捷启动还在制作中",
                message: "在岛上摆一格一格的 app、文件夹和网页，点一下就打开。现在要开 app 可以用 iMac 的启动台。"
            )
        case .shortcuts:
            IslandUnavailablePage(
                symbol: "bolt.fill", tint: .indigo, title: "快捷指令还在制作中",
                message: "把「快捷指令」app 里的动作挂到岛上。它依赖待办、番茄钟那几块一起做，现在还没有。"
            )
        case .realtime: IslandRealtimePage()
        case .enhancements: IslandEnhancementsPage()
        case .keysGestures: IslandKeysGesturesPage()
        case .general: IslandGeneralPage()
        case .help: IslandHelpPage()
        case .guide: IslandGuidePage()
        }
    }
}

/// 旧式页的内容：上游的表单段落（它们自己会滚，外面不能再包滚动视图）
struct IslandLegacySectionContent: View {
    let tab: SettingsTab

    var body: some View {
        switch tab {
        case .general: AtollGeneralSettings(embedded: true)
        // 这一节是给 Form 用的段落构造函数，自己不成页，得包一层表单
        case .behaviour:
            Form { AtollGeneralSettings(embedded: true, highlightTab: .behaviour).NotchBehaviour() }
                .formStyle(.grouped)
        case .appearance: Appearance()
        case .lockScreen: LockScreenSettings()
        case .media: Media()
        case .devices: DevicesSettingsView()
        case .extensions: ExtensionsSettingsView()
        case .timer: TimerSettings()
        case .calendar: CalendarSettings()
        case .hudAndOSD: HUDAndOSDSettingsView()
        case .battery: Charge()
        case .screenAssistant: ScreenAssistantSettings()
        case .downloads: Downloads()
        case .shelf: Shelf()
        case .notes: NotesSettingsView()
        case .liveActivities: LiveActivitiesSettings()
        case .reminders: IslandRemindersSettingsView()
        case .appearanceOverview, .gestures, .shortcuts, .widgets, .imac, .about:
            // 快捷键和手势已经换成新式的行，走左栏的「快捷键与手势」页
            EmptyView()
        }
    }
}

/// 面板头部右上角的配件：多数页是「重置」，少数页是动作按钮
struct IslandPageActions: View {
    let route: IslandRoute
    let keys: [IslandResetKey]
    @ObservedObject var legacyHighlight: SettingsHighlightCoordinator

    var body: some View {
        switch route {
        case .page(.appLauncher):
            IslandPillButton(title: "打开启动台", systemImage: "square.grid.3x3", style: .chrome) {
                LauncherModule.shared.show()
            }
        case .page(.help):
            IslandPillButton(title: "问题反馈", systemImage: "questionmark.bubble", style: .chrome) {
                IslandLinks.open(IslandLinks.issues)
            }
        case .page(.guide):
            HStack(spacing: 7) {
                IslandPillButton(title: "灵动岛速览", systemImage: "play.rectangle", style: .chrome) {
                    IslandSettingsRouter.shared.go(to: .page(.dashboard))
                }
                Rectangle().fill(Color(islandHex: 0x6A6A6C)).frame(width: 1.2, height: 16)
                IslandPillButton(title: "重新查看引导", systemImage: "sparkles", style: .chrome) {
                    IslandSettingsRouter.shared.scrollTopRequest += 1
                }
            }
        case .legacy:
            EmptyView()
        case .page(.dashboard):
            // 主页的东西多，「恢复灵动岛默认设置」只放一个圆钮
            if !keys.isEmpty {
                IslandResetButton(reset: IslandReset(keys), style: .icon)
                    .accessibilityIdentifier("island.page.reset")
            }
        default:
            if !keys.isEmpty {
                IslandResetButton(reset: IslandReset(keys), style: .pill)
                    .accessibilityIdentifier("island.page.reset")
            }
        }
    }
}

enum IslandLinks {
    static let repository = URL(string: "https://github.com/iTophua/i-mac")!
    static let issues = URL(string: "https://github.com/iTophua/i-mac/issues")!
    static let atoll = URL(string: "https://github.com/Dwarven/Atoll")!

    static func open(_ url: URL) {
        NSWorkspace.shared.open(url)
    }
}

// MARK: - 还没做的功能

/// 一项功能还没做时的页面：和 NookX 的「AI 功能暂未在此地区开放」一个样子——图标、一句标题、一段说明
struct IslandUnavailablePage: View {
    let symbol: String
    let tint: IslandTile.Tint
    let title: String
    let message: String
    var buttonTitle: String?
    var buttonAction: (() -> Void)?

    var body: some View {
        VStack(spacing: 10) {
            Image(systemName: symbol)
                .font(.system(size: 58, weight: .ultraLight))
                .foregroundStyle(Color(islandHex: 0x8A98A8))
                .padding(.bottom, 4)
            Text(title)
                .font(.system(size: 15, weight: .bold))
                .foregroundStyle(IslandTheme.Palette.text)
            Text(message)
                .font(IslandTheme.Typography.row)
                .foregroundStyle(IslandTheme.Palette.secondaryText)
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: 400)
            if let buttonTitle, let buttonAction {
                IslandPillButton(title: buttonTitle, style: .gray, action: buttonAction)
                    .padding(.top, 8)
            }
        }
        .frame(maxWidth: .infinity)
        .padding(.top, 168)
    }
}

// MARK: - 主题 / 应用启动台 / 番茄钟

struct IslandThemePage: View {
    @ObservedObject private var router = IslandSettingsRouter.shared

    var body: some View {
        VStack(alignment: .leading, spacing: 25) {
            IslandUnavailablePage(
                symbol: "paintpalette", tint: .purple, title: "主题还在制作中",
                message: "计划做四季、节日、随时令和跟随时间变化的岛体主题，现在岛体只有纯黑一种。圆角、阴影这些已有的外形设置先放在「外形与尺寸」里。",
                buttonTitle: "打开外形与尺寸"
            ) {
                router.go(to: .legacy(.advancedAppearance))
            }
        }
    }
}

/// 应用启动台：iMac 有自己的启动台，灵动岛里不再做一个；这一页只留入口
struct IslandLauncherPage: View {
    var body: some View {
        VStack(alignment: .leading, spacing: 25) {
            IslandLabeledSection("laptopcomputer", "灵动岛") {
                IslandCard {
                    IslandIconRow(
                        tile: IslandTile("square.grid.3x3.fill", tint: .teal, size: 26, radius: 7),
                        title: "用 iMac 的启动台",
                        subtitle: "搜应用、文件、命令和网页；按名字或拼音找，回车打开"
                    ) {
                        IslandPillButton(title: "打开启动台", systemImage: "arrow.up.forward.app", style: .gray) {
                            LauncherModule.shared.show()
                        }
                    }
                }
            }
        }
    }
}

struct IslandPomodoroPage: View {
    @ObservedObject private var router = IslandSettingsRouter.shared

    var body: some View {
        VStack(alignment: .leading, spacing: 25) {
            IslandUnavailablePage(
                symbol: "timer", tint: .tomato, title: "番茄钟还在制作中",
                message: "专注、短休、长休的循环，加任务和大计时，是接下来要做的。岛上现在已经有倒计时、秒表和闹钟。",
                buttonTitle: "查看计时器与闹钟"
            ) {
                router.go(to: .legacy(.pomodoroTimer))
            }
        }
    }
}

// MARK: - 文件暂存

struct IslandShelfPage: View {
    @ObservedObject private var router = IslandSettingsRouter.shared
    @Default(.dynamicShelf) private var enabled
    @Default(.openShelfByDefault) private var openOnDrop
    @Default(.expandedDragDetection) private var expandedDetection
    @Default(.copyOnDrag) private var copyOnDrag
    @Default(.allowMoveOnDrag) private var allowMove
    @Default(.autoRemoveShelfItems) private var autoRemove
    @Default(.enableShelfConversion) private var conversion
    @Default(.shelfConversionReplacesOriginalItem) private var replaceOriginal

    var body: some View {
        VStack(alignment: .leading, spacing: 25) {
            IslandSection("灵动岛", icon: "laptopcomputer", reset: IslandReset([.init(.dynamicShelf)])) {
                IslandIconRow(tile: IslandTile("tray.full", tint: .tan, size: 26, radius: 7), title: "在灵动岛显示", subtitle: "关闭后隐藏灵动岛上的暂存页，也不再接收拖入的文件") {
                    IslandToggle(isOn: $enabled, label: "在灵动岛显示")
                }
            }
            IslandSection("拖入与拖出", icon: "arrow.down.to.line", reset: IslandReset([
                .init(.openShelfByDefault), .init(.expandedDragDetection), .init(.copyOnDrag),
                .init(.allowMoveOnDrag), .init(.autoRemoveShelfItems),
            ])) {
                IslandToggleRow(title: "拖入文件后打开暂存页", isOn: $openOnDrop)
                IslandToggleRow(title: "扩大拖入的感应区", info: "拖着文件靠近刘海更大一片范围就算拖到", isOn: $expandedDetection)
                IslandToggleRow(title: "拖出时复制一份", info: "从暂存区拖出去的是副本，原文件留在原处；关掉它拖出去的才是移动", isOn: $copyOnDrag)
                IslandToggleRow(title: "拖出后移走原文件", info: "关掉时拖出去的文件原处还留着一份", isOn: $allowMove)
                IslandToggleRow(title: "拖出后从暂存区移除", isOn: $autoRemove)
            }
            IslandSection("转换格式", icon: "doc.badge.arrow.up", reset: IslandReset([.init(.enableShelfConversion), .init(.shelfConversionReplacesOriginalItem)])) {
                IslandToggleRow(title: "右键菜单里加「转换为」", info: "暂存区里的文件右键能转成它转得成的格式", isOn: $conversion)
                IslandToggleRow(title: "转换后替换原文件", isOn: $replaceOriginal, enabled: conversion)
            }
            IslandLabeledSection("square.and.arrow.up", "共享服务") {
                IslandCard {
                    IslandNavRow(tile: IslandTile("dot.radiowaves.left.and.right", tint: .green, size: 26, radius: 7), title: "共享服务与 LocalSend", subtitle: "选一个默认的共享服务，设置本机在 LocalSend 里的名字") {
                        router.go(to: .legacy(.shelfDetails))
                    }
                }
            }
        }
    }
}

// MARK: - 声音与设备

struct IslandSoundDevicesPage: View {
    @ObservedObject private var router = IslandSettingsRouter.shared
    @Default(.enablePerAppVolume) private var perAppVolume
    @Default(.showPerAppVolumeIcon) private var perAppIcon
    @Default(.showBluetoothDeviceConnections) private var bluetoothConnections
    @Default(.useCircularBluetoothBatteryIndicator) private var circularBattery
    @Default(.showBluetoothBatteryPercentageText) private var batteryText
    @Default(.showBluetoothDeviceNameMarquee) private var nameMarquee
    @Default(.showAirPodsListeningModeChanges) private var listeningMode
    @Default(.useColorCodedBatteryDisplay) private var colorCoded

    var body: some View {
        VStack(alignment: .leading, spacing: 25) {
            IslandSection("应用音量", icon: "speaker.wave.3", reset: IslandReset([.init(.enablePerAppVolume), .init(.showPerAppVolumeIcon)])) {
                IslandIconRow(tile: IslandTile("speaker.wave.2.fill", tint: .coral, size: 26, radius: 7), title: "列出最近发过声的应用", subtitle: "每个应用单独的音量和静音。第一次打开系统会问要不要录音（要靠它看谁在出声）") {
                    IslandToggle(isOn: $perAppVolume, label: "列出最近发过声的应用")
                }
                IslandIconRow(tile: IslandTile("chart.bar.fill", tint: .coral, size: 26, radius: 7), title: "单独设过音量的应用", subtitle: "刘海里留一个图标，滚动或拖它旁边的圆环调音量", enabled: perAppVolume) {
                    IslandToggle(isOn: $perAppIcon, label: "单独设过音量的应用")
                        .disabled(!perAppVolume)
                }
            }
            IslandSection("蓝牙音频设备", icon: "dot.radiowaves.left.and.right", reset: IslandReset([
                .init(.showBluetoothDeviceConnections), .init(.useCircularBluetoothBatteryIndicator),
                .init(.showBluetoothBatteryPercentageText), .init(.showBluetoothDeviceNameMarquee),
                .init(.showAirPodsListeningModeChanges),
            ])) {
                IslandIconRow(tile: IslandTile("headphones", tint: .sky, size: 26, radius: 7), title: "耳机与音箱的连接提示", subtitle: "连上、断开时从岛上掉出设备名和电量") {
                    IslandToggle(isOn: $bluetoothConnections, label: "耳机与音箱的连接提示")
                }
                IslandToggleRow(title: "环形电量指示", info: "电量画成一圈环，不是一根横条", isOn: $circularBattery, enabled: bluetoothConnections)
                IslandToggleRow(title: "提示里显示电量百分比", isOn: $batteryText, enabled: bluetoothConnections)
                IslandToggleRow(title: "设备名太长时滚动显示", isOn: $nameMarquee, enabled: bluetoothConnections)
                IslandToggleRow(title: "AirPods 切换聆听模式时提示", isOn: $listeningMode, enabled: bluetoothConnections)
            }
            IslandLabeledSection("battery.100percent", "更多") {
                IslandCard {
                    IslandNavRow(tile: IslandTile("speaker.wave.2.fill", tint: .coral, size: 26, radius: 7), title: "HUD 与屏幕提示", subtitle: "亮度、音量、键盘背光提示的样式和位置") {
                        router.go(to: .legacy(.hudAndOSD))
                    }
                    IslandNavRow(tile: IslandTile("person.crop.circle.badge.checkmark", tint: .sky, size: 26, radius: 7), title: "设备提示的样式", subtitle: "蓝牙 HUD 的图标样式、按电量着色") {
                        router.go(to: .legacy(.devicesDetails))
                    }
                    IslandNavRow(tile: IslandTile("battery.100percent", tint: .green, size: 26, radius: 7), title: "电池", subtitle: "刘海里的电池图标、百分比和低电量提示") {
                        router.go(to: .legacy(.battery))
                    }
                }
            }
        }
    }
}

// MARK: - 流光声域

struct IslandFlowSoundPage: View {
    @ObservedObject private var router = IslandSettingsRouter.shared
    @Default(.enableLyrics) private var enableLyrics
    @Default(.islandWingLyrics) private var wingLyrics
    @Default(.islandWingLyricSide) private var lyricSideRaw
    @Default(.enableRealTimeWaveform) private var realTimeWaveform
    @Default(.playerColorTinting) private var colorTinting
    @Default(.enableSneakPeek) private var sneakPeek

    var body: some View {
        VStack(alignment: .leading, spacing: 25) {
            banner
            IslandSection("歌词", icon: "music.quarternote.3", reset: IslandReset([.init(.enableLyrics), .init(.islandWingLyrics), .init(.islandWingLyricSide)])) {
                IslandToggleRow(title: "显示歌词", info: "展开态的播放器里显示逐字歌词；也是翅膀歌词的总开关", isOn: $enableLyrics)
                IslandToggleRow(title: "收起时翅膀显示当前一句", isOn: $wingLyrics, enabled: enableLyrics)
                IslandPopupRow(title: "歌词位置", selection: $lyricSideRaw, options: IslandWingLyricSide.allCases.map(\.rawValue), titles: { IslandWingLyricSide(rawValue: $0)?.title ?? $0 }, enabled: wingLyrics && enableLyrics)
            }
            IslandSection("收起态", icon: "waveform", reset: IslandReset([.init(.enableRealTimeWaveform), .init(.enableSneakPeek)])) {
                IslandToggleRow(title: "实时频谱", info: "刘海里跟着声音跳动的频谱", isOn: $realTimeWaveform)
                IslandToggleRow(title: "切歌时显示速览", info: "换歌后在刘海下面掉出歌名和歌手", isOn: $sneakPeek)
            }
            IslandSection("展开态", icon: "play.rectangle.on.rectangle", reset: IslandReset([.init(.playerColorTinting)])) {
                IslandToggleRow(title: "播放器用封面取色", isOn: $colorTinting)
                IslandNavRow(tile: IslandTile("slider.horizontal.3", tint: .magenta, size: 26, radius: 7), title: "右侧音频样式与全部音乐设置", subtitle: "音乐来源、可视化样式、波形进度条、随机与循环按钮") {
                    router.go(to: .legacy(.musicDetails))
                }

            }
        }
    }

    /// 顶上的横幅（对标 NookX 流光声域页顶上那条）：一段壁纸，贴顶是收起态的岛——
    /// 左边翅膀写着「歌词会显示在这里」，刘海里一块封面，右边隔开一段是频谱
    private var banner: some View {
        ZStack(alignment: .top) {
            IslandWallpaper()
            GeometryReader { proxy in
                let size = getClosedNotchSize(screen: nil)
                let notch = CGSize(width: size.width, height: size.height)
                let center = CGPoint(x: proxy.size.width / 2, y: 10)
                HStack(spacing: 0) {
                    UnevenRoundedRectangle(topLeadingRadius: 12, bottomLeadingRadius: 12, style: .continuous)
                        .fill(.black)
                        .frame(width: 190, height: 34)
                        .overlay {
                            HStack(spacing: 8) {
                                Text("歌词会显示在这里")
                                    .font(IslandTheme.Typography.rowStrong)
                                    .foregroundStyle(.white.opacity(0.92))
                                    .lineLimit(1)
                                Spacer(minLength: 0)
                                Image(systemName: "chart.bar.doc.horizontal")
                                    .font(.system(size: 11, weight: .semibold))
                                    .foregroundStyle(.white.opacity(0.8))
                            }
                            .padding(.horizontal, 14)
                        }
                    NotchShape(topCornerRadius: 0, bottomCornerRadius: 9)
                        .fill(.black)
                        .frame(width: notch.width, height: notch.height)
                        .overlay(alignment: .top) {
                            HStack(spacing: 6) {
                                IslandTile("music.note", tint: .indigo, size: 18, radius: 5)
                                Capsule().fill(.white.opacity(0.35)).frame(width: 46, height: 6)
                            }
                            .padding(.top, 8)
                        }
                }
                .frame(height: notch.height, alignment: .top)
                .position(x: center.x - notch.width / 2, y: center.y + notch.height / 2)
                // 右侧的频谱块
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .fill(.black)
                    .frame(width: 92, height: notch.height - 4)
                    .overlay {
                        HStack(spacing: 3) {
                            ForEach(0..<9, id: \.self) { index in
                                Capsule().fill(.white.opacity(0.55)).frame(width: 2.5, height: CGFloat(7 + (index * 5) % 13))
                            }
                        }
                    }
                    .position(x: center.x + notch.width / 2 + 30 + 46, y: center.y + (notch.height - 4) / 2)
            }
        }
        .frame(height: 96)
        .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
        .padding(.horizontal, -IslandTheme.Metric.cardBleed)
        .overlay(alignment: .bottomLeading) {
            Text("收起态预览")
                .font(IslandTheme.Typography.subtitle)
                .foregroundStyle(.white.opacity(0.85))
                .shadow(color: .black.opacity(0.5), radius: 3)
                .padding(10)
        }
    }
}

// MARK: - 实时活动

struct IslandRealtimePage: View {
    @ObservedObject private var router = IslandSettingsRouter.shared
    @Default(.careWaterEnabled) private var waterEnabled
    @Default(.careWaterInterval) private var waterInterval
    @Default(.careSedentaryEnabled) private var sedentaryEnabled
    @Default(.careSedentaryMinutes) private var sedentaryMinutes
    @Default(.careSleepEnabled) private var sleepEnabled
    @Default(.careSleepTime) private var sleepTime
    @Default(.careOffWorkEnabled) private var offWorkEnabled
    @Default(.careOffWorkTime) private var offWorkTime
    @Default(.islandNotificationPresentation) private var presentation
    @Default(.islandNotificationsEnabled) private var notificationsEnabled
    @Default(.islandNotificationDuration) private var duration
    @Default(.islandNotificationSound) private var sound
    @Default(.islandNotificationVolume) private var volume

    private static let intervals = [30, 45, 60, 90, 120]
    private static let sedentaryOptions = [30, 45, 60, 90]
    private static let sleepTimes = [22 * 60 + 30, 23 * 60, 23 * 60 + 30, 24 * 60]
    private static let offWorkTimes = [17 * 60 + 30, 18 * 60, 18 * 60 + 30, 19 * 60]
    private static let durations: [Double] = [4, 6, 8, 12]
    private static let sounds = ["", "Basso", "Blow", "Bottle", "Frog", "Funk", "Glass", "Hero", "Morse", "Ping", "Pop", "Purr", "Sosumi", "Submarine", "Tink"]

    var body: some View {
        VStack(alignment: .leading, spacing: 25) {
            careSection
            soundSection
            IslandLabeledSection("square.grid.2x2", "更多") {
                IslandCard {
                    IslandNavRow(tile: IslandTile("bolt.badge.clock", tint: .bronze, size: 26, radius: 7), title: "实时活动卡片", subtitle: "日历日程、提醒事项、计时、下载这些放进岛里的卡片各开不开") {
                        router.go(to: .legacy(.liveActivities))
                    }

                    IslandNavRow(tile: IslandTile("arrow.down.circle.fill", tint: .teal, size: 26, radius: 7), title: "下载进度", subtitle: "下载时在岛上显示进度") {
                        router.go(to: .legacy(.downloads))
                    }

                    IslandNavRow(tile: IslandTile("moon.fill", tint: .indigo, size: 26, radius: 7), title: "免打扰与全部提醒设置", subtitle: "免打扰时段、喝水目标、关怀的显示方式") {
                        router.go(to: .legacy(.remindersDetails))
                    }

                }
            }
        }
    }

    private var careSection: some View {
        IslandSection("日常关怀", icon: "cup.and.saucer.fill", reset: IslandReset([
            .init(.careWaterEnabled), .init(.careWaterInterval), .init(.careSedentaryEnabled), .init(.careSedentaryMinutes),
            .init(.careSleepEnabled), .init(.careSleepTime), .init(.careOffWorkEnabled), .init(.careOffWorkTime),
            .init(.islandNotificationPresentation),
        ])) {
            IslandCareRow(
                tile: IslandTile("cup.and.saucer.fill", tint: .sky, size: 26, radius: 7), title: "喝水",
                subtitle: "隔一阵子提醒一次；时段和每日目标在「关怀提醒与免打扰」里", isOn: $waterEnabled,
                picker: { IslandMenuPicker(title: "喝水间隔", selection: $waterInterval, options: Self.withCurrent(Self.intervals, current: waterInterval), label: { "\($0) 分钟" }, width: 110)
 }            )
            IslandCareRow(
                tile: IslandTile("chair.lounge.fill", tint: .green, size: 26, radius: 7), title: "久坐",
                subtitle: "坐久了提醒起来活动；离开 3 分钟算活动过", isOn: $sedentaryEnabled,
                picker: { IslandMenuPicker(title: "久坐间隔", selection: $sedentaryMinutes, options: Self.withCurrent(Self.sedentaryOptions, current: sedentaryMinutes), label: { "\($0) 分钟" }, width: 110)
 }            )
            IslandCareRow(
                tile: IslandTile("moon.zzz.fill", tint: .indigo, size: 26, radius: 7), title: "睡觉",
                subtitle: "到点提醒该睡了", isOn: $sleepEnabled,
                picker: { IslandMenuPicker(title: "入睡时间", selection: $sleepTime, options: Self.withCurrent(Self.sleepTimes, current: sleepTime), label: Self.clock, width: 110)
 }            )
            IslandCareRow(
                tile: IslandTile("briefcase.fill", tint: .amber, size: 26, radius: 7), title: "下班倒计时",
                subtitle: "下班前开始倒数，收起态的翅膀上显示还剩多久", isOn: $offWorkEnabled,
                picker: { IslandMenuPicker(title: "下班时间", selection: $offWorkTime, options: Self.withCurrent(Self.offWorkTimes, current: offWorkTime), label: Self.clock, width: 110)
 }            )
            IslandPopupRow(title: "关怀显示方式", selection: $presentation, options: IslandNotification.Presentation.allCases, titles: { $0.title })
        }
    }

    private var soundSection: some View {
        IslandSection("通知与声音", icon: "bell.fill", reset: IslandReset([
            .init(.islandNotificationsEnabled), .init(.islandNotificationDuration), .init(.islandNotificationSound), .init(.islandNotificationVolume),
        ])) {
            IslandToggleRow(title: "通知总开关", info: "关掉后所有通知都不出（计时结束这类照常）", isOn: $notificationsEnabled)
            IslandPopupRow(title: "通知停留", selection: $duration, options: Self.durations, titles: { "\(Int($0)) 秒" }, enabled: notificationsEnabled)
            IslandPopupRow(title: "提示音", selection: $sound, options: Self.sounds, titles: { $0.isEmpty ? "不出声" : $0 }, enabled: notificationsEnabled)
            IslandSliderRow(title: "提示音音量", value: $volume, range: 0...1, step: 0.05, enabled: notificationsEnabled && !sound.isEmpty) { "\(Int($0 * 100))%" }
        }
    }

    /// 旧页里能用选择器挑任意值：新页的弹出块除了固定几档，把现在设的那个也列进去，不然设过的值回不去
    private static func withCurrent(_ options: [Int], current: Int) -> [Int] {
        Array(Set(options + [current])).sorted()
    }

    private static func clock(_ minutes: Int) -> String {
        let total = minutes % (24 * 60)
        return String(format: "%02d:%02d", total / 60, total % 60)
    }
}

/// 关怀的一项：磁贴 + 名字 + 说明，右边是间隔 / 时间的弹出块（开着时才出来）和开关。
/// 单独成一个视图，别让整页的泛型嵌得太深（太深了 SwiftUI 实例化类型时会爆栈）
private struct IslandCareRow<Picker: View>: View {
    let tile: IslandTile
    let title: String
    let subtitle: String
    @Binding var isOn: Bool
    @ViewBuilder let picker: () -> Picker

    init(tile: IslandTile, title: String, subtitle: String, isOn: Binding<Bool>, @ViewBuilder picker: @escaping () -> Picker) {
        self.tile = tile
        self.title = title
        self.subtitle = subtitle
        self._isOn = isOn
        self.picker = picker
    }

    var body: some View {
        IslandIconRow(tile: tile, title: title, subtitle: subtitle) {
            if isOn {
                picker().padding(.trailing, 4)
            }
            IslandToggle(isOn: $isOn, label: title)
        }
    }
}

extension IslandNotification.Presentation {
    var title: String {
        switch self {
        case .capsule: "胶囊"
        case .card: "卡片"
        case .wings: "刘海两侧"
        }
    }
}

// MARK: - 功能增强

/// 岛上其余的组件：每一样一段列表，点进去是它自己的设置页
struct IslandEnhancementsPage: View {
    @ObservedObject private var router = IslandSettingsRouter.shared

    private let groups: [(title: String, icon: String, rows: [(page: IslandLegacyPage, subtitle: String)])] = [
        ("控制与提示", "speaker.wave.2.fill", [
            (.hudAndOSD, "亮度、音量、键盘背光提示的样式和位置"),
            (.screenAssistant, "鼠标推到屏幕边角弹出的快捷面板"),
        ]),
        ("小组件", "square.grid.2x2", [
            (.calendar, "日程、提醒事项和周视图"),
            (.timer, "倒计时、秒表、闹钟和预设"),
            (.notes, "贴在岛上的笔记和清单"),
            (.battery, "电池图标、百分比和低电量提示"),
        ]),
        ("显示与锁屏", "lock.display", [
            (.lockScreen, "锁屏上的时钟、天气、媒体卡片和计时"),
            (.extensions, "BetterDisplay、Lunar 这类外接屏工具的联动"),
        ]),
        ("外观", "paintpalette", [
            (.advancedAppearance, "圆角、阴影、岛体颜色、尺寸与空闲动画"),
        ]),
    ]

    var body: some View {
        VStack(alignment: .leading, spacing: 25) {
            ForEach(Array(groups.enumerated()), id: \.offset) { _, group in
                IslandLabeledSection(group.icon, group.title) {
                    IslandCard {
                        ForEach(Array(group.rows.enumerated()), id: \.offset) { index, row in
                            IslandNavRow(tile: row.page.tile, title: row.page.title, subtitle: row.subtitle) {
                                router.go(to: .legacy(row.page))
                            }

                        }
                    }
                }
            }
        }
    }
}

// MARK: - 快捷键与手势

struct IslandKeysGesturesPage: View {
    @Default(.enableShortcuts) private var enableShortcuts
    @Default(.enableTimerFeature) private var enableTimerFeature
    @Default(.openNotchOnHover) private var openOnHover
    @Default(.enableGestures) private var enableGestures
    @Default(.closeGestureEnabled) private var closeGesture
    @Default(.gestureSensitivity) private var sensitivity
    @Default(.enableHorizontalMusicGestures) private var horizontalMusic
    @Default(.musicGestureBehavior) private var skipBehavior
    @Default(.reverseSwipeGestures) private var reverseSwipe
    @Default(.reverseScrollGestures) private var reverseScroll
    @Default(.swipeBetweenTabs) private var swipeTabs
    @Default(.arrowKeySeekEnabled) private var arrowSeek

    var body: some View {
        VStack(alignment: .leading, spacing: 25) {
            IslandSection("快捷键", icon: "keyboard.fill", reset: IslandReset([.init(.enableShortcuts)])) {
                IslandToggleRow(title: "启用全局快捷键", info: "关掉后下面这些快捷键都不生效，鼠标和手势照常", isOn: $enableShortcuts)
                recorderRow("切换刘海展开", .toggleNotchOpen, info: "在任何 app 里按它都能展开或收起灵动岛")
                recorderRow("显示 / 隐藏速览", .toggleSneakPeek, info: "刘海下面掉出正在播放的歌名")
                recorderRow("开始演示计时器", .startDemoTimer, info: "起一个 5 分钟的计时，用来看计时卡片的样子", enabled: enableTimerFeature)
                recorderRow("屏幕助手", .screenAssistantPanel, info: "打开屏幕助手面板")
                recorderRow("调低键盘背光", .decreaseBacklight)
                recorderRow("调高键盘背光", .increaseBacklight)
            }
            gesturesSection
        }
    }

    private func recorderRow(_ title: String, _ name: KeyboardShortcuts.Name, info: String? = nil, enabled: Bool = true) -> some View {
        IslandInlineRow(title: title, info: info, enabled: enableShortcuts && enabled) {
            KeyboardShortcuts.Recorder(for: name)
                .disabled(!enableShortcuts || !enabled)
        }
    }

    private var sensitivityStep: Binding<Int> {
        Binding(
            get: { Self.sensitivities.min { abs(CGFloat($0) - sensitivity) < abs(CGFloat($1) - sensitivity) } ?? 200 },
            set: { sensitivity = CGFloat($0) }
        )
    }

    private static let sensitivities = [100, 200, 300]

    private var gesturesSection: some View {
        IslandSection("手势", icon: "hand.draw.fill", reset: IslandReset([
            .init(.enableGestures), .init(.closeGestureEnabled), .init(.gestureSensitivity), .init(.enableHorizontalMusicGestures),
            .init(.musicGestureBehavior), .init(.reverseSwipeGestures), .init(.reverseScrollGestures), .init(.swipeBetweenTabs),
            .init(.arrowKeySeekEnabled),
        ])) {
            // 悬停展开关着时只能靠手势展开，所以那会儿手势锁死在开（和上游一致）
            IslandToggleRow(title: "启用手势", info: "在刘海上滑动来展开、收起和切歌；悬停展开关着时它不能关", isOn: $enableGestures, enabled: openOnHover)
            IslandToggleRow(title: "捏合收起", isOn: $closeGesture, enabled: enableGestures)
            IslandSegmentRow(title: "手势灵敏度", selection: sensitivityStep, options: Self.sensitivities, titles: { $0 == 100 ? "高" : $0 == 200 ? "中" : "低" }, enabled: enableGestures)
            IslandToggleRow(title: "在刘海上左右滑动切歌", isOn: $horizontalMusic, enabled: enableGestures)
            IslandPopupRow(title: "滑动一次走多远", selection: $skipBehavior, options: MusicSkipBehavior.allCases, titles: { $0 == .track ? "换一首" : "快进 10 秒" }, enabled: enableGestures && horizontalMusic)
            IslandToggleRow(title: "反转滑动方向", isOn: $reverseSwipe, enabled: enableGestures && horizontalMusic)
            IslandToggleRow(title: "反转滚动方向", info: "上下滑动展开 / 收起的方向反过来", isOn: $reverseScroll, enabled: enableGestures)
            IslandToggleRow(title: "展开后左右滑动切页签", isOn: $swipeTabs, enabled: enableGestures)
            IslandToggleRow(title: "方向键快进快退", isOn: $arrowSeek)
        }
    }
}

// MARK: - 通用设置

struct IslandGeneralPage: View {
    @ObservedObject private var router = IslandSettingsRouter.shared
    @Default(.islandSettingsWindowOpaque) private var windowOpaque
    @Default(.islandSettingsWindowFog) private var windowFog
    @Default(.hideDynamicIslandFromScreenCapture) private var hideFromCapture
    @Default(.showOnAllDisplays) private var showOnAllDisplays
    @Default(.showNetworkStatusHUD) private var networkStatus
    @Default(.enableMinimalisticUI) private var minimalistic

    var body: some View {
        VStack(alignment: .leading, spacing: 25) {
            IslandLabeledSection("macwindow", "窗口外观") {
                IslandCard {
                    // 磁贴行下面再跟一条通栏的滑杆（NookX 的「窗口雾层」行就是这个样子）
                    VStack(alignment: .leading, spacing: 0) {
                        IslandIconRow(tile: IslandTile("drop.fill", tint: .aqua, size: 26, radius: 7), title: "窗口雾层", subtitle: "越高越实，越低越透") {
                            Text("\(Int(windowFog * 100))%")
                                .font(IslandTheme.Typography.rowStrong)
                                .foregroundStyle(IslandTheme.Palette.text)
                                .padding(.trailing, 4)
                        }
                        IslandSlider(value: $windowFog, range: 0...1, step: 0.05, label: "窗口雾层", accessibilityText: "窗口雾层 \(Int(windowFog * 100))%")
                            .padding(.horizontal, 1)
                            .padding(.bottom, IslandTheme.Metric.rowPadding)
                            .allowsHitTesting(!windowOpaque)
                            .opacity(windowOpaque ? 0.4 : 1)
                    }
                    IslandToggleRow(title: "不透明背景", info: "主窗口用纯色背景，不要雾层", isOn: $windowOpaque)
                }
            }
            IslandSection("灵动岛", icon: "laptopcomputer", reset: IslandReset([
                .init(.hideDynamicIslandFromScreenCapture),
                .init(.automaticallySwitchDisplay) {
                    DispatchQueue.main.async {
                        NotificationCenter.default.post(name: Notification.Name.automaticallySwitchDisplayChanged, object: nil)
                    }
                },
                .init(.showNetworkStatusHUD),
                .init(.enableMinimalisticUI),
            ])) {
                IslandToggleRow(title: "截图与录屏时隐藏", info: "灵动岛不出现在截图和屏幕录制里", isOn: $hideFromCapture)
                IslandToggleRow(title: "岛跟着主屏走", info: "把外接屏设成主屏后，岛挪到那一块；「所有屏幕」都显示时无效", isOn: IslandSettingBindings.followsMainDisplay, enabled: !showOnAllDisplays)
                IslandToggleRow(title: "刘海里显示网络状态", info: "断网、换了网络时提示", isOn: $networkStatus)
                IslandToggleRow(title: "极简界面", info: "展开后只有播放器，没有页签、小组件和翅膀", isOn: IslandSettingBindings.minimalisticUI)
            }
            IslandLabeledSection("gearshape", "更多") {
                IslandCard {
                    IslandNavRow(tile: IslandTile("gearshape", tint: .gray, size: 26, radius: 7), title: "全部通用设置", subtitle: "指定一块屏、刘海的高度与宽度、菜单栏图标、保持唤醒") {
                        router.go(to: .legacy(.generalDetails))
                    }
                }
            }
            Text("开机启动、界面语言、托盘图标这些是 iMac 整个 app 的设置，在 iMac 设置中心的「通用」里。")
                .font(IslandTheme.Typography.subtitle)
                .foregroundStyle(IslandTheme.Palette.secondaryText)
                .fixedSize(horizontal: false, vertical: true)
        }
    }
}

extension Defaults.Keys {
    /// 灵动岛主窗口用纯色背景（关掉就是雾层）
    static let islandSettingsWindowOpaque = Key<Bool>("island.settings.windowOpaque", default: false)
    /// 雾层有多实：0 全透，1 全实
    static let islandSettingsWindowFog = Key<Double>("island.settings.windowFog", default: 0.35)
}

// MARK: - 帮助与排查

struct IslandHelpPage: View {
    @ObservedObject private var router = IslandSettingsRouter.shared

    private static let versionText: String = {
        let info = Bundle.main.infoDictionary
        return "v\(info?["CFBundleShortVersionString"] as? String ?? "") (\(info?["CFBundleVersion"] as? String ?? ""))"
    }()

    var body: some View {
        VStack(alignment: .leading, spacing: 25) {
            IslandLabeledSection("checkmark.circle", "运行状态") {
                IslandCard {
                    statusRow("辅助功能", subtitle: "量菜单栏给翅膀让位、手势要它", granted: AXIsProcessTrusted())
                    statusRow("屏幕录制", subtitle: "截图录屏时隐藏灵动岛要它", granted: CGPreflightScreenCaptureAccess())
                    IslandNavRow(tile: IslandTile("lock.shield.fill", tint: .green, size: 26, radius: 7), title: "权限管理", subtitle: "辅助功能、屏幕录制、通知、日历与提醒事项") {
                        ModuleSettingsShortcut.open(moduleID: "imac.permissions")
                    }

                }
            }
            IslandLabeledSection("bubble.left.and.bubble.right", "反馈与支持") {
                IslandCard {
                    IslandNavRow(tile: IslandTile("questionmark.bubble.fill", tint: .sky, size: 26, radius: 7), title: "问题反馈", subtitle: "告诉我们问题或建议") {
                        IslandLinks.open(IslandLinks.issues)
                    }

                    IslandNavRow(tile: IslandTile("book.fill", tint: .mint, size: 26, radius: 7), title: "重新查看引导", subtitle: "灵动岛能做什么，一步一步看") {
                        router.go(to: .page(.guide))
                    }

                }
            }
            IslandLabeledSection("info.circle", "关于") {
                IslandCard {
                    IslandIconRow(tile: IslandTile("house.fill", tint: .blue, size: 26, radius: 7), title: "iMac", subtitle: "\(Self.versionText) · 为 Mac 刘海打造的灵动岛") {
                        EmptyView()
                    }

                    IslandNavRow(tile: IslandTile("curlybraces.square.fill", tint: .purple, size: 26, radius: 7), title: "开源许可", subtitle: "灵动岛的内核来自开源的 Atoll（GPL-3.0）") {
                        IslandLinks.open(IslandLinks.atoll)
                    }

                    IslandNavRow(tile: IslandTile("chevron.left.forwardslash.chevron.right", tint: .gray, size: 26, radius: 7), title: "iMac 的源码", subtitle: "github.com/iTophua/i-mac") {
                        IslandLinks.open(IslandLinks.repository)
                    }

                }
            }
            Text("灵动岛内核 © Atoll Contributors，按 GPL-3.0 使用。")
                .font(IslandTheme.Typography.subtitle)
                .foregroundStyle(IslandTheme.Palette.secondaryText)
                .padding(.leading, 6)
        }
    }

    private func statusRow(_ title: String, subtitle: String, granted: Bool) -> some View {
        HStack(spacing: 13) {
            IslandTile(granted ? "checkmark" : "exclamationmark", tint: granted ? .green : .tomato, size: 26, radius: 7)
            Text(title)
                .font(IslandTheme.Typography.rowStrong)
                .foregroundStyle(IslandTheme.Palette.text)
            Spacer(minLength: 8)
            HStack(spacing: 5) {
                Circle().fill(granted ? Color(islandHex: 0x34C759) : Color(islandHex: 0x8E8E8E)).frame(width: 6, height: 6)
                Text(granted ? "已授权" : "未授权")
                    .font(IslandTheme.Typography.subtitle)
                    .foregroundStyle(IslandTheme.Palette.secondaryText)
            }
        }
        .padding(.leading, 1)
        .frame(minHeight: IslandTheme.Metric.iconRowHeight)
        .islandRowAnchor(alwaysSeparatedBelow: true)
        .help(subtitle)
    }
}

// MARK: - 新手引导

struct IslandGuidePage: View {
    @ObservedObject private var router = IslandSettingsRouter.shared

    private struct Step: Identifiable {
        let id: Int
        let title: String
        let text: String
        let button: String
        let action: () -> Void
    }

    private var steps: [Step] {
        [
            Step(id: 1, title: "移到刘海，展开灵动岛", text: "鼠标停在刘海上就会展开，移开或按 Esc 收起。也可以改成点一下才展开。", button: "调整展开方式") {
                router.go(to: .page(.dashboard))
                highlight(.dashboard, "灵动岛展开模式")
            },
            Step(id: 2, title: "在刘海的翅膀上一眼看到要紧的数", text: "收起时两侧能长出翅膀：网速、电量、天气、日历、今日进度，选哪几个放上去由你定。", button: "选择常驻图标") {
                router.go(to: .page(.dashboard))
                highlight(.dashboard, "常驻图标显示")
            },
            Step(id: 3, title: "把文件拖到刘海", text: "拖着文件靠近刘海，松手就暂存在岛上，要的时候再拖出来。", button: "前往文件暂存") {
                router.go(to: .page(.fileShelf))
            },
            Step(id: 4, title: "音乐与歌词，就在刘海", text: "放着歌的时候刘海里是封面、歌名和频谱，翅膀上一句一句换歌词。", button: "前往流光声域") {
                router.go(to: .page(.flowSound))
            },
            Step(id: 5, title: "喝水、久坐、该睡了，它会提醒你", text: "提醒从岛的下边缘掉出来，几秒后自己收回去；不想被打扰有免打扰。", button: "前往实时活动") {
                router.go(to: .page(.realtime))
            },
            Step(id: 6, title: "日历、计时、笔记都住在岛上", text: "展开后一页一页切换：日历天气、倒计时、秒表、闹钟、笔记、电池。", button: "前往功能增强") {
                router.go(to: .page(.enhancements))
            },
            Step(id: 7, title: "右键刘海，常用开关随手就有", text: "展开方式、多屏显示、全屏时隐藏、常驻图标，不用进设置。", button: "查看主页") {
                router.go(to: .page(.dashboard))
            },
            Step(id: 8, title: "快捷键和手势", text: "在任何 app 里按 ⌘⇧I 展开或收起；在刘海上左右滑动切歌。", button: "前往快捷键与手势") {
                router.go(to: .page(.keysGestures))
            },
        ]
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            ForEach(steps) { step in
                HStack(alignment: .top, spacing: 22) {
                    illustration(index: step.id)
                        .frame(width: 236, height: 144)
                    VStack(alignment: .leading, spacing: 8) {
                        Text("第 \(step.id) 步")
                            .font(IslandTheme.Typography.subtitle)
                            .foregroundStyle(IslandTheme.Palette.secondaryText)
                        Text(step.title)
                            .font(.system(size: 15, weight: .bold))
                            .foregroundStyle(IslandTheme.Palette.text)
                            .fixedSize(horizontal: false, vertical: true)
                        Text(step.text)
                            .font(IslandTheme.Typography.row)
                            .foregroundStyle(IslandTheme.Palette.secondaryText)
                            .fixedSize(horizontal: false, vertical: true)
                        IslandPillButton(title: step.button, style: .gray, action: step.action)
                            .padding(.top, 2)
                    }
                    Spacer(minLength: 0)
                }
                .padding(16)
                .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(IslandTheme.Palette.card))
                .padding(.horizontal, -IslandTheme.Metric.cardBleed)
            }
        }
    }

    private func highlight(_ page: IslandPage, _ title: String) {
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) {
            IslandHighlight.shared.highlight(owner: page, title: title)
        }
    }

    /// 左边的演示区：一小块「桌面」，贴顶一个黑的刘海
    private func illustration(index: Int) -> some View {
        ZStack(alignment: .top) {
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .fill(Color(islandHex: 0xF2F2F0))
                .overlay {
                    Canvas { context, size in
                        var y: CGFloat = 18
                        var row = 0
                        while y < size.height - 8 {
                            var x: CGFloat = CGFloat(14 + (row % 2) * 4)
                            while x < size.width - 10 {
                                context.fill(Path(ellipseIn: CGRect(x: x, y: y, width: 1.6, height: 1.6)), with: .color(Color(islandHex: 0xC9CCD0)))
                                x += 9
                            }
                            y += 9
                            row += 1
                        }
                    }
                    .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                }
            Group {
                switch index {
                case 1, 7: NotchShape(topCornerRadius: 0, bottomCornerRadius: 10).fill(.black).frame(width: 96, height: 28).padding(.top, 10)
                case 2:
                    HStack(spacing: 3) {
                        Capsule().fill(.black).frame(width: 62, height: 20)
                        NotchShape(topCornerRadius: 0, bottomCornerRadius: 8).fill(.black).frame(width: 96, height: 28)
                        Capsule().fill(.black).frame(width: 62, height: 20)
                    }
                    .padding(.top, 10)
                case 3:
                    HStack(spacing: 4) {
                        Capsule().fill(.black).frame(width: 150, height: 26)
                        Capsule().fill(.black).frame(width: 46, height: 20)
                    }
                    .padding(.top, 11)
                case 4:
                    HStack(spacing: 3) {
                        IslandTile("music.note", tint: .indigo, size: 20, radius: 6)
                        Capsule().fill(.black).frame(width: 60, height: 20)
                        ForEach(0..<6, id: \.self) { index in
                            Capsule().fill(.black).frame(width: 2.5, height: CGFloat(8 + (index * 5) % 12))
                        }
                        Capsule().fill(.black).frame(width: 84, height: 24)
                    }
                    .padding(.top, 12)
                case 5: NotchShape(topCornerRadius: 0, bottomCornerRadius: 10).fill(.black).frame(width: 96, height: 28).padding(.top, 10).overlay(alignment: .bottom) {
                        Capsule().fill(.black).frame(width: 76, height: 18).offset(y: 16)
                            .overlay(Text("该喝水了").font(.system(size: 9)).foregroundStyle(.white))
                    }
                case 6:
                    RoundedRectangle(cornerRadius: 12, style: .continuous).fill(.black).frame(width: 208, height: 62).padding(.top, 10)
                        .overlay {
                            HStack(spacing: 6) {
                                ForEach(0..<3, id: \.self) { index in
                                    RoundedRectangle(cornerRadius: 6).fill(Color.white.opacity(0.12)).frame(width: 56, height: 38)
                                        .overlay(alignment: .bottom) {
                                            Capsule().fill(Color.white.opacity(index == 0 ? 0.6 : 0.25)).frame(width: 26, height: 4).padding(.bottom, 5)
                                        }
                                }
                            }
                        }
                default: NotchShape(topCornerRadius: 0, bottomCornerRadius: 10).fill(.black).frame(width: 96, height: 28).padding(.top, 10)
                }
            }
        }
        .accessibilityHidden(true)
    }
}

// MARK: - 搜索索引（新式的行）

/// 每一行：在哪一页、标题和页里那一行的标题一字不差（高亮靠它找）、还能按什么搜
enum IslandPageSearchEntries {
    static let entries: [IslandSearchEntry] = [
        // 主页
        .init(owner: .dashboard, legacy: nil, title: "灵动岛形态", keywords: ["形态", "刘海", "胶囊", "悬浮", "外接屏", "shape"], rowTitle: nil),
        .init(owner: .dashboard, legacy: nil, title: "更多外形设置", keywords: ["外形", "圆角", "阴影", "尺寸", "外观"], rowTitle: nil),
        .init(owner: .dashboard, legacy: nil, title: "灵动岛显示策略", keywords: ["多屏", "所有屏幕", "显示器", "外接屏", "display"], rowTitle: nil),
        .init(owner: .dashboard, legacy: nil, title: "全屏时隐藏", keywords: ["全屏", "隐藏", "fullscreen", "视频"], rowTitle: nil),
        .init(owner: .dashboard, legacy: nil, title: "灵动岛展开模式", keywords: ["悬停", "悬浮", "点击", "展开", "hover", "click"], rowTitle: nil),
        .init(owner: .dashboard, legacy: nil, title: "悬停触发延迟", keywords: ["延迟", "悬停", "hover", "秒"], rowTitle: nil),
        .init(owner: .dashboard, legacy: nil, title: "移出后保持展开", keywords: ["保持展开", "小锁", "固定", "expand"], rowTitle: nil),
        .init(owner: .dashboard, legacy: nil, title: "展开 / 收起快捷键", keywords: ["快捷键", "展开", "收起", "hotkey"], rowTitle: nil),
        .init(owner: .dashboard, legacy: nil, title: "显示固定展开按钮", keywords: ["小锁", "固定展开", "锁", "lock"], rowTitle: nil),
        .init(owner: .dashboard, legacy: nil, title: "展开 / 收缩速度", keywords: ["速度", "动画", "快", "慢", "animation"], rowTitle: nil),
        .init(owner: .dashboard, legacy: nil, title: "触控板震动反馈", keywords: ["震动", "触控板", "反馈", "haptic"], rowTitle: nil),
        .init(owner: .dashboard, legacy: nil, title: "常驻图标显示", keywords: ["常驻图标", "翅膀", "图标", "网速", "电量", "resident"], rowTitle: nil),
        .init(owner: .dashboard, legacy: nil, title: "播放时显示当前歌词", keywords: ["歌词", "翅膀", "音乐", "lyric"], rowTitle: nil),
        .init(owner: .dashboard, legacy: nil, title: "歌词位置", keywords: ["歌词", "位置", "左侧", "右侧", "lyric"], rowTitle: nil),
        .init(owner: .dashboard, legacy: nil, title: "前台应用联动", keywords: ["前台应用", "应用名", "frontmost", "联动"], rowTitle: nil),
        // 文件暂存
        .init(owner: .fileShelf, legacy: nil, title: "在灵动岛显示", keywords: ["文件暂存", "暂存", "shelf", "拖文件"], rowTitle: nil),
        .init(owner: .fileShelf, legacy: nil, title: "拖入文件后打开暂存页", keywords: ["暂存", "拖入", "展开"], rowTitle: nil),
        .init(owner: .fileShelf, legacy: nil, title: "扩大拖入的感应区", keywords: ["暂存", "感应", "拖入"], rowTitle: nil),
        .init(owner: .fileShelf, legacy: nil, title: "拖出时复制一份", keywords: ["暂存", "复制", "拖出", "copy"], rowTitle: nil),
        .init(owner: .fileShelf, legacy: nil, title: "拖出后从暂存区移除", keywords: ["暂存", "移除", "拖出"], rowTitle: nil),
        .init(owner: .fileShelf, legacy: nil, title: "右键菜单里加「转换为」", keywords: ["转换", "格式", "convert"], rowTitle: nil),
        // 声音与设备
        .init(owner: .soundDevices, legacy: nil, title: "列出最近发过声的应用", keywords: ["应用音量", "音量", "静音", "volume"], rowTitle: nil),
        .init(owner: .soundDevices, legacy: nil, title: "耳机与音箱的连接提示", keywords: ["蓝牙", "耳机", "音箱", "airpods", "bluetooth"], rowTitle: nil),
        .init(owner: .soundDevices, legacy: nil, title: "环形电量指示", keywords: ["蓝牙", "电量", "环形"], rowTitle: nil),
        .init(owner: .soundDevices, legacy: nil, title: "HUD 与屏幕提示", keywords: ["hud", "osd", "亮度", "音量", "提示"], rowTitle: nil),
        // 流光声域
        .init(owner: .flowSound, legacy: nil, title: "显示歌词", keywords: ["歌词", "音乐", "lyrics"], rowTitle: nil),
        .init(owner: .flowSound, legacy: nil, title: "收起时翅膀显示当前一句", keywords: ["歌词", "翅膀", "收起"], rowTitle: nil),
        .init(owner: .flowSound, legacy: nil, title: "实时频谱", keywords: ["频谱", "波形", "音乐", "visualizer", "spectrum"], rowTitle: nil),
        .init(owner: .flowSound, legacy: nil, title: "切歌时显示速览", keywords: ["切歌", "速览", "sneak peek"], rowTitle: nil),
        .init(owner: .flowSound, legacy: nil, title: "播放器用封面取色", keywords: ["封面", "取色", "颜色", "播放器"], rowTitle: nil),
        .init(owner: .flowSound, legacy: nil, title: "右侧音频样式与全部音乐设置", keywords: ["音乐", "音频样式", "可视化", "音乐来源"], rowTitle: nil),
        // 实时活动
        .init(owner: .realtime, legacy: nil, title: "喝水", keywords: ["喝水", "关怀", "提醒", "water"], rowTitle: nil),
        .init(owner: .realtime, legacy: nil, title: "久坐", keywords: ["久坐", "关怀", "提醒", "sedentary"], rowTitle: nil),
        .init(owner: .realtime, legacy: nil, title: "睡觉", keywords: ["睡觉", "入睡", "关怀", "提醒", "sleep"], rowTitle: nil),
        .init(owner: .realtime, legacy: nil, title: "下班倒计时", keywords: ["下班", "倒计时", "关怀", "off work"], rowTitle: nil),
        .init(owner: .realtime, legacy: nil, title: "关怀显示方式", keywords: ["关怀", "通知", "卡片", "胶囊"], rowTitle: nil),
        .init(owner: .realtime, legacy: nil, title: "通知总开关", keywords: ["通知", "实时活动", "notification"], rowTitle: nil),
        .init(owner: .realtime, legacy: nil, title: "提示音", keywords: ["通知", "提示音", "声音", "sound"], rowTitle: nil),
        .init(owner: .realtime, legacy: nil, title: "免打扰与全部提醒设置", keywords: ["免打扰", "提醒", "dnd"], rowTitle: nil),
        // 快捷键与手势
        .init(owner: .keysGestures, legacy: nil, title: "切换刘海展开", keywords: ["快捷键", "展开", "收起", "hotkey", "toggle"], rowTitle: nil),
        .init(owner: .keysGestures, legacy: nil, title: "启用全局快捷键", keywords: ["快捷键", "全局"], rowTitle: nil),
        .init(owner: .keysGestures, legacy: nil, title: "启用手势", keywords: ["手势", "触控板", "滑动", "gesture"], rowTitle: nil),
        .init(owner: .keysGestures, legacy: nil, title: "在刘海上左右滑动切歌", keywords: ["手势", "切歌", "滑动"], rowTitle: nil),
        // 通用
        .init(owner: .general, legacy: nil, title: "窗口雾层", keywords: ["窗口", "雾层", "透明", "背景"], rowTitle: nil),
        .init(owner: .general, legacy: nil, title: "不透明背景", keywords: ["窗口", "背景", "不透明"], rowTitle: nil),
        .init(owner: .general, legacy: nil, title: "截图与录屏时隐藏", keywords: ["截图", "录屏", "隐藏", "隐私"], rowTitle: nil),
        .init(owner: .general, legacy: nil, title: "岛跟着鼠标换屏", keywords: ["多屏", "换屏", "鼠标"], rowTitle: nil),
        .init(owner: .general, legacy: nil, title: "极简界面", keywords: ["极简", "界面", "minimalistic"], rowTitle: nil),
    ]
}
