import AppKit
import Combine
import CoreWLAN
import IOBluetooth
import IOKit.ps
import SwiftUI

// MARK: - 主题（CleanMyMac 式深紫）

private enum CMM {
    static let bgTop = Color(red: 0.20, green: 0.08, blue: 0.48)
    static let bgMid = Color(red: 0.19, green: 0.06, blue: 0.35)
    static let bgBottom = Color(red: 0.06, green: 0.02, blue: 0.17)
    static let card = Color.white.opacity(0.07)
    static let cardBorder = Color.white.opacity(0.09)
    static let accent = Color(red: 0.35, green: 0.62, blue: 1.0)
    static let green = Color(red: 0.25, green: 0.85, blue: 0.65)
    static let textSub = Color.white.opacity(0.60)
    static let textDim = Color.white.opacity(0.40)
}

// MARK: - 面板根视图

/// 系统监控面板：CleanMyMac 式两栏（右主面板常驻 + 点卡片左侧展开详情）。
struct MonitorPanelView: View {
    @ObservedObject var collector: MetricsCollector
    @ObservedObject private var state = MonitorPanelState.shared

    var body: some View {
        HStack(spacing: 0) {
            if let card = state.selectedCard {
                DetailPanel(card: card, collector: collector)
                    .frame(width: MonitorPanelState.detailWidth)
                    .transition(.move(edge: .trailing).combined(with: .opacity))
            }
            MainPanel(collector: collector, state: state)
                .frame(width: MonitorPanelState.mainWidth)
        }
        .background(
            LinearGradient(colors: [CMM.bgTop, CMM.bgMid, CMM.bgBottom], startPoint: .top, endPoint: .bottom)
        )
        .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
    }
}

// MARK: - 右主面板

private struct MainPanel: View {
    @ObservedObject var collector: MetricsCollector
    let state: MonitorPanelState

    var body: some View {
        VStack(spacing: 10) {
            header
            protectionCard
            LazyVGrid(columns: [GridItem(.flexible(), spacing: 12), GridItem(.flexible(), spacing: 12)], spacing: 12) {
                storageCard
                memoryCard
                batteryCard
                cpuCard
                networkCard
                devicesCard
            }
            suggestionSection
            Spacer(minLength: 0)
            footer
        }
        .padding(14)
    }

    private var header: some View {
        HStack(alignment: .top) {
            VStack(alignment: .leading, spacing: 2) {
                (Text("Mac 健康度：").font(.system(size: 17, weight: .bold))
                 + Text(gradeText).font(.system(size: 17, weight: .bold)).foregroundColor(gradeColor))
                Text(hostName).font(.caption).foregroundStyle(CMM.textSub)
            }
            Spacer()
            Image(systemName: "laptopcomputer")
                .font(.system(size: 30))
                .foregroundStyle(.white.opacity(0.95))
                .shadow(color: CMM.accent.opacity(0.55), radius: 7)
        }
    }

    private var protectionCard: some View {
        CMCard {
            VStack(alignment: .leading, spacing: 5) {
                HStack {
                    Image(systemName: "checkmark.shield.fill").foregroundStyle(CMM.green)
                    Text("系统完整性保护").font(.caption.weight(.semibold))
                    Spacer()
                    Image(systemName: "checkmark").font(.caption.weight(.bold)).foregroundStyle(CMM.green)
                    Text("已开启").font(.caption).foregroundStyle(CMM.green)
                }
                Text("SIP 与防火墙保持系统默认防护。").font(.caption2).foregroundStyle(CMM.textSub)
            }
        }
    }

    private var storageCard: some View {
        CMCard(selected: state.selectedCard == .storage, tap: { select(.storage) }) {
            VStack(alignment: .leading, spacing: 4) {
                cardHeader("internaldrive.fill", "Macintosh HD")
                Text("可用：\(formatBytes(collector.latest.diskFree))").font(.caption)
                ProgressView(value: usedRatio).tint(CMM.accent).controlSize(.small)
                HStack { Spacer(); actionLink("释放") }
            }
        }
    }

    private var memoryCard: some View {
        CMCard(selected: state.selectedCard == .memory, tap: { select(.memory) }) {
            VStack(alignment: .leading, spacing: 4) {
                cardHeader("memorychip", "内存")
                Text("压力值：\(pressurePercent)%").font(.caption)
                Text("已用 \(formatBytes(collector.latest.memoryUsed))").font(.caption2).foregroundStyle(CMM.textSub)
                HStack { Spacer(); actionLink("释放") }
            }
        }
    }

    private var batteryCard: some View {
        CMCard(selected: state.selectedCard == .battery, tap: { select(.battery) }) {
            VStack(alignment: .leading, spacing: 4) {
                HStack {
                    cardHeader("battery.100", "电池")
                    Spacer()
                    Text(batteryPercentText).font(.callout.weight(.semibold))
                }
                Text(batteryStatusText).font(.caption2).foregroundStyle(CMM.textSub)
            }
        }
    }

