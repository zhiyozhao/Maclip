import AppKit
import CryptoKit
import Testing
@testable import Maclip

/// Self-write detection, exercised through the real poll() path on real
/// named pasteboards — covering the multi-bump reality of one paste
/// (clearContents + writeObjects + setData each increment changeCount).
@MainActor
@Suite struct MonitorSelfWriteTests {

    private func makeHarness() -> (store: ClipboardStore, monitor: ClipboardMonitor, pb: NSPasteboard, dir: URL) {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("maclip-monitor-\(UUID().uuidString)")
        let store = ClipboardStore(directory: dir)
        let pb = NSPasteboard(name: .init("maclip-monitor-tests-\(UUID().uuidString)"))
        let monitor = ClipboardMonitor(store: store, pasteboard: pb)
        return (store, monitor, pb, dir)
    }

    private func makeRecord(_ text: String) -> PasteboardRecord {
        let data = Data(text.utf8)
        let rep = PasteboardRepresentation(
            ordinal: 0, uti: "public.utf8-plain-text", byteCount: data.count,
            sha256: SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined(),
            storage: .stored(data)
        )
        return PasteboardRecord(
            capturedAt: Date(), changeCount: nil,
            sourceBundleID: "com.example.app", sourceMarker: nil,
            flags: [:], recordHash: RecordHash.compute(items: [[("public.utf8-plain-text", data)]]),
            kind: .text, previewText: text, searchText: text,
            totalBytes: data.count,
            items: [PasteboardItem(ordinal: 0, representations: [rep])]
        )
    }

    @Test func selfWriteRangeSwallowsEveryBumpAcrossWritePhases() throws {
        // One paste can produce several changeCount bumps (each
        // clearContents/write phase at least one). Every bump up to the
        // recorded bound must be swallowed — including intermediate ones
        // a poll may observe between phases.
        let (store, monitor, pb, _) = makeHarness()
        let record = makeRecord("phased write")

        let before = pb.changeCount
        // Phase 1.
        pb.clearContents()
        pb.writeObjects([{
            let item = NSPasteboardItem()
            item.setData(Data("phased write".utf8), forType: .string)
            return item
        }()])
        monitor.recordSelfWrite(changeCountBefore: before, changeCountAfter: pb.changeCount)
        monitor.poll()
        // Phase 2 of the same paste (re-declare + provide, more bumps).
        pb.clearContents()
        pb.writeObjects([{
            let item = NSPasteboardItem()
            item.setData(Data("phased write".utf8), forType: .string)
            return item
        }()])
        monitor.recordSelfWrite(changeCountBefore: before, changeCountAfter: pb.changeCount)
        monitor.poll()
        monitor.poll()

        #expect(pb.changeCount > before)
        #expect(store.items.isEmpty, "every self-induced bump must be swallowed")
    }

    @Test func selfWriteBumpsAreAllSwallowed() throws {
        let (store, monitor, pb, _) = makeHarness()
        let record = makeRecord("paste me back")

        let before = pb.changeCount
        let outcome = try #require(PasteboardWriter.write(record, to: pb))
        #expect(outcome.changeCountAfter > before, "the write must bump changeCount")

        monitor.recordSelfWrite(changeCountBefore: outcome.changeCountBefore, changeCountAfter: outcome.changeCountAfter)
        monitor.poll()
        monitor.poll()
        #expect(store.items.isEmpty, "our own write-back must never enter history")
    }

    @Test func thirdPartyCopyRightAfterSelfWriteIsCaptured() throws {
        // The review's false-positive case: activity above the self-write
        // range is third-party, even when it happens immediately after.
        let (store, monitor, pb, _) = makeHarness()
        let record = makeRecord("mine")
        let outcome = try #require(PasteboardWriter.write(record, to: pb))
        monitor.recordSelfWrite(changeCountBefore: outcome.changeCountBefore, changeCountAfter: outcome.changeCountAfter)
        monitor.poll()

        // Third party copies something new.
        pb.clearContents()
        pb.writeObjects([{
            let item = NSPasteboardItem()
            item.setData(Data("someone else's copy".utf8), forType: .string)
            return item
        }()])
        monitor.poll()
        #expect(store.items.count == 1)
        #expect(store.items.first?.textContent == "someone else's copy")
    }

