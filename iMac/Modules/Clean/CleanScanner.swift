import AppKit
import CoreServices
import Foundation

/// 扫描参数（供 nonisolated 静态函数使用的常量）
private enum CleanScanConfig {
    /// 大文件阈值：100MB
    static let largeFileThreshold: Int64 = 100 * 1024 * 1024
    /// 大文件扫描的时间预算
    static let largeFileScanTimeout: TimeInterval = 30
    /// 沙盒缓存条目收录阈值（过滤噪声小项）
    static let sandboxCacheMinBytes: Int64 = 1024 * 1024
    /// 未用应用判定：超过该天数未使用
    static let unusedAppDays: Int = 90
    /// 未用应用列表上限（避免刷屏）
    static let unusedAppLimit = 30
}

/// 开发垃圾白名单（title, home 相对路径, 风险）。
/// 位于 ~/Library/Caches 下的条目同时用于「系统垃圾」去重（避免双计数）。
struct DevJunkTarget {
    let title: String
    let relativePath: String
    let risk: CleanRisk

    static let all: [DevJunkTarget] = [
        .init(title: "Xcode 构建缓存 DerivedData", relativePath: "Library/Developer/Xcode/DerivedData", risk: .safe),
        .init(title: "iOS 设备支持文件", relativePath: "Library/Developer/Xcode/iOS DeviceSupport", risk: .safe),
        .init(title: "Xcode 归档（Archives）", relativePath: "Library/Developer/Xcode/Archives", risk: .caution),
        .init(title: "模拟器缓存", relativePath: "Library/Developer/CoreSimulator/Caches", risk: .safe),
        .init(title: "Homebrew 缓存", relativePath: "Library/Caches/Homebrew", risk: .safe),
        .init(title: "npm 缓存", relativePath: ".npm", risk: .safe),
        .init(title: "pnpm store", relativePath: "Library/pnpm/store", risk: .safe),
        .init(title: "pip 缓存", relativePath: "Library/Caches/pip", risk: .safe),
        .init(title: "uv 缓存", relativePath: "Library/Caches/uv", risk: .safe),
        .init(title: "Go module 缓存", relativePath: "go/pkg/mod", risk: .safe),
        .init(title: "CocoaPods 缓存", relativePath: "Library/Caches/CocoaPods", risk: .safe),
        .init(title: "Carthage 缓存", relativePath: "Library/Caches/org.carthage.CarthageKit", risk: .safe),
        .init(title: "SwiftPM 缓存", relativePath: "Library/org.swift.swiftpm", risk: .safe),
        .init(title: "Gradle 缓存", relativePath: ".gradle/caches", risk: .safe),
        .init(title: "Maven 仓库缓存", relativePath: ".m2/repository", risk: .safe),
    ]

    /// ~/Library/Caches 下被开发垃圾覆盖的子目录名（系统垃圾扫描时跳过，防止双计数）
    static let coveredCacheChildren: Set<String> = Set(
        all
            .filter { $0.relativePath.hasPrefix("Library/Caches/") }
            .map { String($0.relativePath.dropFirst("Library/Caches/".count)) }
    )
}

