import Foundation

/// SMC 传感器读取：CPU/GPU 温度与风扇转速（Apple Silicon 各代 key 候选 + Intel 兜底，
/// Atoll CPUSensorCollector 同源 key 表）。数值 <110°C 合理性过滤。
enum SMCSensors {
    /// CPU 温度 key（按代际顺序尝试，同机只有本代 key 有效）
    static let cpuTemperatureKeys = [
        // M3/M4/M5：P 核群传感器
        "Te05", "Te09", "Te0H", "Te0S",
        // M1/M2：温度传感器
        "Tp09", "Tp0T", "Tp01", "Tp05", "Tp0D", "Tp0X", "Tp0b",
        "Tp1h", "Tp1t", "Tp1p", "Tp1l",
        // Intel
        "TC0P", "TC0E", "TC0F", "TC0H", "TC0D",
    ]

    static let sanityLimit = 110.0

    struct FanReading: Equatable {
        let index: Int
        let rpm: Int
    }

    /// CPU 温度（°C）；无有效传感器返回 nil
    static func cpuTemperature() -> Double? {
        let smc = SMC.shared
        let cached = smc.getValue
        for key in cpuTemperatureKeys {
            if let value = cached(key), value > 0, value < sanityLimit {
                return value
            }
        }
        return nil
    }

    /// 风扇列表（台式机/Intel 笔记本；Apple Silicon 笔记本亦有）
    static func fans() -> [FanReading] {
        let smc = SMC.shared
        guard let count = smc.getValue("FNum"), count > 0 else { return [] }
        var fans: [FanReading] = []
        let fanCount = min(Int(count), 10)
        for index in 0..<fanCount {
            // 实际转速 key：F0Ac、F1Ac…（FPE2 编码，SMC.getValue 已处理）
            guard let rpm = smc.getValue("F\(index)Ac"), rpm > 0 else { continue }
            fans.append(FanReading(index: index, rpm: Int(rpm)))
        }
        return fans
    }
}
