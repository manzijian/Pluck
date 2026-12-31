import Foundation
import SQLite3

private let SQLITE_TRANSIENT = unsafeBitCast(-1, to: sqlite3_destructor_type.self)

public enum SQLiteStoreError: Error {
    case openFailed(String)
    case prepareFailed(String)
    case stepFailed(String)
}

public final class SQLiteStore: @unchecked Sendable {
    public let paths: StoragePaths
    private let queue = DispatchQueue(label: "com.zijian.pluck.sqlite", qos: .userInitiated)
    private var db: OpaquePointer?

    public init(paths: StoragePaths = StoragePaths()) throws {
        self.paths = paths
        try paths.ensureDirectories()
        try openAndMigrate()
    }

    deinit {
        if let db {
            sqlite3_close_v2(db)
        }
    }

    private func openAndMigrate() throws {
        var handle: OpaquePointer?
        let flags = SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE | SQLITE_OPEN_FULLMUTEX
        if sqlite3_open_v2(paths.databaseURL.path, &handle, flags, nil) != SQLITE_OK {
            let msg = handle.map { String(cString: sqlite3_errmsg($0)) } ?? "Unknown error"
            if let handle { sqlite3_close_v2(handle) }
            throw SQLiteStoreError.openFailed(msg)
        }
        self.db = handle

        try exec("""
            PRAGMA journal_mode = WAL;
            PRAGMA synchronous = NORMAL;
            PRAGMA busy_timeout = 3000;
            PRAGMA temp_store = MEMORY;
        """)

        try exec("""
            CREATE TABLE IF NOT EXISTS items (
                id INTEGER PRIMARY KEY AUTOINCREMENT,
                item_type TEXT NOT NULL,
                title TEXT NOT NULL,
                preview_text TEXT NOT NULL,
                inline_text TEXT,
                full_text_path TEXT,
                source_app_name TEXT NOT NULL,
                source_app_bundle_id TEXT NOT NULL,
                url_string TEXT,
                hex_color TEXT,
                image_width INTEGER NOT NULL DEFAULT 0,
                image_height INTEGER NOT NULL DEFAULT 0,
                byte_size INTEGER NOT NULL DEFAULT 0,
                thumbnail_path TEXT,
                original_path TEXT,
                content_hash TEXT NOT NULL UNIQUE,
                is_pinned INTEGER NOT NULL DEFAULT 0,
                created_at REAL NOT NULL,
                last_copied_at REAL NOT NULL,
                copy_count INTEGER NOT NULL DEFAULT 1
            );

            CREATE INDEX IF NOT EXISTS idx_items_last_copied ON items(last_copied_at DESC);
            CREATE INDEX IF NOT EXISTS idx_items_type_copied ON items(item_type, last_copied_at DESC);
            CREATE INDEX IF NOT EXISTS idx_items_pinned ON items(is_pinned, last_copied_at DESC);

            CREATE VIRTUAL TABLE IF NOT EXISTS items_fts USING fts5(
                title,
                preview_text,
                source_app_name,
                url_string,
                content='items',
                content_rowid='id'
            );

            CREATE TRIGGER IF NOT EXISTS items_ai AFTER INSERT ON items BEGIN
                INSERT INTO items_fts(rowid, title, preview_text, source_app_name, url_string)
                VALUES (new.id, new.title, new.preview_text, new.source_app_name, COALESCE(new.url_string, ''));
            END;

            CREATE TRIGGER IF NOT EXISTS items_ad AFTER DELETE ON items BEGIN
                INSERT INTO items_fts(items_fts, rowid, title, preview_text, source_app_name, url_string)
                VALUES ('delete', old.id, old.title, old.preview_text, old.source_app_name, COALESCE(old.url_string, ''));
            END;

            CREATE TRIGGER IF NOT EXISTS items_au AFTER UPDATE ON items BEGIN
                INSERT INTO items_fts(items_fts, rowid, title, preview_text, source_app_name, url_string)
                VALUES ('delete', old.id, old.title, old.preview_text, old.source_app_name, COALESCE(old.url_string, ''));
                INSERT INTO items_fts(rowid, title, preview_text, source_app_name, url_string)
                VALUES (new.id, new.title, new.preview_text, new.source_app_name, COALESCE(new.url_string, ''));
            END;

            CREATE TABLE IF NOT EXISTS stats_hourly (
                date TEXT NOT NULL,
                hour INTEGER NOT NULL,
                item_type TEXT NOT NULL,
                source_app TEXT NOT NULL,
                copy_count INTEGER NOT NULL DEFAULT 0,
                PRIMARY KEY(date, hour, item_type, source_app)
            );
            CREATE INDEX IF NOT EXISTS idx_stats_date ON stats_hourly(date);

            UPDATE items
            SET thumbnail_path = CASE WHEN thumbnail_path IS NOT NULL THEN REPLACE(thumbnail_path, '/ZijianPaste/', '/Pluck/') ELSE NULL END,
                original_path = CASE WHEN original_path IS NOT NULL THEN REPLACE(original_path, '/ZijianPaste/', '/Pluck/') ELSE NULL END,
                full_text_path = CASE WHEN full_text_path IS NOT NULL THEN REPLACE(full_text_path, '/ZijianPaste/', '/Pluck/') ELSE NULL END
            WHERE thumbnail_path LIKE '%/ZijianPaste/%'
               OR original_path LIKE '%/ZijianPaste/%'
               OR full_text_path LIKE '%/ZijianPaste/%';
        """)
    }

