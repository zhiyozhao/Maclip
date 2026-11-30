import AppKit
import Foundation
import MaclipCore
import SQLite3
import Testing
@testable import Maclip

@MainActor
@Suite struct ImageMigrationReproTests {

    private func previewOf(_ record: PasteboardRecord, id: Int64) async -> PreviewBody {
        let item = ClipboardItem(record: record, id: id)
        return await PreviewLoader.load(record: record, projection: item)
    }

    private func makeRecord(_ items: [PasteboardItem], kind: PasteboardRecord.Kind) -> PasteboardRecord {
        PasteboardRecord(
            capturedAt: Date(), changeCount: nil,
            sourceBundleID: "com.example.app", sourceMarker: nil,
            flags: [:], recordHash: UUID().uuidString,
            kind: kind, previewText: nil, searchText: "", totalBytes: 0, items: items
        )
    }

    @Test func imageFileWithMissingPathShowsSomethingVisible() async throws {
        // A copied .png FILE whose path no longer exists must not render
        // as an empty picture (用户反馈: 图片显示不出来).
        let record = makeRecord([
            PasteboardItem(ordinal: 0, representations: [
                PasteboardRepresentation(ordinal: 0, uti: "public.file-url",
                                         byteCount: 30, sha256: "x",
                                         storage: .stored(Data("file:///nonexistent/pic.png".utf8))),
            ]),
        ], kind: .file)
        let body = await previewOf(record, id: 9001)
        guard case .files(let lines, _, _) = body else {
            Issue.record("expected the moved-or-deleted file row, got \(body)")
            return
        }
        #expect(lines.first?.exists == false, "row must say the file is gone, not show an empty picture")
    }

    @Test func inlineImageRecordShowsIt() async throws {
        let png = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 4, pixelsHigh: 4,
                                   bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true,
                                   isPlanar: false, colorSpaceName: .deviceRGB,
                                   bytesPerRow: 0, bitsPerPixel: 0)!
            .representation(using: .png, properties: [:])!
        let record = makeRecord([
            PasteboardItem(ordinal: 0, representations: [
                PasteboardRepresentation(ordinal: 0, uti: "public.png",
                                         byteCount: png.count, sha256: "y",
                                         storage: .stored(png)),
            ]),
        ], kind: .image)
        let body = await previewOf(record, id: 9002)
        guard case .image(let img, _, _, _) = body else {
            Issue.record("expected image, got \(body)")
            return
        }
        #expect(img.size.width > 0)
    }


    @Test func legacyImageMigratesAndDisplaysInPreview() async throws {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("maclip-img-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        var db: OpaquePointer?
        sqlite3_open(dir.appendingPathComponent("clipboard.db").path, &db)
        sqlite3_exec(db, """
            CREATE TABLE clipboard_history (
                id INTEGER PRIMARY KEY AUTOINCREMENT,
                timestamp REAL NOT NULL,
                type TEXT NOT NULL,
                text_content TEXT,
                image_blob BLOB,
                file_paths TEXT,
                app_source TEXT,
                content_hash TEXT NOT NULL,
                pinyin_full TEXT
            );
            """, nil, nil, nil)
        // a real 200KB-ish PNG
        let img = NSImage(size: NSSize(width: 400, height: 300))
        img.lockFocus()
        NSColor.red.setFill()
        NSRect(x: 0, y: 0, width: 400, height: 300).fill()
        img.unlockFocus()
        let png = img.tiffRepresentation.flatMap { NSBitmapImageRep(data: $0) }?
            .representation(using: .png, properties: [:]) ?? Data()
        var stmt: OpaquePointer?
        sqlite3_prepare_v2(db, """
            INSERT INTO clipboard_history (timestamp, type, image_blob, app_source, content_hash)
            VALUES (1700000000, 'image', ?, 'com.example.app', 'legacy-img');
            """, -1, &stmt, nil)
        png.withUnsafeBytes { ptr in
            _ = sqlite3_bind_blob(stmt, 1, ptr.baseAddress, Int32(png.count),
                                  unsafeBitCast(-1, to: sqlite3_destructor_type.self))
        }
        sqlite3_step(stmt)
        sqlite3_finalize(stmt)
        sqlite3_close(db)

        let store = ClipboardStore(directory: dir)
        let item = try #require(store.items.first, "migrated image record must load")
        #expect(item.type == .image)

        // metadata-only sanity
        let record = try #require(store.loadRecord(id: item.id))
        let rep = try #require(record.items.flatMap(\.representations).first { PasteboardProjection.isImageUTI($0.uti) })
        #expect(rep.byteCount == png.count)

        let body = await PreviewLoader.load(record: record, projection: item)
        guard case .image(let nsimg, let info, _, _) = body else {
            Issue.record("expected image body, got \(body)")
            return
        }
        #expect(nsimg.size.width > 0, "preview must decode the image")
        #expect(info != nil, "image metadata must be available")
    }
}
