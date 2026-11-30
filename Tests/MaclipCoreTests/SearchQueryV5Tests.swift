import Testing
import Foundation
import MaclipCore

@Suite struct SearchQueryV5Tests {
    private func hasFzfpMatch(in text: String, query: String) -> Bool {
        (try? RecordMatchIndex(text: text).match(query)) != nil
    }
    @Test func allDesignExamplesAndTrailingSpaceHaveSameMeaning() {
        #expect(abs((SearchQuery.parse("@3h").timeFilter ?? 0) - 3 * 3600) < 0.1)
        #expect(SearchQuery.parse("@3 ").fuzzyTerms == "@3")
        #expect(abs((SearchQuery.parse("@3hour").timeFilter ?? 0) - 3 * 3600) < 0.1)
        #expect(SearchQuery.parse("#f").fuzzyTerms == "#f")
        #expect(SearchQuery.parse("#ff").fuzzyTerms == "#ff")
        #expect(SearchQuery.parse("#3a7afe").fuzzyTerms == "#3a7afe")
        #expect(SearchQuery.parse("#图").fuzzyTerms == "#图")
        #expect(SearchQuery.parse("'#todo").fuzzyTerms == "'#todo")
        #expect(SearchQuery.parse("email@1h").fuzzyTerms == "email@1h")
    }

    @Test func typePrefixesIncludeChineseAndRejectAmbiguous() {
        #expect(SearchQuery.parse("#t").fuzzyTerms == "#t")
        #expect(SearchQuery.parse("#im").fuzzyTerms == "#im")
        #expect(SearchQuery.parse("#text").typeFilter == .text)
        #expect(SearchQuery.parse("#image").typeFilter == .image)
        #expect(SearchQuery.parse("#文").isEmpty == false)
        #expect(SearchQuery.parse("#文").typeFilter == nil)
        #expect(SearchSyntax.completions(for: "#文").map(\.replacement) == ["#text", "#file"])
    }

    @Test func durationCandidatesAndInvalidValues() {
        #expect(SearchSyntax.completions(for: "@3").map(\.replacement) == ["@3m", "@3h", "@3d", "@3w"])
        #expect(SearchSyntax.completions(for: "@").map(\.replacement) == ["@10m", "@1h", "@1d", "@1w", "@30d"])
        for token in ["@0", "@3x", "@1.5h", "@1h30m", "@3s", "@yesterday"] {
            let q = SearchQuery.parse(token)
            #expect(q.fuzzyTerms == token)
            #expect(q.timeFilter == nil)
        }
    }

    @Test func appNamesPinyinExactCurrentAndBundleTail() {
        let now = Date()
        let notes = AppSearchEntry(bundleID: "com.apple.Notes", currentName: "备忘录",
                                   chineseName: "备忘录", englishName: "Notes", shortName: "Notes",
                                   bundleTail: "Notes", pinyin: "beiwanglu", initials: "bwl", lastCopied: now)
        let chrome = AppSearchEntry(bundleID: "com.google.Chrome", currentName: "Google Chrome",
                                    englishName: "Google Chrome", shortName: "Chrome",
                                    bundleTail: "Chrome", lastCopied: now.addingTimeInterval(-1))
        let canary = AppSearchEntry(bundleID: "com.google.Chrome.canary", currentName: "Google Chrome Canary",
                                    englishName: "Google Chrome Canary", bundleTail: "canary")
        let catalog = [notes, chrome, canary]
        #expect(SearchQuery.parse(">备忘录", appCatalog: catalog).appFilters == [["com.apple.Notes"]])
        #expect(SearchQuery.parse(">notes", appCatalog: catalog).appFilters == [["com.apple.Notes"]])
        #expect(SearchQuery.parse(">bwl", appCatalog: catalog).fuzzyTerms == ">bwl")
        #expect(SearchQuery.parse(">com", appCatalog: catalog).fuzzyTerms == ">com")
        #expect(SearchQuery.parse(">GoogleChrome", appCatalog: catalog).appFilters == [["com.google.Chrome"]])
        #expect(SearchQuery.parse(">chrome", appCatalog: catalog).appFilters.count == 1)
    }

    @Test func appCompletionUsesDisplayNameAndCarriesIconMetadata() {
        let app = AppSearchEntry(bundleID: "com.google.Chrome", currentName: "Google Chrome",
                                 englishName: "Google Chrome", bundleTail: "Chrome")
        let candidate = SearchSyntax.completions(for: ">g", apps: [app]).first
        #expect(candidate?.replacement == ">GoogleChrome")
        #expect(candidate?.app?.bundleID == "com.google.Chrome")
    }

