import AppKit
import MaclipCore
import Fzfp
import SwiftUI
import Testing
@testable import Maclip

@MainActor @Suite(.serialized) struct FullTextPreviewTests {
    static let fixture = (0..<720).map { index in
        index == 640 ? "late synthetic launch hit" : "line \(index)\tcomplete content"
    }.joined(separator: "\n") + "\nEND OF COMPLETE FIXTURE"

    @Test func previewScrollerTouchesPaneEdgeWhileTextKeepsItsInset() async throws {
        let store = ClipboardStore(directory: FileManager.default.temporaryDirectory
            .appendingPathComponent("maclip-preview-edge-\(UUID().uuidString)"))
        let item = ClipboardItem(id: 9_120_020, timestamp: Date(), type: .text,
                                 textContent: Self.fixture, imageData: nil,
                                 filePaths: [], appSource: nil)
        _ = PreviewPayloadCache.shared.cache(PreviewPayload(kind: .text,
            body: .text(Self.fixture, lines: 721)), for: item.id)
        let host = NSHostingView(rootView: PreviewPane(store: store, item: item))
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 375, height: 391),
                              styleMask: .borderless, backing: .buffered, defer: false)
        window.contentView = host
        defer { window.orderOut(nil) }
        func textScroll(in view: NSView) -> NSScrollView? {
            if let scroll = view as? NSScrollView, scroll.documentView is NSTextView { return scroll }
            return view.subviews.lazy.compactMap { textScroll(in: $0) }.first
        }
        for _ in 0..<100 where textScroll(in: host) == nil {
            try? await Task.sleep(for: .milliseconds(10))
        }
        let scroll = try #require(textScroll(in: host))
        scroll.scrollerStyle = .legacy
        scroll.autohidesScrollers = false
        host.layoutSubtreeIfNeeded()
        scroll.tile()
        let scroller = try #require(scroll.verticalScroller)
        let text = try #require(scroll.documentView as? NSTextView)
        #expect(abs(scroll.convert(scroll.bounds, to: host).maxX - host.bounds.maxX) < 0.5)
        #expect(abs(scroller.convert(scroller.bounds, to: host).maxX - host.bounds.maxX) < 0.5)
        #expect(text.textContainerInset == NSSize(width: 16, height: 16))
    }

    @Test func completePreviewScrollsPastFiveHundredLinesAndToFirstHit() async throws {
        let scroll = PreviewTextBody.makeScrollView()
        scroll.frame = NSRect(x: 0, y: 0, width: 343, height: 320)
        let window = NSWindow(contentRect: scroll.frame, styleMask: .borderless, backing: .buffered, defer: false)
        window.contentView = scroll
        defer { window.orderOut(nil) }
        let coordinator = PreviewTextBody.Coordinator()
        coordinator.update(text: Self.fixture, query: "'launch", scroll: scroll)
        for _ in 0..<50 where coordinator.document == nil { try? await Task.sleep(for: .milliseconds(20)) }
        try? await Task.sleep(for: .milliseconds(50))
        let document = try #require(coordinator.document)
        let view = try #require(scroll.documentView as? NSTextView)
        #expect(view.string == Self.fixture)
        let firstHit = try #require(document.ranges.first)
        #expect(firstHit == (Self.fixture as NSString).range(of: "launch"))
        let manager = try #require(view.layoutManager)
        let container = try #require(view.textContainer)
        let hitGlyph = manager.glyphRange(forCharacterRange: firstHit, actualCharacterRange: nil)
        let rect = manager.boundingRect(forGlyphRange: hitGlyph, in: container)
        #expect(scroll.contentView.bounds.intersects(rect), "first hit is actually in the viewport")
        let color = view.textStorage?.attribute(.foregroundColor, at: document.ranges[0].location, effectiveRange: nil) as? NSColor
        #expect(color?.usingColorSpace(.sRGB) == SearchHighlightColor.orange.usingColorSpace(.sRGB))
        view.scrollRangeToVisible(NSRange(location: view.string.utf16.count - 1, length: 1))
        manager.ensureLayout(for: container)
        let lastGlyph = manager.glyphRange(forCharacterRange: NSRange(location: view.string.utf16.count - 1, length: 1), actualCharacterRange: nil)
        #expect(scroll.contentView.bounds.intersects(manager.boundingRect(forGlyphRange: lastGlyph, in: container)))
        #expect(view.string.hasSuffix("END OF COMPLETE FIXTURE"))
    }

    @Test func fuzzyPreviewPositionsUseTheWholeRecordIncludingCrossLineHits() {
        let text = "late\nunused\nword"
        let document = PreviewTextDocument(text: text, query: "lau")
        #expect(!document.ranges.isEmpty, "fzf matched the document, not an individual line")
        #expect(document.ranges.first?.location == 0)
        #expect(PreviewLoader.lineCount("a\r\nb\rc\nd") == 4)
    }

    @Test func fzfpRandomOptimumDrivesHiddenNativePreviewHighlightAndViewport() async throws {
        var seed: UInt64 = 0x1120_1166
        func random(_ upper: Int) -> Int {
            seed = seed &* 6364136223846793005 &+ 1442695040888963407
            return Int((seed >> 33) % UInt64(upper))
        }
        let examples = [("宣导", "xdao"), ("备忘录", "beiwl"), ("收货", "shhuo"), ("天气", "tqi")]
        let scroll = PreviewTextBody.makeScrollView()
        scroll.frame = NSRect(x: 0, y: 0, width: 343, height: 320)
        let window = NSWindow(contentRect: scroll.frame, styleMask: .borderless, backing: .buffered, defer: false)
        window.contentView = scroll
        defer { window.orderOut(nil) }
        let coordinator = PreviewTextBody.Coordinator()
        for trial in 0..<24 {
            let (literal, query) = examples[random(examples.count)]
            let scattered = literal.map(String.init).joined(separator: String(repeating: "一", count: 1 + random(20)))
            let prefix = scattered + "\n" + String(repeating: "一一一\n", count: 60 + random(80)) + "文化"
            let source = prefix + literal + "\n" + String(repeating: "一一一\n", count: 60 + random(80)) + scattered
            // fzfp now owns optimal alignment; the old I1 "Chinese contiguous
            // always wins" invariant is intentionally not imposed on the lib.
            let native = try Index([source], options: Options(scheme: .history), workers: 1)
            let hit = try #require(try native.find(query, positions: true).first?.alignment)
            let expectedRanges = SearchHighlight.merged(hit.utf16Ranges(in: source))
            let expected = try #require(expectedRanges.first)
            let optimum = try #require(try RecordMatchIndex(text: source).match(query))
            #expect(optimum.ranges == expectedRanges)
            coordinator.update(text: source, query: query, scroll: scroll)
            for _ in 0..<200 where coordinator.document?.text != source {
                try? await Task.sleep(for: .milliseconds(10))
            }
            try? await Task.sleep(for: .milliseconds(30))
            let document = try #require(coordinator.document)
            #expect(document.text == source, "trial=\(trial)")
            #expect(document.ranges == optimum.ranges)
            let view = try #require(scroll.documentView as? NSTextView)
            let manager = try #require(view.layoutManager)
            let container = try #require(view.textContainer)
            let glyphs = manager.glyphRange(forCharacterRange: expected, actualCharacterRange: nil)
            let rect = manager.boundingRect(forGlyphRange: glyphs, in: container).offsetBy(
                dx: view.textContainerOrigin.x, dy: view.textContainerOrigin.y)
            #expect(scroll.contentView.bounds.intersects(rect), "trial=\(trial), optimal alignment visible")
            let color = view.textStorage?.attribute(.foregroundColor, at: expected.location, effectiveRange: nil) as? NSColor
            #expect(color?.usingColorSpace(.sRGB) == SearchHighlightColor.orange.usingColorSpace(.sRGB))
        }
        print("FZFP_PREVIEW hidden_trials=24 optimal_highlight_and_scroll=true")
    }

    @Test func previewScrollsToOptimalPinyinAlignmentRatherThanFirstPossibleHit() async throws {
        // A legal but scattered hit appears BEFORE the optimum as well as
        // after it. Finding the first possible occurrence would scroll wrong.
        let scattered = "x0u1a2n3d4a5o6"
        let text = scattered + "\n" + String(repeating: "synthetic filler\n", count: 160)
            + "宣导员会议\n" + String(repeating: "synthetic filler\n", count: 160) + scattered
        let expected = (text as NSString).range(of: "宣导")
        let scroll = PreviewTextBody.makeScrollView()
        scroll.frame = NSRect(x: 0, y: 0, width: 343, height: 320)
        let window = NSWindow(contentRect: scroll.frame, styleMask: .borderless, backing: .buffered, defer: false)
        window.contentView = scroll
        defer { window.orderOut(nil) }
        let coordinator = PreviewTextBody.Coordinator()
        coordinator.update(text: text, query: "xuandao", scroll: scroll)
        for _ in 0..<100 where coordinator.document == nil { try? await Task.sleep(for: .milliseconds(10)) }
        try? await Task.sleep(for: .milliseconds(50))
        let document = try #require(coordinator.document)
        #expect(document.ranges == [expected])
        let view = try #require(scroll.documentView as? NSTextView)
        let manager = try #require(view.layoutManager)
        let container = try #require(view.textContainer)
        let glyphs = manager.glyphRange(forCharacterRange: expected, actualCharacterRange: nil)
        let rect = manager.boundingRect(forGlyphRange: glyphs, in: container).offsetBy(
            dx: view.textContainerOrigin.x, dy: view.textContainerOrigin.y)
        #expect(scroll.contentView.bounds.intersects(rect), "optimal alignment is in viewport")
        #expect(scroll.contentView.bounds.minY > 0, "not scrolled to earlier scattered occurrence")
        let color = view.textStorage?.attribute(.foregroundColor, at: expected.location, effectiveRange: nil) as? NSColor
        #expect(color?.usingColorSpace(.sRGB) == SearchHighlightColor.orange.usingColorSpace(.sRGB))
    }

    @Test func largePreviewSchedulingAndQueryChangesStayUnderOneFrame() async {
        let text = String(repeating: Self.fixture + "\n", count: 50)
        let scroll = PreviewTextBody.makeScrollView()
        scroll.frame = NSRect(x: 0, y: 0, width: 343, height: 320)
        let coordinator = PreviewTextBody.Coordinator()
        var times: [Double] = []
        for query in ["l", "la", "lau", "laun", "launch", "launch "] {
            let start = ProcessInfo.processInfo.systemUptime
            coordinator.update(text: text, query: query, scroll: scroll)
            times.append((ProcessInfo.processInfo.systemUptime - start) * 1000)
        }
        coordinator.cancel()
        print("PREVIEW_SCHEDULE bytes=\(text.utf8.count) p95=\(times.sorted().last!)ms")
        #expect(times.sorted().last! < 16)
    }

    @Test func largePreviewInstallsAndHighlightsWithoutBlockingInput() async throws {
        let text = String(repeating: "0123456789 row contents\n", count: 40_000) + "launch target"
        let scroll = PreviewTextBody.makeScrollView()
        scroll.frame = NSRect(x: 0, y: 0, width: 343, height: 320)
        let coordinator = PreviewTextBody.Coordinator()
        coordinator.update(text: text, query: "'launch", scroll: scroll)
        for _ in 0..<500 where coordinator.document == nil { try? await Task.sleep(for: .milliseconds(10)) }
        try? await Task.sleep(for: .milliseconds(50))
        #expect(coordinator.document?.text == text)
        print("PREVIEW_RENDER bytes=\(text.utf8.count) install=\(coordinator.lastApplyMilliseconds)ms scroll=\(coordinator.lastScrollMilliseconds)ms")
        #expect(coordinator.lastApplyMilliseconds < 16)
        #expect(coordinator.lastScrollMilliseconds < 16)
    }
}
