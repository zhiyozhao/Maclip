import AppKit
import Testing
@testable import Maclip

/// 用户反馈 #1: the panel must open centered — slightly above center —
/// in the visible area of the screen under the mouse, like Spotlight.
@Suite struct WindowPlacementTests {

    @Test func allDisplaySizesOriginsAndDocksFitAndCenter() {
        let sizes: [CGSize] = [CGSize(width: 1512, height: 982),
            CGSize(width: 1440, height: 900), CGSize(width: 1280, height: 800),
            CGSize(width: 1920, height: 1080), CGSize(width: 2560, height: 1440)]
        let origins = [CGPoint.zero, CGPoint(x: -2560, y: -120),
            CGPoint(x: 1920, y: 180), CGPoint(x: -200, y: 1080)]
        for size in sizes {
            for origin in origins {
                let screen = CGRect(origin: origin, size: size)
                // Bottom/left/right Dock, plus auto-hidden menu bar and Dock.
                let visibleFrames = [
                    CGRect(x: screen.minX, y: screen.minY + 70, width: size.width, height: size.height - 95),
                    CGRect(x: screen.minX + 70, y: screen.minY, width: size.width - 70, height: size.height - 25),
                    CGRect(x: screen.minX, y: screen.minY, width: size.width - 70, height: size.height - 25), screen]
                for visible in visibleFrames {
                    let frame = WindowPlacement.frame(size: CGSize(width: 640, height: 443), visibleFrame: visible)
                    #expect(visible.contains(frame))
                    #expect(abs(frame.midX - visible.midX) < 0.01)
                    #expect(abs(frame.midY - visible.midY - 44.3) < 0.01)
                }
            }
        }
    }

    @Test func oversizedPanelFitsVisibleAreaBeforeApplyingBias() {
        for visible in [CGRect(x: -500, y: 100, width: 400, height: 300),
                        CGRect(x: 50, y: -900, width: 1000, height: 350)] {
            let frame = WindowPlacement.frame(size: CGSize(width: 640, height: 443), visibleFrame: visible)
            #expect(visible.contains(frame))
            #expect(frame.width == min(640, visible.width))
            #expect(frame.height == min(443, visible.height))
        }
    }

    @Test func crossingDisplaysAndChangedVisibleAreaRequirePlacement() {
        let right = CGRect(x: 1920, y: 0, width: 1920, height: 1055)
        let left = CGRect(x: 0, y: 0, width: 1920, height: 1055)
        let size = CGSize(width: 640, height: 443)
        let old = WindowPlacement.frame(size: size, visibleFrame: right)
        #expect(WindowPlacement.shouldReposition(currentFrame: old, size: size, visibleFrame: left))
        #expect(!WindowPlacement.shouldReposition(currentFrame: old, size: size, visibleFrame: right))
    }

    private let size = CGSize(width: 720, height: 465)

    @Test func centersOnTheMousesScreenNotTheMainScreen() {
        // Two screens side by side; the mouse is on the external one.
        let laptop = CGRect(x: 0, y: 0, width: 1512, height: 982)
        let external = CGRect(x: 1512, y: -100, width: 2560, height: 1440)
        let idx = WindowPlacement.targetScreenIndex(frames: [laptop, external],
                                                    mouse: NSPoint(x: 2000, y: 500))
        #expect(idx == 1, "must pick the screen the mouse is on")

        let visible = CGRect(x: 1512, y: -100, width: 2560, height: 1400) // menu bar
        let frame = WindowPlacement.frame(size: size, visibleFrame: visible)
        #expect(abs(frame.midX - visible.midX) < 0.5, "horizontally centered on that screen")
        #expect(visible.contains(frame), "fully inside the visible area")
    }

    @Test func accountsForTheMenuBar() {
        // Full frame 1920×1080; visible frame loses 25pt to the menu bar at
        // the top — centering must use the visible frame, not the screen.
        let visible = CGRect(x: 0, y: 0, width: 1920, height: 1055)
        let frame = WindowPlacement.frame(size: size, visibleFrame: visible)
        #expect(abs(frame.midX - visible.midX) < 0.5)
        #expect(frame.maxY <= visible.maxY, "must not sit under the menu bar")
        #expect(visible.contains(frame))
    }

    @Test func sitsSlightlyAboveCenter() {
        let visible = CGRect(x: 0, y: 0, width: 1920, height: 1055)
        let frame = WindowPlacement.frame(size: size, visibleFrame: visible)
        // Above the exact middle, but still near it.
        #expect(frame.midY > visible.midY, "above center (AppKit y grows upward)")
        #expect(frame.midY < visible.midY + size.height * 0.2)
    }

    @Test func recomputesForTheCurrentWindowSize() {
        // The fixed v4 window lands centered on the visible display.
        let visible = CGRect(x: 0, y: 0, width: 1920, height: 1055)
        let frame = WindowPlacement.frame(
            size: CGSize(width: Metrics.width, height: Metrics.height), visibleFrame: visible)
        #expect(abs(frame.midX - visible.midX) < 0.5)
    }

    @Test func mouseOnNoScreenFallsBackToFirst() {
        let laptop = CGRect(x: 0, y: 0, width: 1512, height: 982)
        let external = CGRect(x: 1512, y: 0, width: 2560, height: 1440)
        let idx = WindowPlacement.targetScreenIndex(frames: [laptop, external],
                                                    mouse: NSPoint(x: -9999, y: -9999))
        #expect(idx == 0)
    }
}
