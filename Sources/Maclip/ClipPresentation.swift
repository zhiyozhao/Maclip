import AppKit
import ImageIO
import MaclipCore
import UniformTypeIdentifiers

/// Presentation layer between the record model and the design-A UI:
/// display kind detection, one-line row titles, short/long time formats and
/// cheap image-header metadata (never decodes whole images).
@MainActor
enum ClipPresentation {

    /// Display kind for row titles and preview rendering. Search filters
    /// keep their own legacy semantics (`ClipboardItem.type`), so this
    /// taxonomy is purely presentational.
    enum ClipKind {
        case text
        case rich        // rtf / rtfd / html content
        case image       // inline image representation
        case imageFile   // single file that is an image
        case files       // file URLs
        case url         // public.url content
        case color       // pasteboard color
        case pdf         // PDF representation
    }

    // MARK: - Kind

    static func kind(of record: PasteboardRecord) -> ClipKind {
        let reps = record.items.flatMap(\.representations)
        func has(_ predicate: (PasteboardRepresentation) -> Bool) -> Bool {
            reps.contains(where: predicate)
        }
        let filePaths = PasteboardProjection.filePaths(of: record.items)

        if has({ $0.uti == "com.apple.cocoa.pasteboard.color" }) { return .color }
        // PDF content beats the file check — a PDF copied with its file URL
        // still previews as a PDF (design §3.6). Plain .pdf file copies have
        // no PDF representation and stay file rows.
        if has({ $0.uti == "com.adobe.pdf" || UTType($0.uti)?.conforms(to: .pdf) == true }) { return .pdf }
        if !filePaths.isEmpty {
            return isImageFileList(filePaths) && filePaths.count == 1 ? .imageFile : .files
        }
        if has({ $0.uti == "public.url" }) { return .url }
        if has({ PasteboardProjection.isImageUTI($0.uti) }) { return .image }
        if has({ richUTIs.contains($0.uti) }) { return .rich }
        return .text
    }

    static let richUTIs: Set<String> = ["public.rtf", "public.rtfd", "public.html"]
    static let imageExtensions: Set<String> = ["png", "jpg", "jpeg", "gif", "tiff", "bmp", "webp", "heic"]

    static func isImageFileList(_ paths: [String]) -> Bool {
        !paths.isEmpty && paths.allSatisfy {
            imageExtensions.contains(URL(fileURLWithPath: $0).pathExtension.lowercased())
        }
    }

    // MARK: - Row titles (design §3.4)

    struct RowTitle {
        /// Ready-to-display one-line text (whitespace already collapsed).
        var text: String
        /// Inline leading swatch for color rows.
        var swatch: NSColor?
        /// When set, `text` is split into a truncatable head + a fixed tail
        /// ("第一个文件名" + " 等 3 个文件").
        var fixedTail: String?
    }

    static func rowTitle(record: PasteboardRecord, projection item: ClipboardItem) -> RowTitle {
        switch kind(of: record) {
        case .text, .rich:
            let source = item.textContent ?? ""
            let line = firstLine(source)
            // Never parsed: rich-only records show their type as the title.
            return RowTitle(
                text: line.isEmpty ? typeLabel(of: record) : line,
                swatch: nil, fixedTail: nil
            )
        case .image:
            let info = imageInfo(of: record)
            let dims = info.map { "\(Int($0.pixelSize.width))×\(Int($0.pixelSize.height))" } ?? ""
            return RowTitle(
                text: String(format: L10n.s("row.image"), dims, info?.format ?? ""),
                swatch: nil, fixedTail: nil
            )
        case .imageFile, .files:
            let names = item.filePaths.map { URL(fileURLWithPath: $0).lastPathComponent }
            guard let first = names.first else { return RowTitle(text: "", swatch: nil, fixedTail: nil) }
            if names.count == 1 {
                return RowTitle(text: first, swatch: nil, fixedTail: nil)
            }
            return RowTitle(
                // Not pre-truncated: the row truncates by actual width
                // with .truncationMode(.middle) (QA 10.4).
                text: first,
                swatch: nil,
                fixedTail: String(format: L10n.s("row.files"), names.count)
            )
        case .url:
            let raw = urlString(of: record) ?? ""
            return RowTitle(text: stripScheme(raw), swatch: nil, fixedTail: nil)
        case .color:
            if let color = color(of: record) {
                return RowTitle(text: hexString(color), swatch: color, fixedTail: nil)
            }
            return RowTitle(text: "—", swatch: nil, fixedTail: nil)
        case .pdf:
            // Design §3.4: PDF rows show the file name when known.
            let name = item.filePaths.first.map { URL(fileURLWithPath: $0).lastPathComponent }
            return RowTitle(text: name ?? L10n.s("row.pdf"), swatch: nil, fixedTail: nil)
        }
    }

