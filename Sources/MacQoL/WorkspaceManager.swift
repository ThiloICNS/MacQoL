import ApplicationServices
import Cocoa

struct SavedWindowPlacement: Codable {
    let bundleID: String
    let appName: String
    let windowTitle: String
    let displayIndex: Int
    // Normalized 0..1 within the display's Quartz visibleFrame
    let relX: CGFloat
    let relY: CGFloat
    let relW: CGFloat
    let relH: CGFloat
}

extension SavedWindowPlacement {
    /// The same placement without its window title.
    func withoutTitle() -> SavedWindowPlacement {
        SavedWindowPlacement(bundleID: bundleID, appName: appName, windowTitle: "", displayIndex: displayIndex,
                             relX: relX, relY: relY, relW: relW, relH: relH)
    }
}

struct WorkspaceSnapshot: Identifiable, Codable {
    let id: UUID
    var name: String
    var updatedAt: Date
    var placements: [SavedWindowPlacement]

    var summary: String {
        let apps = Array(Set(placements.map(\.appName))).sorted()
        let count = placements.count
        let winWord = count == 1 ? "1 window" : "\(count) windows"
        if apps.isEmpty { return winWord }
        let preview = apps.prefix(3).joined(separator: ", ")
        return apps.count > 3 ? "\(winWord) (\(preview) + \(apps.count - 3))" : "\(winWord) (\(preview))"
    }
}

extension WorkspaceSnapshot {
    /// Lenient, so a layout this version can't fully read still loads: a window entry it can't read is
    /// skipped, and a missing date doesn't fail the layout.
    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decode(UUID.self, forKey: .id)
        name = try container.decode(String.self, forKey: .name)
        updatedAt = (try? container.decode(Date.self, forKey: .updatedAt)) ?? .distantPast
        if let entries = try? container.decode([Lossy<SavedWindowPlacement>].self, forKey: .placements) {
            placements = entries.compactMap(\.value)
        } else {
            placements = []
            (decoder.userInfo[SkippedEntries.key] as? SkippedEntries)?.count += 1
        }
    }
}

/// Decodes to nil instead of throwing, so one unreadable entry doesn't fail the list it's in. Each skipped
/// entry is counted in the decoder's `SkippedEntries`, if it has one.
private struct Lossy<Value: Decodable>: Decodable {
    let value: Value?

    init(from decoder: Decoder) throws {
        value = try? Value(from: decoder)
        if value == nil {
            (decoder.userInfo[SkippedEntries.key] as? SkippedEntries)?.count += 1
        }
    }
}

/// How many layout or window entries a decode had to skip.
private final class SkippedEntries {
    static let key = CodingUserInfoKey(rawValue: "MacQoL.WorkspaceSkippedEntries")!
    var count = 0
}

/// Captures and restores multi-app window arrangements (Moom-style Workspace Snapshots).
///
/// The Accessibility reads run on a background queue, so a slow or hung app never holds up the main thread,
/// which also runs MacQoL's mouse event tap. Frames are still set on the main thread, one window per hop,
/// because `AccessibilityHelper.setFrame` keeps main-thread-only state. `snapshots` is main-thread only.
final class WorkspaceManager {
    static let shared = WorkspaceManager(storageDirectory: WorkspaceManager.defaultStorageDirectory)
    static let didChangeNotification = Notification.Name("MacQoL.WorkspacesDidChange")

    static let fileName = "workspaces.json"
    /// A layouts file this version can't fully read is kept as `workspaces.unreadable-<time>.json` (a name of
    /// its own each time), rather than overwritten by the next save.
    static let unreadableFilePrefix = "workspaces.unreadable-"

    private(set) var snapshots: [WorkspaceSnapshot] = []
    private let storageURL: URL?
    /// Set when an unreadable layouts file couldn't be moved aside: then it's never saved over.
    private var isSavingBlocked = false
    /// Writes the layouts file, in order.
    private let workQueue = DispatchQueue(label: "com.local.MacQoL.workspaces", qos: .utility)
    /// Reads windows through Accessibility.
    private let axQueue = DispatchQueue(label: "com.local.MacQoL.workspaces.ax", qos: .userInitiated)
    private var isCapturing = false
    private var isApplying = false
    private var applyToken = 0

