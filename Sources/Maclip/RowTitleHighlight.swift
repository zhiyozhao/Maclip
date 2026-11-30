import AppKit
import SwiftUI
import MaclipCore

/// Collapsed titles may contain the entire long document. Do not run fzf,
/// pinyin projection or UTF-16 mapping in SwiftUI's main-thread body.
struct RowTitleHighlight: View {
    let title: String
    let query: String
    var source: String? = nil
    var index: RecordMatchIndex? = nil
    @State private var rendered: AttributedString?

    private struct Input: Equatable { let title: String; let query: String; let source: String? }

    var body: some View {
        Text(rendered ?? AttributedString(String(title.prefix(128))))
            .font(.system(size: 13))
            .task(id: Input(title: title, query: query, source: source)) {
                let worker = Task.detached(priority: .userInitiated) {
                    Self.render(title: title, query: query, source: source, index: index, isCancelled: { Task.isCancelled })
                }
                let result = await withTaskCancellationHandler {
                    await worker.value
                } onCancel: { worker.cancel() }
                guard !Task.isCancelled else { return }
                rendered = result
            }
    }

    nonisolated static func render(title: String, query: String, source: String? = nil, index: RecordMatchIndex? = nil,
                                  isCancelled: () -> Bool = { false }) -> AttributedString {
        let raw = source ?? title
        let hits = SearchHighlight.ranges(in: raw, query: query, index: index, isCancelled: isCancelled)
        guard !isCancelled() else { return AttributedString("") }
        let projected = RowSearchProjection(source: raw, ranges: hits, isCancelled: isCancelled)
        guard !isCancelled() else { return AttributedString("") }
        let visible = SearchTitleReveal.reveal(projected.text, ranges: projected.ranges)
        // Once revealed, only a bounded display window can be visible. Avoid
        // carrying the rest of a megabyte title into attributed text layout.
        let display = String(visible.text.prefix(256))
        let result = NSMutableAttributedString(string: display, attributes: [
            .font: NSFont.systemFont(ofSize: 13), .foregroundColor: NSColor.labelColor
        ])
        for hit in visible.ranges {
            let range = NSIntersectionRange(hit, NSRange(location: 0, length: display.utf16.count))
            guard range.length > 0 else { continue }
            result.addAttributes([.foregroundColor: SearchHighlightColor.orange,
                                  .font: NSFont.systemFont(ofSize: 13, weight: .semibold)], range: range)
        }
        return AttributedString(result)
    }
}
