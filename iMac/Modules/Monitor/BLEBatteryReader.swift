import CoreBluetooth
import Foundation
import IOKit

/// 蓝牙电量增强读取（二期）：
/// 1) BLE 标准电池服务 180F/2A19（retrieveConnectedPeripherals 免地址映射，覆盖支持的 BLE 外设）
/// 2) /Library/Preferences/com.apple.Bluetooth.plist 的 DeviceCache（Atoll 同源兜底，
///    AirPods 的左/右/仓电量；需全盘访问，无权限时优雅跳过）
@MainActor
final class BLEBatteryReader: NSObject, ObservableObject {
    static let shared = BLEBatteryReader()

    @Published private(set) var reading = false

    private var central: CBCentralManager?
    private var completion: (([String: Int]) -> Void)?
    private var pending: [CBPeripheral] = []
    private var results: [String: Int] = [:]
    private var timeoutWork: DispatchWorkItem?

    private static let batteryService = CBUUID(string: "180F")
    private static let batteryCharacteristic = CBUUID(string: "2A19")

    private override init() {
        super.init()
    }

    /// 触发一次 BLE 电量读取（受 IOBluetooth 影响，不宜频繁调用）
    func fetch() async -> [String: Int] {
        guard !reading else { return [:] }
        reading = true
        defer { reading = false }

        return await withCheckedContinuation { (continuation: CheckedContinuation<[String: Int], Never>) in
            let central = CBCentralManager(delegate: self, queue: nil)
            self.central = central
            self.results = [:]
            self.pending = []
            self.completion = { devices in
                continuation.resume(returning: devices)
            }

            // 超时兜底（8s）
            let work = DispatchWorkItem { [weak self] in
                Task { @MainActor in
                    self?.finish()
                }
            }
            timeoutWork = work
            DispatchQueue.main.asyncAfter(deadline: .now() + 8, execute: work)
            _ = central.state // 触发状态加载
        }
    }

    private func start() {
        guard let central, central.state == .poweredOn else {
            finish() // 状态未就绪/无权限：空结果
            return
        }
        let connected = central.retrieveConnectedPeripherals(withServices: [Self.batteryService])
        guard !connected.isEmpty else {
            finish()
            return
        }
        pending = connected
        connected.forEach { central.connect($0) }
    }

    private func finish() {
        timeoutWork?.cancel()
        timeoutWork = nil
        central = nil
        completion?(results)
        completion = nil
        pending = []
    }

    private func markFinished(_ peripheral: CBPeripheral) {
        pending.removeAll { $0.identifier == peripheral.identifier }
        if pending.isEmpty {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { [weak self] in
                self?.finish()
            }
        }
    }
}

// MARK: - CBCentralManagerDelegate / CBPeripheralDelegate

extension BLEBatteryReader: CBCentralManagerDelegate, CBPeripheralDelegate {
    nonisolated func centralManagerDidUpdateState(_ central: CBCentralManager) {
        Task { @MainActor in
            guard self.central === central else { return }
            self.start()
        }
    }

    nonisolated func centralManager(
        _ central: CBCentralManager,
        didConnect peripheral: CBPeripheral
    ) {
        Task { @MainActor in
            peripheral.delegate = self
            peripheral.discoverServices([Self.batteryService])
        }
    }

    nonisolated func centralManager(
        _ central: CBCentralManager,
        didFailToConnect peripheral: CBPeripheral,
        error: Error?
    ) {
        Task { @MainActor in
            self.markFinished(peripheral)
        }
    }

    nonisolated func centralManager(
        _ central: CBCentralManager,
        didDisconnectPeripheral peripheral: CBPeripheral,
        error: Error?
    ) {
        Task { @MainActor in
            self.markFinished(peripheral)
        }
    }

    nonisolated func peripheral(
        _ peripheral: CBPeripheral,
        didDiscoverServices error: Error?
    ) {
        Task { @MainActor in
            guard let service = peripheral.services?.first(where: { $0.uuid == Self.batteryService }) else {
                self.markFinished(peripheral)
                return
            }
            peripheral.discoverCharacteristics([Self.batteryCharacteristic], for: service)
        }
    }

    nonisolated func peripheral(
        _ peripheral: CBPeripheral,
        didDiscoverCharacteristicsFor service: CBService,
        error: Error?
    ) {
        Task { @MainActor in
            guard let characteristic = service.characteristics?.first(where: { $0.uuid == Self.batteryCharacteristic }) else {
                self.markFinished(peripheral)
                return
            }
            peripheral.readValue(for: characteristic)
        }
    }

    nonisolated func peripheral(
        _ peripheral: CBPeripheral,
        didUpdateValueFor characteristic: CBCharacteristic,
        error: Error?
    ) {
        Task { @MainActor in
            defer { self.markFinished(peripheral) }
            guard error == nil,
                  let data = characteristic.value, let level = data.first,
                  (1...100).contains(Int(level))
            else { return }
            let name = peripheral.name ?? "BLE 设备"
            self.results[name] = Int(level)
        }
    }
}

// MARK: - Bluetooth plist 兜底（AirPods 左/右/仓）

enum BluetoothPrefsBatteryReader {
    /// 读取系统蓝牙缓存的电量（需全盘访问；无权限返回空）
    static func batteries() -> [String: Int] {
        let path = "/Library/Preferences/com.apple.Bluetooth.plist"
        guard let dict = NSDictionary(contentsOfFile: path) as? [String: Any],
              let deviceCache = dict["DeviceCache"] as? [String: Any]
        else {
            // 无权限或无数据
            return Dictionary<String, Int>()
        }

        var results: [String: Int] = [:]
        for (address, value) in deviceCache {
            guard let info = value as? [String: Any] else { continue }
            let name = (info["Name"] as? String) ?? address

            // AirPods：左/右/仓
            if let left = info["BatteryPercentLeft"] as? Int {
                results["\(name) 左"] = left
            }
            if let right = info["BatteryPercentRight"] as? Int {
                results["\(name) 右"] = right
            }
            if let batteryCase = info["BatteryPercentCase"] as? Int, batteryCase > 0 {
                results["\(name) 仓"] = batteryCase
            }
            // 通用单值
            if let single = info["BatteryPercent"] as? Int, single > 0,
               results["\(name) 左"] == nil, results["\(name) 右"] == nil {
                results[name] = single
            }
        }
        return results
    }
}
