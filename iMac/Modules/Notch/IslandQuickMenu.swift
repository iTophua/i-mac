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
            // 与岛头的齿轮一致：打开灵动岛主窗口
            ModuleSettingsShortcut.open(moduleID: "notch")
        }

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

    // 展开方式 / 多屏显示 / 全屏时隐藏：和灵动岛主窗口「主页」里的同名行共用同一组绑定（IslandSettingBindings），
    // 连带动作写在那里

    /// 关怀提醒的四个开关（和主窗口「实时活动」里是同一组；间隔在那里调，时段在「关怀提醒与免打扰」里）
    private func careSetting<Value>(_ key: Defaults.Keys.Key<Value>) -> Binding<Value> {
        Binding(
            get: { Defaults[key] },
            set: { Defaults[key] = $0 }
        )
    }

    /// 通知免打扰的手动开关（和「实时活动 › 关怀提醒与免打扰」里是同一个）
    private var doNotDisturb: Binding<Bool> {
        Binding(
            get: { Defaults[.islandDoNotDisturbManual] },
            set: { Defaults[.islandDoNotDisturbManual] = $0 }
        )
    }

    /// 一侧的常驻图标（和主窗口「主页」的图标格是同一组；空字符串 = 不显示）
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
