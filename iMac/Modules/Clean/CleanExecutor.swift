import AppKit
import Foundation

/// 清理来源（历史记录区分手动 / 每周自动）
enum CleanSource: String {
    case manual = "手动"
    case auto = "自动"
}

/// 「移入废纸篓」的唯一出口（清理执行器、卸载器共用）。
///
/// 按 SDK 头文件的约定：回调里的 newURLs 只包含**成功**移入的文件，
/// 移不动的（没权限、已不存在、路径不对）不在其中——失败集合只能
/// 「传入的减去成功的」这样算。以前代码从 error.userInfo 里读一个
/// 未公开的键当失败列表，那个键在这代系统上根本不存在，于是失败的
/// 目标全被算成「已清理」。
enum TrashRecycler {
    struct Outcome {
        /// 成功移入废纸篓的（保持传入顺序）
        var recycled: [URL] = []
        /// 没能移入废纸篓的
        var failed: [URL] = []
        var error: Error?
    }

    /// 离线测试的注入点：换成不碰真实废纸篓的桩
    nonisolated(unsafe) static var override: (([URL]) async -> Outcome)?

    static func recycle(_ urls: [URL]) async -> Outcome {
        // 同一目标出现两次会让计数翻倍
        var seen = Set<String>()
        let unique = urls.filter { seen.insert($0.path).inserted }
        guard !unique.isEmpty else { return Outcome() }
        if let override {
            return await override(unique)
        }
        return await withCheckedContinuation { continuation in
            NSWorkspace.shared.recycle(unique) { newURLs, error in
                let recycledPaths = Set(newURLs.keys.map(\.path))
                continuation.resume(returning: Outcome(
                    recycled: unique.filter { recycledPaths.contains($0.path) },
                    failed: unique.filter { !recycledPaths.contains($0.path) },
                    error: error
                ))
            }
        }
    }
}

/// 清理执行器（安全铁律②③：一律进废纸篓可反悔；仅执行用户勾选的明细）。
/// 废纸篓条目本身直接移除（"清空废纸篓"语义，已是删除状态）。
/// 聚合条目（extraPaths 非空，如旧运行时模拟器）按实际目标逐个进废纸篓。
enum CleanExecutor {
    private struct Target {
        let url: URL
        let finding: CleanFinding
    }

    /// 清理所选条目，返回执行结果（并写入清理历史）
    static func clean(_ findings: [CleanFinding], source: CleanSource = .manual) async -> CleanResult {
        var result = CleanResult()
        var handledIDs = Set<UUID>()

        // 1. 进废纸篓（可反悔）
        let recycleItems = findings.filter { !$0.isTrashItem }
        if !recycleItems.isEmpty {
            // 每条 finding 的实际删除目标：extraPaths 优先（聚合条目），否则自身 path；
            // 解析不了的目标（绝对路径 / 空路径 / 越出家目录）不猜，直接计失败。
            // 同一个路径被两条 finding 指到时只送一次、也只算一份
            var unresolvableIDs = Set<UUID>()
            var targetsByPath: [String: Target] = [:]
            var order: [String] = []
            for finding in recycleItems {
                let paths = finding.extraPaths.isEmpty ? [finding.path] : finding.extraPaths
                let resolved = paths.compactMap { resolveURL(for: $0) }
                if resolved.count != paths.count { unresolvableIDs.insert(finding.id) }
                for url in resolved where targetsByPath[url.path] == nil {
                    targetsByPath[url.path] = Target(url: url, finding: finding)
                    order.append(url.path)
                }
            }
            let targets = order.map { targetsByPath[$0]! }

            // 嵌套目标（容器和容器里的缓存同时被勾选）：祖先进废纸篓后子路径
            // 就不存在了，不再单独送——先送顶层，子目标跟着祖先的成败走
            let allPaths = Set(order)
            let removedPaths = await recycleRespectingNesting(targets, allPaths: allPaths)

            for target in targets where removedPaths.contains(target.url.path) {
                result.deletedCount += 1
                // 随祖先一起走的嵌套目标，字节已经算在祖先里；祖先没移动、
                // 这个目标是自己移走的，照常计
                if !hasRemovedAncestor(target.url, allPaths: allPaths, removed: removedPaths) {
                    result.freedBytes += perTargetBytes(target.finding)
                }
            }
            for finding in recycleItems {
                let paths = finding.extraPaths.isEmpty ? [finding.path] : finding.extraPaths
                let own = paths.compactMap { resolveURL(for: $0)?.path }
                if unresolvableIDs.contains(finding.id) || own.contains(where: { !removedPaths.contains($0) }) {
                    result.failedCount += 1
                } else {
                    handledIDs.insert(finding.id)
                }
            }
        }

        // 2. 废纸篓条目（已在废纸篓中，直接移除）
        for finding in findings where finding.isTrashItem {
            guard let url = trashItemURL(for: finding) else {
                result.failedCount += 1
                continue
            }
            do {
                try FileManager.default.removeItem(at: url)
                result.deletedCount += 1
                result.freedBytes += finding.sizeBytes
                handledIDs.insert(finding.id)
            } catch {
                result.failedCount += 1
            }
        }

        recordHistory(result, findings: findings.filter { handledIDs.contains($0.id) }, source: source)
        return result
    }

