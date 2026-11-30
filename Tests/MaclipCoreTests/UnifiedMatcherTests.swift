import Foundation
import Fzfp
import MaclipCore
import Testing

/// fzfp owns IME spelling, polyphony, scoring and optimal alignment. These
/// expectations come from its public IME contract, not Maclip's retired DP.
@Suite struct UnifiedMatcherTests {
    @Test func confirmedFzfpSpellingsAndUTF16Alignment() throws {
        let cases: [(String, [String], [NSRange])] = [
            ("abc def 苹果", ["abcpg"], [NSRange(location: 0, length: 3), NSRange(location: 8, length: 2)]),
            ("59 系列", ["59xl", "59xilie", "59xil"], [NSRange(location: 0, length: 2), NSRange(location: 3, length: 2)]),
            ("收货地址", ["shdz", "shouhdz", "shouhuodizhi"], [NSRange(location: 0, length: 4)]),
            ("收货地址", ["dizhi", "dezhi"], [NSRange(location: 2, length: 2)]),
            ("备忘录", ["bwl", "beiwl", "备wl"], [NSRange(location: 0, length: 3)]),
            ("备忘录", ["beiwa", "beiw", "beiwan", "beiwang"], [NSRange(location: 0, length: 2)]),
            ("备忘录", ["b", "be", "bei"], [NSRange(location: 0, length: 1)]),
            ("宣导", ["xuandao", "xvandao"], [NSRange(location: 0, length: 2)]),
            ("女中", ["nvzhong"], [NSRange(location: 0, length: 2)]),
            ("乐", ["le", "yue"], [NSRange(location: 0, length: 1)]),
            ("行重长乐", ["hangchongzhangyue", "xingzhongchangle"], [NSRange(location: 0, length: 4)]),
            ("👋\r\n\u{3000}备忘录", ["👋bwl"], [NSRange(location: 0, length: 2), NSRange(location: 5, length: 3)]),
            ("𰻝", ["biang", "b", "𰻝"], [NSRange(location: 0, length: 2)])
        ]
        for (text, queries, expected) in cases {
            for query in queries {
                let hit = try #require(try RecordMatchIndex(text: text).match(query), "\(text)/\(query)")
                #expect(hit.ranges == expected, "\(text)/\(query)")
                #expect(SearchHighlight.ranges(in: text, query: query) == expected)
            }
        }
        for (text, query) in [("天气", "tiaq"), ("备忘录", "eil"), ("音中", "inzhong"),
                              ("女中", "nuzhong"), ("宣中", "xvzhong"), ("的", "de5")] {
            #expect(try RecordMatchIndex(text: text).match(query) == nil, "\(text)/\(query)")
        }
    }

    @Test func exactExclusionAndSettingUseNativeContiguousMatcher() throws {
        func item(_ text: String) -> ClipboardItem {
            ClipboardItem(id: 1, timestamp: Date(), type: .text, textContent: text,
                          imageData: nil, filePaths: [], appSource: nil)
        }
        #expect(SearchHighlight.ranges(in: "备忘录", query: "'bwl") == [NSRange(location: 0, length: 3)])
        #expect(SearchHighlight.ranges(in: "abc def 苹果", query: "'abcpg").isEmpty)
        #expect(SearchEngine.performSearch(parsed: SearchQuery.parse("!pg"), allItems: [item("苹果")]).isEmpty)
        #expect(SearchEngine.performSearch(parsed: SearchQuery.parse("!pg"), allItems: [item("苹 果")]).count == 1)
        #expect(SearchHighlight.ranges(in: "苹果", query: "!pg").isEmpty)
        #expect(SearchHighlight.ranges(in: "prefix launch tail", query: "'launch") == [NSRange(location: 7, length: 6)])
        #expect(SearchEngine.performSearch(parsed: SearchQuery.parse("bwl"), allItems: [item("备 忘录")], searchMode: "exact").isEmpty)
        // The best fuzzy alignment can be disjoint even when a contiguous
        // alignment exists. Exact must call its own native algorithm.
        let text = "a B----C / abc"
        let direct = try Index([text], options: Options(scheme: .history)).find("abc", positions: true, exact: true)
        #expect(try RecordMatchIndex(text: text).match("abc", exact: true)?.ranges
                == SearchHighlight.merged(try #require(direct.first?.alignment).utf16Ranges(in: text)))
    }

    @Test func fullTextPinyinAndCollapsedRowUseSourceOffsets() throws {
        let text = "\r\n\t 59 \t系列\nabc def 苹果"
        let projected = RowSearchProjection(source: text, ranges: SearchHighlight.ranges(in: text, query: "59xl abcpg"))
        #expect(projected.text == "59 系列 abc def 苹果")
        #expect(projected.ranges.map { (projected.text as NSString).substring(with: $0) }.joined() == "59系列abc苹果")
        let source = String(repeating: "synthetic 你好\n", count: 10_000) + "尾部标识"
        let tail = (source as NSString).range(of: "尾部标识")
        #expect(SearchHighlight.ranges(in: source, query: "weibubiaoshi") == [tail])
        #expect(SearchHighlight.ranges(in: source, query: "'weibubiaoshi") == [tail])
        let record = ClipboardItem(id: 1, timestamp: Date(), type: .text, textContent: source, imageData: nil, filePaths: [], appSource: nil)
        #expect(SearchEngine.performSearch(parsed: SearchQuery.parse("weibubiaoshi"), allItems: [record]).count == 1)
        #expect(SearchEngine.performSearch(parsed: SearchQuery.parse("!weibubiaoshi"), allItems: [record]).isEmpty)
    }

    @Test func rankAndHighlightMatchHistorySchemeOracle() throws {
        let corpus = ["宣导员", "x__u__a__n__d__a__o", "今天的宣导员会议", "xuandao", "备忘录", "b__w__l", "bwl", "BWL", "👋备忘录"]
        let records = corpus.enumerated().map { id, text in
            ClipboardItem(id: Int64(id), timestamp: Date(), type: .text, textContent: text, imageData: nil, filePaths: [], appSource: nil)
        }
        let oracle = try Index(corpus, options: Options(scheme: .history))
        for query in ["xuandao", "xdao", "bwl", "b", "beiwl"] {
            let expected = try oracle.find(query, positions: true)
            #expect(SearchEngine.performSearch(parsed: SearchQuery.parse(query), allItems: records).map(\.id) == expected.map { Int64($0.index) })
            for hit in expected {
                let direct = try #require(try records[hit.index].matchIndex.match(query))
                #expect(direct.score == hit.score)
                #expect(direct.ranges == SearchHighlight.merged(try #require(hit.alignment).utf16Ranges(in: corpus[hit.index])))
            }
        }
        // Literal spelling has the fzfp floor, phonetic spelling loses exactly
        // the library's one point. Maclip must not restore its old Han bonus.
        #expect(try RecordMatchIndex(text: "xuandao").match("xuandao")!.score
                == RecordMatchIndex(text: "宣导").match("xuandao")!.score + 1)
    }

