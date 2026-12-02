import Cocoa

/// Runtime switches that make MacQoL leave input alone: the global pause and per-app exclusions.
/// Main thread only.
final class FeatureGate {
    static let shared = FeatureGate()
    static let didChangeNotification = Notification.Name("MacQoL.FeatureGateDidChange")

    /// Not persisted: MacQoL always starts active.
    var isPaused = false {
        didSet {
            if isPaused != oldValue {
                postChange()
            }
        }
    }

    /// True while an app from `Settings.excludedBundleIDs` is frontmost.
    private(set) var isFrontmostAppExcluded = false

    /// While true, shortcuts and mouse/window features stand down.
    var isSuspended: Bool {
        isPaused || isFrontmostAppExcluded
    }

    private var frontmostBundleID: String?

    private init() {
        frontmostBundleID = NSWorkspace.shared.frontmostApplication?.bundleIdentifier
        isFrontmostAppExcluded = computeExcluded()

        NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didActivateApplicationNotification,
            object: nil,
            queue: .main
        ) { [weak self] note in
            let app = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication
            self?.frontmostBundleID = app?.bundleIdentifier
            self?.update()
        }
        NotificationCenter.default.addObserver(
            forName: Settings.didChangeNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            self?.update()
        }
    }

    private func computeExcluded() -> Bool {
        guard let id = frontmostBundleID else { return false }
        return Settings.shared.excludedBundleIDs.contains(id)
    }

    private func update() {
        let excluded = computeExcluded()
        guard excluded != isFrontmostAppExcluded else { return }
        isFrontmostAppExcluded = excluded
        postChange()
    }

    private func postChange() {
        NotificationCenter.default.post(name: Self.didChangeNotification, object: nil)
    }
}
