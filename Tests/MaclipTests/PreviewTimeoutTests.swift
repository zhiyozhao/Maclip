import Foundation
import Testing
@testable import Maclip

/// 验收 10.3 #3: the preview timeout must fire PROMPTLY (the old
/// task-group version waited for the un-cancellable synchronous work to
/// finish) and late results must be discarded.
@Suite struct PreviewTimeoutTests {

    @Test func slowWorkTimesOutPromptly() async {
        let start = Date()
        let result: Int? = await PreviewLoader.background(timeout: 0.2) {
            Thread.sleep(forTimeInterval: 10.0)  // synchronous, un-cancellable
            return 42
        }
        let elapsed = Date().timeIntervalSince(start)
        #expect(result == nil, "timeout must win")
        // Huge separation from the 10s work time (the old implementation
        // waited for the work); loose enough for a loaded machine.
        #expect(elapsed < 5.0, "must return at the timeout, not after the work (was \(elapsed)s)")
    }

    @Test func lateResultsAreDiscarded() async {
        // The work finishes AFTER the timeout — its result must be dropped.
        let result: Int? = await PreviewLoader.background(timeout: 0.05) {
            Thread.sleep(forTimeInterval: 0.4)
            return 42
        }
        #expect(result == nil)
    }

    @Test func fastWorkStillWins() async {
        let result: Int? = await PreviewLoader.background(timeout: 5) {
            7
        }
        #expect(result == 7)
    }
}