    @Test func selfWriteMarkerSuppressesEvenWithoutARange() throws {
        // Across a restart no changeCount range is in memory — the owner
        // marker still identifies our own write-back.
        let (store, monitor, pb, _) = makeHarness()
        pb.clearContents()
        pb.writeObjects([{
            let item = NSPasteboardItem()
            item.setData(Data("echoed write-back".utf8), forType: .string)
            return item
        }()])
        pb.addTypes([PasteboardCapture.selfWriteMarkerType], owner: nil)

        monitor.poll()
        #expect(store.items.isEmpty)
    }

    @Test func rebroadcastedContentIsJudgedByDedupNotSelfWrite() throws {
        // Same content arriving again (third-party re-broadcast) must be
        // judged by the store's dedup window — never misclassified as a
        // self-write and suppressed forever.
        let (store, monitor, pb, _) = makeHarness()
        let record = makeRecord("repeated content")
        #expect(store.insertRecord(record))

        // Our own write-back of it — swallowed.
        let outcome = try #require(PasteboardWriter.write(record, to: pb))
        monitor.recordSelfWrite(changeCountBefore: outcome.changeCountBefore, changeCountAfter: outcome.changeCountAfter)
        monitor.poll()
        #expect(store.items.count == 1)

        // Push the record out of the store's recent-5 dedup ring.
        for i in 0..<5 {
            store.insertRecord(makeRecord("filler \(i)"))
        }
        let countBefore = store.items.count

        // Third-party re-broadcast of the SAME content, immediately after —
        // outside the self-write range (new bumps).
        pb.clearContents()
        pb.writeObjects([{
            let item = NSPasteboardItem()
            item.setData(Data("repeated content".utf8), forType: .string)
            return item
        }()])
        monitor.poll()
        // Captured and inserted: outside the dedup ring it is new history.
        #expect(store.items.count == countBefore + 1)
    }
}

// MARK: - Review 复审 建议: the self-write range needs a lower bound

@MainActor
@Suite struct SelfWriteRangeBoundTests {

    @Test func pendingExternalChangeBelowTheSelfWriteRangeIsCaptured() throws {
        // A poll can lag behind: an external copy may be sitting at a
        // changeCount BELOW our write-back range. Swallowing "everything at
        // or below the upper bound" would lose it — only the exact
        // (before, after] interval of our write is ours.
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("maclip-bound-\(UUID().uuidString)")
        let store = ClipboardStore(directory: dir)
        let pb = NSPasteboard(name: .init("maclip-bound-tests-\(UUID().uuidString)"))
        let monitor = ClipboardMonitor(store: store, pasteboard: pb)

        // External copy first (unpolled).
        pb.clearContents()
        pb.writeObjects([{
            let item = NSPasteboardItem()
            item.setData(Data("external copy".utf8), forType: .string)
            return item
        }()])

        // A self-write whose range is AHEAD of that pending change
        // (e.g. counts raced on the server side).
        monitor.recordSelfWrite(changeCountBefore: 100, changeCountAfter: 102)

        monitor.poll()
        #expect(store.items.count == 1, "changes below the self-write range must be captured")
        #expect(store.items.first?.textContent == "external copy")
    }

    @Test func changesAboveTheRangeAreCaptured() throws {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("maclip-bound2-\(UUID().uuidString)")
        let store = ClipboardStore(directory: dir)
        let pb = NSPasteboard(name: .init("maclip-bound2-tests-\(UUID().uuidString)"))
        let monitor = ClipboardMonitor(store: store, pasteboard: pb)

        pb.clearContents()
        pb.writeObjects([{
            let item = NSPasteboardItem()
            item.setData(Data("later copy".utf8), forType: .string)
            return item
        }()])
        // A spent self-write range strictly below the current count.
        monitor.recordSelfWrite(changeCountBefore: -1, changeCountAfter: 0)

        monitor.poll()
        #expect(store.items.count == 1, "changes above the self-write range must be captured")
    }
}
