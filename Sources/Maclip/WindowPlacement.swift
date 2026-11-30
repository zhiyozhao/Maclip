import AppKit

/// Spotlight-style window placement (用户反馈 2026-11-17 #1): the panel
/// appears centered — slightly above center — in the **visible frame of the
/// screen under the mouse pointer**. Visible frame, not the full frame:
/// the menu bar must not push the window off-center.
enum WindowPlacement {

    /// How far above the visible center the window sits, as a fraction of
    /// the window height ("正中，或者稍微偏上一点").
    static let verticalBias: CGFloat = 0.1

    /// Which screen hosts the window: the one under the mouse, falling
    /// back to the first screen (never an arbitrary "main" screen).
    static func targetScreenIndex(frames: [CGRect], mouse: NSPoint) -> Int {
        if let hit = frames.firstIndex(where: { NSMouseInRect(mouse, $0, false) }) {
            return hit
        }
        return 0
    }

    /// Window frame for `size` centered in `visibleFrame` and shifted slightly
    /// above its vertical center. If the requested window is larger than the
    /// usable display area, it is fitted before positioning; the returned
    /// frame is always fully contained by the visible frame.
    static func frame(size: CGSize, visibleFrame: NSRect) -> NSRect {
        let fitted = fittedSize(size: size, visibleFrame: visibleFrame)
        let x = visibleFrame.midX - fitted.width / 2
        let idealY = visibleFrame.midY - fitted.height / 2 + fitted.height * verticalBias
        let y = min(max(idealY, visibleFrame.minY), visibleFrame.maxY - fitted.height)
        return NSRect(
            x: min(max(x, visibleFrame.minX), visibleFrame.maxX - fitted.width),
            y: y,
            width: fitted.width,
            height: fitted.height
        )
    }

    static func fittedSize(size: CGSize, visibleFrame: NSRect) -> CGSize {
        CGSize(
            width: min(max(size.width, 1), max(visibleFrame.width, 1)),
            height: min(max(size.height, 1), max(visibleFrame.height, 1))
        )
    }

    /// Preserve a user-dragged frame only while it still belongs to the
    /// current target display and has the desired size. A display change or a
    /// stale/clamped frame gets a fresh placement from that display's data.
    static func shouldReposition(currentFrame: NSRect, size: CGSize,
                                 visibleFrame: NSRect) -> Bool {
        let fitted = fittedSize(size: size, visibleFrame: visibleFrame)
        let expectedSize = NSSize(width: fitted.width, height: fitted.height)
        return !visibleFrame.contains(currentFrame)
            || currentFrame.size != expectedSize
    }

    /// Screen resolution used at placement time.
    static func targetScreen(mouse: NSPoint = NSEvent.mouseLocation) -> NSScreen? {
        if let hit = NSScreen.screens.first(where: { NSMouseInRect(mouse, $0.frame, false) }) {
            return hit
        }
        return NSScreen.main ?? NSScreen.screens.first
    }
}
