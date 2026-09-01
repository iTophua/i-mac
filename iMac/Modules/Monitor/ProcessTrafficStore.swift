import Foundation

/// 按进程网络流量：解析 nettop（-L 1 累计值）两次采样差分得到速率。
/// 仅在网络子面板可见时采样（10s 间隔），空闲零开销。
@MainActor
final class ProcessTrafficStore: ObservableObject {
    struct Entry: Identifiable, Equatable {
        var id: String { name }
        let name: String
        let downBytesPerSec: Double
        let upBytesPerSec: Double
        let cumulativeBytes: Int64
    }

    @Published private(set) var entries: [Entry] = []

    private var lastCumulative: [String: (inBytes: Int64, outBytes: Int64, time: Date)] = [:]
    private var lastSampled: [String: (inBytes: Int64, outBytes: Int64)] = [:]
    private var timer: Timer?

    func startSampling() {
        guard timer == nil else { return }
        sample()
        let t = Timer(timeInterval: 10, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.sample() }
        }
        RunLoop.main.add(t, forMode: .common)
        timer = t
    }

    func stopSampling() {
        timer?.invalidate()
        timer = nil
    }

    private func sample() {
        Task.detached(priority: .utility) {
            let parsed = Self.parseNettop()
            await MainActor.run { [weak self] in
                self?.apply(cumulative: parsed)
            }
        }
    }

    private func apply(cumulative: [(name: String, inBytes: Int64, outBytes: Int64)]) {
        let now = Date()
        var results: [Entry] = []

        for item in cumulative {
            let total = item.inBytes + item.outBytes
            if let previous = lastCumulative[item.name] {
                let elapsed = max(1, now.timeIntervalSince(previous.time))
                let downDelta = max(0, item.inBytes - previous.inBytes)
                let upDelta = max(0, item.outBytes - previous.outBytes)
                // 有速率活动或累计可观才展示
                if downDelta + upDelta > 0 || total > 1_000_000 {
                    results.append(
                        Entry(
                            name: item.name,
                            downBytesPerSec: Double(downDelta) / elapsed,
                            upBytesPerSec: Double(upDelta) / elapsed,
                            cumulativeBytes: total
                        )
                    )
                }
            } else {
                // 首次采样：只有累计值
                results.append(
                    Entry(
                        name: item.name,
                        downBytesPerSec: 0,
                        upBytesPerSec: 0,
                        cumulativeBytes: total
                    )
                )
            }
            lastCumulative[item.name] = (item.inBytes, item.outBytes, now)
        }

        // 清理已退出进程
        let liveNames = Set(cumulative.map(\.name))
        lastCumulative = lastCumulative.filter { liveNames.contains($0.key) }

        // 排序：当前速率优先，其次累计
        entries = results
            .sorted {
                let activityA = $0.downBytesPerSec + $0.upBytesPerSec
                let activityB = $1.downBytesPerSec + $1.upBytesPerSec
                return activityA == activityB ? $0.cumulativeBytes > $1.cumulativeBytes : activityA > activityB
            }
            .prefix(8)
            .map { $0 }
    }

    // MARK: - nettop 解析（后台线程）

    /// nettop -P -L 1 -x -J bytes_in,bytes_out
    /// 输出 CSV：`"进程名",入字节,出字节`（首行表头，同名进程可能多行需聚合）
    nonisolated private static func parseNettop() -> [(name: String, inBytes: Int64, outBytes: Int64)] {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/nettop")
        process.arguments = ["-P", "-L", "1", "-x", "-J", "bytes_in,bytes_out"]
        process.standardError = FileHandle.nullDevice

        let pipe = Pipe()
        process.standardOutput = pipe
        do {
            try process.run()
        } catch {
            return []
        }
        // nettop 需要 1-2 秒采样时间
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        guard process.terminationStatus == 0 else { return [] }
        guard let output = String(data: data, encoding: .utf8) else { return [] }

        var aggregated: [String: (inBytes: Int64, outBytes: Int64)] = [:]
        for line in output.split(separator: "\n").dropFirst() {
            // CSV：`"name",in,out`
            let columns = line.split(separator: ",", omittingEmptySubsequences: false)
            guard columns.count >= 3 else { continue }
            var rawName = columns[0].trimmingCharacters(in: CharacterSet(charactersIn: "\" "))
            // 剥离 pid 后缀（如 "Chrome.1234" → "Chrome"）
            rawName = rawName.replacingOccurrences(
                of: "\\.[0-9]+$", with: "", options: .regularExpression
            )
            guard !rawName.isEmpty, rawName.lowercased() != "process", rawName.lowercased() != "bytes_in" else { continue }
            // 过滤 helper 子进程后缀（如 "Chrome Helper (Renderer)"→"Chrome Helper"）
            let name = rawName.contains(" Helper") ? String(rawName.split(separator: " (").first ?? Substring(rawName)) : rawName
            guard let inBytes = Int64(columns[1].trimmingCharacters(in: .whitespaces)),
                  let outBytes = Int64(columns[2].trimmingCharacters(in: .whitespaces))
            else { continue }
            let existing = aggregated[name] ?? (0, 0)
            aggregated[name] = (existing.0 + inBytes, existing.1 + outBytes)
        }
        return aggregated.map { (name: $0.key, inBytes: $0.value.0, outBytes: $0.value.1) }
    }
}
