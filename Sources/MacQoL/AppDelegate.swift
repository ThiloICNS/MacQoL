import Cocoa

final class AppDelegate: NSObject, NSApplicationDelegate, NSMenuDelegate {
    private var statusItem: NSStatusItem!
    private let eventManager = EventManager()
    private let plainTextPaster = PlainTextPaster(
        beforeOverwrite: { ClipboardManager.shared.checkPasteboard() },
        sendPaste: { didSend in SyntheticKeys.pasteAfterModifiersRelease(didSend: didSend) },
        didWritePasteboard: { ClipboardManager.shared.ignoreCurrentChangeCount() }
    )
    private var permissionTimer: Timer?
    private var isPermissionNoticed = false

    private var statusMenuItem: NSMenuItem!
    private var pauseItem: NSMenuItem!
    private var excludeAppItem: NSMenuItem!

    // Quick Action items (lean, action-focused menu!)
    private var openClipHistoryItem: NSMenuItem!
    private var openScratchpadItem: NSMenuItem!
    private var openDropShelfItem: NSMenuItem!
    private var captureOCRItem: NSMenuItem!
    private var pinAreaItem: NSMenuItem!
    private var pinAreaLiveItem: NSMenuItem!
    private var pickColorItem: NSMenuItem!
    private var screenRulerItem: NSMenuItem!
    private var closeAllPinsItem: NSMenuItem!

    // Window Layouts submenu
    private var layoutsMenuItem: NSMenuItem!
    private var layoutsSubmenu: NSMenu!

    // Keep Awake submenu
    private var keepAwakeMenuItem: NSMenuItem!
    private var keepAwakeOffItem: NSMenuItem!
    private var keepAwakeIndefItem: NSMenuItem!

