import AppKit
import Testing
@testable import Maclip

@MainActor
@Suite struct AppNameTests {
    @Test func finderExtensionPreferenceNeverLeaksIntoAppNames() {
        let name = AppInfoCache.applicationName(
            bundle: .main,
            url: URL(fileURLWithPath: "/Applications/Notes.app"),
            dictionary: ["CFBundleDisplayName": "备忘录.app"]
        )
        #expect(name == "备忘录")
        #expect(!name.lowercased().hasSuffix(".app"))
        #expect(AppInfoCache.cleanApplicationName("TextEdit.app") == "TextEdit")
        #expect(AppInfoCache.cleanApplicationName("TextEdit") == "TextEdit")
    }

    @Test func localizedDisplayNamePrecedesBundlePathName() {
        let name = AppInfoCache.applicationName(
            bundle: .main,
            url: URL(fileURLWithPath: "/Applications/Notes.app"),
            dictionary: ["CFBundleName": "Notes.app"]
        )
        #expect(name == "Notes")
    }
}
