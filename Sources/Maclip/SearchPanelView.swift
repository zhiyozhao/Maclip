import SwiftUI
import AppKit
import MaclipCore

/// Pure selection stepping — extracted so the key-repeat hot path is
/// testable (用户反馈 #5: holding ⌃N at the bottom must do nothing).
enum SelectionStepper {
    static func nextIndex(current: Int, count: Int, offset: Int) -> Int? {
        guard count > 0 else { return nil }
        let next = max(0, min(count - 1, current + offset))
        return next
    }
}

enum SearchInputNormalization {
    static func pasted(_ value: String) -> String {
        value.replacingOccurrences(of: "\n", with: " ")
            .replacingOccurrences(of: "\t", with: " ")
    }
}

enum SearchTitleReveal {
    static func title(_ title: String, query: String,
                      availableWidth: CGFloat = 204) -> String {
        let ranges = SearchHighlight.ranges(in: title, query: query)
        return reveal(title, ranges: ranges, availableWidth: availableWidth).text
    }

    static func reveal(_ title: String, ranges: [NSRange], availableWidth: CGFloat = 204) -> (text: String, ranges: [NSRange]) {
        guard let first = ranges.first else { return (title, []) }
        let source = title as NSString
        let attributes: [NSAttributedString.Key: Any] = [.font: NSFont.systemFont(ofSize: 13, weight: .semibold)]
        func width(_ string: String) -> CGFloat { (string as NSString).size(withAttributes: attributes).width }
        // Measure glyph widths rather than assuming Latin and CJK characters
        // occupy the same space. Reserve room for SwiftUI's trailing ellipsis.
        let throughHit = source.substring(to: NSMaxRange(first))
        guard width(throughHit) > availableWidth - width("…") else { return (title, ranges) }
        var start = first.location
        let hit = source.substring(with: first)
        let contextWidth = min(60, max(0, availableWidth - width(hit) - 2 * width("…")))
        while start > 0 {
            let previous = source.rangeOfComposedCharacterSequence(at: start - 1).location
            let context = source.substring(with: NSRange(location: previous, length: first.location - previous))
            guard width(context) <= contextWidth else { break }
            start = previous
        }
        let ellipsisLength = start > 0 ? 1 : 0
        return ((start > 0 ? "…" : "") + source.substring(from: start), ranges.compactMap {
            guard NSMaxRange($0) > start else { return nil }
            let location = max(start, $0.location)
            return NSRange(location: location - start + ellipsisLength, length: NSMaxRange($0) - location)
        })
    }
}

private func hasActiveMarkedText(_ range: NSRange) -> Bool {
    range.location != NSNotFound && range.length > 0
}

enum CompletionInteraction {
    static func shouldDismissOnSpace(hasCompletions: Bool) -> Bool {
        hasCompletions
    }
}

enum CompletionRowPresentation {
    static func title(for candidate: SearchSyntax.Candidate) -> String {
        candidate.app?.currentName ?? candidate.replacement
    }
}

enum CompletionReplacement {
    static func apply(_ completion: String, to text: String, cursor: Int) -> (text: String, cursor: Int) {
        let ns = text as NSString
        let index = min(max(cursor, 0), ns.length)
        var start = index
        while start > 0 && ns.character(at: start - 1) != 0x20 { start -= 1 }
        var end = index
        while end < ns.length && ns.character(at: end) != 0x20 { end += 1 }
        // A completion commits the token as a complete word. Reuse one
        // existing separator when present, otherwise add exactly one; this
        // also collapses an accidental run of spaces after the token.
        var separatorEnd = end
        while separatorEnd < ns.length && ns.character(at: separatorEnd) == 0x20 {
            separatorEnd += 1
        }
        let replacement = completion + " "
        let replaced = ns.replacingCharacters(
            in: NSRange(location: start, length: separatorEnd - start),
            with: replacement
        )
        return (replaced, start + replacement.utf16.count)
    }
}

/// A list row can be either a clipboard item or a completion suggestion.
private enum ListEntry: Identifiable, Equatable {
    case item(ClipboardItem)
    case completion(SearchSyntax.Candidate, Int)  // (candidate, index)

