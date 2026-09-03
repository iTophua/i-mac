import AppKit
import IOBluetooth
import SwiftUI

/// 监控面板：CleanMyMac Menu 式 2 列卡片网格 + 子面板推入导航。
struct MonitorPanelView: View {
    @ObservedObject var collector: MetricsCollector

    enum Subpanel: String, Identifiable {
        case cpu = "CPU"
        case memory = "内存"
        case network = "网络"
        case battery = "电池"
        case storage = "存储"
        case bluetooth = "蓝牙"

        var id: String { rawValue }
    }

    @State private var subpanel: Subpanel?
    @State private var cpuExpanded = false
    @State private var memoryAppsSheet = false
    @State private var speedTestRunning = false
    @State private var speedTestProgress: Double = 0
    @State private var speedTestResult: SpeedTestService.Result?
    @State private var speedTestHistory: [SpeedTestService.Result] = []
    @State private var showEmptyTrashConfirm = false
    @State private var publicIP: String?
    /// 蓝牙设备（异步加载——IOBluetooth 首次访问触发系统权限弹窗，不能放视图 body）
    @State private var bluetoothDevices: [BluetoothDeviceInfo] = []
    /// 废纸篓大小（异步加载，避免主线程 IO）
    @State private var trashSize: Int64 = 0
    /// 按进程流量（网络子面板可见时采样）
    @StateObject private var traffic = ProcessTrafficStore()
    /// plist 来源的蓝牙电量（合并展示）
    @State private var bleExtra: [String: Int]?

    var body: some View {
        Group {
            if let subpanel {
                subpanelView(subpanel)
            } else {
                rootGrid
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        // CleanMyMac 式卡片：大圆角 + 细描边 + 材质底
        .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 16, style: .continuous)
                .strokeBorder(.quaternary, lineWidth: 1)
        )
        .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
        .onAppear {
            speedTestHistory = SpeedTestStore.shared.recent()
        }
        .task {
            // 后台加载重 IO（蓝牙权限弹窗在首次访问时出现）
            let devices: [BluetoothDeviceInfo] = await Task.detached(priority: .utility) {
                (IOBluetoothDevice.pairedDevices() as? [IOBluetoothDevice] ?? [])
                    .map { BluetoothDeviceInfo(device: $0) }
            }.value
            bluetoothDevices = devices
            trashSize = await Task.detached(priority: .utility) {
                CleanExecutor.trashSize()
            }.value
            // AirPods/蓝牙 plist 电量（全盘访问，无权限静默跳过）
            let prefs = await Task.detached(priority: .utility) {
                BluetoothPrefsBatteryReader.batteries()
            }.value
            if !prefs.isEmpty {
                var merged = collector.latest.bluetoothBatteries
                for (name, percent) in prefs where merged[name] == nil {
                    merged[name] = percent
                }
                bleExtra = merged
            }
        }
    }

    // MARK: - 根卡片网格

