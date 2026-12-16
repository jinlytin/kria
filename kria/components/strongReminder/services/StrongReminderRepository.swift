import Darwin
import Foundation
import SQLite3

struct ReminderCreationReceipt: Equatable {
    let operationID: UUID
    let reminderID: UUID
    let fingerprint: Data
    let createdAt: Date
}

@MainActor
protocol StrongReminderRepository: AnyObject {
    func load() throws -> [StrongReminderItem]
    func replace(_ items: [StrongReminderItem]) throws
    func receipt(for operationID: UUID) throws -> ReminderCreationReceipt?
    func recentReceipts() throws -> [ReminderCreationReceipt]
    func create(_ item: StrongReminderItem, receipt: ReminderCreationReceipt) throws -> (receipt: ReminderCreationReceipt, inserted: Bool)
}

enum StrongReminderStorageError: Error {
    case invalidData, unsupportedSchema, databaseFailure, concurrentChange, operationConflict, unavailable
}

// Existing suite-based tests can exercise the scheduling and editor behavior without a real user database.
@MainActor
final class DefaultsReminderRepository: StrongReminderRepository {
    private let defaults: UserDefaults
    private let key: String

    init(defaults: UserDefaults, key: String) {
        self.defaults = defaults
        self.key = key
    }

    func load() throws -> [StrongReminderItem] {
        guard let value = defaults.object(forKey: key) else { return [] }
        guard let data = value as? Data else { throw StrongReminderStorageError.invalidData }
        return try JSONDecoder().decode([StrongReminderItem].self, from: data)
    }

    func replace(_ items: [StrongReminderItem]) throws { defaults.set(try JSONEncoder().encode(items), forKey: key) }
    func receipt(for operationID: UUID) throws -> ReminderCreationReceipt? { nil }
    func recentReceipts() throws -> [ReminderCreationReceipt] { [] }
    func create(_ item: StrongReminderItem, receipt: ReminderCreationReceipt) throws -> (receipt: ReminderCreationReceipt, inserted: Bool) {
        throw StrongReminderStorageError.unavailable
    }
}

// Keep the lock file in place; unlinking a held lock would let another process lock a different inode.
final class ReminderDatabaseLease {
    private let descriptor: Int32

    init(directory: URL) throws {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true,
                                                attributes: [.posixPermissions: 0o700])
        let fd = open(directory.appendingPathComponent("workbench.lock").path, O_CREAT | O_RDWR | O_CLOEXEC, 0o600)
        guard fd >= 0 else { throw StrongReminderStorageError.unavailable }
        guard flock(fd, LOCK_EX | LOCK_NB) == 0 else {
            close(fd)
            throw StrongReminderStorageError.concurrentChange
        }
        descriptor = fd
    }

    deinit { close(descriptor) }
}

@MainActor
final class SQLiteReminderRepository: StrongReminderRepository {
    private let db: Connection
    private let url: URL
    private let lease: ReminderDatabaseLease?
    private let encoder = JSONEncoder()
    private let decoder = JSONDecoder()
    private var revision: Int64 = 0
    private var snapshot: [StrongReminderItem] = []

