import Cocoa
import ApplicationServices

@_silgen_name("_AXUIElementGetWindow")
private func _AXUIElementGetWindow(_ element: AXUIElement, _ outWindowID: UnsafeMutablePointer<CGWindowID>) -> AXError

final class AccessibilityHelper {
    static let systemWide = AXUIElementCreateSystemWide()

    private struct SavedWindowState {
        var originalFrame: CGRect
        var appliedFrame: CGRect
        var screenVisibleQuartz: CGRect
    }

    /// Cache of pre-maximize/pre-snap frames keyed by stable window ID.
    private static var savedStates: [String: SavedWindowState] = [:]

    // MARK: - Permissions

    static var isTrusted: Bool {
        AXIsProcessTrusted()
    }

    static func requestAccessibilityPermission() {
        let options = [kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String: true] as CFDictionary
        _ = AXIsProcessTrustedWithOptions(options)
    }

    // MARK: - Coordinate Conversion (AppKit <-> Quartz)

    private static var primaryScreenHeight: CGFloat {
        // Quartz (0,0) is always the top-left of the screen whose AppKit origin is (0,0)
        NSScreen.screens.first(where: { $0.frame.origin == .zero })?.frame.height
            ?? NSScreen.screens.first?.frame.height
            ?? 0
    }

    static func appKitToQuartz(_ rect: CGRect) -> CGRect {
        let h = primaryScreenHeight
        return CGRect(
            x: rect.origin.x,
            y: h - (rect.origin.y + rect.height),
            width: rect.width,
            height: rect.height
        )
    }

    static func quartzToAppKit(_ rect: CGRect) -> CGRect {
        let h = primaryScreenHeight
        return CGRect(
            x: rect.origin.x,
            y: h - (rect.origin.y + rect.height),
            width: rect.width,
            height: rect.height
        )
    }

    static func quartzToAppKit(_ point: CGPoint) -> NSPoint {
        NSPoint(x: point.x, y: primaryScreenHeight - point.y)
    }

    static func screen(containingQuartzPoint point: CGPoint) -> NSScreen? {
        let appKitPt = quartzToAppKit(point)
        if let exact = NSScreen.screens.first(where: { NSMouseInRect(appKitPt, $0.frame, false) }) {
            return exact
        }
        return NSScreen.screens.min(by: { a, b in
            distanceSquared(from: appKitPt, to: a.frame) < distanceSquared(from: appKitPt, to: b.frame)
        }) ?? NSScreen.main
    }

    static func screen(containingQuartzRect rect: CGRect) -> NSScreen? {
        let center = CGPoint(x: rect.midX, y: rect.midY)
        return screen(containingQuartzPoint: center)
    }

    private static func distanceSquared(from pt: NSPoint, to rect: NSRect) -> CGFloat {
        let dx = max(rect.minX - pt.x, 0, pt.x - rect.maxX)
        let dy = max(rect.minY - pt.y, 0, pt.y - rect.maxY)
        return dx * dx + dy * dy
    }

    // MARK: - AXUIElement Inspection

    static func element(atQuartzPoint point: CGPoint) -> AXUIElement? {
        var element: AXUIElement?
        let result = AXUIElementCopyElementAtPosition(systemWide, Float(point.x), Float(point.y), &element)
        return result == .success ? element : nil
    }

    static func focusedWindow() -> AXUIElement? {
        var appRef: CFTypeRef?
        guard AXUIElementCopyAttributeValue(systemWide, kAXFocusedApplicationAttribute as CFString, &appRef) == .success,
              let appRef else {
            return nil
        }
        let app = appRef as! AXUIElement
        var winRef: CFTypeRef?
        guard AXUIElementCopyAttributeValue(app, kAXFocusedWindowAttribute as CFString, &winRef) == .success,
              let winRef else {
            return nil
        }
        return (winRef as! AXUIElement)
    }

