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

/// Captures and restores multi-app window arrangements (Moom-style Workspace Snapshots).
final class WorkspaceManager {
    static let shared = WorkspaceManager()
    static let didChangeNotification = Notification.Name("MacQoL.WorkspacesDidChange")

    private(set) var snapshots: [WorkspaceSnapshot] = []
    private let workQueue = DispatchQueue(label: "com.local.MacQoL.workspaces", qos: .utility)

    private init() {
        load()
    }

    // MARK: - Capture Current Windows

    @discardableResult
    func captureCurrent(name: String, replacingID: UUID? = nil) -> WorkspaceSnapshot? {
        guard AccessibilityHelper.isTrusted else {
            HUDToast.show("Grant Accessibility permission to save layouts")
            return nil
        }

        let placements = collectCurrentPlacements()
        guard !placements.isEmpty else {
            HUDToast.show("No resizable windows on screen to save")
            return nil
        }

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
        HUDToast.show("✓ Saved layout “\(saved.name)” (\(placements.count) \(placements.count == 1 ? "window" : "windows"))")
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

    func apply(_ snapshot: WorkspaceSnapshot) {
        guard AccessibilityHelper.isTrusted else {
            HUDToast.show("Grant Accessibility permission to apply layouts")
            return
        }

        let orderedScreens = AccessibilityHelper.leftToRightOrder(of: NSScreen.screens.map(\.frame)).map { NSScreen.screens[$0] }
        guard !orderedScreens.isEmpty else { return }

        let byApp = Dictionary(grouping: snapshot.placements, by: \.bundleID)
        var appliedCount = 0

        for (bundleID, targets) in byApp {
            let running = NSWorkspace.shared.runningApplications.first { $0.bundleIdentifier == bundleID && !$0.isTerminated }
            if let app = running {
                appliedCount += applyPlacements(targets, toPID: app.processIdentifier, screens: orderedScreens)
            } else if let appURL = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID) {
                // Launch missing app in background/normal and apply its windows once ready
                let config = NSWorkspace.OpenConfiguration()
                config.activates = false
                NSWorkspace.shared.openApplication(at: appURL, configuration: config) { [weak self] launchedApp, _ in
                    guard let launchedApp else { return }
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.9) {
                        _ = self?.applyPlacements(targets, toPID: launchedApp.processIdentifier, screens: orderedScreens)
                    }
                }
            }
        }

