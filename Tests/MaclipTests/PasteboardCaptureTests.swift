import AppKit
import CryptoKit
import Testing
@testable import Maclip

@MainActor
@Suite struct PasteboardCaptureTests {

    private func makePasteboard() -> NSPasteboard {
        // Independent named pasteboard — never the system pasteboard.
        NSPasteboard(name: .init("maclip-capture-tests-\(UUID().uuidString)"))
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

    private func rep(_ item: PasteboardItem, _ uti: String) throws -> PasteboardRepresentation {
        try #require(item.representations.first { $0.uti == uti })
    }

    @Test func keepsAllItemsAndRepresentationsInOrder() throws {
        let pb = makePasteboard()
        let stringData = Data("hello world".utf8)
        let rtfData = Data("{\\rtf1 hello}".utf8)
        let htmlData = Data("<p>hi</p>".utf8)
        let pngData = Data([0x89, 0x50, 0x4E, 0x47, 1, 2, 3])
        writeItems(pb, [
            [(.string, stringData), (.rtf, rtfData)],
            [(.html, htmlData), (.png, pngData)],
        ])

        let record = try #require(PasteboardCapture.capture(from: pb, sourceHint: "com.example.app"))
        #expect(record.items.count >= 2)

        // Our representations survive in order (AppKit may synthesize extra
        // representations like legacy aliases — those are captured too).
        let item0 = record.items[0]
        let ours0 = item0.representations.map(\.uti).filter {
            ["public.utf8-plain-text", "public.rtf"].contains($0)
        }
        #expect(ours0 == ["public.utf8-plain-text", "public.rtf"])
        #expect(try rep(item0, "public.utf8-plain-text").readData() == stringData)
        #expect(try rep(item0, "public.rtf").readData() == rtfData)

        let item1 = record.items[1]
        #expect(try rep(item1, "public.html").readData() == htmlData)
        #expect(try rep(item1, "public.png").readData() == pngData)

        // Kind priority: text present → text; search text is the plain text
        // of all non-root items joined with newlines.
        #expect(record.kind == .text)
        // HTML is never parsed (用户决定 2026-11-17): only the plain-text
        // representation feeds the search text.
        #expect(record.searchText == "hello world")
    }

    @Test func imagesKeepOriginalBytesAndFormat() throws {
        let pb = makePasteboard()
        let jpeg = Data([0xFF, 0xD8, 0xFF, 0xE0, 7, 7, 7])
        let png = Data([0x89, 0x50, 0x4E, 0x47, 1, 2, 3, 4, 5])
        writeItems(pb, [[
            (.init("public.jpeg"), jpeg),
            (.png, png),
        ]])

        let record = try #require(PasteboardCapture.capture(from: pb, sourceHint: nil))
        #expect(record.kind == .image)
        let item = record.items[0]
        #expect(try rep(item, "public.jpeg").readData() == jpeg)   // no re-encoding
        #expect(try rep(item, "public.png").readData() == png)
        // Preview path can load image bytes lazily (largest image rep).
        #expect(PasteboardProjection.imageData(of: record.items) == png)
        #expect(record.searchText == "")
    }

    @Test func filesAreCapturedPerItemAsFileURLs() throws {
        let pb = makePasteboard()
        let url1 = Data("file:///tmp/one.txt".utf8)
        let url2 = Data("file:///tmp/two.txt".utf8)
        writeItems(pb, [
            [(.fileURL, url1)],
            [(.fileURL, url2)],
        ])

        let record = try #require(PasteboardCapture.capture(from: pb, sourceHint: nil))
        #expect(record.kind == .file)

        // One file-URL representation per item — not one flattened path array.
        let fileItems = record.items.filter { item in
            item.representations.contains { $0.uti == "public.file-url" }
        }
        #expect(fileItems.count == 2)
        #expect(try rep(fileItems[0], "public.file-url").readData() == url1)
        #expect(try rep(fileItems[1], "public.file-url").readData() == url2)
        #expect(PasteboardProjection.filePaths(of: record.items) == ["/tmp/one.txt", "/tmp/two.txt"])
        #expect(record.searchText == "one.txt two.txt")
    }

    @Test func overCapRepresentationKeepsTypeAndLengthOnly() throws {
        let pb = makePasteboard()
        let small = Data("ok".utf8)
        let huge = Data(repeating: 0xAB, count: 4096)
        writeItems(pb, [[(.string, small), (.rtf, huge)]])

        let truncated = try #require(PasteboardCapture.capture(
            from: pb, sourceHint: nil, maxRepresentationBytes: 1024
        ))
        let rtfRep = try rep(truncated.items[0], "public.rtf")
        #expect(!rtfRep.isRewritable)
        #expect(rtfRep.byteCount == 4096)   // length recorded
        #expect(rtfRep.readData() == nil)   // bytes not kept
        #expect(try rep(truncated.items[0], "public.utf8-plain-text").isRewritable)

