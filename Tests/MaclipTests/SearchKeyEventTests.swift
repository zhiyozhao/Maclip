import AppKit
import MaclipCore
import Testing
import Darwin
@testable import Maclip

/// Key routing and editing tests for the native search field.
///
/// These are protocol and responder tests. Tests that call setMarkedText or
/// script an input context do not reproduce a real input method starting a
/// composition; they only check that Maclip stays out of the field editor's
/// way. Real IME behavior is verified separately on the device.
@MainActor
@Suite(.serialized) struct SearchKeyEventTests {
    static func event(_ code: UInt16, characters: String, ignoringModifiers: String? = nil,
                      modifiers: NSEvent.ModifierFlags = [], window: NSWindow) -> NSEvent {
        NSEvent.keyEvent(with: .keyDown, location: .zero,
            modifierFlags: modifiers, timestamp: ProcessInfo.processInfo.systemUptime,
            windowNumber: window.windowNumber, context: nil,
            characters: characters, charactersIgnoringModifiers: ignoringModifiers ?? characters,
            isARepeat: false, keyCode: code)!
    }

    static func sendThroughApp(_ code: UInt16, characters: String, ignoringModifiers: String? = nil,
                               modifiers: NSEvent.ModifierFlags = [], window: NSWindow) {
        window.sendEvent(event(code, characters: characters, ignoringModifiers: ignoringModifiers,
                               modifiers: modifiers, window: window))
    }

    static func type(_ text: String, window: NSWindow) {
        for character in text {
            let value = String(character)
            sendThroughApp(value == " " ? 49 : 0, characters: value, window: window)
        }
    }

    // MARK: Completion and commands

    @Test func tabAndReturnCompleteThroughFieldEditorCommands() {
        let h = FieldHarness()
        h.controller.appCatalog = [AppSearchEntry(bundleID: "com.apple.Notes", currentName: "备忘录", pinyin: "beiwanglu")]
        let cases = [("#i", "#image "), ("#te", "#text "), ("#图", "#image "),
                     ("@", "@10m "), ("@3", "@3m "), ("@3h", "@3h "),
                     (">", ">备忘录 "), (">bei", ">备忘录 "), (">备忘录", ">备忘录 ")]
        for (code, key) in [(UInt16(48), "\t"), (UInt16(36), "\r")] {
            for (input, expected) in cases {
                h.controller.setText(input, cursor: input.utf16.count, discardComposition: true)
                Self.sendThroughApp(code, characters: key, window: h.panel)
                #expect(h.editor.string == expected, "\(input) keyCode=\(code)")
                #expect(h.editor.selectedRange().location == expected.utf16.count)
                #expect(!h.editor.string.contains("\t") && !h.editor.string.contains("\n"))
                #expect(h.panel.firstResponder === h.editor, "Tab/Return must not end editing")
                Self.sendThroughApp(7, characters: "x", window: h.panel)
                #expect(h.editor.string == expected + "x")
            }
        }
        for (code, key) in [(UInt16(48), "\t"), (UInt16(36), "\r")] {
            h.controller.setText("hello #i words", cursor: 8, discardComposition: true)
            Self.sendThroughApp(code, characters: key, window: h.panel)
            #expect(h.editor.string == "hello #image words")
            #expect(h.editor.selectedRange().location == 13)
        }
        h.controller.setText("@3", cursor: 2, discardComposition: true)
        h.controller.selectedCompletion = { "@3h" }
        Self.sendThroughApp(36, characters: "\r", window: h.panel)
        #expect(h.editor.string == "@3h ")
        var confirmations = 0
        h.controller.onConfirmResult = { confirmations += 1 }
        Self.sendThroughApp(48, characters: "\t", window: h.panel)
        #expect(h.editor.string == "@3h ")
        #expect(confirmations == 0)
        Self.sendThroughApp(36, characters: "\r", window: h.panel)
        #expect(confirmations == 1)
    }

    @Test func incompleteAdvancedTermsStayPlainUntilRealCompletion() {
        let h = FieldHarness()
        h.controller.appCatalog = [AppSearchEntry(bundleID: "com.apple.Notes", currentName: "备忘录",
                                                  englishName: "Notes", bundleTail: "Notes",
                                                  pinyin: "beiwanglu", initials: "bwl")]
        h.controller.setText("#im", cursor: 3, discardComposition: true)
        Self.sendThroughApp(49, characters: " ", window: h.panel)
        #expect(SearchSyntax.classify("#im") == .fuzzy)
        #expect(h.editor.string == "#im ")

        h.controller.setText("#im", cursor: 3, discardComposition: true)
        Self.sendThroughApp(48, characters: "\t", window: h.panel)
        #expect(h.editor.string == "#image ")
        #expect(SearchSyntax.classify("#image") == .type(.image))
        #expect(SearchCompletionKey.syntaxRanges(in: "#image x", apps: []) == [NSRange(location: 0, length: 6)])
        #expect(SearchCompletionKey.syntaxRanges(in: "#im @3", apps: []).isEmpty)
        #expect(SearchSyntax.classify(">bei", apps: h.controller.appCatalog) == .fuzzy)
        #expect(SearchSyntax.classify(">notes", apps: h.controller.appCatalog) == .app(["com.apple.Notes"]))
    }

