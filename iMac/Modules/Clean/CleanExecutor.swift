import AppKit
import Foundation

/// 清理来源（历史记录区分手动 / 每周自动）
enum CleanSource: String {
    case manual = "手动"
    case auto = "自动"
}

/// 清理执行器（安全铁律②③：一律进废纸篓可反悔；仅执行用户勾选的明细）。
/// 废纸篓条目本身直接移除（"清空废纸篓"语义，已是删除状态）。
/// 聚合条目（extraPaths 非空，如旧运行时模拟器）按实际目标逐个进废纸篓。
enum CleanExecutor {
    /// 清理所选条目，返回执行结果（并写入清理历史）
    static func clean(_ findings: [CleanFinding], source: CleanSource = .manual) async -> CleanResult {
        var result = CleanResult()
        let home = FileManager.default.homeDirectoryForCurrentUser

        // 分组：废纸篓条目直接删，其余进废纸篓
        let trashItems = findings.filter(\.isTrashItem)
        let recycleItems = findings.filter { !$0.isTrashItem }

        // 1. 进废纸篓（NSWorkspace.recycle，可反悔）
        if !recycleItems.isEmpty {
            // 每条 finding 的实际删除目标：extraPaths 优先（聚合条目），否则自身 path
            var urls: [URL] = []
            var owners: [UUID] = [] // 目标 URL → 所属 finding
            var findingsByID: [UUID: CleanFinding] = [:]
            for finding in recycleItems {
                findingsByID[finding.id] = finding
                let targets = finding.extraPaths.isEmpty ? [finding.path] : finding.extraPaths
                for path in targets {
                    urls.append(home.appendingPathComponent(path))
                    owners.append(finding.id)
                }
            }
            let failedURLs = await recycleURLs(urls)
            // 目标全部成功进废纸篓的条目才算成功
            var failedIDs = Set<UUID>()
            for (url, id) in zip(urls, owners) where failedURLs.contains(url.path) {
                failedIDs.insert(id)
            }
            for (url, id) in zip(urls, owners) {
                guard !failedURLs.contains(url.path),
                      let finding = findingsByID[id] else { continue }
                result.deletedCount += 1
                result.freedBytes += perTargetBytes(finding, url)
            }
            result.failedCount += failedIDs.count
        }

        // 2. 清空废纸篓条目（已在废纸篓中，直接移除）
        for finding in trashItems {
            let url = home.appendingPathComponent(".Trash/\(finding.title)")
            do {
                try FileManager.default.removeItem(at: url)
                result.deletedCount += 1
                result.freedBytes += finding.sizeBytes
            } catch {
                result.failedCount += 1
            }
        }

        recordHistory(result, findings: findings, source: source)
        return result
    }

    /// 聚合条目按目标均摊字节（extraPaths 按目录均分，普通条目即自身大小）
    private static func perTargetBytes(_ finding: CleanFinding, _ url: URL) -> Int64 {
        if finding.extraPaths.isEmpty { return finding.sizeBytes }
        return finding.sizeBytes / Int64(finding.extraPaths.count)
    }

    private static func recordHistory(
        _ result: CleanResult,
        findings: [CleanFinding],
        source: CleanSource
    ) {
        guard result.freedBytes > 0 || result.deletedCount > 0 else { return }
        var breakdown: [String: Int64] = [:]
        for finding in findings where finding.category.isCleanable {
            breakdown[finding.category.rawValue, default: 0] += finding.sizeBytes
        }
        let entry = CleanHistoryRecord(
            date: Date(),
            freedBytes: result.freedBytes,
            deletedCount: result.deletedCount,
            failedCount: result.failedCount,
            isAuto: source == .auto,
            breakdown: breakdown
        )
        Task { @MainActor in
            CleanHistoryStore.shared.record(entry)
        }
    }

    /// 废纸篓当前总大小
    static func trashSize() -> Int64 {
        let trash = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".Trash")
        guard let children = try? FileManager.default.contentsOfDirectory(
            at: trash,
            includingPropertiesForKeys: [.isDirectoryKey, .fileSizeKey]
        ) else { return 0 }
        var total: Int64 = 0
        for url in children {
            if let size = (try? url.resourceValues(forKeys: [.fileSizeKey]))?.fileSize, size > 0 {
                total += Int64(size)
            } else {
                total += (try? url.resourceValues(forKeys: [.isDirectoryKey]))?.isDirectory == true
                    ? directorySizeSync(url)
                    : 0
            }
        }
        return total
    }

    /// 清空整个废纸篓（菜单快捷入口）
    static func emptyTrash() async -> CleanResult {
        let trash = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".Trash")
        guard let children = try? FileManager.default.contentsOfDirectory(
            at: trash,
            includingPropertiesForKeys: nil
        ) else { return CleanResult() }

        var result = CleanResult()
        for url in children {
            do {
                try FileManager.default.removeItem(at: url)
                result.deletedCount += 1
            } catch {
                result.failedCount += 1
            }
        }
        return result
    }

    /// 回收任意 home 相对路径（重复文件页等复用），返回失败的相对路径集合
    static func recyclePaths(_ paths: [String]) async -> Set<String> {
        let home = FileManager.default.homeDirectoryForCurrentUser
        let urlByPath = Dictionary(
            uniqueKeysWithValues: paths.map { ($0, home.appendingPathComponent($0).path) }
        )
        let failedAbsolute = await recycleURLs(urlByPath.values.map { URL(fileURLWithPath: $0) })
        return Set(paths.filter { failedAbsolute.contains(urlByPath[$0] ?? "") })
    }

    // MARK: - 内部

    /// 批量进废纸篓，返回失败的完整路径集合
    private static func recycleURLs(_ urls: [URL]) async -> Set<String> {
        await withCheckedContinuation { (continuation: CheckedContinuation<Set<String>, Never>) in
            NSWorkspace.shared.recycle(urls) { (_: [URL: URL], error: (any Error)?) in
                let userInfo: [String: Any] = (error as? NSError)?.userInfo ?? [:]
                // NSWorkspaceRecycledOperationURLsKey 未桥接为 Swift 常量，其值即常量名
                let failedURLs: [URL] = (userInfo["NSWorkspaceRecycledOperationURLsKey"] as? [URL]) ?? []
                continuation.resume(returning: Set(failedURLs.map(\.path)))
            }
        }
    }

    private static func directorySizeSync(_ url: URL) -> Int64 {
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