    var id: String {
        switch self {
        case .item(let item): return "item-\(item.id)"
        case .completion(let candidate, let idx): return "comp-\(idx)-\(candidate.replacement)"
        }
    }
}

// Shared panel metrics.
/// All layout numbers live here. Only this
/// block changes when the spec changes.
enum Metrics {
    // Columns: width = list + hairline + preview (264 : 375 ≈ 41:59).
    static let listWidth: CGFloat = 264
    static let hairline: CGFloat = 1
    static let width: CGFloat = 640
    static let windowRadius: CGFloat = 14

    // Rows: 16 CJK chars, 13 visible rows.
    static let rowHeight: CGFloat = 30
    static let rows = 13
    static let listContentHeight: CGFloat = CGFloat(rows) * rowHeight   // 390
    static let rowHorizontalPadding: CGFloat = 16

    // Search field: fixed 52pt area, 22pt text.
    static let searchHeight: CGFloat = 52
    static let searchFont: CGFloat = 22
    static let searchInputHeight: CGFloat = 52
    static let contentPadding: CGFloat = 16

    // Preview: 46 monospace chars × 17 lines, fixed 24pt bottom fade.
    static let previewWidth: CGFloat = width - listWidth - hairline      // 375
    static let previewLines = 17
    static let infoBarHeight: CGFloat = 36
    static let fadeHeight: CGFloat = 24

    // Total height is derived from the row count — no leftover filler.
    static let height: CGFloat = searchHeight + hairline + listContentHeight  // 443
}

struct SearchPanelView: View {
    @Environment(\.colorScheme) private var colorScheme
    @ObservedObject var store: ClipboardStore
    @ObservedObject var appDelegate: AppDelegate
    var demoQuery: String? = nil
    var onDismiss: () -> Void
    var onPaste: (ClipboardItem) -> Void

    @State private var searchText = ""
    @State private var cursorLocation: Int = 0
    @State private var completionDismissed = false
    @State private var selection: String?  // ListEntry.id
    @State private var searchGeneration = 0
    @StateObject private var searchEngine = SearchEngine()

    private var filtered: [ClipboardItem] {
        searchEngine.results
    }

    private var appCatalog: [AppSearchEntry] {
        AppInfoCache.shared.entries(for: store.items)
    }

    private var completions: [SearchSyntax.Candidate] {
        guard !searchText.isEmpty, !completionDismissed else { return [] }
        let tokens = searchText.split(separator: " ", omittingEmptySubsequences: false).map(String.init)
        let index = min(max(cursorLocation, 0), searchText.utf16.count)
        var start = 0
        var token = ""
        for part in tokens {
            let end = start + part.utf16.count
            if index >= start && index <= end { token = part; break }
            start = end + 1
        }
        if token.isEmpty { token = tokens.last ?? "" }
        return SearchSyntax.completions(for: token, apps: appCatalog)
    }

    private var inCompletionMode: Bool { !completions.isEmpty }

    /// Whether the last token is a bare ' or ! (just typed, no content yet).
    /// In this state, selection is frozen — act as if ' or ! hasn't been typed.
    private var lastTokenIsBareQuoteOrBang: Bool {
        guard !searchText.isEmpty, !searchText.hasSuffix(" ") else { return false }
        guard let lastToken = searchText.split(separator: " ", omittingEmptySubsequences: false).last else { return false }
        return lastToken == "'" || lastToken == "!"
    }

    /// The unified list: completions if in completion mode, otherwise items.
    private var entries: [ListEntry] {
        if searchText.trimmingCharacters(in: .whitespaces).isEmpty {
            return filtered.map { .item($0) }
        }
        if inCompletionMode {
            return completions.enumerated().map { .completion($1, $0) }
        }
        return DiagnosticMode.measure("entries-map") { filtered.map { .item($0) } }
    }

    private var showsEmptyState: Bool {
        !searchText.trimmingCharacters(in: .whitespaces).isEmpty
            && !inCompletionMode
            && filtered.isEmpty
    }

    private var selectedItem: ClipboardItem? {
        guard let sel = selection else { return nil }
        if case .item(let item) = entries.first(where: { $0.id == sel }) {
            return item
        }
        return nil
    }