    @Test func navigationKeysAndControlShortcutsReachTheList() {
        let h = FieldHarness()
        var moves: [Int] = []
        var ends: [Bool] = []
        var cancels = 0
        h.controller.onMove = { moves.append($0) }
        h.controller.onMoveToEnd = { ends.append($0) }
        h.controller.onCancel = { cancels += 1 }
        Self.type("ab", window: h.panel)
        Self.sendThroughApp(126, characters: "\u{f700}", modifiers: [.function, .numericPad], window: h.panel)
        Self.sendThroughApp(125, characters: "\u{f701}", modifiers: [.function, .numericPad], window: h.panel)
        Self.sendThroughApp(116, characters: "\u{f72c}", modifiers: .function, window: h.panel)
        Self.sendThroughApp(121, characters: "\u{f72d}", modifiers: .function, window: h.panel)
        Self.sendThroughApp(115, characters: "\u{f729}", modifiers: .function, window: h.panel)
        Self.sendThroughApp(119, characters: "\u{f72b}", modifiers: .function, window: h.panel)
        for (code, ch) in [(UInt16(45), "n"), (38, "j"), (35, "p"), (40, "k"), (2, "d"), (32, "u")] {
            let control = String(UnicodeScalar(UInt8(ch.unicodeScalars.first!.value) & 0x1f))
            Self.sendThroughApp(code, characters: control, ignoringModifiers: ch, modifiers: .control, window: h.panel)
        }
        Self.sendThroughApp(53, characters: "\u{1b}", window: h.panel)
        #expect(moves == [-1, 1, -10, 10, 1, 1, -1, -1, 5, -5])
        #expect(ends == [true, false])
        #expect(cancels == 1)
        #expect(h.editor.string == "ab", "Control-K/D must not edit the query")
    }

    @Test func wordThenSpaceNativeKeysStayUnderOneFrame() {
        let h = FieldHarness()
        var samples: [String: [Double]] = [:]
        for _ in 0..<50 {
            h.controller.setText("", cursor: 0, discardComposition: true)
            for character in ["n", "i", "c", "e", " "] {
                let start = ProcessInfo.processInfo.systemUptime
                Self.sendThroughApp(character == " " ? 49 : 0, characters: character, window: h.panel)
                samples[character, default: []].append((ProcessInfo.processInfo.systemUptime - start) * 1000)
            }
            #expect(h.editor.string == "nice ")
        }
        for character in ["n", "i", "c", "e", " "] {
            let sorted = samples[character]!.sorted()
            let p95 = sorted[Int(Double(sorted.count) * 0.95)]
            print("NATIVE_INPUT key=\(String(reflecting: character)) n=\(sorted.count) p95=\(p95)ms")
            #expect(p95 < 16)
        }
    }

    @Test func unifiedMatcherNativeTypingAndResultLatencyAtLibraryAndDocumentScale() async throws {
        let h = FieldHarness()
        let engine = SearchEngine()
        // Initialize AppKit's lazy text-input services before measuring the
        // per-key hot path. This is the same warm input path as the existing
        // 50-trial native-key benchmark, not a matcher/function shortcut.
        Self.type("warmup", window: h.panel)
        h.controller.setText("", cursor: 0, discardComposition: true)
        let scroll = PreviewTextBody.makeScrollView()
        scroll.frame = NSRect(x: 0, y: 0, width: 343, height: 320)
        let preview = PreviewTextBody.Coordinator()
        defer { preview.cancel() }
        let long = "收货地址\n" + String(repeating: "synthetic line 你好 0123456789\n", count: 39_999) + "END"
        let history = (0..<1_300).map { index in
            ClipboardItem(id: Int64(index), timestamp: Date(), type: index.isMultiple(of: 17) ? .file : .text,
                textContent: "abc def 苹果 59 系列 收货地址 备忘录 \(index)",
                imageData: index.isMultiple(of: 19) ? Data([0x00]) : nil,
                filePaths: index.isMultiple(of: 17) ? ["/tmp/收货地址-\(index).txt"] : [], appSource: nil)
        }
        let large = [ClipboardItem(id: 9_999, timestamp: Date(), type: .text, textContent: long,
                                   imageData: nil, filePaths: [], appSource: nil)]
        for (name, records) in [("library1300", history), ("document40001", large)] {
            let preparing = ProcessInfo.processInfo.systemUptime
            for record in records { await record.matchIndex.waitUntilPrepared() }
            print("UNIT_READY scenario=\(name) remaining_ms=\((ProcessInfo.processInfo.systemUptime-preparing)*1000)")
            var input: [Double] = []
            var refresh: [Double] = []
            h.controller.onTextChange = { query in
                let start = ProcessInfo.processInfo.systemUptime
                engine.search(query: query, allItems: records)
                let scheduled = ProcessInfo.processInfo.systemUptime
                preview.update(text: records[0].searchableText, query: query, scroll: scroll, index: records[0].matchIndex)
                let elapsed = (ProcessInfo.processInfo.systemUptime - start) * 1000
                if elapsed > 8 {
                    print("UNIT_SCHEDULE scenario=\(name) query=\(query) search_ms=\((scheduled-start)*1000) total_ms=\(elapsed)")
                }
            }
            for _ in 0..<20 {
                h.controller.setText("", cursor: 0, discardComposition: true)
                engine.results = []
                var lastKey = 0.0
                for character in "shdz" {
                    lastKey = ProcessInfo.processInfo.systemUptime
                    Self.sendThroughApp(0, characters: String(character), window: h.panel)
                    input.append((ProcessInfo.processInfo.systemUptime - lastKey) * 1000)
                    if input.last! > 8 { print("UNIT_KEY scenario=\(name) char=\(character) ms=\(input.last!)") }
                    try? await Task.sleep(for: .milliseconds(20))
                }
                await engine.waitForSearch()
                #expect(!engine.results.isEmpty)
                refresh.append((ProcessInfo.processInfo.systemUptime - lastKey) * 1000)
                #expect(h.editor.string == "shdz")
            }
            input.sort(); refresh.sort()
            let p95 = input[Int(Double(input.count) * 0.95)]
            print("UNIT_INPUT scenario=\(name) n=\(input.count) main_p95_ms=\(p95) result_p95_ms=\(refresh.last!)")
            #expect(p95 < 16)
            preview.cancel()
        }
    }

