import Foundation

/// 翻译历史仓库（SQLite，复用 CoreKit 的 SQLiteDatabase）
final class TranslateStore {
    static let shared = TranslateStore()

    struct Record: Identifiable, Hashable {
        var id: Int64
        var sourceText: String
        var resultText: String
        var engine: String
        var fromLanguage: String?
        var toLanguage: String
        var createdAt: Date

        /// 引擎展示名：库里存的是引擎 id（llm/deepl/apple），
        /// 直接渲染会露出内部标识，历史行一律走这里
        var engineDisplayName: String {
            TranslateEngineCatalog.displayName(for: engine)
        }
    }

    private let database: SQLiteDatabase
    private let queue = DispatchQueue(label: "imac.translate.store")

    private init() {
        let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        try? FileManager.default.createDirectory(
            at: support.appendingPathComponent("iMac", isDirectory: true),
            withIntermediateDirectories: true
        )
        let path = support.appendingPathComponent("iMac/translate.sqlite").path
        database = (try? SQLiteDatabase(path: path))
            ?? (try! SQLiteDatabase(path: NSTemporaryDirectory() + "iMac-translate-fallback.sqlite"))
        try? database.execute("""
        CREATE TABLE IF NOT EXISTS translate_history (
            id INTEGER PRIMARY KEY AUTOINCREMENT,
            source_text TEXT NOT NULL,
            result_text TEXT NOT NULL,
            engine TEXT NOT NULL,
            from_lang TEXT,
            to_lang TEXT NOT NULL,
            created_at REAL NOT NULL
        );
        CREATE INDEX IF NOT EXISTS idx_translate_created ON translate_history(created_at DESC);
        """)
    }

    /// 异步入库：翻译完成的回调在主线程，SQLite 写入带 fsync，不能让主线程等
    func insert(source: String, result: String, engine: String, from: String?, to: String) {
        queue.async {
            _ = try? self.database.insert(
                """
                INSERT INTO translate_history (source_text, result_text, engine, from_lang, to_lang, created_at)
                VALUES (?, ?, ?, ?, ?, ?)
                """,
                [
                    .text(source),
                    .text(result),
                    .text(engine),
                    .text(from ?? ""),
                    .text(to),
                    .real(Date().timeIntervalSince1970),
                ]
            )
        }
    }

    func recent(limit: Int = 100) -> [Record] {
        queue.sync {
            var records: [Record] = []
            try? database.query(
                "SELECT * FROM translate_history ORDER BY created_at DESC LIMIT ?",
                [.int(Int64(limit))]
            ) { row in
                records.append(
                    Record(
                        id: row.int("id") ?? -1,
                        sourceText: row.string("source_text") ?? "",
                        resultText: row.string("result_text") ?? "",
                        engine: row.string("engine") ?? "",
                        fromLanguage: row.string("from_lang").flatMap { $0.isEmpty ? nil : $0 },
                        toLanguage: row.string("to_lang") ?? "",
                        createdAt: Date(timeIntervalSince1970: row.double("created_at") ?? 0)
                    )
                )
            }
            return records
        }
    }

    /// 异步版本：历史面板首屏与清空后走后台线程，主线程不等 SQLite
    func recentAsync(limit: Int = 100) async -> [Record] {
        await Task.detached(priority: .userInitiated) {
            TranslateStore.shared.recent(limit: limit)
        }.value
    }

    /// 异步版本：搜索逐字触发，全表 LIKE 不能压在主线程
    /// （source/result 两列 TEXT 全扫，历史量上千后主线程会明显掉帧）
    func searchAsync(_ query: String, limit: Int = 100) async -> [Record] {
        await Task.detached(priority: .userInitiated) {
            TranslateStore.shared.search(query, limit: limit)
        }.value
    }

    func search(_ query: String, limit: Int = 100) -> [Record] {
        queue.sync {
            var records: [Record] = []
            let escaped = Self.likeContains(Self.escapeLike(query))
            try? database.query(
                """
                SELECT * FROM translate_history
                WHERE source_text LIKE ? ESCAPE '\\' OR result_text LIKE ? ESCAPE '\\'
                ORDER BY created_at DESC LIMIT ?
                """,
                [.text(escaped), .text(escaped), .int(Int64(limit))]
            ) { row in
                records.append(
                    Record(
                        id: row.int("id") ?? -1,
                        sourceText: row.string("source_text") ?? "",
                        resultText: row.string("result_text") ?? "",
                        engine: row.string("engine") ?? "",
                        fromLanguage: row.string("from_lang").flatMap { $0.isEmpty ? nil : $0 },
                        toLanguage: row.string("to_lang") ?? "",
                        createdAt: Date(timeIntervalSince1970: row.double("created_at") ?? 0)
                    )
                )
            }
            return records
        }
    }

    // MARK: LIKE 转义

    /// LIKE 通配符转义：除了 % 还要转义 _ ——只转义 % 时，用户输入
    /// "a_b" 会被当成单字符通配符，匹配到完全不相干的记录；
    /// ESCAPE 字符本身（\）同样要转义，否则尾号斜杠会吞掉下一个字符
    static func escapeLike(_ query: String) -> String {
        var escaped = ""
        escaped.reserveCapacity(query.count * 2)
        for character in query {
            switch character {
            case "\\", "%", "_":
                escaped.append("\\")
                escaped.append(character)
            default:
                escaped.append(character)
            }
        }
        return escaped
    }

    static func likeContains(_ escaped: String) -> String {
        "%" + escaped + "%"
    }

    /// 异步清空；随后的查询排在同一个串行队列上，读到的就是清空后的结果
    func clear() {
        queue.async {
            _ = try? self.database.execute("DELETE FROM translate_history")
        }
    }
}