    var body: some View {
        VStack(spacing: 0) {
            searchBar
            Rectangle().fill(hairlineColor).frame(height: 1)
            HStack(spacing: 0) {
                listPane.frame(width: Metrics.listWidth)
                Rectangle().fill(hairlineColor).frame(width: 1)
                PreviewPane(
                    store: store,
                    item: selectedItem,
                    highlightQuery: searchText,
                    showsNoResultsHint: !inCompletionMode && selectedItem == nil,
                    historyEmpty: store.items.isEmpty
                )
            }
        }
        .frame(
            width: Metrics.width,
            height: Metrics.height
        )
        .background(.regularMaterial)
        .clipShape(RoundedRectangle(cornerRadius: Metrics.windowRadius, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: Metrics.windowRadius, style: .continuous)
                .strokeBorder(Color.primary.opacity(0.10), lineWidth: 0.5)
        )
        .onAppear { AppInfoCache.shared.warm(items: store.items); resetState() }
        .onChange(of: appDelegate.sessionID) { resetState() }
        .onChange(of: entries.count) { updateSelection() }
        .onReceive(NotificationCenter.default.publisher(for: DiagnosticMode.acceptCompletion)) { note in
            guard DiagnosticMode.enabled, let completion = note.object as? String else { return }
            applyCompletion(completion)
        }
        .onKeyPress(phases: [.down, .repeat], action: handleKey)
    }

    private var hairlineColor: Color { Color.primary.opacity(0.09) }

    // MARK: - Search bar (design §4)

    private var searchBar: some View {
        SearchBarView(appCatalog: appCatalog,
                      selectedCompletion: {
                          guard let sel = selection,
                                case .completion(let candidate, _) = entries.first(where: { $0.id == sel }) else { return nil }
                          return candidate.replacement
                      },
                      onCompletion: { text, cursor in acceptCompletion(text: text, cursor: cursor) },
                      onConfirmResult: { confirmSelection() },
                      onCancel: {
                          if inCompletionMode { completionDismissed = true; selection = nil }
                          else { onDismiss() }
                      },
                      onChange: { newValue in
            DiagnosticMode.measure("input-handler") {
                let userEdited = newValue != searchText
                searchText = newValue
                // A completion changes the bound text programmatically. Keep
                // its dismissal until the user actually edits that word.
                if userEdited {
                    completionDismissed = false
                    scheduleSearch(newValue)
                }
                updateSelection()
            }
        }, onSelectionChange: { cursorLocation = $0 },
           onSpace: {
               if CompletionInteraction.shouldDismissOnSpace(hasCompletions: inCompletionMode) {
                   completionDismissed = true
               }
           },
           onMove: { moveSelection(by: $0) },
           onMoveToEnd: { first in moveSelection(toAbsolute: first ? 0 : entries.count - 1) })
    }

    // MARK: - List

    private var listPane: some View {
        ScrollViewReader { proxy in
            ScrollView(.vertical, showsIndicators: false) {
                LazyVStack(spacing: 0) {
                    // Rows are exactly rowHeight tall and start at y=0, so
                    // every row's y is a whole multiple of the row height.

                    ForEach(entries) { entry in
                        entryRow(entry)
                            .frame(height: Metrics.rowHeight)
                            .id(entry.id)
                            .contentShape(Rectangle())
                            .onTapGesture {
                                selection = entry.id
                                confirmSelection()
                            }
                    }
                    Spacer(minLength: 0)
                }
            }
            .onChange(of: selection) {
                if let sel = selection {
                    proxy.scrollTo(sel)
                }
            }
            // Exact viewport: N rows, nothing in between (用户反馈 #1).
            .frame(height: Metrics.listContentHeight)
        }
    }

