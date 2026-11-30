import AppKit
import Testing
@testable import Maclip
@testable import MaclipCore

/// The existing search syntax (docs/search.md) must keep working unchanged
/// on the record model — no new syntax, no behavior changes.
@MainActor
@Suite struct SearchOnRecordModelTests {

    private func makePasteboard() -> NSPasteboard {
        NSPasteboard(name: .init("maclip-search-tests-\(UUID().uuidString)"))
    }

    private func writeItems(_ pb: NSPasteboard, _ items: [[(NSPasteboard.PasteboardType, Data)]]) {
        pb.clearContents()
        pb.writeObjects(items.map { reps in
            let item = NSPasteboardItem()
            for (type, data) in reps { item.setData(data, forType: type) }
            return item
        })
    }

    /// Captures the current pasteboard content into a fresh store.
    private func storeCapturing(_ pb: NSPasteboard, sourceHint: String? = nil) -> ClipboardStore {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("maclip-search-\(UUID().uuidString)")
        let store = ClipboardStore(directory: dir)
        if let record = PasteboardCapture.capture(from: pb, sourceHint: sourceHint) {
            store.insertRecord(record)
        }
        return store
    }

    private func search(_ query: String, in store: ClipboardStore, mode: String = "fuzzy") -> [ClipboardItem] {
        SearchEngine.performSearch(
            parsed: SearchQuery.parse(query, lastTokenCommitted: true),
            allItems: store.items,
            searchMode: mode,
            isCancelled: { false }
        )
    }

    @Test func fuzzyAndMultiWordOnRichTextRecords() {
        let pb = makePasteboard()
        writeItems(pb, [[
            (.string, Data("hello world".utf8)),
            (.rtf, Data("{\\rtf1 hello}".utf8)),
        ]])
        let store = storeCapturing(pb)

        #expect(search("hello", in: store).count == 1)
        #expect(search("hlo", in: store).count == 1)          // fzf V2 fuzzy
        #expect(search("hello world", in: store).count == 1)  // space = AND
        #expect(search("hello xyz", in: store).isEmpty)       // all tokens must hit
    }

    @Test func pinyinSearchOnNewModel() {
        let pb = makePasteboard()
        writeItems(pb, [[(.string, Data("你好世界".utf8))]])
        let store = storeCapturing(pb)

        #expect(search("nihao", in: store).count == 1)
        #expect(search("nh", in: store).count == 1)   // contiguous pinyin initials
        #expect(search("shijie", in: store).count == 1)
    }

    @Test func typeFilterGoesByUTIWhatPasteBecomes() throws {
        // 用户规则 2026-11-17: #image = image DATA; copied image FILES are
        // files (#file includes them); #text = plain text, not files/pure
        // images; rich/url/color/pdf match by representation presence and
        // records can match several at once.
        let text = storeCapturing({
            let pb = makePasteboard()
            writeItems(pb, [[(.string, Data("some text".utf8))]])
            return pb
        }())
        let image = storeCapturing({
            let pb = makePasteboard()
            writeItems(pb, [[(.png, Data([0x89, 0x50, 0x4E, 0x47, 1]))]])
            return pb
        }())
        let imageFile = storeCapturing({
            let pb = makePasteboard()
            writeItems(pb, [[(.fileURL, Data("file:///tmp/pic.png".utf8))]])
            return pb
        }())
        let plainFile = storeCapturing({
            let pb = makePasteboard()
            writeItems(pb, [[(.fileURL, Data("file:///tmp/notes.txt".utf8))]])
            return pb
        }())

        // Image data vs image file.
        #expect(search("#image", in: image).count == 1)
        #expect(search("#image", in: imageFile).count == 1, "image files match both image and file")
        #expect(search("#file", in: imageFile).count == 1)
        #expect(search("#file", in: plainFile).count == 1)
        #expect(search("#file", in: image).isEmpty)

        // #text: plain text, excluding files and pure images.
        #expect(search("#text", in: text).count == 1)
        #expect(search("#text", in: image).isEmpty)
        #expect(search("#text", in: imageFile).isEmpty)
    }

