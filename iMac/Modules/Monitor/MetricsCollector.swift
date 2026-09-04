import Darwin
import Foundation
import IOKit
import IOKit.ps
import AppKit

/// 系统指标快照（单次采样结果）
struct MetricsSnapshot: Codable, Equatable {
    // CPU
    var cpuUsage: Double = 0            // 0–1
    var perCoreUsage: [Double] = []     // 0–1
    // 内存
    var memoryTotal: Int64 = 0
    var memoryUsed: Int64 = 0
    var memoryWired: Int64 = 0
    var memoryCompressed: Int64 = 0
    var memoryPressureLevel: Int = 0    // 1 正常 2 警告 4 危险（kern.memorystatus_vm_pressure_level）
    var swapUsed: Int64 = 0
    // 网络
    var networkDownBytesPerSec: Double = 0
    var networkUpBytesPerSec: Double = 0
    // 磁盘
    var diskTotal: Int64 = 0
    var diskFree: Int64 = 0
    // 电池
    var batteryPercent: Double = -1     // -1 = 无电池
    var batteryCharging: Bool = false
    var batteryPowerSource: String = ""
    var batteryCycleCount: Int = 0
    var batteryMaxCapacity: Int = 0     // 满充容量 mAh
    var batteryDesignCapacity: Int = 0
    var batteryTemperature: Double = -1 // °C
    var batteryWatts: Double = 0        // 正=放电, 负=充电
    // SMC（温度/风扇；0 或空 = 无传感器）
    var cpuTemperature: Double = 0      // °C
    var fanSpeeds: [Int] = []           // rpm
    // 蓝牙外设电量（HID）
    var bluetoothBatteries: [String: Int] = [:]
    // 时间
    var timestamp: Date = Date()
    // 差分基线（内部使用，UI 忽略）
    var cpuTotalTicks: UInt64 = 0
    var cpuIdleTicks: UInt64 = 0
}

/// 进程条目（Top 列表）
struct ProcessEntry: Identifiable, Hashable {
    var id: Int32 { pid }
    let pid: Int32
    let name: String
    let cpuPercent: Double
    let memoryMB: Double
}

/// 统一指标采集调度器：面板可见 2s / 后台 15s / 停用即停（性能需求 7.6）。
@MainActor
final class MetricsCollector: ObservableObject {
    static let shared = MetricsCollector()

    @Published private(set) var latest = MetricsSnapshot()
    @Published private(set) var topProcesses: [ProcessEntry] = []
    /// 历史环形缓冲（约 24h @10s 间隔 + 后台 15s 混合，保留 8640 点）
    private(set) var history: [MetricsSnapshot] = []
    /// 与 history 平行的时间轴（供压力图时间刻度）
    private(set) var historyDates: [Date] = []
    private let maxHistory = 8640

    /// UI 可见性引用计数（面板/子面板打开 +1，关闭 -1）
    private var visibleConsumerCount = 0
    private var timer: Timer?
    private var backgroundTimer: Timer?

    // 采样基线（差分计算）
    private var lastTotalTicks: UInt64 = 0
    private var lastIdleTicks: UInt64 = 0
    private var lastCoreTicks: [UInt64] = []
    private var lastNetBytes: (down: UInt64, up: UInt64) = (0, 0)
    private var lastSampleTime: Date?

    private init() {}

    // MARK: - 调度

    func addConsumer() {
        visibleConsumerCount += 1
        startForegroundSampling()
    }

    func removeConsumer() {
        visibleConsumerCount = max(0, visibleConsumerCount - 1)
        if visibleConsumerCount == 0 {
            stopForegroundSampling()
        }
    }

