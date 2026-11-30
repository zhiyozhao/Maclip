import AppKit
import MaclipCore
import PDFKit

/// Fake-data screenshot mode. Runs the real UI against a
/// seeded, independent data directory — never the system pasteboard and
/// never the user's real history. All content here is invented.
enum DemoMode {

    struct Options {
        var shotPath: String?    // --demo-shot <path.png>: capture window, exit
        var appearance: String?  // --demo-appearance dark|light
        var select: Int?         // --demo-select <row index>
        var query: String?       // --demo-query <text>

        var enabled: Bool { shotPath != nil || appearance != nil || select != nil || query != nil }
    }

    static func options() -> Options {
        let args = CommandLine.arguments
        var o = Options()
        var i = 1
        while i < args.count {
            switch args[i] {
            case "--demo-shot": i += 1; o.shotPath = args[safe: i]
            case "--demo-appearance": i += 1; o.appearance = args[safe: i]
            case "--demo-select": i += 1; o.select = args[safe: i].flatMap(Int.init)
            case "--demo-query": i += 1; o.query = args[safe: i]
            default: break
            }
            i += 1
        }
        return o
    }

    // MARK: - Screenshot capture

    /// Captures the panel window (own window — no screen-recording prompt)
    /// and terminates. The desktop never appears in the shot.
    @MainActor static func captureAndFinish(window: NSWindow, path: String, prepare: (() -> Void)? = nil) {
        func attempt(_ n: Int) {
            let windowID = CGWindowID(window.windowNumber)
            // Deprecated but fine for demo shots: it captures our OWN window
            // without any screen-recording prompt (ScreenCaptureKit would
            // require the permission we explicitly want to avoid here).
            fputs("demo: attempt \(n) windowNumber=\(window.windowNumber) visible=\(window.isVisible) occluded=\(window.occlusionState.contains(.visible))\n", stderr)
            prepare?()
            guard let image = CGWindowListCreateImage(
                .null, .optionIncludingWindow, windowID, [.boundsIgnoreFraming]
            ) else {
                // Heavy previews (long text, PDF) can take a moment to
                // composite — retry briefly before giving up.
                if n < 8 {
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) { attempt(n + 1) }
                } else {
                    fputs("demo: capture failed\n", stderr)
                    exit(1)
                }
                return
            }
            let rep = NSBitmapImageRep(cgImage: image)
            guard let png = rep.representation(using: .png, properties: [:]) else { exit(1) }
            do {
                try png.write(to: URL(fileURLWithPath: path), options: .atomic)
            } catch {
                fputs("demo: write failed: \(error)\n", stderr)
                exit(1)
            }
            NSApp.terminate(nil)
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.6) { attempt(0) }
    }

    /// A deterministic fake wallpaper so the translucent window material has
    /// something neutral to sample — the user's desktop never shows up.
    @MainActor static func showWallpaper() {
        guard let screen = NSScreen.main else { return }
        let w = NSWindow(
            contentRect: screen.frame,
            styleMask: [.borderless],
            backing: .buffered, defer: false
        )
        w.level = NSWindow.Level(rawValue: NSWindow.Level.normal.rawValue - 1)
        w.isOpaque = true
        w.backgroundColor = .clear
        w.contentView = DemoWallpaperView(frame: screen.frame)
        w.ignoresMouseEvents = true
        w.orderFront(nil)
        wallpaper = w
    }

    @MainActor private static var wallpaper: NSWindow?
}

private extension Array {
    subscript(safe index: Int) -> Element? {
        indices.contains(index) ? self[index] : nil
    }
}

private final class DemoWallpaperView: NSView {
    override var isFlipped: Bool { true }
    override func draw(_ dirtyRect: NSRect) {
        let dark = NSApp.effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
        let from = dark ? NSColor(srgbRed: 0.10, green: 0.12, blue: 0.20, alpha: 1)
                        : NSColor(srgbRed: 0.72, green: 0.80, blue: 0.90, alpha: 1)
        let to = dark ? NSColor(srgbRed: 0.18, green: 0.14, blue: 0.24, alpha: 1)
                      : NSColor(srgbRed: 0.88, green: 0.84, blue: 0.90, alpha: 1)
        NSGradient(starting: from, ending: to)?.draw(in: bounds, angle: 35)
    }
}

// MARK: - Fake clipboard content (all invented)

@MainActor
enum DemoFixtures {

