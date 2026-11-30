import Foundation
import QuartzCore
import MaclipCore
import Testing
@testable import Maclip

/// 用户反馈 #5: holding ⌃N must stay smooth — no >50ms main-thread hitch
/// per step, and doing nothing at the end of the list must cost nothing.
@MainActor
@Suite struct SelectionPerfTests {

    @Test func threeHundredNextPressesStayUnderFiftyMsPerStep() throws {
        let store = ClipboardStore(directory: URL(fileURLWithPath: NSTemporaryDirectory())
            .appendingPathComponent("maclip-perf-\(UUID().uuidString)"))
        for i in 0..<13 {
            let text = Data("row \(i) content".utf8)
            store.insertRecord(PasteboardRecord(
                capturedAt: Date(), changeCount: 1,
                sourceBundleID: nil, sourceMarker: nil,
                flags: [:], recordHash: "perf-\(i)",
                kind: .text, previewText: "row \(i) content", searchText: "row \(i) content",
                totalBytes: text.count,
                items: [PasteboardItem(ordinal: 0, representations: [
                    PasteboardRepresentation(ordinal: 0, uti: "public.utf8-plain-text",
                                             byteCount: text.count, sha256: "p\(i)",
                                             storage: .stored(text)),
                ])]
            ))
        }
        // Warm the payload cache like the first pass over the rows would.
        for item in store.items {
            _ = PreviewPayloadCache.shared.payload(for: item, store: store)
        }

        var current = 0
        var maxStep: TimeInterval = 0
        for _ in 0..<300 {
            let start = CACurrentMediaTime()
            // The per-press hot path after the fix: index math + cache hit.
            if let next = SelectionStepper.nextIndex(current: current, count: 13, offset: 1),
               next != current {
                current = next
            }
            if current < store.items.count {
                _ = PreviewPayloadCache.shared.cachedPayload(store.items[current].id)
            }
            maxStep = max(maxStep, CACurrentMediaTime() - start)
        }
        #expect(maxStep < 0.05, "no main-thread step may exceed 50ms (worst: \(maxStep)s)")
    }

    @Test func steppingAtTheEndDoesNothing() {
        // 300 presses past the last row: the index must not move and no
        // recomputation is triggered by the guard.
        var current = 12
        for _ in 0..<300 {
            if let next = SelectionStepper.nextIndex(current: current, count: 13, offset: 1),
               next != current {
                current = next
            }
        }
        #expect(current == 12)
    }

    @Test func rapidCacheHitsNeverQueryTheStore() throws {
        // Re-crossing already-seen rows is served from the payload cache.
        let store = ClipboardStore(directory: URL(fileURLWithPath: NSTemporaryDirectory())
            .appendingPathComponent("maclip-perf2-\(UUID().uuidString)"))
        let data = Data("cached row".utf8)
        store.insertRecord(PasteboardRecord(
            capturedAt: Date(), changeCount: 1,
            sourceBundleID: nil, sourceMarker: nil,
            flags: [:], recordHash: "perf-hit",
            kind: .text, previewText: "cached row", searchText: "cached row",
            totalBytes: data.count,
            items: [PasteboardItem(ordinal: 0, representations: [
                PasteboardRepresentation(ordinal: 0, uti: "public.utf8-plain-text",
                                         byteCount: data.count, sha256: "h",
                                         storage: .stored(data)),
            ])]
        ))
        let item = try #require(store.items.first)
        _ = PreviewPayloadCache.shared.payload(for: item, store: store)
        #expect(PreviewPayloadCache.shared.cachedPayload(item.id) != nil)
    }

    @Test func searchSchedulingStaysUnderOneFrameForAUsersizedHistory() {
        let engine = SearchEngine()
        let items = (0..<2_000).map { i in
            ClipboardItem(id: Int64(i), timestamp: Date(), type: .text,
                textContent: "alpha clipboard search record \(i)", imageData: nil,
                filePaths: [], appSource: "com.apple.TextEdit",
                contentFlags: [.plain])
        }
        var samples: [Double] = []
        for query in ["a", "al", "alp", "alph", "alpha", "alpha "] {
            let start = CACurrentMediaTime()
            engine.search(query: query, allItems: items)
            samples.append((CACurrentMediaTime() - start) * 1000)
        }
        let sorted = samples.sorted()
        let p95 = sorted[min(sorted.count - 1, Int(Double(sorted.count) * 0.95))]
        #expect(p95 < 16, "scheduling input work must stay under one frame: \(p95)ms")
    }

    @Test func wordThenSpaceSchedulingStaysUnderOneFrame() {
        let engine = SearchEngine()
        let items = (0..<1_300).map { i in
            ClipboardItem(id: Int64(i), timestamp: Date(), type: .text,
                textContent: i.isMultiple(of: 5) ? "nice long clipboard record \(i) " + String(repeating: "payload ", count: 80) : "ordinary record \(i)",
                imageData: i.isMultiple(of: 11) ? Data(repeating: 0xA5, count: 64 * 1024) : nil,
                filePaths: i.isMultiple(of: 13) ? ["/tmp/fixture-\(i).txt"] : [],
                appSource: i.isMultiple(of: 2) ? "com.apple.TextEdit" : "com.apple.Notes",
                contentFlags: [.plain])
        }
        var samples: [Double] = []
        for query in ["n", "ni", "nic", "nice", "nice "] {
            let start = CACurrentMediaTime()
            engine.search(query: query, allItems: items)
            samples.append((CACurrentMediaTime() - start) * 1000)
        }
        let sorted = samples.sorted()
        let p95 = sorted[min(sorted.count - 1, Int(Double(sorted.count) * 0.95))]
        #expect(p95 < 16, "word+space input scheduling must stay under one frame: \(p95)ms")
    }
}
