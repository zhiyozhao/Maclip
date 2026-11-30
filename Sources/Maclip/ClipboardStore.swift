import Foundation
import MaclipCore
import SQLite3
import MachO
import os

/// Result of the one-time legacy → record-model migration.
enum MigrationOutcome: Equatable {
    /// No legacy table — nothing to do.
    case notNeeded
    /// Legacy rows were moved, verified and the old table retired.
    case migrated(Int)
    /// Legacy table existed but was empty; retired safely.
    case droppedEmptyLegacy
    /// Rows exist in BOTH old and new tables (interrupted upgrade, merged
    /// databases, interleaved versions). Nothing was deleted — recovery is
    /// a manual step. See docs/DEVELOPMENT.md.
    case mixedState(legacy: Int, records: Int)
    /// Migration failed and was rolled back; the legacy table is intact.
    case failed(String)
}

@MainActor
final class ClipboardStore: ObservableObject {
    @Published var items: [ClipboardItem] = []

    /// Ring of the most-recently-stored content hashes, persisted-equivalent
    /// values (i.e. computed from full data, not the in-memory item whose
    /// `imageData` may be nil after lazy-load). Used by `insert` for dedup
    /// across the most recent N entries — not just `items.first`.
    private var recentHashes: [String] = []
    private let dedupWindow = 5

    private var db: OpaquePointer?
    private let directory: URL
    /// How the legacy migration went on this open (review M4 — failures are
    /// observable instead of silent).
    private(set) var lastMigration: MigrationOutcome = .notNeeded
    private var maxStorageBytes: Int64 {
        let mb = AppPreferences.defaults.integer(forKey: "maxStorageMB")
        return Int64(mb > 0 ? mb : 500) * 1024 * 1024
    }
    private let SQLITE_TRANSIENT = unsafeBitCast(-1, to: sqlite3_destructor_type.self)

    /// Representations up to this size are stored inline in SQLite; larger
    /// ones go to blob files and are read from disk on demand (lazy loading).
    private let inlineThreshold = 64 * 1024
    private let storageLogger = Logger(subsystem: "com.zhiyozhao.maclip", category: "storage-eviction")

    init(directory: URL? = nil) {
        let resolvedDirectory: URL
        if let directory {
            resolvedDirectory = directory
        } else {
            let appSupport = FileManager.default.urls(
                for: .applicationSupportDirectory, in: .userDomainMask
            ).first!
            resolvedDirectory = appSupport.appendingPathComponent("MacClip")
        }
        if Self.isTestProcess {
            if Self.isProtectedUserStore(resolvedDirectory) {
                fatalError("Maclip tests must never open the user's Application Support/MacClip store: \(resolvedDirectory.path)")
            }
            guard Self.isTemporaryTestStore(resolvedDirectory) else {
                fatalError("Maclip tests require an explicit store directory under the system temporary directory")
            }
        }
        self.directory = resolvedDirectory
        let dbURL = self.directory.appendingPathComponent("clipboard.db")

        // Probe the schema version BEFORE any write (review 复审#2a follow-up):
        // a database from a newer app must stay byte-identical — not even
        // CREATE TABLE or WAL setup may run against it.
        if let version = Self.probeUserVersion(at: dbURL), version > Self.schemaVersion {
            writesBlocked = true
            databaseTooNewMessage = String(
                format: L10n.s("schema.migration.fromNewerVersion"), "v\(version)"
            )
            var ro: OpaquePointer?
            if sqlite3_open_v2(dbURL.path, &ro, SQLITE_OPEN_READONLY, nil) == SQLITE_OK {
                db = ro
            }
            reload()
            return
        }

        try? FileManager.default.createDirectory(at: self.directory, withIntermediateDirectories: true)
        setupDatabase()
        reload()
    }

    /// Test-only guardrail: the production store is valid for the app, but is
    /// always a fatal configuration error when a test process resolves it.
    nonisolated static var isTestProcess: Bool {
        let processName = ProcessInfo.processInfo.processName.lowercased()
        return ProcessInfo.processInfo.environment["MACLIP_TEST_PROCESS"] == "1"
            || processName.contains("xctest") || processName.contains("packagetests")
            || CommandLine.arguments.contains { argument in
                argument.lowercased().contains("xctest") || argument.lowercased().contains("packagetests")
                    || argument == "--testing-library"
            }
            || Bundle.allBundles.contains { $0.bundleURL.pathExtension == "xctest" }
            || (0..<_dyld_image_count()).contains { index in
                guard let name = _dyld_get_image_name(index) else { return false }
                let path = String(cString: name)
                return path.contains("/Testing.framework/") || path.contains("/XCTest.framework/")
            }
    }