    @Test func continuousNativeTypingCpuAndDrainLatency() async throws {
        func cpuSeconds() -> Double {
            var usage = rusage()
            getrusage(RUSAGE_SELF, &usage)
            return Double(usage.ru_utime.tv_sec + usage.ru_stime.tv_sec)
                + Double(usage.ru_utime.tv_usec + usage.ru_stime.tv_usec) / 1_000_000
        }
        func p95(_ values: [Double]) -> Double {
            let sorted = values.sorted()
            return sorted[min(sorted.count - 1, Int(Double(sorted.count) * 0.95))]
        }
        let h = FieldHarness()
        let engine = SearchEngine()
        Self.type("warmup", window: h.panel)
        h.controller.setText("", cursor: 0, discardComposition: true)
        var records = (0..<1_300).map { index in
            ClipboardItem(id: Int64(index), timestamp: Date(), type: .text,
                textContent: "abc def 苹果 59 系列 收货地址 备忘录 \(index)",
                imageData: nil, filePaths: [], appSource: nil)
        }
        records.append(ClipboardItem(id: 9_999, timestamp: Date(), type: .text,
            textContent: "收货地址\n" + String(repeating: "synthetic line 你好 abcdefghijklmnopqrstuvwxyz\n", count: 39_999) + "END",
            imageData: nil, filePaths: [], appSource: nil))
        for item in records { await item.matchIndex.waitUntilPrepared() }
        h.controller.onTextChange = { engine.search(query: $0, allItems: records) }
        let duration = Double(ProcessInfo.processInfo.environment["MACLIP_SEARCH_SOAK_SECONDS"] ?? "2") ?? 2
        var keys: [Double] = []
        let started = ProcessInfo.processInfo.systemUptime
        let cpu = cpuSeconds()
        var index = 0
        while ProcessInfo.processInfo.systemUptime - started < duration {
            let key = ProcessInfo.processInfo.systemUptime
            if index % 8 < 4 {
                Self.sendThroughApp(0, characters: String(Array("shdz")[index % 8]), window: h.panel)
            } else {
                Self.sendThroughApp(51, characters: "\u{7f}", window: h.panel)
            }
            keys.append((ProcessInfo.processInfo.systemUptime - key) * 1000)
            index += 1
            try await Task.sleep(for: .milliseconds(20))
        }
        await engine.waitForSearch()
        let elapsed = ProcessInfo.processInfo.systemUptime - started
        print("SEARCH_SOAK seconds=\(elapsed) keys=\(keys.count) cpu_percent=\((cpuSeconds()-cpu)/elapsed*100) main_p95_ms=\(p95(keys))")
        var drain: [Double] = []
        var single: [Double] = []
        for _ in 0..<20 {
            h.controller.setText("", cursor: 0, discardComposition: true)
            engine.search(query: "", allItems: records)
            var lastKey = 0.0
            for character in "shdz" {
                lastKey = ProcessInfo.processInfo.systemUptime
                Self.sendThroughApp(0, characters: String(character), window: h.panel)
                try await Task.sleep(for: .milliseconds(20))
            }
            await engine.waitForSearch()
            drain.append((ProcessInfo.processInfo.systemUptime-lastKey)*1000)
            #expect(!engine.results.isEmpty)
            h.controller.setText("", cursor: 0, discardComposition: true)
            engine.search(query: "", allItems: records)
            let firstKey = ProcessInfo.processInfo.systemUptime
            Self.sendThroughApp(0, characters: "s", window: h.panel)
            await engine.waitForSearch()
            single.append((ProcessInfo.processInfo.systemUptime-firstKey)*1000)
            #expect(!engine.results.isEmpty)
        }
        print("SEARCH_DRAIN n=20 final_key_p95_ms=\(p95(drain)) single_key_p95_ms=\(p95(single))")
        #expect(p95(keys) < 16)
    }

    @Test func fieldIsSingleLineWithoutPlaceholder() {
        let field = SearchField.make()
        #expect(field.usesSingleLineMode)
        #expect(field.cell?.isScrollable == true)
        #expect(field.cell?.wraps == false)
        #expect(field.placeholderAttributedString == nil)
        #expect(field.placeholderString == nil)
        let h = FieldHarness()
        h.controller.setText(String(repeating: "很长的搜索文本 ", count: 40), cursor: 0)
        h.controller.setText("", cursor: 0, discardComposition: true)
        #expect(h.field.currentText.isEmpty)
    }

    @Test func pastedLineBreaksBecomeSpaces() async {
        let h = FieldHarness()
        var reported: [String] = []
        h.controller.onTextChange = { reported.append($0) }
        h.editor.insertText("a\nb\tc", replacementRange: h.editor.selectedRange())
        await settle(h.panel)
        #expect(h.editor.string == "a b c")
        #expect(reported.last == "a b c")
    }

