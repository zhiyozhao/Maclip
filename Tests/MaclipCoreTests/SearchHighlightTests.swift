import Foundation
import Testing
import MaclipCore

@Suite struct SearchHighlightTests {
    @Test func fzfPositionsAndMultipleTermsBecomeRanges() {
        let one = SearchHighlight.ranges(in: "hello world", query: "hlo")
        #expect(one.count == 3)
        #expect(one.allSatisfy { $0.length == 1 })

        let many = SearchHighlight.ranges(in: "hello world", query: "hello world")
        #expect(many.count >= 2)
        #expect(many.contains(NSRange(location: 0, length: 5)))
        #expect(many.contains(NSRange(location: 6, length: 5)))
    }

    @Test func exactAndNegatedTermsFollowSearchSemantics() {
        #expect(SearchHighlight.ranges(in: "alpha alpha", query: "'alpha") == [NSRange(location: 0, length: 5)])
        #expect(SearchHighlight.ranges(in: "alpha", query: "!alpha").isEmpty)
    }

    @Test func pinyinPositionsMapToOriginalChineseCharacters() {
        let ranges = SearchHighlight.ranges(in: "备忘录", query: "bwl")
        #expect(ranges == [NSRange(location: 0, length: 3)])
        let mixed = SearchHighlight.ranges(in: "Meeting 备忘录", query: "meeting bwl")
        #expect(mixed.contains(NSRange(location: 0, length: 7)))
        #expect(mixed.contains(NSRange(location: 8, length: 3)))
    }

    @Test func lateFzfHitHasAStableRangeForRowReveal() {
        let text = String(repeating: "prefix ", count: 10) + "record 0"
        let ranges = SearchHighlight.ranges(in: text, query: "record")
        let ns = text as NSString
        #expect(ranges.contains { $0.location > 60 && ns.substring(with: $0) == "record" })
    }
}
