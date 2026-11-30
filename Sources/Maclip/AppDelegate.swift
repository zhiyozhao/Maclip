import SwiftUI
import MaclipCore
import AppKit
import ApplicationServices
import KeyboardShortcuts
import ServiceManagement
import Combine

extension KeyboardShortcuts.Name {
    // Default: ⌃Space — close to Spotlight's ⌘Space and easy to reach.
    static let toggleSearchPanel = Self(
        "toggleSearchPanel",
        default: .init(.space, modifiers: .control)
    )
}


@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate, NSWindowDelegate, NSMenuDelegate, ObservableObject {
    /// MACLIP_DATA_DIR points the store at an independent data directory —
    /// used by the screenshot/demo mode so fake data never touches the
    /// user's real history.
    let store: ClipboardStore
    lazy var monitor = ClipboardMonitor(store: store)
    let accessibility = AccessibilityPermission()

    /// Mirror of `accessibility.isTrusted` published on `AppDelegate` itself
    /// so SwiftUI views observing the delegate re-render when permission changes.
    @Published private(set) var accessibilityTrusted: Bool = false
    private var accessibilityCancellable: AnyCancellable?

    // Status bar — pure AppKit. SwiftUI's MenuBarExtra (.menu style) does not
    // re-evaluate its content closure when ObservableObjects change, so we
    // build the menu lazily via NSMenuDelegate.menuNeedsUpdate(_:).
    private var statusItem: NSStatusItem?

    private(set) var panel: NSPanel?
    private(set) var settingsWindow: NSWindow?
    private var panelShowing = false
    private var placementVisibleFrame: NSRect?
    /// Demo-only: row index applied after resetState (see DemoMode).
    var demoSelectIndex: Int?
    static let demo = DemoMode.options().enabled ? DemoMode.options() : nil
    static var demoDataDir: URL {
        ProcessInfo.processInfo.environment["MACLIP_DATA_DIR"].map { URL(fileURLWithPath: $0) }
            ?? FileManager.default.temporaryDirectory.appendingPathComponent("maclip-demo")
    }
    private var frontAppBeforePanel: NSRunningApplication?

    init(storeDirectory: URL? = nil) {
        let directory = storeDirectory ?? ProcessInfo.processInfo.environment["MACLIP_DATA_DIR"]
            .map { URL(fileURLWithPath: $0) }
        self.store = ClipboardStore(directory: directory)
        super.init()
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        // First-launch defaults. Only applied when the key is absent —
        // existing user preferences are preserved.
        AppPreferences.defaults.register(defaults: [
            "autoPaste":      true,
            "maxStorageMB":   500,
        ])

        NSApp.setActivationPolicy(.accessory)
        if DiagnosticMode.enabled {
            L10n.forcedLanguage = DiagnosticMode.requestedLanguage(DiagnosticMode.argument("-AppleLanguages"))
            guard DiagnosticMode.targetScreen() != nil,
                  ProcessInfo.processInfo.environment["MACLIP_DATA_DIR"] != nil,
                  ProcessInfo.processInfo.environment["MACLIP_DEFAULTS_SUITE"] != nil else {
                NSApp.terminate(nil)
                return
            }
            if let appearance = DiagnosticMode.appearance() {
                NSApp.appearance = appearance
            }
            DiagnosticMode.seed(store: store)
            demoSelectIndex = Self.demo?.select
            showSearchPanel()
            if let panel { DiagnosticMode.run(panel: panel, reopen: { [weak self] in self?.showSearchPanel() }) }
            return
        }
        // Demo/screenshot mode must never read the real pasteboard — fake
        // data only, so the system clipboard monitor stays off.
        if Self.demo == nil {
            monitor.start()
        }
        AppInfoCache.shared.warm(items: store.items)
        accessibility.startMonitoring()

        installStatusItem()
        installApplicationMenu()

        // Mirror permission status onto our own @Published so SwiftUI menu
        // bar / settings views observing `appDelegate` re-render on change.
        accessibilityTrusted = accessibility.isTrusted
        accessibilityCancellable = accessibility.$isTrusted
            .receive(on: DispatchQueue.main)
            .sink { [weak self] new in self?.accessibilityTrusted = new }

        // Opt-in deployment verification from inside the signed app's own
        // identity. Metadata only; no permission request or clipboard output.
        if CommandLine.arguments.contains("--installation-status") {
            print("INSTALL_STATUS pid=\(ProcessInfo.processInfo.processIdentifier) path=\(Bundle.main.bundlePath) records=\(store.items.count) accessibility=\(accessibilityTrusted) login=\(SMAppService.mainApp.status.rawValue)")
            fflush(stdout)
        }

        // Dismiss panel when another app becomes active
        NSWorkspace.shared.notificationCenter.addObserver(
            self,
            selector: #selector(onOtherAppActivated(_:)),
            name: NSWorkspace.didActivateApplicationNotification,
            object: nil
        )

        KeyboardShortcuts.onKeyUp(for: .toggleSearchPanel) { [weak self] in
            self?.toggleSearchPanel()
        }

        if let demo = Self.demo {
            // Screenshot/demo mode: fake data, fake wallpaper, fixed
            // appearance, deterministic selection — then capture & exit.
            // Default to zh-Hans; locale verification may request English.
            L10n.forcedLanguage = DiagnosticMode.requestedLanguage(DiagnosticMode.argument("-AppleLanguages")) ?? "zh-Hans"
            if demo.appearance == "dark" {
                NSApp.appearance = NSAppearance(named: .darkAqua)
            } else if demo.appearance == "light" {
                NSApp.appearance = NSAppearance(named: .aqua)
            }
            DemoFixtures.seedIfNeeded(store: store, dataDir: Self.demoDataDir)
            DemoMode.showWallpaper()
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) { [weak self] in
                guard let self else { return }
                self.showSearchPanel()
                if let idx = demo.select {
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) {
                        self.demoSelectIndex = idx
                        self.sessionID += 1  // resetState applies demo selection
                    }
                }
                if let path = demo.shotPath, let panel = self.panel {
                    DemoMode.captureAndFinish(window: panel, path: path)
                }
                // Programmatic focus selects all text — put the caret at
                // the end (late: focus settles after the session reset) so
                // the search shot shows a real typing state.
                if demo.query != nil {
                    DispatchQueue.main.asyncAfter(deadline: .now() + 1.0) { [weak self] in
                        guard let self, let field = self.findTextField(in: self.panel?.contentView) else { return }
                        if let textField = field as? NSTextField {
                            let len = (textField.stringValue as NSString).length
                            textField.currentEditor()?.selectedRange = NSRange(location: len, length: 0)
                        } else if let textView = field as? NSTextView {
                            let len = (textView.string as NSString).length
                            textView.setSelectedRange(NSRange(location: len, length: 0))
                        }
                    }
                }
            }
            return
        }

        // Schema migration failed or the database is from a newer version —
        // recording is broken; say so instead of failing silently
        // (review 复审#1b/#2a).
        if let message = store.schemaMigrationFailureMessage ?? store.databaseTooNewMessage {
            let alert = NSAlert()
            alert.alertStyle = .warning
            alert.messageText = message
            alert.addButton(withTitle: L10n.s("alert.ok"))
            NSApp.activate(ignoringOtherApps: true)
            alert.runModal()
        }

        // Startup permission nudge. If the user picks "Later", it stays
        // suppressed for this launch; the menu-bar warning remains available.
        // Defer slightly so the alert appears after the menu bar is up.
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) { [weak self] in
            guard let self else { return }
            self.accessibility.presentPromptIfNeeded(
                autoPasteEnabled: AppPreferences.defaults.bool(forKey: "autoPaste")
            )
            // macOS 15.4+ pasteboard privacy: one-line hint when the
            // clipboard is unreadable. Shown at most once, nothing else.
            PasteboardAccess.showHintOnceIfUnreadable()
        }
    }

    @objc private func onOtherAppActivated(_ notification: Notification) {
        guard Self.demo == nil, !DiagnosticMode.enabled else { return }
        guard panelShowing else { return }
        guard let info = notification.userInfo,
              let app = info[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication else { return }
        // Don't hide if our own app was activated
        guard app != NSRunningApplication.current else { return }
        dismissAll()
    }

    func applicationWillTerminate(_ notification: Notification) {
        monitor.stop()
    }

    func toggleSearchPanel() {
        if panelShowing {
            dismissAll()
        } else {
            showSearchPanel()
        }
    }

    private func dismissAll() {
        guard panelShowing else { return }
        panelShowing = false
        panel?.orderOut(nil)
    }

    /// Incremented each time the panel opens, used to reset SwiftUI state.
    @Published var sessionID = 0

    /// Injectable destination for isolated integration tests.
    var pasteboardDestination: NSPasteboard = .general

    private func makePanelContent() -> AnyView {
        AnyView(SearchPanelView(
            store: store, appDelegate: self, demoQuery: Self.demo?.query,
            onDismiss: { [weak self] in self?.dismissAll() },
            onPaste: { [weak self] item in self?.pasteItem(item) }
        ))
    }

    private func createPanel() {
        guard panel == nil else { return }

        let contentView = makePanelContent()

        // Maccy's floating-panel approach: keyboard focus without activating
        // the app. Keep fixed sizing; resizable/closable chrome is unnecessary.
        let p = KeyablePanel(
            contentRect: NSRect(x: 0, y: 0, width: Metrics.width, height: Metrics.height),
            styleMask: [.nonactivatingPanel, .borderless, .fullSizeContentView],
            backing: .buffered, defer: false
        )
        p.isFloatingPanel = true
        p.level = .statusBar
        p.hidesOnDeactivate = false
        p.becomesKeyOnlyIfNeeded = false  // We need keyboard immediately
        p.isReleasedWhenClosed = false
        p.collectionBehavior = [.auxiliary, .stationary, .moveToActiveSpace, .fullScreenAuxiliary]
        p.isMovableByWindowBackground = true
        p.standardWindowButton(.closeButton)?.isHidden = true
        p.standardWindowButton(.miniaturizeButton)?.isHidden = true
        p.standardWindowButton(.zoomButton)?.isHidden = true
        p.isOpaque = false
        p.backgroundColor = .clear
        p.hasShadow = true  // design §3: shadow + hairline on any background
        p.animationBehavior = .utilityWindow
        p.openSettings = { [weak self] in self?.showSettings() }

        let hostingView = NSHostingView(rootView: contentView)
        hostingView.wantsLayer = true
        hostingView.layer?.cornerRadius = 14
        hostingView.layer?.masksToBounds = true
        p.contentView = hostingView

        self.panel = p
        p.delegate = self
    }

    private func showSearchPanel() {
        // Remember who was frontmost before we take keyboard focus — the
        // simulated ⌘V goes back to this app once its key window is restored.
        if let front = NSWorkspace.shared.frontmostApplication,
           front != NSRunningApplication.current {
            frontAppBeforePanel = front
        }
        store.reload()
        createPanel()

        // Reset state for new session
        sessionID += 1
        // Reset search state through resetID/onChange; retain the native text
        // client and its input context across presentations, as Maccy does.

        // Fixed v4 window; the split preview is always present.
        if let panel {
            let width: CGFloat = Metrics.width
            let height: CGFloat = Metrics.height
            if let screen = DiagnosticMode.targetScreen() ?? WindowPlacement.targetScreen(),
               placementVisibleFrame != screen.visibleFrame
                || WindowPlacement.shouldReposition(currentFrame: panel.frame,
                    size: NSSize(width: width, height: height), visibleFrame: screen.visibleFrame) {
                // Spotlight-like default: centered — slightly above center —
                // in the visible area of the MOUSE'S screen (用户反馈 #1).
                placementVisibleFrame = screen.visibleFrame
                let frame = WindowPlacement.frame(
                    size: NSSize(width: width, height: height),
                    visibleFrame: screen.visibleFrame
                )
                panel.setFrame(frame, display: false)
                panel.invalidateShadow()
            } else {
                // Once placed, user drags win — keep top-left anchored when
                // the width toggles (尺寸规格 v3 §12.4).
                let topY = panel.frame.maxY
                panel.setFrame(
                    NSRect(x: panel.frame.origin.x, y: topY - height, width: width, height: height),
                    display: false
                )
                panel.invalidateShadow()
            }
        }

        panelShowing = true
        let session = sessionID
        // Let SwiftUI apply the reset first, then install the text client
        // before making the panel key. Never expose a stale/newly detached
        // responder to the system's input-context activation.
        DispatchQueue.main.async { [weak self] in
            guard let self, self.panelShowing, self.sessionID == session,
                  let panel = self.panel else { return }
            panel.contentView?.layoutSubtreeIfNeeded()
            // The panel is not key yet, so no key can race this write.
            self.searchFieldController?.resetForNewSession(text: Self.demo?.query ?? "")
            if let textField = self.findTextField(in: panel.contentView) {
                panel.initialFirstResponder = textField
                panel.makeFirstResponder(textField)
            }
            panel.orderFrontRegardless()
            panel.makeKey()
        }
    }

    var searchFieldController: SearchFieldController? {
        (findTextField(in: panel?.contentView) as? SearchField)?.controller
    }

    private func findTextField(in view: NSView?) -> NSView? {
        guard let view else { return nil }
        if let tf = view as? NSTextField, tf.isEditable {
            return tf
        }
        if let textView = view as? NSTextView, textView.isEditable {
            return textView
        }
        for subview in view.subviews {
            if let found = findTextField(in: subview) {
                return found
            }
        }
        return nil
    }

    func showSettings() {
        dismissAll()
        if let w = settingsWindow {
            w.makeKeyAndOrderFront(nil)
            NSApp.activate(ignoringOtherApps: true)
            return
        }

        let w = NSWindow(
            contentRect: .zero,
            styleMask: [.titled, .closable],
            backing: .buffered, defer: false
        )
        w.title = L10n.s("settings.title")
        w.isReleasedWhenClosed = false
        let hostingView = NSHostingView(rootView: SettingsView(appDelegate: self)
            .defaultAppStorage(AppPreferences.defaults))
        hostingView.sizingOptions = .intrinsicContentSize
        w.contentView = hostingView
        w.setContentSize(hostingView.intrinsicContentSize)
        w.center()
        self.settingsWindow = w

        NSApp.activate(ignoringOtherApps: true)
        w.makeKeyAndOrderFront(nil)
    }

    func windowDidResignKey(_ notification: Notification) {
        guard Self.demo == nil, !DiagnosticMode.enabled else { return }
        guard notification.object as? NSWindow === panel else { return }
        dismissAll()
    }

    func clearHistory() {
        let alert = NSAlert()
        alert.messageText = L10n.s("alert.clearTitle")
        alert.informativeText = L10n.s("alert.clearMessage")
        alert.alertStyle = .informational
        alert.icon = nil
        alert.addButton(withTitle: L10n.s("alert.clear"))
        alert.addButton(withTitle: L10n.s("alert.cancel"))

        NSApp.activate(ignoringOtherApps: true)
        let response = alert.runModal()
        if response == .alertFirstButtonReturn {
            store.clear()
        }
    }

    /// Whether the last `pasteItem` actually wrote content — gates the
    /// simulated ⌘V so a refused paste never triggers one.
    private var lastPasteWriteSucceeded = true

    func pasteItem(_ item: ClipboardItem) {
        // Restore every item and representation verbatim from the record
        // model — raw bytes, original UTIs, item boundaries, root-level
        // legacy types and the original source marker.
        guard let record = store.loadRecord(id: item.id) else { return }
        guard let outcome = PasteboardWriter.write(record, to: pasteboardDestination) else {
            // Nothing restorable — the user's pasteboard was left untouched.
            lastPasteWriteSucceeded = false
            notifyCannotPaste(record)
            return
        }
        lastPasteWriteSucceeded = true
        // Tell the monitor the exact changeCount interval of our write —
        // every bump inside it (clearContents + writes) is self-induced.
        monitor.recordSelfWrite(
            changeCountBefore: outcome.changeCountBefore,
            changeCountAfter: outcome.changeCountAfter
        )
        if !outcome.omittedTypes.isEmpty {
            notifyOmitted(outcome.omittedTypes)
        }
    }

    /// Called after panel dismiss to simulate Cmd+V.
    func autoPasteIfEnabled() {
        guard AppPreferences.defaults.bool(forKey: "autoPaste") else { return }
        guard accessibilityTrusted else {
            TransientHint.show(L10n.s("paste.manualHint"))
            return
        }
        // A refused paste left the old clipboard in place — pressing ⌘V now
        // would paste stale content into the target app.
        guard lastPasteWriteSucceeded else { return }
        simulatePaste()
    }

    /// Called when Settings changes the user-facing auto-paste toggle.
    func autoPasteSettingChanged(from oldValue: Bool, to newValue: Bool) {
        guard !oldValue, newValue else { return }
        accessibility.requestIfNeeded(autoPasteEnabled: true)
    }

    /// Posts ⌘V to the app that was frontmost before the panel opened —
    /// but only after that app is frontmost again AND its key window is
    /// restored, so the keystroke never lands in the wrong place.
    private func simulatePaste() {
        // Posting CGEvents requires Accessibility; without it we silently
        // leave the paste to the user (manual Cmd+V still works).
        guard AXIsProcessTrusted() else { return }
        guard let target = frontAppBeforePanel, !target.isTerminated else { return }
        // Key code resolved through the current keyboard layout — 0x09 is
        // "V" only on QWERTY.
        guard let vKey = KeyboardLayout.keyCode(for: "v") else { return }

        // Poll briefly until focus is back; give up after ~1s instead of
        // pasting into whatever happens to be focused.
        let maxAttempts = 50
        func attempt(_ n: Int) {
            if Self.focusIsRestored(to: target) {
                Self.postCommandV(vKey)
            } else if n < maxAttempts {
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.02) { attempt(n + 1) }
            }
        }
        attempt(0)
    }

    /// The original app is frontmost again and has a focused (key) window.
    private nonisolated static func focusIsRestored(to target: NSRunningApplication) -> Bool {
        guard !target.isTerminated,
              NSWorkspace.shared.frontmostApplication == target else { return false }
        let app = AXUIElementCreateApplication(target.processIdentifier)
        var focusedWindow: CFTypeRef?
        let err = AXUIElementCopyAttributeValue(
            app, kAXFocusedWindowAttribute as CFString, &focusedWindow
        )
        return err == .success && focusedWindow != nil
    }

    private nonisolated static func postCommandV(_ keyCode: CGKeyCode) {
        let src = CGEventSource(stateID: .combinedSessionState)
        let keyDown = CGEvent(keyboardEventSource: src, virtualKey: keyCode, keyDown: true)
        keyDown?.flags = CGEventFlags.maskCommand
        let keyUp = CGEvent(keyboardEventSource: src, virtualKey: keyCode, keyDown: false)
        keyUp?.flags = CGEventFlags.maskCommand
        keyDown?.post(tap: .cgSessionEventTap)
        keyUp?.post(tap: .cgSessionEventTap)
    }

    private func notifyCannotPaste(_ record: PasteboardRecord) {
        var reasons: [String] = []
        let truncated = record.items.flatMap(\.representations)
            .filter { if case .notStored = $0.storage { return true } else { return false } }
            .map(\.uti)
        let deferred = record.items.flatMap(\.representations)
            .filter { if case .deferred = $0.storage { return true } else { return false } }
            .map(\.uti)
        if !truncated.isEmpty {
            reasons.append(String(format: L10n.s("paste.reason.truncated"), truncated.joined(separator: ", ")))
        }
        if !deferred.isEmpty {
            reasons.append(String(format: L10n.s("paste.reason.deferred"), deferred.joined(separator: ", ")))
        }
        // Non-modal light hint (QA 10.5) — never interrupt the paste flow.
        TransientHint.show(String(format: L10n.s("paste.notRewritable"), reasons.joined(separator: " ")))
    }

    private func notifyOmitted(_ types: [String]) {
        TransientHint.show(String(format: L10n.s("paste.partial"), types.joined(separator: ", ")))
    }

    // MARK: - Status bar (NSStatusItem)

    func installApplicationMenu() {
        let menu = NSMenu()
        let appItem = NSMenuItem()
        let appMenu = NSMenu()
        let settings = NSMenuItem(title: L10n.s("menu.settings"),
                                  action: #selector(menuOpenSettings), keyEquivalent: ",")
        settings.target = self
        appMenu.addItem(settings)
        appItem.submenu = appMenu
        menu.addItem(appItem)

        // LSUIElement applications do not get AppKit's standard Edit menu
        // automatically.  Keep the normal responder-chain actions available
        // so NSTextView receives the native command key equivalents.
        let editItem = NSMenuItem()
        let editMenu = NSMenu(title: L10n.s("menu.edit"))
        for (title, action, key, modifiers) in [
            ("menu.cut", "cut:", "x", NSEvent.ModifierFlags.command),
            ("menu.copy", "copy:", "c", NSEvent.ModifierFlags.command),
            ("menu.paste", "paste:", "v", NSEvent.ModifierFlags.command),
            ("menu.selectAll", "selectAll:", "a", NSEvent.ModifierFlags.command),
        ] {
            let item = NSMenuItem(title: L10n.s(title), action: Selector(action), keyEquivalent: key)
            item.keyEquivalentModifierMask = modifiers
            editMenu.addItem(item)
        }
        editItem.submenu = editMenu
        menu.addItem(editItem)
        NSApp.mainMenu = menu
    }

    private func installStatusItem() {
        let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        if let button = item.button {
            button.image = NSImage(systemSymbolName: "clipboard", accessibilityDescription: "Maclip")
            button.image?.isTemplate = true
        }
        let menu = NSMenu()
        menu.delegate = self  // menuNeedsUpdate(_:) rebuilds entries on each open
        menu.autoenablesItems = false
        item.menu = menu
        self.statusItem = item
    }

    /// Rebuild the entire menu just before it appears. Cheap (a handful of
    /// NSMenuItems) and guarantees dynamic state (Accessibility entry, search
    /// mode, toggle states) is always current.
    /// AppKit guarantees this is invoked on the main thread; the protocol
    /// itself is not annotated, so we assert isolation here.
    func menuNeedsUpdate(_ menu: NSMenu) {
        rebuildMenu(menu)
    }

    private func rebuildMenu(_ menu: NSMenu) {
        menu.removeAllItems()

        // Design §3.7: only Open / Settings / Quit — plus the Accessibility
        // warning while permission is missing. Every toggle lives in Settings.
        if !accessibilityTrusted {
            let item = NSMenuItem(
                title: L10n.s("menu.accessibility"),
                action: #selector(menuRequestAccessibility),
                keyEquivalent: ""
            )
            item.target = self
            item.image = NSImage(
                systemSymbolName: "exclamationmark.triangle.fill",
                accessibilityDescription: nil
            )
            menu.addItem(item)
        }

        let open = NSMenuItem(
            title: L10n.s("menu.open"),
            action: #selector(menuToggleSearchPanel),
            keyEquivalent: ""
        )
        open.target = self
        menu.addItem(open)
        menu.addItem(.separator())

        let settings = NSMenuItem(
            title: L10n.s("menu.settings"),
            action: #selector(menuOpenSettings),
            keyEquivalent: ","
        )
        settings.target = self
        menu.addItem(settings)

        let quit = NSMenuItem(
            title: L10n.s("menu.quit"),
            action: #selector(menuQuit),
            keyEquivalent: "q"
        )
        quit.target = self
        menu.addItem(quit)
    }

    // MARK: - Status menu actions

    @objc private func menuRequestAccessibility() {
        accessibility.requestAccess()
    }

    @objc private func menuToggleSearchPanel() {
        toggleSearchPanel()
    }

    @objc private func menuOpenSettings() {
        showSettings()
    }

    @objc private func menuQuit() {
        NSApp.terminate(nil)
    }
}

