import AppKit
import Foundation
import SwiftUI

// MARK: - 容量格式化（Formatter 复用）

/// 树图里每个方块、状态条每次悬停都要格式化一次容量：复用同一个实例
/// （ByteCountFormatter 不是 Sendable，只在主线程的视图层用）
private enum LensFormat {
    static let fileBytes: ByteCountFormatter = {
        let formatter = ByteCountFormatter()
        formatter.countStyle = .file
        return formatter
    }()
}

private func formatLensBytes(_ bytes: Int64) -> String {
    LensFormat.fileBytes.string(fromByteCount: bytes)
}

// MARK: - 内容类型

/// 方块的颜色：文件夹一律是模块紫（点进去还能看），文件看扩展名，包（.app 这类）
/// 整体算一样东西。
///
/// 试过「文件夹按里面占比最大的内容着色」（DaisyDisk 的做法），在这台机器上
/// 家目录顶层 98 个文件夹几乎全成了灰色「其他」——模型、应用数据、缓存大多没有
/// 扩展名。既闷又不准，不如老实区分「文件夹 / 什么类型的文件」
enum LensKind: CaseIterable, Hashable {
    case folder
    case apps
    case photos
    case movies
    case music
    case documents
    case archives
    case code
    case other

    var title: String {
        switch self {
        case .folder: return "文件夹"
        case .apps: return "应用"
        case .photos: return "照片"
        case .movies: return "影片"
        case .music: return "音乐"
        case .documents: return "文档"
        case .archives: return "压缩包"
        case .code: return "代码"
        case .other: return "其他"
        }
    }

    /// 方块底色。块上的字恒为白色，所以九种都取中深色（白字对比不低于 4.5:1），
    /// 浅色 / 深色外观下是同一组——浅色的纸片上够沉，深色的纸片上够艳
    var color: Color {
        switch self {
        case .folder: return dsHex(0x6D28D9)
        case .apps: return dsHex(0x0E7490)
        case .photos: return dsHex(0xA21CAF)
        case .movies: return dsHex(0x1D4ED8)
        case .music: return dsHex(0x15803D)
        case .documents: return dsHex(0xB45309)
        case .archives: return dsHex(0xBE123C)
        case .code: return dsHex(0x0F766E)
        case .other: return dsHex(0x475569)
        }
    }

    private static let fileKinds: [String: LensKind] = {
        var map: [String: LensKind] = [:]
        func register(_ kind: LensKind, _ extensions: [String]) {
            for ext in extensions { map[ext] = kind }
        }
        register(.photos, ["jpg", "jpeg", "png", "gif", "heic", "heif", "webp", "tif", "tiff", "bmp", "svg",
                           "psd", "ai", "raw", "cr2", "cr3", "nef", "dng", "avif", "ico", "icns", "indd", "eps"])
        register(.movies, ["mp4", "mov", "m4v", "mkv", "avi", "wmv", "flv", "webm", "mpg", "mpeg", "ts",
                           "m2ts", "3gp", "vob", "mxf"])
        register(.music, ["mp3", "m4a", "aac", "wav", "flac", "ogg", "oga", "wma", "aiff", "aif", "alac",
                          "opus", "mid", "midi"])
        register(.documents, ["pdf", "doc", "docx", "txt", "md", "rtf", "pages", "numbers", "key", "xls",
                              "xlsx", "ppt", "pptx", "csv", "epub", "mobi", "tex", "ics"])
        register(.archives, ["zip", "rar", "7z", "tar", "gz", "tgz", "bz2", "xz", "zst", "lz", "lzma", "dmg",
                             "iso", "pkg", "xip", "ipsw", "cab", "deb", "rpm", "jar"])
        register(.code, ["swift", "m", "mm", "h", "hpp", "c", "cc", "cpp", "py", "rb", "go", "rs", "java", "kt",
                         "scala", "js", "jsx", "ts", "tsx", "json", "yaml", "yml", "toml", "plist", "xml",
                         "sh", "bash", "zsh", "sql", "html", "htm", "css", "scss", "vue", "ipynb", "gradle",
                         "cmake", "o", "a", "dylib", "so", "class", "mjs", "cjs", "proto"])
        return map
    }()

    private static let appPackageExtensions: Set<String> = [
        "app", "appex", "prefpane", "plugin", "qlgenerator", "saver", "wdgt", "action", "workflow", "osax",
        "service", "dictionary", "definition", "bundle", "framework", "kext", "xcode", "playground", "mpkg",
    ]

    static func fileKind(_ ext: String) -> LensKind {
        fileKinds[ext.lowercased()] ?? .other
    }

    /// 包（.app 这类）整体的类型；nil = 不特殊对待，照里面的内容算
    static func packageKind(_ ext: String) -> LensKind? {
        switch ext.lowercased() {
        case let value where appPackageExtensions.contains(value): return .apps
        case "photoslibrary", "photolibrary": return .photos
        case "imovielibrary", "tvlibrary", "medialibrary": return .movies
        default: return nil
        }
    }

}

// MARK: - 扫描器

/// 目录扫描器（只读）：固定线程池 + 先进先出的任务队列，按层推进。
///
/// 2026-12-06 重做。旧实现是深度优先递归、到时限直接 break，在这台机器上
/// 把家目录扫成了半张图：预算全花在第一个大目录的深树里，排在后面的同级条目
/// 整段消失（顶层 110 项只剩 43 项，12 GB 的「影片」不见了）却没有任何提示；
/// 而且只建「一层一递归」的整棵树，家目录是 300 万个节点，既建不完也存不起。
///
/// - **每一层的条目一个不丢。** 每个目录的列表一次取全，到时限只是「还没轮到」，
///   结果如实标成下限（`isPartial`）或未知（没列到的目录）；
/// - **只建几层明细。** 根以下第 1…`levels` 层建节点，更深的只把大小记到最近的
///   保留层目录上；再往下由视图在进入时现扫；
/// - **可暂停、可续扫。** 时间预算用完就停（线程挂起、队列原样保留），同一个
///   扫描器再 `run` 一次接着扫；`cancel` 才收线程。快照任何时刻都能取
final class LensScanner: @unchecked Sendable {
    /// 根以下保留几层明细
    static let levels = 3
    /// 工作线程数（含调用 `run` 的那个线程）
    static let workerCount = 8
    /// 挂起（预算用完在等续扫）的线程空闲这么久就自己退：调用方万一忘了 cancel，
    /// 线程和扫描器也不会永远挂着。之后再 `run` 会重新起线程
    private static let idleTimeout: TimeInterval = 120

    private static let keys: Set<URLResourceKey> = [
        .isDirectoryKey, .isRegularFileKey, .isPackageKey, .isSymbolicLinkKey, .fileSizeKey,
    ]

    private struct Job {
        let url: URL
        /// 这个目录自己的节点；nil = 只记大小、不建子节点
        let node: Builder?
        /// 大小记到谁头上：保留层里最近的那个祖先目录
        let owner: Builder
    }

    /// 建到一半的节点。只在扫描器的锁内读写
    private final class Builder {
        let path: String
        let name: String
        let isDirectory: Bool
        let isPackage: Bool
        /// 固定类型（应用这类包不按内容定色）
        let fixedKind: LensKind?
        /// 根是 0。到 `levels` 的目录只量大小、不再展开（见类注释）
        let depth: Int
        weak var parent: Builder?

        /// 直接挂在这里的文件大小（它们没有各自的子节点时才记在这）
        var ownBytes: Int64 = 0
        /// 文件节点用的类型
        var kind: LensKind = .other
        var children: [Builder] = []
        var listed = false
        var unreadable = false
        /// 更深层里有读不了的目录（大小因此只是下限）
        var hasUnreadableContent = false

        init(path: String, name: String, isDirectory: Bool, isPackage: Bool = false, fixedKind: LensKind?, depth: Int) {
            self.path = path
            self.name = name
            self.isDirectory = isDirectory
            self.isPackage = isPackage
            self.fixedKind = fixedKind
            self.depth = depth
        }
    }

    private let condition = NSCondition()
    private let root: Builder
    private let onProgress: (@Sendable (Int, Int64) -> Void)?

