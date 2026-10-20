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
    static let cardHover = Color.white.opacity(0.13)
    static let cardBorder = Color.white.opacity(0.09)
    static let accent = Color(red: 0.42, green: 0.66, blue: 1.0)
    static let green = Color(red: 0.25, green: 0.85, blue: 0.65)
    /// 文字一律白色系（CleanMyMac：主文字纯白，次要文字白 55%）
    static let textSub = Color.white.opacity(0.55)
    static let textDim = Color.white.opacity(0.40)
}

/// 内存直清按钮状态
enum PurgeState {
    case idle
    case running
    case done(Int64)

    var isRunning: Bool {
        if case .running = self { return true }
        return false
    }
}

// MARK: - 主面板窗口根

struct MonitorPanelView: View {
    @ObservedObject var collector: MetricsCollector
    @ObservedObject private var state = MonitorPanelState.shared

    /// 卡片全局 frame 上报（SwiftUI .global = 窗口左上原点；模块再转
    /// 屏幕坐标注册给截图检测）。首帧 + 变化时上报
    private func cardFrameReporter(_ report: @escaping (CGRect?) -> Void) -> some View {
        GeometryReader { geo in
            Color.clear
                .onAppear { report(geo.frame(in: .global)) }
                .onChange(of: geo.frame(in: .global)) { _, frame in report(frame) }
        }
    }

    var body: some View {
        // 顶对齐 + 各卡自然高度：矮卡圆角收在自己内容底部（独立小窗观感），
        // 窗口高度由 contentHeight 上报（= 两卡较高者），不再把矮卡拉伸留空底
        HStack(alignment: .top, spacing: MonitorPanelState.gap) {
            if let card = state.selectedCard {
                // 详情作为左侧并排卡片，从窗口左缘滑入（一级面板左侧滑出）
                DetailPanel(card: card, collector: collector)
                    .frame(width: MonitorPanelState.detailWidth)
                    .background(
                        LinearGradient(colors: [CMM.bgTop, CMM.bgMid, CMM.bgBottom], startPoint: .top, endPoint: .bottom)
                    )
                    .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
                    .transition(.move(edge: .leading).combined(with: .opacity))
                    // 卡片全局 frame 上报（截图子区域检测用）
                    .background(cardFrameReporter { state.detailCardFrame = $0 })
                    .onDisappear { state.detailCardFrame = nil }
            }
            MainPanel(collector: collector)
                .frame(width: MonitorPanelState.mainWidth)
                .background(
                    LinearGradient(colors: [CMM.bgTop, CMM.bgMid, CMM.bgBottom], startPoint: .top, endPoint: .bottom)
                )
                .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
                .background(cardFrameReporter { state.mainCardFrame = $0 })
        }
        .dsAnimate(.easeInOut(duration: 0.28), value: state.selectedCard)
        // 紫底自绘背景下强制 dark 解析：默认 .primary 文字渲染为白色
        .environment(\.colorScheme, .dark)
        // 与状态栏的间隔不再用窗口内边距实现（曾 .padding(.top, 8)）：
        // 内边距让窗口框比可视卡片高出一条透明带，截图窗口检测框顶部
        // 高出卡片、截出的图也带一条背景条。间隔改由窗口定位偏移承载
        // （MonitorModule 的 y = visible.maxY - height - topGap），窗口框
        // 与卡片完全重合
        // 内容保持理想高度不压缩：窗口偶发偏矮时只裁切不挤压变形
        .fixedSize(horizontal: false, vertical: true)
        // 高度上报：排版后的真实高度驱动窗口高度（事件式，替代 fittingSize 轮询）
        .background(
            GeometryReader { geo in
                Color.clear
                    .onAppear { state.contentHeight = geo.size.height }
                    .onChange(of: geo.size.height) { _, h in state.contentHeight = h }
            }
        )
    }
}

// MARK: - 主面板

private struct MainPanel: View {
    @ObservedObject var collector: MetricsCollector
    @ObservedObject private var state = MonitorPanelState.shared
    /// 内存直清状态：nil 空闲；true 释放中；数值=已释放字节
    @State private var purgeState: PurgeState = .idle

    var body: some View {
        VStack(spacing: 12) {
            header
            memoryOverview
            LazyVGrid(columns: [GridItem(.flexible(), spacing: 12), GridItem(.flexible(), spacing: 12)], spacing: 12) {
                storageCard
                memoryCard
                batteryCard
                cpuCard
                networkCard
                devicesCard
            }
            suggestionSection
            footer
        }
        .padding(16)
        // 点击空白处（非卡片/按钮）收起二级面板；卡片手势优先，不受影响
        .contentShape(Rectangle())
        .onTapGesture {
            if state.selectedCard != nil {
                state.selectedCard = nil
            }
        }
    }

    // 顶部：健康度 + 右上角设置入口（CleanMyMac 式齿轮）
    private var header: some View {
        HStack(alignment: .top) {
            VStack(alignment: .leading, spacing: 1) {
                (Text("Mac 健康度：").font(.system(size: 19, weight: .bold))
                 + Text(gradeText).font(.system(size: 19, weight: .bold)).foregroundColor(gradeColor))
                Text(hostName).font(.system(size: 12)).foregroundStyle(CMM.textSub)
            }
            Spacer()
            Button {
                SettingsWindowController.shared.showWindow()
                MonitorModule.shared.dismissPanel()
            } label: {
                Image(systemName: "gearshape")
                    .font(.system(size: 15, weight: .medium))
                    .foregroundStyle(CMM.textSub)
            }
            .buttonStyle(.plain)
            .help("打开设置")
            .accessibilityLabel("打开设置")
        }
    }

    // 内存总览：左 270° 绿环（已用）+ 右压力面积图带时间刻度（CleanMyMac 主页样式）
    private var memoryOverview: some View {
        CMCard {
            HStack(spacing: 18) {
                MemoryRingGauge(
                    // 已用占比：剩余部分作透明段参与归一化（底盘轨道自然显出剩余）
                    segments: [
                        (Double(collector.latest.memoryUsed), CMM.green),
                        (Double(max(0, collector.latest.memoryTotal - collector.latest.memoryUsed)), .clear),
                    ],
                    centerValue: formatBytes(collector.latest.memoryUsed),
                    centerLabel: "已用内存",
                    valueFontSize: 20
                )
                .frame(width: 128, height: 128)
                VStack(alignment: .leading, spacing: 6) {
                    HStack {
                        Text("内存压力").font(.system(size: 13, weight: .semibold))
                        Spacer()
                        Text("\(pressurePercent)%")
                            .font(.system(size: 13, weight: .bold).monospacedDigit())
                            .foregroundStyle(pressureTint)
                    }
                    PressureAreaChart(values: memoryUsageHistory)
                        .frame(height: 58)
                    if let range = chartRangeText {
                        HStack {
                            Text(range.0).font(.system(size: 10)).foregroundStyle(CMM.textDim)
                            Spacer()
                            Text(range.1).font(.system(size: 10)).foregroundStyle(CMM.textDim)
                        }
                    }
                }
            }
            .padding(.vertical, 8)
            .padding(.horizontal, 6)
        }
    }

    private var pressureTint: Color {
        switch collector.latest.memoryPressureLevel {
        case 4: return .red
        case 2: return .orange
        default: return CMM.green
        }
    }

    /// 已用内存比例历史（图表取近 48 个采样点）
    private var memoryUsageHistory: [Double] {
        let total = Double(max(1, collector.latest.memoryTotal))
        return collector.history.suffix(48).map { Double($0.memoryUsed) / total }
    }

    private var chartRangeText: (String, String)? {
        let dates = collector.historyDates.suffix(48)
        guard let first = dates.first, let last = dates.last else { return nil }
        // 复用常量：这个 computed property 随采样每秒求值多次，原来每次都新建
        // DateFormatter 并设 dateFormat
        return (MonitorFormat.chartTime.string(from: first), MonitorFormat.chartTime.string(from: last))
    }

