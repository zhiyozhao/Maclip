import AppKit
import ImageIO
import MaclipCore
import PDFKit
import SwiftUI
import UniformTypeIdentifiers

// MARK: - Loaded preview payload

struct FileLine {
    let name: String
    let folder: String   // "~"-prefixed, middle-truncated at display time
    let size: String
    let exists: Bool
    let icon: NSImage
}

enum PreviewBody {
    /// HTML/RTF-only records are never parsed (用户决定 2026-11-17):
    /// show the type label and metadata instead of a body.
    case typeOnly(name: String, bytes: Int)

    case text(String, lines: Int)
    case image(NSImage, info: ImageInfo?, bytes: Int, path: String?)
    case files([FileLine], totalBytes: Int, count: Int)
    case color(NSColor, colorspace: String?)
    case url(String)
    case pdf(NSImage, pages: Int, bytes: String)
    case none
}

/// Builds the preview payload from a record. Previews are PLAIN TEXT only
/// (产品决定 2026-11-17): HTML/RTF are never rendered — their raw bytes are
/// used only for write-back. Text comes from the record's plain-text
/// representation or from resource-free extraction.
@MainActor
enum PreviewLoader {

    /// Synchronous body for every kind. Rich/HTML records show plain text:
    /// the stored extraction (plain-text representation preferred at
    /// capture) is used directly.
    static func load(record: PasteboardRecord, projection item: ClipboardItem) -> PreviewBody {
        let kind = ClipPresentation.kind(of: record)
        switch kind {
        case .text, .rich:
            let text = item.textContent ?? record.previewText ?? record.searchText
            guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                // No plain-text representation — the body is never parsed.
                let name = ClipPresentation.typeLabel(of: record)
                return .typeOnly(name: name, bytes: record.totalBytes)
            }
            return .text(text, lines: lineCount(text))
        case .image:
            let data = ClipPresentation.imageRep(of: record)?.readData()
            let img = data.flatMap { NSImage(data: $0) } ?? NSImage()
            return .image(
                img,
                info: ClipPresentation.imageInfo(of: record),
                bytes: ClipPresentation.imageRep(of: record)?.byteCount ?? 0,
                path: nil
            )
        case .imageFile:
            let path = item.filePaths.first ?? ""
            if let img = NSImage(contentsOfFile: path), img.size.width > 0 {
                return .image(
                    img,
                    info: imageFileInfo(path: path),
                    bytes: fileSize(path),
                    path: path
                )
            }
            // Missing or undecodable file: show the moved-or-deleted file
            // row instead of an empty picture (用户反馈 2026-11-17: 图片
            // 显示不出来 — the old path decoded to a 0×0 NSImage).
            return .files([fileLine(path)], totalBytes: 0, count: 1)
        case .files:
            let lines = item.filePaths.map(fileLine)
            let total = item.filePaths.reduce(0) { $0 + (fileExists($1) ? fileSize($1) : 0) }
            return .files(lines, totalBytes: total, count: lines.count)
        case .url:
            return .url(ClipPresentation.urlString(of: record) ?? "")
        case .color:
            let color = ClipPresentation.color(of: record) ?? .black
            // Real color space, or nil when it cannot be determined.
            return .color(color, colorspace: color.colorSpace.localizedName)
        case .pdf:
            let data = ClipPresentation.rep(record, matching: {
                $0.uti == "com.adobe.pdf" || UTType($0.uti)?.conforms(to: .pdf) == true
            })?.readData()
            let doc = data.flatMap { PDFDocument(data: $0) }
            let page = doc?.page(at: 0)
            let thumb = page?.thumbnail(
                of: CGSize(width: 900, height: 1200), for: .mediaBox
            ) ?? NSImage()
            return .pdf(thumb, pages: doc?.pageCount ?? 0,
                        bytes: ClipPresentation.sizeString(data?.count ?? 0))
        }
    }

    static func lineCount(_ s: String) -> Int {
        1 + s.reduce(0) { $0 + ($1.isNewline ? 1 : 0) }
    }

    /// Runs `work` on a background task and returns at most `timeout`
    /// seconds later — WITHOUT waiting for `work` to finish (验收 10.3 #3:
    /// the old task-group version could not cancel a synchronous parse and
    /// blocked until it completed). The loser is discarded via a
    /// resume-once continuation.
    static func background<T: Sendable>(
        timeout: Double = 1.5,
        _ work: @escaping @Sendable () -> T?
    ) async -> T? {
        await withCheckedContinuation { (cont: CheckedContinuation<T?, Never>) in
            let gate = ResumeOnce(cont)
            Task.detached {
                gate.resume(with: work())
            }
            DispatchQueue.global().asyncAfter(deadline: .now() + timeout) {
                gate.resume(with: nil)
            }
        }
    }

    /// Resume-once gate: whichever finishes first wins, later results are
    /// dropped on the floor.
    private final class ResumeOnce<T: Sendable>: @unchecked Sendable {
        private var continuation: CheckedContinuation<T?, Never>?
        private let lock = NSLock()

        init(_ continuation: CheckedContinuation<T?, Never>) {
            self.continuation = continuation
        }

        func resume(with value: T?) {
            lock.lock()
            let cont = continuation
            continuation = nil
            lock.unlock()
            cont?.resume(returning: value)
        }
    }

    private static func fileExists(_ path: String) -> Bool {
        FileManager.default.fileExists(atPath: path)
    }

    private static func fileSize(_ path: String) -> Int {
        let attrs = try? FileManager.default.attributesOfItem(atPath: path)
        return (attrs?[.size] as? Int) ?? 0
    }

    private static func fileLine(_ path: String) -> FileLine {
        let url = URL(fileURLWithPath: path)
        let exists = fileExists(path)
        let name = url.lastPathComponent
        let folder = tildeFolder(url.deletingLastPathComponent().path)
        return FileLine(
            name: name,
            folder: folder,
            size: exists ? ClipPresentation.sizeString(fileSize(path)) : "",
            exists: exists,
            icon: NSWorkspace.shared.icon(forFile: path)
        )
    }

    private static func imageFileInfo(path: String) -> ImageInfo? {
        guard let source = CGImageSourceCreateWithURL(URL(fileURLWithPath: path) as CFURL, nil),
              let props = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let w = props[kCGImagePropertyPixelWidth] as? CGFloat,
              let h = props[kCGImagePropertyPixelHeight] as? CGFloat
        else { return nil }
        let ext = URL(fileURLWithPath: path).pathExtension.lowercased()
        let uti = UTType(filenameExtension: ext)?.identifier ?? ""
        return ImageInfo(pixelSize: CGSize(width: w, height: h), format: ClipPresentation.formatName(uti))
    }

    static func tildeFolder(_ path: String) -> String {
        let home = NSHomeDirectory()
        if path.hasPrefix(home) {
            return "~" + path.dropFirst(home.count)
        }
        return path
    }
}

