import AppKit
import MaclipCore
import Testing
@testable import Maclip

/// 尺寸规格 v3 §12.5: the info bar is 来源 · 时间 · 类型信息(≤1) — each
/// type shows exactly the one detail the preview and row title don't.
@MainActor
@Suite struct InfoBarDetailTests {

    private func payload(kind: ClipPresentation.ClipKind, body: PreviewBody) -> PreviewPayload {
        PreviewPayload(kind: kind, body: body)
    }

    @Test func shortTextShowsNoDetail() {
        let p = payload(kind: .text, body: .text("short", lines: 3))
        #expect(p.detail == nil)
    }

    @Test func longTextShowsTotalLines() {
        let p = payload(kind: .text, body: .text("long…", lines: 620))
        #expect(p.detail == String(format: L10n.s("detail.linesTotal"), 620))
    }

    @Test func richWithPlainTextSaysFormatted() {
        let p = payload(kind: .rich, body: .text("plain part", lines: 2))
        #expect(p.detail == L10n.s("detail.rich"))
    }

    @Test func htmlOrRTFOnlyShowsSize() {
        let p = payload(kind: .rich, body: .typeOnly(name: "HTML 内容", bytes: 12 * 1024))
        #expect(p.detail == "12 KB")
    }

    @Test func imageShowsPixelSize() {
        let p = payload(kind: .image, body: .image(
            NSImage(), info: ImageInfo(pixelSize: CGSize(width: 2880, height: 1800), format: "PNG"),
            bytes: 1, path: nil
        ))
        #expect(p.detail == "2880 × 1800")
    }

    @Test func singleImageFileShowsPixelSize() {
        let p = payload(kind: .imageFile, body: .image(
            NSImage(), info: ImageInfo(pixelSize: CGSize(width: 100, height: 50), format: "PNG"),
            bytes: 1, path: "/tmp/x.png"
        ))
        #expect(p.detail == "100 × 50")
    }

    @Test func multiFilesShowTotalSize() {
        let a = FileLine(name: "a.pdf", folder: "~", size: "200 KB", exists: true, icon: NSImage())
        let b = FileLine(name: "b.txt", folder: "~", size: "52 KB", exists: true, icon: NSImage())
        let total = 252 * 1024
        let p = payload(kind: .files, body: .files([a, b], totalBytes: total, count: 2))
        #expect(p.detail == String(format: L10n.s("detail.filesTotal"),
                                  ClipPresentation.sizeString(total)))
    }

    @Test func singleFileShowsItsSize() {
        let a = FileLine(name: "a.pdf", folder: "~", size: "201 KB", exists: true, icon: NSImage())
        let p = payload(kind: .files, body: .files([a], totalBytes: 201 * 1024, count: 1))
        #expect(p.detail == "201 KB")
    }

    @Test func deletedFileShowsNothing() {
        let a = FileLine(name: "gone.png", folder: "~", size: "", exists: false, icon: NSImage())
        let p = payload(kind: .files, body: .files([a], totalBytes: 0, count: 1))
        #expect(p.detail == nil)
    }

    @Test func urlShowsNothing() {
        let p = payload(kind: .url, body: .url("https://example.com"))
        #expect(p.detail == nil)
    }

    @Test func colorShowsSpaceOnlyWhenNotSRGB() {
        let srgb = payload(kind: .color, body: .color(.red, colorspace: "sRGB"))
        #expect(srgb.detail == nil, "sRGB is the norm — nothing worth showing")
        let p3 = payload(kind: .color, body: .color(.red, colorspace: "Display P3"))
        #expect(p3.detail == "Display P3")
    }

    @Test func pdfShowsPageCount() {
        let p = payload(kind: .pdf, body: .pdf(NSImage(), pages: 12, bytes: "312 KB"))
        #expect(p.detail == String(format: L10n.s("detail.pages"), 12))
    }
}

@MainActor
@Suite struct InfoBarTimeTests {

    @Test func timeFormatsFollowSpec() {
        let now = Date()
        #expect(ClipPresentation.infoBarTime(now.addingTimeInterval(-10), now: now) == L10n.s("time.justNow"))
        #expect(ClipPresentation.infoBarTime(now.addingTimeInterval(-12 * 60), now: now) == String(format: L10n.s("time.minutesAgo"), 12))
        // Today with a clock time.
        let today = ClipPresentation.infoBarTime(now.addingTimeInterval(-3 * 3600), now: now)
        #expect(today.hasPrefix(L10n.s("time.today") + " "))
        // Yesterday keeps its clock time too.
        let yday = ClipPresentation.infoBarTime(now.addingTimeInterval(-27 * 3600), now: now)
        #expect(yday.hasPrefix(L10n.s("time.yesterday") + " "))
        // Older this year: date + clock; previous years: full date.
        let oldThisYear = now.addingTimeInterval(-30 * 24 * 3600)
        if Calendar.current.component(.year, from: oldThisYear) == Calendar.current.component(.year, from: now) {
            let shown = ClipPresentation.infoBarTime(oldThisYear, now: now)
            #expect(shown.contains("/") && shown.contains(":"))
        }
        let lastYear = Date(timeIntervalSince1970: now.timeIntervalSince1970 - 400 * 24 * 3600)
        #expect(ClipPresentation.infoBarTime(lastYear, now: now).count == 10, "yyyy/MM/dd")
    }
}