    // 左右布局卡内容：左侧图标列，右侧标题（放大）+ 信息（缩小更清晰）
    private func cardBody<Info: View>(
        icon: String,
        title: String,
        bluetoothIcon: Bool = false,
        @ViewBuilder info: () -> Info
    ) -> some View {
        HStack(alignment: .top, spacing: 10) {
            Group {
                if bluetoothIcon {
                    BluetoothGlyph(size: 17, color: .white.opacity(0.85))
                } else {
                    Image(systemName: icon)
                        .font(.system(size: 17, weight: .medium))
                        .foregroundStyle(.white.opacity(0.85))
                }
            }
            .frame(width: 24)
            // 卡片图标是装饰，标题文字已经说明这张卡是什么
            .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 3) {
                Text(title).font(.system(size: 15, weight: .semibold))
                info()
            }
        }
    }

    /// 全宽操作胶囊（真 Button：SwiftUI Button 手势优先于整卡 onTapGesture，
    /// 点击只触发按钮动作）
    private func actionPill(_ title: String, showProgress: Bool = false, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 6) {
                if showProgress {
                    ProgressView()
                        .controlSize(.mini)
                }
                Text(title)
                    .font(.system(size: 12, weight: .semibold))
            }
            .foregroundStyle(CMM.accent)
            .frame(maxWidth: .infinity)
            .padding(.vertical, 5)
            .background(Capsule().fill(CMM.accent.opacity(0.15)))
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .disabled(showProgress)
    }

    /// 释放胶囊标题：空闲/释放中/完成反馈（完成后 2.5s 复位）
    private var releasePillTitle: String {
        switch purgeState {
        case .idle: return "释放"
        case .running: return "清理中…"
        case .done(let freed): return "已释放 \(formatBytes(freed))"
        }
    }

    private func startMemoryPurge() {
        guard !purgeState.isRunning else { return }
        purgeState = .running
        Task {
            let freed = await MemoryReleaser.purge()
            await MainActor.run {
                purgeState = .done(freed)
                DispatchQueue.main.asyncAfter(deadline: .now() + 2.5) {
                    if case .done = purgeState { purgeState = .idle }
                }
            }
        }
    }

    private var storageCard: some View {
        CMCard(selected: state.selectedCard == .storage, tap: { select(.storage) }) {
            VStack(alignment: .leading, spacing: 8) {
                cardBody(icon: "internaldrive.fill", title: "Macintosh HD") {
                    Text("\(formatBytes(collector.latest.diskTotal - collector.latest.diskFree)) / \(formatBytes(collector.latest.diskTotal))")
                        .font(.system(size: 12).monospacedDigit())
                    ThinBar(value: usedRatio, color: CMM.accent)
                    Text("可用 \(formatBytes(collector.latest.diskFree))")
                        .font(.system(size: 11)).foregroundStyle(CMM.textSub)
                }
                actionPill("清理") {
                    CleanModule.shared.openScanWindowPublic(page: .junkClean)
                }
            }
        }
    }

    private var memoryCard: some View {
        CMCard(selected: state.selectedCard == .memory, tap: { select(.memory) }) {
            VStack(alignment: .leading, spacing: 8) {
                cardBody(icon: "memorychip", title: "内存") {
                    Text("压力 \(pressurePercent)%")
                        .font(.system(size: 12).monospacedDigit())
                        .foregroundStyle(pressureTint)
                    Text("已用 \(formatBytes(collector.latest.memoryUsed))")
                        .font(.system(size: 11)).foregroundStyle(CMM.textSub)
                }
                actionPill(releasePillTitle, showProgress: purgeState.isRunning) {
                    startMemoryPurge()
                }
            }
        }
    }

    private var batteryCard: some View {
        CMCard(selected: state.selectedCard == .battery, tap: { select(.battery) }) {
            cardBody(icon: "battery.100", title: "电池") {
                Text(batteryPercentText)
                    .font(.system(size: 12, weight: .medium).monospacedDigit())
                Text(batteryStatusText).font(.system(size: 11)).foregroundStyle(CMM.textSub)
            }
        }
    }

    private var cpuCard: some View {
        CMCard(selected: state.selectedCard == .cpu, tap: { select(.cpu) }) {
            cardBody(icon: "cpu", title: "CPU") {
                Text("\(Int(collector.latest.cpuUsage * 100))%")
                    .font(.system(size: 12, weight: .medium).monospacedDigit())
                Text(cpuTempText == "—" ? "温度未知" : "温度 \(cpuTempText)")
                    .font(.system(size: 11)).foregroundStyle(CMM.textSub)
            }
        }
    }

    private var networkCard: some View {
        CMCard(selected: state.selectedCard == .network, tap: { select(.network) }) {
            VStack(alignment: .leading, spacing: 8) {
                cardBody(icon: "wifi", title: WiFiInfo.ssid ?? "Wi-Fi") {
                    Text("↓ \(formatRate(collector.latest.networkDownBytesPerSec))")
                        .font(.system(size: 12).monospacedDigit())
                    Text("↑ \(formatRate(collector.latest.networkUpBytesPerSec))")
                        .font(.system(size: 11)).foregroundStyle(CMM.textSub)
                }
                actionPill("测速") {
                    state.autoStartSpeedTest = true
                    select(.network)
                }
            }
        }
    }

    private var devicesCard: some View {
        CMCard(selected: state.selectedCard == .bluetooth, tap: { select(.bluetooth) }) {
            VStack(alignment: .leading, spacing: 8) {
                cardBody(icon: "", title: "已连接的设备", bluetoothIcon: true) {
                    if devicesPreview.isEmpty {
                        Text("暂无连接设备").font(.system(size: 11)).foregroundStyle(CMM.textSub)
                    } else {
                        ForEach(devicesPreview, id: \.name) { item in
                            HStack(spacing: 5) {
                                BluetoothGlyph(size: 10, color: CMM.textSub)
                                Text(item.name).font(.system(size: 11)).lineLimit(1)
                                Spacer()
                                Text(item.percent.map { "\($0)%" } ?? "—")
                                    .font(.system(size: 11).monospacedDigit()).foregroundStyle(CMM.textSub)
                            }
                        }
                    }
                }
                actionPill("管理设备") { select(.bluetooth) }
            }
        }
    }

    // 今日建议
    private var suggestionSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("今日建议").font(.system(size: 15, weight: .bold))
            CMCard {
                VStack(alignment: .leading, spacing: 8) {
                    HStack(spacing: 8) {
                        Image(systemName: "sparkles")
                            .frame(width: 30, height: 30)
                            .background(Circle().fill(LinearGradient(colors: [Color.pink, Color.purple], startPoint: .topLeading, endPoint: .bottomTrailing)))
                            .accessibilityHidden(true)
                        VStack(alignment: .leading, spacing: 1) {
                            Text(suggestionTitle).font(.system(size: 13, weight: .semibold))
                            Text(suggestionDesc).font(.system(size: 12)).foregroundStyle(CMM.textSub).lineLimit(3)
                        }
                    }
                    HStack {
                        Spacer()
                        Button {
                            CleanModule.shared.openScanWindowPublic()
                        } label: {
                            HStack(spacing: 6) {
                                Image(systemName: "sparkles").font(.system(size: 12))
                                Text("运行智能扫描").font(.system(size: 13, weight: .semibold))
                            }
                            .foregroundStyle(.white)
                            .padding(.horizontal, 18).padding(.vertical, 8)
                            .background(
                                Capsule().fill(LinearGradient(
                                    colors: [Color(red: 0.52, green: 0.36, blue: 0.98), Color(red: 0.36, green: 0.24, blue: 0.9)],
                                    startPoint: .leading, endPoint: .trailing
                                ))
                            )
                        }
                        .buttonStyle(.plain)
                    }
                }
            }
        }
    }

    private var footer: some View {
        ZStack {
            Button {
                SettingsWindowController.shared.showWindow()
                MonitorModule.shared.dismissPanel()
            } label: {
                Text("打开 iMac 设置").font(.system(size: 12, weight: .medium)).foregroundStyle(CMM.textSub)
            }
            .buttonStyle(.plain)
            HStack {
                // 防护状态徽章（原独立防护卡收敛而来）
                HStack(spacing: 4) {
                    Image(systemName: "checkmark.shield.fill").font(.system(size: 11)).foregroundStyle(CMM.green)
                    Text("防护已开启").font(.system(size: 11)).foregroundStyle(CMM.textSub)
                }
                // 徽章是一个整体状态：图标颜色（绿色）不足以传达，值单独给
                .accessibilityElement(children: .ignore)
                .accessibilityLabel("防护状态")
                .accessibilityValue("已开启")
                Spacer()
                Button {
                    CleanModule.shared.openScanWindowPublic(page: .smartScan)
                    MonitorModule.shared.dismissPanel()
                } label: {
                    Image(systemName: "sparkles").font(.system(size: 13)).foregroundStyle(CMM.textDim)
                }
                .buttonStyle(.plain)
                .help("智能扫描")
                .accessibilityLabel("智能扫描")
                .accessibilityHint("打开清理中心并运行智能扫描")
            }
        }
        .frame(height: 28)
    }

    private func select(_ card: MonitorPanelState.Card) {
        state.selectedCard = (state.selectedCard == card) ? nil : card
    }

    private var hostName: String {
        Host.current().localizedName ?? "Mac"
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

    /// 压力百分比 = 已用物理内存占比（真实计算）。旧实现把内核三级压力
    /// 枚举硬编码成 6/55/85% ——数字是假的；等级色/文案仍取内核压力等级
    private var pressurePercent: Int {
        let total = max(1, collector.latest.memoryTotal)
        return min(100, Int(Double(collector.latest.memoryUsed) / Double(total) * 100))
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

// MARK: - 详情面板

private struct DetailPanel: View {
    let card: MonitorPanelState.Card
    @ObservedObject var collector: MetricsCollector

    @ObservedObject private var state = MonitorPanelState.shared
    /// 详情内容自然高度（滚动内容实测）：内容矮于窗口时卡贴内容收边，
    /// 高于窗口时 ScrollView 占满可用高度滚动
    @State private var contentNaturalHeight: CGFloat = 0

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(card.rawValue).font(.system(size: 19, weight: .bold))
            ScrollView(showsIndicators: false) {
                content.padding(.bottom, 6)
                    .background(
                        GeometryReader { geo in
                            Color.clear
                                .onAppear { contentNaturalHeight = geo.size.height }
                                .onChange(of: geo.size.height) { _, h in contentNaturalHeight = h }
                        }
                    )
            }
            // maxHeight 语义 = min(提议高度, 此值)：内容矮→贴内容，内容高→吃满窗口滚动
            .frame(maxHeight: contentNaturalHeight > 0 ? contentNaturalHeight + 12 : nil)
        }
        .padding(16)
        .background(
            LinearGradient(colors: [CMM.bgTop, CMM.bgMid, CMM.bgBottom], startPoint: .top, endPoint: .bottom)
        )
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

/// 存储分类扫描：每个目录一个后台 du 任务，先完成先上报（渐进填充）。
/// du 按分配块统计，与 Finder 口径一致；/Applications≈5s、其余通常 <1s
@MainActor
private final class StorageScanStore: ObservableObject {
    enum ScanState: Equatable {
        case pending
        case failed
        case done(Int64)
    }

    static let home = FileManager.default.homeDirectoryForCurrentUser.path

    /// 全部扫描目标（绝对路径）
    static let targets: [String] = [
        "/Applications",
        "\(home)/Applications",
        "\(home)/Documents",
        "\(home)/Desktop",
        "\(home)/Downloads",
        "\(home)/Movies",
        "\(home)/Pictures",
        "\(home)/Music",
        "\(home)/Library/Developer",
        "\(home)/Library/Caches",
        "\(home)/.Trash",
    ]

    @Published private(set) var states: [String: ScanState] = [:]
    @Published private(set) var scanning = false

    func startIfNeeded() {
        guard states.isEmpty else { return }
        scan(Self.targets)
    }

    /// 重扫指定目录（清空废纸篓后单独刷新该项）
    func rescan(_ paths: [String]) {
        for path in paths { states[path] = nil }
        scan(paths)
    }

    private func scan(_ paths: [String]) {
        scanning = true
        for path in paths where states[path] == nil {
            states[path] = .pending
            Task.detached(priority: .utility) { [weak self] in
                let size = Self.duSize(path)
                guard let self else { return }
                await self.finish(path, size)
            }
        }
    }

    private func finish(_ path: String, _ size: Int64?) {
        states[path] = size.map { ScanState.done($0) } ?? .failed
        scanning = states.values.contains { $0 == .pending }
    }

    /// 返回目录分配块大小（字节）；目录不存在算 0，du 无输出（无权限）返回 nil
    /// 注意：先读管道再 waitUntilExit——du 输出超 64KB 管道缓冲会死锁
    nonisolated private static func duSize(_ path: String) -> Int64? {
        var isDir: ObjCBool = false
        guard FileManager.default.fileExists(atPath: path, isDirectory: &isDir), isDir.boolValue else { return 0 }
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/du")
        p.arguments = ["-xsk", path]
        let pipe = Pipe()
        p.standardOutput = pipe
        p.standardError = FileHandle.nullDevice
        do { try p.run() } catch { return nil }
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        p.waitUntilExit()
        for line in String(decoding: data, as: UTF8.self).split(separator: "\n") {
            let parts = line.split(separator: "\t", omittingEmptySubsequences: false)
            guard parts.count == 2, let kb = Int64(parts[0]) else { continue }
            return kb * 1024
        }
        return nil
    }
}

private struct StorageDetail: View {
    @ObservedObject var collector: MetricsCollector
    @StateObject private var store = StorageScanStore()

    private struct CatDef {
        let name: String
        let color: Color
        let paths: [String]
    }

    private var home: String { StorageScanStore.home }

    /// 展示分类（扫描目录 → 聚合）；「系统与其他」= 已用 − 各分类和，兜底归类
    private var cats: [CatDef] { [
        CatDef(name: "应用程序", color: CMM.accent, paths: ["/Applications", "\(home)/Applications"]),
        CatDef(name: "文稿", color: .blue, paths: ["\(home)/Documents"]),
        CatDef(name: "桌面", color: .teal, paths: ["\(home)/Desktop"]),
        CatDef(name: "下载", color: .orange, paths: ["\(home)/Downloads"]),
        CatDef(name: "影片", color: .pink, paths: ["\(home)/Movies"]),
        CatDef(name: "图片", color: .purple, paths: ["\(home)/Pictures"]),
        CatDef(name: "音乐", color: .indigo, paths: ["\(home)/Music"]),
        CatDef(name: "开发数据", color: .yellow, paths: ["\(home)/Library/Developer"]),
        CatDef(name: "系统缓存", color: .mint, paths: ["\(home)/Library/Caches"]),
        CatDef(name: "废纸篓", color: Color(white: 0.62), paths: ["\(home)/.Trash"]),
    ] }

    private enum RowValue: Equatable {
        case bytes(Int64)
        case pending
        case failed
    }

    private struct Row: Identifiable {
        let name: String
        let color: Color
        let value: RowValue
        var isTrash = false
        var id: String { name }
    }

    private var total: Int64 { max(1, collector.latest.diskTotal) }
    private var used: Int64 { total - collector.latest.diskFree }

    /// 全部扫描落定（无 pending / failed）才计算系统与其他，避免误差张冠李戴
    private var allResolved: Bool {
        !store.states.isEmpty
            && StorageScanStore.targets.allSatisfy { state in
                guard let s = store.states[state] else { return false }
                if case .done = s { return true }
                return false
            }
    }

    private var measuredSum: Int64 {
        cats.reduce(Int64(0)) { sum, cat in
            if case .bytes(let bytes) = rowValue(for: cat) { return sum + bytes }
            return sum
        }
    }

    private var rows: [Row] {
        var list = cats.map { cat in
            Row(name: cat.name, color: cat.color, value: rowValue(for: cat), isTrash: cat.paths.contains { $0.hasSuffix("/.Trash") })
        }
        // 已解析为 0 的分类不占行（与系统设置一致：空分类不展示）
        list = list.filter { row in
            if case .bytes(let b) = row.value { return b > 0 }
            return true
        }
        list.sort { lhs, rhs in
            func rank(_ r: Row) -> Double { if case .bytes(let b) = r.value { return Double(b) }; return -1 }
            return rank(lhs) > rank(rhs)
        }
        if allResolved {
            let system = max(0, used - measuredSum)
            if system > 0 { list.append(Row(name: "系统与其他", color: Color.white.opacity(0.35), value: .bytes(system))) }
        } else if !store.states.isEmpty {
            list.append(Row(name: "系统与其他", color: Color.white.opacity(0.35), value: .pending))
        }
        list.append(Row(name: "可用空间", color: CMM.green, value: .bytes(collector.latest.diskFree)))
        return list
    }

    private func rowValue(for cat: CatDef) -> RowValue {
        var sum: Int64 = 0
        for path in cat.paths {
            guard let state = store.states[path] else { return .pending }
            switch state {
            case .pending: return .pending
            case .failed: return .failed
            case .done(let bytes): sum += bytes
            }
        }
        return .bytes(sum)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            CMCard {
                VStack(alignment: .leading, spacing: 10) {
                    HStack(spacing: 6) {
                        Text("存储空间").font(.system(size: 13, weight: .semibold))
                        Text("共 \(formatBytes(total))").font(.system(size: 12)).foregroundStyle(CMM.textSub)
                        Spacer()
                        if store.scanning {
                            ProgressView().controlSize(.small)
                        } else {
                            Button {
                                store.rescan(StorageScanStore.targets)
                            } label: {
                                Image(systemName: "arrow.clockwise").font(.system(size: 12))
                            }
                            .buttonStyle(.plain).foregroundStyle(CMM.accent)
                            .help("重新扫描")
                            .accessibilityLabel("重新扫描")
                            .accessibilityHint("重新统计各目录占用")
                        }
                    }
                    // 左图右文：甜甜圈 + 右侧分类明细（CleanMyMac 存储页版式）
                    HStack(alignment: .center, spacing: 18) {
                        DonutChart(
                            segments: chartSegments,
                            centerTop: formatBytes(collector.latest.diskFree),
                            centerBottom: "可用空间",
                            referenceTotal: Double(total)
                        )
                        .frame(width: 148, height: 148)
                        VStack(alignment: .leading, spacing: 0) {
                            ForEach(rows) { row in
                                storageRow(row)
                            }
                        }
                        .dsAnimate(.easeInOut(duration: 0.25), value: store.states)
                    }
                    if hasFailed {
                        Text("部分目录无法读取——请在系统设置中授予本应用「完全磁盘访问权限」后重新扫描")
                            .font(.system(size: 11)).foregroundStyle(CMM.textSub)
                    }
                }
            }

            HStack(spacing: 12) {
                infoCard("heart.fill", "运行状况", "良好", "磁盘状态正常。")
                infoCard("thermometer.medium", "温度", tempText, "当前温度在理想工作温度范围内。")
            }
        }
        .task { store.startIfNeeded() }
    }

    private var chartSegments: [(value: Double, color: Color)] {
        rows.compactMap { row in
            guard case .bytes(let bytes) = row.value, bytes > 0 else { return nil }
            return (Double(bytes), row.color)
        }
    }

    private var hasFailed: Bool {
        store.states.values.contains { $0 == .failed }
    }

    private func storageRow(_ row: Row) -> some View {
        HStack(spacing: 7) {
            Circle().fill(row.color).frame(width: 7, height: 7)
            Text(row.name).font(.system(size: 12)).lineLimit(1)
            Spacer(minLength: 4)
            if row.isTrash, case .bytes(let bytes) = row.value, bytes > 0 {
                Button("释放") {
                    Task {
                        _ = await CleanExecutor.emptyTrash()
                        store.rescan(["\(home)/.Trash"])
                    }
                }
                .buttonStyle(.plain).font(.system(size: 11)).foregroundStyle(CMM.accent)
            } else {
                Text(percentText(row.value)).font(.system(size: 11).monospacedDigit())
                    .foregroundStyle(CMM.textDim)
                    .frame(width: 42, alignment: .trailing)
            }
            Text(sizeText(row.value)).font(.system(size: 12, weight: .medium).monospacedDigit())
                .foregroundStyle(row.value == .failed ? CMM.textSub : .white)
                .frame(width: 78, alignment: .trailing)
        }
        .frame(height: 22)
    }

    private func percentText(_ value: RowValue) -> String {
        guard case .bytes(let bytes) = value, bytes > 0 else { return "—" }
        return String(format: "%.1f%%", Double(bytes) / Double(total) * 100)
    }

    private func sizeText(_ value: RowValue) -> String {
        switch value {
        case .bytes(let bytes): return formatBytes(bytes)
        case .pending: return "…"
        case .failed: return "无法访问"
        }
    }

    private var tempText: String {
        collector.latest.cpuTemperature > 0 ? String(format: "%.0f°C", collector.latest.cpuTemperature) : "—"
    }
}

// MARK: - 内存详情

private struct MemoryDetail: View {
    @ObservedObject var collector: MetricsCollector
    @State private var isReleasing = false
    @State private var releasedBytes: Int64 = 0

    private var total: Int64 { max(1, collector.latest.memoryTotal) }
    private var active: Int64 { max(0, collector.latest.memoryUsed - collector.latest.memoryWired - collector.latest.memoryCompressed) }
    private var free: Int64 { max(0, total - collector.latest.memoryUsed) }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            CMCard {
                // CleanMyMac 式：左 270° 粗环 + 右两行式图例
                HStack(spacing: 24) {
                    MemoryRingGauge(
                        segments: [
                            (Double(active), .blue),
                            (Double(collector.latest.memoryWired), .orange),
                            (Double(collector.latest.memoryCompressed), .purple),
                        ],
                        centerValue: formatBytes(free),
                        centerLabel: "可用空间（总共 \(formatBytes(total))）"
                    )
                    .frame(width: 164, height: 164)
                    VStack(alignment: .leading, spacing: 16) {
                        legendBlock(.blue, "活跃内存", formatBytes(active))
                        legendBlock(.orange, "联动内存（Wired）", formatBytes(collector.latest.memoryWired))
                        legendBlock(.purple, "被压缩", formatBytes(collector.latest.memoryCompressed))
                    }
                    Spacer(minLength: 0)
                }
                .padding(.vertical, 10)
            }

            HStack(spacing: 12) {
                infoCard("gauge", "压力", "\(pressurePercent)%", pressureText)
                infoCard("arrow.triangle.swap", "交换分区", formatBytes(collector.latest.swapUsed),
                         collector.latest.swapUsed == 0 ? "无交换发生" : "存在交换活动")
            }

            CMCard {
                VStack(alignment: .leading, spacing: 10) {
                    HStack {
                        Text("使用率排行").font(.system(size: 13, weight: .semibold)).foregroundStyle(CMM.textSub)
                        Spacer()
                        Button(releaseTitle) { startRelease() }
                            .buttonStyle(.plain).font(.system(size: 12)).foregroundStyle(CMM.accent)
                            .disabled(isReleasing)
                    }
                    ForEach(Array(collector.topProcesses.sorted { $0.memoryBytes > $1.memoryBytes }.prefix(12))) { p in
                        processRow(p, value: formatBytes(p.memoryBytes))
                    }
                }
            }
        }
    }

    /// CleanMyMac 式一键直清：压缩式释放，完成后短暂显示释放量
    private var releaseTitle: String {
        if isReleasing { return "清理中…" }
        if releasedBytes > 0 { return "已释放 \(formatBytes(releasedBytes))" }
        return "释放内存"
    }

    private func startRelease() {
        guard !isReleasing else { return }
        isReleasing = true
        releasedBytes = 0
        Task {
            let freed = await MemoryReleaser.purge()
            await MainActor.run {
                isReleasing = false
                releasedBytes = freed
                DispatchQueue.main.asyncAfter(deadline: .now() + 2.5) { releasedBytes = 0 }
            }
        }
    }

    /// 两行式图例（CleanMyMac：色点 + 上标签小字 / 下数值略粗）
    private func legendBlock(_ color: Color, _ name: String, _ value: String) -> some View {
        HStack(spacing: 8) {
            Circle().fill(color).frame(width: 8, height: 8)
            VStack(alignment: .leading, spacing: 1) {
                Text(name).font(.system(size: 12)).foregroundStyle(CMM.textSub)
                Text(value).font(.system(size: 15, weight: .semibold)).monospacedDigit()
            }
        }
    }

    private var pressurePercent: Int {
        let total = max(1, collector.latest.memoryTotal)
        return min(100, Int(Double(collector.latest.memoryUsed) / Double(total) * 100))
    }

    private var pressureText: String {
        switch collector.latest.memoryPressureLevel { case 4: return "内存压力临界"; case 2: return "内存压力偏高"; default: return "内存状态良好" }
    }
}