    /// 顶层目标一批送；嵌套目标按路径由浅到深，祖先已移走就随祖先算成功，
    /// 祖先没移走才自己再试一次。返回最终不在原处的路径
    private static func recycleRespectingNesting(_ targets: [Target], allPaths: Set<String>) async -> Set<String> {
        var removed = Set<String>()
        let topLevel = targets.filter { ancestor(of: $0.url, in: allPaths) == nil }
        let outcome = await TrashRecycler.recycle(topLevel.map(\.url))
        removed.formUnion(outcome.recycled.map(\.path))

        let nested = targets
            .filter { ancestor(of: $0.url, in: allPaths) != nil }
            .sorted { $0.url.pathComponents.count < $1.url.pathComponents.count }
        for target in nested {
            if hasRemovedAncestor(target.url, allPaths: allPaths, removed: removed) {
                removed.insert(target.url.path)
                continue
            }
            let retry = await TrashRecycler.recycle([target.url])
            if retry.recycled.contains(where: { $0.path == target.url.path }) {
                removed.insert(target.url.path)
            }
        }
        return removed
    }

    /// url 在目标集合里最近的祖先
    private static func ancestor(of url: URL, in paths: Set<String>) -> String? {
        var current = url.deletingLastPathComponent()
        let home = Self.home.path
        while current.path.count > home.count {
            if paths.contains(current.path) { return current.path }
            current = current.deletingLastPathComponent()
        }
        return nil
    }

    /// 祖先（含更上层）是否已经进废纸篓
    private static func hasRemovedAncestor(_ url: URL, allPaths: Set<String>, removed: Set<String>) -> Bool {
        guard let parent = ancestor(of: url, in: allPaths) else { return false }
        if removed.contains(parent) { return true }
        return hasRemovedAncestor(URL(fileURLWithPath: parent), allPaths: allPaths, removed: removed)
    }

    /// 聚合条目按目标均摊字节（extraPaths 按份均分，普通条目即自身大小）
    private static func perTargetBytes(_ finding: CleanFinding) -> Int64 {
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

    // MARK: - 路径

    /// 把扫描结果里的路径解析成实际目标：`Library/Caches/x`、`~/Downloads/x`
    /// 都按家目录相对；绝对路径、空串、带 `..` 的一律拒绝（返回 nil）。
    /// 空串解析到家目录本身、绝对路径指向哪儿都不该是清理目标
    #if DEBUG
    /// 离线测试的注入点：把「家目录」指到临时目录
    nonisolated(unsafe) static var homeOverride: URL?
    #endif

    static var home: URL {
        #if DEBUG
        if let homeOverride { return homeOverride }
        #endif
        return FileManager.default.homeDirectoryForCurrentUser
    }

    static func resolveURL(for path: String) -> URL? {
        guard !path.hasPrefix("/") else { return nil } // 绝对路径不是清理目标
        var relative = path
        while relative.hasPrefix("~") || relative.hasPrefix("/") { relative.removeFirst() }
        guard !relative.isEmpty, !relative.split(separator: "/").contains("..") else { return nil }
        return home.appendingPathComponent(relative)
    }

    /// 废纸篓条目的实际路径：永久删除只认 `~/.Trash` 的直接子项
    static func trashItemURL(for finding: CleanFinding) -> URL? {
        guard let url = resolveURL(for: finding.path) else { return nil }
        guard url.deletingLastPathComponent().standardizedFileURL.path == trashDirectory().standardizedFileURL.path else {
            return nil
        }
        return url
    }

    // MARK: - 废纸篓

    #if DEBUG
    /// 离线测试的注入点：把废纸篓指到临时目录（测试绝不碰真实废纸篓）
    nonisolated(unsafe) static var trashDirectoryOverride: URL?
    #endif

    static func trashDirectory() -> URL {
        #if DEBUG
        if let trashDirectoryOverride { return trashDirectoryOverride }
        #endif
        return home.appendingPathComponent(".Trash")
    }

    /// 废纸篓当前总大小；读不了（没有全盘访问）返回 nil——与「空」区分开
    static func trashSizeIfReadable() -> Int64? {
        let trash = trashDirectory()
        guard let children = try? FileManager.default.contentsOfDirectory(
            at: trash,
            includingPropertiesForKeys: [.isDirectoryKey, .fileSizeKey]
        ) else { return nil }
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

    static func trashSize() -> Int64 {
        trashSizeIfReadable() ?? 0
    }

    /// 清空整个废纸篓；读不了返回 nil（调用方提示需要全盘访问，别报成「已清空」）
    static func emptyTrash() async -> CleanResult? {
        let trash = trashDirectory()
        guard let children = try? FileManager.default.contentsOfDirectory(
            at: trash,
            includingPropertiesForKeys: nil
        ) else { return nil }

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
        var failed = Set<String>()
        var urls: [(path: String, url: URL)] = []
        for path in Set(paths) {
            if let url = resolveURL(for: path) {
                urls.append((path, url))
            } else {
                failed.insert(path)
            }
        }
        let outcome = await TrashRecycler.recycle(urls.map { $0.url })
        let recycled = Set(outcome.recycled.map(\.path))
        return failed.union(urls.filter { !recycled.contains($0.url.path) }.map(\.path))
    }

    // MARK: - 内部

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