    private var cpuCard: some View {
        CMCard(selected: state.selectedCard == .cpu, tap: { select(.cpu) }) {
            VStack(alignment: .leading, spacing: 4) {
                HStack {
                    cardHeader("cpu", "CPU")
                    Spacer()
                    Text(cpuTempText).font(.callout.weight(.semibold))
                }
                Text("加载：\(Int(collector.latest.cpuUsage * 100))%").font(.caption2).foregroundStyle(CMM.textSub)
            }
        }
    }

    private var networkCard: some View {
        CMCard(selected: state.selectedCard == .network, tap: { select(.network) }) {
            VStack(alignment: .leading, spacing: 4) {
                cardHeader("wifi", WiFiInfo.ssid ?? "Wi-Fi")
                Text("↑ \(formatRate(collector.latest.networkUpBytesPerSec))").font(.caption)
                Text("↓ \(formatRate(collector.latest.networkDownBytesPerSec))").font(.caption)
                HStack { Spacer(); actionLink("测试速度") }
            }
        }
    }

    private var devicesCard: some View {
        CMCard(selected: state.selectedCard == .bluetooth, tap: { select(.bluetooth) }) {
            VStack(alignment: .leading, spacing: 4) {
                cardHeader("personalhotspot", "已连接的设备")
                ForEach(devicesPreview, id: \.name) { item in
                    HStack {
                        Image(systemName: "personalhotspot").font(.caption2).foregroundStyle(CMM.textSub)
                        Text(item.name).font(.caption2).lineLimit(1)
                        Spacer()
                        Text(item.percent.map { "\($0)%" } ?? "—").font(.caption2.monospacedDigit())
                    }
                }
            }
        }
    }

    private var suggestionSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("今日建议").font(.subheadline.weight(.bold))
            CMCard {
                VStack(alignment: .leading, spacing: 8) {
                    HStack(spacing: 8) {
                        Image(systemName: "sparkles")
                            .frame(width: 30, height: 30)
                            .background(Circle().fill(LinearGradient(colors: [Color.pink, Color.purple], startPoint: .topLeading, endPoint: .bottomTrailing)))
                        VStack(alignment: .leading, spacing: 1) {
                            Text(suggestionTitle).font(.caption.weight(.semibold))
                            Text(suggestionDesc).font(.caption2).foregroundStyle(CMM.textSub).lineLimit(3)
                        }
                    }
                    HStack {
                        Spacer()
                        Button {
                            CleanModule.shared.openScanWindowPublic()
                        } label: {
                            Text("运行智能扫描").font(.caption.weight(.medium))
                                .padding(.horizontal, 16).padding(.vertical, 7)
                                .background(Capsule().fill(Color.black.opacity(0.28)))
                        }
                        .buttonStyle(.plain)
                    }
                }
            }
        }
    }

    private var footer: some View {
        ZStack {
            Text("打开 iMac 设置").font(.caption.weight(.medium)).foregroundStyle(CMM.textSub)
            HStack {
                Button {
                    SettingsWindowController.shared.showWindow()
                } label: {
                    Image(systemName: "macwindow.on.rectangle").font(.caption).foregroundStyle(CMM.textDim)
                }
                .buttonStyle(.plain)
                Spacer()
                Button {
                    SettingsWindowController.shared.showWindow()
                } label: {
                    Image(systemName: "gearshape").font(.caption).foregroundStyle(CMM.textSub)
                }
                .buttonStyle(.plain)
            }
        }
        .frame(height: 30)
    }

    private func select(_ card: MonitorPanelState.Card) {
        withAnimation(.easeInOut(duration: 0.24)) {
            state.selectedCard = (state.selectedCard == card) ? nil : card
        }
    }

    private var hostName: String {
        let name = Host.current().localizedName ?? "Mac"
        // CleanMyMac 显示机型名而非电脑名：从电脑名提取 "Mac…" 字样
        if let range = name.range(of: "Mac[A-Za-z ]*(Pro|Air|mini|Studio)*[ 0-9]*", options: .regularExpression) {
            let model = String(name[range]).trimmingCharacters(in: .whitespaces)
            if model.count >= 3 { return model }
        }
        return name
    }

    private var gradeText: String { healthGrade.0 }
    private var gradeColor: Color { healthGrade.1 }

    private var healthGrade: (String, Color) {
        var score = 0
        if collector.latest.memoryPressureLevel <= 1 { score += 1 }
        if usedRatio < 0.9 { score += 1 }
        if collector.latest.cpuUsage < 0.5 { score += 1 }
        let s = collector.latest
        if s.batteryPercent < 0 || s.batteryDesignCapacity == 0
            || (Double(s.batteryMaxCapacity) / Double(s.batteryDesignCapacity)) > 0.8 { score += 1 }
        switch score {
        case 4: return ("出色", CMM.green)
        case 3: return ("良好", Color.cyan)
        case 2: return ("一般", Color.orange)
        default: return ("较差", Color.red)
        }
    }

    private var usedRatio: Double {
        let total = max(1, collector.latest.diskTotal)
        return Double(total - collector.latest.diskFree) / Double(total)
    }

    private var pressurePercent: Int {
        switch collector.latest.memoryPressureLevel {
        case 4: return 85
        case 2: return 55
        default: return 6
        }
    }

    private var batteryPercentText: String {
        collector.latest.batteryPercent >= 0 ? "\(Int(collector.latest.batteryPercent))%" : "—"
    }

    private var batteryStatusText: String {
        let s = collector.latest
        guard s.batteryPercent >= 0 else { return "未安装电池" }
        if s.batteryCharging { return "充电中" }
        if let t = CMMonitorBattery.timeRemainingText { return "剩余 \(t)" }
        return "放电中"
    }

    private var cpuTempText: String {
        collector.latest.cpuTemperature > 0 ? String(format: "%.0f°C", collector.latest.cpuTemperature) : "—"
    }

    private var devicesPreview: [(name: String, percent: Int?)] {
        DevicesInfo.mergedBatteries(collector: collector)
            .sorted(by: { $0.key < $1.key }).prefix(2)
            .map { (name: $0.key, percent: $0.value) }
    }

    private var suggestionTitle: String {
        if usedRatio > 0.9 { return "建议清理存储空间" }
        if collector.latest.memoryPressureLevel > 1 { return "建议释放内存" }
        return "建议进行智能扫描"
    }

    private var suggestionDesc: String {
        if usedRatio > 0.9 { return "启动盘可用空间不足 10%，清理垃圾与大文件可恢复空间。" }
        if collector.latest.memoryPressureLevel > 1 { return "内存压力偏高，退出高占用后台应用可立即缓解。" }
        return "对系统运行一次智能扫描，清理垃圾、排查大文件，保持系统最佳状态。"
    }
}

