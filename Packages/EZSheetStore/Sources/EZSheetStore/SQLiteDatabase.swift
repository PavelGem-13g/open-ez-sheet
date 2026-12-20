import Foundation
import SQLite3

private let SQLITE_TRANSIENT = unsafeBitCast(-1, to: sqlite3_destructor_type.self)

final class SQLiteDatabase {
    private var db: OpaquePointer?
    let path: String

    init(path: String) throws {
        self.path = path
        if path != ":memory:" {
            let dir = (path as NSString).deletingLastPathComponent
            if !dir.isEmpty {
                try FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
            }
        }
        let flags = SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE | SQLITE_OPEN_FULLMUTEX
        if sqlite3_open_v2(path, &db, flags, nil) != SQLITE_OK {
            let message = db.flatMap { String(cString: sqlite3_errmsg($0)) } ?? "не удалось открыть базу"
            if let db { sqlite3_close(db) }
            throw StoreError.sqlite(message)
        }
        sqlite3_busy_timeout(db, 5_000)
        try execute("PRAGMA foreign_keys = ON;")
        if path != ":memory:" {
            try execute("PRAGMA journal_mode = WAL;")
            #if os(iOS)
            try? FileManager.default.setAttributes(
                [.protectionKey: FileProtectionType.completeUntilFirstUserAuthentication],
                ofItemAtPath: path
            )
            #endif
        }
    }

    deinit {
        if let db { sqlite3_close(db) }
    }

    func close() {
        if let db {
            sqlite3_close(db)
            self.db = nil
        }
    }

    private func bind(_ statement: OpaquePointer?, _ index: Int32, _ value: Any?) throws {
        if value == nil {
            sqlite3_bind_null(statement, index)
        } else if let value = value as? String {
            if sqlite3_bind_text(statement, index, value, -1, SQLITE_TRANSIENT) != SQLITE_OK {
                throw StoreError.sqlite(lastError())
            }
        } else if let value = value as? Int {
            sqlite3_bind_int64(statement, index, Int64(value))
        } else if let value = value as? Int64 {
            sqlite3_bind_int64(statement, index, value)
        } else if let value = value as? Double {
            sqlite3_bind_double(statement, index, value)
        } else if let value = value as? Bool {
            sqlite3_bind_int(statement, index, value ? 1 : 0)
        } else if let value = value as? Data {
            if value.isEmpty {
                sqlite3_bind_zeroblob(statement, index, 0)
            } else {
                let rc = value.withUnsafeBytes { buffer -> Int32 in
                    sqlite3_bind_blob(statement, index, buffer.baseAddress, Int32(value.count), SQLITE_TRANSIENT)
                }
                if rc != SQLITE_OK { throw StoreError.sqlite(lastError()) }
            }
        } else {
            throw StoreError.sqlite("Неподдерживаемый тип параметра SQLite: \(type(of: value))")
        }
    }

    private func lastError() -> String {
        guard let db else { return "база закрыта" }
        return String(cString: sqlite3_errmsg(db))
    }

    func execute(_ sql: String, _ bindings: [Any?] = []) throws {
        guard let db else { throw StoreError.sqlite("база закрыта") }
        if bindings.isEmpty {
            var errorMessage: UnsafeMutablePointer<CChar>?
            let rc = sqlite3_exec(db, sql, nil, nil, &errorMessage)
            if rc != SQLITE_OK {
                let message = errorMessage.map { String(cString: $0) } ?? lastError()
                sqlite3_free(errorMessage)
                throw StoreError.sqlite("\(message) в запросе: \(sql.prefix(120))")
            }
            return
        }
        var statement: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &statement, nil) == SQLITE_OK else {
            throw StoreError.sqlite("\(lastError()) в запросе: \(sql.prefix(120))")
        }
        defer { sqlite3_finalize(statement) }
        for (offset, value) in bindings.enumerated() {
            try bind(statement, Int32(offset + 1), value)
        }
        let rc = sqlite3_step(statement)
        guard rc == SQLITE_DONE || rc == SQLITE_ROW else {
            throw StoreError.sqlite("\(lastError()) в запросе: \(sql.prefix(120))")
        }
    }

    func query<T>(_ sql: String, _ bindings: [Any?] = [], map: (OpaquePointer) throws -> T) throws -> [T] {
        guard let db else { throw StoreError.sqlite("база закрыта") }
        var statement: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &statement, nil) == SQLITE_OK else {
            throw StoreError.sqlite("\(lastError()) в запросе: \(sql.prefix(120))")
        }
        defer { sqlite3_finalize(statement) }
        for (offset, value) in bindings.enumerated() {
            try bind(statement, Int32(offset + 1), value)
        }
        var results: [T] = []
        while true {
            let rc = sqlite3_step(statement)
            if rc == SQLITE_ROW {
                results.append(try map(statement!))
            } else if rc == SQLITE_DONE {
                break
            } else {
                throw StoreError.sqlite("\(lastError()) в запросе: \(sql.prefix(120))")
            }
        }
        return results
    }

    func transaction<T>(_ body: () throws -> T) throws -> T {
        try execute("BEGIN IMMEDIATE;")
        do {
            let result = try body()
            try execute("COMMIT;")
            return result
        } catch {
            _ = try? execute("ROLLBACK;")
            throw error
        }
    }
}

extension OpaquePointer {
    func text(_ index: Int32) -> String? {
        guard let pointer = sqlite3_column_text(self, index) else { return nil }
        return String(cString: pointer)
    }

    func int(_ index: Int32) -> Int? {
        guard sqlite3_column_type(self, index) != SQLITE_NULL else { return nil }
        return Int(sqlite3_column_int64(self, index))
    }

    func double(_ index: Int32) -> Double? {
        guard sqlite3_column_type(self, index) != SQLITE_NULL else { return nil }
        return sqlite3_column_double(self, index)
    }

    func data(_ index: Int32) -> Data? {
        guard sqlite3_column_type(self, index) != SQLITE_NULL else { return nil }
        let count = Int(sqlite3_column_bytes(self, index))
        if count == 0 { return Data() }
        guard let pointer = sqlite3_column_blob(self, index) else { return nil }
        return Data(bytes: pointer, count: count)
    }
}
