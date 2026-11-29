import AppKit
import CoreServices
import Foundation

/// 深度卸载器服务：应用列表 + 全域关联文件发现 + 已卸载应用残留扫描
/// + 卸载时的服务/登录项注销与关联进程退出。
/// 安全约束（与清洁三铁律同源）：
/// ① 只在 ~/Library 标准区域和 /Applications 内查找（白名单区域）；
/// ② 删除一律 NSWorkspace.recycle（可从废纸篓找回）；
/// ③ Apple 系统 app 硬保护（/System 与 com.apple.* 前缀拒绝）。
///
/// 顽固应用卸载顺序（实战教训，来自手工卸载 CleanMyMac 类应用）：
/// 先注销 launchd 服务（防重生）→ 退出应用与帮手进程 → 删文件 → 再杀残留。
enum UninstallerService {
    struct AppRecord: Identifiable, Hashable, Codable {
        var id: String { bundleID }
        let name: String
        let bundleID: String
        let url: URL
        let sizeBytes: Int64
        let isAppleSystem: Bool
        /// Spotlight 记录的最近使用时间（未用应用判定与列表展示；nil = 无记录）
        var lastUsedAt: Date? = nil
    }

    struct RelatedFile: Identifiable, Hashable, Codable {
        var id: String { path }
        let path: String
        let kind: String
        let sizeBytes: Int64
    }

    struct UninstallResult {
        var recycledCount = 0
        var failedCount = 0
        var freedBytes: Int64 = 0
        /// 已 launchctl bootout 的服务 Label
        var bootedOutLabels: [String] = []
        /// 需要管理员手动处理的系统级服务（/Library/LaunchDaemons 等）
        var needsAdminPaths: [String] = []
        /// 未能移入废纸篓的路径
        var failedPaths: [String] = []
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