    private var queue: [Job] = []
    private var queueHead = 0
    /// 取出但还没做完的任务：算「没量完」时它们也算在内
    private var inFlight: [Job] = []
    /// 排队中 + 进行中的任务数，归零即扫完
    private var pending = 0
    private var deadline: Date?
    private var cancelled = false
    private var workersRunning = 0
    private var seenFiles = 0
    private var seenBytes: Int64 = 0
    private var lastProgressAt = Date.distantPast

    init(directory: URL, onProgress: (@Sendable (Int, Int64) -> Void)? = nil) {
        self.onProgress = onProgress
        let root = Builder(
            path: directory.path, name: directory.lastPathComponent, isDirectory: true, fixedKind: nil, depth: 0
        )
        self.root = root
        queue.append(Job(url: directory, node: root, owner: root))
        pending = 1
    }

    /// 是否已全部扫完
    var isFinished: Bool {
        condition.lock()
        defer { condition.unlock() }
        return pending == 0
    }

    /// 扫到全部完成或预算用完为止（阻塞调用线程，它也参与干活）。
    /// 返回是否已扫完；没扫完的可以再调一次续扫
    @discardableResult
    func run(budget: TimeInterval) -> Bool {
        condition.lock()
        if cancelled || pending == 0 {
            let finished = pending == 0
            condition.unlock()
            return finished
        }
        deadline = Date().addingTimeInterval(budget)
        startWorkersIfNeeded()
        // 上一次停在时限上的线程还挂在 wait 里：叫醒它们一起干
        condition.broadcast()

        var finished = false
        while true {
            if cancelled || pending == 0 {
                finished = pending == 0
                break
            }
            guard let limit = deadline, Date() < limit else {
                finished = false
                break
            }
            guard let job = pop() else {
                // 队列暂时空了但还有活在别的线程手里：等它放出下一个任务，或等到时限
                condition.wait(until: limit)
                continue
            }
            condition.unlock()
            process(job)
            complete(job)
            condition.lock()
        }
        // 到时限时别的线程手上的活马上就完，等它们落地再走，免得快照把刚扫完的记成没量完
        let drainLimit = Date().addingTimeInterval(2)
        while !cancelled && !inFlight.isEmpty { condition.wait(until: drainLimit) }
        condition.unlock()
        return finished
    }

    /// 收线程。之后不能再 `run`
    func cancel() {
        condition.lock()
        cancelled = true
        condition.broadcast()
        condition.unlock()
    }

    /// 当前这一刻的树。还在排队 / 进行中的任务所属的目录都标成「没量完」
    func snapshot() -> LensViewModel.Node {
        condition.lock()
        defer { condition.unlock() }

        var unfinished = Set<ObjectIdentifier>()
        func mark(_ start: Builder) {
            var node: Builder? = start
            while let current = node {
                unfinished.insert(ObjectIdentifier(current))
                node = current.parent
            }
        }
        for index in queueHead..<queue.count { mark(queue[index].node ?? queue[index].owner) }
        for job in inFlight { mark(job.node ?? job.owner) }

        return finish(root, unfinished: unfinished, isRoot: true)!
    }

    // MARK: 线程池

    private func startWorkersIfNeeded() {
        while workersRunning < Self.workerCount - 1 {
            workersRunning += 1
            let scanner = self
            DispatchQueue.global(qos: .userInitiated).async { scanner.workerLoop() }
        }
    }

    private func workerLoop() {
        while true {
            condition.lock()
            while true {
                if cancelled || pending == 0 {
                    workersRunning -= 1
                    condition.broadcast()
                    condition.unlock()
                    return
                }
                if let job = pop() {
                    condition.unlock()
                    process(job)
                    complete(job)
                    break
                }
                // 队列暂时空了，或者时限到了：挂着等下一次 run / cancel
                if !condition.wait(until: Date().addingTimeInterval(Self.idleTimeout)) {
                    workersRunning -= 1
                    condition.unlock()
                    return
                }
            }
        }
    }

    /// 取下一个任务（调用方持锁）。时限到了返回 nil
    private func pop() -> Job? {
        guard queueHead < queue.count, let limit = deadline, Date() < limit else { return nil }
        let job = queue[queueHead]
        queueHead += 1
        inFlight.append(job)
        if queueHead > 4096, queueHead * 2 > queue.count {
            queue.removeFirst(queueHead)
            queueHead = 0
        }
        return job
    }

    private func complete(_ job: Job) {
        condition.lock()
        inFlight.removeAll { $0.url == job.url }
        pending -= 1
        if pending == 0 || inFlight.isEmpty { condition.broadcast() }
        // 扫完的最后一拍一定报：小目录 0.2 秒内就扫完，按节流只报得到第一拍
        let (filesSoFar, bytesSoFar) = (seenFiles, seenBytes)
        let reportNow = pending == 0 && !cancelled
        condition.unlock()
        if reportNow { onProgress?(filesSoFar, bytesSoFar) }
    }

    // MARK: 干活

    /// 列一个目录：它的每个条目要么成为子节点、要么把大小记到 owner 上，
    /// 子目录各自变成一个新任务排到队尾
    private func process(_ job: Job) {
        var files: [Builder] = []
        var folders: [Builder] = []
        var jobs: [Job] = []
        var directBytes: Int64 = 0
        var fileCount = 0
        var failed = false

        do {
            let entries = try FileManager.default.contentsOfDirectory(
                at: job.url, includingPropertiesForKeys: Array(Self.keys)
            )
            for entry in entries {
                guard let values = try? entry.resourceValues(forKeys: Self.keys) else { continue }
                // 符号链接不跟随：既防成环，也防同一份大小被算两遍
                if values.isSymbolicLink == true { continue }
                let ext = entry.pathExtension

                if values.isDirectory == true {
                    let isPackage = values.isPackage == true
                    if let node = job.node {
                        let child = Builder(
                            path: entry.path, name: entry.lastPathComponent, isDirectory: true,
                            isPackage: isPackage, fixedKind: LensKind.packageKind(ext), depth: node.depth + 1
                        )
                        child.parent = node
                        folders.append(child)
                        // 包不展开（对用户它是一样东西）；到了保留的最后一层也不再往下建节点。都只量大小
                        let openable = !isPackage && child.depth < Self.levels
                        jobs.append(openable
                            ? Job(url: entry, node: child, owner: child)
                            : Job(url: entry, node: nil, owner: child))
                    } else {
                        jobs.append(Job(url: entry, node: nil, owner: job.owner))
                    }
                } else if values.isRegularFile == true, let size = values.fileSize {
                    let kind = LensKind.fileKind(ext)
                    fileCount += 1
                    if let node = job.node {
                        let child = Builder(
                            path: entry.path, name: entry.lastPathComponent, isDirectory: false,
                            fixedKind: nil, depth: node.depth + 1
                        )
                        child.parent = node
                        child.kind = kind
                        child.ownBytes = Int64(size)
                        files.append(child)
                    } else {
                        directBytes += Int64(size)
                    }
                }
            }
        } catch {
            failed = true
        }

        condition.lock()
        if failed {
            // 读不了（没权限 / 刚被删）：如实标出来。只记大小的那层没有自己的节点，
            // 记到它的 owner 上——那个目录的大小因此只是下限
            job.owner.hasUnreadableContent = true
            job.node?.unreadable = true
        }
        if let node = job.node, !failed {
            node.listed = true
            node.children.append(contentsOf: files)
            node.children.append(contentsOf: folders)
        }
        job.owner.ownBytes += directBytes
        for newJob in jobs { queue.append(newJob) }
        pending += jobs.count
        seenFiles += fileCount
        seenBytes += directBytes + files.reduce(0) { $0 + $1.ownBytes }

        let reportNow = Date().timeIntervalSince(lastProgressAt) >= 0.2
        if reportNow { lastProgressAt = Date() }
        if !jobs.isEmpty { condition.broadcast() }
        let (filesSoFar, bytesSoFar) = (seenFiles, seenBytes)
        condition.unlock()
        if reportNow { onProgress?(filesSoFar, bytesSoFar) }
    }

    // MARK: 收尾

