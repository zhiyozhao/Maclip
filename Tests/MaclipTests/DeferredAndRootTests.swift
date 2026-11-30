import AppKit
import Testing
@testable import Maclip

/// Never serves data — a promised/deferred representation that has not
/// been materialized at capture time.
private final class NoopProvider: NSObject, NSPasteboardItemDataProvider {
    func pasteboard(_ pasteboard: NSPasteboard?, item: NSPasteboardItem,
                    provideDataForType type: NSPasteboard.PasteboardType) {}
    func pasteboardFinishedWithDataProvider(_ pasteboard: NSPasteboard) {}
}

@MainActor
@Suite struct DeferredAndRootTests {

    private func makePasteboard() -> NSPasteboard {
        NSPasteboard(name: .init("maclip-deferred-tests-\(UUID().uuidString)"))
    }

    @Test func promisedRepresentationsAreKeptAsDeferredMetadata() throws {
        // Review M1: a representation that is declared but not materialized
        // must be recorded (UTI + order + not-rewritable), not dropped.
        let pb = makePasteboard()
        pb.clearContents()
        let item = NSPasteboardItem()
        item.setData(Data("hello".utf8), forType: .string)
        item.setDataProvider(NoopProvider(), forTypes: [.init("com.example.promised")])
        pb.writeObjects([item])

        let record = try #require(PasteboardCapture.capture(from: pb, sourceHint: nil))
        let rep = try #require(record.items[0].representations.first {
            $0.uti == "com.example.promised"
        })
        #expect(!rep.isRewritable)          // promised → cannot be written back
        #expect(rep.readData() == nil)
        #expect(record.flags["deferred"]?.contains("com.example.promised") == true)
    }

    @Test func promisedOnlyContentIsStillARecord() throws {
        // Review M1: an item that only has unmaterialized content must not
        // vanish — it is kept and marked as not fully rewritable.
        let pb = makePasteboard()
        pb.clearContents()
        let item = NSPasteboardItem()
        item.setDataProvider(NoopProvider(), forTypes: [.init("com.example.onlypromised")])
        pb.writeObjects([item])

        let record = try #require(PasteboardCapture.capture(from: pb, sourceHint: nil))
        #expect(record.items.count >= 1)
        #expect(record.flags["deferred"] != nil)
    }

    @Test func deferredMetadataIsOmittedFromWriteBack() throws {
        // A timed-out type remains in the captured metadata, but paste-back
        // must not declare an empty representation to downstream clients.
        let pb = makePasteboard()
        pb.clearContents()
        let item = NSPasteboardItem()
        item.setData(Data("hello".utf8), forType: .string)
        item.setDataProvider(NoopProvider(), forTypes: [.init("com.example.promised")])
        pb.writeObjects([item])

        let record = try #require(PasteboardCapture.capture(from: pb, sourceHint: nil))
        let dst = makePasteboard()
        let outcome = try #require(PasteboardWriter.write(record, to: dst))
        let recapture = try #require(PasteboardCapture.capture(from: dst, sourceHint: nil))
        #expect(outcome.omittedTypes.contains("com.example.promised"))
        #expect(!(dst.types ?? []).contains(.init("com.example.promised")))
        #expect(!recapture.items.flatMap(\.representations).contains { $0.uti == "com.example.promised" })
    }

    @Test func rootOnlyUniqueTypeIsCapturedAndRestored() throws {
        // Review M1: root-level data that is not AppKit's derived alias layer
        // must be preserved — captured with isRootType and written back.
        let pb = makePasteboard()
        pb.clearContents()
        pb.writeObjects([{
            let item = NSPasteboardItem()
            item.setData(Data("hello".utf8), forType: .string)
            return item
        }()])
        let rootType = NSPasteboard.PasteboardType("com.example.RootUnique")
        let rootData = Data("root-only payload".utf8)
        pb.addTypes([rootType], owner: nil)
        pb.setData(rootData, forType: rootType)

        let record = try #require(PasteboardCapture.capture(from: pb, sourceHint: nil))
        let rep = try #require(record.items.flatMap(\.representations).first {
            $0.uti == "com.example.RootUnique"
        })
        #expect(rep.readData() == rootData)   // root-level unique data is kept

        let dst = makePasteboard()
        _ = try #require(PasteboardWriter.write(record, to: dst))
        #expect(dst.data(forType: rootType) == rootData)
        let recapture = try #require(PasteboardCapture.capture(from: dst, sourceHint: nil))
        #expect(recapture.recordHash == record.recordHash)
    }

    @Test func rootDeclaredTypeWithoutDataIsKeptAsDeferred() throws {
        // A declaration whose data never materialized: the type must survive
        // capture (marked not rewritable) and be re-declared on write-back —
        // never silently dropped.
        let pb = makePasteboard()
        pb.clearContents()
        pb.writeObjects([{
            let item = NSPasteboardItem()
            item.setData(Data("hello".utf8), forType: .string)
            return item
        }()])
        let rootType = NSPasteboard.PasteboardType("com.example.RootDeferred")
        pb.addTypes([rootType], owner: nil)  // declared, no data

        let record = try #require(PasteboardCapture.capture(from: pb, sourceHint: nil))
        let rep = try #require(record.items.flatMap(\.representations).first {
            $0.uti == "com.example.RootDeferred"
        })
        #expect(!rep.isRewritable)
        #expect(rep.readData() == nil)
        #expect(record.flags["deferred"]?.contains("com.example.RootDeferred") == true)

        // Write-back omits the type rather than declaring an empty provider.
        let dst = makePasteboard()
        let outcome = try #require(PasteboardWriter.write(record, to: dst))
        #expect(outcome.omittedTypes.contains(rootType.rawValue))
        #expect(!(dst.types ?? []).contains(rootType))
    }

    @Test func appKitDerivedAliasLayerStaysExcluded() throws {
        // Regression guard: the auto-derived legacy alias layer is regenerated
        // by AppKit on every write and must not enter the model.
        let pb = makePasteboard()
        pb.clearContents()
        pb.writeObjects([{
            let item = NSPasteboardItem()
            item.setData(Data("hello".utf8), forType: .string)
            return item
        }()])
        let record = try #require(PasteboardCapture.capture(from: pb, sourceHint: nil))
        let utis = record.items.flatMap(\.representations).map(\.uti)
        #expect(!utis.contains("NSStringPboardType"))
    }

    @Test func emptySourceMarkerIsRecordedNotSilentlyIgnored() throws {
        let pb = makePasteboard()
        pb.clearContents()
        let item = NSPasteboardItem()
        item.setData(Data("hello".utf8), forType: .string)
        item.setData(Data(), forType: PasteboardCapture.sourceMarkerType)
        pb.writeObjects([item])

        let record = try #require(PasteboardCapture.capture(from: pb, sourceHint: "com.fallback"))
        #expect(record.sourceMarker == nil)
        #expect(record.sourceBundleID == "com.fallback")
        #expect(record.flags["sourceMarkerEmpty"] == "1")
    }
}
