import AppKit
import Testing
@testable import Maclip

@MainActor
@Suite struct HighlightPresentationTests {
    @Test func rowTitleKeepsFirstMeaningfulLineAndCollapsesWhitespace() {
        #expect(ClipPresentation.firstLine("\n\r\n\t  first\t\tpart  \nsecond") == "first part second")
        #expect(ClipPresentation.firstLine("  one\n two") == "one two")
    }

    @Test func crlfRowsStaySingleLineWithAndWithoutHighlight() {
        let source = "\r\n\t  first\r\n\r\n second\t\t record  "
        for query in ["", "record"] {
            let shown = SearchTitleReveal.title(ClipPresentation.firstLine(source), query: query,
                                               availableWidth: 1000)
            #expect(shown == "first second record")
            #expect(!shown.contains(where: { $0.isNewline }))
        }
    }

    @Test func lateHitRevealStartsNearTheMatch() {
        let title = String(repeating: "prefix ", count: 10) + "record 0"
        let shown = SearchTitleReveal.title(title, query: "record")
        #expect(shown.contains("record"))
        #expect(shown.hasPrefix("…"))
    }

    @Test func longCollapsedRowRendersOffMainAndKeepsLateMatchVisible() async {
        let title = String(repeating: "prefix ", count: 10_000) + "record suffix"
        let rendered = await Task.detached { RowTitleHighlight.render(title: title, query: "record") }.value
        let shown = String(rendered.characters)
        #expect(shown.hasPrefix("…"))
        #expect(shown.contains("record"))
        #expect(shown.count <= 256)
    }

    @Test func revealMeasuresWideCharactersAndPreservesComposedText() {
        let title = String(repeating: "汉字👨‍👩‍👧‍👦", count: 12) + "record suffix"
        let shown = SearchTitleReveal.title(title, query: "record", availableWidth: 204)
        #expect(shown.hasPrefix("…"))
        #expect(shown.contains("record"))
        #expect(!shown.contains("\u{FFFD}"))
        let throughHit = String(shown[..<shown.range(of: "record")!.upperBound])
        let width = (throughHit as NSString).size(withAttributes: [
            .font: NSFont.systemFont(ofSize: 13, weight: .semibold)
        ]).width
        #expect(width < 204)
        #expect(SearchTitleReveal.title("short record", query: "record") == "short record")
    }

    @Test func highlightAndNormalTextMeetContrastInBothAppearances() throws {
        func luminance(_ rgb: [CGFloat]) -> CGFloat {
            let linear = rgb.map { $0 <= 0.04045 ? $0 / 12.92 : pow(($0 + 0.055) / 1.055, 2.4) }
            return linear[0] * 0.2126 + linear[1] * 0.7152 + linear[2] * 0.0722
        }
        func contrast(_ a: [CGFloat], _ b: [CGFloat]) -> CGFloat {
            let x = luminance(a), y = luminance(b)
            return (max(x, y) + 0.05) / (min(x, y) + 0.05)
        }
        for dark in [false, true] {
            let appearance = try #require(NSAppearance(named: dark ? .darkAqua : .aqua))
            var orange: [CGFloat] = []
            var label: [CGFloat] = []
            appearance.performAsCurrentDrawingAppearance {
                let hit = SearchHighlightColor.orange.usingColorSpace(.sRGB)!
                let normal = NSColor.labelColor.usingColorSpace(.sRGB)!
                orange = [hit.redComponent, hit.greenComponent, hit.blueComponent]
                label = [normal.redComponent, normal.greenComponent, normal.blueComponent]
            }
            // Conservative material samples for regular rows, selected rows,
            // and preview, converted from the screenshots' ICC profile to sRGB.
            let backgrounds: [[CGFloat]] = dark
                ? [[46, 45, 45], [45, 71, 108], [43, 42, 42]]
                : [[237, 236, 236], [201, 216, 240], [255, 255, 255]]
            for background in backgrounds {
                let rgb = background.map { $0 / 255 }
                #expect(contrast(orange, rgb) >= 4.5)
                #expect(contrast(label, rgb) >= 4.5)
            }
            #expect(SearchHighlightColor.selectionBackground(dark: dark).alphaComponent <= 0.30)
        }
    }
}