    @ViewBuilder
    private func entryRow(_ entry: ListEntry) -> some View {
        let selected = selection == entry.id
        switch entry {
        case .item(let item):
            let title = rowTitle(for: item)
            HStack(spacing: 8) {
                appIcon(item).frame(width: 16, height: 16)
                HStack(spacing: 6) {
                    if let swatch = title.swatch {
                        Circle()
                            .fill(Color(nsColor: swatch))
                            .overlay(Circle().strokeBorder(Color.white.opacity(0.5), lineWidth: 1))
                            .frame(width: 11, height: 11)
                    }
                    if let tail = title.fixedTail {
                        highlightedTitle(title.text, item: item)
                            .lineLimit(1)
                            .truncationMode(.middle)
                        Text(tail)
                            .font(.system(size: 13))
                            .fixedSize()
                    } else {
                        highlightedTitle(title.text, item: item)
                            .lineLimit(1)
                            .truncationMode(.tail)
                    }
                }
                .foregroundStyle(Color.primary)
                .layoutPriority(1)
                Spacer(minLength: 6)
            }
            .padding(.horizontal, Metrics.rowHorizontalPadding)
            // Full-row height first, then the background — otherwise the
            // highlight only covers the content line (验收 10.3 #1).
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(
                RoundedRectangle(cornerRadius: 6, style: .continuous)
                    .fill(selected ? selectedRowColor : .clear)
            )

        case .completion(let candidate, _):
            HStack(spacing: 8) {
                if let app = candidate.app, let icon = AppInfoCache.shared.icon(for: app.bundleID) {
                    Image(nsImage: icon).resizable().frame(width: 16, height: 16)
                } else if candidate.app != nil {
                    Image(systemName: "app").font(.system(size: 12)).frame(width: 16, height: 16)
                }
                Text(CompletionRowPresentation.title(for: candidate))
                    .font(.system(size: 13, weight: .medium))
                    .foregroundStyle(Color.primary)
                if let description = candidate.description {
                    Text(description)
                        .font(.system(size: 13))
                        .foregroundStyle(Color.secondary)
                }
                Spacer(minLength: 6)
            }
            .padding(.horizontal, Metrics.rowHorizontalPadding)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(
                RoundedRectangle(cornerRadius: 6, style: .continuous)
                    .fill(selected ? selectedRowColor : .clear)
            )
        }
    }

    private func rowTitle(for item: ClipboardItem) -> ClipPresentation.RowTitle {
        var title = RowTitleCache.shared.title(for: item, store: store)
        if !item.filePaths.isEmpty {
            title.text = FileNamePresentation.rowTitle(paths: item.filePaths, query: searchText, fallback: title.text)
        }
        return title
    }

    /// Align on the original source, then map hits into the collapsed title.
    private func highlightedTitle(_ title: String, item: ClipboardItem) -> some View {
        RowTitleHighlight(title: title, query: searchText, source: item.type == .text ? item.textContent : nil, index: item.matchIndex)
    }

    private var selectedRowColor: Color {
        Color(nsColor: SearchHighlightColor.selectionBackground(dark: colorScheme == .dark))
    }

    @ViewBuilder
    private func appIcon(_ item: ClipboardItem) -> some View {
        if let icon = AppInfoCache.shared.icon(for: item.appSource) {
            Image(nsImage: icon)
                .resizable()
                .clipShape(RoundedRectangle(cornerRadius: 3, style: .continuous))
        } else {
            Image(systemName: "app")
                .font(.system(size: 12))
                .foregroundStyle(.tertiary)
        }
    }

    // MARK: - Selection logic
    //
    //  ┌─────────────────────┬───────────────────────────────────┐
    //  │ Mode                │ Auto-selection behavior            │
    //  ├─────────────────────┼───────────────────────────────────┤
    //  │ Completion (#/@/>)  │ Select first completion candidate │
    //  │ Bare '/! just typed │ Freeze (don't change selection)   │
    //  │ Otherwise           │ Select first row (design §3.1)    │
    //  └─────────────────────┴───────────────────────────────────┘

    private func updateSelection() {
        if inCompletionMode {
            selection = entries.first?.id
        } else if lastTokenIsBareQuoteOrBang {
            return
        } else {
            // Open and empty search keep the newest item selected, so
            // ⌃Space ↩ pastes the last copy (design §3.1).
            selection = entries.first?.id
        }
    }

    // MARK: - State

