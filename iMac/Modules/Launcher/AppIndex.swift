import AppKit
import Foundation

/// 应用索引：扫描固定目录、后台重建、目录变更监听、frecency 使用统计。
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

    private static let scanDirectories = [
        "/Applications",
        // 用户级安装位置（部分工具默认装到这里）
        FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Applications").path,
        "/System/Applications",
        "/System/Applications/Utilities",
        "/Applications/Utilities",
        "/Applications/Adobe",
    ]

    private var watchers: [DispatchSourceFileSystemObject] = []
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

    func start() {
        rebuild()
        startWatching()
    }

    /// 模块总开关关闭时调用：停止目录监听与后台重建，释放资源
    func stop() {
        watchers.forEach { $0.cancel() }
        watchers.removeAll()
        rebuildTask?.cancel()
        rebuildDebounceTask?.cancel()
    }

    func rebuild() {
        rebuildTask?.cancel()
        let directories = Self.scanDirectories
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
                guard let bundle = Bundle(url: child),
                      let bundleID = bundle.bundleIdentifier,
                      seen.insert(bundleID).inserted
                else { continue }

                let names = AppDisplayName.allNames(bundlePath: child.path)
                guard let name = names.first else { continue }

                apps.append(
                    Entry(
                        name: name,
                        bundleID: bundleID,
                        url: child,
                        searchNames: names.map(LauncherSearchName.init)
                    )
                )
            }
        }
        return apps
    }

    // MARK: - 目录监听（增删 app 自动重建）

    private func startWatching() {
        watchers.forEach { $0.cancel() }
        watchers.removeAll()

        for path in Self.scanDirectories {
            let fd = open(path, O_EVTONLY)
            guard fd >= 0 else { continue }
            let source = DispatchSource.makeFileSystemObjectSource(
                fileDescriptor: fd,
                eventMask: [.write],
                queue: DispatchQueue.main
            )
            // 目录内容变化 → 防抖重建
            source.setEventHandler { [weak self] in
                self?.scheduleRebuild()
            }
            source.setCancelHandler {
                close(fd)
            }
            source.resume()
            watchers.append(source)
        }
    }

    private var rebuildDebounceTask: Task<Void, Never>?

    private func scheduleRebuild() {
        rebuildDebounceTask?.cancel()
        rebuildDebounceTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(2))
            guard !Task.isCancelled else { return }
            // 目录变了 = 可能有 app 装了新版本。图标按 bundleID 缓存，不清的话
            // 换了图标的 app 在启动台里一直是旧图标（iMac 常驻，等不到重启）
            Self.iconCache.removeAllObjects()
            self?.rebuild()
        }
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
