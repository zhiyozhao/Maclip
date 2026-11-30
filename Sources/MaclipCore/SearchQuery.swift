import Foundation

/// Parsed v5 search query.  Syntax is independent of the cursor or trailing
/// spaces; the UI uses SearchSyntax separately to decide whether to show
/// candidates for the cursor word.
package struct SearchQuery: Equatable, Sendable {
    package typealias TypeFilter = SearchSyntax.FilterType

    package var fuzzyTerms = ""
    package var typeFilters: [TypeFilter] = []
    package var timeFilters: [TimeInterval] = []
    /// Each inner array is one OR group of matching bundle IDs. Repeated `>`
    /// filters are OR; different filter classes remain AND.
    package var appFilters: [[String]] = []

    // Compatibility accessors used by older callers/tests.
    package var typeFilter: TypeFilter? { typeFilters.first }
    package var timeAfter: Date? {
        guard let seconds = timeFilters.max() else { return nil }
        return Date().addingTimeInterval(-seconds)
    }
    package var timeBefore: Date? { nil }
    package var appFilter: String? { appFilters.first?.first }
    package var timeFilter: TimeInterval? { timeFilters.max() }

    package var isEmpty: Bool {
        fuzzyTerms.isEmpty && typeFilters.isEmpty && timeFilters.isEmpty && appFilters.isEmpty
    }

    package static func parse(_ input: String, appCatalog: [AppSearchEntry] = [], lastTokenCommitted: Bool? = nil) -> SearchQuery {
        var query = SearchQuery()
        var fuzzy: [String] = []
        for token in input.split(separator: " ", omittingEmptySubsequences: true).map(String.init) {
            switch SearchSyntax.classify(token, apps: appCatalog) {
            case .type(let type): query.typeFilters.append(type)
            case .duration(let seconds): query.timeFilters.append(seconds)
            case .app(let ids): query.appFilters.append(ids)
            case .fuzzy: fuzzy.append(token)
            }
        }
        query.fuzzyTerms = fuzzy.joined(separator: " ")
        return query
    }
}
