import AppKit
import Foundation

/// 扫描参数（供 nonisolated 静态函数使用的常量）
private enum CleanScanConfig {
    /// 大文件阈值：100MB
    static let largeFileThreshold: Int64 = 100 * 1024 * 1024
    /// 大文件扫描的时间预算
    static let largeFileScanTimeout: TimeInterval = 30
}

/// 智能扫描引擎：白名单式路径扫描（安全铁律①——只扫明确安全的标准类别，绝不推测）。
/// 全部在后台线程执行，进度经 MainActor 发布。
@MainActor
final class CleanScanner: ObservableObject {
    enum Phase: Equatable {
        case idle
        case scanning(String) // 当前扫描的类别
        case done
    }

    @Published private(set) var phase: Phase = .idle
    @Published private(set) var findings: [CleanFinding] = []
    /// 扫描进行中累计发现的可回收字节（进度页实时跳动）
    @Published private(set) var foundBytes: Int64 = 0

    private var scanTask: Task<Void, Never>?

    /// 回到起始态：清理完成后要让 mainArea 的 .idle 分支渲染结果页
    ///（phase / findings 都是 private(set)，视图侧无法自行复位）
    func reset() {
        scanTask?.cancel()
        scanTask = nil
        phase = .idle
        findings = []
        foundBytes = 0
    }

    /// 扫描范围（nil = 全部类别）
    func startScan(categories: [CleanCategory]? = nil) {
        scanTask?.cancel()
        findings = []
        foundBytes = 0
        let ordered = categories.flatMap { selected in
            CleanCategory.allCases.filter { selected.contains($0) }
        } ?? CleanCategory.allCases
        phase = .scanning(ordered.first?.rawValue ?? CleanCategory.systemJunk.rawValue)

        scanTask = Task { [weak self] in
            guard let self else { return }
            var results: [CleanFinding] = []

            for category in ordered {
                await MainActor.run { self.phase = .scanning(category.rawValue) }
                let items = await Task.detached(priority: .userInitiated) {
                    await Self.scanCategory(category)
                }.value
                results.append(contentsOf: items)
                if Task.isCancelled { return }
                let categoryBytes = items.reduce(0) { $0 + $1.sizeBytes }
                await MainActor.run { self.foundBytes += categoryBytes }
            }

            // 按类别排序、每类内按大小降序
            let order: [CleanCategory: Int] = Dictionary(
                uniqueKeysWithValues: CleanCategory.allCases.enumerated().map { ($1, $0) }
            )
            findings = results.sorted {
                let (ca, cb) = (order[$0.category] ?? 0, order[$1.category] ?? 0)
                return ca == cb ? $0.sizeBytes > $1.sizeBytes : ca < cb
            }
            phase = .done
        }
    }

    // MARK: - 各类别扫描（后台执行）

    nonisolated private static func scanCategory(_ category: CleanCategory) async -> [CleanFinding] {
        switch category {
        case .systemJunk: return await scanSystemJunk()
        case .devJunk: return await scanDevJunk()
        case .trash: return scanTrash()
        case .largeFiles: return await scanLargeFiles()
        }
    }

    // 系统垃圾：~/Library/Caches 与 ~/Library/Logs 的各子项
    nonisolated private static func scanSystemJunk() async -> [CleanFinding] {
        var findings: [CleanFinding] = []
        let home = FileManager.default.homeDirectoryForCurrentUser
        for directory in ["Library/Caches", "Library/Logs"] {
            let base = home.appendingPathComponent(directory)
            guard let children = try? FileManager.default.contentsOfDirectory(
                at: base,
                includingPropertiesForKeys: [.isDirectoryKey]
            ) else { continue }
            // 并行计算各子项大小
            await withTaskGroup(of: (String, Int64)?.self) { group in
                for child in children {
                    // 排除自身数据目录
                    guard child.lastPathComponent != "iMac" else { continue }
                    group.addTask {
                        let size = await directorySize(child)
                        return size > 0 ? (child.lastPathComponent, size) : nil
                    }
                }
                for await result in group {
                    if let (name, size) = result {
                        findings.append(
                            CleanFinding(
                                category: .systemJunk,
                                title: name,
                                path: "\(directory)/\(name)",
                                sizeBytes: size
                            )
                        )
                    }
                }
            }
        }
        return findings
    }

