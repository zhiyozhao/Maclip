import AppKit
import Testing
@testable import Maclip

@MainActor
@Suite struct WriteBackTests {

    private func makePasteboard() -> NSPasteboard {
        NSPasteboard(name: .init("maclip-writeback-tests-\(UUID().uuidString)"))
    }

    private func writeItems(_ pb: NSPasteboard, _ items: [[(NSPasteboard.PasteboardType, Data)]]) {
        pb.clearContents()
        let objects = items.map { reps -> NSPasteboardItem in
            let item = NSPasteboardItem()
            for (type, data) in reps {
                item.setData(data, forType: type)
            }
            return item
        }
        pb.writeObjects(objects)
    }

    /// Capture → write to a fresh pasteboard → capture again, then require
    /// both captures to be identical (items, representations, raw bytes).
    private func assertExactRoundTrip(
        _ record: PasteboardRecord, to pb: NSPasteboard,
        sourceHint: String? = nil
    ) throws {
        let writtenHash = try #require(PasteboardWriter.write(record, to: pb)?.hash)
        let recapture = try #require(
            PasteboardCapture.capture(from: pb, sourceHint: sourceHint)
        )
        #expect(recapture.recordHash == record.recordHash)
        #expect(recapture.recordHash == writtenHash,
                "self-write hash must equal the re-capture hash")
        #expect(recapture.items.count == record.items.count)
        for (a, b) in zip(recapture.items, record.items) {
            #expect(a.representations.map(\.uti) == b.representations.map(\.uti))
            for (ra, rb) in zip(a.representations, b.representations) {
                #expect(ra.readData() == rb.readData(),
                        "bytes for \(ra.uti) must round-trip exactly")
            }
        }
    }

    @Test func multiItemMultiRepresentationRoundTripsExactly() throws {
        let src = makePasteboard()
        writeItems(src, [
            [(.string, Data("hello world".utf8)), (.rtf, Data("{\\rtf1 hello}".utf8))],
            [(.html, Data("<p>hi</p>".utf8)), (.png, Data([0x89, 0x50, 0x4E, 0x47, 1, 2, 3]))],
            [(.fileURL, Data("file:///tmp/one.txt".utf8))],
        ])
        let record = try #require(PasteboardCapture.capture(from: src, sourceHint: "com.example"))
        #expect(record.items.count >= 3)

        try assertExactRoundTrip(record, to: makePasteboard())
    }

    @Test func originalFormatsSurviveWriteBack() throws {
        // JPEG/PNG/PDF/RTF stay in their original bytes and UTIs.
        let src = makePasteboard()
        writeItems(src, [[
            (.init("public.jpeg"), Data([0xFF, 0xD8, 1, 2])),
            (.pdf, Data("%PDF-1.4 x".utf8)),
        ]])
        let record = try #require(PasteboardCapture.capture(from: src, sourceHint: nil))
        try assertExactRoundTrip(record, to: makePasteboard())
    }

    @Test func rootDeclarationsAreRecordedNotIgnored() throws {
        // Review M1: a root-level declaration is content — it is captured
        // (deferred when data-less, flagged) instead of silently dropped.
        let src = makePasteboard()
        writeItems(src, [[(.string, Data("hello".utf8))]])
        let plain = try #require(PasteboardCapture.capture(from: src, sourceHint: nil))

        src.addTypes([.init("com.example.RootOnly")], owner: nil)
        let withRoot = try #require(PasteboardCapture.capture(from: src, sourceHint: nil))
        #expect(withRoot.recordHash != plain.recordHash)
        #expect(withRoot.flags["deferred"] != nil)

        // AppKit's derived alias layer is NOT content — regenerated on every
        // write, excluded from the model, so it must not affect the hash.
        let aliasOnly = makePasteboard()
        writeItems(aliasOnly, [[(.string, Data("hello".utf8))]])
        let second = try #require(PasteboardCapture.capture(from: aliasOnly, sourceHint: nil))
        #expect(second.recordHash == plain.recordHash)

        // Item content still round-trips exactly through the writer.
        try assertExactRoundTrip(plain, to: makePasteboard())
    }

    @Test func sourceMarkerIsRestoredAndIgnoredByHash() throws {
        let src = makePasteboard()
        do {
            let item = NSPasteboardItem()
            item.setData(Data("hello".utf8), forType: .string)
            item.setData(Data("com.example.origin".utf8), forType: PasteboardCapture.sourceMarkerType)
            src.clearContents()
            src.writeObjects([item])
        }
        let record = try #require(PasteboardCapture.capture(from: src, sourceHint: "com.frontmost"))

        let dst = makePasteboard()
        let writtenHash = try #require(PasteboardWriter.write(record, to: dst)?.hash)
        #expect(dst.data(forType: PasteboardCapture.sourceMarkerType)
                == Data("com.example.origin".utf8))

        let recapture = try #require(PasteboardCapture.capture(from: dst, sourceHint: "com.frontmost"))
        #expect(recapture.sourceMarker == "com.example.origin")
        #expect(recapture.recordHash == writtenHash)
        #expect(recapture.recordHash == record.recordHash)
    }

    @Test func truncatedRepresentationsAreOmittedButTheRestRestores() throws {
        let src = makePasteboard()
        writeItems(src, [[
            (.string, Data("keep me".utf8)),
            (.rtf, Data(repeating: 0xEE, count: 2048)),
        ]])
        let record = try #require(PasteboardCapture.capture(
            from: src, sourceHint: nil, maxRepresentationBytes: 1024
        ))
        #expect(record.items[0].representations.contains { !$0.isRewritable })

        let dst = makePasteboard()
        let writtenHash = try #require(PasteboardWriter.write(record, to: dst)?.hash)
        let recapture = try #require(PasteboardCapture.capture(from: dst, sourceHint: nil))
        // Everything rewritable is restored byte-exact; the truncated rep is
        // gone (it cannot be rewritten) and the write hash accounts for that.
        #expect(recapture.recordHash == writtenHash)
        #expect(recapture.searchText == record.searchText)
        let rtf = recapture.items[0].representations.first { $0.uti == "public.rtf" }
        #expect(rtf == nil)
        let text = try #require(recapture.items[0].representations.first { $0.uti == "public.utf8-plain-text" })
        #expect(text.readData() == Data("keep me".utf8))
    }

    @Test func selfWriteDetectionMatchesStoreDedup() throws {
        // End-to-end: write back → re-capture (as the monitor would) → the
        // store's full-hash dedup rejects the self-bump as a new record.
        let src = makePasteboard()
        writeItems(src, [[(.string, Data("paste me".utf8)), (.rtf, Data("{\\rtf1}".utf8))]])
        let record = try #require(PasteboardCapture.capture(from: src, sourceHint: nil))

        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("maclip-wb-\(UUID().uuidString)")
        let store = ClipboardStore(directory: dir)
        #expect(store.insertRecord(record))

        let dst = makePasteboard()
        _ = PasteboardWriter.write(record, to: dst)
        let bounce = try #require(PasteboardCapture.capture(from: dst, sourceHint: nil))
        #expect(bounce.recordHash == record.recordHash)
        #expect(!store.insertRecord(bounce))
        #expect(store.items.count == 1)
    }
}
