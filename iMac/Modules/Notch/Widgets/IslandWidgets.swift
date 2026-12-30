import Defaults
import SwiftUI

/// 内置的主页小组件清单（注册顺序即默认顺序）
///
/// 「可用」与「打开」是两回事：`isAvailable` 回答此刻有没有内容可显示（没有摄像头的镜子），
/// `featureKey` 是用户的功能开关。两者都为真卡片才出现
enum IslandWidgets {
    @MainActor static var builtIn: [IslandWidgetDescriptor] {
        [
            music,
            calendar,
            weather,
            notes,
            timer,
            pomodoro,
            todo,
            shortcuts,
            systemPanel,
            photo,
            flowLyrics,
            mirror,
        ]
    }

    /// 流光声域此刻在不在板上：只看用户有没有关「在灵动岛中显示媒体控制」。
    /// 没在播的时候它有的是内容——「或许一首歌会刚刚好」那两句和已装的播放器图标（NookX 的做法），
    /// 所以「自动隐藏闲置的播放器」不再让整张卡消失：闲置时播放器收成那几句提示。
    /// 只读一个 Defaults 键，不碰 `MusicManager`（每次布局都要问，要便宜）
    @MainActor
    static var isMusicWidgetShown: Bool {
        Defaults[.showStandardMediaControls]
    }

    /// 播放器此刻是不是真的在播（开着媒体控制，并且有活动会话；暂停着的曲目也算）。
    /// 「有播放器在板上」才成立的事看它：日历要不要让位、上游的歌词侧栏布局用不用得上
    @MainActor
    static var isPlayerActive: Bool {
        isMusicWidgetShown && MusicManager.shared.hasActiveSession
    }

    /// 放大后的播放器会不会多一行歌词（上游播放器自己的条件：歌词开着，并且日历「显示在播放器旁边」）
    @MainActor
    static var expandedMusicShowsLyrics: Bool {
        Defaults[.enableLyrics] && Defaults[.showCalendar] && Defaults[.showCalendarBesideMusicPlayer]
    }

    /// 放大后的完整播放器 / 番茄钟大圆环居中用的面板参考宽（不是紧凑流光声域卡的宽度）
    static let musicExpandedWidth: CGFloat = 376

    /// 流光声域（音乐）：在播是 NookX 那种小卡（封面、歌名歌手、三个圆钮、进度条），没在播是
    /// 「唤醒」提示加已装的播放器图标。上游的主页本来就有播放器，所以它默认打开。
    /// 紧凑宽度 216 对 NookX 真机实拍（2026-12-29 复测：流光声域 216 / 日历天气 212 / 系统面板 157，
    /// 三张卡时面板 700 左右）；之前按两张卡 694 反推成 376，比人家宽出一大截（用户反馈太宽）。
    /// 紧凑卡平时不抢剩余宽度（右边空着就空着，整排靠左排，同 NookX）；只有放大成完整播放器、
    /// 或板上只有它一张时才铺满整行（`prefersFullWidth`）
    @MainActor static let music = IslandWidgetDescriptor(
        id: "music",
        title: "流光声域",
        symbolName: "music.note",
        width: 216,
        prefersFullWidth: true,
        enabledByDefault: true,
        featureKey: nil,
        isAvailable: { isMusicWidgetShown },
        unavailableHint: "设置里「在灵动岛中显示媒体控制」是关的，流光声域不显示",
        makeView: { _ in
            AnyView(IslandMusicCard())
        },
        // 放大后是上游的完整播放器：随机 / 循环 / 输出设备那些自定义按钮都在它上面。
        // 按上游主页的内容区高排（200 − 页眉 32 − 内边距 16），多出一行歌词时再加一行
        makeExpandedView: { context in
            AnyView(MusicPlayerView(albumArtNamespace: context.albumArtNamespace))
        },
        expandedContentHeight: {
            openNotchSize.height - openNotchHeaderBaselineHeight - 16
                + (expandedMusicShowsLyrics ? inlineLyricsLineHeight : 0)
        },
        settingsRoute: .page(.flowSound)
    )

