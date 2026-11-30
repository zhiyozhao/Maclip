import AppKit
import MaclipCore

/// The search box is a standard single-line NSTextField. While it is focused,
/// AppKit's window field editor owns editing, marked text and the input
/// context, exactly as for any other text field.
///
/// Rules that keep input methods working:
/// - Maclip never edits the field editor's text while it has marked text.
/// - Syntax colors are TextKit 2 rendering attributes (display only); the
///   text storage is never mutated to color tokens.
/// - Search commands run from `control(_:textView:doCommandBy:)`, which AppKit
///   calls only after the input context declined the key.
/// - The field is the only source of truth for the query. SwiftUI receives
///   the text and never writes it back. Maclip writes to the field only to
///   reset a new session or apply a completion the user chose, and only if
///   the field still holds the text that write was based on.
@MainActor
final class SearchField: NSTextField {
    /// The controller that owns this field's delegate callbacks.
    private(set) weak var controller: SearchFieldController?
    fileprivate func setController(_ controller: SearchFieldController) { self.controller = controller }

    static func make() -> SearchField {
        let field = SearchField(string: "")
        field.isEditable = true
        field.isSelectable = true
        field.isBordered = false
        field.isBezeled = false
        field.drawsBackground = false
        field.focusRingType = .none
        field.font = .systemFont(ofSize: Metrics.searchFont)
        field.textColor = .labelColor
        field.usesSingleLineMode = true
        field.maximumNumberOfLines = 1
        field.lineBreakMode = .byClipping
        field.cell?.wraps = false
        field.cell?.isScrollable = true
        field.allowsEditingTextAttributes = false
        field.importsGraphics = false
        field.setAccessibilityLabel(L10n.s("search.accessibility"))
        field.placeholderString = nil
        field.setContentHuggingPriority(.defaultLow, for: .horizontal)
        field.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        return field
    }

    /// The active field editor, or nil while the field is not being edited.
    var editor: NSTextView? { currentEditor() as? NSTextView }

    /// Text currently shown, read from the field editor while editing so that
    /// NSControl never has to validate an in-progress edit.
    var currentText: String { editor?.string ?? stringValue }
}

/// Pure Tab/Return completion rule shared by key handling and tests.
enum SearchCompletionKey {
    static func apply(text: String, cursor: Int, apps: [AppSearchEntry],
                      selected: String?) -> (text: String, cursor: Int)? {
        let ns = text as NSString
        let cursor = min(max(cursor, 0), ns.length)
        // At an inserted separator the word is committed: Tab is a no-op and
        // Return resumes its normal result-confirmation behavior.
        guard cursor == 0 || ns.character(at: cursor - 1) != 0x20 else { return nil }
        var start = cursor
        while start > 0 && ns.character(at: start - 1) != 0x20 { start -= 1 }
        var end = cursor
        while end < ns.length && ns.character(at: end) != 0x20 { end += 1 }
        let token = ns.substring(with: NSRange(location: start, length: end - start))
        let candidates = SearchSyntax.completions(for: token, apps: apps)
        guard !candidates.isEmpty else { return nil }
        let candidate = candidates.first { $0.replacement == selected } ?? candidates[0]
        return CompletionReplacement.apply(candidate.replacement, to: text, cursor: cursor)
    }

    /// UTF-16 ranges of tokens that classify as search syntax.
    static func syntaxRanges(in text: String, apps: [AppSearchEntry]) -> [NSRange] {
        let ns = text as NSString
        var ranges: [NSRange] = []
        var start = 0
        while start < ns.length {
            while start < ns.length && ns.character(at: start) == 0x20 { start += 1 }
            guard start < ns.length else { break }
            var end = start
            while end < ns.length && ns.character(at: end) != 0x20 { end += 1 }
            let range = NSRange(location: start, length: end - start)
            if case .fuzzy = SearchSyntax.classify(ns.substring(with: range), apps: apps) {
            } else {
                ranges.append(range)
            }
            start = end
        }
        return ranges
    }
}

