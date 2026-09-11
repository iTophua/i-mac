import AppKit
import Foundation

/// 深度卸载器服务：应用列表 + 全域关联文件发现 + 已卸载应用残留扫描。
/// 安全约束（与清洁三铁律同源）：
/// ① 只在 ~/Library 标准区域和 /Applications 内查找（白名单区域）；
/// ② 删除一律 NSWorkspace.recycle（可从废纸篓找回）；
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

    // MARK: - 扫描区域（白名单）

    /// 关联文件/残留的查找区域：全部限定在 ~/Library 标准目录内
    private static let libraryAreas = [
        "Application Support",
        "Caches",
        "Containers",
        "Group Containers",
        "WebKit",
        "HTTPStorages",
        "Application Scripts",
        "Saved Application State",
        "Logs",
        "Metadata",
        "LaunchAgents",
        "Preferences",
        "Cookies",
        "PrivilegedHelperTools",
    ]

    /// 名称匹配的黑名单：多应用共享的厂商目录，按名称命中时跳过
    /// （bundleID 精确命中不受影响——共享目录永远不按名称删）
    private static let vendorDenylist: Set<String> = [
        "google", "microsoft", "adobe", "apple", "crashreporter",
        "autoupdate", "electron", "chromium", "jetbrains",
    ]

    /// 残留扫描额外排除的系统组件名（~/Library 内非应用数据）
    private static let leftoverDenylist: Set<String> = [
        "clouddocs", "mobilesync", "addressbook", "autosave information",
        "syncservices", "knowledge", "dock", "assistantservices",
        "facesync", "accounts", "keychains", "suggestions",
        "corespotlight", "imac",
    ]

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

    // MARK: - 关联文件发现（深度）

    /// 全域发现某应用的关联文件：bundleID 精确命中 + 应用名匹配（黑名单保护）
    /// + Group Containers 团队前缀包含匹配 + LaunchAgents 文件名/内容匹配。
    static func findRelated(for app: AppRecord) -> [RelatedFile] {
        let home = FileManager.default.homeDirectoryForCurrentUser
        let name = app.name
        let bundleID = app.bundleID
        let stripped = name.replacingOccurrences(of: " App", with: "")
        let containerID = bundleID.replacingOccurrences(of: ".", with: "-")
        // 名称候选：原始名 + 去尾部 "App" 的变体（如 "WeChat App" → "WeChat"）
        var nameCandidates = [name]
        if stripped != name { nameCandidates.append(stripped) }

        var results: [RelatedFile] = []
        let fm = FileManager.default

        func add(_ url: URL, _ kind: String) {
            let size = directorySize(url)
            guard size > 0 else { return }
            let display = "~" + url.path.replacingOccurrences(of: home.path, with: "")
            guard !results.contains(where: { $0.path == display }) else { return }
            results.append(RelatedFile(path: display, kind: kind, sizeBytes: size))
        }

        /// 在指定目录下找名称命中（大小写不敏感）的子项
        func matchChildren(in area: String, names: [String], kind: String, denyVendor: Bool) {
            let dir = home.appendingPathComponent("Library/\(area)")
            guard let children = try? fm.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil) else { return }
            let lowered = Set(names.map { $0.lowercased() })
            for child in children {
                let childName = child.deletingPathExtension().lastPathComponent
                if denyVendor, vendorDenylist.contains(childName.lowercased()) { continue }
                if lowered.contains(childName.lowercased()) {
                    add(child, kind)
                }
            }
        }

        // —— bundleID 精确命中（最可靠，覆盖所有标准区域）——
        for area in libraryAreas {
            let dir = home.appendingPathComponent("Library/\(area)")
            guard let children = try? fm.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil) else { continue }
            for child in children {
                let base = child.deletingPathExtension().lastPathComponent
                let bare = base.hasSuffix(".savedState")
                    ? String(base.dropLast(".savedState".count))
                    : base
                if bare.caseInsensitiveCompare(bundleID) == .orderedSame {
                    add(child, kindName(for: area, path: child.path))
                }
            }
            // 偏好设置 ByHost：前缀匹配 bundleID
            if area == "Preferences" {
                let byHost = dir.appendingPathComponent("ByHost")
                if let hosts = try? fm.contentsOfDirectory(at: byHost, includingPropertiesForKeys: nil) {
                    for child in hosts where
                        child.lastPathComponent.lowercased().hasPrefix(bundleID.lowercased()) {
                        add(child, "偏好设置")
                    }
                }
            }
        }

        // —— Group Containers：团队前缀形如 TEAMID.bundleID，用包含匹配 ——
        let groupDir = home.appendingPathComponent("Library/Group Containers")
        if let children = try? fm.contentsOfDirectory(at: groupDir, includingPropertiesForKeys: nil) {
            for child in children {
                let base = child.lastPathComponent.lowercased()
                if base.contains(bundleID.lowercased()) || base.contains(containerID.lowercased()) {
                    add(child, "共享容器")
                }
            }
        }

        // —— 应用名匹配（较宽松：共享厂商目录黑名单保护）——
        matchChildren(in: "Application Support", names: nameCandidates, kind: "支持文件", denyVendor: true)
        matchChildren(in: "Caches", names: nameCandidates, kind: "缓存", denyVendor: true)
        matchChildren(in: "Logs", names: nameCandidates, kind: "日志", denyVendor: false)
        matchChildren(in: "Preferences", names: nameCandidates.map { "\($0).plist" }, kind: "偏好设置", denyVendor: true)
        // 旧式无 bundleID 的应用偏好：Preferences/<name>/ 目录
        matchChildren(in: "Preferences", names: nameCandidates, kind: "偏好设置", denyVendor: true)
        // 缓存容器形式（bundleID 的连字符变体）
        matchChildren(in: "Caches", names: [containerID], kind: "缓存", denyVendor: true)

        // —— 崩溃报告：Logs/DiagnosticReports/<name>-*.ips ——
        let reports = home.appendingPathComponent("Library/Logs/DiagnosticReports")
        if let children = try? fm.contentsOfDirectory(at: reports, includingPropertiesForKeys: nil) {
            for child in children where
                child.lastPathComponent.lowercased().hasPrefix(name.lowercased() + "-") {
                add(child, "崩溃报告")
            }
        }

        // —— LaunchAgents：文件名或内容包含 bundleID/应用名 ——
        let agentsDir = home.appendingPathComponent("Library/LaunchAgents")
        if let agents = try? fm.contentsOfDirectory(at: agentsDir, includingPropertiesForKeys: nil) {
            for plist in agents where plist.pathExtension == "plist" {
                let filename = plist.deletingPathExtension().lastPathComponent.lowercased()
                let nameHit = filename.contains(bundleID.lowercased())
                    || nameCandidates.contains { filename.contains($0.lowercased()) }
                var contentHit = false
                if !nameHit, let content = try? String(contentsOf: plist, encoding: .utf8) {
                    contentHit = content.contains(bundleID)
                }
                if nameHit || contentHit {
                    add(plist, "启动项")
                }
            }
        }

        // 大项在前
        return results.sorted { $0.sizeBytes > $1.sizeBytes }
    }

    private static func kindName(for area: String, path: String) -> String {
        switch area {
        case "Application Support": return "支持文件"
        case "Caches": return "缓存"
        case "Containers": return "容器"
        case "Group Containers": return "共享容器"
        case "WebKit": return "WebKit 数据"
        case "HTTPStorages": return "网络存储"
        case "Application Scripts": return "应用脚本"
        case "Saved Application State": return "窗口状态"
        case "Logs": return "日志"
        case "Metadata": return "元数据"
        case "LaunchAgents": return "启动项"
        case "Preferences": return "偏好设置"
        case "Cookies": return "Cookie"
        case "PrivilegedHelperTools": return "特权助手"
        default: return "关联文件"
        }
    }

    // MARK: - 残留扫描（已卸载应用的数据）

    /// 扫描 ~/Library 标准区域中不属于任何已安装应用的孤儿数据：
    /// 应用本体已删、数据还躺着的「卸载残留」。返回按大小降序。
    static func scanLeftovers(installedApps: [AppRecord]) -> [RelatedFile] {
        let home = FileManager.default.homeDirectoryForCurrentUser
        let fm = FileManager.default

        // 已安装应用的全部身份标识（bundleID / 容器ID / 名称），大小写不敏感
        var ownedTokens: Set<String> = []
        for app in installedApps {
            ownedTokens.insert(app.bundleID.lowercased())
            ownedTokens.insert(app.bundleID.replacingOccurrences(of: ".", with: "-").lowercased())
            ownedTokens.insert(app.name.lowercased())
            let stripped = app.name.replacingOccurrences(of: " App", with: "").lowercased()
            if !stripped.isEmpty { ownedTokens.insert(stripped) }
            // .app 文件名也算身份（有些数据目录用文件名）
            ownedTokens.insert(app.url.deletingPathExtension().lastPathComponent.lowercased())
            // bundleID 末段：数据目录常用短名（如 微信输入法 com.tencent.inputmethod.wetype → wetype）
            if let last = app.bundleID.split(separator: ".").last, last.count >= 3 {
                ownedTokens.insert(String(last).lowercased())
            }
        }

        /// 条目是否仍被某个已安装应用「持有」（Group Containers 的团队前缀用包含判定）
        func isOwned(_ entryName: String) -> Bool {
            let lowered = entryName.lowercased()
            let base = lowered.hasSuffix(".savedState") ? String(lowered.dropLast(10)) : lowered
            let stem = base.hasSuffix(".plist") ? String(base.dropLast(6)) : base
            if ownedTokens.contains(base) || ownedTokens.contains(stem) { return true }
            // TEAMID.bundleID 形式：包含任一已装 bundleID 即视为仍被使用
            for token in ownedTokens where token.contains(".") && lowered.contains(token) {
                return true
            }
            // 团队前缀共享容器 TEAMID.name：后缀命中任一身份（如 WeWorkMac）
            if let dot = lowered.firstIndex(of: "."), dot != lowered.startIndex {
                let suffix = String(lowered[lowered.index(after: dot)...])
                if suffix.count >= 3, ownedTokens.contains(suffix) { return true }
            }
            return false
        }

        var results: [RelatedFile] = []
        // 残留只扫数据区域（Preferences/Cookies 噪音太大、误报高，不扫）
        let areas = [
            "Application Support", "Caches", "Containers", "Group Containers",
            "WebKit", "HTTPStorages", "Application Scripts",
            "Saved Application State", "Logs", "Metadata", "LaunchAgents",
        ]
        for area in areas {
            let dir = home.appendingPathComponent("Library/\(area)")
            guard let children = try? fm.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil) else { continue }
            for child in children {
                let entry = child.lastPathComponent
                let lowered = entry.lowercased()
                // 系统组件/隐藏文件/黑名单/共享厂商目录一律跳过：
                // Google、JetBrains 等目录里是其他在用应用的数据
                if lowered.hasPrefix("com.apple.") || lowered.hasPrefix(".")
                    || leftoverDenylist.contains(lowered)
                    || vendorDenylist.contains(lowered) { continue }
                if lowered.hasPrefix("teamid.") || lowered.hasPrefix("group.com.apple") { continue }
                if isOwned(entry) { continue }
                let size = directorySize(child)
                guard size > 0 else { continue }
                let display = "~" + child.path.replacingOccurrences(of: home.path, with: "")
                results.append(RelatedFile(path: display, kind: kindName(for: area, path: child.path), sizeBytes: size))
            }
        }
        return results.sorted { $0.sizeBytes > $1.sizeBytes }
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

    /// 残留清理：仅把勾选的文件送进废纸篓
    static func removeLeftovers(_ files: [RelatedFile]) async -> UninstallResult {
        let home = FileManager.default.homeDirectoryForCurrentUser
        let urls = files.map { URL(fileURLWithPath: $0.path.replacingOccurrences(of: "~", with: home.path)) }
        let recycled = await recycleToTrash(urls)
        return UninstallResult(
            recycledCount: recycled.count,
            failedCount: urls.count - recycled.count
        )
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
