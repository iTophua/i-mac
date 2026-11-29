import Foundation

/// 扫描结果缓存：所有耗时扫描（智能扫描/重复文件/应用列表/残留/快照）统一落盘，
/// 有效期内打开即显结果，不自动重扫——重新扫描必须由用户点按钮。
/// 有效期 12 小时（缓存的意义是"当天扫过就别再扫"，不是秒级新鲜度）。
final class ScanResultCache {
    static let shared = ScanResultCache()

    static let ttl: TimeInterval = 12 * 3600

    private let directory: URL
    private let encoder = JSONEncoder()
    private let decoder = JSONDecoder()

    private init() {
        let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        #if DEBUG
        // 离线测试用环境变量把缓存指到临时目录，不碰用户真实的缓存
        if let override = ProcessInfo.processInfo.environment["IMAC_SCAN_CACHE_DIR"], !override.isEmpty {
            directory = URL(fileURLWithPath: override, isDirectory: true)
            try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            return
        }
        #endif
        directory = support.appendingPathComponent("iMac/ScanCache", isDirectory: true)
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    }

    // MARK: - 读写

    func save<T: Codable>(_ payload: T, key: String) {
        let entry = Entry(savedAt: Date(), payload: payload)
        guard let data = try? encoder.encode(entry) else { return }
        try? data.write(to: fileURL(key), options: .atomic)
    }

    /// 有效缓存：savedAt + payload；过期/缺失/损坏返回 nil
    func load<T: Codable>(_ type: T.Type, key: String) -> (savedAt: Date, payload: T)? {
        guard let entry = loadEntry(T.self, key: key) else { return nil }
        return (entry.savedAt, entry.payload)
    }

    /// 不过滤过期的缓存（应用列表/快照类：有缓存就显示旧值，刷新交给手动按钮）
    func loadIgnoringTTL<T: Codable>(_ type: T.Type, key: String) -> (savedAt: Date, payload: T)? {
        guard let entry = try? decodeEntry(T.self, key: key) else { return nil }
        return (entry.savedAt, entry.payload)
    }

    /// 上次保存时间（不过滤过期——intro 页"上次扫描 X 前（已过期）"提示用）
    func lastSavedAt(key: String) -> Date? {
        guard let data = try? Data(contentsOf: fileURL(key)),
              let envelope = try? decoder.decode(Envelope.self, from: data)
        else { return nil }
        return envelope.savedAt
    }

    func clear(key: String) {
        try? FileManager.default.removeItem(at: fileURL(key))
    }

    /// 删掉超过 maxAge 没更新过的缓存文件（iMac 自己的数据清理用）。
    /// 这些文件只在写入后才会被改动，隔了这么久的不可能还在写
    func purge(olderThan maxAge: TimeInterval, now: Date = Date()) -> (files: Int, bytes: Int64) {
        let keys: Set<URLResourceKey> = [.contentModificationDateKey, .fileSizeKey]
        guard let children = try? FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: Array(keys)) else {
            return (0, 0)
        }
        var files = 0
        var bytes: Int64 = 0
        for url in children {
            guard let values = try? url.resourceValues(forKeys: keys),
                  let modified = values.contentModificationDate,
                  now.timeIntervalSince(modified) > maxAge
            else { continue }
            if (try? FileManager.default.removeItem(at: url)) != nil {
                files += 1
                bytes += Int64(values.fileSize ?? 0)
            }
        }
        return (files, bytes)
    }

    // MARK: - 内部

    private struct Envelope: Codable { let savedAt: Date }

    private struct Entry<T: Codable>: Codable {
        let savedAt: Date
        let payload: T
    }

    private func loadEntry<T: Codable>(_ type: T.Type, key: String) -> Entry<T>? {
        guard let entry = try? decodeEntry(T.self, key: key),
              Date().timeIntervalSince(entry.savedAt) <= Self.ttl
        else { return nil }
        return entry
    }

    private func decodeEntry<T: Codable>(_ type: T.Type, key: String) throws -> Entry<T> {
        let data = try Data(contentsOf: fileURL(key))
        return try decoder.decode(Entry<T>.self, from: data)
    }

    private func fileURL(_ key: String) -> URL {
        // key 由代码内部拼装（固定字符串 + 枚举），不含用户输入
        directory.appendingPathComponent(key.replacingOccurrences(of: "/", with: "_") + ".json")
    }
}

// MARK: - 距今文案（各页面"上次扫描 X 前"共用）

enum ScanAgeText {
    static func since(_ date: Date) -> String {
        let seconds = Date().timeIntervalSince(date)
        if seconds < 60 { return "刚刚" }
        if seconds < 3600 { return "\(Int(seconds / 60)) 分钟前" }
        if seconds < 24 * 3600 { return "\(Int(seconds / 3600)) 小时前" }
        let formatter = DateFormatter()
        formatter.dateFormat = "M月d日 HH:mm"
        return formatter.string(from: date)
    }
}
