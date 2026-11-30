import Foundation
import MaclipCore
import SQLite3
import Testing
@testable import Maclip

@MainActor
@Suite struct MigrationTests {

    /// Creates a legacy-schema database with one row per legacy kind.
    func makeLegacyDB(at dir: URL) -> URL {
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let dbURL = dir.appendingPathComponent("clipboard.db")
        var db: OpaquePointer?
        sqlite3_open(dbURL.path, &db)
        defer { sqlite3_close(db) }

        sqlite3_exec(db, """
            CREATE TABLE clipboard_history (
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
            """, nil, nil, nil)

        let rows: [(type: String, text: String?, image: Data?, paths: String?, app: String?, hash: String, pinyin: String)] = [
            ("text", "nihao world", nil, nil, "com.example.text", "legacy-h1", "nihaoworld"),
            ("image", nil, Data([0x89, 0x50, 0x4E, 0x47, 1, 2, 3]), nil, "com.example.img", "legacy-h2", ""),
            ("file", nil, nil, "[\"/tmp/a.txt\",\"/tmp/b.png\"]", "com.example.finder", "legacy-h3", "a.txtb.png"),
        ]

        for row in rows {
            var stmt: OpaquePointer?
            sqlite3_prepare_v2(db, """
                INSERT INTO clipboard_history
                (timestamp, type, text_content, image_blob, file_paths, app_source, content_hash, pinyin_full)
                VALUES (?, ?, ?, ?, ?, ?, ?, ?);
                """, -1, &stmt, nil)
            sqlite3_bind_double(stmt, 1, 1_700_000_000)
            sqlite3_bind_text(stmt, 2, row.type, -1, unsafeBitCast(-1, to: sqlite3_destructor_type.self))
            if let text = row.text {
                sqlite3_bind_text(stmt, 3, text, -1, unsafeBitCast(-1, to: sqlite3_destructor_type.self))
            } else {
                sqlite3_bind_null(stmt, 3)
            }
            if let image = row.image {
                image.withUnsafeBytes { ptr in
                    _ = sqlite3_bind_blob(stmt, 4, ptr.baseAddress, Int32(image.count),
                                          unsafeBitCast(-1, to: sqlite3_destructor_type.self))
                }
            } else {
                sqlite3_bind_null(stmt, 4)
            }
            if let paths = row.paths {
                sqlite3_bind_text(stmt, 5, paths, -1, unsafeBitCast(-1, to: sqlite3_destructor_type.self))
            } else {
                sqlite3_bind_null(stmt, 5)
            }
            sqlite3_bind_text(stmt, 6, row.app, -1, unsafeBitCast(-1, to: sqlite3_destructor_type.self))
            sqlite3_bind_text(stmt, 7, row.hash, -1, unsafeBitCast(-1, to: sqlite3_destructor_type.self))
            sqlite3_bind_text(stmt, 8, row.pinyin, -1, unsafeBitCast(-1, to: sqlite3_destructor_type.self))
            sqlite3_step(stmt)
            sqlite3_finalize(stmt)
        }
        return dbURL
    }

    @Test func migratesLegacyRowsAndBacksUp() throws {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("maclip-mig-\(UUID().uuidString)")
        makeLegacyDB(at: dir)

        let store = ClipboardStore(directory: dir)
        #expect(store.items.count == 3)

        // Backup file exists and retains the old table.
        let backups = try FileManager.default.contentsOfDirectory(atPath: dir.path)
            .filter { $0.hasPrefix("clipboard.db.backup-") }
        #expect(backups.count == 1)
        var backupDB: OpaquePointer?
        sqlite3_open(dir.appendingPathComponent(backups[0]).path, &backupDB)
        defer { sqlite3_close(backupDB) }
        var countStmt: OpaquePointer?
        sqlite3_prepare_v2(backupDB, "SELECT COUNT(*) FROM clipboard_history;", -1, &countStmt, nil)
        sqlite3_step(countStmt)
        #expect(sqlite3_column_int64(countStmt, 0) == 3)
        sqlite3_finalize(countStmt)

        // Old table is retired in the live database after validation.
        var liveDB: OpaquePointer?
        sqlite3_open(dir.appendingPathComponent("clipboard.db").path, &liveDB)
        defer { sqlite3_close(liveDB) }
        var masterStmt: OpaquePointer?
        sqlite3_prepare_v2(
            liveDB, "SELECT COUNT(*) FROM sqlite_master WHERE type='table' AND name='clipboard_history';",
            -1, &masterStmt, nil)
        sqlite3_step(masterStmt)
        #expect(sqlite3_column_int64(masterStmt, 0) == 0)
        sqlite3_finalize(masterStmt)
    }

