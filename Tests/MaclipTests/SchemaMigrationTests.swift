import Foundation
import SQLite3
import Testing
@testable import Maclip

/// Review 复审#1: record-model databases created before is_root_type existed
/// must upgrade in place — without the column, every insert fails and the
/// app silently stops recording.
@MainActor
@Suite struct SchemaMigrationTests {

    /// Creates a database with the v1 record schema (no is_root_type column)
    /// plus one record-shaped row, exactly as the intermediate release did.
    private func makeV1SchemaDB(at dir: URL) throws {
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        var db: OpaquePointer?
        sqlite3_open(dir.appendingPathComponent("clipboard.db").path, &db)
        defer { sqlite3_close(db) }
        sqlite3_exec(db, """
            CREATE TABLE pasteboard_record (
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
            CREATE INDEX idx_record_captured ON pasteboard_record(captured_at);
            CREATE TABLE pasteboard_item (
                id INTEGER PRIMARY KEY AUTOINCREMENT,
                record_id INTEGER NOT NULL,
                ordinal INTEGER NOT NULL
            );
            CREATE INDEX idx_item_record ON pasteboard_item(record_id);
            CREATE TABLE pasteboard_representation (
                id INTEGER PRIMARY KEY AUTOINCREMENT,
                item_id INTEGER NOT NULL,
                ordinal INTEGER NOT NULL,
                uti TEXT NOT NULL,
                byte_count INTEGER NOT NULL,
                sha256 TEXT NOT NULL,
                storage_kind TEXT NOT NULL,
                inline_data BLOB,
                file_path TEXT,
                is_lazy INTEGER NOT NULL DEFAULT 0
            );
            CREATE INDEX idx_rep_item ON pasteboard_representation(item_id);
            INSERT INTO pasteboard_record
                (captured_at, record_hash, preview_kind, search_text, search_pinyin, total_bytes)
            VALUES (1700000000, 'v1-hash', 'text', 'old row', '', 3);
            INSERT INTO pasteboard_item (record_id, ordinal) VALUES (1, 0);
            INSERT INTO pasteboard_representation
                (item_id, ordinal, uti, byte_count, sha256, storage_kind, inline_data)
            VALUES (1, 0, 'public.utf8-plain-text', 3, 'x', 'inline', X'6F6C64');
            """, nil, nil, nil)
    }

    @Test func upgradesFromV1SchemaAndKeepsRecording() throws {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("maclip-schema-\(UUID().uuidString)")
        try makeV1SchemaDB(at: dir)

        // Opening must upgrade in place — this used to fail every insert.
        let store = ClipboardStore(directory: dir)
        let record = PasteboardRecord(
            capturedAt: Date(), changeCount: 1,
            sourceBundleID: nil, sourceMarker: nil,
            flags: [:], recordHash: "new-hash",
            kind: .text, previewText: "new", searchText: "new",
            totalBytes: 3,
            items: [PasteboardItem(ordinal: 0, representations: [
                PasteboardRepresentation(
                    ordinal: 0, uti: "public.utf8-plain-text", byteCount: 3,
                    sha256: "y", storage: .stored(Data("new".utf8))
                ),
            ])]
        )
        #expect(store.insertRecord(record), "recording must work after the upgrade")

        // The old row survives and the new row is loadable.
        #expect(store.items.count == 2)
        #expect(store.loadRecord(id: 1) != nil, "pre-migration rows must stay readable")
        #expect(store.loadRecord(id: 2) != nil)
    }

    @Test func schemaVersionIsRecordedAndStepsAreIdempotent() throws {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("maclip-schema2-\(UUID().uuidString)")
        try makeV1SchemaDB(at: dir)

        let first = ClipboardStore(directory: dir)
        #expect(first.items.count == 1)
        // Re-open runs the same steps again — must not fail or duplicate.
        let reopened = ClipboardStore(directory: dir)
        #expect(reopened.items.count == 1)

        var db: OpaquePointer?
        sqlite3_open(dir.appendingPathComponent("clipboard.db").path, &db)
        defer { sqlite3_close(db) }
        var stmt: OpaquePointer?
        defer { sqlite3_finalize(stmt) }
        sqlite3_prepare_v2(db, "PRAGMA user_version;", -1, &stmt, nil)
        sqlite3_step(stmt)
        #expect(sqlite3_column_int64(stmt, 0) >= 2, "schema version must be recorded")
    }
}