    private func startForegroundSampling() {
        guard timer == nil else { return }
        stopBackgroundSampling()
        let t = Timer(timeInterval: 2, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.sample() }
        }
        RunLoop.main.add(t, forMode: .common)
        timer = t
    }

    private func stopForegroundSampling() {
        timer?.invalidate()
        timer = nil
        // 后台低速采集（保历史曲线连续）
        guard backgroundTimer == nil else { return }
        let t = Timer(timeInterval: 15, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.sample() }
        }
        RunLoop.main.add(t, forMode: .common)
        backgroundTimer = t
    }

    private func stopBackgroundSampling() {
        backgroundTimer?.invalidate()
        backgroundTimer = nil
    }

    func shutdown() {
        timer?.invalidate(); timer = nil
        backgroundTimer?.invalidate(); backgroundTimer = nil
    }

    /// 模块启动即进入后台低速采集（保历史曲线与告警监控连续）
    func startBackground() {
        guard backgroundTimer == nil, timer == nil else { return }
        let t = Timer(timeInterval: 15, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.sample() }
        }
        RunLoop.main.add(t, forMode: .common)
        backgroundTimer = t
    }

    // MARK: - 采样（重活放后台线程）

    func sample() {
        // 主线程先取走差分基线，再派发后台采样
        let baseline = Baseline(
            total: lastTotalTicks, idle: lastIdleTicks,
            cores: lastCoreTicks, net: lastNetBytes, time: lastSampleTime
        )
        Task.detached(priority: .utility) {
            let result = Self.takeSnapshot(baseline: baseline)
            let processes = Self.fetchTopProcesses()
            await MainActor.run { [weak self] in
                guard let self else { return }
                self.latest = result.snapshot
                self.lastTotalTicks = result.newTotal
                self.lastIdleTicks = result.newIdle
                self.lastCoreTicks = result.newCores
                self.lastNetBytes = result.newNet
                self.lastSampleTime = Date()
                self.topProcesses = processes
                self.history.append(result.snapshot)
                self.historyDates.append(Date())
                if self.history.count > self.maxHistory {
                    self.history.removeFirst(self.history.count - self.maxHistory)
                    self.historyDates.removeFirst(self.historyDates.count - self.maxHistory)
                }
                // 告警评估（含节流）
                MonitorAlerts.shared.evaluate(snapshot: result.snapshot)
            }
        }
    }

    private struct Baseline {
        var total: UInt64
        var idle: UInt64
        var cores: [UInt64]
        var net: (down: UInt64, up: UInt64)
        var time: Date?
    }

    // MARK: - 静态采样实现

    nonisolated private static func takeSnapshot(baseline: Baseline?) -> (snapshot: MetricsSnapshot, newTotal: UInt64, newIdle: UInt64, newCores: [UInt64], newNet: (UInt64, UInt64)) {
        var snapshot = MetricsSnapshot()

        // ---- CPU 总占用（HOST_CPU_LOAD_INFO 差分）----
        var cpuLoad = host_cpu_load_info()
        var count = mach_msg_type_number_t(MemoryLayout<host_cpu_load_info>.size / MemoryLayout<integer_t>.size)
        var size = count
        let result = withUnsafeMutablePointer(to: &cpuLoad) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                host_statistics(mach_host_self(), HOST_CPU_LOAD_INFO, $0, &size)
            }
        }
        if result == KERN_SUCCESS {
            let user = UInt64(cpuLoad.cpu_ticks.0)
            let system = UInt64(cpuLoad.cpu_ticks.1)
            let idle = UInt64(cpuLoad.cpu_ticks.2)
            let nice = UInt64(cpuLoad.cpu_ticks.3)
            let total = user + system + idle + nice
            if let baseline, baseline.total > 0, total > baseline.total {
                let deltaTotal = total - baseline.total
                let deltaIdle = idle - baseline.idle
                if deltaTotal > 0 {
                    snapshot.cpuUsage = min(1, Double(deltaTotal - deltaIdle) / Double(deltaTotal))
                }
            }
            snapshot.cpuTotalTicks = total
            snapshot.cpuIdleTicks = idle
        }

        // ---- 每核占用（PROCESSOR_CPU_LOAD_INFO）----
        var coreCount: natural_t = 0
        var coreInfo: processor_info_array_t?
        var coreInfoCount = mach_msg_type_number_t(0)
        let coreResult = host_processor_info(
            mach_host_self(), PROCESSOR_CPU_LOAD_INFO, &coreCount, &coreInfo, &coreInfoCount
        )
        var newCores: [UInt64] = []
        if coreResult == KERN_SUCCESS, let coreInfo {
            let ticksPerCore = Int(coreInfoCount) / Int(max(1, coreCount))
            for core in 0..<Int(coreCount) {
                var total: UInt64 = 0
                for tick in 0..<min(4, ticksPerCore) {
                    total += UInt64(coreInfo[core * ticksPerCore + tick])
                }
                newCores.append(total)
            }
            // 差分
            if let baselineCores = baseline?.cores, baselineCores.count == newCores.count {
                snapshot.perCoreUsage = zip(newCores, baselineCores).map { new, old in
                    let delta = new > old ? new - old : 0
                    return min(1, Double(delta) / 0.4) // 采样周期内每核 tick≈频率*周期，粗略归一
                }
                // 更精确：用总 CPU 占用率缩放每核相对值
                let sum = snapshot.perCoreUsage.reduce(0, +)
                if sum > 0 {
                    snapshot.perCoreUsage = snapshot.perCoreUsage.map { $0 / sum * Double(max(1, snapshot.perCoreUsage.count)) * snapshot.cpuUsage }
                }
            }
            // 释放 vm 分配的内存
            let vmSize = vm_size_t(coreInfoCount) * vm_size_t(MemoryLayout<integer_t>.size)
            vm_deallocate(mach_task_self_, vm_address_t(UInt(bitPattern: coreInfo)), vmSize)
        }

        // ---- 内存 ----
        var vmStats = vm_statistics64()
        var vmCount = mach_msg_type_number_t(MemoryLayout<vm_statistics64_data_t>.size / MemoryLayout<integer_t>.size)
        let pageSize = UInt64(vm_kernel_page_size)
        let vmResult = withUnsafeMutablePointer(to: &vmStats) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(vmCount)) {
                host_statistics64(mach_host_self(), HOST_VM_INFO64, $0, &vmCount)
            }
        }
        var totalMemory: UInt64 = 0
        var size64 = MemoryLayout<UInt64>.size
        sysctlbyname("hw.memsize", &totalMemory, &size64, nil, 0)
        if vmResult == KERN_SUCCESS {
            let active = UInt64(vmStats.active_count) * pageSize
            let wired = UInt64(vmStats.wire_count) * pageSize
            let compressed = UInt64(vmStats.compressor_page_count) * pageSize
            let free = UInt64(vmStats.free_count) * pageSize
            let speculative = UInt64(vmStats.speculative_count) * pageSize
            let inactive = UInt64(vmStats.inactive_count) * pageSize
            let used = totalMemory - free - speculative - inactive
            snapshot.memoryTotal = Int64(totalMemory)
            snapshot.memoryUsed = min(Int64(totalMemory), Int64(used))
            snapshot.memoryWired = Int64(wired)
            snapshot.memoryCompressed = Int64(compressed)
            _ = active
        }
        var pressure: Int32 = 1
        var pressureSize = MemoryLayout<Int32>.size
        sysctlbyname("kern.memorystatus_vm_pressure_level", &pressure, &pressureSize, nil, 0)
        snapshot.memoryPressureLevel = Int(pressure)
        var swapUsed: UInt64 = 0, swapTotal: UInt64 = 0
        var xswUsage = xsw_usage()
        var swapSize = MemoryLayout<xsw_usage>.size
        sysctlbyname("vm.swapusage", &xswUsage, &swapSize, nil, 0)
        swapUsed = xswUsage.xsu_used
        swapTotal = xswUsage.xsu_total
        snapshot.swapUsed = Int64(swapUsed)
        _ = swapTotal

        // ---- 网络（getifaddrs 差分）----
        var ifaddr: UnsafeMutablePointer<ifaddrs>?
        var totalDown: UInt64 = 0
        var totalUp: UInt64 = 0
        if getifaddrs(&ifaddr) == 0 {
            var pointer: UnsafeMutablePointer<ifaddrs>? = ifaddr
            while let current = pointer {
                defer { pointer = current.pointee.ifa_next }
                let interface = current.pointee
                guard let ifaData = interface.ifa_data,
                      String(cString: interface.ifa_name).hasPrefix("en")
                else { continue }
                let data = UnsafeRawPointer(ifaData).assumingMemoryBound(to: if_data.self).pointee
                totalDown += UInt64(data.ifi_ibytes)
                totalUp += UInt64(data.ifi_obytes)
            }
            freeifaddrs(ifaddr)
        }
        if let baseline, let lastTime = baseline.time {
            let elapsed = max(0.5, Date().timeIntervalSince(lastTime))
            let downDelta = totalDown > baseline.net.down ? totalDown - baseline.net.down : 0
            let upDelta = totalUp > baseline.net.up ? totalUp - baseline.net.up : 0
            snapshot.networkDownBytesPerSec = Double(downDelta) / elapsed
            snapshot.networkUpBytesPerSec = Double(upDelta) / elapsed
        }

        // ---- 磁盘（启动卷容量）----
        if let volume = URL(string: "file:///") {
            let values = try? volume.resourceValues(forKeys: [
                .volumeTotalCapacityKey,
                .volumeAvailableCapacityForImportantUsageKey,
            ])
            if let totalCapacity = values?.volumeTotalCapacity {
                snapshot.diskTotal = Int64(totalCapacity)
            }
            if let freeCapacity = values?.volumeAvailableCapacityForImportantUsage {
                snapshot.diskFree = Int64(freeCapacity)
            }
        }

        // ---- 电池 ----
        snapshot.batteryPercent = Self.batteryPercent(charging: &snapshot.batteryCharging, source: &snapshot.batteryPowerSource)
        Self.fillBatteryDetails(&snapshot)

        // ---- SMC：CPU 温度 + 风扇（IOKit 直读，微秒级）----
        if let temperature = SMCSensors.cpuTemperature() {
            snapshot.cpuTemperature = temperature
        }
        snapshot.fanSpeeds = SMCSensors.fans().map(\.rpm)
        // 蓝牙 HID 电量（IORegistry 读取，轻量）
        var batteries: [String: Int] = [:]
        for reading in BluetoothBatteryReader.batteries() {
            batteries[reading.name] = reading.percent
        }
        snapshot.bluetoothBatteries = batteries

        snapshot.timestamp = Date()
        return (snapshot, snapshot.cpuTotalTicks, snapshot.cpuIdleTicks, newCores, (totalDown, totalUp))
    }

    // MARK: - 电池

    nonisolated private static func batteryPercent(charging: inout Bool, source: inout String) -> Double {
        guard let info = IOPSCopyPowerSourcesInfo()?.takeRetainedValue(),
              let sources = IOPSCopyPowerSourcesList(info)?.takeRetainedValue() as? [CFTypeRef]
        else { return -1 }
        for ps in sources {
            guard let description = IOPSGetPowerSourceDescription(info, ps)?.takeUnretainedValue() as? [String: Any]
            else { continue }
            if let percent = description[kIOPSCurrentCapacityKey] as? Double,
               let max = description[kIOPSMaxCapacityKey] as? Double, max > 0 {
                charging = (description[kIOPSIsChargingKey] as? Bool) ?? false
                if let powerSource = description[kIOPSPowerSourceStateKey] as? String {
                    source = powerSource == "AC Power" ? "电源适配器" : "电池"
                }
                return percent / max * 100
            }
        }
        return -1
    }

    nonisolated private static func fillBatteryDetails(_ snapshot: inout MetricsSnapshot) {
        let service = IOServiceGetMatchingService(
            kIOMainPortDefault, IOServiceMatching("AppleSmartBattery")
        )
        guard service != IO_OBJECT_NULL else { return }
        defer { IOObjectRelease(service) }

        if let cycles = IORegistryEntryCreateCFProperty(service, "CycleCount" as CFString, kCFAllocatorDefault, 0)?
            .takeRetainedValue() as? Int {
            snapshot.batteryCycleCount = cycles
        }
        if let maxCap = IORegistryEntryCreateCFProperty(service, "MaxCapacity" as CFString, kCFAllocatorDefault, 0)?
            .takeRetainedValue() as? Int {
            snapshot.batteryMaxCapacity = maxCap
        }
        if let designCap = IORegistryEntryCreateCFProperty(service, "DesignCapacity" as CFString, kCFAllocatorDefault, 0)?
            .takeRetainedValue() as? Int {
            snapshot.batteryDesignCapacity = designCap
        }
        if let temp = IORegistryEntryCreateCFProperty(service, "Temperature" as CFString, kCFAllocatorDefault, 0)?
            .takeRetainedValue() as? Int {
            snapshot.batteryTemperature = Double(temp) / 100
        }
        // 功率 = 电压(mV) × 电流(mA) / 1e6 → W；Amperage 负值=充电（Apple 约定放电为正）
        if let voltage = IORegistryEntryCreateCFProperty(service, "Voltage" as CFString, kCFAllocatorDefault, 0)?
            .takeRetainedValue() as? Int,
           let amperage = IORegistryEntryCreateCFProperty(service, "Amperage" as CFString, kCFAllocatorDefault, 0)?
            .takeRetainedValue() as? Int {
            snapshot.batteryWatts = Double(voltage) * Double(amperage) / 1_000_000
        }
    }

    // MARK: - Top 进程（ps 采样，简单可靠）

    nonisolated static func fetchTopProcesses(limit: Int = 8) -> [ProcessEntry] {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/ps")
        process.arguments = ["-arcwwwxo", "pid,pcpu,pmem,comm"]
        guard let output = try? process.runAndWait(),
              !output.isEmpty
        else { return [] }

        return output
            .split(separator: "\n")
            .dropFirst()
            .compactMap { line -> ProcessEntry? in
                let columns = line.split(maxSplits: 3, whereSeparator: \.isWhitespace)
                guard columns.count == 4,
                      let pid = Int32(columns[0]),
                      let cpu = Double(columns[1])
                else { return nil }
                let memory = Double(columns[2]) ?? 0
                var name = String(columns[3])
                // 截断路径只留可执行名
                if let lastComponent = name.split(separator: "/").last {
                    name = String(lastComponent)
                }
                return ProcessEntry(
                    pid: pid,
                    name: name,
                    cpuPercent: cpu,
                    memoryMB: memory / 100 * Double(ProcessInfo.processInfo.physicalMemory) / 1_048_576
                )
            }
            .sorted { $0.cpuPercent > $1.cpuPercent }
            .prefix(limit)
            .map { $0 }
    }
}

// MARK: - Process 输出读取

private extension Process {
    func runAndWait() throws -> String {
        let pipe = Pipe()
        standardOutput = pipe
        standardError = FileHandle.nullDevice
        try run()
        waitUntilExit()
        guard terminationStatus == 0 else { return "" }
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        return String(data: data, encoding: .utf8) ?? ""
    }
}