    static func role(of element: AXUIElement) -> String? {
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, kAXRoleAttribute as CFString, &value) == .success else {
            return nil
        }
        return value as? String
    }

    static func subrole(of element: AXUIElement) -> String? {
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, kAXSubroleAttribute as CFString, &value) == .success else {
            return nil
        }
        return value as? String
    }

    /// Walk up the AX hierarchy to find the enclosing AXWindow.
    static func windowElement(from element: AXUIElement) -> AXUIElement? {
        if role(of: element) == (kAXWindowRole as String) {
            return element
        }

        var winRef: CFTypeRef?
        if AXUIElementCopyAttributeValue(element, kAXWindowAttribute as CFString, &winRef) == .success,
           let winRef {
            let win = winRef as! AXUIElement
            if role(of: win) == (kAXWindowRole as String) {
                return win
            }
        }

        var current: AXUIElement = element
        for _ in 0..<12 {
            var parentRef: CFTypeRef?
            guard AXUIElementCopyAttributeValue(current, kAXParentAttribute as CFString, &parentRef) == .success,
                  let parentRef else {
                break
            }
            let parent = parentRef as! AXUIElement
            if role(of: parent) == (kAXWindowRole as String) {
                return parent
            }
            current = parent
        }
        return nil
    }

    static func isResizableStandardWindow(_ window: AXUIElement) -> Bool {
        if let sr = subrole(of: window), sr != (kAXStandardWindowSubrole as String) {
            return false
        }
        var isSettable: DarwinBoolean = false
        let err = AXUIElementIsAttributeSettable(window, kAXSizeAttribute as CFString, &isSettable)
        return err == .success && isSettable.boolValue
    }

    /// Determines whether a click at `point` landed on a non-interactive part of a window's titlebar.
    static func titlebarWindow(atQuartzPoint point: CGPoint) -> AXUIElement? {
        guard let hit = element(atQuartzPoint: point),
              let window = windowElement(from: hit),
              isResizableStandardWindow(window),
              let winFrame = frame(of: window) else {
            return nil
        }

        let interactiveRoles: Set<String> = [
            kAXButtonRole as String,
            kAXRadioButtonRole as String,
            kAXCheckBoxRole as String,
            kAXTextFieldRole as String,
            kAXTextAreaRole as String,
            kAXComboBoxRole as String,
            kAXPopUpButtonRole as String,
            kAXMenuButtonRole as String,
            kAXMenuItemRole as String,
            "AXLink",
            "AXTab"
        ]
        if let hitRole = role(of: hit), interactiveRoles.contains(hitRole) {
            return nil
        }

        let relY = point.y - winFrame.minY
        let relX = point.x - winFrame.minX
        let titlebarHeight: CGFloat = 56
        let trafficLightWidth: CGFloat = 72

        guard relY >= 0, relY <= titlebarHeight, relX >= trafficLightWidth else {
            return nil
        }

        return window
    }

    // MARK: - Window Frame Get / Set

    static func frame(of window: AXUIElement) -> CGRect? {
        var posRef: CFTypeRef?
        var sizeRef: CFTypeRef?
        guard AXUIElementCopyAttributeValue(window, kAXPositionAttribute as CFString, &posRef) == .success,
              AXUIElementCopyAttributeValue(window, kAXSizeAttribute as CFString, &sizeRef) == .success,
              let posVal = posRef,
              let sizeVal = sizeRef else {
            return nil
        }

        var origin = CGPoint.zero
        var size = CGSize.zero
        guard AXValueGetValue(posVal as! AXValue, .cgPoint, &origin),
              AXValueGetValue(sizeVal as! AXValue, .cgSize, &size) else {
            return nil
        }
        return CGRect(origin: origin, size: size)
    }

    static func setPosition(_ origin: CGPoint, of window: AXUIElement) {
        var pt = origin
        if let posVal = AXValueCreate(.cgPoint, &pt) {
            AXUIElementSetAttributeValue(window, kAXPositionAttribute as CFString, posVal)
        }
    }

    static func setSize(_ size: CGSize, of window: AXUIElement) {
        var sz = size
        if let sizeVal = AXValueCreate(.cgSize, &sz) {
            AXUIElementSetAttributeValue(window, kAXSizeAttribute as CFString, sizeVal)
        }
    }

    static func setFrame(_ rect: CGRect, of window: AXUIElement) {
        // Reliable macOS AX pattern: set position -> set size -> set position
        setPosition(rect.origin, of: window)
        setSize(rect.size, of: window)
        setPosition(rect.origin, of: window)
    }

    // MARK: - Maximize / Restore / Snap / Center / Multi-Monitor

    private static func windowKey(for window: AXUIElement) -> String {
        var winID: CGWindowID = 0
        if _AXUIElementGetWindow(window, &winID) == .success, winID != 0 {
            return "wid:\(winID)"
        }
        var pid: pid_t = 0
        AXUIElementGetPid(window, &pid)
        return "ax:\(pid):\(CFHash(window))"
    }

    static func handleScreenConfigurationChanged() {
        let validVisibleRects = NSScreen.screens.map { appKitToQuartz($0.visibleFrame) }
        for (key, var state) in savedStates {
            let stillExists = validVisibleRects.contains { isApproximatelyEqual($0, state.screenVisibleQuartz, tolerance: 24) }
            if !stillExists {
                state.appliedFrame = .null
                savedStates[key] = state
            }
        }
    }

    /// Ensures a restored window fits visibly inside `visibleQuartz` (even if saved on a larger or now-unplugged monitor).
    private static func sanitizeRestoreFrame(_ raw: CGRect, on visibleQuartz: CGRect) -> CGRect {
        let defaultCentered = CGRect(
            x: floor(visibleQuartz.minX + visibleQuartz.width * 0.125),
            y: floor(visibleQuartz.minY + visibleQuartz.height * 0.11),
            width: floor(visibleQuartz.width * 0.75),
            height: floor(visibleQuartz.height * 0.78)
        )

        // If the saved frame is nearly as large as (or larger than) the current screen, shrink to a comfortable size
        if raw.width >= visibleQuartz.width - 36 && raw.height >= visibleQuartz.height - 36 {
            return defaultCentered
        }

        let w = min(raw.width, floor(visibleQuartz.width * 0.90))
        let h = min(raw.height, floor(visibleQuartz.height * 0.90))

        // If the saved frame's center is outside the current screen (e.g. from an unplugged external display), center it
        if !visibleQuartz.contains(CGPoint(x: raw.midX, y: raw.midY)) {
            return CGRect(
                x: floor(visibleQuartz.midX - w / 2.0),
                y: floor(visibleQuartz.midY - h / 2.0),
                width: w,
                height: h
            )
        }

        let clampedX = max(visibleQuartz.minX, min(visibleQuartz.maxX - w, raw.minX))
        let clampedY = max(visibleQuartz.minY, min(visibleQuartz.maxY - h, raw.minY))
        return CGRect(x: clampedX, y: clampedY, width: w, height: h)
    }

    static func savedFrame(for window: AXUIElement) -> CGRect? {
        savedStates[windowKey(for: window)]?.originalFrame
    }

    static func saveFrameIfNeeded(_ frame: CGRect, applied: CGRect, for window: AXUIElement, on screen: NSScreen) {
        let key = windowKey(for: window)
        let maxQuartz = appKitToQuartz(screen.visibleFrame)
        if var existing = savedStates[key] {
            existing.appliedFrame = applied
            existing.screenVisibleQuartz = maxQuartz
            savedStates[key] = existing
            return
        }
        if !isApproximatelyEqual(frame, maxQuartz, tolerance: 24) {
            savedStates[key] = SavedWindowState(
                originalFrame: frame,
                appliedFrame: applied,
                screenVisibleQuartz: maxQuartz
            )
        }
    }

    static func toggleMaximize(window: AXUIElement) {
        guard let currentFrame = frame(of: window),
              let screen = screen(containingQuartzRect: currentFrame) else {
            return
        }

        let maxQuartz = appKitToQuartz(screen.visibleFrame)
        let key = windowKey(for: window)

        let matchesMax = abs(currentFrame.minX - maxQuartz.minX) <= 20 &&
                         abs(currentFrame.minY - maxQuartz.minY) <= 24 &&
                         abs(currentFrame.width - maxQuartz.width) <= 36 &&
                         abs(currentFrame.height - maxQuartz.height) <= 44

        var matchesAppliedOnSameScreen = false
        if let saved = savedStates[key], !saved.appliedFrame.isNull {
            let sameScreen = isApproximatelyEqual(saved.screenVisibleQuartz, maxQuartz, tolerance: 24)
            matchesAppliedOnSameScreen = sameScreen && isApproximatelyEqual(currentFrame, saved.appliedFrame, tolerance: 24)
        }

        // If already maximized on this screen -> restore to sanitized previous frame (or centered 75% fallback)
        if matchesMax || matchesAppliedOnSameScreen {
            let fallback = CGRect(
                x: floor(maxQuartz.minX + maxQuartz.width * 0.125),
                y: floor(maxQuartz.minY + maxQuartz.height * 0.11),
                width: floor(maxQuartz.width * 0.75),
                height: floor(maxQuartz.height * 0.78)
            )
            let rawRestore = savedStates[key]?.originalFrame ?? fallback
            let targetRestore = sanitizeRestoreFrame(rawRestore, on: maxQuartz)
            setFrame(targetRestore, of: window)
            savedStates.removeValue(forKey: key)
            return
        }

        // Otherwise maximize to current screen's visibleFrame
        let originalToKeep: CGRect
        if let existing = savedStates[key]?.originalFrame,
           existing.width < maxQuartz.width - 36 || existing.height < maxQuartz.height - 36 {
            originalToKeep = existing
        } else {
            originalToKeep = currentFrame
        }

        setFrame(maxQuartz, of: window)
        let settledNow = frame(of: window) ?? maxQuartz
        savedStates[key] = SavedWindowState(
            originalFrame: originalToKeep,
            appliedFrame: settledNow,
            screenVisibleQuartz: maxQuartz
        )

        // Refresh appliedFrame after async app layout settles
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.08) {
            guard var state = savedStates[key], let actual = frame(of: window) else { return }
            state.appliedFrame = actual
            savedStates[key] = state
        }
    }

    static func restoreIfSaved(window: AXUIElement) -> Bool {
        let key = windowKey(for: window)
        guard let saved = savedStates[key],
              let currentFrame = frame(of: window),
              let screen = screen(containingQuartzRect: currentFrame) else {
            return false
        }
        let maxQuartz = appKitToQuartz(screen.visibleFrame)
        let restored = sanitizeRestoreFrame(saved.originalFrame, on: maxQuartz)
        setFrame(restored, of: window)
        savedStates.removeValue(forKey: key)
        return true
    }

    /// Restores a previously snapped/maximized window's size when dragged away,
    /// keeping the cursor proportionally anchored on the titlebar.
    static func unsnapForDrag(
        window: AXUIElement,
        initialFrame: CGRect,
        mouseDownPoint: CGPoint,
        currentCursor: CGPoint
    ) -> CGRect? {
        let key = windowKey(for: window)
        guard let rawSaved = savedStates[key]?.originalFrame,
              let screen = screen(containingQuartzPoint: currentCursor) else {
            return nil
        }

        let visibleQuartz = appKitToQuartz(screen.visibleFrame)
        let saved = sanitizeRestoreFrame(rawSaved, on: visibleQuartz)

        let sizeDiff = abs(initialFrame.width - saved.width) > 10 || abs(initialFrame.height - saved.height) > 10
        guard sizeDiff else {
            savedStates.removeValue(forKey: key)
            return nil
        }

        let ratioX = max(0.05, min(0.95, (mouseDownPoint.x - initialFrame.minX) / max(initialFrame.width, 1)))
        let offsetY = max(4, min(40, mouseDownPoint.y - initialFrame.minY))

        let newOrigin = CGPoint(
            x: currentCursor.x - ratioX * saved.width,
            y: currentCursor.y - offsetY
        )
        let restored = CGRect(origin: newOrigin, size: saved.size)

        savedStates.removeValue(forKey: key)
        setFrame(restored, of: window)
        return restored
    }

    static func snap(window: AXUIElement, to zone: SnapZone, on screen: NSScreen, originalFrame: CGRect?) {
        let targetQuartz = appKitToQuartz(zone.targetAppKitFrame(on: screen))
        setFrame(targetQuartz, of: window)
        let settled = frame(of: window) ?? targetQuartz
        if let orig = originalFrame {
            saveFrameIfNeeded(orig, applied: settled, for: window, on: screen)
        }
    }

    static func snapFocusedWindow(to zone: SnapZone) {
        guard let window = focusedWindow(),
              isResizableStandardWindow(window),
              let currentFrame = frame(of: window),
              let screen = screen(containingQuartzRect: currentFrame) else {
            return
        }
        snap(window: window, to: zone, on: screen, originalFrame: currentFrame)
    }

    static func centerFocusedWindow() {
        guard let window = focusedWindow(),
              isResizableStandardWindow(window),
              let currentFrame = frame(of: window),
              let screen = screen(containingQuartzRect: currentFrame) else {
            return
        }
        let visible = appKitToQuartz(screen.visibleFrame)
        let targetSize: CGSize
        if isApproximatelyEqual(currentFrame, visible, tolerance: 36) {
            if let saved = savedStates.removeValue(forKey: windowKey(for: window)) {
                targetSize = saved.originalFrame.size
            } else {
                targetSize = CGSize(width: floor(visible.width * 0.72), height: floor(visible.height * 0.78))
            }
        } else {
            targetSize = currentFrame.size
        }

        let centered = CGRect(
            x: floor(visible.minX + (visible.width - targetSize.width) / 2.0),
            y: floor(visible.minY + (visible.height - targetSize.height) / 2.0),
            width: targetSize.width,
            height: targetSize.height
        )
        setFrame(centered, of: window)
    }

    static func restoreOrCenterFocusedWindow() {
        guard let window = focusedWindow(),
              isResizableStandardWindow(window) else {
            return
        }
        if !restoreIfSaved(window: window) {
            centerFocusedWindow()
        }
    }

    static func moveFocusedWindowToScreen(direction: Int) {
        let screens = NSScreen.screens
        guard screens.count > 1,
              let window = focusedWindow(),
              isResizableStandardWindow(window),
              let currentFrame = frame(of: window),
              let currentScreen = screen(containingQuartzRect: currentFrame),
              let currentIndex = screens.firstIndex(of: currentScreen) else {
            return
        }

        let targetIndex = (currentIndex + direction + screens.count) % screens.count
        let targetScreen = screens[targetIndex]

        let srcVisible = appKitToQuartz(currentScreen.visibleFrame)
        let dstVisible = appKitToQuartz(targetScreen.visibleFrame)

        // Preserve relative size & position across different monitor resolutions
        let relX = (currentFrame.minX - srcVisible.minX) / max(srcVisible.width, 1)
        let relY = (currentFrame.minY - srcVisible.minY) / max(srcVisible.height, 1)
        let relW = min(1.0, currentFrame.width / max(srcVisible.width, 1))
        let relH = min(1.0, currentFrame.height / max(srcVisible.height, 1))

        let newW = floor(dstVisible.width * relW)
        let newH = floor(dstVisible.height * relH)
        let newX = max(dstVisible.minX, min(dstVisible.maxX - newW, floor(dstVisible.minX + dstVisible.width * relX)))
        let newY = max(dstVisible.minY, min(dstVisible.maxY - newH, floor(dstVisible.minY + dstVisible.height * relY)))

        setFrame(CGRect(x: newX, y: newY, width: newW, height: newH), of: window)
    }

    private static func isApproximatelyEqual(_ a: CGRect, _ b: CGRect, tolerance: CGFloat) -> Bool {
        abs(a.minX - b.minX) <= tolerance &&
        abs(a.minY - b.minY) <= tolerance &&
        abs(a.width - b.width) <= tolerance &&
        abs(a.height - b.height) <= tolerance
    }
}
