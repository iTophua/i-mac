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

    func insert(source: String, result: String, engine: String, from: String?, to: String) {
        queue.sync {
            _ = try? database.insert(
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

    func search(_ query: String, limit: Int = 100) -> [Record] {
        queue.sync {
            var records: [Record] = []
            let escaped = "%" + query.replacingOccurrences(of: "%", with: "\\%") + "%"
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

    func clear() {
        queue.sync {
            _ = try? database.execute("DELETE FROM translate_history")
        }
    }
}
