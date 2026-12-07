import AppKit
import Foundation
import SwiftUI

// MARK: - 容量格式化（Formatter 复用）

/// 清单的行、环形图的标注、状态条每次悬停都要格式化一次容量：复用同一个实例
/// （ByteCountFormatter 不是 Sendable，只在主线程的视图层用）
private enum LensFormat {
    static let fileBytes: ByteCountFormatter = {
        let formatter = ByteCountFormatter()
        formatter.countStyle = .file
        return formatter
    }()
}

func formatLensBytes(_ bytes: Int64) -> String {
    LensFormat.fileBytes.string(fromByteCount: bytes)
}

// MARK: - 内容类型

/// 扇区 / 色块的颜色：文件夹一律是模块紫（点进去还能看），文件看扩展名，包（.app 这类）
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

    /// 底色。上面的字恒为白色，所以九种都取中深色（白字对比不低于 4.5:1），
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

    /// 环形图里往外几环的底色：文件夹一环比一环浅，读得出层级（白字对比仍不低于 4:1）；
    /// 文件在哪一环都是类型色
    func ringColor(depth: Int) -> Color {
        guard self == .folder else { return color }
        switch depth {
        case 1: return color
        case 2: return dsHex(0x7C3EDD)
        default: return dsHex(0x874FE0)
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
            // 处理完一个目录就排空一次自动释放池：列目录造出来的 NSURL、资源值字典都进的是
            // 线程的自动释放池，而这个循环和工作线程的循环都要跑完整场扫描才返回——
            // 攒着不放，这台机器的家目录（300 万个文件）能涨到 4 GB（实测峰值 3.86 GB，
            // 逐个目录排空后 236 MB）
            autoreleasepool { process(job) }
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
                    // 同 run()：一个目录一拍，处理完就排空自动释放池
                    autoreleasepool { process(job) }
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

// MARK: - 永久删除

/// 不经过废纸篓的删除。只有一条路能走到这里：用户勾选了条目、又在确认框里
/// 点了「永久删除」——删掉的东西找不回来，调用方必须先确认
enum PermanentDeleter {
    #if DEBUG
    /// 离线测试的注入点：不去真的删
    nonisolated(unsafe) static var override: (([URL]) -> Set<String>)?
    #endif

    /// 同步删，放后台线程调。返回确实删掉的路径。
    /// 符号链接只删链接本身、不动指向的文件（`removeItem` 本来就这样）
    static func delete(_ urls: [URL]) -> Set<String> {
        #if DEBUG
        if let override { return override(urls) }
        #endif
        let manager = FileManager.default
        var deleted = Set<String>()
        for url in urls {
            // 本来就不在的不算；断掉的符号链接 fileExists 看不见，得问 attributes
            guard (try? manager.attributesOfItem(atPath: url.path)) != nil else { continue }
            // 目录里夹着删不掉的条目时 removeItem 会一边删一边报错：以「还在不在」为准
            try? manager.removeItem(at: url)
            if (try? manager.attributesOfItem(atPath: url.path)) == nil { deleted.insert(url.path) }
        }
        return deleted
    }
}

// MARK: - 视图模型

/// 磁盘可视化的状态：当前在第几层、面包屑、清单的排序与筛选、勾选、扫描的启停。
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
        /// 根目录下一级的系统目录（把整个磁盘当目录扫时才看得到）：不给勾选
        var isSystemFolder: Bool { (path as NSString).deletingLastPathComponent == "/" }
        /// 可以勾选，进而移到废纸篓 / 永久删除
        var isCheckable: Bool { isEnterable && !isUnreadable && !isSystemFolder }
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

        /// 占这一级的百分比：「41%」「8.2%」「<1%」；大小是 0 时没有
        func percentText(levelBytes: Int64) -> String? {
            guard levelBytes > 0, sizeBytes > 0 else { return nil }
            let percent = Double(sizeBytes) / Double(levelBytes) * 100
            if percent >= 10 { return String(format: "%.0f%%", percent) }
            if percent >= 1 { return String(format: "%.1f%%", percent) }
            return "<1%"
        }

        /// 「12.3 GB · 38%」
        func detailText(levelBytes: Int64) -> String {
            guard !isUnreadable, !isUnsized, let percent = percentText(levelBytes: levelBytes) else { return sizeText }
            return "\(sizeText) · \(percent)"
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

        /// 把某个后代换成新版：沿着路径一级级换下去，沿途的大小都重算。
        /// 不是这个节点的后代就原样返回
        func replacing(descendant other: Node) -> Node {
            guard other.path.hasPrefix(path + "/") else { return self }
            if let index = children.firstIndex(where: { other.path.hasPrefix($0.path + "/") }) {
                return replacing(child: children[index].replacing(descendant: other))
            }
            return self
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

    /// 清单的排序：大小是从大到小，名称是从 A 到 Z
    enum Sort: Hashable {
        case size, name

        var title: String { self == .size ? "大小" : "名称" }
        /// 排序标题后的箭头
        var indicator: String { self == .size ? "chevron.down" : "chevron.up" }
    }

    /// 移除的方式
    enum Removal {
        /// 移到废纸篓（找得回来）
        case trash
        /// 永久删除
        case permanent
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
    /// 大头至少画这么多块，才开始按累计比例收「其余」
    nonisolated private static let shownMinimum = 12
    /// 画够这么多块之后，剩下的都是细条就可以整批收起来
    nonisolated private static let tailMinimum = 8

    @Published private(set) var phase: Phase = .idle
    @Published private(set) var current: Node?
    @Published private(set) var breadcrumbs: [Node] = []
    /// 环形图第一环画的条目：大头 + 「其余」聚合块。清单里一项不少，图上只画大头
    @Published private(set) var visible: [Node] = []
    /// 画出来的扇区合计（算「占本级百分比」用）
    @Published private(set) var visibleBytes: Int64 = 0
    /// 被收进「其余 N 项」聚合块的条目
    @Published private(set) var remainder: [Node] = []
    @Published private(set) var stats = LevelStats()
    /// 当前这一级的内容换了一次就 +1：环形图靠它判断要不要重排
    @Published private(set) var revision = 0
    @Published private(set) var progress = ScanProgress()
    /// 这一级的扫描器还挂着（停在了时限上）——「继续扫描」能直接接着扫
    @Published private(set) var canResume = false
    @Published private(set) var isTrashing = false
    @Published private(set) var feedback: Feedback?

    /// 清单里的行：当前这一级的全部条目，过了搜索 / 类型筛选、排好序
    @Published private(set) var rows: [Node] = []
    /// 这一级出现过的类型（筛选菜单用）
    @Published private(set) var kinds: [LensKind] = []
    /// 要在清单里高亮定位的条目（环形图上点了文件）
    @Published private(set) var highlight: String?
    /// 勾选的条目（路径）。各层级各记各的，进别的目录转一圈回来还在
    @Published private(set) var checked: Set<String> = []
    @Published var sort = Sort.size {
        didSet { if oldValue != sort { refreshRows() } }
    }
    /// 搜索词：只看名称
    @Published var query = "" {
        didSet { if oldValue != query { refreshRows() } }
    }
    /// 类型筛选；nil = 全部
    @Published var kindFilter: LensKind? {
        didSet { if oldValue != kindFilter { refreshRows() } }
    }

    private var scanTask: Task<Void, Never>?
    private var feedbackTask: Task<Void, Never>?
    private var highlightTask: Task<Void, Never>?
    private var activeScanner: LensScanner?
    private var pausedScanner: LensScanner?
    private var scanToken = UUID()
    private var checkedByLevel: [String: Set<String>] = [:]

    var isScanning: Bool {
        if case .scanning = phase { return true }
        return false
    }

    // MARK: 扫描

    /// 从头扫一个目录（进入这一页 / 选目录 / 大文件行定位）
    func scan(directory: URL) {
        interruptScan()
        breadcrumbs.removeAll()
        checkedByLevel.removeAll()
        checked = []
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

    /// 进入一个目录。已展开的直接看；没展开的现扫
    func drill(into node: Node) {
        guard node.isEnterable, node.isDirectory, let parent = current else { return }
        interruptScan()
        // 点的是当前一层的直接子项时只进一级；环形图外圈能直接点到两三层下的目录，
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
        interruptScan()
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

    /// 把当前这一级的新内容装回树里，并沿着面包屑把祖先手里的副本逐级刷新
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
        if let level = current { checkedByLevel[level.path] = checked }
        checked = node.isEnterable ? (checkedByLevel[node.path] ?? []) : []
        current = node
        refreshStats()
    }

    private func refreshStats() {
        guard let node = current else {
            visible = []
            visibleBytes = 0
            remainder = []
            stats = LevelStats()
            refreshRows()
            revision += 1
            return
        }
        // 图上只画大头，长尾和没量到的收进「其余」；清单里一项不少
        let (head, rest) = Self.head(of: node.children.filter { $0.sizeBytes > 0 })
        remainder = rest + node.children.filter { $0.sizeBytes <= 0 }
        visible = remainder.isEmpty ? head : head + [Self.aggregate(of: remainder)]
        visibleBytes = visible.reduce(0) { $0 + $1.sizeBytes }
        // 列出子项之后，勾选里已经不在这一级的（被别的程序删了）顺手清掉
        if node.isExpanded {
            checked = checked.filter { path in node.children.contains { $0.path == path } }
        }
        var stats = LevelStats()
        stats.bytes = node.sizeBytes
        stats.count = node.children.count
        stats.partial = node.children.filter(\.isPartial).count
        stats.unreadable = node.children.filter(\.isUnreadable).count
        self.stats = stats
        refreshRows()
        revision += 1
    }

    /// 「其余 N 项」聚合块：没有路径、不能进，读数看悬停
    nonisolated static func aggregate(of rest: [Node]) -> Node {
        var node = Node(
            path: "", name: "其余 \(rest.count) 项",
            sizeBytes: rest.reduce(0) { $0 + $1.sizeBytes }, isDirectory: false, kind: .other
        )
        node.isPartial = rest.contains { $0.isPartial }
        return node
    }

    /// 从大到小画到大头画完为止（累计够 99.2%，且至少 `shownMinimum` 块，至多 `displayLimit` 块），
    /// 再往后的每一块都不到千分之八——家目录顶层这种长尾在环形图上会挤成一片细条。
    /// 画够 `tailMinimum` 块之后，如果下一块就不到 1.6%（不到 6°）、而且剩下的加起来不到 8%，
    /// 也整批收进「其余」；剩下的还占大头时不能收，否则「其余」自己成了最大的一块。
    /// 返回（画出来的，其余的），条目必须已从大到小排好
    nonisolated static func head(of sorted: [Node]) -> (head: [Node], rest: [Node]) {
        let total = sorted.reduce(0) { $0 + $1.sizeBytes }
        var running: Int64 = 0
        var count = 0
        for (index, child) in sorted.enumerated() {
            running += child.sizeBytes
            count = index + 1
            if count >= displayLimit { break }
            if count >= shownMinimum, running >= total - total / 125 { break }
            if count >= tailMinimum, index + 1 < sorted.count,
               Double(sorted[index + 1].sizeBytes) < Double(total) * 0.016, total - running < total / 12 {
                break
            }
        }
        return (Array(sorted.prefix(count)), Array(sorted.dropFirst(count)))
    }

    // MARK: 清单

    /// 筛出来的行里能勾选的那些
    var checkableRows: [Node] { rows.filter(\.isCheckable) }
    /// 筛出来的可勾选行全勾上了
    var allRowsChecked: Bool { !checkableRows.isEmpty && checkableRows.allSatisfy { checked.contains($0.path) } }
    /// 勾了一部分（表头的全选框画成横线）
    var someRowsChecked: Bool { !allRowsChecked && checkableRows.contains { checked.contains($0.path) } }
    /// 勾选着的条目：当前这一级的直接子项
    var checkedNodes: [Node] { current?.children.filter { checked.contains($0.path) } ?? [] }
    var checkedBytes: Int64 { checkedNodes.reduce(0) { $0 + $1.sizeBytes } }

    private func refreshRows() {
        guard let node = current else {
            rows = []
            kinds = []
            return
        }
        let needle = query.trimmingCharacters(in: .whitespacesAndNewlines)
        var items = node.children
        if let kindFilter { items = items.filter { $0.kind == kindFilter } }
        if !needle.isEmpty { items = items.filter { $0.displayName.localizedStandardContains(needle) } }
        rows = Self.sorted(items, by: sort)
        kinds = LensKind.allCases.filter { kind in node.children.contains { $0.kind == kind } }
    }

    /// 清单的排序。同样大的按名称排，免得每次扫完顺序跳动
    static func sorted(_ items: [Node], by sort: Sort) -> [Node] {
        switch sort {
        case .size:
            return items.sorted {
                $0.sizeBytes != $1.sizeBytes
                    ? $0.sizeBytes > $1.sizeBytes
                    : $0.displayName.localizedStandardCompare($1.displayName) == .orderedAscending
            }
        case .name:
            return items.sorted { $0.displayName.localizedStandardCompare($1.displayName) == .orderedAscending }
        }
    }

    func toggleChecked(_ node: Node) {
        guard node.isCheckable else { return }
        if checked.contains(node.path) { checked.remove(node.path) } else { checked.insert(node.path) }
    }

    /// 表头的全选框：筛出来的行全勾上，已经全勾上了就全取消
    func toggleAllChecked() {
        let paths = Set(checkableRows.map(\.path))
        checked = allRowsChecked ? checked.subtracting(paths) : checked.union(paths)
    }

    func clearChecked() {
        checked = []
    }

    /// 拷贝路径（多条时一行一条）
    func copyPaths(_ nodes: [Node]) {
        let paths = nodes.map(\.path).joined(separator: "\n")
        guard !paths.isEmpty else { return }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(paths, forType: .string)
        notify(nodes.count == 1 ? "已拷贝路径" : "已拷贝 \(nodes.count) 条路径", kind: .success)
    }

    /// 环形图上点了一个扇区：文件夹进入，文件在清单里定位
    func activate(_ node: Node) {
        guard node.isEnterable else { return }
        if node.isDirectory {
            drill(into: node)
        } else {
            locate(node)
        }
    }

    /// 定位一个文件所在的行：它就在当前这级，直接高亮；在更深层，先进入它所在的那一级
    func locate(_ node: Node) {
        guard node.isEnterable, let level = current else { return }
        // 搜索 / 类型筛选可能正把它挡着：先撤掉
        query = ""
        kindFilter = nil
        if level.children.contains(where: { $0.path == node.path }) {
            flash(node.path)
            return
        }
        let parentPath = (node.path as NSString).deletingLastPathComponent
        if let parent = Self.descendant(at: parentPath, in: level) {
            drill(into: parent)
            flash(node.path)
        }
    }

    private func flash(_ path: String) {
        withAnimation(DS.Motion.standard) { highlight = path }
        highlightTask?.cancel()
        highlightTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(1.6))
            guard let self, !Task.isCancelled else { return }
            self.highlight = nil
        }
    }

    private static func descendant(at path: String, in node: Node) -> Node? {
        for child in node.children {
            if child.path == path { return child }
            if path.hasPrefix(child.path + "/"), let found = descendant(at: path, in: child) { return found }
        }
        return nil
    }

    // MARK: 移除

    /// 移到废纸篓（能找回，单个文件不另加确认——确认只留给多个条目 / 文件夹 / 永久删除）。
    /// 树只在东西确实移走之后才改，移不动的原样留着
    func trash(_ node: Node) { remove([node], how: .trash) }

    func trash(_ nodes: [Node]) { remove(nodes, how: .trash) }

    /// 永久删除（界面必须先确认）
    func deletePermanently(_ nodes: [Node]) { remove(nodes, how: .permanent) }

    /// 把一批条目移走 / 删掉。只收当前这一级的直接子项——面包屑里的祖先、聚合块、
    /// 别的层的节点、系统目录都拦下
    private func remove(_ nodes: [Node], how: Removal) {
        guard !isTrashing, let level = current else { return }
        let wanted = Set(nodes.map(\.path))
        let targets = level.children.filter { wanted.contains($0.path) && $0.isCheckable }
        guard !targets.isEmpty else {
            notify("只能处理当前这一级里的条目", kind: .warning)
            return
        }
        let levelPath = level.path
        let urls = targets.map(\.url)
        isTrashing = true
        Task { @MainActor in
            let removedPaths: Set<String>
            switch how {
            case .trash:
                removedPaths = Set((await TrashRecycler.recycle(urls)).recycled.map(\.path))
            case .permanent:
                removedPaths = await Task.detached(priority: .userInitiated) { PermanentDeleter.delete(urls) }.value
            }
            isTrashing = false
            let removed = targets.filter { removedPaths.contains($0.path) }
            if !removed.isEmpty, let latest = current {
                // 等待期间用户可能已经换了地方：还在这一级就改这一级；已经回到上面的某一级，
                // 就改它手里拿着的那份旧副本（回去看到的才是移走之后的样子）
                if latest.path == levelPath {
                    commit(Self.removing(removedPaths, from: latest))
                } else if let stale = Self.descendant(at: levelPath, in: latest) {
                    commit(latest.replacing(descendant: Self.removing(removedPaths, from: stale)))
                }
            }
            if !removedPaths.isEmpty {
                checkedByLevel[levelPath]?.subtract(removedPaths)
                if current?.path == levelPath { checked.subtract(removedPaths) }
            }
            notify(
                Self.removalFeedback(
                    how: how, removed: removed.map(\.displayName), removedBytes: removed.reduce(0) { $0 + $1.sizeBytes },
                    failed: targets.count - removed.count
                ),
                kind: removed.isEmpty ? .warning : .success
            )
        }
    }

    private static func removing(_ paths: Set<String>, from level: Node) -> Node {
        var updated = level
        let removed = updated.children.filter { paths.contains($0.path) }
        updated.children.removeAll { paths.contains($0.path) }
        updated.sizeBytes = max(0, updated.sizeBytes - removed.reduce(0) { $0 + $1.sizeBytes })
        updated.isPartial = updated.children.contains { $0.isPartial }
        return updated
    }

    nonisolated static func removalFeedback(how: Removal, removed: [String], removedBytes: Int64, failed: Int) -> String {
        let verb = how == .trash ? "已移到废纸篓" : "已永久删除"
        let noun = how == .trash ? "移到废纸篓" : "删除"
        if removed.isEmpty {
            return failed == 1 ? "没能\(noun)：可能没有权限，或正在使用" : "\(failed) 项没能\(noun)：可能没有权限，或正在使用"
        }
        var text = removed.count == 1
            ? "\(verb)：\(removed[0])（\(formatLensBytes(removedBytes))）"
            : "\(verb) \(removed.count) 项（\(formatLensBytes(removedBytes))）"
        if failed > 0 { text += "，另有 \(failed) 项没能\(noun)" }
        return text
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