    @Test func pasteAndDropColorSyntaxWithoutAnotherKeystroke() async {
        let h = FieldHarness()
        let pb = NSPasteboard(name: .init("maclip-paste-color-\(UUID().uuidString)"))
        defer { pb.releaseGlobally() }
        for path in ["insert", "paste", "drop", "rich"] {
            h.controller.setText("", cursor: 0, discardComposition: true)
            if path == "insert" {
                h.editor.insertText("#image xx", replacementRange: h.editor.selectedRange())
            } else {
                pb.clearContents()
                if path == "rich" {
                    let rich = NSAttributedString(string: "#image xx", attributes: [
                        .foregroundColor: NSColor.labelColor, .font: NSFont.systemFont(ofSize: 22)
                    ])
                    let data = try! rich.data(from: NSRange(location: 0, length: rich.length),
                                             documentAttributes: [.documentType: NSAttributedString.DocumentType.rtf])
                    pb.setData(data, forType: .rtf)
                } else { pb.setString("#image xx", forType: .string) }
                #expect(h.editor.readSelection(from: pb, type: path == "rich" ? .rtf : .string), "\(path)")
            }
            await settle(h.panel)
            #expect(h.field.currentText == "#image xx", "\(path)")
            #expect(h.controller.lastText == "#image xx", "\(path) must publish native edits")
            #expect(Self.bluePixels(in: h.editor, maxX: 70) > 50, "\(path): token pixels, excluding the caret")
        }
    }

    @Test func commandVPasteRecolorsThroughKeyEquivalent() async {
        let editor = TestFieldEditor()
        let h = FieldHarness(editor: editor)
        editor.commandPasteboard.setString("#image xx", forType: .string)
        let event = Self.event(9, characters: "v", modifiers: .command, window: h.panel)
        #expect(h.panel.performKeyEquivalent(with: event))
        await settle(h.panel)
        #expect(h.controller.lastText == "#image xx")
        #expect(Self.bluePixels(in: editor, maxX: 70) > 50)
    }

    @Test func nativeDragDestinationRecolorsWithoutTyping() async {
        let h = FieldHarness()
        let board = NSPasteboard(name: .init("maclip-drag-color-\(UUID().uuidString)"))
        defer { board.releaseGlobally() }
        board.setString("#image xx", forType: .string)
        let drag = SearchTestDrag(pasteboard: board, window: h.panel, location: .init(x: 20, y: 25))
        _ = h.editor.draggingEntered(drag)
        #expect(h.editor.prepareForDragOperation(drag))
        #expect(h.editor.performDragOperation(drag))
        h.editor.concludeDragOperation(drag)
        await settle(h.panel)
        #expect(h.controller.lastText == "#image xx")
        // AppKit selects the dropped text. Its selection foreground takes
        // precedence on screen; inspect the underlying rendering color before
        // moving the caret with a real arrow key (no new character inserted).
        let layout = h.editor.textLayoutManager!
        var blue = false
        layout.enumerateRenderingAttributes(from: layout.documentRange.location, reverse: false) { _, attributes, _ in
            if let color = attributes[.foregroundColor] as? NSColor, color == .systemBlue { blue = true }
            return true
        }
        #expect(blue)
        Self.sendThroughApp(124, characters: "\u{f703}", modifiers: [.function, .numericPad], window: h.panel)
        #expect(Self.bluePixels(in: h.editor, maxX: 70) > 50)
    }

    // MARK: Gated writes

    @Test func listCompletionWritesOnlyIfFieldStillHoldsItsSourceText() {
        let h = FieldHarness()
        var reported: [String] = []
        h.controller.onTextChange = { reported.append($0) }
        Self.type("#i", window: h.panel)
        // Candidates computed from a stale query ("#") must not overwrite "#i".
        #expect(!h.controller.applyCompletion(expected: "#", text: "#image ", cursor: 7))
        #expect(h.editor.string == "#i")
        #expect(h.controller.applyCompletion(expected: "#i", text: "#image ", cursor: 7))
        #expect(h.editor.string == "#image ")
        #expect(h.editor.selectedRange().location == 7)
        #expect(reported.last == "#image ")
        h.editor.setMarkedText("ni", selectedRange: NSRange(location: 2, length: 0),
                               replacementRange: NSRange(location: NSNotFound, length: 0))
        #expect(!h.controller.applyCompletion(expected: h.editor.string, text: "x", cursor: 1))
    }

    @Test func sessionResetClearsReportsAndDiscardsComposition() {
        let h = FieldHarness()
        var reported: [String] = []
        h.controller.onTextChange = { reported.append($0) }
        Self.type("abc", window: h.panel)
        h.editor.setMarkedText("ni", selectedRange: NSRange(location: 2, length: 0),
                               replacementRange: NSRange(location: NSNotFound, length: 0))
        #expect(h.controller.resetForNewSession())
        #expect(h.editor.string.isEmpty && !h.editor.hasMarkedText())
        #expect(reported.last == "")
    }

    // MARK: Composition guards (protocol level)

