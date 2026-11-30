import Foundation
import Testing
@testable import Maclip

@Suite struct TestIsolationTests {
    @Test func openingDefaultStoreFatallyFailsBeforeDatabaseAccess() async {
        let result = await #expect(processExitsWith: .failure, observing: [\.standardErrorContent]) {
            await MainActor.run { _ = ClipboardStore() }
        }
        guard let result else { Issue.record("expected the default store guard to terminate") ; return }
        #expect(String(decoding: result.standardErrorContent, as: UTF8.self)
            .contains("Maclip tests must never open"))
    }

    @Test func explicitUserStoreAlsoFatallyFails() async {
        let result = await #expect(processExitsWith: .failure, observing: [\.standardErrorContent]) {
            let directory = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)
                .first!.appendingPathComponent("MacClip")
            await MainActor.run { _ = ClipboardStore(directory: directory) }
        }
        guard let result else { Issue.record("expected the explicit user store guard to terminate") ; return }
        #expect(String(decoding: result.standardErrorContent, as: UTF8.self)
            .contains("Maclip tests must never open"))
    }

    @MainActor @Test func testsUseIndependentDefaultsSuite() {
        #expect(ClipboardStore.isTestProcess)
        #expect(AppPreferences.defaults !== UserDefaults.standard)
        #expect(AppPreferences.testSuiteName.hasPrefix("com.zhiyozhao.maclip.tests."))
        let key = "isolation-\(UUID().uuidString)"
        AppPreferences.defaults.set("isolated", forKey: key)
        #expect(UserDefaults(suiteName: AppPreferences.testSuiteName)?.string(forKey: key) == "isolated")
        #expect(UserDefaults.standard.object(forKey: key) == nil)
        AppPreferences.defaults.removeObject(forKey: key)
    }

    @Test func userStorePathIsRejectedByTestGuard() {
        let userStore = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)
            .first!.appendingPathComponent("MacClip")
        #expect(ClipboardStore.isProtectedUserStore(userStore))
        #expect(ClipboardStore.isProtectedUserStore(userStore.appendingPathComponent("nested")))
        #expect(!ClipboardStore.isProtectedUserStore(URL(fileURLWithPath: NSTemporaryDirectory())))
        #expect(ClipboardStore.isTemporaryTestStore(URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("isolated")))
        #expect(!ClipboardStore.isTemporaryTestStore(userStore))
    }
}
