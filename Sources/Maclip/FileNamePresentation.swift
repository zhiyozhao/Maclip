import AppKit
import MaclipCore

enum FileNamePresentation {
    /// Files remain searchable by every basename, never by parent folders.
    /// Reveal a later matching file rather than always showing the first.
    static func rowTitle(paths: [String], query: String, fallback: String) -> String {
        paths.map { URL(fileURLWithPath: $0).lastPathComponent }
            .first { !SearchHighlight.ranges(in: $0, query: query).isEmpty } ?? fallback
    }

    static func highlighted(_ name: String, query: String, width: CGFloat = 250) -> NSAttributedString {
        let hits = SearchHighlight.ranges(in: name, query: query)
        let visible = SearchTitleReveal.reveal(name, ranges: hits, availableWidth: width)
        let result = NSMutableAttributedString(string: visible.text, attributes: [
            .font: NSFont.systemFont(ofSize: 13), .foregroundColor: NSColor.labelColor
        ])
        for range in visible.ranges {
            result.addAttributes([.foregroundColor: SearchHighlightColor.orange,
                                  .font: NSFont.systemFont(ofSize: 13, weight: .semibold)], range: range)
        }
        return result
    }
}
