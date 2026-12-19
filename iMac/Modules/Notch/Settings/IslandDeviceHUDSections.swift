import Defaults
import SwiftUI

// MARK: - 设备提示的样式

/// 「设备提示的样式」子页：从「声音与设备 › 更多」点进来。上游 `DevicesSettingsView` 的后两节换成新式的行；
/// 「应用音量」那一节不在这里（声音与设备页上已经有同样的两行）。
/// 里面不是 `Form`，自己不会滚，由主窗口的内容面板带着滚
struct IslandDeviceHUDSections: View {
    var body: some View {
        VStack(alignment: .leading, spacing: 25) {
            IslandDeviceBluetoothSection()
            IslandDeviceBatteryStyleSection()
        }
    }
}

// MARK: 蓝牙音频设备

/// 上游「蓝牙音频设备」一节：连接提示、电量指示器、设备名、AirPods 聆听模式、HUD 图标样式。
/// 和上游一样，下面几行不跟着「显示蓝牙设备连接」变灰
private struct IslandDeviceBluetoothSection: View {
    @Default(.showBluetoothDeviceConnections) private var showConnections
    @Default(.useCircularBluetoothBatteryIndicator) private var circularBattery
    @Default(.showBluetoothBatteryPercentageText) private var percentageText
    @Default(.showBluetoothDeviceNameMarquee) private var nameMarquee
    @Default(.showAirPodsListeningModeChanges) private var listeningMode
    @Default(.useBluetoothHUD3DIcon) private var use3DIcon

    var body: some View {
        IslandSection("蓝牙音频设备", icon: "headphones", reset: IslandReset([
            .init(.showBluetoothDeviceConnections),
            .init(.useCircularBluetoothBatteryIndicator),
            .init(.showBluetoothBatteryPercentageText),
            .init(.showBluetoothDeviceNameMarquee),
            .init(.showAirPodsListeningModeChanges),
            .init(.useBluetoothHUD3DIcon),
        ])) {
            IslandToggleRow(
                title: "显示蓝牙设备连接",
                info: "耳机、AirPods、音箱这类蓝牙设备连上时掉出一条提示，写着设备名和电量",
                isOn: $showConnections
            )
            IslandToggleRow(
                title: "使用圆形电池指示器",
                info: "连接提示里的电量画成一圈环；关掉是一根横条",
                isOn: $circularBattery
            )
            IslandToggleRow(
                title: "在 HUD 中显示电池百分比文本",
                info: "连接提示里写出电量是百分之几",
                isOn: $percentageText
            )
            IslandToggleRow(
                title: "在 HUD 中滚动显示设备名称",
                info: "设备名太长放不下时，来回滚动着显示",
                isOn: $nameMarquee
            )
            IslandToggleRow(
                title: "显示 AirPods 聆听模式切换",
                info: "AirPods 在降噪、通透这些聆听模式之间切换时也弹一条提示",
                isOn: $listeningMode
            )
            // 样式卡是上游自己画的（DevicesSettingsView.BluetoothHUDIconStyleCard），原样装进来：
            // 左边「符号」是一枚静态图标，右边「3D」是会动的动画。点卡片除了记住选择，还在灵动岛上弹一条真的预览
            IslandStackedRow(title: "HUD 图标样式", info: "连接提示里的设备图标用静态的符号还是会动的 3D 动画；点一下卡片，灵动岛上马上弹一条给你看") {
                HStack(spacing: 16) {
                    DevicesSettingsView.BluetoothHUDIconStyleCard(style: .symbol, isSelected: !use3DIcon) {
                        use3DIcon = false
                        Self.previewBluetoothHUDStyle()
                    }
                    DevicesSettingsView.BluetoothHUDIconStyleCard(style: .threeD, isSelected: use3DIcon) {
                        use3DIcon = true
                        Self.previewBluetoothHUDStyle()
                    }
                }
                .frame(maxWidth: .infinity)
            }
        }
    }

