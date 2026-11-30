import Foundation
import IOBluetooth

/// 蓝牙设备数据调度器（与 MetricsCollector 同构的自适应轮询）：
/// - 常驻后台 30s 轮询（设备枚举 + 系统配件电源 + plist 电量一起读）——数据始终保活，无缓存概念；
/// - 面板打开 → 立即读一次 + 切换 2s 高频（连接状态即时反映，"耳机连上没显示"不回退）；
/// - 面板关闭 → 回到 30s。
/// 数据源是 IOBluetooth 内存查询 + 两个轻量读取，2s 一次成本可忽略。
@MainActor
final class BluetoothStore: ObservableObject {
    static let shared = BluetoothStore()

    @Published private(set) var devices: [BluetoothDeviceInfo] = []
    @Published private(set) var prefsBatteries: [String: Int] = [:]
    /// 系统配件电源快照（控制中心同源；单电池设备的电量以它为准，见 BluetoothBatteryReader）
    @Published private(set) var accessories: [BluetoothBatteryReader.Accessory] = []
    @Published private(set) var updatedAt: Date?

    private static let backgroundInterval: TimeInterval = 30
    private static let panelInterval: TimeInterval = 2

    private var backgroundTimer: Timer?
    private var panelTimer: Timer?
    private var pollRunning = false

    private init() {}

    /// 模块启用即启动后台轮询（立即读一次）
    func startBackground() {
        poll()
        guard backgroundTimer == nil else { return }
        let timer = Timer(timeInterval: Self.backgroundInterval, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.poll() }
        }
        RunLoop.main.add(timer, forMode: .common)
        backgroundTimer = timer
    }

    /// 面板可见性切换：打开 → 立即读 + 2s 高频；关闭 → 回到后台 30s
    func setPanelOpen(_ open: Bool) {
        if open {
            poll()
            guard panelTimer == nil else { return }
            let timer = Timer(timeInterval: Self.panelInterval, repeats: true) { [weak self] _ in
                Task { @MainActor in self?.poll() }
            }
            RunLoop.main.add(timer, forMode: .common)
            panelTimer = timer
        } else {
            panelTimer?.invalidate()
            panelTimer = nil
        }
    }

    /// 手动刷新（详情页按钮）：立即读一次
    func refreshNow() {
        poll()
    }

    /// 模块停用：停掉全部轮询
    func shutdown() {
        backgroundTimer?.invalidate(); backgroundTimer = nil
        panelTimer?.invalidate(); panelTimer = nil
    }

    /// 一次完整读取：设备枚举 + 配件电源 + plist 电量（后台线程，进行中防重入）
    private func poll() {
        guard !pollRunning else { return }
        pollRunning = true
        Task {
            let (snapshot, prefs, accessorySnapshot) = await Task.detached(priority: .utility) {
                let devices = (IOBluetoothDevice.pairedDevices() as? [IOBluetoothDevice] ?? [])
                    .map { BluetoothDeviceInfo(device: $0) }
                return (
                    devices,
                    BluetoothPrefsBatteryReader.batteries(),
                    BluetoothBatteryReader.accessoryBatteries()
                )
            }.value
            devices = snapshot
            if !prefs.isEmpty { prefsBatteries = prefs }
            accessories = accessorySnapshot
            updatedAt = Date()
            pollRunning = false
        }
    }
}
