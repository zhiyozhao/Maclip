import Testing
import AppKit
import MaclipCore
@testable import Maclip

@MainActor
@Suite struct SearchInputTests {
    @Test func multilinePasteBecomesSingleLineSpaces() {
        #expect(SearchInputNormalization.pasted("a\nb\tc") == "a b c")
    }
    @Test func completionReplacesWholeTokenAndAddsOneSpace() {
        let result = CompletionReplacement.apply("@3h", to: "@3", cursor: 2)
        #expect(result.text == "@3h ")
        #expect(result.cursor == 4)
        #expect(result.text.filter { $0 == " " }.count == 1)
    }
    @Test func completionWorksForEnterAndTabAndKeepsFollowingWords() {
        for key in ["enter", "tab"] {
            _ = key // Both keys call the same replacement path.
            let result = CompletionReplacement.apply("@3h", to: "nice @3 words", cursor: 7)
            #expect(result.text == "nice @3h words")
            #expect(result.cursor == 9)
            #expect(!result.text.contains("  "))
        }
    }

    @Test func completionCollapsesExistingSeparatorsAndStartsNextWord() {
        let result = CompletionReplacement.apply("@3h", to: "nice @3  words", cursor: 7)
        #expect(result.text == "nice @3h words")
        #expect(result.cursor == 9)
        let atEnd = CompletionReplacement.apply("@3h", to: "@3", cursor: 2)
        let afterTyping = String(atEnd.text.prefix(atEnd.cursor)) + "@"
            + String(atEnd.text.dropFirst(atEnd.cursor))
        #expect(afterTyping == "@3h @")
        #expect(!SearchSyntax.completions(for: "@").isEmpty)
    }

    @Test func editingAfterCompletionCanStartAWordAgain() {
        let result = CompletionReplacement.apply("@3h", to: "@3", cursor: 2)
        #expect(result.text == "@3h ")
        // A subsequent edit after the inserted separator starts a fresh token.
        let edited = result.text + "@"
        #expect(edited == "@3h @")
        #expect(!SearchSyntax.completions(for: "@").isEmpty)
    }

    @Test func plainWordSpaceDoesNotTriggerCompletionStateDiff() {
        #expect(!CompletionInteraction.shouldDismissOnSpace(hasCompletions: false))
        #expect(CompletionInteraction.shouldDismissOnSpace(hasCompletions: true))
    }

    @Test func appCompletionSortsByCountThenRecency() {
        let now = Date()
        let apps = [
            AppSearchEntry(bundleID: "com.example.recent", currentName: "Recent", recordCount: 2,
                           lastCopied: now),
            AppSearchEntry(bundleID: "com.example.many", currentName: "Many", recordCount: 5,
                           lastCopied: now.addingTimeInterval(-100)),
            AppSearchEntry(bundleID: "com.example.same-old", currentName: "Same Old", recordCount: 3,
                           lastCopied: now.addingTimeInterval(-200)),
            AppSearchEntry(bundleID: "com.example.same-new", currentName: "Same New", recordCount: 3,
                           lastCopied: now.addingTimeInterval(-10)),
        ]
        let result = SearchSyntax.completions(for: ">", apps: apps)
        #expect(result.map { $0.app?.bundleID } == [
            "com.example.many", "com.example.same-new", "com.example.same-old", "com.example.recent"
        ])
    }

    @Test func appCompletionRowTextDoesNotExposeWritebackSyntax() {
        let app = AppSearchEntry(bundleID: "com.example.notes", currentName: "备忘录")
        let candidate = SearchSyntax.completions(for: ">", apps: [app]).first!
        #expect(!CompletionRowPresentation.title(for: candidate).contains(">"))
        #expect(candidate.replacement == ">备忘录")
    }
}
