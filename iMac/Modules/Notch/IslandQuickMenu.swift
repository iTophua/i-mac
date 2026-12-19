import Defaults
import SwiftUI

/// 灵动岛右键快切菜单（对标 NookX）：高频开关不埋在设置深处，在岛上右键即达。
/// 挂在 ContentView 的 contextMenu 上，收起态、展开态都能右键
///
/// 菜单项是打开时现搭、关掉就销毁的，`onChange` 在这里靠不住——改设置带来的连带动作
/// （重建窗口、重排位置）都写在各自的 Binding 的 set 里
struct IslandQuickMenu: View {
    var body: some View {
        Button("灵动岛设置…") {
            // 与岛头的齿轮一致：直达「灵动岛」模块设置页
            ModuleSettingsShortcut.open(moduleID: "notch")
        }

        Divider()

        Picker("展开方式", selection: opensOnHover) {
            Text("鼠标悬停时展开").tag(true)
            Text("点按后展开").tag(false)
        }
        Toggle("Show on all displays", isOn: showsOnAllDisplays)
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
        Toggle("全屏 app 下隐藏", isOn: hidesInFullscreen)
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

    /// 与设置页「悬停时展开刘海」同一个开关，连带动作也一样：关掉悬停后手势要开着，
    /// 否则没法用滑动展开
    private var opensOnHover: Binding<Bool> {
        Binding(
            get: { Defaults[.openNotchOnHover] },
            set: { value in
                Defaults[.openNotchOnHover] = value
                if !value { Defaults[.enableGestures] = true }
            }
        )
    }

    /// 与设置页同一个开关：改了要通知窗口层按新的显示器数量建 / 拆刘海。
    /// 通知里会关掉承载这个菜单的窗口，不能在菜单动作的调用栈里同步发——排到下一轮
    private var showsOnAllDisplays: Binding<Bool> {
        Binding(
            get: { Defaults[.showOnAllDisplays] },
            set: { value in
                Defaults[.showOnAllDisplays] = value
                DispatchQueue.main.async {
                    NotificationCenter.default.post(name: Notification.Name.showOnAllDisplaysChanged, object: nil)
                }
            }
        )
    }

    /// 关怀提醒的四个开关（和设置 → 提醒里是同一组；间隔、时段在那里调）
    private func careSetting<Value>(_ key: Defaults.Keys.Key<Value>) -> Binding<Value> {
        Binding(
            get: { Defaults[key] },
            set: { Defaults[key] = $0 }
        )
    }

    /// 通知免打扰的手动开关（和设置 → 提醒里是同一个）
    private var doNotDisturb: Binding<Bool> {
        Binding(
            get: { Defaults[.islandDoNotDisturbManual] },
            set: { Defaults[.islandDoNotDisturbManual] = $0 }
        )
    }

    /// 一侧的常驻图标（和设置 → 外观 → 收起态里是同一组；空字符串 = 不显示）
    private func residentIcon(_ key: Defaults.Keys.Key<String>) -> Binding<String> {
        Binding(
            get: { Defaults[key] },
            set: { Defaults[key] = $0 }
        )
    }

    /// 设置页是个三档选择器（总是 / 仅当前播放的全屏 / 永不），两处都读它来决定隐藏与否。
    /// 菜单里只放得下一档：开 = 总是隐藏，关 = 永不隐藏；第三档去设置里选
    private var hidesInFullscreen: Binding<Bool> {
        Binding(
            get: { Defaults[.hideNotchOption] != .never },
            set: { value in
                Defaults[.hideNotchOption] = value ? .always : .never
                Defaults[.enableFullscreenMediaDetection] = value
            }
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
