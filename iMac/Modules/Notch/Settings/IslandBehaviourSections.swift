import Defaults
import SwiftUI

// MARK: - 展开方式的更多设置

/// 「展开方式的更多设置」子页：从「主页 › 展开与动画」点进来。上游 `AtollGeneralSettings.NotchBehaviour()` 那一节换成新式的行；
/// 其中主页上已经有的（外接显示器样式、触觉、悬停展开、悬停时长、动画速度）不在这里重复。
/// 里面不是 `Form`，自己不会滚，由主窗口的内容面板带着滚
struct IslandBehaviourSections: View {
    var body: some View {
        VStack(alignment: .leading, spacing: 25) {
            IslandBehaviourNotchSection()
            IslandBehaviourDisplaySection()
        }
    }
}

// MARK: 悬停与页签

/// 上游那一节里主页上没有的两行：悬停区外扩、记住上一个页签。
/// 触觉、悬停展开、悬停时长、动画速度主页的「展开与动画」「动画与反馈」里都有，不在这里重复
private struct IslandBehaviourNotchSection: View {
    @Default(.extendHoverArea) private var extendHoverArea
    @ObservedObject private var coordinator = DynamicIslandViewCoordinator.shared
    /// 「记住上一个标签页」不是 Defaults 键，是协调器上的 @AppStorage，它不发变更通知：
    /// 段里自己观察同一个键，重置之后开关才跟着翻回去（写还是写回协调器那一个，它的 didSet 要跟着跑）
    @AppStorage("openLastTabByDefault") private var openLastTabByDefaultObserved = false

    var body: some View {
        IslandSection("悬停与页签", icon: "cursorarrow.click", reset: IslandReset([
            .init(.extendHoverArea),
            // 「记住上一个标签页」是协调器上的 @AppStorage（默认关），不是 Defaults 键
            .init(
                name: "openLastTabByDefault",
                isDefault: { !openLastTabByDefaultObserved },
                reset: { coordinator.openLastTabByDefault = false }
            ),
        ])) {
            IslandToggleRow(title: "扩展悬停区域", info: "把算「鼠标停在刘海上」的范围往外扩一点，不用对得那么准", isOn: $extendHoverArea)
            IslandToggleRow(
                title: "记住上一个标签页",
                info: "展开时回到上次停着的那个页签；打开它会把「总是显示页签」一起打开",
                isOn: Binding(
                    get: { openLastTabByDefaultObserved },
                    set: { coordinator.openLastTabByDefault = $0 }
                )
            )
        }
    }
}

// MARK: 没有刘海的屏幕

/// 上游「刘海行为」一节的后半，都是没有刘海的屏幕上的事：悬浮胶囊的顶边距、收起时藏起来、藏起来之后悬停直接展开
private struct IslandBehaviourDisplaySection: View {
    /// 只用来看「灵动岛形态」是不是悬浮胶囊：顶边距只有悬浮胶囊才有（形态本身在主页的「外形」段里选，不在这里）
    @Default(.externalDisplayStyle) private var externalDisplayStyle
    @Default(.dynamicIslandTopMargin) private var dynamicIslandTopMargin
    @Default(.hideNonNotchUntilHover) private var hideNonNotchUntilHover
    @Default(.openNotchOnHover) private var openNotchOnHover
    @Default(.openFullNotchFromHidden) private var openFullNotchFromHidden

    var body: some View {
        IslandSection("没有刘海的屏幕", icon: "display", reset: IslandReset([
            .init(.dynamicIslandTopMargin) { Self.notifyWindowsResized() },
            .init(.hideNonNotchUntilHover),
            .init(.openFullNotchFromHidden),
        ])) {
            // 上游：形态是悬浮胶囊才出来这一行
            if externalDisplayStyle == .dynamicIsland {
                IslandSliderRow(
                    title: "灵动岛顶部边距",
                    info: "悬浮胶囊离屏幕顶边多远；「灵动岛形态」选了「悬浮胶囊」才有，在主页的「外形」里改",
                    value: topMargin,
                    range: 0...12,
                    step: 1
                ) { "\(Int($0)) pt" }
                .onChange(of: dynamicIslandTopMargin) { _, _ in
                    NotificationCenter.default.post(name: Notification.Name.notchHeightChanged, object: nil)
                }
            }
            IslandToggleRow(
                title: "在无刘海显示器上隐藏直到悬停",
                info: "打开后，外接（无刘海）显示器上的刘海会向上滑走藏起来，鼠标移过去才出来",
                isOn: $hideNonNotchUntilHover
            )
            // 上游：藏着、而且悬停展开开着，才出来这一行
            if hideNonNotchUntilHover && openNotchOnHover {
                IslandToggleRow(
                    title: "悬停时直接展开灵动岛",
                    info: "跳过先显示收起态刘海的那一步",
                    isOn: $openFullNotchFromHidden
                )
            }
        }
    }

    /// 键里存的是 CGFloat，滑杆行要 Double
    private var topMargin: Binding<Double> {
        Binding(
            get: { Double(dynamicIslandTopMargin) },
            set: { dynamicIslandTopMargin = CGFloat($0) }
        )
    }

    /// 岛的尺寸要跟着变：窗口层只认这个通知
    private static func notifyWindowsResized() {
        DispatchQueue.main.async {
            NotificationCenter.default.post(name: Notification.Name.notchHeightChanged, object: nil)
        }
    }
}

// MARK: - 搜索索引

extension IslandBehaviourSections {
    /// 搜索用：每一行的标题（必须和行的 title 一字不差）和中文关键词
    static let searchEntries: [(title: String, keywords: [String])] = [
        (title: "扩展悬停区域", keywords: ["展开方式", "悬停", "感应区", "悬停区", "鼠标", "刘海"]),
        (title: "记住上一个标签页", keywords: ["展开方式", "标签页", "页签", "记住", "上次", "tab"]),
        (title: "灵动岛顶部边距", keywords: ["展开方式", "外接屏", "外接显示器", "悬浮胶囊", "边距", "顶边", "灵动岛"]),
        (title: "在无刘海显示器上隐藏直到悬停", keywords: ["展开方式", "外接屏", "外接显示器", "隐藏", "悬停", "无刘海", "藏起来"]),
        (title: "悬停时直接展开灵动岛", keywords: ["展开方式", "外接屏", "隐藏", "悬停", "直接展开", "收起态", "刘海"]),
    ]
}
