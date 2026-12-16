import Cocoa
import ApplicationServices

final class EventManager {
    private var eventTap: CFMachPort?
    private var runLoopSource: CFRunLoopSource?
    private var watchdogTimer: Timer?
    private var permissionTimer: Timer?
    private var observersInstalled = false
    private var isTapFailureLogged = false
    private let previewOverlay = PreviewOverlay()
    private let smoothScroller = SmoothScroller()

    // Double-click state
    private var swallowNextLeftMouseUp = false
    private var titlebarDoubleClick = TitlebarDoubleClick<AXUIElement>(isSame: AccessibilityHelper.isSameWindow)

    // Side button state
    private var swallowedSideButton: Int64?

    /// Called on the main thread when the user shakes the mouse while dragging files/images/text.
    var onDragShakeDetected: ((CGPoint) -> Void)?

    // Modifier-drag (⌃⌘ + Left/Right drag) state
    private enum ModifierDragMode {
        case move
        case resize
    }
    private var modDragMode: ModifierDragMode?
    private var modDragWindow: AXUIElement?
    private var modDragInitialFrame: CGRect?
    private var modDragStartPoint: CGPoint = .zero
    /// The press's modifiers, and whether the mouse has moved since: a press that never becomes a drag is
    /// a plain ⌃⌘-click (Xcode's "jump to definition", say), which goes to the app on release
    private var modDragFlags: CGEventFlags = []
    private var modDragHasMoved = false
    private var lastModDragApplyTime: CFAbsoluteTime = 0
    /// The latest drag position not applied yet (skipped by the rate limit).
    private var pendingModDragLocation: CGPoint?

    // Titlebar drag-to-snap state
    private var trackedWindow: AXUIElement?
    private var initialWindowFrame: CGRect?
    /// True original frame preserved across an unsnap-then-resnap in a single drag
    private var preservedPreSnapFrame: CGRect?
    /// The window server's ID and frame for the tracked window at mouse-down, to spot it moving
    private var trackedWindowID: CGWindowID?
    private var initialServerFrame: CGRect?
    /// Checks made so far for whether the tracked window is moving (a fast flick can cover the
    /// give-up distance in one or two)
    private var dragChecks = 0
    /// The size an unsnap during this drag asked for, to make sure it took once the drag is over
    private var unsnapTargetSize: CGSize?
    private var mouseDownPoint: CGPoint = .zero
    private var isConfirmedWindowDrag = false
    private var activeSnap: (SnapZone, NSScreen)?
    private var lastDragCheckTime: CFAbsoluteTime = 0

    // Shake-while-dragging-items (Drop Shelf) state
    private var dragPasteboardBaselineCount: Int = 0
    private var shakeAnchorX: CGFloat = 0
    private var shakeDirection: Int = 0
    private var shakeReversalTimes: [CFAbsoluteTime] = []
    private var shakeTriggeredThisDrag = false

    /// Called on the main thread when the tap was removed because MacQoL may no longer control other apps.
    var onPermissionLost: (() -> Void)?

    var isRunning: Bool {
        eventTap != nil
    }

    /// Whether the tap is on: macOS switches a tap off when it was too slow (MacQoL turns it back on).
    var isTapEnabled: Bool {
        eventTap.map { CGEvent.tapIsEnabled(tap: $0) } ?? false
    }

    @discardableResult
    func start() -> Bool {
        guard eventTap == nil else { return true }
        guard AccessibilityHelper.isTrusted else { return false }
        _ = AccessibilityHelper.systemWide // Ensure global 0.25s AX messaging timeout is set immediately

        // Mouse only: shortcuts are Carbon hot keys (HotkeyManager), so MacQoL never sees keystrokes
        let mask: CGEventMask =
            (1 << CGEventType.scrollWheel.rawValue) |
            (1 << CGEventType.leftMouseDown.rawValue) |
            (1 << CGEventType.leftMouseDragged.rawValue) |
            (1 << CGEventType.leftMouseUp.rawValue) |
            (1 << CGEventType.rightMouseDown.rawValue) |
            (1 << CGEventType.rightMouseDragged.rawValue) |
            (1 << CGEventType.rightMouseUp.rawValue) |
            (1 << CGEventType.otherMouseDown.rawValue) |
            (1 << CGEventType.otherMouseUp.rawValue)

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
            if !isTapFailureLogged {
                isTapFailureLogged = true // Once is enough: MacQoL tries again every 2 s
                NSLog("MacQoL: Failed to create CGEventTap.")
            }
            return false
        }