    private func exec(_ sql: String) throws {
        var errMsg: UnsafeMutablePointer<CChar>?
        let rc = sqlite3_exec(db, sql, nil, nil, &errMsg)
        if rc != SQLITE_OK {
            let msg = errMsg.map { String(cString: $0) } ?? "SQLite exec error"
            sqlite3_free(errMsg)
            throw SQLiteStoreError.stepFailed(msg)
        }
    }

    // MARK: - Insert / Deduplicate

    @discardableResult
    public func recordTextItem(
        text: String,
        type: ClipboardItemType,
        title: String,
        previewText: String,
        sourceAppName: String,
        sourceAppBundleID: String,
        urlString: String? = nil,
        hexColor: String? = nil,
        now: Date = Date()
    ) throws -> Int64 {
        let data = Data(text.utf8)
        let hash = ClipboardClassifier.sha256Hex(data)
        let byteSize = Int64(data.count)

        var inlineText: String? = text
        var fullTextPath: String? = nil
        if byteSize > 8192 {
            let fileURL = paths.blobsDirectory.appendingPathComponent("\(hash.prefix(16))-\(UUID().uuidString.prefix(8)).txt")
            try data.write(to: fileURL, options: .atomic)
            fullTextPath = fileURL.path
            inlineText = nil
        }

        return try queue.sync {
            let id = try upsertItem(
                type: type,
                title: title,
                previewText: previewText,
                inlineText: inlineText,
                fullTextPath: fullTextPath,
                sourceAppName: sourceAppName,
                sourceAppBundleID: sourceAppBundleID,
                urlString: urlString,
                hexColor: hexColor,
                imageWidth: 0,
                imageHeight: 0,
                byteSize: byteSize,
                thumbnailPath: nil,
                originalPath: nil,
                contentHash: hash,
                now: now
            )
            try recordHourlyStat(date: now, type: type, appName: sourceAppName)
            return id
        }
    }

    @discardableResult
    public func recordFileItem(
        filePaths: [String],
        sourceAppName: String,
        sourceAppBundleID: String,
        now: Date = Date()
    ) throws -> Int64 {
        let joined = filePaths.joined(separator: "\n")
        let hash = ClipboardClassifier.sha256Hex(Data(("FILE:" + joined).utf8))
        let firstName = filePaths.first.map { URL(fileURLWithPath: $0).lastPathComponent } ?? "文件"
        let title = filePaths.count > 1 ? "\(firstName) 等 \(filePaths.count) 项" : firstName

        return try queue.sync {
            let id = try upsertItem(
                type: .file,
                title: title,
                previewText: joined,
                inlineText: joined,
                fullTextPath: nil,
                sourceAppName: sourceAppName,
                sourceAppBundleID: sourceAppBundleID,
                urlString: nil,
                hexColor: nil,
                imageWidth: 0,
                imageHeight: 0,
                byteSize: Int64(joined.utf8.count),
                thumbnailPath: nil,
                originalPath: nil,
                contentHash: hash,
                now: now
            )
            try recordHourlyStat(date: now, type: .file, appName: sourceAppName)
            return id
        }
    }

    /// Checks whether an image with the given content hash is already stored and bumps its metadata if so.
    public func bumpDuplicateImageIfPresent(
        contentHash: String,
        sourceAppName: String,
        sourceAppBundleID: String,
        now: Date = Date()
    ) throws -> Int64? {
        try queue.sync {
            guard let existingID = try existingItemID(forHash: contentHash) else {
                return nil
            }
            try bumpExistingImage(
                id: existingID,
                sourceAppName: sourceAppName,
                sourceAppBundleID: sourceAppBundleID,
                now: now
            )
            return existingID
        }
    }

