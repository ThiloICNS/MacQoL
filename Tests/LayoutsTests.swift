import Cocoa
import SwiftUI

/// Saved window layouts: their file, matching windows, and applying one when a display is connected. Moves no window.
func testLayouts() {
    let fm = FileManager.default
    func layoutsFile(in folder: URL) -> URL { folder.appendingPathComponent(WorkspaceManager.fileName) }
    /// The copies set aside in `folder`, oldest name first.
    func setAsideFiles(in folder: URL) -> [URL] {
        ((try? fm.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? [])
            .filter { $0.lastPathComponent.hasPrefix(WorkspaceManager.unreadableFilePrefix) }
            .sorted { $0.lastPathComponent < $1.lastPathComponent }
    }
    func contents(_ url: URL?) -> Data? { url.flatMap { try? Data(contentsOf: $0) } }
    func canonicalJSON<T: Encodable>(_ value: T) -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        return try! encoder.encode(value)
    }

    let sample = SavedWindowPlacement(bundleID: "com.example.editor", appName: "Editor", windowTitle: "main.swift",
                                      displayIndex: 1, relX: 0.125, relY: 0.25, relW: 0.5, relH: 0.75)
    let other = SavedWindowPlacement(bundleID: "com.example.term", appName: "Term", windowTitle: "",
                                     displayIndex: 0, relX: 0.5, relY: 0, relW: 0.5, relH: 1)

    // MARK: Files from earlier versions still load
    // Hand-written, as an early version saved them
    do {
        let dir = newFolder("legacy-handwritten")
        let json = """
        [{"id":"3F2504E0-4F89-11D3-9A0C-0305E82C3301","name":"Coding","updatedAt":786451200.5,
          "placements":[
            {"bundleID":"com.apple.Safari","appName":"Safari","windowTitle":"Docs","displayIndex":1,
             "relX":0,"relY":0.05,"relW":0.5,"relH":0.95},
            {"bundleID":"com.apple.Terminal","appName":"Terminal","windowTitle":"","displayIndex":0,
             "relX":0.5,"relY":0,"relW":0.5,"relH":1}]}]
        """
        try! Data(json.utf8).write(to: layoutsFile(in: dir))
        let s = WorkspaceManager(storageDirectory: dir).snapshots
        check("hand-written old-format file: layout id, name and date load", s.count == 1 && s[0].id == UUID(uuidString: "3F2504E0-4F89-11D3-9A0C-0305E82C3301")
              && s[0].name == "Coding" && s[0].updatedAt == Date(timeIntervalSinceReferenceDate: 786451200.5))
        check("hand-written old-format file: both window placements load with their values", s.first?.placements.count == 2
              && s[0].placements[0].bundleID == "com.apple.Safari" && s[0].placements[0].windowTitle == "Docs"
              && s[0].placements[0].displayIndex == 1 && s[0].placements[0].relY == 0.05 && s[0].placements[0].relH == 0.95
              && s[0].placements[1].windowTitle == "" && s[0].placements[1].relX == 0.5)
        check("hand-written old-format file is left as is (nothing set aside)", fm.fileExists(atPath: layoutsFile(in: dir).path) && setAsideFiles(in: dir).isEmpty)
    }

    // Written by copies of that version's types
    struct OldPlacement: Codable {
        let bundleID: String; let appName: String; let windowTitle: String; let displayIndex: Int
        let relX: CGFloat; let relY: CGFloat; let relW: CGFloat; let relH: CGFloat
    }
    struct OldSnapshot: Codable {
        let id: UUID; var name: String; var updatedAt: Date; var placements: [OldPlacement]
    }
    do {
        let dir = newFolder("legacy-encoded")
        let old = [
            OldSnapshot(id: UUID(), name: "Research", updatedAt: Date(), placements: [
                OldPlacement(bundleID: "org.mozilla.firefox", appName: "Firefox", windowTitle: "Paper – Overleaf",
                             displayIndex: 0, relX: 0, relY: 0, relW: 0.6667, relH: 1),
                OldPlacement(bundleID: "com.apple.Preview", appName: "Preview", windowTitle: "draft.pdf",
                             displayIndex: 2, relX: 0.6667, relY: 0, relW: 0.3333, relH: 1)
            ]),
            OldSnapshot(id: UUID(), name: "Empty", updatedAt: Date(), placements: [])
        ]
        try! JSONEncoder().encode(old).write(to: layoutsFile(in: dir))
        let loaded = WorkspaceManager(storageDirectory: dir).snapshots
        let oldAsNew = old.map { o in
            WorkspaceSnapshot(id: o.id, name: o.name, updatedAt: o.updatedAt, placements: o.placements.map {
                SavedWindowPlacement(bundleID: $0.bundleID, appName: $0.appName, windowTitle: $0.windowTitle,
                                     displayIndex: $0.displayIndex, relX: $0.relX, relY: $0.relY, relW: $0.relW, relH: $0.relH)
            })
        }
        check("file written by the previous structs loads unchanged (2 layouts, 2+0 windows), nothing set aside", canonicalJSON(loaded) == canonicalJSON(oldAsNew) && setAsideFiles(in: dir).isEmpty)
    }

    // MARK: Save, then reload, round-trips

    do {
        let dir = newFolder("roundtrip")
        let manager = WorkspaceManager(storageDirectory: dir)
        check("a fresh storage directory starts with no layouts", manager.snapshots.isEmpty)
        let first = manager.store(placements: [sample], name: "  First  ")
        let second = manager.store(placements: [sample, other], name: "   ")
        manager.store(placements: [other], name: "First, updated", replacingID: first.id)
        let third = manager.store(placements: [other], name: "Third")
        manager.rename(id: third.id, to: "Third renamed")
        let doomed = manager.store(placements: [sample], name: "Doomed")
        manager.remove(id: doomed.id)
        manager.flushPendingWrites()

        let reloaded = WorkspaceManager(storageDirectory: dir).snapshots
        check("names round-trip: trimmed, default name, replace, rename, remove", reloaded.map(\.name) == ["First, updated", "Workspace 2", "Third renamed"])
        check("ids and order round-trip", reloaded.map(\.id) == [first.id, second.id, third.id])
        check("reloaded layouts equal the saved ones exactly", canonicalJSON(reloaded) == canonicalJSON(manager.snapshots))
        check(String(format: "file is 0600 (%o) inside a 0700 folder (%o)", permissions(of: layoutsFile(in: dir)), permissions(of: dir)), permissions(of: layoutsFile(in: dir)) == 0o600 && permissions(of: dir) == 0o700)
    }

    // MARK: Unreadable files are set aside and never overwritten

    do {
        let dir = newFolder("unreadable")
        let garbage = Data("{ \"version\": 99, \"layouts\": \"from a future MacQoL\" }".utf8)
        try! garbage.write(to: layoutsFile(in: dir))
        let manager = WorkspaceManager(storageDirectory: dir)
        check("unreadable file: loads no layouts", manager.snapshots.isEmpty)
        let aside = setAsideFiles(in: dir)
        check("unreadable file is moved to \(aside.first?.lastPathComponent ?? "?") unchanged", !fm.fileExists(atPath: layoutsFile(in: dir).path) && aside.count == 1 && contents(aside.first) == garbage)
        manager.store(placements: [sample], name: "After")
        manager.flushPendingWrites()
        check("the set-aside file is not overwritten by the next save", contents(aside.first) == garbage && setAsideFiles(in: dir).count == 1)
        check("the next save writes a fresh, readable file", WorkspaceManager(storageDirectory: dir).snapshots.map(\.name) == ["After"])

        // A second unreadable file in the same second gets a name of its own
        let garbage2 = Data("not json at all".utf8)
        try! garbage2.write(to: layoutsFile(in: dir))
        _ = WorkspaceManager(storageDirectory: dir)
        let both = setAsideFiles(in: dir).compactMap(contents)
        check("two unreadable files: both kept, neither replaced", both.count == 2 && both.contains(garbage) && both.contains(garbage2))
    }
    do {
        let dir = newFolder("all-entries-unreadable")
        let json = Data(#"[{"name":"no id"},{"id":"not-a-uuid","name":"x"}]"#.utf8)
        try! json.write(to: layoutsFile(in: dir))
        let manager = WorkspaceManager(storageDirectory: dir)
        check("a list none of whose layouts can be read is also set aside", manager.snapshots.isEmpty && contents(setAsideFiles(in: dir).first) == json)
    }
    do {
        // Partly readable: what can be read loads; a copy of the original is kept, because the next save drops the rest
        let dir = newFolder("lenient")
        let json = Data("""
        [{"id":"11111111-1111-1111-1111-111111111111","name":"Good","updatedAt":700000000,
          "placements":[{"bundleID":"a","appName":"A","windowTitle":"t","displayIndex":0,"relX":0,"relY":0,"relW":1,"relH":1},
                        {"bundleID":"b","appName":"B","windowTitle":"t","displayIndex":"zero"}]},
         {"name":"missing id"},
         {"id":"22222222-2222-2222-2222-222222222222","name":"No date","placements":[]}]
        """.utf8)
        try! json.write(to: layoutsFile(in: dir))
        let manager = WorkspaceManager(storageDirectory: dir)
        let s = manager.snapshots
        check("lenient decoding: unreadable layout and window entries are skipped, a missing date is tolerated", s.map(\.name) == ["Good", "No date"] && s[0].placements.map(\.bundleID) == ["a"] && s[1].updatedAt == .distantPast)
        check("partly readable file: original left in place and a copy kept aside", contents(layoutsFile(in: dir)) == json && contents(setAsideFiles(in: dir).first) == json)
        manager.store(placements: [sample], name: "New")
        manager.flushPendingWrites()
        check("partly readable file: the copy survives the next save", contents(setAsideFiles(in: dir).first) == json)
    }
    do {
        // Every window of a layout unreadable (e.g. a field changed type in another version)
        let dir = newFolder("all-windows-unreadable")
        let json = Data("""
        [{"id":"33333333-3333-3333-3333-333333333333","name":"Changed","updatedAt":700000000,
          "placements":[{"bundleID":"a","appName":"A","windowTitle":"t","displayIndex":{"display":"uuid"},"relX":0,"relY":0,"relW":1,"relH":1},
                        {"bundleID":"b","appName":"B","windowTitle":"u","displayIndex":{"display":"uuid"},"relX":0,"relY":0,"relW":1,"relH":1}]}]
        """.utf8)
        try! json.write(to: layoutsFile(in: dir))
        let manager = WorkspaceManager(storageDirectory: dir)
        check("all windows unreadable: the layout loads with no windows", manager.snapshots.map(\.name) == ["Changed"] && manager.snapshots[0].placements.isEmpty)
        manager.store(placements: [sample], name: "Next")
        manager.flushPendingWrites()
        check("all windows unreadable: the original bytes are still on disk after a save", contents(setAsideFiles(in: dir).first) == json)
    }
    do {
        let dir = newFolder("placements-malformed")
        let json = Data(#"[{"id":"44444444-4444-4444-4444-444444444444","name":"Odd","updatedAt":1,"placements":{"not":"a list"}}]"#.utf8)
        try! json.write(to: layoutsFile(in: dir))
        let manager = WorkspaceManager(storageDirectory: dir)
        check("a placements value that isn't a list counts as skipped: copy kept", manager.snapshots.map(\.name) == ["Odd"] && contents(setAsideFiles(in: dir).first) == json)
    }
    do {
        // If the file can't be moved aside, nothing may save over it
        let dir = newFolder("cannot-set-aside")
        let garbage = Data("garbage".utf8)
        let file = layoutsFile(in: dir)
        try! garbage.write(to: file)
        try! fm.setAttributes([.immutable: true], ofItemAtPath: file.path)
        let manager = WorkspaceManager(storageDirectory: dir)
        manager.store(placements: [sample], name: "Would overwrite")
        manager.flushPendingWrites()
        try? fm.setAttributes([.immutable: false], ofItemAtPath: file.path)
        check("file that can't be moved aside: saving stays off, file untouched", contents(file) == garbage && setAsideFiles(in: dir).isEmpty)
    }
    check("an empty list decodes as no layouts, nothing skipped (not unreadable)", WorkspaceManager.decodeSnapshots(Data("[]".utf8)).map { $0.snapshots.isEmpty && $0.skippedEntries == 0 } == true)

    // MARK: Window matching: exact titles first, then the rest in order

    func pairs(_ targets: [String], _ windows: [String]) -> [String] {
        WorkspaceManager.assignWindows(targetTitles: targets, windowTitles: windows).map { "\($0.target)->\($0.window)" }
    }
    check("exact title match wins: 'Mail' keeps its window although 'Docs' (title changed) comes first", pairs(["Docs", "Mail"], ["Mail", "Docs — edited"]) == ["0->1", "1->0"])
    check("untitled targets take the remaining windows in order", pairs(["", "", "X"], ["a", "X", "b"]) == ["0->0", "1->2", "2->1"])
    check("more saved windows than open ones: the exact match still wins", pairs(["A", "B", "C"], ["C"]) == ["2->0"])
    check("duplicate titles are matched one to one, in order", pairs(["T", "T"], ["T", "T", "T"]) == ["0->0", "1->1"])
    check("no exact matches: windows are taken in order (as before)", pairs(["A", "B"], ["B2", "A2"]) == ["0->0", "1->1"])
    check("empty inputs give no pairs", pairs([], ["A"]).isEmpty && pairs(["A"], []).isEmpty)

    // MARK: No window titles from excluded apps
    func placement(_ bundle: String, _ title: String) -> SavedWindowPlacement {
        SavedWindowPlacement(bundleID: bundle, appName: bundle, windowTitle: title, displayIndex: 0, relX: 0.1, relY: 0.2, relW: 0.3, relH: 0.4)
    }
    let raw = [placement("com.apple.mail", "Inbox – private mail"), placement("org.mozilla.firefox", "MacQoL – GitHub"), placement("com.apple.mail", "Draft")]
    let saved = WorkspaceManager.placementsForSaving(raw, excludedBundleIDs: ["com.apple.mail"])
    check("excluded app's windows saved without titles, others keep theirs", saved.map(\.windowTitle) == ["", "MacQoL – GitHub", ""])
    check("excluded app's windows stay in the layout, same place and size", saved.map(\.bundleID) == raw.map(\.bundleID) && saved.map(\.relW) == raw.map(\.relW))
    check("nothing excluded: titles unchanged", WorkspaceManager.placementsForSaving(raw, excludedBundleIDs: []).map(\.windowTitle) == raw.map(\.windowTitle))
    check("untitled saved windows are placed in order", WorkspaceManager.assignWindows(targetTitles: ["", ""], windowTitles: ["B", "A"]).map(\.window) == [0, 1])

    // MARK: Small windows near the edge of the screen, and the message afterwards
    let laptop = CGRect(x: 0, y: 38, width: 1440, height: 837)
    let atRight = WorkspaceManager.frame(relX: 0.95, relY: 0.1, relW: 0.04, relH: 0.5, in: laptop)
    check("narrow window saved at the right edge: grown to 220 pt and kept on screen \(atRight)", laptop.contains(atRight) && atRight.width == 220)
    let atBottom = WorkspaceManager.frame(relX: 0.1, relY: 0.97, relW: 0.5, relH: 0.05, in: laptop)
    check("short window saved at the bottom edge: kept on screen \(atBottom)", laptop.contains(atBottom) && atBottom.height == 140)
    check("ordinary placement unchanged", WorkspaceManager.frame(relX: 0.1, relY: 0.2, relW: 0.5, relH: 0.6, in: laptop) == CGRect(x: 144, y: 205, width: 720, height: 502))
    let tiny = CGRect(x: 0, y: 0, width: 200, height: 100)
    check("display smaller than the minimum: window fits it", tiny.contains(WorkspaceManager.frame(relX: 0.5, relY: 0.5, relW: 0.1, relH: 0.1, in: tiny)))
    let message = WorkspaceManager.appliedMessage(name: "Work", moved: 3, opening: 1, showing: 1, reopening: ["Preview", "Mail"])
    check("says what it did", message == "✓ Applied “Work” (3 windows, opening 1 app, showing 1 hidden app, new window in Preview, Mail)", message)
    check("nothing else done: a short message", WorkspaceManager.appliedMessage(name: "Work", moved: 1, opening: 0) == "✓ Applied “Work” (1 window)")

    // MARK: Noticing a display
    let A = ExternalDisplay(id: "1-2-3", name: "Office"), B = ExternalDisplay(id: "4-5-6", name: "Home")
    func watcherTest(_ name: String, start: [ExternalDisplay], expect: [[String]], _ steps: (_ set: @escaping ([ExternalDisplay]) -> Void, _ lock: @escaping (Bool) -> Void) -> Void) {
        var displays = start, locked = false, seen: [[String]] = []
        let w = DisplayWatcher(connectedDisplays: { displays }, isScreenLocked: { locked },
                               delays: .init(afterChange: 0.15, afterDisplayGone: 0.6, whileLocked: 0.15))
        w.onConnected = { seen.append($0.map(\.name)) }
        w.start()
        steps({ displays = $0; w.displaysChanged() }, { locked = $0 })
        spin(1.0)
        check("display: " + name, seen == expect, "\(seen)")
    }
    watcherTest("plugged in", start: [], expect: [["Office"]]) { set, _ in set([A]) }
    watcherTest("already there when MacQoL starts", start: [A], expect: []) { set, _ in set([A]) }
    watcherTest("a burst of changes counts once", start: [], expect: [["Office"]]) { set, _ in set([]); set([A]); spin(0.05); set([A]); spin(0.05); set([A]) }
    watcherTest("gone for a moment on waking", start: [A], expect: []) { set, _ in set([]); spin(0.3); set([A]) }
    watcherTest("unplugged, plugged in again later", start: [A], expect: [["Office"]]) { set, _ in set([]); spin(0.9); set([A]) }
    watcherTest("unplugged", start: [A], expect: []) { set, _ in set([]) }
    watcherTest("another one added", start: [A], expect: [["Home"]]) { set, _ in set([A, B]) }
    watcherTest("one swapped for another", start: [A], expect: [["Home"]]) { set, _ in set([B]) }
    watcherTest("resolution or arrangement changed", start: [A, B], expect: []) { set, _ in set([B, A]) }
    watcherTest("while locked: waits", start: [], expect: []) { set, lock in lock(true); set([A]) }
    watcherTest("after unlocking", start: [], expect: [["Office"]]) { set, lock in lock(true); set([A]); spin(0.5); lock(false) }
    watcherTest("woken in a dock: gone and back while locked", start: [A], expect: []) { set, lock in lock(true); set([]); spin(0.8); set([A]); spin(0.3); lock(false) }
    check("the displays here are read without trouble", ExternalDisplay.connected.allSatisfy { $0.id.split(separator: "-").count == 3 }, "\(ExternalDisplay.connected.count) external")

    // MARK: Which layout
    let s = Settings.shared
    let manager = WorkspaceManager(storageDirectory: nil)
    func window(of id: String) -> SavedWindowPlacement { .init(bundleID: id, appName: id, windowTitle: "", displayIndex: 0, relX: 0, relY: 0, relW: 0.5, relH: 1) }
    let office = manager.store(placements: [window(of: "a")], name: "Work"), home = manager.store(placements: [window(of: "b")], name: "Evening")
    check("no layout picked: none", manager.layout(for: [A, B]) == nil)
    s.setLayout(office.id, for: A)
    check("picked for this display", manager.layout(for: [A])?.name == "Work")
    check("not for another one (a projector, say)", manager.layout(for: [B]) == nil)
    check("two connected at once: the one with a layout", manager.layout(for: [B, A])?.name == "Work")
    s.setLayout(home.id, for: B)
    check("each display has its own", manager.layout(for: [B])?.name == "Evening" && manager.layout(for: [A])?.name == "Work")
    check("listed by name", s.displaysWithLayout.map(\.name) == ["Home", "Office"])
    manager.remove(id: home.id)
    check("layout deleted: none", manager.layout(for: [B]) == nil)
    s.setLayout(nil, for: B)
    check("taken away again", s.displaysWithLayout.map(\.id) == [A.id])
    let list = SettingsModel.displaysToList(connected: [ExternalDisplay(id: A.id, name: "Office (2)"), B], withLayout: s.displaysWithLayout)
    check("Settings lists each display once, connected ones first", list.map(\.id) == [A.id, B.id] && list.first?.name == "Office (2)")
    typealias WM = WorkspaceManager
    check("by itself: only apps that run and show", WM.step(isRunning: true, isHidden: false, openWindowsOnly: true) == .placeWindows
          && WM.step(isRunning: true, isHidden: true, openWindowsOnly: true) == .leaveAlone && WM.step(isRunning: false, isHidden: false, openWindowsOnly: true) == .leaveAlone)
    check("when asked: as before", WM.step(isRunning: true, isHidden: false, openWindowsOnly: false) == .placeWindows
          && WM.step(isRunning: true, isHidden: true, openWindowsOnly: false) == .show && WM.step(isRunning: false, isHidden: false, openWindowsOnly: false) == .open)

    // MARK: How the Layouts tab looks
    let built = SettingsWindowController.makeWindow(registry: StubRegistry(), diagnosticsSources: .standIn())
    built.window.orderFrontRegardless()
    built.model.selectedTab = .layouts
    func shoot(_ file: String, _ w: CGFloat) {
        built.window.setContentSize(NSSize(width: w, height: 460)); spin(0.9)
        savePicture(of: built.window, withTitleBar: true, file)
    }
    s.setLayout(nil, for: A)
    shoot("layouts-none", 580)
    let shared = WorkspaceManager.shared.store(placements: [window(of: "Safari"), window(of: "Mail")], name: "Work")
    s.setLayout(shared.id, for: ExternalDisplay(id: "7-8-9", name: "DELL U2723QE"))
    shoot("layouts-display", 580)
    shoot("layouts-display-narrow", 520)
    check("a display with a layout is listed while it isn't connected", built.model.displays.contains { $0.id == "7-8-9" })
    WorkspaceManager.shared.remove(id: shared.id)
    check("its layout deleted: no longer listed", !built.model.displays.contains { $0.id == "7-8-9" })
}
