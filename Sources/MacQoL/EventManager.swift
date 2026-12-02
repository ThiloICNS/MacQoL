import Cocoa
import ApplicationServices
import Carbon

final class EventManager {
    private var eventTap: CFMachPort?
    private var runLoopSource: CFRunLoopSource?
    private var watchdogTimer: Timer?
    private var observersInstalled = false
    private let previewOverlay = PreviewOverlay()
    private let smoothScroller = SmoothScroller()

    // Double-click state
    private var swallowNextLeftMouseUp = false

    // Side button state
    private var swallowedSideButton: Int64?

    // Modifier-drag (⌃⌘ + Left/Right drag) state
    private enum ModifierDragMode {
        case move
        case resize
    }
    private var modDragMode: ModifierDragMode?
    private var modDragWindow: AXUIElement?
    private var modDragInitialFrame: CGRect?
    private var modDragStartPoint: CGPoint = .zero

    // Titlebar drag-to-snap state
    private var trackedWindow: AXUIElement?
    private var initialWindowFrame: CGRect?
    private var mouseDownPoint: CGPoint = .zero
    private var isConfirmedWindowDrag = false
    private var activeSnap: (SnapZone, NSScreen)?
    private var lastDragCheckTime: CFAbsoluteTime = 0

    var isRunning: Bool {
        eventTap != nil
    }

    @discardableResult
    func start() -> Bool {
        guard eventTap == nil else { return true }
        guard AccessibilityHelper.isTrusted else { return false }

        let mask: CGEventMask =
            (1 << CGEventType.scrollWheel.rawValue) |
            (1 << CGEventType.leftMouseDown.rawValue) |
            (1 << CGEventType.leftMouseDragged.rawValue) |
            (1 << CGEventType.leftMouseUp.rawValue) |
            (1 << CGEventType.rightMouseDown.rawValue) |
            (1 << CGEventType.rightMouseDragged.rawValue) |
            (1 << CGEventType.rightMouseUp.rawValue) |
            (1 << CGEventType.otherMouseDown.rawValue) |
            (1 << CGEventType.otherMouseUp.rawValue) |
            (1 << CGEventType.keyDown.rawValue)

        let userInfo = Unmanaged.passUnretained(self).toOpaque()

        guard let tap = CGEvent.tapCreate(
            tap: .cgSessionEventTap,
            place: .headInsertEventTap,
            options: .defaultTap,
            eventsOfInterest: mask,
            callback: { proxy, type, event, refcon -> Unmanaged<CGEvent>? in
                guard let refcon else {
                    return Unmanaged.passUnretained(event)
                }
                let manager = Unmanaged<EventManager>.fromOpaque(refcon).takeUnretainedValue()
                return manager.handleEvent(proxy: proxy, type: type, event: event)
            },
            userInfo: userInfo
        ) else {
            NSLog("MacQoL: Failed to create CGEventTap.")
            return false
        }

        let source = CFMachPortCreateRunLoopSource(kCFAllocatorDefault, tap, 0)
        CFRunLoopAddSource(CFRunLoopGetMain(), source, .commonModes)
        CGEvent.tapEnable(tap: tap, enable: true)

        self.eventTap = tap
        self.runLoopSource = source
        installSystemObserversIfNeeded()
        startWatchdog()
        return true
    }

    func stop() {
        watchdogTimer?.invalidate()
        watchdogTimer = nil
        tearDownTap()
    }

    private func tearDownTap() {
        smoothScroller.stop()
        if let tap = eventTap {
            CGEvent.tapEnable(tap: tap, enable: false)
        }
        if let source = runLoopSource {
            CFRunLoopRemoveSource(CFRunLoopGetMain(), source, .commonModes)
        }
        eventTap = nil
        runLoopSource = nil
        resetDragState()
        resetModifierDragState()
    }

    private func restartTap() {
        guard AccessibilityHelper.isTrusted else { return }
        tearDownTap()
        _ = start()
    }

