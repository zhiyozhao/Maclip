import AppKit
import MaclipCore
import KeyboardShortcuts

/// Maclip uses a plain AppKit NSStatusItem (built in AppDelegate) instead of
/// SwiftUI's MenuBarExtra. MenuBarExtra with `.menu` style does not re-evaluate
/// its content closure when ObservableObjects change, so dynamic entries (like
/// the Accessibility warning that hides itself after permission is granted)
/// don't update reliably. AppKit owns the lifecycle and the single Settings
/// window; SwiftUI is hosted only as content, with no competing Settings scene.
@main
@MainActor
enum MaclipApp {
    static func main() {
        // Packaging smoke check: no NSApplication, windows, defaults, store,
        // clipboard monitor or permission requests. Exercise the actual
        // compiled localization accessor after the neutral build is removed.
        if CommandLine.arguments.contains("--verify-bundle-resources") {
            precondition(L10n.s("accessibility.alert.title") != "accessibility.alert.title")
            let space = KeyboardShortcuts.Shortcut(.space).description
            precondition(!space.isEmpty && !space.lowercased().contains("space_key"))
            for name in ["Maclip_MaclipCore", "KeyboardShortcuts_KeyboardShortcuts"] {
                precondition(Bundle(url: Bundle.main.resourceURL!.appendingPathComponent(name + ".bundle")) != nil)
            }
            print("BUNDLE_RESOURCES_OK")
            return
        }
        let app = NSApplication.shared
        let delegate = AppDelegate()
        app.delegate = delegate
        withExtendedLifetime(delegate) { app.run() }
    }
}