    @Test func syntaxColorsNeverEditTextStorage() async {
        let h = FieldHarness()
        let storage = try! #require(h.editor.textStorage)
        var attributeEdits = 0
        let observer = NotificationCenter.default.addObserver(forName: NSTextStorage.didProcessEditingNotification,
                                                              object: storage, queue: nil) { _ in
            MainActor.assumeIsolated {
                if storage.editedMask == .editedAttributes { attributeEdits += 1 }
            }
        }
        defer { NotificationCenter.default.removeObserver(observer) }
        Self.type("#image @3h x", window: h.panel)
        await settle(h.panel)
        #expect(h.editor.string == "#image @3h x")
        #expect(attributeEdits == 0, "coloring must be display-only")
        #expect(h.editor.textLayoutManager != nil, "field editor stays on TextKit 2")
        #expect(Self.bluePixels(in: h.editor) > 50, "syntax tokens are drawn in the syntax color")
        h.controller.setText("plain", cursor: 5)
        await settle(h.panel)
        #expect(Self.bluePixels(in: h.editor) == 0)
    }

    @Test func maclipNeverRewritesTheFieldDuringComposition() async {
        let h = FieldHarness()
        var commands = 0
        h.controller.onCancel = { commands += 1 }
        h.controller.onConfirmResult = { commands += 1 }
        h.controller.onMove = { _ in commands += 1 }
        h.controller.onCompletion = { _, _ in commands += 1 }
        var reported: [String] = []
        h.controller.onTextChange = { reported.append($0) }
        h.editor.setMarkedText("ni", selectedRange: NSRange(location: 2, length: 0),
                               replacementRange: NSRange(location: NSNotFound, length: 0))
        #expect(h.editor.hasMarkedText())
        #expect(!h.controller.setText("other", cursor: 0), "programmatic text must wait for the IME")
        #expect(h.editor.string == "ni")
        // Commands that reach doCommandBy while marked belong to the editor.
        for selector in [#selector(NSResponder.insertNewline(_:)), #selector(NSResponder.insertTab(_:)),
                         #selector(NSResponder.cancelOperation(_:)), #selector(NSResponder.moveDown(_:))] {
            #expect(!h.controller.control(h.field, textView: h.editor, doCommandBy: selector))
        }
        await settle(h.panel)
        #expect(h.editor.string == "ni" && h.editor.hasMarkedText())
        #expect(reported.isEmpty)
        h.editor.insertText("你", replacementRange: NSRange(location: NSNotFound, length: 0))
        #expect(h.editor.string == "你")
        #expect(reported == ["你"])
        #expect(commands == 0)
    }

    @Test func inputContextReceivesAllKeysBeforePanelCommands() {
        let editor = TestFieldEditor()
        let h = FieldHarness(editor: editor)
        var commands = 0
        h.controller.onCancel = { commands += 1 }
        h.controller.onConfirmResult = { commands += 1 }
        h.controller.onCompletion = { _, _ in commands += 1 }
        h.controller.onMove = { _ in commands += 1 }
        let context = ScriptedInputContext(client: editor)
        editor.testContext = context
        var received: [UInt16] = []
        context.receive = { event in
            received.append(event.keyCode)
            switch event.keyCode {
            case 45: editor.setMarkedText("n", selectedRange: NSRange(location: 1, length: 0),
                                          replacementRange: NSRange(location: NSNotFound, length: 0))
            case 34: editor.setMarkedText("ni", selectedRange: NSRange(location: 2, length: 0),
                                          replacementRange: NSRange(location: NSNotFound, length: 0))
            case 53: editor.unmarkText(); editor.string = ""
            case 36: editor.insertText("你", replacementRange: NSRange(location: NSNotFound, length: 0))
            case 7: editor.insertText("x", replacementRange: NSRange(location: NSNotFound, length: 0))
            default: break // An IME owns Tab/arrows while choosing a candidate.
            }
            return true
        }
        for (code, text) in [(UInt16(45), "n"), (34, "i"), (48, "\t"),
                             (126, "\u{f700}"), (125, "\u{f701}"), (53, "\u{1b}"), (7, "x")] {
            Self.sendThroughApp(code, characters: text, window: h.panel)
        }
        #expect(received == [45, 34, 48, 126, 125, 53, 7])
        #expect(editor.string == "x")
        for (code, text) in [(UInt16(45), "n"), (34, "i"), (36, "\r")] {
            Self.sendThroughApp(code, characters: text, window: h.panel)
        }
        #expect(editor.string == "x你")
        #expect(!editor.hasMarkedText())
        #expect(commands == 0)
    }

    @Test func panelKeyEquivalentsReachFieldEditorUsingNamedPasteboard() async {
        let editor = TestFieldEditor()
        let h = FieldHarness(editor: editor)
        let pasteboard = editor.commandPasteboard
        Self.type("alpha beta", window: h.panel)
        await settle(h.panel)
        editor.setSelectedRange(NSRange(location: 2, length: 0))
        Self.sendThroughApp(0, characters: "a", modifiers: .command, window: h.panel)
        #expect(editor.selectedRange().length == editor.string.utf16.count)
        Self.sendThroughApp(8, characters: "c", modifiers: .command, window: h.panel)
        #expect(pasteboard.string(forType: .string) == "alpha beta")
        editor.setSelectedRange(NSRange(location: editor.string.utf16.count, length: 0))
        Self.sendThroughApp(9, characters: "v", modifiers: .command, window: h.panel)
        await settle(h.panel)
        #expect(editor.string == "alpha betaalpha beta")
        Self.sendThroughApp(6, characters: "z", modifiers: .command, window: h.panel)
        #expect(editor.string == "alpha betaalpha beta")
        Self.sendThroughApp(6, characters: "Z", modifiers: [.command, .shift], window: h.panel)
        #expect(editor.string == "alpha betaalpha beta")
        editor.setSelectedRange(NSRange(location: 0, length: editor.string.utf16.count))
        Self.sendThroughApp(7, characters: "x", modifiers: .command, window: h.panel)
        #expect(editor.string.isEmpty)
        #expect(pasteboard.string(forType: .string) == "alpha betaalpha beta")
    }