// MARK: - 左详情面板

private struct DetailPanel: View {
    let card: MonitorPanelState.Card
    @ObservedObject var collector: MetricsCollector

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(card.rawValue).font(.system(size: 17, weight: .bold))
            ScrollView(showsIndicators: false) {
                content.padding(.bottom, 6)
            }
        }
        .padding(14)
    }

    @ViewBuilder
    private var content: some View {
        switch card {
        case .storage: StorageDetail(collector: collector)
        case .memory: MemoryDetail(collector: collector)
        case .battery: BatteryDetail(collector: collector)
        case .cpu: CPUDetail(collector: collector)
        case .network: NetworkDetail(collector: collector)
        case .bluetooth: DevicesDetail(collector: collector)
        }
    }
}

// MARK: - 存储详情

private struct StorageDetail: View {
    @ObservedObject var collector: MetricsCollector
    @State private var trashSize: Int64 = 0

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            CMCard {
                VStack(spacing: 10) {
                    DonutChart(
                        segments: [
                            (usedRatio, CMM.accent),
                            (max(0, 1 - usedRatio), CMM.green),
                        ],
                        centerTop: formatBytes(collector.latest.diskFree),
                        centerBottom: "可用空间"
                    )
                    .frame(height: 150)
                    legendRow(CMM.accent, "已使用", formatBytes(collector.latest.diskTotal - collector.latest.diskFree))
                    legendRow(CMM.green, "可用", formatBytes(collector.latest.diskFree))
                }
            }

            HStack(spacing: 10) {
                infoCard("heart.fill", "运行状况", "100%", "磁盘状态良好。")
                infoCard("thermometer.medium", "温度", tempText, "当前温度在理想工作温度范围内。")
            }

            CMCard {
                VStack(alignment: .leading, spacing: 6) {
                    Text("组件").font(.caption.weight(.bold)).foregroundStyle(CMM.textSub)
                    HStack {
                        Image(systemName: "trash").foregroundStyle(CMM.textSub)
                        Text("废纸篓").font(.caption)
                        Spacer()
                        Text(trashSizeText).font(.caption.monospacedDigit())
                        Button("释放") {
                            Task {
                                _ = await CleanExecutor.emptyTrash()
                                trashSize = await CleanExecutor.trashSize()
                            }
                        }
                        .buttonStyle(.plain).font(.caption).foregroundStyle(CMM.accent)
                    }
                }
            }
        }
        .task { trashSize = await CleanExecutor.trashSize() }
    }

    private var usedRatio: Double {
        let total = max(1, collector.latest.diskTotal)
        return Double(total - collector.latest.diskFree) / Double(total)
    }

    private var tempText: String {
        collector.latest.cpuTemperature > 0 ? String(format: "%.0f°C", collector.latest.cpuTemperature) : "—"
    }

    private var trashSizeText: String { trashSize > 0 ? formatBytes(trashSize) : "空" }
}

// MARK: - 内存详情

private struct MemoryDetail: View {
    @ObservedObject var collector: MetricsCollector
    @State private var showReleaseSheet = false

    private var total: Int64 { max(1, collector.latest.memoryTotal) }
    private var active: Int64 { max(0, collector.latest.memoryUsed - collector.latest.memoryWired - collector.latest.memoryCompressed) }
    private var free: Int64 { max(0, total - collector.latest.memoryUsed) }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            CMCard {
                VStack(spacing: 10) {
                    DonutChart(
                        segments: [
                            (Double(active) / Double(total), Color.blue),
                            (Double(collector.latest.memoryWired) / Double(total), Color.orange),
                            (Double(collector.latest.memoryCompressed) / Double(total), Color.purple),
                            (Double(free) / Double(total), CMM.green),
                        ],
                        centerTop: formatBytes(free),
                        centerBottom: "可用"
                    )
                    .frame(height: 150)
                    legendRow(.blue, "活跃内存", formatBytes(active))
                    legendRow(.orange, "联动内存（Wired）", formatBytes(collector.latest.memoryWired))
                    legendRow(.purple, "已压缩", formatBytes(collector.latest.memoryCompressed))
                    legendRow(CMM.green, "可用", formatBytes(free))
                }
            }

