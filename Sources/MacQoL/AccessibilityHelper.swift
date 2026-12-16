import Cocoa
import ApplicationServices

@_silgen_name("_AXUIElementGetWindow")
private func _AXUIElementGetWindow(_ element: AXUIElement, _ outWindowID: UnsafeMutablePointer<CGWindowID>) -> AXError

final class AccessibilityHelper {
    /// All Accessibility work starts from this element, so creating it also caps how long a single
    /// Accessibility call may block. Per AXUIElement.h, a timeout set on the system-wide element applies
    /// to the whole process. Many calls run inside the event tap: without a cap, a hung app under the
    /// cursor would stall mouse input system-wide while MacQoL waits for it.
    /// 0.25 s is a judgement call: long enough for slow-but-alive apps, short enough that a hung app
    /// costs a brief hitch per click instead of a freeze.
    static let systemWide: AXUIElement = {
        let element = AXUIElementCreateSystemWide()
        AXUIElementSetMessagingTimeout(element, 0.25)
        return element
    }()

    struct SavedWindowState: Equatable {
        /// The frame before MacQoL first snapped or maximized the window (what Restore goes back to).
        var originalFrame: CGRect
        /// Where the window settled after MacQoL's last change.
        var appliedFrame: CGRect
        var screenVisibleQuartz: CGRect
        /// Whether that last change maximized the window (rather than snapping it to a half, third or quarter).
        var appliedIsMaximized: Bool
        /// The frame MacQoL asked for in that change. Apps such as Firefox report their new size a moment
        /// late, so the settled frame can still be the old one.
        var requestedFrame: CGRect? = nil
    }

    /// Whether a window is still as MacQoL left it: at the frame it settled at, or at the frame MacQoL asked
    /// for (it may not have reported settling yet). A window resized by hand since matches neither.
    static func isStillAsLeft(current: CGRect, state: SavedWindowState) -> Bool {
        if isStillAsSnapped(current: current, applied: state.appliedFrame) {
            return true
        }
        guard let requested = state.requestedFrame else { return false }
        return isStillAsSnapped(current: current, applied: requested)
    }

    /// Cache of pre-maximize/pre-snap frames keyed by stable window ID.
    private static var savedStates: [String: SavedWindowState] = [:]

    // MARK: - Permissions

    static var isTrusted: Bool {
        AXIsProcessTrusted()
    }

    /// Up to macOS 27.2, macOS asks the user then. Later ones show nothing (see `isAddedByHand`), but can offer
    /// MacQoL when the user adds an app to the list.
    static func requestAccessibilityPermission() {
        let options = [kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String: true] as CFDictionary
        _ = AXIsProcessTrustedWithOptions(options)
    }

    /// Which apps macOS lets MacQoL control. Only for telling people: what runs depends on `isTrusted`.
    enum Access {
        case none
        /// From macOS 27.3 on, people can pick single apps. `isTrusted` is true then too.
        case someApps
        case allApps
    }

    static var access: Access {
        access(isTrusted: isTrusted, isTrustedForAllApps: isTrustedForAllApps)
    }

    static func access(isTrusted: Bool, isTrustedForAllApps: Bool?) -> Access {
        guard isTrusted else { return .none }
        return isTrustedForAllApps == false ? .someApps : .allApps
    }

    /// Nil before macOS 27.3, which is the first to know the question. Its two constants are looked up by name:
    /// older SDKs don't have them, and MacQoL has to build with those too.
    private static var isTrustedForAllApps: Bool? {
        guard let option = systemString("kAXTrustedCheckOptionTargetBundleIdentifier"),
              let allApps = systemString("kAXTrustedCheckTargetAllApplications") else {
            return nil
        }
        return AXIsProcessTrustedWithOptions([option: allApps] as CFDictionary)
    }

    /// The value of a string constant from one of the system's frameworks, or nil if this macOS doesn't have it.
    static func systemString(_ name: String) -> String? {
        let anyFramework = UnsafeMutableRawPointer(bitPattern: -2) // RTLD_DEFAULT, which Swift doesn't import
        return dlsym(anyFramework, name).map { $0.load(as: CFString.self) as String }
    }

    /// From macOS 27.3 on, macOS no longer asks whether MacQoL may control other apps or record the screen:
    /// people add it to those lists under Privacy & Security themselves.
    static let isAddedByHand = isAddedByHand(on: ProcessInfo.processInfo.operatingSystemVersion)

    static func isAddedByHand(on macOS: OperatingSystemVersion) -> Bool {
        (macOS.majorVersion, macOS.minorVersion) >= (27, 3)
    }

