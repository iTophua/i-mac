import Foundation

/// 剪贴板历史仓库：SQLite 存储 + 容量/过期 LRU 治理。
/// 所有公开方法在内部串行队列上执行，线程安全。
final class ClipboardStore {
    static let shared = ClipboardStore()

    struct Config {
        var maxItems = 1000
        var maxTotalBytes: Int64 = 500 * 1024 * 1024 // 500MB
        var expiryDays = 90
    }

    var config = Config()

    private let database: SQLiteDatabase
    private let blobStore: ClipboardBlobStore
    private let queue = DispatchQueue(label: "imac.clipboard.store")

    private init(database: SQLiteDatabase? = nil, blobStore: ClipboardBlobStore? = nil) {
        let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        try? FileManager.default.createDirectory(
            at: support.appendingPathComponent("iMac", isDirectory: true),
            withIntermediateDirectories: true
        )
        let dbPath = support.appendingPathComponent("iMac/clipboard.sqlite").path
        self.database = database
            ?? (try? SQLiteDatabase(path: dbPath))
            ?? (try! SQLiteDatabase(path: NSTemporaryDirectory() + "iMac-clipboard-fallback.sqlite"))
        self.blobStore = blobStore ?? ClipboardBlobStore.shared
        // 设置持久化（ClipboardSettingsView 写 @AppStorage，此处启动时读取）
        let defaults = UserDefaults.standard
        if defaults.object(forKey: "clipboard.maxItems") != nil {
            config.maxItems = defaults.integer(forKey: "clipboard.maxItems")
        }
        if defaults.object(forKey: "clipboard.expiryDays") != nil {
            config.expiryDays = defaults.integer(forKey: "clipboard.expiryDays")
        }
        migrateIfNeeded()
    }

    /// 手动触发治理（设置页"立即清理"按钮）
    func trimNow() {
        queue.sync { enforceLimits() }
    }

    // MARK: - Schema

    private func migrateIfNeeded() {
        let sql = """
        CREATE TABLE IF NOT EXISTS clipboard_items (
            id INTEGER PRIMARY KEY AUTOINCREMENT,
            type TEXT NOT NULL,
            text TEXT,
            rich_path TEXT,
            image_path TEXT,
            content_hash TEXT NOT NULL,
            source_app TEXT,
            copied_at REAL NOT NULL,
            copy_count INTEGER NOT NULL DEFAULT 1,
            pinned INTEGER NOT NULL DEFAULT 0,
            ocr_text TEXT,
            size_bytes INTEGER NOT NULL DEFAULT 0
        );
        CREATE INDEX IF NOT EXISTS idx_clip_copied_at ON clipboard_items(copied_at DESC);
        CREATE INDEX IF NOT EXISTS idx_clip_hash ON clipboard_items(content_hash);
        CREATE INDEX IF NOT EXISTS idx_clip_pinned ON clipboard_items(pinned);
        """
        do {
            try database.execute(sql)
            // 启动治理：清过期 + 清孤儿文件
            enforceExpiry()
            let paths = Set(referencedPaths())
            blobStore.cleanOrphans(referencedPaths: paths)
        } catch {
            NSLog("[iMac] 剪贴板库初始化失败: \(error)")
        }
    }

    // MARK: - 写入

    /// 插入草稿；若同 hash 已存在则合并（移到最新、计数 +1）。返回条目 id 与是否为合并。
    @discardableResult
    func insert(_ draft: ClipboardDraft, sourceApp: String?) -> (id: Int64, merged: Bool) {
        queue.sync {
            do {
                // 同 hash 去重：任意位置存在即合并置顶
                var existingID: Int64?
                try database.query(
                    "SELECT id FROM clipboard_items WHERE content_hash = ? ORDER BY copied_at DESC LIMIT 1",
                    [.text(draft.contentHash)]
                ) { row in
                    existingID = row.int("id")
                }

                var imagePath: String?
                if let imageData = draft.imageData {
                    imagePath = try? blobStore.save(imageData, hash: draft.contentHash)
                }
                var richPath: String?
                if let rtfData = draft.rtfData {
                    let rtfHash = ContentHasher.hash(rtfData)
                    richPath = try? blobStore.save(rtfData, hash: "rtf-" + rtfHash)
                }

                if let existingID {
                    // 这次复制没带的附件（纯文本再复制没有 RTF / 图片落盘失败）
                    // 保留条目原有的：'' 不是 NULL，COALESCE 拦不住，要先 NULLIF
                    try database.run(
                        """
                        UPDATE clipboard_items
                        SET copied_at = ?, copy_count = copy_count + 1,
                            source_app = COALESCE(NULLIF(?, ''), source_app),
                            image_path = COALESCE(NULLIF(?, ''), image_path),
                            rich_path = COALESCE(NULLIF(?, ''), rich_path)
                        WHERE id = ?
                        """,
                        [.real(Date().timeIntervalSince1970), .text(sourceApp ?? ""), .text(imagePath ?? ""), .text(richPath ?? ""), .int(existingID)]
                    )
                    return (existingID, true)
                }

                let rowid = try database.insert(
                    """
                    INSERT INTO clipboard_items
                        (type, text, rich_path, image_path, content_hash, source_app, copied_at, copy_count, pinned, ocr_text, size_bytes)
                    VALUES (?, ?, ?, ?, ?, ?, ?, 1, 0, NULL, ?)
                    """,
                    [
                        .text(draft.type.rawValue),
                        .text(draft.text),
                        .text(richPath ?? ""),
                        .text(imagePath ?? ""),
                        .text(draft.contentHash),
                        .text(sourceApp ?? ""),
                        .real(Date().timeIntervalSince1970),
                        .int(draft.sizeBytes),
                    ]
                )
                enforceLimits()
                return (rowid, false)
            } catch {
                NSLog("[iMac] 剪贴板入库失败: \(error)")
                return (-1, false)
            }
        }
    }