    @Test func multiTypeRecordsMatchSeveralPrefixes() throws {
        // A browser link copy: plain text + URL representation.
        let link = storeCapturing({
            let pb = makePasteboard()
            writeItems(pb, [[
                (.string, Data("https://example.com/a".utf8)),
                (.URL, Data("https://example.com/a".utf8)),
            ]])
            return pb
        }())
        #expect(search("#url", in: link).count == 1)
        #expect(search("#text", in: link).count == 1)

        // Rich text carrying plain text matches #text AND #rich.
        let rich = storeCapturing({
            let pb = makePasteboard()
            writeItems(pb, [[
                (.string, Data("hello rich".utf8)),
                (.rtf, Data("{\\rtf1 hello}".utf8)),
            ]])
            return pb
        }())
        #expect(search("#rich", in: rich).isEmpty)
        #expect(search("#text", in: rich).count == 1)

        // Removed prefixes are ordinary text; PDF-only data is a file.
        let color = storeCapturing({
            let pb = makePasteboard()
            writeItems(pb, [[(.init("com.apple.cocoa.pasteboard.color"), Data([1, 2, 3]))]])
            return pb
        }())
        #expect(search("#color", in: color).isEmpty)

        let pdf = storeCapturing({
            let pb = makePasteboard()
            writeItems(pb, [[(.pdf, Data("%PDF-1.4 x".utf8))]])
            return pb
        }())
        #expect(search("#file", in: pdf).count == 1)
        #expect(search("#pdf", in: pdf).isEmpty)
        #expect(search("#text", in: pdf).isEmpty)
    }

    @Test func typeAbbreviationsAllWork() throws {
        let image = storeCapturing({
            let pb = makePasteboard()
            writeItems(pb, [[(.png, Data([0x89, 0x50, 0x4E, 0x47, 1]))]])
            return pb
        }())
        #expect(search("#i", in: image).isEmpty)
        #expect(search("#im", in: image).isEmpty)
        #expect(search("#image", in: image).count == 1)

        let file = storeCapturing({
            let pb = makePasteboard()
            writeItems(pb, [[(.fileURL, Data("file:///tmp/a.txt".utf8))]])
            return pb
        }())
        #expect(search("#f", in: file).isEmpty)
        #expect(search("#fi", in: file).isEmpty)
        #expect(search("#file", in: file).count == 1)

        let text = storeCapturing({
            let pb = makePasteboard()
            writeItems(pb, [[(.string, Data("hello".utf8))]])
            return pb
        }())
        #expect(search("#t", in: text).isEmpty)
        #expect(search("#te", in: text).isEmpty)
        #expect(search("#text", in: text).count == 1)
    }

