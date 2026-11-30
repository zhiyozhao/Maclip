import AppKit
import MaclipCore

/// Restores a record onto a pasteboard exactly: same item boundaries, same
/// representations, original raw bytes.
///
/// The pasteboard's root-level legacy alias layer (NSStringPboardType,
/// NSFilenamesPboardType, TIFF previews, …) is NOT part of the record —
/// AppKit derives it automatically on every `writeObjects`, and trying to
/// re-declare those converter-backed legacy types by hand crashes. The
/// nspasteboard.org source marker is restored so downstream apps still see
/// the original origin.
enum PasteboardWriter {

    /// Result of a write attempt. `omittedTypes` lists representations whose
    /// data could not be restored (over-cap or promised); those types are
    /// omitted from the destination pasteboard. A record with no expressible
    /// data is refused: `write` returns nil and the pasteboard is untouched.
    struct WriteOutcome {
        let hash: String?
        let omittedTypes: [String]
        /// Pasteboard changeCount before the write started and after it
        /// completed. The monitor ignores exactly this (before, after]
        /// interval — a lower bound is required so external changes a poll
        /// has not observed yet are never swallowed (review 复审 建议).
        let changeCountBefore: Int
        let changeCountAfter: Int
    }


    /// Writes `record` to `pb` and returns the full-content hash of the
    /// resulting pasteboard as the monitor will capture it — truncated
    /// (non-rewritable) representations are omitted. The monitor compares
    /// this hash against later captures to recognize its own changeCount
    /// bumps.
    static func write(_ record: PasteboardRecord, to pb: NSPasteboard) -> WriteOutcome? {
        let changeCountBefore = pb.changeCount
        var pbItems: [NSPasteboardItem] = []
        var rootDeclarations: [(uti: String, data: Data?)] = []
        var omitted: [String] = []
        var hasData = false

        for item in record.items {
            let pbi = NSPasteboardItem()
            var written = false
            for rep in item.representations {
                if rep.isRootType {
                    // Root-level declarations are restored at the root below.
                    if let data = rep.readData() {
                        rootDeclarations.append((rep.uti, data))
                        hasData = true
                    } else {
                        omitted.append(rep.uti)
                    }
                    continue
                }
                switch rep.storage {
                case .stored, .storedFile:
                    guard let data = rep.readData() else {
                        omitted.append(rep.uti)
                        continue
                    }
                    pbi.setData(data, forType: .init(rep.uti))
                    written = true
                    hasData = true
                case .deferred:
                    // A timed-out provider is metadata only. Do not declare a
                    // type with an empty provider during paste-back: clients
                    // would observe a false, empty representation.
                    omitted.append(rep.uti)
                case .notStored:
                    omitted.append(rep.uti)  // never stored — cannot be restored
                }
            }
            if written { pbItems.append(pbi) }
        }

        // Nothing expressible as data → refuse without touching the board.
        guard hasData else { return nil }

        pb.clearContents()
        if !pbItems.isEmpty {
            pb.writeObjects(pbItems)
        }
        for (uti, data) in rootDeclarations {
            pb.addTypes([.init(uti)], owner: nil)
            pb.setData(data, forType: .init(uti))
        }
        if let source = record.sourceMarker {
            pb.addTypes([PasteboardCapture.sourceMarkerType], owner: nil)
            pb.setData(Data(source.utf8), forType: PasteboardCapture.sourceMarkerType)
        }
        // Owner marker: identifies this pasteboard state as our own
        // write-back (provenance, excluded from capture and hashing).
        pb.addTypes([PasteboardCapture.selfWriteMarkerType], owner: nil)
        // Hash what the monitor will actually observe on its next poll.
        let hash = PasteboardCapture.capture(from: pb, sourceHint: nil)?.recordHash
        return WriteOutcome(
            hash: hash, omittedTypes: omitted,
            changeCountBefore: changeCountBefore, changeCountAfter: pb.changeCount
        )
    }
}

/// A pasteboard item provider that declares types but never materializes data.
/// Kept for compatibility with older fixtures; timed-out representations are
/// now omitted by PasteboardWriter rather than declared with an empty provider.
final class NoopPasteboardProvider: NSObject, NSPasteboardItemDataProvider, @unchecked Sendable {
    func pasteboard(_ pasteboard: NSPasteboard?, item: NSPasteboardItem,
                    provideDataForType type: NSPasteboard.PasteboardType) {}
    func pasteboardFinishedWithDataProvider(_ pasteboard: NSPasteboard) {}
}
