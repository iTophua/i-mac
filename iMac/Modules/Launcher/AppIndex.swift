import AppKit
import Foundation

/// 应用索引：扫描固定目录、后台重建、目录变更监听（装 / 删 / 更新应用后自动重扫）、frecency 使用统计。
@MainActor
final class AppIndex: ObservableObject {
    static let shared = AppIndex()

    struct Entry: Identifiable, Hashable {
        var id: String { bundleID }
        /// 显示名：按用户语言取，和 Finder / 程序坞一致（WeChat.app → 微信）
        let name: String
        let bundleID: String
        let url: URL
        /// 可搜索的各个名字：显示名打头，其后是 plist 里的其它名字与文件夹名
        /// （WeChat.app → [微信, WeChat]）——中英两个名字都得搜得到
        let searchNames: [LauncherSearchName]

        static func == (lhs: Entry, rhs: Entry) -> Bool { lhs.bundleID == rhs.bundleID }
        func hash(into hasher: inout Hasher) { hasher.combine(bundleID) }
    }

    @Published private(set) var entries: [Entry] = []

    private nonisolated static let defaultScanDirectories = [
        "/Applications",
        // 用户级安装位置（部分工具默认装到这里）
        FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Applications").path,
        "/System/Applications",
        "/System/Applications/Utilities",
        "/Applications/Utilities",
        "/Applications/Adobe",
    ]

    /// 实际扫描的目录（离线测试可注入）
    private let scanDirectories: [String]
    /// 挂着监听的那几个目录 = 挂的时候存在的那几个（见 startWatching）
    private var watchedDirectories: [String] = []
    private var isRunning = false

    private var eventStream: FSEventStreamRef?
    private var rebuildTask: Task<Void, Never>?
    /// 图标缓存（图标不属于 Entry 以保持值语义轻量）
    /// NSCache 默认无条目上限：扫描 Applications 树能上千，全部常驻
    /// 内存只增不减。NSImage 图标本身小，按条目数封顶即可
    ///（顺便设了 cost 兜底，极端情况下由系统回收）
    static let iconCache: NSCache<NSString, NSImage> = {
        let cache = NSCache<NSString, NSImage>()
        cache.countLimit = 400
        cache.totalCostLimit = 64 * 1024 * 1024 // 64MB 兜底
        return cache
    }()

    init(scanDirectories: [String] = AppIndex.defaultScanDirectories) {
        self.scanDirectories = scanDirectories
    }

    func start() {
        isRunning = true
        rebuild()
        startWatching()
    }

    /// 模块总开关关闭时调用：停止目录监听与后台重建，释放资源
    func stop() {
        isRunning = false
        stopWatching()
        rebuildTask?.cancel()
        rebuildDebounceTask?.cancel()
        pendingSince = nil
    }

    deinit {
        // 单例常驻，正常走不到这里；离线测试会建会销毁的实例
        if let eventStream {
            FSEventStreamStop(eventStream)
            FSEventStreamInvalidate(eventStream)
            FSEventStreamRelease(eventStream)
        }
    }

    /// 从头扫描（后台）。图标缓存一并作废：目录变过 = 可能有 app 装了新版本，
    /// 图标按 bundleID 缓存，不清的话换了图标的 app 在启动台里一直是旧图标
    /// （iMac 常驻，等不到重启）
    func rebuild() {
        Self.iconCache.removeAllObjects()
        rebuildTask?.cancel()
        let directories = scanDirectories
        rebuildTask = Task { [weak self] in
            let apps = await Task.detached(priority: .userInitiated) {
                Self.scanApps(in: directories)
            }.value
            guard !Task.isCancelled else { return }
            self?.entries = apps.sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
        }
    }

    /// 取 app 图标（带缓存）。栅格化到 80px（网格卡片 38pt@2x 足够）：
    /// NSWorkspace 图标带全套表示（最大 1024px），AppKit 按需解码后
    /// 每个常驻上百 KB；缩完每个 ≈25KB，400 条上限从 64MB 级收紧到 ~10MB
    static func icon(for entry: Entry) -> NSImage? {
        if let cached = iconCache.object(forKey: entry.bundleID as NSString) {
            return cached
        }
        let source = NSWorkspace.shared.icon(forFile: entry.url.path)
        let icon = Self.rasterize(source, pixels: 80)
        // cost 取像素点数的粗略字节代价（4 字节/像素），供 totalCostLimit 兜底
        let cost = 80 * 80 * 4
        iconCache.setObject(icon, forKey: entry.bundleID as NSString, cost: cost)
        return icon
    }

