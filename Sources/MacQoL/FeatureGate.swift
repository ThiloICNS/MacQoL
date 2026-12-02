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
    /// When an excluded app last stopped being frontmost.
    private var excludedAppLeftFrontAt: CFAbsoluteTime?

    private init() {
        frontmostBundleID = NSWorkspace.shared.frontmostApplication?.bundleIdentifier
        isFrontmostAppExcluded = computeExcluded()

        NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didActivateApplicationNotification,
            object: nil,
            queue: .main
        ) { [weak self] note in
            guard let self else { return }
            if self.isFrontmostAppExcluded {
                self.excludedAppLeftFrontAt = CFAbsoluteTimeGetCurrent()
            }
            let app = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication
            self.frontmostBundleID = app?.bundleIdentifier
            self.update()
        }
        NotificationCenter.default.addObserver(
            forName: Settings.didChangeNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            self?.update()
        }
    }

    /// Whether a clipboard change noticed now may have been copied in an excluded app.
    func mayCopyComeFromExcludedApp(now: CFAbsoluteTime = CFAbsoluteTimeGetCurrent()) -> Bool {
        Self.copyCountsAsExcluded(
            frontmostExcluded: isFrontmostAppExcluded,
            excludedAppLeftFrontAt: excludedAppLeftFrontAt,
            now: now
        )
    }

    /// The clipboard history only polls every 0.45 s, so a copy made just before switching away from an
    /// excluded app is noticed while another app is in front. It still counts for `grace` seconds.
    static func copyCountsAsExcluded(
        frontmostExcluded: Bool,
        excludedAppLeftFrontAt: CFAbsoluteTime?,
        now: CFAbsoluteTime,
        grace: CFTimeInterval = 1.0
    ) -> Bool {
        if frontmostExcluded {
            return true
        }
        guard let leftAt = excludedAppLeftFrontAt else { return false }
        return now - leftAt < grace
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