    /// Label for records whose body is never parsed: "HTML 内容" / "RTF 内容".
    static func typeLabel(of record: PasteboardRecord) -> String {
        let rep = record.items.flatMap(\.representations)
            .first { !$0.isRootType && ["public.html", "public.rtf", "public.rtfd"].contains($0.uti) }
        let name = rep.map { formatName($0.uti) } ?? "Rich"
        return String(format: L10n.s("preview.typeOnly"), name)
    }

    /// One display line, including meaningful content after embedded line
    /// breaks. Character.isWhitespace also handles the CRLF grapheme and
    /// Unicode whitespace; preview text remains unchanged.
    static func firstLine(_ s: String) -> String {
        s.split(whereSeparator: { $0.isWhitespace }).joined(separator: " ")
    }

    static func stripScheme(_ url: String) -> String {
        if url.hasPrefix("https://") { return String(url.dropFirst("https://".count)) }
        return url
    }

    static func middleTruncate(_ s: String, max n: Int) -> String {
        guard s.count > n else { return s }
        let head = (n - 1) / 2, tail = n - 1 - head
        return String(s.prefix(head)) + "…" + String(s.suffix(tail))
    }

    // MARK: - Time

    /// Short per-row time (design §3.5): 刚刚 / 12分钟 / 14:20 / 昨天 / 11/15.
    static func shortTime(_ date: Date, now: Date = Date()) -> String {
        let delta = now.timeIntervalSince(date)
        if delta < 60 { return L10n.s("time.justNow") }
        if delta < 3600 { return String(format: L10n.s("time.minutes"), Int(delta / 60)) }
        let cal = Calendar.current
        if cal.isDateInToday(date) {
            return Self.timeOnly.string(from: date)
        }
        if cal.isDateInYesterday(date) {
            return L10n.s("time.yesterday")
        }
        return Self.dateOnly.string(from: date)
    }

    /// Absolute time for the info table: "今天 11:30" / "11/15 09:48".
    static func fullTime(_ date: Date, now: Date = Date()) -> String {
        let cal = Calendar.current
        if cal.isDateInToday(date) {
            return "\(L10n.s("time.today")) \(Self.timeOnly.string(from: date))"
        }
        if cal.isDateInYesterday(date) {
            return "\(L10n.s("time.yesterday")) \(Self.timeOnly.string(from: date))"
        }
        return Self.dateTime.string(from: date)
    }

    private static let timeOnly: DateFormatter = {
        let f = DateFormatter()
        f.dateFormat = "HH:mm"
        return f
    }()
    private static let dateOnly: DateFormatter = {
        let f = DateFormatter()
        f.dateFormat = "MM/dd"
        return f
    }()
    /// Info-bar time (尺寸规格 v3 §12.5): relative where it helps ("刚刚",
    /// "N 分钟前"), then today/yesterday with clock, then date+clock inside
    /// the year, then the full date.
    static func infoBarTime(_ date: Date, now: Date = Date()) -> String {
        let delta = now.timeIntervalSince(date)
        if delta < 60 { return L10n.s("time.justNow") }
        if delta < 3600 { return String(format: L10n.s("time.minutesAgo"), Int(delta / 60)) }
        let cal = Calendar.current
        if cal.isDateInToday(date) {
            return "\(L10n.s("time.today")) \(Self.timeOnly.string(from: date))"
        }
        if cal.isDateInYesterday(date) {
            return "\(L10n.s("time.yesterday")) \(Self.timeOnly.string(from: date))"
        }
        if cal.component(.year, from: date) == cal.component(.year, from: now) {
            return Self.dateTime.string(from: date)      // 11/15 09:48
        }
        return Self.yearDate.string(from: date)          // 2025/11/15
    }

    private static let yearDate: DateFormatter = {
        let f = DateFormatter()
        f.dateFormat = "yyyy/MM/dd"
        return f
    }()

