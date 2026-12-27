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
    /// 对标 NookX「展开与动画 › 天气小云动画」：开着时用随天况换装的像素小云，关掉退回原来的天气图标
    @Default(.islandWeatherCloudAnimation) private var cloudAnimation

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
                Group {
                    if cloudAnimation {
                        IslandWeatherCloudView(symbolName: snapshot.symbolName)
                            .frame(width: 34, height: 26)
                    } else {
                        Image(systemName: snapshot.symbolName)
                            .font(.system(size: 20, weight: .light))
                            .foregroundStyle(.white.opacity(0.9))
                    }
                }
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
                    // 定位与城市在灵动岛设置的「功能增强 › 锁屏」子页里（天气那一套设置都在那边）：打开设置中心直接跳过去
                    IslandSettingsRouter.shared.go(to: .detail(.lockScreenDetails))
                    ModuleSettingsShortcut.open(moduleID: "notch")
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

// MARK: - 天气小云（对标 NookX「天气小云动画」）

/// 天气卡片里那只随天况换装的像素小云：晴戴墨镜晒太阳、夜里伴星、雨里落雨滴、雪里飘雪、雷暴打闪、雾里拉雾带。
/// 动画只在卡片可见时跑（TimelineView 只在视图里驱动），系统开了「减少动态效果」就停在第一帧
struct IslandWeatherCloudView: View {
    let symbolName: String
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private enum Look {
        case sunny, clearNight, cloudy, rain, snow, thunder, fog
    }

    private var look: Look {
        let s = symbolName.lowercased()
        if s.contains("bolt") { return .thunder }
        if s.contains("snow") || s.contains("sleet") { return .snow }
        if s.contains("rain") || s.contains("drizzle") { return .rain }
        if s.contains("fog") { return .fog }
        if s.contains("moon") { return .clearNight }
        if s.contains("sun") { return .sunny }
        return .cloudy
    }

    var body: some View {
        TimelineView(.animation(minimumInterval: 1.0 / 15.0, paused: reduceMotion)) { timeline in
            let t = reduceMotion ? 0 : timeline.date.timeIntervalSinceReferenceDate
            Canvas { context, size in
                draw(in: &context, size: size, time: t)
            }
        }
        .accessibilityHidden(true)
    }

    /// 像素小云的字模：10 列 × 6 行
    private static let cloudRows: [[UInt8]] = [
        [0, 0, 0, 0, 1, 1, 1, 0, 0, 0],
        [0, 0, 1, 1, 1, 1, 1, 1, 0, 0],
        [0, 1, 1, 1, 1, 1, 1, 1, 1, 0],
        [1, 1, 1, 1, 1, 1, 1, 1, 1, 1],
        [1, 1, 1, 1, 1, 1, 1, 1, 1, 1],
        [0, 1, 1, 1, 1, 1, 1, 1, 1, 0],
    ]

