import AppKit
import MaclipCore
import Testing
@testable import Maclip

/// Typing at human speed into the real SwiftUI panel. Keys go through the
/// panel's sendEvent and the field editor's own keyDown/insertText path; the
/// 40ms search debounce, SwiftUI updates and clipboard-history updates run in
/// between, as they do for the user.
@MainActor
@Suite(.serialized) struct SearchInputRaceTests {
    static let words = ["#text", "#url", "#tex", "hello world", "#image @3h", "abc def ghi", "#file x"]

    private static let keyCodes: [Character: UInt16] = [
        "a": 0, "s": 1, "d": 2, "f": 3, "h": 4, "g": 5, "z": 6, "x": 7, "c": 8, "v": 9,
        "b": 11, "q": 12, "w": 13, "e": 14, "r": 15, "y": 16, "t": 17, "1": 18, "2": 19,
        "3": 20, "4": 21, "6": 22, "5": 23, "9": 25, "7": 26, "8": 28, "0": 29, "o": 31,
        "u": 32, "i": 34, "p": 35, "l": 37, "j": 38, "k": 40, "n": 45, "m": 46, " ": 49,
        "#": 20, "@": 19,
    ]

    static func key(_ character: Character, window: NSWindow) {
        let text = String(character)
        let event = NSEvent.keyEvent(with: .keyDown, location: .zero,
            modifierFlags: (character == "#" || character == "@") ? .shift : [],
            timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
            context: nil, characters: text, charactersIgnoringModifiers: text,
            isARepeat: false, keyCode: keyCodes[character] ?? 0)!
        window.sendEvent(event)
    }

    private func field(in root: NSView?) -> SearchField? {
        guard let root else { return nil }
        if let field = root as? SearchField { return field }
        return root.subviews.compactMap { field(in: $0) }.first
    }

    private func settle(_ panel: NSPanel, _ n: Int = 6) async {
        for _ in 0..<n {
            panel.contentView?.layoutSubtreeIfNeeded()
            try? await Task.sleep(for: .milliseconds(15))
        }
    }

    private func clear(_ panel: NSPanel, _ editor: NSTextView) async {
        editor.selectAll(nil)
        editor.deleteBackward(nil)
        // Let the debounce and SwiftUI settle on the empty query.
        try? await Task.sleep(for: .milliseconds(120))
        await settle(panel, 3)
    }

    private func insertHistory(_ delegate: AppDelegate, _ n: Int) {
        let data = Data("race \(n)".utf8)
        delegate.store.insertRecord(PasteboardRecord(capturedAt: Date(), changeCount: 1000 + n,
            sourceBundleID: "com.apple.Notes", sourceMarker: nil, flags: [:], recordHash: "race-\(n)-\(UUID())",
            kind: .text, previewText: "race \(n)", searchText: "race \(n)", totalBytes: data.count,
            items: [PasteboardItem(ordinal: 0, representations: [PasteboardRepresentation(
                ordinal: 0, uti: "public.utf8-plain-text", byteCount: data.count, sha256: "race-\(n)",
                storage: .stored(data))])]))
    }

    /// Per character: is it drawn in the syntax color right now?
    static func drawnBlue(_ editor: NSTextView) -> [Bool]? {
        guard let layout = editor.textLayoutManager, let content = layout.textContentManager else { return nil }
        editor.layoutSubtreeIfNeeded()
        layout.ensureLayout(for: layout.documentRange)
        guard let rep = editor.bitmapImageRepForCachingDisplay(in: editor.bounds) else { return nil }
        editor.cacheDisplay(in: editor.bounds, to: rep)
        let scale = CGFloat(rep.pixelsWide) / editor.bounds.width
        let origin = editor.textContainerOrigin
        let ns = editor.string as NSString
        var result: [Bool] = []
        for index in 0..<ns.length {
            guard let start = content.location(content.documentRange.location, offsetBy: index),
                  let end = content.location(start, offsetBy: 1),
                  let range = NSTextRange(location: start, end: end) else { return nil }
            var frame = CGRect.null
            layout.enumerateTextSegments(in: range, type: .standard, options: []) { _, rect, _, _ in
                frame = frame.union(rect); return true
            }
            if ns.character(at: index) == 0x20 { result.append(false); continue }
            frame = frame.offsetBy(dx: origin.x, dy: origin.y).insetBy(dx: 0.5, dy: 0)
            var blue = 0, ink = 0
            let x0 = max(0, Int(frame.minX * scale)), x1 = min(rep.pixelsWide, Int(frame.maxX * scale))
            let y0 = max(0, Int(frame.minY * scale)), y1 = min(rep.pixelsHigh, Int(frame.maxY * scale))
            guard x0 < x1, y0 < y1 else { result.append(false); continue }
            for x in x0..<x1 {
                for y in y0..<y1 {
                    guard let c = rep.colorAt(x: x, y: y)?.usingColorSpace(.sRGB), c.alphaComponent > 0.4 else { continue }
                    ink += 1
                    if c.blueComponent > 0.6 && c.redComponent < 0.45 { blue += 1 }
                }
            }
            result.append(ink > 0 && Double(blue) / Double(ink) > 0.5)
        }
        return result
    }

