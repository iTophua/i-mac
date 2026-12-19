import AppKit
import Defaults
import SwiftUI

// MARK: - 通用设置：各段

/// 灵动岛主窗口「通用设置」页的各段，搬的是上游 `AtollGeneralSettings` 的 `body`。
/// 上游那一页里已经搬去别处的行不在这里：「启用简约界面」在本页的「灵动岛」一段；「在所有显示器上显示」「自动切换显示器」
/// 「截图录制时隐藏」「网络状态提示」在通用页；「刘海上的一行开关」和手势两节各在自己的页；
/// 登录自启和退出在 embedded 模式下本来就不显示
struct IslandGeneralSections: View {
    var body: some View {
        VStack(alignment: .leading, spacing: 25) {
            IslandGeneralUIModeSection()
            IslandGeneralSystemSection()
            IslandGeneralCaffeineSection()
            IslandGeneralNotchHeightSection()
        }
    }
}

// MARK: 界面模式

/// 上游「界面模式」一节剩下的两行：极简界面的总开关在本页的「灵动岛」一段，这里只有电池的
private struct IslandGeneralUIModeSection: View {
    @Default(.enableMinimalisticUI) private var enableMinimalisticUI
    @Default(.showBatteryIndicator) private var showBatteryIndicator
    @Default(.showMinimalisticBatteryIndicator) private var showMinimalisticBatteryIndicator
    @Default(.showBatteryPercentInside) private var showBatteryPercentInside

    var body: some View {
        IslandSection("电池图标", icon: "battery.100percent", reset: IslandReset([
            .init(.showMinimalisticBatteryIndicator),
            .init(.showBatteryPercentInside),
        ])) {
            IslandToggleRow(
                title: "显示电池指示器",
                info: "极简界面下在刘海里放一个小电池；极简界面的开关在上面「灵动岛」那一段",
                isOn: $showMinimalisticBatteryIndicator,
                enabled: enableMinimalisticUI
            )
            IslandToggleRow(
                title: "在电池图标内显示百分比",
                info: "百分比画在电池图标里面；关掉就摆在图标旁边",
                isOn: $showBatteryPercentInside,
                enabled: !batteryPercentLocked
            )
        }
    }

    /// 百分比画在刘海正显示的那块电池里，得先有电池可画：刘海里不显示电池、
    /// 或者极简界面下小电池关着时都不能改（上游 `.disabled` 里的条件原样）
    private var batteryPercentLocked: Bool {
        !showBatteryIndicator || (enableMinimalisticUI && !showMinimalisticBatteryIndicator)
    }
}

// MARK: 系统功能

/// 上游「系统功能」一节剩下的一行：指定一块屏幕（「菜单栏图标」那个键只管上游自己的菜单栏入口，
/// iMac 里那个入口没启用，拨了没反应，不搬）
private struct IslandGeneralSystemSection: View {
    @Default(.showOnAllDisplays) private var showOnAllDisplays
    @ObservedObject private var coordinator = DynamicIslandViewCoordinator.shared
    /// 接着的屏幕的名字；插拔显示器以后重列
    @State private var screens: [String] = NSScreen.screens.compactMap(\.localizedName)

    /// 屏幕名字有长有短，弹出块比默认的 140 宽一截，免得名字被截掉
    private static let screenPopupWidth: CGFloat = 226

    var body: some View {
        IslandSection("系统功能", icon: "gearshape.2", reset: IslandReset([
            // 指定的那块屏幕不是 Defaults 键，是协调器上的 @AppStorage；没指定过时就是主屏
            .init(
                name: "preferred_screen_name",
                isDefault: { DynamicIslandViewCoordinator.shared.preferredScreen == Self.defaultScreenName },
                reset: { DynamicIslandViewCoordinator.shared.preferredScreen = Self.defaultScreenName }
            ),
        ])) {
            IslandPopupRow(
                title: "指定一块屏幕",
                info: "只在这一块屏幕上显示灵动岛；显示策略选了「所有屏幕」时无效",
                selection: $coordinator.preferredScreen,
                options: screens,
                titles: { $0 },
                enabled: !showOnAllDisplays,
                width: Self.screenPopupWidth
            )
        }
        // 插拔显示器后把列表重列一遍（上游挂在选择器上的那一条）
        .onChange(of: NSScreen.screens) { _, _ in
            screens = NSScreen.screens.compactMap(\.localizedName)
        }
    }

    /// 「指定一块屏幕」的默认值是主屏的名字（上游没存过时用的就是主屏）。
    /// `NSScreen.main` 跟着键盘焦点走，拿它比会让「重置」忽亮忽灭，这里取排在最前的那块（系统设置里的主显示器）
    private static var defaultScreenName: String {
        NSScreen.screens.first?.localizedName ?? "Unknown"
    }
}