    /// Timeouts for the background reads: an app that doesn't answer in time is skipped.
    private static let appTimeout: Float = 1.0
    private static let windowTimeout: Float = 0.5
    /// An app the layout opens is looked at this often, this many times, until its windows are there.
    private static let launchRetryInterval: TimeInterval = 0.5
    private static let launchAttempts = 10

    private static var defaultStorageDirectory: URL? {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first?
            .appendingPathComponent("MacQoL", isDirectory: true)
    }

    /// `storageDirectory` holds `workspaces.json` (only this user may read either); with nil, layouts are
    /// kept in memory only.
    init(storageDirectory: URL?) {
        if let dir = storageDirectory {
            let file = dir.appendingPathComponent(Self.fileName)
            try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            try? FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: dir.path)
            try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: file.path)
            storageURL = file
        } else {
            storageURL = nil
        }
        load()
    }

    // MARK: - Capture Current Windows

    /// Saves the visible standard windows as a layout, or as the new content of the layout `replacingID`.
    /// The windows are read in the background; `completion` runs on the main thread once the layout is
    /// stored, with nil if nothing was saved.
    func captureCurrent(name: String, replacingID: UUID? = nil, completion: ((WorkspaceSnapshot?) -> Void)? = nil) {
        guard AccessibilityHelper.isTrusted else {
            HUDToast.show("Grant “\(AccessibilityHelper.permissionName)” to save layouts", duration: 3)
            completion?(nil)
            return
        }
        guard !isCapturing else {
            completion?(nil)
            return
        }
        let screens = Self.screenGeometry()
        guard !screens.isEmpty else {
            completion?(nil)
            return
        }
        let selfPID = ProcessInfo.processInfo.processIdentifier
        let apps: [AppRef] = NSWorkspace.shared.runningApplications.compactMap { app in
            guard app.activationPolicy == .regular,
                  app.processIdentifier != selfPID,
                  !app.isHidden,
                  let bundleID = app.bundleIdentifier else {
                return nil
            }
            return AppRef(pid: app.processIdentifier, bundleID: bundleID, name: app.localizedName ?? bundleID)
        }

        let excluded = Set(Settings.shared.excludedBundleIDs)
        isCapturing = true
        axQueue.async { [weak self] in
            let placements = Self.placementsForSaving(Self.collectPlacements(of: apps, screens: screens), excludedBundleIDs: excluded)
            DispatchQueue.main.async {
                guard let self else { return }
                self.isCapturing = false
                guard !placements.isEmpty else {
                    HUDToast.show("No resizable windows on screen to save")
                    completion?(nil)
                    return
                }
                let saved = self.store(placements: placements, name: name, replacingID: replacingID)
                let windows = placements.count == 1 ? "1 window" : "\(placements.count) windows"
                HUDToast.show("✓ Saved layout “\(saved.name)” (\(windows))")
                completion?(saved)
            }
        }
    }

    /// Stores `placements` as a new layout, or as the new content of the layout `replacingID`. Main thread.
    @discardableResult
    func store(placements: [SavedWindowPlacement], name: String, replacingID: UUID? = nil) -> WorkspaceSnapshot {
        let trimmedName = name.trimmingCharacters(in: .whitespacesAndNewlines)
        let finalName = trimmedName.isEmpty ? "Workspace \(snapshots.count + 1)" : trimmedName

        let saved: WorkspaceSnapshot
        if let replacingID, let idx = snapshots.firstIndex(where: { $0.id == replacingID }) {
            snapshots[idx].name = finalName
            snapshots[idx].updatedAt = Date()
            snapshots[idx].placements = placements
            saved = snapshots[idx]
        } else {
            let fresh = WorkspaceSnapshot(id: UUID(), name: finalName, updatedAt: Date(), placements: placements)
            snapshots.append(fresh)
            saved = fresh
        }
        persist()
        postChange()
        return saved
    }

    func rename(id: UUID, to newName: String) {
        let trimmed = newName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, let idx = snapshots.firstIndex(where: { $0.id == id }) else { return }
        snapshots[idx].name = trimmed
        persist()
        postChange()
    }

    func remove(id: UUID) {
        snapshots.removeAll { $0.id == id }
        persist()
        postChange()
    }

    // MARK: - Apply Workspace Snapshot

    func apply(at index: Int) {
        guard snapshots.indices.contains(index) else {
            HUDToast.show("No layout saved in slot \(index + 1)")
            return
        }
        apply(snapshots[index])
    }

    /// `displays` were just connected: applies the layout picked for one of them in Settings, if there is one.
    /// That happens by itself, so it only moves windows that are open, and says nothing if it can't.
    func displaysConnected(_ displays: [ExternalDisplay]) {
        guard let snapshot = layout(for: displays) else {
            return
        }
        guard !FeatureGate.shared.isPaused, AccessibilityHelper.isTrusted else {
            Log.windows.notice("Display connected: its layout not applied, MacQoL is paused or may not control other apps")
            return
        }
        Log.windows.notice("Display connected: applying its layout")
        apply(snapshot, openWindowsOnly: true)
    }

    /// The layout of the first of `displays` that has one.
    func layout(for displays: [ExternalDisplay]) -> WorkspaceSnapshot? {
        displays.lazy.compactMap { display in
            Settings.shared.layout(for: display).flatMap { id in self.snapshots.first { $0.id == id } }
        }.first
    }

    /// What applying a layout does about one of its apps.
    enum AppStep {
        case placeWindows
        case show
        case open
        case leaveAlone
    }

    static func step(isRunning: Bool, isHidden: Bool, openWindowsOnly: Bool) -> AppStep {
        if isRunning && !isHidden {
            return .placeWindows
        }
        if openWindowsOnly {
            return .leaveAlone
        }
        return isRunning ? .show : .open
    }

    /// Puts the layout's windows back in place. Apps that aren't running are opened, and their windows placed
    /// once they appear; with `openWindowsOnly`, only windows that are open are moved. A second apply while one
    /// is still running is ignored.
    func apply(_ snapshot: WorkspaceSnapshot, openWindowsOnly: Bool = false) {
        guard AccessibilityHelper.isTrusted else {
            HUDToast.show("Grant “\(AccessibilityHelper.permissionName)” to apply layouts", duration: 3)
            return
        }
        guard !isApplying else { return }
        let screens = Self.screenGeometry()
        guard !screens.isEmpty else { return }

        let runningApps = NSWorkspace.shared.runningApplications
        var running: [(pid: pid_t, name: String, url: URL?, targets: [WindowTarget])] = []
        var unhidden: [(pid: pid_t, targets: [WindowTarget])] = []
        var toLaunch: [(url: URL, targets: [WindowTarget])] = []
        for (bundleID, placements) in Dictionary(grouping: snapshot.placements, by: \.bundleID) {
            let targets = placements.map {
                WindowTarget(title: $0.windowTitle, frame: Self.targetFrame(for: $0, screens: screens))
            }
            let app = runningApps.first { $0.bundleIdentifier == bundleID && !$0.isTerminated }
            switch Self.step(isRunning: app != nil, isHidden: app?.isHidden ?? false, openWindowsOnly: openWindowsOnly) {
            case .placeWindows:
                if let app {
                    running.append((app.processIdentifier, app.localizedName ?? bundleID, app.bundleURL, targets))
                }
            case .show:
                // Hidden with ⌘H: shown again, and its windows placed once they can be read
                if let app {
                    app.unhide()
                    unhidden.append((app.processIdentifier, targets))
                }
            case .open:
                if let appURL = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID) {
                    toLaunch.append((appURL, targets))
                }
            case .leaveAlone:
                break
            }
        }

        isApplying = true
        applyToken += 1
        let token = applyToken
        let group = DispatchGroup()

        for launch in toLaunch {
            group.enter()
            let config = NSWorkspace.OpenConfiguration()
            config.activates = false
            NSWorkspace.shared.openApplication(at: launch.url, configuration: config) { [weak self] launchedApp, _ in
                guard let self, let launchedApp else {
                    group.leave()
                    return
                }
                self.placeWhenWindowsAppear(
                    launch.targets,
                    pid: launchedApp.processIdentifier,
                    attemptsLeft: Self.launchAttempts
                ) {
                    group.leave()
                }
            }
        }

        for app in unhidden {
            group.enter()
            placeWhenWindowsAppear(app.targets, pid: app.pid, attemptsLeft: Self.launchAttempts) {
                group.leave()
            }
        }

        group.enter()
        let name = snapshot.name
        let opening = toLaunch.count
        let showing = unhidden.count
        axQueue.async { [weak self] in
            var moved = 0
            var windowless: [(pid: pid_t, name: String, url: URL?, targets: [WindowTarget])] = []
            for app in running {
                if let placed = Self.place(app.targets, inAppWithPID: app.pid) {
                    moved += placed
                } else if !openWindowsOnly {
                    windowless.append(app)
                }
            }
            DispatchQueue.main.async {
                // Running without any window (closed, not quit): asked for one, as a click on its Dock icon
                // does, without bringing it to the front; its windows are placed once they appear
                for app in windowless {
                    guard let self, let url = app.url else { continue }
                    group.enter()
                    let config = NSWorkspace.OpenConfiguration()
                    config.activates = false
                    NSWorkspace.shared.openApplication(at: url, configuration: config) { [weak self] _, _ in
                        guard let self else {
                            group.leave()
                            return
                        }
                        self.placeWhenWindowsAppear(app.targets, pid: app.pid, attemptsLeft: Self.launchAttempts) {
                            group.leave()
                        }
                    }
                }
                if moved > 0 || !openWindowsOnly {
                    HUDToast.show(Self.appliedMessage(name: name, moved: moved, opening: opening, showing: showing,
                                                      reopening: windowless.map(\.name)))
                }
                group.leave()
            }
        }

        group.notify(queue: .main) { [weak self] in
            self?.finishApply(token)
        }
        // Should something never report back, a later apply mustn't be refused for good
        DispatchQueue.main.asyncAfter(deadline: .now() + 30) { [weak self] in
            self?.finishApply(token)
        }
    }

    private func finishApply(_ token: Int) {
        guard token == applyToken else { return }
        isApplying = false
    }

    static func appliedMessage(name: String, moved: Int, opening: Int, showing: Int = 0, reopening: [String] = []) -> String {
        var detail = moved == 1 ? "1 window" : "\(moved) windows"
        if opening > 0 {
            detail += opening == 1 ? ", opening 1 app" : ", opening \(opening) apps"
        }
        if showing > 0 {
            detail += showing == 1 ? ", showing 1 hidden app" : ", showing \(showing) hidden apps"
        }
        if !reopening.isEmpty {
            detail += ", new window in \(reopening.joined(separator: ", "))"
        }
        return "✓ Applied “\(name)” (\(detail))"
    }

    /// For an app the layout opened: looks for its windows every `launchRetryInterval`, and places them once
    /// there are as many as the layout has, or at the last try whatever is there. `done` runs on main.
    private func placeWhenWindowsAppear(
        _ targets: [WindowTarget],
        pid: pid_t,
        attemptsLeft: Int,
        done: @escaping () -> Void
    ) {
        axQueue.asyncAfter(deadline: .now() + Self.launchRetryInterval) { [weak self] in
            // An app that is still starting may not answer yet: that counts as no windows yet
            let found = (try? Self.movableWindows(ofPID: pid)) ?? []
            let lastTry = attemptsLeft <= 1 || self == nil
            if found.count >= targets.count || (lastTry && !found.isEmpty) {
                _ = Self.place(targets, on: found)
            } else if !lastTry {
                self?.placeWhenWindowsAppear(targets, pid: pid, attemptsLeft: attemptsLeft - 1, done: done)
                return
            }
            DispatchQueue.main.async(execute: done)
        }
    }

    /// Background queue: places `targets` on the windows of the app `pid`. Returns how many were placed, or nil
    /// if the app has no window to place.
    private static func place(_ targets: [WindowTarget], inAppWithPID pid: pid_t) -> Int? {
        do {
            let windows = try movableWindows(ofPID: pid)
            return windows.isEmpty ? nil : place(targets, on: windows)
        } catch {
            Log.windows.notice("Applying a layout: skipped \(appName(pid), privacy: .public), it didn't answer in time")
            return 0
        }
    }

    /// Background queue: places `targets` on `windows` (exact title matches first, then the rest in order).
    /// Each frame is set on the main thread, one window per hop, so the event tap runs in between.
    private static func place(_ targets: [WindowTarget], on windows: [WindowInfo]) -> Int {
        dispatchPrecondition(condition: .notOnQueue(.main)) // It waits for the main thread
        var moved = 0
        for (target, index) in assignWindows(targetTitles: targets.map(\.title), windowTitles: windows.map(\.title)) {
            let window = windows[index].element
            // A last quick check here, so an app that stopped answering costs the main thread nothing
            do {
                guard try copyValue(window, kAXPositionAttribute) != nil else { continue }
            } catch {
                break
            }
            DispatchQueue.main.sync {
                AccessibilityHelper.setFrame(targets[target].frame, of: window)
            }
            moved += 1
        }
        return moved
    }

    /// Pairs saved windows (`targetTitles`) with an app's open windows (`windowTitles`) as (target, window)
    /// index pairs, in target order. All exact title matches are assigned first, so a saved window whose title
    /// has changed can't take the window another one names exactly; the remaining targets then take the
    /// remaining windows in order.
    /// Placements as they're saved: windows of apps the user excluded keep their place in the layout, but
    /// not their titles, which can name documents, mails or chats. Untitled windows are placed in order.
    static func placementsForSaving(_ placements: [SavedWindowPlacement], excludedBundleIDs: Set<String>) -> [SavedWindowPlacement] {
        placements.map { excludedBundleIDs.contains($0.bundleID) ? $0.withoutTitle() : $0 }
    }

    static func assignWindows(targetTitles: [String], windowTitles: [String]) -> [(target: Int, window: Int)] {
        var windowFor = [Int?](repeating: nil, count: targetTitles.count)
        var taken = Set<Int>()
        for (target, title) in targetTitles.enumerated() where !title.isEmpty {
            if let window = windowTitles.indices.first(where: { !taken.contains($0) && windowTitles[$0] == title }) {
                windowFor[target] = window
                taken.insert(window)
            }
        }
        var free = windowTitles.indices.filter { !taken.contains($0) }.makeIterator()
        for target in targetTitles.indices where windowFor[target] == nil {
            guard let window = free.next() else { break }
            windowFor[target] = window
        }
        return targetTitles.indices.compactMap { target in windowFor[target].map { (target, $0) } }
    }

    // MARK: - Window Collection (background queue)

    private struct AppRef {
        let pid: pid_t
        let bundleID: String
        let name: String
    }

    /// A display, in Quartz coordinates.
    private struct ScreenGeometry {
        let frame: CGRect
        let visible: CGRect
    }

    private struct WindowTarget {
        let title: String
        let frame: CGRect
    }

    private struct WindowInfo {
        let element: AXUIElement
        let title: String
    }

    /// The app didn't answer within its timeout.
    private struct AppTimedOut: Error {}

    /// The displays from left to right. Main thread (NSScreen).
    private static func screenGeometry() -> [ScreenGeometry] {
        let screens = NSScreen.screens
        return AccessibilityHelper.leftToRightOrder(of: screens.map(\.frame)).map { index in
            ScreenGeometry(
                frame: AccessibilityHelper.appKitToQuartz(screens[index].frame),
                visible: AccessibilityHelper.appKitToQuartz(screens[index].visibleFrame)
            )
        }
    }

    /// Where a saved window goes now: its proportional place on the display at its saved position from the
    /// left (the last display, if fewer are connected), in Quartz coordinates.
    private static func targetFrame(for placement: SavedWindowPlacement, screens: [ScreenGeometry]) -> CGRect {
        let vis = screens[min(max(0, placement.displayIndex), screens.count - 1)].visible
        return frame(relX: placement.relX, relY: placement.relY, relW: placement.relW, relH: placement.relH, in: vis)
    }

    /// A saved placement's frame on a display's visible frame (Quartz coordinates). Windows get at least
    /// 220×140 pt, and are then kept inside the display: a narrow window saved at the right or bottom edge
    /// of a large monitor, grown to that minimum on a laptop, would otherwise stick out past the edge.
    static func frame(relX: CGFloat, relY: CGFloat, relW: CGFloat, relH: CGFloat, in vis: CGRect) -> CGRect {
        let width = min(vis.width, max(220, round(relW * vis.width)))
        let height = min(vis.height, max(140, round(relH * vis.height)))
        let x = min(max(vis.minX, round(vis.minX + relX * vis.width)), vis.maxX - width)
        let y = min(max(vis.minY, round(vis.minY + relY * vis.height)), vis.maxY - height)
        return CGRect(x: x, y: y, width: width, height: height)
    }

    /// The display holding the rect's center, or else the nearest one.
    private static func displayIndex(containing rect: CGRect, screenFrames: [CGRect]) -> Int? {
        let center = CGPoint(x: rect.midX, y: rect.midY)
        if let exact = screenFrames.firstIndex(where: { $0.contains(center) }) {
            return exact
        }
        func distanceSquared(_ frame: CGRect) -> CGFloat {
            let dx = max(frame.minX - center.x, 0, center.x - frame.maxX)
            let dy = max(frame.minY - center.y, 0, center.y - frame.maxY)
            return dx * dx + dy * dy
        }
        return screenFrames.indices.min { distanceSquared(screenFrames[$0]) < distanceSquared(screenFrames[$1]) }
    }

    /// Reads every app's visible windows as proportional placements. An app that doesn't answer in time is
    /// skipped (with what was read of it so far).
    private static func collectPlacements(of apps: [AppRef], screens: [ScreenGeometry]) -> [SavedWindowPlacement] {
        let onScreenIDs = onScreenWindowIDs()
        let screenFrames = screens.map(\.frame)
        var results: [SavedWindowPlacement] = []

        for app in apps {
            do {
                for window in try windowElements(ofPID: app.pid) {
                    // Only windows on the current Space, where the window server can tell
                    if let id = AccessibilityHelper.windowID(of: window), !onScreenIDs.contains(id) {
                        continue
                    }
                    guard try isMovable(window),
                          let windowFrame = try readFrame(of: window),
                          windowFrame.width >= 120, windowFrame.height >= 100,
                          let display = displayIndex(containing: windowFrame, screenFrames: screenFrames) else {
                        continue
                    }
                    let vis = screens[display].visible
                    results.append(SavedWindowPlacement(
                        bundleID: app.bundleID,
                        appName: app.name,
                        windowTitle: try readTitle(of: window),
                        displayIndex: display,
                        relX: max(0, min(1, (windowFrame.minX - vis.minX) / max(vis.width, 1))),
                        relY: max(0, min(1, (windowFrame.minY - vis.minY) / max(vis.height, 1))),
                        relW: max(0.05, min(1, windowFrame.width / max(vis.width, 1))),
                        relH: max(0.05, min(1, windowFrame.height / max(vis.height, 1)))
                    ))
                }
            } catch {
                Log.windows.notice("Saving a layout: skipped \(app.bundleID, privacy: .public), it didn't answer in time")
            }
        }
        return results
    }

    /// Window server IDs of the normal windows on screen in the current Space.
    private static func onScreenWindowIDs() -> Set<CGWindowID> {
        let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] ?? []
        return Set(list.compactMap { info -> CGWindowID? in
            guard (info[kCGWindowLayer as String] as? Int) == 0,
                  (info[kCGWindowAlpha as String] as? Double ?? 1) > 0 else {
                return nil
            }
            return info[kCGWindowNumber as String] as? CGWindowID
        })
    }

    /// The app's windows that a layout can place: standard, resizable and not minimized, with their titles
    /// (each read once). Throws if the app didn't answer in time.
    private static func movableWindows(ofPID pid: pid_t) throws -> [WindowInfo] {
        try windowElements(ofPID: pid).compactMap { window in
            guard try isMovable(window) else { return nil }
            return WindowInfo(element: window, title: try readTitle(of: window))
        }
    }

    private static func windowElements(ofPID pid: pid_t) throws -> [AXUIElement] {
        let app = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(app, appTimeout)
        return (try copyValue(app, kAXWindowsAttribute) as? [AXUIElement]) ?? []
    }

    /// A standard window whose size can be set, not minimized (as `AccessibilityHelper.ineligibility`).
    private static func isMovable(_ window: AXUIElement) throws -> Bool {
        AXUIElementSetMessagingTimeout(window, windowTimeout)
        if let subrole = try copyValue(window, kAXSubroleAttribute) as? String,
           subrole != (kAXStandardWindowSubrole as String) {
            return false
        }
        var settable: DarwinBoolean = false
        let result = AXUIElementIsAttributeSettable(window, kAXSizeAttribute as CFString, &settable)
        if result == .cannotComplete {
            throw AppTimedOut()
        }
        guard result == .success, settable.boolValue else { return false }
        return (try copyValue(window, kAXMinimizedAttribute) as? Bool) != true
    }

    private static func readTitle(of window: AXUIElement) throws -> String {
        (try copyValue(window, kAXTitleAttribute) as? String) ?? ""
    }

    private static func readFrame(of window: AXUIElement) throws -> CGRect? {
        guard let positionValue = try copyValue(window, kAXPositionAttribute),
              let sizeValue = try copyValue(window, kAXSizeAttribute),
              CFGetTypeID(positionValue) == AXValueGetTypeID(),
              CFGetTypeID(sizeValue) == AXValueGetTypeID() else {
            return nil
        }
        var origin = CGPoint.zero
        var size = CGSize.zero
        guard AXValueGetValue(positionValue as! AXValue, .cgPoint, &origin),
              AXValueGetValue(sizeValue as! AXValue, .cgSize, &size) else {
            return nil
        }
        return CGRect(origin: origin, size: size)
    }

    /// One attribute, or nil if the element doesn't have it. Throws if the app didn't answer in time.
    private static func copyValue(_ element: AXUIElement, _ attribute: String) throws -> CFTypeRef? {
        var value: CFTypeRef?
        let result = AXUIElementCopyAttributeValue(element, attribute as CFString, &value)
        if result == .cannotComplete {
            throw AppTimedOut()
        }
        return result == .success ? value : nil
    }

    /// For log messages: the bundle ID of the app `pid`.
    private static func appName(_ pid: pid_t) -> String {
        NSRunningApplication(processIdentifier: pid)?.bundleIdentifier ?? "pid \(pid)"
    }

    // MARK: - Prompt Helper (Save Dialog)

    /// Asks for a name, then saves the current windows. The alert runs from the run loop, not from a
    /// main-queue block: a modal loop inside one would hold up all other main-queue work until it closes
    /// (including what the event tap hands to the main queue, such as side-button keystrokes).
    func promptToSaveCurrentLayout() {
        RunLoop.main.perform(inModes: [.default]) { [weak self] in
            self?.runSavePrompt()
        }
    }

    private func runSavePrompt() {
        let previousApp = NSApp.isActive ? nil : NSWorkspace.shared.frontmostApplication
        NSApp.activate(ignoringOtherApps: true)

        let alert = NSAlert()
        alert.messageText = "Save Current Window Layout"
        alert.informativeText = "All visible standard windows on your current space will be saved proportionally so you can restore them anytime."
        alert.addButton(withTitle: "Save Layout")
        alert.addButton(withTitle: "Cancel")

        let input = NSTextField(frame: NSRect(x: 0, y: 0, width: 260, height: 24))
        input.placeholderString = "e.g. Paper Writing, Coding, Research…"
        input.stringValue = "Workspace \(snapshots.count + 1)"
        alert.accessoryView = input
        alert.window.initialFirstResponder = input

        let response = alert.runModal()
        if let previousApp, previousApp != NSRunningApplication.current {
            previousApp.activate()
        }
        if response == .alertFirstButtonReturn {
            captureCurrent(name: input.stringValue)
        }
    }

    // MARK: - Persistence

    private func postChange() {
        NotificationCenter.default.post(name: Self.didChangeNotification, object: nil)
    }

    private func persist() {
        guard let url = storageURL, !isSavingBlocked else { return }
        let copy = snapshots
        workQueue.async {
            guard let data = try? JSONEncoder().encode(copy) else { return }
            try? data.write(to: url, options: .atomic)
            // An atomic write replaces the file, so restrict it again after every write
            try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
        }
    }

    /// Blocks until every queued write of the layouts file has reached the disk (call before quitting).
    func flushPendingWrites() {
        workQueue.sync {}
    }

    private func load() {
        guard let url = storageURL, FileManager.default.fileExists(atPath: url.path) else {
            return // First run
        }
        guard let data = try? Data(contentsOf: url), let decoded = Self.decodeSnapshots(data) else {
            // Moved out of the way rather than overwritten by the next save
            setAside(url, keepingOriginal: false)
            return
        }
        if decoded.skippedEntries > 0 {
            // The layouts that could be read load, but the next save would drop the rest: keep a copy
            setAside(url, keepingOriginal: true)
        }
        snapshots = decoded.snapshots
    }

    /// Keeps a layouts file this version can't fully read under a name of its own, so an earlier one is never
    /// replaced: moved, or copied if `keepingOriginal`. If that fails, saving stays off.
    private func setAside(_ url: URL, keepingOriginal: Bool) {
        let fm = FileManager.default
        let dir = url.deletingLastPathComponent()
        let stamp = Int(Date().timeIntervalSince1970)
        var target = dir.appendingPathComponent("\(Self.unreadableFilePrefix)\(stamp).json")
        var suffix = 2
        while fm.fileExists(atPath: target.path) {
            target = dir.appendingPathComponent("\(Self.unreadableFilePrefix)\(stamp)-\(suffix).json")
            suffix += 1
        }
        do {
            if keepingOriginal {
                try fm.copyItem(at: url, to: target)
            } else {
                try fm.moveItem(at: url, to: target)
            }
            try? fm.setAttributes([.posixPermissions: 0o600], ofItemAtPath: target.path)
            Log.windows.notice("Window layouts file not fully readable; kept a copy as \(target.lastPathComponent, privacy: .public)")
            HUDToast.show("Some saved window layouts couldn't be read; the file was kept aside")
        } catch {
            isSavingBlocked = true
            Log.windows.error("Window layouts file not readable and couldn't be kept aside; not saving layouts")
            HUDToast.show("Can't read the saved window layouts, so layouts won't be saved")
        }
    }

    /// Decodes a layouts file, skipping layouts and windows this version can't read rather than losing all
    /// of them, and counting what it skipped. Nil if it isn't a layouts file, or none of its layouts can be read.
    static func decodeSnapshots(_ data: Data) -> (snapshots: [WorkspaceSnapshot], skippedEntries: Int)? {
        let skipped = SkippedEntries()
        let decoder = JSONDecoder()
        decoder.userInfo[SkippedEntries.key] = skipped
        guard let entries = try? decoder.decode([Lossy<WorkspaceSnapshot>].self, from: data) else {
            return nil
        }
        let decoded = entries.compactMap(\.value)
        if !entries.isEmpty && decoded.isEmpty {
            return nil
        }
        return (decoded, skipped.count)
    }
}
