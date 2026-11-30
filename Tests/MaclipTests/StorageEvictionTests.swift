import Foundation
import CryptoKit
import Testing
@testable import Maclip

@MainActor
@Suite(.serialized)
struct StorageEvictionTests {
    private func makeStore() -> (ClipboardStore, URL) {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("maclip-eviction-tests-\(UUID().uuidString)")
        return (ClipboardStore(directory: dir), dir)
    }

    private func bytes(_ count: Int, seed: UInt8) -> Data {
        var data = Data(repeating: seed, count: count)
        if count > 1 { data[count - 1] = seed &+ 1 }
        return data
    }

    private func representation(_ uti: String, data: Data) -> PasteboardRepresentation {
        PasteboardRepresentation(
            ordinal: 0, uti: uti, byteCount: data.count,
            sha256: SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined(),
            storage: .stored(data)
        )
    }

    private func record(_ text: String, at date: Date, image: Data? = nil) -> PasteboardRecord {
        let data = image ?? Data(text.utf8)
        let uti = image == nil ? "public.utf8-plain-text" : "public.tiff"
        let item = PasteboardItem(ordinal: 0, representations: [representation(uti, data: data)])
        return PasteboardRecord(
            capturedAt: date, changeCount: nil, sourceBundleID: "com.test.source",
            sourceMarker: nil, flags: [:], recordHash: RecordHash.compute(items: [[(uti, data)]]),
            kind: image == nil ? .text : .image, previewText: image == nil ? text : nil,
            searchText: text, totalBytes: data.count, items: [item]
        )
    }

    private func withMaxMB<T>(_ maxMB: Int, _ body: () -> T) -> T {
        let old = AppPreferences.defaults.object(forKey: "maxStorageMB")
        AppPreferences.defaults.set(maxMB, forKey: "maxStorageMB")
        defer {
            if let old { AppPreferences.defaults.set(old, forKey: "maxStorageMB") }
            else { AppPreferences.defaults.removeObject(forKey: "maxStorageMB") }
        }
        return body()
    }

    @Test func largeImagesDoNotEvictSmallTextRecords() {
        withMaxMB(100) {
            let (store, _) = makeStore()
            let base = Date(timeIntervalSince1970: 1_700_000_000)
            for index in 0..<600 {
                #expect(store.insertRecord(record("text-\(index)", at: base.addingTimeInterval(Double(index)))))
            }
            let imageSize = 22 * 1024 * 1024
            for index in 0..<20 {
                #expect(store.insertRecord(record("image-\(index)", at: base.addingTimeInterval(10_000 + Double(index)), image: bytes(imageSize, seed: UInt8(index)))) )
            }
            #expect(store.items.filter { $0.searchableText.hasPrefix("text-") }.count == 600)
        }
    }

    @Test func evictionRemovesOldestBlobRecordsOnly() {
        withMaxMB(30) {
            let (store, _) = makeStore()
            let base = Date(timeIntervalSince1970: 1_700_000_000)
            #expect(store.insertRecord(record("keep text", at: base)))
            for index in 0..<3 {
                #expect(store.insertRecord(record("image-\(index)", at: base.addingTimeInterval(Double(index + 1)), image: bytes(12 * 1024 * 1024, seed: UInt8(index + 1)))))
            }
            #expect(store.items.contains { $0.type == .text })
            #expect(store.items.filter { $0.type == .image }.count == 2)
            #expect(store.items.contains { $0.type == .image && $0.timestamp == base.addingTimeInterval(2) })
            #expect(store.items.contains { $0.type == .image && $0.timestamp == base.addingTimeInterval(3) })
        }
    }

    @Test func singleOversizedRecordIsRetained() {
        withMaxMB(10) {
            let (store, _) = makeStore()
            #expect(store.insertRecord(record("huge", at: Date(), image: bytes(22 * 1024 * 1024, seed: 99))))
            #expect(store.items.count == 1)
            #expect(store.items.first?.type == .image)
        }
    }

    @Test func loweringLimitEvictsOldestBlobOnNextInsert() {
        withMaxMB(100) {
            let (store, _) = makeStore()
            let base = Date(timeIntervalSince1970: 1_700_000_000)
            #expect(store.insertRecord(record("old", at: base, image: bytes(8 * 1024 * 1024, seed: 1))))
            #expect(store.insertRecord(record("new", at: base.addingTimeInterval(1), image: bytes(8 * 1024 * 1024, seed: 2))))
            AppPreferences.defaults.set(10, forKey: "maxStorageMB")
            #expect(store.insertRecord(record("trigger", at: base.addingTimeInterval(2), image: bytes(1 * 1024 * 1024, seed: 3))))
            #expect(!store.items.contains { $0.timestamp == base })
            #expect(store.items.contains { $0.timestamp == base.addingTimeInterval(1) })
            #expect(store.items.contains { $0.timestamp == base.addingTimeInterval(2) })
        }
    }
}
