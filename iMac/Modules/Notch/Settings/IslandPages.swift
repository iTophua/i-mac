import AppKit
import CoreLocation
import Defaults
import KeyboardShortcuts
import SwiftUI

// MARK: - 页面分发

/// 左栏某一页的内容（从某页点进去的子页在 IslandDetailContent 里）
struct IslandPageContent: View {
    let page: IslandPage

    var body: some View {
        switch page {
        case .dashboard: IslandHomePage()
        case .theme: IslandThemePage()
        case .appLauncher: IslandLauncherPage()
        case .fileShelf: IslandShelfPage()
        case .smartAI: IslandSmartAIPage()
        case .agents: IslandAgentPage()
        case .soundDevices: IslandSoundDevicesPage()
        case .flowSound: IslandFlowSoundPage()
        case .todo: IslandTodoPage()
        case .pomodoro: IslandPomodoroPage()
        case .quickLaunch:
            IslandUnavailablePage(
                symbol: "paperplane", tint: .purple, title: "快捷启动还在制作中",
                message: "在岛上摆一格一格的 app、文件夹和网页，点一下就打开。现在要开 app 可以用 iMac 的启动台。"
            )
        case .shortcuts: IslandShortcutsPage()
        case .realtime: IslandRealtimePage()
        case .enhancements: IslandEnhancementsPage()
        case .keysGestures: IslandKeysGesturesPage()
        case .general: IslandGeneralPage()
        case .help: IslandHelpPage()
        case .guide: IslandGuidePage()
        }
    }
}

/// 面板头部右上角的配件：多数页是「重置」，少数页是动作按钮
struct IslandPageActions: View {
    let route: IslandRoute
    let keys: [IslandResetKey]