    @discardableResult
    public func recordImageItem(
        saved: SavedImageResult,
        sourceAppName: String,
        sourceAppBundleID: String,
        now: Date = Date()
    ) throws -> Int64 {
        let title = "\(saved.width)×\(saved.height)"
        let preview = "\(sourceAppName) · \(title)"
        return try queue.sync {
            // If hash already exists, remove the newly written duplicate image files
            if let existingID = try existingItemID(forHash: saved.contentHash) {
                try? FileManager.default.removeItem(atPath: saved.originalPath)
                if saved.thumbnailPath != saved.originalPath {
                    try? FileManager.default.removeItem(atPath: saved.thumbnailPath)
                }
                try bumpExistingImage(
                    id: existingID,
                    sourceAppName: sourceAppName,
                    sourceAppBundleID: sourceAppBundleID,
                    now: now
                )
                return existingID
            }

            let id = try insertNewItem(
                type: .image,
                title: title,
                previewText: preview,
                inlineText: nil,
                fullTextPath: nil,
                sourceAppName: sourceAppName,
                sourceAppBundleID: sourceAppBundleID,
                urlString: nil,
                hexColor: nil,
                imageWidth: saved.width,
                imageHeight: saved.height,
                byteSize: saved.byteSize,
                thumbnailPath: saved.thumbnailPath,
                originalPath: saved.originalPath,
                contentHash: saved.contentHash,
                now: now
            )
            try recordHourlyStat(date: now, type: .image, appName: sourceAppName)
            return id
        }
    }

    private func bumpExistingImage(id: Int64, sourceAppName: String, sourceAppBundleID: String, now: Date) throws {
        try bumpExisting(id: id, sourceAppName: sourceAppName, sourceAppBundleID: sourceAppBundleID, now: now)
        try recordHourlyStat(date: now, type: .image, appName: sourceAppName)
    }

    private func existingItemID(forHash hash: String) throws -> Int64? {
        let sql = "SELECT id FROM items WHERE content_hash = ? LIMIT 1;"
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else {
            throw SQLiteStoreError.prepareFailed(String(cString: sqlite3_errmsg(db)))
        }
        defer { sqlite3_finalize(stmt) }
        sqlite3_bind_text(stmt, 1, hash, -1, SQLITE_TRANSIENT)
        if sqlite3_step(stmt) == SQLITE_ROW {
            return sqlite3_column_int64(stmt, 0)
        }
        return nil
    }

    private func bumpExisting(id: Int64, sourceAppName: String, sourceAppBundleID: String, now: Date) throws {
        let sql = """
            UPDATE items
            SET last_copied_at = ?, copy_count = copy_count + 1, source_app_name = ?, source_app_bundle_id = ?
            WHERE id = ?;
        """
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else {
            throw SQLiteStoreError.prepareFailed(String(cString: sqlite3_errmsg(db)))
        }
        defer { sqlite3_finalize(stmt) }
        sqlite3_bind_double(stmt, 1, now.timeIntervalSince1970)
        sqlite3_bind_text(stmt, 2, sourceAppName, -1, SQLITE_TRANSIENT)
        sqlite3_bind_text(stmt, 3, sourceAppBundleID, -1, SQLITE_TRANSIENT)
        sqlite3_bind_int64(stmt, 4, id)
        if sqlite3_step(stmt) != SQLITE_DONE {
            throw SQLiteStoreError.stepFailed(String(cString: sqlite3_errmsg(db)))
        }
    }

    private func upsertItem(
        type: ClipboardItemType,
        title: String,
        previewText: String,
        inlineText: String?,
        fullTextPath: String?,
        sourceAppName: String,
        sourceAppBundleID: String,
        urlString: String?,
        hexColor: String?,
        imageWidth: Int,
        imageHeight: Int,
        byteSize: Int64,
        thumbnailPath: String?,
        originalPath: String?,
        contentHash: String,
        now: Date
    ) throws -> Int64 {
        if let existingID = try existingItemID(forHash: contentHash) {
            if let fullTextPath {
                try? FileManager.default.removeItem(atPath: fullTextPath)
            }
            try bumpExisting(id: existingID, sourceAppName: sourceAppName, sourceAppBundleID: sourceAppBundleID, now: now)
            return existingID
        }
        return try insertNewItem(
            type: type,
            title: title,
            previewText: previewText,
            inlineText: inlineText,
            fullTextPath: fullTextPath,
            sourceAppName: sourceAppName,
            sourceAppBundleID: sourceAppBundleID,
            urlString: urlString,
            hexColor: hexColor,
            imageWidth: imageWidth,
            imageHeight: imageHeight,
            byteSize: byteSize,
            thumbnailPath: thumbnailPath,
            originalPath: originalPath,
            contentHash: contentHash,
            now: now
        )
    }

