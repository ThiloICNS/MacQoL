import Cocoa

/// What an app's shortcut does (Settings → Shortcuts → Apps): brings the app to the front or, if it's already
/// there, goes back to the app that was in front before. Main thread only.
final class AppSwitcher {
    static let shared = AppSwitcher(system: .live)

    /// The calls that look at and switch between apps, so tests can run without taking anyone's keyboard focus.
    struct System {
        var frontmostApp: () -> NSRunningApplication?
        /// Whether the app has a window on screen, in the Spaces showing now.
        var hasWindowOnScreen: (NSRunningApplication) -> Bool
        /// As a click on the app's Dock icon does: starts it, shows it if it's hidden, and gives it a window
        /// if it has none.
        var open: (_ bundleID: String) -> Void
        /// Brings the app and its windows to the front. An app without a window doesn't get one.
        var activate: (NSRunningApplication) -> Void
    }

    /// How long macOS gets to switch apps before it counts as not having done so.
    static let switchTimeout: TimeInterval = 0.4

    private let system: System
    /// The apps that have been in front, latest first. Held strongly: NSWorkspace doesn't keep the app objects
    /// it hands out alive.
    private var recentApps: [NSRunningApplication] = []
    /// How often any app has come to the front.
    private var switches = 0
    private var observer: NSObjectProtocol?

    init(system: System) {
        self.system = system
    }

    /// Starts keeping track of which app is in front.
    func start() {
        guard observer == nil else { return }
        if let app = system.frontmostApp() {
            appCameToFront(app)
        }
        observer = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didActivateApplicationNotification,
            object: nil,
            queue: .main
        ) { [weak self] note in
            if let app = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication {
                self?.appCameToFront(app)
            }
        }
    }

    func appCameToFront(_ app: NSRunningApplication) {
        switches += 1
        // Only apps one would go back to: not MacQoL itself, another menu bar app or a system prompt
        guard app.activationPolicy == .regular, app != .current else { return }
        recentApps.removeAll { $0 == app || $0.isTerminated }
        recentApps.insert(app, at: 0)
    }

    /// `action`, the shortcut of the app `bundleID`, was pressed.
    func shortcutPressed(_ action: HotkeyAction, bundleID: String) {
        // In front without a window (all closed or minimized), the shortcut is wanted for getting one
        guard let front = system.frontmostApp(), front.bundleIdentifier == bundleID, system.hasWindowOnScreen(front) else {
            Log.apps.notice("\(action.rawValue, privacy: .public): bringing its app to the front")
            system.open(bundleID)
            return
        }
        guard let previous = recentApps.first(where: { $0 != front && !$0.isTerminated && !$0.isHidden }) else {
            Log.apps.notice("\(action.rawValue, privacy: .public): in front already, with no app to go back to")
            return
        }
        Log.apps.notice("\(action.rawValue, privacy: .public): in front already, going back to the app before")
        goBack(to: previous, from: front)
    }

    private func goBack(to previous: NSRunningApplication, from front: NSRunningApplication) {
        let switchesBefore = switches
        system.activate(previous)
        // macOS doesn't promise to do that for an app that isn't in front itself. If nothing happened, go
        // the surer way; not first, because it also gives an app without a window a new one (Finder, say).
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.switchTimeout) { [weak self] in
            guard let self, self.switches == switchesBefore, self.system.frontmostApp() == front,
                  let bundleID = previous.bundleIdentifier else {
                return
            }
            Log.apps.notice("Going back had no effect; opening the app instead")
            self.system.open(bundleID)
        }
    }
}

// MARK: - The real calls

extension AppSwitcher.System {
    static let live = AppSwitcher.System(
        frontmostApp: { NSWorkspace.shared.frontmostApplication },
        hasWindowOnScreen: { hasWindowOnScreen(pid: $0.processIdentifier) },
        open: { openApp($0) },
        activate: { $0.activate(options: [.activateAllWindows]) }
    )

    /// Reads no window titles, so it needs no permission.
    static func hasWindowOnScreen(pid: pid_t) -> Bool {
        let windows = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] ?? []
        return windows.contains { info in
            info[kCGWindowOwnerPID as String] as? pid_t == pid
                && info[kCGWindowLayer as String] as? Int == 0
                && (info[kCGWindowAlpha as String] as? Double ?? 1) > 0
        }
    }

    private static func openApp(_ bundleID: String) {
        // The copy that's running, if there's more than one on disk
        let running = NSRunningApplication.runningApplications(withBundleIdentifier: bundleID).first
        guard let url = running?.bundleURL ?? NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID) else {
            HUDToast.show("The app for this shortcut isn't installed any more")
            return
        }
        let configuration = NSWorkspace.OpenConfiguration()
        configuration.addsToRecentItems = false
        NSWorkspace.shared.openApplication(at: url, configuration: configuration) { _, error in
            guard let error = error as NSError? else { return }
            Log.apps.error("Couldn't open an app: \(error.domain, privacy: .public) \(error.code)")
            HUDToast.show("Couldn't open \(url.deletingPathExtension().lastPathComponent)")
        }
    }
}
