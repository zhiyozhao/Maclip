import Foundation
import MaclipCore
import Testing
import SQLite3
@testable import Maclip

@MainActor @Suite(.serialized) struct LongPinyinIndexTests {
    private func record(_ text: String, hash: String) -> PasteboardRecord {
        let data = Data(text.utf8)
        return PasteboardRecord(capturedAt: Date(), changeCount: 1,
            sourceBundleID: "com.example.synthetic", sourceMarker: nil,
            flags: [:], recordHash: hash, kind: .text,
            previewText: text, searchText: text, totalBytes: data.count,
            items: [PasteboardItem(ordinal: 0, representations: [
                PasteboardRepresentation(ordinal: 0, uti: "public.utf8-plain-text",
                    byteCount: data.count, sha256: hash, storage: .stored(data))
            ])])
    }

    @Test func halfMegabyteChineseInsertBlocksMainLessThanFiftyMilliseconds() async throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("maclip-long-pinyin-\(UUID().uuidString)")
        let store = ClipboardStore(directory: directory)
        let text = String(repeating: "你好", count: 85_334)
        let fixture = record(text, hash: "half-megabyte-chinese")
        let start = ProcessInfo.processInfo.systemUptime
        let id = store.insertRecordReturningID(fixture)
        let milliseconds = (ProcessInfo.processInfo.systemUptime - start) * 1000
        print("PINYIN_INSERT bytes=\(text.utf8.count) main_ms=\(milliseconds)")
        #expect(id != nil)
        #expect(milliseconds < 50, "500KiB Chinese must not block the main actor for 50ms")
        #expect(store.items.first?.textContent == text)
        let loaded = try #require(id.flatMap { store.loadRecord(id: $0) })
        #expect(loaded.searchText == text)
        #expect(loaded.items.first?.representations.first?.readData() == Data(text.utf8))
        #expect(rawIndex(directory: directory, id: try #require(id)) == "")
        let reopened = ClipboardStore(directory: directory)
        #expect(reopened.items.first?.textContent == text)
    }

    @Test func thirtyHalfMegabyteRecordsStayResponsiveAndKeepOneRowEach() async throws {
        let store = ClipboardStore(directory: FileManager.default.temporaryDirectory
            .appendingPathComponent("maclip-pinyin-batch-\(UUID().uuidString)"))
        let text = String(repeating: "你好", count: 85_334)
        var samples: [Double] = []
        let batchStart = ProcessInfo.processInfo.systemUptime
        for index in 0..<30 {
            let fixture = record(text, hash: "batch-\(index)")
            let start = ProcessInfo.processInfo.systemUptime
            #expect(store.insertRecord(fixture))
            samples.append((ProcessInfo.processInfo.systemUptime - start) * 1000)
            await Task.yield()
        }
        let sorted = samples.sorted()
        print("PINYIN_BATCH n=30 bytes_each=\(text.utf8.count) main_p95_ms=\(sorted[28]) main_max_ms=\(sorted.last!) ready_ms=\((ProcessInfo.processInfo.systemUptime - batchStart) * 1000)")
        #expect(sorted.last! < 50)
        #expect(store.items.count == 30)
        #expect(Set(store.items.map(\.id)).count == 30)
        #expect(store.items.allSatisfy { $0.textContent == text })
    }

    @Test func updateAndClearNeedNoIndexTasks() async throws {
        let store = ClipboardStore(directory: FileManager.default.temporaryDirectory
            .appendingPathComponent("maclip-pinyin-stale-\(UUID().uuidString)"))
        let original = record(String(repeating: "你好", count: 85_334), hash: "before-update")
        let id = try #require(store.insertRecordReturningID(original))
        let originalDate = try #require(store.loadRecord(id: id)?.capturedAt)
        await Task.yield()
        #expect(store.updateRecord(id: id, with: record("世界地址", hash: "after-update")))
        #expect(store.items.first?.textContent == "世界地址")
        #expect(store.loadRecord(id: id)?.recordHash == "after-update")
        #expect(store.loadRecord(id: id)?.capturedAt == originalDate)
        #expect(store.items.map(\.id) == [id])
        let other = try #require(store.insertRecordReturningID(original))
        await Task.yield()
        store.clear()
        await Task.yield()
        #expect(store.items.isEmpty)
        #expect(store.loadRecord(id: other) == nil)
    }

    @Test func reopeningLegacyIndexPreservesItWithoutUsingItOrMigratingContent() async throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("maclip-pinyin-resume-\(UUID().uuidString)")
        let fixture = record("收货地址", hash: "resume-index")
        do {
            let first = ClipboardStore(directory: directory)
            #expect(first.insertRecord(fixture))
            var db: OpaquePointer?
            sqlite3_open(directory.appendingPathComponent("clipboard.db").path, &db)
            sqlite3_exec(db, "UPDATE pasteboard_record SET search_pinyin='legacy-sentinel';", nil, nil, nil)
            sqlite3_close(db)
        }
        let reopened = ClipboardStore(directory: directory)
        let id = try #require(reopened.items.first?.id)
        #expect(rawIndex(directory: directory, id: id) == "legacy-sentinel")
        #expect(SearchEngine.performSearch(parsed: SearchQuery.parse("shouhdz"), allItems: reopened.items).count == 1)
        #expect(reopened.loadRecord(id: id)?.recordHash == fixture.recordHash)
        #expect(reopened.loadRecord(id: id)?.searchText == fixture.searchText)
        #expect(reopened.lastMigration == .notNeeded || reopened.lastMigration == .droppedEmptyLegacy)
    }
    private func rawIndex(directory: URL, id: Int64) -> String? {
        var db: OpaquePointer?
        guard sqlite3_open(directory.appendingPathComponent("clipboard.db").path, &db) == SQLITE_OK else { return nil }
        defer { sqlite3_close(db) }
        var stmt: OpaquePointer?
        defer { sqlite3_finalize(stmt) }
        guard sqlite3_prepare_v2(db, "SELECT search_pinyin FROM pasteboard_record WHERE id=?;", -1, &stmt, nil) == SQLITE_OK else { return nil }
        sqlite3_bind_int64(stmt, 1, id)
        guard sqlite3_step(stmt) == SQLITE_ROW, let value = sqlite3_column_text(stmt, 0) else { return nil }
        return String(cString: value)
    }
}