/// Owns the field's delegate callbacks. The SwiftUI representable wires these
/// closures to the panel; tests can use it directly with a plain window.
@MainActor
final class SearchFieldController: NSObject, NSTextFieldDelegate {
    var appCatalog: [AppSearchEntry] = [] { didSet { recolor() } }
    var selectedCompletion: (() -> String?)?
    var onTextChange: ((String) -> Void)?
    var onSelectionChange: ((Int) -> Void)?
    var onSpace: (() -> Void)?
    var onCompletion: ((String, Int) -> Void)?
    var onConfirmResult: (() -> Void)?
    var onCancel: (() -> Void)?
    var onMove: ((Int) -> Void)?
    /// true = first row, false = last row.
    var onMoveToEnd: ((Bool) -> Void)?

    weak var field: SearchField?
    /// Last text this controller reported (or applied); SwiftUI compares
    /// against it to detect programmatic changes without reading the editor.
    private(set) var lastText = ""
    private var applyingText = false
    private weak var observedEditor: NSTextView?
    private var selectionObserver: NSObjectProtocol?

    private var diagnosticObserver: NSObjectProtocol?

    func attach(_ field: SearchField) {
        self.field = field
        field.delegate = self
        field.setController(self)
        if DiagnosticMode.enabled, diagnosticObserver == nil {
            // Diagnostic screenshots only: drive the query without keys.
            diagnosticObserver = NotificationCenter.default.addObserver(
                forName: DiagnosticMode.queryChanged, object: nil, queue: .main) { [weak self] note in
                let query = note.object as? String
                MainActor.assumeIsolated {
                    guard let self, let query else { return }
                    self.write(query, cursor: query.utf16.count)
                }
            }
        }
    }

    // MARK: Writes into the field (the only ones that exist)

    /// Session reset, before the panel becomes key. Discards any leftover
    /// composition; skips the write if the field changed without telling us.
    @discardableResult
    func resetForNewSession(text: String = "") -> Bool {
        guard let field else { return false }
        if let editor = field.editor, editor.hasMarkedText() {
            editor.inputContext?.discardMarkedText()
            if editor.hasMarkedText() { editor.unmarkText() }
        }
        guard field.currentText == lastText else { return false }
        write(text, cursor: text.utf16.count)
        return true
    }

    /// A completion the user picked from the list. `expected` is the text the
    /// candidates were computed from; if the user typed since, do nothing.
    @discardableResult
    func applyCompletion(expected: String, text: String, cursor: Int) -> Bool {
        guard let field, field.editor?.hasMarkedText() != true,
              field.currentText == expected else { return false }
        write(text, cursor: cursor)
        return true
    }

    private func write(_ text: String, cursor: Int) {
        guard setText(text, cursor: cursor) else { return }
        onTextChange?(text)
        onSelectionChange?(min(max(cursor, 0), text.utf16.count))
    }

    /// Low-level replace used by the gated writes above (and by tests).
    /// Never runs while an input method has marked text unless
    /// `discardComposition` is set.
    @discardableResult
    func setText(_ text: String, cursor: Int, discardComposition: Bool = false) -> Bool {
        guard let field else { return false }
        if let editor = field.editor, editor.hasMarkedText() {
            guard discardComposition else { return false }
            editor.inputContext?.discardMarkedText()
            if editor.hasMarkedText() { editor.unmarkText() }
        }
        applyingText = true
        defer { applyingText = false }
        let location = min(max(cursor, 0), text.utf16.count)
        if let editor = field.editor {
            editor.string = text
            editor.setSelectedRange(NSRange(location: location, length: 0))
            editor.scrollRangeToVisible(editor.selectedRange())
        } else {
            field.stringValue = text
        }
        lastText = text
        recolor()
        return true
    }

    // MARK: NSTextFieldDelegate

