import Darwin
import Foundation
import SQLite3

private let SQLITE_TRANSIENT = unsafeBitCast(-1, to: sqlite3_destructor_type.self)

public enum SQLiteStoreError: LocalizedError {
    case openFailed(String)
    case executeFailed(String)
    case prepareFailed(String)

    public var errorDescription: String? {
        switch self {
        case .openFailed(let msg): return "Could not open local memory database: \(msg)"
        case .executeFailed(let msg): return "Database error: \(msg)"
        case .prepareFailed(let msg): return "Database query error: \(msg)"
        }
    }
}

/// Thread-safe local SQLite3 + FTS5 search index for Nearhand memory items.
public final class SQLiteStore: @unchecked Sendable {
    private var db: OpaquePointer?
    private let lock = NSRecursiveLock()
    public let path: String

    public init(url: URL) throws {
        try NearhandFileIO.ensureDirectory(url.deletingLastPathComponent())
        self.path = url.path
        try openAndMigrate()
        chmod(url.path, 0o600)
    }

    public init(inMemory: Bool = true) throws {
        self.path = inMemory ? ":memory:" : NearhandConfig.defaultDatabaseURL.path
        if !inMemory {
            try NearhandFileIO.ensureDirectory(NearhandConfig.defaultDatabaseURL.deletingLastPathComponent())
        }
        try openAndMigrate()
        if !inMemory {
            chmod(path, 0o600)
        }
    }

    deinit {
        lock.lock()
        if let db {
            sqlite3_close(db)
        }
        lock.unlock()
    }

    private func openAndMigrate() throws {
        var handle: OpaquePointer?
        let flags = SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE | SQLITE_OPEN_FULLMUTEX
        let status = sqlite3_open_v2(path, &handle, flags, nil)
        guard status == SQLITE_OK, let handle else {
            let message = handle.map { String(cString: sqlite3_errmsg($0)) } ?? "sqlite error \(status)"
            if let handle { sqlite3_close(handle) }
            throw SQLiteStoreError.openFailed(message)
        }
        self.db = handle

        if path != ":memory:" {
            try execute("PRAGMA journal_mode = WAL;")
        }
        try execute("PRAGMA synchronous = NORMAL;")
        try execute("""
            CREATE TABLE IF NOT EXISTS items (
                id TEXT PRIMARY KEY,
                kind TEXT NOT NULL,
                title TEXT NOT NULL,
                value TEXT NOT NULL,
                subtitle TEXT NOT NULL,
                file_path TEXT,
                source TEXT NOT NULL,
                source_label TEXT NOT NULL,
                tags_json TEXT NOT NULL,
                requires_touch_id INTEGER NOT NULL DEFAULT 0,
                fields_json TEXT NOT NULL,
                updated_at REAL NOT NULL,
                content_hash TEXT NOT NULL DEFAULT ''
            );
            """)
        try execute("CREATE INDEX IF NOT EXISTS idx_items_file_path ON items(file_path);")
        try execute("CREATE INDEX IF NOT EXISTS idx_items_source ON items(source);")
        try execute("CREATE INDEX IF NOT EXISTS idx_items_kind ON items(kind);")
        try execute("""
            CREATE VIRTUAL TABLE IF NOT EXISTS items_fts USING fts5(
                id UNINDEXED,
                title,
                value,
                subtitle,
                tags,
                body,
                tokenize='unicode61'
            );
            """)
    }

    private func execute(_ sql: String) throws {
        var errorMessage: UnsafeMutablePointer<CChar>?
        let status = sqlite3_exec(db, sql, nil, nil, &errorMessage)
        if status != SQLITE_OK {
            let message = errorMessage.map { String(cString: $0) } ?? currentErrorMessage()
            sqlite3_free(errorMessage)
            throw SQLiteStoreError.executeFailed(message)
        }
    }

    private func currentErrorMessage() -> String {
        guard let db else { return "database closed" }
        return String(cString: sqlite3_errmsg(db))
    }

    private func bindText(_ statement: OpaquePointer, index: Int32, value: String?) {
        guard let value else {
            sqlite3_bind_null(statement, index)
            return
        }
        value.withCString { cStr in
            sqlite3_bind_text(statement, index, cStr, -1, SQLITE_TRANSIENT)
        }
    }