    private static let dateTime: DateFormatter = {
        let f = DateFormatter()
        f.dateFormat = "MM/dd HH:mm"
        return f
    }()

    // MARK: - Bytes and formats

    nonisolated static func sizeString(_ bytes: Int) -> String {
        let f = ByteCountFormatter()
        f.countStyle = .file
        return f.string(fromByteCount: Int64(bytes))
    }

    static func formatName(_ uti: String) -> String {
        switch uti {
        case "public.png": return "PNG"
        case "public.jpeg": return "JPEG"
        case "public.tiff": return "TIFF"
        case "public.heic": return "HEIC"
        case "public.gif", "com.compuserve.gif": return "GIF"
        case "public.rtf": return "RTF"
        case "public.rtfd": return "RTFD"
        case "public.html": return "HTML"
        case "com.adobe.pdf": return "PDF"
        default: return uti.split(separator: ".").last.map { $0.uppercased() } ?? uti
        }
    }

    // MARK: - Representation accessors

    static func rep(_ record: PasteboardRecord, matching predicate: (PasteboardRepresentation) -> Bool) -> PasteboardRepresentation? {
        for item in record.items {
            for rep in item.representations where predicate(rep) {
                return rep
            }
        }
        return nil
    }

    /// Largest image representation (bytes + metadata).
    static func imageRep(of record: PasteboardRecord) -> PasteboardRepresentation? {
        let images = record.items.flatMap(\.representations).filter { PasteboardProjection.isImageUTI($0.uti) }
        return images.max(by: { $0.byteCount < $1.byteCount })
    }

    static func imageInfo(of record: PasteboardRecord) -> ImageInfo? {
        guard let rep = imageRep(of: record) else { return nil }
        return ImageInfoCache.shared.info(for: rep)
    }

    static func urlString(of record: PasteboardRecord) -> String? {
        guard let rep = rep(record, matching: { $0.uti == "public.url" }),
              let data = rep.readData() else { return nil }
        return String(data: data, encoding: .utf8)
    }

    static func color(of record: PasteboardRecord) -> NSColor? {
        guard let rep = rep(record, matching: { $0.uti == "com.apple.cocoa.pasteboard.color" }),
              let data = rep.readData() else { return nil }
        return try? NSKeyedUnarchiver.unarchivedObject(ofClass: NSColor.self, from: data)
    }

    static func hexString(_ color: NSColor) -> String {
        let c = color.usingColorSpace(.sRGB) ?? color
        let r = Int((c.redComponent * 255).rounded())
        let g = Int((c.greenComponent * 255).rounded())
        let b = Int((c.blueComponent * 255).rounded())
        return String(format: "#%02X%02X%02X", r, g, b)
    }

    static func rgb(_ color: NSColor) -> (Int, Int, Int) {
        let c = color.usingColorSpace(.sRGB) ?? color
        return (Int((c.redComponent * 255).rounded()),
                Int((c.greenComponent * 255).rounded()),
                Int((c.blueComponent * 255).rounded()))
    }

    static func hsb(_ color: NSColor) -> (Int, Int, Int) {
        let c = color.usingColorSpace(.sRGB) ?? color
        return (Int((c.hueComponent * 360).rounded()),
                Int((c.saturationComponent * 100).rounded()),
                Int((c.brightnessComponent * 100).rounded()))
    }
}

// MARK: - Image header metadata (no full decode)

struct ImageInfo {
    let pixelSize: CGSize
    let format: String
}

/// Reads image headers via ImageIO and caches the result per record —
/// row titles must never decode whole images.
@MainActor
final class ImageInfoCache {
    static let shared = ImageInfoCache()
    /// Keyed by representation content hash — stable across records.
    private var cache: [String: ImageInfo] = [:]

    func info(for rep: PasteboardRepresentation) -> ImageInfo? {
        if let hit = cache[rep.sha256] { return hit }
        var source: CGImageSource?
        switch rep.storage {
        case .storedFile(let path):
            source = CGImageSourceCreateWithURL(URL(fileURLWithPath: path) as CFURL, nil)
        case .stored, .notStored, .deferred:
            if let data = rep.readData() {
                source = CGImageSourceCreateWithData(data as CFData, nil)
            }
        }
        guard let source,
              let props = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let w = props[kCGImagePropertyPixelWidth] as? CGFloat,
              let h = props[kCGImagePropertyPixelHeight] as? CGFloat
        else { return nil }
        let info = ImageInfo(pixelSize: CGSize(width: w, height: h), format: ClipPresentation.formatName(rep.uti))
        cache[rep.sha256] = info
        return info
    }
}