    /// 更新 OCR 文本（WP6 调用）。没识别出文字也要写空串：`ocr_text IS NOT NULL`
    /// 表示这张图识别过，再次入史时不必重跑
    func updateOCR(id: Int64, text: String) {
        queue.sync {
            try? database.run(
                "UPDATE clipboard_items SET ocr_text = ? WHERE id = ?",
                [.text(text), .int(id)]
            )
        }
    }

    func setPinned(id: Int64, _ pinned: Bool) {
        queue.sync {
            try? database.run(
                "UPDATE clipboard_items SET pinned = ? WHERE id = ?",
                [.int(pinned ? 1 : 0), .int(id)]
            )
        }
    }

    /// 删除单条（同步清理无引用 blob）
    func delete(id: Int64) {
        queue.sync {
            let item = fetchByIDLocked(id)
            _ = try? database.run("DELETE FROM clipboard_items WHERE id = ? AND pinned = 0", [.int(id)])
            if let item {
                deleteBlobsIfUnreferenced(item)
            }
        }
    }

    /// 清空历史（默认保留收藏）
    func clearAll(keepPinned: Bool = true) {
        queue.sync {
            _ = try? database.run("DELETE FROM clipboard_items WHERE pinned = 0 OR ?", [.int(keepPinned ? 0 : 1)])
            let paths = Set(referencedPathsLocked())
            blobStore.cleanOrphans(referencedPaths: paths)
        }
    }

    // MARK: - 读取

    struct QueryFilter {
        var type: iMacClipboardItemType?
        var searchText: String?
        var pinnedOnly: Bool = false
        var limit = 200
        var offset = 0
    }

    func fetch(_ filter: QueryFilter) -> [iMacClipboardItem] {
        queue.sync { fetchLocked(filter) }
    }

    func item(id: Int64) -> iMacClipboardItem? {
        queue.sync { fetchByIDLocked(id) }
    }

    func totalCount() -> Int {
        queue.sync {
            var count: Int64 = 0
            try? database.query("SELECT COUNT(*) AS c FROM clipboard_items") { row in
                count = row.int("c") ?? 0
            }
            return Int(count)
        }
    }

    func totalSizeBytes() -> Int64 {
        queue.sync {
            var total: Int64 = 0
            try? database.query("SELECT COALESCE(SUM(size_bytes), 0) AS s FROM clipboard_items") { row in
                total = row.int("s") ?? 0
            }
            return total
        }
    }

    // MARK: - 治理（锁定状态下的私有方法，queue.sync 内调用）

    private func enforceExpiry() {
        let cutoff = Date().addingTimeInterval(-Double(config.expiryDays) * 86400).timeIntervalSince1970
        _ = try? database.run(
            "DELETE FROM clipboard_items WHERE pinned = 0 AND copied_at < ?",
            [.real(cutoff)]
        )
    }