    /// 照上游 `DevicesSettingsView.previewBluetoothHUDStyle` 复制的一份（那边是 private 的）：
    /// 选图标样式时在灵动岛上弹一条实测预览，和真的蓝牙连接提示走同一条渲染路
    private static func previewBluetoothHUDStyle() {
        DynamicIslandViewCoordinator.shared.toggleSneakPeek(
            status: true,
            type: .bluetoothAudio,
            duration: 2.5,
            value: 0.8,
            icon: BluetoothAudioDeviceType.airpods.sfSymbol
        )
    }
}

// MARK: 电池指示器样式

/// 上游「电池指示器样式」一节：按电量着色。进度条样式选了「分段」时不能改（和上游一致），
/// 下面那行小字说明也照上游分三种情况
private struct IslandDeviceBatteryStyleSection: View {
    @Default(.useColorCodedBatteryDisplay) private var colorCodedBattery
    @Default(.progressBarStyle) private var progressBarStyle
    @Default(.useSmoothColorGradient) private var smoothGradient

    private var colorCodingDisabled: Bool {
        progressBarStyle == .segmented
    }

    var body: some View {
        IslandSection("电池指示器样式", icon: "battery.100percent", reset: IslandReset([
            .init(.useColorCodedBatteryDisplay),
        ])) {
            IslandToggleRow(
                title: "彩色电池显示",
                info: "电量条按电量大小变色，快没电时变红；「分段」样式的进度条调不了",
                isOn: $colorCodedBattery,
                enabled: !colorCodingDisabled
            )
            IslandDeviceFootnote(text: footnoteText, top: -6, bottom: IslandTheme.Metric.rowPadding)
        }
    }

    /// 上游这一节的脚注，分三种情况：分段样式下说去哪改；不是分段时，按「平滑颜色过渡」开没开说两种过渡的样子。
    /// 「分级 / 渐变 / 分段」和「平滑颜色过渡」都在「HUD 与屏幕提示」页里
    private var footnoteText: String {
        if colorCodingDisabled {
            "分段样式的进度条不支持按电量着色；去「HUD 与屏幕提示」把进度条样式换成「分级」或「渐变」后再调"
        } else if smoothGradient {
            "平滑过渡：绿色（0–60%）、黄色（60–85%）、红色（85–100%）在整条电量条里渐渐变过去；过渡的样子在「HUD 与屏幕提示」里调"
        } else {
            "离散过渡：绿色（0–60%）、黄色（60–85%）、红色（85–100%）之间到点直接换色"
        }
    }
}

// MARK: - 这一篇自己用的小零件

/// 卡片里的一行小字说明（上游表单分区的 footer）。自己不带上下留白，摆在哪由调用处给
private struct IslandDeviceFootnote: View {
    let text: String
    var top: CGFloat = 0
    var bottom: CGFloat = 0

    var body: some View {
        Text(text)
            .font(IslandTheme.Typography.subtitle)
            .foregroundStyle(IslandTheme.Palette.secondaryText)
            .fixedSize(horizontal: false, vertical: true)
            .padding(.top, top)
            .padding(.bottom, bottom)
    }
}

// MARK: - 搜索索引

extension IslandDeviceHUDSections {
    /// 搜索用：每一行的标题（必须和行的 title 一字不差）和中文关键词
    static let searchEntries: [(title: String, keywords: [String])] = [
        (title: "显示蓝牙设备连接", keywords: ["设备提示", "蓝牙", "连接", "耳机", "AirPods", "音箱", "提示"]),
        (title: "使用圆形电池指示器", keywords: ["设备提示", "蓝牙", "电量", "圆形", "环形", "电池", "指示器"]),
        (title: "在 HUD 中显示电池百分比文本", keywords: ["设备提示", "蓝牙", "电量", "百分比", "数字", "HUD"]),
        (title: "在 HUD 中滚动显示设备名称", keywords: ["设备提示", "蓝牙", "设备名", "滚动", "跑马灯", "HUD"]),
        (title: "显示 AirPods 聆听模式切换", keywords: ["设备提示", "蓝牙", "AirPods", "聆听模式", "监听模式", "降噪", "通透"]),
        (title: "HUD 图标样式", keywords: ["设备提示", "蓝牙", "HUD", "图标", "样式", "符号", "3D", "动画"]),
        (title: "彩色电池显示", keywords: ["设备提示", "电池", "电量", "着色", "颜色", "变色", "电量条", "进度条"]),
    ]
}