    @Test func migratedRecordsKeepLegacySemantics() throws {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("maclip-mig2-\(UUID().uuidString)")
        makeLegacyDB(at: dir)
        let store = ClipboardStore(directory: dir)

        let textItem = try #require(store.items.first { $0.type == .text })
        #expect(textItem.textContent == "nihao world")
        #expect(textItem.searchableText == "nihao world")
        #expect(textItem.appSource == "com.example.text")
        #expect(SearchEngine.performSearch(parsed: SearchQuery.parse("nihao"), allItems: store.items).first?.id == textItem.id)

        let imageItem = try #require(store.items.first { $0.type == .image })
        #expect(imageItem.searchableText == "")
        // Legacy image bytes survive and stay lazily loadable.
        #expect(store.loadImageBlob(id: imageItem.id) == Data([0x89, 0x50, 0x4E, 0x47, 1, 2, 3]))

        let fileItem = try #require(store.items.first { $0.type == .file })
        #expect(fileItem.filePaths == ["/tmp/a.txt", "/tmp/b.png"])
        #expect(fileItem.searchableText == "a.txt b.png")

        // Provenance flags: legacy hash preserved, re-encoded image marked.
        let imageRecord = try #require(store.loadRecord(id: imageItem.id))
        #expect(imageRecord.flags["legacyHash"] == "legacy-h2")
        #expect(imageRecord.flags["legacyReencoded"] == "1")
        let fileRecord = try #require(store.loadRecord(id: fileItem.id))
        #expect(fileRecord.flags["legacyPath"] == "1")
        #expect(fileRecord.items.count == 2)

        // Migrated records hash deterministically and survive reload.
        let rehash = RecordHash.compute(items: imageRecord.items)
        #expect(rehash == imageRecord.recordHash)
    }

    @Test func migrationIsIdempotent() {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("maclip-mig3-\(UUID().uuidString)")
        makeLegacyDB(at: dir)

        _ = ClipboardStore(directory: dir)
        let reopened = ClipboardStore(directory: dir)
        #expect(reopened.items.count == 3)
    }
}

// MARK: - Review fix: mixed legacy/new state must never destroy data (M4)

@MainActor
@Suite struct MigrationSafetyTests {

    @Test func mixedLegacyAndNewTablesKeepTheOldData() throws {
        // Simulates an interrupted upgrade / merged DB: rows exist in BOTH
        // the legacy table and the new tables. The old rows must survive —
        // dropping the legacy table here is silent data loss.
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("maclip-mixed-\(UUID().uuidString)")
        let make = MigrationTests()
        _ = make.makeLegacyDB(at: dir)

        // Pre-populate the new tables with one record.
        _ = ClipboardStore(directory: dir)
        // (fresh store on a legacy DB migrates first — that's the clean path;
        //  for the mixed state we now inject a legacy row afterwards)
        var db: OpaquePointer?
        sqlite3_open(dir.appendingPathComponent("clipboard.db").path, &db)
        defer { sqlite3_close(db) }
        sqlite3_exec(db, """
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
            INSERT INTO clipboard_history
                (timestamp, type, text_content, app_source, content_hash)
            VALUES (1700000000, 'text', 'legacy row', 'com.x', 'legacy-hash');
            """, nil, nil, nil)

        let reopened = ClipboardStore(directory: dir)
        // The injected legacy row must still be there.
        var stmt: OpaquePointer?
        defer { sqlite3_finalize(stmt) }
        sqlite3_prepare_v2(db, "SELECT COUNT(*) FROM sqlite_master WHERE type='table' AND name='clipboard_history';", -1, &stmt, nil)
        sqlite3_step(stmt)
        #expect(sqlite3_column_int64(stmt, 0) == 1, "legacy table must be kept in mixed state")
        if case .mixedState = reopened.lastMigration {} else {
            Issue.record("expected mixedState outcome, got \(reopened.lastMigration)")
        }
    }

    @Test func emptyLegacyTableIsRetiredWithoutMigration() throws {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("maclip-emptylegacy-\(UUID().uuidString)")
        _ = MigrationTests().makeLegacyDB(at: dir)
        // Remove all legacy rows before first open.
        var db: OpaquePointer?
        sqlite3_open(dir.appendingPathComponent("clipboard.db").path, &db)
        sqlite3_exec(db, "DELETE FROM clipboard_history;", nil, nil, nil)
        sqlite3_close(db)

        let store = ClipboardStore(directory: dir)
        #expect(store.items.isEmpty)
        if case .droppedEmptyLegacy = store.lastMigration {} else {
            Issue.record("expected droppedEmptyLegacy, got \(store.lastMigration)")
        }
        var check: OpaquePointer?
        defer { sqlite3_close(check) }
        sqlite3_open(dir.appendingPathComponent("clipboard.db").path, &check)
        var stmt: OpaquePointer?
        defer { sqlite3_finalize(stmt) }
        sqlite3_prepare_v2(check, "SELECT COUNT(*) FROM sqlite_master WHERE type='table' AND name='clipboard_history';", -1, &stmt, nil)
        sqlite3_step(stmt)
        #expect(sqlite3_column_int64(stmt, 0) == 0)
    }
}
