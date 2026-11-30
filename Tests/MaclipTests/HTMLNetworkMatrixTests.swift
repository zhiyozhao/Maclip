import AppKit
import Foundation
import MaclipCore
import Testing
@testable import Maclip

/// 验收 10.8 #1: every HTML loading vector must produce ZERO network
/// requests — in BOTH stages: capture-time text extraction and preview.
@Suite struct HTMLNetworkMatrixTests {

    /// Loopback TCP listener: any fetch lands here.
    final class Listener {
        private var fd: Int32 = -1
        private(set) var port: UInt16 = 0
        init() throws {
            fd = socket(AF_INET, SOCK_STREAM, 0)
            var yes: Int32 = 1
            _ = setsockopt(fd, SOL_SOCKET, SO_REUSEADDR, &yes, socklen_t(MemoryLayout<Int32>.size))
            _ = fcntl(fd, F_SETFL, O_NONBLOCK)
            var addr = sockaddr_in(sin_len: UInt8(MemoryLayout<sockaddr_in>.size),
                                   sin_family: sa_family_t(AF_INET), sin_port: 0,
                                   sin_addr: in_addr(s_addr: inet_addr("127.0.0.1")),
                                   sin_zero: (0, 0, 0, 0, 0, 0, 0, 0))
            let ok = withUnsafePointer(to: &addr) {
                $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { bind(fd, $0, socklen_t(MemoryLayout<sockaddr_in>.size)) }
            }
            _ = ok
            _ = listen(fd, 16)
            var len = socklen_t(MemoryLayout<sockaddr_in>.size)
            _ = withUnsafeMutablePointer(to: &addr) {
                $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { getsockname(fd, $0, &len) }
            }
            port = UInt16(bigEndian: addr.sin_port)
        }
        var pendingConnections: Int {
            var n = 0
            while true {
                var addr = sockaddr_in()
                var len = socklen_t(MemoryLayout<sockaddr_in>.size)
                let c = withUnsafeMutablePointer(to: &addr) {
                    $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { accept(fd, $0, &len) }
                }
                if c >= 0 { Darwin.close(c); n += 1 } else { break }
            }
            return n
        }
        func close() { if fd >= 0 { Darwin.close(fd); fd = -1 } }
    }

    /// Every known way HTML/CSS/SVG can trigger a load.
    private func trackingHTML(port: UInt16) -> String {
        let u = "http://127.0.0.1:\(port)"
        return """
        <html><head>
        <meta http-equiv="refresh" content="0;url=\(u)/meta-refresh">
        <base href="\(u)/base/">
        <link rel="preload" href="\(u)/preload.woff2" as="font">
        <link rel="stylesheet" href="\(u)/style.css">
        <style>
        @font-face { font-family: x; src: url('\(u)/font.woff2'); }
        .a { background-image: url("\(u)/css-url.png"); }
        .b { background-image: image-set('\(u)/image-set.png' 1x); }
        .c { background-image: u\\72l(\(u)/css-escape.png); }
        .d { background-image: &#117;rl(\(u)/entity-url.png); }
        @import url("\(u)/import.css");
        </style>
        <script src="\(u)/script.js"></script>
        </head>
        <body background="\(u)/body-bg.png">
        <img src="\(u)/img-src.png" srcset="\(u)/img-srcset-1.png 1x, \(u)/img-srcset-2.png 2x">
        <picture><source srcset="\(u)/picture-source.png"><img src="\(u)/picture-img.png"></picture>
        <svg><image href="\(u)/svg-image-href.png" xlink:href="\(u)/svg-xlink.png"></svg>
        <iframe src="\(u)/iframe"></iframe>
        <object data="\(u)/object"></object>
        <embed src="\(u)/embed">
        <video poster="\(u)/poster.png"><source src="\(u)/video.mp4"></video>
        <audio src="\(u)/audio.mp3"></audio>
        <table background="\(u)/table-bg.png"><tr><td>row</td></tr></table>
        <input type="image" src="\(u)/input.png">
        <form action="\(u)/form"></form>
        <a href="\(u)/anchor">link text</a>
        <p>visible text</p>
        </body></html>
        """
    }

