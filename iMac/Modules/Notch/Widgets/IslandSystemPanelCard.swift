import AppKit
import Combine
import Darwin
import Defaults
import Foundation
import SwiftUI

// 系统面板的样式（键名一律不带点）
extension Defaults.Keys {
    /// 系统面板的样式（条形 / 环形 / 简洁）
    static let islandSystemPanelStyle = Key<IslandSystemPanelStyle>("islandSystemPanelStyle", default: .bars)
}

/// 系统面板的样式（对标 NookX 系统面板的样式库）
enum IslandSystemPanelStyle: String, CaseIterable, Defaults.Serializable, Identifiable {
    case bars
    case rings
    case minimal

    var id: String { rawValue }

    var title: String {
        switch self {
        case .bars: return "条形"
        case .rings: return "环形"
        case .minimal: return "简洁"
        }
    }
}

// MARK: - 系统面板卡片

/// 主页上的系统面板小组件（对标 NookX 的「系统面板」卡）：上面一张三列读数卡（CPU / 内存 / 磁盘），
/// 下面一张存储卡（Finder 图标 + 已用 / 总容量 +「macOS 存储空间」）。
/// 不依赖监控模块——自己轻量采样：CPU 用 HOST_CPU_LOAD_INFO 差分，内存用 HOST_VM_INFO64，
/// 磁盘用启动卷容量；只在卡片可见且岛展开时每 2 秒采一次，收起 / 离开就停。
struct IslandSystemPanelCard: View {
    @EnvironmentObject private var vm: DynamicIslandViewModel
    @StateObject private var metrics = IslandSystemMetricsModel()
    @Default(.islandSystemPanelStyle) private var panelStyle

    private static let barTint = Color(islandHex: 0xF2604F)
    private static let cardFill = Color.black.opacity(0.30)

    var body: some View {
        Group {
            switch panelStyle {
            case .bars:
                VStack(spacing: 5) {
                    metricsRow
                    storageRow
                }
            case .rings:
                VStack(spacing: 5) {
                    ringsRow
                    storageRow
                }
            case .minimal:
                VStack(spacing: 5) {
                    minimalRow
                    minimalStorageRow
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .onAppear { metrics.setActive(vm.notchState == .open) }
        .onDisappear { metrics.setActive(false) }
        .onChange(of: vm.notchState) { _, state in metrics.setActive(state == .open) }
    }

    private var metricsRow: some View {
        HStack(spacing: 0) {
            metricColumn("CPU", value: metrics.cpu)
            metricColumn("RAM", value: metrics.memory)
            metricColumn("DISK", value: metrics.disk)
        }
        .padding(.horizontal, 7)
        .frame(maxWidth: .infinity)
        .frame(height: 42)
        .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(Self.cardFill))
    }

    private func metricColumn(_ title: String, value: Double?, showsBar: Bool = true) -> some View {
        VStack(spacing: 2) {
            Text(value.map { "\(Int(($0 * 100).rounded()))%" } ?? "--%")
                .font(.system(size: 15, weight: .semibold))
                .monospacedDigit()
                .foregroundStyle(.white)
                .lineLimit(1)
                .minimumScaleFactor(0.75)
            Text(title)
                .font(.system(size: 9, weight: .medium))
                .foregroundStyle(.white.opacity(0.55))
                .lineLimit(1)
            if showsBar {
                GeometryReader { proxy in
                    ZStack(alignment: .leading) {
                        Capsule().fill(Color.white.opacity(0.16))
                        Capsule()
                            .fill(Self.barTint)
                            .frame(width: max(1.5, proxy.size.width * CGFloat(min(max(value ?? 0, 0), 1))))
                    }
                }
                .frame(height: 2.5)
                .padding(.horizontal, 3)
            }
        }
        .frame(maxWidth: .infinity)
    }

    private var ringsRow: some View {
        HStack(spacing: 0) {
            ringColumn("CPU", value: metrics.cpu)
            ringColumn("RAM", value: metrics.memory)
            ringColumn("DISK", value: metrics.disk)
        }
        .padding(.horizontal, 7)
        .frame(maxWidth: .infinity)
        .frame(height: 42)
        .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(Self.cardFill))
    }

    private func ringColumn(_ title: String, value: Double?) -> some View {
        let clamped = CGFloat(min(max(value ?? 0, 0), 1))
        return VStack(spacing: 1) {
            ZStack {
                Circle()
                    .stroke(Color.white.opacity(0.16), lineWidth: 2.5)
                Circle()
                    .trim(from: 0, to: clamped)
                    .stroke(Self.barTint, style: StrokeStyle(lineWidth: 2.5, lineCap: .round))
                    .rotationEffect(.degrees(-90))
                Text(value.map { "\(Int(($0 * 100).rounded()))%" } ?? "--")
                    .font(.system(size: 8, weight: .semibold))
                    .monospacedDigit()
                    .foregroundStyle(.white)
                    .lineLimit(1)
                    .minimumScaleFactor(0.65)
            }
            .frame(width: 26, height: 26)
            Text(title)
                .font(.system(size: 8, weight: .medium))
                .foregroundStyle(.white.opacity(0.55))
                .lineLimit(1)
        }
        .frame(maxWidth: .infinity)
    }

    private var minimalRow: some View {
        HStack(spacing: 0) {
            metricColumn("CPU", value: metrics.cpu, showsBar: false)
            metricColumn("RAM", value: metrics.memory, showsBar: false)
            metricColumn("DISK", value: metrics.disk, showsBar: false)
        }
        .padding(.horizontal, 7)
        .frame(maxWidth: .infinity)
        .frame(height: 38)
        .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(Self.cardFill))
    }