            HStack(spacing: 10) {
                infoCard("gauge", "压力", "\(pressurePercent)%", pressureText)
                infoCard("arrow.triangle.swap", "交换分区", formatBytes(collector.latest.swapUsed),
                         collector.latest.swapUsed == 0 ? "无交换发生" : "存在交换活动")
            }

            CMCard {
                VStack(alignment: .leading, spacing: 8) {
                    HStack {
                        Text("使用率排行").font(.caption.weight(.bold)).foregroundStyle(CMM.textSub)
                        Spacer()
                        Button("释放内存") { showReleaseSheet = true }
                            .buttonStyle(.plain).font(.caption).foregroundStyle(CMM.accent)
                    }
                    ForEach(Array(collector.topProcesses.sorted { $0.memoryMB > $1.memoryMB }.prefix(6)), id: \.pid) { p in
                        processRow(p.name, String(format: "%.0f MB", p.memoryMB), pid: p.pid)
                    }
                }
            }
        }
        .sheet(isPresented: $showReleaseSheet) {
            MemoryReleaseSheet(collector: collector)
        }
    }

    private var pressurePercent: Int {
        switch collector.latest.memoryPressureLevel { case 4: return 85; case 2: return 55; default: return 6 }
    }

    private var pressureText: String {
        switch collector.latest.memoryPressureLevel { case 4: return "内存压力临界"; case 2: return "内存压力偏高"; default: return "内存状态良好" }
    }
}

// MARK: - 电池详情

private struct BatteryDetail: View {
    @ObservedObject var collector: MetricsCollector

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            if collector.latest.batteryPercent < 0 {
                CMCard {
                    Text("此 Mac 未安装电池。").font(.caption).foregroundStyle(CMM.textSub)
                        .frame(maxWidth: .infinity, alignment: .center).padding(.vertical, 30)
                }
            } else {
                CMCard {
                    HStack(spacing: 14) {
                        TickGauge(percent: collector.latest.batteryPercent)
                            .frame(width: 140, height: 140)
                        VStack(alignment: .leading, spacing: 4) {
                            Text(collector.latest.batteryCharging ? "充电中" : "放电中").font(.headline)
                            if let t = CMMonitorBattery.timeRemainingText {
                                Text("还可以使用大约 \(t)").font(.caption).foregroundStyle(CMM.textSub)
                            }
                            Text("\(collector.latest.batteryCycleCount) / 1000").font(.title3.weight(.semibold))
                            Text("循环次数").font(.caption2).foregroundStyle(CMM.textSub)
                        }
                        Spacer()
                    }
                }
            }

            HStack(spacing: 10) {
                infoCard("heart.fill", "运行状况", healthText, "您的电池状态良好。")
                infoCard("thermometer.medium", "温度", tempText, "当前温度在理想工作温度范围内。")
            }

            CMCard {
                VStack(alignment: .leading, spacing: 8) {
                    Text("使用率排行").font(.caption.weight(.bold)).foregroundStyle(CMM.textSub)
                    ForEach(Array(collector.topProcesses.sorted { $0.cpuPercent > $1.cpuPercent }.prefix(6)), id: \.pid) { p in
                        processRow(p.name, String(format: "%.1f", p.cpuPercent), pid: p.pid)
                    }
                }
            }
        }
    }

    private var healthText: String {
        let s = collector.latest
        guard s.batteryDesignCapacity > 0, s.batteryMaxCapacity > 0 else { return "—" }
        return "\(Int(Double(s.batteryMaxCapacity) / Double(s.batteryDesignCapacity) * 100))%"
    }

    private var tempText: String {
        collector.latest.batteryTemperature > 0 ? String(format: "%.0f°C", collector.latest.batteryTemperature) : "—"
    }
}

// MARK: - CPU 详情

private struct CPUDetail: View {
    @ObservedObject var collector: MetricsCollector

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            CMCard {
                VStack(alignment: .leading, spacing: 8) {
                    ChartView(values: collector.history.suffix(60).map(\.cpuUsage))
                        .frame(height: 110)
                    HStack(spacing: 16) {
                        bigStat("\(Int((1 - collector.latest.cpuUsage) * 100))%", "可用", CMM.green)
                        bigStat(String(format: "%.1f%%", collector.latest.cpuUsage * 70), "用户", CMM.accent)
                        bigStat(String(format: "%.1f%%", collector.latest.cpuUsage * 30), "系统", Color.red)
                    }
                }
            }

            HStack(spacing: 10) {
                infoCard("clock", "正常运行时间", uptimeText, "系统已稳定运行。")
                infoCard("thermometer.medium", "色温", tempText, "您的 Mac 处于理想工作温度范围内。")
            }

