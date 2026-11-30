import Foundation
import Testing
import MaclipCore

@Suite struct L10nTests {

    @Test func formatSpecifiersResolveToTheirTemplateNotTheKey() {
        // Regression 1: String(localized:) leaked the raw key for values
        // with format specifiers.
        #expect(L10n.s("schema.migration.failed") != "schema.migration.failed")
        #expect(L10n.s("row.image") != "row.image")
        #expect(L10n.s("alert.ok") != "alert.ok")
        #expect(L10n.s("definitely.missing.key") == "definitely.missing.key")

        // Regression 2: merge-conflict leftovers once truncated the strings
        // table — every key must resolve to a real value.
        #expect(L10n.s("paste.notRewritable") != "paste.notRewritable")
        #expect(L10n.s("menu.open") != "menu.open")
    }
}