    private func installSystemObserversIfNeeded() {
        guard !observersInstalled else { return }
        observersInstalled = true

        let wsCenter = NSWorkspace.shared.notificationCenter
        wsCenter.addObserver(forName: NSWorkspace.didWakeNotification, object: nil, queue: .main) { [weak self] _ in
            AccessibilityHelper.handleScreenConfigurationChanged()
            self?.restartTap()
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.0) { [weak self] in
                self?.ensureTapEnabled()
            }
        }
        wsCenter.addObserver(forName: NSWorkspace.screensDidWakeNotification, object: nil, queue: .main) { [weak self] _ in
            AccessibilityHelper.handleScreenConfigurationChanged()
            self?.ensureTapEnabled()
        }

        NotificationCenter.default.addObserver(
            forName: NSApplication.didChangeScreenParametersNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            AccessibilityHelper.handleScreenConfigurationChanged()
            self?.restartTap()
        }
    }

    private func startWatchdog() {
        watchdogTimer?.invalidate()
        watchdogTimer = Timer.scheduledTimer(withTimeInterval: 15.0, repeats: true) { [weak self] _ in
            self?.ensureTapEnabled()
        }
    }

    private func ensureTapEnabled() {
        if let tap = eventTap {
            if !CGEvent.tapIsEnabled(tap: tap) {
                CGEvent.tapEnable(tap: tap, enable: true)
            }
        } else if AccessibilityHelper.isTrusted {
            _ = start()
        }
    }

    // MARK: - Event Dispatch

    private func handleEvent(proxy: CGEventTapProxy, type: CGEventType, event: CGEvent) -> Unmanaged<CGEvent>? {
        if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
            if let tap = eventTap {
                CGEvent.tapEnable(tap: tap, enable: true)
            }
            return Unmanaged.passUnretained(event)
        }

        // Ignore synthetic events posted by MacQoL itself
        if event.getIntegerValueField(.eventSourceUserData) == SmoothScroller.syntheticEventTag {
            return Unmanaged.passUnretained(event)
        }

        switch type {
        case .scrollWheel:
            if handleScrollWheel(event) {
                return nil
            }
            return Unmanaged.passUnretained(event)

        case .leftMouseDown:
            if handleLeftMouseDown(event) {
                return nil
            }
            return Unmanaged.passUnretained(event)

        case .leftMouseDragged:
            if handleLeftMouseDragged(event) {
                return nil
            }
            return Unmanaged.passUnretained(event)

        case .leftMouseUp:
            if ScreenToolsManager.shared.isCapturing {
                ScreenToolsManager.shared.recordCaptureMouseUp(quartzPoint: event.location)
                return Unmanaged.passUnretained(event)
            }
            if swallowNextLeftMouseUp {
                swallowNextLeftMouseUp = false
                return nil
            }
            if modDragMode == .move {
                resetModifierDragState()
                return nil
            }
            handleLeftMouseUp()
            return Unmanaged.passUnretained(event)

        case .rightMouseDown:
            if handleRightMouseDown(event) {
                return nil
            }
            return Unmanaged.passUnretained(event)

        case .rightMouseDragged:
            if handleRightMouseDragged(event) {
                return nil
            }
            return Unmanaged.passUnretained(event)

        case .rightMouseUp:
            if modDragMode == .resize {
                resetModifierDragState()
                return nil
            }
            return Unmanaged.passUnretained(event)

        case .otherMouseDown:
            if handleOtherMouseDown(event) {
                return nil
            }
            return Unmanaged.passUnretained(event)

        case .otherMouseUp:
            let btn = event.getIntegerValueField(.mouseEventButtonNumber)
            if swallowedSideButton == btn {
                swallowedSideButton = nil
                return nil
            }
            return Unmanaged.passUnretained(event)

        case .keyDown:
            if handleKeyDown(event) {
                return nil
            }
            return Unmanaged.passUnretained(event)

        default:
            return Unmanaged.passUnretained(event)
        }
    }

    // MARK: - 1. Mouse-Only Scroll Wheel Inversion & Smooth Scrolling

    /// Returns `true` if the raw scroll event was consumed by SmoothScroller.
    private func handleScrollWheel(_ event: CGEvent) -> Bool {
        // 0 = discrete notched mouse scroll wheel; 1 = continuous trackpad / Magic Mouse
        let isContinuous = event.getIntegerValueField(.scrollWheelEventIsContinuous)
        guard isContinuous == 0 else { return false }

        let invert = Settings.shared.invertMouseScroll
        let smooth = Settings.shared.smoothMouseScroll
        guard invert || smooth else { return false }

        let delta1 = event.getIntegerValueField(.scrollWheelEventDeltaAxis1)
        let delta2 = event.getIntegerValueField(.scrollWheelEventDeltaAxis2)
        let pointDelta1 = event.getIntegerValueField(.scrollWheelEventPointDeltaAxis1)
        let fixedDelta1 = event.getDoubleValueField(.scrollWheelEventFixedPtDeltaAxis1)

        if smooth {
            let signedY = Double(invert ? -delta1 : delta1)
            let signedX = Double(delta2)
            if signedY != 0 || signedX != 0 {
                smoothScroller.enqueue(deltaY: signedY, deltaX: signedX, flags: event.flags)
                return true
            }
            return false
        }

        // Non-smooth inversion only
        if invert && (delta1 != 0 || pointDelta1 != 0 || fixedDelta1 != 0) {
            event.setIntegerValueField(.scrollWheelEventDeltaAxis1, value: -delta1)
            event.setIntegerValueField(.scrollWheelEventPointDeltaAxis1, value: -pointDelta1)
            event.setDoubleValueField(.scrollWheelEventFixedPtDeltaAxis1, value: -fixedDelta1)
        }
        return false
    }

    // MARK: - 2. Mouse Side Buttons (Back / Forward)

    private func isGermanKeyboardLayout() -> Bool {
        guard let source = TISCopyCurrentKeyboardInputSource()?.takeRetainedValue(),
              let idPtr = TISGetInputSourceProperty(source, kTISPropertyInputSourceID) else {
            return false
        }
        let id = Unmanaged<CFString>.fromOpaque(idPtr).takeUnretainedValue() as String
        return id.localizedCaseInsensitiveContains("German")
    }

    private func handleOtherMouseDown(_ event: CGEvent) -> Bool {
        guard Settings.shared.mouseSideButtons else { return false }
        let button = event.getIntegerValueField(.mouseEventButtonNumber)

        // Button 3 = Side Back, Button 4 = Side Forward
        guard button == 3 || button == 4 else { return false }
        let isBack = (button == 3)
        swallowedSideButton = button

        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            let bundleID = NSWorkspace.shared.frontmostApplication?.bundleIdentifier ?? ""

            if bundleID == "com.apple.finder" {
                // Finder uses ⌘Ö / ⌘Ä on German layouts, ⌘[ / ⌘] on US/ANSI layouts
                if self.isGermanKeyboardLayout() {
                    self.postKeyStroke(keyCode: isBack ? 41 : 39, flags: .maskCommand)
                } else {
                    self.postKeyStroke(keyCode: isBack ? 33 : 30, flags: .maskCommand)
                }
            } else {
                // ⌘← / ⌘→ works across all browsers and keyboard layouts
                self.postKeyStroke(keyCode: isBack ? 123 : 124, flags: .maskCommand)
            }
        }
        return true
    }

    // MARK: - 3. Modifier + Drag (⌃⌘ + Left Move / Right Resize)

    private func isModifierDragActive(_ flags: CGEventFlags) -> Bool {
        guard Settings.shared.modifierDrag else { return false }
        let mods = flags.intersection([.maskCommand, .maskControl, .maskAlternate, .maskShift])
        return mods == [.maskControl, .maskCommand]
    }

    private func beginModifierDrag(mode: ModifierDragMode, at loc: CGPoint) -> Bool {
        guard let hit = AccessibilityHelper.element(atQuartzPoint: loc),
              let window = AccessibilityHelper.windowElement(from: hit),
              let winFrame = AccessibilityHelper.frame(of: window) else {
            return false
        }
        if mode == .resize && !AccessibilityHelper.isResizableStandardWindow(window) {
            return false
        }

        modDragMode = mode
        modDragWindow = window
        modDragInitialFrame = winFrame
        modDragStartPoint = loc
        return true
    }

    private func handleRightMouseDown(_ event: CGEvent) -> Bool {
        guard isModifierDragActive(event.flags) else { return false }
        return beginModifierDrag(mode: .resize, at: event.location)
    }

    private func handleRightMouseDragged(_ event: CGEvent) -> Bool {
        guard modDragMode == .resize,
              let window = modDragWindow,
              let initial = modDragInitialFrame else {
            return false
        }
        let loc = event.location
        let newW = max(220, initial.width + (loc.x - modDragStartPoint.x))
        let newH = max(140, initial.height + (loc.y - modDragStartPoint.y))
        AccessibilityHelper.setSize(CGSize(width: newW, height: newH), of: window)
        return true
    }

    private func resetModifierDragState() {
        modDragMode = nil
        modDragWindow = nil
        modDragInitialFrame = nil
    }

    // MARK: - 4. Double-Click Titlebar, Drag-to-Snap & Unsnap on Drag

    private func handleLeftMouseDown(_ event: CGEvent) -> Bool {
        let loc = event.location

        if ScreenToolsManager.shared.isCapturing {
            ScreenToolsManager.shared.recordCaptureMouseDown(quartzPoint: loc)
            return false
        }

        let clickCount = event.getIntegerValueField(.mouseEventClickState)

        resetDragState()
        resetModifierDragState()

        // ⌃⌘ + Left-Drag -> Move window from anywhere
        if clickCount == 1 && isModifierDragActive(event.flags) {
            if beginModifierDrag(mode: .move, at: loc) {
                return true
            }
        }

        // Double-click on titlebar -> maximize / restore (supports rapid back-to-back double-clicks)
        if clickCount >= 2 && clickCount % 2 == 0 && Settings.shared.doubleClickMaximize {
            if let window = AccessibilityHelper.titlebarWindow(atQuartzPoint: loc) {
                swallowNextLeftMouseUp = true
                DispatchQueue.main.async {
                    AccessibilityHelper.toggleMaximize(window: window)
                }
                return true
            }
            return false
        }

        // Single-click potential window drag start (for Drag-to-Snap and/or Unsnap-on-Drag)
        if clickCount == 1 && (Settings.shared.dragToSnap || Settings.shared.unsnapOnDrag) {
            if let hit = AccessibilityHelper.element(atQuartzPoint: loc),
               let window = AccessibilityHelper.windowElement(from: hit),
               AccessibilityHelper.isResizableStandardWindow(window),
               let winFrame = AccessibilityHelper.frame(of: window) {
                let relY = loc.y - winFrame.minY
                if relY >= 0 && relY <= 64 {
                    trackedWindow = window
                    initialWindowFrame = winFrame
                    mouseDownPoint = loc
                    lastDragCheckTime = CFAbsoluteTimeGetCurrent()
                }
            }
        }

        return false
    }

    private func handleLeftMouseDragged(_ event: CGEvent) -> Bool {
        // Handle active ⌃⌘ move
        if modDragMode == .move,
           let window = modDragWindow,
           let initial = modDragInitialFrame {
            let loc = event.location
            let newOrigin = CGPoint(
                x: initial.origin.x + (loc.x - modDragStartPoint.x),
                y: initial.origin.y + (loc.y - modDragStartPoint.y)
            )
            AccessibilityHelper.setPosition(newOrigin, of: window)
            return true
        }

        guard let window = trackedWindow,
              let initialFrame = initialWindowFrame else {
            return false
        }

        let loc = event.location

        if !isConfirmedWindowDrag {
            let mouseDist = hypot(loc.x - mouseDownPoint.x, loc.y - mouseDownPoint.y)
            guard mouseDist >= 10 else { return false }

            let now = CFAbsoluteTimeGetCurrent()
            guard now - lastDragCheckTime >= 0.025 else { return false }
            lastDragCheckTime = now

            guard let currentFrame = AccessibilityHelper.frame(of: window) else {
                resetDragState()
                return false
            }

            let moved = abs(currentFrame.origin.x - initialFrame.origin.x) > 2 ||
                        abs(currentFrame.origin.y - initialFrame.origin.y) > 2
            let resized = abs(currentFrame.size.width - initialFrame.size.width) > 2 ||
                          abs(currentFrame.size.height - initialFrame.size.height) > 2

            if moved && !resized {
                isConfirmedWindowDrag = true

                // Unsnap back to original size when dragging a snapped/maximized window away
                if Settings.shared.unsnapOnDrag {
                    if let restored = AccessibilityHelper.unsnapForDrag(
                        window: window,
                        initialFrame: initialFrame,
                        mouseDownPoint: mouseDownPoint,
                        currentCursor: loc
                    ) {
                        initialWindowFrame = restored
                    }
                }
            } else if resized || mouseDist > 28 {
                resetDragState()
                return false
            } else {
                return false
            }
        }

        guard Settings.shared.dragToSnap else { return false }

        // Window is actively being dragged: check snap zones
        if let detected = SnapZone.detect(atQuartzPoint: loc) {
            if activeSnap?.0 != detected.0 || activeSnap?.1 != detected.1 {
                activeSnap = detected
                let targetAppKit = detected.0.targetAppKitFrame(on: detected.1)
                DispatchQueue.main.async { [weak self] in
                    self?.previewOverlay.show(frame: targetAppKit)
                }
            }
        } else if activeSnap != nil {
            activeSnap = nil
            DispatchQueue.main.async { [weak self] in
                self?.previewOverlay.hide()
            }
        }

        return false
    }

    private func handleLeftMouseUp() {
        defer { resetDragState() }

        guard Settings.shared.dragToSnap,
              isConfirmedWindowDrag,
              let (zone, screen) = activeSnap,
              let window = trackedWindow else {
            return
        }

        let origFrame = initialWindowFrame
        DispatchQueue.main.async { [weak self] in
            self?.previewOverlay.hide()
            AccessibilityHelper.snap(window: window, to: zone, on: screen, originalFrame: origFrame)
        }
    }

    private func resetDragState() {
        trackedWindow = nil
        initialWindowFrame = nil
        isConfirmedWindowDrag = false
        if activeSnap != nil {
            activeSnap = nil
            DispatchQueue.main.async { [weak self] in
                self?.previewOverlay.hide()
            }
        }
    }

    // MARK: - 5. Keyboard Shortcuts (Clipboard History, OCR, Pin, Snapping & ⌘⇧V)

    private func handleKeyDown(_ event: CGEvent) -> Bool {
        let keyCode = event.getIntegerValueField(.keyboardEventKeycode)
        let mods = event.flags.intersection([.maskCommand, .maskControl, .maskAlternate, .maskShift])

        // Clipboard History Popup: ⌃⌥V (keyCode 9 = 'v')
        if Settings.shared.clipboardHistory && mods == [.maskControl, .maskAlternate] && keyCode == 9 {
            DispatchQueue.main.async {
                ClipboardHistoryPanel.shared.toggle()
            }
            return true
        }

        // Screen Tools: ⌘⇧2 = Instant OCR (keyCode 19), ⌘⇧6 = Pin Screenshot (keyCode 22)
        if Settings.shared.screenTools && mods == [.maskCommand, .maskShift] {
            if keyCode == 19 {
                DispatchQueue.main.async {
                    ScreenToolsManager.shared.captureAndOCR()
                }
                return true
            }
            if keyCode == 22 {
                DispatchQueue.main.async {
                    ScreenToolsManager.shared.captureAndPin()
                }
                return true
            }
        }

        // Plain-Text-Paste: ⌘⇧V (keyCode 9 = 'v')
        if Settings.shared.plainTextPaste && mods == [.maskCommand, .maskShift] && keyCode == 9 {
            DispatchQueue.main.async { [weak self] in
                self?.performPlainTextPaste()
            }
            return true
        }

        guard Settings.shared.snapShortcuts else { return false }

        // Snapping shortcuts: ⌃⌥ + Arrows / C
        if mods == [.maskControl, .maskAlternate] {
            switch keyCode {
            case 123: // ← Left Half
                DispatchQueue.main.async { AccessibilityHelper.snapFocusedWindow(to: .leftHalf) }
                return true
            case 124: // → Right Half
                DispatchQueue.main.async { AccessibilityHelper.snapFocusedWindow(to: .rightHalf) }
                return true
            case 126: // ↑ Maximize
                DispatchQueue.main.async { AccessibilityHelper.snapFocusedWindow(to: .maximize) }
                return true
            case 125: // ↓ Restore / Center
                DispatchQueue.main.async { AccessibilityHelper.restoreOrCenterFocusedWindow() }
                return true
            case 8:   // C Center
                DispatchQueue.main.async { AccessibilityHelper.centerFocusedWindow() }
                return true
            default:
                break
            }
        }

        // Move window between monitors: ⌃⌥⌘ + ← / →
        if mods == [.maskControl, .maskAlternate, .maskCommand] {
            switch keyCode {
            case 123: // ← Previous Monitor
                DispatchQueue.main.async { AccessibilityHelper.moveFocusedWindowToScreen(direction: -1) }
                return true
            case 124: // → Next Monitor
                DispatchQueue.main.async { AccessibilityHelper.moveFocusedWindowToScreen(direction: 1) }
                return true
            default:
                break
            }
        }

        return false
    }

    // MARK: - Plain-Text-Paste Helper

    private func performPlainTextPaste() {
        let pb = NSPasteboard.general
        guard let plainText = pb.string(forType: .string) else {
            // Nothing text-like on clipboard; fall back to normal paste
            postKeyStroke(keyCode: 9, flags: .maskCommand)
            return
        }

        // Snapshot existing pasteboard items so rich content can be restored afterwards
        let savedItems: [[NSPasteboard.PasteboardType: Data]] = (pb.pasteboardItems ?? []).map { item in
            var dict: [NSPasteboard.PasteboardType: Data] = [:]
            for type in item.types {
                if let data = item.data(forType: type) {
                    dict[type] = data
                }
            }
            return dict
        }

        pb.clearContents()
        pb.setString(plainText, forType: .string)
        pb.setData(Data(), forType: ClipboardManager.transientType)
        ClipboardManager.shared.ignoreCurrentChangeCount()
        let expectedChangeCount = pb.changeCount

        postKeyStroke(keyCode: 9, flags: .maskCommand)

        // Restore original rich clipboard after target app has read the plain text
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.18) {
            guard pb.changeCount == expectedChangeCount, !savedItems.isEmpty else { return }
            pb.clearContents()
            let restoredObjects: [NSPasteboardItem] = savedItems.map { dict in
                let item = NSPasteboardItem()
                for (type, data) in dict {
                    item.setData(data, forType: type)
                }
                return item
            }
            pb.writeObjects(restoredObjects)
            ClipboardManager.shared.ignoreCurrentChangeCount()
        }
    }

    func sendSyntheticPaste() {
        postKeyStroke(keyCode: 9, flags: .maskCommand)
    }

    private func postKeyStroke(keyCode: CGKeyCode, flags: CGEventFlags) {
        guard let down = CGEvent(keyboardEventSource: nil, virtualKey: keyCode, keyDown: true),
              let up = CGEvent(keyboardEventSource: nil, virtualKey: keyCode, keyDown: false) else {
            return
        }
        down.flags = flags
        up.flags = flags
        down.setIntegerValueField(.eventSourceUserData, value: SmoothScroller.syntheticEventTag)
        up.setIntegerValueField(.eventSourceUserData, value: SmoothScroller.syntheticEventTag)
        down.post(tap: .cghidEventTap)
        up.post(tap: .cghidEventTap)
    }
}