    @MainActor @Test func immediateCancelledSearchCannotPublishStaleResults() async {
        let records = (0..<1_300).map { index in
            ClipboardItem(id: Int64(index), timestamp: Date(), type: .text,
                          textContent: index == 0 ? "abc def 苹果" : "备忘录 \(index)",
                          imageData: nil, filePaths: [], appSource: nil)
        }
        let engine = SearchEngine()
        engine.search(query: "bwl", allItems: records)
        engine.search(query: "abcpg", allItems: records)
        await engine.waitForSearch()
        #expect(engine.results.map(\.id) == [0])
        engine.search(query: "bwl", allItems: records)
        engine.search(query: "", allItems: records)
        await engine.waitForSearch()
        #expect(engine.results.count == records.count)
    }

    @MainActor @Test func firstAppendAndBackspaceSearchLatency() async {
        let library = (0..<1_300).map { index in
            ClipboardItem(id: Int64(index), timestamp: Date(), type: .text,
                          textContent: "abc def 苹果 59 系列 收货地址 备忘录 \(index)",
                          imageData: nil, filePaths: [], appSource: nil)
        }
        let document = [ClipboardItem(id: 9_999, timestamp: Date(), type: .text,
            textContent: "收货地址\n" + String(repeating: "synthetic line 你好 0123456789\n", count: 39_999) + "END",
            imageData: nil, filePaths: [], appSource: nil)]
        for (scenario, records) in [("library1300", library), ("document40001", document)] {
            let engine = SearchEngine()
            var samples: [String: [Double]] = [:]
            var main: [Double] = []
            for _ in 0..<10 {
                engine.search(query: "", allItems: records)
                for (stage, query) in [("first", "s"), ("append", "shdz"), ("backspace", "shd")] {
                    let started = ProcessInfo.processInfo.systemUptime
                    engine.search(query: query, allItems: records)
                    main.append((ProcessInfo.processInfo.systemUptime - started) * 1000)
                    await engine.waitForSearch()
                    samples[stage, default: []].append((ProcessInfo.processInfo.systemUptime - started) * 1000)
                    #expect(!engine.results.isEmpty)
                }
            }
            for stage in ["first", "append", "backspace"] {
                print("UNIT_RESULT scenario=\(scenario) stage=\(stage) n=10 p95_ms=\(samples[stage]!.max()!)")
                if scenario == "document40001", ProcessInfo.processInfo.environment["MACLIP_FZFP_PROFILE"] == "1" {
                    #expect(samples[stage]!.max()! < 50)
                }
            }
            let p95 = main.sorted()[28]
            print("UNIT_MAIN scenario=\(scenario) n=30 p95_ms=\(p95)")
            #expect(p95 < 16)
        }
    }
}
