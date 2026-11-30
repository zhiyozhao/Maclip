import AppKit
import Testing
@testable import Maclip

/// Review M3: a record that cannot be written back must leave the user's
/// current pasteboard completely untouched — and say why.
@MainActor
@Suite struct WriteRefusalTests {

    private func makePasteboard() -> NSPasteboard {
        NSPasteboard(name: .init("maclip-refusal-tests-\(UUID().uuidString)"))
    }

    private func rep(_ uti: String, _ data: Data, ordinal: Int = 0) -> PasteboardRepresentation {
        PasteboardRepresentation(
            ordinal: ordinal, uti: uti, byteCount: data.count,
            sha256: "x", storage: .stored(data)
        )
    }

    private func truncatedRep(_ uti: String, bytes: Int) -> PasteboardRepresentation {
        PasteboardRepresentation(
            ordinal: 0, uti: uti, byteCount: bytes,
            sha256: "x", storage: .notStored
        )
    }

    private func deferredRep(_ uti: String) -> PasteboardRepresentation {
        PasteboardRepresentation(
            ordinal: 0, uti: uti, byteCount: 0,
            sha256: "", storage: .deferred
        )
    }

    private func record(_ items: [PasteboardItem]) -> PasteboardRecord {
        PasteboardRecord(
            capturedAt: Date(), changeCount: 1,
            sourceBundleID: nil, sourceMarker: nil,
            flags: [:], recordHash: "test-hash",
            kind: .text, previewText: nil, searchText: "",
            totalBytes: 0, items: items
        )
    }

    @Test func truncatedOnlyRecordDoesNotTouchThePasteboard() {
        let pb = makePasteboard()
        pb.clearContents()
        pb.setString("user's current clipboard", forType: .string)
        let before = pb.changeCount

        let record = record([
            PasteboardItem(ordinal: 0, representations: [
                truncatedRep("public.rtf", bytes: 80_000_000),
            ]),
        ])
        _ = PasteboardWriter.write(record, to: pb)

        // The user's clipboard must be exactly as it was.
        #expect(pb.string(forType: .string) == "user's current clipboard")
        #expect(pb.changeCount == before)
    }

    @Test func deferredOnlyRecordDoesNotTouchThePasteboard() {
        let pb = makePasteboard()
        pb.clearContents()
        pb.setString("keep me", forType: .string)
        let before = pb.changeCount

        let record = record([
            PasteboardItem(ordinal: 0, representations: [deferredRep("com.example.promised")]),
        ])
        _ = PasteboardWriter.write(record, to: pb)

        #expect(pb.string(forType: .string) == "keep me")
        #expect(pb.changeCount == before)
    }

    @Test func emptyRecordDoesNotTouchThePasteboard() {
        let pb = makePasteboard()
        pb.clearContents()
        pb.setString("keep me too", forType: .string)
        let before = pb.changeCount

        _ = PasteboardWriter.write(record([]), to: pb)
        #expect(pb.string(forType: .string) == "keep me too")
        #expect(pb.changeCount == before)
    }

    @Test func mixedRecordWritesStoredPartAndReportsOmittedTypes() throws {
        let pb = makePasteboard()
        pb.clearContents()

        let record = record([
            PasteboardItem(ordinal: 0, representations: [
                rep("public.utf8-plain-text", Data("pasteable".utf8)),
                truncatedRep("public.rtf", bytes: 80_000_000),
                deferredRep("com.example.promised"),
            ]),
        ])
        let outcome = try #require(PasteboardWriter.write(record, to: pb))

        #expect(pb.string(forType: .string) == "pasteable")
        #expect(outcome.hash != nil)
        #expect(outcome.omittedTypes.sorted() == ["com.example.promised", "public.rtf"])
    }

    @Test func fullyStoredRecordReportsNoOmissions() throws {
        let pb = makePasteboard()
        pb.clearContents()
        let record = record([
            PasteboardItem(ordinal: 0, representations: [
                rep("public.utf8-plain-text", Data("all good".utf8)),
            ]),
        ])
        let outcome = try #require(PasteboardWriter.write(record, to: pb))
        #expect(outcome.hash != nil)
        #expect(outcome.omittedTypes.isEmpty)
    }
}
