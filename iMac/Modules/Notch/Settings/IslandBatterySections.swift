import Defaults
import SwiftUI

// MARK: - 电池

/// 「电池」页：上游的 `Charge`（SettingsView.swift）换装成新式的行。
/// 只有自带电池的机器（MacBook）才有这些设置，别的机型上只有一句说明
struct IslandBatterySections: View {
    var body: some View {
        VStack(alignment: .leading, spacing: 25) {
            // 上游：没有电池的机型不给设置，只留一个「仅 MacBook 可用」
            if BatteryActivityManager.shared.hasBattery() {
                IslandBatteryGeneralSection()
                IslandBatteryInfoSection()
                IslandBatteryHudSection()
                IslandBatteryDurationSection()
                IslandBatteryTestSection()
                IslandBatteryLowSection()
                IslandBatteryFullSection()
            } else {
                // 上游这里写的是 "battery.100percent.slash"，系统里没有这个符号（画出来是空的），
                // 换成真有的「划掉的电池」
                IslandUnavailablePage(
                    symbol: "batteryblock.slash",
                    tint: .green,
                    title: "电池设置只在 MacBook 上可用",
                    message: "电池指示器、电量百分比，和充电、低电量、充满的提示，都要机器自带电池才有。"
                )
            }
        }
    }
}

// MARK: 通用 / 电池信息

/// 通用：电池指示器、电源状态通知、低电量提示音
private struct IslandBatteryGeneralSection: View {
    @Default(.showBatteryIndicator) private var showIndicator
    @Default(.showPowerStatusNotifications) private var showPowerStatus
    @Default(.playLowBatteryAlertSound) private var playAlertSound

    var body: some View {
        IslandSection("通用", icon: "battery.100percent", reset: IslandReset([
            .init(.showBatteryIndicator), .init(.showPowerStatusNotifications), .init(.playLowBatteryAlertSound),
        ])) {
            IslandToggleRow(title: "显示电池指示器", info: "展开灵动岛后，右上角放一块电池", isOn: $showIndicator)
            IslandToggleRow(title: "显示电源状态通知", info: "插上电源、电量低、充满时从刘海上掉出提示；也是下面几种提示的总开关", isOn: $showPowerStatus)
            IslandToggleRow(title: "播放低电量提示音", info: "没插电时电量掉到低电量阈值以下响一声", isOn: $playAlertSound)
        }
    }
}

/// 电池信息：百分比、电源状态图标
private struct IslandBatteryInfoSection: View {
    @Default(.showBatteryPercentage) private var showPercentage
    @Default(.showPowerStatusIcons) private var showIcons

    var body: some View {
        IslandSection("电池信息", icon: "info.circle", reset: IslandReset([
            .init(.showBatteryPercentage), .init(.showPowerStatusIcons),
        ])) {
            IslandToggleRow(title: "显示电池百分比", info: "电池图标旁边写出还剩百分之几", isOn: $showPercentage)
            IslandToggleRow(title: "显示电源状态图标", info: "电池上叠一个闪电或插头，表示正在充电、接着电源", isOn: $showIcons)
        }
    }
}

// MARK: 提示框

/// 电池提示框：充电、低电量、充满时从刘海上掉出来的临时提醒（上游这一段的脚注拆成了每行的 ⓘ）
private struct IslandBatteryHudSection: View {
    @Default(.showChargingBatteryHUD) private var chargingHud
    @Default(.showLowBatteryHUD) private var lowHud
    @Default(.showFullBatteryHUD) private var fullHud

    var body: some View {
        IslandSection("电池提示框", icon: "bubble.right.fill", reset: IslandReset([
            .init(.showChargingBatteryHUD), .init(.showLowBatteryHUD), .init(.showFullBatteryHUD),
        ])) {
            IslandToggleRow(title: "充电提示框", info: "插上电源时掉出一段充电提醒", isOn: $chargingHud)
            IslandToggleRow(title: "低电量提示框", info: "电量掉到阈值以下、或打开低电量模式时提醒一下", isOn: $lowHud)
            IslandToggleRow(title: "已充满提示框", info: "电量涨到满电阈值时提醒一下", isOn: $fullHud)
        }
    }
}

