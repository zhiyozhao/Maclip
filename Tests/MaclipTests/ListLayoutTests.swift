import AppKit
import MaclipCore
import SwiftUI
import Testing
@testable import Maclip

/// 用户反馈 #2: rows must fill the list area (320 with preview, the whole
/// 420 window without). Renders the real SearchPanelView at fixed size and
/// measures the selected row's fill width.
@MainActor
@Suite struct ListLayoutTests {

    private func makeView() throws -> (NSHostingView<SearchPanelView>, AppDelegate) {
        _ = NSApplication.shared  // AppKit view rendering needs the shared app
        let appDelegate = AppDelegate(storeDirectory: URL(fileURLWithPath: NSTemporaryDirectory())
            .appendingPathComponent("maclip-layout-\(UUID().uuidString)"))
        let record = PasteboardRecord(
            capturedAt: Date(), changeCount: 1,
            sourceBundleID: "com.apple.dt.Xcode", sourceMarker: nil,
            flags: [:], recordHash: "layout-1",
            kind: .text, previewText: "layout probe", searchText: "layout probe",
            totalBytes: 12,
            items: [PasteboardItem(ordinal: 0, representations: [
                PasteboardRepresentation(ordinal: 0, uti: "public.utf8-plain-text",
                                         byteCount: 12, sha256: "l",
                                         storage: .stored(Data("layout probe".utf8))),
            ])]
        )
        appDelegate.store.insertRecord(record)
        let view = SearchPanelView(
            store: appDelegate.store,
            appDelegate: appDelegate,
            demoQuery: nil,
            onDismiss: {},
            onPaste: { _ in }
        )
        let host = NSHostingView(rootView: view)
        host.frame = NSRect(x: 0, y: 0, width: Metrics.width, height: Metrics.height)
        for _ in 0..<20 {
            host.layoutSubtreeIfNeeded()
            host.displayIfNeeded()
            if !host.subviews.isEmpty { break }
            RunLoop.current.run(until: Date().addingTimeInterval(0.05))
        }
        return (host, appDelegate)
    }

    private func accentWidths(in root: NSView) -> [CGFloat] {
        var found: [CGFloat] = []
        func walk(_ v: NSView) {
            if let cg = v.layer?.backgroundColor, let c = NSColor(cgColor: cg) {
                guard let c = c.usingColorSpace(.sRGB) else { return }
                var r: CGFloat = 0, g: CGFloat = 0, b: CGFloat = 0, a: CGFloat = 0
                c.getRed(&r, green: &g, blue: &b, alpha: &a)
                // Selection is intentionally a translucent system-blue tint;
                // inspect hue/saturation rather than requiring an opaque
                // accent color.
                if b > r * 1.15 && b > g * 1.05 && a >= 0.12 {
                    found.append(v.frame.width)
                }
            }
            v.subviews.forEach(walk)
        }
        walk(root)
        return found
    }

    @Test func selectedRowFillsTheListColumn() throws {
        let (host, _) = try makeView()
        let widths = accentWidths(in: host)
        #expect(!widths.isEmpty, "the selected row must be rendered")
        #expect(widths.contains { abs($0 - Metrics.listWidth) < 2 },
                "row width must equal the 264pt list area, got \(widths)")
    }
}

// MARK: - 用户反馈 #1: row-grid alignment

@MainActor
@Suite struct ListGridTests {

    @Test func v4SpecNumbersArePinned() {
        // Shared row-grid dimensions.
        #expect(Metrics.width == 640)
        #expect(Metrics.listWidth == 264)
        #expect(Metrics.previewWidth == 375)
        #expect(Metrics.searchHeight == 52)
        #expect(Metrics.searchFont == 22)
        #expect(Metrics.rowHeight == 30)
        #expect(Metrics.rows == 13)
        #expect(Metrics.listContentHeight == 390)
        #expect(Metrics.infoBarHeight == 36)
        #expect(Metrics.fadeHeight == 24)
        #expect(Metrics.previewLines == 17)
        #expect(Metrics.height == 443, "总高由行数推算: 52 + 1 + 13×30")
    }