    // MARK: Real panel

    private func settle(_ panel: NSPanel?) async {
        for _ in 0..<8 {
            panel?.contentView?.layoutSubtreeIfNeeded()
            try? await Task.sleep(for: .milliseconds(20))
        }
    }

    private func field(in root: NSView?) -> SearchField? {
        guard let root else { return nil }
        if let field = root as? SearchField { return field }
        return root.subviews.compactMap { field(in: $0) }.first
    }

    @Test func realPanelKeepsCompositionAcrossSwiftUIUpdates() async throws {
        _ = NSApplication.shared
        let delegate = AppDelegate(storeDirectory: FileManager.default.temporaryDirectory
            .appendingPathComponent("maclip-ime-panel-\(UUID().uuidString)"))
        delegate.pasteboardDestination = NSPasteboard(name: .init("maclip-ime-panel-\(UUID().uuidString)"))
        delegate.toggleSearchPanel()
        defer { delegate.panel?.orderOut(nil) }
        await settle(delegate.panel)
        let panel = try #require(delegate.panel)
        #expect(panel.styleMask.contains(.nonactivatingPanel))
        let searchField = try #require(field(in: panel.contentView))
        let editor = try #require(searchField.editor)
        #expect(panel.firstResponder === editor)
        let storage = try #require(editor.textStorage)
        Self.type("#image ", window: panel)
        await settle(panel)
        #expect(Self.bluePixels(in: editor) > 50, "syntax colors render in the real panel")
        Self.sendThroughApp(0, characters: "a", modifiers: .command, window: panel)
        Self.sendThroughApp(51, characters: "\u{7f}", window: panel)
        await settle(panel)
        #expect(editor.string.isEmpty)
        Self.type("ab ", window: panel)
        await settle(panel)
        var edits = 0
        let observer = NotificationCenter.default.addObserver(forName: NSTextStorage.didProcessEditingNotification,
                                                              object: storage, queue: nil) { _ in
            MainActor.assumeIsolated { edits += 1 }
        }
        defer { NotificationCenter.default.removeObserver(observer) }
        editor.setMarkedText("n", selectedRange: NSRange(location: 1, length: 0),
                             replacementRange: NSRange(location: NSNotFound, length: 0))
        await settle(panel)
        editor.setMarkedText("ni", selectedRange: NSRange(location: 2, length: 0),
                             replacementRange: NSRange(location: NSNotFound, length: 0))
        await settle(panel)
        let editsWhileComposing = edits
        // Unrelated SwiftUI work (clipboard history arriving) while composing.
        let data = Data("arrives mid composition".utf8)
        delegate.store.insertRecord(PasteboardRecord(capturedAt: Date(), changeCount: 7,
            sourceBundleID: "com.apple.Notes", sourceMarker: nil, flags: [:], recordHash: "ime-mid",
            kind: .text, previewText: "arrives", searchText: "arrives", totalBytes: data.count,
            items: [PasteboardItem(ordinal: 0, representations: [PasteboardRepresentation(
                ordinal: 0, uti: "public.utf8-plain-text", byteCount: data.count, sha256: "ime-mid",
                storage: .stored(data))])]))
        await settle(panel)
        #expect(editor.string == "ab ni")
        #expect(editor.markedRange() == NSRange(location: 3, length: 2))
        #expect(edits == editsWhileComposing, "Maclip must not touch text storage while marked")
        editor.insertText("你", replacementRange: NSRange(location: NSNotFound, length: 0))
        await settle(panel)
        #expect(editor.string == "ab 你")
        Self.type("y", window: panel)
        await settle(panel)
        #expect(editor.string == "ab 你y")
        #expect(panel.isVisible)
    }

    @Test func editMenuOmitsUndoAndRedo() {
        _ = NSApplication.shared
        let previous = NSApp.mainMenu
        defer { NSApp.mainMenu = previous }
        let delegate = AppDelegate(storeDirectory: FileManager.default.temporaryDirectory
            .appendingPathComponent("maclip-edit-menu-\(UUID().uuidString)"))
        delegate.installApplicationMenu()
        let actions = NSApp.mainMenu?.items.flatMap { $0.submenu?.items ?? [] }.compactMap(\.action) ?? []
        #expect(!actions.contains(Selector(("undo:"))))
        #expect(!actions.contains(Selector(("redo:"))))
        for action in ["selectAll:", "copy:", "paste:", "cut:"] {
            #expect(actions.contains(Selector(action)))
        }
    }

