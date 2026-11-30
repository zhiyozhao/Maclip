import Foundation
import SQLite3
import Testing
@testable import Maclip

/// Review 复审#2a follow-up: version detection must happen BEFORE any
/// write. Opening a newer-version database must leave it byte-identical —
/// no CREATE TABLE, no WAL, no user_version rewrite.
@MainActor
@Suite struct ReadonlyNewerDatabaseTests {

    private func dbURL(_ dir: URL) -> URL { dir.appendingPathComponent("clipboard.db") }

    private func makeNewerDB(at dir: URL, withRows: Bool) throws {
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        var db: OpaquePointer?
        sqlite3_open(dbURL(dir).path, &db)
        defer { sqlite3_close(db) }
        if withRows {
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
                INSERT INTO pasteboard_record
                    (captured_at, record_hash, preview_kind, search_text, search_pinyin, total_bytes)
                VALUES (1700000000, 'v99', 'text', 'future row', '', 3);
                """, nil, nil, nil)
        }
        sqlite3_exec(db, "PRAGMA user_version = 99;", nil, nil, nil)
    }

    @Test func newerEmptyDatabaseIsByteIdenticalAfterOpen() throws {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("maclip-ro1-\(UUID().uuidString)")
        try makeNewerDB(at: dir, withRows: false)
        let before = try Data(contentsOf: dbURL(dir))

        _ = ClipboardStore(directory: dir)

        let after = try Data(contentsOf: dbURL(dir))
        #expect(before == after, "opening must not write a single byte")
    }

    @Test func newerHalfFullDatabaseIsByteIdenticalAndReadable() throws {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("maclip-ro2-\(UUID().uuidString)")
        try makeNewerDB(at: dir, withRows: true)
        let before = try Data(contentsOf: dbURL(dir))

        let store = ClipboardStore(directory: dir)

        let after = try Data(contentsOf: dbURL(dir))
        #expect(before == after, "opening must not write a single byte")
        #expect(store.items.count == 1, "existing rows stay readable")
        #expect(store.databaseTooNewMessage != nil)

        // No sidecar files appear either.
        let names = try FileManager.default.contentsOfDirectory(atPath: dir.path)
        #expect(!names.contains { $0.contains("-wal") || $0.contains("-shm") })
    }
}
