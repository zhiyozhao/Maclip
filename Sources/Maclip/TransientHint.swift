import AppKit

/// Small non-modal toast (QA 10.5: paste results must not interrupt with
/// modal alerts). Floating, non-activating, auto-dismisses.
@MainActor
enum TransientHint {
    private static var window: NSWindow?

    static func show(_ message: String) {
        window?.close()
        window = nil

        let label = NSTextField(labelWithString: message)
        label.font = .systemFont(ofSize: 13)
        label.textColor = .labelColor
        label.sizeToFit()
        let pad = NSSize(width: 16, height: 10)
        let size = NSSize(
            width: min(label.frame.width + pad.width * 2, 520),
            height: label.frame.height + pad.height * 2
        )

        let panel = NSPanel(
            contentRect: NSRect(origin: .zero, size: size),
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered, defer: false
        )
        panel.isFloatingPanel = true
        panel.level = .floating
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hidesOnDeactivate = false
        panel.ignoresMouseEvents = true

        let container = NSVisualEffectView(frame: NSRect(origin: .zero, size: size))
        container.material = .hudWindow
        container.blendingMode = .behindWindow
        container.wantsLayer = true
        container.layer?.cornerRadius = 10
        label.frame = NSRect(
            x: pad.width, y: pad.height,
            width: label.frame.width, height: label.frame.height
        )
        container.addSubview(label)
        panel.contentView = container

        if let screen = NSScreen.main {
            let visible = screen.visibleFrame
            panel.setFrameOrigin(NSPoint(
                x: visible.midX - size.width / 2,
                y: visible.maxY - size.height - 60
            ))
        }
        panel.orderFrontRegardless()
        window = panel

        DispatchQueue.main.asyncAfter(deadline: .now() + 3) { [weak panel] in
            if window === panel {
                window?.close()
                window = nil
            }
        }
    }
}
