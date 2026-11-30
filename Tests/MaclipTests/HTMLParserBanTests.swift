import Foundation
import Testing

/// Text extraction must stay string-level. This test checks the
/// whole source target for HTML/XML parsers, WebKit and NSAttributedString
/// data initializers — any of them can fetch or execute content.
@Suite struct HTMLParserBanTests {

    @Test func sourcesNeverUseSystemHTMLorXMLParsers() throws {
        // Tests/MaclipTests/this-file → package root is three levels up.
        let here = URL(fileURLWithPath: #filePath)
        let root = here.deletingLastPathComponent()  // Tests/MaclipTests
            .deletingLastPathComponent()             // Tests
            .deletingLastPathComponent()             // package root
        let sources = root.appendingPathComponent("Sources")

        // Every API family that parses HTML/RTF/XML or renders web content.
        let banned = [
            "NSAttributedString(data:",
            "NSAttributedString(html:",
            "NSXMLParser",
            "XMLParser(",
            "CFXMLParser",
            "NSXMLReader",
            "libxml",
            "DocumentType.",
            "NSHTMLReader",
            "NSRTFTextDocumentType",
            "WKWebView",
            "import WebKit",
            "WebKit",
            "String(contentsOf: URL",
            "String(contentsOfURL",
        ]

        var violations: [String] = []
        let fm = FileManager.default
        guard let enumerator = fm.enumerator(at: sources, includingPropertiesForKeys: nil) else {
            Issue.record("cannot enumerate Sources/")
            return
        }
        for case let url as URL in enumerator where url.pathExtension == "swift" {
            let contents = try String(contentsOf: url, encoding: .utf8)
            for needle in banned where contents.contains(needle) {
                violations.append("\(url.lastPathComponent): \(needle)")
            }
        }
        #expect(violations.isEmpty, "banned parser APIs found: \(violations)")
    }
}