    /// 调用方持锁。空目录不返回节点，根除外（页面靠它区分「空的」和「没扫」）
    private func finish(
        _ builder: Builder, unfinished: Set<ObjectIdentifier>, isRoot: Bool = false
    ) -> LensViewModel.Node? {
        let hasPendingWork = unfinished.contains(ObjectIdentifier(builder))
        if !builder.isDirectory {
            guard builder.ownBytes > 0 else { return nil }
            return LensViewModel.Node(
                path: builder.path, name: builder.name, sizeBytes: builder.ownBytes,
                isDirectory: false, kind: builder.kind
            )
        }

        var children = builder.children.compactMap { finish($0, unfinished: unfinished) }
        children.sort { $0.sizeBytes > $1.sizeBytes }
        let partial = hasPendingWork || builder.unreadable || builder.hasUnreadableContent
            || children.contains { $0.isPartial }
        let size = builder.ownBytes + children.reduce(0) { $0 + $1.sizeBytes }
        // 空的条目不画。例外留着如实显示：读不了的、还没轮到的（大小未知）、
        // 以及里面只有读不了 / 没轮到的内容的目录
        let keepsThoughEmpty = isRoot || builder.unreadable || hasPendingWork
            || children.contains { $0.isUnreadable || $0.isUnsized }
        if size == 0, !keepsThoughEmpty { return nil }

        var node = LensViewModel.Node(
            path: builder.path, name: builder.name, sizeBytes: size, isDirectory: true,
            kind: builder.fixedKind ?? (builder.isPackage ? .other : .folder)
        )
        node.children = children
        node.isExpanded = builder.listed && !builder.isPackage && !builder.unreadable
        node.isPartial = partial
        node.isUnreadable = builder.unreadable
        return node
    }
}

// MARK: - 视图模型

/// 磁盘可视化的状态：当前在第几层、面包屑、扫描的启停。
///
/// 没展开的目录（只量了大小）点进去现扫，扫完的结果沿着面包屑写回各级祖先，
/// 所以「返回上一级」看到的大小始终和里面的一致
@MainActor
final class LensViewModel: ObservableObject {
    struct Node: Identifiable, Hashable {
        var id: String { path }
        var path: String
        var name: String
        var sizeBytes: Int64
        var isDirectory: Bool
        var kind: LensKind
        var children: [Node] = []
        /// 子项已列出（进去直接看）；false = 只量了大小或还没量到，进去时现扫
        var isExpanded = false
        /// 大小不完整（扫描停在时限上、没权限……），只是下限
        var isPartial = false
        /// 没有读取权限，或目录已经不在了
        var isUnreadable = false

        var url: URL { URL(fileURLWithPath: path) }
        /// 大小未知的目录：显示成「未量到」，点进去现扫
        var isUnsized: Bool { sizeBytes == 0 && isPartial && !isExpanded }
        /// 点了有反应：聚合块（没有路径）除外
        var isEnterable: Bool { !path.isEmpty }
        /// 给人看的名字：应用包不带 .app（访达也不显示）
        var displayName: String {
            pathExtension.lowercased() == "app" ? String(name.dropLast(4)) : name
        }
        private var pathExtension: String { (path as NSString).pathExtension }

        /// 「12.3 GB」「≥ 12.3 GB」「未量到」「无法读取」
        var sizeText: String {
            if isUnreadable { return "无法读取" }
            if isUnsized { return "未量到" }
            return (isPartial ? "≥ " : "") + formatLensBytes(sizeBytes)
        }

        /// 「12.3 GB · 38%」
        func detailText(levelBytes: Int64) -> String {
            guard !isUnreadable, !isUnsized, levelBytes > 0 else { return sizeText }
            let percent = Double(sizeBytes) / Double(levelBytes) * 100
            let number: String
            if percent >= 10 {
                number = String(format: "%.0f%%", percent)
            } else if percent >= 1 {
                number = String(format: "%.1f%%", percent)
            } else {
                number = "<1%"
            }
            return "\(sizeText) · \(number)"
        }

        /// 把子项换成新版，自己的大小跟着重算（已列出的目录，大小 = 各子项之和）
        func replacing(child: Node) -> Node {
            guard let index = children.firstIndex(where: { $0.path == child.path }) else { return self }
            var copy = self
            copy.children[index] = child
            copy.sizeBytes = copy.children.reduce(0) { $0 + $1.sizeBytes }
            copy.isPartial = copy.children.contains { $0.isPartial }
            return copy
        }
    }

    struct ScanProgress: Equatable {
        var files = 0
        var bytes: Int64 = 0
    }

    struct Feedback: Equatable {
        let text: String
        let kind: ToastKind
    }

    /// 当前这一级的合计读数（状态条用）
    struct LevelStats: Equatable {
        var bytes: Int64 = 0
        var count = 0
        /// 大小只是下限的条目数
        var partial = 0
        /// 没有读取权限的条目数
        var unreadable = 0
    }

    enum Phase: Equatable {
        case idle
        case scanning(String)
        case done
    }

    /// 单次扫描的时间预算（秒）。到点先出图，没量完的可以续扫。
    /// 旧值 20：这台机器的家目录离线测 17 秒扫完，但 app 里和别的活抢资源会慢一点，
    /// 真实进程实测每次都差一点点撞线，一进页面就挂着「1 项没量完」的提示
    nonisolated static let scanTimeBudget: TimeInterval = 30

    #if DEBUG
    /// 离线测试的注入点：把时间预算压到很小，复现「扫到时限」
    nonisolated(unsafe) static var scanBudgetOverride: TimeInterval?
    #endif

    nonisolated static var effectiveBudget: TimeInterval {
        #if DEBUG
        if let override = scanBudgetOverride { return override }
        #endif
        return scanTimeBudget
    }
    /// 一层最多画这么多块
    nonisolated static let displayLimit = 200
    /// 大头至少画这么多块，才开始收「其余」
    nonisolated private static let shownMinimum = 12
    /// 大小未知的目录单独留这么多个（见 refreshStats）
    nonisolated private static let unsizedLimit = 12

    @Published private(set) var phase: Phase = .idle
    @Published private(set) var current: Node?
    @Published private(set) var breadcrumbs: [Node] = []
    /// 当前这一级画得出来的条目：树图、图例、悬停读数共用，免得每悬停一次重算
    @Published private(set) var visible: [Node] = []
    /// 画出来的方块合计（算「占本级百分比」用）
    @Published private(set) var visibleBytes: Int64 = 0
    /// 被收进「其余 N 项」聚合块的条目
    @Published private(set) var remainder: [Node] = []
    /// 正在看的是「其余 N 项」那一层（同一个目录，换一批方块；点返回回到本级的图）
    @Published private(set) var showsRemainder = false
    /// 「其余」那一层里小到没画的条目数
    @Published private(set) var hiddenCount = 0
    @Published private(set) var stats = LevelStats()
    /// 当前这一级的内容换了一次就 +1：树图靠它判断要不要重排
    @Published private(set) var revision = 0
    @Published private(set) var progress = ScanProgress()
    /// 这一级的扫描器还挂着（停在了时限上）——「继续扫描」能直接接着扫
    @Published private(set) var canResume = false
    @Published private(set) var isTrashing = false
    @Published private(set) var feedback: Feedback?

    private var scanTask: Task<Void, Never>?
    private var feedbackTask: Task<Void, Never>?
    private var activeScanner: LensScanner?
    private var pausedScanner: LensScanner?
    private var scanToken = UUID()

    var isScanning: Bool {
        if case .scanning = phase { return true }
        return false
    }

    // MARK: 扫描

    /// 从头扫一个目录（进入这一页 / 选目录 / 大文件行定位）
    func scan(directory: URL) {
        interruptScan()
        breadcrumbs.removeAll()
        showsRemainder = false
        #if DEBUG
        // 自检：把「开始扫描」记进 -clean.debugStateLog，验证这一页是进了才扫
        CleanModule.debugNote("[lens-debug] scan-start \(directory.path)")
        #endif
        let placeholder = Node(
            path: directory.path, name: directory.lastPathComponent,
            sizeBytes: 0, isDirectory: true, kind: .folder
        )
        show(placeholder)
        startScan(placeholder)
    }

    /// 进入一个方块。已展开的直接看；没展开的现扫
    func drill(into node: Node) {
        guard node.isEnterable, node.isDirectory, let parent = current else { return }
        interruptScan()
        showsRemainder = false
        // 点的是当前一层的直接子项时只进一级；万一隔着几层（同一棵预扫出来的树里跳），
        // 中间几级也要进面包屑，路径才是真的
        var level = parent
        while level.path != node.path,
              let next = level.children.first(where: { node.path.hasPrefix($0.path + "/") }),
              next.path != node.path {
            breadcrumbs.append(level)
            level = next
        }
        breadcrumbs.append(level)
        show(node)
        if node.isExpanded {
            phase = .done
        } else {
            startScan(node)
        }
    }

