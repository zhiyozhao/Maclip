import Foundation
import CryptoKit
import MaclipCore
import Testing
import SQLite3

/// Private diagnostics accept only an explicit /tmp SQLite backup, opened
/// read-only. Queries stay in memory; logs contain ids/scores/geometry only.
/// Without the opt-in backup, the same audit runs on synthetic in-memory SQL.
@Suite struct MatcherLibraryAuditTests {
    private struct Row {
        let id: Int64
        let search: String
        var item: ClipboardItem {
            // Audit the already persisted search projection; never interpret
            // paths, read blobs, or emit preview/candidate text.
            ClipboardItem(id: id, timestamp: Date(), type: .text,
                textContent: search, imageData: nil, filePaths: [], appSource: nil)
        }
    }

    private func rows() throws -> [Row] {
        let path = ProcessInfo.processInfo.environment["MACLIP_MATCH_AUDIT_COPY"]
        if let path {
            guard path.hasPrefix("/tmp/") || path.hasPrefix("/private/tmp/") else {
                throw AuditError.invalidBackup
            }
        }
        var db: OpaquePointer?
        let flags = path == nil ? SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE : SQLITE_OPEN_READONLY
        guard sqlite3_open_v2(path ?? ":memory:", &db, flags, nil) == SQLITE_OK else {
            throw AuditError.cannotOpen
        }
        defer { sqlite3_close(db) }
        if path == nil {
            let sql = """
                CREATE TABLE pasteboard_record (id INTEGER, search_text TEXT, preview_text TEXT, preview_kind TEXT);
                INSERT INTO pasteboard_record VALUES (1, '宣导员', '宣导员', 'text'),
                    (2, 'x__u__a__n__d__a__o', 'x__u__a__n__d__a__o', 'text'),
                    (3, '今天的宣导员会议', '今天的宣导员会议', 'text'),
                    (4, '备忘录', '备忘录', 'text');
                """
            guard sqlite3_exec(db, sql, nil, nil, nil) == SQLITE_OK else { throw AuditError.queryFailed }
        }
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, "SELECT id, search_text FROM pasteboard_record ORDER BY id;", -1, &stmt, nil) == SQLITE_OK else {
            throw AuditError.queryFailed
        }
        defer { sqlite3_finalize(stmt) }
        func text(_ column: Int32) -> String {
            sqlite3_column_text(stmt, column).map { String(cString: $0) } ?? ""
        }
        var result: [Row] = []
        var status = sqlite3_step(stmt)
        while status == SQLITE_ROW {
            result.append(Row(id: sqlite3_column_int64(stmt, 0), search: text(1)))
            status = sqlite3_step(stmt)
        }
        guard status == SQLITE_DONE else { throw AuditError.queryFailed }
        return result
    }
    private enum AuditError: Error { case invalidBackup, cannotOpen, queryFailed }

    @Test func copiedLibraryRecallMetadataOnly() async throws {
        var found = 0
        for row in try rows() where row.search.contains("宣导员") {
            let source = row.search
            let location = try #require(source.range(of: "宣导员"))
            let offset = source[..<location.lowerBound].utf8.count
            let item = ClipboardItem(id: row.id, timestamp: Date(), type: .text,
                textContent: source, imageData: nil, filePaths: [], appSource: nil)
            await item.matchIndex.waitUntilPrepared()
            let indexed = try item.matchIndex.match("xuandao")
            let direct = try RecordMatchIndex(text: source).match("xuandao")
            let pipeline = SearchEngine.performSearch(parsed: SearchQuery.parse("xuandao"), allItems: [row.item])
            print("PRIVATE_RECALL id=\(row.id) contains=true indexed_hit=\(indexed != nil) direct_hit=\(direct != nil) loaded_pipeline_hit=\(!pipeline.isEmpty) occurrence_byte_offset=\(offset)")
            #expect(indexed == direct)
            #expect(indexed != nil, "id=\(row.id)")
            found += 1
        }
        print("PRIVATE_RECALL records=\(found)")
    }

    @Test func copiedLibraryRankingMetadataOnly() async throws {
        let records = try rows().map(\.item)
        for item in records { await item.matchIndex.waitUntilPrepared() }
        var seed: UInt64 = 0x1120_A0D17
        func random(_ upper: Int) -> Int {
            seed = seed &* 6364136223846793005 &+ 1442695040888963407
            return Int((seed >> 33) % UInt64(upper))
        }
        var queries = ["xuandao", "xdao"]
        var recallSources: [String: Set<Int64>] = [:]
        let textRecords = records.filter { $0.type == .text && !$0.searchableText.isEmpty }
        if !textRecords.isEmpty {
            for _ in 0..<100 {
                let record = textRecords[random(textRecords.count)]
                let source = Array(record.searchableText)
                guard !source.isEmpty else { continue }
                let start = random(source.count)
                var query = ""
                for character in source[start..<min(start+2+random(3), source.count)] {
                    if character.isLetter || character.isNumber { query += String(character).lowercased() }
                }
                if !query.isEmpty {
                    queries.append(query)
                    recallSources[query, default: []].insert(record.id)
                }
            }
        }
        for (ordinal, query) in queries.enumerated() {
            let fingerprint = SHA256.hash(data: Data(query.utf8)).prefix(6).map { String(format: "%02x", $0) }.joined()
            let scored = try records.enumerated().compactMap { order, item -> (order: Int, id: Int64, hit: FzfpAlignment)? in
                guard let hit = try item.matchIndex.match(query) else { return nil }
                return (order, item.id, hit)
            }.sorted { $0.hit.score == $1.hit.score ? $0.order < $1.order : $0.hit.score > $1.hit.score }
            let engineIDs = SearchEngine.performSearch(parsed: SearchQuery.parse(query), allItems: records).map(\.id)
            #expect(engineIDs == scored.map(\.id), "query_index=\(ordinal)")
            #expect((recallSources[query] ?? []).isSubset(of: Set(engineIDs)), "recall query_index=\(ordinal)")
            let memberIDs = scored.map(\.id).sorted().map(String.init).joined(separator: ",")
            let membership = SHA256.hash(data: Data(memberIDs.utf8)).map { String(format: "%02x", $0) }.joined()
            let nonHan = scored.filter { entry in
                records[entry.order].searchableText.range(of: "\\p{Han}", options: .regularExpression) == nil
            }.map { entry in
                "\(entry.id):\(entry.hit.score):\(entry.hit.ranges)"
            }.joined(separator: ";")
            let nonHanDigest = SHA256.hash(data: Data(nonHan.utf8)).map { String(format: "%02x", $0) }.joined()
            print("PRIVATE_RANK q=\(ordinal) fingerprint=\(fingerprint) query_chars=\(query.count) hits=\(scored.count) membership=\(membership) nonhan=\(nonHanDigest)")
            for (rank, entry) in scored.prefix(ordinal < 18 ? 5 : 0).enumerated() {
                let first = entry.hit.ranges.first?.location ?? -1
                let end = entry.hit.ranges.last.map(NSMaxRange) ?? first
                let covered = entry.hit.ranges.reduce(0) { $0 + $1.length }
                print("PRIVATE_TOP q=\(ordinal) rank=\(rank+1) id=\(entry.id) score=\(entry.hit.score) first_utf16=\(first) span=\(end-first) matched_utf16=\(covered) gap_utf16=\(end-first-covered)")
            }
        }
        print("PRIVATE_RANK_AUDIT queries=\(queries.count) records=\(records.count) pipeline_parity=true sampled_source_recall=true")
    }
}
