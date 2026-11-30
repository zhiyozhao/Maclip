import Foundation
import CryptoKit

package enum ClipboardItemType: String, Codable {
    case text
    case image
    case file
}

package struct ClipboardItem: Identifiable, Equatable {
    /// Type-filter v2 membership, recomputed per pasteboard item on capture
    /// and reload. `type` remains the existing display/search projection.
    /// Old rich/color/pdf bits are retained for source compatibility only;
    /// they are no longer search filters or persisted classification state.
    package struct ContentFlags: OptionSet {
        package let rawValue: Int
        package init(rawValue: Int) { self.rawValue = rawValue }
        package static let rich = ContentFlags(rawValue: 1 << 0)
        package static let url = ContentFlags(rawValue: 1 << 1)
        package static let color = ContentFlags(rawValue: 1 << 2)
        package static let pdf = ContentFlags(rawValue: 1 << 3)
        /// True image representations (public.png/tiff/jpeg/heic, …).
        package static let image = ContentFlags(rawValue: 1 << 4)
        /// file-url representations — copied FILES, even image files.
        package static let file = ContentFlags(rawValue: 1 << 5)
        /// A plain-text representation is present.
        package static let plain = ContentFlags(rawValue: 1 << 6)
    }

    package static func == (lhs: ClipboardItem, rhs: ClipboardItem) -> Bool {
        lhs.id == rhs.id
    }

    package let id: Int64
    package let timestamp: Date
    package let type: ClipboardItemType
    package let textContent: String?
    /// Inline image bytes. **Only populated for newly-captured items** before
    /// they are persisted, and on demand via `ClipboardStore.loadImageBlob`.
    /// `loadAll()` does NOT eagerly fetch blobs to avoid loading hundreds of
    /// MB of images into memory at startup.
    package let imageData: Data?
    /// Size in bytes of the persisted image blob (when known). Available for
    /// rows loaded from disk; `imageData` itself is fetched lazily.
    package let imageBlobSize: Int?
    package let filePaths: [String]
    package let appSource: String?
    package let contentFlags: ContentFlags
    package let matchIndex: RecordMatchIndex

    package init(
        id: Int64,
        timestamp: Date,
        type: ClipboardItemType,
        textContent: String?,
        imageData: Data?,
        filePaths: [String],
        appSource: String?,
        imageBlobSize: Int? = nil,
        contentFlags: ContentFlags = []
    ) {
        self.id = id
        self.timestamp = timestamp
        self.type = type
        self.textContent = textContent
        self.imageData = imageData
        self.filePaths = filePaths
        self.appSource = appSource
        self.contentFlags = contentFlags
        let searchText: String
        switch type {
        case .text: searchText = textContent ?? ""
        case .image: searchText = ""
        case .file: searchText = filePaths.map { URL(fileURLWithPath: $0).lastPathComponent }.joined(separator: " ")
        }
        matchIndex = RecordMatchIndex(text: searchText)
        // If imageData was provided inline, that's the authoritative size.
        self.imageBlobSize = imageData?.count ?? imageBlobSize
    }

    /// Whether this item has an image blob persisted (regardless of whether
    /// it has been loaded into `imageData` yet).
    package var hasImageBlob: Bool {
        type == .image && (imageBlobSize ?? 0) > 0
    }



    package var searchableText: String {
        matchIndex.text
    }

    package var displayText: String {
        switch type {
        case .text:
            let t = textContent ?? ""
            // Truncate FIRST, then replace newlines (avoid processing entire long string)
            let prefix = t.count > 100 ? String(t.prefix(100)) : t
            let single = prefix.replacingOccurrences(of: "\n", with: " ")
            return t.count > 100 ? single + "..." : single
        case .image:
            let df = DateFormatter()
            df.dateStyle = .short
            df.timeStyle = .short
            return "\(L10n.s("item.image")) — \(df.string(from: timestamp))"
        case .file:
            return filePaths.map { URL(fileURLWithPath: $0).lastPathComponent }.joined(separator: ", ")
        }
    }

    /// Whether this file item contains image files
    package var isImageFile: Bool {
        guard type == .file, !filePaths.isEmpty else { return false }
        let imageExtensions: Set<String> = ["png", "jpg", "jpeg", "gif", "tiff", "bmp", "webp", "heic"]
        return filePaths.allSatisfy { path in
            imageExtensions.contains(URL(fileURLWithPath: path).pathExtension.lowercased())
        }
    }

    package var icon: String {
        switch type {
        case .text: return "text.alignleft"
        case .image: return "photo"
        case .file: return isImageFile ? "photo" : "doc"
        }
    }

}