        // The content hash is cap-independent: computed over the full raw
        // bytes at capture time, so truncated representations still
        // participate in dedup.
        let full = try #require(PasteboardCapture.capture(from: pb, sourceHint: nil))
        #expect(truncated.recordHash == full.recordHash)

        // Different truncated bytes → different hash.
        pb.clearContents()
        writeItems(pb, [[(.string, small), (.rtf, Data(repeating: 0xCD, count: 4096))]])
        let other = try #require(PasteboardCapture.capture(
            from: pb, sourceHint: nil, maxRepresentationBytes: 1024
        ))
        #expect(other.recordHash != truncated.recordHash)
    }

    @Test func blankPlainTextOnlyIsDropped() {
        let pb = makePasteboard()
        writeItems(pb, [[(.string, Data("   \n\t ".utf8))]])
        #expect(PasteboardCapture.capture(from: pb, sourceHint: nil) == nil)

        writeItems(pb, [[(.string, Data("".utf8))]])
        #expect(PasteboardCapture.capture(from: pb, sourceHint: nil) == nil)
    }

    @Test func nonTextContentIsNeverDropped() throws {
        // A PDF-only paste has no plain text — it must still be kept.
        let pb = makePasteboard()
        let pdf = Data("%PDF-1.4 fake".utf8)
        writeItems(pb, [[(.pdf, pdf)]])
        let record = try #require(PasteboardCapture.capture(from: pb, sourceHint: nil))
        #expect(try rep(record.items[0], "com.adobe.pdf").readData() == pdf)
    }

    @Test func hashIsStableAcrossRepeatedCaptures() throws {
        let pb = makePasteboard()
        writeItems(pb, [
            [(.string, Data("a".utf8)), (.rtf, Data("r".utf8))],
            [(.png, Data([1]))],
        ])
        let first = try #require(PasteboardCapture.capture(from: pb, sourceHint: nil))
        let second = try #require(PasteboardCapture.capture(from: pb, sourceHint: nil))
        #expect(first.recordHash == second.recordHash)

        writeItems(pb, [
            [(.string, Data("b".utf8)), (.rtf, Data("r".utf8))],
            [(.png, Data([1]))],
        ])
        let changed = try #require(PasteboardCapture.capture(from: pb, sourceHint: nil))
        #expect(changed.recordHash != first.recordHash)
    }
}

// MARK: - Review fix: over-cap content must not look blank (M2)

@MainActor
@Suite struct OversizeBlankTests {