    private func columnText(_ statement: OpaquePointer, index: Int32) -> String? {
        guard let raw = sqlite3_column_text(statement, index) else { return nil }
        return String(cString: raw)
    }

    // MARK: - Writes

    public func upsert(_ item: MemoryItem, searchableBody: String = "", contentHash: String = "") throws {
        try lock.withLock {
            try execute("BEGIN IMMEDIATE TRANSACTION;")
            do {
                let tagsData = try JSONEncoder().encode(item.tags)
                let tagsJSON = String(data: tagsData, encoding: .utf8) ?? "[]"
                let fieldsData = try JSONEncoder().encode(item.extractedFields)
                let fieldsJSON = String(data: fieldsData, encoding: .utf8) ?? "{}"

                let sql = """
                    INSERT INTO items (
                        id, kind, title, value, subtitle, file_path, source, source_label,
                        tags_json, requires_touch_id, fields_json, updated_at, content_hash
                    ) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
                    ON CONFLICT(id) DO UPDATE SET
                        kind = excluded.kind,
                        title = excluded.title,
                        value = excluded.value,
                        subtitle = excluded.subtitle,
                        file_path = excluded.file_path,
                        source = excluded.source,
                        source_label = excluded.source_label,
                        tags_json = excluded.tags_json,
                        requires_touch_id = excluded.requires_touch_id,
                        fields_json = excluded.fields_json,
                        updated_at = excluded.updated_at,
                        content_hash = excluded.content_hash;
                    """
                var stmt: OpaquePointer?
                guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK, let stmt else {
                    throw SQLiteStoreError.prepareFailed(currentErrorMessage())
                }
                defer { sqlite3_finalize(stmt) }

                bindText(stmt, index: 1, value: item.id)
                bindText(stmt, index: 2, value: item.kind.rawValue)
                bindText(stmt, index: 3, value: item.title)
                bindText(stmt, index: 4, value: item.value)
                bindText(stmt, index: 5, value: item.subtitle)
                bindText(stmt, index: 6, value: item.filePath)
                bindText(stmt, index: 7, value: item.source.rawValue)
                bindText(stmt, index: 8, value: item.sourceLabel)
                bindText(stmt, index: 9, value: tagsJSON)
                sqlite3_bind_int(stmt, 10, item.requiresTouchID ? 1 : 0)
                bindText(stmt, index: 11, value: fieldsJSON)
                sqlite3_bind_double(stmt, 12, item.updatedAt.timeIntervalSince1970)
                bindText(stmt, index: 13, value: contentHash)

                guard sqlite3_step(stmt) == SQLITE_DONE else {
                    throw SQLiteStoreError.executeFailed(currentErrorMessage())
                }

                try deleteFTSRow(id: item.id)

                let ftsSQL = "INSERT INTO items_fts (id, title, value, subtitle, tags, body) VALUES (?, ?, ?, ?, ?, ?);"
                var ftsStmt: OpaquePointer?
                guard sqlite3_prepare_v2(db, ftsSQL, -1, &ftsStmt, nil) == SQLITE_OK, let ftsStmt else {
                    throw SQLiteStoreError.prepareFailed(currentErrorMessage())
                }
                defer { sqlite3_finalize(ftsStmt) }

                // Never index plaintext secrets for Touch ID items.
                let safeValue = item.requiresTouchID ? "" : item.value
                let safeBody = item.requiresTouchID ? "" : String(searchableBody.prefix(20_000))
                let tagsText = item.tags.joined(separator: " ")

                bindText(ftsStmt, index: 1, value: item.id)
                bindText(ftsStmt, index: 2, value: item.title)
                bindText(ftsStmt, index: 3, value: safeValue)
                bindText(ftsStmt, index: 4, value: item.subtitle)
                bindText(ftsStmt, index: 5, value: tagsText)
                bindText(ftsStmt, index: 6, value: safeBody)

                guard sqlite3_step(ftsStmt) == SQLITE_DONE else {
                    throw SQLiteStoreError.executeFailed(currentErrorMessage())
                }

                try execute("COMMIT;")
            } catch {
                try? execute("ROLLBACK;")
                throw error
            }
        }
    }