    @Test func nonactivatingPanelKeepsFieldEditorAcrossReopen() async throws {
        _ = NSApplication.shared
        let delegate = AppDelegate(storeDirectory: FileManager.default.temporaryDirectory
            .appendingPathComponent("maclip-stable-client-\(UUID().uuidString)"))
        delegate.pasteboardDestination = NSPasteboard(name: .init("maclip-stable-client-\(UUID().uuidString)"))
        let focus = PanelKeyObservation()
        let observer = NotificationCenter.default.addObserver(forName: NSWindow.didBecomeKeyNotification,
            object: nil, queue: .main) { notification in
            guard let panel = notification.object as? NSPanel else { return }
            MainActor.assumeIsolated {
                guard panel === delegate.panel else { return }
                focus.responders.append(panel.firstResponder)
            }
        }
        defer {
            NotificationCenter.default.removeObserver(observer)
            delegate.panel?.orderOut(nil)
        }
        delegate.toggleSearchPanel()
        await settle(delegate.panel)
        let panel = try #require(delegate.panel)
        let first = try #require(field(in: panel.contentView))
        let editor = try #require(first.editor)
        #expect(panel.styleMask.contains(.nonactivatingPanel))
        #expect(panel.styleMask.contains(.fullSizeContentView))
        #expect(panel.level == .statusBar)
        #expect(panel.collectionBehavior == [.auxiliary, .stationary, .moveToActiveSpace, .fullScreenAuxiliary])
        #expect(panel.canBecomeKey && !panel.canBecomeMain)
        #expect(panel.initialFirstResponder === first)
        #expect(panel.firstResponder === editor && editor.isFieldEditor)
        #expect(focus.responders.count == 1)
        #expect(focus.responders.first! === editor, "field editor must be installed when the panel becomes key")
        Self.type("x", window: panel)
        #expect(editor.string == "x")
        delegate.toggleSearchPanel()
        delegate.toggleSearchPanel()
        await settle(panel)
        let second = try #require(field(in: panel.contentView))
        #expect(second === first)
        #expect(second.currentText.isEmpty)
        #expect(panel.firstResponder === second.editor)
        #expect(second.editor?.selectedRange().location == 0)
        #expect(focus.responders.count == 2)
    }

    @Test func panelBridgeHandlesKeysBeforeDebounceAndResetsEveryClosePath() async throws {
        _ = NSApplication.shared
        AppPreferences.defaults.set(false, forKey: "autoPaste")
        let delegate = AppDelegate(storeDirectory: FileManager.default.temporaryDirectory
            .appendingPathComponent("maclip-native-panel-\(UUID().uuidString)"))
        let pb = NSPasteboard(name: .init("maclip-native-key-\(UUID().uuidString)"))
        delegate.pasteboardDestination = pb
        let data = Data("probe record".utf8)
        delegate.store.insertRecord(PasteboardRecord(capturedAt: Date(), changeCount: 1,
            sourceBundleID: "com.apple.Notes", sourceMarker: nil, flags: [:], recordHash: "native-probe",
            kind: .text, previewText: "probe record", searchText: "probe record", totalBytes: data.count,
            items: [PasteboardItem(ordinal: 0, representations: [PasteboardRepresentation(
                ordinal: 0, uti: "public.utf8-plain-text", byteCount: data.count, sha256: "probe", storage: .stored(data))])]))
        delegate.toggleSearchPanel()
        await settle(delegate.panel)
        let panel = try #require(delegate.panel)
        let first = try #require(field(in: panel.contentView))
        // Real typing immediately followed by Tab, before the 40ms debounce.
        Self.sendThroughApp(20, characters: "#", window: panel)
        Self.sendThroughApp(34, characters: "i", window: panel)
        Self.sendThroughApp(48, characters: "\t", window: panel)
        #expect(first.currentText == "#image ")
        #expect(first.editor?.selectedRange().location == 7)
        delegate.toggleSearchPanel()

        for closePath in ["escape", "paste", "resign", "shortcut"] {
            delegate.toggleSearchPanel()
            await settle(delegate.panel)
            let before = try #require(field(in: panel.contentView))
            #expect(before.currentText.isEmpty)
            Self.type("probe", window: panel)
            #expect(before.currentText == "probe")
            await settle(panel)
            switch closePath {
            case "escape": Self.sendThroughApp(53, characters: "\u{1b}", window: panel)
            case "paste": Self.sendThroughApp(36, characters: "\r", window: panel)
            case "resign":
                delegate.windowDidResignKey(Notification(name: NSWindow.didResignKeyNotification, object: panel))
            default: delegate.toggleSearchPanel()
            }
            await settle(panel)
            #expect(panel.isVisible == false, "\(closePath) must close")
            if closePath == "paste" { #expect(pb.string(forType: .string) == "probe record") }
            delegate.toggleSearchPanel()
            await settle(panel)
            let after = try #require(field(in: panel.contentView))
            #expect(after.currentText.isEmpty, "\(closePath) must reset native text")
            #expect(after.editor?.selectedRange().location == 0)
            #expect(after.editor?.hasMarkedText() == false)
            // Return on a fresh session must select the first unfiltered row.
            Self.sendThroughApp(36, characters: "\r", window: panel)
            await settle(panel)
            #expect(panel.isVisible == false)
            #expect(pb.string(forType: .string) == "probe record")
        }
        panel.orderOut(nil)
    }

    @Test func emptyPreviewInfoBarHasNoOrphanSeparators() {
        #expect(!PreviewInfoBar.shouldShow(sourceName: "", time: "", detail: nil))
        #expect(PreviewInfoBar.shouldShow(sourceName: "Notes", time: "", detail: nil))
        #expect(PreviewInfoBar.shouldShow(sourceName: "", time: "", detail: "1024 × 768"))
    }

    @Test func diagnosticScreenshotsHonorRequestedLanguage() {
        #expect(DiagnosticMode.requestedLanguage("(en)") == "en")
        #expect(DiagnosticMode.requestedLanguage("(zh-Hans)") == "zh-Hans")
        #expect(DiagnosticMode.requestedLanguage("(\"en-US\", \"zh-Hans\")") == "en")
        #expect(DiagnosticMode.requestedLanguage(nil) == nil)
    }

    static func bluePixels(in view: NSView, maxX: CGFloat? = nil) -> Int {
        view.window?.displayIfNeeded()
        guard let rep = view.bitmapImageRepForCachingDisplay(in: view.bounds) else { return 0 }
        view.cacheDisplay(in: view.bounds, to: rep)
        var count = 0
        let width = maxX.map { min(rep.pixelsWide, Int($0 * CGFloat(rep.pixelsWide) / view.bounds.width)) } ?? rep.pixelsWide
        for x in 0..<width {
            for y in 0..<rep.pixelsHigh {
                guard let c = rep.colorAt(x: x, y: y)?.usingColorSpace(.sRGB), c.alphaComponent > 0.5 else { continue }
                if c.blueComponent > 0.6 && c.redComponent < 0.4 && c.greenComponent < 0.75 { count += 1 }
            }
        }
        return count
    }
}

/// A focused SearchField in an offscreen KeyablePanel, without SwiftUI.
@MainActor private final class FieldHarness {
    let panel = KeyablePanel(contentRect: NSRect(x: -4000, y: -4000, width: 640, height: 52),
                             styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
    let field = SearchField.make()
    let controller = SearchFieldController()
    private let provider: FieldEditorProvider?

    init(editor: TestFieldEditor? = nil) {
        _ = NSApplication.shared
        provider = editor.map(FieldEditorProvider.init)
        panel.delegate = provider
        let content = NSView(frame: NSRect(x: 0, y: 0, width: 640, height: 52))
        field.frame = NSRect(x: 0, y: 10, width: 640, height: 32)
        content.addSubview(field)
        panel.contentView = content
        controller.attach(field)
        _ = panel.makeFirstResponder(field)
    }

    var editor: NSTextView { field.editor! }
}

@MainActor private final class PanelKeyObservation {
    var responders: [NSResponder?] = []
}

/// Field editor whose copy/cut/paste use a named board, so tests never touch
/// the general pasteboard; it can also carry a scripted input context.
@MainActor private final class TestFieldEditor: NSTextView {
    let commandPasteboard = NSPasteboard(name: .init("maclip-editor-\(UUID().uuidString)"))
    var testContext: NSTextInputContext?

