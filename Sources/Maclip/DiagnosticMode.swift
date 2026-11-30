import AppKit
import MaclipCore

/// Opt-in, isolated QA run. No monitor, hotkey, system pasteboard or TCC prompt.
@MainActor
enum DiagnosticMode {
    static var enabled: Bool { CommandLine.arguments.contains("--diagnostic-screen") }
    static let queryChanged = Notification.Name("MaclipDiagnosticQuery")
    static let acceptCompletion = Notification.Name("MaclipDiagnosticAcceptCompletion")
    static var samples: [String: [Double]] = [:]

    static func argument(_ name: String) -> String? {
        let args = CommandLine.arguments
        guard let i = args.firstIndex(of: name), i + 1 < args.count else { return nil }
        return args[i + 1]
    }

    static func screenshotPath() -> String? { argument("--diagnostic-shot") }
    static func query() -> String? { argument("--diagnostic-query") }
    static func requestedLanguage(_ value: String?) -> String? {
        guard let value else { return nil }
        let first = value.trimmingCharacters(in: CharacterSet(charactersIn: "()\" "))
            .split(separator: ",").first?.trimmingCharacters(in: .whitespaces).lowercased() ?? ""
        if first.hasPrefix("zh") { return "zh-Hans" }
        if first.hasPrefix("en") { return "en" }
        return nil
    }
    static func completion() -> String? { argument("--diagnostic-completion") }
    static var clearAfterQuery: Bool { CommandLine.arguments.contains("--diagnostic-clear-after") }
    static var performanceMode: Bool { CommandLine.arguments.contains("--diagnostic-perf") }

    static func appearance() -> NSAppearance? {
        switch argument("--diagnostic-appearance") {
        case "dark": return NSAppearance(named: .darkAqua)
        case "light": return NSAppearance(named: .aqua)
        default: return nil
        }
    }

    static func targetScreen() -> NSScreen? {
        guard enabled, let name = argument("--diagnostic-screen") else { return nil }
        return NSScreen.screens.first { $0.localizedName == name }
    }

    static func measure<T>(_ stage: String, _ work: () -> T) -> T {
        guard enabled else { return work() }
        let start = CFAbsoluteTimeGetCurrent()
        defer { samples[stage, default: []].append((CFAbsoluteTimeGetCurrent() - start) * 1000) }
        return work()
    }