    func applicationDidFinishLaunching(_ notification: Notification) {
        KeepAwakeManager.shared.onStateChanged = { [weak self] in
            DispatchQueue.main.async {
                self?.refreshMenuState()
            }
        }
        ScreenToolsManager.shared.onPinsCountChanged = { [weak self] in
            DispatchQueue.main.async {
                self?.refreshMenuState()
            }
        }
        ClipboardHistoryPanel.shared.onPasteRequested = { _ in
            // ⇧↵ ("paste as plain text") is often still held at this point
            SyntheticKeys.pasteAfterModifiersRelease()
        }
        Diagnostics.tapState = { [weak self] in
            guard let manager = self?.eventManager, manager.isRunning else { return .notInstalled }
            return manager.isTapEnabled ? .running : .switchedOff
        }
        eventManager.onPermissionLost = { [weak self] in
            self?.permissionLost()
        }
        eventManager.onDragShakeDetected = { quartzPt in
            DropShelfWindow.shared.summonFromShake(atQuartzPoint: quartzPt)
        }
        HotkeyManager.shared.onAction = { [weak self] action in
            self?.perform(action)
        }

        ClipboardManager.shared.startMonitoring()
        // Dropped images and text a crash or force quit left in the shelf's own temporary folder
        DropShelfWindow.removeLeftoverTemporaryFiles()
        setupStatusItem()

        let center = NotificationCenter.default
        center.addObserver(self, selector: #selector(stateDidChange), name: Settings.didChangeNotification, object: nil)
        center.addObserver(self, selector: #selector(stateDidChange), name: FeatureGate.didChangeNotification, object: nil)
        center.addObserver(self, selector: #selector(stateDidChange), name: WorkspaceManager.didChangeNotification, object: nil)

        DisplayWatcher.shared.onConnected = { displays in
            WorkspaceManager.shared.displaysConnected(displays)
        }
        DisplayWatcher.shared.start()
        // Before the shortcuts are live, so an app shortcut knows which app to go back to
        AppSwitcher.shared.start()
        // Shortcuts don't need Accessibility permission; the mouse features do (event tap)
        HotkeyManager.shared.start()
        startOrPollPermissions()
        TextRecognitionWarmUp.shared.start()
    }

    func applicationWillTerminate(_ notification: Notification) {
        permissionTimer?.invalidate()
        ClipboardManager.shared.stopMonitoring()
        ClipboardManager.shared.flushPendingWrites()
        ScratchpadPanel.shared.flushPendingWrites()
        WorkspaceManager.shared.flushPendingWrites()
        DropShelfWindow.shared.cleanupTemporaryFiles()
        KeepAwakeManager.shared.disable()
        eventManager.stop()
    }

    // MARK: - Shortcuts

    private func perform(_ action: HotkeyAction) {
        if action.isWindowAction {
            // Tells a shortcut that never arrived apart from one that found no window to act on
            let front = NSWorkspace.shared.frontmostApplication?.bundleIdentifier ?? "no app"
            Log.windows.notice("Window shortcut \(action.rawValue, privacy: .public) pressed, \(front, privacy: .public) in front")
        }
        switch action {
        case .clipboardHistory:
            ClipboardHistoryPanel.shared.toggle()
        case .plainTextPaste:
            plainTextPaster.paste()
        case .toggleScratchpad:
            ScratchpadPanel.shared.toggle()
        case .toggleDropShelf:
            DropShelfWindow.shared.toggle()
        case .extractText:
            ScreenToolsManager.shared.captureAndOCR()
        case .pinArea:
            ScreenToolsManager.shared.captureAndPin()
        case .pinAreaLive:
            ScreenToolsManager.shared.captureAndPin(live: true)
        case .pickColor:
            ColorPicker.pick()
        case .screenRuler:
            ScreenRulerOverlay.shared.start()
        case .leftHalf:
            AccessibilityHelper.snapFocusedWindow(to: .leftHalf, cycle: Settings.shared.cycleSnapSizes)
        case .rightHalf:
            AccessibilityHelper.snapFocusedWindow(to: .rightHalf, cycle: Settings.shared.cycleSnapSizes)
        case .topHalf:
            AccessibilityHelper.snapFocusedWindow(to: .topHalf)
        case .bottomHalf:
            AccessibilityHelper.snapFocusedWindow(to: .bottomHalf)
        case .leftThird:
            AccessibilityHelper.snapFocusedWindow(to: .leftThird)
        case .centerThird:
            AccessibilityHelper.snapFocusedWindow(to: .centerThird)
        case .rightThird:
            AccessibilityHelper.snapFocusedWindow(to: .rightThird)
        case .leftTwoThirds:
            AccessibilityHelper.snapFocusedWindow(to: .leftTwoThirds)
        case .rightTwoThirds:
            AccessibilityHelper.snapFocusedWindow(to: .rightTwoThirds)
        case .topLeftQuarter:
            AccessibilityHelper.snapFocusedWindow(to: .topLeftQuarter)
        case .topRightQuarter:
            AccessibilityHelper.snapFocusedWindow(to: .topRightQuarter)
        case .bottomLeftQuarter:
            AccessibilityHelper.snapFocusedWindow(to: .bottomLeftQuarter)
        case .bottomRightQuarter:
            AccessibilityHelper.snapFocusedWindow(to: .bottomRightQuarter)
        case .maximize:
            AccessibilityHelper.snapFocusedWindow(to: .maximize)
        case .restore:
            AccessibilityHelper.restoreOrCenterFocusedWindow()
        case .center:
            AccessibilityHelper.centerFocusedWindow()
        case .previousDisplay:
            AccessibilityHelper.moveFocusedWindowToScreen(direction: -1)
        case .nextDisplay:
            AccessibilityHelper.moveFocusedWindowToScreen(direction: 1)
        case .applyWorkspace1:
            WorkspaceManager.shared.apply(at: 0)
        case .applyWorkspace2:
            WorkspaceManager.shared.apply(at: 1)
        case .applyWorkspace3:
            WorkspaceManager.shared.apply(at: 2)
        case .openApp1, .openApp2, .openApp3, .openApp4, .openApp5, .openApp6, .openApp7, .openApp8, .openApp9:
            if let bundleID = Settings.shared.app(for: action) {
                AppSwitcher.shared.shortcutPressed(action, bundleID: bundleID)
            }
        case .togglePause:
            // Pausing changes which hot keys are registered; don't do that inside this hot key's own Carbon callback
            DispatchQueue.main.async { [weak self] in
                self?.togglePause()
            }
        }
    }

    // MARK: - Lean, Action-Focused Menu Bar Setup

    private func setupStatusItem() {
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        updateStatusIcon()

        let menu = NSMenu()
        menu.delegate = self

        statusMenuItem = NSMenuItem(title: "MacQoL", action: #selector(requestPermission), keyEquivalent: "")
        statusMenuItem.target = self
        menu.addItem(statusMenuItem)

        pauseItem = makeItem("Pause MacQoL", action: #selector(togglePause))
        excludeAppItem = makeItem("Disable in This App", action: #selector(toggleExcludeFrontmostApp))
        menu.addItem(pauseItem)
        menu.addItem(excludeAppItem)

        menu.addItem(.separator())

        // Clipboard, Notes & Shelf (refreshMenuState adds the current shortcuts to the titles)
        openClipHistoryItem = makeItem("Clipboard History…", action: #selector(openClipboardHistory))
        openScratchpadItem = makeItem("Scratchpad…", action: #selector(openScratchpad))
        openDropShelfItem = makeItem("Drop Shelf…", action: #selector(openDropShelf))
        menu.addItem(openClipHistoryItem)
        menu.addItem(openScratchpadItem)
        menu.addItem(openDropShelfItem)

        menu.addItem(.separator())

        // Screen Tools
        captureOCRItem = makeItem("Extract Text or QR Code…", action: #selector(triggerOCR))
        pinAreaItem = makeItem("Pin Screen Area…", action: #selector(triggerPinArea))
        pinAreaLiveItem = makeItem("Pin Screen Area Live…", action: #selector(triggerPinAreaLive))
        pinAreaLiveItem.isHidden = !PinFeeds.areSupported
        pickColorItem = makeItem("Pick Color…", action: #selector(triggerPickColor))
        screenRulerItem = makeItem("Measure on Screen…", action: #selector(triggerScreenRuler))
        closeAllPinsItem = makeItem("Close All Pins", action: #selector(closeAllPins))

        menu.addItem(captureOCRItem)
        menu.addItem(pinAreaItem)
        menu.addItem(pinAreaLiveItem)
        menu.addItem(pickColorItem)
        menu.addItem(screenRulerItem)
        menu.addItem(closeAllPinsItem)

        menu.addItem(.separator())

        // Window Layouts submenu
        layoutsMenuItem = NSMenuItem(title: "Window Layouts", action: nil, keyEquivalent: "")
        layoutsSubmenu = NSMenu()
        layoutsMenuItem.submenu = layoutsSubmenu
        menu.addItem(layoutsMenuItem)

        // Keep Awake submenu
        keepAwakeMenuItem = NSMenuItem(title: "Keep Awake: Off", action: nil, keyEquivalent: "")
        let awakeSubmenu = NSMenu()

        keepAwakeOffItem = makeItem("Off", action: #selector(keepAwakeOff))
        keepAwakeIndefItem = makeItem("Indefinitely", action: #selector(keepAwakeIndefinite))
        awakeSubmenu.addItem(keepAwakeOffItem)
        awakeSubmenu.addItem(.separator())
        awakeSubmenu.addItem(keepAwakeIndefItem)
        awakeSubmenu.addItem(makeItem("30 Minutes", action: #selector(keepAwake30Min)))
        awakeSubmenu.addItem(makeItem("1 Hour", action: #selector(keepAwake1Hour)))
        awakeSubmenu.addItem(makeItem("2 Hours", action: #selector(keepAwake2Hours)))

        keepAwakeMenuItem.submenu = awakeSubmenu
        menu.addItem(keepAwakeMenuItem)

        menu.addItem(.separator())

        let settingsItem = NSMenuItem(title: "Settings…", action: #selector(openSettings), keyEquivalent: ",")
        settingsItem.target = self
        menu.addItem(settingsItem)

        let quitItem = NSMenuItem(title: "Quit MacQoL", action: #selector(quitApp), keyEquivalent: "q")
        quitItem.target = self
        menu.addItem(quitItem)

        statusItem.menu = menu
        refreshMenuState()
    }

    private func makeItem(_ title: String, action: Selector) -> NSMenuItem {
        let item = NSMenuItem(title: title, action: action, keyEquivalent: "")
        item.target = self
        return item
    }

    /// `base` with `action`'s current shortcut appended, e.g. "Clipboard History… (⌃⌥V)".
    /// Shown as text on purpose: as a live key equivalent, pressing the shortcut while this menu is open
    /// could fire both the menu item and the global shortcut (and toggle Pause twice).
    private func title(_ base: String, showing action: HotkeyAction) -> String {
        guard action.isFeatureEnabled, let combo = Settings.shared.shortcut(for: action) else {
            return base
        }
        return "\(base) (\(combo.displayString))"
    }

    private func updateStatusIcon() {
        guard let button = statusItem.button else { return }
        let symbolName: String
        if !eventManager.isRunning {
            symbolName = "exclamationmark.triangle"
        } else if FeatureGate.shared.isPaused {
            symbolName = "pause.circle"
        } else if KeepAwakeManager.shared.isActive {
            symbolName = "cup.and.saucer.fill"
        } else {
            symbolName = "macwindow.on.rectangle"
        }

        if let image = NSImage(systemSymbolName: symbolName, accessibilityDescription: "MacQoL") {
            image.isTemplate = true
            button.image = image
        } else {
            button.title = eventManager.isRunning ? "QoL" : "QoL!"
        }
    }

    @objc private func stateDidChange() {
        refreshMenuState()
    }

    private func rebuildLayoutsSubmenu() {
        layoutsSubmenu.removeAllItems()
        let saved = WorkspaceManager.shared.snapshots
        if saved.isEmpty {
            let empty = NSMenuItem(title: "No Saved Layouts", action: nil, keyEquivalent: "")
            empty.isEnabled = false
            layoutsSubmenu.addItem(empty)
        } else {
            for (idx, snapshot) in saved.enumerated() {
                let shortcutAction: HotkeyAction? = switch idx {
                case 0: .applyWorkspace1
                case 1: .applyWorkspace2
                case 2: .applyWorkspace3
                default: nil
                }
                let itemTitle = shortcutAction.map { title(snapshot.name, showing: $0) } ?? snapshot.name
                let item = makeItem(itemTitle, action: #selector(applyLayoutFromMenu(_:)))
                item.tag = idx
                layoutsSubmenu.addItem(item)
            }
        }
        layoutsSubmenu.addItem(.separator())
        layoutsSubmenu.addItem(makeItem("Save Current Window Layout…", action: #selector(saveCurrentLayoutFromMenu)))
        layoutsSubmenu.addItem(makeItem("Manage Layouts…", action: #selector(openLayoutsSettings)))
    }

    private func refreshMenuState() {
        let paused = FeatureGate.shared.isPaused
        if AccessibilityHelper.access == .someApps {
            statusMenuItem.title = "Allowed for Some Apps Only…"
            statusMenuItem.isEnabled = true
        } else if eventManager.isRunning {
            statusMenuItem.title = paused ? "MacQoL — Paused" : "MacQoL — Active"
            statusMenuItem.isEnabled = false
        } else {
            statusMenuItem.title = "Grant “\(AccessibilityHelper.permissionName)”…"
            statusMenuItem.isEnabled = true
        }

        pauseItem.title = title(paused ? "Resume MacQoL" : "Pause MacQoL", showing: .togglePause)

        // "Disable in <App>" for whichever app is in front (opening this menu doesn't change that)
        if let app = NSWorkspace.shared.frontmostApplication,
           let bundleID = app.bundleIdentifier,
           bundleID != Bundle.main.bundleIdentifier {
            excludeAppItem.title = "Disable in \(app.localizedName ?? bundleID)"
            excludeAppItem.representedObject = bundleID
            excludeAppItem.state = Settings.shared.excludedBundleIDs.contains(bundleID) ? .on : .off
            excludeAppItem.isHidden = false
        } else {
            excludeAppItem.representedObject = nil
            excludeAppItem.isHidden = true
        }

        openClipHistoryItem.title = title("Clipboard History…", showing: .clipboardHistory)
        openScratchpadItem.title = title("Scratchpad…", showing: .toggleScratchpad)
        openDropShelfItem.title = title("Drop Shelf…", showing: .toggleDropShelf)
        captureOCRItem.title = title("Extract Text or QR Code…", showing: .extractText)
        pinAreaItem.title = title("Pin Screen Area…", showing: .pinArea)
        pinAreaLiveItem.title = title("Pin Screen Area Live…", showing: .pinAreaLive)
        pickColorItem.title = title("Pick Color…", showing: .pickColor)
        screenRulerItem.title = title("Measure on Screen…", showing: .screenRuler)

        let pinCount = ScreenToolsManager.shared.activePinCount
        closeAllPinsItem.isHidden = (pinCount == 0)
        closeAllPinsItem.title = "Close All Pins (\(pinCount))"

        rebuildLayoutsSubmenu()

        let awakeStatus = KeepAwakeManager.shared.statusDescription
        keepAwakeMenuItem.title = "Keep Awake: \(awakeStatus)"
        keepAwakeOffItem.state = KeepAwakeManager.shared.isActive ? .off : .on
        keepAwakeIndefItem.state = (awakeStatus == "On (Indefinite)") ? .on : .off

        updateStatusIcon()
    }

    // MARK: - NSMenuDelegate

    func menuWillOpen(_ menu: NSMenu) {
        refreshMenuState()
    }

    // MARK: - Permissions

    private func startOrPollPermissions() {
        if startPermittedFeatures() { return }

        AccessibilityHelper.requestAccessibilityPermission()
        if AccessibilityHelper.isAddedByHand {
            // Not right away: while a user logs in, macOS can deny for a moment what MacQoL is allowed to do
            DispatchQueue.main.asyncAfter(deadline: .now() + 3) {
                if !AccessibilityHelper.isTrusted {
                    PermissionGuide.shared.show()
                }
            }
        }
        refreshMenuState()
        pollPermission()
    }

    /// The mouse features are off already. Window shortcuts go too, so their keys reach the apps; everything comes
    /// back with the permission. Doesn't ask for it: the user just took it away, or macOS denies it for a moment.
    private func permissionLost() {
        isPermissionNoticed = false
        HotkeyManager.shared.refresh()
        refreshMenuState()
        pollPermission()
    }

    private func pollPermission() {
        permissionTimer?.invalidate()
        permissionTimer = Timer.scheduledTimer(withTimeInterval: 2.0, repeats: true) { [weak self] timer in
            guard let self else {
                timer.invalidate()
                return
            }
            if self.startPermittedFeatures() {
                timer.invalidate()
                self.permissionTimer = nil
            }
        }
    }

    /// Starts what needs the permission to control other apps, if MacQoL has it. False while the mouse features
    /// can't run: with only some apps allowed, macOS may refuse them.
    private func startPermittedFeatures() -> Bool {
        guard AccessibilityHelper.isTrusted else { return false }
        let isRunning = eventManager.start()
        if isRunning || !isPermissionNoticed {
            isPermissionNoticed = true
            // Shortcuts that act on other apps are only registered once it's granted (see
            // `HotkeyAction.needsAccessibility`)
            HotkeyManager.shared.refresh()
            refreshMenuState()
        }
        return isRunning
    }

    // MARK: - Actions (deferred after menu dismissal where UI opens)

    @objc private func requestPermission() {
        if PermissionGuide.isNeeded {
            DispatchQueue.main.async {
                PermissionGuide.shared.show()
            }
        } else {
            AccessibilityHelper.requestAccessibilityPermission()
            AccessibilityHelper.openPrivacySettings()
        }
    }

    @objc private func openSettings() {
        // Once the status menu has fully closed, so its dismissal can't push the new window back
        DispatchQueue.main.async {
            SettingsWindowController.shared.show(registry: HotkeyManager.shared)
        }
    }

    @objc private func openLayoutsSettings() {
        DispatchQueue.main.async {
            SettingsWindowController.shared.show(registry: HotkeyManager.shared, tab: .layouts)
        }
    }

    @objc private func saveCurrentLayoutFromMenu() {
        WorkspaceManager.shared.promptToSaveCurrentLayout()
    }

    @objc private func applyLayoutFromMenu(_ sender: NSMenuItem) {
        let index = sender.tag
        DispatchQueue.main.async {
            WorkspaceManager.shared.apply(at: index)
        }
    }

    @objc private func togglePause() {
        FeatureGate.shared.isPaused.toggle()
        HUDToast.show(FeatureGate.shared.isPaused ? "MacQoL paused" : "MacQoL resumed")
    }

    @objc private func toggleExcludeFrontmostApp() {
        guard let bundleID = excludeAppItem.representedObject as? String else { return }
        var excluded = Settings.shared.excludedBundleIDs
        if let index = excluded.firstIndex(of: bundleID) {
            excluded.remove(at: index)
        } else {
            excluded.append(bundleID)
        }
        Settings.shared.excludedBundleIDs = excluded
    }

    @objc private func openClipboardHistory() {
        DispatchQueue.main.async {
            ClipboardHistoryPanel.shared.show()
        }
    }

    @objc private func openScratchpad() {
        DispatchQueue.main.async {
            ScratchpadPanel.shared.show()
        }
    }

    @objc private func openDropShelf() {
        DispatchQueue.main.async {
            DropShelfWindow.shared.showNearCursor()
        }
    }

    @objc private func triggerOCR() {
        DispatchQueue.main.async {
            ScreenToolsManager.shared.captureAndOCR()
        }
    }

    @objc private func triggerPinArea() {
        DispatchQueue.main.async {
            ScreenToolsManager.shared.captureAndPin()
        }
    }

    @objc private func triggerPinAreaLive() {
        DispatchQueue.main.async {
            ScreenToolsManager.shared.captureAndPin(live: true)
        }
    }

    @objc private func triggerPickColor() {
        ColorPicker.pick()
    }

    @objc private func triggerScreenRuler() {
        ScreenRulerOverlay.shared.start()
    }

    @objc private func closeAllPins() {
        ScreenToolsManager.shared.closeAllPins()
    }

    @objc private func keepAwakeOff() {
        KeepAwakeManager.shared.disable()
    }

    @objc private func keepAwakeIndefinite() {
        KeepAwakeManager.shared.enable(durationSeconds: nil)
    }

    @objc private func keepAwake30Min() {
        KeepAwakeManager.shared.enable(durationSeconds: 30 * 60)
    }

    @objc private func keepAwake1Hour() {
        KeepAwakeManager.shared.enable(durationSeconds: 60 * 60)
    }

    @objc private func keepAwake2Hours() {
        KeepAwakeManager.shared.enable(durationSeconds: 120 * 60)
    }

    @objc private func quitApp() {
        NSApp.terminate(nil)
    }
}
