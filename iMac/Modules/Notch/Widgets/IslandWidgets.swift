import Defaults
import SwiftUI

/// 内置的主页小组件清单（注册顺序即默认顺序）
///
/// 「可用」与「打开」是两回事：`isAvailable` 回答此刻有没有内容可显示（没在播曲目的
/// 播放器、没摄像头的镜子），`featureKey` 是用户的功能开关。两者都为真卡片才出现
enum IslandWidgets {
    @MainActor static var builtIn: [IslandWidgetDescriptor] {
        [
            music,
            calendar,
            weather,
            notes,
            timer,
            mirror,
        ]
    }

    /// 此刻播放器有没有内容可显示（与上游主页的 shouldShowMusicPlayer 同一条规则）
    @MainActor
    static var isMusicShown: Bool {
        Defaults[.showStandardMediaControls]
            && (!Defaults[.autoHideInactiveNotchMediaPlayer] || MusicManager.shared.hasActiveSession)
    }

    /// 音乐播放器：沿用灵动岛原来的播放器，吃掉一排里剩下的宽度。
    /// 上游的主页本来就有播放器，所以它默认打开。
    /// 宽度下限是量出来的：这个播放器自己排下来至少要 360 出头才不溢出
    ///（上游 640 宽的主页里它其实已经溢出二十多点，被日历的左内边距遮住了）
    @MainActor static let music = IslandWidgetDescriptor(
        id: "music",
        title: "音乐",
        symbolName: "music.note",
        width: 380,
        fillsRemainingWidth: true,
        enabledByDefault: true,
        featureKey: nil,
        // 播放器在上游是按主页整个内容区排的（200 减页眉和内边距）
        contentHeight: IslandWidgetBoard.standardContentHeight,
        isAvailable: { isMusicShown },
        unavailableHint: "没有在播的曲目时播放器不显示",
        makeView: { context in
            AnyView(MusicPlayerView(albumArtNamespace: context.albumArtNamespace))
        }
    )

    /// 日历：紧凑卡片沿用「播放器旁边」那个日程面板（215 宽、120 高，上游给它的尺寸）。
    /// 开关就是设置里的「显示日历」；「显示在播放器旁边」关着时播放中不出现这张卡片
    ///（和上游一致）。它是主页上唯一的卡片时整行留给完整的日历（周 / 月视图），
    /// 和上游「主页没有播放器就把整行留给日历」一致
    @MainActor static let calendar = IslandWidgetDescriptor(
        id: "calendar",
        title: "日历",
        symbolName: "calendar",
        width: HomeWidgetsLayout.calendarWidth + 16,
        prefersFullWidth: true,
        featureKey: .showCalendar,
        isAvailable: {
            Defaults[.showCalendarBesideMusicPlayer] || !isMusicShown
        },
        unavailableHint: "设置里「显示在播放器旁边」是关的，播放时不显示日历",
        makeView: { _ in
            AnyView(CalendarWidgetView(showsExpandedContent: false))
        },
        makeExpandedView: { _ in
            AnyView(CalendarWidgetView(showsExpandedContent: true))
        }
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
        }
    )

    /// 便签：最近三条，点一条进便签页。便签功能关着时没有内容
    @MainActor static let notes = IslandWidgetDescriptor(
        id: "notes",
        title: "便签",
        symbolName: "note.text",
        width: 124,
        enabledByDefault: false,
        featureKey: nil,
        keepsHomeTab: true,
        isAvailable: { Defaults[.enableNotes] },
        unavailableHint: "要先在设置里打开便签",
        makeView: { _ in
            AnyView(NotesWidgetView())
        }
    )

    /// 计时器：没在计时时常驻预设，一点就开；计时中显示倒计时与暂停 / 停止
    @MainActor static let timer = IslandWidgetDescriptor(
        id: "timer",
        title: "计时器",
        symbolName: "timer",
        width: 136,
        enabledByDefault: false,
        featureKey: nil,
        keepsHomeTab: true,
        isAvailable: { Defaults[.enableTimerFeature] },
        unavailableHint: "要先在设置里打开计时器",
        makeView: { _ in
            AnyView(TimerWidgetView())
        }
    )

    /// 镜子：摄像头预览
    @MainActor static let mirror = IslandWidgetDescriptor(
        id: "mirror",
        title: "镜子",
        symbolName: "web.camera",
        width: HomeWidgetsLayout.mirrorWidth,
        featureKey: .showMirror,
        isAvailable: { WebcamManager.shared.cameraAvailable },
        unavailableHint: "没有可用的摄像头",
        makeView: { _ in
            AnyView(CameraPreviewView(webcamManager: WebcamManager.shared).scaledToFit())
        }
    )
}

/// 日历卡片：紧凑版是播放器旁边那个日程面板，放大后（或独自占一行）是完整的日历
struct CalendarWidgetView: View {
    let showsExpandedContent: Bool

    @EnvironmentObject private var vm: DynamicIslandViewModel

    var body: some View {
        Group {
            if showsExpandedContent {
                StandaloneCalendarView()
            } else {
                CalendarView()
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

    /// 没在计时：预设列在上方，「更多」贴底——卡片比内容高，两头对齐才不显得空
    private var idleView: some View {
        VStack(alignment: .leading, spacing: 4) {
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
                    .frame(height: 22)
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