    private func deleteFTSRow(id: String) throws {
        let sql = "DELETE FROM items_fts WHERE id = ?;"
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK, let stmt else {
            throw SQLiteStoreError.prepareFailed(currentErrorMessage())
        }
        defer { sqlite3_finalize(stmt) }
        bindText(stmt, index: 1, value: id)
        guard sqlite3_step(stmt) == SQLITE_DONE else {
            throw SQLiteStoreError.executeFailed(currentErrorMessage())
        }
    }

    public func delete(id: String) throws {
        try lock.withLock {
            try deleteFTSRow(id: id)
            let sql = "DELETE FROM items WHERE id = ?;"
            var stmt: OpaquePointer?
            guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK, let stmt else {
                throw SQLiteStoreError.prepareFailed(currentErrorMessage())
            }
            defer { sqlite3_finalize(stmt) }
            bindText(stmt, index: 1, value: id)
            guard sqlite3_step(stmt) == SQLITE_DONE else {
                throw SQLiteStoreError.executeFailed(currentErrorMessage())
            }
        }
    }

    public func deleteByFilePath(_ filePath: String) throws {
        try lock.withLock {
            let ids = try fetchIDs(sql: "SELECT id FROM items WHERE file_path = ?;", parameter: filePath)
            for id in ids {
                try delete(id: id)
            }
        }
    }

    public func deleteBySource(_ source: MemorySource) throws {
        try lock.withLock {
            let ids = try fetchIDs(sql: "SELECT id FROM items WHERE source = ?;", parameter: source.rawValue)
            for id in ids {
                try delete(id: id)
            }
        }
    }

    private func fetchIDs(sql: String, parameter: String) throws -> [String] {
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK, let stmt else {
            throw SQLiteStoreError.prepareFailed(currentErrorMessage())
        }
        defer { sqlite3_finalize(stmt) }
        bindText(stmt, index: 1, value: parameter)
        var ids: [String] = []
        while sqlite3_step(stmt) == SQLITE_ROW {
            if let id = columnText(stmt, index: 0) {
                ids.append(id)
            }
        }
        return ids
    }

    // MARK: - Reads

    public func contentHash(forFilePath filePath: String) -> String? {
        lock.withLock {
            let sql = "SELECT content_hash FROM items WHERE file_path = ? AND content_hash != '' LIMIT 1;"
            var stmt: OpaquePointer?
            guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK, let stmt else {
                return nil
            }
            defer { sqlite3_finalize(stmt) }
            bindText(stmt, index: 1, value: filePath)
            guard sqlite3_step(stmt) == SQLITE_ROW else { return nil }
            return columnText(stmt, index: 0)
        }
    }

    public func count() -> Int {
        lock.withLock {
            let sql = "SELECT COUNT(*) FROM items;"
            var stmt: OpaquePointer?
            guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK, let stmt else {
                return 0
            }
            defer { sqlite3_finalize(stmt) }
            guard sqlite3_step(stmt) == SQLITE_ROW else { return 0 }
            return Int(sqlite3_column_int(stmt, 0))
        }
    }

    public func list(kinds: [MemoryKind]? = nil, limit: Int = 50) throws -> [MemoryItem] {
        try lock.withLock {
            var sql = """
                SELECT id, kind, title, value, subtitle, file_path, source, source_label,
                       tags_json, requires_touch_id, fields_json, updated_at
                FROM items
                """
            if let kinds, !kinds.isEmpty {
                let placeholders = Array(repeating: "?", count: kinds.count).joined(separator: ", ")
                sql += " WHERE kind IN (\(placeholders))"
            }
            sql += " ORDER BY updated_at DESC LIMIT ?;"

            var stmt: OpaquePointer?
            guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK, let stmt else {
                throw SQLiteStoreError.prepareFailed(currentErrorMessage())
            }
            defer { sqlite3_finalize(stmt) }

            var idx: Int32 = 1
            if let kinds, !kinds.isEmpty {
                for kind in kinds {
                    bindText(stmt, index: idx, value: kind.rawValue)
                    idx += 1
                }
            }
            sqlite3_bind_int(stmt, idx, Int32(max(1, limit)))
            return readItems(from: stmt)
        }
    }