    /// 日历天气：时钟、日期和当月的格子，有下一个日程时出一行。
    /// 顶上那行天况、底下那行气温不是默认有的——只有别处已经把天气打开（锁屏天气开着、天气卡片开着、常驻图标选了天气）
    /// 才显示、才取，见 `IslandCalendarWeatherCard`。
    /// 开关就是设置里的「显示日历」；「显示在播放器旁边」关着时播放中不出现这张卡片
    ///（和上游一致；没在播的流光声域只是几句提示，不算播放器）。它是主页上唯一的卡片时、或者点名字放大后，
    /// 整行是完整的日历（周 / 月视图），和上游「主页没有播放器就把整行留给日历」一致；
    /// 紧凑的时候就是一张 240 宽的卡片，不去抢剩余宽度——左边一栏要放得下下一个日程的标题
    @MainActor static let calendar = IslandWidgetDescriptor(
        id: "calendar",
        title: "日历天气",
        symbolName: "calendar",
        width: 240,
        prefersFullWidth: true,
        featureKey: .showCalendar,
        isAvailable: {
            Defaults[.showCalendarBesideMusicPlayer] || !isPlayerActive
        },
        unavailableHint: "设置里「显示在播放器旁边」是关的，播放时不显示日历",
        makeView: { _ in
            AnyView(CalendarWidgetView(showsExpandedContent: false))
        },
        makeExpandedView: { _ in
            AnyView(CalendarWidgetView(showsExpandedContent: true))
        },
        settingsRoute: .detail(.calendarDetails)
    )

    /// 天气：当前温度与天况、最高最低、空气质量与日出日落。数据沿用锁屏天气那一套
    ///（要联网和定位），所以默认关，由用户在「添加组件」里自己加
    @MainActor static let weather = IslandWidgetDescriptor(
        id: "weather",
        title: "天气",
        symbolName: "cloud.sun",
        width: 136,
        enabledByDefault: false,
        featureKey: nil,
        keepsHomeTab: true,
        isAvailable: { true },
        makeView: { _ in
            AnyView(WeatherWidgetView())
        },
        settingsRoute: .detail(.lockScreenDetails)
    )

    /// 便签：最近三条，点一条进便签页。便签功能关着时没有内容。
    /// 卡片上的名字跟着 NookX 叫「临时笔记」（iMac 的页签和设置页仍叫便签 / 笔记）
    @MainActor static let notes = IslandWidgetDescriptor(
        id: "notes",
        title: "临时笔记",
        symbolName: "note.text",
        width: 124,
        enabledByDefault: false,
        featureKey: nil,
        keepsHomeTab: true,
        isAvailable: { Defaults[.enableNotes] },
        unavailableHint: "要先在设置里打开便签",
        makeView: { _ in
            AnyView(NotesWidgetView())
        },
        settingsRoute: .detail(.notesDetails)
    )

    /// 计时器：没在计时时常驻预设，一点就开；计时中显示倒计时与暂停 / 停止
    @MainActor static let timer = IslandWidgetDescriptor(
        id: "timer",
        title: "计时器",
        symbolName: "timer",
        // 内容区 124：一行预设「● 深度工作 …… 45:00」不截字
        width: 148,
        enabledByDefault: false,
        featureKey: nil,
        keepsHomeTab: true,
        isAvailable: { Defaults[.enableTimerFeature] },
        unavailableHint: "要先在设置里打开计时器",
        makeView: { _ in
            AnyView(TimerWidgetView())
        },
        settingsRoute: .detail(.timerDetails)
    )