    private func draw(in context: inout GraphicsContext, size: CGSize, time t: TimeInterval) {
        let look = self.look
        let unit = min(size.width / 13, size.height / 11.5)
        let cloudW = unit * 10
        let cloudH = unit * 6
        let bob = sin(t * 1.8) * unit * 0.28
        let x0 = (size.width - cloudW) / 2
        let y0 = max(0, (size.height - cloudH) / 2 - unit * 1.2) + bob

        // 天气小配件先画在云后面 / 下面
        switch look {
        case .sunny:
            drawSun(&context, unit: unit, size: size, time: t)
        case .clearNight:
            drawStars(&context, unit: unit, size: size, time: t)
        case .rain:
            drawRain(&context, unit: unit, x0: x0, y0: y0 + cloudH, time: t)
        case .snow:
            drawSnow(&context, unit: unit, x0: x0, y0: y0 + cloudH, time: t)
        case .thunder:
            drawBolt(&context, unit: unit, x0: x0, y0: y0 + cloudH, time: t)
        case .fog:
            drawFog(&context, unit: unit, x0: x0, y0: y0 + cloudH, time: t)
        case .cloudy:
            break
        }

        // 云体
        let body: Color
        switch look {
        case .sunny: body = Color(red: 1.0, green: 0.94, blue: 0.80)
        case .clearNight: body = Color(red: 0.82, green: 0.86, blue: 1.0)
        case .cloudy: body = Color(red: 0.96, green: 0.97, blue: 1.0)
        case .rain: body = Color(red: 0.76, green: 0.85, blue: 0.96)
        case .snow: body = Color(red: 0.97, green: 0.98, blue: 1.0)
        case .thunder: body = Color(red: 0.70, green: 0.70, blue: 0.80)
        case .fog: body = Color(red: 0.80, green: 0.83, blue: 0.88)
        }
        for (rowIndex, row) in Self.cloudRows.enumerated() {
            for (colIndex, on) in row.enumerated() where on == 1 {
                let rect = CGRect(
                    x: x0 + CGFloat(colIndex) * unit,
                    y: y0 + CGFloat(rowIndex) * unit,
                    width: unit + 0.3,
                    height: unit + 0.3
                )
                context.fill(Path(rect), with: .color(body))
            }
        }
        // 底边一层浅阴影，看着有厚度
        let shade = CGRect(x: x0 + unit, y: y0 + cloudH - unit * 0.5, width: unit * 8, height: unit * 0.5)
        context.fill(Path(shade), with: .color(.black.opacity(0.10)))

        // 眼睛 / 墨镜 / 嘴
        let dark = Color(red: 0.16, green: 0.18, blue: 0.24).opacity(0.92)
        if look == .sunny {
            let glassLeft = CGRect(x: x0 + unit * 1.4, y: y0 + unit * 2.1, width: unit * 3.2, height: unit * 1.3)
            let glassRight = CGRect(x: x0 + unit * 5.4, y: y0 + unit * 2.1, width: unit * 3.2, height: unit * 1.3)
            context.fill(Path(glassLeft), with: .color(dark))
            context.fill(Path(glassRight), with: .color(dark))
            let bridge = CGRect(x: x0 + unit * 4.6, y: y0 + unit * 2.4, width: unit * 0.8, height: unit * 0.4)
            context.fill(Path(bridge), with: .color(dark))
        } else {
            let eyeLeft = CGRect(x: x0 + unit * 2.6, y: y0 + unit * 2.5, width: unit * 0.9, height: unit * 0.9)
            let eyeRight = CGRect(x: x0 + unit * 6.5, y: y0 + unit * 2.5, width: unit * 0.9, height: unit * 0.9)
            context.fill(Path(eyeLeft), with: .color(dark))
            context.fill(Path(eyeRight), with: .color(dark))
        }
        if look == .thunder {
            // 雷暴时嘴是一道小横线（有点严肃）
            let mouth = CGRect(x: x0 + unit * 4.3, y: y0 + unit * 4.2, width: unit * 1.4, height: unit * 0.35)
            context.fill(Path(mouth), with: .color(dark.opacity(0.7)))
        } else {
            let mouth = CGRect(x: x0 + unit * 4.4, y: y0 + unit * 3.9, width: unit * 1.2, height: unit * 0.55)
            context.fill(Path(roundedRect: mouth, cornerRadius: unit * 0.25), with: .color(dark.opacity(0.8)))
        }
    }

    private func drawSun(_ context: inout GraphicsContext, unit: CGFloat, size: CGSize, time: TimeInterval) {
        let center = CGPoint(x: size.width - unit * 2.4, y: unit * 2.0)
        let radius = unit * 1.45
        let pulse = 1 + sin(time * 2.4) * 0.08
        let sunRect = CGRect(
            x: center.x - radius * pulse, y: center.y - radius * pulse,
            width: radius * 2 * pulse, height: radius * 2 * pulse
        )
        context.fill(Path(ellipseIn: sunRect), with: .color(Color(red: 1.0, green: 0.82, blue: 0.25).opacity(0.95)))
        for index in 0..<4 {
            let angle = CGFloat(index) * .pi / 2 + CGFloat(time * 0.6)
            var ray = Path()
            ray.move(to: CGPoint(x: center.x + cos(angle) * radius * 1.35, y: center.y + sin(angle) * radius * 1.35))
            ray.addLine(to: CGPoint(x: center.x + cos(angle) * radius * 1.85, y: center.y + sin(angle) * radius * 1.85))
            context.stroke(ray, with: .color(Color(red: 1.0, green: 0.86, blue: 0.4).opacity(0.9)), lineWidth: unit * 0.35)
        }
    }