    /// Per character: the foreground rendering attribute the field editor
    /// draws with, after the display pass that follows a key.
    static func renderedBlue(_ editor: NSTextView) -> [Bool]? {
        guard let layout = editor.textLayoutManager, let content = layout.textContentManager else { return nil }
        let length = (editor.string as NSString).length
        var flags = Array(repeating: false, count: length)
        layout.enumerateRenderingAttributes(from: content.documentRange.location, reverse: false) { _, attributes, range in
            guard (attributes[.foregroundColor] as? NSColor) == NSColor.systemBlue else { return true }
            let start = content.offset(from: content.documentRange.location, to: range.location)
            let end = content.offset(from: content.documentRange.location, to: range.endLocation)
            for i in max(0, start)..<min(length, end) { flags[i] = true }
            return true
        }
        for (i, c) in (editor.string as NSString).utf16Characters.enumerated() where c == 0x20 { flags[i] = false }
        return flags
    }

    static func expectedBlue(_ text: String) -> [Bool] {
        var flags = Array(repeating: false, count: (text as NSString).length)
        for range in SearchCompletionKey.syntaxRanges(in: text, apps: []) {
            for i in range.location..<NSMaxRange(range) { flags[i] = true }
        }
        return flags
    }

    struct Outcome { var lost = 0; var trials = 0; var wrongColor = 0; var samples: [String] = [] }

    private func type(trials: Int, checkColors: Bool, seed: UInt64) async throws -> Outcome {
        _ = NSApplication.shared
        AppPreferences.defaults.set(false, forKey: "autoPaste")
        let delegate = AppDelegate(storeDirectory: FileManager.default.temporaryDirectory
            .appendingPathComponent("maclip-race-\(UUID().uuidString)"))
        delegate.pasteboardDestination = NSPasteboard(name: .init("maclip-race-\(UUID().uuidString)"))
        delegate.toggleSearchPanel()
        defer { delegate.panel?.orderOut(nil) }
        try await Task.sleep(for: .milliseconds(150))
        let panel = try #require(delegate.panel)
        let searchField = try #require(field(in: panel.contentView))
        let editor = try #require(searchField.editor)
        var rng = seed
        func next(_ n: Int) -> Int {
            rng = rng &* 6364136223846793005 &+ 1442695040888963407
            return Int((rng >> 33) % UInt64(n))
        }
        var outcome = Outcome()
        for trial in 0..<trials {
            await clear(panel, editor)
            let word = Self.words[next(Self.words.count)]
            var typed = ""
            for character in word {
                Self.key(character, window: panel)
                typed.append(character)
                if checkColors {
                    // The frame drawn for this key: colors must match the
                    // text that is in the field right now.
                    panel.displayIfNeeded()
                    let shown = editor.string
                    if let drawn = Self.renderedBlue(editor), drawn != Self.expectedBlue(shown) {
                        outcome.wrongColor += 1
                        if outcome.samples.count < 8 {
                            outcome.samples.append("color text=\(shown.debugDescription) drawn=\(drawn) expected=\(Self.expectedBlue(shown))")
                        }
                    }
                }
                if next(6) == 0 { insertHistory(delegate, trial) } // unrelated SwiftUI update
                try await Task.sleep(for: .milliseconds(30 + next(51)))
            }
            try await Task.sleep(for: .milliseconds(80))
            outcome.trials += 1
            if editor.string != typed {
                outcome.lost += 1
                if outcome.samples.count < 8 { outcome.samples.append("text typed=\(typed.debugDescription) field=\(editor.string.debugDescription)") }
            }
        }
        return outcome
    }

    @Test func humanSpeedTypingNeverLosesCharacters() async throws {
        let trials = Int(ProcessInfo.processInfo.environment["MACLIP_RACE_TRIALS"] ?? "") ?? 30
        let outcome = try await type(trials: trials, checkColors: false, seed: 7)
        print("RACE text trials=\(outcome.trials) lost=\(outcome.lost)")
        outcome.samples.forEach { print("RACE \($0)") }
        #expect(outcome.lost == 0)
    }

    @Test func syntaxColorMatchesTextOnEveryKeystroke() async throws {
        let trials = Int(ProcessInfo.processInfo.environment["MACLIP_RACE_COLOR_TRIALS"] ?? "") ?? 15
        let outcome = try await type(trials: trials, checkColors: true, seed: 11)
        print("RACE color trials=\(outcome.trials) wrongFrames=\(outcome.wrongColor) lost=\(outcome.lost)")
        outcome.samples.forEach { print("RACE \($0)") }
        #expect(outcome.wrongColor == 0)
        #expect(outcome.lost == 0)
    }
}

private extension NSString {
    var utf16Characters: [unichar] { (0..<length).map { character(at: $0) } }
}
