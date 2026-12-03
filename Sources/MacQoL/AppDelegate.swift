import Cocoa

final class AppDelegate: NSObject, NSApplicationDelegate, NSMenuDelegate {
    private var statusItem: NSStatusItem!
    private let eventManager = EventManager()
    private let plainTextPaster = PlainTextPaster(
        sendPaste: { didSend in SyntheticKeys.pasteAfterModifiersRelease(didSend: didSend) },
        didWritePasteboard: { ClipboardManager.shared.ignoreCurrentChangeCount() }
    )
    private var permissionTimer: Timer?

    private var statusMenuItem: NSMenuItem!
    private var pauseItem: NSMenuItem!
    private var excludeAppItem: NSMenuItem!

    // Quick Action items
    private var openClipHistoryItem: NSMenuItem!
    private var captureOCRItem: NSMenuItem!
    private var pinAreaItem: NSMenuItem!
    private var pickColorItem: NSMenuItem!
    private var closeAllPinsItem: NSMenuItem!

    // Keep Awake submenu
    private var keepAwakeMenuItem: NSMenuItem!
    private var keepAwakeOffItem: NSMenuItem!
    private var keepAwakeIndefItem: NSMenuItem!

    // Feature toggles
    private var doubleClickItem: NSMenuItem!
    private var dragSnapItem: NSMenuItem!
    private var unsnapOnDragItem: NSMenuItem!
    private var modifierDragItem: NSMenuItem!
    private var snapShortcutsItem: NSMenuItem!

    private var invertScrollItem: NSMenuItem!
    private var smoothScrollItem: NSMenuItem!
    private var sideButtonsItem: NSMenuItem!
    private var plainTextPasteItem: NSMenuItem!
    private var clipboardHistoryToggleItem: NSMenuItem!
    private var screenToolsToggleItem: NSMenuItem!

    private var launchAtLoginItem: NSMenuItem!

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
        HotkeyManager.shared.onAction = { [weak self] action in
            self?.perform(action)
        }

        ClipboardManager.shared.startMonitoring()
        setupStatusItem()

        let center = NotificationCenter.default
        center.addObserver(self, selector: #selector(stateDidChange), name: Settings.didChangeNotification, object: nil)
        center.addObserver(self, selector: #selector(stateDidChange), name: FeatureGate.didChangeNotification, object: nil)

        // Shortcuts don't need Accessibility permission; the mouse features do (event tap)
        HotkeyManager.shared.start()
        startOrPollPermissions()
    }

    func applicationWillTerminate(_ notification: Notification) {
        permissionTimer?.invalidate()
        ClipboardManager.shared.stopMonitoring()
        ClipboardManager.shared.flushPendingWrites()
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
        case .extractText:
            ScreenToolsManager.shared.captureAndOCR()
        case .pinArea:
            ScreenToolsManager.shared.captureAndPin()
        case .pickColor:
            ColorPicker.pick()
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
        case .togglePause:
            // Pausing re-registers every hot key; don't do that inside this hot key's own Carbon callback
            DispatchQueue.main.async { [weak self] in
                self?.togglePause()
            }
        }
    }

    // MARK: - Menu Bar Setup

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

