import Combine
import Defaults
import SwiftUI

/// 灵动岛右键快切菜单（对标 NookX）：高频开关不埋在设置深处，在岛上右键即达。
/// 挂在 ContentView 的 contextMenu 上，收起态、展开态都能右键
///
/// 改设置带来的连带动作（重建窗口、重排位置）都写在各自的 Binding 的 set 里——菜单里没有
/// `onChange` 可用。菜单内容只在搭出来时算一遍，要跟着状态变的地方得自己订阅（见「新建计时」）
struct IslandQuickMenu: View {
    /// 这张右键菜单挂在哪块屏的 ContentView 上，就用那块的视图模型（多屏时每屏一套）
    let viewModel: DynamicIslandViewModel

    /// 菜单内容不跟着岛的状态刷新：子菜单是岛第一次搭出来时算好的，之后谁变了它都不重算。
    /// 计时器得自己盯着——不然计时正走着时再右键，「新建计时」里还是那一列时长（点了会把原计时顶掉）
    @StateObject private var timerState = TimerMenuStateModel()
    @Default(.islandBackgroundStyle) private var backgroundStyle
    /// 选了外观材质就关掉主题：主题盖在展开态上，不关的话这里选了也看不见效果
    @Default(.islandThemeEnabled) private var themeEnabled

    var body: some View {
        Button("灵动岛设置…") {
            // 与岛头的齿轮一致：打开灵动岛设置（设置中心的模块页）
            ModuleSettingsShortcut.open(moduleID: "notch")
        }
        newTimerMenu

        Divider()

        Picker("展开方式", selection: IslandSettingBindings.expandsOnHoverOrClick) {
            Text("鼠标悬停时展开").tag(true)
            Text("点按后展开").tag(false)
        }
        Toggle("Show on all displays", isOn: IslandSettingBindings.showsOnAllDisplays)
        Picker("External display style", selection: externalDisplayStyle) {
            ForEach(ExternalDisplayStyle.allCases, id: \.self) { style in
                Text(style.localizedName).tag(style)
            }
        }

        Menu("外观") {
            Toggle("Enable window shadow", isOn: Binding(
                get: { Defaults[.enableShadow] },
                set: { Defaults[.enableShadow] = $0 }
            ))
            Toggle("Corner radius scaling", isOn: Binding(
                get: { Defaults[.cornerRadiusScaling] },
                set: { Defaults[.cornerRadiusScaling] = $0 }
            ))
        }
        Toggle("全屏 app 下隐藏", isOn: IslandSettingBindings.hidesInFullscreen)
        // 对标 NookX 右键的「灵动岛外观 ▸」：纯黑色 / 毛玻璃 / 液态玻璃 / 仿液态
        Menu("灵动岛外观") {
            ForEach(IslandBackgroundStyle.allCases) { style in
                Button {
                    backgroundStyle = style
                    if themeEnabled { themeEnabled = false }
                } label: {
                    if backgroundStyle == style {
                        Label(style.title, systemImage: "checkmark")
                    } else {
                        Text(style.title)
                    }
                }
            }
        }
        Toggle("勿扰（通知不弹出）", isOn: doNotDisturb)
        Menu("关怀提醒") {
            Toggle("喝水提醒", isOn: careSetting(.careWaterEnabled))
            Toggle("久坐提醒", isOn: careSetting(.careSedentaryEnabled))
            Toggle("入睡提醒", isOn: careSetting(.careSleepEnabled))
            Toggle("下班提醒", isOn: careSetting(.careOffWorkEnabled))
        }
        Menu("常驻图标显示") {
            Picker("左侧", selection: residentIcon(.islandResidentIconLeading)) {
                Text("不显示").tag("")
                ForEach(IslandResidentIcon.allCases) { icon in
                    Label(icon.title, systemImage: icon.symbolName).tag(icon.rawValue)
                }
            }
            Picker("右侧", selection: residentIcon(.islandResidentIconTrailing)) {
                Text("不显示").tag("")
                ForEach(IslandResidentIcon.allCases) { icon in
                    Label(icon.title, systemImage: icon.symbolName).tag(icon.rawValue)
                }
            }
            Divider()
            Toggle("播放时显示当前歌词", isOn: Binding(
                get: { Defaults[.islandWingLyrics] },
                set: { Defaults[.islandWingLyrics] = $0 }
            ))
        }
        // 和设置「主页 › 实时交互」里是同一个开关：左侧翅膀换成前台应用的名字和图标
        Toggle("前台应用联动", isOn: Binding(
            get: { Defaults[.islandFrontAppLink] },
            set: { Defaults[.islandFrontAppLink] = $0 }
        ))

        Divider()

        Button("关于 iMac") {
            // 和设置窗口一样先把自己提到前台，不然关于面板可能压在别人的窗口后面
            NSApp.activate(ignoringOtherApps: true)
            NSApp.orderFrontStandardAboutPanel(nil)
        }
        if UpdateCoordinator.shared.isActive {
            Button("检查更新…") { UpdateCoordinator.shared.checkOrShow() }
        }
        Button("在 GitHub 上反馈问题…") {
            if let url = URL(string: "https://github.com/iTophua/i-mac/issues") {
                NSWorkspace.shared.open(url)
            }
        }
        Divider()
        Button("退出 iMac") { NSApp.terminate(nil) }
            .keyboardShortcut("q")
    }