    func controlTextDidBeginEditing(_ obj: Notification) {
        guard let editor = field?.editor else { return }
        observe(editor)
    }

    func controlTextDidEndEditing(_ obj: Notification) {
        if let observer = selectionObserver { NotificationCenter.default.removeObserver(observer) }
        selectionObserver = nil
        observedEditor?.textLayoutManager?.renderingAttributesValidator = nil
        observedEditor = nil
    }

    func controlTextDidChange(_ obj: Notification) {
        guard !applyingText, let field, let editor = field.editor else { return }
        observe(editor)
        // Composition updates normally arrive through setMarkedText without
        // this notification. If one does arrive while marked, report nothing:
        // the committed text follows when the input method finishes.
        guard !editor.hasMarkedText() else { return }
        let text = editor.string
        if text.unicodeScalars.contains(where: { $0 == "\n" || $0 == "\r" || $0 == "\t" }) {
            // Pasted/dropped line breaks: normalize after AppKit finishes the
            // edit, and only if nothing was typed in between.
            DispatchQueue.main.async { [weak self] in self?.normalizeLineBreaks(expected: text) }
            return
        }
        let cursor = editor.selectedRange().location
        if text.utf16.count == lastText.utf16.count + 1, cursor > 0,
           (text as NSString).character(at: cursor - 1) == 0x20 {
            onSpace?()
        }
        lastText = text
        // Color from the field editor's text, in this callback, before the
        // frame for this key is drawn. Nothing here goes through SwiftUI.
        recolor()
        onTextChange?(text)
        onSelectionChange?(cursor)
    }

