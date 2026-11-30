import Foundation
import IOKit
import IOKit.ps

/// 蓝牙外设电量读取：
/// 1) HID 类设备（Magic 键盘/鼠标/触控板等）经 IORegistry 的
///    AppleDeviceManagementHIDEventService 读取 BatteryPercent（无需权限，稳定）。
/// 2) 系统发布的「配件电源」（accessoryBatteries）：`pmset -g accps` 列出的那份，
///    控制中心显示的蓝牙设备电量就是它。单电池设备的电量以它为准——IOBluetooth 的
///    batteryPercentSingle 在常驻进程里不可靠（实测第三方耳机：电量一变，进程里的
///    读数就成了 0，而新进程读到的仍是对的）。
/// AirPods 等 BLE 音频设备的 GATT 主动读取在后续版本接入。
enum BluetoothBatteryReader {
    struct Reading: Equatable {
        let name: String
        let percent: Int
    }

    /// 配件电源里的一个电量条目
    struct Accessory: Equatable {
        let name: String
        let percent: Int
        /// Apple 设备是蓝牙地址，其它设备是系统生成的标识
        let identifier: String?
    }

    static func batteries() -> [Reading] {
        var readings: [Reading] = []
        let serviceClasses = [
            "AppleDeviceManagementHIDEventService",
            "IOHIDDevice", // 部分设备挂在通用 HID 下
        ]

        for serviceClass in serviceClasses {
            guard let matching = IOServiceMatching(serviceClass) else { continue }
            var iterator: io_iterator_t = 0
            guard IOServiceGetMatchingServices(kIOMainPortDefault, matching, &iterator) == kIOReturnSuccess else {
                continue
            }
            defer { IOObjectRelease(iterator) }

            var service: io_object_t
            repeat {
                service = IOIteratorNext(iterator)
                guard service != 0 else { break }
                defer { IOObjectRelease(service) }

                guard let percent = intProperty(service, "BatteryPercent"),
                      percent > 0, percent <= 100
                else { continue }

                let name = stringProperty(service, "Product")
                    ?? stringProperty(service, "USB Product Name")
                    ?? "蓝牙设备"
                // 去重（同名设备只保留一个）
                if !readings.contains(where: { $0.name == name }) {
                    readings.append(Reading(name: name, percent: percent))
                }
            } while service != 0
        }
        return readings
    }

    /// 配件电源条目（只含在场的）。`IOPSCopyPowerSourcesByType` 没有公开头文件
    ///（pmset -g accps 传的参数就是 4 = 配件）：符号找不到时返回空，不影响其它读取
    static func accessoryBatteries() -> [Accessory] {
        typealias CopyByType = @convention(c) (Int32) -> Unmanaged<CFArray>?
        guard let handle = dlopen(nil, RTLD_LAZY),
              let symbol = dlsym(handle, "IOPSCopyPowerSourcesByType"),
              let entries = unsafeBitCast(symbol, to: CopyByType.self)(4)?.takeRetainedValue()
                  as? [[String: Any]]
        else { return [] }
        return entries.compactMap(Accessory.init(entry:))
    }

    /// 配件电源条目对应的是哪台蓝牙设备：地址不分大小写优先，其次是不分大小写的名称
    static func accessory(
        _ accessories: [Accessory], forAddress address: String, name: String?
    ) -> Accessory? {
        let address = address.lowercased()
        if !address.isEmpty,
           let byAddress = accessories.first(where: { $0.identifier?.lowercased() == address }) {
            return byAddress
        }
        guard let name = name?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased(),
              !name.isEmpty else { return nil }
        return accessories.first { $0.name.lowercased() == name }
    }

    private static func intProperty(_ service: io_object_t, _ key: String) -> Int? {
        guard let value = IORegistryEntryCreateCFProperty(
            service, key as CFString, kCFAllocatorDefault, 0
        )?.takeRetainedValue() else { return nil }
        if let number = value as? Int {
            return number
        }
        if let number = value as? NSNumber {
            return number.intValue
        }
        return nil
    }

    private static func stringProperty(_ service: io_object_t, _ key: String) -> String? {
        guard let value = IORegistryEntryCreateCFProperty(
            service, key as CFString, kCFAllocatorDefault, 0
        )?.takeRetainedValue() as? String else { return nil }
        return value
    }
}

extension BluetoothBatteryReader.Accessory {
    /// 一条配件电源记录：只在场的才算，容量按 Max Capacity 归一到百分比
    init?(entry: [String: Any]) {
        guard (entry["Type"] as? String) == "Accessory Source",
              (entry["Is Present"] as? NSNumber)?.intValue ?? 1 != 0,
              let current = (entry["Current Capacity"] as? NSNumber)?.doubleValue,
              let name = (entry["Name"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines),
              !name.isEmpty
        else { return nil }
        let maxCapacity = (entry["Max Capacity"] as? NSNumber)?.doubleValue ?? 100
        guard maxCapacity > 0 else { return nil }
        self.name = name
        self.percent = min(100, max(0, Int((current / maxCapacity * 100).rounded())))
        identifier = entry["Accessory Identifier"] as? String
    }
}
