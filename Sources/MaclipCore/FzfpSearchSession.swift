import Foundation
import Fzfp
import os

/// One engine owns one session; its coalescing driver calls search off-main.
/// Immutable native corpus chunks amortize preparation across queries and bound
/// cancellation latency between synchronous calls. No matching rules live here.
package final class FzfpSearchSession: @unchecked Sendable {
    private struct Chunk {
        let records: [RecordMatchIndex]
        let native: Index
    }
    private let lock = NSLock()
    private var chunks: [Chunk] = []
    private var identities: [ObjectIdentifier] = []
    private static let logger = Logger(subsystem: "com.zhiyozhao.maclip", category: "fzfp")
    package private(set) var rebuildCount = 0
    package private(set) var lastRebuildMilliseconds = 0.0
    package init() {}

    /// The binding has no mutation/cancellation API. Rebuild immutable chunks
    /// after a projection changes; reuse them for every edit of the query.
    /// A chunk has at most 128 records / 4 MiB (one large record stays whole).
    private func prepare(_ items: [ClipboardItem], isCancelled: () -> Bool) throws -> Bool {
        let keys = items.map { ObjectIdentifier($0.matchIndex) }
        if keys == identities { return true }
        let started = ProcessInfo.processInfo.systemUptime
        var next: [Chunk] = []
        var batch: [RecordMatchIndex] = []
        var bytes = 0
        func flush() throws {
            guard !batch.isEmpty else { return }
            next.append(Chunk(records: batch, native: try Index(batch.map(\.text), options: Options(scheme: .history), workers: 1)))
            batch = []; bytes = 0
        }
        for item in items {
            if isCancelled() { return false }
            let size = item.searchableText.utf8.count
            if batch.count >= 128 || (!batch.isEmpty && bytes + size > 4 * 1024 * 1024) { try flush() }
            batch.append(item.matchIndex); bytes += size
        }
        try flush()
        guard !isCancelled() else { return false }
        chunks = next; identities = keys; rebuildCount += 1
        lastRebuildMilliseconds = (ProcessInfo.processInfo.systemUptime - started) * 1000
        return true
    }

    package func search(parsed: SearchQuery, items: [ClipboardItem], searchMode: String = "fuzzy",
                        isCancelled: @Sendable () -> Bool = { false }) -> [ClipboardItem] {
        lock.lock(); defer { lock.unlock() }
        let terms = MatchTerm.parse(parsed.fuzzyTerms, exact: searchMode == "exact")
        let cutoff = parsed.timeFilters.max().map { Date().addingTimeInterval(-$0) }
        func allowed(_ item: ClipboardItem) -> Bool {
            if !parsed.typeFilters.isEmpty && !parsed.typeFilters.contains(where: { $0.matches(item.contentFlags) }) { return false }
            if let cutoff, item.timestamp < cutoff { return false }
            if !parsed.appFilters.isEmpty {
                guard let source = item.appSource else { return false }
                return parsed.appFilters.contains { group in
                    group.contains { id in
                        if id.hasPrefix("__maclip_query__") {
                            let tail = source.split(separator: ".").last.map(String.init) ?? source
                            return SearchSyntax.compact(tail) == String(id.dropFirst("__maclip_query__".count))
                        }
                        return id == source
                    }
                }
            }
            return true
        }
        guard !isCancelled() else { return [] }
        if terms.isEmpty { return items.filter(allowed) }
        do {
            guard try prepare(items, isCancelled: isCancelled) else { return [] }
            var scored: [(ordinal: Int, score: Int)] = []
            var offset = 0
            for chunk in chunks {
                if isCancelled() { return [] }
                var scores = chunk.records.indices.map { allowed(items[offset + $0]) ? 0 : nil }
                for term in terms {
                    if isCancelled() { return [] }
                    if scores.allSatisfy({ $0 == nil }) { break }
                    let hits = try chunk.native.find(term.text, positions: false, exact: term.exact)
                    if term.excluded {
                        for hit in hits { scores[hit.index] = nil }
                    } else {
                        var next = [Int?](repeating: nil, count: scores.count)
                        for hit in hits {
                            if let score = scores[hit.index] { next[hit.index] = score + min(65_535, hit.score) }
                        }
                        scores = next
                    }
                }
                for (index, score) in scores.enumerated() {
                    if let score { scored.append((offset + index, score)) }
                }
                offset += chunk.records.count
            }
            guard !isCancelled() else { return [] }
            scored.sort { $0.score == $1.score ? $0.ordinal < $1.ordinal : $0.score > $1.score }
            return scored.map { items[$0.ordinal] }
        } catch {
            // Never log candidate/query text; failures are operational metadata.
            Self.logger.error("fzfp query failed: \(String(describing: type(of: error)), privacy: .public)")
            return []
        }
    }
}