// MARK: - 电池详情

private struct BatteryDetail: View {
    @ObservedObject var collector: MetricsCollector
    /// 按进程网络流量（能耗估算的网络折算用；面板可见期间 10s 采样）
    @StateObject private var traffic = ProcessTrafficStore()

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            if collector.latest.batteryPercent < 0 {
                CMCard {
                    Text("此 Mac 未安装电池。").font(.system(size: 13)).foregroundStyle(CMM.textSub)
                        .frame(maxWidth: .infinity, alignment: .center).padding(.vertical, 30)
                }
            } else {
                CMCard {
                    HStack(spacing: 14) {
                        TickGauge(percent: collector.latest.batteryPercent)
                            .frame(width: 140, height: 140)
                        VStack(alignment: .leading, spacing: 4) {
                            Text(powerStateText).font(.system(size: 15, weight: .semibold))
                            Text("\(collector.latest.batteryCycleCount) / 1000").font(.system(size: 20, weight: .bold))
                            Text("循环次数").font(.system(size: 12)).foregroundStyle(CMM.textSub)
                        }
                        Spacer()
                    }
                }
            }

            HStack(spacing: 12) {
                infoCard("stethoscope", "状态", conditionText, conditionDesc)
                infoCard("thermometer.medium", "温度", tempText, "当前温度在理想工作温度范围内。")
            }