// MARK: - Source app cache (icon + display name)

/// Cache of bundle-id → app icon and display name, readable synchronously
/// during SwiftUI render passes.
@MainActor
final class AppInfoCache {
    static let shared = AppInfoCache()
    private var icons: [String: NSImage] = [:]
    private var names: [String: String] = [:]
    private var searchEntries: [String: AppSearchEntry] = [:]
    private var warming = Set<String>()

    /// Resolves bundle metadata once in a utility task. Render passes only
    /// consume the in-memory snapshot (or a cheap bundle-tail fallback).
    func warm(items: [ClipboardItem]) {
        let ids = Set(items.compactMap(\.appSource)).filter { searchEntries[$0] == nil && !warming.contains($0) }
        guard !ids.isEmpty else { return }
        warming.formUnion(ids)
        Task.detached(priority: .utility) { [ids] in
            let resolved = ids.reduce(into: [String: AppSearchEntry]()) { result, id in
                result[id] = Self.resolve(bundleID: id)
            }
            await MainActor.run {
                for (id, entry) in resolved { self.searchEntries[id] = entry; self.warming.remove(id) }
            }
        }
    }

    func icon(for bundleId: String?) -> NSImage? {
        guard let bundleId else { return nil }
        if let hit = icons[bundleId] { return hit }
        guard let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleId) else { return nil }
        let icon = NSWorkspace.shared.icon(forFile: url.path)
        icons[bundleId] = icon
        return icon
    }

    func name(for bundleId: String?) -> String {
        guard let bundleId else { return "—" }
        if let hit = names[bundleId] { return hit }
        if let entry = searchEntries[bundleId] {
            names[bundleId] = entry.currentName
            return entry.currentName
        }
        let tail = bundleId.split(separator: ".").last.map(String.init) ?? bundleId
        return tail
    }

    /// Build the ephemeral application catalog used by v5 `>` matching.
    /// Metadata is resolved once per bundle ID and never persisted.
    func entries(for items: [ClipboardItem]) -> [AppSearchEntry] {
        var summaries: [String: (count: Int, lastCopied: Date)] = [:]
        for item in items {
            if let id = item.appSource {
                var summary = summaries[id] ?? (0, .distantPast)
                summary.count += 1
                summary.lastCopied = max(summary.lastCopied, item.timestamp)
                summaries[id] = summary
            }
        }
        warm(items: items)
        return summaries.map { id, summary in
            let cached = searchEntries[id] ?? Self.fallback(bundleID: id)
            return AppSearchEntry(bundleID: cached.bundleID, currentName: cached.currentName,
                                  chineseName: cached.chineseName, englishName: cached.englishName,
                                  shortName: cached.shortName, bundleTail: cached.bundleTail,
                                  pinyin: cached.pinyin, initials: cached.initials,
                                  recordCount: summary.count, lastCopied: summary.lastCopied)
        }
    }

    private nonisolated static func fallback(bundleID: String) -> AppSearchEntry {
        let tail = bundleID.split(separator: ".").last.map(String.init) ?? bundleID
        return AppSearchEntry(bundleID: bundleID, currentName: tail, bundleTail: tail)
    }

    private nonisolated static func resolve(bundleID: String) -> AppSearchEntry {
        let tail = bundleID.split(separator: ".").last.map(String.init) ?? bundleID
        guard let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID),
              let bundle = Bundle(url: url) else { return fallback(bundleID: bundleID) }
        let info = bundle.localizedInfoDictionary ?? bundle.infoDictionary ?? [:]
        let fallbackInfo = bundle.infoDictionary ?? [:]
        // `displayName(atPath:)` follows Finder's “show all extensions”
        // preference and can return `TextEdit.app`. Resolve the bundle's
        // localized metadata first, then strip a package suffix from every
        // fallback so matching and write-back are preference independent.
        let current = applicationName(bundle: bundle, url: url, dictionary: info)
        let short = cleanApplicationName((fallbackInfo["CFBundleName"] as? String) ?? current)
        let english = cleanApplicationName(
            localizedName(bundle: bundle, localeNames: ["en", "English", "Base"])
                ?? (fallbackInfo["CFBundleDisplayName"] as? String)
                ?? short
        )
        let chinese = localizedName(bundle: bundle, localeNames: ["zh-Hans", "zh_CN", "zh-Hans-CN"])
            .map(cleanApplicationName)
            ?? (current.range(of: "\\p{Han}", options: .regularExpression) != nil ? current : nil)
        let pinyinSource = [chinese, current].compactMap { $0 }.joined(separator: " ")
        let full = AppNameAliases.full(pinyinSource)
        let initials = AppNameAliases.initials(pinyinSource)
        return AppSearchEntry(bundleID: bundleID, currentName: current, chineseName: chinese,
                                    englishName: english, shortName: short, bundleTail: tail,
                                    pinyin: full, initials: initials)
    }

    private nonisolated static func localizedName(bundle: Bundle, localeNames: [String]) -> String? {
        for locale in localeNames {
            guard let url = bundle.url(forResource: "InfoPlist", withExtension: "strings", subdirectory: "\(locale).lproj"),
                  let dict = NSDictionary(contentsOf: url) as? [String: Any] else { continue }
            if let name = (dict["CFBundleDisplayName"] as? String) ?? (dict["CFBundleName"] as? String) {
                return name
            }
        }
        guard let url = bundle.url(forResource: "InfoPlist", withExtension: "loctable"),
              let table = NSDictionary(contentsOf: url) as? [String: Any] else { return nil }
        for locale in localeNames {
            guard let dict = table[locale] as? [String: Any] else { continue }
            if let name = (dict["CFBundleDisplayName"] as? String) ?? (dict["CFBundleName"] as? String) { return name }
        }
        return nil
    }

    /// Selects the name for the process's current localization. The localized
    /// InfoPlist dictionary already reflects `AppleLanguages`; explicit
    /// strings/loctable lookup covers bundles whose wrapper does not expose it.
    nonisolated static func applicationName(bundle: Bundle, url: URL,
                                            dictionary: [String: Any]? = nil) -> String {
        if let value = localizedName(bundle: bundle, localeNames: currentLocaleNames()) {
            return cleanApplicationName(value)
        }
        let info = dictionary ?? bundle.localizedInfoDictionary ?? [:]
        if let value = (info["CFBundleDisplayName"] as? String)
            ?? (info["CFBundleName"] as? String) {
            return cleanApplicationName(value)
        }
        let preferred = bundle.preferredLocalizations
        if let value = localizedName(bundle: bundle, localeNames: preferred) {
            return cleanApplicationName(value)
        }
        let base = bundle.infoDictionary ?? [:]
        if let value = (base["CFBundleDisplayName"] as? String)
            ?? (base["CFBundleName"] as? String) {
            return cleanApplicationName(value)
        }
        return cleanApplicationName(FileManager.default.displayName(atPath: url.path))
    }

    nonisolated private static func currentLocaleNames() -> [String] {
        var names: [String] = []
        for language in Locale.preferredLanguages {
            names.append(language)
            names.append(language.replacingOccurrences(of: "-", with: "_"))
            if language.hasPrefix("zh") {
                names += ["zh_CN", "zh-Hans", "zh-Hans-CN", "zh"]
            } else if language.hasPrefix("en") {
                names += ["en", "English", "Base"]
            }
        }
        names.append(Locale.current.identifier)
        var seen = Set<String>()
        return names.filter { seen.insert($0).inserted }
    }

    nonisolated static func cleanApplicationName(_ value: String) -> String {
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.lowercased().hasSuffix(".app") else { return trimmed }
        return String(trimmed.dropLast(4))
    }

}

// MARK: - Row title cache

/// One-line row titles, computed once per item (may read image headers).
@MainActor
final class RowTitleCache {
    static let shared = RowTitleCache()
    private var cache: [Int64: ClipPresentation.RowTitle] = [:]

    func title(for item: ClipboardItem, store: ClipboardStore) -> ClipPresentation.RowTitle {
        if let hit = cache[item.id] { return hit }
        let title: ClipPresentation.RowTitle
        if let record = store.loadRecord(id: item.id) {
            title = ClipPresentation.rowTitle(record: record, projection: item)
        } else {
            title = ClipPresentation.RowTitle(text: ClipPresentation.firstLine(item.displayText), swatch: nil, fixedTail: nil)
        }
        cache[item.id] = title
        return title
    }
}