    private func insertNewItem(
        type: ClipboardItemType,
        title: String,
        previewText: String,
        inlineText: String?,
        fullTextPath: String?,
        sourceAppName: String,
        sourceAppBundleID: String,
        urlString: String?,
        hexColor: String?,
        imageWidth: Int,
        imageHeight: Int,
        byteSize: Int64,
        thumbnailPath: String?,
        originalPath: String?,
        contentHash: String,
        now: Date
    ) throws -> Int64 {
        let sql = """
            INSERT INTO items (
                item_type, title, preview_text, inline_text, full_text_path,
                source_app_name, source_app_bundle_id, url_string, hex_color,
                image_width, image_height, byte_size, thumbnail_path, original_path,
                content_hash, is_pinned, created_at, last_copied_at, copy_count
            ) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, 0, ?, ?, 1);
        """
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else {
            throw SQLiteStoreError.prepareFailed(String(cString: sqlite3_errmsg(db)))
        }
        defer { sqlite3_finalize(stmt) }

        let ts = now.timeIntervalSince1970
        sqlite3_bind_text(stmt, 1, type.rawValue, -1, SQLITE_TRANSIENT)
        sqlite3_bind_text(stmt, 2, title, -1, SQLITE_TRANSIENT)
        sqlite3_bind_text(stmt, 3, previewText, -1, SQLITE_TRANSIENT)
        bindOptionalText(stmt, 4, inlineText)
        bindOptionalText(stmt, 5, fullTextPath)
        sqlite3_bind_text(stmt, 6, sourceAppName, -1, SQLITE_TRANSIENT)
        sqlite3_bind_text(stmt, 7, sourceAppBundleID, -1, SQLITE_TRANSIENT)
        bindOptionalText(stmt, 8, urlString)
        bindOptionalText(stmt, 9, hexColor)
        sqlite3_bind_int(stmt, 10, Int32(imageWidth))
        sqlite3_bind_int(stmt, 11, Int32(imageHeight))
        sqlite3_bind_int64(stmt, 12, byteSize)
        bindOptionalText(stmt, 13, thumbnailPath)
        bindOptionalText(stmt, 14, originalPath)
        sqlite3_bind_text(stmt, 15, contentHash, -1, SQLITE_TRANSIENT)
        sqlite3_bind_double(stmt, 16, ts)
        sqlite3_bind_double(stmt, 17, ts)

        if sqlite3_step(stmt) != SQLITE_DONE {
            throw SQLiteStoreError.stepFailed(String(cString: sqlite3_errmsg(db)))
        }
        return sqlite3_last_insert_rowid(db)
    }

    private func recordHourlyStat(date: Date, type: ClipboardItemType, appName: String) throws {
        let cal = Calendar.current
        let hour = cal.component(.hour, from: date)
        let df = DateFormatter()
        df.dateFormat = "yyyy-MM-dd"
        let dayStr = df.string(from: date)

        let sql = """
            INSERT INTO stats_hourly(date, hour, item_type, source_app, copy_count)
            VALUES (?, ?, ?, ?, 1)
            ON CONFLICT(date, hour, item_type, source_app)
            DO UPDATE SET copy_count = copy_count + 1;
        """
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else {
            throw SQLiteStoreError.prepareFailed(String(cString: sqlite3_errmsg(db)))
        }
        defer { sqlite3_finalize(stmt) }
        sqlite3_bind_text(stmt, 1, dayStr, -1, SQLITE_TRANSIENT)
        sqlite3_bind_int(stmt, 2, Int32(hour))
        sqlite3_bind_text(stmt, 3, type.rawValue, -1, SQLITE_TRANSIENT)
        sqlite3_bind_text(stmt, 4, appName, -1, SQLITE_TRANSIENT)
        if sqlite3_step(stmt) != SQLITE_DONE {
            throw SQLiteStoreError.stepFailed(String(cString: sqlite3_errmsg(db)))
        }
    }

    // MARK: - Queries

