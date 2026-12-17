import Cocoa

/// MacQoL's mouse hook: one at a time, and none without the permission. The permission is a switch here, and the hook
/// only listens (see SystemStandIns.swift). Without the real permission macOS never switches it on, so what's checked
/// is how many the window server has.
func testMouseHook() {
    guard StandIn.isInPlace else {
        Isolation.stop("MacQoL's code reaches macOS instead of the stand-ins, and would hook the real mouse")
    }

    func hooks() -> Int {
        var count: UInt32 = 0
        CGGetEventTapList(0, nil, &count)
        var list = [CGEventTapInformation](repeating: CGEventTapInformation(), count: Int(count) + 8)
        CGGetEventTapList(UInt32(list.count), &list, &count)
        return list.prefix(Int(count)).filter { $0.tappingProcess == getpid() }.count
    }
    func changeDisplays() {
        NotificationCenter.default.post(name: NSApplication.didChangeScreenParametersNotification, object: nil)
    }
    let events = EventManager()
    var lost = 0
    events.onPermissionLost = { lost += 1 }

    StandIn.isTrusted = false
    check("no permission: no hook", !events.start() && !events.isRunning && hooks() == 0)
    StandIn.isTrusted = true
    check("with it: one hook", events.start() && events.isRunning && hooks() == 1, "\(hooks())")
    spin(1.5)
    check("and it stays", events.isRunning && hooks() == 1 && lost == 0)

    // MARK: Replacing it, which used to leave the old one behind
    for _ in 0..<3 {
        changeDisplays()
        spin(0.1)
    }
    check("displays changed three times: still one hook", events.isRunning && hooks() == 1, "\(hooks())")
    for _ in 0..<3 {
        NSWorkspace.shared.notificationCenter.post(name: NSWorkspace.didWakeNotification, object: nil)
        spin(0.2)
        NSWorkspace.shared.notificationCenter.post(name: NSWorkspace.screensDidWakeNotification, object: nil)
        changeDisplays()
        spin(1.2)
    }
    check("woken up three times, displays and all: still one", events.isRunning && hooks() == 1 && lost == 0, "\(hooks())")

    // MARK: The permission is taken away. A hook that stayed could hold up every click on the Mac
    StandIn.isTrusted = false
    let start = CFAbsoluteTimeGetCurrent()
    while hooks() > 0, CFAbsoluteTimeGetCurrent() - start < 4 {
        spin(0.02)
    }
    let seconds = CFAbsoluteTimeGetCurrent() - start
    check("taken away: the hook is gone within a second", hooks() == 0 && seconds < 1.5, String(format: "%d after %.2f s", hooks(), seconds))
    check("MacQoL hears about it, once", !events.isRunning && lost == 1, "\(lost)×")
    spin(1.5)
    check("and not again", lost == 1)
    changeDisplays()
    spin(0.2)
    check("a display change doesn't bring it back without permission", hooks() == 0)

    StandIn.isTrusted = true
    check("given again: one hook", events.start() && hooks() == 1)
    StandIn.isTrusted = false
    let end = Date().addingTimeInterval(1.5)
    while Date() < end {
        RunLoop.main.run(mode: .eventTracking, before: end) // As while a menu is open
    }
    check("taken away while a menu is open: gone as well", hooks() == 0 && lost == 2, "\(lost)×")

    StandIn.isTrusted = true
    _ = events.start()
    events.stop()
    check("stopped on quitting: no hook left", hooks() == 0 && !events.isRunning)
    StandIn.isTrusted = false
    spin(1.3)
    check("and no word about the permission afterwards", lost == 2)
}
