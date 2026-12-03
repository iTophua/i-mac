import Darwin
import Foundation
import IOKit

// MARK: - 监控中心：进程附加读数

/// 每个进程组的附加读数（键是 ProcessEntry.appKey）。线程 / 磁盘不是每个
/// 进程都读得到：root 进程的任务信息普通用户拿不到，对应字段为 nil
struct ProcessExtras: Equatable {
    /// 组内线程数合计；一组都读不到为 nil
    var threads: Int?
    /// 主进程的登录名
    var user: String
    /// 磁盘读写速率（字节/秒）与进程启动以来累计；只有本用户进程读得到
    var diskReadPerSec: Double?
    var diskWritePerSec: Double?
    var diskReadBytes: UInt64?
    var diskWriteBytes: UInt64?
}

/// 一轮全量进程采样（未截断）+ 附加读数，监控中心用
struct ProcessCensus: Equatable {
    var groups: [ProcessEntry]
    var extras: [String: ProcessExtras]

    static let empty = ProcessCensus(groups: [], extras: [:])
}

/// 进程的累计磁盘读写
struct ProcessDiskBytes: Equatable {
    var read: UInt64
    var written: UInt64
}

/// 进程的累计收发字节（nettop）
struct ProcessNetBytes: Equatable {
    var received: Int64
    var sent: Int64
}

// MARK: - 附加读数采集（全部只读）

/// 监控中心的附加读数采集。都是只读的系统查询，不碰任何进程的状态。
///
/// 普通权限的边界（2026-12-03 在 macOS 27.2.1 上实测，985 个进程）：
/// `proc_pidinfo` / `proc_pid_rusage` 只对本用户的进程有结果（639 个全有），
/// root 进程（launchd / WindowServer / kernel_task…346 个）全部拿不到——
/// 线程数、常驻内存改由 ps 兜底，磁盘读写没有替代来源，如实留空
enum ProcessDetailReader {
    /// 每进程线程数：`ps -M` 每个线程一行，按 pid 计数（root 进程也在内）。
    /// 一次 fork ≈ 40ms，只在监控中心页可见时每 4s 跑一次。
    ///
    /// 注意 `-M` 不认 `-o`：固定输出 USER PID TT %CPU STAT PRI STIME UTIME
    /// COMMAND，同一进程第 2 行起 USER 留白。所以每行取「后一个 token 不是
    /// 纯数字的第一个纯数字 token」当 pid——PID 后面紧跟的 TT（?? / ttys001）
    /// 从不是纯数字，而 USER 万一是数字 uid，它后面跟的才是 PID
    nonisolated static func threadCounts() -> [Int32: Int] {
        guard let output = run("/bin/ps", ["-axwwwM"]) else { return [:] }
        var counts: [Int32: Int] = [:]
        for line in output.split(separator: "\n") {
            let tokens = line.split(whereSeparator: \.isWhitespace)
            for (index, token) in tokens.enumerated() where token.allSatisfy(\.isNumber) {
                if index + 1 < tokens.count, tokens[index + 1].allSatisfy(\.isNumber) { continue }
                if let pid = Int32(token) {
                    counts[pid, default: 0] += 1
                }
                break
            }
        }
        return counts
    }

    /// 每进程累计磁盘读写（proc_pid_rusage）：只有本用户进程会出现在结果里
    nonisolated static func diskBytes(pids: [Int32]) -> [Int32: ProcessDiskBytes] {
        var result: [Int32: ProcessDiskBytes] = [:]
        for pid in pids {
            var info = rusage_info_v4()
            let status = withUnsafeMutablePointer(to: &info) {
                $0.withMemoryRebound(to: rusage_info_t?.self, capacity: 1) {
                    proc_pid_rusage(pid, RUSAGE_INFO_V4, $0)
                }
            }
            guard status == 0 else { continue }
            result[pid] = ProcessDiskBytes(
                read: info.ri_diskio_bytesread,
                written: info.ri_diskio_byteswritten
            )
        }
        return result
    }

