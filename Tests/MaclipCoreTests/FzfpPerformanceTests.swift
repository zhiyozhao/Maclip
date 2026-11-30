import Foundation
import Fzfp
import MaclipCore
import Testing

/// Synthetic matching checks and opt-in release profiling. No UI/user DB.
@Suite(.serialized) struct FzfpPerformanceTests {
    @Test func presentationAlignmentCoalescesConcurrentCallsAndBackspace() async throws {
        let record = RecordMatchIndex(text: "👋收货地址\n" + String(repeating: "synthetic line 你好\n", count: 5_000))
        try await withThrowingTaskGroup(of: FzfpAlignment?.self) { group in
            for _ in 0..<8 { group.addTask { try record.match("shdz") } }
            for try await hit in group {
                #expect(hit?.ranges == [NSRange(location: 2, length: 4)])
            }
        }
        #expect(record.alignmentComputationCount == 1)
        #expect(try record.match("shd")?.ranges == [NSRange(location: 2, length: 3)])
        #expect(try record.match("shdz")?.ranges == [NSRange(location: 2, length: 4)])
        #expect(record.alignmentComputationCount == 2)
        #expect(try record.match("shdz", positions: false)?.ranges == [])
        #expect(record.alignmentComputationCount == 3)
        #expect(try record.match("shdz", exact: true)?.ranges == [NSRange(location: 2, length: 4)])
        #expect(record.alignmentComputationCount == 4)
        _ = try record.match("shdz")
        #expect(record.alignmentComputationCount == 4)
        #expect(record.preparationCount == 1)
        // Content replacement is a new immutable owner, never a stale hit.
        let replacement = RecordMatchIndex(text: "unrelated")
        #expect(try replacement.match("shdz") == nil)
    }

    @Test func longDocumentRetainsFullTextAlignmentAndReusesCorpus() throws {
        let text = "👋收货地址\n" + String(repeating: "synthetic line 你好 0123456789\n", count: 39_999) + "尾部标识"
        let row = ClipboardItem(id: 1, timestamp: Date(), type: .text, textContent: text,
                                imageData: nil, filePaths: [], appSource: nil, contentFlags: [.plain])
        let session = FzfpSearchSession()
        for query in ["shdz", "shd", "shdz synthetic #text", "weibubiaoshi"] {
            #expect(session.search(parsed: SearchQuery.parse(query), items: [row]).map(\.id) == [1])
        }
        #expect(session.rebuildCount == 1)
        #expect(try row.matchIndex.match("shdz")?.ranges == [NSRange(location: 2, length: 4)])
        #expect(try row.matchIndex.match("shd")?.ranges == [NSRange(location: 2, length: 3)])
        let tail = (text as NSString).range(of: "尾部标识")
        #expect(SearchHighlight.ranges(in: text, query: "weibubiaoshi") == [tail])
        #expect(SearchHighlight.ranges(in: text, query: "'weibubiaoshi") == [tail])
    }

    @Test func longDocumentCostBreakdown() throws {
        guard ProcessInfo.processInfo.environment["MACLIP_FZFP_PROFILE"] == "1" else { return }
        let text = "收货地址\n" + String(repeating: "synthetic line 你好 0123456789\n", count: 39_999) + "END"
        let begin = ProcessInfo.processInfo.systemUptime
        let native = try Index([text], options: Options(scheme: .history), workers: 1)
        print("FZFP_PROFILE build_ms=\((ProcessInfo.processInfo.systemUptime - begin) * 1000)")
        let record = ClipboardItem(id: 1, timestamp: Date(), type: .text, textContent: text,
                                   imageData: nil, filePaths: [], appSource: nil, contentFlags: [.plain])
        let session = FzfpSearchSession()
        _ = session.search(parsed: SearchQuery.parse("s"), items: [record])
        for query in ["s", "shdz", "shd"] {
            var scan: [Double] = [], trace: [Double] = [], mapping: [Double] = [], wall: [Double] = []
            var overhead: [Double] = []
            var alignmentWall: [Double] = [], swiftOffsets: [Double] = []
            for _ in 0..<10 {
                let start = ProcessInfo.processInfo.systemUptime
                _ = try native.find(query)
                scan.append(native.timings["scan"]!)
                wall.append((ProcessInfo.processInfo.systemUptime - start) * 1000)
                let alignmentStart = ProcessInfo.processInfo.systemUptime
                let hit = try #require(try native.find(query, positions: true).first?.alignment)
                let alignmentElapsed = (ProcessInfo.processInfo.systemUptime - alignmentStart) * 1000
                alignmentWall.append(alignmentElapsed)
                swiftOffsets.append(max(0, alignmentElapsed - native.timings["native"]!))
                trace.append(native.timings["trace"]!)
                let mappingStart = ProcessInfo.processInfo.systemUptime
                _ = hit.utf16Ranges(in: text)
                mapping.append((ProcessInfo.processInfo.systemUptime - mappingStart) * 1000)
                let sessionStart = ProcessInfo.processInfo.systemUptime
                let filtered = session.search(parsed: SearchQuery.parse(query + " #text"), items: [record])
                #expect(filtered.count == 1)
                overhead.append((ProcessInfo.processInfo.systemUptime - sessionStart) * 1000)
            }
            print("FZFP_PROFILE q=\(query) scan_p95=\(scan.max()!) trace_p95=\(trace.max()!) swift_offsets_p95=\(swiftOffsets.max()!) ranges_p95=\(mapping.max()!) find_wall_p95=\(wall.max()!) alignment_wall_p95=\(alignmentWall.max()!) filtered_session_p95=\(overhead.max()!)")
            #expect(wall.max()! < 50)
        }
        let start = ProcessInfo.processInfo.systemUptime
        _ = session.search(parsed: SearchQuery.parse("shdz synthetic #text"), items: [record])
        print("FZFP_PROFILE multi_term_ms=\((ProcessInfo.processInfo.systemUptime - start) * 1000)")
    }
}