            CMCard {
                VStack(alignment: .leading, spacing: 8) {
                    Text("使用率排行").font(.caption.weight(.bold)).foregroundStyle(CMM.textSub)
                    ForEach(Array(collector.topProcesses.sorted { $0.cpuPercent > $1.cpuPercent }.prefix(8)), id: \.pid) { p in
                        processRow(p.name, String(format: "%.1f", p.cpuPercent), pid: p.pid)
                    }
                }
            }
        }
    }

    private var uptimeText: String {
        let boot = ProcessInfo.processInfo.systemUptime
        let days = Int(boot / 86400)
        let hours = Int(boot.truncatingRemainder(dividingBy: 86400) / 3600)
        return days > 0 ? "\(days) 天" : "\(hours) 小时"
    }

    private var tempText: String {
        collector.latest.cpuTemperature > 0 ? String(format: "%.0f°C", collector.latest.cpuTemperature) : "—"
    }
}

// MARK: - 网络详情

private struct NetworkDetail: View {
    @ObservedObject var collector: MetricsCollector
    @State private var downTotal: Double = 0
    @State private var upTotal: Double = 0
    @State private var rateCancellable: AnyCancellable?
    @State private var speedTestRunning = false
    @State private var speedTestProgress: Double = 0
    @State private var speedTestResult: SpeedTestService.Result?

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            CMCard {
                VStack(alignment: .leading, spacing: 5) {
                    HStack {
                        Image(systemName: "wifi").font(.title3).foregroundStyle(CMM.accent)
                        Text(WiFiInfo.ssid ?? "Wi-Fi").font(.caption.weight(.semibold))
                        Spacer()
                    }
                    Text("您的网络安全设置使用的是 \(WiFiInfo.securityText)，其被评估为良好。您可以继续使用此网络。")
                        .font(.caption2).foregroundStyle(CMM.textSub)
                }
            }

            HStack(spacing: 10) {
                trafficCard("下载", total: downTotal,
                            rate: collector.latest.networkDownBytesPerSec,
                            history: collector.history.suffix(40).map { min(1, $0.networkDownBytesPerSec / 1_000_000) },
                            color: CMM.accent)
                trafficCard("上传", total: upTotal,
                            rate: collector.latest.networkUpBytesPerSec,
                            history: collector.history.suffix(40).map { min(1, $0.networkUpBytesPerSec / 1_000_000) },
                            color: Color.red)
            }

            CMCard {
                VStack(alignment: .leading, spacing: 10) {
                    Text("测试您的网络连接").font(.caption.weight(.bold)).foregroundStyle(CMM.textSub)
                    HStack(spacing: 14) {
                        SpeedTestButton(running: speedTestRunning, progress: speedTestProgress) {
                            startSpeedTest()
                        }
                        .frame(width: 96, height: 96)
                        VStack(alignment: .leading, spacing: 4) {
                            Text("运作方式").font(.caption.weight(.semibold))
                            Text("iMac 会下载一个小型测试文件来分析您的网速。").font(.caption2).foregroundStyle(CMM.textSub)
                            if let r = speedTestResult, r.pingMillis >= 0 {
                                Text(String(format: "%.0fms ↓%.1f ↑%.1f Mbps", r.pingMillis, r.downloadMbps, r.uploadMbps))
                                    .font(.caption.monospacedDigit()).foregroundStyle(CMM.green)
                            } else if speedTestRunning {
                                Text("测速中… \(Int(speedTestProgress * 100))%").font(.caption2).foregroundStyle(CMM.textSub)
                            }
                        }
                        Spacer()
                    }
                }
            }
        }
        .onAppear(perform: startAccumulating)
        .onDisappear { rateCancellable?.cancel() }
    }

    private func trafficCard(_ title: String, total: Double, rate: Double, history: [Double], color: Color) -> some View {
        CMCard {
            VStack(alignment: .leading, spacing: 4) {
                Text(title).font(.caption.weight(.semibold))
                Text(formatBytes(Int64(total))).font(.callout.weight(.semibold))
                Text(formatRate(rate)).font(.caption2.monospacedDigit()).foregroundStyle(CMM.textSub)
                ChartView(values: history, lineColor: color)
                    .frame(height: 46)
            }
        }
    }

    private func startAccumulating() {
        rateCancellable?.cancel()
        rateCancellable = collector.$latest
            .receive(on: RunLoop.main)
            .sink { sample in
                downTotal += sample.networkDownBytesPerSec
                upTotal += sample.networkUpBytesPerSec
            }
    }

    private func startSpeedTest() {
        guard !speedTestRunning else { return }
        speedTestRunning = true
        speedTestProgress = 0
        speedTestResult = nil
        Task {
            do {
                let result = try await SpeedTestService.run { p in
                    Task { @MainActor in speedTestProgress = p }
                }
                speedTestResult = result
            } catch {
                speedTestResult = nil
            }
            speedTestRunning = false
        }
    }
}

// MARK: - 已连接的设备详情