/// 提示框持续时间：三种提示各停几秒。「显示电源状态通知」或对应的提示框关着时不能改（和上游一致）
private struct IslandBatteryDurationSection: View {
    @Default(.showPowerStatusNotifications) private var showPowerStatus
    @Default(.showChargingBatteryHUD) private var chargingHud
    @Default(.showLowBatteryHUD) private var lowHud
    @Default(.showFullBatteryHUD) private var fullHud
    @Default(.chargingBatteryHUDDuration) private var chargingDuration
    @Default(.lowBatteryHUDDuration) private var lowDuration
    @Default(.fullBatteryHUDDuration) private var fullDuration

    var body: some View {
        IslandSection("提示框持续时间", icon: "timer", reset: IslandReset([
            .init(.chargingBatteryHUDDuration), .init(.lowBatteryHUDDuration), .init(.fullBatteryHUDDuration),
        ])) {
            IslandSliderRow(title: "充电提示持续时间", value: wholeNumber($chargingDuration), range: 1...10, step: 1, enabled: showPowerStatus && chargingHud) { "\(Int($0)) 秒" }
            IslandSliderRow(title: "低电量提示持续时间", value: wholeNumber($lowDuration), range: 1...10, step: 1, enabled: showPowerStatus && lowHud) { "\(Int($0)) 秒" }
            IslandSliderRow(title: "满电提示持续时间", value: wholeNumber($fullDuration), range: 1...10, step: 1, enabled: showPowerStatus && fullHud) { "\(Int($0)) 秒" }
        }
    }
}

/// 提示框测试：放一遍真的提示动画，看每一种长什么样。只有按钮，没有键，所以不带「重置」
private struct IslandBatteryTestSection: View {
    @ObservedObject private var batteryStatusViewModel = BatteryStatusViewModel.shared
    @Default(.showPowerStatusNotifications) private var showPowerStatus
    @Default(.showChargingBatteryHUD) private var chargingHud
    @Default(.showLowBatteryHUD) private var lowHud
    @Default(.showFullBatteryHUD) private var fullHud

    var body: some View {
        IslandSection("提示框测试", icon: "play.rectangle") {
            testRow("测试充电提示框", symbol: "bolt.fill", info: "在灵动岛现在所在的屏幕上放一遍真的提示动画", enabled: showPowerStatus && chargingHud) {
                batteryStatusViewModel.triggerTestHUD(kind: .charging)
            }
            testRow("测试低电量提示框", symbol: "battery.25", enabled: showPowerStatus && lowHud) {
                batteryStatusViewModel.triggerTestHUD(kind: .lowBattery)
            }
            testRow("测试充满电提示框", symbol: "battery.100", enabled: showPowerStatus && fullHud) {
                batteryStatusViewModel.triggerTestHUD(kind: .fullBattery)
            }
        }
    }

    /// 一行一个「预览」按钮；图标沿用上游按钮上的那三个
    private func testRow(_ title: String, symbol: String, info: String? = nil, enabled: Bool, action: @escaping () -> Void) -> some View {
        IslandInlineRow(title: title, info: info, enabled: enabled) {
            IslandPillButton(title: "预览", systemImage: symbol, style: .gray, enabled: enabled, action: action)
        }
    }
}

// MARK: 低电量 / 满电量

/// 低电量：提示的样式、电量掉到多少算低。和上游一样，电源状态通知或低电量提示框关着时整段不能改
private struct IslandBatteryLowSection: View {
    @Default(.showPowerStatusNotifications) private var showPowerStatus
    @Default(.showLowBatteryHUD) private var lowHud
    @Default(.lowBatteryHUDStyle) private var style
    @Default(.lowBatteryHUDThreshold) private var threshold

    private var enabled: Bool { showPowerStatus && lowHud }