    private func drawStars(_ context: inout GraphicsContext, unit: CGFloat, size: CGSize, time: TimeInterval) {
        for index in 0..<3 {
            let x = size.width - unit * (2.2 + CGFloat(index) * 2.2)
            let y = unit * (1.2 + CGFloat(index % 2) * 1.3)
            let alpha = 0.4 + 0.5 * (sin(time * 2.2 + Double(index) * 1.7) * 0.5 + 0.5)
            let rect = CGRect(x: x, y: y, width: unit * 0.7, height: unit * 0.7)
            context.fill(Path(rect), with: .color(.white.opacity(alpha)))
        }
    }

    private func drawRain(_ context: inout GraphicsContext, unit: CGFloat, x0: CGFloat, y0: CGFloat, time: TimeInterval) {
        for index in 0..<3 {
            let phase = (time * 1.8 + Double(index) * 0.37).truncatingRemainder(dividingBy: 1)
            let x = x0 + unit * (1.6 + CGFloat(index) * 2.7)
            let y = y0 + unit * 0.3 + CGFloat(phase) * unit * 2.2
            let drop = CGRect(x: x, y: y, width: unit * 0.5, height: unit * 1.05)
            context.fill(
                Path(roundedRect: drop, cornerRadius: unit * 0.25),
                with: .color(Color(red: 0.55, green: 0.78, blue: 0.98).opacity(1 - phase * 0.75))
            )
        }
    }

    private func drawSnow(_ context: inout GraphicsContext, unit: CGFloat, x0: CGFloat, y0: CGFloat, time: TimeInterval) {
        for index in 0..<3 {
            let phase = (time * 0.55 + Double(index) * 0.33).truncatingRemainder(dividingBy: 1)
            let wobble = sin(time * 2 + Double(index)) * unit * 0.35
            let x = x0 + unit * (1.8 + CGFloat(index) * 2.6) + wobble
            let y = y0 + unit * 0.3 + CGFloat(phase) * unit * 2.4
            let dot = CGRect(x: x, y: y, width: unit * 0.65, height: unit * 0.65)
            context.fill(Path(dot), with: .color(.white.opacity(1 - phase * 0.55)))
        }
    }

    private func drawBolt(_ context: inout GraphicsContext, unit: CGFloat, x0: CGFloat, y0: CGFloat, time: TimeInterval) {
        let blink = sin(time * 7) > 0 ? 1.0 : 0.35
        let origin = CGPoint(x: x0 + unit * 5.3, y: y0 + unit * 0.15)
        let points: [(CGFloat, CGFloat)] = [
            (0.9, 0.0), (-0.5, 1.6), (0.3, 1.6), (-0.6, 3.0),
            (0.9, 1.15), (0.15, 1.15), (1.05, 0.0),
        ]
        var path = Path()
        for (index, point) in points.enumerated() {
            let cgPoint = CGPoint(x: origin.x + point.0 * unit, y: origin.y + point.1 * unit)
            if index == 0 { path.move(to: cgPoint) } else { path.addLine(to: cgPoint) }
        }
        path.closeSubpath()
        context.fill(path, with: .color(Color(red: 1.0, green: 0.86, blue: 0.35).opacity(blink)))
    }

    private func drawFog(_ context: inout GraphicsContext, unit: CGFloat, x0: CGFloat, y0: CGFloat, time: TimeInterval) {
        let shift = sin(time * 1.2) * unit * 0.5
        let bar1 = CGRect(x: x0 + unit * 0.5 + shift, y: y0 + unit * 0.45, width: unit * 7, height: unit * 0.55)
        let bar2 = CGRect(x: x0 + unit * 2.2 - shift, y: y0 + unit * 1.55, width: unit * 6, height: unit * 0.55)
        context.fill(Path(roundedRect: bar1, cornerRadius: unit * 0.27), with: .color(.white.opacity(0.5)))
        context.fill(Path(roundedRect: bar2, cornerRadius: unit * 0.27), with: .color(.white.opacity(0.4)))
    }
}