    /// 回到上一级；传下标则回到面包屑里的某一级
    func goBack(to index: Int? = nil) {
        // 「其余 N 项」不是真的目录：先退回本级的图
        if index == nil, showsRemainder {
            interruptScan()
            showsRemainder = false
            refreshStats()
            return
        }
        interruptScan()
        showsRemainder = false
        guard let index = index ?? breadcrumbs.indices.last, breadcrumbs.indices.contains(index) else { return }
        let node = breadcrumbs[index]
        breadcrumbs.removeSubrange(index...)
        show(node)
        phase = .done
    }

    /// 状态条上的「继续扫描」：这一级的扫描器还挂着就接着扫，否则重扫当前目录
    func continueScan() {
        guard let current, !isScanning else { return }
        if let scanner = pausedScanner {
            pausedScanner = nil
            startScan(current, resuming: scanner)
        } else {
            startScan(current)
        }
    }

    /// 点聚合块「其余 N 项」：换到看这些条目的那一层
    func showRemainder() {
        guard !remainder.isEmpty, !showsRemainder else { return }
        interruptScan()
        showsRemainder = true
        refreshStats()
    }

    /// 离开这一页：扫描别空跑。已经量到的部分由任务装回树里，回来接着看
    func suspendScan() {
        scanTask?.cancel()
        activeScanner?.cancel()
        pausedScanner?.cancel()
        pausedScanner = nil
        canResume = false
    }

    /// 离开这一级或从头重扫之前：正在跑的扫描叫停、挂起的扫描器丢掉。
    /// scanToken 换新，被叫停的任务回来时对不上号，不会把半截结果装进别的一级
    private func interruptScan() {
        scanToken = UUID()
        scanTask?.cancel()
        scanTask = nil
        activeScanner?.cancel()
        activeScanner = nil
        pausedScanner?.cancel()
        pausedScanner = nil
        canResume = false
    }

    private func startScan(_ placeholder: Node, resuming existing: LensScanner? = nil) {
        let scanner = existing ?? LensScanner(directory: placeholder.url) { [weak self] files, bytes in
            Task { @MainActor [weak self] in self?.progress = ScanProgress(files: files, bytes: bytes) }
        }
        activeScanner = scanner
        pausedScanner = nil
        canResume = false
        progress = ScanProgress()
        phase = .scanning(placeholder.name)
        let token = scanToken

        scanTask = Task { [weak self] in
            let result = await Task.detached(priority: .userInitiated) { () -> (finished: Bool, tree: Node) in
                scanner.run(budget: LensViewModel.effectiveBudget)
                return (scanner.isFinished, scanner.snapshot())
            }.value
            guard let self, self.scanToken == token else {
                scanner.cancel()
                return
            }
            self.scanTask = nil
            self.activeScanner = nil
            self.phase = .done
            self.install(result.tree, inPlaceOf: placeholder)
            // 被叫停过（离开这一页）或已扫完：扫描器不留
            self.canResume = !Task.isCancelled && !result.finished
            self.pausedScanner = self.canResume ? scanner : nil
            if !self.canResume { scanner.cancel() }
        }
    }

    /// 把扫完的树装到当前这一级，并沿着面包屑写回各级祖先手里的旧副本
    private func install(_ snapshot: Node, inPlaceOf placeholder: Node) {
        var node = snapshot
        // 现扫又停在时限上时，新量到的下限可能比上层当初记的还小：那个旧值更接近真值，留着
        if node.isPartial, !placeholder.isExpanded, node.sizeBytes < placeholder.sizeBytes {
            node.sizeBytes = placeholder.sizeBytes
        }
        commit(node)
    }

    private func commit(_ node: Node) {
        current = node
        var child = node
        for index in stride(from: breadcrumbs.count - 1, through: 0, by: -1) {
            breadcrumbs[index] = breadcrumbs[index].replacing(child: child)
            child = breadcrumbs[index]
        }
        refreshStats()
    }

    /// 换到另一级：只换当前节点和面包屑之外的派生状态
    private func show(_ node: Node) {
        current = node
        refreshStats()
    }

    private func refreshStats() {
        guard let node = current else {
            visible = []
            visibleBytes = 0
            remainder = []
            hiddenCount = 0
            stats = LevelStats()
            revision += 1
            return
        }
        let unsized = node.children.filter(\.isUnsized)
        let shownUnsized = Array(unsized.prefix(Self.unsizedLimit))
        let (head, rest) = Self.head(of: node.children.filter { !$0.isUnsized })
        remainder = rest + Array(unsized.dropFirst(shownUnsized.count))
        if showsRemainder, remainder.isEmpty { showsRemainder = false }

        var shown: [Node]
        if showsRemainder {
            // 「其余」自己也有长尾：同样只画大头，太小的如实报个数
            let (inner, dropped) = Self.head(of: remainder)
            shown = inner
            hiddenCount = dropped.count
        } else {
            hiddenCount = 0
            shown = head + shownUnsized
            if !remainder.isEmpty {
                shown.append(Self.aggregate(of: remainder))
            }
        }
        visible = shown
        visibleBytes = shown.reduce(0) { $0 + $1.sizeBytes }
        var stats = LevelStats()
        stats.bytes = node.sizeBytes
        stats.count = node.children.count
        stats.partial = node.children.filter(\.isPartial).count
        stats.unreadable = node.children.filter(\.isUnreadable).count
        self.stats = stats
        revision += 1
    }

    /// 「其余 N 项」聚合块：没有路径、不能进，点了换到「其余」那一层
    nonisolated static func aggregate(of rest: [Node]) -> Node {
        var node = Node(
            path: "", name: "其余 \(rest.count) 项",
            sizeBytes: rest.reduce(0) { $0 + $1.sizeBytes }, isDirectory: false, kind: .other
        )
        node.isPartial = rest.contains { $0.isPartial }
        return node
    }

    /// 从大到小画到大头画完为止（累计够 99.2%，且至少 `shownMinimum` 块，至多 `displayLimit` 块），
    /// 再往后的每一块都不到千分之八——家目录顶层这种长尾会把右下角挤成一片点不到的噪点。
    /// 返回（画出来的，其余的），条目必须已从大到小排好。
    /// 大小未知的目录不在这里管：它们排不进比例，单独留位（见 refreshStats）
    nonisolated static func head(of sorted: [Node]) -> (head: [Node], rest: [Node]) {
        let total = sorted.reduce(0) { $0 + $1.sizeBytes }
        var running: Int64 = 0
        var count = 0
        for (index, child) in sorted.enumerated() {
            running += child.sizeBytes
            count = index + 1
            if count >= displayLimit { break }
            if count >= shownMinimum, running >= total - total / 125 { break }
        }
        return (Array(sorted.prefix(count)), Array(sorted.dropFirst(count)))
    }

    // MARK: 清理

    /// 移到废纸篓（能找回，所以不另加确认——确认只留给「清空废纸篓」）。
    /// 树只在东西确实移走之后才改，移不动的原样留着
    func trash(_ node: Node) {
        guard node.isEnterable, !isTrashing else { return }
        let url = node.url
        isTrashing = true
        Task { @MainActor in
            let outcome = await TrashRecycler.recycle([url])
            isTrashing = false
            guard outcome.recycled.contains(where: { $0.path == url.path }) else {
                notify("没能移到废纸篓：可能没有权限，或正在使用", kind: .warning)
                return
            }
            // 等待期间用户可能已经换到别的一级：那一层没有这一项就什么都不动
            if let level = current, let index = level.children.firstIndex(where: { $0.path == node.path }) {
                var updated = level
                let removed = updated.children.remove(at: index)
                updated.sizeBytes = max(0, updated.sizeBytes - removed.sizeBytes)
                updated.isPartial = updated.children.contains { $0.isPartial }
                commit(updated)
            }
            notify("已移到废纸篓：\(node.displayName)（\(node.sizeText)）", kind: .success)
        }
    }

    private func notify(_ text: String, kind: ToastKind) {
        withAnimation(.easeOut(duration: 0.18)) { feedback = Feedback(text: text, kind: kind) }
        feedbackTask?.cancel()
        feedbackTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(2.6))
            guard let self, !Task.isCancelled else { return }
            withAnimation(.easeIn(duration: 0.2)) { self.feedback = nil }
        }
    }

    deinit {
        activeScanner?.cancel()
        pausedScanner?.cancel()
    }
}

