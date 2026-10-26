import CryptoKit
import Foundation

/// 重复文件：一组内容完全相同的文件（全量哈希确认）
struct DuplicateFile: Identifiable, Hashable {
    var id: String { path }
    /// home 相对路径（CleanExecutor.recyclePaths 的口径）
    let path: String
    let sizeBytes: Int64
    let modifiedAt: Date
}

struct DuplicateGroup: Identifiable {
    let id = UUID()
    /// 按修改时间新 → 旧排序（最旧的排在后面，默认保留第一个）
    let files: [DuplicateFile]

    var sizeBytes: Int64 { files.first?.sizeBytes ?? 0 }
    /// 可释放量 = 单份大小 × 重复份数
    var wastedBytes: Int64 { sizeBytes * Int64(max(files.count - 1, 0)) }
}

/// 重复文件查找引擎：三级过滤（大小分组 → 头部哈希 → 全量 SHA256），
/// 只有全量哈希相同才认定为重复，绝不误删。
@MainActor
final class DuplicateFinder: ObservableObject {
    enum Phase: Equatable {
        case idle
        case scanning(String)
        case done
    }

    @Published private(set) var phase: Phase = .idle
    @Published private(set) var groups: [DuplicateGroup] = []
    @Published private(set) var wastedBytes: Int64 = 0
    /// 超时/未扫完：结果是部分的，视图须提示"可能不全"而不是"没有重复"
    @Published private(set) var timedOut = false

    private var scanTask: Task<Void, Never>?

    func reset() {
        scanTask?.cancel()
        scanTask = nil
        phase = .idle
        groups = []
        wastedBytes = 0
        timedOut = false
    }

    func startScan() {
        scanTask?.cancel()
        groups = []
        wastedBytes = 0
        timedOut = false
        phase = .scanning("正在枚举文件")
        scanTask = Task { [weak self] in
            let result = await Task.detached(priority: .userInitiated) {
                await Self.scan { step, wasted in
                    Task { @MainActor in
                        self?.phase = .scanning(step)
                        self?.wastedBytes = wasted
                    }
                }
            }.value
            guard !Task.isCancelled else { return }
            self?.groups = result.groups
            self?.wastedBytes = result.groups.reduce(0) { $0 + $1.wastedBytes }
            self?.timedOut = result.timedOut
            self?.phase = .done
        }
    }

    /// 清理后剔除已删文件；不足两份的组整体移除
    func applyCleanup(removedPaths: Set<String>) {
        var newGroups: [DuplicateGroup] = []
        for group in groups {
            let files = group.files.filter { !removedPaths.contains($0.path) }
            guard files.count > 1 else { continue }
            newGroups.append(DuplicateGroup(files: files))
        }
        groups = newGroups
        wastedBytes = newGroups.reduce(0) { $0 + $1.wastedBytes }
    }

    // MARK: - 扫描管线（后台执行）

    private enum Config {
        static let minSize: Int64 = 1024 * 1024 // 1MB 以下不查
        static let deadline: TimeInterval = 120
        static let scanRoots = ["Downloads", "Documents", "Desktop", "Movies"]
        /// 包管理器自管的目录：里面的"重复"不该由用户清理
        static let skippedComponents: Set<String> = ["node_modules", ".git", ".venv", "venv", "__pycache__"]
        static let headBytes = 64 * 1024
        static let chunkBytes = 4 * 1024 * 1024
    }

