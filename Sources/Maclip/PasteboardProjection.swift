import Foundation
import AppKit
import MaclipCore
import UniformTypeIdentifiers

/// Derives the search/display projection from a record's raw items, keeping
/// the exact semantics the search pipeline and UI already rely on
/// (`ClipboardItem.searchableText` / `displayText` / kind mapping).
enum PasteboardProjection {
    /// Content-kind priority mirrors the legacy capture order:
    /// file URL > text > image.
    static func kind(of items: [PasteboardItem]) -> PasteboardRecord.Kind {
        if !filePaths(of: items).isEmpty { return .file }
        if !plainText(of: items).trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { return .text }
        if imageByteCount(of: items) != nil { return .image }
        return .text
    }

    /// Ordered file paths from all `public.file-url` representations.
    static func filePaths(of items: [PasteboardItem]) -> [String] {
        var paths: [String] = []
        for item in items {
            for rep in item.representations where !rep.isRootType && rep.uti == "public.file-url" {
                guard let data = rep.readData(),
                      let s = String(data: data, encoding: .utf8),
                      let url = URL(string: s), url.isFileURL else { continue }
                paths.append(url.path)
            }
        }
        return paths
    }

    /// Plain text across items, joined with newlines. Prefers plain-text
    /// representations; falls back to extracting from RTF/RTFD/HTML so
    /// rich-text-only copies stay searchable. Extraction is for search and
    /// display only — raw bytes remain the source of truth for write-back.
    static func plainText(of items: [PasteboardItem]) -> String {
        var parts: [String] = []
        for item in items {
            if let text = itemPlainText(item) { parts.append(text) }
        }
        return parts.joined(separator: "\n")
    }

    private static let plainUTIs = [
        "public.utf8-plain-text", "public.plain-text",
        "public.unicode-plain-text", "public.text",
    ]

    static func isPlainUTI(_ uti: String) -> Bool {
        plainUTIs.contains(uti)
    }

    private static let richUTIs: Set<String> = ["public.rtf", "public.rtfd", "public.html"]

    private static func itemPlainText(_ item: PasteboardItem) -> String? {
        for rep in item.representations where !rep.isRootType && plainUTIs.contains(rep.uti) {
            if let data = rep.readData(), let s = String(data: data, encoding: .utf8) {
                return s
            }
        }
        // HTML/RTF are NEVER parsed (用户决定 2026-11-17): records without a
        // plain-text representation have no searchable body — they are still
        // findable by type and source app.
        return nil
    }

    /// Largest image representation's byte count, if any. PDF is not treated
    /// as an image (matches the legacy kind mapping).
    static func imageByteCount(of items: [PasteboardItem]) -> Int? {
        var best: Int?
        for item in items {
            for rep in item.representations where !rep.isRootType && isImageUTI(rep.uti) {
                best = max(best ?? 0, rep.byteCount)
            }
        }
        return best
    }

    /// First readable image representation data (largest first).
    static func imageData(of items: [PasteboardItem]) -> Data? {
        var candidates: [PasteboardRepresentation] = []
        for item in items {
            candidates += item.representations.filter { !$0.isRootType && isImageUTI($0.uti) && $0.isRewritable }
        }
        for rep in candidates.sorted(by: { $0.byteCount > $1.byteCount }) {
            if let data = rep.readData() { return data }
        }
        return nil
    }

    static func isImageUTI(_ uti: String) -> Bool {
        guard let type = UTType(uti) else { return false }
        return type.conforms(to: .image) && !type.conforms(to: .pdf)
    }

    /// Shared item descriptor, built from capture or metadata-only loading.
    struct TypeItem {
        var utis: [String]
        var filePaths: [String]
        var plainText: String?
    }

    static func contentFlags(of items: [PasteboardItem]) -> ClipboardItem.ContentFlags {
        contentFlags(of: items.map { item in
            TypeItem(utis: item.representations.map(\.uti), filePaths: filePaths(of: [item]),
                     plainText: itemPlainText(item))
        })
    }