    /// Seeds the fake history once per data directory.
    static func seedIfNeeded(store: ClipboardStore, dataDir: URL) {
        guard store.items.isEmpty else { return }
        let filesDir = dataDir.appendingPathComponent("files")
        try? FileManager.default.createDirectory(at: filesDir, withIntermediateDirectories: true)

        let now = Date()
        func at(_ seconds: TimeInterval) -> Date { now.addingTimeInterval(-seconds) }

        let rows: [(bundle: String, date: Date, items: [[(NSPasteboard.PasteboardType, Data)]])] = [
            ("com.apple.dt.Xcode", at(5), [[(.string, Data(codeSnippet.utf8))]]),
            ("com.apple.Safari", at(3 * 60), [[
                (.string, Data("https://developer.apple.com/documentation/appkit/nspasteboard".utf8)),
                (.URL, Data("https://developer.apple.com/documentation/appkit/nspasteboard".utf8)),
            ]]),
            ("com.apple.screenshot.launcher", at(12 * 60), [[(.png, fakeScreenshotPNG())]]),
            ("com.apple.finder", at(25 * 60), fileItems(filesDir: filesDir)),
            ("com.apple.Notes", at(40 * 60), [[(.rtf, meetingNotesRTF())]]),
            ("com.apple.DigitalColorMeter", at(130 * 60), [[
                (.init("com.apple.cocoa.pasteboard.color"), colorData()),
                (.string, Data("#3A7AFE".utf8)),
            ]]),
            ("com.apple.Terminal", at(160 * 60), [[(.string, Data("git log --oneline --graph -n 20".utf8))]]),
            ("com.apple.Preview", at(190 * 60), pdfItems(filesDir: filesDir)),
            ("com.apple.mail", at(26 * 3600), [[(.string, Data(mailBody.utf8))]]),
            ("com.apple.Notes", at(28 * 3600), [[(.string, Data(longText().utf8))]]),
            ("com.apple.Safari", at(2 * 24 * 3600), [[
                (.string, Data("https://github.com/sindresorhus/KeyboardShortcuts".utf8)),
                (.URL, Data("https://github.com/sindresorhus/KeyboardShortcuts".utf8)),
            ]]),
            ("com.apple.mail", at(2 * 24 * 3600 + 3600), [[(.string, Data("示例联系人".utf8))]]),
            ("com.apple.Terminal", at(3 * 24 * 3600), [[(.string, Data(
                "SELECT id, captured_at FROM pasteboard_record ORDER BY captured_at DESC;".utf8
            ))]]),
        ]

        for row in rows {
            let pb = NSPasteboard(name: .init("maclip-demo-\(UUID().uuidString)"))
            pb.clearContents()
            pb.writeObjects(row.items.map { reps in
                let item = NSPasteboardItem()
                for (type, data) in reps { item.setData(data, forType: type) }
                return item
            })
            guard var record = PasteboardCapture.capture(from: pb, sourceHint: row.bundle) else { continue }
            record.capturedAt = row.date
            store.insertRecord(record)
        }
    }

    // MARK: - Pieces

    static let codeSnippet = """
    func makePanel(size: CGSize) -> NSPanel {
        let panel = NSPanel(
            contentRect: NSRect(origin: .zero, size: size),
            styleMask: [.nonactivatingPanel, .titled, .fullSizeContentView],
            backing: .buffered, defer: false
        )
        panel.isFloatingPanel = true
        panel.level = .floating
        panel.titleVisibility = .hidden
        panel.titlebarAppearsTransparent = true
        panel.isMovableByWindowBackground = true
        panel.hidesOnDeactivate = false
        panel.collectionBehavior = [.canJoinAllSpaces, .transient]
        return panel
    }
    """

    static let mailBody = """
    您好，附件是本月的报销单（示例），请查收。如有疑问随时联系我。
    此致
    敬礼！
    """

    static func longText() -> String {
        (1...620).map { "\($0). 示例段落：这是一段用于演示长文本预览效果的文字，包含中文和 English words，用来检查行距、截断与渐隐。" }
            .joined(separator: "\n")
    }

    /// 2880×1800 fake screenshot: gradient desktop with a fake window.
    /// Drawn into an explicit bitmap rep so the pixel size is exact.
    static func fakeScreenshotPNG() -> Data {
        let width = 2880, height = 1800
        guard let rep = NSBitmapImageRep(
            bitmapDataPlanes: nil,
            pixelsWide: width, pixelsHigh: height,
            bitsPerSample: 8, samplesPerPixel: 4,
            hasAlpha: true, isPlanar: false,
            colorSpaceName: .deviceRGB,
            bytesPerRow: 0, bitsPerPixel: 0
        ) else { return Data() }
        rep.size = NSSize(width: width, height: height)
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
        let size = NSSize(width: width, height: height)
        NSGradient(
            starting: NSColor(srgbRed: 0.55, green: 0.65, blue: 0.85, alpha: 1),
            ending: NSColor(srgbRed: 0.85, green: 0.75, blue: 0.85, alpha: 1)
        )?.draw(in: NSRect(origin: .zero, size: size), angle: 45)
        NSColor(srgbRed: 0.97, green: 0.97, blue: 0.98, alpha: 1).setFill()
        NSBezierPath(roundedRect: NSRect(x: 500, y: 350, width: 1880, height: 1100), xRadius: 24, yRadius: 24).fill()
        NSColor(srgbRed: 0.85, green: 0.87, blue: 0.90, alpha: 1).setFill()
        NSBezierPath(roundedRect: NSRect(x: 560, y: 1180, width: 1760, height: 200), xRadius: 12, yRadius: 12).fill()
        NSColor(srgbRed: 0.35, green: 0.55, blue: 0.95, alpha: 1).setFill()
        NSBezierPath(roundedRect: NSRect(x: 560, y: 500, width: 800, height: 600), xRadius: 12, yRadius: 12).fill()
        NSGraphicsContext.restoreGraphicsState()
        return rep.representation(using: .png, properties: [:]) ?? Data()
    }