        HUDToast.show("✓ Applied “\(snapshot.name)” (\(appliedCount) \(appliedCount == 1 ? "window" : "windows"))")
    }

    private func applyPlacements(_ targets: [SavedWindowPlacement], toPID pid: pid_t, screens: [NSScreen]) -> Int {
        let appElem = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(appElem, 1.0)
        var listRef: CFTypeRef?
        guard AXUIElementCopyAttributeValue(appElem, kAXWindowsAttribute as CFString, &listRef) == .success,
              let rawWindows = listRef as? [AXUIElement] else {
            return 0
        }

        var available = rawWindows.filter { win in
            guard AccessibilityHelper.isResizableStandardWindow(win) else { return false }
            var minRef: CFTypeRef?
            if AXUIElementCopyAttributeValue(win, kAXMinimizedAttribute as CFString, &minRef) == .success,
               (minRef as? Bool) == true {
                return false
            }
            return true
        }
        guard !available.isEmpty else { return 0 }

        var moved = 0
        for target in targets {
            guard !available.isEmpty else { break }

            // Match by title first if non-empty, otherwise take next window in order
            let matchIdx: Int
            if !target.windowTitle.isEmpty,
               let exact = available.firstIndex(where: { title(of: $0) == target.windowTitle }) {
                matchIdx = exact
            } else {
                matchIdx = 0
            }

            let win = available.remove(at: matchIdx)
            let screen = screens[min(max(0, target.displayIndex), screens.count - 1)]
            let vis = AccessibilityHelper.appKitToQuartz(screen.visibleFrame)

            let rect = CGRect(
                x: round(vis.minX + target.relX * vis.width),
                y: round(vis.minY + target.relY * vis.height),
                width: max(220, round(target.relW * vis.width)),
                height: max(140, round(target.relH * vis.height))
            )
            AccessibilityHelper.setFrame(rect, of: win)
            moved += 1
        }
        return moved
    }

    // MARK: - Window Collection

    private func collectCurrentPlacements() -> [SavedWindowPlacement] {
        let orderedScreens = AccessibilityHelper.leftToRightOrder(of: NSScreen.screens.map(\.frame)).map { NSScreen.screens[$0] }
        guard !orderedScreens.isEmpty else { return [] }

        // Check which window IDs are currently on screen in the active Space
        let serverList = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] ?? []
        let onScreenIDs = Set(serverList.compactMap { info -> CGWindowID? in
            guard (info[kCGWindowLayer as String] as? Int) == 0,
                  (info[kCGWindowAlpha as String] as? Double ?? 1) > 0,
                  let id = info[kCGWindowNumber as String] as? CGWindowID else {
                return nil
            }
            return id
        })

        let selfPID = ProcessInfo.processInfo.processIdentifier
        var results: [SavedWindowPlacement] = []

        for app in NSWorkspace.shared.runningApplications {
            guard app.activationPolicy == .regular,
                  app.processIdentifier != selfPID,
                  !app.isHidden,
                  let bundleID = app.bundleIdentifier else {
                continue
            }

            let appElem = AXUIElementCreateApplication(app.processIdentifier)
            // A hung app must not stall the save for the default 6 s per call
            AXUIElementSetMessagingTimeout(appElem, 0.5)
            var listRef: CFTypeRef?
            guard AXUIElementCopyAttributeValue(appElem, kAXWindowsAttribute as CFString, &listRef) == .success,
                  let windows = listRef as? [AXUIElement] else {
                continue
            }

            for win in windows {
                if let wid = AccessibilityHelper.windowID(of: win), !onScreenIDs.contains(wid) {
                    continue
                }
                guard AccessibilityHelper.isResizableStandardWindow(win),
                      let frame = AccessibilityHelper.frame(of: win),
                      frame.width >= 120, frame.height >= 100,
                      let screen = AccessibilityHelper.screen(containingQuartzRect: frame) else {
                    continue
                }

                let displayIdx = orderedScreens.firstIndex(of: screen) ?? 0
                let vis = AccessibilityHelper.appKitToQuartz(screen.visibleFrame)
                let relX = max(0, min(1, (frame.minX - vis.minX) / max(vis.width, 1)))
                let relY = max(0, min(1, (frame.minY - vis.minY) / max(vis.height, 1)))
                let relW = max(0.05, min(1, frame.width / max(vis.width, 1)))
                let relH = max(0.05, min(1, frame.height / max(vis.height, 1)))

                results.append(SavedWindowPlacement(
                    bundleID: bundleID,
                    appName: app.localizedName ?? bundleID,
                    windowTitle: title(of: win),
                    displayIndex: displayIdx,
                    relX: relX,
                    relY: relY,
                    relW: relW,
                    relH: relH
                ))
            }
        }
        return results
    }

    private func title(of window: AXUIElement) -> String {
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(window, kAXTitleAttribute as CFString, &value) == .success,
              let str = value as? String else {
            return ""
        }
        return str
    }

    // MARK: - Prompt Helper (Save Dialog)

    func promptToSaveCurrentLayout() {
        DispatchQueue.main.async {
            let previousApp = NSApp.isActive ? nil : NSWorkspace.shared.frontmostApplication
            NSApp.activate(ignoringOtherApps: true)

            let alert = NSAlert()
            alert.messageText = "Save Current Window Layout"
            alert.informativeText = "All visible standard windows on your current space will be saved proportionally so you can restore them anytime."
            alert.addButton(withTitle: "Save Layout")
            alert.addButton(withTitle: "Cancel")

            let input = NSTextField(frame: NSRect(x: 0, y: 0, width: 260, height: 24))
            input.placeholderString = "e.g. Paper Writing, Coding, Research…"
            input.stringValue = "Workspace \(self.snapshots.count + 1)"
            alert.accessoryView = input
            alert.window.initialFirstResponder = input

            let response = alert.runModal()
            if let previousApp, previousApp != NSRunningApplication.current {
                previousApp.activate()
            }
            if response == .alertFirstButtonReturn {
                self.captureCurrent(name: input.stringValue)
            }
        }
    }

    // MARK: - Persistence

    private func postChange() {
        NotificationCenter.default.post(name: Self.didChangeNotification, object: nil)
    }

    private lazy var storageURL: URL? = {
        guard let appSupport = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first else {
            return nil
        }
        let dir = appSupport.appendingPathComponent("MacQoL", isDirectory: true)
        let file = dir.appendingPathComponent("workspaces.json")
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        try? FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: dir.path)
        try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: file.path)
        return file
    }()

    private func persist() {
        guard let url = storageURL else { return }
        let copy = snapshots
        workQueue.async {
            if let data = try? JSONEncoder().encode(copy) {
                try? data.write(to: url, options: .atomic)
                try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
            }
        }
    }

    private func load() {
        guard let url = storageURL,
              let data = try? Data(contentsOf: url),
              let decoded = try? JSONDecoder().decode([WorkspaceSnapshot].self, from: data) else {
            return
        }
        snapshots = decoded
    }
}
