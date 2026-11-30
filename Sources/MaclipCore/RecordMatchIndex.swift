import Foundation
import Fzfp

/// Immutable record identity/text, shared by search snapshots and presentation.
/// Corpus indexes are prepared by FzfpSearchSession on its worker. A one-record
/// index is created lazily only when presentation needs an alignment; eagerly
/// allocating one native scratch slab per history record wastes memory.
package final class RecordMatchIndex: @unchecked Sendable {
    package let text: String
    private let lock = NSLock()
    private var native: Index?
    private var builds = 0
    package var preparationCount: Int { lock.withLock { builds } }
    private let alignmentLock = NSLock()
    private var alignmentComputations = 0
    package var alignmentComputationCount: Int { alignmentLock.withLock { alignmentComputations } }
    private struct CachedAlignment {
        let query: String
        let exact: Bool
        let value: FzfpAlignment?
    }
    private var alignments: [CachedAlignment] = []

    package init(text: String) { self.text = text }

    package func waitUntilPrepared() async {
        await Task.detached(priority: .utility) { [self] in _ = try? prepared() }.value
    }

    private func prepared() throws -> Index {
        try lock.withLock {
            if let native { return native }
            let built = try Index([text], options: Options(scheme: .history), workers: 1)
            native = built
            builds += 1
            return built
        }
    }

    package func match(_ query: String, exact: Bool = false, positions: Bool = true) throws -> FzfpAlignment? {
        try alignmentLock.withLock {
            // Row and preview share this immutable owner. Coalesce concurrent
            // requests, and reuse recent alignments after a backspace. Rank-
            // only calls cannot supply (or replace) a positions-bearing hit.
            if positions, let slot = alignments.firstIndex(where: { $0.query == query && $0.exact == exact }) {
                let entry = alignments.remove(at: slot)
                alignments.append(entry)
                return entry.value
            }
            alignmentComputations += 1
            let hit = try prepared().find(query, positions: positions, exact: exact).first
            let value = hit.map { hit in
                FzfpAlignment(score: hit.score, ranges: hit.alignment.map { SearchHighlight.merged($0.utf16Ranges(in: text)) } ?? [])
            }
            // Bound retained query/range storage. Errors are never cached.
            if positions && query.utf8.count <= 4096 {
                if alignments.count == 8 { alignments.removeFirst() }
                alignments.append(CachedAlignment(query: query, exact: exact, value: value))
            }
            return value
        }
    }
}

package struct FzfpAlignment: Equatable, Sendable {
    package let score: Int
    package let ranges: [NSRange]
}
