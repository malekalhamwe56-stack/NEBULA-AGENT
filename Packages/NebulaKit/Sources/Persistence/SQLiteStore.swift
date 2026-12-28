#if canImport(SQLite3)
import Foundation
import SQLite3

public struct SQLiteError: Error, Hashable, Sendable, CustomStringConvertible {
    public let message: String
    public var description: String { "SQLite: \(message)" }
}

/// One table, WAL mode, encrypted at rest by iOS file protection.
public actor SQLiteStore: DocumentStore {
    /// Closes the database when the actor goes away. Only the actor touches the pointer.
    private final class Connection: @unchecked Sendable {
        let pointer: OpaquePointer
        init(_ pointer: OpaquePointer) { self.pointer = pointer }
        deinit { sqlite3_close_v2(pointer) }
    }

    private let connection: Connection

    public init(url: URL) throws {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        var pointer: OpaquePointer?
        var flags = SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE | SQLITE_OPEN_FULLMUTEX
        #if os(iOS)
        flags |= SQLITE_OPEN_FILEPROTECTION_COMPLETEUNTILFIRSTUSERAUTHENTICATION
        #endif
        guard sqlite3_open_v2(url.path, &pointer, flags, nil) == SQLITE_OK, let pointer else {
            let message = pointer.map { String(cString: sqlite3_errmsg($0)) } ?? "could not open the database"
            sqlite3_close_v2(pointer)
            throw SQLiteError(message: message)
        }
        connection = Connection(pointer)
        let setup = """
            PRAGMA journal_mode = WAL;
            PRAGMA synchronous = NORMAL;
            CREATE TABLE IF NOT EXISTS records (
                collection TEXT NOT NULL, id TEXT NOT NULL, date REAL NOT NULL, body BLOB NOT NULL,
                PRIMARY KEY (collection, id)
            ) WITHOUT ROWID;
            CREATE INDEX IF NOT EXISTS records_by_date ON records (collection, date DESC);
            PRAGMA user_version = 1;
            """
        guard sqlite3_exec(pointer, setup, nil, nil, nil) == SQLITE_OK else {
            throw SQLiteError(message: String(cString: sqlite3_errmsg(pointer)))
        }
    }

    public func put(_ data: Data, id: String, in collection: String, date: Date) throws {
        _ = try run(
            "INSERT INTO records (collection, id, date, body) VALUES (?1, ?2, ?3, ?4) "
                + "ON CONFLICT (collection, id) DO UPDATE SET date = excluded.date, body = excluded.body",
            [.text(collection), .text(id), .real(date.timeIntervalSince1970), .blob(data)])
    }

    public func get(_ id: String, in collection: String) throws -> Data? {
        try run("SELECT body FROM records WHERE collection = ?1 AND id = ?2", [.text(collection), .text(id)]).first
    }

    public func list(_ collection: String) throws -> [Data] {
        try run("SELECT body FROM records WHERE collection = ?1 ORDER BY date DESC", [.text(collection)])
    }

    public func delete(_ id: String, in collection: String) throws {
        _ = try run("DELETE FROM records WHERE collection = ?1 AND id = ?2", [.text(collection), .text(id)])
    }

    public func delete(prefix: String, in collection: String) throws {
        _ = try run("DELETE FROM records WHERE collection = ?1 AND substr(id, 1, length(?2)) = ?2", [.text(collection), .text(prefix)])
    }

    public func deleteAll(in collection: String) throws {
        _ = try run("DELETE FROM records WHERE collection = ?1", [.text(collection)])
    }

    private enum Value {
        case text(String), real(Double), blob(Data)
    }

    private func run(_ sql: String, _ values: [Value]) throws -> [Data] {
        let database = connection.pointer
        func failure() -> SQLiteError { SQLiteError(message: String(cString: sqlite3_errmsg(database))) }
        var statement: OpaquePointer?
        guard sqlite3_prepare_v2(database, sql, -1, &statement, nil) == SQLITE_OK else { throw failure() }
        defer { sqlite3_finalize(statement) }
        // Tells SQLite to copy the bytes, because Swift may free them before the statement runs.
        let transient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)
        for (offset, value) in values.enumerated() {
            let index = Int32(offset + 1)
            let status: Int32 =
                switch value {
                case .text(let text): sqlite3_bind_text(statement, index, text, -1, transient)
                case .real(let number): sqlite3_bind_double(statement, index, number)
                case .blob(let data):
                    data.withUnsafeBytes { sqlite3_bind_blob(statement, index, $0.baseAddress, Int32(data.count), transient) }
                }
            guard status == SQLITE_OK else { throw failure() }
        }
        var rows: [Data] = []
        while true {
            switch sqlite3_step(statement) {
            case SQLITE_ROW:
                let count = Int(sqlite3_column_bytes(statement, 0))
                rows.append(sqlite3_column_blob(statement, 0).map { Data(bytes: $0, count: count) } ?? Data())
            case SQLITE_DONE: return rows
            default: throw failure()
            }
        }
    }
}
#endif
