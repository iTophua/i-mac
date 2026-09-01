import AppKit
import Foundation

/// 清理执行器（安全铁律②③：一律进废纸篓可反悔；仅执行用户勾选的明细）。
/// 废纸篓条目本身直接移除（"清空废纸篓"语义，已是删除状态）。
enum CleanExecutor {
    /// 清理所选条目，返回执行结果
    static func clean(_ findings: [CleanFinding]) async -> CleanResult {
        var result = CleanResult()
        let home = FileManager.default.homeDirectoryForCurrentUser

        // 分组：废纸篓条目直接删，其余进废纸篓
        let trashItems = findings.filter(\.isTrashItem)
        let recycleItems = findings.filter { !$0.isTrashItem }

        // 1. 进废纸篓（NSWorkspace.recycle，可反悔）
        if !recycleItems.isEmpty {
            let urls = recycleItems.map { home.appendingPathComponent($0.path) }
            let (recycled, failed) = await recycle(urls)
            for finding in recycleItems {
                if failed.contains(where: { $0.path == finding.path }) {
                    result.failedCount += 1
                } else {
                    result.deletedCount += 1
                    result.freedBytes += finding.sizeBytes
                }
            }
            _ = recycled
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

        return result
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

    // MARK: - 内部

    private static func recycle(_ urls: [URL]) async -> (recycled: [URL], failed: [URL]) {
        await withCheckedContinuation { (continuation: CheckedContinuation<(recycled: [URL], failed: [URL]), Never>) in
            NSWorkspace.shared.recycle(urls) { (recycled: [URL: URL], error: (any Error)?) in
                let userInfo: [String: Any] = (error as? NSError)?.userInfo ?? [:]
                // NSWorkspaceRecycledOperationURLsKey 未桥接为 Swift 常量，其值即常量名
                let failedURLs: [URL] = (userInfo["NSWorkspaceRecycledOperationURLsKey"] as? [URL]) ?? []
                let failed: [URL] = urls.filter { url in
                    failedURLs.contains { $0.path == url.path }
                }
                continuation.resume(returning: (recycled: Array(recycled.keys), failed: failed))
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