    /// 番茄钟：专注 → 短休息 →（每 N 轮）长休息的循环（对标 NookX 的番茄钟卡）。空闲时是一张圆环卡，
    /// 点了播放后主页上别的卡片收起、换成居中的大圆环，收起后两侧翅膀接着显示状态。
    /// 没有功能开关，由用户在「添加组件」里自己加；宽度放得下 62 的环和四角 18 的圆钮
    @MainActor static let pomodoro = IslandWidgetDescriptor(
        id: "pomodoro",
        title: "番茄钟",
        symbolName: "timer",
        width: 148,
        enabledByDefault: false,
        featureKey: nil,
        keepsHomeTab: true,
        isAvailable: { true },
        makeView: { _ in
            AnyView(IslandPomodoroCard())
        },
        makeExpandedView: { _ in
            AnyView(IslandPomodoroBigRing())
        },
        expandedContentHeight: {
            // 和放大后的播放器同一档高：上游主页的内容区（200 − 页眉 32 − 内边距 16）
            openNotchSize.height - openNotchHeaderBaselineHeight - 16
        },
        settingsRoute: .page(.pomodoro)
    )

    /// 待办：昨天 / 今天 / 明天三颗日期 + 所选那一天的待办，点方框打勾；「…」里新增和排序。
    /// 放大后是完整页（`IslandTodoFullView`）：看板 / 日历 / 筛选。
    /// 数据是本机自己的待办（`IslandTodoStore`），不和系统「提醒事项」同步；没有功能开关，由用户在「添加组件」里自己加。
    /// 宽度放得下月份、三颗日期、菜单钮和一整行「方框 + 标题 + 重要圆点」
    @MainActor static let todo = IslandWidgetDescriptor(
        id: "todo",
        title: "待办",
        symbolName: "checklist",
        width: 236,
        prefersFullWidth: true,
        enabledByDefault: false,
        featureKey: nil,
        keepsHomeTab: true,
        isAvailable: { true },
        makeView: { _ in
            AnyView(IslandTodoCard())
        },
        // 放大后是完整页：看板 / 日历 / 筛选（对标 NookX）
        makeExpandedView: { _ in
            AnyView(IslandTodoFullView())
        },
        expandedContentHeight: {
            openNotchSize.height - openNotchHeaderBaselineHeight - 16
        },
        settingsRoute: .page(.todo)
    )

    /// 快捷指令：两行药丸按钮，点一下跑那个快捷指令（走 `/usr/bin/shortcuts run`），结果显示在刘海下方。
    /// 最多两个，在设置「快捷指令」页里选；没有功能开关，由用户在「添加组件」里自己加
    @MainActor static let shortcuts = IslandWidgetDescriptor(
        id: "shortcuts",
        title: "快捷指令",
        symbolName: "bolt.fill",
        width: 184,
        enabledByDefault: false,
        featureKey: nil,
        keepsHomeTab: true,
        isAvailable: { true },
        makeView: { _ in
            AnyView(IslandShortcutsCard())
        },
        settingsRoute: .page(.shortcuts)
    )

    /// 系统面板：CPU / 内存 / 磁盘三列读数 + 存储容量卡（对标 NookX 的系统面板卡）。
    /// 自己轻量采样，不依赖监控模块是否启用；岛展开时每 2 秒采一次
    @MainActor static let systemPanel = IslandWidgetDescriptor(
        id: "systemPanel",
        title: "系统面板",
        symbolName: "cpu",
        width: 184,
        enabledByDefault: false,
        featureKey: nil,
        keepsHomeTab: true,
        isAvailable: { true },
        makeView: { _ in
            AnyView(IslandSystemPanelCard())
        },
        settingsRoute: .page(.dashboard)
    )