// MARK: 防休眠

/// 上游「防休眠（Caffeine）」一节：开着期间 Mac 不会自己睡过去
private struct IslandGeneralCaffeineSection: View {
    @Default(.keepAwakeEnabled) private var keepAwakeEnabled
    @Default(.keepAwakeAlsoDisplay) private var keepAwakeAlsoDisplay
    @Default(.showKeepAwakeHeaderToggle) private var showKeepAwakeHeaderToggle

    var body: some View {
        IslandSection("防休眠", icon: "cup.and.saucer.fill", reset: IslandReset([
            // 咖啡杯提示不在这里发：键写回去以后行上的 onChange 会照常发一次，这里再发就重复了
            .init(.keepAwakeEnabled) { CaffeineManager.shared.refresh() },
            .init(.keepAwakeAlsoDisplay) { CaffeineManager.shared.refresh() },
            .init(.showKeepAwakeHeaderToggle),
        ])) {
            IslandToggleRow(
                title: "保持唤醒",
                info: "开启期间阻止空闲睡眠；手动睡眠（合盖、睡眠菜单）不受影响",
                isOn: $keepAwakeEnabled
            )
            .onChange(of: keepAwakeEnabled) { _, enabled in
                CaffeineManager.shared.refresh()
                Self.presentKeepAwakeFeedback(enabled: enabled)
            }
            IslandToggleRow(
                title: "同时保持屏幕常亮",
                info: "屏幕也不会自己熄灭",
                isOn: $keepAwakeAlsoDisplay,
                enabled: keepAwakeEnabled
            )
            .onChange(of: keepAwakeAlsoDisplay) { _, _ in
                CaffeineManager.shared.refresh()
                if keepAwakeEnabled {
                    Self.presentKeepAwakeFeedback(enabled: true)
                }
            }
            IslandToggleRow(
                title: "在灵动岛头部显示快捷开关",
                info: "展开后的页眉里放一个咖啡杯按钮，点一下开关防休眠",
                isOn: $showKeepAwakeHeaderToggle
            )
        }
    }

    /// 防休眠开关的反馈：灵动岛弹出咖啡杯 HUD（已开启 / 已关闭）。
    /// 照上游 `AtollGeneralSettings.presentKeepAwakeFeedback` 复制的一份（那边是 private 的）
    private static func presentKeepAwakeFeedback(enabled: Bool) {
        DynamicIslandViewCoordinator.shared.toggleSneakPeek(
            status: true,
            type: .caffeine,
            duration: 2.0,
            value: enabled ? 1 : 0
        )
    }
}

// MARK: 刘海高度

/// 上游「刘海高度」一节：有刘海的屏幕和没有刘海的屏幕各选一种算法，选了「自定义高度」才出来滑杆
private struct IslandGeneralNotchHeightSection: View {
    @Default(.notchHeightMode) private var notchHeightMode
    @Default(.notchHeight) private var notchHeight
    @Default(.nonNotchHeightMode) private var nonNotchHeightMode
    @Default(.nonNotchHeight) private var nonNotchHeight

    /// 两个选择器里三档的先后照上游
    private static let notchDisplayModes: [WindowHeightMode] = [.matchRealNotchSize, .matchMenuBar, .custom]
    private static let nonNotchDisplayModes: [WindowHeightMode] = [.matchMenuBar, .matchRealNotchSize, .custom]

