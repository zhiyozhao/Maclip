import AppKit
import Testing
@testable import Maclip

@MainActor
@Suite struct SourceAttributionTests {

    private func makePasteboard() -> NSPasteboard {
        NSPasteboard(name: .init("maclip-source-tests-\(UUID().uuidString)"))
    }

    @Test func sourceMarkerWinsOverFrontmostHint() throws {
        let pb = makePasteboard()
        pb.clearContents()
        let item = NSPasteboardItem()
        item.setData(Data("hello".utf8), forType: .string)
        item.setData(Data("com.example.origin".utf8), forType: PasteboardCapture.sourceMarkerType)
        pb.writeObjects([item])

        let record = try #require(PasteboardCapture.capture(from: pb, sourceHint: "com.example.frontmost"))
        #expect(record.sourceMarker == "com.example.origin")
        #expect(record.sourceBundleID == "com.example.origin")
    }

    @Test func fallsBackToDetectionTimeFrontmostApp() throws {
        let pb = makePasteboard()
        pb.clearContents()
        let item = NSPasteboardItem()
        item.setData(Data("hello".utf8), forType: .string)
        pb.writeObjects([item])

        let record = try #require(PasteboardCapture.capture(from: pb, sourceHint: "com.example.frontmost"))
        #expect(record.sourceMarker == nil)
        #expect(record.sourceBundleID == "com.example.frontmost")
    }

    @Test func sourceMarkerDoesNotAffectContentHash() throws {
        // The same content copied from two different apps is the same
        // content — dedup must not split it by source.
        let pb = makePasteboard()
        pb.clearContents()
        let plain = NSPasteboardItem()
        plain.setData(Data("hello".utf8), forType: .string)
        pb.writeObjects([plain])
        let withoutMarker = try #require(PasteboardCapture.capture(from: pb, sourceHint: "com.a"))

        pb.clearContents()
        let marked = NSPasteboardItem()
        marked.setData(Data("hello".utf8), forType: .string)
        marked.setData(Data("com.b".utf8), forType: PasteboardCapture.sourceMarkerType)
        pb.writeObjects([marked])
        let withMarker = try #require(PasteboardCapture.capture(from: pb, sourceHint: "com.a"))

        #expect(withMarker.sourceMarker == "com.b")
        #expect(withMarker.recordHash == withoutMarker.recordHash)
    }
}