    /// Searches FTS5 safely by stripping FTS operators and prefix-matching clean alphanumeric tokens.
    public func search(query: String, kinds: [MemoryKind]? = nil, limit: Int = 10) throws -> [MemoryItem] {
        let ftsQuery = Self.sanitizeFTSQuery(query)
        if ftsQuery.isEmpty {
            return try list(kinds: kinds, limit: limit)
        }

        return try lock.withLock {
            var sql = """
                SELECT i.id, i.kind, i.title, i.value, i.subtitle, i.file_path, i.source,
                       i.source_label, i.tags_json, i.requires_touch_id, i.fields_json, i.updated_at
                FROM items_fts f
                JOIN items i ON i.id = f.id
                WHERE items_fts MATCH ?
                """
            if let kinds, !kinds.isEmpty {
                let placeholders = Array(repeating: "?", count: kinds.count).joined(separator: ", ")
                sql += " AND i.kind IN (\(placeholders))"
            }
            sql += " ORDER BY bm25(items_fts), i.updated_at DESC LIMIT ?;"

            var stmt: OpaquePointer?
            guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK, let stmt else {
                throw SQLiteStoreError.prepareFailed(currentErrorMessage())
            }
            defer { sqlite3_finalize(stmt) }

            var idx: Int32 = 1
            bindText(stmt, index: idx, value: ftsQuery)
            idx += 1
            if let kinds, !kinds.isEmpty {
                for kind in kinds {
                    bindText(stmt, index: idx, value: kind.rawValue)
                    idx += 1
                }
            }
            sqlite3_bind_int(stmt, idx, Int32(max(1, limit)))
            return readItems(from: stmt)
        }
    }

    public static func sanitizeFTSQuery(_ raw: String) -> String {
        let parts = raw
            .lowercased()
            .components(separatedBy: CharacterSet.alphanumerics.inverted)
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { $0.count >= 2 && !["and", "or", "not", "near"].contains($0) }
        var seen = Set<String>()
        var tokens: [String] = []
        for part in parts where seen.insert(part).inserted {
            tokens.append("\"\(part)\"*")
            if tokens.count >= 12 { break }
        }
        return tokens.joined(separator: " OR ")
    }

    private func readItems(from stmt: OpaquePointer) -> [MemoryItem] {
        var results: [MemoryItem] = []
        let decoder = JSONDecoder()
        while sqlite3_step(stmt) == SQLITE_ROW {
            guard let id = columnText(stmt, index: 0),
                  let kindRaw = columnText(stmt, index: 1),
                  let kind = MemoryKind(rawValue: kindRaw),
                  let title = columnText(stmt, index: 2),
                  let value = columnText(stmt, index: 3),
                  let subtitle = columnText(stmt, index: 4),
                  let sourceRaw = columnText(stmt, index: 6),
                  let source = MemorySource(rawValue: sourceRaw),
                  let sourceLabel = columnText(stmt, index: 7)
            else {
                continue
            }
            let filePath = columnText(stmt, index: 5)
            let tagsJSON = columnText(stmt, index: 8) ?? "[]"
            let requiresTouchID = sqlite3_column_int(stmt, 9) != 0
            let fieldsJSON = columnText(stmt, index: 10) ?? "{}"
            let timestamp = sqlite3_column_double(stmt, 11)

            let tags = (try? decoder.decode([String].self, from: Data(tagsJSON.utf8))) ?? []
            let fields = (try? decoder.decode([String: String].self, from: Data(fieldsJSON.utf8))) ?? [:]

            results.append(
                MemoryItem(
                    id: id,
                    kind: kind,
                    title: title,
                    value: value,
                    subtitle: subtitle,
                    filePath: filePath,
                    source: source,
                    sourceLabel: sourceLabel,
                    tags: tags,
                    requiresTouchID: requiresTouchID,
                    extractedFields: fields,
                    updatedAt: Date(timeIntervalSince1970: timestamp)
                )
            )
        }
        return results
    }
}
