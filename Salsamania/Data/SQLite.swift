import Foundation
import SQLite3

private let SQLITE_TRANSIENT = unsafeBitCast(-1, to: sqlite3_destructor_type.self)

struct DBError: Error, LocalizedError {
    let message: String
    var errorDescription: String? { message }
}

/// Fila de resultado con acceso por nombre de columna.
struct Row {
    let values: [String: Any]

    func int(_ key: String) -> Int64? {
        if let v = values[key] as? Int64 { return v }
        if let v = values[key] as? Double { return Int64(v) }
        if let v = values[key] as? String { return Int64(v) }
        return nil
    }

    func double(_ key: String) -> Double? {
        if let v = values[key] as? Double { return v }
        if let v = values[key] as? Int64 { return Double(v) }
        if let v = values[key] as? String { return Double(v) }
        return nil
    }

    func string(_ key: String) -> String? {
        if let v = values[key] as? String { return v }
        if let v = values[key] as? Int64 { return String(v) }
        if let v = values[key] as? Double { return String(v) }
        return nil
    }
}

/// Envoltorio mínimo sobre la API C de SQLite. Se usa siempre desde el hilo principal.
final class SQLiteDB {
    private var handle: OpaquePointer?

    init(path: String) throws {
        if sqlite3_open_v2(path, &handle, SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE | SQLITE_OPEN_FULLMUTEX, nil) != SQLITE_OK {
            throw DBError(message: "No se pudo abrir la base de datos: \(lastError)")
        }
        try execute("PRAGMA foreign_keys = ON")
        try execute("PRAGMA journal_mode = WAL")
    }

    deinit { sqlite3_close(handle) }

    private var lastError: String { String(cString: sqlite3_errmsg(handle)) }

    var lastInsertRowID: Int64 { sqlite3_last_insert_rowid(handle) }

    private func prepare(_ sql: String, _ params: [Any?]) throws -> OpaquePointer {
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(handle, sql, -1, &stmt, nil) == SQLITE_OK, let stmt else {
            throw DBError(message: "SQL inválido (\(lastError)): \(sql)")
        }
        for (i, p) in params.enumerated() {
            let idx = Int32(i + 1)
            switch p {
            case nil: sqlite3_bind_null(stmt, idx)
            case let v as Int: sqlite3_bind_int64(stmt, idx, Int64(v))
            case let v as Int64: sqlite3_bind_int64(stmt, idx, v)
            case let v as Double: sqlite3_bind_double(stmt, idx, v)
            case let v as Bool: sqlite3_bind_int64(stmt, idx, v ? 1 : 0)
            case let v as String: sqlite3_bind_text(stmt, idx, v, -1, SQLITE_TRANSIENT)
            default: sqlite3_bind_text(stmt, idx, "\(p!)", -1, SQLITE_TRANSIENT)
            }
        }
        return stmt
    }

    @discardableResult
    func execute(_ sql: String, _ params: [Any?] = []) throws -> Int {
        let stmt = try prepare(sql, params)
        defer { sqlite3_finalize(stmt) }
        var rc = sqlite3_step(stmt)
        while rc == SQLITE_ROW { rc = sqlite3_step(stmt) }
        guard rc == SQLITE_DONE else { throw DBError(message: "\(lastError) — \(sql)") }
        return Int(sqlite3_changes(handle))
    }

    func query(_ sql: String, _ params: [Any?] = []) throws -> [Row] {
        let stmt = try prepare(sql, params)
        defer { sqlite3_finalize(stmt) }
        var rows: [Row] = []
        let count = sqlite3_column_count(stmt)
        let names = (0..<count).map { String(cString: sqlite3_column_name(stmt, $0)) }
        while true {
            let rc = sqlite3_step(stmt)
            if rc == SQLITE_DONE { break }
            guard rc == SQLITE_ROW else { throw DBError(message: "\(lastError) — \(sql)") }
            var values: [String: Any] = [:]
            for i in 0..<count {
                switch sqlite3_column_type(stmt, i) {
                case SQLITE_INTEGER: values[names[Int(i)]] = sqlite3_column_int64(stmt, i)
                case SQLITE_FLOAT: values[names[Int(i)]] = sqlite3_column_double(stmt, i)
                case SQLITE_TEXT: values[names[Int(i)]] = String(cString: sqlite3_column_text(stmt, i))
                default: break
                }
            }
            rows.append(Row(values: values))
        }
        return rows
    }

    func transaction(_ body: () throws -> Void) throws {
        try execute("BEGIN IMMEDIATE")
        do {
            try body()
            try execute("COMMIT")
        } catch {
            try? execute("ROLLBACK")
            throw error
        }
    }
}
