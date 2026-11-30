import AppKit
import SwiftUI
import MaclipCore

/// Full-document positions: fzf can match across line breaks, so searching
/// each displayed line independently loses hits that made the record match.
struct PreviewTextDocument: Sendable {
    let text: String
    let ranges: [NSRange]

    init(text: String, query: String, index: RecordMatchIndex? = nil, isCancelled: () -> Bool = { false }) {
        self.text = text
        ranges = SearchHighlight.ranges(in: text, query: query, index: index, isCancelled: isCancelled)
    }
}

/// Built exclusively on a worker, then handed to the main actor. The worker
/// never accesses the storage again after returning it.
private struct PreparedPreviewText: @unchecked Sendable {
    let document: PreviewTextDocument
    let storage: NSTextStorage

    init?(text: String, query: String, index: RecordMatchIndex? = nil, isCancelled: () -> Bool = { false }) {
        document = PreviewTextDocument(text: text, query: query, index: index, isCancelled: isCancelled)
        guard !isCancelled() else { return nil }
        let font = NSFont.monospacedSystemFont(ofSize: 12, weight: .regular)
        let paragraph = NSMutableParagraphStyle()
        paragraph.lineSpacing = 3
        paragraph.tabStops = []
        paragraph.defaultTabInterval = ("    " as NSString).size(withAttributes: [.font: font]).width
        storage = NSTextStorage(string: text, attributes: [
            .font: font, .foregroundColor: NSColor.textColor, .paragraphStyle: paragraph
        ])
        for range in document.ranges {
            guard !isCancelled() else { return nil }
            storage.addAttributes([
                .foregroundColor: SearchHighlightColor.orange,
                .font: NSFont.monospacedSystemFont(ofSize: 12, weight: .semibold)
            ], range: range)
        }
    }
}

/// A read-only native document view supplies complete, selectable text and
/// native scrolling without constructing/truncating hundreds of SwiftUI rows.
/// This is separate from the search field and never owns an input context.
struct PreviewTextBody: NSViewRepresentable {
    let text: String
    var query = ""
    var index: RecordMatchIndex? = nil

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeNSView(context: Context) -> NSScrollView {
        let scroll = Self.makeScrollView()
        return scroll
    }

    func updateNSView(_ scroll: NSScrollView, context: Context) {
        context.coordinator.update(text: text, query: query, scroll: scroll, index: index)
    }

    static func dismantleNSView(_ scroll: NSScrollView, coordinator: Coordinator) {
        coordinator.cancel()
    }

    static func makeScrollView() -> NSScrollView {
        let scroll = NSScrollView()
        scroll.drawsBackground = false
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        scroll.borderType = .noBorder
        let view = NSTextView(frame: .zero)
        view.isEditable = false
        view.isSelectable = true
        view.isRichText = false
        view.drawsBackground = false
        // The scroll view fills the preview pane; only its document has an
        // inset, so the native scroller stays against the window's edge.
        view.textContainerInset = NSSize(width: 16, height: 16)
        view.textContainer?.lineFragmentPadding = 0
        view.isVerticallyResizable = true
        view.isHorizontallyResizable = false
        view.autoresizingMask = [.width]
        view.minSize = .zero
        view.maxSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude)
        view.textContainer?.widthTracksTextView = true
        view.textContainer?.containerSize = NSSize(width: 343, height: CGFloat.greatestFiniteMagnitude)
        view.layoutManager?.allowsNonContiguousLayout = true
        view.setAccessibilityLabel(L10n.s("preview.accessibility"))
        scroll.documentView = view
        return scroll
    }

    @MainActor final class Coordinator {
        private var text: String?
        private var query: String?
        private var generation = 0
        private var task: Task<Void, Never>?
        private(set) var document: PreviewTextDocument?
        private(set) var lastApplyMilliseconds = 0.0
        private(set) var lastScrollMilliseconds = 0.0

        func cancel() { task?.cancel(); generation += 1 }

        func update(text: String, query: String, scroll: NSScrollView, index: RecordMatchIndex? = nil) {
            guard text != self.text || query != self.query else { return }
            self.text = text
            self.query = query
            cancel()
            let expected = generation
            // Debounce selection/query churn; all matching, including pinyin
            // and UTF-8 → UTF-16 conversion, runs outside the main actor.
            task = Task { [weak self, weak scroll] in
                try? await Task.sleep(for: .milliseconds(60))
                guard !Task.isCancelled else { return }
                let worker = Task.detached(priority: .userInitiated) {
                    PreparedPreviewText(text: text, query: query, index: index, isCancelled: { Task.isCancelled })
                }
                let prepared = await withTaskCancellationHandler {
                    await worker.value
                } onCancel: { worker.cancel() }
                guard !Task.isCancelled, let prepared, let self, self.generation == expected,
                      let scroll, let view = scroll.documentView as? NSTextView else { return }
                let document = prepared.document
                self.document = document
                let applyStart = ProcessInfo.processInfo.systemUptime
                view.layoutManager?.replaceTextStorage(prepared.storage)
                self.lastApplyMilliseconds = (ProcessInfo.processInfo.systemUptime - applyStart) * 1000
                // Wait until NSScrollView has its final viewport dimensions.
                await Task.yield()
                guard !Task.isCancelled, self.generation == expected else { return }
                scroll.layoutSubtreeIfNeeded()
                let scrollStart = ProcessInfo.processInfo.systemUptime
                if DiagnosticMode.enabled, CommandLine.arguments.contains("--diagnostic-preview-bottom") {
                    view.scrollRangeToVisible(NSRange(location: max(0, document.text.utf16.count - 1), length: min(1, document.text.utf16.count)))
                    print("PREVIEW_BOTTOM length=\(document.text.utf16.count) visible=\(view.visibleRect)")
                    fflush(stdout)
                } else if let firstOptimalRange = document.ranges.first {
                    // ranges is the scoring DP's selected traceback, not a
                    // separate scan for the earliest possible occurrence.
                    view.scrollRangeToVisible(firstOptimalRange)
                } else {
                    view.scrollRangeToVisible(NSRange(location: 0, length: 0))
                }
                self.lastScrollMilliseconds = (ProcessInfo.processInfo.systemUptime - scrollStart) * 1000
            }
        }

    }
}
