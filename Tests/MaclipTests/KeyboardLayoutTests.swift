import Testing
@testable import Maclip

// TIS calls are confined to the main actor here, matching production.
@MainActor
@Suite struct KeyboardLayoutTests {

    @Test func vResolvesToAPlausibleKeyCode() {
        // Whatever the current layout is, "v" must resolve to a real virtual
        // key code — this is what the simulated ⌘V posts.
        let code = KeyboardLayout.keyCode(for: "v")
        #expect(code != nil)
        if let code {
            #expect(code < 128)
        }
    }

    @Test func resolutionIsLayoutBasedNotHardcoded() {
        // Sanity: two different characters must resolve to two different
        // keys (this is what breaks with a hard-coded 0x09).
        let v = KeyboardLayout.keyCode(for: "v")
        let a = KeyboardLayout.keyCode(for: "a")
        #expect(v != nil && a != nil)
        #expect(v != a)
    }
}