    nonisolated static func isProtectedUserStore(_ url: URL) -> Bool {
        let userStore = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)
            .first!.appendingPathComponent("MacClip").resolvingSymlinksInPath().standardizedFileURL.path.lowercased()
        let candidate = url.resolvingSymlinksInPath().standardizedFileURL.path.lowercased()
        return candidate == userStore || candidate.hasPrefix(userStore + "/")
    }

    nonisolated static func isTemporaryTestStore(_ url: URL) -> Bool {
        let candidate = url.resolvingSymlinksInPath().standardizedFileURL.path
        let roots = [FileManager.default.temporaryDirectory, URL(fileURLWithPath: "/tmp")]
        return roots.contains { root in
            let path = root.resolvingSymlinksInPath().standardizedFileURL.path
            return candidate.hasPrefix(path + "/")
        }
    }

    /// Read-only version probe: opens the file without creating or writing
    /// anything. nil when the file does not exist yet (fresh database).
    private static func probeUserVersion(at url: URL) -> Int? {
        guard FileManager.default.fileExists(atPath: url.path) else { return nil }
        var probe: OpaquePointer?
        guard sqlite3_open_v2(url.path, &probe, SQLITE_OPEN_READONLY, nil) == SQLITE_OK,
              let handle = probe else { return nil }
        defer { sqlite3_close(handle) }
        var stmt: OpaquePointer?
        defer { sqlite3_finalize(stmt) }
        guard sqlite3_prepare_v2(handle, "PRAGMA user_version;", -1, &stmt, nil) == SQLITE_OK,
              sqlite3_step(stmt) == SQLITE_ROW else { return nil }
        return Int(sqlite3_column_int64(stmt, 0))
    }

    // MARK: - DB Setup

    private func setupDatabase() {
        let path = directory.appendingPathComponent("clipboard.db").path

        guard sqlite3_open(path, &db) == SQLITE_OK else { return }

        sqlite3_exec(db, "PRAGMA journal_mode=WAL;", nil, nil, nil)

        let sql = """
            CREATE TABLE IF NOT EXISTS clipboard_history (
                id INTEGER PRIMARY KEY AUTOINCREMENT,
                timestamp REAL NOT NULL,
                type TEXT NOT NULL,
                text_content TEXT,
                image_blob BLOB,
                file_paths TEXT,
                app_source TEXT,
                content_hash TEXT NOT NULL,
                pinyin_full TEXT
            );
            CREATE INDEX IF NOT EXISTS idx_timestamp ON clipboard_history(timestamp);
            CREATE TABLE IF NOT EXISTS pasteboard_record (
                id INTEGER PRIMARY KEY AUTOINCREMENT,
                captured_at REAL NOT NULL,
                change_count INTEGER,
                source_bundle_id TEXT,
                source_marker TEXT,
                flags_json TEXT,
                record_hash TEXT NOT NULL,
                preview_text TEXT,
                preview_kind TEXT NOT NULL,
                search_text TEXT NOT NULL,
                search_pinyin TEXT NOT NULL,
                total_bytes INTEGER NOT NULL
            );
            CREATE INDEX IF NOT EXISTS idx_record_captured ON pasteboard_record(captured_at);
            CREATE TABLE IF NOT EXISTS pasteboard_item (
                id INTEGER PRIMARY KEY AUTOINCREMENT,
                record_id INTEGER NOT NULL,
                ordinal INTEGER NOT NULL
            );
            CREATE INDEX IF NOT EXISTS idx_item_record ON pasteboard_item(record_id);
            CREATE TABLE IF NOT EXISTS pasteboard_representation (
                id INTEGER PRIMARY KEY AUTOINCREMENT,
                item_id INTEGER NOT NULL,
                ordinal INTEGER NOT NULL,
                uti TEXT NOT NULL,
                byte_count INTEGER NOT NULL,
                sha256 TEXT NOT NULL,
                storage_kind TEXT NOT NULL,
                inline_data BLOB,
                file_path TEXT,
                is_lazy INTEGER NOT NULL DEFAULT 0,
                is_root_type INTEGER NOT NULL DEFAULT 0
            );
            CREATE INDEX IF NOT EXISTS idx_rep_item ON pasteboard_representation(item_id);
            """
        sqlite3_exec(db, sql, nil, nil, nil)
        migrateSchema()
        migrateLegacyTableIfNeeded()
    }

    // MARK: - Schema versioning

    /// Reference schema version (PRAGMA user_version). It is a hint only:
    /// startup always validates the real table shapes — a wrong or stale
    /// user_version must never block repair (review 复审#1b).
    static let schemaVersion = 2

    /// Target schema for repair validation, kept in sync with the CREATE
    /// statements above. `definition` is the repair form (defaults added)
    /// so ALTER works on already-populated tables.
    private static let repairSchema: [(table: String, column: String, definition: String)] = [
        ("pasteboard_record", "captured_at", "REAL NOT NULL DEFAULT 0"),
        ("pasteboard_record", "change_count", "INTEGER"),
        ("pasteboard_record", "source_bundle_id", "TEXT"),
        ("pasteboard_record", "source_marker", "TEXT"),
        ("pasteboard_record", "flags_json", "TEXT"),
        ("pasteboard_record", "record_hash", "TEXT NOT NULL DEFAULT ''"),
        ("pasteboard_record", "preview_text", "TEXT"),
        ("pasteboard_record", "preview_kind", "TEXT NOT NULL DEFAULT 'text'"),
        ("pasteboard_record", "search_text", "TEXT NOT NULL DEFAULT ''"),
        ("pasteboard_record", "search_pinyin", "TEXT NOT NULL DEFAULT ''"),
        ("pasteboard_record", "total_bytes", "INTEGER NOT NULL DEFAULT 0"),
        ("pasteboard_item", "record_id", "INTEGER NOT NULL DEFAULT 0"),
        ("pasteboard_item", "ordinal", "INTEGER NOT NULL DEFAULT 0"),
        ("pasteboard_representation", "item_id", "INTEGER NOT NULL DEFAULT 0"),
        ("pasteboard_representation", "ordinal", "INTEGER NOT NULL DEFAULT 0"),
        ("pasteboard_representation", "uti", "TEXT NOT NULL DEFAULT ''"),
        ("pasteboard_representation", "byte_count", "INTEGER NOT NULL DEFAULT 0"),
        ("pasteboard_representation", "sha256", "TEXT NOT NULL DEFAULT ''"),
        ("pasteboard_representation", "storage_kind", "TEXT NOT NULL DEFAULT 'none'"),
        ("pasteboard_representation", "inline_data", "BLOB"),
        ("pasteboard_representation", "file_path", "TEXT"),
        ("pasteboard_representation", "is_lazy", "INTEGER NOT NULL DEFAULT 0"),
        ("pasteboard_representation", "is_root_type", "INTEGER NOT NULL DEFAULT 0"),
    ]

    /// User-facing one-sentence failure message (with the backup location)
    /// when the schema migration could not complete. Recording is broken in
    /// that state — it must never be silent (review 复审#1b).
    private(set) var schemaMigrationFailureMessage: String?

    /// Set when the database was written by a NEWER app version
    /// (user_version above this build's schemaVersion). Recording stops so
    /// the newer data is never downgraded or corrupted (review 复审#2a).
    private(set) var databaseTooNewMessage: String?
    private var writesBlocked = false

    /// Validates the real table shape column-by-column and adds whatever is
    /// missing. Every ALTER runs in its own transaction: a failure rolls
    /// back, keeps `user_version` untouched and reports the failure — the
    /// next startup re-validates and repairs (steps are idempotent).
    private func migrateSchema() {
        // A database from a NEWER app: do not migrate, do not write, do not
        // downgrade user_version — read-only, and say so (review 复审#2a).
        let existingVersion = userVersion()
        if existingVersion > Self.schemaVersion {
            writesBlocked = true
            databaseTooNewMessage = String(
                format: L10n.s("schema.migration.fromNewerVersion"), "v\(existingVersion)"
            )
            return
        }

        func hasColumn(_ table: String, _ column: String) -> Bool {
            var stmt: OpaquePointer?
            defer { sqlite3_finalize(stmt) }
            guard sqlite3_prepare_v2(db, "PRAGMA table_info(\(table));", -1, &stmt, nil) == SQLITE_OK else {
                return false
            }
            while sqlite3_step(stmt) == SQLITE_ROW {
                if colTextOpt(stmt, 1) == column { return true }
            }
            return false
        }

        let missing = Self.repairSchema.filter { !hasColumn($0.table, $0.column) }
        guard !missing.isEmpty else {
            // Shape is complete — keep the reference version current.
            setUserVersion(Self.schemaVersion)
            return
        }

        // Back up before touching the schema; no backup → still attempt the
        // repair (the ALTERs are transactional) but say so on failure.
        let backupPath = backupDatabase(step: "schema")?.path

        for column in missing {
            let alter = "ALTER TABLE \(column.table) ADD COLUMN \(column.column) \(column.definition);"
            let ok = sqlite3_exec(db, "BEGIN IMMEDIATE;", nil, nil, nil) == SQLITE_OK
                && sqlite3_exec(db, alter, nil, nil, nil) == SQLITE_OK
                && sqlite3_exec(db, "COMMIT;", nil, nil, nil) == SQLITE_OK
            guard ok else {
                sqlite3_exec(db, "ROLLBACK;", nil, nil, nil)
                schemaMigrationFailureMessage = String(
                    format: L10n.s("schema.migration.failed"),
                    "\(column.table).\(column.column)",
                    backupPath ?? L10n.s("schema.migration.noBackup")
                )
                return
            }
        }
        setUserVersion(Self.schemaVersion)
    }

    private func setUserVersion(_ v: Int) {
        sqlite3_exec(db, "PRAGMA user_version = \(v);", nil, nil, nil)
    }

    private func userVersion() -> Int {
        var stmt: OpaquePointer?
        defer { sqlite3_finalize(stmt) }
        guard sqlite3_prepare_v2(db, "PRAGMA user_version;", -1, &stmt, nil) == SQLITE_OK,
              sqlite3_step(stmt) == SQLITE_ROW else { return 0 }
        return Int(sqlite3_column_int64(stmt, 0))
    }

    /// Copies `clipboard.db` to a backup before any data or schema migration
    /// runs. The name carries a timestamp AND the step, so two steps in one
    /// startup never collide (review 复审#2b). Returns nil when the copy
    /// fails; backups are pruned to the newest five afterwards.
    private func backupDatabase(step: String) -> URL? {
        sqlite3_exec(db, "PRAGMA wal_checkpoint(TRUNCATE);", nil, nil, nil)
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyyMMdd-HHmmss"
        let dbURL = directory.appendingPathComponent("clipboard.db")
        let backupURL = directory.appendingPathComponent(
            "clipboard.db.backup-\(formatter.string(from: Date()))-\(step)"
        )
        do {
            try FileManager.default.copyItem(at: dbURL, to: backupURL)
            pruneBackups()
            return backupURL
        } catch {
            return nil
        }
    }

    /// Keeps only the newest five backups so they never pile up.
    private func pruneBackups(keeping: Int = 5) {
        let fm = FileManager.default
        guard let names = try? fm.contentsOfDirectory(atPath: directory.path) else { return }
        // Names sort chronologically (timestamp prefix).
        for name in names.filter({ $0.hasPrefix("clipboard.db.backup-") }).sorted().dropLast(keeping) {
            try? fm.removeItem(at: directory.appendingPathComponent(name))
        }
    }

    // MARK: - Insert

    /// Lazily fetch the persisted image bytes for a row (largest image
    /// representation, original format). Called by the preview pane and the
    /// paste path on demand.
    func loadImageBlob(id: Int64) -> Data? {
        loadImageData(id: id)
    }


    func clear() {
        sqlite3_exec(db, "DELETE FROM pasteboard_representation;", nil, nil, nil)
        sqlite3_exec(db, "DELETE FROM pasteboard_item;", nil, nil, nil)
        sqlite3_exec(db, "DELETE FROM pasteboard_record;", nil, nil, nil)
        try? FileManager.default.removeItem(at: blobsDir)
        // Backups hold the same history — clearing must delete them too
        // (privacy, 产品 2026-11-17).
        if let names = try? FileManager.default.contentsOfDirectory(atPath: directory.path) {
            for name in names where name.hasPrefix("clipboard.db.backup-") {
                try? FileManager.default.removeItem(at: directory.appendingPathComponent(name))
            }
        }
        // Reclaim disk space — DELETE alone leaves the file size unchanged.
        // VACUUM is a one-shot user action so the cost is acceptable.
        sqlite3_exec(db, "VACUUM;", nil, nil, nil)
        // `reload()` rebuilds all caches; no need to clear them here.
        reload()
    }


    func reload() {
        let loaded = loadAll()
        items = loaded.items
        recentHashes = Array(loaded.hashes.prefix(dedupWindow))
    }

    // MARK: - Internal

    /// Loaded from the record tables: the search/display projection (no blob
    /// bytes — file URLs come from tiny inline payloads), and
    /// the record content hashes in load order (captured_at DESC).
    private func loadAll() -> (items: [ClipboardItem], hashes: [String]) {
        var stmt: OpaquePointer?
        defer { sqlite3_finalize(stmt) }
        let sql = """
            SELECT id, captured_at, source_bundle_id, preview_text, preview_kind,
                   record_hash
            FROM pasteboard_record ORDER BY captured_at DESC;
            """
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else { return ([], []) }

        var rows: [(id: Int64, ts: Date, app: String?, text: String?, kind: String, hash: String)] = []
        while sqlite3_step(stmt) == SQLITE_ROW {
            rows.append((
                id: sqlite3_column_int64(stmt, 0),
                ts: Date(timeIntervalSince1970: sqlite3_column_double(stmt, 1)),
                app: colTextOpt(stmt, 2),
                text: colTextOpt(stmt, 3),
                kind: colTextOpt(stmt, 4) ?? "text",
                hash: colTextOpt(stmt, 5) ?? ""
            ))
        }

        // Representation metadata and URL/plain-text values only;
        // image/PDF payloads remain lazy. Classification shares capture's
        // item boundaries and priority rules rather than a second UTI loop.
        var filePaths: [Int64: [String]] = [:]
        var imageBytes: [Int64: Int] = [:]
        var typeItems: [Int64: [Int64: PasteboardProjection.TypeItem]] = [:]
        var repStmt: OpaquePointer?
        defer { sqlite3_finalize(repStmt) }
        let repSQL = """
            SELECT i.record_id, r.uti, r.byte_count,
                   CASE WHEN r.uti IN ('public.file-url', 'public.utf8-plain-text', 'public.plain-text', 'public.unicode-plain-text', 'public.text') THEN r.inline_data END,
                   i.id, r.storage_kind, r.file_path
            FROM pasteboard_representation r
            JOIN pasteboard_item i ON r.item_id = i.id
            ORDER BY i.record_id, i.ordinal, r.ordinal;
            """
        if sqlite3_prepare_v2(db, repSQL, -1, &repStmt, nil) == SQLITE_OK {
            while sqlite3_step(repStmt) == SQLITE_ROW {
                let rid = sqlite3_column_int64(repStmt, 0)
                let uti = colTextOpt(repStmt, 1) ?? ""
                let byteCount = Int(sqlite3_column_int64(repStmt, 2))
                let itemID = sqlite3_column_int64(repStmt, 4)
                var descriptor = typeItems[rid]?[itemID] ?? PasteboardProjection.TypeItem(utis: [], filePaths: [], plainText: nil)
                descriptor.utis.append(uti)
                var value: String?
                if let blob = sqlite3_column_blob(repStmt, 3) {
                    value = String(data: Data(bytes: blob, count: Int(sqlite3_column_bytes(repStmt, 3))), encoding: .utf8)
                } else if (uti == "public.file-url" || PasteboardProjection.isPlainUTI(uti)),
                          let path = colTextOpt(repStmt, 6) {
                    value = (try? Data(contentsOf: URL(fileURLWithPath: path))).flatMap { String(data: $0, encoding: .utf8) }
                }
                if PasteboardProjection.isPlainUTI(uti), descriptor.plainText == nil { descriptor.plainText = value }
                if uti == "public.file-url" {
                    if let value, let url = URL(string: value), url.isFileURL {
                        filePaths[rid, default: []].append(url.path)
                        descriptor.filePaths.append(url.path)
                    }
                } else if PasteboardProjection.isImageUTI(uti) {
                    imageBytes[rid] = max(imageBytes[rid] ?? 0, byteCount)
                }
                typeItems[rid, default: [:]][itemID] = descriptor
            }
        }

        var result: [ClipboardItem] = []
        var hashes: [String] = []
        for row in rows {
            result.append(ClipboardItem(
                id: row.id, timestamp: row.ts,
                type: ClipboardItemType(rawValue: row.kind) ?? .text,
                textContent: row.text,
                imageData: nil,
                filePaths: filePaths[row.id] ?? [],
                appSource: row.app,
                imageBlobSize: imageBytes[row.id],
                contentFlags: PasteboardProjection.contentFlags(of: (typeItems[row.id] ?? [:]).values.map { descriptor in
                    var descriptor = descriptor
                    // Fall back to the saved plain-text projection when the
                    // single item's representation cannot be read.
                    if descriptor.plainText == nil, (typeItems[row.id]?.count ?? 0) == 1 { descriptor.plainText = row.text }
                    return descriptor
                })
            ))
            hashes.append(row.hash)
        }
        return (result, hashes)
    }

    /// One-time migration of the legacy `clipboard_history` table onto the
    /// record model. The database file is backed up first; the migration runs
    /// in a single transaction and drops the old table only after the
    /// migrated record count is verified. Idempotent and all-or-nothing:
    /// every failure path rolls back and keeps the legacy data.
    private func migrateLegacyTableIfNeeded() {
        guard !writesBlocked else {
            lastMigration = .failed("database-too-new")
            return
        }
        func scalar(_ sql: String) -> Int? {
            var stmt: OpaquePointer?
            defer { sqlite3_finalize(stmt) }
            guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK,
                  sqlite3_step(stmt) == SQLITE_ROW else { return nil }
            return Int(sqlite3_column_int64(stmt, 0))
        }

        let legacyTableExists = (scalar(
            "SELECT COUNT(*) FROM sqlite_master WHERE type='table' AND name='clipboard_history';"
        ) ?? 0) > 0
        guard legacyTableExists else {
            lastMigration = .notNeeded
            return
        }

        let legacyCount = scalar("SELECT COUNT(*) FROM clipboard_history;") ?? 0
        let recordCount = scalar("SELECT COUNT(*) FROM pasteboard_record;") ?? 0

        if legacyCount == 0 {
            // Empty legacy table — safe to retire.
            guard sqlite3_exec(db, "DROP TABLE IF EXISTS clipboard_history;", nil, nil, nil) == SQLITE_OK else {
                lastMigration = .failed("drop-empty")
                return
            }
            lastMigration = .droppedEmptyLegacy
            return
        }
        guard recordCount == 0 else {
            // Mixed state: rows in BOTH old and new tables (interrupted
            // upgrade, merged databases, interleaved versions). Dropping the
            // old table here is silent data loss — keep everything and fail
            // loudly so the rows can be recovered by hand.
            lastMigration = .mixedState(legacy: legacyCount, records: recordCount)
            fputs("maclip: migration refused — \(legacyCount) legacy row(s) and \(recordCount) record(s) coexist; legacy table kept for recovery\n", stderr)
            return
        }

        // Back up the whole database before touching any data.
        // No backup → no migration.
        guard sqlite3_exec(db, "PRAGMA wal_checkpoint(TRUNCATE);", nil, nil, nil) == SQLITE_OK else {
            lastMigration = .failed("wal_checkpoint")
            return
        }
        guard backupDatabase(step: "legacy") != nil else {
            lastMigration = .failed("backup")
            return
        }

        guard sqlite3_exec(db, "BEGIN IMMEDIATE;", nil, nil, nil) == SQLITE_OK else {
            lastMigration = .failed("begin")
            return
        }
        var committed = false
        var writtenBlobs: [String] = []
        defer {
            if !committed {
                sqlite3_exec(db, "ROLLBACK;", nil, nil, nil)
                for path in writtenBlobs { try? FileManager.default.removeItem(atPath: path) }
            }
        }

        var migrated = 0
        var rowStmt: OpaquePointer?
        defer { sqlite3_finalize(rowStmt) }
        let rowSQL = """
            SELECT timestamp, type, text_content, image_blob, file_paths, app_source, content_hash
            FROM clipboard_history ORDER BY id;
            """
        guard sqlite3_prepare_v2(db, rowSQL, -1, &rowStmt, nil) == SQLITE_OK else {
            lastMigration = .failed("select")
            return
        }
        while sqlite3_step(rowStmt) == SQLITE_ROW {
            let ts = Date(timeIntervalSince1970: sqlite3_column_double(rowStmt, 0))
            let type = ClipboardItemType(rawValue: colTextOpt(rowStmt, 1) ?? "text") ?? .text
            let text = colTextOpt(rowStmt, 2)
            var image: Data?
            if let blob = sqlite3_column_blob(rowStmt, 3) {
                image = Data(bytes: blob, count: Int(sqlite3_column_bytes(rowStmt, 3)))
            }
            let paths = (colTextOpt(rowStmt, 4).flatMap {
                try? JSONDecoder().decode([String].self, from: Data($0.utf8))
            }) ?? []
            let app = colTextOpt(rowStmt, 5)
            let legacyHash = colTextOpt(rowStmt, 6)

            let record = LegacyMapping.record(
                timestamp: ts, type: type, textContent: text, imageData: image,
                filePaths: paths, appSource: app, legacyHash: legacyHash
            )
            guard insertRecordRows(record, writtenBlobs: &writtenBlobs) != nil else {
                lastMigration = .failed("row-\(migrated)")
                return
            }
            migrated += 1
        }
        guard migrated == legacyCount else {
            lastMigration = .failed("count: \(migrated)/\(legacyCount)")
            return
        }

        // Every row is in — only now may the old table go away.
        guard sqlite3_exec(db, "DROP TABLE clipboard_history;", nil, nil, nil) == SQLITE_OK else {
            lastMigration = .failed("drop")
            return
        }
        guard sqlite3_exec(db, "COMMIT;", nil, nil, nil) == SQLITE_OK else {
            lastMigration = .failed("commit")
            return
        }
        committed = true
        lastMigration = .migrated(migrated)
    }

    // MARK: - Record storage (record → items → representations)

    private var blobsDir: URL { directory.appendingPathComponent("blobs") }

    /// Inserts a full record (all items and representations) in one
    /// transaction. Dedup uses the record's full-content SHA-256 against the
    /// recent-hash ring. Large representations become blob files on disk.
    @discardableResult
    func insertRecord(_ record: PasteboardRecord) -> Bool {
        insertRecordReturningID(record) != nil
    }

    /// Inserts a record and returns its stable database id. The id lets a
    /// delayed-provider retry update the original history row instead of
    /// creating a second entry.
    @discardableResult
    func insertRecordReturningID(_ record: PasteboardRecord) -> Int64? {
        guard !writesBlocked else { return nil }
        guard !recentHashes.contains(record.recordHash) else { return nil }
        guard sqlite3_exec(db, "BEGIN IMMEDIATE;", nil, nil, nil) == SQLITE_OK else { return nil }
        var committed = false
        defer {
            if !committed { sqlite3_exec(db, "ROLLBACK;", nil, nil, nil) }
        }

        var writtenBlobs: [String] = []
        defer {
            if !committed {
                // Roll back the rows AND the blob files written so far —
                // a failed insert must leave no orphans (review M5).
                for path in writtenBlobs { try? FileManager.default.removeItem(atPath: path) }
            }
        }
        guard let recordID = insertRecordRows(record, writtenBlobs: &writtenBlobs) else { return nil }
        guard sqlite3_exec(db, "COMMIT;", nil, nil, nil) == SQLITE_OK else { return nil }
        committed = true

        // In-memory projection for the UI (blob bytes stay on disk).
        let inserted = ClipboardItem(record: record, id: recordID)
        let evicted = enforceRecordStorageLimit(protectedRecordID: recordID)
        if evicted {
            reload()
        } else {
            items.insert(inserted, at: 0)
            recentHashes.insert(record.recordHash, at: 0)
            if recentHashes.count > dedupWindow {
                recentHashes.removeLast(recentHashes.count - dedupWindow)
            }
        }
        return recordID
    }

    /// Replaces only the contents of an existing record. captured_at and the
    /// row id remain stable, so delayed data cannot reorder history or create
    /// a duplicate. Unresolved deferred representations remain metadata and
    /// are omitted by PasteboardWriter.
    @discardableResult
    func updateRecord(id recordID: Int64, with record: PasteboardRecord) -> Bool {
        guard !writesBlocked, let old = loadRecord(id: recordID) else { return false }
        guard sqlite3_exec(db, "BEGIN IMMEDIATE;", nil, nil, nil) == SQLITE_OK else { return false }
        var committed = false
        var oldBlobPaths: [String] = []
        defer { if !committed { sqlite3_exec(db, "ROLLBACK;", nil, nil, nil) } }

        var pathStmt: OpaquePointer?
        if sqlite3_prepare_v2(db, "SELECT file_path FROM pasteboard_representation r JOIN pasteboard_item i ON r.item_id=i.id WHERE i.record_id=? AND file_path IS NOT NULL;", -1, &pathStmt, nil) == SQLITE_OK {
            sqlite3_bind_int64(pathStmt, 1, recordID)
            while sqlite3_step(pathStmt) == SQLITE_ROW {
                if let path = colTextOpt(pathStmt, 0) { oldBlobPaths.append(path) }
            }
        }
        sqlite3_finalize(pathStmt)

        let deleteSQL = [
            "DELETE FROM pasteboard_representation WHERE item_id IN (SELECT id FROM pasteboard_item WHERE record_id=?);",
            "DELETE FROM pasteboard_item WHERE record_id=?;"
        ]
        for sql in deleteSQL {
            var stmt: OpaquePointer?
            guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else { return false }
            sqlite3_bind_int64(stmt, 1, recordID)
            guard sqlite3_step(stmt) == SQLITE_DONE else { sqlite3_finalize(stmt); return false }
            sqlite3_finalize(stmt)
        }

        var update: OpaquePointer?
        let sql = "UPDATE pasteboard_record SET change_count=?, source_bundle_id=?, source_marker=?, flags_json=?, record_hash=?, preview_text=?, preview_kind=?, search_text=?, search_pinyin=?, total_bytes=? WHERE id=?;"
        guard sqlite3_prepare_v2(db, sql, -1, &update, nil) == SQLITE_OK else { return false }
        if let cc = record.changeCount { sqlite3_bind_int64(update, 1, Int64(cc)) } else { sqlite3_bind_null(update, 1) }
        bindText(update, col: 2, value: record.sourceBundleID)
        bindText(update, col: 3, value: record.sourceMarker)
        bindText(update, col: 4, value: flagsJSON(record.flags))
        bindText(update, col: 5, value: record.recordHash)
        bindText(update, col: 6, value: record.previewText)
        bindText(update, col: 7, value: record.kind.rawValue)
        bindText(update, col: 8, value: record.searchText)
        bindText(update, col: 9, value: "")
        sqlite3_bind_int64(update, 10, Int64(record.totalBytes))
        sqlite3_bind_int64(update, 11, recordID)
        guard sqlite3_step(update) == SQLITE_DONE else { sqlite3_finalize(update); return false }
        sqlite3_finalize(update)

        var written: [String] = []
        for item in record.items {
            var itemStmt: OpaquePointer?
            guard sqlite3_prepare_v2(db, "INSERT INTO pasteboard_item (record_id, ordinal) VALUES (?,?);", -1, &itemStmt, nil) == SQLITE_OK else { return false }
            sqlite3_bind_int64(itemStmt, 1, recordID); sqlite3_bind_int64(itemStmt, 2, Int64(item.ordinal))
            guard sqlite3_step(itemStmt) == SQLITE_DONE else { sqlite3_finalize(itemStmt); return false }
            sqlite3_finalize(itemStmt)
            let itemID = sqlite3_last_insert_rowid(db)
            for rep in item.representations {
                guard persistRepresentation(rep, itemID: itemID, recordID: recordID, writtenBlobs: &written) else { return false }
            }
        }
        guard sqlite3_exec(db, "COMMIT;", nil, nil, nil) == SQLITE_OK else { return false }
        committed = true
        for path in oldBlobPaths { try? FileManager.default.removeItem(atPath: path) }
        reload()
        recentHashes.removeAll { $0 == old.recordHash }
        recentHashes.insert(record.recordHash, at: 0)
        if recentHashes.count > dedupWindow { recentHashes.removeLast(recentHashes.count - dedupWindow) }
        return true
    }

    /// Inserts record/item/representation rows only — no transaction
    /// management, no dedup, no in-memory state. Returns the new record id.
    private func insertRecordRows(_ record: PasteboardRecord,
                                  writtenBlobs: inout [String]) -> Int64? {
        var stmt: OpaquePointer?
        let recordSQL = """
            INSERT INTO pasteboard_record
            (captured_at, change_count, source_bundle_id, source_marker, flags_json,
             record_hash, preview_text, preview_kind, search_text, search_pinyin, total_bytes)
            VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?);
            """
        guard sqlite3_prepare_v2(db, recordSQL, -1, &stmt, nil) == SQLITE_OK else { return nil }
        sqlite3_bind_double(stmt, 1, record.capturedAt.timeIntervalSince1970)
        if let cc = record.changeCount { sqlite3_bind_int64(stmt, 2, Int64(cc)) } else { sqlite3_bind_null(stmt, 2) }
        bindText(stmt, col: 3, value: record.sourceBundleID)
        bindText(stmt, col: 4, value: record.sourceMarker)
        bindText(stmt, col: 5, value: flagsJSON(record.flags))
        bindText(stmt, col: 6, value: record.recordHash)
        bindText(stmt, col: 7, value: record.previewText)
        bindText(stmt, col: 8, value: record.kind.rawValue)
        bindText(stmt, col: 9, value: record.searchText)
        bindText(stmt, col: 10, value: "")
        sqlite3_bind_int64(stmt, 11, Int64(record.totalBytes))
        guard sqlite3_step(stmt) == SQLITE_DONE else {
            sqlite3_finalize(stmt)
            return nil
        }
        sqlite3_finalize(stmt)
        let recordID = sqlite3_last_insert_rowid(db)

        for item in record.items {
            var itemStmt: OpaquePointer?
            guard sqlite3_prepare_v2(
                db, "INSERT INTO pasteboard_item (record_id, ordinal) VALUES (?, ?);",
                -1, &itemStmt, nil
            ) == SQLITE_OK else { return nil }
            sqlite3_bind_int64(itemStmt, 1, recordID)
            sqlite3_bind_int64(itemStmt, 2, Int64(item.ordinal))
            guard sqlite3_step(itemStmt) == SQLITE_DONE else {
                sqlite3_finalize(itemStmt)
                return nil
            }
            sqlite3_finalize(itemStmt)
            let itemID = sqlite3_last_insert_rowid(db)

            for rep in item.representations {
                guard persistRepresentation(rep, itemID: itemID, recordID: recordID, writtenBlobs: &writtenBlobs) else { return nil }
            }
        }
        return recordID
    }

    /// Persists one representation. Small data goes inline; large data becomes
    /// a blob file read lazily; over-cap (.notStored) keeps metadata only.
    private func persistRepresentation(
        _ rep: PasteboardRepresentation, itemID: Int64, recordID: Int64,
        writtenBlobs: inout [String]
    ) -> Bool {
        var kind = "none"
        var inline: Data?
        var filePath: String?
        switch rep.storage {
        case .notStored, .deferred:
            kind = rep.storage == .deferred ? "deferred" : "none"
        case .storedFile(let path):
            kind = "file"
            filePath = path
        case .stored(let data):
            if data.count > inlineThreshold {
                let dir = blobsDir
                try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
                let name = "\(recordID)-\(itemID)-\(rep.ordinal)-\(rep.sha256.prefix(16)).bin"
                let url = dir.appendingPathComponent(name)
                do {
                    try data.write(to: url, options: .atomic)
                } catch {
                    return false
                }
                writtenBlobs.append(url.path)
                kind = "file"
                filePath = url.path
            } else {
                kind = "inline"
                inline = data
            }
        }

        var stmt: OpaquePointer?
        let sql = """
            INSERT INTO pasteboard_representation
            (item_id, ordinal, uti, byte_count, sha256, storage_kind, inline_data,
             file_path, is_lazy, is_root_type)
            VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?);
            """
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else { return false }
        defer { sqlite3_finalize(stmt) }
        sqlite3_bind_int64(stmt, 1, itemID)
        sqlite3_bind_int64(stmt, 2, Int64(rep.ordinal))
        bindText(stmt, col: 3, value: rep.uti)
        sqlite3_bind_int64(stmt, 4, Int64(rep.byteCount))
        bindText(stmt, col: 5, value: rep.sha256)
        bindText(stmt, col: 6, value: kind)
        if let inline {
            inline.withUnsafeBytes { ptr in
                _ = sqlite3_bind_blob(stmt, 7, ptr.baseAddress, Int32(inline.count), SQLITE_TRANSIENT)
            }
        } else {
            sqlite3_bind_null(stmt, 7)
        }
        bindText(stmt, col: 8, value: filePath)
        sqlite3_bind_int64(stmt, 9, kind == "file" ? 1 : 0)
        sqlite3_bind_int64(stmt, 10, rep.isRootType ? 1 : 0)
        return sqlite3_step(stmt) == SQLITE_DONE
    }

    /// Loads one full record. Representation bytes are NOT read unless small
    /// and inline; `.storedFile` payloads load lazily via `readData()`.
    func loadRecord(id recordID: Int64) -> PasteboardRecord? {
        var stmt: OpaquePointer?
        defer { sqlite3_finalize(stmt) }
        let recordSQL = """
            SELECT captured_at, change_count, source_bundle_id, source_marker, flags_json,
                   record_hash, preview_text, preview_kind, search_text, total_bytes
            FROM pasteboard_record WHERE id = ?;
            """
        guard sqlite3_prepare_v2(db, recordSQL, -1, &stmt, nil) == SQLITE_OK else { return nil }
        sqlite3_bind_int64(stmt, 1, recordID)
        guard sqlite3_step(stmt) == SQLITE_ROW else { return nil }

        let capturedAt = Date(timeIntervalSince1970: sqlite3_column_double(stmt, 0))
        let changeCount = sqlite3_column_type(stmt, 1) == SQLITE_NULL ? nil : Int(sqlite3_column_int64(stmt, 1))
        let sourceBundleID = colTextOpt(stmt, 2)
        let sourceMarker = colTextOpt(stmt, 3)
        let flags = (colTextOpt(stmt, 4).flatMap { try? JSONDecoder().decode([String: String].self, from: Data($0.utf8)) }) ?? [:]
        let recordHash = colTextOpt(stmt, 5) ?? ""
        let previewText = colTextOpt(stmt, 6)
        let kind = PasteboardRecord.Kind(rawValue: colTextOpt(stmt, 7) ?? "text") ?? .text
        let searchText = colTextOpt(stmt, 8) ?? ""
        let totalBytes = Int(sqlite3_column_int64(stmt, 9))
        sqlite3_finalize(stmt)
        stmt = nil

        var itemsByOrdinal: [Int: PasteboardItem] = [:]
        var repStmt: OpaquePointer?
        defer { sqlite3_finalize(repStmt) }
        let repSQL = """
            SELECT i.ordinal, r.ordinal, r.uti, r.byte_count, r.sha256, r.storage_kind,
                   r.inline_data, r.file_path, r.is_root_type
            FROM pasteboard_item i
            JOIN pasteboard_representation r ON r.item_id = i.id
            WHERE i.record_id = ?
            ORDER BY i.ordinal, r.ordinal;
            """
        guard sqlite3_prepare_v2(db, repSQL, -1, &repStmt, nil) == SQLITE_OK else { return nil }
        sqlite3_bind_int64(repStmt, 1, recordID)
        while sqlite3_step(repStmt) == SQLITE_ROW {
            let itemOrdinal = Int(sqlite3_column_int64(repStmt, 0))
            let repOrdinal = Int(sqlite3_column_int64(repStmt, 1))
            let uti = colTextOpt(repStmt, 2) ?? ""
            let byteCount = Int(sqlite3_column_int64(repStmt, 3))
            let sha = colTextOpt(repStmt, 4) ?? ""
            let storageKind = colTextOpt(repStmt, 5) ?? "none"
            let filePath = colTextOpt(repStmt, 7)
            let isRoot = sqlite3_column_int64(repStmt, 8) != 0

            let storage: PasteboardRepresentation.Storage
            switch storageKind {
            case "inline":
                let bytes: Data
                if let blob = sqlite3_column_blob(repStmt, 6) {
                    bytes = Data(bytes: blob, count: Int(sqlite3_column_bytes(repStmt, 6)))
                } else {
                    bytes = Data()
                }
                storage = .stored(bytes)
            case "file":
                storage = .storedFile(filePath ?? "")
            case "deferred":
                storage = .deferred
            default:
                storage = .notStored
            }
            let rep = PasteboardRepresentation(
                ordinal: repOrdinal, uti: uti, byteCount: byteCount,
                sha256: sha, storage: storage, isRootType: isRoot
            )
            if itemsByOrdinal[itemOrdinal] == nil {
                itemsByOrdinal[itemOrdinal] = PasteboardItem(ordinal: itemOrdinal, representations: [])
            }
            itemsByOrdinal[itemOrdinal]?.representations.append(rep)
        }

        return PasteboardRecord(
            capturedAt: capturedAt, changeCount: changeCount,
            sourceBundleID: sourceBundleID, sourceMarker: sourceMarker,
            flags: flags, recordHash: recordHash, kind: kind,
            previewText: previewText, searchText: searchText,
            totalBytes: totalBytes,
            items: itemsByOrdinal.keys.sorted().compactMap { itemsByOrdinal[$0] }
        )
    }

    /// Lazily fetch the largest stored image representation for a record.
    /// Called by the preview pane and the paste path on demand.
    func loadImageData(id: Int64) -> Data? {
        guard let record = loadRecord(id: id) else { return nil }
        return PasteboardProjection.imageData(of: record.items)
    }

    /// Returns `true` if records were deleted (caller should reload caches).
    @discardableResult
    private func enforceRecordStorageLimit(protectedRecordID: Int64? = nil) -> Bool {
        let total: Int64 = {
            var stmt: OpaquePointer?
            defer { sqlite3_finalize(stmt) }
            let sql = "SELECT COALESCE(SUM(byte_count), 0) FROM pasteboard_representation WHERE storage_kind != 'none';"
            guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK,
                  sqlite3_step(stmt) == SQLITE_ROW else { return 0 }
            return sqlite3_column_int64(stmt, 0)
        }()
        guard total > maxStorageBytes else { return false }

        // Only records containing a persisted blob are eligible. Inline text
        // can never be evicted for capacity, even when it is old.
        let candidateSQL = """
            SELECT pr.id,
                   COALESCE(SUM(CASE WHEN r.storage_kind != 'none' THEN r.byte_count ELSE 0 END), 0)
            FROM pasteboard_record pr
            JOIN pasteboard_item i ON i.record_id = pr.id
            JOIN pasteboard_representation r ON r.item_id = i.id
            WHERE r.storage_kind = 'file'
              AND (? IS NULL OR pr.id != ?)
            GROUP BY pr.id
            ORDER BY pr.captured_at ASC, pr.id ASC;
            """
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, candidateSQL, -1, &stmt, nil) == SQLITE_OK else { return false }
        defer { sqlite3_finalize(stmt) }
        if let protectedRecordID {
            sqlite3_bind_int64(stmt, 1, protectedRecordID)
            sqlite3_bind_int64(stmt, 2, protectedRecordID)
        } else {
            sqlite3_bind_null(stmt, 1)
            sqlite3_bind_null(stmt, 2)
        }

        var ids: [Int64] = []
        var projectedTotal = total
        while sqlite3_step(stmt) == SQLITE_ROW, projectedTotal > maxStorageBytes {
            let id = sqlite3_column_int64(stmt, 0)
            let released = sqlite3_column_int64(stmt, 1)
            // A malformed row with no releasable bytes must not cause a loop.
            guard released > 0 else { continue }
            ids.append(id)
            projectedTotal -= released
        }
        guard !ids.isEmpty else {
            storageLogger.info("Storage remains over limit (bytes: \(total), limit: \(self.maxStorageBytes)); no blob record is eligible for eviction")
            return false
        }

        guard deleteRecords(ids: ids) else { return false }
        let releasedBytes = total - projectedTotal
        storageLogger.info("Evicted \(ids.count) blob record(s), released \(releasedBytes) bytes; reason: storage limit (\(self.maxStorageBytes) bytes)")
        return true
    }

    /// Deletes record rows, their items/representations, and any blob files.
    @discardableResult
    private func deleteRecords(ids: [Int64]) -> Bool {
        guard !ids.isEmpty else { return false }
        let placeholders = Array(repeating: "?", count: ids.count).joined(separator: ",")

        // Collect blob file paths before the rows disappear.
        var paths: [String] = []
        var pathStmt: OpaquePointer?
        let pathSQL = """
            SELECT r.file_path FROM pasteboard_representation r
            JOIN pasteboard_item i ON r.item_id = i.id
            WHERE i.record_id IN (\(placeholders)) AND r.file_path IS NOT NULL;
            """
        if sqlite3_prepare_v2(db, pathSQL, -1, &pathStmt, nil) == SQLITE_OK {
            for (idx, id) in ids.enumerated() {
                sqlite3_bind_int64(pathStmt, Int32(idx + 1), id)
            }
            while sqlite3_step(pathStmt) == SQLITE_ROW {
                if let p = colTextOpt(pathStmt, 0) { paths.append(p) }
            }
        }
        sqlite3_finalize(pathStmt)
        pathStmt = nil

        guard sqlite3_exec(db, "BEGIN IMMEDIATE;", nil, nil, nil) == SQLITE_OK else { return false }
        var succeeded = true
        let dels = [
            "DELETE FROM pasteboard_representation WHERE item_id IN (SELECT id FROM pasteboard_item WHERE record_id IN (\(placeholders)));",
            "DELETE FROM pasteboard_item WHERE record_id IN (\(placeholders));",
            "DELETE FROM pasteboard_record WHERE id IN (\(placeholders));",
        ]
        for sql in dels {
            var delStmt: OpaquePointer?
            guard sqlite3_prepare_v2(db, sql, -1, &delStmt, nil) == SQLITE_OK else {
                succeeded = false
                continue
            }
            for (idx, id) in ids.enumerated() {
                sqlite3_bind_int64(delStmt, Int32(idx + 1), id)
            }
            if sqlite3_step(delStmt) != SQLITE_DONE { succeeded = false }
            sqlite3_finalize(delStmt)
        }
        if succeeded {
            if sqlite3_exec(db, "COMMIT;", nil, nil, nil) != SQLITE_OK { succeeded = false }
        }
        if !succeeded {
            sqlite3_exec(db, "ROLLBACK;", nil, nil, nil)
            return false
        }

        for p in paths {
            try? FileManager.default.removeItem(atPath: p)
        }
        return true
    }

    private func flagsJSON(_ flags: [String: String]) -> String? {
        guard !flags.isEmpty else { return nil }
        guard let data = try? JSONEncoder().encode(flags) else { return nil }
        return String(data: data, encoding: .utf8)
    }

    // MARK: - Helpers

    private func bindText(_ stmt: OpaquePointer?, col: Int32, value: String?) {
        if let v = value {
            sqlite3_bind_text(stmt, col, v, -1, SQLITE_TRANSIENT)
        } else {
            sqlite3_bind_null(stmt, col)
        }
    }

    private func colTextOpt(_ stmt: OpaquePointer?, _ col: Int32) -> String? {
        guard let ptr = sqlite3_column_text(stmt, col) else { return nil }
        return String(cString: ptr)
    }
}
