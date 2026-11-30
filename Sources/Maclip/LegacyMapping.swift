import Foundation
import MaclipCore
import CryptoKit

/// Maps legacy `clipboard_history` rows (and legacy in-memory `ClipboardItem`s)
/// onto the record model.
///
/// Old rows carry only one flattened representation per entry — RTF/HTML and
/// private UTIs that were never captured cannot be reconstructed (documented
/// limitation). Provenance is recorded in `flags` for auditability.
enum LegacyMapping {

    static func record(
        timestamp: Date,
        type: ClipboardItemType,
        textContent: String?,
        imageData: Data?,
        filePaths: [String],
        appSource: String?,
        legacyHash: String?
    ) -> PasteboardRecord {
        var flags: [String: String] = [:]
        if let legacyHash { flags["legacyHash"] = legacyHash }

        var items: [PasteboardItem] = []
        switch type {
        case .text:
            if let text = textContent {
                items = [PasteboardItem(ordinal: 0, representations: [rep("public.utf8-plain-text", Data(text.utf8))])]
            }
        case .image:
            if let data = imageData {
                flags["legacyReencoded"] = "1"
                items = [PasteboardItem(ordinal: 0, representations: [rep("public.png", data)])]
            }
        case .file:
            flags["legacyPath"] = "1"
            items = filePaths.enumerated().map { idx, path in
                PasteboardItem(ordinal: idx, representations: [
                    rep("public.file-url", Data(URL(fileURLWithPath: path).absoluteString.utf8)),
                ])
            }
        }

        let kind = PasteboardRecord.Kind(type)
        let searchText = PasteboardProjection.searchText(kind: kind, items: items)
        let previewText: String? = (type == .text) ? (textContent ?? "") : nil
        let totalBytes = items.reduce(0) { sum, item in
            sum + item.representations.reduce(0) { $0 + $1.byteCount }
        }

        return PasteboardRecord(
            capturedAt: timestamp,
            changeCount: nil,
            sourceBundleID: appSource,
            sourceMarker: nil,
            flags: flags,
            recordHash: RecordHash.compute(items: items) ?? "",
            kind: kind,
            previewText: previewText,
            searchText: searchText,
            totalBytes: totalBytes,
            items: items
        )
    }

    private static func rep(_ uti: String, _ data: Data) -> PasteboardRepresentation {
        PasteboardRepresentation(
            ordinal: 0, uti: uti, byteCount: data.count,
            sha256: SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined(),
            storage: .stored(data)
        )
    }
}