    public func fetchSummaries(
        filter: ClipboardFilter = .all,
        query: String = "",
        limit: Int = 120,
        offset: Int = 0
    ) throws -> [ClipboardItemSummary] {
        try queue.sync {
            let trimmedQuery = query.trimmingCharacters(in: .whitespacesAndNewlines)
            var clauses: [String] = []
            var bindings: [String] = []

            switch filter {
            case .all:
                break
            case .pinned:
                clauses.append("items.is_pinned = 1")
            case .image:
                clauses.append("items.item_type = 'image'")
            case .text:
                clauses.append("items.item_type IN ('text', 'color', 'file')")
            case .link:
                clauses.append("items.item_type = 'link'")
            case .code:
                clauses.append("items.item_type = 'code'")
            }

            let joinFTS: Bool
            if !trimmedQuery.isEmpty {
                joinFTS = true
                clauses.append("items.id IN (SELECT rowid FROM items_fts WHERE items_fts MATCH ?)")
                bindings.append(makeFTSQuery(trimmedQuery))
            } else {
                joinFTS = false
            }

            let whereSQL = clauses.isEmpty ? "" : ("WHERE " + clauses.joined(separator: " AND "))
            let sql = """
                SELECT
                    items.id, items.item_type, items.title, items.preview_text,
                    items.source_app_name, items.source_app_bundle_id, items.url_string,
                    items.hex_color, items.image_width, items.image_height, items.byte_size,
                    items.thumbnail_path, items.original_path, items.full_text_path,
                    items.is_pinned, items.created_at, items.last_copied_at, items.copy_count
                FROM items
                \(whereSQL)
                ORDER BY items.is_pinned DESC, items.last_copied_at DESC
                LIMIT ? OFFSET ?;
            """

            var stmt: OpaquePointer?
            if sqlite3_prepare_v2(db, sql, -1, &stmt, nil) != SQLITE_OK {
                if joinFTS {
                    // Fallback to LIKE if FTS syntax is unusual
                    return try fetchSummariesFallbackLike(filter: filter, query: trimmedQuery, limit: limit, offset: offset)
                }
                throw SQLiteStoreError.prepareFailed(String(cString: sqlite3_errmsg(db)))
            }
            defer { sqlite3_finalize(stmt) }

            var idx: Int32 = 1
            for b in bindings {
                sqlite3_bind_text(stmt, idx, b, -1, SQLITE_TRANSIENT)
                idx += 1
            }
            sqlite3_bind_int(stmt, idx, Int32(limit))
            sqlite3_bind_int(stmt, idx + 1, Int32(offset))

            var results: [ClipboardItemSummary] = []
            while sqlite3_step(stmt) == SQLITE_ROW {
                results.append(readSummaryRow(stmt))
            }
            return results
        }
    }

    private func fetchSummariesFallbackLike(
        filter: ClipboardFilter,
        query: String,
        limit: Int,
        offset: Int
    ) throws -> [ClipboardItemSummary] {
        var clauses: [String] = []
        switch filter {
        case .all: break
        case .pinned: clauses.append("is_pinned = 1")
        case .image: clauses.append("item_type = 'image'")
        case .text: clauses.append("item_type IN ('text', 'color', 'file')")
        case .link: clauses.append("item_type = 'link'")
        case .code: clauses.append("item_type = 'code'")
        }
        clauses.append("(title LIKE ? OR preview_text LIKE ? OR source_app_name LIKE ? OR COALESCE(url_string, '') LIKE ?)")
        let pattern = "%\(query)%"
        let sql = """
            SELECT
                id, item_type, title, preview_text,
                source_app_name, source_app_bundle_id, url_string,
                hex_color, image_width, image_height, byte_size,
                thumbnail_path, original_path, full_text_path,
                is_pinned, created_at, last_copied_at, copy_count
            FROM items
            WHERE \(clauses.joined(separator: " AND "))
            ORDER BY is_pinned DESC, last_copied_at DESC
            LIMIT ? OFFSET ?;
        """
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else {
            throw SQLiteStoreError.prepareFailed(String(cString: sqlite3_errmsg(db)))
        }
        defer { sqlite3_finalize(stmt) }
        for i in 1...4 {
            sqlite3_bind_text(stmt, Int32(i), pattern, -1, SQLITE_TRANSIENT)
        }
        sqlite3_bind_int(stmt, 5, Int32(limit))
        sqlite3_bind_int(stmt, 6, Int32(offset))

        var results: [ClipboardItemSummary] = []
        while sqlite3_step(stmt) == SQLITE_ROW {
            results.append(readSummaryRow(stmt))
        }
        return results
    }

    private func makeFTSQuery(_ raw: String) -> String {
        let tokens = raw
            .split(whereSeparator: { $0.isWhitespace })
            .map { token -> String in
                let escaped = String(token).replacingOccurrences(of: "\"", with: "\"\"")
                return "\"\(escaped)\"*"
            }
        return tokens.joined(separator: " ")
    }

