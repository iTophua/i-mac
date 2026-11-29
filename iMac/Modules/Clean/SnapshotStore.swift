import Foundation

/// 本地 Time Machine 快照：列出（tmutil listlocalsnapshots）与清理
/// （删除需要管理员权限，经 osascript 提权执行）。
@MainActor
final class SnapshotStore: ObservableObject {
    struct Snapshot: Identifiable, Equatable, Codable {
        var id: String { name }
        /// 完整快照名（com.apple.TimeMachine.2026-10-20-123456.local）
        let name: String
        /// 解析出的快照时间
        let date: Date?
    }

    @Published private(set) var snapshots: [Snapshot] = []
    @Published private(set) var isLoading = false
    @Published private(set) var isDeleting = false
    /// 当前列表的读取时间（缓存恢复时为缓存时间）
    @Published private(set) var loadedAt: Date?
    /// tmutil 不可用（极端精简系统）时为 false，页面显示不可用提示
    @Published private(set) var supported = true
    @Published var lastError: String?

    private static let cacheKey = "scan.snapshots"

    /// 有缓存（含已过期）直接显示，绝不自动重扫；force = true 跳过缓存走 tmutil（手动刷新）
    func load(force: Bool = false) {
        guard !isLoading else { return }
        if !force,
           let cached = ScanResultCache.shared.loadIgnoringTTL([Snapshot].self, key: Self.cacheKey) {
            snapshots = cached.payload
            loadedAt = cached.savedAt
            return
        }
        isLoading = true
        lastError = nil
        Task {
            let (names, error) = await Task.detached(priority: .userInitiated) {
                Self.listLocalSnapshots()
            }.value
            self.supported = error != "unsupported"
            self.lastError = error == "unsupported" ? nil : error
            self.snapshots = names
            self.loadedAt = Date()
            self.isLoading = false
            if error != "unsupported", error == nil {
                ScanResultCache.shared.save(names, key: Self.cacheKey)
            }
        }
    }

    /// 删除全部本地快照（每条 tmutil deletelocalsnapshots，一次管理员授权）。
    /// 返回成功删除的数量。
    func deleteAll() async -> Int {
        guard !snapshots.isEmpty, !isDeleting else { return 0 }
        isDeleting = true
        lastError = nil
        defer { isDeleting = false }

        let stamps = snapshots.map(\.name)
        let (deletedCount, error) = await Task.detached(priority: .userInitiated) {
            Self.deleteSnapshots(stamps: stamps)
        }.value
        lastError = error
        // 重新拉取剩余快照（删除后必走 tmutil，不用缓存）并更新缓存
        let (names, _) = await Task.detached(priority: .userInitiated) {
            Self.listLocalSnapshots()
        }.value
        snapshots = names
        loadedAt = Date()
        ScanResultCache.shared.save(names, key: Self.cacheKey)
        // 删除期间系统可能新建快照导致计数倒挂，钳到 0
        return max(deletedCount, 0)
    }

    // MARK: - tmutil 封装（后台执行）

    /// 解析 tmutil listlocalsnapshots / 的输出；返回 (快照名, 错误)
    nonisolated private static func listLocalSnapshots() -> ([Snapshot], String?) {
        guard FileManager.default.fileExists(atPath: "/usr/bin/tmutil") else {
            return ([], "unsupported")
        }
        guard let output = runCommand("/usr/bin/tmutil", ["listlocalsnapshots", "/"]) else {
            return ([], "无法读取快照列表")
        }
        return (parseSnapshotList(output), nil)
    }

    /// 解析 tmutil listlocalsnapshots 的输出。只认
    /// `com.apple.TimeMachine.yyyy-MM-dd-HHMMSS.local` 这一种形状：
    /// 快照名随后会原样拼进管理员权限的 shell 命令行，别的一概不收
    nonisolated static func parseSnapshotList(_ output: String, now: Date = Date()) -> [Snapshot] {
        let formatter = DateFormatter()
        formatter.dateFormat = "yyyy-MM-dd-HHmmss"
        formatter.locale = Locale(identifier: "en_US_POSIX")
        var result: [Snapshot] = []
        for line in output.split(separator: "\n") {
            let name = line.trimmingCharacters(in: .whitespaces)
            guard name.range(
                of: #"^com\.apple\.TimeMachine\.\d{4}-\d{2}-\d{2}-\d{6}\.local$"#,
                options: .regularExpression
            ) != nil else { continue }
            let stamp = name
                .replacingOccurrences(of: "com.apple.TimeMachine.", with: "")
                .replacingOccurrences(of: ".local", with: "")
            result.append(Snapshot(name: name, date: formatter.date(from: stamp)))
        }
        return result.sorted { ($0.date ?? .distantPast) > ($1.date ?? .distantPast) }
    }

    /// 提权删除快照（单次管理员授权，串行执行全部 deletelocalsnapshots）
    nonisolated private static func deleteSnapshots(stamps: [String]) -> (Int, String?) {
        let commands = stamps.map { "tmutil deletelocalsnapshots \($0)" }.joined(separator: "; ")
        // osascript 的 shell 命令经 /bin/sh -c 执行，双引号转义即可；
        // with prompt 让授权弹窗说明来意
        let script = "do shell script \"\(commands.replacingOccurrences(of: "\"", with: "\\\""))\" "
            + "with administrator privileges with prompt \"iMac 清理 Time Machine 本地快照\""
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/osascript")
        process.arguments = ["-e", script]
        let errorPipe = Pipe()
        process.standardOutput = Pipe()
        process.standardError = errorPipe
        do {
            try process.run()
            process.waitUntilExit()
        } catch {
            return (0, "无法启动提权删除（\(error.localizedDescription)）")
        }
        guard process.terminationStatus == 0 else {
            let message = String(
                data: errorPipe.fileHandleForReading.readDataToEndOfFile(),
                encoding: .utf8
            )?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            if message.contains("User canceled") || message.contains("-128") {
                return (0, nil) // 用户取消授权，不算错误
            }
            return (0, "删除失败：\(message.isEmpty ? "未知错误" : message)")
        }
        // 逐条验证：再列一次，数还剩几个
        let (remaining, _) = listLocalSnapshots()
        return (stamps.count - remaining.count, nil)
    }

    nonisolated private static func runCommand(_ launchPath: String, _ arguments: [String]) -> String? {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: launchPath)
        process.arguments = arguments
        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = Pipe()
        do {
            try process.run()
            process.waitUntilExit()
        } catch { return nil }
        guard process.terminationStatus == 0 else { return nil }
        return String(data: pipe.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8)
    }
}
