import AppKit
import MaclipCore
import ApplicationServices
import SwiftUI

/// Tracks the macOS Accessibility permission status (required to post the
/// synthetic ⌘V keystroke used by auto-paste). Polls every 1s and publishes
/// changes so SwiftUI views and the menu bar can react.
///
/// Maclip works without Accessibility — clipboard history, search and manual
/// paste-after-copy still work. Only the "automatic paste after pick" feature
/// depends on this permission.
@MainActor
final class AccessibilityPermission: ObservableObject {
    @Published private(set) var isTrusted: Bool = AccessibilityPermission.checkTrusted()
    private(set) var deferredThisLaunch = false

    private var timer: Timer?
    private let pollInterval: TimeInterval = 2.0

    init() {}

    /// Begin background polling. Idempotent.
    func startMonitoring() {
        guard timer == nil else { return }
        // Refresh immediately so any change since init is reflected promptly.
        refresh()
        timer = Timer.scheduledTimer(withTimeInterval: pollInterval, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.refresh() }
        }
    }

    func stopMonitoring() {
        timer?.invalidate()
        timer = nil
    }

    private func refresh() {
        let now = Self.checkTrusted()
        if now != isTrusted {
            isTrusted = now
        }
    }

    /// Trigger the system "allow Accessibility" dialog. If the user has
    /// already declined, this opens System Settings → Privacy & Security →
    /// Accessibility (where the user can flip Maclip's switch).
    func requestAccess() {
        // Avoid touching the global CFStringRef `kAXTrustedCheckOptionPrompt`
        // directly — Swift 6 strict concurrency flags it as non-Sendable.
        // Its documented value is "AXTrustedCheckOptionPrompt"; this string
        // is part of the public ABI.
        let options: CFDictionary = ["AXTrustedCheckOptionPrompt": true] as CFDictionary
        // Side effect: prompts the user the first time this is called.
        _ = AXIsProcessTrustedWithOptions(options)
        // Refresh shortly after — the OS may take a moment to update the flag
        // once the user toggles the switch.
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.2) { [weak self] in
            self?.refresh()
        }
    }

    /// Open the Accessibility section of System Settings directly. Useful
    /// when the OS won't show the prompt again (already declined).
    func openSettings() {
        let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility")!
        NSWorkspace.shared.open(url)
    }

    /// Decide whether this launch should explain the permission request.
    /// Kept pure so the startup/settings policy can be tested without TCC.
    nonisolated static func shouldPrompt(autoPasteEnabled: Bool, trusted: Bool,
                                         deferredThisLaunch: Bool) -> Bool {
        autoPasteEnabled && !trusted && !deferredThisLaunch
    }

    /// Explain the permission and, only after the user's choice, call the
    /// system Accessibility API. "Later" is remembered for this launch only.
    @discardableResult
    func presentPromptIfNeeded(autoPasteEnabled: Bool) -> Bool {
        guard Self.shouldPrompt(autoPasteEnabled: autoPasteEnabled,
                                trusted: isTrusted,
                                deferredThisLaunch: deferredThisLaunch) else { return false }

        let alert = NSAlert()
        alert.alertStyle = .informational
        alert.messageText = L10n.s("accessibility.alert.title")
        alert.informativeText = L10n.s("accessibility.alert.message")
        alert.addButton(withTitle: L10n.s("accessibility.alert.openSettings"))
        alert.addButton(withTitle: L10n.s("accessibility.alert.later"))

        NSApp.activate(ignoringOtherApps: true)
        let response = alert.runModal()
        if response == .alertFirstButtonReturn {
            requestAccess()
            return true
        }
        deferredThisLaunch = true
        return false
    }

    /// Explicitly open the prompt from Settings after the toggle changes.
    func requestIfNeeded(autoPasteEnabled: Bool) {
        _ = presentPromptIfNeeded(autoPasteEnabled: autoPasteEnabled)
    }

    private static func checkTrusted() -> Bool {
        // No prompt — pure status check.
        AXIsProcessTrusted()
    }
}