    func control(_ control: NSControl, textView: NSTextView, doCommandBy selector: Selector) -> Bool {
        // The input method had the first chance at this key. Anything still
        // composing belongs to it and to the field editor's defaults.
        guard !textView.hasMarkedText() else { return false }
        let event = (textView.window as? KeyablePanel)?.dispatchingKeyEvent ?? NSApp.currentEvent
        if let event, event.type == .keyDown,
           event.modifierFlags.intersection([.command, .option, .control, .shift]) == .control {
            switch event.charactersIgnoringModifiers?.lowercased() {
            case "n", "j": onMove?(1); return true
            case "p", "k": onMove?(-1); return true
            case "d": onMove?(5); return true
            case "u": onMove?(-5); return true
            default: break
            }
        }
        switch selector {
        case #selector(NSResponder.insertTab(_:)), #selector(NSResponder.insertNewline(_:)):
            if let result = SearchCompletionKey.apply(text: textView.string,
                    cursor: textView.selectedRange().location, apps: appCatalog,
                    selected: selectedCompletion?()) {
                setText(result.text, cursor: result.cursor)
                onCompletion?(result.text, result.cursor)
            } else if selector == #selector(NSResponder.insertNewline(_:)) {
                onConfirmResult?()
            }
            return true // Never insert a literal Tab/newline or move focus.
        case #selector(NSResponder.insertBacktab(_:)), #selector(NSResponder.insertLineBreak(_:)),
             #selector(NSResponder.insertNewlineIgnoringFieldEditor(_:)),
             #selector(NSResponder.insertTabIgnoringFieldEditor(_:)):
            return true
        case #selector(NSResponder.cancelOperation(_:)):
            onCancel?()
            return true
        case #selector(NSResponder.moveUp(_:)):
            onMove?(-1); return true
        case #selector(NSResponder.moveDown(_:)):
            onMove?(1); return true
        case #selector(NSResponder.scrollPageUp(_:)), #selector(NSResponder.pageUp(_:)):
            onMove?(-10); return true
        case #selector(NSResponder.scrollPageDown(_:)), #selector(NSResponder.pageDown(_:)):
            onMove?(10); return true
        case #selector(NSResponder.scrollToBeginningOfDocument(_:)):
            onMoveToEnd?(true); return true
        case #selector(NSResponder.scrollToEndOfDocument(_:)):
            onMoveToEnd?(false); return true
        default:
            return false
        }
    }

    // MARK: Private

    private func observe(_ editor: NSTextView) {
        guard observedEditor !== editor else { return }
        if let observer = selectionObserver { NotificationCenter.default.removeObserver(observer) }
        observedEditor = editor
        editor.allowsUndo = false
        // A search query is not prose. Text checking also rewrites the
        // field editor's rendering attributes, which would erase syntax colors.
        editor.isContinuousSpellCheckingEnabled = false
        editor.isGrammarCheckingEnabled = false
        editor.isAutomaticSpellingCorrectionEnabled = false
        editor.isAutomaticTextReplacementEnabled = false
        editor.isAutomaticQuoteSubstitutionEnabled = false
        editor.isAutomaticDashSubstitutionEnabled = false
        editor.isAutomaticTextCompletionEnabled = false
        editor.inlinePredictionType = .no
        editor.enabledTextCheckingTypes = 0
        selectionObserver = NotificationCenter.default.addObserver(
            forName: NSTextView.didChangeSelectionNotification, object: editor, queue: nil
        ) { [weak self, weak editor] _ in
            MainActor.assumeIsolated {
                guard let self, let editor, !self.applyingText, !editor.hasMarkedText() else { return }
                self.onSelectionChange?(editor.selectedRange().location)
            }
        }
        if let layout = editor.textLayoutManager {
            // Re-applied whenever TextKit 2 re-validates a laid-out fragment.
            layout.renderingAttributesValidator = { [weak self, weak editor] layout, fragment in
                MainActor.assumeIsolated {
                    guard let self, let editor else { return }
                    self.applyColors(editor, layout, within: fragment.rangeInElement)
                }
            }
        }
        recolor()
    }

    /// Display-only recoloring; never edits the text storage.
    private func recolor() {
        guard let editor = field?.editor, !editor.hasMarkedText() else { return }
        if let layout = editor.textLayoutManager {
            // A native paste/drop can finish laying out its paragraph before
            // controlTextDidChange's deferred callback. Invalidate that cached
            // fragment, not the text storage, so its display attributes are
            // validated on this draw rather than on the next typed character.
            layout.invalidateLayout(for: layout.documentRange)
            applyColors(editor, layout, within: layout.documentRange)
        } else if let manager = editor.layoutManager {
            // TextKit 1 field editor (only if something already forced it).
            let full = NSRange(location: 0, length: (editor.string as NSString).length)
            manager.removeTemporaryAttribute(.foregroundColor, forCharacterRange: full)
            for range in SearchCompletionKey.syntaxRanges(in: editor.string, apps: appCatalog) {
                manager.addTemporaryAttribute(.foregroundColor, value: NSColor.systemBlue, forCharacterRange: range)
            }
        }
        editor.needsDisplay = true
    }

    private func applyColors(_ editor: NSTextView, _ layout: NSTextLayoutManager, within area: NSTextRange) {
        guard !editor.hasMarkedText(), let content = layout.textContentManager else { return }
        layout.removeRenderingAttribute(.foregroundColor, for: area)
        let origin = content.documentRange.location
        for range in SearchCompletionKey.syntaxRanges(in: editor.string, apps: appCatalog) {
            guard let start = content.location(origin, offsetBy: range.location),
                  let end = content.location(start, offsetBy: range.length),
                  let tokens = NSTextRange(location: start, end: end),
                  let visible = tokens.intersection(area) else { continue }
            layout.addRenderingAttribute(.foregroundColor, value: NSColor.systemBlue, for: visible)
        }
    }

    private func normalizeLineBreaks(expected: String) {
        guard let editor = field?.editor, !editor.hasMarkedText(), editor.string == expected else { return }
        let text = editor.string
        let normalized = SearchInputNormalization.pasted(text
            .replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\r", with: "\n"))
        guard normalized != text else { return }
        let cursor = editor.selectedRange().location
        write(normalized, cursor: cursor)
    }
}