    @Test func everyTypePrefixAndKeywordCombinationMatchesByUTI() throws {
        // Each fixture is an independent pasteboard record. The keyword is
        // deliberately present in the representation that should be searched,
        // so this exercises both the hard UTI filter and the AND text filter.
        let fixtures: [(name: String, reps: [(NSPasteboard.PasteboardType, Data)],
                        prefixes: [String], keyword: String)] = [
            ("text", [(.string, Data("alpha text".utf8))],
             ["#text"], "alpha"),
            ("image", [(.png, Data([0x89, 0x50, 0x4E, 0x47, 1])),
                       (.string, Data("alpha image".utf8))],
             ["#text"], "alpha"),
            ("file", [(.fileURL, Data("file:///tmp/alpha-report.txt".utf8))],
             ["#file"], "alpha"),
            ("rich", [(.string, Data("alpha rich".utf8)),
                      (.rtf, Data("{\\rtf1 alpha rich}".utf8))],
             ["#text"], "alpha"),
            ("url", [(.string, Data("https://example.com/alpha".utf8)),
                     (.URL, Data("https://example.com/alpha".utf8))],
             ["#url"], "alpha"),
            ("color", [(.string, Data("alpha color".utf8)),
                       (.init("com.apple.cocoa.pasteboard.color"), Data([1, 2, 3]))],
             ["#text"], "alpha"),
            ("pdf", [(.string, Data("alpha document".utf8)),
                     (.pdf, Data("%PDF-1.4 alpha".utf8))],
             ["#text"], "alpha"),
        ]

        for fixture in fixtures {
            let pb = makePasteboard()
            writeItems(pb, [fixture.reps])
            let store = storeCapturing(pb)
            #expect(store.items.count == 1, "fixture \(fixture.name) must capture")
            for prefix in fixture.prefixes {
                #expect(search(prefix, in: store).count == 1,
                        "\(fixture.name): \(prefix) must match alone")
                #expect(search("\(prefix) \(fixture.keyword)", in: store).count == 1,
                        "\(fixture.name): \(prefix) + keyword must match")
                #expect(search("\(fixture.keyword) \(prefix)", in: store).count == 1,
                        "\(fixture.name): keyword + \(prefix) must match")
            }
        }
    }

    @Test func hashTypedThroughChineseInputMethodRemainsTheASCIISyntaxPrefix() throws {
        // Chinese IMEs commit the shifted-3 character as ASCII '#'. Keep the
        // uncommitted token in completion mode, then verify the committed
        // token is parsed as a type filter once the user continues typing.
        let queryWhileTyping = SearchQuery.parse("#", lastTokenCommitted: false)
        #expect(queryWhileTyping.typeFilter == nil)
        #expect(queryWhileTyping.fuzzyTerms == "#")

        let queryAfterComposition = SearchQuery.parse("#text", lastTokenCommitted: true)
        #expect(queryAfterComposition.typeFilter == .text)
        #expect(queryAfterComposition.fuzzyTerms.isEmpty)
    }

    @Test func timeAndAppFiltersOnRecordMetadata() {
        let pb = makePasteboard()
        writeItems(pb, [[(.string, Data("dated content".utf8))]])
        let store = storeCapturing(pb, sourceHint: "com.example.Safari")

        #expect(search("@1h", in: store).count == 1)      // capturedAt = now
        #expect(search("@1m #text", in: store).count == 1)
        #expect(search(">safari", in: store).count == 1)  // bundle id substring
        #expect(search(">chrome", in: store).isEmpty)
    }

    @Test func exactNegationAndExactSettingUseContiguousUnits() {
        let pb = makePasteboard()
        writeItems(pb, [[(.string, Data("hello world".utf8))]])
        let store = storeCapturing(pb)

        #expect(search("'hello", in: store, mode: "fuzzy").count == 1)   // exact
        #expect(search("'hell", in: store, mode: "fuzzy").count == 1)    // substring
        #expect(search("!world", in: store).isEmpty)                     // excluded
        #expect(search("hello !world", in: store).isEmpty)
        // Exact mode: default is substring, ' flips to fuzzy.
        #expect(search("hello", in: store, mode: "exact").count == 1)
        #expect(search("'hlo", in: store, mode: "exact").isEmpty)
        #expect(search("hlo", in: store, mode: "exact").isEmpty)
    }

    @Test func migratedLegacyRowsAreSearchableIdentically() {
        // Legacy flattened rows projected onto the record model behave the
        // same for search as they used to.
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("maclip-search-legacy-\(UUID().uuidString)")
        let store = ClipboardStore(directory: dir)
        let legacy = LegacyMapping.record(
            timestamp: Date(), type: .text,
            textContent: "hello world", imageData: nil,
            filePaths: [], appSource: "com.example.app", legacyHash: "old"
        )
        store.insertRecord(legacy)
        let legacyImage = LegacyMapping.record(
            timestamp: Date(), type: .image,
            textContent: nil, imageData: Data([0x89, 0x50, 0x4E, 0x47]),
            filePaths: [], appSource: "com.example.app", legacyHash: "old2"
        )
        store.insertRecord(legacyImage)

        #expect(search("hello", in: store).count == 1)
        #expect(search("#text", in: store).count == 1)
        #expect(search("#image", in: store).count == 1)
        // v5 matches the bundle-id tail ("app"), never an arbitrary bundle
        // identifier substring such as "example".
        #expect(search(">app", in: store).count == 2)
    }
}

// MARK: - Extended #type filters (docs/search.md)

@MainActor
@Suite struct TypeFilterTests {

    private func makePasteboard() -> NSPasteboard {
        NSPasteboard(name: .init("maclip-typefilter-tests-\(UUID().uuidString)"))
    }