// MARK: - 页面

/// 磁盘可视化页：工具条（面包屑 + 动作）+ 树图卡片 + 状态条（读数 / 图例）。
///
/// 交互：点方块——文件是选中（工具条出「移到废纸篓」），文件夹是进入；
/// 按住 ⌥ 点文件夹才是选中它（整个文件夹送废纸篓不该是点一下就发生的事）。
/// 清理入口只有工具栏按钮，树图上没有 contextMenu
struct SpaceLensView: View {
    @ObservedObject var router: CleanWindowRouter
    @StateObject private var viewModel = LensViewModel()
    /// 选中的方块（按路径记：树刷新之后还能对上）
    @State private var selectedPath: String?
    @State private var hoveredPath: String?
    /// 慢扫描才转圈：0.25 秒内扫完的不闪一下转圈
    @State private var spinnerVisible = false
    @State private var spinnerTask: Task<Void, Never>?
    @Environment(\.dsExpressive) private var expressive

    private var cardShape: RoundedRectangle {
        RoundedRectangle(cornerRadius: DS.Radius.card, style: .continuous)
    }

    var body: some View {
        VStack(spacing: DS.Space.s3) {
            toolbar
            mapCard
            statusBar
        }
        .padding(.top, DS.Space.s2)
        .padding(.bottom, DS.Space.s3)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        // 进入这一页才开始扫（否则一开窗就扫整个家目录）。这一页和别的页一样常驻在
        // ZStack 里靠透明度切换，onAppear 在开窗时就会触发，所以挂在页切换上
        .onChange(of: router.page, initial: true) { _, page in
            if page == .spaceLens {
                startScanIfNeeded()
            } else {
                viewModel.suspendScan()
            }
        }
        // 已经停在这一页时再从大文件行跳过来：页不变，靠请求变化接住
        .onChange(of: router.lensRequest) { _, _ in startScanIfNeeded() }
        .onChange(of: viewModel.phase) { _, phase in
            guard case .scanning = phase else {
                spinnerTask?.cancel()
                spinnerVisible = false
                return
            }
            spinnerTask?.cancel()
            spinnerTask = Task {
                try? await Task.sleep(for: .seconds(0.25))
                if !Task.isCancelled { spinnerVisible = true }
            }
        }
    }

    private var isScanning: Bool { viewModel.isScanning }

    /// 页切换与定位请求共用一个入口：切页 + 定位在同一次更新里到达时，
    /// 第一个处理器消费掉请求并开扫，第二个看到正在扫描，什么也不做
    private func startScanIfNeeded() {
        guard router.page == .spaceLens else { return }
        if let request = router.lensRequest {
            router.lensRequest = nil
            viewModel.scan(directory: request.url)
        } else if case .idle = viewModel.phase {
            viewModel.scan(directory: FileManager.default.homeDirectoryForCurrentUser)
        }
    }

    // MARK: 工具条

    private var toolbar: some View {
        HStack(spacing: DS.Space.s2) {
            backButton
            pathBar
            Spacer(minLength: DS.Space.s2)
            // 窗口窄的时候动作按钮不让位，让路径去截断
            if let node = selectedNode {
                selectionActions(node)
                    .layoutPriority(1)
            }
            revealCurrentButton
            CareActionButton("选择目录…", systemImage: "folder", tint: .neutral, enabled: !isScanning) {
                chooseDirectory()
            }
            .layoutPriority(1)
            CareActionButton("重新扫描", systemImage: "arrow.clockwise", enabled: !isScanning) {
                viewModel.continueScan()
            }
            .layoutPriority(1)
        }
        .animation(expressive ? DS.Motion.quick : nil, value: selectedPath)
    }

    /// 当前文件夹在 Finder 里显示——没选中方块时，这是去 Finder 的唯一一条路
    ///（「其余」里太小的条目、长尾都靠它兜底）
    private var revealCurrentButton: some View {
        Button {
            if let current = viewModel.current {
                NSWorkspace.shared.activateFileViewerSelecting([current.url])
            }
        } label: {
            Image(systemName: "magnifyingglass.circle")
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(CMM.accent)
                .frame(width: 24, height: 24)
                .background(Circle().fill(CMM.pill))
                .contentShape(Circle())
        }
        .buttonStyle(DSPressButtonStyle())
        .help("在 Finder 中显示当前文件夹")
        .accessibilityLabel("在 Finder 中显示当前文件夹")
        .layoutPriority(1)
    }

    private var backButton: some View {
        Button {
            selectedPath = nil
            viewModel.goBack()
        } label: {
            Image(systemName: "chevron.left")
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(viewModel.breadcrumbs.isEmpty && !viewModel.showsRemainder ? CMM.textDim : CMM.accent)
                .frame(width: 24, height: 24)
                .background(Circle().fill(CMM.pill))
                .contentShape(Circle())
        }
        .buttonStyle(DSPressButtonStyle())
        .disabled(viewModel.breadcrumbs.isEmpty && !viewModel.showsRemainder)
        .help("返回上一级")
        .accessibilityLabel("返回上一级")
    }

    /// 面包屑。路径最多亮出三级（根 + 最近两级），再往中间的收进「⋯」菜单——
    /// 文字先于布局被截断，靠「放不下再换一版」的写法实际永远走不到第二版
    @ViewBuilder
    private var pathBar: some View {
        if let current = viewModel.current {
            // 看「其余 N 项」时，当前目录退成可以点的一级
            let ancestors = viewModel.showsRemainder ? viewModel.breadcrumbs + [current] : viewModel.breadcrumbs
            let steps = Array(ancestors.enumerated())
            // 下标是原数组里的位置（goBack 用它）
            let shown = ancestors.count > 3
                ? [steps[0]] + Array(steps.suffix(2))
                : steps
            let omitted = ancestors.count > 3 ? Array(steps.dropFirst().dropLast(2)) : []

            HStack(spacing: 2) {
                ForEach(shown, id: \.offset) { index, node in
                    if index == ancestors.count - 2, !omitted.isEmpty {
                        omittedMenu(omitted)
                        crumbSeparator
                    }
                    PathCrumb(node: node) { viewModel.goBack(to: index) }
                    crumbSeparator
                }
                if viewModel.showsRemainder {
                    levelTitle("其余 \(viewModel.remainder.count) 项")
                } else {
                    currentCrumb(current)
                }
            }
        }
    }

    /// 被收起来的中间几级
    private func omittedMenu(_ steps: [(offset: Int, element: LensViewModel.Node)]) -> some View {
        Menu {
            ForEach(steps, id: \.offset) { index, node in
                Button(node.displayName) { viewModel.goBack(to: index) }
            }
        } label: {
            Image(systemName: "ellipsis")
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(CMM.textSub)
                .frame(width: 22, height: 20)
                .contentShape(Rectangle())
        }
        .menuStyle(.button)
        .buttonStyle(.plain)
        .menuIndicator(.hidden)
        .fixedSize()
        .accessibilityLabel("中间的 \(steps.count) 级")
    }

    private var crumbSeparator: some View {
        Image(systemName: "chevron.right")
            .font(.system(size: 9, weight: .semibold))
            .foregroundStyle(CMM.textDim)
            .accessibilityHidden(true)
    }

    private func currentCrumb(_ node: LensViewModel.Node) -> some View {
        HStack(spacing: 5) {
            if isHome(node) {
                Image(systemName: "house.fill")
                    .font(.system(size: 11))
                    .foregroundStyle(CMM.accent)
                    .accessibilityHidden(true)
            }
            levelTitle(node.displayName)
        }
    }

    /// 当前这一级的名字。窗口窄的时候它先让位（动作按钮不让）
    private func levelTitle(_ text: String) -> some View {
        Text(text)
            .font(.system(size: 12, weight: .semibold))
            .foregroundStyle(.primary)
            .lineLimit(1)
            .truncationMode(.middle)
            .frame(maxWidth: 260, alignment: .leading)
    }

    private func isHome(_ node: LensViewModel.Node) -> Bool {
        node.path == FileManager.default.homeDirectoryForCurrentUser.path
    }

