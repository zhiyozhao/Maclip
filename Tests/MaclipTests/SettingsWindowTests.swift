import AppKit
import Testing
@testable import Maclip

@MainActor
@Suite struct SettingsWindowTests {
    @Test func everySettingsEntryReusesTheSameWindow() {
        _ = NSApplication.shared
        let dataDir = NSTemporaryDirectory() + "maclip-settings-\(UUID().uuidString)"
        let delegate = AppDelegate(storeDirectory: URL(fileURLWithPath: dataDir))
        delegate.showSettings()
        let first = delegate.settingsWindow
        delegate.showSettings()
        let second = delegate.settingsWindow

        #expect(first != nil)
        #expect(first === second, "Cmd+, and menu must activate one settings window")
        first?.orderOut(nil)
        first?.close()
    }
}