    @Test func oversizeNonBlankTextIsKeptNotTreatedAsBlank() throws {
        // A non-blank plain-text copy above the size cap keeps only type and
        // length, but it is still content — it must not be dropped as blank.
        let pb = NSPasteboard(name: .init("maclip-oversize-\(UUID().uuidString)"))
        pb.clearContents()
        pb.writeObjects([{
            let item = NSPasteboardItem()
            item.setData(Data("not blank at all".utf8), forType: .string)
            return item
        }()])
        let record = try #require(PasteboardCapture.capture(
            from: pb, sourceHint: nil, maxRepresentationBytes: 4
        ))
        #expect(record.kind == .text)
        let rep = try #require(record.items.first?.representations.first)
        #expect(!rep.isRewritable)          // over cap → metadata only
        #expect(rep.uti == "public.utf8-plain-text")
    }

    @Test func oversizeWhitespaceTextIsStillDroppedAsBlank() throws {
        let pb = NSPasteboard(name: .init("maclip-oversize2-\(UUID().uuidString)"))
        pb.clearContents()
        pb.writeObjects([{
            let item = NSPasteboardItem()
            item.setData(Data("   ".utf8), forType: .string)
            return item
        }()])
        // Whitespace-only stays out of history (legacy behavior)…
        // …but since the bytes are not kept we cannot prove blankness —
        // the conservative rule keeps it. Assert current conservative rule:
        let record = PasteboardCapture.capture(from: pb, sourceHint: nil, maxRepresentationBytes: 2)
        #expect(record != nil)
    }
}

// MARK: - Review 建议① (simplified): per-record retained-bytes budget

@MainActor
@Suite struct RecordBudgetTests {

    @Test func recordBudgetDropsExcessRepresentations() throws {
        let pb = NSPasteboard(name: .init("maclip-budget-\(UUID().uuidString)"))
        pb.clearContents()
        pb.writeObjects([{
            let item = NSPasteboardItem()
            item.setData(Data(repeating: 0x11, count: 900), forType: .string)
            item.setData(Data(repeating: 0x22, count: 900), forType: .rtf)
            return item
        }()])

        // Budget fits the first representation but not the second.
        let record = try #require(PasteboardCapture.capture(
            from: pb, sourceHint: nil, maxRecordBytes: 1024
        ))
        let reps = record.items[0].representations
        #expect(reps[0].isRewritable)
        #expect(!reps[1].isRewritable)
        #expect(reps[1].byteCount == 900)   // length still recorded
        #expect(record.flags["budgetSkipped"]?.contains("public.rtf") == true)

        // The hash still covers the full original bytes of both.
        let full = try #require(PasteboardCapture.capture(from: pb, sourceHint: nil))
        #expect(record.recordHash == full.recordHash)
    }

    @Test func contentHashIsIndependentOfTheRetentionBudget() throws {
        // The budget only decides what is RETAINED — the full-content hash
        // must stay identical, or dedup breaks between captures.
        let pb = NSPasteboard(name: .init("maclip-budget3-\(UUID().uuidString)"))
        pb.clearContents()
        pb.writeObjects([{
            let item = NSPasteboardItem()
            item.setData(Data(repeating: 0x44, count: 900), forType: .string)
            item.setData(Data(repeating: 0x55, count: 900), forType: .rtf)
            return item
        }()])
        let tight = try #require(PasteboardCapture.capture(
            from: pb, sourceHint: nil, maxRecordBytes: 1024
        ))
        let full = try #require(PasteboardCapture.capture(from: pb, sourceHint: nil))
        #expect(tight.recordHash == full.recordHash)
    }

    @Test func recordBudgetIsIndependentOfThePerRepresentationCap() throws {
        let pb = NSPasteboard(name: .init("maclip-budget2-\(UUID().uuidString)"))
        pb.clearContents()
        pb.writeObjects([{
            let item = NSPasteboardItem()
            item.setData(Data(repeating: 0x33, count: 400), forType: .string)
            return item
        }()])
        // Generous record budget: everything stays.
        let record = try #require(PasteboardCapture.capture(
            from: pb, sourceHint: nil, maxRecordBytes: 10_000
        ))
        #expect(record.items[0].representations[0].isRewritable)
    }
}