        // Quick Actions (Clipboard History, OCR, Pin); refreshMenuState adds the current shortcuts to the titles
        openClipHistoryItem = makeItem("Clipboard History…", action: #selector(openClipboardHistory))
        captureOCRItem = makeItem("Extract Text or QR Code…", action: #selector(triggerOCR))
        pinAreaItem = makeItem("Pin Screen Area…", action: #selector(triggerPinArea))
        pickColorItem = makeItem("Pick Color…", action: #selector(triggerPickColor))
        closeAllPinsItem = makeItem("Close All Pins", action: #selector(closeAllPins))

        menu.addItem(openClipHistoryItem)
        menu.addItem(captureOCRItem)
        menu.addItem(pinAreaItem)
        menu.addItem(pickColorItem)
        menu.addItem(closeAllPinsItem)

        menu.addItem(.separator())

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

        // Windows section
        doubleClickItem = makeItem("Double-Click Titlebar to Maximize", action: #selector(toggleDoubleClick))
        dragSnapItem = makeItem("Drag-to-Edge Window Snapping", action: #selector(toggleDragSnap))
        unsnapOnDragItem = makeItem("Unsnap Window on Drag", action: #selector(toggleUnsnapOnDrag))
        modifierDragItem = makeItem("⌃⌘ + Drag to Move / Resize", action: #selector(toggleModifierDrag))
        snapShortcutsItem = makeItem("Window Snapping Shortcuts", action: #selector(toggleSnapShortcuts))

        menu.addItem(doubleClickItem)
        menu.addItem(dragSnapItem)
        menu.addItem(unsnapOnDragItem)
        menu.addItem(modifierDragItem)
        menu.addItem(snapShortcutsItem)

        menu.addItem(.separator())

        // Mouse, Clipboard & Screen section
        invertScrollItem = makeItem("Invert Mouse Scroll Wheel", action: #selector(toggleInvertScroll))
        smoothScrollItem = makeItem("Smooth Mouse Scrolling", action: #selector(toggleSmoothScroll))
        sideButtonsItem = makeItem("Mouse Side Buttons (Back / Forward)", action: #selector(toggleSideButtons))
        plainTextPasteItem = makeItem("Plain-Text Paste Shortcut", action: #selector(togglePlainTextPaste))
        clipboardHistoryToggleItem = makeItem("Record Clipboard History", action: #selector(toggleClipboardHistory))
        screenToolsToggleItem = makeItem("Screen Tool Shortcuts (OCR, Pin, Color Picker)", action: #selector(toggleScreenTools))
        let clearHistoryItem = makeItem("Clear Clipboard History", action: #selector(clearClipboardHistory))

        menu.addItem(invertScrollItem)
        menu.addItem(smoothScrollItem)
        menu.addItem(sideButtonsItem)
        menu.addItem(plainTextPasteItem)
        menu.addItem(clipboardHistoryToggleItem)
        menu.addItem(screenToolsToggleItem)
        menu.addItem(clearHistoryItem)

        menu.addItem(.separator())

        launchAtLoginItem = makeItem("Launch at Login", action: #selector(toggleLaunchAtLogin))
        menu.addItem(launchAtLoginItem)

        let settingsItem = NSMenuItem(title: "Settings…", action: #selector(openSettings), keyEquivalent: ",")
        settingsItem.target = self
        menu.addItem(settingsItem)

        menu.addItem(.separator())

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

    private func refreshMenuState() {
        let paused = FeatureGate.shared.isPaused
        if eventManager.isRunning {
            statusMenuItem.title = paused ? "MacQoL — Paused" : "MacQoL — Active"
            statusMenuItem.isEnabled = false
        } else {
            statusMenuItem.title = "Grant Accessibility Permission…"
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
        captureOCRItem.title = title("Extract Text or QR Code…", showing: .extractText)
        pinAreaItem.title = title("Pin Screen Area…", showing: .pinArea)
        pickColorItem.title = title("Pick Color…", showing: .pickColor)

        let pinCount = ScreenToolsManager.shared.activePinCount
        closeAllPinsItem.isHidden = (pinCount == 0)
        closeAllPinsItem.title = "Close All Pins (\(pinCount))"

        keepAwakeMenuItem.title = "Keep Awake: \(KeepAwakeManager.shared.statusDescription)"
        keepAwakeOffItem.state = KeepAwakeManager.shared.isActive ? .off : .on

        doubleClickItem.state = Settings.shared.doubleClickMaximize ? .on : .off
        dragSnapItem.state = Settings.shared.dragToSnap ? .on : .off
        unsnapOnDragItem.state = Settings.shared.unsnapOnDrag ? .on : .off
        modifierDragItem.state = Settings.shared.modifierDrag ? .on : .off
        snapShortcutsItem.state = Settings.shared.snapShortcuts ? .on : .off

        invertScrollItem.state = Settings.shared.invertMouseScroll ? .on : .off
        smoothScrollItem.state = Settings.shared.smoothMouseScroll ? .on : .off
        sideButtonsItem.state = Settings.shared.mouseSideButtons ? .on : .off
        plainTextPasteItem.state = Settings.shared.plainTextPaste ? .on : .off
        clipboardHistoryToggleItem.state = Settings.shared.clipboardHistory ? .on : .off
        screenToolsToggleItem.state = Settings.shared.screenTools ? .on : .off

        launchAtLoginItem.state = Settings.shared.launchAtLogin ? .on : .off
        updateStatusIcon()
    }

    // MARK: - NSMenuDelegate

    func menuWillOpen(_ menu: NSMenu) {
        refreshMenuState()
    }

    // MARK: - Permissions

    /// Shortcuts that act on other apps are only registered once Accessibility is granted (see
    /// `HotkeyAction.needsAccessibility`), so registration is refreshed when the permission arrives.
    private func startOrPollPermissions() {
        if AccessibilityHelper.isTrusted && eventManager.start() {
            permissionTimer?.invalidate()
            permissionTimer = nil
            HotkeyManager.shared.refresh()
            refreshMenuState()
            return
        }

        AccessibilityHelper.requestAccessibilityPermission()
        refreshMenuState()

        permissionTimer?.invalidate()
        permissionTimer = Timer.scheduledTimer(withTimeInterval: 2.0, repeats: true) { [weak self] timer in
            guard let self else {
                timer.invalidate()
                return
            }
            if AccessibilityHelper.isTrusted && self.eventManager.start() {
                timer.invalidate()
                self.permissionTimer = nil
                HotkeyManager.shared.refresh()
                self.refreshMenuState()
            }
        }
    }

    // MARK: - Actions

    @objc private func requestPermission() {
        AccessibilityHelper.requestAccessibilityPermission()
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility") {
            NSWorkspace.shared.open(url)
        }
    }

    @objc private func openSettings() {
        // Once the status menu has fully closed, so its dismissal can't push the new window back
        DispatchQueue.main.async {
            SettingsWindowController.shared.show(registry: HotkeyManager.shared)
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
        ClipboardHistoryPanel.shared.show()
    }

    @objc private func triggerOCR() {
        ScreenToolsManager.shared.captureAndOCR()
    }

    @objc private func triggerPinArea() {
        ScreenToolsManager.shared.captureAndPin()
    }

    @objc private func triggerPickColor() {
        ColorPicker.pick()
    }

    @objc private func closeAllPins() {
        ScreenToolsManager.shared.closeAllPins()
    }

    @objc private func clearClipboardHistory() {
        let keptPinned = ClipboardManager.shared.clearAll()
        switch keptPinned {
        case 0: HUDToast.show("Clipboard history cleared")
        case 1: HUDToast.show("Clipboard history cleared (1 pinned item kept)")
        default: HUDToast.show("Clipboard history cleared (\(keptPinned) pinned items kept)")
        }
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

    // Settings setters post a change notification, which refreshes the menu (stateDidChange)

    @objc private func toggleDoubleClick() {
        Settings.shared.doubleClickMaximize.toggle()
    }

    @objc private func toggleDragSnap() {
        Settings.shared.dragToSnap.toggle()
    }

    @objc private func toggleUnsnapOnDrag() {
        Settings.shared.unsnapOnDrag.toggle()
    }

    @objc private func toggleModifierDrag() {
        Settings.shared.modifierDrag.toggle()
    }

    @objc private func toggleSnapShortcuts() {
        Settings.shared.snapShortcuts.toggle()
    }

    @objc private func toggleInvertScroll() {
        Settings.shared.invertMouseScroll.toggle()
    }

    @objc private func toggleSmoothScroll() {
        Settings.shared.smoothMouseScroll.toggle()
    }

    @objc private func toggleSideButtons() {
        Settings.shared.mouseSideButtons.toggle()
    }

    @objc private func togglePlainTextPaste() {
        Settings.shared.plainTextPaste.toggle()
    }

    @objc private func toggleClipboardHistory() {
        Settings.shared.clipboardHistory.toggle()
    }

    @objc private func toggleScreenTools() {
        Settings.shared.screenTools.toggle()
    }

    @objc private func toggleLaunchAtLogin() {
        Settings.shared.launchAtLogin.toggle()
    }

    @objc private func quitApp() {
        NSApp.terminate(nil)
    }
}