    public func fetchFullText(id: Int64) throws -> String? {
        try queue.sync {
            let sql = "SELECT inline_text, full_text_path, preview_text FROM items WHERE id = ? LIMIT 1;"
            var stmt: OpaquePointer?
            guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else {
                throw SQLiteStoreError.prepareFailed(String(cString: sqlite3_errmsg(db)))
            }
            defer { sqlite3_finalize(stmt) }
            sqlite3_bind_int64(stmt, 1, id)
            guard sqlite3_step(stmt) == SQLITE_ROW else { return nil }

            if let inlinePtr = sqlite3_column_text(stmt, 0) {
                return String(cString: inlinePtr)
            }
            if let pathPtr = sqlite3_column_text(stmt, 1) {
                let path = String(cString: pathPtr)
                if let content = try? String(contentsOfFile: path, encoding: .utf8) {
                    return content
                }
            }
            if let previewPtr = sqlite3_column_text(stmt, 2) {
                return String(cString: previewPtr)
            }
            return nil
        }
    }

    public func totalItemCount() -> Int {
        queue.sync {
            let sql = "SELECT COUNT(*) FROM items;"
            var stmt: OpaquePointer?
            guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else { return 0 }
            defer { sqlite3_finalize(stmt) }
            if sqlite3_step(stmt) == SQLITE_ROW {
                return Int(sqlite3_column_int(stmt, 0))
            }
            return 0
        }
    }

    // MARK: - Mutations

    public func togglePin(id: Int64) throws {
        try queue.sync {
            let sql = "UPDATE items SET is_pinned = CASE WHEN is_pinned = 1 THEN 0 ELSE 1 END WHERE id = ?;"
            var stmt: OpaquePointer?
            guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else {
                throw SQLiteStoreError.prepareFailed(String(cString: sqlite3_errmsg(db)))
            }
            defer { sqlite3_finalize(stmt) }
            sqlite3_bind_int64(stmt, 1, id)
            if sqlite3_step(stmt) != SQLITE_DONE {
                throw SQLiteStoreError.stepFailed(String(cString: sqlite3_errmsg(db)))
            }
        }
    }

    public func deleteItem(id: Int64) throws {
        try queue.sync {
            let filePaths = try fetchAssociatedFiles(whereClause: "id = ?", bindInt64: id)
            let sql = "DELETE FROM items WHERE id = ?;"
            var stmt: OpaquePointer?
            guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else {
                throw SQLiteStoreError.prepareFailed(String(cString: sqlite3_errmsg(db)))
            }
            defer { sqlite3_finalize(stmt) }
            sqlite3_bind_int64(stmt, 1, id)
            if sqlite3_step(stmt) != SQLITE_DONE {
                throw SQLiteStoreError.stepFailed(String(cString: sqlite3_errmsg(db)))
            }
            removeFiles(filePaths)
        }
    }

    public func clearUnpinned() throws {
        try queue.sync {
            let filePaths = try fetchAssociatedFiles(whereClause: "is_pinned = 0", bindInt64: nil)
            try exec("DELETE FROM items WHERE is_pinned = 0;")
            removeFiles(filePaths)
            checkpointWAL()
        }
    }

    public func pruneExpired(retentionDays: RetentionDaysOption, maxCount: RetentionMaxCountOption, now: Date = Date()) throws {
        queue.sync {
            var didDelete = false
            if retentionDays != .forever {
                let cutoff = now.timeIntervalSince1970 - Double(retentionDays.rawValue) * 86400.0
                let sql = "SELECT full_text_path, thumbnail_path, original_path FROM items WHERE is_pinned = 0 AND last_copied_at < ?;"
                var stmt: OpaquePointer?
                if sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK {
                    sqlite3_bind_double(stmt, 1, cutoff)
                    var files: [String] = []
                    while sqlite3_step(stmt) == SQLITE_ROW {
                        for col: Int32 in 0...2 {
                            if let ptr = sqlite3_column_text(stmt, col) {
                                files.append(String(cString: ptr))
                            }
                        }
                    }
                    sqlite3_finalize(stmt)

                    var delStmt: OpaquePointer?
                    if sqlite3_prepare_v2(db, "DELETE FROM items WHERE is_pinned = 0 AND last_copied_at < ?;", -1, &delStmt, nil) == SQLITE_OK {
                        sqlite3_bind_double(delStmt, 1, cutoff)
                        sqlite3_step(delStmt)
                        sqlite3_finalize(delStmt)
                        if sqlite3_changes(db) > 0 { didDelete = true }
                    }
                    removeFiles(files)
                }
            }

            if maxCount != .unlimited {
                let limit = maxCount.rawValue
                let selectOverflow = """
                    SELECT id, full_text_path, thumbnail_path, original_path
                    FROM items
                    WHERE is_pinned = 0
                    ORDER BY last_copied_at DESC
                    LIMIT -1 OFFSET ?;
                """
                var stmt: OpaquePointer?
                if sqlite3_prepare_v2(db, selectOverflow, -1, &stmt, nil) == SQLITE_OK {
                    sqlite3_bind_int(stmt, 1, Int32(limit))
                    var ids: [Int64] = []
                    var files: [String] = []
                    while sqlite3_step(stmt) == SQLITE_ROW {
                        ids.append(sqlite3_column_int64(stmt, 0))
                        for col: Int32 in 1...3 {
                            if let ptr = sqlite3_column_text(stmt, col) {
                                files.append(String(cString: ptr))
                            }
                        }
                    }
                    sqlite3_finalize(stmt)

                    if !ids.isEmpty {
                        let idList = ids.map(String.init).joined(separator: ",")
                        try? exec("DELETE FROM items WHERE id IN (\(idList));")
                        removeFiles(files)
                        didDelete = true
                    }
                }
            }

            if didDelete {
                checkpointWAL()
            }
        }
    }

