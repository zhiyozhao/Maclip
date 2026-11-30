import Foundation
import CryptoKit
import Testing
@testable import Maclip

@MainActor
@Suite struct RecordStoreTests {

    private func makeStore() -> (store: ClipboardStore, dir: URL) {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("maclip-tests-\(UUID().uuidString)")
        return (ClipboardStore(directory: dir), dir)
    }

    private func rep(_ uti: String, _ data: Data, ordinal: Int = 0) -> PasteboardRepresentation {
        PasteboardRepresentation(
            ordinal: ordinal, uti: uti, byteCount: data.count,
            sha256: SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined(),
            storage: .stored(data)
        )
    }

    private func makeRecord(_ items: [PasteboardItem], kind: PasteboardRecord.Kind = .text,
                        searchText: String = "", previewText: String? = nil) -> PasteboardRecord {
        let raw: [[(uti: String, data: Data)]] = items.map { item in
            item.representations.compactMap { rep in
                rep.readData().map { (rep.uti, $0) }
            }
        }
        return PasteboardRecord(
            capturedAt: Date(), changeCount: 1,
            sourceBundleID: "com.example.source", sourceMarker: nil,
            flags: [:], recordHash: RecordHash.compute(items: raw),
            kind: kind, previewText: previewText, searchText: searchText,
            totalBytes: items.reduce(0) { $0 + $1.representations.reduce(0) { $0 + $1.byteCount } },
            items: items
        )
    }

    @Test func roundTripMultiItemMultiRepresentation() throws {
        let (store, _) = makeStore()
        let text = Data("hello world".utf8)
        let rtf = Data("{\\rtf1 hello}".utf8)
        let url = Data("file:///tmp/example.txt".utf8)
        let record = makeRecord([
            PasteboardItem(ordinal: 0, representations: [
                rep("public.utf8-plain-text", text),
                rep("public.rtf", rtf, ordinal: 1),
            ]),
            PasteboardItem(ordinal: 1, representations: [
                rep("public.file-url", url),
            ]),
        ], kind: .file, searchText: "example.txt")

        #expect(store.insertRecord(record))

        let loaded = try #require(store.loadRecord(id: 1))
        #expect(loaded.recordHash == record.recordHash)
        #expect(loaded.items.count == 2)
        #expect(loaded.items[0].representations.map(\.uti) == ["public.utf8-plain-text", "public.rtf"])
        #expect(loaded.items[0].representations[0].readData() == text)
        #expect(loaded.items[0].representations[1].readData() == rtf)
        #expect(loaded.items[1].representations[0].readData() == url)

        // The full-content hash must be stable across persist → load.
        let rehash = RecordHash.compute(items: loaded.items)
        #expect(rehash == record.recordHash)
    }

    @Test func largeRepresentationIsStoredLazilyOnDisk() throws {
        let (store, dir) = makeStore()
        var big = Data(count: 128 * 1024)
        for i in 0..<big.count { big[i] = UInt8(i % 251) }
        let record = makeRecord([
            PasteboardItem(ordinal: 0, representations: [rep("public.png", big)]),
        ], kind: .image)

        #expect(store.insertRecord(record))

        // Re-open the same directory with a fresh store — data must come
        // from the blob file, not from SQLite inline storage.
        let reopened = ClipboardStore(directory: dir)
        let loaded = try #require(reopened.loadRecord(id: 1))
        let storage = loaded.items[0].representations[0].storage
        guard case .storedFile = storage else {
            Issue.record("expected .storedFile for large representation, got \(storage)")
            return
        }
        #expect(loaded.items[0].representations[0].readData() == big)
        #expect(RecordHash.compute(items: loaded.items) == record.recordHash)
    }

    @Test func truncatedRepresentationKeepsMetadataOnly() throws {
        let (store, _) = makeStore()
        let truncated = PasteboardRepresentation(
            ordinal: 0, uti: "public.png", byteCount: 999_999,
            sha256: "x", storage: .notStored
        )
        let record = makeRecord([
            PasteboardItem(ordinal: 0, representations: [
                rep("public.utf8-plain-text", Data("kept".utf8)),
                truncated,
            ]),
        ], kind: .text, searchText: "kept")

        #expect(store.insertRecord(record))
        let loaded = try #require(store.loadRecord(id: 1))
        let reps = loaded.items[0].representations
        #expect(reps.count == 2)
        #expect(reps[0].isRewritable)
        #expect(!reps[1].isRewritable)
        #expect(reps[1].byteCount == 999_999)
        #expect(reps[1].readData() == nil)
    }