    private func scheduleSearch(_ query: String) {
        searchGeneration += 1
        let generation = searchGeneration
        // Let NSTextView finish the edit and return control to AppKit before
        // parsing the query or publishing a new result list. SearchEngine
        // immediately performs matching off the main actor; this
        // extra hop keeps the space key identical to ordinary characters.
        Task { @MainActor in
            await Task.yield()
            guard generation == searchGeneration, query == searchText else { return }
            searchEngine.search(query: query, allItems: store.items, appCatalog: appCatalog)
        }
    }

    private func resetState() {
        searchGeneration += 1
        cursorLocation = 0
        completionDismissed = false
        selection = nil
        searchText = demoQuery ?? ""
        searchEngine.search(
            query: searchText,
            allItems: store.items, appCatalog: appCatalog
        )
        updateSelection()
        DispatchQueue.main.async {
            if let idx = appDelegate.demoSelectIndex {
                appDelegate.demoSelectIndex = nil
                moveSelection(toAbsolute: idx)
            }
        }
    }

    // MARK: - Keyboard

    private func handleKey(_ press: KeyPress) -> KeyPress.Result {
        // While the search field is focused, its field editor receives every
        // key through the input context first; search commands then arrive
        // through SearchFieldController's doCommandBy. Never pre-empt it here.
        if appDelegate.panel?.firstResponder is NSTextView {
            return .ignored
        }
        if press.modifiers.contains(.command), press.characters == "," {
            appDelegate.showSettings()
            return .handled
        }
        let ctrl = press.modifiers.contains(.control)

        switch press.key {
        case .return, .tab:
            return .ignored // NSTextView.doCommand(by:) owns completion keys.
        case .space:
            completionDismissed = true
            return .ignored
        case .escape:
            if inCompletionMode {
                completionDismissed = true
                selection = nil
            } else {
                onDismiss()
            }
            return .handled
        case .upArrow:
            moveSelection(by: -1)
            return .handled
        case .downArrow:
            moveSelection(by: 1)
            return .handled
        case .pageUp:
            moveSelection(by: -10)
            return .handled
        case .pageDown:
            moveSelection(by: 10)
            return .handled
        case .home:
            moveSelection(toAbsolute: 0)
            return .handled
        case .end:
            moveSelection(toAbsolute: entries.count - 1)
            return .handled
        default:
            break
        }
        if ctrl {
            switch press.characters {
            case "n", "j": moveSelection(by: 1); return .handled
            case "p", "k": moveSelection(by: -1); return .handled
            case "d": moveSelection(by: 5); return .handled
            case "u": moveSelection(by: -5); return .handled
            default: break
            }
        }
        return .ignored
    }

    // MARK: - Logic

    private func moveSelection(by offset: Int) {
        let list = entries
        guard !list.isEmpty else { return }
        guard let currentIdx = list.firstIndex(where: { $0.id == selection }) else {
            selection = offset > 0 ? list.first?.id : list.last?.id
            return
        }
        // At the ends, holding the key must not recompute anything
        // (用户反馈 #5): the index stays put and no state is written.
        guard let next = SelectionStepper.nextIndex(
            current: currentIdx, count: list.count, offset: offset
        ), next != currentIdx else { return }
        selection = list[next].id
    }

    private func moveSelection(toAbsolute idx: Int) {
        let list = entries
        guard !list.isEmpty else { return }
        let clamped = max(0, min(list.count - 1, idx))
        guard clamped != list.firstIndex(where: { $0.id == selection }) else { return }
        selection = list[clamped].id
    }

    private func confirmSelection() {
        guard let sel = selection,
              let entry = entries.first(where: { $0.id == sel }) else {
            return
        }

        switch entry {
        case .completion(let candidate, _):
            applyCompletion(candidate.replacement)
        case .item(let item):
            onPaste(item)
            onDismiss()
            appDelegate.autoPasteIfEnabled()
        }
    }

    /// A completion chosen in the list. The candidates came from
    /// `searchText`; the field applies it only if it still holds that text.
    private func applyCompletion(_ completion: String) {
        let result = CompletionReplacement.apply(completion, to: searchText, cursor: cursorLocation)
        guard appDelegate.searchFieldController?.applyCompletion(
            expected: searchText, text: result.text, cursor: result.cursor) == true else { return }
        acceptCompletion(text: result.text, cursor: result.cursor)
    }

