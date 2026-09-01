import AppKit
import Foundation

/// 卸载器服务：应用列表 + 关联文件发现 + 废纸篓式卸载。
/// 安全约束（与清洁三铁律同源）：
/// ① 只在固定的标准位置查找关联文件（白名单路径）；② 卸载一律 NSWorkspace.recycle；
/// ③ Apple 系统 app 硬保护（/System 与 com.apple.* 前缀拒绝）。
enum UninstallerService {
    struct AppRecord: Identifiable, Hashable {
        var id: String { bundleID }
        let name: String
        let bundleID: String
        let url: URL
        let sizeBytes: Int64
        let isAppleSystem: Bool
    }

    struct RelatedFile: Identifiable, Hashable {
        var id: String { path }
        let path: String
        let kind: String
        let sizeBytes: Int64
    }

    struct UninstallResult {
        var recycledCount = 0
        var failedCount = 0
    }

    // MARK: - 应用列表

    static func scanApps() -> [AppRecord] {
        let directories = ["/Applications", "/System/Applications", "/Applications/Utilities", "/System/Applications/Utilities"]
        var records: [AppRecord] = []
        var seen = Set<String>()

        for directory in directories {
            guard let children = try? FileManager.default.contentsOfDirectory(
                at: URL(fileURLWithPath: directory),
                includingPropertiesForKeys: [.isDirectoryKey]
            ) else { continue }

            for child in children where child.pathExtension.lowercased() == "app" {
                guard let bundle = Bundle(url: child),
                      let bundleID = bundle.bundleIdentifier,
                      seen.insert(bundleID).inserted
                else { continue }
                let name = (bundle.object(forInfoDictionaryKey: "CFBundleDisplayName") as? String)
                    ?? (bundle.object(forInfoDictionaryKey: "CFBundleName") as? String)
                    ?? child.deletingPathExtension().lastPathComponent
                let isApple = child.path.hasPrefix("/System") || bundleID.hasPrefix("com.apple.")
                records.append(
                    AppRecord(
                        name: name,
                        bundleID: bundleID,
                        url: child,
                        sizeBytes: isApple ? 0 : directorySize(child), // 系统 app 不算大小（不可卸载）
                        isAppleSystem: isApple
                    )
                )
            }
        }
        return records.sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
    }

    // MARK: - 关联文件发现（固定白名单位置）

    static func findRelated(for app: AppRecord) -> [RelatedFile] {
        let home = FileManager.default.homeDirectoryForCurrentUser
        let name = app.name
        let bundleID = app.bundleID
        // 去掉常见尾部（"App"），如 "WeChat App" → "WeChat"
        let strippedName = [name, name.replacingOccurrences(of: " App", with: "")]
        let containerID = bundleID.replacingOccurrences(of: ".", with: "-")

        var candidates: [(path: String, kind: String)] = [
            ("~/Library/Application Support/\(name)", "支持文件"),
            ("~/Library/Application Support/\(bundleID)", "支持文件"),
            ("~/Library/Preferences/\(bundleID).plist", "偏好设置"),
            ("~/Library/Caches/\(bundleID)", "缓存"),
            ("~/Library/Caches/\(name)", "缓存"),
            ("~/Library/Containers/\(bundleID)", "容器"),
            ("~/Library/Group Containers/\(containerID)", "共享容器"),
            ("~/Library/Saved Application State/\(bundleID).savedState", "窗口状态"),
            ("~/Library/Logs/\(name)", "日志"),
            ("~/Library/Logs/\(bundleID)", "日志"),
        ]

        // 同名支持文件（stripped）
        for stripped in strippedName where stripped != name {
            candidates.append(("~/Library/Application Support/\(stripped)", "支持文件"))
            candidates.append(("~/Library/Caches/\(stripped)", "缓存"))
        }

        // 启动项（LaunchAgents 中包含 bundleID 的 plist）
        let launchAgents = home.appendingPathComponent("Library/LaunchAgents")
        if let agents = try? FileManager.default.contentsOfDirectory(at: launchAgents, includingPropertiesForKeys: nil) {
            for plist in agents where plist.pathExtension == "plist" {
                if let content = try? String(contentsOf: plist, encoding: .utf8),
                   content.contains(bundleID) {
                    candidates.append(("~/Library/LaunchAgents/\(plist.lastPathComponent)", "启动项"))
                }
            }
        }

        var related: [RelatedFile] = []
        for candidate in candidates {
            let expanded = candidate.path.replacingOccurrences(of: "~", with: home.path)
            let url = URL(fileURLWithPath: expanded)
            guard FileManager.default.fileExists(atPath: expanded) else { continue }
            let size = directorySize(url)
            guard size > 0 else { continue }
            related.append(
                RelatedFile(
                    path: "~" + expanded.replacingOccurrences(of: home.path, with: ""),
                    kind: candidate.kind,
                    sizeBytes: size
                )
            )
        }
        // 大项在前
        return related.sorted { $0.sizeBytes > $1.sizeBytes }
    }

    // MARK: - 卸载（先退出运行中的 app，再全部进废纸篓）

    static func uninstall(app: AppRecord, related: [RelatedFile]) async -> UninstallResult {
        var result = UninstallResult()
        guard !app.isAppleSystem else { return result }

        // 退出正在运行的实例
        for running in NSWorkspace.shared.runningApplications where running.bundleIdentifier == app.bundleID {
            running.terminate()
        }
        // 给系统一点时间完成退出
        try? await Task.sleep(for: .seconds(1))

        var urls: [URL] = [app.url]
        let home = FileManager.default.homeDirectoryForCurrentUser
        for file in related {
            let expanded = file.path.replacingOccurrences(of: "~", with: home.path)
            urls.append(URL(fileURLWithPath: expanded))
        }

        let recycled = await recycleToTrash(urls)
        result.recycledCount = recycled.count
        result.failedCount = urls.count - recycled.count
        return result
    }

    // MARK: - 内部

    private static func recycleToTrash(_ urls: [URL]) async -> [URL] {
        await withCheckedContinuation { continuation in
            NSWorkspace.shared.recycle(urls) { (recycled: [URL: URL], error: (any Error)?) in
                let failedPaths = Set(
                    ((error as? NSError)?.userInfo["NSWorkspaceRecycledOperationURLsKey"] as? [URL] ?? []).map(\.path)
                )
                continuation.resume(returning: recycled.keys.filter { !failedPaths.contains($0.path) })
            }
        }
    }

    private static func directorySize(_ url: URL) -> Int64 {
        var isDirectory: ObjCBool = false
        guard FileManager.default.fileExists(atPath: url.path, isDirectory: &isDirectory) else { return 0 }
        if !isDirectory.boolValue {
            return Int64((try? url.resourceValues(forKeys: [.fileSizeKey]))?.fileSize ?? 0)
        }
        guard let enumerator = FileManager.default.enumerator(
            at: url,
            includingPropertiesForKeys: [.fileSizeKey, .isRegularFileKey],
            options: [.skipsHiddenFiles, .skipsPackageDescendants]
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
