import Foundation
import Fzfp
import MaclipCore
import Testing

@Suite struct FzfpContractTests {
    private struct Random {
        var seed: UInt64 = 0xf2f0_2026_1128
        mutating func next(_ bound: Int) -> Int {
            seed = seed &* 6364136223846793005 &+ 1442695040888963407
            return Int((seed >> 33) % UInt64(bound))
        }
    }

    @Test func systematicCommonHanRecallAndOptimalAlignmentOracle() throws {
        // Independent IME spellings, including alternate readings. No bundled
        // application dictionary or ICU-generated record index is involved.
        let words: [(String, [String])] = [
            ("宣", ["xuan", "xvan"]), ("导", ["dao"]), ("员", ["yuan", "yvan"]),
            ("收", ["shou"]), ("货", ["huo"]), ("地", ["de", "di"]), ("址", ["zhi"]),
            ("备", ["bei"]), ("忘", ["wang"]), ("录", ["lu"]), ("系", ["xi", "ji"]),
            ("列", ["lie"]), ("行", ["xing", "hang"]), ("重", ["zhong", "chong"]),
            ("长", ["chang", "zhang"]), ("乐", ["le", "yue"]), ("爱", ["ai"]),
            ("中", ["zhong"]), ("文", ["wen"]), ("天", ["tian"]), ("气", ["qi"]),
            ("女", ["nv"]), ("略", ["lve", "lue"]), ("全", ["quan", "qvan"]),
            ("界", ["jie"]), ("好", ["hao"]), ("你", ["ni"]), ("月", ["yue", "yve"])]
        var rng = Random()
        var count = 0
        for _ in 0..<1_000 {
            let units = (0..<(2 + rng.next(4))).map { _ in words[rng.next(words.count)] }
            let readings = units.map { $0.1[rng.next($0.1.count)] }
            let source = "👋 [" + units.map(\.0).joined() + "]\r\nEnglish tail"
            let queries = [readings.joined(), readings.map { String($0.prefix(1)) }.joined(),
                           readings.enumerated().map { $0.offset.isMultiple(of: 2) ? $0.element : String($0.element.prefix(1)) }.joined()]
            let record = RecordMatchIndex(text: source)
            let oracle = try Index([source], options: Options(scheme: .history), workers: 1)
            for query in queries {
                let expected = try #require(try oracle.find(query, positions: true).first)
                let actual = try #require(try record.match(query))
                #expect(actual.score == expected.score)
                #expect(actual.ranges == SearchHighlight.merged(try #require(expected.alignment).utf16Ranges(in: source)))
                count += 1
            }
        }
        print("FZFP_SYSTEMATIC combinations=1000 queries=\(count) recall=100% alignment_parity=true")
    }

