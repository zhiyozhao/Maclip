import AppKit
import MaclipCore
import Testing
@testable import Maclip

@MainActor @Suite struct TypeFilterV2Tests {
    private func item(_ pairs: [(String, String)]) -> PasteboardItem {
        PasteboardItem(ordinal: 0, representations: pairs.enumerated().map { index, pair in
            let data = Data(pair.1.utf8)
            return PasteboardRepresentation(ordinal: index, uti: pair.0, byteCount: data.count,
                                           sha256: "type-v2-\(index)", storage: .stored(data))
        })
    }

    @Test func everyDesign155RuleAnd156ExampleAgreesAfterReload() throws {
        let cases: [(String, [[(String, String)]], ClipboardItem.ContentFlags)] = [
            ("plain", [[("public.utf8-plain-text", "some text")]], [.plain]),
            ("web text", [[("public.html", "<p>text</p>"), ("public.utf8-plain-text", "some text")]], [.plain]),
            ("address bar", [[("public.utf8-plain-text", "  https://example.com/a?q=1#b\n")]], [.plain, .url]),
            ("embedded URL", [[("public.utf8-plain-text", "visit https://example.com")]], [.plain]),
            ("screenshot", [[("public.tiff", "image bytes")]], [.image]),
            ("HEIC", [[("public.heic", "image bytes")]], [.image]),
            ("SVG", [[("public.svg-image", "image bytes")]], [.image]),
            ("GIF", [[("com.compuserve.gif", "image bytes")]], [.image]),
            ("WebP", [[("org.webmproject.webp", "image bytes")]], [.image]),
            ("RAW", [[("public.camera-raw-image", "image bytes")]], [.image]),
            ("PSD", [[("com.adobe.photoshop-image", "image bytes")]], [.image]),
            ("browser image", [[("public.png", "image bytes")]], [.image]),
            ("Chat image", [[("public.file-url", "file:///tmp/does-not-exist.jpg"), ("public.png", "image bytes")]], [.file, .image]),
            ("Finder png", [[("public.file-url", "file:///tmp/missing.PNG")]], [.file, .image]),
            ("Finder pdf", [[("public.file-url", "file:///tmp/missing.pdf")]], [.file]),
            ("Finder folder", [[("public.file-url", "file:///tmp/folder/")]], [.file]),
            ("Finder Word with icon", [[("public.file-url", "file:///tmp/report.docx"), ("com.apple.icns", "icon"), ("public.utf8-plain-text", "report.docx")]], [.file]),
            ("Excel Word text preview", [[("public.utf8-plain-text", "cells"), ("public.rtf", "rich"), ("public.tiff", "preview"), ("com.adobe.pdf", "preview")]], [.plain]),
            ("rich only", [[("public.rtfd", "rich"), ("public.png", "preview")]], [.plain]),
            ("Keynote shape", [[("com.example.private", "shape"), ("com.adobe.pdf", "pdf"), ("public.tiff", "image")]], [.image]),
            ("hex color", [[("com.apple.cocoa.pasteboard.color", "color"), ("public.utf8-plain-text", "#FF0000")]], [.plain]),
            ("URL representation", [[("public.url", "https://example.com")]], [.plain, .url]),
            ("PDF data", [[("com.adobe.pdf", "pdf")]], [.file]),
            ("color only", [[("com.apple.cocoa.pasteboard.color", "color")]], []),
            ("private only", [[("com.example.private", "private")]], []),
            ("mixed items", [[("public.file-url", "file:///tmp/a.png")], [("public.file-url", "file:///tmp/b.jpg")], [("public.file-url", "file:///tmp/c.pdf")]], [.file, .image]),
            ("file and text items", [[("public.file-url", "file:///tmp/a.docx")], [("public.utf8-plain-text", "https://example.com")]], [.file, .plain, .url]),
        ]
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("maclip-types-v2-\(UUID().uuidString)")
        var expected: [Int64: ClipboardItem.ContentFlags] = [:]
        do {
            let store = ClipboardStore(directory: directory)
            for (index, fixture) in cases.enumerated() {
                let items = fixture.1.enumerated().map { ordinal, pairs in
                    var value = item(pairs); value.ordinal = ordinal; return value
                }
                let flags = PasteboardProjection.contentFlags(of: items)
                #expect(flags.intersection([.plain, .image, .file, .url]) == fixture.2, "\(fixture.0)")
                let text = PasteboardProjection.plainText(of: items)
                let record = PasteboardRecord(capturedAt: Date(), changeCount: index, sourceBundleID: nil,
                    sourceMarker: nil, flags: [:], recordHash: "type-v2-\(index)",
                    kind: PasteboardProjection.kind(of: items), previewText: text, searchText: text,
                    totalBytes: items.flatMap(\.representations).reduce(0) { $0 + $1.byteCount }, items: items)
                store.insertRecord(record)
                let saved = try #require(store.items.first)
                expected[saved.id] = fixture.2
                #expect(saved.contentFlags.intersection([.plain, .image, .file, .url]) == fixture.2, "\(fixture.0) inserted")
            }
        }
        let reopened = ClipboardStore(directory: directory)
        for value in reopened.items {
            let flags = try #require(expected[value.id])
            #expect(value.contentFlags.intersection([.plain, .image, .file, .url]) == flags)
            for type in SearchSyntax.FilterType.allCases {
                let matches = SearchEngine.performSearch(parsed: SearchQuery.parse("#" + type.rawValue),
                                                         allItems: [value]).count == 1
                let flag: ClipboardItem.ContentFlags = switch type {
                case .text: .plain
                case .image: .image
                case .file: .file
                case .url: .url
                }
                if !flag.isEmpty { #expect(matches == flags.contains(flag)) }
            }
        }
    }

    @Test func syntaxCandidatesAndColoringShareFourCanonicalTypes() {
        #expect(SearchSyntax.completions(for: "#").map(\.replacement) == ["#text", "#image", "#file", "#url"])
        for token in ["#pdf", "#rich", "#color", "#富文本", "#颜色"] {
            #expect(SearchSyntax.classify(token) == .fuzzy)
            #expect(SearchSyntax.completions(for: token).isEmpty)
            #expect(SearchCompletionKey.syntaxRanges(in: token, apps: []).isEmpty)
            #expect(SearchQuery.parse(token).fuzzyTerms == token)
        }
        for (token, type) in [("#文字", SearchSyntax.FilterType.text), ("#link", .url), ("#网址", .url)] {
            #expect(SearchSyntax.classify(token) == .type(type))
            #expect(SearchSyntax.completions(for: token).first?.replacement == "#" + type.rawValue)
            #expect(!SearchCompletionKey.syntaxRanges(in: token, apps: []).isEmpty)
        }
    }

    @Test func everyFilenameIncludingChatAttachmentsIsSearchableAndHighlightedWithoutParentPaths() throws {
        let paths = ["/tmp/never-match-parent/alpha.docx", "/tmp/never-match-parent/旅行照片.jpg", "/tmp/never-match-parent/omega.pdf"]
        let items = paths.enumerated().map { ordinal, path in
            var value = item([("public.file-url", URL(fileURLWithPath: path).absoluteString),
                              ("public.png", "attached thumbnail")])
            value.ordinal = ordinal
            return value
        }
        let record = PasteboardRecord(capturedAt: Date(), changeCount: 1, sourceBundleID: "com.example.Chat",
            sourceMarker: nil, flags: [:], recordHash: "filenames", kind: .file,
            previewText: nil, searchText: PasteboardProjection.searchText(kind: .file, items: items), totalBytes: 100, items: items)
        let value = ClipboardItem(record: record, id: 1)
        #expect(value.contentFlags.contains([.image, .file]))
        for query in ["alpha", "旅行", "omega"] {
            #expect(SearchEngine.performSearch(parsed: SearchQuery.parse(query), allItems: [value]).count == 1)
            let title = FileNamePresentation.rowTitle(paths: paths, query: query, fallback: "alpha.docx")
            #expect(title.contains(query))
            let rendered = FileNamePresentation.highlighted(title, query: query)
            let hit = try #require(SearchHighlight.ranges(in: rendered.string, query: query).first)
            let color = rendered.attribute(.foregroundColor, at: hit.location, effectiveRange: nil) as? NSColor
            #expect(color?.usingColorSpace(.sRGB) == SearchHighlightColor.orange.usingColorSpace(.sRGB))
            #expect(!rendered.string.contains("never-match-parent"))
        }
        #expect(SearchEngine.performSearch(parsed: SearchQuery.parse("never-match-parent"), allItems: [value]).isEmpty)
    }
}