        let source = CFMachPortCreateRunLoopSource(kCFAllocatorDefault, tap, 0)
        CFRunLoopAddSource(CFRunLoopGetMain(), source, .commonModes)
        CGEvent.tapEnable(tap: tap, enable: true)

        self.eventTap = tap
        self.runLoopSource = source
        installSystemObserversIfNeeded()
        startWatchdog()
        watchPermission()
        return true
    }

    func stop() {
        watchdogTimer?.invalidate()
        watchdogTimer = nil
        permissionTimer?.invalidate()
        permissionTimer = nil
        tearDownTap()
    }

    /// If the user takes the permission away, macOS keeps the tap but sends it nothing, other apps report: every
    /// click on the Mac then waits for an answer that never comes, until the tap is gone. macOS doesn't tell, so
    /// MacQoL looks every second (the answer is kept in memory, which makes that free).
    private func watchPermission() {
        permissionTimer?.invalidate()
        let timer = Timer(timeInterval: 1, repeats: true) { [weak self] _ in
            guard let self, !AccessibilityHelper.isTrusted else { return }
            self.stop()
            Log.windows.notice("Mouse features stopped: MacQoL may no longer control other apps")
            self.onPermissionLost?()
        }
        RunLoop.main.add(timer, forMode: .common) // Also while a menu or a dialog is open
        permissionTimer = timer
    }

    private func tearDownTap() {
        smoothScroller.stop()
        if let tap = eventTap {
            CGEvent.tapEnable(tap: tap, enable: false)
            CFMachPortInvalidate(tap) // Or the window server keeps it, switched off, until MacQoL quits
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
        guard AccessibilityHelper.isTrusted else { return } // See watchPermission
        if let tap = eventTap {
            if !CGEvent.tapIsEnabled(tap: tap) {
                CGEvent.tapEnable(tap: tap, enable: true)
            }
        } else {
            _ = start()
        }
    }

    // MARK: - Event Dispatch

    private func handleEvent(proxy: CGEventTapProxy, type: CGEventType, event: CGEvent) -> Unmanaged<CGEvent>? {
        if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
            if let tap = eventTap, AccessibilityHelper.isTrusted { // See watchPermission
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
                finishModifierDrag(button: .left)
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
                finishModifierDrag(button: .right)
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

        default:
            return Unmanaged.passUnretained(event)
        }
    }

    // MARK: - 1. Mouse-Only Scroll Wheel Inversion & Smooth Scrolling

    /// Returns `true` if the raw scroll event was consumed by SmoothScroller.
    private func handleScrollWheel(_ event: CGEvent) -> Bool {
        // 0 = discrete notched mouse scroll wheel; 1 = continuous trackpad / Magic Mouse
        let isContinuous = event.getIntegerValueField(.scrollWheelEventIsContinuous)
        guard isContinuous == 0, !FeatureGate.shared.isSuspended else { return false }

        let invert = Settings.shared.invertMouseScroll
        let smooth = Settings.shared.smoothMouseScroll
        guard invert || smooth else { return false }

        let delta1 = event.getIntegerValueField(.scrollWheelEventDeltaAxis1)
        let delta2 = event.getIntegerValueField(.scrollWheelEventDeltaAxis2)
        let pointDelta1 = event.getIntegerValueField(.scrollWheelEventPointDeltaAxis1)
        let fixedDelta1 = event.getDoubleValueField(.scrollWheelEventFixedPtDeltaAxis1)

        // Bypass smooth scrolling when Command/Control is held so zoom shortcuts stay crisp discrete ticks
        let zoomMods = event.flags.intersection([.maskCommand, .maskControl])
        if smooth && zoomMods.isEmpty && (delta1 != 0 || delta2 != 0) {
            let signedY = Double(invert ? -delta1 : delta1)
            let signedX = Double(delta2)
            smoothScroller.enqueue(deltaY: signedY, deltaX: signedX, flags: event.flags)
            return true
        }

        // Non-smooth inversion (also covers high-res delta1 == 0 ticks and ⌘-zoom)
        if invert && (delta1 != 0 || pointDelta1 != 0 || fixedDelta1 != 0) {
            event.setIntegerValueField(.scrollWheelEventDeltaAxis1, value: -delta1)
            event.setIntegerValueField(.scrollWheelEventPointDeltaAxis1, value: -pointDelta1)
            event.setDoubleValueField(.scrollWheelEventFixedPtDeltaAxis1, value: -fixedDelta1)
        }
        return false
    }

    // MARK: - 2. Mouse Side Buttons (Back / Forward)

    private func handleOtherMouseDown(_ event: CGEvent) -> Bool {
        guard Settings.shared.mouseSideButtons, !FeatureGate.shared.isSuspended else { return false }
        let button = event.getIntegerValueField(.mouseEventButtonNumber)

        // Button 3 = Side Back, Button 4 = Side Forward
        guard button == 3 || button == 4 else { return false }
        // Decided now, so the release is only held back when this press is: other apps get both unchanged
        let bundleID = NSWorkspace.shared.frontmostApplication?.bundleIdentifier
        guard SideButtons.handles(bundleID) else { return false }
        let isBack = (button == 3)
        swallowedSideButton = button

        DispatchQueue.main.async {
            if let stroke = SideButtons.keystroke(for: bundleID, back: isBack, layout: SideButtons.currentLayout()) {
                SyntheticKeys.post(keyCode: stroke.keyCode, flags: stroke.flags)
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

    private func beginModifierDrag(mode: ModifierDragMode, at loc: CGPoint, flags: CGEventFlags) -> Bool {
        guard let hit = AccessibilityHelper.element(atQuartzPoint: loc),
              let window = AccessibilityHelper.windowElement(from: hit),
              let winFrame = AccessibilityHelper.frame(of: window) else {
            return false
        }
        if mode == .resize && !AccessibilityHelper.isResizableStandardWindow(window) {
            return false
        }

        AccessibilityHelper.clearPendingSettleCheck(for: window)
        modDragMode = mode
        modDragWindow = window
        modDragInitialFrame = winFrame
        modDragStartPoint = loc
        modDragFlags = flags.intersection([.maskCommand, .maskControl, .maskAlternate, .maskShift])
        modDragHasMoved = false
        lastModDragApplyTime = 0
        return true
    }

    /// Whether the mouse has moved far enough from the ⌃⌘ press for it to be a drag (remembered once true).
    private func modifierDragHasStarted(at loc: CGPoint) -> Bool {
        if !modDragHasMoved && hypot(loc.x - modDragStartPoint.x, loc.y - modDragStartPoint.y) >= 3 {
            modDragHasMoved = true
        }
        return modDragHasMoved
    }

    /// Ends a ⌃⌘ press. If it never became a drag, it was a plain ⌃⌘-click: MacQoL held the press back
    /// in case it became one, so hand the click to the app now.
    private func finishModifierDrag(button: CGMouseButton) {
        let wasClick = !modDragHasMoved
        let point = modDragStartPoint
        let flags = modDragFlags
        if let last = pendingModDragLocation, !wasClick {
            applyModifierDrag(at: last)
        }
        resetModifierDragState()
        if wasClick {
            Log.windows.notice("⌃⌘-click without a drag: passing the click on to the app")
            SyntheticMouse.click(at: point, button: button, flags: flags)
        }
    }

    private func handleRightMouseDown(_ event: CGEvent) -> Bool {
        guard !FeatureGate.shared.isSuspended, isModifierDragActive(event.flags) else { return false }
        return beginModifierDrag(mode: .resize, at: event.location, flags: event.flags)
    }

    private func handleRightMouseDragged(_ event: CGEvent) -> Bool {
        guard modDragMode == .resize else {
            return false
        }
        modifierDragMoved(to: event.location)
        return true
    }

    /// Moves or resizes the window for a ⌃⌘-drag, at most about 85 times a second. A position skipped that
    /// way is kept and applied on release, so the window ends exactly where the mouse let go.
    private func modifierDragMoved(to loc: CGPoint) {
        guard modifierDragHasStarted(at: loc) else { return }
        let now = CFAbsoluteTimeGetCurrent()
        guard now - lastModDragApplyTime >= 0.012 else {
            pendingModDragLocation = loc
            return
        }
        lastModDragApplyTime = now
        pendingModDragLocation = nil
        applyModifierDrag(at: loc)
    }

    private func applyModifierDrag(at loc: CGPoint) {
        guard let window = modDragWindow, let initial = modDragInitialFrame else { return }
        let dx = loc.x - modDragStartPoint.x
        let dy = loc.y - modDragStartPoint.y
        switch modDragMode {
        case .move:
            AccessibilityHelper.setPosition(CGPoint(x: initial.origin.x + dx, y: initial.origin.y + dy), of: window)
        case .resize:
            AccessibilityHelper.setSize(CGSize(width: max(220, initial.width + dx), height: max(140, initial.height + dy)), of: window)
        case nil:
            break
        }
    }

    private func resetModifierDragState() {
        modDragMode = nil
        modDragWindow = nil
        modDragInitialFrame = nil
        modDragFlags = []
        modDragHasMoved = false
        pendingModDragLocation = nil
    }

    // MARK: - 4. Double-Click Titlebar, Drag-to-Snap & Unsnap on Drag

    private func handleLeftMouseDown(_ event: CGEvent) -> Bool {
        let loc = event.location

        if ScreenToolsManager.shared.isCapturing {
            ScreenToolsManager.shared.recordCaptureMouseDown(quartzPoint: loc)
            // Selecting an area isn't dragging items: no Drop Shelf for this drag, whatever came before
            shakeTriggeredThisDrag = true
            return false
        }
        if ColorPicker.isPicking || ScreenRulerOverlay.shared.isMeasuring {
            shakeTriggeredThisDrag = true
            return false
        }

        let clickCount = event.getIntegerValueField(.mouseEventClickState)

        resetDragState()
        resetModifierDragState()
        resetShakeState(at: loc)

        // Paused, or an excluded app is in front: leave clicks alone (gestures already
        // in progress still finish through the dragged/up handlers)
        if FeatureGate.shared.isSuspended {
            titlebarDoubleClick.reset()
            return false
        }

        // ⌃⌘ + Left-Drag -> Move window from anywhere
        if clickCount == 1 && isModifierDragActive(event.flags) {
            if beginModifierDrag(mode: .move, at: loc, flags: event.flags) {
                titlebarDoubleClick.reset()
                return true
            }
        }

        // Looked up once, when something first needs it: each lookup asks the app that was clicked
        var lookup: AccessibilityHelper.WindowHit??
        func hit() -> AccessibilityHelper.WindowHit? {
            if let lookup {
                return lookup
            }
            let found = AccessibilityHelper.windowHit(atQuartzPoint: loc)
            lookup = .some(found)
            return found
        }

        // Double-click on titlebar -> maximize / restore (supports rapid back-to-back double-clicks)
        if Settings.shared.doubleClickMaximize {
            let window = titlebarDoubleClick.mouseDown(clickCount: Int(clickCount)) {
                hit().flatMap { AccessibilityHelper.isOnTitlebar($0, at: loc) ? $0.window : nil }
            }
            if let window {
                swallowNextLeftMouseUp = true
                DispatchQueue.main.async {
                    AccessibilityHelper.toggleMaximize(window: window)
                }
                return true
            }
        }

        // Single-click potential window drag start (for Drag-to-Snap and/or Unsnap-on-Drag)
        if clickCount == 1 && (Settings.shared.dragToSnap || Settings.shared.unsnapOnDrag), let hit = hit() {
            let relY = loc.y - hit.frame.minY
            if relY >= 0 && relY <= 64 {
                trackedWindow = hit.window
                initialWindowFrame = hit.frame
                trackedWindowID = AccessibilityHelper.windowID(of: hit.window)
                initialServerFrame = trackedWindowID.flatMap { AccessibilityHelper.serverFrame(ofWindowID: $0) }
                mouseDownPoint = loc
                lastDragCheckTime = CFAbsoluteTimeGetCurrent()
            }
        }

        return false
    }

    private func handleLeftMouseDragged(_ event: CGEvent) -> Bool {
        // Handle active ⌃⌘ move
        if modDragMode == .move {
            modifierDragMoved(to: event.location)
            return true
        }

        let loc = event.location

        // Detect mouse shake while dragging files/images/URLs/text (for Drop Shelf)
        if !isConfirmedWindowDrag {
            checkItemDragShake(at: loc)
        }

        guard let window = trackedWindow,
              let initialFrame = initialWindowFrame else {
            return false
        }

        if !isConfirmedWindowDrag {
            let mouseDist = hypot(loc.x - mouseDownPoint.x, loc.y - mouseDownPoint.y)
            guard mouseDist >= 10 else { return false }

            let now = CFAbsoluteTimeGetCurrent()
            guard now - lastDragCheckTime >= 0.025 else { return false }
            lastDragCheckTime = now
            dragChecks += 1

            // Prefer the window server's live frame: the Accessibility frame comes from the app and lags
            // behind during a title bar drag, so the window used to look unmoved until MacQoL gave up
            let before: CGRect
            let current: CGRect
            if let id = trackedWindowID, let start = initialServerFrame,
               let live = AccessibilityHelper.serverFrame(ofWindowID: id) {
                before = start
                current = live
            } else if let axFrame = AccessibilityHelper.frame(of: window) {
                before = initialFrame
                current = axFrame
            } else {
                Log.windows.notice("Stopped following a window drag in \(AccessibilityHelper.appName(of: window), privacy: .public): it didn't report its window frame in time")
                resetDragState()
                return false
            }

            let moved = abs(current.origin.x - before.origin.x) > 2 ||
                        abs(current.origin.y - before.origin.y) > 2
            let resized = abs(current.size.width - before.size.width) > 2 ||
                          abs(current.size.height - before.size.height) > 2

            if moved && !resized {
                isConfirmedWindowDrag = true

                // Unsnap back to original size when dragging a snapped/maximized window away
                if Settings.shared.unsnapOnDrag {
                    let priorSaved = AccessibilityHelper.savedFrame(for: window)
                    if let restored = AccessibilityHelper.unsnapForDrag(
                        window: window,
                        initialFrame: initialFrame,
                        mouseDownPoint: mouseDownPoint,
                        currentCursor: loc
                    ) {
                        preservedPreSnapFrame = priorSaved
                        initialWindowFrame = restored
                        unsnapTargetSize = restored.size
                    }
                }
            } else if resized || (mouseDist > 150 && dragChecks >= 3) {
                if !resized {
                    // Not a window drag after all (e.g. a tab or a text selection in the title bar area)
                    Log.windows.debug("Stopped following a drag in \(AccessibilityHelper.appName(of: window), privacy: .public): the window didn't move after \(Int(mouseDist)) pt of mouse travel")
                }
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
        guard isConfirmedWindowDrag, let window = trackedWindow else { return }

        if Settings.shared.dragToSnap, let (zone, screen) = activeSnap {
            let origFrame = preservedPreSnapFrame ?? initialWindowFrame
            DispatchQueue.main.async { [weak self] in
                self?.previewOverlay.hide()
                AccessibilityHelper.snap(window: window, to: zone, on: screen, originalFrame: origFrame)
            }
        } else if let size = unsnapTargetSize {
            // Unsnapped during this drag: some apps (Firefox) only partly take a resize while a drag runs
            DispatchQueue.main.async {
                AccessibilityHelper.ensureSize(size, of: window)
            }
        }
    }

    private func resetDragState() {
        trackedWindow = nil
        initialWindowFrame = nil
        preservedPreSnapFrame = nil
        trackedWindowID = nil
        initialServerFrame = nil
        dragChecks = 0
        unsnapTargetSize = nil
        isConfirmedWindowDrag = false
        if activeSnap != nil {
            activeSnap = nil
            DispatchQueue.main.async { [weak self] in
                self?.previewOverlay.hide()
            }
        }
    }

    // MARK: - 5. Shake-while-dragging-items detection (Drop Shelf)

    private func resetShakeState(at loc: CGPoint) {
        shakeAnchorX = loc.x
        shakeDirection = 0
        shakeReversalTimes.removeAll(keepingCapacity: true)
        shakeTriggeredThisDrag = false
        // One pasteboard read per click (only when the feature is on), none per drag event
        dragPasteboardBaselineCount = Settings.shared.dropShelfShake ? NSPasteboard(name: .drag).changeCount : 0
    }

    private func checkItemDragShake(at loc: CGPoint) {
        guard !shakeTriggeredThisDrag,
              Settings.shared.dropShelfShake,
              !FeatureGate.shared.isSuspended,
              // A capture, the color picker or the ruler that started mid-drag: not an item drag either
              !ScreenToolsManager.shared.isCapturing,
              !ColorPicker.isPicking,
              !ScreenRulerOverlay.shared.isMeasuring else {
            return
        }

        let dx = loc.x - shakeAnchorX
        let minAmplitude: CGFloat = 24
        guard abs(dx) >= minAmplitude else { return }

        let dir = dx > 0 ? 1 : -1
        let now = CFAbsoluteTimeGetCurrent()
        if shakeDirection != 0 && dir != shakeDirection {
            shakeReversalTimes.append(now)
            shakeReversalTimes.removeAll { now - $0 > 0.6 }
            if shakeReversalTimes.count >= 3 {
                // Done with this drag either way: only a real drag-and-drop session (files, images, text)
                // puts something on the drag pasteboard; a text selection or window drag doesn't
                shakeTriggeredThisDrag = true
                if NSPasteboard(name: .drag).changeCount != dragPasteboardBaselineCount {
                    DispatchQueue.main.async { [weak self] in
                        self?.onDragShakeDetected?(loc)
                    }
                }
            }
        }
        shakeDirection = dir
        shakeAnchorX = loc.x
    }
}