    private var minimalStorageRow: some View {
        HStack(spacing: 5) {
            Image(systemName: "internaldrive.fill")
                .font(.system(size: 10, weight: .medium))
                .foregroundStyle(.white.opacity(0.7))
            Text(storageText)
                .font(.system(size: 11, weight: .semibold))
                .monospacedDigit()
                .foregroundStyle(.white.opacity(0.9))
                .lineLimit(1)
                .minimumScaleFactor(0.8)
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 9)
        .frame(maxWidth: .infinity)
        .frame(height: 28)
        .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(Self.cardFill))
    }

    private var storageRow: some View {
        HStack(spacing: 8) {
            storageIcon
            VStack(alignment: .leading, spacing: 1) {
                Text(storageText)
                    .font(.system(size: 13, weight: .semibold))
                    .monospacedDigit()
                    .foregroundStyle(.white.opacity(0.95))
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)
                Text("macOS 存储空间")
                    .font(.system(size: 9, weight: .medium))
                    .foregroundStyle(.white.opacity(0.5))
                    .lineLimit(1)
            }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 9)
        .frame(maxWidth: .infinity)
        .frame(height: 38)
        .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(Self.cardFill))
    }

    @ViewBuilder
    private var storageIcon: some View {
        if let icon = Self.finderIcon {
            Image(nsImage: icon)
                .resizable()
                .interpolation(.high)
                .frame(width: 22, height: 22)
        } else {
            Image(systemName: "internaldrive.fill")
                .font(.system(size: 15, weight: .medium))
                .foregroundStyle(.white.opacity(0.85))
                .frame(width: 22, height: 22)
        }
    }

    /// 用系统的 Finder 图标（NookX 的存储卡用的就是它），取不到时退回 internaldrive
    private static let finderIcon: NSImage? = {
        let path = "/System/Library/CoreServices/Finder.app"
        guard FileManager.default.fileExists(atPath: path) else { return nil }
        let icon = NSWorkspace.shared.icon(forFile: path)
        icon.size = NSSize(width: 44, height: 44)
        return icon
    }()

    private var storageText: String {
        guard metrics.storageTotal > 0 else { return "-- / --G" }
        let gib = 1024.0 * 1024.0 * 1024.0
        let used = Double(metrics.storageUsed) / gib
        let total = Double(metrics.storageTotal) / gib
        return String(format: "%.0f / %.0fG", used, total)
    }
}

// MARK: - 轻量采样

/// 系统面板的三项读数（0–1）和启动卷已用 / 总容量（字节）。
/// 采样逻辑照 `Modules/Monitor/MetricsCollector` 的口径（CPU 差分、内存扣掉 free / speculative / inactive、
/// 启动卷容量），但不依赖监控模块是否启用。只在卡片可见且岛展开时运行。
@MainActor
final class IslandSystemMetricsModel: ObservableObject {
    @Published private(set) var cpu: Double?
    @Published private(set) var memory: Double = 0
    @Published private(set) var disk: Double = 0
    @Published private(set) var storageUsed: Int64 = 0
    @Published private(set) var storageTotal: Int64 = 0