    /// 每进程累计收发字节（nettop，固定要 1–6 秒才返回）。输出每行
    /// `进程名.pid,入,出,`——进程名被截成十几个字符，只认 pid。
    /// 没有网络活动的进程不会出现
    nonisolated static func networkBytes() -> [Int32: ProcessNetBytes] {
        guard let output = run(
            "/usr/bin/nettop", ["-P", "-L", "1", "-x", "-J", "bytes_in,bytes_out"]
        ) else { return [:] }
        var result: [Int32: ProcessNetBytes] = [:]
        for line in output.split(separator: "\n") {
            let columns = line.split(separator: ",", omittingEmptySubsequences: false)
            guard columns.count >= 3,
                  let dot = columns[0].lastIndex(of: "."),
                  let pid = Int32(columns[0][columns[0].index(after: dot)...].trimmingCharacters(in: .whitespaces)),
                  let received = Int64(columns[1].trimmingCharacters(in: CharacterSet(charactersIn: "\" "))),
                  let sent = Int64(columns[2].trimmingCharacters(in: .whitespaces))
            else { continue }
            result[pid] = ProcessNetBytes(received: received, sent: sent)
        }
        return result
    }

    /// GPU 利用率（0–1）：IOAccelerator 的 PerformanceStatistics，没有则为 nil
    nonisolated static func gpuUtilization() -> Double? {
        // IOServiceMatching 的字典由 IOServiceGetMatchingServices 消费，这里不释放
        var iterator: io_iterator_t = 0
        guard IOServiceGetMatchingServices(
            kIOMainPortDefault, IOServiceMatching("IOAccelerator"), &iterator
        ) == KERN_SUCCESS, iterator != 0 else { return nil }
        defer { IOObjectRelease(iterator) }

        while true {
            let service = IOIteratorNext(iterator)
            guard service != 0 else { return nil }
            defer { IOObjectRelease(service) }
            guard
                let raw = IORegistryEntryCreateCFProperty(
                    service, "PerformanceStatistics" as CFString, kCFAllocatorDefault, 0
                )?.takeRetainedValue(),
                let stats = raw as? [String: Any]
            else { continue }
            let value = stats["Device Utilization %"]
            if let number = value as? NSNumber, number.doubleValue >= 0 {
                return min(1, number.doubleValue / 100)
            }
        }
    }

    /// 全部块存储驱动器的累计读写字节（系统磁盘活动）。实测对 300MB 写入
    /// 计 314MB，多层驱动器之间没有重复计数
    nonisolated static func storageBytes() -> ProcessDiskBytes? {
        var iterator: io_iterator_t = 0
        guard IOServiceGetMatchingServices(
            kIOMainPortDefault, IOServiceMatching("IOBlockStorageDriver"), &iterator
        ) == KERN_SUCCESS, iterator != 0 else { return nil }
        defer { IOObjectRelease(iterator) }

        var read: UInt64 = 0
        var written: UInt64 = 0
        var found = false
        while true {
            let service = IOIteratorNext(iterator)
            guard service != 0 else { break }
            defer { IOObjectRelease(service) }
            guard
                let raw = IORegistryEntryCreateCFProperty(
                    service, "Statistics" as CFString, kCFAllocatorDefault, 0
                )?.takeRetainedValue(),
                let stats = raw as? [String: Any],
                let readBytes = stats["Bytes (Read)"] as? NSNumber,
                let writtenBytes = stats["Bytes (Write)"] as? NSNumber
            else { continue }
            read += readBytes.uint64Value
            written += writtenBytes.uint64Value
            found = true
        }
        return found ? ProcessDiskBytes(read: read, written: written) : nil
    }

    /// 跑一个命令拿全部输出（stdout）。ps / nettop 的输出远小于管道缓冲，
    /// 但仍然先读到 EOF 再等退出——顺序反了在输出超过 64KB 时会双方互等
    nonisolated private static func run(_ executable: String, _ arguments: [String]) -> String? {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: executable)
        process.arguments = arguments
        var environment = ProcessInfo.processInfo.environment
        environment["LC_CTYPE"] = "UTF-8"
        process.environment = environment
        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = FileHandle.nullDevice
        guard (try? process.run()) != nil else { return nil }
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        guard process.terminationStatus == 0 else { return nil }
        return String(data: data, encoding: .utf8)
    }
}

// MARK: - 监控中心行模型

/// 监控中心表里的一行：进程组 + 附加读数 + 网络速率
struct ProcessRow: Identifiable, Hashable {
    let entry: ProcessEntry
    var threads: Int?
    var user: String
    var diskReadPerSec: Double?
    var diskWritePerSec: Double?
    var diskReadBytes: UInt64?
    var diskWriteBytes: UInt64?
    var netInPerSec: Double?
    var netOutPerSec: Double?
    var netReceived: Int64?
    var netSent: Int64?

    var id: String { entry.id }
    /// iMac 自己的进程组
    var isSelf: Bool { entry.bundlePath == Bundle.main.bundlePath }
}