    @Test func appCandidatesKeepLocalizedNamesAndInMemoryPinyinAliases() {
        let app = AppSearchEntry(bundleID: "com.example.Notes", currentName: "备忘录",
            chineseName: "备忘录", englishName: "Notes", shortName: "Notes",
            pinyin: AppNameAliases.full("备忘录"), initials: AppNameAliases.initials("备忘录"))
        #expect(app.pinyin == "beiwanglu")
        #expect(app.initials == "bwl")
        for token in [">备忘", ">notes", ">bei", ">beiwang", ">bwl"] {
            #expect(SearchSyntax.completions(for: token, apps: [app]).first?.app?.bundleID == app.bundleID)
        }
        #expect(SearchSyntax.classify(">bei", apps: [app]) == .fuzzy)
        #expect(SearchSyntax.classify(">备忘录", apps: [app]) == .app([app.bundleID]))
        #expect(SearchSyntax.classify(">notes", apps: [app]) == .app([app.bundleID]))
    }

    @Test func repeatedFiltersAreOrAndDifferentClassesRemainAnd() {
        let q = SearchQuery.parse("#image #file @1h @3d >a >b", appCatalog: [
            AppSearchEntry(bundleID: "a", currentName: "A"),
            AppSearchEntry(bundleID: "b", currentName: "B")
        ])
        #expect(q.typeFilters == [.image, .file])
        #expect(q.timeFilters.count == 2)
        #expect(q.appFilters.count == 2)
    }

    @Test func punctuationAndCursorDoNotChangeParsing() {
        #expect(SearchQuery.parse("》chrome").fuzzyTerms == "》chrome")
        #expect(SearchQuery.parse("‘词").fuzzyTerms == "‘词")
        let q = SearchQuery.parse("@3h words")
        #expect(abs((q.timeFilter ?? 0) - 3 * 3600) < 0.1)
        #expect(q.fuzzyTerms == "words")
    }

    @Test func markedTextDisablesRecoloringUntilCommit() {
        #expect(!SearchSyntax.shouldApplyColoring(markedRange: NSRange(location: 0, length: 1)))
        #expect(SearchSyntax.shouldApplyColoring(markedRange: NSRange(location: 13, length: 0)))
        #expect(SearchSyntax.shouldApplyColoring(markedRange: NSRange(location: NSNotFound, length: 0)))
    }

    @Test func repeatedFiltersActuallyUseOrGroups() {
        let now = Date()
        let image = ClipboardItem(id: 1, timestamp: now, type: .image, textContent: nil,
                                  imageData: nil, filePaths: [], appSource: "com.a",
                                  contentFlags: [.image])
        let pdf = ClipboardItem(id: 2, timestamp: now, type: .file, textContent: nil,
                                imageData: nil, filePaths: ["/tmp/a.pdf"], appSource: "com.b",
                                contentFlags: [.file, .pdf])
        let catalog = [AppSearchEntry(bundleID: "com.a", currentName: "Alpha"),
                       AppSearchEntry(bundleID: "com.b", currentName: "Beta")]
        let parsed = SearchQuery.parse("#image #file >alpha >beta", appCatalog: catalog)
        let result = SearchEngine.performSearch(parsed: parsed, allItems: [image, pdf])
        #expect(result.count == 2)
    }

    @Test func unitPinyinSharesFzfScaleAndExactRequiresSourceAdjacency() {
        let now = Date()
        let notes = ClipboardItem(id: 10, timestamp: now, type: .text,
                                  textContent: "备忘录", imageData: nil, filePaths: [],
                                  appSource: nil, contentFlags: [.plain])
        let fuzzyEnglish = ClipboardItem(id: 11, timestamp: now, type: .text,
                                         textContent: "b---w---l", imageData: nil, filePaths: [],
                                         appSource: nil, contentFlags: [.plain])
        let splitChinese = ClipboardItem(id: 12, timestamp: now, type: .text,
                                         textContent: "备 忘录", imageData: nil, filePaths: [],
                                         appSource: nil, contentFlags: [.plain])
        let items = [notes, fuzzyEnglish, splitChinese]

        func search(_ term: String) -> [ClipboardItem] {
            SearchEngine.performSearch(parsed: SearchQuery.parse(term), allItems: items)
        }

        #expect(search("bwl").first?.id == 10)
        #expect(search("beiwang").first?.id == 10)
        #expect(search("bw").contains { $0.id == 10 })
        #expect(search("bw").contains { $0.id == 12 })
        #expect(!search("bnl").contains { $0.id == 10 })
        #expect(search("'bwl").map { $0.id } == [10])
        #expect(!search("!bwl").contains { $0.id == 10 })
    }

    @Test func pinyinWorksAlongsideOriginalTextAndMixedTerms() {
        let item = ClipboardItem(id: 20, timestamp: Date(), type: .text,
                                 textContent: "Meeting 备忘录", imageData: nil,
                                 filePaths: [], appSource: nil, contentFlags: [.plain])
        let parsed = SearchQuery.parse("meeting bwl")
        let result = SearchEngine.performSearch(parsed: parsed, allItems: [item])
        #expect(result.map { $0.id } == [20])
        #expect(AppNameAliases.initials("备 忘录") == "bwl")
        #expect(SearchHighlight.ranges(in: "备忘录", query: "bwl") == [NSRange(location: 0, length: 3)])
        #expect(SearchHighlight.ranges(in: "alpha clipboard search 你好世界 record 0", query: "nh") == [NSRange(location: 23, length: 2)])
    }

