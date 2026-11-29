import CryptoKit
import Foundation

/// 重复文件：一组内容完全相同的文件（全量哈希确认）
struct DuplicateFile: Identifiable, Hashable, Codable {
    var id: String { path }
    /// home 相对路径（CleanExecutor.recyclePaths 的口径）
    let path: String
    let sizeBytes: Int64
    let modifiedAt: Date
}

struct DuplicateGroup: Identifiable, Codable {
    let id = UUID()
    /// 按修改时间新 → 旧排序（最旧的排在后面，默认保留第一个）
    let files: [DuplicateFile]

    var sizeBytes: Int64 { files.first?.sizeBytes ?? 0 }
    /// 可释放量 = 单份大小 × 重复份数
    var wastedBytes: Int64 { sizeBytes * Int64(max(files.count - 1, 0)) }

    private enum CodingKeys: String, CodingKey { case files } // id 不参与序列化，解码时新生成
}

/// 重复文件扫描配置（目录 + 最小文件大小），持久化并在缓存校验时比对
struct DuplicateScanConfig: Codable, Equatable {
    /// home 相对扫描目录（用户可勾选）
    var roots: [String]
    /// 最小文件字节（过滤小文件噪声）
    var minSize: Int64

    static let `default` = DuplicateScanConfig(
        roots: ["Downloads", "Documents", "Desktop", "Movies"],
        minSize: 1024 * 1024
    )

    /// 可选目录全集（UI 勾选用）
    static let availableRoots = ["Downloads", "Documents", "Desktop", "Movies", "Pictures"]
}