    @Test func viewportIsAnExactMultipleOfRowHeight() {
        // The visible list area holds whole rows only — no partial rows,
        // so the grid can never drift by a few pixels.
        #expect(Metrics.listContentHeight.truncatingRemainder(dividingBy: Metrics.rowHeight) == 0)
        #expect(Metrics.listContentHeight == CGFloat(Metrics.rows) * Metrics.rowHeight)
        // The leftover window height goes to the search area.
        #expect(Metrics.searchHeight + Metrics.hairline + Metrics.listContentHeight == Metrics.height)
    }

    @Test func rowsSitOnTheGridInRealLayout() throws {
        // Render the real view: the list viewport must hold whole rows and
        // every row's y must land on a multiple of the row height — so
        // paging or key-repeat can only change cell contents, never the
        // grid (用户反馈 #1).
        _ = NSApplication.shared
        let appDelegate = AppDelegate(storeDirectory: URL(fileURLWithPath: NSTemporaryDirectory())
            .appendingPathComponent("maclip-grid-\(UUID().uuidString)"))
        for i in 0..<20 {
            let text = Data("grid row \(i)".utf8)
            appDelegate.store.insertRecord(PasteboardRecord(
                capturedAt: Date(), changeCount: 1,
                sourceBundleID: nil, sourceMarker: nil,
                flags: [:], recordHash: "grid-\(i)",
                kind: .text, previewText: "grid row \(i)", searchText: "grid row \(i)",
                totalBytes: text.count,
                items: [PasteboardItem(ordinal: 0, representations: [
                    PasteboardRepresentation(ordinal: 0, uti: "public.utf8-plain-text",
                                             byteCount: text.count, sha256: "g\(i)",
                                             storage: .stored(text)),
                ])]
            ))
        }
        // @AppStorage is process-global — pin it (tests run in parallel).
        let view = SearchPanelView(
            store: appDelegate.store, appDelegate: appDelegate,
            demoQuery: nil, onDismiss: {}, onPaste: { _ in }
        )
        let host = NSHostingView(rootView: view)
        host.frame = NSRect(x: 0, y: 0, width: Metrics.width, height: Metrics.height)
        // SwiftUI renders on the next run-loop tick — settle until the list
        // column actually materializes before measuring.
        func findListColumn(_ v: NSView) -> Bool {
            if abs(v.frame.width - Metrics.listWidth) < 0.5 { return true }
            return v.subviews.contains(where: findListColumn)
        }
        _ = findListColumn
        for _ in 0..<40 {
            host.layoutSubtreeIfNeeded()
            host.displayIfNeeded()
            if findListColumn(host) { break }
            RunLoop.current.run(until: Date().addingTimeInterval(0.05))
        }

        var viewportHeights: [CGFloat] = []
        var markerYs: [CGFloat] = []
        func walk(_ v: NSView) {
            if abs(v.frame.width - Metrics.listWidth) < 0.5 {
                viewportHeights.append(v.frame.height)
            }
            // Leading row markers (app icons, 5–20pt at the row's left).
            if v.frame.width > 5, v.frame.width < 20,
               v.frame.height > 5, v.frame.height < 20,
               v.frame.minX > 5, v.frame.minX < 20 {
                markerYs.append(v.frame.minY)
            }
            v.subviews.forEach(walk)
        }
        walk(host)

        // 1. Visible area is a whole number of rows.
        let wholeRows = viewportHeights.filter {
            $0.truncatingRemainder(dividingBy: Metrics.rowHeight) == 0
        }
        #expect(!wholeRows.isEmpty,
                "viewport heights \(viewportHeights) must include a multiple of \(Metrics.rowHeight)")

        // 2. Row markers sit exactly rowHeight apart on the grid.
        guard let base = markerYs.min(), markerYs.count >= Metrics.rows else {
            Issue.record("expected \(Metrics.rows) row markers, found \(markerYs.count)")
            return
        }
        for y in markerYs {
            let offset = y - base
            #expect(offset.truncatingRemainder(dividingBy: Metrics.rowHeight) < 0.5,
                    "row marker y=\(y) is off the \(Metrics.rowHeight)pt grid")
        }
    }
}