    // 开发垃圾：固定白名单路径
    nonisolated private static func scanDevJunk() async -> [CleanFinding] {
        let home = FileManager.default.homeDirectoryForCurrentUser
        // (标题, 相对路径)
        let targets: [(String, String)] = [
            ("Xcode 构建缓存 DerivedData", "Library/Developer/Xcode/DerivedData"),
            ("iOS 设备支持文件", "Library/Developer/Xcode/iOS DeviceSupport"),
            ("模拟器缓存", "Library/Developer/CoreSimulator/Caches"),
            ("模拟器设备（旧系统版本）", "Library/Developer/CoreSimulator/Devices"),
            ("Homebrew 缓存", "Library/Caches/Homebrew"),
            ("npm 缓存", ".npm"),
            ("pnpm store", "Library/pnpm/store"),
            ("pip 缓存", "Library/Caches/pip"),
            ("uv 缓存", "Library/Caches/uv"),
            ("Go module 缓存", "go/pkg/mod"),
        ]

        var findings: [CleanFinding] = []
        await withTaskGroup(of: (String, String, Int64)?.self) { group in
            for (title, relative) in targets {
                let url = home.appendingPathComponent(relative)
                guard FileManager.default.fileExists(atPath: url.path) else { continue }
                group.addTask {
                    let size = await directorySize(url)
                    return size > 0 ? (title, relative, size) : nil
                }
            }
            for await result in group {
                if let (title, relative, size) = result {
                    findings.append(
                        CleanFinding(
                            category: .devJunk,
                            title: title,
                            path: relative,
                            sizeBytes: size
                        )
                    )
                }
            }
        }
        return findings
    }

    // 废纸篓：~/.Trash 各项（需要全盘访问权限，无权限时返回空）
    nonisolated private static func scanTrash() -> [CleanFinding] {
        let trash = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".Trash")
        guard let children = try? FileManager.default.contentsOfDirectory(
            at: trash,
            includingPropertiesForKeys: [.isDirectoryKey, .fileSizeKey]
        ) else { return [] }

        return children.compactMap { url in
            let size = (try? url.resourceValues(forKeys: [.fileSizeKey]))?.fileSize ?? 0
            let total = size > 0 ? Int64(size) : ((try? directorySizeSync(url)) ?? 0)
            guard total > 0 else { return nil }
            return CleanFinding(
                category: .trash,
                title: url.lastPathComponent,
                path: "~/.Trash/\(url.lastPathComponent)",
                sizeBytes: total
            )
        }
    }

    // 大文件：用户常用目录 >100MB 的文件（限时保护）
    nonisolated private static func scanLargeFiles() async -> [CleanFinding] {
        let home = FileManager.default.homeDirectoryForCurrentUser
        let scanRoots = ["Downloads", "Documents", "Desktop", "Movies"]
        let deadline = Date().addingTimeInterval(CleanScanConfig.largeFileScanTimeout)
        var findings: [CleanFinding] = []

        await withTaskGroup(of: [CleanFinding]?.self) { group in
            for root in scanRoots {
                let url = home.appendingPathComponent(root)
                guard FileManager.default.fileExists(atPath: url.path) else { continue }
                group.addTask {
                    scanLargeFiles(in: url, deadline: deadline)
                }
            }
            for await result in group {
                findings.append(contentsOf: result ?? [])
            }
        }
        return findings.sorted { $0.sizeBytes > $1.sizeBytes }
    }

    nonisolated private static func scanLargeFiles(in root: URL, deadline: Date) -> [CleanFinding]? {
        var findings: [CleanFinding] = []
        let enumerator = FileManager.default.enumerator(
            at: root,
            includingPropertiesForKeys: [.fileSizeKey, .isRegularFileKey],
            options: [.skipsHiddenFiles, .skipsPackageDescendants]
        )
        while let url = enumerator?.nextObject() as? URL {
            if Date() > deadline { return findings } // 超时保护：返回已扫描部分
            guard let values = try? url.resourceValues(forKeys: [.fileSizeKey, .isRegularFileKey]),
                  values.isRegularFile == true,
                  let size = values.fileSize,
                  Int64(size) > CleanScanConfig.largeFileThreshold
            else { continue }
            findings.append(
                CleanFinding(
                    category: .largeFiles,
                    title: url.lastPathComponent,
                    path: "~/" + root.lastPathComponent + "/" + url.path.dropFirst(root.path.count + 1),
                    sizeBytes: Int64(size)
                )
            )
        }
        return findings
    }

    // MARK: - 尺寸计算

    nonisolated private static func directorySize(_ url: URL) async -> Int64 {
        await withCheckedContinuation { continuation in
            DispatchQueue.global(qos: .utility).async {
                continuation.resume(returning: directorySizeSync(url))
            }
        }
    }

    nonisolated private static func directorySizeSync(_ url: URL) -> Int64 {
        var isDirectory: ObjCBool = false
        guard FileManager.default.fileExists(atPath: url.path, isDirectory: &isDirectory) else { return 0 }
        if !isDirectory.boolValue {
            return Int64((try? url.resourceValues(forKeys: [.fileSizeKey]))?.fileSize ?? 0)
        }
        guard let enumerator = FileManager.default.enumerator(
            at: url,
            includingPropertiesForKeys: [.fileSizeKey, .isRegularFileKey],
            options: [.skipsHiddenFiles]
        ) else { return 0 }

        var total: Int64 = 0
        for case let fileURL as URL in enumerator {
            if let values = try? fileURL.resourceValues(forKeys: [.fileSizeKey, .isRegularFileKey]),
               values.isRegularFile == true,
               let size = values.fileSize {
                total += Int64(size)
            }
        }
        return total
    }
}