    private var timer: Timer?
    private var firstFire: DispatchWorkItem?
    private var isActive = false
    private var baselineTicks: UInt64 = 0
    private var baselineIdle: UInt64 = 0
    private var hasBaseline = false

    func setActive(_ active: Bool) {
        if active == isActive { return }
        isActive = active
        if active {
            start()
        } else {
            stop()
        }
    }

    private func start() {
        guard timer == nil else { return }
        hasBaseline = false
        cpu = nil
        if let ticks = Self.readCPUTicks() {
            baselineTicks = ticks.total
            baselineIdle = ticks.idle
            hasBaseline = true
        }
        readMemory()
        readDisk()
        // 基线刚采过，0.4 秒后再采一次就能得到第一份 CPU 读数，不用干等 2 秒
        let work = DispatchWorkItem { [weak self] in
            MainActor.assumeIsolated { self?.sample() }
        }
        firstFire = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.4, execute: work)
        let t = Timer(timeInterval: 2, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.sample() }
        }
        RunLoop.main.add(t, forMode: .common)
        timer = t
    }

    private func stop() {
        timer?.invalidate()
        timer = nil
        firstFire?.cancel()
        firstFire = nil
    }

    private func sample() {
        if let ticks = Self.readCPUTicks() {
            if hasBaseline, ticks.total > baselineTicks {
                let deltaTotal = ticks.total - baselineTicks
                let deltaIdle = ticks.idle > baselineIdle ? ticks.idle - baselineIdle : 0
                let usage = min(1, max(0, Double(deltaTotal - deltaIdle) / Double(deltaTotal)))
                if let old = cpu {
                    // 采样之间夹一下，数字不跳
                    cpu = old + (usage - old) * 0.6
                } else {
                    cpu = usage
                }
            }
            baselineTicks = ticks.total
            baselineIdle = ticks.idle
            hasBaseline = true
        }
        readMemory()
        readDisk()
    }

    private static func readCPUTicks() -> (total: UInt64, idle: UInt64)? {
        var load = host_cpu_load_info()
        let count = mach_msg_type_number_t(MemoryLayout<host_cpu_load_info>.size / MemoryLayout<integer_t>.size)
        var size = count
        let result = withUnsafeMutablePointer(to: &load) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                host_statistics(mach_host_self(), HOST_CPU_LOAD_INFO, $0, &size)
            }
        }
        guard result == KERN_SUCCESS else { return nil }
        let user = UInt64(load.cpu_ticks.0)
        let system = UInt64(load.cpu_ticks.1)
        let idle = UInt64(load.cpu_ticks.2)
        let nice = UInt64(load.cpu_ticks.3)
        return (user + system + idle + nice, idle)
    }

    private func readMemory() {
        let total = ProcessInfo.processInfo.physicalMemory
        guard total > 0 else {
            memory = 0
            return
        }
        var stats = vm_statistics64()
        var count = mach_msg_type_number_t(MemoryLayout<vm_statistics64_data_t>.size / MemoryLayout<integer_t>.size)
        let result = withUnsafeMutablePointer(to: &stats) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                host_statistics64(mach_host_self(), HOST_VM_INFO64, $0, &count)
            }
        }
        guard result == KERN_SUCCESS else { return }
        let page = Double(vm_kernel_page_size)
        let free = Double(stats.free_count) * page
        let speculative = Double(stats.speculative_count) * page
        let inactive = Double(stats.inactive_count) * page
        let used = max(0, Double(total) - free - speculative - inactive)
        memory = min(1, used / Double(total))
    }

    private func readDisk() {
        let keys: Set<URLResourceKey> = [.volumeTotalCapacityKey, .volumeAvailableCapacityForImportantUsageKey]
        guard let values = try? URL(fileURLWithPath: "/").resourceValues(forKeys: keys),
              let total = values.volumeTotalCapacity, total > 0,
              let freeValue = values.volumeAvailableCapacityForImportantUsage else { return }
        let free = Int64(freeValue)
        storageTotal = Int64(total)
        storageUsed = max(0, min(Int64(total), Int64(total) - free))
        disk = min(1, max(0, Double(storageUsed) / Double(total)))
    }
}