    @ViewBuilder
    private func selectionActions(_ node: LensViewModel.Node) -> some View {
        if node.isExpanded {
            CareActionButton("进入", systemImage: "chevron.right") {
                selectedPath = nil
                viewModel.drill(into: node)
            }
        }
        CareActionButton("在 Finder 中显示", systemImage: "magnifyingglass", tint: .neutral) {
            NSWorkspace.shared.activateFileViewerSelecting([node.url])
        }
        CareActionButton("移到废纸篓", systemImage: "trash", tint: .danger, enabled: !viewModel.isTrashing) {
            selectedPath = nil
            viewModel.trash(node)
        }
    }

    // MARK: 树图卡片

    private var mapCard: some View {
        ZStack {
            cardShape.fill(CMM.card)
            mapContent
        }
        .overlay { cardShape.strokeBorder(CMM.cardBorder, lineWidth: 1) }
        .overlay(alignment: .bottom) {
            if let message = viewModel.feedback {
                DSToast(text: message.text, kind: message.kind)
                    .padding(.bottom, DS.Space.s3)
                    .transition(.opacity.combined(with: .move(edge: .bottom)))
            }
        }
        .clipShape(cardShape)
    }

    @ViewBuilder
    private var mapContent: some View {
        let node = viewModel.current
        switch viewModel.phase {
        case .idle:
            placeholderView(
                symbol: "chart.pie", title: "选择一个目录开始",
                description: "方块按大小画、按内容着色，点击文件夹逐层看下去"
            )
        case .scanning(let name):
            if let node, node.isExpanded {
                // 重扫 / 续扫：旧图先留着（压暗、不可点），顶上一条进度
                treemap(node)
                    .opacity(0.5)
                    .overlay(alignment: .top) { scanningBanner(name) }
            } else if spinnerVisible {
                scanningView(name)
            }
        case .done:
            if let node {
                if node.children.isEmpty {
                    if node.isUnreadable {
                        placeholderView(
                            symbol: "lock.fill", title: "无法读取这个目录",
                            description: "iMac 没有访问权限，可在 系统设置 → 隐私与安全性 → 完全磁盘访问 中开启"
                        )
                    } else if !node.isExpanded, node.isPartial {
                        interruptedView
                    } else {
                        placeholderView(symbol: "tray", title: "空目录", description: "这里没有占空间的内容")
                    }
                } else {
                    treemap(node)
                }
            }
        }
    }

    private func treemap(_ node: LensViewModel.Node) -> some View {
        TreemapView(
            blocks: viewModel.visible,
            levelBytes: viewModel.visibleBytes,
            revision: viewModel.revision,
            selectedPath: selectedPath,
            hoveredPath: hoveredPath,
            interactive: !isScanning,
            onTap: { hit in
                if hit.path.isEmpty {
                    // 聚合块：进去看被收起来的这一批
                    selectedPath = nil
                    viewModel.showRemainder()
                } else if hit.isDirectory {
                    // 整个文件夹送废纸篓不该是点一下就发生的事：⌥ 点按才是选中它
                    if NSEvent.modifierFlags.contains(.option) {
                        selectedPath = hit.path
                    } else {
                        selectedPath = nil
                        viewModel.drill(into: hit)
                    }
                } else {
                    selectedPath = hit.path
                }
            },
            onHover: { hoveredPath = $0?.path }
        )
        .padding(DS.Space.s2)
    }