    private func checkpointWAL() {
        try? exec("PRAGMA wal_checkpoint(TRUNCATE);")
    }

    // MARK: - Analytics

    public func fetchAnalytics(days: Int = 7, now: Date = Date()) throws -> ClipboardAnalytics {
        queue.sync {
            let cal = Calendar.current
            let df = DateFormatter()
            df.dateFormat = "yyyy-MM-dd"
            let shortDf = DateFormatter()
            shortDf.dateFormat = "MM/dd"

            let todayDate = cal.startOfDay(for: now)
            let todayStr = df.string(from: todayDate)

            var dateStrings: [(full: String, short: String)] = []
            for offset in stride(from: -(days - 1), through: 0, by: 1) {
                if let d = cal.date(byAdding: .day, value: offset, to: todayDate) {
                    let full = df.string(from: d)
                    let short = (offset == 0) ? "今天" : shortDf.string(from: d)
                    dateStrings.append((full, short))
                }
            }
            let startDateStr = dateStrings.first?.full ?? todayStr

            // Daily totals by type
            var dailyByType: [String: [String: Int]] = [:]
            let dailySQL = """
                SELECT date, item_type, SUM(copy_count)
                FROM stats_hourly
                WHERE date >= ?
                GROUP BY date, item_type;
            """
            var dStmt: OpaquePointer?
            if sqlite3_prepare_v2(db, dailySQL, -1, &dStmt, nil) == SQLITE_OK {
                sqlite3_bind_text(dStmt, 1, startDateStr, -1, SQLITE_TRANSIENT)
                while sqlite3_step(dStmt) == SQLITE_ROW {
                    let d = String(cString: sqlite3_column_text(dStmt, 0))
                    let t = String(cString: sqlite3_column_text(dStmt, 1))
                    let c = Int(sqlite3_column_int(dStmt, 2))
                    dailyByType[d, default: [:]][t, default: 0] += c
                }
                sqlite3_finalize(dStmt)
            }

            let dailyStats: [DailyCopyStat] = dateStrings.map { pair in
                let map = dailyByType[pair.full] ?? [:]
                let textC = (map["text"] ?? 0) + (map["file"] ?? 0) + (map["color"] ?? 0)
                let codeC = map["code"] ?? 0
                let linkC = map["link"] ?? 0
                let imgC = map["image"] ?? 0
                return DailyCopyStat(
                    date: pair.full,
                    shortLabel: pair.short,
                    total: textC + codeC + linkC + imgC,
                    textCount: textC,
                    codeCount: codeC,
                    linkCount: linkC,
                    imageCount: imgC
                )
            }

            // Hourly breakdown (0..23)
            var hourCounts = Array(repeating: 0, count: 24)
            let hourSQL = """
                SELECT hour, SUM(copy_count)
                FROM stats_hourly
                WHERE date >= ?
                GROUP BY hour;
            """
            var hStmt: OpaquePointer?
            if sqlite3_prepare_v2(db, hourSQL, -1, &hStmt, nil) == SQLITE_OK {
                sqlite3_bind_text(hStmt, 1, startDateStr, -1, SQLITE_TRANSIENT)
                while sqlite3_step(hStmt) == SQLITE_ROW {
                    let hr = Int(sqlite3_column_int(hStmt, 0))
                    let c = Int(sqlite3_column_int(hStmt, 1))
                    if hr >= 0 && hr < 24 {
                        hourCounts[hr] = c
                    }
                }
                sqlite3_finalize(hStmt)
            }

            let hourlyStats = (0..<24).map { HourlyCopyStat(hour: $0, count: hourCounts[$0]) }
            let peakEntry = hourlyStats.max(by: { $0.count < $1.count }) ?? HourlyCopyStat(hour: 0, count: 0)

            // Top apps
            var topApps: [AppCopyStat] = []
            let appSQL = """
                SELECT source_app, SUM(copy_count) AS total_c
                FROM stats_hourly
                WHERE date >= ?
                GROUP BY source_app
                ORDER BY total_c DESC
                LIMIT 6;
            """
            var aStmt: OpaquePointer?
            if sqlite3_prepare_v2(db, appSQL, -1, &aStmt, nil) == SQLITE_OK {
                sqlite3_bind_text(aStmt, 1, startDateStr, -1, SQLITE_TRANSIENT)
                while sqlite3_step(aStmt) == SQLITE_ROW {
                    let app = String(cString: sqlite3_column_text(aStmt, 0))
                    let c = Int(sqlite3_column_int(aStmt, 1))
                    topApps.append(AppCopyStat(appName: app, count: c))
                }
                sqlite3_finalize(aStmt)
            }

            let todayCount = dailyStats.last?.total ?? 0
            let totalInRange = dailyStats.reduce(0) { $0 + $1.total }

            return ClipboardAnalytics(
                todayCount: todayCount,
                totalInRange: totalInRange,
                peakHour: peakEntry.hour,
                peakHourCount: peakEntry.count,
                dailyStats: dailyStats,
                hourlyStats: hourlyStats,
                topApps: topApps
            )
        }
    }