    static func seed(store: ClipboardStore) {
        guard store.items.isEmpty else { return }
        if CommandLine.arguments.contains("--diagnostic-unit-matcher") {
            for (index, title) in ["abc def 苹果", "59 系列", "收货地址", "abc — def 苹果", "59\t系列", "收货地址（测试）"].enumerated() {
                let text = title + "\n\nSynthetic clipboard fixture / 合成测试记录\nMixed original letters, digits and Han reading tokens.\n\nEND OF FIXTURE"
                let data = Data(text.utf8)
                store.insertRecord(PasteboardRecord(capturedAt: Date().addingTimeInterval(-Double(index)),
                    changeCount: index, sourceBundleID: "com.apple.TextEdit", sourceMarker: nil,
                    flags: [:], recordHash: "unit-matcher-\(index)", kind: .text,
                    previewText: text, searchText: text, totalBytes: data.count,
                    items: [PasteboardItem(ordinal: 0, representations: [PasteboardRepresentation(
                        ordinal: 0, uti: "public.utf8-plain-text", byteCount: data.count,
                        sha256: "unit-matcher-\(index)", storage: .stored(data))])]))
            }
            return
        }
        if CommandLine.arguments.contains("--diagnostic-long-pinyin") {
            let text = "收货地址\n" + String(repeating: String(repeating: "你好", count: 64) + "\n", count: 1_330) + "尾部标识"
            let data = Data(text.utf8)
            store.insertRecord(PasteboardRecord(capturedAt: Date(), changeCount: 1,
                sourceBundleID: "com.apple.TextEdit", sourceMarker: nil,
                flags: [:], recordHash: "synthetic-long-pinyin", kind: .text,
                previewText: text, searchText: text, totalBytes: data.count,
                items: [PasteboardItem(ordinal: 0, representations: [PasteboardRepresentation(
                    ordinal: 0, uti: "public.utf8-plain-text", byteCount: data.count,
                    sha256: "synthetic-long-pinyin", storage: .stored(data))])]))
            return
        }
        if CommandLine.arguments.contains("--diagnostic-site") {
            DemoFixtures.seedIfNeeded(store: store, dataDir: AppDelegate.demoDataDir)
            return
        }
        if CommandLine.arguments.contains("--diagnostic-feedback") {
            seedFeedback(store: store)
            return
        }
        for i in 0..<2000 {
            let text = "alpha clipboard search 你好世界 record \(i)\n" + String(repeating: "test content line \(i)\n", count: i % 20 == 0 ? 600 : 4)
            let data = Data(text.utf8)
            let source: String
            if i < 1_200 {
                source = "com.apple.TextEdit"
            } else if i < 1_800 {
                source = "com.apple.Notes"
            } else {
                source = "com.apple.Safari"
            }
            store.insertRecord(PasteboardRecord(capturedAt: Date().addingTimeInterval(-Double(i)),
                changeCount: i, sourceBundleID: source, sourceMarker: nil,
                flags: [:], recordHash: "diagnostic-\(i)", kind: .text,
                previewText: text, searchText: text, totalBytes: data.count,
                items: [PasteboardItem(ordinal: 0, representations: [
                    PasteboardRepresentation(ordinal: 0, uti: "public.utf8-plain-text",
                        byteCount: data.count, sha256: "fixture-\(i)", storage: .stored(data))])]))
        }
        guard performanceMode else { return }
        let image = Data(repeating: 0xA5, count: 256 * 1024)
        let file = Data("file:///tmp/nice-fixture.txt".utf8)
        for i in 2000..<2030 {
            let text = i.isMultiple(of: 3)
                ? "nice long clipboard record \(i) " + String(repeating: "payload ", count: 1800)
                : "nice fixture \(i)"
            let data = Data(text.utf8)
            let rep: PasteboardRepresentation
            if i.isMultiple(of: 3) {
                rep = PasteboardRepresentation(ordinal: 0, uti: "public.utf8-plain-text", byteCount: data.count, sha256: "nice-\(i)", storage: .stored(data))
            } else if i.isMultiple(of: 2) {
                rep = PasteboardRepresentation(ordinal: 0, uti: "public.png", byteCount: image.count, sha256: "image-\(i)", storage: .stored(image))
            } else {
                rep = PasteboardRepresentation(ordinal: 0, uti: "public.file-url", byteCount: file.count, sha256: "file-\(i)", storage: .stored(file))
            }
            store.insertRecord(PasteboardRecord(capturedAt: Date().addingTimeInterval(-Double(i)), changeCount: i,
                sourceBundleID: i.isMultiple(of: 2) ? "com.apple.TextEdit" : "com.apple.Notes", sourceMarker: nil,
                flags: [:], recordHash: "perf-fixture-\(i)", kind: .text, previewText: text,
                searchText: text, totalBytes: rep.byteCount,
                items: [PasteboardItem(ordinal: 0, representations: [rep])]))
        }
    }

