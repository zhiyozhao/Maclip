import AppKit
import Testing
@testable import Maclip

@Suite struct PasteboardAccessTests {

    @Test func denyAlwaysHintsEvenIfAReadSucceeded() {
        guard #available(macOS 15.4, *) else { return }
        #expect(PasteboardAccess.needsHint(behavior: .alwaysDeny, readable: true))
        #expect(PasteboardAccess.needsHint(behavior: .alwaysDeny, readable: false))
    }

    @Test func allowAlwaysNeverHints() {
        guard #available(macOS 15.4, *) else { return }
        #expect(!PasteboardAccess.needsHint(behavior: .alwaysAllow, readable: true))
        // Empty pasteboard is not a permission problem.
        #expect(!PasteboardAccess.needsHint(behavior: .alwaysAllow, readable: false))
    }

    @Test func gatedPoliciesHintOnlyWhenUnreadable() {
        guard #available(macOS 15.4, *) else { return }
        #expect(PasteboardAccess.needsHint(behavior: .ask, readable: false))
        #expect(!PasteboardAccess.needsHint(behavior: .ask, readable: true))
        #expect(PasteboardAccess.needsHint(behavior: .default, readable: false))
        #expect(!PasteboardAccess.needsHint(behavior: .default, readable: true))
    }
}

// MARK: - Review fix: an empty pasteboard is readable (M6)

@Suite struct EmptyPasteboardAccessTests {

    @Test func emptyPasteboardIsNotAnAccessProblem() {
        guard #available(macOS 15.4, *) else { return }
        // Read succeeded (empty array) → readable → never hint.
        let readable = PasteboardAccess.isReadable(probeTypes: [])
        #expect(!PasteboardAccess.needsHint(behavior: .default, readable: readable))
        #expect(!PasteboardAccess.needsHint(behavior: .ask, readable: readable))
    }

    @Test func deniedReadIsAnAccessProblem() {
        guard #available(macOS 15.4, *) else { return }
        // nil types = the read itself failed (access gated/denied).
        let readable = PasteboardAccess.isReadable(probeTypes: nil)
        #expect(PasteboardAccess.needsHint(behavior: .default, readable: readable))
        #expect(PasteboardAccess.needsHint(behavior: .ask, readable: readable))
    }

    @Test func denyAlwaysHintsRegardlessOfRead() {
        guard #available(macOS 15.4, *) else { return }
        #expect(PasteboardAccess.needsHint(behavior: .alwaysDeny, readable: true))
        #expect(!PasteboardAccess.needsHint(behavior: .alwaysAllow, readable: false))
    }
}