    @Test func captureStageNeverFetches() throws {
        let server = try Listener()
        defer { server.close() }
        let html = Data(trackingHTML(port: server.port).utf8)

        let item = PasteboardItem(ordinal: 0, representations: [
            PasteboardRepresentation(ordinal: 0, uti: "public.html", byteCount: html.count,
                                     sha256: "x", storage: .stored(html)),
        ])
        // Capture-side search projection (HTML is never parsed).
        _ = PasteboardProjection.plainText(of: [item])
        _ = PasteboardProjection.contentFlags(of: [item])
        #expect(server.pendingConnections == 0, "capture must never touch the network")
    }

    @Test func previewStageNeverFetches() async throws {
        let server = try Listener()
        defer { server.close() }
        let html = Data(trackingHTML(port: server.port).utf8)

        let record = PasteboardRecord(
            capturedAt: Date(), changeCount: nil,
            sourceBundleID: "com.example.app", sourceMarker: nil,
            flags: [:], recordHash: "matrix-preview",
            kind: .text, previewText: nil, searchText: "", totalBytes: html.count,
            items: [PasteboardItem(ordinal: 0, representations: [
                PasteboardRepresentation(ordinal: 0, uti: "public.html", byteCount: html.count,
                                         sha256: "x", storage: .stored(html)),
            ])]
        )
        let item = ClipboardItem(record: record, id: 1)
        _ = await PreviewLoader.load(record: record, projection: item)
        #expect(server.pendingConnections == 0, "preview must never touch the network")
    }

    @Test func writeBackStageNeverFetches() throws {
        // Returning the raw bytes to the pasteboard is pure data movement —
        // no parsing, no rendering, no requests.
        let server = try Listener()
        defer { server.close() }
        let html = Data(trackingHTML(port: server.port).utf8)

        let record = PasteboardRecord(
            capturedAt: Date(), changeCount: nil,
            sourceBundleID: "com.example.app", sourceMarker: nil,
            flags: [:], recordHash: "matrix-writeback",
            kind: .text, previewText: "t", searchText: "t", totalBytes: html.count,
            items: [PasteboardItem(ordinal: 0, representations: [
                PasteboardRepresentation(
                    ordinal: 0, uti: "public.html", byteCount: html.count,
                    sha256: "x", storage: .stored(html)
                ),
            ])]
        )
        let pb = NSPasteboard(name: .init("maclip-matrix-writeback-\(UUID().uuidString)"))
        _ = PasteboardWriter.write(record, to: pb)
        #expect(server.pendingConnections == 0, "write-back must never touch the network")
        // …and the raw bytes still round-trip untouched.
        #expect(pb.data(forType: .html) == html)
    }
}

// MARK: - Never-parsed bodies (用户决定 2026-11-17)

@MainActor
@Suite struct NeverParsedBodyTests {

    private func htmlOnlyRecord(_ html: Data) -> (PasteboardRecord, ClipboardItem) {
        let record = PasteboardRecord(
            capturedAt: Date(), changeCount: nil,
            sourceBundleID: "com.example.app", sourceMarker: nil,
            flags: [:], recordHash: "html-only",
            kind: .text, previewText: nil, searchText: "", totalBytes: html.count,
            items: [PasteboardItem(ordinal: 0, representations: [
                PasteboardRepresentation(ordinal: 0, uti: "public.html", byteCount: html.count,
                                         sha256: "x", storage: .stored(html)),
            ])]
        )
        return (record, ClipboardItem(record: record, id: 1))
    }