    /// Entirely invented fixtures for the 11-20 regressions. CRLF is
    /// intentional: it is one Swift Character, unlike two separate controls.
    private static func seedFeedback(store: ClipboardStore) {
        let long = "BEGIN SYNTHETIC FIXTURE\r\n" + (0..<720).map {
            $0 == 640 ? "launch target at row 640" : "row \($0)\tcontents"
        }.joined(separator: "\r\n") + "\r\nEND OF COMPLETE FIXTURE — 722 lines"
        for (i, text) in [long, "\r\n\t  Multi-line\r\n\r\n second\t part   third", "59 系列", "ab 备忘录"].enumerated() {
            let data = Data(text.utf8)
            store.insertRecord(PasteboardRecord(capturedAt: Date().addingTimeInterval(-Double(i)),
                changeCount: i, sourceBundleID: "com.apple.TextEdit", sourceMarker: nil,
                flags: [:], recordHash: "feedback-\(i)", kind: .text,
                previewText: text, searchText: text, totalBytes: data.count,
                items: [PasteboardItem(ordinal: 0, representations: [PasteboardRepresentation(
                    ordinal: 0, uti: "public.utf8-plain-text", byteCount: data.count,
                    sha256: "feedback-\(i)", storage: .stored(data))])]))
        }
        guard let directory = ProcessInfo.processInfo.environment["MACLIP_DATA_DIR"] else { return }
        let image = NSImage(size: NSSize(width: 160, height: 100))
        image.lockFocus()
        NSColor.systemTeal.setFill()
        NSRect(x: 0, y: 0, width: 160, height: 100).fill()
        image.unlockFocus()
        let png = image.tiffRepresentation.flatMap { NSBitmapImageRep(data: $0)?.representation(using: .png, properties: [:]) }!
        let imageURL = URL(fileURLWithPath: directory).appendingPathComponent("旅行照片.png")
        try? png.write(to: imageURL)
        let fixtures: [[[(String, Data)]]] = [
            [[("public.file-url", Data(imageURL.absoluteString.utf8)), ("public.png", png)]],
            [[("public.file-url", Data("file:///tmp/alpha.docx".utf8)), ("com.apple.icns", png)],
             [("public.file-url", Data("file:///tmp/omega.pdf".utf8))]],
            [[("public.utf8-plain-text", Data("https://example.com/synthetic".utf8))]],
        ]
        for (index, fixture) in fixtures.enumerated() {
            let items = fixture.enumerated().map { ordinal, pairs in
                PasteboardItem(ordinal: ordinal, representations: pairs.enumerated().map { order, pair in
                    PasteboardRepresentation(ordinal: order, uti: pair.0, byteCount: pair.1.count,
                                             sha256: "feedback-type-\(index)-\(order)", storage: .stored(pair.1))
                })
            }
            let kind = PasteboardProjection.kind(of: items)
            store.insertRecord(PasteboardRecord(capturedAt: Date().addingTimeInterval(-Double(10 + index)),
                changeCount: 10 + index, sourceBundleID: "com.example.Chat", sourceMarker: nil,
                flags: [:], recordHash: "feedback-type-\(index)", kind: kind,
                previewText: PasteboardProjection.plainText(of: items),
                searchText: PasteboardProjection.searchText(kind: kind, items: items),
                totalBytes: items.flatMap(\.representations).reduce(0) { $0 + $1.byteCount }, items: items))
        }
    }