    /// 画进固定像素位图再包回 NSImage：缓存不再引用原图全套表示
    private static func rasterize(_ image: NSImage, pixels: Int) -> NSImage {
        let size = NSSize(width: pixels, height: pixels)
        guard let rep = NSBitmapImageRep(
            bitmapDataPlanes: nil,
            pixelsWide: pixels, pixelsHigh: pixels,
            bitsPerSample: 8, samplesPerPixel: 4,
            hasAlpha: true, isPlanar: false,
            colorSpaceName: .deviceRGB,
            bytesPerRow: 0, bitsPerPixel: 0
        ) else { return image }
        rep.size = size
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
        image.draw(in: NSRect(origin: .zero, size: size))
        NSGraphicsContext.current = nil
        NSGraphicsContext.restoreGraphicsState()
        let small = NSImage(size: size)
        small.addRepresentation(rep)
        return small
    }

    // MARK: - 扫描（后台）

    nonisolated private static func scanApps(in directories: [String]) -> [Entry] {
        var seen = Set<String>()
        var apps: [Entry] = []
        let fileManager = FileManager.default

        for directory in directories {
            guard let children = try? fileManager.contentsOfDirectory(
                at: URL(fileURLWithPath: directory),
                includingPropertiesForKeys: [.isDirectoryKey]
            ) else { continue }

            for child in children where child.pathExtension.lowercased() == "app" {
                // 现读磁盘、不经过 Bundle：重扫时读到的必须是此刻的应用包，
                // 不能是上一次扫到的半成品（见 AppDisplayName 头注释）
                guard let identity = AppDisplayName.identify(bundlePath: child.path),
                      seen.insert(identity.bundleID).inserted,
                      let name = identity.names.first
                else { continue }

                apps.append(
                    Entry(
                        name: name,
                        bundleID: identity.bundleID,
                        url: child,
                        searchNames: identity.names.map(LauncherSearchName.init)
                    )
                )
            }
        }
        return apps
    }

    // MARK: - 目录监听（装 / 删 / 更新应用后自动重扫）

    /// FSEvents 递归监听全部扫描目录。此前只监听各目录自身：应用是「先建目录、
    /// 再往包里拷文件」，大包要拷几十秒——事件在拷贝开始那一刻就发完了，防抖
    /// 2 秒后扫到的是半成品（Info.plist 没到就整个漏掉；中文名资源没到就把
    /// 英文名记成显示名），之后包里怎么写都不再有通知。递归监听下拷贝期间
    /// 事件不断，防抖自然落到拷完之后；应用原地升级（换图标 / 改名）也扫得到
    private static let eventLatency: TimeInterval = 0.5
    /// 最后一次事件之后静默这么久才重扫
    private static let rebuildDelay: TimeInterval = 1.5
    /// 事件一直不停时（拷超大包、有进程往应用包里持续写文件）的兜底：从第一个
    /// 没处理的事件起最多等这么久——防抖老被重置的话，同期装好的别的应用
    /// 也一直进不了索引
    private static let rebuildMaxWait: TimeInterval = 10
    private var pendingSince: Date?
    private var rebuildDebounceTask: Task<Void, Never>?

    /// C 回调里只拿得到裸指针：放一个装弱引用的盒子，索引对象销毁后
    /// 迟到的回调只是空转。盒子由 FSEvents 的 context 回调持有
    private final class WatchBox {
        weak var index: AppIndex?
    }

