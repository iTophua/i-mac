import CoreLocation
import Defaults
import SwiftUI

/// 主页的天气卡片：当前温度与天况、最高最低、空气质量与日落。
///
/// 数据沿用锁屏天气那一套（`LockScreenWeatherManager`：定位或设置里填的城市，
/// Open-Meteo / wttr）。天气要联网和定位，所以这张卡片默认关，由用户在「添加组件」里自己加
struct WeatherWidgetView: View {
    @ObservedObject private var weather = LockScreenWeatherManager.shared
    /// 这一轮显示期间有没有试过取天气（取过还没有数据 = 失败，没取过 = 还在取）
    @State private var hasAttemptedRefresh = false

    /// 没有新数据时多久再取一次（管理器自己还有一层按设置间隔的节流）
    private let refreshInterval: TimeInterval = 10 * 60
    /// 固定 24 小时制：卡片只有 120pt 宽，12 小时制的「下午 6:41」放不下
    private func clockText(_ date: Date) -> String {
        let components = Calendar.current.dateComponents([.hour, .minute], from: date)
        return String(format: "%02d:%02d", components.hour ?? 0, components.minute ?? 0)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            if let snapshot = weather.snapshot, snapshot.showsWeather,
               let temperature = snapshot.temperatureInfo {
                conditions(snapshot, temperature: temperature)
            } else if hasAttemptedRefresh {
                unavailableView
            } else {
                loadingView
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        // 岛收起时整棵视图被拆掉、task 被取消，循环自然结束；期间每隔一阵再取一次。
        //（不能把 Timer.publish 写在 body 里：每次重算 body 都是一个新的计时器，永远等不到它响）
        .task {
            await refresh()
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(refreshInterval))
                guard !Task.isCancelled else { return }
                await refresh()
            }
        }
    }

    private func refresh() async {
        await LockScreenWeatherManager.shared.refresh()
        hasAttemptedRefresh = true
    }

    // MARK: 有数据

    private func conditions(_ snapshot: LockScreenWeatherSnapshot,
                            temperature: LockScreenWeatherSnapshot.TemperatureInfo) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                Image(systemName: snapshot.symbolName)
                    .font(.system(size: 20, weight: .light))
                    .foregroundStyle(.white.opacity(0.9))
                    // 图标没有基线可言：把它的基线定在底边上方 5pt，和数字的底部大致齐平
                    .alignmentGuide(.firstTextBaseline) { dimensions in dimensions[.bottom] - 5 }
                Text(temperature.displayCurrent + "°")
                    .font(.system(size: 26, weight: .light, design: .rounded))
                    .monospacedDigit()
                    .foregroundStyle(.white)
            }
            Text(conditionLine(snapshot))
                .font(.system(size: 10))
                .foregroundStyle(.white.opacity(0.55))
                .lineLimit(1)
                .truncationMode(.tail)
            Spacer(minLength: 0)
            footer(snapshot, temperature: temperature)
        }
    }

    /// 底部两行、左右两栏（卡片只有 120pt 宽，一行放不下）：左边温度区间与日出，右边空气质量与日落。
    /// 哪一项没有数据就不占位。空气质量用短标签（优 / 良 / 轻度…），全称放不下
    @ViewBuilder
    private func footer(_ snapshot: LockScreenWeatherSnapshot,
                        temperature: LockScreenWeatherSnapshot.TemperatureInfo) -> some View {
        let sunrise = snapshot.sunCycle?.sunrise
        let sunset = snapshot.sunCycle?.sunset
        HStack(alignment: .top) {
            VStack(alignment: .leading, spacing: 3) {
                if let maximum = temperature.displayMaximum, let minimum = temperature.displayMinimum {
                    Text("↑\(maximum)° ↓\(minimum)°")
                }
                if let sunrise {
                    Text("日出 \(clockText(sunrise))")
                        .foregroundStyle(.white.opacity(0.4))
                }
            }
            .foregroundStyle(.white.opacity(0.6))
            Spacer(minLength: 4)
            VStack(alignment: .trailing, spacing: 3) {
                if let airQuality = snapshot.airQuality {
                    let tint = airTint(airQuality.category)
                    Text(airQuality.index >= 0
                         ? "空气 \(airQuality.index) \(shortAirLabel(airQuality.category))"
                         : "空气 \(shortAirLabel(airQuality.category))")
                        .foregroundStyle(tint)
                        .padding(.horizontal, 5)
                        .padding(.vertical, 1)
                        .background(tint.opacity(0.18), in: Capsule())
                }
                if let sunset {
                    Text("日落 \(clockText(sunset))")
                        .foregroundStyle(.white.opacity(0.4))
                }
            }
            .layoutPriority(1)
        }
        .font(.system(size: 9, weight: .medium))
        .monospacedDigit()
        .lineLimit(1)
        .minimumScaleFactor(0.7)
    }

    /// 空气质量的短标签（按国内六级：优 / 良 / 轻度 / 中度 / 重度 / 严重）
    private func shortAirLabel(_ category: LockScreenWeatherSnapshot.AirQualityInfo.Category) -> String {
        switch category {
        case .good: return "优"
        case .fair: return "良"
        case .moderate, .unhealthyForSensitive: return "轻度"
        case .unhealthy, .poor: return "中度"
        case .veryPoor, .veryUnhealthy: return "重度"
        case .extremelyPoor, .hazardous: return "严重"
        case .unknown: return "未知"
        }
    }

    /// 「多云 · 杭州」：天况按图标翻成中文（管理器给的是英文说明），后面跟城市
    private func conditionLine(_ snapshot: LockScreenWeatherSnapshot) -> String {
        var line = Self.chineseCondition(for: snapshot.symbolName) ?? snapshot.description
        if let location = snapshot.locationName, !location.isEmpty {
            line += " · \(location)"
        }
        return line
    }

    /// 管理器只会给出这十几个图标，按它翻中文；认不出就退回它给的说明
    ///（收起态的天气常驻图标也用它，见 IslandWings）
    static func chineseCondition(for symbol: String) -> String? {
        switch symbol {
        case "sun.max.fill", "moon.stars.fill": return "晴"
        case "cloud.sun.fill", "cloud.moon.fill": return "多云"
        case "cloud.fill": return "阴"
        case "cloud.fog.fill": return "雾"
        case "cloud.drizzle.fill": return "毛毛雨"
        case "cloud.sleet.fill": return "冻雨"
        case "cloud.rain.fill": return "雨"
        case "cloud.heavyrain.fill": return "阵雨"
        case "cloud.snow.fill": return "雪"
        case "cloud.bolt.rain.fill": return "雷雨"
        default: return nil
        }
    }

    /// 空气质量按等级着色（和「天气」App 的色系一致）
    private func airTint(_ category: LockScreenWeatherSnapshot.AirQualityInfo.Category) -> Color {
        switch category {
        case .good: return .green
        case .fair, .moderate: return .yellow
        case .unhealthyForSensitive, .unhealthy, .poor: return .orange
        case .veryPoor, .veryUnhealthy, .extremelyPoor, .hazardous: return .red
        case .unknown: return .white.opacity(0.6)
        }
    }

    // MARK: 没有数据

    private var loadingView: some View {
        HStack(spacing: 6) {
            Image(systemName: "cloud.sun")
                .font(.system(size: 16, weight: .light))
            Text("正在获取天气…")
                .font(.system(size: 11))
                .foregroundStyle(.white.opacity(0.45))
        }
        .foregroundStyle(.white.opacity(0.45))
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    /// 取过一次还没有数据。多半是定位：说清楚下一步去哪；不是定位就给一个重试
    private var unavailableView: some View {
        VStack(spacing: 5) {
            Image(systemName: missingLocation ? "location.slash" : "wifi.exclamationmark")
                .font(.system(size: 16, weight: .light))
                .foregroundStyle(.white.opacity(0.5))
            Text(missingLocation ? "没有定位权限" : "天气获取失败")
                .font(.system(size: 11, weight: .medium))
                .foregroundStyle(.white.opacity(0.7))
            Button {
                if missingLocation {
                    ModuleSettingsShortcut.open(moduleID: "notch")
                    // 定位与城市在灵动岛设置的「锁屏」页（天气那一套设置都在那边）。设置窗口刚建出来
                    // 的那一轮还没人订阅这个通知，所以隔一会儿再发一次
                    let selectWeatherPage = {
                        NotificationCenter.default.post(
                            name: Notification.Name("iMac.selectSettingsTab"), object: "lockScreen"
                        )
                    }
                    selectWeatherPage()
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.5, execute: selectWeatherPage)
                } else {
                    hasAttemptedRefresh = false
                    Task { await refresh() }
                }
            } label: {
                Text(missingLocation ? "设置城市或允许定位" : "重试")
                    .font(.system(size: 10))
                    .foregroundStyle(.white.opacity(0.5))
                    .underline()
            }
            .buttonStyle(.plain)
            .help(missingLocation ? "打开灵动岛设置" : "再取一次天气")
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    /// 既没授权定位、也没在设置里填城市——Open-Meteo 没有位置就取不到
    private var missingLocation: Bool {
        // macOS 上只有「总是允许」这一档授权（读状态本身不会触发授权弹窗）
        let authorized = CLLocationManager().authorizationStatus == .authorizedAlways
        return !authorized && LockScreenWeatherManager.customLocation == nil
    }
}
