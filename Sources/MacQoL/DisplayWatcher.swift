import Cocoa

extension ExternalDisplay {
    /// The external displays connected now, from left to right. (A display mirroring another isn't listed.)
    static var connected: [ExternalDisplay] {
        NSScreen.screens
            .sorted { $0.frame.minX < $1.frame.minX }
            .compactMap { screen in
                guard let number = screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? CGDirectDisplayID,
                      CGDisplayIsBuiltin(number) == 0 else {
                    return nil
                }
                // Not the display number, which changes from one connection to the next
                let id = "\(CGDisplayVendorNumber(number))-\(CGDisplayModelNumber(number))-\(CGDisplaySerialNumber(number))"
                return ExternalDisplay(id: id, name: screen.localizedName)
            }
    }
}

/// Notices when external displays are connected. Main thread only.
///
/// macOS reports that as a burst of changes, and waking the Mac can make a connected display vanish and come
/// back. So this looks only once the displays have been left alone for a while, and not while the screen is
/// locked: a display counts as connected when it wasn't there the last time this looked.
final class DisplayWatcher {
    static let shared = DisplayWatcher()

    /// How long to wait before looking. Longer when a display went away, which on waking is often brief.
    struct Delays {
        var afterChange: TimeInterval = 3
        var afterDisplayGone: TimeInterval = 10
        var whileLocked: TimeInterval = 5
    }

    var onConnected: (([ExternalDisplay]) -> Void)?

    private let connectedDisplays: () -> [ExternalDisplay]
    private let isScreenLocked: () -> Bool
    private let delays: Delays
    private var known: [ExternalDisplay] = []
    private var pendingLook: DispatchWorkItem?
    private var isWaitingForUnlock = false
    private var observer: NSObjectProtocol?

    init(
        connectedDisplays: @escaping () -> [ExternalDisplay] = { ExternalDisplay.connected },
        isScreenLocked: @escaping () -> Bool = DisplayWatcher.loginWindowIsInFront,
        delays: Delays = Delays()
    ) {
        self.connectedDisplays = connectedDisplays
        self.isScreenLocked = isScreenLocked
        self.delays = delays
    }

    /// Displays that are already there don't count as connected.
    func start() {
        guard observer == nil else { return }
        known = connectedDisplays()
        observer = NotificationCenter.default.addObserver(
            forName: NSApplication.didChangeScreenParametersNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            self?.displaysChanged()
        }
    }

    func displaysChanged() {
        let now = connectedDisplays()
        let someGone = known.contains { !now.contains($0) }
        look(after: someGone ? delays.afterDisplayGone : delays.afterChange)
    }

    private func look(after delay: TimeInterval) {
        pendingLook?.cancel()
        let work = DispatchWorkItem { [weak self] in
            self?.look()
        }
        pendingLook = work
        DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: work)
    }

    private func look() {
        if isScreenLocked() {
            if !isWaitingForUnlock {
                isWaitingForUnlock = true
                Log.windows.notice("Displays changed while the screen is locked: waiting until it's unlocked")
            }
            look(after: delays.whileLocked)
            return
        }
        isWaitingForUnlock = false
        let now = connectedDisplays()
        let new = now.filter { !known.contains($0) }
        known = now
        if !new.isEmpty {
            onConnected?(new)
        }
    }

    /// While the screen is locked, the login window is the app in front.
    private static func loginWindowIsInFront() -> Bool {
        NSWorkspace.shared.frontmostApplication?.bundleIdentifier == "com.apple.loginwindow"
    }
}