/// 智能扫描引擎：白名单式路径扫描（安全铁律①——只扫明确安全的标准类别，绝不推测）。
/// 全部在后台线程执行，进度经 MainActor 发布。
/// 模拟器设备目录整体删除会波及在用设备：按 device.plist 的运行时过滤，
/// 只回收运行时已不可用的「旧运行时设备」（extraPaths 承载逐设备路径）。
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

        // 主线程采集运行中应用身份与排除清单，传给后台扫描
        let running = Self.runningAppTokens()
        let exclusions = CleanExclusionsStore.shared.items

        scanTask = Task { [weak self] in
            guard let self else { return }
            var results: [CleanFinding] = []

            for category in ordered {
                await MainActor.run { self.phase = .scanning(category.rawValue) }
                let items = await Task.detached(priority: .userInitiated) {
                    await Self.scanCategory(category, runningTokens: running, exclusions: exclusions)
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

    /// 运行中应用的身份标识（bundleID + 本地名，小写）——缓存类命中时不进默认勾选
    nonisolated static func runningAppTokens() -> Set<String> {
        var tokens = Set<String>()
        for app in NSWorkspace.shared.runningApplications {
            if let bundleID = app.bundleIdentifier?.lowercased() { tokens.insert(bundleID) }
            if let name = app.localizedName?.lowercased() { tokens.insert(name) }
        }
        return tokens
    }

    /// 一次性扫描（自动清理等无 UI 场景）：不发布进度，直接返回全部结果
    nonisolated static func scanOnce(categories: [CleanCategory]) async -> [CleanFinding] {
        let running = runningAppTokens()
        let exclusions = await MainActor.run { CleanExclusionsStore.shared.items }
        var results: [CleanFinding] = []
        for category in categories {
            results += await Task.detached(priority: .utility) {
                await Self.scanCategory(category, runningTokens: running, exclusions: exclusions)
            }.value
        }
        return results
    }

    // MARK: - 各类别扫描（后台执行）

    nonisolated private static func scanCategory(
        _ category: CleanCategory,
        runningTokens: Set<String>,
        exclusions: [String]
    ) async -> [CleanFinding] {
        switch category {
        case .systemJunk: return await scanSystemJunk(runningTokens: runningTokens, exclusions: exclusions)
        case .sandboxCaches: return await scanSandboxCaches(runningTokens: runningTokens, exclusions: exclusions)
        case .devJunk: return await scanDevJunk(exclusions: exclusions)
        case .trash: return scanTrash(exclusions: exclusions)
        case .largeFiles: return await scanLargeFiles(exclusions: exclusions)
        case .leftovers: return await scanLeftoverData(exclusions: exclusions)
        case .unusedApps: return await scanUnusedApps()
        }
    }

    /// 排除命中：条目名、完整路径或路径前缀（"Downloads" 可整目录排除）
    nonisolated static func isExcluded(_ name: String, path: String, exclusions: [String]) -> Bool {
        guard !exclusions.isEmpty else { return false }
        let loweredName = name.lowercased()
        let loweredPath = path.lowercased()
        for exclusion in exclusions {
            let e = exclusion.lowercased()
            if loweredName == e || loweredPath == e || loweredPath.hasPrefix(e + "/") {
                return true
            }
        }
        return false
    }

    // 系统垃圾：~/Library/Caches 与 ~/Library/Logs 的各子项。
    // Caches 下被开发垃圾白名单覆盖的子目录跳过（防双计数）。
    nonisolated private static func scanSystemJunk(
        runningTokens: Set<String>,
        exclusions: [String]
    ) async -> [CleanFinding] {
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
                    let name = child.lastPathComponent
                    guard !(directory == "Library/Caches"
                        && DevJunkTarget.coveredCacheChildren.contains(name)) else { continue }
                    guard !isExcluded(name, path: "\(directory)/\(name)", exclusions: exclusions) else { continue }
                    group.addTask {
                        let size = await directorySize(child)
                        return size > 0 ? (name, size) : nil
                    }
                }
                for await result in group {
                    if let (name, size) = result {
                        findings.append(
                            CleanFinding(
                                category: .systemJunk,
                                title: name,
                                path: "\(directory)/\(name)",
                                sizeBytes: size,
                                risk: .safe,
                                isRunningApp: runningTokens.contains(name.lowercased())
                            )
                        )
                    }
                }
            }
        }
        return findings
    }

    // 沙盒缓存：App Store 应用（Containers/<bundleID>/Data/Library/Caches）。
    // com.apple.* 系统容器不碰；运行中的应用标记不勾选。
    nonisolated private static func scanSandboxCaches(
        runningTokens: Set<String>,
        exclusions: [String]
    ) async -> [CleanFinding] {
        let home = FileManager.default.homeDirectoryForCurrentUser
        let containers = home.appendingPathComponent("Library/Containers")
        guard let children = try? FileManager.default.contentsOfDirectory(
            at: containers,
            includingPropertiesForKeys: [.isDirectoryKey]
        ) else { return [] }

        return await withTaskGroup(of: CleanFinding?.self) { group in
            for container in children {
                let name = container.lastPathComponent
                guard !name.hasPrefix("com.apple.") else { continue }
                let cacheDir = container.appendingPathComponent("Data/Library/Caches")
                guard FileManager.default.fileExists(atPath: cacheDir.path) else { continue }
                let relative = "Library/Containers/\(name)/Data/Library/Caches"
                guard !isExcluded(name, path: relative, exclusions: exclusions) else { continue }
                group.addTask {
                    let size = await directorySize(cacheDir)
                    guard size >= CleanScanConfig.sandboxCacheMinBytes else { return nil }
                    return CleanFinding(
                        category: .sandboxCaches,
                        title: name,
                        path: relative,
                        sizeBytes: size,
                        risk: .safe,
                        isRunningApp: runningTokens.contains(name.lowercased())
                    )
                }
            }
            var findings: [CleanFinding] = []
            for await result in group {
                if let finding = result { findings.append(finding) }
            }
            return findings
        }
    }

    // 开发垃圾：固定白名单路径 + 模拟器旧运行时设备（运行时过滤）
    nonisolated private static func scanDevJunk(exclusions: [String]) async -> [CleanFinding] {
        let home = FileManager.default.homeDirectoryForCurrentUser

        var findings: [CleanFinding] = []
        await withTaskGroup(of: (String, String, Int64, CleanRisk)?.self) { group in
            for target in DevJunkTarget.all {
                let url = home.appendingPathComponent(target.relativePath)
                guard FileManager.default.fileExists(atPath: url.path) else { continue }
                guard !isExcluded(
                    (target.relativePath as NSString).lastPathComponent,
                    path: target.relativePath,
                    exclusions: exclusions
                ) else { continue }
                group.addTask {
                    let size = await directorySize(url)
                    return size > 0 ? (target.title, target.relativePath, size, target.risk) : nil
                }
            }
            for await result in group {
                if let (title, relative, size, risk) = result {
                    findings.append(
                        CleanFinding(
                            category: .devJunk,
                            title: title,
                            path: relative,
                            sizeBytes: size,
                            risk: risk
                        )
                    )
                }
            }
        }

        // 模拟器旧运行时设备（聚合为一条，extraPaths 按设备逐个删）
        if let simFinding = scanSimulatorOrphanDevices() {
            findings.append(simFinding)
        }
        return findings
    }

    /// 模拟器设备目录不能整体删：只回收运行时已不可用的设备。
    /// 运行时可用性 = device.plist 的 runtime ID（如 iOS-17-2）能在
    /// 运行时卷 / Profiles / Xcode 内置目录中找到对应 .simruntime。
    nonisolated private static func scanSimulatorOrphanDevices() -> CleanFinding? {
        let home = FileManager.default.homeDirectoryForCurrentUser
        let devicesDir = home.appendingPathComponent("Library/Developer/CoreSimulator/Devices")
        guard let children = try? FileManager.default.contentsOfDirectory(
            at: devicesDir,
            includingPropertiesForKeys: [.isDirectoryKey]
        ), children.count > 1 else { return nil } // 只剩 device_set.plist 视为空

        let available = availableSimulatorRuntimeTokens()
        var orphanRelatives: [String] = []
        var orphanDirs: [URL] = []
        for child in children {
            let name = child.lastPathComponent
            if name == "device_set.plist" { continue }
            let runtimeToken: String?
            if let dict = NSDictionary(contentsOfFile: child.appendingPathComponent("device.plist").path),
               let runtimeID = (dict["runtime"] as? String) ?? (dict["runtimeId"] as? String) {
                runtimeToken = normalizeRuntimeToken(runtimeID)
            } else {
                runtimeToken = nil // 读不出 device.plist：损坏/极旧，按孤立处理
            }
            if let runtimeToken, available.contains(runtimeToken) { continue } // 运行时仍可用，跳过
            orphanRelatives.append("Library/Developer/CoreSimulator/Devices/\(name)")
            orphanDirs.append(child)
        }
        guard !orphanDirs.isEmpty else { return nil }

        var total: Int64 = 0
        for dir in orphanDirs {
            let size = directorySizeSync(dir)
            if size > 0 { total += size }
        }
        guard total > 0 else { return nil }
        return CleanFinding(
            category: .devJunk,
            title: "模拟器设备（旧运行时，\(orphanDirs.count) 台）",
            path: "Library/Developer/CoreSimulator/Devices",
            sizeBytes: total,
            risk: .caution,
            extraPaths: orphanRelatives
        )
    }

    /// 已安装模拟器运行时的规范化标识集合（如 "ios-17-2"）
    nonisolated private static func availableSimulatorRuntimeTokens() -> Set<String> {
        var tokens = Set<String>()
        let fm = FileManager.default

        // 运行时卷（Xcode 15+ 下载运行时的挂载点）
        if let volumes = try? fm.contentsOfDirectory(atPath: "/Library/Developer/CoreSimulator/Volumes") {
            volumes.forEach { tokens.insert(normalizeRuntimeToken($0)) }
        }

        // Profiles 目录：系统下载 + Xcode 内置（含 Xcode-beta 等命名变体）
        var profileDirs = [
            "/Library/Developer/CoreSimulator/Profiles/Runtimes",
        ]
        if let apps = try? fm.contentsOfDirectory(atPath: "/Applications") {
            for app in apps where app.hasPrefix("Xcode") && app.hasSuffix(".app") {
                profileDirs.append(
                    "/Applications/\(app)/Contents/Developer/Platforms/iPhoneOS.platform/Library/Developer/CoreSimulator/Profiles/Runtimes"
                )
            }
        }
        for dir in profileDirs {
            guard let runtimes = try? fm.contentsOfDirectory(atPath: dir) else { continue }
            for runtime in runtimes {
                tokens.insert(normalizeRuntimeToken(runtime))
                // Info.plist 的 CFBundleIdentifier（com.apple.CoreSimulator.SimRuntime.iOS-17-2）更可靠
                let info = dir + "/" + runtime + "/Contents/Info.plist"
                if let dict = NSDictionary(contentsOfFile: info),
                   let bundleID = dict["CFBundleIdentifier"] as? String,
                   bundleID.hasPrefix("com.apple.CoreSimulator.SimRuntime.") {
                    tokens.insert(
                        normalizeRuntimeToken(String(bundleID.dropFirst("com.apple.CoreSimulator.SimRuntime.".count)))
                    )
                }
            }
        }
        return tokens
    }

    /// "com.apple.CoreSimulator.SimRuntime.iOS-17-2" / "iOS 17.2.simruntime" → "ios-17-2"
    nonisolated private static func normalizeRuntimeToken(_ raw: String) -> String {
        var value = raw
        for prefix in ["com.apple.CoreSimulator.SimRuntime."] {
            if value.hasPrefix(prefix) { value = String(value.dropFirst(prefix.count)) }
        }
        value = value.replacingOccurrences(of: ".simruntime", with: "")
        return value
            .lowercased()
            .replacingOccurrences(of: " ", with: "-")
            .replacingOccurrences(of: ".", with: "-")
    }

    // 废纸篓：~/.Trash 各项（需要全盘访问权限，无权限时返回空——视图侧有横幅引导）
    nonisolated private static func scanTrash(exclusions: [String]) -> [CleanFinding] {
        let trash = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".Trash")
        guard let children = try? FileManager.default.contentsOfDirectory(
            at: trash,
            includingPropertiesForKeys: [.isDirectoryKey, .fileSizeKey]
        ) else { return [] }

        return children.compactMap { url in
            let name = url.lastPathComponent
            guard !isExcluded(name, path: ".Trash/\(name)", exclusions: exclusions) else { return nil }
            let size = (try? url.resourceValues(forKeys: [.fileSizeKey]))?.fileSize ?? 0
            let total = size > 0 ? Int64(size) : ((try? directorySizeSync(url)) ?? 0)
            guard total > 0 else { return nil }
            return CleanFinding(
                category: .trash,
                title: name,
                path: "~/.Trash/\(name)",
                sizeBytes: total,
                risk: .safe
            )
        }
    }

    // 大文件：用户常用目录 >100MB 的文件（限时保护），带修改时间
    nonisolated private static func scanLargeFiles(exclusions: [String]) async -> [CleanFinding] {
        let home = FileManager.default.homeDirectoryForCurrentUser
        let scanRoots = ["Downloads", "Documents", "Desktop", "Movies"]
        let deadline = Date().addingTimeInterval(CleanScanConfig.largeFileScanTimeout)
        var findings: [CleanFinding] = []

        await withTaskGroup(of: [CleanFinding]?.self) { group in
            for root in scanRoots {
                guard !isExcluded(root, path: root, exclusions: exclusions) else { continue }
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
            includingPropertiesForKeys: [.fileSizeKey, .isRegularFileKey, .contentModificationDateKey],
            options: [.skipsHiddenFiles, .skipsPackageDescendants]
        )
        while let url = enumerator?.nextObject() as? URL {
            if Date() > deadline { return findings } // 超时保护：返回已扫描部分
            guard let values = try? url.resourceValues(
                forKeys: [.fileSizeKey, .isRegularFileKey, .contentModificationDateKey]
            ),
                values.isRegularFile == true,
                let size = values.fileSize,
                Int64(size) > CleanScanConfig.largeFileThreshold
            else { continue }
            findings.append(
                CleanFinding(
                    category: .largeFiles,
                    title: url.lastPathComponent,
                    path: "~/" + root.lastPathComponent + "/" + url.path.dropFirst(root.path.count + 1),
                    sizeBytes: Int64(size),
                    risk: .caution,
                    modifiedAt: values.contentModificationDate
                )
            )
        }
        return findings
    }

    // 应用残留：已卸载应用留在 ~/Library 与家目录的孤儿数据（复用深度卸载服务）
    nonisolated private static func scanLeftoverData(exclusions: [String]) async -> [CleanFinding] {
        let installed = await Task.detached(priority: .userInitiated) {
            UninstallerService.scanApps(includeSizes: false)
        }.value
        let leftovers = await Task.detached(priority: .userInitiated) {
            UninstallerService.scanLeftovers(installedApps: installed)
        }.value
        return leftovers.compactMap { file in
            // "~/Library/..." → "Library/..."（CleanExecutor 按 home 相对路径解析）
            var path = file.path
            while path.hasPrefix("~") || path.hasPrefix("/") { path.removeFirst() }
            let name = (path as NSString).lastPathComponent
            guard !isExcluded(name, path: path, exclusions: exclusions) else { return nil }
            return CleanFinding(
                category: .leftovers,
                title: name,
                path: path,
                sizeBytes: file.sizeBytes,
                risk: .caution
            )
        }
    }

    // 未用应用：非系统应用中 Spotlight 记录的最近使用时间超 90 天（跳转卸载页处理，不可直接清理）
    nonisolated private static func scanUnusedApps() async -> [CleanFinding] {
        let apps = await Task.detached(priority: .userInitiated) {
            UninstallerService.scanApps(includeSizes: false)
        }.value
        let threshold = Date().addingTimeInterval(-Double(CleanScanConfig.unusedAppDays) * 86_400)
        let candidates = apps.filter { !$0.isAppleSystem }.compactMap { app -> (app: UninstallerService.AppRecord, lastUsed: Date)? in
            guard let lastUsed = app.lastUsedAt ?? bundleModifiedDate(app.url) else { return nil }
            guard lastUsed < threshold else { return nil }
            return (app, lastUsed)
        }
        return candidates
            .sorted { $0.lastUsed < $1.lastUsed }
            .prefix(CleanScanConfig.unusedAppLimit)
            .map { app, lastUsed in
                CleanFinding(
                    category: .unusedApps,
                    title: app.name,
                    path: app.url.path,
                    sizeBytes: 0,
                    risk: .caution,
                    modifiedAt: lastUsed
                )
            }
    }

    nonisolated private static func bundleModifiedDate(_ url: URL) -> Date? {
        (try? url.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate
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