// MARK: - Review 复审#1b: never trust user_version; validate every startup

@MainActor
@Suite struct SchemaRepairTests {

    /// v1 record schema (no is_root_type) with one row.
    func makeV1DB(at dir: URL, userVersion: Int = 0) throws {
        try MigrationTests().makeLegacyDB(at: dir)  // ensures directory
        var db: OpaquePointer?
        sqlite3_open(dir.appendingPathComponent("clipboard.db").path, &db)
        defer { sqlite3_close(db) }
        sqlite3_exec(db, "DROP TABLE IF EXISTS clipboard_history;", nil, nil, nil)
        sqlite3_exec(db, """
            CREATE TABLE pasteboard_record (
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
            CREATE TABLE pasteboard_item (
                id INTEGER PRIMARY KEY AUTOINCREMENT,
                record_id INTEGER NOT NULL,
                ordinal INTEGER NOT NULL
            );
            CREATE TABLE pasteboard_representation (
                id INTEGER PRIMARY KEY AUTOINCREMENT,
                item_id INTEGER NOT NULL,
                ordinal INTEGER NOT NULL,
                uti TEXT NOT NULL,
                byte_count INTEGER NOT NULL,
                sha256 TEXT NOT NULL,
                storage_kind TEXT NOT NULL,
                inline_data BLOB,
                file_path TEXT,
                is_lazy INTEGER NOT NULL DEFAULT 0
            );
            INSERT INTO pasteboard_record
                (captured_at, record_hash, preview_kind, search_text, search_pinyin, total_bytes)
            VALUES (1700000000, 'v1', 'text', 'old', '', 3);
            INSERT INTO pasteboard_item (record_id, ordinal) VALUES (1, 0);
            INSERT INTO pasteboard_representation
                (item_id, ordinal, uti, byte_count, sha256, storage_kind, inline_data)
            VALUES (1, 0, 'public.utf8-plain-text', 3, 'x', 'inline', X'6F6C64');
            PRAGMA user_version = \(userVersion);
            """, nil, nil, nil)
    }

    private func userVersion(at dir: URL) -> Int {
        var db: OpaquePointer?
        sqlite3_open(dir.appendingPathComponent("clipboard.db").path, &db)
        defer { sqlite3_close(db) }
        var stmt: OpaquePointer?
        defer { sqlite3_finalize(stmt) }
        sqlite3_prepare_v2(db, "PRAGMA user_version;", -1, &stmt, nil)
        sqlite3_step(stmt)
        return Int(sqlite3_column_int64(stmt, 0))
    }

    @Test func userVersionTwoButMissingColumnIsRepairedOnStartup() throws {
        // The exact stuck state: user_version claims v2 but the column is
        // not there — trust-the-version code never repairs it.
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("maclip-repair-\(UUID().uuidString)")
        try makeV1DB(at: dir, userVersion: 2)

        let store = ClipboardStore(directory: dir)
        let record = PasteboardRecord(
            capturedAt: Date(), changeCount: 1,
            sourceBundleID: nil, sourceMarker: nil,
            flags: [:], recordHash: "h", kind: .text,
            previewText: "x", searchText: "x", totalBytes: 1,
            items: [PasteboardItem(ordinal: 0, representations: [
                PasteboardRepresentation(
                    ordinal: 0, uti: "public.utf8-plain-text", byteCount: 1,
                    sha256: "s", storage: .stored(Data("x".utf8))
                ),
            ])]
        )
        #expect(store.insertRecord(record), "startup must repair the shape regardless of user_version")
    }