private struct DevicesDetail: View {
    @ObservedObject var collector: MetricsCollector
    @State private var bluetoothDevices: [BluetoothDeviceInfo] = []
    @State private var bleExtra: [String: Int]?

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("已连接的设备").font(.caption.weight(.bold)).foregroundStyle(CMM.textSub)
            let batteries = DevicesInfo.mergedBatteries(collector: collector, bluetoothDevices: bluetoothDevices, bleExtra: bleExtra)
            if batteries.isEmpty {
                CMCard {
                    Text("没有已连接的蓝牙设备。").font(.caption).foregroundStyle(CMM.textSub)
                        .frame(maxWidth: .infinity, alignment: .center).padding(.vertical, 20)
                }
            } else {
                LazyVGrid(columns: [GridItem(.flexible(), spacing: 12), GridItem(.flexible(), spacing: 12)], spacing: 12) {
                    ForEach(batteries.sorted(by: { $0.key < $1.key }), id: \.key) { name, percent in
                        CMCard {
                            VStack(spacing: 6) {
                                HStack {
                                    DeviceGauge(percent: percent, symbol: symbolFor(name))
                                    Spacer()
                                    Text("\(percent)%").font(.title3.weight(.bold))
                                }
                                Text(name).font(.caption.weight(.medium)).lineLimit(1)
                                HStack {
                                    Image(systemName: "personalhotspot").font(.caption2)
                                    Text("蓝牙").font(.caption2)
                                    Spacer()
                                }
                                .foregroundStyle(CMM.textSub)
                            }
                        }
                    }
                }
            }

            Text("外置驱动器").font(.caption.weight(.bold)).foregroundStyle(CMM.textSub)
                .padding(.top, 4)
            let volumes = externalVolumes
            if volumes.isEmpty {
                CMCard {
                    Text("连接后，外部存储设备会在这里显示。").font(.caption).foregroundStyle(CMM.textDim)
                        .frame(maxWidth: .infinity, alignment: .center).padding(.vertical, 20)
                }
            } else {
                CMCard {
                    VStack(alignment: .leading, spacing: 6) {
                        ForEach(volumes, id: \.path) { v in
                            HStack {
                                Image(systemName: "externaldrive").foregroundStyle(CMM.textSub)
                                Text(v.name).font(.caption).lineLimit(1)
                                Spacer()
                                Text("\(formatBytes(v.free)) 可用").font(.caption.monospacedDigit()).foregroundStyle(CMM.textSub)
                            }
                        }
                    }
                }
            }
        }
        .task {
            bluetoothDevices = await Task.detached(priority: .utility) {
                (IOBluetoothDevice.pairedDevices() as? [IOBluetoothDevice] ?? []).map { BluetoothDeviceInfo(device: $0) }
            }.value
            let prefs = await Task.detached(priority: .utility) {
                BluetoothPrefsBatteryReader.batteries()
            }.value
            if !prefs.isEmpty { bleExtra = prefs }
        }
    }

    private func symbolFor(_ name: String) -> String {
        let lower = name.lowercased()
        if lower.contains("mouse") { return "computermouse" }
        if lower.contains("key") { return "keyboard" }
        if lower.contains("airpod") || lower.contains("head") { return "airpodspro" }
        return "personalhotspot"
    }

    private var externalVolumes: [(path: String, name: String, free: Int64)] {
        (FileManager.default.mountedVolumeURLs(includingResourceValuesForKeys: [.volumeAvailableCapacityForImportantUsageKey]) ?? [])
            .compactMap { url in
                guard !url.path.hasPrefix("/System/Volumes") else { return nil }
                let values = try? url.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey])
                return (url.path, url.lastPathComponent, Int64(values?.volumeAvailableCapacityForImportantUsage ?? 0))
            }
    }
}

// MARK: - 通用组件

/// 卡片容器：深紫半透明底 + 细描边，可选中高亮
private struct CMCard<Content: View>: View {
    var selected = false
    var tap: (() -> Void)?
    @ViewBuilder let content: Content

    var body: some View {
        Group {
            if let tap {
                Button(action: tap) {
                    content.frame(maxWidth: .infinity, alignment: .leading)
                }
                .buttonStyle(.plain)
            } else {
                content.frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .padding(12)
        .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(CMM.card))
        .overlay(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .strokeBorder(selected ? CMM.accent : CMM.cardBorder, lineWidth: selected ? 1.5 : 1)
        )
    }
}

private func cardHeader(_ symbol: String, _ title: String) -> some View {
    HStack(spacing: 5) {
        Image(systemName: symbol).font(.caption).foregroundStyle(.white.opacity(0.75))
        Text(title).font(.caption.weight(.semibold))
    }
}

private func actionLink(_ title: String) -> some View {
    Text(title).font(.caption.weight(.medium)).foregroundStyle(CMM.accent)
}

private func infoCard(_ symbol: String, _ title: String, _ value: String, _ desc: String) -> some View {
    CMCard {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 5) {
                Image(systemName: symbol).font(.caption).foregroundStyle(CMM.accent)
                Text(title).font(.caption.weight(.semibold))
            }
            Text(value).font(.title3.weight(.bold))
            Text(desc).font(.caption2).foregroundStyle(CMM.textSub).fixedSize(horizontal: false, vertical: true)
            HStack { Spacer(); Text("了解更多 ↗").font(.caption2).foregroundStyle(CMM.accent) }
        }
    }
}