// MARK: - Content bodies (layout follows design §3.6)

struct Checkerboard: View {
    var body: some View {
        Canvas { ctx, size in
            let s: CGFloat = 8
            ctx.fill(Path(CGRect(origin: .zero, size: size)), with: .color(Color(white: 0.94)))
            for x in stride(from: 0, through: size.width, by: s) {
                for y in stride(from: 0, through: size.height, by: s)
                where (Int(x / s) + Int(y / s)) % 2 == 0 {
                    ctx.fill(Path(CGRect(x: x, y: y, width: s, height: s)), with: .color(Color(white: 0.86)))
                }
            }
        }
        .environment(\.colorScheme, .light)  // fixed checkerboard like the design
    }
}

struct PreviewImageBody: View {
    let img: NSImage
    var body: some View {
        GeometryReader { g in
            let w = max(img.size.width, 1)
            let h = max(img.size.height, 1)
            // Shrink to fit, but never upscale small images past 2x —
            // a 16×16 icon must not smear across the pane (QA 10.4).
            let fit = min(g.size.width / w, g.size.height / h)
            let scale = min(2, fit)
            Image(nsImage: img)
                .resizable()
                .interpolation(.high)
                .frame(width: w * scale, height: h * scale)
                .background(Checkerboard())
                .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: 6, style: .continuous)
                        .strokeBorder(Color.primary.opacity(0.09), lineWidth: 1)
                )
                .frame(width: g.size.width, height: g.size.height)
        }
    }
}

