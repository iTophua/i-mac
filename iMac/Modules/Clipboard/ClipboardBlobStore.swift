import Foundation

/// 剪贴板二进制仓：图片 / 富文本数据落 Application Support/iMac/ClipboardData/<hash前2位>/<hash>。
/// 同 hash 只存一份；删除条目时若无其他引用则清理文件。
final class ClipboardBlobStore {
    static let shared = ClipboardBlobStore()

    private let rootURL: URL
    private let fileManager = FileManager.default

    init(rootDirectory: URL? = nil) {
        let base = rootDirectory ?? Self.defaultRoot()
        rootURL = base
        try? fileManager.createDirectory(at: base, withIntermediateDirectories: true)
    }

    static func defaultRoot() -> URL {
        let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        return support.appendingPathComponent("iMac/ClipboardData", isDirectory: true)
    }

    /// 保存数据（按 hash 命名），返回相对路径；已存在则直接复用
    func save(_ data: Data, hash: String) throws -> String {
        let relativePath = "\(String(hash.prefix(2)))/\(hash)"
        let fileURL = rootURL.appendingPathComponent(relativePath)
        if !fileManager.fileExists(atPath: fileURL.path) {
            try fileManager.createDirectory(
                at: fileURL.deletingLastPathComponent(),
                withIntermediateDirectories: true
            )
            try data.write(to: fileURL, options: .atomic)
        }
        return relativePath
    }

    /// 读取数据
    func load(_ relativePath: String?) -> Data? {
        guard let relativePath else { return nil }
        return try? Data(contentsOf: rootURL.appendingPathComponent(relativePath))
    }

    /// 删除文件（仅当没有其他数据库行引用此 hash 时才应调用）
    func delete(_ relativePath: String?) {
        guard let relativePath else { return }
        try? fileManager.removeItem(at: rootURL.appendingPathComponent(relativePath))
    }

    /// 启动时清理孤儿文件（无数据库引用的 blob）——由 ClipboardStore 在启动时驱动
    func cleanOrphans(referencedPaths: Set<String>) {
        guard let enumerator = fileManager.enumerator(
            at: rootURL,
            includingPropertiesForKeys: [.isRegularFileKey],
            options: [.skipsHiddenFiles]
        ) else { return }

        var deletedCount = 0
        for case let url as URL in enumerator {
            guard (try? url.resourceValues(forKeys: [.isRegularFileKey]))?.isRegularFile == true else {
                continue
            }
            let relativePath = url.path.replacingOccurrences(
                of: rootURL.path + "/",
                with: ""
            )
            if !referencedPaths.contains(relativePath) {
                try? fileManager.removeItem(at: url)
                deletedCount += 1
            }
        }
        if deletedCount > 0 {
            NSLog("[iMac] 剪贴板二进制仓清理孤儿文件 \(deletedCount) 个")
        }
    }
}