    var body: some View {
        IslandSection("低电量", icon: "battery.25", reset: IslandReset([
            .init(.lowBatteryHUDStyle), .init(.lowBatteryHUDThreshold),
        ])) {
            IslandSegmentRow(
                title: "低电量提示样式",
                info: "「紧凑」和充电提示框一个样子；「标准」是展开的卡片",
                selection: $style, options: BatteryNotificationStyle.allCases, titles: \.title, enabled: enabled
            )
            IslandSliderRow(title: "低电量阈值", info: "没插电时电量掉到这个数以下就提醒", value: wholeNumber($threshold), range: 5...30, step: 1, enabled: enabled) { "\(Int($0))%" }
        }
    }
}

/// 满电量：提示的样式、电量涨到多少算充满。禁用条件和低电量那一段一样
private struct IslandBatteryFullSection: View {
    @Default(.showPowerStatusNotifications) private var showPowerStatus
    @Default(.showFullBatteryHUD) private var fullHud
    @Default(.fullBatteryHUDStyle) private var style
    @Default(.fullBatteryHUDThreshold) private var threshold

    private var enabled: Bool { showPowerStatus && fullHud }

    var body: some View {
        IslandSection("满电量", icon: "battery.100percent.bolt", reset: IslandReset([
            .init(.fullBatteryHUDStyle), .init(.fullBatteryHUDThreshold),
        ])) {
            IslandSegmentRow(
                title: "满电提示样式",
                info: "「紧凑」是一行小提示；「标准」是带充电动画的整块提示",
                selection: $style, options: BatteryNotificationStyle.allCases, titles: \.title, enabled: enabled
            )
            IslandSliderRow(title: "满电阈值", info: "电量涨到这个数就提醒充满了", value: wholeNumber($threshold), range: 80...100, step: 1, enabled: enabled) { "\(Int($0))%" }
        }
    }
}

/// 上游的持续时间、阈值都是整数键，滑杆要的是 Double：和上游一样，拖完四舍五入再写回
private func wholeNumber(_ value: Binding<Int>) -> Binding<Double> {
    Binding(
        get: { Double(value.wrappedValue) },
        set: { value.wrappedValue = Int($0.rounded()) }
    )
}

// MARK: - 搜索索引

extension IslandBatterySections {
    /// 搜索用：每一行的标题（必须和行的 title 一字不差）和中文关键词
    static let searchEntries: [(title: String, keywords: [String])] = [
        ("显示电池指示器", ["电池", "指示器", "电量", "刘海"]),
        ("显示电源状态通知", ["电池", "电源", "通知", "充电", "提示框"]),
        ("播放低电量提示音", ["电池", "低电量", "提示音", "声音"]),
        ("显示电池百分比", ["电池", "百分比", "电量", "数字"]),
        ("显示电源状态图标", ["电池", "电源", "图标", "充电", "插头"]),
        ("充电提示框", ["电池", "充电", "提示框", "插上电源"]),
        ("低电量提示框", ["电池", "低电量", "提示框", "低电量模式"]),
        ("已充满提示框", ["电池", "充满", "提示框", "满电"]),
        ("充电提示持续时间", ["电池", "充电", "持续时间", "秒"]),
        ("低电量提示持续时间", ["电池", "低电量", "持续时间", "秒"]),
        ("满电提示持续时间", ["电池", "满电", "持续时间", "秒"]),
        ("测试充电提示框", ["电池", "充电", "测试", "预览"]),
        ("测试低电量提示框", ["电池", "低电量", "测试", "预览"]),
        ("测试充满电提示框", ["电池", "充满", "测试", "预览"]),
        ("低电量提示样式", ["电池", "低电量", "样式", "紧凑", "标准"]),
        ("低电量阈值", ["电池", "低电量", "阈值", "百分比"]),
        ("满电提示样式", ["电池", "满电", "样式", "紧凑", "标准"]),
        ("满电阈值", ["电池", "满电", "阈值", "充满"]),
    ]
}