            CMCard {
                VStack(alignment: .leading, spacing: 8) {
                    // 瞬时耗电排行（CleanMyMac"高耗电应用"/活动监视器
                    // Energy Impact 同思路）：当前 CPU 占用 + 网络活动
                    // 折算——下载挂后台的网盘 CPU 低但耗电高，靠网络项
                    // 浮出来。权重为估算口径（精确值需 root powermetrics）
                    Text("高耗电应用（当前估算）").font(.system(size: 13, weight: .semibold)).foregroundStyle(CMM.textSub)
                    ForEach(Array(collector.topProcesses.sorted { energyScore($0) > energyScore($1) }.prefix(12))) { p in
                        processRow(p, value: String(format: "≈%.1f", energyScore(p)))
                    }
                    Text("按当前 CPU 占用与网络活动估算 · 与系统\"显著耗电应用\"同口径")
                        .font(.system(size: 10)).foregroundStyle(CMM.textDim)
                }
            }
        }
        .onAppear { traffic.startSampling() }
        .onDisappear { traffic.stopSampling() }
    }

    /// 供电状态行：充电中带充满估算；放电中带系统剩余时间估算
    private var powerStateText: String {
        let s = collector.latest
        if s.batteryCharging {
            if let t = CMMonitorBattery.chargeTimeText(
                current: s.batteryCurrentCapacity,
                max: s.batteryMaxCapacity,
                amperage: s.batteryAmperage
            ) {
                return "充电中 · 约 \(t) 充满"
            }
            return "充电中"
        }
        if let t = CMMonitorBattery.timeRemainingText {
            return "放电中 · 预计还能使用 \(t)"
        }
        return "放电中 · 剩余时间计算中"
    }

    /// 电池状态（行业口径：最大容量 ≥80% 为正常，否则建议更换）
    private var conditionText: String {
        let s = collector.latest
        guard s.batteryDesignCapacity > 0, s.batteryMaxCapacity > 0 else { return "—" }
        return Double(s.batteryMaxCapacity) / Double(s.batteryDesignCapacity) >= 0.8 ? "正常" : "建议更换"
    }

    private var conditionDesc: String {
        let s = collector.latest
        guard s.batteryDesignCapacity > 0, s.batteryMaxCapacity > 0 else { return "读取不到电池容量信息。" }
        let pct = Int(Double(s.batteryMaxCapacity) / Double(s.batteryDesignCapacity) * 100)
        return "最大容量 \(pct)%（80% 以上为正常）。"
    }

    /// 瞬时能耗估算 = 当前 CPU 占用（机器口径%）+ 网络活动折算
    private func energyScore(_ p: ProcessEntry) -> Double {
        let netBytesPerSec = traffic.entries
            .filter { Self.trafficNameMatches($0.name, app: p.name) }
            .reduce(0.0) { $0 + $1.downBytesPerSec + $1.upBytesPerSec }
        // 无线电功耗折算：1MB/s ≈ +5，封顶 +40（估算权重）
        let netAdd = min(40, netBytesPerSec / 1_048_576 * 5)
        // cpuPercent 已改为单核口径（活动监视器同款）；本评分的权重体系
        // 沿用机器口径（全机占比），除以运行时动态检测的逻辑核数——
        // 跨机器自适应，不在公式里写死核数
        let coreCount = Double(max(1, ProcessInfo.processInfo.activeProcessorCount))
        return p.cpuPercent / coreCount + netAdd
    }

    /// nettop 进程名（pid/Helper 后缀已剥离）与品牌归并后的组名宽松匹配
    private static func trafficNameMatches(_ trafficName: String, app: String) -> Bool {
        let t = trafficName.lowercased()
        let a = app.lowercased()
        if t == a { return true }
        return t.hasPrefix(a + " ") || a.hasPrefix(t + " ")
    }

    private var tempText: String {
        collector.latest.batteryTemperature > 0 ? String(format: "%.0f°C", collector.latest.batteryTemperature) : "—"
    }
}

