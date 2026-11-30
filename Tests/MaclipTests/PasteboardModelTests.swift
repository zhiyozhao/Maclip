import Foundation
import Testing
@testable import Maclip

@Suite struct PasteboardModelTests {

    private func rep(_ uti: String, _ data: Data, ordinal: Int = 0) -> PasteboardRepresentation {
        PasteboardRepresentation(
            ordinal: ordinal, uti: uti,
            byteCount: data.count,
            sha256: "unused",
            storage: .stored(data)
        )
    }

    private func item(_ reps: [PasteboardRepresentation], ordinal: Int = 0) -> PasteboardItem {
        PasteboardItem(ordinal: ordinal, representations: reps)
    }

    @Test func hashDigestIsPinned() {
        // Pins the versioned algorithm: the incremental (streaming) hash
        // must stay byte-identical to the original buffered form — existing
        // history dedup depends on it.
        #expect(
            RecordHash.compute(items: [[("public.utf8-plain-text", Data("hello".utf8))]])
                == "0a0c85669002307ce4d16e71004ce486ee0a80b117e3ab781aac22f031ec997e"
        )
    }

    @Test func hashIsDeterministic() {
        let items = [[("public.utf8-plain-text", Data("hello".utf8))]]
        #expect(RecordHash.compute(items: items) == RecordHash.compute(items: items))
    }

    @Test func hashDiffersOnContent() {
        let a = [[("public.utf8-plain-text", Data("hello".utf8))]]
        let b = [[("public.utf8-plain-text", Data("hellp".utf8))]]
        #expect(RecordHash.compute(items: a) != RecordHash.compute(items: b))
    }

    @Test func hashDiffersOnItemOrder() {
        let a = [
            [("public.utf8-plain-text", Data("one".utf8))],
            [("public.utf8-plain-text", Data("two".utf8))],
        ]
        let b = [
            [("public.utf8-plain-text", Data("two".utf8))],
            [("public.utf8-plain-text", Data("one".utf8))],
        ]
        #expect(RecordHash.compute(items: a) != RecordHash.compute(items: b))
    }

    @Test func hashDiffersOnRepresentationOrder() {
        let a = [[
            ("public.rtf", Data("r".utf8)),
            ("public.utf8-plain-text", Data("t".utf8)),
        ]]
        let b = [[
            ("public.utf8-plain-text", Data("t".utf8)),
            ("public.rtf", Data("r".utf8)),
        ]]
        #expect(RecordHash.compute(items: a) != RecordHash.compute(items: b))
    }

    @Test func hashIgnoresUTIConcatenationAmbiguity() {
        // ("ab","cd") vs ("abc","d") must not collide — lengths are encoded.
        let a = [[("ab", Data("cd".utf8))]]
        let b = [[("abc", Data("d".utf8))]]
        #expect(RecordHash.compute(items: a) != RecordHash.compute(items: b))
    }

    @Test func hashIgnoresItemBoundariesAmbiguity() {
        // Two items with one rep each vs one item with two reps.
        let a = [
            [("x", Data("1".utf8))],
            [("x", Data("2".utf8))],
        ]
        let b = [[
            ("x", Data("1".utf8)),
            ("x", Data("2".utf8)),
        ]]
        #expect(RecordHash.compute(items: a) != RecordHash.compute(items: b))
    }

    @Test func modeledHashMatchesRawHash() {
        let raw = [[("public.utf8-plain-text", Data("hello".utf8))]]
        let modeled = [item([rep("public.utf8-plain-text", Data("hello".utf8))])]
        #expect(RecordHash.compute(items: modeled) == RecordHash.compute(items: raw))
    }

    @Test func modeledHashSkipsTruncatedRepresentations() {
        // Truncated reps are never written back, so the "what was written"
        // hash must be computed without them.
        let modeled = [item([
            rep("public.utf8-plain-text", Data("hello".utf8)),
            PasteboardRepresentation(
                ordinal: 1, uti: "public.rtf", byteCount: 999,
                sha256: "x", storage: .notStored
            ),
        ])]
        let expected = RecordHash.compute(items: [[("public.utf8-plain-text", Data("hello".utf8))]])
        #expect(RecordHash.compute(items: modeled) == expected)
    }

    @Test func truncatedRepresentationIsNotRewritable() {
        let truncated = PasteboardRepresentation(
            ordinal: 0, uti: "public.png", byteCount: 10,
            sha256: "x", storage: .notStored
        )
        #expect(!truncated.isRewritable)
        #expect(truncated.readData() == nil)
        let stored = rep("public.png", Data([1, 2, 3]))
        #expect(stored.isRewritable)
        #expect(stored.readData() == Data([1, 2, 3]))
    }
}
