import Foundation
import IOBluetooth

/// 蓝牙设备快照缓存（与清理中心"打开即显结果"同一原则）：
/// - 面板打开直接读上次快照，不再空帧等异步回填；
/// - 设备枚举（IOBluetooth 内存查询，便宜）随面板心跳保持新鲜——
///   新连上的耳机要立刻出现，这是"连接后没显示"修复的根基，不能缓存死；
/// - /Library/Preferences plist 的 AirPods 类电量（磁盘读 + 需全盘访问）
///   节流 5 分钟；详情页刷新按钮 force 重读。
@MainActor
final class BluetoothStore: ObservableObject {
    static let shared = BluetoothStore()

    @Published private(set) var devices: [BluetoothDeviceInfo] = []
    @Published private(set) var prefsBatteries: [String: Int] = [:]
    @Published private(set) var devicesUpdatedAt: Date?
    @Published private(set) var prefsUpdatedAt: Date?

    private static let prefsRefreshInterval: TimeInterval = 5 * 60
    private var prefsTaskRunning = false

    private init() {}

    /// IOBluetooth 已配对设备枚举（后台线程；面板打开与心跳时调用）
    func refreshDevices() {
        Task {
            let snapshot = await Task.detached(priority: .utility) {
                (IOBluetoothDevice.pairedDevices() as? [IOBluetoothDevice] ?? [])
                    .map { BluetoothDeviceInfo(device: $0) }
            }.value
            devices = snapshot
            devicesUpdatedAt = Date()
        }
    }

    /// plist 电量读取：节流 5 分钟；force = true 立即重读（手动刷新按钮）
    func refreshPrefs(force: Bool = false) {
        if !force, let last = prefsUpdatedAt,
           Date().timeIntervalSince(last) < Self.prefsRefreshInterval { return }
        guard !prefsTaskRunning else { return }
        prefsTaskRunning = true
        Task {
            let prefs = await Task.detached(priority: .utility) {
                BluetoothPrefsBatteryReader.batteries()
            }.value
            if !prefs.isEmpty { prefsBatteries = prefs }
            prefsUpdatedAt = Date()
            prefsTaskRunning = false
        }
    }
}