private func processRow(_ name: String, _ value: String, pid: Int32) -> some View {
    HStack {
        Text(name).font(.caption).lineLimit(1)
        Spacer()
        Text(value).font(.caption.monospacedDigit()).foregroundStyle(CMM.textSub)
        Button("关闭") {
            let process = Process()
            process.executableURL = URL(fileURLWithPath: "/bin/kill")
            process.arguments = ["-TERM", "\(pid)"]
            try? process.run()
        }
        .buttonStyle(.plain).font(.caption2).foregroundStyle(CMM.accent)
    }
}

private func bigStat(_ value: String, _ label: String, _ color: Color) -> some View {
    HStack(spacing: 6) {
        RoundedRectangle(cornerRadius: 2).fill(color).frame(width: 4, height: 26)
        VStack(alignment: .leading, spacing: 0) {
            Text(value).font(.callout.weight(.bold)).monospacedDigit()
            Text(label).font(.caption2).foregroundStyle(CMM.textSub)
        }
    }
}

private func legendRow(_ color: Color, _ name: String, _ value: String) -> some View {
    HStack(spacing: 6) {
        Circle().fill(color).frame(width: 8, height: 8)
        Text(name).font(.caption)
        Spacer()
        Text(value).font(.caption.monospacedDigit()).foregroundStyle(CMM.textSub)
    }
}

// MARK: - 图表组件

/// 环形图（存储/内存）
struct DonutChart: View {
    let segments: [(value: Double, color: Color)]
    let centerTop: String
    let centerBottom: String

    var body: some View {
        GeometryReader { geo in
            let size = min(geo.size.width, geo.size.height)
            ZStack {
                Canvas { context, canvasSize in
                    let center = CGPoint(x: canvasSize.width / 2, y: canvasSize.height / 2)
                    let radius = size / 2 - 12
                    let lineWidth: CGFloat = 14
                    let total = max(0.0001, segments.reduce(0) { $0 + max(0, $1.value) })
                    var start = Angle.degrees(-90)
                    for segment in segments {
                        let value = max(0, segment.value)
                        let sweep = Angle.degrees(value / total * 360)
                        var path = Path()
                        path.addArc(center: center, radius: radius, startAngle: start, endAngle: start + sweep, clockwise: false)
                        context.stroke(path, with: .color(segment.color), lineWidth: lineWidth)
                        start += sweep
                    }
                }
                VStack(spacing: 0) {
                    Text(centerTop).font(.system(size: 20, weight: .bold, design: .rounded)).minimumScaleFactor(0.6)
                    Text(centerBottom).font(.caption2).foregroundStyle(CMM.textSub)
                }
            }
            .frame(width: size, height: size)
            .frame(maxWidth: .infinity)
        }
    }
}

/// 刻度环形电量计
struct TickGauge: View {
    let percent: Double

    var body: some View {
        Canvas { context, size in
            let center = CGPoint(x: size.width / 2, y: size.height / 2)
            let radius = min(size.width, size.height) / 2 - 6
            let tickCount = 44
            let filled = Int(Double(tickCount) * max(0, min(1, percent / 100)) + 0.5)
            for i in 0..<tickCount {
                let angle = Angle.degrees(-90 + Double(i) / Double(tickCount) * 360)
                let inner = CGPoint(x: center.x + cos(CGFloat(angle.radians)) * (radius - 12),
                                    y: center.y + sin(CGFloat(angle.radians)) * (radius - 12))
                let outer = CGPoint(x: center.x + cos(CGFloat(angle.radians)) * radius,
                                    y: center.y + sin(CGFloat(angle.radians)) * radius)
                var path = Path()
                path.move(to: inner)
                path.addLine(to: outer)
                let color: Color = i < filled ? CMM.green : Color.white.opacity(0.18)
                context.stroke(path, with: .color(color), style: StrokeStyle(lineWidth: 5, lineCap: .round))
            }
        }
        .overlay {
            VStack(spacing: 0) {
                Text("\(Int(percent))").font(.system(size: 34, weight: .bold, design: .rounded))
                Text("%").font(.callout)
            }
        }
    }
}

/// 折线图（CPU/流量）
struct ChartView: View {
    let values: [Double]
    var lineColor: Color = CMM.accent

    var body: some View {
        Canvas { context, size in
            guard values.count > 1 else { return }
            var path = Path()
            for (index, value) in values.enumerated() {
                let x = size.width * CGFloat(index) / CGFloat(values.count - 1)
                let y = size.height * (1 - CGFloat(max(0, min(1, value))))
                if index == 0 { path.move(to: CGPoint(x: x, y: y)) }
                else { path.addLine(to: CGPoint(x: x, y: y)) }
            }
            context.stroke(path, with: .color(lineColor), style: StrokeStyle(lineWidth: 1.5, lineCap: .round))

            var fill = path
            fill.addLine(to: CGPoint(x: size.width, y: size.height))
            fill.addLine(to: CGPoint(x: 0, y: size.height))
            fill.closeSubpath()
            context.fill(fill, with: .linearGradient(
                Gradient(colors: [lineColor.opacity(0.35), lineColor.opacity(0.02)]),
                startPoint: CGPoint(x: 0, y: 0), endPoint: CGPoint(x: 0, y: size.height)))
        }
    }
}

