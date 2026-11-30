import AppKit
import MaclipCore

/// macOS 15.4+ pasteboard privacy: the system can deny or gate programmatic
/// pasteboard reads ("Paste from Other Apps"). Maclip only tells the user
/// once, in one sentence, where to allow access — no extra UI.
enum PasteboardAccess {

    /// Whether a pasteboard read SUCCEEDED, derived from the probe result.
    /// An empty array is a normal empty pasteboard — readable. Only nil
    /// (the read itself failed / access denied) counts as unreadable
    /// (review M6: the old `types?.isEmpty == false` conflated the two).
    static func isReadable(probeTypes: [NSPasteboard.PasteboardType]?) -> Bool {
        probeTypes != nil
    }

    /// Pure decision: does the current policy + read result warrant the
    /// one-line first-launch hint?
    ///
    /// `readable` means the read itself SUCCEEDED — an empty pasteboard is
    /// readable and must never trigger the hint (review M6). Only a failed
    /// read (access gated/denied, i.e. `pb.types == nil`) counts against it.
    @available(macOS 15.4, *)
    static func needsHint(behavior: NSPasteboard.AccessBehavior, readable: Bool) -> Bool {
        if behavior == .alwaysDeny { return true }
        return !readable && behavior != .alwaysAllow
    }

    /// Shows the hint at most once (per install), and only when the
    /// clipboard is actually unreadable. Called at launch.
    @MainActor
    static func showHintOnceIfUnreadable() {
        guard #available(macOS 15.4, *) else { return }
        let pb = NSPasteboard.general
        let readable = Self.isReadable(probeTypes: pb.types)
        guard needsHint(behavior: pb.accessBehavior, readable: readable) else { return }

        let defaults = AppPreferences.defaults
        guard !defaults.bool(forKey: "pasteboardAccessHintShown") else { return }
        defaults.set(true, forKey: "pasteboardAccessHintShown")

        let alert = NSAlert()
        alert.alertStyle = .informational
        alert.messageText = L10n.s("access.pasteboard.hint")
        alert.addButton(withTitle: L10n.s("alert.ok"))
        NSApp.activate(ignoringOtherApps: true)
        alert.runModal()
    }
}
