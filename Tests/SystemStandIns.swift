import ApplicationServices

// Two system calls that stay inside the test program. A function it defines itself comes before one of the same name
// in a framework, so all of MacQoL's code lands here instead of in macOS. Groups that depend on it make sure first
// (`StandIn.isInPlace`).

enum StandIn {
    /// What MacQoL hears when it asks whether it may control other apps. Off, whatever the Terminal is allowed to do.
    static var isTrusted = false
    fileprivate(set) static var createdHooks = 0

    static var isInPlace: Bool {
        let (before, hooks) = (isTrusted, createdHooks)
        isTrusted = true
        let saysYes = AccessibilityHelper.isTrusted
        isTrusted = false
        let saysNo = !AccessibilityHelper.isTrusted
        isTrusted = before
        // Harmless even if it did reach macOS: it would only listen, for nothing
        if let hook = CGEvent.tapCreate(tap: .cgSessionEventTap, place: .tailAppendEventTap, options: .listenOnly, eventsOfInterest: 0,
                                        callback: { _, _, event, _ in Unmanaged.passUnretained(event) }, userInfo: nil) {
            CFMachPortInvalidate(hook)
        }
        return saysYes && saysNo && createdHooks == hooks + 1
    }
}

@_cdecl("AXIsProcessTrusted")
func standInForAXIsProcessTrusted() -> UInt8 {
    StandIn.isTrusted ? 1 : 0
}

/// Makes a real mouse hook, but one that only listens, and only for drags with the middle button. MacQoL's own takes
/// clicks and scrolling, which would act on whatever the person at this Mac is doing.
@_cdecl("CGEventTapCreate")
func standInForCGEventTapCreate(
    _ location: UInt32, _ place: UInt32, _ options: UInt32, _ events: UInt64,
    _ callback: UnsafeRawPointer?, _ userInfo: UnsafeMutableRawPointer?
) -> UnsafeMutableRawPointer? {
    StandIn.createdHooks += 1
    typealias Create = @convention(c) (UInt32, UInt32, UInt32, UInt64, UnsafeRawPointer?, UnsafeMutableRawPointer?) -> UnsafeMutableRawPointer?
    let original = dlsym(UnsafeMutableRawPointer(bitPattern: -1), "CGEventTapCreate")! // RTLD_NEXT: macOS's own
    let dragsWithTheMiddleButton = UInt64(1) << CGEventType.otherMouseDragged.rawValue
    return unsafeBitCast(original, to: Create.self)(location, place, CGEventTapOptions.listenOnly.rawValue, dragsWithTheMiddleButton, callback, userInfo)
}