    private func storeWith(_ reps: [(NSPasteboard.PasteboardType, Data)]) throws -> ClipboardStore {
        let pb = makePasteboard()
        pb.clearContents()
        let item = NSPasteboardItem()
        for (type, data) in reps { item.setData(data, forType: type) }
        pb.writeObjects([item])
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("maclip-tf-\(UUID().uuidString)")
        let store = ClipboardStore(directory: dir)
        let record = try #require(PasteboardCapture.capture(from: pb, sourceHint: nil))
        store.insertRecord(record)
        return store
    }

    private func search(_ query: String, in store: ClipboardStore, mode: String = "fuzzy") -> [ClipboardItem] {
        SearchEngine.performSearch(
            parsed: SearchQuery.parse(query, lastTokenCommitted: true),
            allItems: store.items,
            searchMode: mode,
            isCancelled: { false }
        )
    }

    @Test func richFilterMatchesRichCopies() throws {
        let store = try storeWith([
            (.string, Data("hello".utf8)),
            (.rtf, Data("{\\rtf1 hello}".utf8)),
        ])
        #expect(search("#rich", in: store).isEmpty)
        // Legacy #text still matches rich copies — behavior unchanged.
        #expect(search("#text", in: store).count == 1)
    }

    @Test func urlColorAndPdfFiltersMatchByRepresentation() throws {
        let urlStore = try storeWith([
            (.string, Data("https://example.com/a".utf8)),
            (.URL, Data("https://example.com/a".utf8)),
        ])
        #expect(search("#url", in: urlStore).count == 1)

        let pdfStore = try storeWith([(.pdf, Data("%PDF-1.4 fake".utf8))])
        #expect(search("#file", in: pdfStore).count == 1)
    }

    @Test func newFiltersDoNotMatchPlainContent() throws {
        let store = try storeWith([(.string, Data("plain text".utf8))])
        #expect(search("#rich", in: store).isEmpty)
        #expect(search("#url", in: store).isEmpty)
        #expect(search("#color", in: store).isEmpty)
        #expect(search("#pdf", in: store).isEmpty)
        #expect(search("#text", in: store).count == 1)
    }

    @Test func invalidTypeTokensAreStillPlainFuzzyText() throws {
        let store = try storeWith([(.string, Data("#nope".utf8))])
        // An invalid #token is fuzzy text, exactly like before.
        #expect(search("#nope", in: store).count == 1)
    }
}


// MARK: - 用户规则 2026-11-17: fuzzy by default, ' for exact

@MainActor
@Suite struct DefaultSearchModeTests {

    @Test func effectiveModeDefaultsToFuzzy() {
        #expect(SearchEngine.effectiveSearchMode(nil) == "fuzzy")
        #expect(SearchEngine.effectiveSearchMode("fuzzy") == "fuzzy")
        #expect(SearchEngine.effectiveSearchMode("exact") == "exact")
        #expect(SearchEngine.effectiveSearchMode("garbage") == "fuzzy")
    }

    @Test func fuzzyIsTheDefaultBehaviorAndQuoteIsExact() {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("maclip-mode-\(UUID().uuidString)")
        let store = ClipboardStore(directory: dir)
        let data = Data("hello world".utf8)
        store.insertRecord(PasteboardRecord(
            capturedAt: Date(), changeCount: 1,
            sourceBundleID: nil, sourceMarker: nil,
            flags: [:], recordHash: "mode-1",
            kind: .text, previewText: "hello world", searchText: "hello world",
            totalBytes: data.count,
            items: [PasteboardItem(ordinal: 0, representations: [
                PasteboardRepresentation(ordinal: 0, uti: "public.utf8-plain-text",
                                         byteCount: data.count, sha256: "m",
                                         storage: .stored(data)),
            ])]
        ))

        func run(_ query: String) -> Int {
            SearchEngine.performSearch(
                parsed: SearchQuery.parse(query, lastTokenCommitted: true),
                allItems: store.items,
                searchMode: SearchEngine.effectiveSearchMode(nil),
                isCancelled: { false }
            ).count
        }
        #expect(run("hlo") == 1, "default mode must be fuzzy (fzf V2)")
        #expect(run("'hlo") == 0, "' prefix must mean exact substring")
        #expect(run("'hello") == 1)
    }
}