    var body: some View {
        switch route {
        case .page(.appLauncher):
            IslandPillButton(title: "打开启动台", systemImage: "square.grid.3x3", style: .chrome) {
                LauncherModule.shared.show()
            }
        case .page(.help):
            HStack(spacing: 7) {
                IslandPillButton(title: "灵动岛速览", systemImage: "play.rectangle", style: .chrome) {
                    IslandSettingsRouter.shared.go(to: .page(.guide))
                }
                Rectangle().fill(IslandTheme.Palette.dotted).frame(width: 1.2, height: 16)
                IslandPillButton(title: "问题反馈", systemImage: "questionmark.bubble", style: .chrome) {
                    IslandLinks.open(IslandLinks.issues)
                }
            }
        case .page(.guide):
            HStack(spacing: 7) {
                IslandPillButton(title: "灵动岛速览", systemImage: "play.rectangle", style: .chrome) {
                    IslandSettingsRouter.shared.go(to: .page(.dashboard))
                }
                Rectangle().fill(IslandTheme.Palette.dotted).frame(width: 1.2, height: 16)
                IslandPillButton(title: "重新查看引导", systemImage: "sparkles", style: .chrome) {
                    IslandSettingsRouter.shared.scrollTopRequest += 1
                }
            }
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

// MARK: - 主题 / 应用启动台

/// 主题页：岛体主题（展开态背景，对标 NookX 的主题页）+「外形与尺寸」（上游外观页一行行搬来的）
struct IslandThemePage: View {
    var body: some View {
        VStack(alignment: .leading, spacing: 25) {
            IslandThemeSections()
            IslandAppearanceSections()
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

// 番茄钟页（IslandPomodoroPage）在 IslandPomodoroSections.swift 里；待办页（IslandTodoPage）在 IslandTodoSections.swift 里；
// 快捷指令页（IslandShortcutsPage）在 IslandShortcutsSections.swift 里

// MARK: - 文件暂存

/// 文件暂存页末尾：共享服务选哪一个（隔空投送 / LocalSend / 邮件 / 信息…，列表来自系统的共享服务）；
/// 选了 LocalSend 时下面跟它的设备选择器外观
struct IslandShelfShareSections: View {
    var body: some View {
        VStack(alignment: .leading, spacing: 25) {
            IslandShelfShareProviderSection()
            IslandLocalSendSections()
        }
    }
}

/// 共享服务。iMac 多出来的上游段，排在 NookX 有的三段和「转换格式」后面
struct IslandShelfShareProviderSection: View {
    @Default(.quickShareProvider) private var quickShareProvider
    @ObservedObject private var quickShareService = QuickShareService.shared

    /// 系统认得的共享服务里现在装了的那些；现在设的那个不在列表里时也列上，不然设过的值回不去
    private var providerIDs: [String] {
        var ids = quickShareService.availableProviders.map(\.id)
        if !quickShareProvider.isEmpty, !ids.contains(quickShareProvider) {
            ids.append(quickShareProvider)
        }
        return ids
    }

    var body: some View {
        IslandSection("共享服务", icon: "square.and.arrow.up", reset: IslandReset([.init(.quickShareProvider)])) {
            IslandIconRow(
                tile: IslandTile("square.and.arrow.up", tint: .purple, size: 26, radius: 7),
                title: "共享服务",
                subtitle: "暂存区里的文件点「共享」时用哪一个；选 LocalSend 的话，下面多出它设备选择器的外观"
            ) {
                IslandMenuPicker(
                    title: "共享服务",
                    selection: $quickShareProvider,
                    options: providerIDs,
                    label: { Self.title(of: $0) },
                    width: 200
                )
            }
        }
        // 上游打开旧设置页时顺手发现一遍系统里的共享服务（惰性的，不叫它列表里只有当前值）
        .task { QuickShareService.shared.ensureDiscovered() }
    }

    /// 常见的几个给中文名，别的照系统给的名字原样显示。文件暂存页签空态里那颗「选文件发送」的按钮也用它
    static func title(of id: String) -> String {
        switch id {
        case "AirDrop": "隔空投送"
        case "Mail": "邮件"
        case "Messages": "信息"
        case "Notes": "备忘录"
        case "Reminders": "提醒事项"
        case "Add to Safari Reading List": "加入 Safari 阅读列表"
        case "System Share Menu": "系统共享菜单"
        default: id
        }
    }
}

/// 上游「权限」那一节：没有「完全磁盘访问」、也没同时拿到「文稿」和「下载」文件夹的访问时，暂存开不了；
/// 只开了文件夹访问时，再提醒一句「完全磁盘访问」是给全局模式用的
private struct IslandShelfPermissionsSection: View {
    @ObservedObject private var folderAccess = ShelfFolderAccessPermissionStore.shared
    @ObservedObject private var fullDiskAccess = FullDiskAccessPermissionStore.shared

    var body: some View {
        let canEnableShelf = fullDiskAccess.isAuthorized || folderAccess.hasDocumentsAndDownloadsAccess
        if !canEnableShelf || !fullDiskAccess.isAuthorized {
            IslandLabeledSection("folder.badge.questionmark", "权限") {
                IslandCard {
                    if !canEnableShelf {
                        IslandInlineRow(title: "需要「文稿」和「下载」文件夹的访问权限", info: "暂存区要能读这两个文件夹里的文件；开了「完全磁盘访问」也可以") {
                            IslandPillButton(title: "请求访问") { folderAccess.requestAccessPrompt() }
                            IslandPillButton(title: "打开系统设置") { folderAccess.openSystemSettings() }
                        }
                    }
                    if !fullDiskAccess.isAuthorized {
                        IslandInlineRow(title: "「完全磁盘访问」用于全局模式", info: "没有它时暂存区只能读「文稿」和「下载」里的文件；开了才能从电脑上任何地方往岛上拖") {
                            IslandPillButton(title: "请求访问") { fullDiskAccess.requestAccessPrompt() }
                            IslandPillButton(title: "打开系统设置") { fullDiskAccess.openSystemSettings() }
                        }
                    }
                }
            }
        }
    }
}

/// 文件暂存页。段和行对着 NookX 的文件暂存页：灵动岛 → 拖入 → 整理，每一段里 NookX 有的行在前，iMac 多出来的
/// 上游行跟在它后面；整段都是上游的（转换格式、共享服务）排在最后。NookX 有、这里没有的不做假开关：
/// 整段「暂存井」（晃动唤出）、「整理」里的「自动清理」。
/// 没有权限时的「权限」段照旧放最前面（它是用得了暂存的前提）。每一段是一个独立的 struct
struct IslandShelfPage: View {
    var body: some View {
        VStack(alignment: .leading, spacing: 25) {
            IslandShelfPermissionsSection()
            IslandShelfIslandSection()
            IslandShelfDropSection()
            IslandShelfOrganizeSection()
            IslandShelfConversionSection()
            IslandShelfShareSections()
        }
    }
}

/// 「灵动岛」：暂存页在不在岛上。NookX 这一段只有这一行，字也照它
private struct IslandShelfIslandSection: View {
    @Default(.dynamicShelf) private var enabled
    @ObservedObject private var folderAccess = ShelfFolderAccessPermissionStore.shared
    @ObservedObject private var fullDiskAccess = FullDiskAccessPermissionStore.shared

    /// 上游：有「完全磁盘访问」，或者「文稿」「下载」两个文件夹都能读，暂存才开得了
    private var canEnableShelf: Bool {
        fullDiskAccess.isAuthorized || folderAccess.hasDocumentsAndDownloadsAccess
    }

    var body: some View {
        IslandSection("灵动岛", icon: "laptopcomputer", reset: IslandReset([.init(.dynamicShelf)])) {
            IslandIconRow(
                tile: IslandTile("tray.full", tint: .tan, size: 26, radius: 7),
                title: "在灵动岛显示",
                subtitle: "关闭后隐藏灵动岛上的暂存页，也不再接收拖入的文件",
                enabled: canEnableShelf
            ) {
                IslandToggle(isOn: $enabled, label: "在灵动岛显示")
            }
        }
    }
}

/// 「拖入」：段名照 NookX。前两行是 NookX 有的、管投放大厅（拖着文件靠近灵动岛时展开的那一屏：
/// 「拖入文件时展开」拖着文件靠近就展开，「拖入时显示快捷动作」管大厅右边隔空投送 / 压缩 / 转换格式
/// 三块显示不显示）；后面两行是上游的。「拖入文件后打开暂存页」管的是展开之后默认停在暂存页，
/// 不管拖近时展不展开，所以不借 NookX 那一行的叫法
private struct IslandShelfDropSection: View {
    @Default(.islandShelfDropExpands) private var dropExpands
    @Default(.islandShelfDropQuickActions) private var dropQuickActions
    @Default(.openShelfByDefault) private var openOnDrop
    @Default(.expandedDragDetection) private var expandedDetection

    var body: some View {
        IslandSection("拖入", icon: "arrow.down.to.line", reset: IslandReset([
            .init(.islandShelfDropExpands), .init(.islandShelfDropQuickActions),
            .init(.openShelfByDefault), .init(.expandedDragDetection),
        ])) {
            IslandIconRow(
                tile: IslandTile("rectangle.topthird.inset.filled", tint: .indigo, size: 26, radius: 7),
                title: "拖入文件时展开",
                subtitle: "拖着文件靠近灵动岛时展开成投放大厅；关掉后要把文件放到灵动岛上才进暂存"
            ) {
                IslandToggle(isOn: $dropExpands, label: "拖入文件时展开")
            }
            IslandIconRow(
                tile: IslandTile("square.grid.2x2", tint: .teal, size: 26, radius: 7),
                title: "拖入时显示快捷动作",
                subtitle: "投放大厅右边显示隔空投送、压缩、转换格式三块；关掉后只剩「放进暂存」",
                enabled: dropExpands
            ) {
                IslandToggle(isOn: $dropQuickActions, label: "拖入时显示快捷动作")
            }
            IslandIconRow(
                tile: IslandTile("tray.full.fill", tint: .blue, size: 26, radius: 7),
                title: "拖入文件后打开暂存页",
                subtitle: "暂存区里有文件时，展开灵动岛默认停在暂存页"
            ) {
                IslandToggle(isOn: $openOnDrop, label: "拖入文件后打开暂存页")
            }
            IslandIconRow(
                tile: IslandTile("circle.dashed.inset.filled", tint: .sky, size: 26, radius: 7),
                title: "扩大拖入的感应区",
                subtitle: "拖着文件靠近刘海更大一片范围就算拖到"
            ) {
                IslandToggle(isOn: $expandedDetection, label: "扩大拖入的感应区")
            }
        }
    }
}

/// 「整理」：拖出去以后怎么样。NookX 的「拖出后移除」打头，上游多出来的「拖出时复制一份」「拖出后移走原文件」跟在后面。
/// NookX 那一行说「按住 ⌥ 保留」，上游没有这个手势，副标题照实写
private struct IslandShelfOrganizeSection: View {
    @Default(.autoRemoveShelfItems) private var autoRemove
    @Default(.copyOnDrag) private var copyOnDrag
    @Default(.allowMoveOnDrag) private var allowMove

    var body: some View {
        IslandSection("整理", icon: "square.stack", reset: IslandReset([
            .init(.autoRemoveShelfItems), .init(.copyOnDrag), .init(.allowMoveOnDrag),
        ])) {
            IslandIconRow(
                tile: IslandTile("arrow.up.square.fill", tint: .green, size: 26, radius: 7),
                title: "拖出后移除",
                subtitle: "拖到别处后，这一项就从暂存区移除"
            ) {
                IslandToggle(isOn: $autoRemove, label: "拖出后移除")
            }
            IslandIconRow(
                tile: IslandTile("doc.on.doc", tint: .teal, size: 26, radius: 7),
                title: "拖出时复制一份",
                subtitle: "从暂存区拖出去的是副本，原文件留在原处；关掉它拖出去的才是移动"
            ) {
                IslandToggle(isOn: $copyOnDrag, label: "拖出时复制一份")
            }
            IslandIconRow(
                tile: IslandTile("rectangle.portrait.and.arrow.right", tint: .steel, size: 26, radius: 7),
                title: "拖出后移走原文件",
                subtitle: "关掉时拖出去的文件原处还留着一份"
            ) {
                IslandToggle(isOn: $allowMove, label: "拖出后移走原文件")
            }
        }
    }
}

/// 「转换格式」：暂存区里右键能转格式。NookX 没有单独的这一段（它的「转换格式」是投放大厅里的一块快捷动作；
/// iMac 大厅里那一块走的也是这里管的这个右键菜单）
private struct IslandShelfConversionSection: View {
    @Default(.enableShelfConversion) private var conversion
    @Default(.shelfConversionReplacesOriginalItem) private var replaceOriginal

    var body: some View {
        IslandSection("转换格式", icon: "doc.badge.arrow.up", reset: IslandReset([.init(.enableShelfConversion), .init(.shelfConversionReplacesOriginalItem)])) {
            IslandIconRow(
                tile: IslandTile("arrow.triangle.2.circlepath", tint: .amber, size: 26, radius: 7),
                title: "右键菜单里加「转换为」",
                subtitle: "暂存区里的文件右键能转成它转得成的格式"
            ) {
                IslandToggle(isOn: $conversion, label: "右键菜单里加「转换为」")
            }
            IslandIconRow(
                tile: IslandTile("doc.badge.gearshape", tint: .amber, size: 26, radius: 7),
                title: "转换后替换原文件",
                subtitle: "转好的文件顶替暂存区里的那一份；硬盘上的原文件不动",
                enabled: conversion
            ) {
                IslandToggle(isOn: $replaceOriginal, label: "转换后替换原文件")
            }
        }
    }
}

// MARK: - 声音与设备

/// 声音与设备页。段和行对着 NookX 的声音与设备页：灵动岛 → 应用音量 → 蓝牙与屏幕。
/// 开头的「灵动岛」段（「在灵动岛显示」）管岛上那一页「声音与设备」（音量 / 输出设备 / 播放器），字照 NookX。
/// NookX「蓝牙与屏幕」背后是它 Helper 提供的岛上「设备」页，iMac 这边能对上的是蓝牙连接提示、
/// 亮度 / 音量提示和它们的样子。每一段是一个独立的 struct
struct IslandSoundDevicesPage: View {
    var body: some View {
        VStack(alignment: .leading, spacing: 25) {
            IslandSoundIslandSection()
            IslandSoundAppsVolumeSection()
            IslandSoundBluetoothScreenSection()
            IslandSoundMoreSection()
        }
    }
}

/// 「灵动岛」：声音与设备页在不在岛上。NookX 这一段只有这一行，字也照它（同文件暂存页的那一行）。
/// 关掉后页眉少这个页签；正停在那一页时回主页（协调器里盯着这个键）
private struct IslandSoundIslandSection: View {
    @Default(.islandSoundTabEnabled) private var enabled

    var body: some View {
        IslandSection("灵动岛", icon: "laptopcomputer", reset: IslandReset([.init(.islandSoundTabEnabled)])) {
            IslandIconRow(
                tile: IslandTile("speaker.wave.2.fill", tint: .coral, size: 26, radius: 7),
                title: "在灵动岛显示",
                subtitle: "展开灵动岛后多一页「声音与设备」：音量、输出设备和正在播放的歌"
            ) {
                IslandToggle(isOn: $enabled, label: "在灵动岛显示")
            }
        }
    }
}

/// 「应用音量」：列出最近发过声的应用；下面是单独设过音量的应用和「全部恢复」（对着 NookX）；
/// 末尾是 iMac 多出来的「在页眉显示应用音量按钮」
private struct IslandSoundAppsVolumeSection: View {
    @Default(.enablePerAppVolume) private var perAppVolume
    @Default(.showPerAppVolumeIcon) private var perAppIcon
    /// 单独设过的音量和静音：`[bundle id: 音量]` 和静音的集合。只读它们来列清单，不去动 `PerAppVolumeManager`
    /// 的跟踪（那会去问 CoreAudio 谁在出声）；两个键是用户设的数据，这一段的「重置」和页头的「重置」都不碰它们
    @Default(.perAppVolumeLevels) private var levels
    @Default(.perAppVolumeMuted) private var muted
    @State private var showingResetAllConfirmation = false

    /// 单独调过音量或静音的应用，按显示名排（同名的按 bundle id）。查名字要走 LaunchServices，所以先一家一家
    /// 查出来再排，不放在比较闭包里一遍遍地问。这一页里列清单的三个（下面两个也是）都标了主线程：
    /// 后面两个的按钮要调主线程上的 `PerAppVolumeManager`，名字的缓存也只在主线程上读写
    @MainActor
    private var adjustedIDs: [String] {
        let names = Dictionary(uniqueKeysWithValues: Set(levels.keys).union(muted).map { ($0, IslandSoundAppInfo.name(of: $0)) })
        return names.keys.sorted { lhs, rhs in
            let order = names[lhs]!.localizedCaseInsensitiveCompare(names[rhs]!)
            return order == .orderedSame ? lhs < rhs : order == .orderedAscending
        }
    }

    var body: some View {
        IslandSection("应用音量", icon: "speaker.wave.3", reset: IslandReset([.init(.enablePerAppVolume), .init(.showPerAppVolumeIcon)])) {
            IslandIconRow(
                tile: IslandTile("speaker.wave.2.fill", tint: .coral, size: 26, radius: 7),
                title: "列出最近发过声的应用",
                subtitle: "每个应用单独的音量和静音。第一次打开系统会问要不要录音（要靠它看谁在出声）"
            ) {
                IslandToggle(isOn: $perAppVolume, label: "列出最近发过声的应用")
            }
            adjustedHeader
            ForEach(adjustedIDs, id: \.self) { bundleID in
                adjustedRow(bundleID)
            }
            IslandIconRow(
                tile: IslandTile("slider.horizontal.3", tint: .indigo, size: 26, radius: 7),
                title: "在页眉显示应用音量按钮",
                subtitle: "展开灵动岛后，页眉上留一个应用音量按钮，点开是各应用的音量滑杆",
                enabled: perAppVolume
            ) {
                IslandToggle(isOn: $perAppIcon, label: "在页眉显示应用音量按钮")
            }
        }
        // 「全部恢复」清的是用户一个个调出来的音量和静音，照 NookX 先问一句
        .confirmationDialog("把所有应用恢复成默认音量？", isPresented: $showingResetAllConfirmation, titleVisibility: .visible) {
            Button("全部恢复", role: .destructive) {
                // 行从卡片里退场要有个过渡，不然一整排瞬间消失（上游弹窗里也是包着动画调的）
                withAnimation(.smooth) {
                    PerAppVolumeManager.shared.resetAll()
                }
            }
        } message: {
            Text("单独设的音量和静音都会清掉。")
        }
    }

    /// 「单独设了音量的应用」这一行：右边是「全部恢复」（一个都没有时灰掉，同 NookX）；还没有应用时，
    /// 副标题写去哪儿调（NookX 是「在灵动岛上滚动或拖动应用圆环来调」，iMac 是页眉上那个按钮）
    @MainActor
    private var adjustedHeader: some View {
        let adjusted = adjustedIDs
        return IslandIconRow(
            tile: IslandTile("slider.horizontal.3", tint: .purple, size: 26, radius: 7),
            title: "单独设了音量的应用",
            subtitle: adjusted.isEmpty ? emptyHint : nil,
            info: "在灵动岛的应用音量面板里单独调过音量或静音的应用；恢复后它们回到系统音量"
        ) {
            IslandPillButton(title: "全部恢复", style: .gray, enabled: !adjusted.isEmpty) {
                showingResetAllConfirmation = true
            }
        }
    }

    /// 一个都还没有时，副标题写去哪儿调（NookX 是「在灵动岛上滚动或拖动应用圆环来调」，iMac 是页眉上那个按钮）；
    /// 入口没开时先说开入口
    @MainActor
    private var emptyHint: String {
        if !perAppVolume { return "还没有。先打开上面的「列出最近发过声的应用」" }
        if !perAppIcon { return "还没有。先打开下面的「在页眉显示应用音量按钮」" }
        return "还没有，展开灵动岛后点页眉的应用音量按钮来调"
    }

    /// 单独调过的一个应用：名字，下面是它现在的音量 / 静音，右边把它一个恢复回系统音量
    @MainActor
    private func adjustedRow(_ bundleID: String) -> some View {
        let isMuted = muted.contains(bundleID)
        let level = levels[bundleID] ?? 1
        let status = isMuted
            ? (level == 1 ? "已静音" : "已静音 · \(Int((level * 100).rounded()))%")
            : "\(Int((level * 100).rounded()))%"
        return IslandSoundAppRow(bundleID: bundleID, title: IslandSoundAppInfo.name(of: bundleID), subtitle: status) {
            IslandPillButton(title: "恢复", style: .gray) {
                withAnimation(.smooth) {
                    PerAppVolumeManager.shared.reset(bundleID)
                }
            }
        }
    }
}

/// 单独调过音量的一个应用那一行：磁贴 + 名字 + 现在的音量 / 静音，右边是「恢复」。布局和 `IslandIconRow` 一样，
/// 但不用它：它拿标题当锚点（`.islandSearchable(应用名)`），装了两份的同名应用会撞；这一行的锚点是 bundle id。
/// 这些行不进搜索（标题是应用名，会变），锚点只是让卡片认得出每一行、在它们之间画分隔线
private struct IslandSoundAppRow<Trailing: View>: View {
    let bundleID: String
    let title: String
    let subtitle: String
    @ViewBuilder let trailing: () -> Trailing

    var body: some View {
        HStack(spacing: 13) {
            IslandTile("app.fill", tint: .blue, size: 26, radius: 7)
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(IslandTheme.Typography.rowStrong)
                    .foregroundStyle(IslandTheme.Palette.text)
                    .lineLimit(1)
                Text(subtitle)
                    .font(IslandTheme.Typography.subtitle)
                    .foregroundStyle(IslandTheme.Palette.secondaryText)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 12)
            trailing()
        }
        .padding(.leading, 1)
        .frame(minHeight: IslandTheme.Metric.iconRowHeight)
        .contentShape(Rectangle())
        .islandRowAnchor(alwaysSeparatedBelow: true)
        .islandSearchable("app:\(bundleID)")
    }
}

/// 按 bundle id 找应用叫什么（和岛上的应用音量面板找图标的办法一样：`NSWorkspace` 认得的用它的名字，
/// 认不得的退到 bundle id 的最后一段）。查过的连查不到的一起记在主线程上的一份表里：应用改名要重装，
/// 设置页开着的这点时间里不会变；排序时一遍遍地问 LaunchServices 太亏
@MainActor
private enum IslandSoundAppInfo {
    private static var names: [String: String] = [:]

    static func name(of bundleID: String) -> String {
        if let cached = names[bundleID] { return cached }
        let name = resolve(bundleID)
        names[bundleID] = name
        return name
    }

    private static func resolve(_ bundleID: String) -> String {
        guard let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID) else {
            return PerAppVolumeManager.fallbackName(for: bundleID)
        }
        let bundle = Bundle(url: url)
        let info = bundle?.localizedInfoDictionary ?? bundle?.infoDictionary ?? [:]
        return (info["CFBundleDisplayName"] as? String)
            ?? (info["CFBundleName"] as? String)
            ?? url.deletingPathExtension().lastPathComponent
    }
}

/// 「蓝牙与屏幕」：耳机与音箱的连接提示，和蓝牙提示、亮度 / 音量提示的样子各去哪儿调
private struct IslandSoundBluetoothScreenSection: View {
    @ObservedObject private var router = IslandSettingsRouter.shared
    @Default(.showBluetoothDeviceConnections) private var bluetoothConnections

    var body: some View {
        IslandSection("蓝牙与屏幕", icon: "dot.radiowaves.left.and.right", reset: IslandReset([
            .init(.showBluetoothDeviceConnections),
        ])) {
            IslandIconRow(
                tile: IslandTile("headphones", tint: .sky, size: 26, radius: 7),
                title: "耳机与音箱的连接提示",
                subtitle: "连上、断开时从岛上掉出设备名和电量"
            ) {
                IslandToggle(isOn: $bluetoothConnections, label: "耳机与音箱的连接提示")
            }
            // 环形电量、百分比、名字滚动、聆听模式那四行在「设备提示的样式」子页里，这里只留总开关和入口
            IslandNavRow(tile: IslandTile("headphones", tint: .sky, size: 26, radius: 7), title: "设备提示的样式", subtitle: "蓝牙 HUD 的图标样式、按电量着色") {
                router.go(to: .detail(.deviceHUDDetails))
            }
            IslandNavRow(tile: IslandTile("speaker.wave.2.fill", tint: .coral, size: 26, radius: 7), title: "HUD 与屏幕提示", subtitle: "亮度、音量、键盘背光提示的样式和位置") {
                router.go(to: .detail(.hudDetails))
            }
        }
    }
}

/// 电池和声音、蓝牙都不挨着，单独留在「更多」里（入口照旧）
private struct IslandSoundMoreSection: View {
    @ObservedObject private var router = IslandSettingsRouter.shared

    var body: some View {
        IslandLabeledSection("battery.100percent", "更多") {
            IslandCard {
                IslandNavRow(tile: IslandTile("battery.100percent", tint: .green, size: 26, radius: 7), title: "电池", subtitle: "刘海里的电池图标、百分比和低电量提示") {
                    router.go(to: .detail(.batteryDetails))
                }
            }
        }
    }
}

// MARK: - 流光声域

// 流光声域页（IslandFlowSoundPage）和它的两个子页都在 IslandFlowSoundSections.swift 里

// MARK: - 实时活动

/// 实时活动页：日常关怀 + 通知与声音 + 免打扰 + 更多（整页在 IslandRealtimeSections 里，
/// 是从旧式的「关怀提醒与免打扰」一行一行搬过来的）
struct IslandRealtimePage: View {
    var body: some View {
        IslandRealtimeSections()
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

/// 岛上其余的组件：每一样一段列表，点进去是它自己的设置页（新样式的子页）
struct IslandEnhancementsPage: View {
    @ObservedObject private var router = IslandSettingsRouter.shared

    private struct Entry: Identifiable {
        let route: IslandRoute
        let subtitle: String
        var id: String { route.saveName }
    }

    private static let hud = Entry(route: .detail(.hudDetails), subtitle: "亮度、音量、键盘背光提示的样式和位置")
    private static let screenAssistant = Entry(route: .detail(.screenAssistantDetails), subtitle: "鼠标推到屏幕边角弹出的快捷面板")
    private static let calendar = Entry(route: .detail(.calendarDetails), subtitle: "日程、提醒事项和周视图")
    private static let timer = Entry(route: .detail(.timerDetails), subtitle: "倒计时、秒表、闹钟和预设")
    private static let notes = Entry(route: .detail(.notesDetails), subtitle: "贴在岛上的笔记和清单")
    private static let battery = Entry(route: .detail(.batteryDetails), subtitle: "电池图标、百分比和低电量提示")
    private static let lockScreen = Entry(route: .detail(.lockScreenDetails), subtitle: "锁屏上的天气、媒体卡片、计时和小组件")
    private static let extensionsPage = Entry(route: .detail(.extensionsDetails), subtitle: "扩展能往岛上放实时活动、锁屏小组件和自己的页面；各应用的授权在这里管")
    private static let appearance = Entry(route: .page(.theme), subtitle: "圆角、阴影、大小、页签栏、空闲动画")

    private var groups: [(title: String, icon: String, rows: [Entry])] {
        [
            ("控制与提示", "speaker.wave.2.fill", [Self.hud, Self.screenAssistant]),
            ("小组件", "square.grid.2x2", [Self.calendar, Self.timer, Self.notes, Self.battery]),
            ("显示与锁屏", "lock.display", [Self.lockScreen, Self.extensionsPage]),
            ("外观", "paintpalette", [Self.appearance]),
        ]
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 25) {
            ForEach(Array(groups.enumerated()), id: \.offset) { _, group in
                IslandLabeledSection(group.icon, group.title) {
                    IslandCard {
                        ForEach(group.rows) { entry in
                            entryRow(entry)
                        }
                    }
                }
            }
        }
    }

    private func entryRow(_ entry: Entry) -> some View {
        IslandNavRow(
            tile: IslandTile(entry.route.symbol, tint: entry.route.tint, size: 26, radius: 7),
            title: entry.route.title,
            subtitle: entry.subtitle
        ) {
            router.go(to: entry.route)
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
    @Default(.islandTabNumberShortcutModifiers) private var tabShortcutModifiers

    var body: some View {
        VStack(alignment: .leading, spacing: 25) {
            IslandSection("快捷键", icon: "keyboard.fill", reset: IslandReset([
                .init(.enableShortcuts), .init(.islandTabNumberShortcutModifiers),
            ])) {
                IslandToggleRow(title: "启用全局快捷键", info: "关掉后下面这些快捷键都不生效，鼠标和手势照常", isOn: $enableShortcuts)
                recorderRow("切换刘海展开", .toggleNotchOpen, info: "在任何 app 里按它都能展开或收起灵动岛")
                recorderRow("显示 / 隐藏速览", .toggleSneakPeek, info: "刘海下面掉出正在播放的歌名")
                recorderRow("开始演示计时器", .startDemoTimer, info: "起一个 5 分钟的计时，用来看计时卡片的样子", enabled: enableTimerFeature)
                recorderRow("屏幕助手", .screenAssistantPanel, info: "打开屏幕助手面板")
                recorderRow("调低键盘背光", .decreaseBacklight)
                recorderRow("调高键盘背光", .increaseBacklight)
                IslandStackedRow(
                    title: "数字键切页签",
                    info: "展开灵动岛后，指针停在岛上时按「修饰键 + 数字」直达对应页签（主页是 1）；按住修饰键时页签右上角会显示数字。在任何 app 里都能用，前台 app 也会收到这个组合键；选「关」停用"
                ) {
                    IslandSegmented(selection: $tabShortcutModifiers, options: IslandTabShortcuts.choices, fillsWidth: false, height: 28) { carbon in
                        Text(IslandTabShortcuts.title(carbon))
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .accessibilityLabel("修饰键")
                }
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
    // 「岛跟着主屏走」绑的是带连带动作的 Binding，视图自己也要观察这个键，重置后开关才跟着复位
    @Default(.automaticallySwitchDisplay) private var followsMainDisplay
    @Default(.hideDynamicIslandFromScreenCapture) private var hideFromCapture
    @Default(.showOnAllDisplays) private var showOnAllDisplays
    @Default(.showNetworkStatusHUD) private var networkStatus
    @Default(.enableMinimalisticUI) private var minimalistic

    var body: some View {
        VStack(alignment: .leading, spacing: 25) {
            // NookX 这一页开头的「窗口外观」（雾层 / 不透明背景）管的是它自己的设置窗口，
            // 灵动岛的设置在 iMac 的设置窗口里，外观跟着 iMac 走，这两行不搬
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
            // 其余的通用设置是从上游整段搬过来的（IslandGeneralSections）
            IslandGeneralSections()
            Text("开机启动、界面语言、托盘图标这些是 iMac 整个 app 的设置，在 iMac 设置中心的「通用」里。")
                .font(IslandTheme.Typography.subtitle)
                .foregroundStyle(IslandTheme.Palette.secondaryText)
                .fixedSize(horizontal: false, vertical: true)
        }
    }
}


// MARK: - 帮助与排查

/// 帮助页「定位」状态：持有一个 CLLocationManager 并当代理，授权变化时自动刷新（不用每次新建实例）
@MainActor
private final class IslandLocationStatusObserver: NSObject, ObservableObject, CLLocationManagerDelegate {
    @Published private(set) var authorized: Bool
    private let manager = CLLocationManager()

    override init() {
        authorized = Self.isAuthorized(manager.authorizationStatus)
        super.init()
        manager.delegate = self
    }

    nonisolated func locationManagerDidChangeAuthorization(_ manager: CLLocationManager) {
        let status = manager.authorizationStatus
        Task { @MainActor [weak self] in
            self?.authorized = Self.isAuthorized(status)
        }
    }

    private static func isAuthorized(_ status: CLAuthorizationStatus) -> Bool {
        status == .authorizedAlways || status == .authorized
    }
}

struct IslandHelpPage: View {
    @ObservedObject private var router = IslandSettingsRouter.shared
    @ObservedObject private var calendarManager = CalendarManager.shared
    @StateObject private var locationStatus = IslandLocationStatusObserver()
    @State private var copiedFeedback = false
    @State private var showsPrivacySheet = false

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
                    statusRow("日历", subtitle: "日程倒计时、日程卡片要它", granted: calendarManager.hasCalendarAccess)
                    statusRow("提醒事项", subtitle: "提醒事项到期卡片要它", granted: calendarManager.hasReminderAccess)
                    statusRow("定位", subtitle: "天气与天气提醒要它", granted: locationStatus.authorized)
                    IslandNavRow(tile: IslandTile("lock.shield.fill", tint: .green, size: 26, radius: 7), title: "权限管理", subtitle: "辅助功能、屏幕录制、日历、提醒事项、定位等") {
                        ModuleSettingsShortcut.open(moduleID: "imac.permissions")
                    }
                }
            }
            IslandLabeledSection("bubble.left.and.bubble.right", "反馈与支持") {
                IslandCard {
                    IslandNavRow(tile: IslandTile("questionmark.bubble.fill", tint: .sky, size: 26, radius: 7), title: "问题反馈", subtitle: "告诉我们问题或建议") {
                        IslandLinks.open(IslandLinks.issues)
                    }
                    IslandInlineRow(
                        title: "复制反馈信息",
                        info: "把版本号、系统版本和灵动岛模块状态复制到剪贴板，方便贴到反馈里"
                    ) {
                        IslandPillButton(title: copiedFeedback ? "已复制" : "复制", style: .gray) {
                            copyFeedbackInfo()
                        }
                    }
                    IslandNavRow(tile: IslandTile("book.fill", tint: .mint, size: 26, radius: 7), title: "重新查看引导", subtitle: "灵动岛能做什么，一步一步看") {
                        router.go(to: .page(.guide))
                    }
                }
            }
            IslandLabeledSection("hand.raised.fill", "隐私与数据") {
                IslandCard {
                    IslandNavRow(tile: IslandTile("lock.doc.fill", tint: .teal, size: 26, radius: 7), title: "隐私与数据来源", subtitle: "本机数据、天气数据来源与开源许可") {
                        showsPrivacySheet = true
                    }
                }
            }
            IslandLabeledSection("info.circle", "关于") {
                IslandCard {
                    IslandIconRow(tile: IslandTile("house.fill", tint: .blue, size: 26, radius: 7), title: "iMac", subtitle: "\(Self.versionText) · 为 Mac 刘海打造的灵动岛") {
                        EmptyView()
                    }
                    IslandNavRow(tile: IslandTile("arrow.triangle.2.circlepath", tint: .green, size: 26, radius: 7), title: "检查更新", subtitle: "通过 Sparkle 检查新版本") {
                        UpdateCoordinator.shared.checkOrShow()
                    }
                    IslandNavRow(tile: IslandTile("curlybraces.square.fill", tint: .purple, size: 26, radius: 7), title: "开源许可", subtitle: "灵动岛的内核来自开源的 Atoll（GPL-3.0）") {
                        IslandLinks.open(IslandLinks.atoll)
                    }
                    IslandNavRow(tile: IslandTile("chevron.left.forwardslash.chevron.right", tint: .gray, size: 26, radius: 7), title: "iMac 的源码", subtitle: "github.com/iTophua/i-mac") {
                        IslandLinks.open(IslandLinks.repository)
                    }
                    IslandNavRow(tile: IslandTile("star.fill", tint: .amber, size: 26, radius: 7), title: "在 GitHub 上 Star", subtitle: "喜欢的话给个 Star") {
                        IslandLinks.open(IslandLinks.repository)
                    }
                }
            }
            Text("灵动岛内核 © Atoll Contributors，按 GPL-3.0 使用。")
                .font(IslandTheme.Typography.subtitle)
                .foregroundStyle(IslandTheme.Palette.secondaryText)
                .padding(.leading, 6)
        }
        .onAppear {
            Task { await calendarManager.refreshAuthorizationIfChanged() }
        }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            Task { await calendarManager.refreshAuthorizationIfChanged() }
        }
        .sheet(isPresented: $showsPrivacySheet) {
            IslandPrivacySheet()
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
                Circle().fill(granted ? IslandTheme.Status.ok : IslandTheme.Palette.secondaryText).frame(width: 6, height: 6)
                Text(granted ? "已授权" : "未授权")
                    .font(IslandTheme.Typography.subtitle)
                    .foregroundStyle(IslandTheme.Palette.secondaryText)
            }
        }
        .padding(.leading, 1)
        .frame(minHeight: IslandTheme.Metric.iconRowHeight)
        .islandRowAnchor(alwaysSeparatedBelow: true)
        .islandSearchable(title)
        .help(subtitle)
    }

    private func copyFeedbackInfo() {
        let info = Bundle.main.infoDictionary
        let version = info?["CFBundleShortVersionString"] as? String ?? ""
        let build = info?["CFBundleVersion"] as? String ?? ""
        let os = ProcessInfo.processInfo.operatingSystemVersionString
        let module = ModuleRegistry.shared.isEnabled(NotchModule.shared.id) ? "开" : "关"
        let text = """
        iMac v\(version) (\(build))
        macOS \(os)
        灵动岛模块：\(module)
        """
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
        copiedFeedback = true
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.8) {
            copiedFeedback = false
        }
    }
}

/// 帮助 › 隐私与数据来源：一页说明本机数据、天气来源、更新与开源许可
private struct IslandPrivacySheet: View {
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack {
                Text("隐私与数据来源")
                    .font(IslandTheme.Typography.pageTitle)
                    .foregroundStyle(IslandTheme.Palette.text)
                Spacer()
                IslandPillButton(title: "完成", style: .gray) { dismiss() }
            }
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    section("本机数据", "iMac 不收集、不上传你的数据。灵动岛的设置、待办、番茄钟记录、喝水记录、天气提醒记录都只保存在这台 Mac 上。")
                    section("AI 与联网", "智能协作默认关闭；配置并发送消息时，对话内容会发往你自己填写的 AI 服务商；打开「联网搜索」时，搜索词会发给 DuckDuckGo。API 密钥只存在这台 Mac 上。")
                    section("天气数据", "天气与天气提醒使用 Open-Meteo（open-meteo.com）的预报数据；取不到时回落到 wttr.in。定位只用于取当地天气，不会上传到 iMac 自己的服务器（iMac 没有服务器）。")
                    section("在线更新", "正式版通过 GitHub Releases 的 Sparkle 更新源检查新版本；开发构建不参与在线更新。")
                    section("开源许可", "灵动岛内核来自 Atoll（GPL-3.0）；iMac 以 GPL-3.0 开源，源码在 github.com/iTophua/i-mac。")
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .padding(22)
        .frame(width: 520, height: 420)
        .background(IslandTheme.Palette.panel)
    }

    private func section(_ title: String, _ text: String) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title)
                .font(IslandTheme.Typography.rowStrong)
                .foregroundStyle(IslandTheme.Palette.text)
            Text(text)
                .font(IslandTheme.Typography.row)
                .foregroundStyle(IslandTheme.Palette.secondaryText)
                .fixedSize(horizontal: false, vertical: true)
        }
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
                // 浅色下卡片本身是灰的，演示区的「桌面」用亮一档的纸色 + 一道细边，别和卡片融成一块
                .fill(AdaptiveColor(0xE7E8EB, 0xF2F2F0).color)
                .overlay {
                    Canvas { context, size in
                        var y: CGFloat = 18
                        var row = 0
                        while y < size.height - 8 {
                            var x: CGFloat = CGFloat(14 + (row % 2) * 4)
                            while x < size.width - 10 {
                                context.fill(Path(ellipseIn: CGRect(x: x, y: y, width: 1.6, height: 1.6)), with: .color(Color(islandHex: 0xB9BDC5)))
                                x += 9
                            }
                            y += 9
                            row += 1
                        }
                    }
                    .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                }
                .overlay {
                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                        .strokeBorder(IslandTheme.Palette.dotted.opacity(0.7), lineWidth: 1)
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
        .init(owner: .dashboard, title: "灵动岛形态", keywords: ["形态", "刘海", "胶囊", "悬浮", "外接屏", "shape"]),
        .init(owner: .dashboard, title: "背景样式", keywords: ["背景", "外观", "纯黑", "毛玻璃", "液态玻璃", "仿液态", "玻璃", "材质", "glass", "background"]),
        .init(owner: .dashboard, title: "灵动岛尺寸", keywords: ["尺寸", "大小", "宽度", "高度", "拖拽", "方向键", "size"]),
        .init(owner: .dashboard, title: "两侧宽度", keywords: ["两侧", "对称", "按内容", "宽度", "翅膀", "wings", "symmetric"]),
        .init(owner: .dashboard, title: "内容留白", keywords: ["留白", "内边距", "间距", "宽度", "padding", "slack"]),
        .init(owner: .dashboard, title: "更多外形设置", keywords: ["外形", "圆角", "阴影", "尺寸", "外观"]),
        .init(owner: .dashboard, title: "灵动岛显示策略", keywords: ["多屏", "所有屏幕", "仅主屏", "仅内建屏", "内建屏", "显示器", "外接屏", "display"]),
        .init(owner: .dashboard, title: "允许水平拖动", keywords: ["水平", "拖动", "拖拽", "移动", "位置", "偏移", "drag", "horizontal"]),
        .init(owner: .dashboard, title: "空闲时隐藏", keywords: ["空闲", "隐藏", "自动隐藏", "空着", "idle", "hide"]),
        .init(owner: .dashboard, title: "全屏时隐藏", keywords: ["全屏", "隐藏", "fullscreen", "视频"]),
        .init(owner: .dashboard, title: "灵动岛展开模式", keywords: ["悬停", "悬浮", "点击", "展开", "hover", "click"]),
        .init(owner: .dashboard, title: "悬停触发延迟", keywords: ["延迟", "悬停", "hover", "秒"]),
        .init(owner: .dashboard, title: "移出后保持展开", keywords: ["保持展开", "小锁", "固定", "expand"]),
        .init(owner: .dashboard, title: "展开 / 收起快捷键", keywords: ["快捷键", "展开", "收起", "hotkey"]),
        .init(owner: .dashboard, title: "展开宽度", keywords: ["宽度", "固定宽度", "随组件撑开", "撑开", "组件", "width"]),
        .init(owner: .dashboard, title: "教学引导提示", keywords: ["教学", "引导", "提示", "新手", "刘海下方", "tips", "hint"]),
        .init(owner: .dashboard, title: "显示固定展开按钮", keywords: ["小锁", "固定展开", "锁", "lock"]),
        .init(owner: .dashboard, title: "天气小云动画", keywords: ["天气", "小云", "云", "动画", "像素", "weather", "cloud"]),
        .init(owner: .dashboard, title: "展开 / 收缩速度", keywords: ["速度", "动画", "适中", "快", "慢", "animation"]),
        .init(owner: .dashboard, title: "弹动幅度", keywords: ["弹动", "回弹", "幅度", "弹簧", "轻微", "常规", "bounce"]),
        .init(owner: .dashboard, title: "触控板震动反馈", keywords: ["震动", "触控板", "反馈", "haptic"]),
        .init(owner: .dashboard, title: "常驻图标显示", keywords: ["常驻图标", "翅膀", "图标", "网速", "电量", "resident"]),
        .init(owner: .dashboard, title: "前台应用联动", keywords: ["前台应用", "应用名", "frontmost", "联动"]),
        .init(owner: .dashboard, title: "联动显示信息（右侧）", keywords: ["联动", "前台应用", "应用名", "占用内存", "内存", "右侧", "frontmost", "memory"]),
        .init(owner: .dashboard, title: "常驻时间", keywords: ["联动", "停留", "常驻", "时长", "秒", "duration"]),
        .init(owner: .dashboard, title: "主岛优先", keywords: ["音乐", "Agent", "主岛", "智能", "优先", "coexist", "owner"]),
        .init(owner: .dashboard, title: "另一方显示为", keywords: ["音乐", "Agent", "分离小岛", "封面徽标", "隐藏", "小岛", "徽标", "coexist"]),
        .init(owner: .dashboard, title: "小岛位置", keywords: ["分离小岛", "左侧", "右侧", "位置", "小岛", "coexist", "side"]),
        .init(owner: .dashboard, title: "点击分离小岛", keywords: ["分离小岛", "打开详情", "交换位置", "点击", "小岛", "coexist"]),
        .init(owner: .dashboard, title: "提醒停留", keywords: ["停留", "时长", "秒", "切歌", "完成", "任务", "主岛", "coexist"]),
        .init(owner: .dashboard, title: "暂停音乐时让位", keywords: ["暂停", "音乐", "让位", "Agent", "主岛", "coexist"]),
        .init(owner: .dashboard, title: "暂停时隐藏音乐", keywords: ["暂停", "隐藏", "音乐", "小岛", "徽标", "coexist"]),
        .init(owner: .dashboard, title: "切歌提醒", keywords: ["切歌", "提醒", "新歌", "主岛", "coexist"]),
        .init(owner: .dashboard, title: "系统面板样式", keywords: ["系统面板", "样式", "条形", "环形", "简洁", "CPU", "内存", "磁盘", "widget"]),
        .init(owner: .dashboard, title: "照片样式", keywords: ["照片", "样式", "圆角", "拍立得", "胶片", "明信片", "widget", "photo"]),
        .init(owner: .dashboard, title: "吉祥物散步", keywords: ["吉祥物", "散步", "像素", "mascot"]),
        .init(owner: .dashboard, title: "散步角色", keywords: ["吉祥物", "散步", "角色", "mascot"]),
        .init(owner: .dashboard, title: "吊绳吉祥物", keywords: ["吉祥物", "吊绳", "收起", "垂下", "mascot", "rope"]),
        .init(owner: .dashboard, title: "出场角色", keywords: ["吉祥物", "吊绳", "角色", "mascot"]),
        .init(owner: .dashboard, title: "出现频率", keywords: ["吉祥物", "吊绳", "频率", "mascot"]),
        .init(owner: .dashboard, title: "吉祥物动画速度", keywords: ["吉祥物", "动画", "速度", "mascot"]),
        // 文件暂存（权限那两行没权限时才出来；「拖出后移除」的名字照 NookX）
        .init(owner: .fileShelf, title: "共享服务", keywords: ["文件暂存", "暂存", "共享", "分享", "隔空投送", "AirDrop", "LocalSend"]),
        .init(owner: .fileShelf, title: "需要「文稿」和「下载」文件夹的访问权限", keywords: ["文件暂存", "暂存", "权限", "文件夹", "文稿", "下载"]),
        .init(owner: .fileShelf, title: "「完全磁盘访问」用于全局模式", keywords: ["文件暂存", "暂存", "权限", "完全磁盘访问"]),
        .init(owner: .fileShelf, title: "在灵动岛显示", keywords: ["文件暂存", "暂存", "shelf", "拖文件"]),
        .init(owner: .fileShelf, title: "拖入文件时展开", keywords: ["文件暂存", "暂存", "拖入", "大厅", "投放大厅", "拖文件", "展开", "shelf", "lobby"]),
        .init(owner: .fileShelf, title: "拖入时显示快捷动作", keywords: ["文件暂存", "暂存", "拖入", "大厅", "投放大厅", "快捷动作", "隔空投送", "压缩", "转换格式", "AirDrop"]),
        .init(owner: .fileShelf, title: "拖入文件后打开暂存页", keywords: ["暂存", "拖入", "展开", "打开暂存页", "默认页签"]),
        .init(owner: .fileShelf, title: "扩大拖入的感应区", keywords: ["暂存", "感应", "拖入", "感应区"]),
        .init(owner: .fileShelf, title: "拖出后移除", keywords: ["暂存", "拖出", "移除", "从暂存区移除", "整理"]),
        .init(owner: .fileShelf, title: "拖出时复制一份", keywords: ["暂存", "复制", "拖出", "copy", "整理"]),
        .init(owner: .fileShelf, title: "拖出后移走原文件", keywords: ["暂存", "拖出", "移动", "原文件", "整理"]),
        .init(owner: .fileShelf, title: "右键菜单里加「转换为」", keywords: ["转换", "格式", "convert"]),
        .init(owner: .fileShelf, title: "转换后替换原文件", keywords: ["暂存", "转换", "格式", "替换"]),
        // 声音与设备（「单独设了音量的应用」下面每个应用一行：标题是应用名、锚点是 bundle id，不进搜索）
        .init(owner: .soundDevices, title: "在灵动岛显示", keywords: ["声音与设备", "声音", "设备", "音量", "输出设备", "播放器", "页签", "sound"]),
        .init(owner: .soundDevices, title: "列出最近发过声的应用", keywords: ["应用音量", "音量", "静音", "volume"]),
        .init(owner: .soundDevices, title: "单独设了音量的应用", keywords: ["应用音量", "音量", "全部恢复", "恢复默认", "静音"]),
        .init(owner: .soundDevices, title: "在页眉显示应用音量按钮", keywords: ["应用音量", "音量", "图标", "页眉", "按钮", "刘海"]),
        .init(owner: .soundDevices, title: "耳机与音箱的连接提示", keywords: ["蓝牙", "耳机", "音箱", "airpods", "bluetooth"]),
        .init(owner: .soundDevices, title: "设备提示的样式", keywords: ["蓝牙", "设备", "提示", "HUD", "图标样式", "电量"]),
        .init(owner: .soundDevices, title: "HUD 与屏幕提示", keywords: ["hud", "osd", "亮度", "音量", "提示", "屏幕"]),
        // 流光声域主页（两个子页里的行跟着子页走，在各自的 searchEntries 里）。
        // 音乐来源那几行的标题是上游的本地化名字，和行上用同一个式子取
        .init(owner: .flowSound, title: "显示歌词", keywords: ["歌词", "音乐", "lyrics"]),
        .init(owner: .flowSound, title: "显示歌名", keywords: ["歌名", "歌曲", "标题", "音乐", "compact", "song"]),
        .init(owner: .flowSound, title: "收起时翅膀显示当前一句", keywords: ["歌词", "翅膀", "收起"]),
        .init(owner: .flowSound, title: "歌名与歌词位置", keywords: ["歌词位置", "歌名", "歌词", "位置", "主岛两侧", "左侧小岛", "右侧小岛", "placement"]),
        .init(owner: .flowSound, title: "实时频谱", keywords: ["频谱", "波形", "音乐", "visualizer", "spectrum", "右侧", "音频样式"]),
        .init(owner: .flowSound, title: "可视化柱数", keywords: ["可视化", "柱", "频谱", "跳动", "右侧", "音频样式"]),
        .init(owner: .flowSound, title: MediaControllerType.appleMusic.localizedName, keywords: ["音乐来源", "音乐", "音源", "媒体来源", "apple music", "music"]),
        .init(owner: .flowSound, title: MediaControllerType.spotify.localizedName, keywords: ["音乐来源", "音乐", "音源", "媒体来源", "spotify", "canvas", "cookie"]),
        .init(owner: .flowSound, title: IslandDetailPage.flowSoundPlayers.title, keywords: ["音乐来源", "音乐", "音源", "媒体来源", "正在播放", "youtube music", "amazon music", "网易云音乐", "qq 音乐", "播放器"]),
        .init(owner: .flowSound, title: "显示速览", keywords: ["速览", "歌名", "sneak peek"]),
        .init(owner: .flowSound, title: "切歌时显示速览", keywords: ["切歌", "速览", "sneak peek"]),
        .init(owner: .flowSound, title: IslandDetailPage.flowSoundMore.title, keywords: ["播放器", "媒体控制", "歌词样式", "歌词缓存", "封面", "锁屏", "实时活动", "更多"]),
        // 番茄钟（统计三行的标题照页里的字；「计时器与闹钟」那一行归功能增强，不重复登记）
        .init(owner: .pomodoro, title: "专注时长", keywords: ["番茄钟", "时长", "专注", "分钟", "pomodoro"]),
        .init(owner: .pomodoro, title: "短休息时长", keywords: ["番茄钟", "休息", "短休息", "时长"]),
        .init(owner: .pomodoro, title: "长休息时长", keywords: ["番茄钟", "休息", "长休息", "时长"]),
        .init(owner: .pomodoro, title: "每几轮长休息", keywords: ["番茄钟", "长休息", "轮", "循环"]),
        .init(owner: .pomodoro, title: "自动开始下一段", keywords: ["番茄钟", "自动开始", "自动", "下一段"]),
        .init(owner: .pomodoro, title: "提醒声音", keywords: ["番茄钟", "声音", "提示音", "静音", "sound"]),
        .init(owner: .pomodoro, title: "收起时在翅膀显示", keywords: ["番茄钟", "翅膀", "收起", "专注中", "倒计时"]),
        .init(owner: .pomodoro, title: "今日专注", keywords: ["番茄钟", "统计", "今日", "完成", "stats"]),
        .init(owner: .pomodoro, title: "连续天数", keywords: ["番茄钟", "统计", "连续", "streak"]),
        .init(owner: .pomodoro, title: "累计专注", keywords: ["番茄钟", "统计", "累计", "总专注", "总时长"]),
        // 待办（行在 IslandTodoSections 里；标题和那一行的字一字不差）
        .init(owner: .todo, title: "排序方式", keywords: ["待办", "排序", "todo", "智能排序", "截止日期", "重要程度"]),
        .init(owner: .todo, title: "显示已完成的待办", keywords: ["待办", "已完成", "打勾", "todo"]),
        .init(owner: .todo, title: "清空已完成的待办", keywords: ["待办", "清空", "删除", "已完成", "todo"]),
        .init(owner: .todo, title: "今天的待办", keywords: ["待办", "今天", "计数", "todo"]),
        .init(owner: .todo, title: "打开完整页", keywords: ["待办", "看板", "日历", "筛选", "完整页", "放大", "todo", "board", "calendar"]),
        // 快捷指令
        .init(owner: .shortcuts, title: "第一个快捷指令", keywords: ["快捷指令", "shortcut", "运行", "自动化"]),
        .init(owner: .shortcuts, title: "第二个快捷指令", keywords: ["快捷指令", "shortcut", "运行", "自动化"]),
        .init(owner: .shortcuts, title: "快捷指令列表", keywords: ["快捷指令", "shortcut", "刷新", "列表"]),
        .init(owner: .shortcuts, title: "搜索快捷指令", keywords: ["快捷指令", "搜索", "库", "shortcut"]),
        // 实时活动（整页从旧式页搬来的，搜索条目在 IslandRealtimeSections.searchEntries 里）
        // 快捷键与手势
        .init(owner: .keysGestures, title: "切换刘海展开", keywords: ["快捷键", "展开", "收起", "hotkey", "toggle"]),
        .init(owner: .keysGestures, title: "启用全局快捷键", keywords: ["快捷键", "全局"]),
        .init(owner: .keysGestures, title: "启用手势", keywords: ["手势", "触控板", "滑动", "gesture"]),
        .init(owner: .keysGestures, title: "在刘海上左右滑动切歌", keywords: ["手势", "切歌", "滑动"]),
        // 通用
        .init(owner: .general, title: "截图与录屏时隐藏", keywords: ["截图", "录屏", "隐藏", "隐私"]),
        .init(owner: .general, title: "岛跟着主屏走", keywords: ["多屏", "主屏", "换屏", "鼠标"]),
        .init(owner: .general, title: "极简界面", keywords: ["极简", "界面", "minimalistic"]),
        // 智能协作
        .init(owner: .smartAI, title: "API 地址", keywords: ["AI", "模型", "接口", "地址", "OpenAI", "baseURL"]),
        .init(owner: .smartAI, title: "API 密钥", keywords: ["AI", "模型", "密钥", "Key", "API"]),
        .init(owner: .smartAI, title: "模型", keywords: ["AI", "模型", "model", "glm", "对话"]),
        .init(owner: .smartAI, title: "联网搜索", keywords: ["AI", "联网", "搜索", "DuckDuckGo", "web"]),
        .init(owner: .smartAI, title: "连接状态", keywords: ["AI", "连接", "测试", "状态", "模型"]),
        // AI Agent
        .init(owner: .agents, title: "启用 AI Agent", keywords: ["Agent", "AI", "启用", "桥接", "cpu"]),
        .init(owner: .agents, title: "在灵动岛上显示 Agent 状态", keywords: ["Agent", "灵动岛", "翅膀", "状态"]),
        .init(owner: .agents, title: "需要审批时自动展开灵动岛", keywords: ["Agent", "审批", "展开", "允许", "拒绝"]),
        .init(owner: .agents, title: "Agent 提示音", keywords: ["Agent", "提示音", "声音"]),
        .init(owner: .agents, title: "桥接服务", keywords: ["Agent", "桥接", "端口", "127.0.0.1", "HTTP"]),
        .init(owner: .agents, title: "复制 Hook 命令", keywords: ["Agent", "Hook", "命令", "复制"]),
        .init(owner: .agents, title: "Claude Code", keywords: ["Agent", "Claude", "Hook", "安装"]),
        .init(owner: .agents, title: "Codex", keywords: ["Agent", "Codex", "Hook"]),
        .init(owner: .agents, title: "ZCode", keywords: ["Agent", "ZCode", "Hook"]),
        .init(owner: .agents, title: "当前会话", keywords: ["Agent", "会话", "状态", "用量"]),
        .init(owner: .agents, title: "清空会话", keywords: ["Agent", "会话", "清空"]),
        // 帮助与排查
        .init(owner: .help, title: "辅助功能", keywords: ["权限", "辅助功能", "accessibility"]),
        .init(owner: .help, title: "屏幕录制", keywords: ["权限", "屏幕录制", "录屏"]),
        .init(owner: .help, title: "日历", keywords: ["权限", "日历", "日程"]),
        .init(owner: .help, title: "提醒事项", keywords: ["权限", "提醒事项"]),
        .init(owner: .help, title: "定位", keywords: ["权限", "定位", "天气"]),
        .init(owner: .help, title: "权限管理", keywords: ["权限", "授权", "辅助功能", "屏幕录制"]),
        .init(owner: .help, title: "问题反馈", keywords: ["反馈", "问题", "issue", "github"]),
        .init(owner: .help, title: "复制反馈信息", keywords: ["反馈", "复制", "版本", "系统"]),
        .init(owner: .help, title: "重新查看引导", keywords: ["引导", "新手", "教程"]),
        .init(owner: .help, title: "隐私与数据来源", keywords: ["隐私", "数据", "天气", "来源", "许可"]),
        .init(owner: .help, title: "iMac", keywords: ["关于", "版本", "iMac"]),
        .init(owner: .help, title: "检查更新", keywords: ["更新", "版本", "sparkle"]),
        .init(owner: .help, title: "开源许可", keywords: ["开源", "许可", "GPL", "Atoll"]),
        .init(owner: .help, title: "iMac 的源码", keywords: ["源码", "github", "仓库"]),
        .init(owner: .help, title: "在 GitHub 上 Star", keywords: ["star", "github", "好评"]),
        // 主题
        .init(owner: .theme, title: "灵动岛主题", keywords: ["主题", "背景", "展开", "theme"]),
        .init(owner: .theme, title: "随时令", keywords: ["主题", "随时令", "季节", "节日", "节气", "自动"]),
        .init(owner: .theme, title: "当前主题", keywords: ["主题", "当前", "当令"]),
        .init(owner: .theme, title: "跟随时间", keywords: ["主题", "时间", "晨", "昼", "暮", "夜", "调光"]),
        .init(owner: .theme, title: "浓度", keywords: ["主题", "浓度", "浓淡", "粒子"]),
        .init(owner: .theme, title: "指针互动", keywords: ["主题", "指针", "互动", "光晕"]),
        .init(owner: .theme, title: "边缘装饰", keywords: ["主题", "边缘", "装饰", "雪花", "花瓣"]),
        .init(owner: .theme, title: "天光", keywords: ["主题", "天光", "跟随时间", "晨", "昼", "暮", "夜", "调光"]),
        .init(owner: .theme, title: "画风", keywords: ["主题", "画风", "电影", "素夜", "拓墨", "点阵", "风格"]),
    ] + IslandWidgetEntry.searchEntries
    + IslandThemeCatalog.themes.map { theme in
        IslandSearchEntry(
            owner: .theme,
            title: theme.name,
            keywords: ["主题", "主题库", theme.category.title, theme.subtitle]
        )
    }
    // 上面拼上去的几条是主页「展开态组件」的：先是这一段自己的条目（落在左卡的标题行「岛内」上，
    // 搜「小组件」「组件」靠它），再是各个组件的行（流光声域 / 日历天气 / …）。
    // 名字和行上的字都出自 IslandWidgetEntry，那边改了这边跟着改
}