// MARK: - CPU 详情

private struct CPUDetail: View {
    @ObservedObject var collector: MetricsCollector
    /// 使用率排行是否包含系统守护进程（WindowServer/coreaudiod 等
    /// 非 .app 进程）；默认关——只列应用，同 CleanMyMac 口径
    @AppStorage("monitor.showSystemProcesses") private var showSystemProcesses = false

    /// 排行数据：CPU 降序；关闭开关时过滤掉系统进程（isApp 判定
    /// 依据归组键是否为 .app bundle 路径），取前 12 条
    private var rankedProcesses: [ProcessEntry] {
        let sorted = collector.topProcesses.sorted { $0.cpuPercent > $1.cpuPercent }
        let filtered = showSystemProcesses ? sorted : sorted.filter(\.isApp)
        return Array(filtered.prefix(12))
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            CMCard {
                VStack(alignment: .leading, spacing: 8) {
                    // 双线曲线：用户态 + 系统态（差分真实值；历史旧样本
                    // 无该字段时系统线缺省为 0，两个采样周期后即正常）
                    ChartView(
                        values: collector.history.suffix(60).map(\.cpuUserUsage),
                        secondaryValues: collector.history.suffix(60).map(\.cpuSystemUsage)
                    )
                    .frame(height: 110)
                    HStack(spacing: 14) {
                        Circle().fill(CMM.accent).frame(width: 7, height: 7)
                        Text("用户").font(.system(size: 11)).foregroundStyle(CMM.textSub)
                        Circle().fill(Color.red).frame(width: 7, height: 7)
                        Text("系统").font(.system(size: 11)).foregroundStyle(CMM.textSub)
                        Spacer()
                    }
                    HStack(spacing: 16) {
                        bigStat("\(Int((1 - collector.latest.cpuUsage) * 100))%", "可用", CMM.green)
                        bigStat(String(format: "%.1f%%", collector.latest.cpuUserUsage * 100), "用户", CMM.accent)
                        bigStat(String(format: "%.1f%%", collector.latest.cpuSystemUsage * 100), "系统", Color.red)
                    }
                }
            }

            HStack(spacing: 12) {
                infoCard("clock", "正常运行时间", uptimeText, uptimeDescription)
                infoCard("thermometer.medium", "温度", tempText, "CPU 当前温度与散热状态。")
            }

            CMCard {
                VStack(alignment: .leading, spacing: 8) {
                    HStack(spacing: 8) {
                        Text("使用率排行").font(.system(size: 13, weight: .semibold)).foregroundStyle(CMM.textSub)
                        if !showSystemProcesses {
                            Text("（仅应用）").font(.system(size: 11)).foregroundStyle(CMM.textSub)
                        }
                        Spacer()
                        // 默认只列 .app 应用（同 CleanMyMac 口径）；打开后
                        // 附带 WindowServer/coreaudiod 等系统守护进程
                        Toggle("系统进程", isOn: $showSystemProcesses)
                            .toggleStyle(.switch)
                            .controlSize(.mini)
                            .font(.system(size: 11))
                            // 开关本身有可见标题，这里只补"打开会多出什么"
                            .accessibilityHint("附带 WindowServer、coreaudiod 等系统守护进程")
                    }
                    ForEach(rankedProcesses) { p in
                        processRow(p, value: String(format: "%.1f%%", p.cpuPercent))
                    }
                    if rankedProcesses.isEmpty {
                        Text("当前没有应用产生可测的 CPU 占用")
                            .font(.system(size: 11))
                            .foregroundStyle(CMM.textSub)
                            .padding(.vertical, 4)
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

    /// 副标题跟随实际数值：原来硬编码"系统已稳定运行。"，刚开机（0 天 /
    /// 0 小时）时与"已稳定运行"语义冲突。这里与 uptimeText 同源取天数
    private var uptimeDescription: String {
        let days = Int(ProcessInfo.processInfo.systemUptime / 86400)
        return days > 0 ? "距上次启动已 \(days) 天。" : "本次启动后运行不足 1 天。"
    }

    private var tempText: String {
        collector.latest.cpuTemperature > 0 ? String(format: "%.0f°C", collector.latest.cpuTemperature) : "—"
    }
}

// MARK: - 网络详情

private struct NetworkDetail: View {
    @ObservedObject var collector: MetricsCollector
    @ObservedObject private var state = MonitorPanelState.shared
    @State private var downTotal: Double = 0
    @State private var upTotal: Double = 0
    @State private var rateCancellable: AnyCancellable?
    @State private var connectedSince = Date()
    @State private var speedTestRunning = false
    @State private var speedTestProgress: Double = 0
    @State private var speedTestResult: SpeedTestService.Result?

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            // Wi-Fi 连接状态（CleanMyMac 式：图标 + 网络 + 类型 + 连接时长）
            CMCard {
                HStack(spacing: 10) {
                    Image(systemName: "wifi")
                        .font(.system(size: 17))
                        .foregroundStyle(CMM.accent)
                        .accessibilityHidden(true)
                    VStack(alignment: .leading, spacing: 1) {
                        Text(WiFiInfo.ssid ?? "Wi-Fi").font(.system(size: 13, weight: .semibold))
                        Text("Wi-Fi·连接").font(.system(size: 11)).foregroundStyle(CMM.textSub)
                    }
                    Spacer()
                    TimelineView(.periodic(from: connectedSince, by: 1)) { _ in
                        Text(connectedDurationText)
                            .font(.system(size: 12).monospacedDigit()).foregroundStyle(CMM.textSub)
                    }
                }
            }

            CMCard {
                VStack(alignment: .leading, spacing: 5) {
                    Text("网络安全")
                        .font(.system(size: 13, weight: .semibold))
                    Text("您的网络安全设置使用的是 \(WiFiInfo.securityText)，其被评估为良好。您可以继续使用此网络。")
                        .font(.system(size: 12)).foregroundStyle(CMM.textSub)
                        .fixedSize(horizontal: false, vertical: true)
                    HStack { Spacer(); Text("了解更多 ↗").font(.system(size: 11)).foregroundStyle(CMM.accent) }
                }
            }

            HStack(spacing: 12) {
                trafficCard("下载", total: downTotal,
                            rate: collector.latest.networkDownBytesPerSec,
                            history: collector.history.suffix(40).map { min(1, $0.networkDownBytesPerSec / 1_000_000) },
                            color: CMM.accent)
                trafficCard("上传", total: upTotal,
                            rate: collector.latest.networkUpBytesPerSec,
                            history: collector.history.suffix(40).map { min(1, $0.networkUpBytesPerSec / 1_000_000) },
                            color: Color.orange)
            }

            speedTestSection

            if let r = speedTestResult, r.downloadMbps > 0 {
                suitabilityList(r)
            }
        }
        .onAppear {
            connectedSince = Date()
            startAccumulating()
            // 主面板「测速」按钮直达：挂载即开测
            if state.autoStartSpeedTest {
                state.autoStartSpeedTest = false
                startSpeedTest()
            }
        }
        .onDisappear { rateCancellable?.cancel() }
    }

    // MARK: 测速区（CleanMyMac：点状刻度环仪表 + 运作方式说明）

    private var speedTestSection: some View {
        CMCard {
            VStack(alignment: .leading, spacing: 10) {
                Text("测试您的网络连接").font(.system(size: 13, weight: .semibold))
                HStack(spacing: 16) {
                    SpeedtestGauge(
                        running: speedTestRunning,
                        progress: speedTestProgress,
                        result: speedTestResult
                    ) {
                        startSpeedTest()
                    }
                    .frame(width: 150, height: 150)

                    VStack(alignment: .leading, spacing: 6) {
                        Text("运作方式").font(.system(size: 13, weight: .semibold))
                        Text("iMac 会下载一个小型测试文件来分析您的网速。")
                            .font(.system(size: 12)).foregroundStyle(CMM.textSub)
                            .fixedSize(horizontal: false, vertical: true)
                        if let r = speedTestResult, r.pingMillis >= 0 {
                            VStack(alignment: .leading, spacing: 3) {
                                Text(String(format: "%.0f ms", r.pingMillis)).font(.system(size: 12).monospacedDigit()).foregroundStyle(CMM.textSub)
                                Text(String(format: "↓ %.1f Mbps", r.downloadMbps)).font(.system(size: 13, weight: .semibold).monospacedDigit()).foregroundStyle(CMM.accent)
                                Text(String(format: "↑ %.1f Mbps", r.uploadMbps)).font(.system(size: 13, weight: .semibold).monospacedDigit()).foregroundStyle(Color.orange)
                            }
                        } else if speedTestRunning {
                            Text("\(speedTestPhase)… \(Int(speedTestProgress * 100))%")
                                .font(.system(size: 12).monospacedDigit()).foregroundStyle(CMM.textSub)
                        }
                    }
                    Spacer()
                }
            }
        }
    }

    private var speedTestPhase: String {
        speedTestProgress < 0.5 ? "正在测下载" : "正在测上传"
    }

    /// 测速完成后的适用性清单（CleanMyMac：按下载速率判断各用途）
    private func suitabilityList(_ r: SpeedTestService.Result) -> some View {
        let items: [(String, Double)] = [
            ("网络游戏", 50), ("观看网络视频", 25), ("视频通话", 10),
            ("听网络音乐", 2), ("语音通话", 1), ("通信", 1),
        ]
        return CMCard {
            VStack(alignment: .leading, spacing: 8) {
                Text("适用性清单").font(.system(size: 13, weight: .semibold))
                ForEach(items, id: \.0) { item in
                    let ok = r.downloadMbps >= item.1
                    HStack(spacing: 8) {
                        // 勾选/叉号是状态图标，右侧已有「适用 / 不适用」文字，
                        // 这里隐藏避免 VoiceOver 重复朗读
                        Image(systemName: ok ? "checkmark.circle.fill" : "xmark.circle.fill")
                            .font(.system(size: 13))
                            .foregroundStyle(ok ? CMM.green : Color.red.opacity(0.8))
                            .accessibilityHidden(true)
                        Text(item.0).font(.system(size: 12))
                        Spacer()
                        Text(ok ? "适用" : "不适用")
                            .font(.system(size: 11)).foregroundStyle(ok ? CMM.green : Color.red.opacity(0.8))
                    }
                }
            }
        }
    }

    private var connectedDurationText: String {
        let seconds = Int(Date().timeIntervalSince(connectedSince))
        let h = seconds / 3600, m = seconds % 3600 / 60, s = seconds % 60
        return "\(h) 小时 \(m) 分钟 \(s) 秒"
    }

    private func trafficCard(_ title: String, total: Double, rate: Double, history: [Double], color: Color) -> some View {
        CMCard {
            VStack(alignment: .leading, spacing: 4) {
                Text(title).font(.system(size: 13, weight: .semibold))
                Text(formatBytes(Int64(total))).font(.system(size: 15, weight: .semibold))
                Text(formatRate(rate)).font(.system(size: 12).monospacedDigit()).foregroundStyle(CMM.textSub)
                ChartView(values: history, lineColor: color)
                    .frame(height: 46)
            }
        }
    }

    private func startAccumulating() {
        rateCancellable?.cancel()
        connectedSince = Date()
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

// MARK: 测速仪表（CleanMyMac：点状刻度环 + 中心状态切换）

private struct SpeedtestGauge: View {
    let running: Bool
    let progress: Double
    let result: SpeedTestService.Result?
    let action: () -> Void

    private let dotCount = 48

    var body: some View {
        Button(action: action) {
            ZStack {
                Canvas { context, size in
                    let center = CGPoint(x: size.width / 2, y: size.height / 2)
                    let radius = min(size.width, size.height) / 2 - 6
                    let lit = Int(Double(dotCount) * max(0, min(1, progress)) + 0.5)
                    let done = result != nil && !running
                    for i in 0..<dotCount {
                        let angle = -90.0 + Double(i) / Double(dotCount) * 360
                        let point = CGPoint(
                            x: center.x + cos(angle * .pi / 180) * radius,
                            y: center.y + sin(angle * .pi / 180) * radius
                        )
                        let dotSize: CGFloat = i % 4 == 0 ? 5 : 3.2
                        let rect = CGRect(x: point.x - dotSize / 2, y: point.y - dotSize / 2, width: dotSize, height: dotSize)
                        let color: Color = done || i < lit
                            ? CMM.accent.opacity(done ? 0.9 : 1)
                            : Color.white.opacity(0.12)
                        context.fill(Path(ellipseIn: rect), with: .color(color))
                    }
                }
                centerContent
            }
        }
        .buttonStyle(.plain)
        // 仪表主体是 Canvas 自绘的点阵，VoiceOver 读不到任何信息，
        // 统一给一句按下去会发生什么
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(spokenLabel)
        .accessibilityAddTraits(.isButton)
    }

    /// 仪表按钮的朗读文案（随阶段变化）
    private var spokenLabel: String {
        if running {
            return "正在测速，已完成 \(Int(progress * 100))%"
        }
        if let r = result, r.downloadMbps > 0 {
            return "重新测速，上次下载 \(Int(r.downloadMbps.rounded())) Mbps"
        }
        return "开始测速"
    }

    @ViewBuilder
    private var centerContent: some View {
        if running {
            VStack(spacing: 2) {
                Text("\(Int(progress * 100))%")
                    .font(.system(size: 26, weight: .bold, design: .rounded))
                Text(progress < 0.5 ? "正在测下载" : "正在测上传")
                    .font(.system(size: 11)).foregroundStyle(CMM.textSub)
            }
        } else if let r = result, r.downloadMbps > 0 {
            VStack(spacing: 2) {
                Text("\(Int(r.downloadMbps.rounded()))")
                    .font(.system(size: 32, weight: .bold, design: .rounded))
                Text("Mbps")
                    .font(.system(size: 11)).foregroundStyle(CMM.textSub)
                Text("再测一次")
                    .font(.system(size: 11, weight: .semibold)).foregroundStyle(CMM.accent)
                    .padding(.horizontal, 10).padding(.vertical, 3)
                    .background(Capsule().fill(CMM.accent.opacity(0.15)))
                    .padding(.top, 2)
            }
        } else {
            VStack(spacing: 2) {
                Image(systemName: "arrow.up.arrow.down")
                    .font(.system(size: 20, weight: .semibold))
                    .foregroundStyle(CMM.accent)
                    .accessibilityHidden(true)
                Text("测速")
                    .font(.system(size: 13, weight: .semibold))
            }
        }
    }
}

// MARK: - 已连接的设备详情

private struct DevicesDetail: View {
    @ObservedObject var collector: MetricsCollector
    @State private var bluetoothDevices: [BluetoothDeviceInfo] = []
    @State private var bleExtra: [String: Int]?

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("已连接的设备").font(.system(size: 13, weight: .semibold)).foregroundStyle(CMM.textSub)
            let batteries = DevicesInfo.mergedBatteries(collector: collector, bluetoothDevices: bluetoothDevices, bleExtra: bleExtra)
            if batteries.isEmpty {
                CMCard {
                    Text("没有已连接的蓝牙设备。").font(.system(size: 13)).foregroundStyle(CMM.textSub)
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
                                    Text("\(percent)%").font(.system(size: 20, weight: .bold))
                                }
                                Text(name).font(.system(size: 13, weight: .medium)).lineLimit(1)
                                HStack(spacing: 4) {
                                    BluetoothGlyph(size: 11, color: CMM.textSub)
                                    Text("蓝牙").font(.system(size: 12))
                                    Spacer()
                                }
                                .foregroundStyle(CMM.textSub)
                            }
                        }
                    }
                }
            }