    /// Type v2: first matching rule per item; union across items (docs/search.md).
    /// No file IO is needed for classification, including missing files.
    static func contentFlags(of items: [TypeItem]) -> ClipboardItem.ContentFlags {
        var flags: ClipboardItem.ContentFlags = []
        for item in items {
            if item.utis.contains("public.file-url") {
                flags.insert(.file)
                if item.filePaths.contains(where: {
                    UTType(filenameExtension: URL(fileURLWithPath: $0).pathExtension)?.conforms(to: .image) == true
                }) { flags.insert(.image) }
            } else if item.utis.contains(where: { isPlainUTI($0) || isRichUTI($0) }) {
                flags.insert(.plain)
                if let text = item.plainText, isWebAddress(text) { flags.insert(.url) }
            } else if item.utis.contains(where: isImageUTI) {
                flags.insert(.image)
            } else if item.utis.contains(where: isURLUTI) {
                flags.formUnion([.plain, .url])
            } else if item.utis.contains(where: isPDFUTI) {
                flags.insert(.file)
            }
        }
        return flags
    }

    static func isWebAddress(_ text: String) -> Bool {
        // Most records are prose. Reject them before a Character-wise scan
        // or Foundation UTF-16 conversion of an entire CJK document merely
        // to classify its URL type. Inspect only the leading meaningful bytes.
        let start = text.drop(while: \.isWhitespace)
        let prefix = start.prefix(8).lowercased()
        guard prefix.hasPrefix("http://") || prefix.hasPrefix("https://") else { return false }
        let value = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard
              !value.contains(where: \.isWhitespace),
              let url = URL(string: value), let scheme = url.scheme?.lowercased(),
              scheme == "http" || scheme == "https",
              let host = url.host, !host.isEmpty else { return false }
        return true
    }

    static func isRichUTI(_ uti: String) -> Bool {
        uti == "public.rtf" || uti == "public.rtfd" || uti == "public.html"
    }

    static func isURLUTI(_ uti: String) -> Bool {
        uti == "public.url"
    }

    static func isColorUTI(_ uti: String) -> Bool {
        uti == "com.apple.cocoa.pasteboard.color"
    }

    static func isPDFUTI(_ uti: String) -> Bool {
        uti == "com.adobe.pdf" || UTType(uti)?.conforms(to: .pdf) == true
    }

    /// Search projection text — identical semantics to the legacy
    /// `ClipboardItem.searchableText`.
    static func searchText(kind: PasteboardRecord.Kind, items: [PasteboardItem]) -> String {
        switch kind {
        case .text:
            return plainText(of: items)
        case .image:
            return ""
        case .file:
            return filePaths(of: items)
                .map { URL(fileURLWithPath: $0).lastPathComponent }
                .joined(separator: " ")
        }
    }
}

// MARK: - Record → search/display projection

extension ClipboardItem {
    /// Rebuilds the legacy search/display projection from a record. The
    /// search pipeline and the existing UI keep consuming `ClipboardItem`
    /// unchanged; raw representations remain the source of truth for
    /// write-back.
    init(record: PasteboardRecord, id: Int64) {
        self.init(
            id: id,
            timestamp: record.capturedAt,
            type: ClipboardItemType(record.kind),
            textContent: record.previewText,
            imageData: nil,
            filePaths: PasteboardProjection.filePaths(of: record.items),
            appSource: record.sourceBundleID,
            imageBlobSize: PasteboardProjection.imageByteCount(of: record.items),
            contentFlags: PasteboardProjection.contentFlags(of: record.items)
        )
    }
}

extension ClipboardItemType {
    init(_ kind: PasteboardRecord.Kind) {
        switch kind {
        case .text: self = .text
        case .image: self = .image
        case .file: self = .file
        }
    }
}

extension PasteboardRecord.Kind {
    init(_ type: ClipboardItemType) {
        switch type {
        case .text: self = .text
        case .image: self = .image
        case .file: self = .file
        }
    }
}