    init(url: URL, requireExisting: Bool = false, lease: ReminderDatabaseLease? = nil,
         legacyItems: () throws -> [StrongReminderItem] = { [] }) throws {
        self.url = url
        self.lease = lease
        let directory = url.deletingLastPathComponent()
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true,
                                                attributes: [.posixPermissions: 0o700])
        db = try Connection(url: url, flags: SQLITE_OPEN_READWRITE | (requireExisting ? 0 : SQLITE_OPEN_CREATE))
        try db.execute("PRAGMA journal_mode=WAL; PRAGMA synchronous=FULL; PRAGMA fullfsync=ON;")
        try db.transaction {
            let version = try db.integer("PRAGMA user_version")
            if version == 0, !requireExisting {
                let items = try legacyItems()
                try db.execute("""
                    CREATE TABLE reminder_items (id TEXT PRIMARY KEY NOT NULL, ordinal INTEGER NOT NULL, payload BLOB NOT NULL);
                    CREATE TABLE reminder_meta (id INTEGER PRIMARY KEY CHECK (id = 1), revision INTEGER NOT NULL);
                    INSERT INTO reminder_meta VALUES (1, 0);
                    CREATE TABLE reminder_receipts (operation TEXT PRIMARY KEY NOT NULL, reminder TEXT NOT NULL,
                        fingerprint BLOB NOT NULL, committed REAL NOT NULL);
                    CREATE INDEX reminder_receipt_date ON reminder_receipts(committed DESC);
                    """)
                for (index, item) in items.enumerated() { try insert(item, ordinal: index, replace: false) }
                try db.execute("PRAGMA user_version=1")
            } else if version != 1 {
                throw StrongReminderStorageError.unsupportedSchema
            }
        }
    }

    func load() throws -> [StrongReminderItem] {
        let (current, items) = try db.transaction {
            let current = try db.integer("SELECT revision FROM reminder_meta WHERE id = 1")
            let items: [StrongReminderItem] = try db.withStatement("SELECT payload, id FROM reminder_items ORDER BY ordinal") { query in
                var results: [StrongReminderItem] = []
                while try db.next(query) {
                    let item = try decoder.decode(StrongReminderItem.self, from: db.data(query, at: 0))
                    guard let id = sqlite3_column_text(query, 1), String(cString: id) == item.id.uuidString else {
                        throw StrongReminderStorageError.invalidData
                    }
                    results.append(item)
                }
                return results
            }
            return (current, items)
        }
        revision = current
        snapshot = items
        return items
    }

    func replace(_ items: [StrongReminderItem]) throws {
        let old = Dictionary(uniqueKeysWithValues: snapshot.enumerated().map { ($0.element.id, ($0.offset, $0.element)) })
        let newIDs = Set(items.map(\.id))
        guard newIDs.count == items.count else { throw StrongReminderStorageError.invalidData }
        try db.transaction {
            try advanceRevision()
            for id in old.keys where !newIDs.contains(id) {
                try db.withStatement("DELETE FROM reminder_items WHERE id = ?") { query in
                    try db.bind(id.uuidString, to: query, at: 1)
                    try db.finish(query)
                }
            }
            for (index, item) in items.enumerated() {
                if let previous = old[item.id], previous.0 == index, previous.1 == item { continue }
                try insert(item, ordinal: index, replace: true)
            }
        }
        revision += 1
        snapshot = items
    }

    func receipt(for operationID: UUID) throws -> ReminderCreationReceipt? {
        let reader = try Connection(url: url, flags: SQLITE_OPEN_READONLY)
        return try readReceipt(for: operationID, using: reader)
    }

    private func readReceipt(for operationID: UUID, using connection: Connection) throws -> ReminderCreationReceipt? {
        try connection.withStatement("SELECT operation, reminder, fingerprint, committed FROM reminder_receipts WHERE operation = ?") { query in
            try connection.bind(operationID.uuidString, to: query, at: 1)
            return try connection.next(query) ? decodeReceipt(query) : nil
        }
    }

    func recentReceipts() throws -> [ReminderCreationReceipt] {
        try db.withStatement("SELECT operation, reminder, fingerprint, committed FROM reminder_receipts ORDER BY committed DESC, rowid DESC LIMIT 8") { query in
            var results: [ReminderCreationReceipt] = []
            while try db.next(query) { results.append(try decodeReceipt(query)) }
            return results
        }
    }

    func create(_ item: StrongReminderItem, receipt proposed: ReminderCreationReceipt) throws -> (receipt: ReminderCreationReceipt, inserted: Bool) {
        let (receipt, created) = try db.transaction {
            if let existing = try readReceipt(for: proposed.operationID, using: db) {
                guard existing.fingerprint == proposed.fingerprint else { throw StrongReminderStorageError.operationConflict }
                return (existing, false)
            }
            try advanceRevision()
            try insert(item, ordinal: snapshot.count, replace: false)
            try db.withStatement("INSERT INTO reminder_receipts VALUES (?, ?, ?, ?)") { query in
                try db.bind(proposed.operationID.uuidString, to: query, at: 1)
                try db.bind(proposed.reminderID.uuidString, to: query, at: 2)
                try db.bind(proposed.fingerprint, to: query, at: 3)
                try db.check(sqlite3_bind_double(query, 4, proposed.createdAt.timeIntervalSince1970))
                try db.finish(query)
            }
            return (proposed, true)
        }
        if created {
            revision += 1
            snapshot.append(item)
        }
        return (receipt, created)
    }

    private func advanceRevision() throws {
        try db.withStatement("UPDATE reminder_meta SET revision = revision + 1 WHERE id = 1 AND revision = ?") { query in
            try db.check(sqlite3_bind_int64(query, 1, revision))
            try db.finish(query)
            guard sqlite3_changes(db.handle) == 1 else { throw StrongReminderStorageError.concurrentChange }
        }
    }

    private func insert(_ item: StrongReminderItem, ordinal: Int, replace: Bool) throws {
        let sql = "INSERT INTO reminder_items VALUES (?, ?, ?)" + (replace ?
            " ON CONFLICT(id) DO UPDATE SET ordinal = excluded.ordinal, payload = excluded.payload" : "")
        try db.withStatement(sql) { query in
            try db.bind(item.id.uuidString, to: query, at: 1)
            try db.check(sqlite3_bind_int64(query, 2, Int64(ordinal)))
            try db.bind(try encoder.encode(item), to: query, at: 3)
            try db.finish(query)
        }
    }

    private func decodeReceipt(_ query: OpaquePointer) throws -> ReminderCreationReceipt {
        guard let operation = sqlite3_column_text(query, 0), let item = sqlite3_column_text(query, 1),
              let operationID = UUID(uuidString: String(cString: operation)),
              let reminderID = UUID(uuidString: String(cString: item)) else { throw StrongReminderStorageError.invalidData }
        return ReminderCreationReceipt(operationID: operationID, reminderID: reminderID,
                                       fingerprint: try db.data(query, at: 2),
                                       createdAt: Date(timeIntervalSince1970: sqlite3_column_double(query, 3)))
    }

    private final class Connection {
        let handle: OpaquePointer
        private let transient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)

        init(url: URL, flags: Int32) throws {
            var pointer: OpaquePointer?
            let result = sqlite3_open_v2(url.path, &pointer, flags, nil)
            guard result == SQLITE_OK, let pointer else {
                if let pointer { sqlite3_close(pointer) }
                throw StrongReminderStorageError.databaseFailure
            }
            handle = pointer
            sqlite3_busy_timeout(handle, 120)
        }

        deinit { sqlite3_close(handle) }

        func check(_ code: Int32) throws {
            guard code == SQLITE_OK else { throw StrongReminderStorageError.databaseFailure }
        }

        func execute(_ sql: String) throws { try check(sqlite3_exec(handle, sql, nil, nil, nil)) }

        func transaction<T>(_ work: () throws -> T) throws -> T {
            try execute("BEGIN IMMEDIATE")
            do {
                let value = try work()
                try execute("COMMIT")
                return value
            } catch {
                if sqlite3_get_autocommit(handle) == 0 { try? execute("ROLLBACK") }
                throw error
            }
        }

        func withStatement<T>(_ sql: String, _ work: (OpaquePointer) throws -> T) throws -> T {
            var query: OpaquePointer?
            try check(sqlite3_prepare_v2(handle, sql, -1, &query, nil))
            guard let query else { throw StrongReminderStorageError.databaseFailure }
            defer { sqlite3_finalize(query) }
            return try work(query)
        }

        func integer(_ sql: String) throws -> Int64 {
            try withStatement(sql) { query in
                guard try next(query) else { throw StrongReminderStorageError.invalidData }
                return sqlite3_column_int64(query, 0)
            }
        }

        func next(_ query: OpaquePointer) throws -> Bool {
            switch sqlite3_step(query) {
            case SQLITE_ROW: return true
            case SQLITE_DONE: return false
            default: throw StrongReminderStorageError.databaseFailure
            }
        }

        func finish(_ query: OpaquePointer) throws {
            guard try !next(query) else { throw StrongReminderStorageError.databaseFailure }
        }

        func bind(_ value: String, to query: OpaquePointer, at index: Int32) throws {
            try check(sqlite3_bind_text(query, index, value, -1, transient))
        }

        func bind(_ value: Data, to query: OpaquePointer, at index: Int32) throws {
            try value.withUnsafeBytes { bytes in
                try check(sqlite3_bind_blob(query, index, bytes.baseAddress, Int32(bytes.count), transient))
            }
        }

        func data(_ query: OpaquePointer, at index: Int32) throws -> Data {
            let count = Int(sqlite3_column_bytes(query, index))
            guard count > 0, let bytes = sqlite3_column_blob(query, index) else { throw StrongReminderStorageError.invalidData }
            return Data(bytes: bytes, count: count)
        }
    }
}