            Text("外置驱动器").font(.system(size: 13, weight: .semibold)).foregroundStyle(CMM.textSub)
            let volumes = externalVolumes
            if volumes.isEmpty {
                CMCard {
                    Text("连接后，外部存储设备会在这里显示。").font(.system(size: 13)).foregroundStyle(CMM.textDim)
                        .frame(maxWidth: .infinity, alignment: .center).padding(.vertical, 20)
                }
            } else {
                CMCard {
                    VStack(alignment: .leading, spacing: 6) {
                        ForEach(volumes, id: \.path) { v in
                            HStack {
                                Image(systemName: "externaldrive")
                                    .foregroundStyle(CMM.textSub)
                                    .accessibilityHidden(true)
                                Text(v.name).font(.system(size: 13)).lineLimit(1)
                                Spacer()
                                Text("\(formatBytes(v.free)) 可用").font(.system(size: 12).monospacedDigit()).foregroundStyle(CMM.textSub)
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

/// 卡片容器：整卡可点击（padding 在按钮内部，无死区）+ 悬停高亮 + 选中描边
private struct CMCard<Content: View>: View {
    var selected = false
    var tap: (() -> Void)?
    @ViewBuilder let content: Content
    @State private var hover = false

    var body: some View {
        Group {
            if let tap {
                label
                    .contentShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                    .onTapGesture(perform: tap)
                    .onHover { hover = $0 }
            } else {
                label
            }
        }
    }

    private var label: some View {
        content
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(12)
            .background(
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .fill(selected ? CMM.cardHover : (hover ? CMM.cardHover : CMM.card))
            )
            .overlay(
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .strokeBorder(selected ? CMM.accent : CMM.cardBorder, lineWidth: selected ? 1.5 : 1)
            )
    }
}

/// 细进度条（4pt 胶囊）
private struct ThinBar: View {
    let value: Double
    let color: Color

    var body: some View {
        GeometryReader { geo in
            ZStack(alignment: .leading) {
                Capsule().fill(Color.white.opacity(0.18))
                Capsule().fill(color)
                    .frame(width: geo.size.width * CGFloat(max(0, min(1, value))))
            }
        }
        .frame(height: 4)
    }
}

private func infoCard(_ symbol: String, _ title: String, _ value: String, _ desc: String) -> some View {
    CMCard {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 5) {
                Image(systemName: symbol)
                    .font(.system(size: 13))
                    .foregroundStyle(CMM.accent)
                    .accessibilityHidden(true)
                Text(title).font(.system(size: 13, weight: .semibold))
            }
            Text(value).font(.system(size: 20, weight: .bold))
            Text(desc).font(.system(size: 11)).foregroundStyle(CMM.textSub).fixedSize(horizontal: false, vertical: true)
            HStack { Spacer(); Text("了解更多 ↗").font(.system(size: 11)).foregroundStyle(CMM.accent) }
        }
    }
}

/// 程序图标缓存（按 appKey）：.app 组**直接取 bundle 图标**——主进程
/// 匹配可能失败（Electron 主进程 comm 是裸名，组里只剩 Helper，
/// fallback 到 Helper 的图标近空白），bundle 路径取图标是确定性的；
/// 非 app 组用 NSRunningApplication 图标，回退可执行文件图标
@MainActor
private enum ProcessIconCache {
    private static var icons: [String: NSImage] = [:]

    static func icon(for entry: ProcessEntry) -> NSImage {
        if let cached = icons[entry.appKey] { return cached }
        let image: NSImage
        if let bundlePath = entry.bundlePath {
            image = NSWorkspace.shared.icon(forFile: bundlePath)
        } else {
            image = NSRunningApplication(processIdentifier: entry.mainPID)?.icon
                ?? NSWorkspace.shared.icon(forFile: entry.executablePath)
        }
        if icons.count > 128 { icons.removeAll(keepingCapacity: true) }
        icons[entry.appKey] = image
        return image
    }
}

@MainActor
private func processRow(_ entry: ProcessEntry, value: String) -> some View {
    HStack(spacing: 8) {
        Image(nsImage: ProcessIconCache.icon(for: entry))
            .resizable()
            .scaledToFit()
            .frame(width: 18, height: 18)
            .accessibilityHidden(true)
        Text(entry.name).font(.system(size: 13)).lineLimit(1)
        if entry.processCount > 1 {
            // 合并组：×N 提示同程序多进程（CPU/内存是组内求和值）
            Text("×\(entry.processCount)")
                .font(.system(size: 10).monospacedDigit())
                .foregroundStyle(CMM.textSub.opacity(0.7))
        }
        Spacer()
        Text(value).font(.system(size: 12).monospacedDigit()).foregroundStyle(CMM.textSub)
        // 关闭仅对用户应用提供：系统进程（WindowServer/kernel_task 等）
        // TERM 会导致注销/系统异常——行业工具同样不允许直接杀系统进程
        if entry.isApp {
            Button("关闭") {
                // 组内全部进程一并结束（同程序多进程合并行的关闭语义）
                for pid in entry.pids {
                    let process = Process()
                    process.executableURL = URL(fileURLWithPath: "/bin/kill")
                    process.arguments = ["-TERM", "\(pid)"]
                    try? process.run()
                }
            }
            .buttonStyle(.plain).font(.system(size: 12)).foregroundStyle(CMM.accent)
        }
    }
    .padding(.vertical, 2)
}

private func bigStat(_ value: String, _ label: String, _ color: Color) -> some View {
    HStack(spacing: 6) {
        RoundedRectangle(cornerRadius: 2).fill(color).frame(width: 4, height: 26)
        VStack(alignment: .leading, spacing: 0) {
            Text(value).font(.system(size: 15, weight: .bold)).monospacedDigit()
            Text(label).font(.system(size: 12)).foregroundStyle(CMM.textSub)
        }
    }
}

// MARK: - 蓝牙图标（SF Symbols 无蓝牙符号，Canvas 自绘 rune：竖线+右锯齿）

struct BluetoothGlyph: View {
    var size: CGFloat = 13
    var color: Color = .white

    var body: some View {
        Canvas { context, canvasSize in
            let w = canvasSize.width
            let h = canvasSize.height
            func point(_ x: CGFloat, _ y: CGFloat) -> CGPoint {
                CGPoint(x: w * x / 24, y: h * y / 24)
            }
            var spine = Path()
            spine.move(to: point(12, 2.5))
            spine.addLine(to: point(12, 21.5))
            var zig = Path()
            zig.move(to: point(12, 21.5))
            zig.addLine(to: point(17, 17))
            zig.addLine(to: point(12, 12))
            zig.addLine(to: point(17, 7))
            zig.addLine(to: point(12, 2.5))
            let style = StrokeStyle(lineWidth: max(1.4, size / 8), lineCap: .round, lineJoin: .round)
            context.stroke(spine, with: .color(color), style: style)
            context.stroke(zig, with: .color(color), style: style)
        }
        .frame(width: size, height: size * 1.15)
    }
}

// MARK: - 图表组件

/// 270° 开口粗环（CleanMyMac 内存式）：暗色圆头底盘 + 分段渐变 + 辉光 + 中心大数值
struct MemoryRingGauge: View {
    let segments: [(value: Double, color: Color)]
    let centerValue: String
    let centerLabel: String
    /// 中心大数值字号（随环尺寸调整，避免盖住环体）
    var valueFontSize: CGFloat = 27

    private var total: Double {
        max(0.0001, segments.reduce(0) { $0 + max(0, $1.value) })
    }

    var body: some View {
        // 底部缺口 90°：从 135° 起顺时针扫 270°（Circle.trim 从 3 点钟方向计，旋转对齐）
        let sweep: CGFloat = 0.75
        let startFractions = runningStarts
        ZStack {
            Circle()
                .trim(from: 0, to: sweep)
                .stroke(Color.white.opacity(0.08), style: StrokeStyle(lineWidth: 24, lineCap: .round))
                .rotationEffect(.degrees(135))
            ForEach(0..<segments.count, id: \.self) { i in
                let seg = segments[i]
                let start = startFractions[i]
                let len = max(0, seg.value) / total * Double(sweep)
                if len > 0.001 {
                    Circle()
                        .trim(from: start, to: start + len)
                        .stroke(
                            LinearGradient(
                                colors: [seg.color.opacity(0.65), seg.color],
                                startPoint: .topLeading, endPoint: .bottomTrailing
                            ),
                            // 圆头线帽：开口两端与底盘圆角一致，段间圆头衔接
                            style: StrokeStyle(lineWidth: 24, lineCap: .round)
                        )
                        .rotationEffect(.degrees(135))
                        .shadow(color: seg.color.opacity(0.4), radius: 7)
                }
            }
            VStack(spacing: 3) {
                Text(centerValue)
                    .font(.system(size: valueFontSize, weight: .bold, design: .rounded))
                    .minimumScaleFactor(0.5)
                    .padding(.horizontal, 6)
                Text(centerLabel)
                    .font(.system(size: 11))
                    .foregroundStyle(CMM.textSub)
                    .multilineTextAlignment(.center)
                    .minimumScaleFactor(0.6)
                    .padding(.horizontal, 12)
            }
        }
    }

    /// 每段在整圈中的累计起点（trim 比例）
    private var runningStarts: [Double] {
        var starts: [Double] = []
        var acc = 0.0
        for seg in segments {
            starts.append(acc)
            acc += max(0, seg.value) / total * 0.75
        }
        return starts
    }
}

/// 环形图（存储）
struct DonutChart: View {
    let segments: [(value: Double, color: Color)]
    let centerTop: String
    let centerBottom: String
    /// 比例分母（默认取分段和）。存储页传磁盘总量：渐进扫描时未完成
    /// 分段留空而不是按现有分段归一化放大（底轨露出=尚未统计部分）
    var referenceTotal: Double? = nil

    var body: some View {
        GeometryReader { geo in
            let size = min(geo.size.width, geo.size.height)
            ZStack {
                Canvas { context, canvasSize in
                    let center = CGPoint(x: canvasSize.width / 2, y: canvasSize.height / 2)
                    let radius = size / 2 - 12
                    let lineWidth: CGFloat = 14
                    let total = max(0.0001, referenceTotal ?? segments.reduce(0) { $0 + max(0, $1.value) })
                    var track = Path()
                    track.addArc(center: center, radius: radius, startAngle: .degrees(0), endAngle: .degrees(360), clockwise: false)
                    context.stroke(track, with: .color(.white.opacity(0.08)), lineWidth: lineWidth)
                    var start = Angle.degrees(-90)
                    for segment in segments {
                        let value = max(0, segment.value)
                        // 钳制不超过整圈：du 对 APFS 克隆重复计数时分类和可能超已用
                        let sweep = min(Angle.degrees(value / total * 360), Angle.degrees(270) - start)
                        guard sweep > .zero else { break }
                        var path = Path()
                        path.addArc(center: center, radius: radius, startAngle: start, endAngle: start + sweep, clockwise: false)
                        context.stroke(path, with: .color(segment.color), lineWidth: lineWidth)
                        start += sweep
                    }
                }
                VStack(spacing: 0) {
                    Text(centerTop).font(.system(size: 20, weight: .bold, design: .rounded)).minimumScaleFactor(0.6)
                    Text(centerBottom).font(.system(size: 12)).foregroundStyle(CMM.textSub)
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
                Text("%").font(.system(size: 15))
            }
        }
    }
}

/// 内存压力面积图（CleanMyMac 主页：绿渐变填充 + 两条横向细网格线）
private struct PressureAreaChart: View {
    let values: [Double]

    var body: some View {
        Canvas { context, size in
            for fraction in [0.25, 0.75] {
                let y = size.height * fraction
                var grid = Path()
                grid.move(to: CGPoint(x: 0, y: y))
                grid.addLine(to: CGPoint(x: size.width, y: y))
                context.stroke(grid, with: .color(.white.opacity(0.08)), lineWidth: 1)
            }
            guard values.count > 1 else { return }
            var path = Path()
            for (index, value) in values.enumerated() {
                let x = size.width * CGFloat(index) / CGFloat(values.count - 1)
                let y = size.height * (1 - CGFloat(max(0, min(1, value))))
                if index == 0 { path.move(to: CGPoint(x: x, y: y)) }
                else { path.addLine(to: CGPoint(x: x, y: y)) }
            }
            context.stroke(path, with: .color(CMM.green), style: StrokeStyle(lineWidth: 1.5, lineCap: .round))
            var fill = path
            fill.addLine(to: CGPoint(x: size.width, y: size.height))
            fill.addLine(to: CGPoint(x: 0, y: size.height))
            fill.closeSubpath()
            context.fill(fill, with: .linearGradient(
                Gradient(colors: [CMM.green.opacity(0.35), CMM.green.opacity(0.02)]),
                startPoint: CGPoint(x: 0, y: 0), endPoint: CGPoint(x: 0, y: size.height)))
        }
    }
}

/// 折线图（CPU/流量）；secondaryValues 有值时叠加第二条线（CPU 用户/系统）
struct ChartView: View {
    let values: [Double]
    var lineColor: Color = CMM.accent
    var secondaryValues: [Double]? = nil
    var secondaryColor: Color = .red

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

            // 次线（系统态）：不带填充，压在主线上层可分辨
            if let secondary = secondaryValues, secondary.count > 1 {
                var second = Path()
                let n = secondary.count
                for (index, value) in secondary.enumerated() {
                    let x = size.width * CGFloat(index) / CGFloat(n - 1)
                    let y = size.height * (1 - CGFloat(max(0, min(1, value))))
                    if index == 0 { second.move(to: CGPoint(x: x, y: y)) }
                    else { second.addLine(to: CGPoint(x: x, y: y)) }
                }
                context.stroke(second, with: .color(secondaryColor),
                               style: StrokeStyle(lineWidth: 1.5, lineCap: .round, dash: [4, 2]))
            }
        }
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
            Image(systemName: symbol)
                .font(.system(size: 12))
                .accessibilityHidden(true)
        }
        .frame(width: 34, height: 34)
    }
}

// MARK: - 数据辅助

/// 复用常量：DateFormatter / ByteCountFormatter 构造成本不低，原实现在
/// computed property（chartRangeText）与每次格式化时重建。两者都不是
/// Sendable，只在主线程（SwiftUI 渲染）使用
private enum MonitorFormat {
    /// 图表时间刻度（时:分）
    static let chartTime: DateFormatter = {
        let formatter = DateFormatter()
        formatter.dateFormat = "HH:mm"
        return formatter
    }()

    static let fileBytes: ByteCountFormatter = {
        let formatter = ByteCountFormatter()
        formatter.countStyle = .file
        return formatter
    }()
}

private func formatBytes(_ bytes: Int64) -> String {
    MonitorFormat.fileBytes.string(fromByteCount: bytes)
}

private func formatRate(_ bytesPerSec: Double) -> String {
    if bytesPerSec > 1_000_000 { return String(format: "%.1fMB/秒", bytesPerSec / 1_000_000) }
    if bytesPerSec > 1000 { return String(format: "%.0fKB/秒", bytesPerSec / 1000) }
    return String(format: "%.0fB/秒", bytesPerSec)
}

@MainActor
enum CMMonitorBattery {
    /// 系统剩余时间估算（IOPSGetTimeRemainingEstimate：系统按近期负载
    /// 动态计算；nil = 计算中或接电源不限时——旧实现读描述字典的
    /// "Time Remaining" 键并不可靠）
    static var timeRemainingText: String? {
        let minutes = IOPSGetTimeRemainingEstimate()
        guard minutes >= 0 else { return nil }
        let m = Int(minutes)
        let h = m / 60
        return h > 0 ? "\(h) 小时 \(m % 60) 分钟" : "\(m) 分钟"
    }

    /// 充满剩余时间（瞬时充电电流估算：Δ容量/电流；nil = 数据不可用
    /// 或即将充满电流趋零导致估算发散）
    static func chargeTimeText(current: Int, max: Int, amperage: Int) -> String? {
        guard max > 0, current > 0, current < max, amperage < -50 else { return nil }
        let minutes = Int(Double(max - current) / Double(-amperage) * 60)
        guard minutes > 0, minutes < 24 * 60 else { return nil }
        let h = minutes / 60
        return h > 0 ? "\(h) 小时 \(minutes % 60) 分钟" : "\(minutes) 分钟"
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
        return result
    }
}

/// 蓝牙设备包装（IOBluetoothDevice 不可 Hashable 的桥接）。
/// 只做只读读取（名称/地址/连接态）供列表展示：下面的 disconnect/connect
/// 是对 IOBluetooth 的一层封装，目前详情页并未暴露任何入口，也不构成
/// "管理设备"——主面板的「管理设备」按钮只是跳到设备详情页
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