    static func meetingNotesRTF() -> Data {
        // Hand-written RTF literal with \\uN? escapes for non-ASCII — the
        // fixture never goes through attributed-string APIs and must not
        // mojibake (产品 2026-11-17).
        func esc(_ s: String) -> String {
            s.unicodeScalars.map { scalar in
                scalar.isASCII ? String(Character(scalar)) : "\\u\(Int(scalar.value))?"
            }.joined()
        }
        let body = [
            esc("周会纪要（示例）"),
            "",
            esc("1. 搜索面板改版进入实现阶段，方向 A 分栏布局。"),
            esc("2. 剪贴板数据模型切换到多表示记录。"),
            esc("3. 下周出第一版截图并验收。"),
        ].joined(separator: "\\par\n")
        return Data("{\\rtf1\\ansi\\deff0 {\\fonttbl{\\f0 Helvetica;}}\n\\f0\\fs24 \(body)\n\\par}".utf8)
    }

    static func colorData() -> Data {
        let color = NSColor(srgbRed: 0x3A / 255.0, green: 0x7A / 255.0, blue: 0xFE / 255.0, alpha: 1)
        return (try? NSKeyedArchiver.archivedData(withRootObject: color, requiringSecureCoding: false)) ?? Data()
    }

    /// Three fake office documents in the data dir (design's 报价单 example).
    static func fileItems(filesDir: URL) -> [[(NSPasteboard.PasteboardType, Data)]] {
        let files: [(String, Int)] = [
            ("报价单-2026Q4-最终版.pdf", 200_704),
            ("报价单-2026Q4-附表.xlsx", 49_152),
            ("说明.txt", 2_048),
        ]
        return files.map { name, size in
            let url = filesDir.appendingPathComponent(name)
            if !FileManager.default.fileExists(atPath: url.path) {
                try? Data(count: size).write(to: url)
            }
            return [(.fileURL, Data(url.absoluteString.utf8))]
        }
    }

    /// Two-page fake invoice PDF plus its file URL, so the row shows the
    /// file name and the preview shows the rendered page.
    static func pdfItems(filesDir: URL) -> [[(NSPasteboard.PasteboardType, Data)]] {
        let pdfURL = filesDir.appendingPathComponent("示例发票-2026-11.pdf")
        let doc = PDFDocument()
        for i in 0..<2 {
            let page = PDFPage(image: invoiceImage(page: i + 1)) ?? PDFPage()
            doc.insert(page, at: i)
        }
        let data = doc.dataRepresentation() ?? Data()
        try? data.write(to: pdfURL)
        return [[
            (.pdf, data),
            (.fileURL, Data(pdfURL.absoluteString.utf8)),
        ]]
    }

    private static func invoiceImage(page: Int) -> NSImage {
        let size = NSSize(width: 620, height: 800)
        let img = NSImage(size: size)
        img.lockFocus()
        NSColor.white.setFill()
        NSRect(origin: .zero, size: size).fill()
        NSColor(white: 0.15, alpha: 1).setFill()
        NSBezierPath(rect: NSRect(x: 60, y: 660, width: 180, height: 22)).fill()
        NSColor(srgbRed: 0.95, green: 0.55, blue: 0.55, alpha: 1).setFill()
        NSBezierPath(rect: NSRect(x: 480, y: 660, width: 80, height: 80)).fill()
        NSColor(white: 0.75, alpha: 1).setFill()
        for i in 0..<14 {
            NSBezierPath(rect: NSRect(x: 60, y: 610 - i * 36, width: i % 3 == 2 ? 300 : 480, height: 12)).fill()
        }
        let attrs: [NSAttributedString.Key: Any] = [.font: NSFont.systemFont(ofSize: 11), .foregroundColor: NSColor(white: 0.5, alpha: 1)]
        ("示例发票 · 第 \(page) 页" as NSString).draw(at: NSPoint(x: 60, y: 40), withAttributes: attrs)
        img.unlockFocus()
        return img
    }
}
