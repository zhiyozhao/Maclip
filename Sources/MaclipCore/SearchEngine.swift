import Foundation

/// Thread-safe cancellation propagated into the detached matching worker.
private final class CancelFlag: @unchecked Sendable {
    private let lock = NSLock()
    private var value = false
    var cancelled: Bool { lock.withLock { value } }
    func cancel() { lock.withLock { value = true } }
}

@MainActor
package final class SearchEngine: ObservableObject {
    package typealias Worker = @Sendable (String, [ClipboardItem], [AppSearchEntry], @Sendable () -> Bool) -> [ClipboardItem]
    @Published package var results: [ClipboardItem] = []
    private let worker: Worker
    package init(worker: Worker? = nil) {
        let session = FzfpSearchSession()
        self.worker = worker ?? { query, items, catalog, cancelled in
            Self.execute(query: query, items: items, catalog: catalog, session: session, isCancelled: cancelled)
        }
    }
    private var searchTask: Task<Void, Never>?
    private var activeFlag: CancelFlag?
    private struct Request {
        let generation: UInt64
        let query: String
        let items: [ClipboardItem]
        let catalog: [AppSearchEntry]
        let submitted: Double
    }
    private var generation: UInt64 = 0
    private var pending: Request?
    deinit { activeFlag?.cancel(); searchTask?.cancel() }
    @Published package private(set) var lastSearchMilliseconds = 0.0
    package func waitForSearch() async {
        while let task = searchTask { await task.value }
    }

    package func search(query: String, allItems: [ClipboardItem], appCatalog: [AppSearchEntry] = []) {
        generation &+= 1
        activeFlag?.cancel()
        pending = nil
        if query.split(separator: " ").isEmpty { results = allItems; return }
        pending = Request(generation: generation, query: query, items: allItems,
                          catalog: appCatalog, submitted: ProcessInfo.processInfo.systemUptime)
        guard searchTask == nil else { return }
        // One driver owns the only matching worker. New input overwrites
        // pending, never starts a second worker while the first drains.
        searchTask = Task { [weak self] in
            while !Task.isCancelled, let request = self?.takePending() {
                let flag = CancelFlag()
                self?.activeFlag = flag
                guard let worker = self?.worker else { break }
                let matched = await withTaskCancellationHandler {
                    await Task.detached(priority: .userInitiated) {
                        worker(request.query, request.items, request.catalog, { flag.cancelled })
                    }.value
                } onCancel: { flag.cancel() }
                // No strong self crosses the worker await. Releasing the
                // engine can cancel an in-flight worker and discard pending.
                if let self {
                    self.activeFlag = nil
                    if !flag.cancelled, request.generation == self.generation {
                        self.results = matched
                        self.lastSearchMilliseconds = (ProcessInfo.processInfo.systemUptime - request.submitted) * 1000
                    }
                }
            }
            self?.searchTask = nil
        }
    }

    private func takePending() -> Request? {
        defer { pending = nil }
        return pending
    }

    nonisolated private static func execute(query: String, items: [ClipboardItem], catalog: [AppSearchEntry], session: FzfpSearchSession,
                                            isCancelled: @Sendable () -> Bool) -> [ClipboardItem] {
        guard !isCancelled() else { return [] }
        let catalog = catalog.isEmpty ? fallbackAppCatalog(from: items, isCancelled: isCancelled) : catalog
        guard !isCancelled() else { return [] }
        return session.search(parsed: SearchQuery.parse(query, appCatalog: catalog), items: items, isCancelled: isCancelled)
    }

    nonisolated private static func fallbackAppCatalog(from items: [ClipboardItem], isCancelled: () -> Bool) -> [AppSearchEntry] {
        var summaries: [String: (count: Int, lastCopied: Date)] = [:]
        for (offset, item) in items.enumerated() {
            if offset & 255 == 0, isCancelled() { return [] }
            if let id = item.appSource {
                var summary = summaries[id] ?? (0, .distantPast)
                summary.count += 1
                summary.lastCopied = max(summary.lastCopied, item.timestamp)
                summaries[id] = summary
            }
        }
        return summaries.map { id, summary in
            let tail = id.split(separator: ".").last.map(String.init) ?? id
            return AppSearchEntry(bundleID: id, currentName: tail, bundleTail: tail,
                                  recordCount: summary.count, lastCopied: summary.lastCopied)
        }
    }

    static func effectiveSearchMode(_ stored: String?) -> String { stored == "exact" ? "exact" : "fuzzy" }

    package nonisolated static func performSearch(
        parsed: SearchQuery, allItems: [ClipboardItem], searchMode: String = "fuzzy",
        isCancelled: @Sendable () -> Bool = { false }
    ) -> [ClipboardItem] {
        FzfpSearchSession().search(parsed: parsed, items: allItems, searchMode: searchMode, isCancelled: isCancelled)
    }
}

/// Search and presentation share operator interpretation and alignment.
package struct MatchTerm {
    package let text: String
    package let exact: Bool
    package let excluded: Bool

    package static func parse(_ query: String, exact: Bool = false) -> [MatchTerm] {
        query.split(separator: " ").compactMap { raw in
            let excluded = raw.hasPrefix("!")
            let quoted = raw.hasPrefix("'")
            let text = excluded || quoted ? String(raw.dropFirst()) : String(raw)
            guard !text.isEmpty else { return nil }
            return MatchTerm(text: text, exact: exact || excluded || quoted, excluded: excluded)
        }
    }
}