    @Test func schemaMigrationBacksUpBeforeTouchingTheDatabase() throws {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("maclip-repair2-\(UUID().uuidString)")
        try makeV1DB(at: dir)

        _ = ClipboardStore(directory: dir)
        let backups = (try? FileManager.default.contentsOfDirectory(atPath: dir.path)) ?? []
        #expect(backups.contains { $0.hasPrefix("clipboard.db.backup-") },
               "a schema migration must leave a backup behind")
    }

    @Test func failedSchemaMigrationReportsAndRecoversOnNextStartup() throws {
        // Mid-migration failure: pasteboard_representation is a VIEW, so the
        // first ALTER fails. The failure must be reported with the backup
        // location, user_version must stay untouched, and a repaired DB must
        // recover on the next startup.
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("maclip-repair3-\(UUID().uuidString)")
        try makeV1DB(at: dir)
        var db: OpaquePointer?
        sqlite3_open(dir.appendingPathComponent("clipboard.db").path, &db)
        sqlite3_exec(db, """
            DROP TABLE pasteboard_representation;
            CREATE VIEW pasteboard_representation AS SELECT NULL AS id WHERE 0;
            """, nil, nil, nil)
        sqlite3_close(db)

        let store = ClipboardStore(directory: dir)
        let message = try #require(store.schemaMigrationFailureMessage,
                                   "a failed migration must be reported, never silent")
        #expect(message.contains("clipboard.db.backup-"), "the message must name the backup")
        #expect(userVersion(at: dir) == 0, "failed steps must not advance user_version")

        // The backup is intact: it still holds the pre-migration row.
        let backups = try FileManager.default.contentsOfDirectory(atPath: dir.path)
            .filter { $0.hasPrefix("clipboard.db.backup-") }
        #expect(backups.count == 1)
        var backup: OpaquePointer?
        sqlite3_open(dir.appendingPathComponent(backups[0]).path, &backup)
        defer { sqlite3_close(backup) }
        var count: OpaquePointer?
        defer { sqlite3_finalize(count) }
        sqlite3_prepare_v2(backup, "SELECT COUNT(*) FROM pasteboard_record;", -1, &count, nil)
        sqlite3_step(count)
        #expect(sqlite3_column_int64(count, 0) == 1)

        // Repair the database (the view is replaced by the real v1 table) —
        // the next startup re-validates and fixes everything.
        sqlite3_open(dir.appendingPathComponent("clipboard.db").path, &db)
        sqlite3_exec(db, """
            DROP VIEW pasteboard_representation;
            CREATE TABLE pasteboard_representation (
                id INTEGER PRIMARY KEY AUTOINCREMENT,
                item_id INTEGER NOT NULL,
                ordinal INTEGER NOT NULL,
                uti TEXT NOT NULL,
                byte_count INTEGER NOT NULL,
                sha256 TEXT NOT NULL,
                storage_kind TEXT NOT NULL,
                inline_data BLOB,
                file_path TEXT,
                is_lazy INTEGER NOT NULL DEFAULT 0
            );
            """, nil, nil, nil)
        sqlite3_close(db)

        let reopened = ClipboardStore(directory: dir)
        #expect(reopened.schemaMigrationFailureMessage == nil)
        #expect(reopened.items.count == 1)
        let record = PasteboardRecord(
            capturedAt: Date(), changeCount: 1,
            sourceBundleID: nil, sourceMarker: nil,
            flags: [:], recordHash: "h2", kind: .text,
            previewText: "y", searchText: "y", totalBytes: 1,
            items: [PasteboardItem(ordinal: 0, representations: [
                PasteboardRepresentation(
                    ordinal: 0, uti: "public.utf8-plain-text", byteCount: 1,
                    sha256: "s2", storage: .stored(Data("y".utf8))
                ),
            ])]
        )
        #expect(reopened.insertRecord(record), "recording must recover after repair")
    }
}

// MARK: - Review 复审#2a: a database from a NEWER app must not be downgraded

@MainActor
@Suite struct NewerDatabaseTests {