    /// includeSizes = false 时不计算应用体积（残留/未用判定只需身份，省掉整包遍历）
    static func scanApps(includeSizes: Bool = true) -> [AppRecord] {
        let userApplications = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Applications").path
        let directories = ["/Applications", userApplications, "/System/Applications", "/Applications/Utilities", "/System/Applications/Utilities"]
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
                      // 自己不进卸载列表：从自己里面卸载自己，流程走到一半应用就退出了
                      bundleID != Bundle.main.bundleIdentifier,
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
                        sizeBytes: isApple ? 0 : (includeSizes ? directorySize(child) : 0),
                        isAppleSystem: isApple,
                        lastUsedAt: spotlightLastUsed(child)
                    )
                )
            }
        }
        return records.sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
    }

    /// Spotlight 记录的最近使用时间（无记录/Spotlight 关闭返回 nil）
    private static func spotlightLastUsed(_ url: URL) -> Date? {
        guard let item = MDItemCreate(nil, url.path as CFString) else { return nil }
        return MDItemCopyAttribute(item, kMDItemLastUsedDate as CFString) as? Date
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

    /// 扫描 ~/Library 标准区域中不属于任何已安装应用的孤儿数据。
    /// 家目录下的隐藏配置目录（~/.xxx）不扫：那是命令行工具与开发环境的地盘
    /// （~/.oh-my-zsh、~/.nvm、~/.jdks……），黑名单式排除永远追不上新工具，
    /// 把在用的 shell 配置说成「已卸载应用的残留」是不可接受的误报。
    /// 返回按大小降序。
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
        // /Applications 之外还装着的（输入法在 ~/Library/Input Methods）：不进卸载
        // 列表，但它们的数据是在用的
        for bundleID in installedBundleIDsOutsideApplications() {
            ownedTokens.insert(bundleID)
            ownedTokens.insert(bundleID.replacingOccurrences(of: ".", with: "-"))
            if let last = bundleID.split(separator: ".").last, last.count >= 3 {
                ownedTokens.insert(String(last))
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

    /// /Applications 之外安装的包：输入法在 ~/Library/Input Methods。小写 bundleID
    private static func installedBundleIDsOutsideApplications() -> Set<String> {
        let inputMethods = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Input Methods")
        guard let children = try? FileManager.default.contentsOfDirectory(at: inputMethods, includingPropertiesForKeys: nil) else {
            return []
        }
        return Set(children.filter { $0.pathExtension == "app" }.compactMap { Bundle(url: $0)?.bundleIdentifier?.lowercased() })
    }

    // MARK: - 卸载（先注销服务与登录项，再退出进程，最后删文件）

    /// 顽固应用完整卸载流程：
    /// ① launchctl bootout 用户域 LaunchAgent（防 launchd 重生）；
    /// ② 检测 /Library 系统级服务（无管理员权限处理不了，报告给用户）；
    /// ③ 退出同 bundleID 的应用 + 可执行文件位于应用/关联目录内的帮手进程；
    /// ④ 全部移入废纸篓；⑤ 再查一遍残留进程（文件已删，重生进程失活）。
    static func uninstall(app: AppRecord, related: [RelatedFile]) async -> UninstallResult {
        var result = UninstallResult()
        guard !app.isAppleSystem else { return result }

        let home = FileManager.default.homeDirectoryForCurrentUser
        var relatedURLs: [URL] = []
        for file in related {
            relatedURLs.append(URL(fileURLWithPath: file.path.replacingOccurrences(of: "~", with: home.path)))
        }
        let allURLs = [app.url] + relatedURLs

        // ① 用户域 LaunchAgent 注销（防重生）+ 系统级服务检测
        result.bootedOutLabels = await bootoutUserAgents(matching: app, relatedURLs: relatedURLs)
        result.needsAdminPaths = await detectSystemServices(matching: app)

        // ② 退出运行中的应用
        await MainActor.run {
            for running in NSWorkspace.shared.runningApplications where running.bundleIdentifier == app.bundleID {
                running.terminate()
            }
        }
        try? await Task.sleep(for: .milliseconds(800))

        // ③ 可执行文件在应用/关联目录内的进程（帮手进程、重生进程）全部退出
        await terminatePathOwnedProcesses(under: allURLs.map(\.path))

        // ④ 移入废纸篓
        let recycled = await recycleToTrash(allURLs)
        let recycledPaths = Set(recycled.map(\.path))
        result.recycledCount = recycled.count
        result.failedCount = allURLs.count - recycled.count
        for url in allURLs where !recycledPaths.contains(url.path) {
            // 家目录内显示 ~ 缩写；/Applications 等保持绝对路径
            let display = url.path.hasPrefix(home.path)
                ? "~" + url.path.dropFirst(home.path.count)
                : url.path
            result.failedPaths.append(String(display))
        }
        // 释放量：应用本体 + 成功回收的关联文件
        result.freedBytes = recycledPaths.contains(app.url.path) ? app.sizeBytes : 0
        for file in related where recycledPaths.contains(
            URL(fileURLWithPath: file.path.replacingOccurrences(of: "~", with: home.path)).path
        ) {
            result.freedBytes += file.sizeBytes
        }

        // ⑤ 文件已删，清掉可能的重生残留进程
        await terminatePathOwnedProcesses(under: allURLs.map(\.path))
        return result
    }

    /// 残留清理：仅把勾选的文件送进废纸篓（failedPaths 带回没移成的）
    static func removeLeftovers(_ files: [RelatedFile]) async -> UninstallResult {
        let home = FileManager.default.homeDirectoryForCurrentUser
        let urls = files.map { URL(fileURLWithPath: $0.path.replacingOccurrences(of: "~", with: home.path)) }
        let outcome = await TrashRecycler.recycle(urls)
        let recycledPaths = Set(outcome.recycled.map(\.path))
        let freed = files
            .filter { recycledPaths.contains(URL(fileURLWithPath: $0.path.replacingOccurrences(of: "~", with: home.path)).path) }
            .reduce(Int64(0)) { $0 + $1.sizeBytes }
        return UninstallResult(
            recycledCount: outcome.recycled.count,
            failedCount: outcome.failed.count,
            freedBytes: freed,
            failedPaths: outcome.failed.map { url in
                url.path.hasPrefix(home.path) ? "~" + url.path.dropFirst(home.path.count) : url.path
            }
        )
    }

    // MARK: - 服务与进程处理

    /// bootout 用户域（gui/<uid>）里指向该应用的 LaunchAgent。
    /// 覆盖 ~/Library/LaunchAgents 与 /Library/LaunchAgents 中内容匹配应用的项。
    private static func bootoutUserAgents(matching app: AppRecord, relatedURLs: [URL]) async -> [String] {
        let home = FileManager.default.homeDirectoryForCurrentUser
        let agentDirs = [
            home.appendingPathComponent("Library/LaunchAgents"),
            URL(fileURLWithPath: "/Library/LaunchAgents"),
        ]
        var labels: [String] = []
        for dir in agentDirs {
            guard let plists = try? FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil) else { continue }
            for plist in plists where plist.pathExtension == "plist" {
                guard let label = serviceMatchesApp(plist, app: app, relatedURLs: relatedURLs) else { continue }
                let uid = getuid()
                _ = await runCommand("/bin/launchctl", ["bootout", "gui/\(uid)/\(label)"])
                labels.append(label)
            }
        }
        return labels
    }

    /// /Library/LaunchDaemons 中的系统级守护进程（bootout system 域需 root，只能报告）
    private static func detectSystemServices(matching app: AppRecord) async -> [String] {
        let dir = URL(fileURLWithPath: "/Library/LaunchDaemons")
        guard let plists = try? FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil) else { return [] }
        return plists
            .filter { $0.pathExtension == "plist" }
            .compactMap { plist -> String? in
                guard serviceMatchesApp(plist, app: app, relatedURLs: []) != nil else { return nil }
                return "/Library/LaunchDaemons/\(plist.lastPathComponent)"
            }
    }

    /// 服务 plist 是否指向该应用（Label 携带 bundleID，或 Program/ProgramArguments 引用应用路径）
    private static func serviceMatchesApp(_ plist: URL, app: AppRecord, relatedURLs: [URL]) -> String? {
        guard let data = try? Data(contentsOf: plist),
              let dict = try? PropertyListSerialization.propertyList(from: data, options: [], format: nil) as? [String: Any],
              let label = dict["Label"] as? String
        else { return nil }

        if label.lowercased().contains(app.bundleID.lowercased()) { return label }

        var referenced = [dict["Program"] as? String].compactMap { $0 } ?? []
        if let args = dict["ProgramArguments"] as? [String] {
            referenced.append(contentsOf: args)
        }
        let lowered = referenced.map { $0.lowercased() }
        if lowered.contains(where: { $0.contains(app.url.path.lowercased()) || $0.contains(app.bundleID.lowercased()) }) {
            return label
        }
        // 应用已删除后的孤儿服务（Program 路径已不存在）指向关联目录也算
        let relatedPaths = relatedURLs.map { $0.path.lowercased() }
        if lowered.contains(where: { path in relatedPaths.contains(where: { path.contains($0) }) }) {
            return label
        }
        return nil
    }

    /// 退出可执行文件位于指定目录树内的全部进程（ps 归属匹配，TERM 信号）
    private static func terminatePathOwnedProcesses(under directoryPaths: [String]) async {
        let owned = directoryPaths.map { $0.lowercased() }
        guard let output = await runCommand("/bin/ps", ["-axo", "pid=,comm="]) else { return }
        let selfPID = ProcessInfo.processInfo.processIdentifier
        for line in output.split(separator: "\n") {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            guard let spaceIndex = trimmed.firstIndex(of: " "),
                  let pid = Int32(trimmed[trimmed.startIndex..<spaceIndex])
            else { continue }
            let path = String(trimmed[trimmed.index(after: spaceIndex)...]).trimmingCharacters(in: .whitespaces)
            // 路径前缀要落在目录边界上：Foo.app 不能把 Foo.app.old 里的进程也带走
            guard pid != selfPID, !path.isEmpty,
                  owned.contains(where: { lowered in
                      let candidate = path.lowercased()
                      return candidate == lowered || candidate.hasPrefix(lowered + "/")
                  })
            else { continue }
            _ = await runCommand("/bin/kill", ["-TERM", String(pid)])
        }
    }

    /// 同步执行外部命令（在后台线程跑，避免卡主线程）。
    /// stdout 必须边跑边读：管道缓冲只有 64KB，`ps -axo pid,comm` 的输出
    /// 已经贴着这条线——先 waitUntilExit 再读的话，子进程会被满管道堵住，
    /// 永远等不到它退出
    static func runCommand(_ launchPath: String, _ arguments: [String]) async -> String? {
        await Task.detached(priority: .userInitiated) {
            let process = Process()
            process.executableURL = URL(fileURLWithPath: launchPath)
            process.arguments = arguments
            let pipe = Pipe()
            process.standardOutput = pipe
            process.standardError = FileHandle.nullDevice
            let collected = OutputBuffer()
            pipe.fileHandleForReading.readabilityHandler = { handle in
                collected.append(handle.availableData)
            }
            do {
                try process.run()
                process.waitUntilExit()
            } catch {
                pipe.fileHandleForReading.readabilityHandler = nil
                return nil
            }
            // 进程退出后管道里可能还剩没回调完的尾巴：摘掉回调自己读到 EOF
            pipe.fileHandleForReading.readabilityHandler = nil
            collected.append(pipe.fileHandleForReading.readDataToEndOfFile())
            guard process.terminationStatus == 0 else { return nil }
            return String(data: collected.data, encoding: .utf8)
        }.value
    }

    /// 跨线程累积子进程输出（readabilityHandler 在后台队列上回调）
    private final class OutputBuffer: @unchecked Sendable {
        private let lock = NSLock()
        private var storage = Data()

        func append(_ data: Data) {
            lock.lock()
            storage.append(data)
            lock.unlock()
        }

        var data: Data {
            lock.lock()
            defer { lock.unlock() }
            return storage
        }
    }

    // MARK: - 内部

    private static func recycleToTrash(_ urls: [URL]) async -> [URL] {
        await TrashRecycler.recycle(urls).recycled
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
