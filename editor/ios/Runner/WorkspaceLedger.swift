// Swift 5 · WorkspaceLedger.swift · iOS 17 · accessed only by NativeSessionStore
import Foundation
import SQLite3
import Darwin

/// One durable owner for metadata and receipt transitions. Media stays file-backed.
/// The database lives beside the 1.x files. Never replace the previous database
/// or downgrade an unrecognized schema during recovery.
final class WorkspaceLedger {
    private let db: OpaquePointer
    private let url: URL
    private static let maxRow = 4 * 1_048_576
    private static let maxRead = 48 * 1_048_576
    private static let transient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)
    struct Entry {
        let key: String
        let bytes: Data
    }
    enum Bucket: String, CaseIterable {
        case settings, presets, jobs, manifests, broken, plans, deliveries, attempts, prepared, history, control
    }
    private var level = 0

    // Foundation can shorten /private/var to /var. SQLite's NOFOLLOW
    // checks the parent components too. Resolve only the trusted directory,
    // never a database or sidecar that could itself be a symbolic link.
    static func databasePath(in root: URL) throws -> String {
        let values = try root.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey])
        guard root.isFileURL, values.isDirectory == true, values.isSymbolicLink != true,
              NativeFileSystem.samePath(root.resolvingSymlinksInPath(), root),
              let resolved = realpath(root.path, nil) else { throw NativeMediaError.storage }
        defer { free(resolved) }
        return String(cString: resolved) + "/workspace-v2.sqlite"
    }

    struct OpenFailure: Error {
        let full: Bool
    }

    init(root: URL) throws {
        let url = root.appendingPathComponent("workspace-v2.sqlite")
        try Self.checkPaths(url)
        var handle: OpaquePointer?
        let flags = SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE | SQLITE_OPEN_FULLMUTEX | SQLITE_OPEN_NOFOLLOW
        let path = try Self.databasePath(in: root)
        let status = sqlite3_open_v2(path, &handle, flags, nil)
        guard status == SQLITE_OK, let handle else {
            if let handle { sqlite3_close_v2(handle) }
            throw OpenFailure(full: status == SQLITE_FULL)
        }
        self.db = handle
        self.url = url
        sqlite3_busy_timeout(handle, 1500)
        sqlite3_limit(handle, SQLITE_LIMIT_LENGTH, Int32(Self.maxRow + 4096))
        try FileManager.default.setAttributes([.protectionKey: FileProtectionType.completeUntilFirstUserAuthentication,
                                               .posixPermissions: 0o600], ofItemAtPath: url.path)
        try run("PRAGMA trusted_schema=OFF")
        let version = try scalar("PRAGMA user_version")
        guard version == 0 || version == 2 else { throw NativeMediaError.storage }
        try run("PRAGMA synchronous=FULL")
        try run("PRAGMA fullfsync=ON")
        try run("PRAGMA foreign_keys=ON")
        try run("PRAGMA temp_store=MEMORY")
        try run("PRAGMA secure_delete=ON")
        try run("PRAGMA journal_mode=DELETE")
        if version == 0 {
            guard try scalar("SELECT count(*) FROM sqlite_master WHERE type='table'") == 0 else {
                throw NativeMediaError.storage
            }
            try transaction {
                for bucket in Bucket.allCases {
                    try run("""
                        CREATE TABLE \(bucket.rawValue)(
                            id TEXT PRIMARY KEY NOT NULL CHECK(length(id) BETWEEN 1 AND 128),
                            position INTEGER NOT NULL,
                            body BLOB NOT NULL CHECK(length(body) BETWEEN 1 AND \(Self.maxRow))
                        ) WITHOUT ROWID
                        """)
                }
                try run("PRAGMA user_version=2")
            }
        }
        guard try scalar("PRAGMA user_version") == 2,
              try scalar("SELECT count(*) FROM sqlite_master WHERE type='table'") == Bucket.allCases.count else {
            throw NativeMediaError.storage
        }
    }

    deinit { sqlite3_close_v2(db) }

    private static func checkPaths(_ url: URL) throws {
        for suffix in ["", "-journal", "-wal", "-shm"] {
            let file = URL(fileURLWithPath: url.path + suffix)
            guard NativeFileSystem.samePath(file.resolvingSymlinksInPath(), file),
                  (try? FileManager.default.destinationOfSymbolicLink(atPath: file.path)) == nil else {
                throw NativeMediaError.storage
            }
            if FileManager.default.fileExists(atPath: file.path) {
                try NativeSessionStore.requireRegularFile(file, maximumBytes: 256 * 1_048_576, minimumBytes: 0)
            }
        }
    }

    private func run(_ sql: String) throws {
        guard sqlite3_exec(db, sql, nil, nil, nil) == SQLITE_OK else { throw NativeMediaError.storage }
    }

    private func query<T>(_ sql: String, _ body: (OpaquePointer) throws -> T) throws -> T {
        var statement: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &statement, nil) == SQLITE_OK, let statement else {
            throw NativeMediaError.storage
        }
        defer { sqlite3_finalize(statement) }
        return try body(statement)
    }

    private func scalar(_ sql: String) throws -> Int {
        try query(sql) { statement in
            guard sqlite3_step(statement) == SQLITE_ROW else { throw NativeMediaError.storage }
            return Int(sqlite3_column_int64(statement, 0))
        }
    }

    func transaction<T>(_ body: () throws -> T) throws -> T {
        guard level == 0 else { throw NativeMediaError.busy }
        try Self.checkPaths(url)
        try run("BEGIN IMMEDIATE")
        level = 1
        defer { level = 0 }
        do {
            let value = try body()
            try run("COMMIT")
            return value
        } catch {
            try? run("ROLLBACK")
            throw error
        }
    }

    func check() throws {
        try Self.checkPaths(url)
        try query("PRAGMA quick_check(1)") { statement in
            guard sqlite3_step(statement) == SQLITE_ROW,
                  let value = sqlite3_column_text(statement, 0),
                  String(cString: value) == "ok" else { throw NativeMediaError.storage }
        }
    }

    private func bind(_ key: String, to statement: OpaquePointer) throws {
        guard !key.isEmpty, key.utf8.count <= 128, !key.utf8.contains(0),
              sqlite3_bind_text(statement, 1, key, -1, Self.transient) == SQLITE_OK else {
            throw NativeMediaError.storage
        }
    }

    func set(_ bucket: Bucket, _ key: String, _ bytes: Data, position: Int = 0) throws {
        guard level == 1, !bytes.isEmpty, bytes.count <= Self.maxRow else { throw NativeMediaError.storage }
        try query("""
            INSERT INTO \(bucket.rawValue) (id,position,body) VALUES (?,?,?)
            ON CONFLICT(id) DO UPDATE SET position=excluded.position,body=excluded.body
            WHERE position IS NOT excluded.position OR body IS NOT excluded.body
            """) { stmt in
            try bind(key, to: stmt)
            let result = bytes.withUnsafeBytes { buffer in
                sqlite3_bind_blob(stmt, 3, buffer.baseAddress, Int32(bytes.count), Self.transient)
            }
            guard sqlite3_bind_int64(stmt, 2, Int64(position)) == SQLITE_OK,
                  result == SQLITE_OK, sqlite3_step(stmt) == SQLITE_DONE else { throw NativeMediaError.storage }
        }
    }

    func remove(_ bucket: Bucket, _ key: String) throws {
        guard level == 1 else { throw NativeMediaError.storage }
        try query("DELETE FROM \(bucket.rawValue) WHERE id=?") { s in
            try bind(key, to: s)
            guard sqlite3_step(s) == SQLITE_DONE else { throw NativeMediaError.storage }
        }
    }

    // Counting quarantined rows must never deserialize untrusted records
    // or inherit the much smaller working-set limit for live editor data.
    func isolatedCount() throws -> Int {
        try scalar("SELECT count(*) FROM broken")
    }

    func entries(_ bucket: Bucket, key: String? = nil, limit: Int = 500) throws -> [Entry] {
        let whereClause = key == nil ? "" : "WHERE id=?"
        return try query("SELECT id,body FROM \(bucket.rawValue) \(whereClause) ORDER BY position,id") { s in
            if let key { try bind(key, to: s) }
            var result = [Entry](), total = 0
            while true {
                let step = sqlite3_step(s)
                if step == SQLITE_DONE { return result }
                guard step == SQLITE_ROW, result.count < limit, let id = sqlite3_column_text(s, 0),
                      let data = sqlite3_column_blob(s, 1) else { throw NativeMediaError.storage }
                let count = Int(sqlite3_column_bytes(s, 1))
                total += count
                guard count > 0, count <= Self.maxRow, total <= Self.maxRead else { throw NativeMediaError.storage }
                result.append(Entry(key: String(cString: id), bytes: Data(bytes: data, count: count)))
            }
        }
    }

    func read(_ bucket: Bucket, _ key: String) throws -> Data? {
        try entries(bucket, key: key, limit: 1).first?.bytes
    }

    /// Update one already ordered manifest or append at the tail. The caller
    /// normalizes restored data with a full snapshot before using this path.
    func writeManifest(_ entry: Entry, at position: Int, existingCount: Int) throws {
        guard level == 1, existingCount >= 0, (0...existingCount).contains(position),
              existingCount <= NativeSessionStore.maximumSessions, position < NativeSessionStore.maximumSessions,
              try scalar("SELECT count(*) FROM manifests") == existingCount else { throw NativeMediaError.storage }
        try query("SELECT position FROM manifests WHERE id=?") { stmt in
            try bind(entry.key, to: stmt)
            let status = sqlite3_step(stmt)
            if position == existingCount {
                guard status == SQLITE_DONE else { throw NativeMediaError.storage }
            } else {
                guard status == SQLITE_ROW, sqlite3_column_int64(stmt, 0) == Int64(position) else {
                    throw NativeMediaError.storage
                }
            }
        }
        try set(.manifests, entry.key, entry.bytes, position: position)
        // SQLite can measure BLOB lengths without returning every body to
        // Swift. A rejected total rolls back the row and all related receipts.
        guard try scalar("SELECT COALESCE(sum(length(body)),0) FROM manifests") <= Self.maxRead else {
            throw NativeMediaError.storage
        }
    }

    func replace(_ bucket: Bucket, _ items: [Entry]) throws {
        guard level == 1, items.count <= 500, Set(items.map(\.key)).count == items.count else {
            throw NativeMediaError.storage
        }
        // A committed table must be loadable on the next launch. Check the
        // aggregate before retiring any row, including on legacy migration.
        if bucket == .manifests {
            guard items.count <= NativeSessionStore.maximumSessions else { throw NativeMediaError.storage }
        }
        var remaining = Self.maxRead
        for item in items {
            guard !item.bytes.isEmpty, item.bytes.count <= min(remaining, Self.maxRow) else {
                throw NativeMediaError.storage
            }
            remaining -= item.bytes.count
        }
        let keys = Set(items.map(\.key))
        try query("SELECT id FROM \(bucket.rawValue)") { s in
            var retiring = [String]()
            while true {
                let state = sqlite3_step(s)
                if state == SQLITE_DONE { break }
                guard state == SQLITE_ROW, let key = sqlite3_column_text(s, 0) else { throw NativeMediaError.storage }
                let name = String(cString: key)
                if !keys.contains(name) { retiring.append(name) }
            }
            for id in retiring { try remove(bucket, id) }
        }
        for (position,item) in items.enumerated() {
            try set(bucket, item.key, item.bytes, position: position)
        }
    }

    static func encode(_ value: Any) throws -> Data {
        try JSONSerialization.data(withJSONObject: value, options: [.sortedKeys, .fragmentsAllowed])
    }

    // Match ActivityLog.restore before JSONSerialization can shorten a double
    // or bridge a Boolean to 1. A damaged preference must not prune history.
    private static func retention(_ raw: Any?, allowed: [Int], fallback: Int) -> Int {
        guard let number = raw as? NSNumber, CFGetTypeID(number) != CFBooleanGetTypeID(),
              ["i","s","l","q","I","S","L","Q"].contains(String(cString: number.objCType)),
              let count = number as? Int, allowed.contains(count) else { return fallback }
        return count
    }

    private static func retainedVersions(_ raw: Any?) -> Int {
        retention(raw, allowed: [1, 3, 5, 10], fallback: 10)
    }

    // Cleanup and version selection can write the settings without a Flutter save.
    func writeSettings(_ values: [String: Any]) throws {
        var settings = values
        if let raw = settings["versionLimit"] {
            settings["versionLimit"] = Self.retainedVersions(raw)
        }
        if let raw = settings["historyLimit"] {
            settings["historyLimit"] = Self.retention(raw, allowed: [0, 10, 30, 50], fallback: 30)
        }
        try set(.settings, "editor", Self.encode(settings))
    }

    func versionLimit() throws -> Int {
        guard let data = try read(.settings, "editor") else { return 10 }
        guard let settings = try JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw NativeMediaError.storage
        }
        return Self.retainedVersions(settings["versionLimit"])
    }

    // The manifest switch and job detachment share one transaction. Flutter
    // can lose the channel reply after a successful native commit.
    func detachFinishedRun(containing session: UUID) throws {
        let rows = try entries(.jobs)
        var linked = false, unfinished = false
        var finished: [String] = []
        for row in rows {
            // Keep isolated records intact for the editor's recovery view.
            guard let job = (try? JSONSerialization.jsonObject(with: row.bytes)) as? [String: Any],
                  let raw = job["sessionId"] as? String, let id = UUID(uuidString: raw) else { continue }
            if id == session { linked = true }
            switch job["status"] as? String {
            case "completed", "skipped": finished.append(row.key)
            default: unfinished = true
            }
        }
        guard linked else { return }
        guard !unfinished else { throw NativeMediaError.busy }
        guard let bytes = try read(.settings, "editor"),
              var settings = try JSONSerialization.jsonObject(with: bytes) as? [String: Any],
              NativeSessionStore.isVersionOne(settings["schemaVersion"]) else { throw NativeMediaError.storage }
        settings.removeValue(forKey: "activeRun")
        for key in finished { try remove(.jobs, key) }
        try writeSettings(settings)
    }

    func writeEditor(_ state: [String: Any]) throws {
        try NativeSessionStore.validateEditorState(state)
        guard NativeSessionStore.isVersionOne(state["schemaVersion"]),
              try Self.encode(state).count <= Self.maxRow else { throw NativeMediaError.invalidArgument }
        var settings = state
        for (name,bucket) in [("presets",Bucket.presets),("queue",Bucket.jobs),("activity",Bucket.history)] {
            let raw = settings.removeValue(forKey: name)
            let records: [Any]
            if let items = raw as? [Any] { records = items }
            else if let raw { records = [raw] }
            else { records = [] }
            let rows = try records.enumerated().map { index, record -> Entry in
                Entry(key: String(index), bytes: try Self.encode(record))
            }
            try replace(bucket, rows)
        }
        try writeSettings(settings)
    }

    func loadEditor() throws -> [String: Any] {
        guard let value = try read(.settings, "editor") else { return [:] }
        guard var state = try JSONSerialization.jsonObject(with: value) as? [String:Any],
              NativeSessionStore.isVersionOne(state["schemaVersion"]) else { throw NativeMediaError.storage }
        for (name,bucket) in [("presets",Bucket.presets),("queue",Bucket.jobs),("activity",Bucket.history)] {
            var records: [Any] = []
            for row in try entries(bucket) {
                do {
                    let item = try JSONSerialization.jsonObject(with: row.bytes, options: .fragmentsAllowed)
                    try NativeSessionStore.validateEditorState(item)
                    records.append(item)
                } catch {
                    try transaction { try set(.broken, "\(name)-\(row.key)", row.bytes) }
                    records.append(NSNull())
                }
            }
            state[name] = records
        }
        try NativeSessionStore.validateEditorState(state)
        return state
    }
}