    /// Opens a list under Privacy & Security. "Privacy_Accessibility" is the one called `permissionName`.
    static func openPrivacySettings(_ list: String = "Privacy_Accessibility") {
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?\(list)") {
            NSWorkspace.shared.open(url)
        }
    }

    /// What System Settings calls the permission behind `isTrusted`, for texts that send people there.
    static let permissionName = permissionName(on: ProcessInfo.processInfo.operatingSystemVersion)

    /// macOS 27 renamed "Accessibility", and 27.3 split it: what's called Accessibility there is only for
    /// screen readers and the like.
    static func permissionName(on macOS: OperatingSystemVersion) -> String {
        switch (macOS.majorVersion, macOS.minorVersion) {
        case (..<27, _): return "Accessibility"
        case (27, ..<3): return "Device Control and Data Access"
        default: return "System & App Protection Override"
        }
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

    // MARK: - The window keyboard commands act on

    /// What one way of finding the window for a keyboard command came up with.
    enum WindowLookup<Window> {
        /// It named this window.
        case window(Window)
        /// It named none, for this reason (for the log).
        case none(String)
        /// The app didn't answer: stop rather than wait for it again.
        case unresponsive(String)
    }

    /// Tries `lookups` in order. The first one that names a window decides: that window is used if it's
    /// eligible (`ineligibility` gives nil), and otherwise none is, so that a focused panel or fixed-size
    /// dialog never sends the command to a window behind it. Only a lookup that names no window falls
    /// through to the next. Returns the window, the lookup that found it, and notes for the log.
    static func resolveWindow<Window>(
        _ lookups: [(name: String, find: () -> WindowLookup<Window>)],
        ineligibility: (Window) -> String?
    ) -> (window: Window?, foundBy: String?, notes: [String]) {
        var notes: [String] = []
        for lookup in lookups {
            switch lookup.find() {
            case .window(let window):
                if let reason = ineligibility(window) {
                    notes.append("\(lookup.name) can't be moved and resized (\(reason))")
                    return (nil, nil, notes)
                }
                return (window, lookup.name, notes)
            case .none(let reason):
                notes.append("\(lookup.name): \(reason)")
            case .unresponsive(let reason):
                notes.append("\(lookup.name): \(reason)")
                return (nil, nil, notes)
            }
        }
        return (nil, nil, notes)
    }

    /// The window keyboard commands act on: the frontmost app's focused window. If the app reports none,
    /// its main window, and failing that its frontmost window on screen, found by hit-testing the way a
    /// title-bar double-click finds a window. Returns it with how it was found, for the log; coming up
    /// empty is logged here.
    private static func windowForKeyboardCommand() -> (window: AXUIElement, foundBy: String, app: String)? {
        guard let app = NSWorkspace.shared.frontmostApplication else {
            Log.windows.notice("Window shortcut: no app is in front")
            return nil
        }
        let pid = app.processIdentifier
        let name = appName(pid)
        // A precaution: an Accessibility request from MacQoL's main thread to MacQoL itself may have to wait
        // for that same thread, so its own windows are left alone
        guard pid != ProcessInfo.processInfo.processIdentifier else {
            Log.windows.notice("Window shortcut: MacQoL's own window is in front; left alone")
            return nil
        }
        let appElement = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(appElement, windowCommandTimeout)
        let result = resolveWindow([
            (name: "focused window", find: { windowAttribute(kAXFocusedWindowAttribute, of: appElement) }),
            (name: "main window", find: { windowAttribute(kAXMainWindowAttribute, of: appElement) }),
            (name: "front window on screen", find: { frontWindowOnScreen(of: pid) }),
        ], ineligibility: ineligibility(of:))
        let notes = result.notes.isEmpty ? "" : " (\(result.notes.joined(separator: "; ")))"
        guard let window = result.window, let foundBy = result.foundBy else {
            Log.windows.notice("Window shortcut in \(name, privacy: .public): no window to act on\(notes, privacy: .public)")
            return nil
        }
        return (window, foundBy + notes, name)
    }

    private static func windowAttribute(_ attribute: String, of app: AXUIElement) -> WindowLookup<AXUIElement> {
        var value: CFTypeRef?
        let start = CFAbsoluteTimeGetCurrent()
        let error = AXUIElementCopyAttributeValue(app, attribute as CFString, &value)
        guard error == .success else {
            if appLooksHung(probe: error, waited: CFAbsoluteTimeGetCurrent() - start, patient: true) {
                return .unresponsive("no answer within \(windowCommandTimeout) s")
            }
            return .none("error \(error.rawValue)")
        }
        guard let value, CFGetTypeID(value) == AXUIElementGetTypeID() else {
            return .none("none reported")
        }
        return .window(value as! AXUIElement)
    }

    /// The app's frontmost normal window on screen, as the window server orders them, as an Accessibility
    /// element. It's found by hit-testing inside that window (near the top, then the middle); only a hit in
    /// that very window counts, not one in a window in front of it.
    private static func frontWindowOnScreen(of pid: pid_t) -> WindowLookup<AXUIElement> {
        let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID)
            as? [[String: Any]] ?? []
        let front = list.lazy.compactMap { info -> (id: CGWindowID, bounds: CGRect)? in
            guard (info[kCGWindowOwnerPID as String] as? pid_t) == pid,
                  (info[kCGWindowLayer as String] as? Int) == 0,
                  (info[kCGWindowAlpha as String] as? Double ?? 1) > 0,
                  let id = info[kCGWindowNumber as String] as? CGWindowID,
                  let dict = info[kCGWindowBounds as String] as? NSDictionary,
                  let bounds = CGRect(dictionaryRepresentation: dict as CFDictionary),
                  bounds.width >= 100, bounds.height >= 100 else {
                return nil
            }
            return (id, bounds)
        }.first
        guard let front else {
            return .none("none on screen")
        }
        for point in [CGPoint(x: front.bounds.midX, y: front.bounds.minY + 12),
                      CGPoint(x: front.bounds.midX, y: front.bounds.midY)] {
            if let hit = element(atQuartzPoint: point),
               let window = windowElement(from: hit),
               windowID(of: window) == front.id {
                return .window(window)
            }
        }
        return .none("window \(front.id) not reached by a hit-test")
    }

    /// The window a keyboard command acts on, with its frame and display. Logged either way: which window
    /// it is and where, or why there is none (otherwise the shortcut would do nothing, without a trace).
    private static func keyboardCommandTarget() -> (window: AXUIElement, frame: CGRect, screen: NSScreen)? {
        guard let found = windowForKeyboardCommand() else {
            return nil
        }
        let window = found.window
        guard let frame = frame(of: window) else {
            var value: CFTypeRef?
            let position = AXUIElementCopyAttributeValue(window, kAXPositionAttribute as CFString, &value).rawValue
            let size = AXUIElementCopyAttributeValue(window, kAXSizeAttribute as CFString, &value).rawValue
            Log.windows.notice("Window shortcut in \(found.app, privacy: .public): couldn't read the frame of the \(found.foundBy, privacy: .public) (position: error \(position), size: error \(size))")
            return nil
        }
        guard let screen = screen(containingQuartzRect: frame) else {
            Log.windows.notice("Window shortcut in \(found.app, privacy: .public): no display for the window at \(Int(frame.minX)), \(Int(frame.minY))")
            return nil
        }
        let id = windowID(of: window).map { String($0) } ?? "unknown"
        Log.windows.notice("Window shortcut in \(found.app, privacy: .public): acting on the \(found.foundBy, privacy: .public), window \(id, privacy: .public) at \(Int(frame.minX)), \(Int(frame.minY)), \(Int(frame.width))×\(Int(frame.height))")
        return (window, frame, screen)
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
        ineligibility(of: window) == nil
    }

    /// Why MacQoL can't move and resize `window`, or nil if it can: it has to be a standard window (not a
    /// panel, dialog or sheet) whose size can be set.
    static func ineligibility(of window: AXUIElement) -> String? {
        if let sr = subrole(of: window), sr != (kAXStandardWindowSubrole as String) {
            return sr
        }
        var isSettable: DarwinBoolean = false
        let err = AXUIElementIsAttributeSettable(window, kAXSizeAttribute as CFString, &isSettable)
        guard err == .success else {
            return "size unavailable, error \(err.rawValue)"
        }
        return isSettable.boolValue ? nil : "fixed size"
    }

    /// What was clicked, in a window MacQoL can move and resize.
    struct WindowHit {
        let element: AXUIElement
        let window: AXUIElement
        let frame: CGRect
    }

    static func windowHit(atQuartzPoint point: CGPoint) -> WindowHit? {
        guard let hit = element(atQuartzPoint: point),
              let window = windowElement(from: hit),
              isResizableStandardWindow(window),
              let frame = frame(of: window) else {
            return nil
        }
        return WindowHit(element: hit, window: window, frame: frame)
    }

    /// Whether a click at `point` was on the window's title bar itself, not on something in it. Off too if the
    /// app is too slow to say: this runs while the click waits to be passed on.
    static func isOnTitlebar(_ hit: WindowHit, at point: CGPoint) -> Bool {
        guard isInTitlebarArea(point, ofWindowAt: hit.frame) else { return false }
        let start = CFAbsoluteTimeGetCurrent()
        return isOnControl(hit.element) { element in
            CFAbsoluteTimeGetCurrent() - start < 0.1 ? roleAndParent(of: element) : nil
        } == false
    }

    /// The strip at the top of a window, without the close, minimize and zoom buttons.
    static func isInTitlebarArea(_ point: CGPoint, ofWindowAt frame: CGRect) -> Bool {
        let titlebarHeight: CGFloat = 56
        let trafficLightWidth: CGFloat = 72
        let relY = point.y - frame.minY
        return relY >= 0 && relY <= titlebarHeight && point.x - frame.minX >= trafficLightWidth
    }

    /// Roles of things in a title bar that clicks are meant for.
    private static let controlRoles: Set<String> = [
        kAXButtonRole as String,
        kAXRadioButtonRole as String, // Also tabs, in most apps
        kAXCheckBoxRole as String,
        kAXTextFieldRole as String,
        kAXTextAreaRole as String,
        kAXComboBoxRole as String,
        kAXPopUpButtonRole as String,
        kAXMenuButtonRole as String,
        kAXMenuItemRole as String,
        kAXSliderRole as String,
        kAXRowRole as String,
        kAXCellRole as String,
        "AXLink",
        "AXTab"
    ]

    /// Whether `element` is a control or part of one, such as the icon or the title in a tab: apps may name
    /// either. `look` gives an element's role and parent, or nil if the app doesn't answer; then this is nil too.
    static func isOnControl<Element>(_ element: Element, look: (Element) -> (role: String?, parent: Element?)?) -> Bool? {
        var current = element
        for _ in 0..<6 {
            guard let (role, parent) = look(current) else { return nil }
            if role == (kAXWindowRole as String) {
                return false
            }
            if let role, controlRoles.contains(role) {
                return true
            }
            guard let parent else { return false }
            current = parent
        }
        return false
    }

    /// Both with one question to the app. Nil if it doesn't answer in time.
    private static func roleAndParent(of element: AXUIElement) -> (role: String?, parent: AXUIElement?)? {
        var found: CFArray?
        let attributes = [kAXRoleAttribute, kAXParentAttribute] as CFArray
        let result = AXUIElementCopyMultipleAttributeValues(element, attributes, AXCopyMultipleAttributeOptions(), &found)
        guard result == .success, let values = found as? [CFTypeRef], values.count == 2 else {
            return result == .cannotComplete ? nil : (nil, nil)
        }
        // An attribute the element doesn't have comes back as an error value instead
        let parent = CFGetTypeID(values[1]) == AXUIElementGetTypeID() ? (values[1] as! AXUIElement) : nil
        return (values[0] as? String, parent)
    }

    static func isSameWindow(_ a: AXUIElement, _ b: AXUIElement) -> Bool {
        if let idA = windowID(of: a), let idB = windowID(of: b) {
            return idA == idB
        }
        return CFEqual(a, b)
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

    /// How long window commands wait for an app; the event tap's hit-tests use the global 0.25 s.
    private static let windowCommandTimeout: Float = 1.0

    /// Moves and resizes `window`. `current`, if the caller knows it, is the window's frame right now.
    ///
    /// Window commands (shortcuts, double-click, snapping on drop) use `settle: true`: they get a longer
    /// Accessibility timeout than the event tap's hit-tests, and the frame is checked again shortly after
    /// and applied once more if the app hadn't taken it (some apps, e.g. Firefox, resize asynchronously).
    /// Calls made mid-drag, inside the event tap, pass `false` to stay quick.
    static func clearPendingSettleCheck(for window: AXUIElement) {
        latestSettleCheck.removeValue(forKey: windowKey(for: window))
    }

    static func setFrame(_ rect: CGRect, of window: AXUIElement, settle: Bool = true, from current: CGRect? = nil) {
        if settle {
            AXUIElementSetMessagingTimeout(window, windowCommandTimeout)
        } else {
            // A drag has taken over this window: drop any pending settle check so it can't pull it back
            latestSettleCheck.removeValue(forKey: windowKey(for: window))
        }
        applyFrame(rect, to: window, patient: settle, from: current)
        if settle {
            scheduleSettleCheck(for: rect, of: window)
        }
    }

    /// Sets size and position in three steps (the step repeated at the end catches apps that adjust one to
    /// the other). A window that gets smaller is resized first and then moved, one that grows is moved first,
    /// so it never sticks out past its target in between, onto another display, say.
    /// `patient`: window commands give the app the longer timeout; mid-drag calls keep the tap's short one.
    private static func applyFrame(_ rect: CGRect, to window: AXUIElement, patient: Bool, from current: CGRect?) {
        withEnhancedUserInterfaceOff(for: window, patient: patient) {
            let currentSize = current?.size ?? (patient ? frame(of: window)?.size : nil)
            if shrinksFirst(from: currentSize, to: rect.size) {
                setSize(rect.size, of: window)
                setPosition(rect.origin, of: window)
                setSize(rect.size, of: window)
            } else {
                setPosition(rect.origin, of: window)
                setSize(rect.size, of: window)
                setPosition(rect.origin, of: window)
            }
        }
    }

    /// Whether going from `current` to `target` shrinks the window in both directions (then it's resized
    /// before it's moved). With the current size unknown, it's moved first, as before.
    static func shrinksFirst(from current: CGSize?, to target: CGSize) -> Bool {
        guard let current else { return false }
        return target.width <= current.width && target.height <= current.height
    }

    /// While an app's `AXEnhancedUserInterface` is on (assistive and automation tools switch it on), apps
    /// such as Firefox and Chromium animate frame changes, and the size change gets lost: the window only
    /// moves. Other window managers (Rectangle, yabai) switch it off around each change, as done here.
    ///
    /// Reading the flag doubles as a responsiveness check: an app that doesn't answer this quick read in
    /// time is hung, so the frame calls, each of which would wait out the timeout again, are skipped.
    private static func withEnhancedUserInterfaceOff(for window: AXUIElement, patient: Bool, _ body: () -> Void) {
        var pid: pid_t = 0
        guard AXUIElementGetPid(window, &pid) == .success else {
            body()
            return
        }
        let app = AXUIElementCreateApplication(pid)
        if patient {
            AXUIElementSetMessagingTimeout(app, windowCommandTimeout)
        }
        let attribute = "AXEnhancedUserInterface" as CFString
        var value: CFTypeRef?
        let probeStart = CFAbsoluteTimeGetCurrent()
        let probe = AXUIElementCopyAttributeValue(app, attribute, &value)
        if probe == .cannotComplete {
            let waited = CFAbsoluteTimeGetCurrent() - probeStart
            if appLooksHung(probe: probe, waited: waited, patient: patient) {
                Log.windows.notice("Skipped a window change: \(appName(pid), privacy: .public) didn't answer within \(windowCommandTimeout) s")
                return
            }
            if waited >= 0.1 {
                Log.windows.notice("\(appName(pid), privacy: .public) was slow to answer (\(Int(waited * 1000)) ms); sending the window change anyway")
            } else {
                Log.windows.notice("\(appName(pid), privacy: .public) can't report AXEnhancedUserInterface; sending the window change without it")
            }
            body()
            return
        }
        let wasOn = probe == .success && (value as? Bool) == true
        if wasOn {
            Log.windows.notice("\(appName(pid), privacy: .public) has AXEnhancedUserInterface on; switched off for the window change")
            AXUIElementSetAttributeValue(app, attribute, kCFBooleanFalse)
        }
        body()
        if wasOn {
            AXUIElementSetAttributeValue(app, attribute, kCFBooleanTrue)
        }
    }

    /// Whether a failed read means the app is hung. Some apps with their own Accessibility implementation
    /// (Java, Qt) answer an attribute they don't know with an immediate .cannotComplete, so only a read that
    /// waited out most of the timeout counts. Mid-drag the timeout is short and the app busy with the drag,
    /// so a drag never treats an app as hung.
    static func appLooksHung(probe: AXError, waited: CFTimeInterval, patient: Bool) -> Bool {
        patient && probe == .cannotComplete && waited >= Double(windowCommandTimeout) / 2
    }

    private static func appName(_ pid: pid_t) -> String {
        NSRunningApplication(processIdentifier: pid)?.bundleIdentifier ?? "pid \(pid)"
    }

    /// The newest settle check per window, so an older check never re-applies a superseded frame.
    private static var latestSettleCheck: [String: Int] = [:]
    private static var settleCheckCounter = 0

    private static func scheduleSettleCheck(for target: CGRect, of window: AXUIElement) {
        let key = windowKey(for: window)
        settleCheckCounter += 1
        let id = settleCheckCounter
        latestSettleCheck[key] = id
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) {
            // The command ends here whichever way this check goes: back to the global timeout
            defer { AXUIElementSetMessagingTimeout(window, 0) }
            guard latestSettleCheck[key] == id else { return }
            latestSettleCheck.removeValue(forKey: key)
            // A mouse button is down: the user is already dragging or resizing this (or another) window
            guard NSEvent.pressedMouseButtons == 0 else { return }
            if let actual = frame(of: window), !isApproximatelyEqual(actual, target, tolerance: 4) {
                Log.windows.notice("Window frame didn't take (wanted \(Int(target.width))×\(Int(target.height)), got \(Int(actual.width))×\(Int(actual.height))); applying it again")
                applyFrame(target, to: window, patient: true, from: actual)
            }
        }
    }

    /// Async apps settle late: once the settle check has run, record where the window really ended up.
    private static func refreshAppliedFrameLater(of window: AXUIElement, key: String) {
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) {
            guard var state = savedStates[key], !state.appliedFrame.isNull, let actual = frame(of: window) else { return }
            state.appliedFrame = actual
            savedStates[key] = state
        }
    }

    // MARK: - Maximize / Restore / Snap / Center / Multi-Monitor

    private static func windowKey(for window: AXUIElement) -> String {
        if let winID = windowID(of: window) {
            return "wid:\(winID)"
        }
        var pid: pid_t = 0
        AXUIElementGetPid(window, &pid)
        return "ax:\(pid):\(CFHash(window))"
    }

    /// The window server's ID for the window, if the app exposes it.
    static func windowID(of window: AXUIElement) -> CGWindowID? {
        var winID: CGWindowID = 0
        guard _AXUIElementGetWindow(window, &winID) == .success, winID != 0 else { return nil }
        return winID
    }

    /// Where the window server has the window right now (Quartz coordinates, like Accessibility frames).
    /// The Accessibility frame comes from the app and lags behind during a title bar drag; this is live,
    /// and it doesn't wait on the app at all. Bounds need no Screen Recording permission.
    static func serverFrame(ofWindowID windowID: CGWindowID) -> CGRect? {
        guard let list = CGWindowListCopyWindowInfo([.optionIncludingWindow], windowID) as? [[String: Any]],
              let bounds = list.first?[kCGWindowBounds as String] as? NSDictionary else {
            return nil
        }
        return CGRect(dictionaryRepresentation: bounds as CFDictionary)
    }

    /// For log messages: the bundle ID of the app that owns `element`.
    static func appName(of element: AXUIElement) -> String {
        var pid: pid_t = 0
        AXUIElementGetPid(element, &pid)
        return appName(pid)
    }

    static func handleScreenConfigurationChanged() {
        let validVisibleRects = NSScreen.screens.map { appKitToQuartz($0.visibleFrame) }
        for (key, var state) in savedStates {
            let stillExists = validVisibleRects.contains { isApproximatelyEqual($0, state.screenVisibleQuartz, tolerance: 24) }
            if !stillExists {
                state.appliedFrame = .null
                state.requestedFrame = nil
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

    /// Records a snap (or a maximize, `maximized`) of the window from `frame` to `applied`. An earlier
    /// original frame is kept, so Restore goes back to the size before the first snap.
    static func saveFrameIfNeeded(
        _ frame: CGRect,
        applied: CGRect,
        requested: CGRect? = nil,
        maximized: Bool,
        for window: AXUIElement,
        on screen: NSScreen
    ) {
        let key = windowKey(for: window)
        let maxQuartz = appKitToQuartz(screen.visibleFrame)
        if let state = stateAfterChange(savedStates[key], from: frame, applied: applied, requested: requested,
                                        maximized: maximized, visible: maxQuartz) {
            savedStates[key] = state
        }
    }

    /// The saved state after MacQoL snaps or maximizes a window from `frame` to `applied` (having asked for
    /// `requested`); nil (nothing to save) for a first change that starts from an already maximized window.
    static func stateAfterChange(
        _ existing: SavedWindowState?,
        from frame: CGRect,
        applied: CGRect,
        requested: CGRect? = nil,
        maximized: Bool,
        visible: CGRect
    ) -> SavedWindowState? {
        // Keep the earlier originalFrame only if the window wasn't manually resized since the previous snap
        if var state = existing, isStillAsLeft(current: frame, state: state) {
            state.appliedFrame = applied
            state.requestedFrame = requested
            state.screenVisibleQuartz = visible
            state.appliedIsMaximized = maximized
            return state
        }
        guard !isApproximatelyEqual(frame, visible, tolerance: 24) else {
            return nil
        }
        return SavedWindowState(originalFrame: frame, appliedFrame: applied, screenVisibleQuartz: visible,
                                appliedIsMaximized: maximized, requestedFrame: requested)
    }

    /// Whether a title-bar double-click restores the window rather than maximizing it: only a maximized
    /// window is restored, one that fills the visible frame or sits where MacQoL's last maximize left it
    /// (apps that limit their size don't fill it). A window snapped to a half, third or quarter is maximized.
    static func doubleClickRestores(current: CGRect, visible: CGRect, saved: SavedWindowState?) -> Bool {
        let fillsVisibleFrame = abs(current.minX - visible.minX) <= 20 &&
                                abs(current.minY - visible.minY) <= 24 &&
                                abs(current.width - visible.width) <= 36 &&
                                abs(current.height - visible.height) <= 44
        if fillsVisibleFrame {
            return true
        }
        guard let saved, saved.appliedIsMaximized, !saved.appliedFrame.isNull,
              isApproximatelyEqual(saved.screenVisibleQuartz, visible, tolerance: 24) else {
            return false
        }
        return isApproximatelyEqual(current, saved.appliedFrame, tolerance: 24)
    }

    static func toggleMaximize(window: AXUIElement) {
        guard let currentFrame = frame(of: window),
              let screen = screen(containingQuartzRect: currentFrame) else {
            return
        }

        let maxQuartz = appKitToQuartz(screen.visibleFrame)
        let key = windowKey(for: window)

        // If already maximized on this screen -> restore to sanitized previous frame (or centered 75% fallback)
        if doubleClickRestores(current: currentFrame, visible: maxQuartz, saved: savedStates[key]) {
            let fallback = CGRect(
                x: floor(maxQuartz.minX + maxQuartz.width * 0.125),
                y: floor(maxQuartz.minY + maxQuartz.height * 0.11),
                width: floor(maxQuartz.width * 0.75),
                height: floor(maxQuartz.height * 0.78)
            )
            let rawRestore = savedStates[key]?.originalFrame ?? fallback
            let targetRestore = sanitizeRestoreFrame(rawRestore, on: maxQuartz)
            setFrame(targetRestore, of: window, from: currentFrame)
            savedStates.removeValue(forKey: key)
            return
        }

        // Otherwise maximize to current screen's visibleFrame
        let originalToKeep: CGRect
        if let existing = savedStates[key],
           isStillAsLeft(current: currentFrame, state: existing),
           (existing.originalFrame.width < maxQuartz.width - 36 || existing.originalFrame.height < maxQuartz.height - 36) {
            originalToKeep = existing.originalFrame
        } else {
            originalToKeep = currentFrame
        }

        setFrame(maxQuartz, of: window, from: currentFrame)
        let settledNow = frame(of: window) ?? maxQuartz
        savedStates[key] = SavedWindowState(
            originalFrame: originalToKeep,
            appliedFrame: settledNow,
            screenVisibleQuartz: maxQuartz,
            appliedIsMaximized: true,
            requestedFrame: maxQuartz
        )
        refreshAppliedFrameLater(of: window, key: key)
    }

    static func restoreIfSaved(window: AXUIElement) -> Bool {
        let key = windowKey(for: window)
        guard let saved = savedStates[key],
              let currentFrame = frame(of: window),
              let screen = screen(containingQuartzRect: currentFrame) else {
            return false
        }
        guard isStillAsLeft(current: currentFrame, state: saved) else {
            savedStates.removeValue(forKey: key)
            return false
        }
        let maxQuartz = appKitToQuartz(screen.visibleFrame)
        let restored = sanitizeRestoreFrame(saved.originalFrame, on: maxQuartz)
        setFrame(restored, of: window, from: currentFrame)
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
        guard let state = savedStates[key],
              let screen = screen(containingQuartzPoint: currentCursor) else {
            Log.windows.debug("Window drag in \(appName(of: window), privacy: .public): no saved size to restore")
            return nil
        }
        // Resized by hand (or changed otherwise) since MacQoL snapped it: the saved size is stale
        guard isStillAsLeft(current: initialFrame, state: state) else {
            Log.windows.notice("Window drag in \(appName(of: window), privacy: .public): not unsnapping, it changed since it was snapped (now \(Int(initialFrame.width))×\(Int(initialFrame.height)), snapped \(Int(state.appliedFrame.width))×\(Int(state.appliedFrame.height)))")
            savedStates.removeValue(forKey: key)
            return nil
        }
        let rawSaved = state.originalFrame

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
        // Mid-drag, inside the event tap: no settle check (it would fight the drag)
        setFrame(restored, of: window, settle: false, from: initialFrame)
        logUnsnapOutcome(of: window, wanted: restored)
        return restored
    }

    /// Whether a window still has the size MacQoL gave it when snapping (24 pt slack, for apps that round
    /// their size). After a display change the applied frame is unknown (`.null`) and counts as changed.
    static func isStillAsSnapped(current: CGRect, applied: CGRect) -> Bool {
        guard !applied.isNull else { return false }
        return abs(current.width - applied.width) <= 24 && abs(current.height - applied.height) <= 24
    }

    /// After a drag that unsnapped `window`, gives it `size` if it hasn't fully taken it: apps that run their
    /// own window drag (Firefox) may only partly apply a resize made mid-drag. Only the size is set, because
    /// the app's reported position can still lag behind where the drag left the window.
    static func ensureSize(_ size: CGSize, of window: AXUIElement) {
        AXUIElementSetMessagingTimeout(window, windowCommandTimeout)
        defer { AXUIElementSetMessagingTimeout(window, 0) }
        guard let current = frame(of: window)?.size,
              abs(current.width - size.width) > 4 || abs(current.height - size.height) > 4 else {
            return
        }
        Log.windows.notice("Unsnap size hadn't fully taken during the drag (\(Int(current.width))×\(Int(current.height)), wanted \(Int(size.width))×\(Int(size.height))); setting it again")
        withEnhancedUserInterfaceOff(for: window, patient: true) {
            setSize(size, of: window)
        }
    }

    /// Records whether the app took the unsnap size. Apps that run their own window drag (Firefox, Chromium)
    /// may not honour a resize while the drag is in progress.
    private static func logUnsnapOutcome(of window: AXUIElement, wanted: CGRect) {
        var pid: pid_t = 0
        AXUIElementGetPid(window, &pid)
        let app = appName(pid)
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) {
            let actual = frame(of: window)
            let size = actual.map { "\(Int($0.width))×\(Int($0.height))" } ?? "unknown (no answer)"
            if let actual, abs(actual.width - wanted.width) <= 4, abs(actual.height - wanted.height) <= 4 {
                Log.windows.debug("Unsnap on drag in \(app, privacy: .public): window is \(size, privacy: .public) as wanted")
            } else {
                Log.windows.notice("Unsnap on drag in \(app, privacy: .public) didn't fully take: wanted \(Int(wanted.width))×\(Int(wanted.height)), window is \(size, privacy: .public) 0.3 s later")
            }
        }
    }

    /// The last zone MacQoL snapped each window to, and where the window ended up (refreshed once the app
    /// has settled), so a repeated half shortcut can step to the next size.
    private static var lastSnaps: [String: (zone: SnapZone, frame: CGRect)] = [:]

    static func snap(window: AXUIElement, to zone: SnapZone, on screen: NSScreen, originalFrame: CGRect?) {
        let targetQuartz = appKitToQuartz(zone.targetAppKitFrame(on: screen))
        setFrame(targetQuartz, of: window, from: originalFrame)
        let settled = frame(of: window) ?? targetQuartz
        let key = windowKey(for: window)
        lastSnaps[key] = (zone, settled)
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) {
            guard lastSnaps[key]?.zone == zone, let actual = frame(of: window) else { return }
            lastSnaps[key] = (zone, actual)
        }
        if let orig = originalFrame {
            // Keeps an earlier saved original, so Restore goes back to the size before the first snap
            saveFrameIfNeeded(orig, applied: settled, requested: targetQuartz, maximized: zone == .maximize, for: window, on: screen)
            refreshAppliedFrameLater(of: window, key: key)
        }
    }

    /// `cycle`: a repeated Left/Right Half steps through ½ → ⅔ → ⅓ (see `SnapZone.cycled`).
    static func snapFocusedWindow(to zone: SnapZone, cycle: Bool = false) {
        guard let (window, currentFrame, screen) = keyboardCommandTarget() else {
            return
        }
        var target = zone
        if cycle {
            let last = lastSnaps[windowKey(for: window)]
            let unchanged = last.map {
                isStillAtLastSnap(currentFrame, settled: $0.frame, target: appKitToQuartz($0.zone.targetAppKitFrame(on: screen)))
            } ?? false
            target = SnapZone.cycled(zone, last: last?.zone, windowUnchanged: unchanged)
        }
        snap(window: window, to: target, on: screen, originalFrame: currentFrame)
    }

    /// Whether a window is still where MacQoL last snapped it: where it had settled when the snap was
    /// recorded, or the zone's target frame. An app that resizes asynchronously (Firefox) may not have
    /// settled yet at that point, and a quick repeated press must still count as a repeat.
    static func isStillAtLastSnap(_ current: CGRect, settled: CGRect, target: CGRect) -> Bool {
        isApproximatelyEqual(current, settled, tolerance: 24) || isApproximatelyEqual(current, target, tolerance: 24)
    }

    static func centerFocusedWindow() {
        guard let (window, currentFrame, screen) = keyboardCommandTarget() else {
            return
        }
        center(window, from: currentFrame, on: screen)
    }

    private static func center(_ window: AXUIElement, from currentFrame: CGRect, on screen: NSScreen) {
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
        setFrame(centered, of: window, from: currentFrame)
    }

    static func restoreOrCenterFocusedWindow() {
        guard let (window, currentFrame, screen) = keyboardCommandTarget() else {
            return
        }
        if !restoreIfSaved(window: window) {
            center(window, from: currentFrame, on: screen)
        }
    }

    /// Indices of `frames` (AppKit screen frames) from left to right; ties, as with stacked displays, go
    /// bottom to top.
    static func leftToRightOrder(of frames: [CGRect]) -> [Int] {
        frames.indices.sorted { (frames[$0].minX, frames[$0].minY) < (frames[$1].minX, frames[$1].minY) }
    }

    /// `direction` -1 moves to the display on the left, +1 to the one on the right (wrapping around).
    static func moveFocusedWindowToScreen(direction: Int) {
        // Spatial order, not the system's display list order (which only matters from three displays on)
        let screens = leftToRightOrder(of: NSScreen.screens.map(\.frame)).map { NSScreen.screens[$0] }
        guard screens.count > 1 else {
            Log.windows.notice("Move to display: only one display connected")
            return
        }
        guard let (window, currentFrame, currentScreen) = keyboardCommandTarget() else {
            return
        }
        guard let currentIndex = screens.firstIndex(of: currentScreen) else {
            Log.windows.notice("Move to display: the window's display isn't in the display list")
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

        setFrame(CGRect(x: newX, y: newY, width: newW, height: newH), of: window, from: currentFrame)
    }

    private static func isApproximatelyEqual(_ a: CGRect, _ b: CGRect, tolerance: CGFloat) -> Bool {
        abs(a.minX - b.minX) <= tolerance &&
        abs(a.minY - b.minY) <= tolerance &&
        abs(a.width - b.width) <= tolerance &&
        abs(a.height - b.height) <= tolerance
    }
}