    private var rootGrid: some View {
        VStack(spacing: 12) {
            HStack(spacing: 8) {
                Circle()
                    .fill(.green.gradient)
                    .frame(width: 8, height: 8)
                Text(hostName)
                    .font(.subheadline.bold())
                Spacer()
                Text("运行 \(uptimeText)")
                    .font(.caption2)
                    .foregroundStyle(.tertiary)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 3)
                    .background(Capsule().fill(.quaternary.opacity(0.5)))
            }

            LazyVGrid(columns: [GridItem(.flexible(), spacing: 10), GridItem(.flexible())], spacing: 10) {
                cpuCard
                memoryCard
                networkCard
                storageCard
                batteryCard
                bluetoothCard
            }

            Button {
                CleanModule.shared.openScanWindowPublic()
            } label: {
                Label("打开智能扫描", systemImage: "sparkles")
                    .frame(maxWidth: .infinity)
            }
            .controlSize(.small)
        }
        .padding(12)
    }

    // MARK: - CPU 卡片（行内优化）

    private var cpuCard: some View {
        MonitorCard(
            title: "CPU",
            symbol: "cpu",
            gradient: GradientTile.cpu,
            value: "\(Int(collector.latest.cpuUsage * 100))%",
            sparkline: collector.history.suffix(30).map(\.cpuUsage),
            secondary: "\(collector.latest.perCoreUsage.count) 核 · \(collector.latest.cpuTemperature > 0 ? String(format: "%.0f°C", collector.latest.cpuTemperature) : String(format: "%.1f%%", collector.latest.cpuUsage * 100))"
        ) {
            subpanel = .cpu
        } action: {
            withAnimation { cpuExpanded.toggle() }
        } actionButton: {
            Label(cpuExpanded ? "收起" : "优化", systemImage: cpuExpanded ? "chevron.up" : "bolt.horizontal")
        }
        .overlay(alignment: .bottom) {
            if cpuExpanded {
                VStack(spacing: 4) {
                    ForEach(collector.topProcesses.prefix(4)) { process in
                        HStack {
                            Text(process.name)
                                .lineLimit(1)
                                .font(.caption2)
                            Spacer()
                            Text(String(format: "%.0f%%", process.cpuPercent))
                                .font(.caption2.monospacedDigit())
                                .foregroundStyle(.secondary)
                            Button("结束") {
                                killProcess(process.pid)
                            }
                            .controlSize(.mini)
                        }
                    }
                }
                .padding(10)
                .background(RoundedRectangle(cornerRadius: 8).fill(.quaternary.opacity(0.5)))
                .padding(.horizontal, 8)
                .padding(.bottom, 8)
            }
        }
    }

    // MARK: - 内存卡片

    private var memoryCard: some View {
        MonitorCard(
            title: "内存",
            symbol: "brain",
            gradient: GradientTile.memory,
            value: "\(ByteCountFormatter.string(fromByteCount: collector.latest.memoryUsed, countStyle: .memory))",
            sparkline: collector.history.suffix(30).map { Double($0.memoryUsed) / Double(max(1, $0.memoryTotal)) },
            secondary: "压力 \(pressureText) · Swap \(ByteCountFormatter.string(fromByteCount: collector.latest.swapUsed, countStyle: .memory))"
        ) {
            subpanel = .memory
        } action: {
            memoryAppsSheet = true
        } actionButton: {
            Label("释放", systemImage: "arrow.3.trianglepath")
        }
        .sheet(isPresented: $memoryAppsSheet) {
            MemoryReleaseSheet(collector: collector)
        }
    }

    // MARK: - 网络卡片（行内测速）

    private var networkCard: some View {
        MonitorCard(
            title: "网络",
            symbol: "network",
            gradient: GradientTile.network,
            value: "↓\(formatRate(collector.latest.networkDownBytesPerSec)) ↑\(formatRate(collector.latest.networkUpBytesPerSec))",
            sparkline: collector.history.suffix(30).map { min(1, $0.networkDownBytesPerSec / 10_000_000) },
            secondary: speedTestResult.map {
                String(format: "测速 %.0fms ↓%.0f ↑%.0f Mbps", $0.pingMillis, $0.downloadMbps, $0.uploadMbps)
            } ?? (speedTestRunning ? "测速中 \(Int(speedTestProgress * 100))%" : "点「测速」测试带宽")
        ) {
            subpanel = .network
        } action: {
            startSpeedTest()
        } actionButton: {
            Label("测速", systemImage: speedTestRunning ? "hourglass" : "speedometer")
        }
        .disabled(speedTestRunning)
    }

    // MARK: - 存储卡片

    private var storageCard: some View {
        MonitorCard(
            title: "存储",
            symbol: "internaldrive",
            gradient: GradientTile.storage,
            value: "\(ByteCountFormatter.string(fromByteCount: collector.latest.diskFree, countStyle: .file)) 可用",
            sparkline: [],
            secondary: "共 \(ByteCountFormatter.string(fromByteCount: collector.latest.diskTotal, countStyle: .file)) · 废纸篓 \(trashSizeText)"
        ) {
            subpanel = .storage
        } action: {
            showEmptyTrashConfirm = true
        } actionButton: {
            Label("清空废纸篓", systemImage: "trash")
        }
        .confirmationDialog("清空废纸篓", isPresented: $showEmptyTrashConfirm) {
            Button("清空（不可恢复）", role: .destructive) {
                Task { _ = await CleanExecutor.emptyTrash() }
            }
            Button("取消", role: .cancel) {}
        } message: {
            Text("将永久移除废纸篓中的内容")
        }
    }

    // MARK: - 电池卡片

    private var batteryCard: some View {
        MonitorCard(
            title: "电池",
            symbol: collector.latest.batteryCharging ? "bolt.batteryblock.fill" : "battery.100",
            gradient: GradientTile.battery,
            value: collector.latest.batteryPercent >= 0
                ? "\(Int(collector.latest.batteryPercent))%" : "无电池",
            sparkline: collector.history.suffix(30).map { max(0, min(1, $0.batteryPercent / 100)) },
            secondary: "循环 \(collector.latest.batteryCycleCount) · \(batteryHealthText)"
        ) {
            subpanel = .battery
        } action: {
            subpanel = .battery
        } actionButton: {
            Label("报告", systemImage: "doc.text")
        }
    }

    // MARK: - 蓝牙卡片

    private var bluetoothCard: some View {
        MonitorCard(
            title: "蓝牙",
            symbol: "antenna.radiowaves.left.and.right",
            gradient: GradientTile.bluetooth,
            value: "\(connectedBluetoothDevices.count) 台在线",
            sparkline: [],
            secondary: bluetoothSummary
        ) {
            subpanel = .bluetooth
        } action: {
            subpanel = .bluetooth
        } actionButton: {
            Label("管理", systemImage: "gearshape")
        }
    }

    // MARK: - 子面板

    @ViewBuilder
    private func subpanelView(_ panel: Subpanel) -> some View {
        VStack(spacing: 0) {
            HStack {
                Button {
                    self.subpanel = nil
                } label: {
                    Label("返回", systemImage: "chevron.left")
                }
                .buttonStyle(.plain)
                Spacer()
                Text(panel.rawValue).font(.headline)
                Spacer()
                Color.clear.frame(width: 44)
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 8)
            Divider()
            ScrollView {
                switch panel {
                case .cpu:
                    cpuDetail
                case .memory:
                    memoryDetail
                case .network:
                    networkDetail
                        .onAppear { traffic.startSampling() }
                        .onDisappear { traffic.stopSampling() }
                case .battery:
                    batteryDetail
                case .storage:
                    storageDetail
                case .bluetooth:
                    bluetoothDetail
                }
            }
            .padding(12)
        }
    }

    private var cpuDetail: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("每核占用")
                .font(.caption.bold())
            LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 4), count: 6), spacing: 4) {
                ForEach(Array(collector.latest.perCoreUsage.enumerated()), id: \.offset) { _, usage in
                    RoundedRectangle(cornerRadius: 2)
                        .fill(usage > 0.8 ? .red : usage > 0.5 ? .orange : .accentColor)
                        .frame(height: 26 * max(0.08, usage))
                        .frame(maxHeight: 26, alignment: .bottom)
                }
            }
            Divider()
            HStack {
                detailRow("CPU 温度", collector.latest.cpuTemperature > 0 ? String(format: "%.1f °C", collector.latest.cpuTemperature) : "—")
            }
            if !collector.latest.fanSpeeds.isEmpty {
                HStack {
                    detailRow("风扇", collector.latest.fanSpeeds.map { "\($0) rpm" }.joined(separator: " · "))
                }
            }
            Divider()
            Text("Top 进程").font(.caption.bold())
            ForEach(collector.topProcesses) { process in
                HStack {
                    Text(process.name).lineLimit(1).font(.caption)
                    Spacer()
                    Text(String(format: "CPU %.0f%% · %.0fMB", process.cpuPercent, process.memoryMB))
                        .font(.caption2.monospacedDigit())
                        .foregroundStyle(.secondary)
                    Button("结束") { killProcess(process.pid) }
                        .controlSize(.mini)
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var memoryDetail: some View {
        VStack(alignment: .leading, spacing: 10) {
            memoryRow("已用", collector.latest.memoryUsed, collector.latest.memoryTotal, .accentColor)
            memoryRow("Wired", collector.latest.memoryWired, collector.latest.memoryTotal, .orange)
            memoryRow("已压缩", collector.latest.memoryCompressed, collector.latest.memoryTotal, .purple)
            memoryRow("Swap", collector.latest.swapUsed, max(1, collector.latest.memoryTotal / 4), .red)
            Divider()
            Text("内存压力：\(pressureText)")
                .font(.caption)
            Button {
                memoryAppsSheet = true
            } label: {
                Label("释放内存（退出高占用后台应用）", systemImage: "arrow.3.trianglepath")
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .sheet(isPresented: $memoryAppsSheet) {
            MemoryReleaseSheet(collector: collector)
        }
    }

    private func memoryRow(_ name: String, _ used: Int64, _ total: Int64, _ color: Color) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            HStack {
                Text(name).font(.caption)
                Spacer()
                Text(ByteCountFormatter.string(fromByteCount: used, countStyle: .memory))
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(.secondary)
            }
            GeometryReader { geometry in
                RoundedRectangle(cornerRadius: 3)
                    .fill(color.opacity(0.3))
                    .frame(width: geometry.size.width * CGFloat(Double(used) / Double(max(1, total))))
            }
            .frame(height: 6)
        }
    }

    private var networkDetail: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                statBlock("下行", formatRate(collector.latest.networkDownBytesPerSec))
                statBlock("上行", formatRate(collector.latest.networkUpBytesPerSec))
            }
            Divider()
            HStack {
                statBlock("内网 IP", localIPs.joined(separator: "\n"))
                statBlock("公网 IP", publicIP ?? "获取中…")
            }
            .task { await fetchPublicIP() }
            Divider()
            HStack {
                Text("进程流量").font(.caption.bold())
                Spacer()
                Text("↓下行 · ↑上行")
                    .font(.caption2)
                    .foregroundStyle(.tertiary)
            }
            if traffic.entries.isEmpty {
                Text("采样中…（10 秒后出速率）")
                    .font(.caption)
                    .foregroundStyle(.tertiary)
            } else {
                ForEach(traffic.entries) { entry in
                    HStack {
                        Text(entry.name)
                            .font(.caption)
                            .lineLimit(1)
                        Spacer()
                        Text("↓\(Self.formatRateStatic(entry.downBytesPerSec)) ↑\(Self.formatRateStatic(entry.upBytesPerSec))")
                            .font(.caption2.monospacedDigit())
                            .foregroundStyle(.secondary)
                        Text("累计 \(ByteCountFormatter.string(fromByteCount: entry.cumulativeBytes, countStyle: .file))")
                            .font(.caption2.monospacedDigit())
                            .foregroundStyle(.tertiary)
                    }
                }
            }
            Divider()
            Text("测速历史").font(.caption.bold())
            if speedTestHistory.isEmpty {
                Text("暂无记录").font(.caption).foregroundStyle(.tertiary)
            } else {
                ForEach(speedTestHistory.prefix(6)) { record in
                    HStack {
                        Text(record.testedAt.formatted(.dateTime.month().day().hour().minute()))
                            .font(.caption2)
                        Spacer()
                        Text(String(format: "%.0fms ↓%.1f ↑%.1f Mbps", record.pingMillis, record.downloadMbps, record.uploadMbps))
                            .font(.caption2.monospacedDigit())
                    }
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var batteryDetail: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Spacer()
                VStack(spacing: 4) {
                    Text("\(Int(collector.latest.batteryPercent))%")
                        .font(.system(size: 44, weight: .bold, design: .rounded))
                    Text(collector.latest.batteryCharging ? "充电中 · \(collector.latest.batteryPowerSource)" : collector.latest.batteryPowerSource)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Spacer()
            }
            Divider()
            detailRow("循环次数", "\(collector.latest.batteryCycleCount)")
            detailRow("最大容量", batteryHealthText)
            if collector.latest.batteryTemperature > 0 {
                detailRow("电池温度", String(format: "%.1f °C", collector.latest.batteryTemperature))
            }
            detailRow("实时功率", String(format: "%.2f W（%@）", abs(collector.latest.batteryWatts), collector.latest.batteryWatts >= 0 ? "放电" : "充电"))
            Divider()
            Text("近 24h 电量").font(.caption.bold())
            Sparkline(values: collector.history.compactMap { $0.batteryPercent >= 0 ? $0.batteryPercent / 100 : nil })
                .frame(height: 40)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var storageDetail: some View {
        VStack(alignment: .leading, spacing: 10) {
            ForEach(mountedVolumes, id: \.path) { volume in
                HStack {
                    Image(systemName: "externaldrive")
                        .foregroundStyle(.secondary)
                    Text(volume.path).font(.caption)
                    Spacer()
                    Text("\(ByteCountFormatter.string(fromByteCount: volume.free, countStyle: .file)) 可用")
                        .font(.caption.monospacedDigit())
                        .foregroundStyle(.secondary)
                }
            }
            Divider()
            Button {
                CleanModule.shared.openScanWindowPublic()
            } label: {
                Label("智能扫描（清理垃圾与大文件）", systemImage: "sparkles")
            }
            Button {
                subpanel = nil
            } label: {
                Label("磁盘可视化（开发中）", systemImage: "chart.pie")
            }
            .disabled(true)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var bluetoothDetail: some View {
        VStack(alignment: .leading, spacing: 10) {
            // plist 来源电量（AirPods 左/右/仓）
            let extra = bleExtra ?? [:]
            if !extra.isEmpty {
                ForEach(extra.sorted(by: { $0.key < $1.key }), id: \.key) { name, percent in
                    HStack {
                        Image(systemName: "airpodspro")
                            .foregroundStyle(.tint)
                        Text(name).font(.caption)
                        Spacer()
                        Text("\(percent)%")
                            .font(.caption.monospacedDigit())
                            .foregroundStyle(percent <= 20 ? Color.orange : Color.secondary)
                    }
                }
                Divider()
            }
            if pairedBluetoothDevices.isEmpty {
                Text("没有已配对设备").foregroundStyle(.tertiary)
            }
            ForEach(pairedBluetoothDevices, id: \.addressString) { device in
                HStack {
                    Circle()
                        .fill(device.isConnected ? .green : .gray)
                        .frame(width: 8, height: 8)
                    Text(device.displayName)
                        .font(.caption)
                    if let battery = batteryPercent(matching: device.displayName) {
                        Text("\(battery)%")
                            .font(.caption.monospacedDigit())
                            .foregroundStyle(battery <= 20 ? .orange : .secondary)
                    }
                    Spacer()
                    Button(device.isConnected ? "断开" : "连接") {
                        if device.isConnected {
                            device.disconnect()
                        } else {
                            device.connect()
                        }
                    }
                    .controlSize(.mini)
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    // MARK: - 动作

    private func startSpeedTest() {
        guard !speedTestRunning else { return }
        speedTestRunning = true
        speedTestProgress = 0
        speedTestResult = nil
        Task {
            do {
                let result = try await SpeedTestService.run { progress in
                    Task { @MainActor in
                        speedTestProgress = progress
                    }
                }
                await MainActor.run {
                    speedTestResult = result
                    speedTestHistory = SpeedTestStore.shared.recent()
                }
            } catch {
                await MainActor.run {
                    speedTestResult = SpeedTestService.Result(
                        pingMillis: -1, downloadMbps: -1, uploadMbps: -1, testedAt: Date()
                    )
                }
            }
            await MainActor.run {
                speedTestRunning = false
            }
        }
    }

    private func killProcess(_ pid: Int32) {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/kill")
        process.arguments = ["-TERM", "\(pid)"]
        try? process.run()
    }

    private func fetchPublicIP() async {
        guard publicIP == nil else { return }
        if let url = URL(string: "https://api.ipify.org"),
           let (data, _) = try? await URLSession.shared.data(from: url),
           let text = String(data: data, encoding: .utf8), !text.isEmpty {
            await MainActor.run { publicIP = text }
        }
    }

    // MARK: - 派生数据

    private var hostName: String {
        Host.current().localizedName ?? "Mac"
    }

    private var uptimeText: String {
        let boot = ProcessInfo.processInfo.systemUptime
        let days = Int(boot / 86400)
        let hours = Int(boot.truncatingRemainder(dividingBy: 86400) / 3600)
        return days > 0 ? "\(days) 天 \(hours) 小时" : "\(hours) 小时"
    }

    private var pressureText: String {
        switch collector.latest.memoryPressureLevel {
        case 4: return "临界"
        case 2: return "警告"
        default: return "正常"
        }
    }

    private var batteryHealthText: String {
        let latest = collector.latest
        guard latest.batteryDesignCapacity > 0, latest.batteryMaxCapacity > 0 else {
            return latest.batteryPercent >= 0 ? "良好" : "—"
        }
        let ratio = Double(latest.batteryMaxCapacity) / Double(latest.batteryDesignCapacity) * 100
        return String(format: "健康 %.0f%%", ratio)
    }

    private var trashSizeText: String {
        trashSize > 0 ? ByteCountFormatter.string(fromByteCount: trashSize, countStyle: .file) : "空"
    }

    private var localIPs: [String] {
        var addresses: [String] = []
        var ifaddr: UnsafeMutablePointer<ifaddrs>?
        if getifaddrs(&ifaddr) == 0 {
            var pointer: UnsafeMutablePointer<ifaddrs>? = ifaddr
            while let current = pointer {
                defer { pointer = current.pointee.ifa_next }
                let interface = current.pointee
                guard let sa = interface.ifa_addr, sa.pointee.sa_family == UInt8(AF_INET) else { continue }
                var address = [CChar](repeating: 0, count: Int(NI_MAXHOST))
                if getnameinfo(sa, socklen_t(sa.pointee.sa_len), &address, socklen_t(NI_MAXHOST), nil, 0, NI_NUMERICHOST) == 0 {
                    let name = String(cString: address)
                    if !name.hasPrefix("127.") {
                        addresses.append(name)
                    }
                }
            }
            freeifaddrs(ifaddr)
        }
        return addresses.isEmpty ? ["—"] : addresses
    }

    private var mountedVolumes: [(path: String, free: Int64)] {
        (FileManager.default.mountedVolumeURLs(includingResourceValuesForKeys: [.volumeAvailableCapacityForImportantUsageKey]) ?? [])
            .filter { url -> Bool in
                // 过滤隐藏卷
                !url.path.contains("/System/Volumes/") || url.path == "/System/Volumes/Data"
            }
            .compactMap { url in
                let values = try? url.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey])
                return (url.path, Int64(values?.volumeAvailableCapacityForImportantUsage ?? 0))
            }
    }

    private var pairedBluetoothDevices: [BluetoothDeviceInfo] {
        bluetoothDevices
    }

    /// 设备名 → HID 电量（前缀匹配，如 "Magic Mouse" ~ "Magic Mouse"）
    private func batteryPercent(matching name: String) -> Int? {
        let batteries = collector.latest.bluetoothBatteries
        if let exact = batteries[name] { return exact }
        return batteries.first { key, _ in
            key.localizedCaseInsensitiveContains(name) || name.localizedCaseInsensitiveContains(key)
        }?.value
    }

    private var connectedBluetoothDevices: [BluetoothDeviceInfo] {
        bluetoothDevices.filter(\.isConnected)
    }

    /// 蓝牙卡次级信息：在线设备名 + HID 电量
    private var bluetoothSummary: String {
        var parts: [String] = connectedBluetoothDevices.prefix(2).map(\.displayName)
        var batteries = collector.latest.bluetoothBatteries
        for (name, percent) in bleExtra ?? [:] where batteries[name] == nil {
            batteries[name] = percent
        }
        if !batteries.isEmpty {
            parts.append(
                batteries.sorted(by: { $0.key < $1.key })
                    .prefix(2)
                    .map { "\($0.key) \($0.value)%" }
                    .joined(separator: " ")
            )
        }
        return parts.isEmpty ? "无在线设备" : parts.joined(separator: " · ")
    }

    private func statBlock(_ title: String, _ value: String) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(title).font(.caption2).foregroundStyle(.tertiary)
            Text(value).font(.callout.monospacedDigit())
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func detailRow(_ title: String, _ value: String) -> some View {
        HStack {
            Text(title).font(.caption)
            Spacer()
            Text(value).font(.callout).foregroundStyle(.secondary)
        }
    }

    private func formatRate(_ bytesPerSec: Double) -> String {
        Self.formatRateStatic(bytesPerSec)
    }

    static func formatRateStatic(_ bytesPerSec: Double) -> String {
        if bytesPerSec > 1_000_000 {
            return String(format: "%.1fMB/s", bytesPerSec / 1_000_000)
        }
        if bytesPerSec > 1000 {
            return String(format: "%.0fKB/s", bytesPerSec / 1000)
        }
        return String(format: "%.0fB/s", bytesPerSec)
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
