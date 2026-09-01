import Foundation
import IOKit

/// 蓝牙外设电量读取：
/// HID 类设备（Magic 键盘/鼠标/触控板等）经 IORegistry 的
/// AppleDeviceManagementHIDEventService 读取 BatteryPercent（无需权限，稳定）。
/// AirPods 等 BLE 音频设备的 GATT 主动读取在后续版本接入。
enum BluetoothBatteryReader {
    struct Reading: Equatable {
        let name: String
        let percent: Int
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