    convenience init() {
        self.init(frame: .zero)
        isFieldEditor = true
    }

    override var inputContext: NSTextInputContext? { testContext ?? super.inputContext }
    override func copy(_ sender: Any?) {
        guard selectedRange().length > 0 else { return }
        commandPasteboard.clearContents()
        commandPasteboard.setString((string as NSString).substring(with: selectedRange()), forType: .string)
    }
    override func cut(_ sender: Any?) { copy(sender); delete(sender) }
    override func paste(_ sender: Any?) {
        _ = readSelection(from: commandPasteboard, type: .string)
    }
}

@MainActor private final class FieldEditorProvider: NSObject, NSWindowDelegate {
    let editor: TestFieldEditor
    init(_ editor: TestFieldEditor) { self.editor = editor }
    func windowWillReturnFieldEditor(_ sender: NSWindow, to client: Any?) -> Any? {
        client is SearchField ? editor : nil
    }
}

private final class ScriptedInputContext: NSTextInputContext {
    var receive: ((NSEvent) -> Bool)?
    override func handleEvent(_ event: NSEvent) -> Bool {
        precondition(Thread.isMainThread)
        return receive?(event) ?? false
    }
}

/// AppKit's real drag destination callbacks, with only an isolated board as
/// the source. No mouse events, global drag session, or user pasteboard.
@MainActor private final class SearchTestDrag: NSObject, NSDraggingInfo {
    let draggingPasteboard: NSPasteboard
    let draggingDestinationWindow: NSWindow?
    let draggingLocation: NSPoint
    let draggingSourceOperationMask: NSDragOperation = .copy
    let draggedImageLocation = NSPoint.zero
    let draggedImage: NSImage? = nil
    let draggingSource: Any? = nil
    let draggingSequenceNumber = 1
    var draggingFormation: NSDraggingFormation = .none
    var animatesToDestination = false
    var numberOfValidItemsForDrop = 1
    let springLoadingHighlight: NSSpringLoadingHighlight = .none
    init(pasteboard: NSPasteboard, window: NSWindow, location: NSPoint) {
        draggingPasteboard = pasteboard
        draggingDestinationWindow = window
        draggingLocation = location
    }
    func slideDraggedImage(to screenPoint: NSPoint) {}
    override func namesOfPromisedFilesDropped(atDestination dropDestination: URL) -> [String]? { nil }
    func resetSpringLoading() {}
    func enumerateDraggingItems(options: NSDraggingItemEnumerationOptions = [], for view: NSView?,
                                classes classArray: [AnyClass], searchOptions: [NSPasteboard.ReadingOptionKey: Any] = [:],
                                using block: (NSDraggingItem, Int, UnsafeMutablePointer<ObjCBool>) -> Void) {
        var stop: ObjCBool = false
        for (index, item) in (draggingPasteboard.pasteboardItems ?? []).enumerated() {
            block(NSDraggingItem(pasteboardWriter: item), index, &stop)
            if stop.boolValue { break }
        }
    }
}