    private func scanningView(_ name: String) -> some View {
        VStack(spacing: DS.Space.s3) {
            ProgressView()
                .controlSize(.large)
                .tint(CMM.accent)
            Text("正在扫描「\(name)」…")
                .font(.system(size: 14, weight: .semibold))
            Text(progressText)
                .font(.system(size: 12).monospacedDigit())
                .foregroundStyle(CMM.textSub)
        }
        .padding(DS.Space.s4)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func scanningBanner(_ name: String) -> some View {
        HStack(spacing: DS.Space.s2) {
            ProgressView()
                .controlSize(.small)
                .tint(CMM.accent)
            Text("正在重新扫描「\(name)」… \(progressText)")
                .font(.system(size: 12).monospacedDigit())
                .foregroundStyle(.primary)
                .lineLimit(1)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 6)
        .background(Capsule().fill(CMM.cardHover))
        .overlay { Capsule().strokeBorder(CMM.cardBorder, lineWidth: 1) }
        .padding(.top, DS.Space.s3)
    }

    private var progressText: String {
        "已查看 \(viewModel.progress.files.formatted()) 个文件 · \(formatLensBytes(viewModel.progress.bytes)) · 最多 \(Int(LensViewModel.effectiveBudget)) 秒"
    }

    private var interruptedView: some View {
        VStack(spacing: DS.Space.s3) {
            Image(systemName: "clock.badge.exclamationmark")
                .font(.system(size: 28))
                .foregroundStyle(CMM.orange)
                .accessibilityHidden(true)
            Text("扫描被中断，还没量到内容")
                .font(.system(size: 14, weight: .semibold))
            CareActionButton("重新扫描", systemImage: "arrow.clockwise", size: .regular) {
                viewModel.continueScan()
            }
        }
        .padding(DS.Space.s4)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func placeholderView(symbol: String, title: String, description: String) -> some View {
        VStack(spacing: DS.Space.s2) {
            Image(systemName: symbol)
                .font(.system(size: 34, weight: .light))
                .foregroundStyle(CMM.textDim)
                .accessibilityHidden(true)
            Text(title)
                .font(.system(size: 15, weight: .semibold))
            Text(description)
                .font(.system(size: 12))
                .foregroundStyle(CMM.textSub)
        }
        .multilineTextAlignment(.center)
        .padding(DS.Space.s4)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    // MARK: 状态条

    private var statusBar: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: DS.Space.s3) {
                statusDetail
                Spacer(minLength: DS.Space.s2)
                legend
            }
            VStack(alignment: .leading, spacing: DS.Space.s1) {
                statusDetail
                legend
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    /// 悬停的优先，其次是选中的，都没有就读这一级的合计
    @ViewBuilder
    private var statusDetail: some View {
        if let node = highlightedNode {
            HStack(spacing: 6) {
                LensSwatch(kind: node.kind, unknown: node.isUnsized)
                Text(node.displayName)
                    .font(.system(size: 12, weight: .semibold))
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .frame(maxWidth: 280, alignment: .leading)
                Text(node.detailText(levelBytes: viewModel.visibleBytes))
                    .font(.system(size: 12).monospacedDigit())
                    .foregroundStyle(CMM.textSub)
                if hoveredPath != nil {
                    Text(hoverHint(node))
                        .font(.system(size: 11))
                        .foregroundStyle(CMM.textDim)
                }
            }
            .fixedSize(horizontal: true, vertical: false)
        } else if let node = viewModel.current, case .done = viewModel.phase {
            levelSummary(node)
        }
    }

    private func hoverHint(_ node: LensViewModel.Node) -> String {
        if !node.isEnterable { return "点击查看这一批" }
        if node.isDirectory { return node.isExpanded ? "点击进入" : "点击展开" }
        return "点击选中"
    }

    private var highlightedNode: LensViewModel.Node? {
        let path = hoveredPath ?? selectedPath
        return path.flatMap { target in viewModel.visible.first { $0.path == target } }
    }

    private var selectedNode: LensViewModel.Node? {
        selectedPath.flatMap { target in viewModel.visible.first { $0.path == target } }
    }

    @ViewBuilder
    private func levelSummary(_ node: LensViewModel.Node) -> some View {
        if viewModel.showsRemainder {
            HStack(spacing: 6) {
                Text("其余 \(viewModel.remainder.count) 项")
                    .font(.system(size: 12, weight: .semibold))
                Text("· 共 \(formatLensBytes(viewModel.visibleBytes))")
                    .font(.system(size: 12).monospacedDigit())
                    .foregroundStyle(CMM.textSub)
                if viewModel.hiddenCount > 0 {
                    Text("· 另有 \(viewModel.hiddenCount) 项太小没画出，可用「在 Finder 中显示」查看")
                        .font(.system(size: 11))
                        .foregroundStyle(CMM.textDim)
                        .lineLimit(1)
                }
            }
        } else {
            levelSummaryBody(node)
        }
    }

    private func levelSummaryBody(_ node: LensViewModel.Node) -> some View {
        HStack(spacing: DS.Space.s2) {
            Text("合计")
                .font(.system(size: 12))
                .foregroundStyle(CMM.textSub)
            Text(node.sizeText)
                .font(.system(size: 12, weight: .semibold).monospacedDigit())
            Text("· \(viewModel.stats.count) 项")
                .font(.system(size: 12).monospacedDigit())
                .foregroundStyle(CMM.textSub)

            if viewModel.stats.partial > 0 {
                Image(systemName: "clock.badge.exclamationmark")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(CMM.orange)
                    .accessibilityHidden(true)
                Text(incompleteText)
                    .font(.system(size: 12))
                    .foregroundStyle(CMM.orange)
                    .lineLimit(1)
                CareActionButton("继续扫描", systemImage: "arrow.clockwise") {
                    viewModel.continueScan()
                }
                .fixedSize()
                if viewModel.stats.unreadable > 0 {
                    CareActionButton("去开启", tint: .neutral) {
                        if let url = PermissionManager.fullDiskAccessSettingsURL {
                            NSWorkspace.shared.open(url)
                        }
                    }
                    .fixedSize()
                }
            } else {
                Text("点击文件夹进入 · 按住 ⌥ 点按可选中文件夹")
                    .font(.system(size: 11))
                    .foregroundStyle(CMM.textDim)
                    .lineLimit(1)
            }
        }
    }

    private var incompleteText: String {
        let partial = viewModel.stats.partial
        let unreadable = viewModel.stats.unreadable
        if unreadable > 0 {
            return "\(partial) 项没量完，其中 \(unreadable) 项没有读取权限"
        }
        return "\(partial) 项没量完（扫描到 \(Int(LensViewModel.effectiveBudget)) 秒时限）"
    }

    private var legend: some View {
        HStack(spacing: DS.Space.s2) {
            ForEach(LensKind.allCases, id: \.self) { kind in
                if viewModel.visible.contains(where: { $0.kind == kind }) {
                    HStack(spacing: 4) {
                        LensSwatch(kind: kind)
                        Text(kind.title)
                            .font(.system(size: 11))
                            .foregroundStyle(CMM.textSub)
                            .fixedSize()
                    }
                    .help("文件夹都是模块紫；文件按类型着色")
                }
            }
        }
    }

    // MARK: 杂项

    private func chooseDirectory() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        guard panel.runModal() == .OK, let url = panel.url else { return }
        selectedPath = nil
        viewModel.scan(directory: url)
    }
}

/// 面包屑里可以点的一级
private struct PathCrumb: View {
    let node: LensViewModel.Node
    let action: () -> Void
    @State private var hover = false

    var body: some View {
        Button(action: action) {
            Text(node.displayName)
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(hover ? CMM.accent : CMM.textSub)
                .lineLimit(1)
                .truncationMode(.middle)
                .frame(maxWidth: 150, alignment: .leading)
                .padding(.horizontal, 5)
                .padding(.vertical, 2)
                .background(Capsule().fill(hover ? CMM.pillHover : .clear))
                .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .onHover { hover = $0 }
        .accessibilityLabel("回到 \(node.displayName)")
    }
}

/// 图例 / 读数前的色块
private struct LensSwatch: View {
    let kind: LensKind
    /// 没量到的目录在图上是斜纹格，不是类型色
    var unknown = false

    var body: some View {
        RoundedRectangle(cornerRadius: 2.5, style: .continuous)
            .fill(unknown ? CMM.trackStrong : kind.color)
            .frame(width: 9, height: 9)
            .accessibilityHidden(true)
    }
}

// MARK: - 矩形树图

/// 矩形树图（squarified treemap，Canvas 渲染）：方块面积 = 大小，
/// 颜色 = 内容类型，悬停提亮、选中有白边
struct TreemapView: View {
    /// 这一级要画的方块（已按大小取前若干、其余聚合）
    let blocks: [LensViewModel.Node]
    /// 这一级的合计大小：算「占本级百分比」用
    let levelBytes: Int64
    /// 当前这一级的内容版本（见 LensViewModel.revision）
    let revision: Int
    var selectedPath: String?
    var hoveredPath: String?
    var interactive = true
    let onTap: (LensViewModel.Node) -> Void
    let onHover: (LensViewModel.Node?) -> Void

    struct Placed {
        let node: LensViewModel.Node
        let rect: CGRect
        /// 排布时就截好的名字：不等到每帧绘制再去量
        let label: String
        let detail: String
        /// 聚合块「其余 N 项」：通常只有一小条宽，名字拆成上下两行
        var isAggregate = false
    }

    struct TreemapItem {
        let node: LensViewModel.Node
        let area: Double
    }

    /// 排布只在这些输入变了时才重做（悬停 / 选中每帧都会重画，不能每次重排）
    private final class LayoutCache {
        var revision = -1
        var size = CGSize.zero
        var placed: [Placed] = []
    }
    @State private var cache = LayoutCache()

    private static let nameFont = Font.system(size: 10, weight: .semibold)
    /// 聚合块里的字
    private static let aggregateFont = Font.system(size: 9, weight: .semibold)
    private static let detailFont = Font.system(size: 9)

    var body: some View {
        GeometryReader { geometry in
            Canvas { context, _ in
                for item in placed(in: geometry.size) { draw(item, in: &context) }
            }
            // 排布在画布回调里按需做，不挂 onAppear：那一拍在有些宿主里不来
            .onContinuousHover(coordinateSpace: .local) { phase in
                guard interactive else { return }
                switch phase {
                case .active(let point): onHover(hit(at: point))
                case .ended: onHover(nil)
                }
            }
            .onTapGesture(coordinateSpace: .local) { point in
                guard interactive, let node = hit(at: point) else { return }
                onTap(node)
            }
        }
        // 指到方块上是手型；空隙与不可点的时候是普通的箭头
        .pointerStyle(interactive && hoveredPath != nil ? .link : .default)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("磁盘占用图")
        .accessibilityValue("\(blocks.count) 块，合计 \(formatLensBytes(levelBytes))")
    }

    // MARK: 排布

    private func placed(in size: CGSize) -> [Placed] {
        guard size.width > 10, size.height > 10 else { return [] }
        if cache.revision != revision || cache.size != size {
            cache.revision = revision
            cache.size = size
            cache.placed = Self.layout(blocks, levelBytes: levelBytes, in: CGRect(origin: .zero, size: size))
        }
        return cache.placed
    }

    private func hit(at point: CGPoint) -> LensViewModel.Node? {
        placed(in: cache.size).last { $0.rect.contains(point) }?.node
    }

    static func layout(
        _ blocks: [LensViewModel.Node], levelBytes: Int64, in rect: CGRect
    ) -> [Placed] {
        let unknown = blocks.filter { $0.sizeBytes <= 0 }
        let sized = blocks.filter { $0.sizeBytes > 0 }
        var result: [Placed] = []
        var mapRect = rect

        // 大小未知 / 读不了的目录排不进比例（按名义面积排会成一条点不到的细缝）。
        // 给它们在右边留一列方格，每一格都点得到
        let gap: CGFloat = 6
        if !unknown.isEmpty, rect.width > 220, rect.height > 100 {
            let slot = min(76, max(28, ((rect.height + gap) / CGFloat(unknown.count)).rounded(.down) - gap))
            mapRect = CGRect(x: rect.minX, y: rect.minY, width: rect.width - slot - gap, height: rect.height)
            for (index, node) in unknown.enumerated() {
                let frame = CGRect(
                    x: rect.maxX - slot,
                    y: min(rect.minY + CGFloat(index) * (slot + gap), rect.maxY - slot),
                    width: slot, height: slot
                )
                result.append(place(node, in: frame, levelBytes: levelBytes))
            }
        }
        let items = sized.map { TreemapItem(node: $0, area: Double($0.sizeBytes)) }
        result += squarify(items, in: mapRect).map { place($0.node, in: $0.rect, levelBytes: levelBytes) }
        return result
    }

    private static func place(_ node: LensViewModel.Node, in frame: CGRect, levelBytes: Int64) -> Placed {
        let aggregate = node.path.isEmpty
        return Placed(
            node: node, rect: frame,
            label: fittingLabel(node.displayName, width: frame.width),
            // 聚合块的第二行是「83 项」，不是大小（放不下；大小看悬停读数）。
            // 普通方块的读数放不下就只留大小，再放不下就不画——溢出会被后画的邻块盖掉半截
            detail: aggregate
                ? String(node.name.dropFirst(3))
                : fittedDetail(node.detailText(levelBytes: levelBytes), fallback: node.sizeText, width: frame.width),
            isAggregate: aggregate
        )
    }

    /// 排布时就量好第二行读数放不放得下
    private static func fittedDetail(_ text: String, fallback: String, width: CGFloat) -> String {
        let attributes: [NSAttributedString.Key: Any] = [.font: NSFont.systemFont(ofSize: 9)]
        let available = width - 12
        if text.size(withAttributes: attributes).width <= available { return text }
        if fallback.size(withAttributes: attributes).width <= available { return fallback }
        return ""
    }

    /// squarified treemap（Bruls / Dijk / van Wijk / van Oostrum，2000）：每一行沿
    /// 剩余矩形的短边排，往行里加下一项，只要行内最差的长宽比不变差就继续加，
    /// 否则这一行定稿。条目必须从大到小传入。
    ///
    /// 旧实现打分时把每一项的另一条边也算成了「和行长成比例」，分数只取决于
    /// 各项的占比——加一项分数必降，于是所有子项被塞进同一行，画出来是一摞
    /// 整宽的横条（这台机器上长宽比到 118:1）
    static func squarify(_ items: [TreemapItem], in rect: CGRect) -> [(node: LensViewModel.Node, rect: CGRect)] {
        guard !items.isEmpty, rect.width > 0, rect.height > 0 else { return [] }
        let sum = items.reduce(0) { $0 + $1.area }
        guard sum > 0 else { return [] }
        let scale = Double(rect.width * rect.height) / sum

        var pending = items.map { (node: $0.node, area: $0.area * scale) }
        var bounds = rect
        var row: [(node: LensViewModel.Node, area: Double)] = []
        var result: [(node: LensViewModel.Node, rect: CGRect)] = []

        /// 这一行排进短边为 side 的矩形后，最差的长宽比（越接近 1 越方正）
        func worst(_ row: [(node: LensViewModel.Node, area: Double)], side: Double) -> Double {
            let total = row.reduce(0) { $0 + $1.area }
            guard total > 0, side > 0 else { return .infinity }
            let largest = row.map(\.area).max() ?? 0
            let smallest = row.map(\.area).min() ?? 0
            return max(side * side * largest / (total * total), total * total / (side * side * smallest))
        }
        func placeRow() {
            guard !row.isEmpty, bounds.width > 0, bounds.height > 0 else {
                row = []
                return
            }
            let total = row.reduce(0) { $0 + $1.area }
            if bounds.width >= bounds.height {
                // 竖条：贴着左边排满高
                let width = total / Double(bounds.height)
                var y = bounds.minY
                for item in row {
                    let height = item.area / width
                    result.append((item.node, CGRect(x: bounds.minX, y: y, width: width, height: height)))
                    y += height
                }
                bounds = CGRect(
                    x: bounds.minX + width, y: bounds.minY, width: bounds.width - width, height: bounds.height
                )
            } else {
                // 横条：贴着上边排满宽
                let height = total / Double(bounds.width)
                var x = bounds.minX
                for item in row {
                    let width = item.area / height
                    result.append((item.node, CGRect(x: x, y: bounds.minY, width: width, height: height)))
                    x += width
                }
                bounds = CGRect(
                    x: bounds.minX, y: bounds.minY + height, width: bounds.width, height: bounds.height - height
                )
            }
            row = []
        }

        while !pending.isEmpty {
            // 剩下的角落连一条边都放不下了：余下的全塞进去（都是看不见的小块）
            guard min(bounds.width, bounds.height) > 0.5 else { break }
            let side = Double(min(bounds.width, bounds.height))
            let next = pending.removeFirst()
            if row.isEmpty || worst(row + [next], side: side) <= worst(row, side: side) {
                row.append(next)
            } else {
                placeRow()
                row = [next]
            }
        }
        placeRow()
        for item in pending { result.append((item.node, bounds)) }
        return result
    }

    /// 截到放得进方块宽度为止。用 AppKit 的同一套字体量，和 Canvas 里画出来的一致
    static func fittingLabel(_ name: String, width: CGFloat) -> String {
        let available = width - 12
        let attributes: [NSAttributedString.Key: Any] = [.font: NSFont.systemFont(ofSize: 10, weight: .semibold)]
        guard available > 14, name.size(withAttributes: attributes).width > available else { return name }
        var low = 1
        var high = name.count
        while low < high {
            let mid = (low + high + 1) / 2
            if (String(name.prefix(mid)) + "…").size(withAttributes: attributes).width <= available {
                low = mid
            } else {
                high = mid - 1
            }
        }
        return String(name.prefix(max(low, 1))) + "…"
    }

    // MARK: 绘制

    /// 方块里的白圈（悬停 / 选中）。贴着边画会和外缝的纸色连成一片，所以往里收一圈
    private static func ring(_ rect: CGRect, inset: CGFloat) -> Path {
        let inset = min(inset, min(rect.width, rect.height) / 4)
        return Path(roundedRect: rect.insetBy(dx: inset, dy: inset), cornerRadius: 4, style: .continuous)
    }

    private func draw(_ item: Placed, in context: inout GraphicsContext) {
        let node = item.node
        let rect = item.rect
        guard rect.width > 1.5, rect.height > 1.5 else { return }
        let tiny = rect.width < 9 || rect.height < 9
        let inner = rect.insetBy(dx: tiny ? 0.5 : 1, dy: tiny ? 0.5 : 1)
        let path = Path(roundedRect: inner, cornerRadius: tiny ? 1.5 : 5, style: .continuous)

        if node.isUnsized || node.isUnreadable {
            // 大小未知 / 读不了：中性底 + 斜纹，和量过的方块一眼分得开
            context.fill(path, with: .color(CMM.trackStrong))
            context.drawLayer { layer in
                layer.clip(to: path)
                var stripes = Path()
                var x = inner.minX - inner.height
                while x < inner.maxX {
                    stripes.move(to: CGPoint(x: x, y: inner.maxY))
                    stripes.addLine(to: CGPoint(x: x + inner.height, y: inner.minY))
                    x += 6
                }
                layer.stroke(stripes, with: .color(CMM.pillHover), lineWidth: 1)
            }
        } else {
            context.fill(path, with: .color(node.kind.color))
            // 顶部受光：和主题的纸片同一个方向
            context.fill(
                path,
                with: .linearGradient(
                    Gradient(colors: [.white.opacity(0.14), .white.opacity(0)]),
                    startPoint: CGPoint(x: inner.minX, y: inner.minY),
                    endPoint: CGPoint(x: inner.minX, y: inner.midY)
                )
            )
        }

        if hoveredPath == node.path {
            context.fill(path, with: .color(.white.opacity(0.1)))
            context.stroke(Self.ring(rect, inset: 2), with: .color(.white.opacity(0.9)), lineWidth: 1.5)
        }
        if selectedPath == node.path {
            context.stroke(Self.ring(rect, inset: 3), with: .color(.white), lineWidth: 2)
        }

        if tiny { return }
        let origin = CGPoint(x: inner.minX + 6, y: inner.minY + 6)

        if item.isAggregate {
            // 「其余」/「83 项」上下两行：聚合块通常只有一小条宽，一行放不下。
            // 它是中性底，所以用墨色字
            let ink: Color = CMM.textSub
            if rect.width > 40, rect.height > 16 {
                context.draw(Text("其余").font(Self.aggregateFont).foregroundColor(ink), at: origin, anchor: .topLeading)
            }
            if rect.width > 40, rect.height > 30 {
                context.draw(
                    Text(item.detail).font(Self.aggregateFont).foregroundColor(ink),
                    at: CGPoint(x: origin.x, y: origin.y + 13), anchor: .topLeading
                )
            }
            return
        }

        // 字色：量过的方块是白字；未知的方块是中性底，用墨色
        let ink: Color = (node.isUnsized || node.isUnreadable) ? CMM.textSub : .white
        if rect.width > 44, rect.height > 16 {
            context.draw(Text(item.label).font(Self.nameFont).foregroundColor(ink), at: origin, anchor: .topLeading)
        }
        // 第二行：够高、且排布时量过放得下才画。靠字号区分，不叠透明度
        //（叠了小字对比度掉到 3:1 以下）
        if rect.height > 32, !item.detail.isEmpty {
            context.draw(
                Text(item.detail).font(Self.detailFont).foregroundColor(ink),
                at: CGPoint(x: origin.x, y: origin.y + 14), anchor: .topLeading
            )
        }
    }
}