// MARK: - Borderless panel that accepts keyboard input

final class KeyablePanel: NSPanel {
    var openSettings: (() -> Void)?
    /// The key event being dispatched, so the search field's doCommandBy can
    /// tell Control-letter shortcuts apart from their editing selectors.
    private(set) var dispatchingKeyEvent: NSEvent?

    override func sendEvent(_ event: NSEvent) {
        if event.type == .keyDown, Self.isDisabledUndo(event) { return }
        // Command shortcuts go to the first responder only when no input
        // method composition is active; otherwise the input context gets them.
        if event.type == .keyDown, event.modifierFlags.contains(.command),
           let editor = firstResponder as? NSTextView, !editor.hasMarkedText(),
           performKeyEquivalent(with: event) {
            return
        }
        let previous = dispatchingKeyEvent
        if event.type == .keyDown { dispatchingKeyEvent = event }
        defer { dispatchingKeyEvent = previous }
        super.sendEvent(event)
    }

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        if Self.isDisabledUndo(event) { return true }
        let flags = event.modifierFlags.intersection([.command, .option, .control, .shift])
        if flags == .command, event.charactersIgnoringModifiers == "," {
            openSettings?()
            return true
        }
        if flags == .command || flags == [.command, .shift] {
            let selector: Selector?
            switch event.charactersIgnoringModifiers?.lowercased() {
            case "a" where flags == .command: selector = #selector(NSText.selectAll(_:))
            case "c" where flags == .command: selector = #selector(NSText.copy(_:))
            case "v" where flags == .command: selector = #selector(NSText.paste(_:))
            case "x" where flags == .command: selector = #selector(NSText.cut(_:))
            default: selector = nil
            }
            if let selector, let responder = firstResponder,
               responder.tryToPerform(selector, with: nil) {
                return true
            }
        }
        return super.performKeyEquivalent(with: event)
    }

    static func isDisabledUndo(_ event: NSEvent) -> Bool {
        let flags = event.modifierFlags.intersection([.command, .option, .control, .shift])
        return (flags == .command || flags == [.command, .shift]) &&
            event.charactersIgnoringModifiers?.lowercased() == "z"
    }
    override var canBecomeKey: Bool { true }
}