    // 展开方式 / 多屏显示 / 全屏时隐藏：和灵动岛设置「主页」里的同名行共用同一组绑定（IslandSettingBindings），
    // 连带动作写在那里

    /// 右键快捷新建一个倒计时（对标 NookX 右键菜单的「新建计时」）。上游的手动计时只有一个：已经有计时在走的时候
    /// 再新建会把原来那个停掉——所以这时不给时长，只给「停止」，免得手一滑把正走着的计时弄丢
    @ViewBuilder
    private var newTimerMenu: some View {
        Menu("新建计时") {
            if timerState.state == .idle {
                ForEach(Self.quickDurations, id: \.self) { minutes in
                    Button(minutes < 60 ? "\(minutes) 分钟" : "\(minutes / 60) 小时") {
                        startTimer(minutes: minutes)
                    }
                }
            } else {
                Text(Self.timerStateText(timerState.state))
                Button("停止计时") { TimerManager.shared.stopTimer() }
            }
        }
    }

    private static let quickDurations: [Int] = [5, 10, 15, 20, 25, 30, 45, 60]

    private static func timerStateText(_ state: TimerMenuState) -> String {
        switch state {
        case .idle: return ""
        case .running: return "已有计时在走"
        case .paused: return "计时已暂停"
        case .finished: return "计时已结束"
        }
    }

    /// 起一个倒计时；计时器设在页签模式时顺手展开到计时页，看得见它
    private func startTimer(minutes: Int) {
        let manager = TimerManager.shared
        manager.startTimer(duration: TimeInterval(minutes * 60))
        if Defaults[.enableTimerFeature], Defaults[.timerDisplayMode] == .tab {
            viewModel.open(target: .timer)
        }
    }

    /// 关怀提醒的四个开关（和设置「实时活动」页里是同一组；间隔、时段都在那一页调）
    private func careSetting<Value>(_ key: Defaults.Keys.Key<Value>) -> Binding<Value> {
        Binding(
            get: { Defaults[key] },
            set: { Defaults[key] = $0 }
        )
    }

    /// 通知免打扰的手动开关（和设置「实时活动 › 免打扰 › 现在开启」是同一个）
    private var doNotDisturb: Binding<Bool> {
        Binding(
            get: { Defaults[.islandDoNotDisturbManual] },
            set: { Defaults[.islandDoNotDisturbManual] = $0 }
        )
    }

    /// 一侧的常驻图标（和设置「主页」的图标格是同一组；空字符串 = 不显示）
    private func residentIcon(_ key: Defaults.Keys.Key<String>) -> Binding<String> {
        Binding(
            get: { Defaults[key] },
            set: { Defaults[key] = $0 }
        )
    }

    /// 只对没有刘海的屏幕生效（内置刘海屏的形状是硬件定的）。改了窗口的外框尺寸会变，
    /// 同设置页：发刘海高度变化的通知让它重排
    private var externalDisplayStyle: Binding<ExternalDisplayStyle> {
        Binding(
            get: { Defaults[.externalDisplayStyle] },
            set: { value in
                Defaults[.externalDisplayStyle] = value
                DispatchQueue.main.async {
                    NotificationCenter.default.post(name: Notification.Name.notchHeightChanged, object: nil)
                }
            }
        )
    }
}

/// 「新建计时」子菜单认的几种计时状态
private enum TimerMenuState: Equatable {
    case idle, running, paused, finished
}

/// 把 TimerManager 的几路状态归成一个「只在状态真变了才发值」的对象。
/// 不能直接 @ObservedObject TimerManager：剩余时间每秒变一次，菜单跟着重算的话 SwiftUI 会把
/// 子菜单的 NSMenu 重建一遍——正悬停着会每秒闪没一次，点不到「停止计时」
private final class TimerMenuStateModel: ObservableObject {
    @Published var state: TimerMenuState = .idle
    private var cancellables = Set<AnyCancellable>()

    init() {
        let manager = TimerManager.shared
        manager.$isTimerActive
            .combineLatest(manager.$isPaused, manager.$isOvertime, manager.$isFinished)
            .map { active, paused, overtime, finished -> TimerMenuState in
                guard active else { return .idle }
                if finished || overtime { return .finished }
                return paused ? .paused : .running
            }
            .removeDuplicates()
            .sink { [weak self] state in self?.state = state }
            .store(in: &cancellables)
    }
}