    @Test func mixedUnitFuzzySkipsWhitespaceAndExactRetainsIt() {
        for source in ["59 系列", "59系列", "59\t\r\n系列", "59\u{3000}系列"] {
            let item = ClipboardItem(id: 21, timestamp: Date(), type: .text,
                                     textContent: source, imageData: nil, filePaths: [],
                                     appSource: nil, contentFlags: [.plain])
            for query in ["59xl", "59xilie"] {
                #expect(SearchEngine.performSearch(parsed: SearchQuery.parse(query), allItems: [item]).count == 1)
                let ranges = SearchHighlight.ranges(in: source, query: query)
                let hit = ranges.map { (source as NSString).substring(with: $0) }.joined()
                #expect(hit == "59系列", "whitespace is not highlighted: \(query)")
            }
            #expect(SearchEngine.performSearch(parsed: SearchQuery.parse("'59xl"), allItems: [item]).count == (source == "59系列" ? 1 : 0))
        }
        #expect(hasFzfpMatch(in: "ab 备忘录", query: "abbwl"))
        #expect(hasFzfpMatch(in: "59-系列", query: "59xl"))
        let mixed = ClipboardItem(id: 22, timestamp: Date(), type: .text,
                                  textContent: "ab 备忘录", imageData: nil, filePaths: [],
                                  appSource: nil, contentFlags: [.plain])
        #expect(SearchEngine.performSearch(parsed: SearchQuery.parse("ab bwl"), allItems: [mixed]).count == 1)
    }

    @Test func polyphonicPinyinMatchesAnyReadingWithoutSchemaChanges() {
        let cases: [(String, [String])] = [
            ("地址", ["dizhi", "dezhi"]),
            ("银行", ["yinhang", "yinxing"]),
            ("重量", ["zhongliang", "chongliang"]),
            ("成长", ["chengzhang", "chengchang"]),
            ("乐", ["le", "yue"]),
            ("音乐", ["yinle", "yinyue"])
        ]
        for (text, readings) in cases {
            for reading in readings {
                #expect(hasFzfpMatch(in: text, query: reading), "\(text) should support \(reading)")
            }
        }
        let item = ClipboardItem(id: 90, timestamp: Date(), type: .text,
                                 textContent: "收货地址", imageData: nil, filePaths: [],
                                 appSource: nil, contentFlags: [.plain])
        func matches(_ term: String) -> Bool {
            SearchEngine.performSearch(parsed: SearchQuery.parse(term),
                                       allItems: [item]).count == 1
        }
        #expect(matches("shouhuodizhi"))
        #expect(matches("dizhi"))
        #expect(matches("shdz"))
        #expect(!matches("shdd")) // 址 is zhi; de/di share the same initial d.
        #expect(matches("'dizhi"))
        #expect(!matches("!dizhi"))
        #expect(SearchHighlight.ranges(in: "收货地址", query: "dizhi") == [NSRange(location: 2, length: 2)])
        #expect(SearchHighlight.ranges(in: "会议银行记录", query: "hang") == [NSRange(location: 3, length: 1)])
        #expect(SearchHighlight.ranges(in: "👋音乐", query: "yinyue") == [NSRange(location: 2, length: 2)])
        #expect(hasFzfpMatch(in: "地行重长乐", query: "dihangchongzhangyue"))
        #expect(hasFzfpMatch(in: "地行重长乐", query: "dxzc l".replacingOccurrences(of: " ", with: "")))
        #expect(hasFzfpMatch(in: String(repeating: "地行重长乐", count: 6),
                                    query: String(repeating: "dihangchongzhangyue", count: 6)))
        #expect(hasFzfpMatch(in: "收货地址", query: "shhz")) // sh=收, h=货; skip 地.
    }

    @Test func completionDescriptionsFollowEnglishAndChineseLocales() {
        let previous = L10n.forcedLanguage
        defer { L10n.forcedLanguage = previous }
        L10n.forcedLanguage = "en"
        #expect(SearchSyntax.completions(for: "@").first?.description == "within 10 min")
        #expect(SearchSyntax.durationDescription("@30d") == "within 30 days")
        #expect(SearchSyntax.durationDescription("@90m") == "within 90 min")
        #expect(SearchSyntax.completions(for: "#i").first?.description == "Screenshots, images and image files")
        L10n.forcedLanguage = "zh-Hans"
        #expect(SearchSyntax.completions(for: "@").first?.description == "10分钟内")
        #expect(SearchSyntax.durationDescription("@30d") == "30天内")
        #expect(SearchSyntax.completions(for: "#i").first?.description == "截图、图片和图片文件")
    }
}