    @Test func newerDatabaseIsNotDowngradedAndRecordingStops() throws {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("maclip-newer-\(UUID().uuidString)")
        // Complete current schema via one normal open…
        try SchemaRepairTests().makeV1DB(at: dir)
        _ = ClipboardStore(directory: dir)
        // …then simulate a future app writing user_version 99.
        var db: OpaquePointer?
        sqlite3_open(dir.appendingPathComponent("clipboard.db").path, &db)
        sqlite3_exec(db, "PRAGMA user_version = 99;", nil, nil, nil)
        sqlite3_close(db)

        let store = ClipboardStore(directory: dir)
        // Old app must refuse to write and say why…
        let message = try #require(store.databaseTooNewMessage)
        #expect(message.contains("99"))
        let record = PasteboardRecord(
            capturedAt: Date(), changeCount: 1,
            sourceBundleID: nil, sourceMarker: nil,
            flags: [:], recordHash: "h", kind: .text,
            previewText: "x", searchText: "x", totalBytes: 1,
            items: [PasteboardItem(ordinal: 0, representations: [
                PasteboardRepresentation(
                    ordinal: 0, uti: "public.utf8-plain-text", byteCount: 1,
                    sha256: "s", storage: .stored(Data("x".utf8))
                ),
            ])]
        )
        #expect(!store.insertRecord(record), "recording must stop on a newer-version database")
        // …and must not touch the version or the data.
        var check: OpaquePointer?
        sqlite3_open(dir.appendingPathComponent("clipboard.db").path, &check)
        var stmt: OpaquePointer?
        sqlite3_prepare_v2(check, "PRAGMA user_version;", -1, &stmt, nil)
        sqlite3_step(stmt)
        #expect(sqlite3_column_int64(stmt, 0) == 99, "a newer version must never be downgraded")
        sqlite3_finalize(stmt)
        sqlite3_close(check)
    }
}

// MARK: - Review 复审#2b: backups must not collide; keep only the newest 5

@MainActor
@Suite struct BackupPolicyTests {

    /// v1 record tables (empty) PLUS legacy rows — both the schema step and
    /// the legacy migration want a backup in the same startup.
    private func makeV1PlusLegacyDB(at dir: URL) throws {
        try SchemaRepairTests().makeV1DB(at: dir)
        var db: OpaquePointer?
        sqlite3_open(dir.appendingPathComponent("clipboard.db").path, &db)
        defer { sqlite3_close(db) }
        // The v1 fixture carries one record row — clear it so the ONLY
        // history is the legacy row this test migrates.
        sqlite3_exec(db, """
            DELETE FROM pasteboard_record;
            DELETE FROM pasteboard_item;
            DELETE FROM pasteboard_representation;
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
            INSERT INTO clipboard_history
                (timestamp, type, text_content, app_source, content_hash)
            VALUES (1700000000, 'text', 'legacy row', 'com.x', 'legacy-hash');
            """, nil, nil, nil)
    }

    @Test func bothMigrationsRunAndBackupsDoNotCollide() throws {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("maclip-backup-\(UUID().uuidString)")
        try makeV1PlusLegacyDB(at: dir)

        let store = ClipboardStore(directory: dir)
        // Both steps must actually run — the schema step's backup used to
        // eat the legacy step's same-second filename and abort it.
        #expect(store.items.count == 1, "legacy rows must migrate in the same startup")

        let backups = try FileManager.default.contentsOfDirectory(atPath: dir.path)
            .filter { $0.hasPrefix("clipboard.db.backup-") }
        #expect(Set(backups).count == backups.count)
        #expect(backups.count == 2, "each step keeps its own backup")
    }

    @Test func onlyTheNewestFiveBackupsAreKept() throws {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("maclip-backup2-\(UUID().uuidString)")
        try SchemaRepairTests().makeV1DB(at: dir)
        // Six pre-existing backups of varying age.
        for i in 1...6 {
            let name = String(format: "clipboard.db.backup-2026010%d-000000-old\(i)", i)
            try Data("old".utf8).write(to: dir.appendingPathComponent(name))
        }

        _ = ClipboardStore(directory: dir)  // migrates and prunes

        let backups = try FileManager.default.contentsOfDirectory(atPath: dir.path)
            .filter { $0.hasPrefix("clipboard.db.backup-") }
        #expect(backups.count <= 5, "backups must not accumulate without bound")
    }
}
