import Testing
@testable import Maclip

@Suite struct AccessibilityPermissionTests {
    @Test func startupPromptsOnlyWhenAutoPasteNeedsIt() {
        #expect(AccessibilityPermission.shouldPrompt(autoPasteEnabled: true,
                                                      trusted: false,
                                                      deferredThisLaunch: false))
        #expect(!AccessibilityPermission.shouldPrompt(autoPasteEnabled: false,
                                                       trusted: false,
                                                       deferredThisLaunch: false))
        #expect(!AccessibilityPermission.shouldPrompt(autoPasteEnabled: true,
                                                       trusted: true,
                                                       deferredThisLaunch: false))
        #expect(!AccessibilityPermission.shouldPrompt(autoPasteEnabled: true,
                                                       trusted: false,
                                                       deferredThisLaunch: true))
    }
}
