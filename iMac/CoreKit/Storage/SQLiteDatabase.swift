import Foundation
import SQLite3

/// 轻量 SQLite 值类型（绑定参数与读取结果共用）
enum SQLiteValue {
    case null
    case int(Int64)
    case real(Double)
    case text(String)
    case blob(Data)
}

/// 结果行：列名 → 值，带类型便捷读取
struct SQLRow {
    fileprivate let values: [String: SQLiteValue]

    subscript(column: String) -> SQLiteValue? { values[column] }

    func string(_ column: String) -> String? {
        if case .text(let s)? = values[column] { return s }
        return nil
    }

    func int(_ column: String) -> Int64? {
        switch values[column] {
        case .int(let i): return i
        case .real(let d): return Int64(d)
        default: return nil
        }
    }

    func double(_ column: String) -> Double? {
        switch values[column] {
        case .real(let d): return d
        case .int(let i): return Double(i)
        default: return nil
        }
    }

    func blob(_ column: String) -> Data? {
        if case .blob(let b)? = values[column] { return b }
        return nil
    }
}

/// SQLite C API 的最小封装：参数绑定、执行、查询。
/// 打开时使用 FULLMUTEX，调用方负责业务层串行化（各 Store 用自己的串行队列）。
final class SQLiteDatabase {

    /// SQLITE_TRANSIENT 是 C 宏（(sqlite3_destructor_type)-1），Swift 不可见，此处等价定义：
    /// 绑定后立即拷贝数据，析构回调可安全传 -1
    private static let SQLITE_TRANSIENT = unsafeBitCast(
        -1,
        to: sqlite3_destructor_type.self
    )

    private var handle: OpaquePointer?
    private let path: String

    init(path: String) throws {
        self.path = path
        var db: OpaquePointer?
        let flags = SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE | SQLITE_OPEN_FULLMUTEX
        guard sqlite3_open_v2(path, &db, flags, nil) == SQLITE_OK, let db else {
            let message = db.map { String(cString: sqlite3_errmsg($0)) } ?? "unknown"
            if let db { sqlite3_close(db) }
            throw NSError(
                domain: "SQLiteDatabase",
                code: 1,
                userInfo: [NSLocalizedDescriptionKey: "打开数据库失败(\(path)): \(message)"]
            )
        }
        handle = db
        // WAL 模式：读写并发更好，崩溃恢复更稳
        _ = try? execute("PRAGMA journal_mode=WAL;")
        _ = try? execute("PRAGMA foreign_keys=ON;")
    }

    deinit {
        if let handle {
            sqlite3_close_v2(handle)
        }
    }

    /// 执行无参数语句（DDL / PRAGMA）
    func execute(_ sql: String) throws {
        var errMsg: UnsafeMutablePointer<CChar>?
        guard sqlite3_exec(handle, sql, nil, nil, &errMsg) == SQLITE_OK else {
            let message = errMsg.map { String(cString: $0) } ?? "unknown"
            sqlite3_free(errMsg)
            throw NSError(
                domain: "SQLiteDatabase",
                code: 2,
                userInfo: [NSLocalizedDescriptionKey: "执行失败: \(message)\nSQL: \(sql)"]
            )
        }
    }

    /// 执行带参数语句，返回受影响行数
    @discardableResult
    func run(_ sql: String, _ params: [SQLiteValue] = []) throws -> Int {
        let statement = try prepare(sql, params)
        defer { sqlite3_finalize(statement) }
        guard sqlite3_step(statement) == SQLITE_DONE else {
            throw stepError(sql)
        }
        return Int(sqlite3_changes(handle))
    }

    /// 执行并返回最后插入的 rowid
    @discardableResult
    func insert(_ sql: String, _ params: [SQLiteValue] = []) throws -> Int64 {
        let statement = try prepare(sql, params)
        defer { sqlite3_finalize(statement) }
        guard sqlite3_step(statement) == SQLITE_DONE else {
            throw stepError(sql)
        }
        return sqlite3_last_insert_rowid(handle)
    }

    /// 查询，逐行回调
    func query(_ sql: String, _ params: [SQLiteValue] = [], _ row: (SQLRow) -> Void) throws {
        let statement = try prepare(sql, params)
        defer { sqlite3_finalize(statement) }
        while sqlite3_step(statement) == SQLITE_ROW {
            var values: [String: SQLiteValue] = [:]
            let columnCount = sqlite3_column_count(statement)
            for index in 0..<columnCount {
                let name = String(cString: sqlite3_column_name(statement, index))
                values[name] = Self.readValue(statement, index)
            }
            row(SQLRow(values: values))
        }
    }

    // MARK: - 内部

    private func prepare(_ sql: String, _ params: [SQLiteValue]) throws -> OpaquePointer {
        var statement: OpaquePointer?
        guard sqlite3_prepare_v2(handle, sql, -1, &statement, nil) == SQLITE_OK, let statement else {
            throw NSError(
                domain: "SQLiteDatabase",
                code: 3,
                userInfo: [NSLocalizedDescriptionKey: "准备语句失败: \(String(cString: sqlite3_errmsg(handle))))\nSQL: \(sql)"]
            )
        }
        for (offset, param) in params.enumerated() {
            let index = Int32(offset + 1)
            let status: Int32
            switch param {
            case .null:
                status = sqlite3_bind_null(statement, index)
            case .int(let value):
                status = sqlite3_bind_int64(statement, index, value)
            case .real(let value):
                status = sqlite3_bind_double(statement, index, value)
            case .text(let value):
                status = sqlite3_bind_text(statement, index, value, -1, Self.SQLITE_TRANSIENT)
            case .blob(let data):
                status = data.withUnsafeBytes { buffer in
                    sqlite3_bind_blob(statement, index, buffer.baseAddress, Int32(data.count), Self.SQLITE_TRANSIENT)
                }
            }
            if status != SQLITE_OK {
                sqlite3_finalize(statement)
                throw NSError(
                    domain: "SQLiteDatabase",
                    code: 4,
                    userInfo: [NSLocalizedDescriptionKey: "绑定参数 \(offset) 失败"]
                )
            }
        }
        return statement
    }

    private func stepError(_ sql: String) -> Error {
        NSError(
            domain: "SQLiteDatabase",
            code: 5,
            userInfo: [NSLocalizedDescriptionKey: "执行失败: \(String(cString: sqlite3_errmsg(handle)))\nSQL: \(sql)"]
        )
    }

    private static func readValue(_ statement: OpaquePointer, _ index: Int32) -> SQLiteValue {
        switch sqlite3_column_type(statement, index) {
        case SQLITE_INTEGER: return .int(sqlite3_column_int64(statement, index))
        case SQLITE_FLOAT: return .real(sqlite3_column_double(statement, index))
        case SQLITE_TEXT: return .text(String(cString: sqlite3_column_text(statement, index)))
        case SQLITE_BLOB:
            if let bytes = sqlite3_column_blob(statement, index) {
                let count = Int(sqlite3_column_bytes(statement, index))
                return .blob(Data(bytes: bytes, count: count))
            }
            return .blob(Data())
        default: return .null
        }
    }
}
