import AppKit
import MaclipCore
import SwiftUI

/// Loaded preview payload for one record, cached so switching selection is
/// instant after the first visit. Previews are plain text for text/rich
/// content (产品决定 2026-11-17).
@MainActor
final class PreviewPayloadCache {
    static let shared = PreviewPayloadCache()
    private var cache: [Int64: PreviewPayload] = [:]

    /// Cache-only lookup: instant, no SQL — the hot path for key-repeat.
    func cachedPayload(_ id: Int64) -> PreviewPayload? {
        cache[id]
    }

    func payload(for item: ClipboardItem, store: ClipboardStore) -> PreviewPayload? {
        if let hit = cache[item.id] { return hit }
        guard let record = store.loadRecord(id: item.id) else { return nil }
        return cache(payload(for: item, record: record), for: item.id)
    }

    /// Builds and caches the payload for one record.
    func cache(_ payload: PreviewPayload, for id: Int64) -> PreviewPayload {
        cache[id] = payload
        return payload
    }

    func payload(for item: ClipboardItem, record: PasteboardRecord) -> PreviewPayload {
        let kind = ClipPresentation.kind(of: record)
        let body = PreviewLoader.load(record: record, projection: item)
        return PreviewPayload(kind: kind, body: body)
    }
}

struct PreviewPayload {
    let kind: ClipPresentation.ClipKind
    let body: PreviewBody
    /// Type detail for the info bar (尺寸规格 v3 §12.5): exactly one item,
    /// and only when the preview and row title don't already show it.
    var detail: String? {
        switch body {
        case .text(_, let lines):
            if kind == .rich {
                // Preview shows plain text only — tell the user the paste
                // still carries formatting.
                return L10n.s("detail.rich")
            }
            // Long text only: the count says how much is below the fold.
            return lines > Metrics.previewLines
                ? String(format: L10n.s("detail.linesTotal"), lines)
                : nil
        case .typeOnly(_, let bytes):
            // HTML/RTF-only: nothing is rendered — size is all we have.
            return ClipPresentation.sizeString(bytes)
        case .image(_, let info, _, _):
            if let info {
                return "\(Int(info.pixelSize.width)) × \(Int(info.pixelSize.height))"
            }
            return nil
        case .files(let lines, let totalBytes, _):
            let existing = lines.filter { $0.exists }
            guard !existing.isEmpty else { return nil }  // deleted → nothing
            if lines.count == 1 {
                return existing[0].size                  // single file: its size
            }
            return String(format: L10n.s("detail.filesTotal"),
                          ClipPresentation.sizeString(totalBytes))
        case .color(_, let space):
            // Only when it matters for picking: non-sRGB spaces.
            if let space, !space.isEmpty, !space.lowercased().contains("srgb") {
                return space
            }
            return nil
        case .pdf(_, let pages, _):
            return String(format: L10n.s("detail.pages"), pages)
        case .url:
            return nil
        case .none:
            return nil
        }
    }
}

struct PreviewPane: View {
    @ObservedObject var store: ClipboardStore
    let item: ClipboardItem?
    var highlightQuery: String = ""
    /// No-results hint belongs in the preview area (design §4 / 验收
    /// 10.3 #4) — but never while completion is open (10.3 #5).
    var showsNoResultsHint: Bool = false
    /// Empty HISTORY gets its own first-run wording (产品 2026-11-17).
    var historyEmpty: Bool = false
    @State private var payload: PreviewPayload?

    var body: some View {
        VStack(spacing: 0) {
            Group {
                if let payload {
                    content(payload.body)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else if showsNoResultsHint {
                    // The single hint lives here (design §4): distinguish
                    // "no matches" from "nothing copied yet".
                    Text(L10n.s(historyEmpty ? "preview.emptyHistory" : "preview.empty"))
                        .font(.system(size: 13))
                        .foregroundStyle(Color.secondary)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else {
                    // Completion mode (验收 10.3 #5): blank, not "no results".
                    Color.clear.frame(maxWidth: .infinity, maxHeight: .infinity)
                }
            }
            Rectangle().fill(Color.primary.opacity(0.09)).frame(height: 1)
            PreviewInfoBar(
                sourceIcon: AppInfoCache.shared.icon(for: item?.appSource),
                sourceName: item == nil ? "" : AppInfoCache.shared.name(for: item?.appSource),
                time: item.map { ClipPresentation.infoBarTime($0.timestamp) } ?? "",
                detail: item == nil ? nil : payload?.detail
            )
        }
        .background(PreviewSurface())
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .task(id: item?.id) {
            guard let item else {
                payload = nil
                return
            }
            // Cached rows are instant — holding a key across rows then
            // re-crossing them must not re-query anything (用户反馈 #5).
            if let hit = PreviewPayloadCache.shared.cachedPayload(item.id) {
                payload = hit
                return
            }
            // Never a stale preview: blank while waiting.
            payload = nil
            // Debounce: key-repeat cancels this task before it loads.
            try? await Task.sleep(nanoseconds: 80_000_000)
            guard !Task.isCancelled else { return }
            guard let record = store.loadRecord(id: item.id) else { return }
            payload = DiagnosticMode.measure("preview-build") {
                PreviewPayloadCache.shared.payload(for: item, record: record)
            }
        }
    }

    @ViewBuilder
    private func content(_ body: PreviewBody) -> some View {
        switch body {
        case .text(let text, _):
            PreviewTextBody(text: text, query: highlightQuery, index: item?.matchIndex)
        case .image(let img, _, _, let path):
            VStack(spacing: 8) {
                PreviewImageBody(img: img)
                if let path {
                    Text(AttributedString(FileNamePresentation.highlighted(
                        URL(fileURLWithPath: path).lastPathComponent, query: highlightQuery)))
                        .lineLimit(1)
                    Text(PreviewLoader.tildeFolder(path))
                        .font(.system(size: 11))
                        .foregroundStyle(Color.secondary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
            }
            .padding(16)
        case .files(let files, _, _):
            PreviewFilesBody(files: files, query: highlightQuery)
        case .color(let color, _):
            PreviewColorBody(color: color).padding(16)
        case .url(let url):
            PreviewURLBody(url: url).padding(16)
        case .pdf(let page, _, _):
            PreviewPDFBody(page: page).padding(16)
        case .typeOnly(let name, _):
            // Never parsed: the type label is the whole preview.
            Text(name)
                .font(.system(size: 13))
                .foregroundStyle(Color.secondary)
                .padding(16)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        case .none:
            EmptyView()
        }
    }
}


/// The preview surface is slightly "more solid" than the window material
/// (design: 内容面 #FFFFFF / #1C1C1E).
struct PreviewSurface: NSViewRepresentable {
    func makeNSView(context: Context) -> NSVisualEffectView {
        let view = NSVisualEffectView()
        view.blendingMode = .behindWindow
        view.material = .contentBackground
        return view
    }
    func updateNSView(_ nsView: NSVisualEffectView, context: Context) {}
}