    var body: some View {
        IslandSection("刘海高度", icon: "ruler", reset: IslandReset([
            // 模式和高度是一对：换回默认档位后上游的 onChange 会把高度定成 38（键的出厂值是 32），
            // 所以两个值都算「默认」，不然重置一次按钮还亮着
            .init(
                name: "notch.height",
                isDefault: { Defaults[.notchHeightMode] == .matchRealNotchSize && [32, 38].contains(Int(Defaults[.notchHeight])) },
                reset: {
                    notchHeightMode = .matchRealNotchSize
                    Defaults[.notchHeight] = 38
                    Self.notifyWindowsResized()
                }
            ),
            .init(
                name: "nonnotch.height",
                isDefault: { Defaults[.nonNotchHeightMode] == .matchMenuBar && [24, 32].contains(Int(Defaults[.nonNotchHeight])) },
                reset: {
                    nonNotchHeightMode = .matchMenuBar
                    Defaults[.nonNotchHeight] = 24
                    Self.notifyWindowsResized()
                }
            ),
        ])) {
            IslandPopupRow(
                title: "有刘海的屏幕",
                info: "内建屏这种有真刘海的屏幕上，岛有多高",
                selection: $notchHeightMode,
                options: Self.notchDisplayModes,
                titles: \.islandTitle
            )
            .onChange(of: notchHeightMode) { _, mode in
                applyNotchDisplayMode(mode)
            }
            if notchHeightMode == .custom {
                IslandSliderRow(title: "有刘海屏幕的自定义大小", value: notchHeightValue, range: 15...45, step: 1) { "\(Int($0)) pt" }
                    .onChange(of: notchHeight) { _, _ in
                        NotificationCenter.default.post(name: Notification.Name.notchHeightChanged, object: nil)
                    }
            }
            IslandPopupRow(
                title: "没有刘海的屏幕",
                info: "外接屏这种没有刘海的屏幕上，岛有多高",
                selection: $nonNotchHeightMode,
                options: Self.nonNotchDisplayModes,
                titles: \.islandTitle
            )
            .onChange(of: nonNotchHeightMode) { _, mode in
                applyNonNotchDisplayMode(mode)
            }
            if nonNotchHeightMode == .custom {
                IslandSliderRow(title: "没有刘海屏幕的自定义大小", value: nonNotchHeightValue, range: 0...40, step: 1) { "\(Int($0)) pt" }
                    .onChange(of: nonNotchHeight) { _, _ in
                        NotificationCenter.default.post(name: Notification.Name.notchHeightChanged, object: nil)
                    }
            }
        }
    }

    /// 滑杆走 Double，键里存的是 CGFloat
    private var notchHeightValue: Binding<Double> {
        Binding(
            get: { Double(notchHeight) },
            set: { notchHeight = CGFloat($0) }
        )
    }

    private var nonNotchHeightValue: Binding<Double> {
        Binding(
            get: { Double(nonNotchHeight) },
            set: { nonNotchHeight = CGFloat($0) }
        )
    }

    /// 换了算法高度也跟着定一个值（上游 onChange 里的数字原样），再让窗口层重量一次
    private func applyNotchDisplayMode(_ mode: WindowHeightMode) {
        switch mode {
        case .matchRealNotchSize:
            notchHeight = 38
        case .matchMenuBar:
            notchHeight = 44
        case .custom:
            notchHeight = 38
        }
        NotificationCenter.default.post(name: Notification.Name.notchHeightChanged, object: nil)
    }

    private func applyNonNotchDisplayMode(_ mode: WindowHeightMode) {
        switch mode {
        case .matchMenuBar:
            nonNotchHeight = 24
        case .matchRealNotchSize:
            nonNotchHeight = 32
        case .custom:
            nonNotchHeight = 32
        }
        NotificationCenter.default.post(name: Notification.Name.notchHeightChanged, object: nil)
    }

    /// 高度变了窗口的尺寸要跟着变：窗口层只认这个通知
    private static func notifyWindowsResized() {
        DispatchQueue.main.async {
            NotificationCenter.default.post(name: Notification.Name.notchHeightChanged, object: nil)
        }
    }
}

/// 刘海高度三档的中文名：照上游 zh-Hans 的译文，Notch 写成刘海。只给这个文件用
fileprivate extension WindowHeightMode {
    var islandTitle: String {
        switch self {
        case .matchRealNotchSize: "匹配真刘海大小"
        case .matchMenuBar: "匹配菜单栏高度"
        case .custom: "自定义高度"
        }
    }
}

// MARK: 搜索

extension IslandGeneralSections {
    /// 搜索用：每一行的标题（必须和行的 title 一字不差）和中文关键词
    static let searchEntries: [(title: String, keywords: [String])] = [
        ("显示电池指示器", ["电池", "极简界面", "电量", "电池图标", "battery"]),
        ("在电池图标内显示百分比", ["电池", "百分比", "电量", "极简界面", "battery"]),
        ("指定一块屏幕", ["显示器", "屏幕", "多屏", "外接屏", "指定屏幕", "display"]),
        ("保持唤醒", ["防休眠", "咖啡因", "休眠", "睡眠", "唤醒", "caffeine"]),
        ("同时保持屏幕常亮", ["防休眠", "屏幕常亮", "屏幕唤醒", "熄屏", "休眠", "caffeine"]),
        ("在灵动岛头部显示快捷开关", ["防休眠", "快捷开关", "咖啡杯", "页眉", "caffeine"]),
        ("有刘海的屏幕", ["刘海高度", "高度", "菜单栏", "自定义高度", "notch"]),
        ("有刘海屏幕的自定义大小", ["刘海高度", "高度", "自定义高度", "自定义大小", "notch"]),
        ("没有刘海的屏幕", ["刘海高度", "高度", "外接屏", "菜单栏", "自定义高度"]),
        ("没有刘海屏幕的自定义大小", ["刘海高度", "高度", "外接屏", "自定义高度", "自定义大小"]),
    ]
}