    nonisolated private static func scan(progress: (String, Int64) -> Void) async -> (groups: [DuplicateGroup], timedOut: Bool) {
        let home = FileManager.default.homeDirectoryForCurrentUser
        let deadline = Date().addingTimeInterval(Config.deadline)
        var timedOut = false

        // ① 枚举 + 按大小分组（超时保留已枚举部分，继续后续阶段）
        progress("正在枚举文件", 0)
        var bySize: [Int64: [URL]] = [:]
        var totalFiles = 0
        for root in Config.scanRoots {
            let rootURL = home.appendingPathComponent(root)
            guard let enumerator = FileManager.default.enumerator(
                at: rootURL,
                includingPropertiesForKeys: [.fileSizeKey, .isRegularFileKey, .isPackageKey, .contentModificationDateKey],
                options: [.skipsHiddenFiles]
            ) else { continue }
            while let url = enumerator.nextObject() as? URL {
                if Task.isCancelled { return ([], false) }
                if Date() > deadline {
                    timedOut = true
                    break
                }
                guard let values = try? url.resourceValues(
                    forKeys: [.fileSizeKey, .isRegularFileKey, .isPackageKey]
                ),
                    values.isRegularFile == true,
                    values.isPackage != true,
                    let size = values.fileSize,
                    Int64(size) >= Config.minSize
                else { continue }
                // 跳过包管理器目录（组件级排除，路径任何一段命中即跳过）
                let components = url.pathComponents
                guard !components.contains(where: { Config.skippedComponents.contains($0) }) else { continue }
                bySize[Int64(size), default: []].append(url)
                totalFiles += 1
                if totalFiles % 2000 == 0 { progress("正在枚举文件（\(totalFiles) 个）", 0) }
            }
            if timedOut { break }
        }
        let sizeCandidates = bySize.values.filter { $0.count > 1 }
        guard !sizeCandidates.isEmpty else { return ([], timedOut) }

        // ② 头部哈希（64KB）：同大小的文件先粗筛
        progress("正在比对文件头（\(sizeCandidates.count) 组候选）", 0)
        var byHead: [String: [(url: URL, size: Int64)]] = [:]
        for (size, group) in bySize where group.count > 1 {
            if Task.isCancelled { return ([], false) }
            if Date() > deadline {
                timedOut = true
                break
            }
            for url in group {
                if let hash = await headHash(url) {
                    byHead[hash, default: []].append((url, size))
                }
            }
        }
        let headCandidates = byHead.values.filter { $0.count > 1 }

        // ③ 全量 SHA256：头部相同才逐字节确认
        var confirmed: [[DuplicateFile]] = []
        var confirmedWasted: Int64 = 0
        for (index, group) in headCandidates.enumerated() {
            if Task.isCancelled { return ([], false) }
            if Date() > deadline {
                timedOut = true
                break
            }
            progress("正在校验内容（第 \(index + 1)/\(headCandidates.count) 组）", confirmedWasted)
            var byFull: [String: [DuplicateFile]] = [:]
            for entry in group {
                guard let hash = await fullHash(entry.url) else { continue }
                let modified = (try? entry.url.resourceValues(
                    forKeys: [.contentModificationDateKey]
                ))?.contentModificationDate ?? Date.distantPast
                byFull[hash, default: []].append(
                    DuplicateFile(
                        path: relativePath(entry.url, home: home),
                        sizeBytes: entry.size,
                        modifiedAt: modified
                    )
                )
            }
            for duplicates in byFull.values where duplicates.count > 1 {
                let sorted = duplicates.sorted { $0.modifiedAt > $1.modifiedAt } // 新 → 旧
                confirmed.append(sorted)
                confirmedWasted += sorted.first!.sizeBytes * Int64(sorted.count - 1)
            }
        }
        progress("校验完成", confirmedWasted)
        let groups = confirmed
            .map { DuplicateGroup(files: $0) }
            .sorted { $0.wastedBytes > $1.wastedBytes }
        return (groups, timedOut)
    }

    nonisolated private static func relativePath(_ url: URL, home: URL) -> String {
        let path = url.path
        guard path.hasPrefix(home.path + "/") else { return path }
        return String(path.dropFirst(home.path.count + 1))
    }

    /// 头部 64KB 哈希（快速粗筛）
    nonisolated private static func headHash(_ url: URL) async -> String? {
        await Task.detached(priority: .userInitiated) {
            guard let handle = try? FileHandle(forReadingFrom: url) else { return nil }
            defer { try? handle.close() }
            guard let data = try? handle.read(upToCount: Config.headBytes), !data.isEmpty else { return nil }
            return SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
        }.value
    }

    /// 全量 SHA256（分块流式，避免大文件整读进内存）
    nonisolated private static func fullHash(_ url: URL) async -> String? {
        await Task.detached(priority: .userInitiated) {
            guard let handle = try? FileHandle(forReadingFrom: url) else { return nil }
            defer { try? handle.close() }
            var hasher = SHA256()
            while let chunk = try? handle.read(upToCount: Config.chunkBytes), !chunk.isEmpty {
                hasher.update(data: chunk)
            }
            return hasher.finalize().map { String(format: "%02x", $0) }.joined()
        }.value
    }
}
