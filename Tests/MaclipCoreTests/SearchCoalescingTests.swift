import Foundation
import MaclipCore
import Testing
import Combine

@Suite struct SearchCoalescingTests {
    @Test func longResidentCandidateIndexPreservesScoresGapsAndHighlights() async {
        let source = String(repeating: "synthetic line 你好 0123456789\r\n", count: 300)
            + "收货地址 59 系列 备忘录"
        let item = ClipboardItem(id: 1, timestamp: Date(), type: .text,
            textContent: source, imageData: nil, filePaths: [], appSource: nil)
        await item.matchIndex.waitUntilPrepared()
        for query in ["shdz", "shouhdz", "59xl", "beiw", "tiaq", "nh1", "line", "的", "你好", "0\r\ns", "synt", " "] {
            for exact in [false, true] {
                let full = try? RecordMatchIndex(text: source).match(query, exact: exact)
                let indexed = try? item.matchIndex.match(query, exact: exact)
                #expect(indexed == full, "\(query), exact=\(exact)")
            }
        }
    }
    private final class Probe: @unchecked Sendable {
        let release = DispatchSemaphore(value: 0)
        let lock = NSLock()
        private var running = 0
        private var peak = 0
        private var queries: [String] = []
        func run(_ query: String, items: [ClipboardItem]) -> [ClipboardItem] {
            lock.lock()
            running += 1; peak = max(peak, running); queries.append(query)
            lock.unlock()
            if query == "first" { _ = release.wait(timeout: .now() + 5) }
            lock.lock(); running -= 1; lock.unlock()
            // Deliberately ignore cancellation, just like a C call that
            // cannot be interrupted. Publication must still reject it.
            return items.filter { $0.textContent == query }
        }
        var snapshot: (queries: [String], peak: Int) {
            lock.lock(); defer { lock.unlock() }
            return (queries, peak)
        }
    }

    @MainActor @Test func busyWorkerCoalescesToLatestAndCannotPublishStaleResult() async throws {
        let probe = Probe()
        let records = ["first", "latest"].enumerated().map { index, text in
            ClipboardItem(id: Int64(index), timestamp: Date(), type: .text,
                          textContent: text, imageData: nil, filePaths: [], appSource: nil)
        }
        let engine = SearchEngine(worker: { query, items, _, _ in probe.run(query, items: items) })
        var published: [[Int64]] = []
        let observation = engine.$results.sink { published.append($0.map(\.id)) }
        defer { observation.cancel() }
        engine.search(query: "first", allItems: records)
        for _ in 0..<500 {
            if !probe.snapshot.queries.isEmpty { break }
            try await Task.sleep(for: .milliseconds(1))
        }
        #expect(probe.snapshot.queries == ["first"])
        for query in ["skip1", "skip2", "latest"] { engine.search(query: query, allItems: records) }
        try await Task.sleep(for: .milliseconds(10))
        #expect(probe.snapshot.queries == ["first"])
        probe.release.signal()
        await engine.waitForSearch()
        #expect(probe.snapshot.queries == ["first", "latest"])
        #expect(probe.snapshot.peak == 1)
        #expect(engine.results.map(\.id) == [1])
        #expect(!published.contains { $0.contains(0) })
    }

    @MainActor @Test func emptyQueryClearsPendingAndRejectsUninterruptibleOldWorker() async throws {
        let probe = Probe()
        let records = [ClipboardItem(id: 1, timestamp: Date(), type: .text,
            textContent: "different", imageData: nil, filePaths: [], appSource: nil)]
        let engine = SearchEngine(worker: { query, items, _, _ in probe.run(query, items: items) })
        engine.search(query: "first", allItems: records)
        for _ in 0..<500 {
            if !probe.snapshot.queries.isEmpty { break }
            try await Task.sleep(for: .milliseconds(1))
        }
        #expect(probe.snapshot.queries == ["first"])
        engine.search(query: "skip", allItems: records)
        engine.search(query: "", allItems: records)
        #expect(engine.results.count == 1)
        probe.release.signal()
        await engine.waitForSearch()
        #expect(probe.snapshot.queries == ["first"])
        #expect(engine.results.count == 1)
        #expect(probe.snapshot.peak == 1)
        engine.search(query: "different", allItems: records)
        await engine.waitForSearch()
        #expect(engine.results.map(\.id) == [1])
    }
}
