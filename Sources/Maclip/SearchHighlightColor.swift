import AppKit

enum SearchHighlightColor {
    /// Orange keeps the system semantic hue while using a WCAG-safe light
    /// appearance value. Dark appearance can use the system color directly.
    static var orange: NSColor {
        NSColor(name: nil) { appearance in
            let dark = appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
            return dark ? .systemOrange : NSColor(srgbRed: 0.60, green: 0.23, blue: 0.0, alpha: 1)
        }
    }

    static func selectionBackground(dark: Bool) -> NSColor {
        NSColor.systemBlue.withAlphaComponent(dark ? 0.28 : 0.18)
    }
}