    /// 照片：轮播一个文件夹（含子文件夹）里的照片，新的在前；空的时候点卡片 / 右键选文件夹。
    /// 没有功能开关，由用户在「添加组件」里自己加
    @MainActor static let photo = IslandWidgetDescriptor(
        id: "photo",
        title: "照片",
        symbolName: "photo.on.rectangle",
        width: 120,
        enabledByDefault: false,
        featureKey: nil,
        keepsHomeTab: true,
        isAvailable: { true },
        makeView: { _ in
            AnyView(IslandPhotoCard())
        },
        settingsRoute: .page(.dashboard)
    )

    /// 流光歌词：在播时显示歌名 / 歌手和当前一句歌词，上下各带一句邻句；跟着播放逐句滚
    @MainActor static let flowLyrics = IslandWidgetDescriptor(
        id: "flowLyrics",
        title: "流光歌词",
        symbolName: "music.note.list",
        width: 264,
        enabledByDefault: false,
        featureKey: nil,
        keepsHomeTab: true,
        isAvailable: { true },
        makeView: { _ in
            AnyView(IslandFlowLyricsCard())
        },
        settingsRoute: .page(.flowSound)
    )

    /// 镜子：摄像头预览。宽度按正方形算：内容区多高，卡就多宽
    @MainActor static let mirror = IslandWidgetDescriptor(
        id: "mirror",
        title: "镜子",
        symbolName: "web.camera",
        width: IslandWidgetBoard.cardHeight,
        featureKey: .showMirror,
        isAvailable: { WebcamManager.shared.cameraAvailable },
        unavailableHint: "没有可用的摄像头",
        makeView: { _ in
            AnyView(CameraPreviewView(webcamManager: WebcamManager.shared).scaledToFit())
        },
        settingsRoute: .detail(.appearanceDetails)
    )
}

/// 日历卡片：紧凑版是时钟 + 日期 + 月历格（天气行要别处开了天气才出），放大后（或独自占一行）是完整的日历
struct CalendarWidgetView: View {
    let showsExpandedContent: Bool

    @EnvironmentObject private var vm: DynamicIslandViewModel

    var body: some View {
        Group {
            if showsExpandedContent {
                StandaloneCalendarView()
            } else {
                IslandCalendarWeatherCard()
            }
        }
        .environmentObject(vm)
        // 与上游主页一致：鼠标停在日历上时不响应「滚动收起」和切歌手势
        .onHover { vm.isHoveringCalendar = $0 }
    }
}

// MARK: - 计时器

struct TimerWidgetView: View {
    @ObservedObject private var timer = TimerManager.shared
    @ObservedObject private var coordinator = DynamicIslandViewCoordinator.shared
    @Default(.timerPresets) private var presets
    @Default(.timerDisplayMode) private var timerDisplayMode

    private var isRunning: Bool {
        timer.isTimerActive || timer.isExternalTimerActive
    }

    var body: some View {
        if isRunning {
            runningView
        } else {
            idleView
        }
    }

