import Foundation
import CryptoKit

/// A single UTI representation of one pasteboard item, keeping the original
/// raw bytes exactly as captured (no re-encoding).
///
/// Storage lifecycle:
///   - capture produces `.stored(data)` (within the size cap) or `.notStored`
///     (over the per-representation cap — metadata only, cannot be written back)
///   - persistence moves large blobs to files; loads return `.storedFile(path)`
///     so big data is only read from disk on demand (lazy loading)
struct PasteboardRepresentation: Equatable, Sendable {
    enum Storage: Equatable, Sendable {
        /// Bytes in memory.
        case stored(Data)
        /// Bytes on disk, loaded on demand via `readData()`.
        case storedFile(String)
        /// Over the size cap — type and length recorded, data not kept.
        /// Not rewritable.
        case notStored
        /// Promised / delayed: the type is declared but the owner had not
        /// materialized data at capture time. Length unknown (0), not
        /// rewritable, but the type and order are preserved.
        case deferred
    }

    var ordinal: Int
    /// UTI of this representation, e.g. `public.rtf`, `public.file-url`.
    var uti: String
    /// Full byte length of the representation (even when data is not kept).
    var byteCount: Int
    /// SHA-256 hex of the full raw bytes.
    var sha256: String
    var storage: Storage
    /// True for legacy root-level declarations that live on the pasteboard
    /// root instead of an item. AppKit's auto-derived alias layer
    /// (NSStringPboardType etc.) is excluded at capture — it is regenerated
    /// on every write — but genuinely root-only types are kept here.
    var isRootType: Bool

    init(
        ordinal: Int, uti: String, byteCount: Int, sha256: String,
        storage: Storage, isRootType: Bool = false
    ) {
        self.ordinal = ordinal
        self.uti = uti
        self.byteCount = byteCount
        self.sha256 = sha256
        self.storage = storage
        self.isRootType = isRootType
    }

    var isRewritable: Bool {
        switch storage {
        case .stored, .storedFile: return true
        case .notStored, .deferred: return false
        }
    }

    func readData() -> Data? {
        switch storage {
        case .stored(let data): return data
        case .storedFile(let path): return try? Data(contentsOf: URL(fileURLWithPath: path))
        case .notStored, .deferred: return nil
        }
    }
}

/// One ordered `NSPasteboardItem` of a record: an ordered list of
/// representations (UTI + raw bytes).
struct PasteboardItem: Equatable, Sendable {
    var ordinal: Int
    var representations: [PasteboardRepresentation]
}

/// One captured pasteboard state: ordered items, each with ordered
/// representations. This is the unit of history, dedup and write-back.
struct PasteboardRecord: Equatable, Sendable {
    enum Kind: String {
        case text
        case image
        case file
    }

    var capturedAt: Date
    /// `NSPasteboard.changeCount` observed at capture (diagnostics).
    var changeCount: Int?
    /// Resolved source app bundle id (`org.nspasteboard.source` when present,
    /// else the frontmost app at capture time).
    var sourceBundleID: String?
    /// Raw `org.nspasteboard.source` marker value, when present.
    var sourceMarker: String?
    /// Freeform flags, e.g. legacy-migration provenance or truncation info.
    var flags: [String: String]
    /// Versioned SHA-256 over the full record content (all items, all
    /// representations, original bytes). Used for dedup and self-write
    /// detection. Never mixes in source app, timestamps or preview text.
    var recordHash: String
    var kind: Kind
    /// Extracted plain text used for display and search (text kind).
    var previewText: String?
    /// Search projection (same semantics as the old `searchableText`).
    var searchText: String
    var totalBytes: Int
    var items: [PasteboardItem]
}

// MARK: - Content hash

/// Versioned SHA-256 over record content: for each item in order —
/// UInt32BE(representation count) as an item boundary marker — then for each
/// representation in order: UInt32BE(UTF-8 UTI length) + UTI bytes +
/// UInt64BE(byte length) + raw bytes. Item boundaries are encoded so a
/// record of two single-rep items never collides with a record of one
/// two-rep item.
enum RecordHash {
    static let versionPrefix = "maclip-record-hash-v1"

    /// Hash raw parts directly — used at capture time, where full bytes are
    /// in memory even for representations that will be truncated (not stored).
    ///
    /// Fed incrementally into SHA256: no O(total) concatenation buffer, so
    /// hashing large records does not double the peak memory (review 建议①).
    /// The digest is byte-identical to the original buffered form.
    static func compute(items: [[(uti: String, data: Data)]]) -> String {
        var builder = RecordHashBuilder()
        for reps in items {
            builder.beginGroup(representationCount: reps.count)
            for rep in reps {
                builder.append(uti: rep.uti, data: rep.data)
            }
        }
        return builder.finalize()
    }

    /// Hash an already-modeled record (all representations must be readable,
    /// e.g. what was actually written back). Truncated representations are
    /// excluded — they were never written.
    static func compute(items: [PasteboardItem]) -> String? {
        var parts: [[(uti: String, data: Data)]] = []
        for item in items {
            var reps: [(uti: String, data: Data)] = []
            for rep in item.representations where rep.isRewritable {
                guard let data = rep.readData() else { return nil }
                reps.append((rep.uti, data))
            }
            if !reps.isEmpty { parts.append(reps) }
        }
        return compute(items: parts)
    }

    static func updateLength(_ value: UInt64, into hasher: inout SHA256) {
        var be = value.bigEndian
        withUnsafeBytes(of: &be) { hasher.update(data: Data($0)) }
    }

    static func updateLength(_ value: UInt32, into hasher: inout SHA256) {
        var be = value.bigEndian
        withUnsafeBytes(of: &be) { hasher.update(data: Data($0)) }
    }
}

/// Incremental builder for the versioned record hash. Feeds SHA256 as each
/// representation is read so capture never has to retain every byte at once
/// (review 复审#2). Produces the exact same digest as `RecordHash.compute`.
struct RecordHashBuilder {
    private var hasher = SHA256()

    init() {
        hasher.update(data: Data(RecordHash.versionPrefix.utf8))
    }

    /// Starts one item (or the trailing root group). The representation
    /// count must be known before appending — it is encoded first.
    mutating func beginGroup(representationCount: Int) {
        RecordHash.updateLength(UInt32(representationCount), into: &hasher)
    }

    mutating func append(uti: String, data: Data) {
        RecordHash.updateLength(UInt32(uti.utf8.count), into: &hasher)
        hasher.update(data: Data(uti.utf8))
        RecordHash.updateLength(UInt64(data.count), into: &hasher)
        hasher.update(data: data)
    }

    func finalize() -> String {
        hasher.finalize().map { String(format: "%02x", $0) }.joined()
    }
}