    @Test func randomizedEnglishAndMixedCorpusMatchesNativeHistoryIndex() throws {
        var rng = Random()
        let alphabet = Array("aAbBcCdD_- /0123")
        let texts = (0..<320).map { index in
            String((0..<32).map { _ in alphabet[rng.next(alphabet.count)] }) + (index.isMultiple(of: 3) ? " 备忘录" : "")
        }
        let records = texts.enumerated().map { record($0.offset, $0.element) }
        let session = FzfpSearchSession()
        let native = try Index(texts, options: Options(scheme: .history))
        for _ in 0..<200 {
            let query = String((0..<(1 + rng.next(5))).map { _ in Array("abcd0123")[rng.next(8)] })
            for exact in [false, true] {
                let oracle = try native.find(query, positions: true, exact: exact)
                let actual = session.search(parsed: SearchQuery.parse(query), items: records, searchMode: exact ? "exact" : "fuzzy")
                #expect(actual.map(\.id) == oracle.map { Int64($0.index) })
                for hit in oracle.prefix(5) {
                    #expect(SearchHighlight.ranges(in: texts[hit.index], query: query, exact: exact)
                            == SearchHighlight.merged(try #require(hit.alignment).utf16Ranges(in: texts[hit.index])))
                }
            }
        }
        print("FZFP_ORACLE candidates=320 queries=200 modes=2 rank_alignment_parity=true")
    }

    @Test func corpusRebuildsOnAddDeleteReplaceAndHistoryReorderOnly() throws {
        var rows = (0..<1_300).map { record($0, "备忘录 synthetic \($0)") }
        let session = FzfpSearchSession()
        func search(_ query: String) -> [ClipboardItem] { session.search(parsed: SearchQuery.parse(query), items: rows) }
        #expect(search("bwl").count == rows.count)
        print("FZFP_REBUILD stage=initial n=1300 ms=\(session.lastRebuildMilliseconds)")
        #expect(session.rebuildCount == 1)
        _ = search("bei"); _ = search("b")
        #expect(session.rebuildCount == 1)
        rows.insert(record(9_999, "备忘录 inserted"), at: 0)
        #expect(search("bwl").first?.id == 9_999)
        print("FZFP_REBUILD stage=add n=1301 ms=\(session.lastRebuildMilliseconds)")
        #expect(session.rebuildCount == 2)
        rows.removeFirst()
        #expect(search("bwl").count == 1_300)
        print("FZFP_REBUILD stage=delete n=1300 ms=\(session.lastRebuildMilliseconds)")
        #expect(session.rebuildCount == 3)
        rows[0] = record(0, "unique replacement")
        #expect(search("replacement").map(\.id) == [0])
        #expect(!search("bwl").contains { $0.id == 0 })
        #expect(session.rebuildCount == 4)
        rows.swapAt(1, 2)
        #expect(search("bwl").prefix(2).map(\.id) == [2, 1])
        #expect(session.rebuildCount == 5)
    }

    @Test func filtersAndMultipleTermsDoNotLoseHitsBeyondAnyLocalTopK() throws {
        let rows = (0..<300).map { index in
            ClipboardItem(id: Int64(index), timestamp: Date(), type: .text,
                          textContent: index == 299 ? "备忘录 needle" : "备忘录",
                          imageData: nil, filePaths: [], appSource: index == 299 ? "com.notes" : "com.other", contentFlags: [.plain])
        }
        let session = FzfpSearchSession()
        #expect(session.search(parsed: SearchQuery.parse("bwl needle"), items: rows).map(\.id) == [299])
        let catalog = [AppSearchEntry(bundleID: "com.notes", currentName: "Notes")]
        #expect(session.search(parsed: SearchQuery.parse(">notes #text bwl", appCatalog: catalog), items: rows).map(\.id) == [299])
        #expect(session.search(parsed: SearchQuery.parse("bwl !needle"), items: rows).count == 299)
        let before = session.rebuildCount
        #expect(session.search(parsed: SearchQuery.parse("needle"), items: rows, isCancelled: { true }).isEmpty)
        #expect(session.rebuildCount == before)
    }

    @Test func positiveTermScoresAccumulateBeforeHistoryTieBreak() throws {
        // Put the weaker first-term match first in history. Both last-term
        // scores are equal, so keeping only that last score incorrectly lets
        // history order win. The native per-term scores prove the distinction.
        for (texts, first, last) in [
            (["a__l__p__h__a beta", "alpha beta"], "alpha", "beta"),
            (["备一忘二录 launch", "备忘录 launch"], "bwl", "launch")
        ] {
            let native = try Index(texts, options: Options(scheme: .history), workers: 1)
            let a = Dictionary(uniqueKeysWithValues: try native.find(first).map { ($0.index, $0.score) })
            let b = Dictionary(uniqueKeysWithValues: try native.find(last).map { ($0.index, $0.score) })
            #expect(try #require(a[1]) > #require(a[0]))
            #expect(b[0] == b[1])
            let rows = texts.enumerated().map { record($0.offset, $0.element) }
            let actual = FzfpSearchSession().search(parsed: SearchQuery.parse(first + " " + last), items: rows)
            #expect(actual.map(\.id) == [1, 0])
            // Reversing terms preserves the sum and therefore the ranking.
            #expect(FzfpSearchSession().search(parsed: SearchQuery.parse(last + " " + first), items: rows).map(\.id) == [1, 0])
        }
    }

    @Test func multiplePositiveTermsMatchIndependentNativeScoreSum() throws {
        var rng = Random()
        let words = ["alpha", "beta", "gamma", "备忘录", "收货地址", "女", "嗯"]
        let queries = ["alpha", "beta", "gamma", "bwl", "shdz", "nv", "en"]
        var texts = (0..<280).map { _ in
            (0..<4).map { _ in
                let word = words[rng.next(words.count)]
                return rng.next(3) == 0 ? word.map(String.init).joined(separator: "__") : word
            }.joined(separator: " 👋 ")
        }
        texts += ["alpha beta gamma 备忘录 收货地址 女 嗯", "alpha beta gamma 备忘录 收货地址 女 嗯"]
        let rows = texts.enumerated().map { record($0.offset, $0.element) }
        let native = try Index(texts, options: Options(scheme: .history), workers: 1)
        let session = FzfpSearchSession()
        var comparisons = 0
        for trial in 0..<120 {
            let terms = (0..<(2 + rng.next(2))).map { _ in (text: queries[rng.next(queries.count)], exact: trial.isMultiple(of: 3)) }
            let excluded = trial.isMultiple(of: 4) ? "gamma" : nil
            // Independent oracle: explicit terms, native scores, dictionary
            // intersection, sum and history ordinal; no MatchTerm/parser reuse.
            var sums: [Int: Int] = Dictionary(uniqueKeysWithValues: texts.indices.map { ($0, 0) })
            for term in terms {
                let hits = try native.find(term.text, exact: term.exact)
                let scores = Dictionary(uniqueKeysWithValues: hits.map { ($0.index, min(65_535, $0.score)) })
                sums = sums.reduce(into: [:]) { result, entry in
                    if let score = scores[entry.key] { result[entry.key] = entry.value + score }
                }
            }
            if let excluded {
                for hit in try native.find(excluded, exact: true) { sums.removeValue(forKey: hit.index) }
            }
            let expected = sums.keys.sorted { sums[$0] == sums[$1] ? $0 < $1 : sums[$0]! > sums[$1]! }.map(Int64.init)
            for ordered in [terms, Array(terms.reversed())] {
                let query = ordered.map { ($0.exact ? "'" : "") + $0.text }.joined(separator: " ") + (excluded.map { " !" + $0 } ?? "")
                #expect(session.search(parsed: SearchQuery.parse(query), items: rows).map(\.id) == expected, "trial=\(trial)")
                comparisons += 1
            }
        }
        print("FZFP_MULTI_TERM candidates=\(texts.count) comparisons=\(comparisons) sum_and_history_parity=true")
    }

    private func record(_ id: Int, _ text: String) -> ClipboardItem {
        ClipboardItem(id: Int64(id), timestamp: Date(), type: .text, textContent: text,
                      imageData: nil, filePaths: [], appSource: nil)
    }
}