    // MARK: - Helpers

    private func fetchAssociatedFiles(whereClause: String, bindInt64: Int64?) throws -> [String] {
        let sql = "SELECT full_text_path, thumbnail_path, original_path FROM items WHERE \(whereClause);"
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else {
            throw SQLiteStoreError.prepareFailed(String(cString: sqlite3_errmsg(db)))
        }
        defer { sqlite3_finalize(stmt) }
        if let bindInt64 {
            sqlite3_bind_int64(stmt, 1, bindInt64)
        }
        var files: [String] = []
        while sqlite3_step(stmt) == SQLITE_ROW {
            for col: Int32 in 0...2 {
                if let ptr = sqlite3_column_text(stmt, col) {
                    files.append(String(cString: ptr))
                }
            }
        }
        return files
    }

    private func removeFiles(_ paths: [String]) {
        let fm = FileManager.default
        for p in Set(paths) where !p.isEmpty {
            try? fm.removeItem(atPath: p)
        }
    }

    private func bindOptionalText(_ stmt: OpaquePointer?, _ index: Int32, _ value: String?) {
        if let value {
            sqlite3_bind_text(stmt, index, value, -1, SQLITE_TRANSIENT)
        } else {
            sqlite3_bind_null(stmt, index)
        }
    }

    private func optionalText(_ stmt: OpaquePointer?, _ col: Int32) -> String? {
        guard let ptr = sqlite3_column_text(stmt, col) else { return nil }
        return String(cString: ptr)
    }

    private func readSummaryRow(_ stmt: OpaquePointer?) -> ClipboardItemSummary {
        let typeStr = String(cString: sqlite3_column_text(stmt, 1))
        let itemType = ClipboardItemType(rawValue: typeStr) ?? .text
        return ClipboardItemSummary(
            id: sqlite3_column_int64(stmt, 0),
            type: itemType,
            title: String(cString: sqlite3_column_text(stmt, 2)),
            previewText: String(cString: sqlite3_column_text(stmt, 3)),
            sourceAppName: String(cString: sqlite3_column_text(stmt, 4)),
            sourceAppBundleID: String(cString: sqlite3_column_text(stmt, 5)),
            urlString: optionalText(stmt, 6),
            hexColor: optionalText(stmt, 7),
            imageWidth: Int(sqlite3_column_int(stmt, 8)),
            imageHeight: Int(sqlite3_column_int(stmt, 9)),
            byteSize: sqlite3_column_int64(stmt, 10),
            thumbnailPath: optionalText(stmt, 11),
            originalPath: optionalText(stmt, 12),
            fullTextPath: optionalText(stmt, 13),
            isPinned: sqlite3_column_int(stmt, 14) == 1,
            createdAt: Date(timeIntervalSince1970: sqlite3_column_double(stmt, 15)),
            lastCopiedAt: Date(timeIntervalSince1970: sqlite3_column_double(stmt, 16)),
            copyCount: Int(sqlite3_column_int(stmt, 17))
        )
    }
}