    /// 过期 + 容量治理，每次入库后跑。过期清理原先只在启动和设置页
    /// 「立即清理」时跑——菜单栏 app 常驻，几周不重启的话过期条目就一直
    /// 留着；copied_at 有索引，没有过期行时只是一次空扫
    private func enforceLimits() {
        enforceExpiry()

        // 条数上限：删最旧的未收藏条目
        var excess: Int64 = 0
        try? database.query(
            """
            SELECT COUNT(*) AS c FROM clipboard_items
            """
        ) { row in
            let count = row.int("c") ?? 0
            excess = max(0, count - Int64(config.maxItems))
        }
        if excess > 0 {
            _ = try? database.run(
                """
                DELETE FROM clipboard_items WHERE id IN (
                    SELECT id FROM clipboard_items WHERE pinned = 0 ORDER BY copied_at ASC LIMIT ?
                )
                """,
                [.int(excess)]
            )
        }

        // 体积上限：删最旧的未收藏条目直到达标
        var total: Int64 = 0
        try? database.query("SELECT COALESCE(SUM(size_bytes), 0) AS s FROM clipboard_items") { row in
            total = row.int("s") ?? 0
        }
        while total > config.maxTotalBytes {
            var victimID: Int64?
            var victimSize: Int64 = 0
            try? database.query(
                "SELECT id, size_bytes FROM clipboard_items WHERE pinned = 0 ORDER BY copied_at ASC LIMIT 1"
            ) { row in
                victimID = row.int("id")
                victimSize = row.int("size_bytes") ?? 0
            }
            guard let victimID, victimSize > 0 else { break } // 没有可删的大条目或无条目可删
            _ = try? database.run("DELETE FROM clipboard_items WHERE id = ?", [.int(victimID)])
            total -= victimSize
        }
    }

    private func fetchLocked(_ filter: QueryFilter) -> [iMacClipboardItem] {
        var conditions: [String] = []
        var params: [SQLiteValue] = []

        if let type = filter.type {
            conditions.append("type = ?")
            params.append(.text(type.rawValue))
        }
        if filter.pinnedOnly {
            conditions.append("pinned = 1")
        }
        if let search = filter.searchText?.trimmingCharacters(in: .whitespacesAndNewlines), !search.isEmpty {
            conditions.append("(text LIKE ? ESCAPE '\\' OR ocr_text LIKE ? ESCAPE '\\')")
            let escaped = "%" + search
                .replacingOccurrences(of: "\\", with: "\\\\")
                .replacingOccurrences(of: "%", with: "\\%")
                .replacingOccurrences(of: "_", with: "\\_") + "%"
            params.append(.text(escaped))
            params.append(.text(escaped))
        }

        let whereClause = conditions.isEmpty ? "" : "WHERE " + conditions.joined(separator: " AND ")
        let sql = """
        SELECT * FROM clipboard_items \(whereClause)
        ORDER BY pinned DESC, copied_at DESC LIMIT ? OFFSET ?
        """
        params.append(.int(Int64(filter.limit)))
        params.append(.int(Int64(filter.offset)))

        var items: [iMacClipboardItem] = []
        do {
            try database.query(sql, params) { row in
                items.append(Self.item(from: row))
            }
        } catch {
            NSLog("[iMac] 剪贴板查询失败: \(error)")
        }
        return items
    }

    private func fetchByIDLocked(_ id: Int64) -> iMacClipboardItem? {
        var item: iMacClipboardItem?
        try? database.query("SELECT * FROM clipboard_items WHERE id = ?", [.int(id)]) { row in
            item = Self.item(from: row)
        }
        return item
    }

    private func referencedPaths() -> Set<String> { referencedPathsLocked() }

    private func referencedPathsLocked() -> Set<String> {
        var paths: Set<String> = []
        try? database.query("SELECT image_path, rich_path FROM clipboard_items") { row in
            if let p = row.string("image_path"), !p.isEmpty { paths.insert(p) }
            if let p = row.string("rich_path"), !p.isEmpty { paths.insert(p) }
        }
        return paths
    }

    private func deleteBlobsIfUnreferenced(_ item: iMacClipboardItem) {
        let stillReferenced = referencedPathsLocked()
        if let path = item.imagePath, !stillReferenced.contains(path) {
            blobStore.delete(path)
        }
        if let path = item.richPath, !stillReferenced.contains(path) {
            blobStore.delete(path)
        }
    }

    // MARK: - 行映射

    private static func item(from row: SQLRow) -> iMacClipboardItem {
        iMacClipboardItem(
            id: row.int("id") ?? -1,
            type: iMacClipboardItemType(rawValue: row.string("type") ?? "") ?? .text,
            text: row.string("text"),
            richPath: row.string("rich_path").flatMap { $0.isEmpty ? nil : $0 },
            imagePath: row.string("image_path").flatMap { $0.isEmpty ? nil : $0 },
            contentHash: row.string("content_hash") ?? "",
            sourceApp: row.string("source_app").flatMap { $0.isEmpty ? nil : $0 },
            copiedAt: Date(timeIntervalSince1970: row.double("copied_at") ?? 0),
            copyCount: Int(row.int("copy_count") ?? 1),
            pinned: (row.int("pinned") ?? 0) == 1,
            ocrText: row.string("ocr_text").flatMap { $0.isEmpty ? nil : $0 },
            ocrAttempted: row.string("ocr_text") != nil,
            sizeBytes: row.int("size_bytes") ?? 0
        )
    }
}
