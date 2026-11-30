import Cocoa
import MaclipCore

@MainActor
final class ClipboardMonitor {
    private let store: ClipboardStore
    private let pasteboard: NSPasteboard
    private var timer: Timer?
    private var lastChangeCount: Int

    /// The (before, after] changeCount intervals produced by our own
    /// write-backs. `clearContents`, `writeObjects` and every `setData` each
    /// increment changeCount, so one paste produces several bumps — every
    /// bump inside the interval is self-induced. The LOWER bound matters: a
    /// lagging poll may still need to capture external changes below the
    /// interval (review 复审 建议). Anything above the interval is
    /// third-party activity and is captured normally.
    private var selfWriteRanges: [(before: Int, after: Int)] = []

    init(store: ClipboardStore, pasteboard: NSPasteboard = .general) {
        self.store = store
        self.pasteboard = pasteboard
        self.lastChangeCount = pasteboard.changeCount
    }

    /// Called by AppDelegate right after writing a record back, with the
    /// pasteboard counters before and after the write.
    func recordSelfWrite(changeCountBefore: Int, changeCountAfter: Int) {
        selfWriteRanges.append((changeCountBefore, changeCountAfter))
    }

    func start() {
        // Idempotent — calling start() twice should not spawn a second timer.
        guard timer == nil else { return }
        timer = Timer.scheduledTimer(withTimeInterval: 0.5, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.poll()
            }
        }
    }

    func stop() {
        timer?.invalidate()
        timer = nil
    }

    // MARK: - Polling

    /// One poll tick against the injected pasteboard. Exposed for tests.
    func poll() {
        let pb = pasteboard
        guard pb.changeCount != lastChangeCount else { return }
        let observed = pb.changeCount
        lastChangeCount = observed

        // Self-induced bumps (multiple per paste) — swallow exactly our
        // own (before, after] interval, never foreign counts below it.
        let isSelfWrite = selfWriteRanges.contains {
            observed > $0.before && observed <= $0.after
        }
        selfWriteRanges.removeAll { $0.after <= observed }
        if isSelfWrite {
            return
        }

        // Owner marker written by our write-back: content we placed there
        // ourselves — robust even across restarts, when no range is in
        // memory. The marker is excluded from capture and hashing.
        if pb.types?.contains(PasteboardCapture.selfWriteMarkerType) == true {
            return
        }

        // Capture once immediately to preserve the low-latency path. The
        // initial record is committed before any delayed-provider retry, so a
        // later paste can never erase content that was already available.
        let sourceHint = NSWorkspace.shared.frontmostApplication?.bundleIdentifier
        guard let first = PasteboardCapture.capture(from: pb, sourceHint: sourceHint) else { return }
        guard first.flags["deferred"]?.isEmpty == false else {
            store.insertRecord(first)
            return
        }
        guard let recordID = store.insertRecordReturningID(first) else { return }
        let box = PasteboardRetryBox(pasteboard)
        let retry = Task.detached(priority: .utility) { [box, first] in
            let updated = await PasteboardCapture.retryDeferred(
                from: box, initialRecord: first,
                expectedChangeCount: observed
            )
            return updated
        }
        Task { [weak self] in
            let updated = await retry.value
            guard let self, updated != first else { return }
            _ = self.store.updateRecord(id: recordID, with: updated)
        }
    }
}
