import Foundation

/// The same selected alignment used to rank records, in original UTF-16.
package enum SearchHighlight {
    package static func ranges(in text: String, query: String, exact: Bool = false, index: RecordMatchIndex? = nil,
                               isCancelled: () -> Bool = { false }) -> [NSRange] {
        guard !text.isEmpty, !query.isEmpty else { return [] }
        let matcher = index?.text == text ? index! : RecordMatchIndex(text: text)
        var ranges: [NSRange] = []
        for term in MatchTerm.parse(query, exact: exact) where !term.excluded {
            if isCancelled() { return [] }
            ranges += (try? matcher.match(term.text, exact: term.exact))?.ranges ?? []
        }
        return isCancelled() ? [] : merged(ranges)
    }

    package static func merged(_ ranges: [NSRange]) -> [NSRange] {
        var result: [NSRange] = []
        for range in ranges.sorted(by: { $0.location < $1.location }) where range.length > 0 && range.location != NSNotFound {
            if let last = result.last, NSMaxRange(last) >= range.location {
                result[result.count - 1] = NSUnionRange(last, range)
            } else { result.append(range) }
        }
        return result
    }
}
