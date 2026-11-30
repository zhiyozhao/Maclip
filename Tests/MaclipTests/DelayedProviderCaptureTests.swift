import AppKit
import Testing
@testable import Maclip

private final class SendablePasteboardItem: @unchecked Sendable {
    let item: NSPasteboardItem
    init(_ item: NSPasteboardItem) { self.item = item }
}

private final class SendablePasteboard: @unchecked Sendable {
    let pasteboard: NSPasteboard
    init(_ pasteboard: NSPasteboard) { self.pasteboard = pasteboard }
}

private final class DelayedProvider: NSObject, NSPasteboardItemDataProvider, @unchecked Sendable {
    let data: Data?
    let delay: TimeInterval?
    private let lock = NSLock()
    private var callCount = 0

    var calls: Int {
        lock.lock()
        defer { lock.unlock() }
        return callCount
    }

    init(data: Data?, delay: TimeInterval?) {
        self.data = data
        self.delay = delay
    }

    func pasteboard(_ pasteboard: NSPasteboard?, item: NSPasteboardItem,
                    provideDataForType type: NSPasteboard.PasteboardType) {
        lock.lock()
        callCount += 1
        let firstCall = callCount == 1
        lock.unlock()
        // A real delayed provider may complete independently of the UI main
        // run loop. Keeping this fixture off the main queue prevents unrelated
        // UI tests from turning a 150ms provider into an artificial timeout.
        guard firstCall, let data, let delay else { return }
        let target = SendablePasteboardItem(item)
        DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + delay) {
            target.item.setData(data, forType: type)
        }
    }

    func pasteboardFinishedWithDataProvider(_ pasteboard: NSPasteboard) {}
}

@MainActor
@Suite struct DelayedProviderCaptureTests {
    private func pasteboard() -> NSPasteboard {
        NSPasteboard(name: .init("maclip-delayed-\(UUID().uuidString)"))
    }

    @Test func delayedProviderArrivingWithinWindowIsCaptured() async throws {
        let pb = pasteboard()
        let type = NSPasteboard.PasteboardType("com.example.delayed")
        let provider = DelayedProvider(data: Data("ready".utf8), delay: 0.15)
        let item = NSPasteboardItem()
        item.setDataProvider(provider, forTypes: [type])
        pb.writeObjects([item])

        let record = try #require(await PasteboardCapture.captureWithRetry(
            from: pb, sourceHint: nil, expectedChangeCount: pb.changeCount
        ))
        let rep = try #require(record.items.flatMap(\.representations).first { $0.uti == type.rawValue })
        #expect(rep.readData() == Data("ready".utf8))
        #expect(record.flags["deferred"] == nil)
        #expect(provider.calls >= 1)
    }

    @Test func neverMaterializedProviderRemainsDeferredMetadata() async throws {
        let pb = pasteboard()
        let type = NSPasteboard.PasteboardType("com.example.never")
        let item = NSPasteboardItem()
        item.setDataProvider(DelayedProvider(data: nil, delay: nil), forTypes: [type])
        pb.writeObjects([item])

        let record = try #require(await PasteboardCapture.captureWithRetry(
            from: pb, sourceHint: nil, expectedChangeCount: pb.changeCount
        ))
        #expect(record.flags["deferred"]?.contains(type.rawValue) == true)
        #expect(record.items.flatMap(\.representations).contains { $0.uti == type.rawValue && !$0.isRewritable })
    }

    @Test func changeCountDuringRetryKeepsInitialRecordWithoutMixing() async throws {
        let pb = pasteboard()
        let type = NSPasteboard.PasteboardType("com.example.changing")
        let item = NSPasteboardItem()
        item.setDataProvider(DelayedProvider(data: Data("late".utf8), delay: 2.0), forTypes: [type])
        pb.writeObjects([item])
        let observed = pb.changeCount
        let changedPasteboard = SendablePasteboard(pb)
        DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + 0.15) {
            changedPasteboard.pasteboard.clearContents()
            changedPasteboard.pasteboard.setData(Data("new-copy".utf8), forType: .string)
        }

        let record = await PasteboardCapture.captureWithRetry(
            from: pb, sourceHint: nil, expectedChangeCount: observed
        )
        #expect(record != nil)
        #expect(record?.items.flatMap(\.representations).contains { $0.uti == type.rawValue && $0.storage == .deferred } == true)
    }

    @Test func delayedRepresentationInOneOfSeveralItemsDoesNotDropOtherItems() async throws {
        let pb = pasteboard()
        let delayedType = NSPasteboard.PasteboardType("com.example.partial")
        let delayed = NSPasteboardItem()
        delayed.setDataProvider(DelayedProvider(data: Data("late".utf8), delay: 0.1), forTypes: [delayedType])
        let immediate = NSPasteboardItem()
        immediate.setData(Data("always".utf8), forType: .string)
        pb.writeObjects([delayed, immediate])

        let record = try #require(await PasteboardCapture.captureWithRetry(
            from: pb, sourceHint: nil, expectedChangeCount: pb.changeCount
        ))
        #expect(record.items.count >= 2)
        #expect(record.items.flatMap(\.representations).contains { $0.uti == delayedType.rawValue && $0.isRewritable })
        #expect(record.items.flatMap(\.representations).contains { $0.uti == NSPasteboard.PasteboardType.string.rawValue && $0.isRewritable })
    }

    @Test func largeImageIsRetainedWhenProviderIsReady() async throws {
        let pb = pasteboard()
        let image = Data(repeating: 0xA5, count: 2 * 1024 * 1024)
        let item = NSPasteboardItem()
        item.setData(image, forType: .png)
        pb.writeObjects([item])

        let record = try #require(await PasteboardCapture.captureWithRetry(
            from: pb, sourceHint: nil, expectedChangeCount: pb.changeCount,
            maxRepresentationBytes: 3 * 1024 * 1024
        ))
        let rep = try #require(record.items.flatMap(\.representations).first { $0.uti == NSPasteboard.PasteboardType.png.rawValue })
        #expect(rep.byteCount == image.count)
        #expect(rep.readData() == image)
    }
}