struct PreviewFilesBody: View {
    let files: [FileLine]
    var query = ""
    var body: some View {
        ScrollView(.vertical, showsIndicators: true) {
            VStack(spacing: 0) {
                ForEach(Array(files.enumerated()), id: \.offset) { i, f in
                    HStack(spacing: 10) {
                        Image(nsImage: f.icon).resizable().frame(width: 32, height: 32)
                            .opacity(f.exists ? 1 : 0.55)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(AttributedString(FileNamePresentation.highlighted(f.name, query: query)))
                                .font(.system(size: 13))
                                .foregroundStyle(f.exists ? Color.primary : Color.secondary)
                                .lineLimit(1)
                            Text(f.exists ? ClipPresentation.middleTruncate(f.folder, max: 40) : L10n.s("preview.file.missing"))
                                .font(.system(size: 11))
                                .foregroundStyle(Color.secondary)
                                .lineLimit(1)
                        }
                        Spacer(minLength: 8)
                        Text(f.size)
                            .font(.system(size: 11).monospacedDigit())
                            .foregroundStyle(Color.secondary)
                    }
                    .padding(.vertical, 7)
                    if i < files.count - 1 {
                        Rectangle().fill(Color.primary.opacity(0.09))
                            .frame(height: 1)
                            .padding(.leading, 42)
                    }
                }
                Spacer(minLength: 0)
            }
            .padding(16)
        }
    }
}

struct PreviewColorBody: View {
    let color: NSColor
    var body: some View {
        let rgb = ClipPresentation.rgb(color)
        let hsb = ClipPresentation.hsb(color)
        VStack(alignment: .leading, spacing: 14) {
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .fill(Color(nsColor: color))
                .overlay(
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .strokeBorder(Color.primary.opacity(0.09), lineWidth: 1)
                )
                .frame(height: 120)
            Text(ClipPresentation.hexString(color))
                .font(.system(size: 22, weight: .semibold, design: .monospaced))
                .foregroundStyle(Color.primary)
            VStack(alignment: .leading, spacing: 4) {
                Text("rgb(\(rgb.0), \(rgb.1), \(rgb.2))")
                    .font(.system(size: 12, design: .monospaced))
                    .foregroundStyle(Color.secondary)
                Text("hsb(\(hsb.0)°, \(hsb.1)%, \(hsb.2)%)")
                    .font(.system(size: 12, design: .monospaced))
                    .foregroundStyle(Color.secondary)
            }
            Spacer(minLength: 0)
        }
    }
}

struct PreviewURLBody: View {
    let url: String
    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 6) {
                Image(systemName: "link")
                    .font(.system(size: 13, weight: .medium))
                    .foregroundStyle(Color.secondary)
                Text(URL(string: url)?.host ?? url)
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(Color.primary)
            }
            Text(url)
                .font(.system(size: 12, design: .monospaced))
                .foregroundStyle(Color.secondary)
                .lineSpacing(3)
                .fixedSize(horizontal: false, vertical: true)
                .textSelection(.enabled)
            Spacer(minLength: 0)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }
}

struct PreviewPDFBody: View {
    let page: NSImage
    var body: some View {
        GeometryReader { g in
            Image(nsImage: page)
                .resizable()
                .aspectRatio(contentMode: .fit)
                .overlay(Rectangle().strokeBorder(Color.primary.opacity(0.09), lineWidth: 1))
                .shadow(color: .black.opacity(0.12), radius: 6, y: 2)
                .frame(width: g.size.width, height: g.size.height)
        }
    }
}

// MARK: - Info bar (产品 2026-11-17 #6: one compact line)

/// One line with only what the user needs: source app (icon + name), time,
/// and a single type detail (image dimensions / file count).
struct PreviewInfoBar: View {
    let sourceIcon: NSImage?
    let sourceName: String
    let time: String
    let detail: String?

    static func shouldShow(sourceName: String, time: String, detail: String?) -> Bool {
        !sourceName.isEmpty || !time.isEmpty || detail != nil
    }

    var body: some View {
        Group {
            if !Self.shouldShow(sourceName: sourceName, time: time, detail: detail) {
                Color.clear
            } else {
                HStack(spacing: 8) {
                    if let icon = sourceIcon {
                        Image(nsImage: icon).resizable().frame(width: 13, height: 13)
                    }
                    Text(sourceName)
                        .font(.system(size: 11))
                        .foregroundStyle(Color.primary)
                        .lineLimit(1)
                    dot
                    Text(time)
                        .font(.system(size: 11).monospacedDigit())
                        .foregroundStyle(Color.secondary)
                    if let detail {
                        dot
                        Text(detail)
                            .font(.system(size: 11).monospacedDigit())
                            .foregroundStyle(Color.secondary)
                            .lineLimit(1)
                    }
                    Spacer(minLength: 0)
                }
                .padding(.horizontal, 16)
            }
        }
        .frame(height: 36)
    }

    private var dot: some View {
        Text("·").font(.system(size: 11)).foregroundStyle(Color.secondary)
    }
}