    @Test func dedupByFullContentHash() {
        let (store, _) = makeStore()
        let record = makeRecord([
            PasteboardItem(ordinal: 0, representations: [rep("public.utf8-plain-text", Data("dup".utf8))]),
        ], kind: .text, searchText: "dup")

        #expect(store.insertRecord(record))
        #expect(!store.insertRecord(record))
        #expect(store.items.count == 1)

        // A different record still inserts.
        let other = makeRecord([
            PasteboardItem(ordinal: 0, representations: [rep("public.utf8-plain-text", Data("other".utf8))]),
        ], kind: .text, searchText: "other")
        #expect(store.insertRecord(other))
        #expect(store.items.count == 2)
    }

    @Test func deferredRepresentationSurvivesStorage() throws {
        let (store, dir) = makeStore()
        let deferred = PasteboardRepresentation(
            ordinal: 1, uti: "com.example.promised", byteCount: 0,
            sha256: "", storage: .deferred
        )
        let record = makeRecord([
            PasteboardItem(ordinal: 0, representations: [
                rep("public.utf8-plain-text", Data("hello".utf8)),
                deferred,
            ]),
        ], kind: .text, searchText: "hello")

        #expect(store.insertRecord(record))
        let reopened = ClipboardStore(directory: dir)
        let loaded = try #require(reopened.loadRecord(id: 1))
        let reps = loaded.items[0].representations
        #expect(reps.count == 2)
        #expect(!reps[1].isRewritable)
        #expect(reps[1].readData() == nil)
        #expect(reps[1].uti == "com.example.promised")
    }

    @Test func failedInsertLeavesNoOrphanBlobFiles() throws {
        // Review M5: blob files are written inside the insert transaction.
        // If a later step fails and the transaction rolls back, the files
        // written so far must be cleaned up — no unreferenced blobs.
        let (store, dir) = makeStore()
        let blobsDir = dir.appendingPathComponent("blobs")
        try FileManager.default.createDirectory(at: blobsDir, withIntermediateDirectories: true)

        var big1 = Data(count: 200 * 1024)
        for i in 0..<big1.count { big1[i] = UInt8(i % 251) }
        var big2 = Data(count: 200 * 1024)
        for i in 0..<big2.count { big2[i] = UInt8((i + 3) % 251) }

        let rep1 = rep("public.png", big1)
        let rep2 = rep("public.tiff", big2, ordinal: 1)

        // Sabotage the second blob's destination: a DIRECTORY at the exact
        // path makes the atomic file write fail after the first blob landed.
        let sha2 = String(rep2.sha256.prefix(16))
        let blocker = blobsDir.appendingPathComponent("1-1-1-\(sha2).bin")
        try FileManager.default.createDirectory(at: blocker, withIntermediateDirectories: true)

        let record = makeRecord([
            PasteboardItem(ordinal: 0, representations: [rep1, rep2]),
        ], kind: .image)

        #expect(!store.insertRecord(record))

        // Only the blocker directory remains — no orphan blob from rep1.
        let leftovers = try FileManager.default.contentsOfDirectory(atPath: blobsDir.path)
        #expect(leftovers == ["1-1-1-\(sha2).bin"])
    }

    @Test func clearDeletesDatabaseBackupsToo() throws {
        // Privacy (产品 2026-11-17): backups contain the same history.
        let (store, dir) = makeStore()
        #expect(store.insertRecord(makeRecord([
            PasteboardItem(ordinal: 0, representations: [rep("public.utf8-plain-text", Data("gone soon".utf8))]),
        ])))
        for name in ["clipboard.db.backup-20260101-000000-schema",
                     "clipboard.db.backup-20260101-000001-legacy",
                     "keep-me.txt"] {
            try Data("old".utf8).write(to: dir.appendingPathComponent(name))
        }

        store.clear()

        let names = try FileManager.default.contentsOfDirectory(atPath: dir.path)
        #expect(!names.contains { $0.hasPrefix("clipboard.db.backup-") },
               "clear must delete database backups")
        #expect(names.contains("keep-me.txt"), "unrelated files stay")
        #expect(store.items.isEmpty)
    }

    @Test func itemBoundariesParticipateInHash() {
        // Two single-rep items must hash differently from one two-rep item,
        // so dedup never merges distinct pasteboard structures.
        let twoItems = [
            [("public.utf8-plain-text", Data("a".utf8))],
            [("public.utf8-plain-text", Data("b".utf8))],
        ]
        let oneItem = [[
            ("public.utf8-plain-text", Data("a".utf8)),
            ("public.utf8-plain-text", Data("b".utf8)),
        ]]
        #expect(RecordHash.compute(items: twoItems) != RecordHash.compute(items: oneItem))
    }
}