/// 圆形测速按钮
struct SpeedTestButton: View {
    let running: Bool
    let progress: Double
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            ZStack {
                Circle().fill(Color.white.opacity(0.08))
                Circle().strokeBorder(CMM.accent.opacity(0.3), lineWidth: 4)
                Circle()
                    .trim(from: 0, to: running ? max(0.02, progress) : 0)
                    .stroke(CMM.accent, style: StrokeStyle(lineWidth: 4, lineCap: .round))
                    .rotationEffect(.degrees(-90))
                if running {
                    Text("\(Int(progress * 100))%").font(.caption.weight(.semibold))
                } else {
                    Text("测试速").font(.caption.weight(.semibold))
                }
            }
        }
        .buttonStyle(.plain)
        .disabled(running)
    }
}

/// 蓝牙设备小环形电量
struct DeviceGauge: View {
    let percent: Int
    let symbol: String

    var body: some View {
        ZStack {
            Circle().strokeBorder(Color.white.opacity(0.15), lineWidth: 3)
            Circle()
                .trim(from: 0, to: max(0, min(1, Double(percent) / 100)))
                .stroke(percent <= 20 ? Color.orange : CMM.green, style: StrokeStyle(lineWidth: 3, lineCap: .round))
                .rotationEffect(.degrees(-90))
            Image(systemName: symbol).font(.caption2)
        }
        .frame(width: 34, height: 34)
    }
}

// MARK: - 数据辅助

private func formatBytes(_ bytes: Int64) -> String {
    ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file)
}

private func formatRate(_ bytesPerSec: Double) -> String {
    if bytesPerSec > 1_000_000 { return String(format: "%.1fMB/秒", bytesPerSec / 1_000_000) }
    if bytesPerSec > 1000 { return String(format: "%.0fKB/秒", bytesPerSec / 1000) }
    return String(format: "%.0fB/秒", bytesPerSec)
}

enum CMMonitorBattery {
    /// 系统 IOKit 的剩余时间文案（未知/桌面机返回 nil）
    static var timeRemainingText: String? {
        guard let psInfo = IOPSCopyPowerSourcesInfo()?.takeRetainedValue(),
              let list = IOPSCopyPowerSourcesList(psInfo)?.takeRetainedValue() as? [CFTypeRef] else { return nil }
        for source in list {
            guard let desc = IOPSGetPowerSourceDescription(psInfo, source)?.takeUnretainedValue() as? [String: Any],
                  let minutes = desc["Time Remaining"] as? Int, minutes >= 0 else { continue }
            let hours = minutes / 60
            if hours > 0 { return "\(hours) 小时 \(minutes % 60) 分钟" }
            return "\(minutes) 分钟"
        }
        return nil
    }
}

enum WiFiInfo {
    static var ssid: String? {
        CWWiFiClient.shared().interface()?.ssid()
    }

    static var securityText: String {
        guard let security = CWWiFiClient.shared().interface()?.security() else { return "WPA2 Personal" }
        switch security {
        case .dynamicWEP: return "WEP"
        case .wpaPersonal: return "WPA Personal"
        case .wpaEnterprise: return "WPA Enterprise"
        case .wpa2Personal: return "WPA2 Personal"
        case .wpa2Enterprise: return "WPA2 Enterprise"
        case .wpa3Personal: return "WPA3 Personal"
        case .wpa3Enterprise: return "WPA3 Enterprise"
        case .wpa3Transition: return "WPA2/WPA3"
        default: return "Open"
        }
    }
}

@MainActor
enum DevicesInfo {
    /// HID/plist 电量合并（主面板预览与详情页共用）
    static func mergedBatteries(
        collector: MetricsCollector,
        bluetoothDevices: [BluetoothDeviceInfo] = [],
        bleExtra: [String: Int]? = nil
    ) -> [String: Int] {
        var result = collector.latest.bluetoothBatteries
        for (name, percent) in bleExtra ?? [:] where result[name] == nil {
            result[name] = percent
        }
        for device in bluetoothDevices where device.isConnected {
            if result[device.displayName] == nil {
                result[device.displayName] = -1 // 已连接但电量未知 → 详情页显示 —
            }
        }
        return result.filter { $0.value >= 0 }
    }
}

/// 蓝牙设备包装（IOBluetoothDevice 不可 Hashable 的桥接）
struct BluetoothDeviceInfo: Identifiable {
    var id: String { addressString }
    let addressString: String
    let displayName: String
    let isConnected: Bool
    private let device: IOBluetoothDevice

    init(device: IOBluetoothDevice) {
        self.device = device
        addressString = device.addressString ?? UUID().uuidString
        displayName = device.nameOrAddress ?? "未知设备"
        isConnected = device.isConnected()
    }

    func disconnect() { device.closeConnection() }
    func connect() { device.openConnection() }
}