    private func acceptCompletion(text: String, cursor: Int) {
        searchText = text
        cursorLocation = cursor
        completionDismissed = true
        scheduleSearch(text)
        selection = searchEngine.results.first.map { "item-\($0.id)" }
    }
}

/// Keeps AppKit's text editor in a small SwiftUI subtree. The parent panel
/// receives each native edit without a timer. The field remains the sole
/// text source; result publication happens later on the search worker.
private struct SearchBarView: View {
    let appCatalog: [AppSearchEntry]
    let selectedCompletion: () -> String?
    let onCompletion: (String, Int) -> Void
    let onConfirmResult: () -> Void
    let onCancel: () -> Void
    let onChange: (String) -> Void
    let onSelectionChange: (Int) -> Void
    let onSpace: () -> Void
    let onMove: (Int) -> Void
    let onMoveToEnd: (Bool) -> Void
    /// Mirror of the field's text, reported by the field. Never written back.
    @State private var draft = ""

    var body: some View {
        HStack(spacing: 10) {
            SearchFieldEditor(appCatalog: appCatalog,
                              onTextChange: { draft = $0; onChange($0) },
                              onSelectionChange: onSelectionChange, onSpace: onSpace,
                              selectedCompletion: selectedCompletion,
                              onCompletion: { text, cursor in
                                  draft = text
                                  onCompletion(text, cursor)
                              }, onConfirmResult: onConfirmResult, onCancel: onCancel,
                              onMove: onMove, onMoveToEnd: onMoveToEnd)
                .frame(maxWidth: .infinity)
                .frame(height: Metrics.searchInputHeight)
            if draft.isEmpty {
                HStack(spacing: 12) {
                    syntaxHint("#", L10n.s("search.hint.type"))
                    syntaxHint("@", L10n.s("search.hint.time"))
                    syntaxHint(">", L10n.s("search.hint.app"))
                }
            }
        }
        .padding(.horizontal, Metrics.contentPadding)
        .frame(height: Metrics.searchHeight)
    }

    private func syntaxHint(_ key: String, _ label: String) -> some View {
        HStack(spacing: 3) {
            Text(key).font(.system(size: 11, weight: .semibold, design: .monospaced))
                .foregroundStyle(Color.secondary)
            Text(label).font(.system(size: 12)).foregroundStyle(Color.secondary.opacity(0.55))
        }
    }
}

/// SwiftUI bridge for the native search field. AppKit's field editor owns
/// editing and input methods. SwiftUI only receives the text; updateNSView
/// never writes to the field.
private struct SearchFieldEditor: NSViewRepresentable {
    let appCatalog: [AppSearchEntry]
    let onTextChange: (String) -> Void
    let onSelectionChange: (Int) -> Void
    let onSpace: () -> Void
    let selectedCompletion: () -> String?
    let onCompletion: (String, Int) -> Void
    let onConfirmResult: () -> Void
    let onCancel: () -> Void
    let onMove: (Int) -> Void
    let onMoveToEnd: (Bool) -> Void

    @MainActor final class Coordinator {
        let controller = SearchFieldController()
    }

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeNSView(context: Context) -> SearchField {
        let field = SearchField.make()
        let controller = context.coordinator.controller
        controller.attach(field)
        configure(controller)
        return field
    }

    func updateNSView(_ field: SearchField, context: Context) {
        configure(context.coordinator.controller)
    }

    private func configure(_ controller: SearchFieldController) {
        if controller.appCatalog != appCatalog { controller.appCatalog = appCatalog }
        controller.selectedCompletion = selectedCompletion
        controller.onTextChange = onTextChange
        controller.onSelectionChange = onSelectionChange
        controller.onSpace = onSpace
        controller.onCompletion = onCompletion
        controller.onConfirmResult = onConfirmResult
        controller.onCancel = onCancel
        controller.onMove = onMove
        controller.onMoveToEnd = onMoveToEnd
    }
}