    static func run(panel: NSPanel, reopen: (() -> Void)? = nil) {
        guard let screen = targetScreen(),
              ProcessInfo.processInfo.environment["MACLIP_DATA_DIR"] != nil,
              ProcessInfo.processInfo.environment["MACLIP_DEFAULTS_SUITE"] != nil else {
            fputs("diagnostic: explicit screen, data directory and defaults suite required\n", stderr)
            NSApp.terminate(nil)
            return
        }
        if CommandLine.arguments.contains("--diagnostic-ime-log") {
            logInputState(panel: panel)
            return
        }
        // Poll actual layout after presentation; report only this process's window.
        DispatchQueue.main.asyncAfter(deadline: .now() + 1) {
            let frame = panel.frame
            print("FRAME pid=\(ProcessInfo.processInfo.processIdentifier) window=\(panel.windowNumber) screen=\(screen.localizedName) visible=\(NSStringFromRect(screen.visibleFrame)) actual=\(NSStringFromRect(frame)) expected=\(NSStringFromRect(WindowPlacement.frame(size: NSSize(width: Metrics.width, height: Metrics.height), visibleFrame: screen.visibleFrame)))")
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.0) {
                if performanceMode {
                    typeNext(0, panel: panel)
                    return
                }
                if let editor = editableTextView(in: panel.contentView), let query = query() {
                    panel.makeFirstResponder(editor)
                    if CommandLine.arguments.contains("--diagnostic-native-keys") {
                        for character in query { sendKey(0, characters: String(character), to: editor) }
                    } else if CommandLine.arguments.contains("--diagnostic-paste") {
                        let board = NSPasteboard(name: .init("maclip-diagnostic-paste-\(UUID().uuidString)"))
                        board.setString(query, forType: .string)
                        _ = editor.readSelection(from: board, type: .string)
                        board.releaseGlobally()
                    } else {
                        editor.insertText(query, replacementRange: NSRange(location: 0, length: editor.string.utf16.count))
                        editor.setSelectedRange(NSRange(location: query.utf16.count, length: 0))
                    }
                    editor.layoutSubtreeIfNeeded()
                    if CommandLine.arguments.contains("--diagnostic-tab") {
                        sendKey(48, characters: "\t", to: editor)
                    }
                    if CommandLine.arguments.contains("--diagnostic-reopen") {
                        DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) {
                            sendKey(53, characters: "\u{1b}", to: editor)
                            reopen?()
                        }
                    }
                    if clearAfterQuery {
                        DispatchQueue.main.asyncAfter(deadline: .now() + 0.8) {
                            if let editor = editableTextView(in: panel.contentView) {
                                editor.replaceCharacters(in: NSRange(location: 0, length: editor.string.utf16.count), with: "")
                                editor.setSelectedRange(NSRange(location: 0, length: 0))
                                NotificationCenter.default.post(name: queryChanged, object: "")
                            }
                        }
                    }
                    if let completion = completion() {
                        // Wait for the representable's binding/delegate round
                        // trip so the acceptance uses the real caret position.
                        DispatchQueue.main.asyncAfter(deadline: .now() + 1.0) {
                            // Use the same text-system replacement operation
                            // as completion acceptance, without synthesizing
                            // keyboard or mouse events.
                            if let editor = editableTextView(in: panel.contentView) {
                                let range = editor.selectedRange()
                                editor.replaceCharacters(in: NSRange(location: 0, length: editor.string.utf16.count), with: completion)
                                editor.setSelectedRange(NSRange(location: completion.utf16.count, length: 0))
                                editor.scrollRangeToVisible(range)
                            }
                            // Apply the same dismissal state after the
                            // representable has echoed the replacement back.
                            DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) {
                                NotificationCenter.default.post(name: acceptCompletion, object: completion)
                            }
                        }
                    }
                }
                if CommandLine.arguments.contains("--diagnostic-ime"),
                   let editor = editableTextView(in: panel.contentView) {
                    let range = editor.selectedRange()
                    editor.setMarkedText("拼音", selectedRange: NSRange(location: 2, length: 0), replacementRange: range)
                }
                if let path = screenshotPath() {
                    DemoMode.captureAndFinish(window: panel, path: path) {
                        guard let editor = editableTextView(in: panel.contentView) else { return }
                        panel.makeFirstResponder(editor)
                        let end = editor.string.utf16.count
                        editor.setSelectedRange(NSRange(location: end, length: 0))
                        if end > 0 { editor.scrollRangeToVisible(NSRange(location: end - 1, length: 1)) }
                        editor.scrollRangeToVisible(editor.selectedRange())
                        editor.updateInsertionPointStateAndRestartTimer(true)
                        editor.needsDisplay = true
                    }
                } else if CommandLine.arguments.contains("--diagnostic-ime") {
                    guard let editor = editableTextView(in: panel.contentView) else { finish(); return }
                    let marked = editor.markedRange()
                    let recolor = SearchSyntax.shouldApplyColoring(markedRange: marked)
                    print("IME markedRange=\(NSStringFromRange(marked)) recolorDuringMarked=\(recolor)")
                    finish()
                } else {
                    finish()
                }
            }
        }
    }


    /// Device IME test support: keeps the isolated panel open and prints
    /// every change of the field editor's text, marked range and selection.
    /// It only observes; keys come from the external test driver.
    private static func logInputState(panel: NSPanel) {
        let hold = argument("--diagnostic-hold").flatMap(Double.init) ?? 90
        DispatchQueue.main.asyncAfter(deadline: .now() + 1) {
            print("FRAME pid=\(ProcessInfo.processInfo.processIdentifier) window=\(panel.windowNumber) " +
                  "screen=\(panel.screen?.localizedName ?? "-") key=\(panel.isKeyWindow) " +
                  "editor=\(panel.firstResponder is NSTextView)")
            fflush(stdout)
        }
        var last = ""
        let start = CFAbsoluteTimeGetCurrent()
        let timer = Timer(timeInterval: 0.02, repeats: true) { _ in
            MainActor.assumeIsolated {
                let editor = panel.firstResponder as? NSTextView
                let state = "text=\(String(reflecting: editor?.string ?? "<no editor>")) " +
                    "marked=\(editor.map { NSStringFromRange($0.markedRange()) } ?? "-") " +
                    "hasMarked=\(editor?.hasMarkedText() ?? false) " +
                    "sel=\(editor.map { NSStringFromRange($0.selectedRange()) } ?? "-") " +
                    "key=\(panel.isKeyWindow) visible=\(panel.isVisible)"
                if state != last {
                    last = state
                    print(String(format: "IME t=%.3f ", CFAbsoluteTimeGetCurrent() - start) + state)
                    fflush(stdout)
                }
            }
        }
        RunLoop.main.add(timer, forMode: .common)
        DispatchQueue.main.asyncAfter(deadline: .now() + hold) { NSApp.terminate(nil) }
    }

    private static func editableTextView(in view: NSView?) -> NSTextView? {
        guard let view else { return nil }
        if let text = view as? NSTextView, text.isEditable { return text }
        if let scroll = view as? NSScrollView,
           let document = scroll.documentView,
           let found = editableTextView(in: document) { return found }
        for child in view.subviews {
            if let found = editableTextView(in: child) { return found }
        }
        return nil
    }

    /// Delivers only to our own editor; never posts to the system event tap.
    private static func sendKey(_ code: UInt16, characters: String, to editor: NSTextView) {
        let event = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [],
            timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: editor.window?.windowNumber ?? 0,
            context: nil, characters: characters, charactersIgnoringModifiers: characters,
            isARepeat: false, keyCode: code)!
        editor.keyDown(with: event)
        print("NATIVE_KEY code=\(code) text=\(String(reflecting: editor.string)) caret=\(editor.selectedRange().location)")
        fflush(stdout)
    }

    private static func typeNext(_ index: Int, panel: NSPanel) {
        let queries = ["n", "ni", "nic", "nice", "nice "]
        guard index < queries.count * 10 else { finish(); return }
        let start = CFAbsoluteTimeGetCurrent()
        let query = queries[index % queries.count]
        NotificationCenter.default.post(name: queryChanged, object: query)
        panel.contentView?.layoutSubtreeIfNeeded()
        panel.contentView?.displayIfNeeded()
        samples["key-\(query) main+layout", default: []].append((CFAbsoluteTimeGetCurrent() - start) * 1000)
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.14) { typeNext(index + 1, panel: panel) }
    }

    private static func finish() {
        for stage in samples.keys.sorted() {
            let values = samples[stage]!.sorted()
            guard !values.isEmpty else { continue }
            print("PERF \(stage) n=\(values.count) p50=\(values[values.count / 2]) p95=\(values[min(values.count - 1, Int(Double(values.count) * 0.95))]) max=\(values.last!) ms")
        }
        fflush(stdout)
        NSApp.terminate(nil)
    }
}

@MainActor enum AppPreferences {
    static let defaults: UserDefaults = {
        // Test detection takes priority over inherited environment overrides.
        if ClipboardStore.isTestProcess {
            return UserDefaults(suiteName: testSuiteName)!
        }
        if let suite = ProcessInfo.processInfo.environment["MACLIP_DEFAULTS_SUITE"] {
            return UserDefaults(suiteName: suite)!
        }
        return .standard
    }()
    static let testSuiteName = "com.zhiyozhao.maclip.tests.\(UUID().uuidString)"
}