/// 重复文件查找引擎：三级过滤（大小分组 → 头部哈希 → 全量 SHA256），
/// 只有全量哈希相同才认定为重复，绝不误删。
/// 结果缓存 12h：打开页面直接显示上次结果，重新扫描由用户点按钮。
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
    /// 当前结果的扫描时间（缓存恢复时为缓存时间）
    @Published private(set) var scannedAt: Date?

    private var scanTask: Task<Void, Never>?
    /// 当前这场扫描的票号：取消 / 重开之后，上一场迟到的进度回调凭它被丢弃
    private var scanTicket = UUID()
    private static let cacheKey = "scan.duplicates"
    /// 当前结果对应的扫描配置（清理后回写缓存时校验用）
    private var currentConfig: DuplicateScanConfig?

    private struct CachedResult: Codable {
        var config: DuplicateScanConfig
        var groups: [DuplicateGroup]
        var timedOut: Bool
    }

    func reset() {
        scanTask?.cancel()
        scanTask = nil
        scanTicket = UUID()
        phase = .idle
        groups = []
        wastedBytes = 0
        timedOut = false
        scannedAt = nil
        currentConfig = nil
    }

    /// 有效缓存恢复（配置一致才算命中；配置变了自动失效）
    @discardableResult
    func restoreIfAvailable(config: DuplicateScanConfig) -> Bool {
        guard case .idle = phase,
              let cached = ScanResultCache.shared.load(CachedResult.self, key: Self.cacheKey),
              cached.payload.config == config
        else { return false }
        groups = cached.payload.groups
        wastedBytes = cached.payload.groups.reduce(0) { $0 + $1.wastedBytes }
        timedOut = cached.payload.timedOut
        scannedAt = cached.savedAt
        currentConfig = cached.payload.config
        phase = .done
        return true
    }

    func startScan(config: DuplicateScanConfig) {
        scanTask?.cancel()
        groups = []
        wastedBytes = 0
        timedOut = false
        phase = .scanning("正在枚举文件")
        let effectiveConfig = normalized(config)
        currentConfig = effectiveConfig
        // 扫描直接跑在这一个 Task 里（不套 Task.detached）：扫描函数里的
        // Task.isCancelled 查的就是它，取消才传得到；进度回调带票号，
        // 取消之后迟到的那几拍不会把界面重新推回「扫描中」
        scanTask = Task { [weak self] in
            guard let self else { return }
            let ticket = UUID()
            self.scanTicket = ticket
            let result = await Self.scan(config: effectiveConfig) { step, wasted in
                Task { @MainActor [weak self] in
                    guard let self, self.scanTicket == ticket else { return }
                    self.phase = .scanning(step)
                    self.wastedBytes = wasted
                }
            }
            guard !Task.isCancelled, self.scanTicket == ticket else { return }
            self.groups = result.groups
            self.wastedBytes = result.groups.reduce(0) { $0 + $1.wastedBytes }
            self.timedOut = result.timedOut
            self.scannedAt = Date()
            self.phase = .done
            let cachePayload = CachedResult(
                config: effectiveConfig, groups: result.groups, timedOut: result.timedOut
            )
            Task.detached(priority: .utility) {
                ScanResultCache.shared.save(cachePayload, key: Self.cacheKey)
            }
        }
    }

    /// 清理后剔除已删文件；不足两份的组整体移除（并同步缓存）
    func applyCleanup(removedPaths: Set<String>) {
        var newGroups: [DuplicateGroup] = []
        for group in groups {
            let files = group.files.filter { !removedPaths.contains($0.path) }
            guard files.count > 1 else { continue }
            newGroups.append(DuplicateGroup(files: files))
        }
        groups = newGroups
        wastedBytes = newGroups.reduce(0) { $0 + $1.wastedBytes }
        if let config = currentConfig {
            ScanResultCache.shared.save(
                CachedResult(config: config, groups: newGroups, timedOut: timedOut),
                key: Self.cacheKey
            )
        }
    }

    /// 空目录剔除 + 排序（稳定缓存 key）
    private func normalized(_ config: DuplicateScanConfig) -> DuplicateScanConfig {
        var copy = config
        copy.roots = DuplicateScanConfig.availableRoots.filter { config.roots.contains($0) }
        if copy.roots.isEmpty { copy.roots = DuplicateScanConfig.default.roots }
        return copy
    }

    // MARK: - 扫描管线（后台执行）

    #if DEBUG
    /// 离线测试的注入点：把「家目录」指到临时目录
    nonisolated(unsafe) static var homeOverride: URL?
    #endif

    private enum Config {
        static let deadline: TimeInterval = 120
        /// 包管理器自管的目录：里面的"重复"不该由用户清理
        static let skippedComponents: Set<String> = ["node_modules", ".git", ".venv", "venv", "__pycache__"]
        static let headBytes = 64 * 1024
        static let chunkBytes = 4 * 1024 * 1024
    }

    nonisolated private static func scan(
        config: DuplicateScanConfig,
        progress: (String, Int64) -> Void
    ) async -> (groups: [DuplicateGroup], timedOut: Bool) {
        #if DEBUG
        let home = Self.homeOverride ?? FileManager.default.homeDirectoryForCurrentUser
        #else
        let home = FileManager.default.homeDirectoryForCurrentUser
        #endif
        let deadline = Date().addingTimeInterval(Config.deadline)
        var timedOut = false

        // ① 枚举 + 按大小分组（超时保留已枚举部分，继续后续阶段）
        progress("正在枚举文件", 0)
        var bySize: [Int64: [URL]] = [:]
        var totalFiles = 0
        for root in config.roots {
            let rootURL = home.appendingPathComponent(root)
            // 包（.app / .bundle / 照片图库 / .rtfd……）整体算一个文件、不深入：
            // 两个 app 里一模一样的资源文件不是「重复文件」，删掉哪个都会把 app 弄坏
            guard let enumerator = FileManager.default.enumerator(
                at: rootURL,
                includingPropertiesForKeys: [.fileSizeKey, .isRegularFileKey, .isPackageKey, .contentModificationDateKey],
                options: [.skipsHiddenFiles, .skipsPackageDescendants]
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
                    Int64(size) >= config.minSize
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
        guard let handle = try? FileHandle(forReadingFrom: url) else { return nil }
        defer { try? handle.close() }
        guard let data = try? handle.read(upToCount: Config.headBytes), !data.isEmpty else { return nil }
        return SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }

    /// 全量 SHA256（分块流式，避免大文件整读进内存）。
    /// 读到一半出错必须放弃：把读到的半截内容拿去哈希，另一个文件碰巧也在
    /// 同一位置读失败就会被判成「内容完全相同」
    nonisolated private static func fullHash(_ url: URL) async -> String? {
        guard let handle = try? FileHandle(forReadingFrom: url) else { return nil }
        defer { try? handle.close() }
        var hasher = SHA256()
        while true {
            let chunk: Data
            do {
                chunk = try handle.read(upToCount: Config.chunkBytes) ?? Data()
            } catch {
                return nil
            }
            if chunk.isEmpty { break } // EOF
            if Task.isCancelled { return nil }
            hasher.update(data: chunk)
        }
        return hasher.finalize().map { String(format: "%02x", $0) }.joined()
    }
}