    @Test func htmlOnlyRecordShowsTypeLabelAndHasNoSearchableBody() async throws {
        let html = Data("<html><body><p>secret body text</p></body></html>".utf8)
        let (record, item) = htmlOnlyRecord(html)

        // Preview: the type label — the body is never parsed.
        let body = await PreviewLoader.load(record: record, projection: item)
        guard case .typeOnly(let name, let bytes) = body else {
            Issue.record("expected typeOnly preview, got \(body)")
            return
        }
        #expect(name.contains("HTML"))
        #expect(bytes == html.count)

        // Search: the body contributes nothing…
        #expect(item.searchableText.isEmpty)
        #expect(!item.searchableText.contains("secret"))
        // …but the record is still findable by type and source app.
        #expect(item.contentFlags.contains(.plain), "type v2 categorizes HTML-only as text without parsing its body")
        #expect(item.appSource == "com.example.app")
    }

    @Test func rtfOnlyRecordShowsItsTypeLabel() async throws {
        let rtf = Data("{\\rtf1 secret body}".utf8)
        let record = PasteboardRecord(
            capturedAt: Date(), changeCount: nil,
            sourceBundleID: "com.example.app", sourceMarker: nil,
            flags: [:], recordHash: "rtf-only",
            kind: .text, previewText: nil, searchText: "", totalBytes: rtf.count,
            items: [PasteboardItem(ordinal: 0, representations: [
                PasteboardRepresentation(ordinal: 0, uti: "public.rtf", byteCount: rtf.count,
                                         sha256: "x", storage: .stored(rtf)),
            ])]
        )
        let item = ClipboardItem(record: record, id: 2)
        let body = await PreviewLoader.load(record: record, projection: item)
        guard case .typeOnly(let name, _) = body else {
            Issue.record("expected typeOnly preview, got \(body)")
            return
        }
        #expect(name.contains("RTF"))
    }

    @Test func recordWithPlainTextUsesIt() async throws {
        let plain = Data("visible plain text".utf8)
        let html = Data("<p>ignored</p>".utf8)
        let record = PasteboardRecord(
            capturedAt: Date(), changeCount: nil,
            sourceBundleID: "com.example.app", sourceMarker: nil,
            flags: [:], recordHash: "mixed",
            kind: .text, previewText: "visible plain text", searchText: "visible plain text",
            totalBytes: plain.count + html.count,
            items: [PasteboardItem(ordinal: 0, representations: [
                PasteboardRepresentation(ordinal: 0, uti: "public.utf8-plain-text", byteCount: plain.count,
                                         sha256: "a", storage: .stored(plain)),
                PasteboardRepresentation(ordinal: 1, uti: "public.html", byteCount: html.count,
                                         sha256: "b", storage: .stored(html)),
            ])]
        )
        let item = ClipboardItem(record: record, id: 3)
        let body = await PreviewLoader.load(record: record, projection: item)
        guard case .text(let text, _) = body else {
            Issue.record("expected plain text preview, got \(body)")
            return
        }
        #expect(text == "visible plain text")
    }

    @Test func hugeHTMLCapturesInstantlyWithoutParsing() throws {
        // 50 MB of nested markup: no parsing means no stall — capture just
        // stores the bytes and keeps the body out of search.
        var html = String(repeating: "<div>", count: 200_000)
        html += "deep text"
        html += String(repeating: "</div>", count: 200_000)
        while html.utf8.count < 49 * 1024 * 1024 {
            html += "<p>padding filler content</p>"
        }
        let data = Data(html.utf8)

        let pb = NSPasteboard(name: .init("maclip-torture-\(UUID().uuidString)"))
        pb.clearContents()
        pb.writeObjects([{
            let item = NSPasteboardItem()
            item.setData(data, forType: .html)
            return item
        }()])

        let start = Date()
        let record = try #require(PasteboardCapture.capture(from: pb, sourceHint: nil))
        let elapsed = Date().timeIntervalSince(start)
        #expect(elapsed < 2.0, "capture must not parse (was \(elapsed)s)")
        #expect(record.searchText.isEmpty, "unparsed body must not enter search text")
        let rep = try #require(record.items[0].representations.first { $0.uti == "public.html" })
        #expect(rep.readData()?.count == data.count, "raw bytes retained in full")
    }
}