    /// 没在计时：预设列在上方，「更多」贴底——卡片比内容高，两头对齐才不显得空。
    /// 三条预设连「更多」正好收满紧凑卡片的内容区（行高 21、间距 3）
    private var idleView: some View {
        VStack(alignment: .leading, spacing: 3) {
            ForEach(presets.prefix(3)) { preset in
                Button {
                    timer.startTimer(duration: preset.duration, name: preset.name, preset: preset)
                } label: {
                    HStack(spacing: 6) {
                        Circle()
                            .fill(preset.color)
                            .frame(width: 7, height: 7)
                        Text(preset.name)
                            .lineLimit(1)
                            .foregroundStyle(.white.opacity(0.85))
                        Spacer(minLength: 0)
                        Text(preset.formattedDuration)
                            .monospacedDigit()
                            .foregroundStyle(.white.opacity(0.45))
                    }
                    .font(.system(size: 11, weight: .medium))
                    .padding(.horizontal, 8)
                    .frame(height: 21)
                    .background(Color.white.opacity(0.08), in: Capsule())
                }
                .buttonStyle(.plain)
            }
            if presets.isEmpty {
                Text("还没有预设")
                    .font(.caption2)
                    .foregroundStyle(.white.opacity(0.45))
            }
            Spacer(minLength: 0)
            // 计时器是页签时「更多」才有处可去；弹窗模式的入口在页眉上，这里不重复
            if timerDisplayMode == .tab {
                Button {
                    coordinator.currentView = .timer
                } label: {
                    Label("更多", systemImage: "ellipsis")
                        .font(.system(size: 10, weight: .medium))
                        .foregroundStyle(.white.opacity(0.5))
                }
                .buttonStyle(.plain)
                .help("打开计时器页")
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }

    /// 计时中：剩下的时间是这张卡片的全部内容，居中放大
    private var runningView: some View {
        VStack(spacing: 5) {
            Text(timer.activeSource == .external ? "系统时钟" : timer.timerName)
                .font(.system(size: 10, weight: .medium))
                .foregroundStyle(.white.opacity(0.5))
                .lineLimit(1)
            Text(timer.formattedTimeRemaining)
                .font(.system(size: 24, weight: .semibold, design: .rounded))
                .monospacedDigit()
                .foregroundStyle(timer.timerColor)
                .lineLimit(1)
                .minimumScaleFactor(0.6)
                .contentTransition(.numericText())
                .frame(maxWidth: .infinity)
            HStack(spacing: 6) {
                if timer.allowsManualInteraction {
                    Button {
                        if timer.isPaused {
                            timer.resumeTimer()
                        } else {
                            timer.pauseTimer()
                        }
                    } label: {
                        Image(systemName: timer.isPaused ? "play.fill" : "pause.fill")
                            .font(.system(size: 10, weight: .semibold))
                            .foregroundStyle(.white.opacity(0.8))
                            .frame(width: 22, height: 22)
                            .background(Color.white.opacity(0.12), in: Circle())
                    }
                    .buttonStyle(.plain)
                    .help(timer.isPaused ? "继续" : "暂停")
                }
                Button {
                    timer.stopTimer()
                } label: {
                    Image(systemName: "stop.fill")
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundStyle(.white.opacity(0.8))
                        .frame(width: 22, height: 22)
                        .background(Color.white.opacity(0.12), in: Circle())
                }
                .buttonStyle(.plain)
                .help("停止")
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

// MARK: - 便签

struct NotesWidgetView: View {
    @Default(.savedNotes) private var notes
    @ObservedObject private var coordinator = DynamicIslandViewCoordinator.shared

    private static let palette: [Color] = [.yellow, .blue, .red, .green]

    /// 置顶的在前，其余按修改时间
    private var recent: [NoteItem] {
        notes.sorted {
            if $0.isPinned != $1.isPinned { return $0.isPinned }
            return $0.modificationDate > $1.modificationDate
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            if recent.isEmpty {
                Text("还没有便签")
                    .font(.system(size: 11))
                    .foregroundStyle(.white.opacity(0.45))
            } else {
                ForEach(recent.prefix(3)) { note in
                    Button {
                        coordinator.currentView = .notes
                    } label: {
                        HStack(spacing: 5) {
                            Circle()
                                .fill(Self.palette[min(max(note.colorIndex, 0), Self.palette.count - 1)])
                                .frame(width: 6, height: 6)
                            Text(note.title.isEmpty ? note.content : note.title)
                                .lineLimit(1)
                                .truncationMode(.tail)
                                .foregroundStyle(.white.opacity(0.8))
                        }
                        .font(.system(size: 11))
                    }
                    .buttonStyle(.plain)
                    .help(note.title)
                }
            }
            Spacer(minLength: 8)
            Button {
                coordinator.currentView = .notes
            } label: {
                Label("新建", systemImage: "plus")
                    .font(.system(size: 10, weight: .medium))
                    .foregroundStyle(.white.opacity(0.5))
            }
            .buttonStyle(.plain)
            .help("打开便签页")
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }
}