    private func startWatching() {
        stopWatching()
        // 挂监听时还不存在的目录 FSEvents 不会补挂，只挂现存的；
        // 之后才建出来的由 ensureWatching() 补
        let paths = scanDirectories.filter { FileManager.default.fileExists(atPath: $0) }
        watchedDirectories = paths
        guard !paths.isEmpty else { return }

        let box = WatchBox()
        box.index = self
        var context = FSEventStreamContext(
            version: 0,
            info: Unmanaged.passUnretained(box).toOpaque(),
            retain: { info in
                let box = Unmanaged<WatchBox>.fromOpaque(info!).takeUnretainedValue()
                return UnsafeRawPointer(Unmanaged.passRetained(box).toOpaque())
            },
            release: { info in
                Unmanaged<WatchBox>.fromOpaque(info!).release()
            },
            copyDescription: { _ in nil }
        )
        guard let stream = FSEventStreamCreate(
            kCFAllocatorDefault,
            { _, info, _, _, _, _ in
                guard let info else { return }
                let box = Unmanaged<WatchBox>.fromOpaque(info).takeUnretainedValue()
                // 回调落在主队列（下面设的），直接接回主 actor
                MainActor.assumeIsolated { box.index?.scheduleRebuild() }
            },
            &context,
            paths as CFArray,
            FSEventStreamEventId(kFSEventStreamEventIdSinceNow),
            Self.eventLatency,
            FSEventStreamCreateFlags(kFSEventStreamCreateFlagNoDefer)
        ) else { return }
        FSEventStreamSetDispatchQueue(stream, DispatchQueue.main)
        guard FSEventStreamStart(stream) else {
            FSEventStreamInvalidate(stream)
            FSEventStreamRelease(stream)
            return
        }
        eventStream = stream
    }

    private func stopWatching() {
        guard let stream = eventStream else { return }
        eventStream = nil
        FSEventStreamStop(stream)
        FSEventStreamInvalidate(stream)
        FSEventStreamRelease(stream)
    }

    /// 面板呼出时叫一声：启动监听时还不存在的扫描目录（~/Applications 常是
    /// 第一个装到用户级的 app 才建出来的）现在有了，就补挂监听并重扫
    func ensureWatching() {
        guard isRunning else { return }
        let existing = scanDirectories.filter { FileManager.default.fileExists(atPath: $0) }
        guard existing != watchedDirectories else { return }
        rebuild()
        startWatching()
    }

    /// 目录里有东西写了：防抖重扫（见类头注释）
    private func scheduleRebuild() {
        let since = pendingSince ?? Date()
        pendingSince = since
        rebuildDebounceTask?.cancel()
        rebuildDebounceTask = Task { [weak self] in
            let waited = Date().timeIntervalSince(since)
            let delay = min(Self.rebuildDelay, max(Self.rebuildMaxWait - waited, 0))
            try? await Task.sleep(for: .seconds(delay))
            guard !Task.isCancelled else { return }
            self?.runPendingRebuild()
        }
    }

    private func runPendingRebuild() {
        pendingSince = nil
        rebuildDebounceTask = nil
        rebuild()
    }
}

/// 一个名字及其搜索形态（应用条目与命令/插件条目共用）
struct LauncherSearchName: Hashable {
    let text: String
    let pinyinFull: String
    let pinyinInitials: String
    /// 英文缩写（"DeepSeek Harness" → "dsh"），中文名通常为空
    let acronym: String

    init(text: String) {
        self.text = text
        pinyinFull = PinyinConverter.fullPinyin(text)
        pinyinInitials = PinyinConverter.initials(text)
        acronym = PinyinConverter.acronym(text)
    }
}

/// frecency 使用统计：频率 × 新近度衰减
@MainActor
final class FrecencyStore {
    static let shared = FrecencyStore()

    private struct Stat: Codable {
        var count: Int
        var lastUsed: Date
    }

    private var stats: [String: Stat]
    private let storageKey = "launcher.frecency"

    private init() {
        if let data = UserDefaults.standard.data(forKey: storageKey),
           let decoded = try? JSONDecoder().decode([String: Stat].self, from: data) {
            stats = decoded
        } else {
            stats = [:]
        }
    }

    func record(id: String) {
        stats[id] = Stat(count: (stats[id]?.count ?? 0) + 1, lastUsed: Date())
        persist()
    }

    /// 分数：次数 × 半衰期（3 天）新近度加权，上限封顶避免霸榜
    func score(id: String) -> Double {
        guard let stat = stats[id] else { return 0 }
        let age = Date().timeIntervalSince(stat.lastUsed)
        let recency = pow(0.5, age / (3 * 86400))
        return min(Double(stat.count), 20) * recency
    }

    /// 最近使用的 id（空查询时的默认排序列表）
    func recentIDs(limit: Int) -> [String] {
        stats
            .sorted { $0.value.lastUsed > $1.value.lastUsed }
            .prefix(limit)
            .map(\.key)
    }

    private func persist() {
        if let data = try? JSONEncoder().encode(stats) {
            UserDefaults.standard.set(data, forKey: storageKey)
        }
    }
}
