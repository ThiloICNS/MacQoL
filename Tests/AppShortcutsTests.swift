import Carbon
import Cocoa
import SwiftUI

/// Shortcuts that bring an app to the front and take you back. Opens and activates no app.
func testAppShortcuts() {
    let s = Settings.shared
    let model = SettingsModel(registry: StubRegistry(), diagnosticsSources: .standIn())
    let ctrlOpt = UInt32(controlKey | optionKey)
    func digit(_ n: Int) -> KeyCombo {
        KeyCombo(keyCode: UInt32([kVK_ANSI_1, kVK_ANSI_2, kVK_ANSI_3, kVK_ANSI_4, kVK_ANSI_5, kVK_ANSI_6, kVK_ANSI_7, kVK_ANSI_8, kVK_ANSI_9][n - 1]), carbonModifiers: ctrlOpt)
    }
    // Apps every Mac has
    let safari = "com.apple.Safari", calendar = "com.apple.iCal", reminders = "com.apple.reminders", finder = "com.apple.finder"

    // MARK: Without apps
    check("nine app shortcuts, all in the Apps group", HotkeyAction.appShortcuts.count == 9 && HotkeyAction.allCases.filter { $0.group == .apps } == HotkeyAction.appShortcuts)
    check("Apps comes first in the tab", HotkeyAction.Group.allCases.first == .apps)
    check("their defaults are ⌃⌥1 to ⌃⌥9, in order", zip(HotkeyAction.appShortcuts, 1...9).allSatisfy { $0.defaultCombo == digit($1) })
    check("no app: no shortcut", HotkeyAction.appShortcuts.allSatisfy { s.shortcut(for: $0) == nil })
    check("no app: ⌃⌥1 is free for other actions", model.rejectionReason(for: digit(1), action: .center) == nil)
    check("no two defaults are the same", Dictionary(grouping: HotkeyAction.allCases.compactMap { a in a.defaultCombo.map { ($0) } }, by: { $0 }).values.allSatisfy { $0.count == 1 })
    check("they need no permission, and aren't live while MacQoL is paused", HotkeyAction.appShortcuts.allSatisfy { !$0.needsAccessibility && !$0.worksWhileSuspended && !$0.isWindowAction })
    func activeCount() -> Int {
        Diagnostics.snapshot(tapState: .running, isPaused: false, shortcut: { s.shortcut(for: $0) }, note: { a in model.standingNote(for: a).map { ($0.text, $0.isProblem) } }, excludedAppCount: 0).activeShortcutCount
    }
    let activeBefore = activeCount()

    // MARK: Adding and removing
    var changes = 0
    let token = NotificationCenter.default.addObserver(forName: Settings.didChangeNotification, object: nil, queue: nil) { _ in changes += 1 }
    model.addAppShortcuts([safari])
    check("adding an app tells the shortcut system right away", changes == 1, "\(changes)")
    model.addAppShortcuts([calendar, reminders, finder, calendar])
    check("added in order, no app twice", model.appShortcuts.map(\.app.id) == [safari, calendar, reminders, finder], "\(model.appShortcuts.map(\.app.id))")
    check("they got ⌃⌥1 to ⌃⌥4", model.appShortcuts.map { s.shortcut(for: $0.action) } == [digit(1), digit(2), digit(3), digit(4)])
    check("Diagnostics counts them as active", activeCount() == activeBefore + 4, "\(activeBefore) → \(activeCount())")
    check("assigned apps aren't offered again", !model.runningAppsWithoutShortcut.contains { [safari, calendar, reminders, finder].contains($0.id) })
    check("⌃⌥1 is taken now, and the message names the app",
          model.rejectionReason(for: digit(1), action: .center) == "⌃⌥1 is already used by “Safari”", model.rejectionReason(for: digit(1), action: .center) ?? "nil")
    check("titles stay neutral (they go into copied diagnostics)", HotkeyAction.openApp1.title == "App Shortcut 1")
    changes = 0
    model.removeAppShortcut(.openApp2)
    check("removing one leaves the others where they are", model.appShortcuts.map { "\($0.action.rawValue)=\($0.app.id)" } == ["openApp1=\(safari)", "openApp3=\(reminders)", "openApp4=\(finder)"] && changes == 1)
    check("its ⌃⌥2 is free again", s.shortcut(for: .openApp2) == nil && model.rejectionReason(for: digit(2), action: .center) == nil)
    model.addAppShortcuts([calendar])
    check("the next app takes the free one", s.app(for: .openApp2) == calendar && s.shortcut(for: .openApp2) == digit(2))

    // MARK: A combination of one's own
    let custom = KeyCombo(keyCode: UInt32(kVK_ANSI_S), carbonModifiers: UInt32(controlKey | optionKey | cmdKey))
    s.setShortcut(custom, for: .openApp2)
    check("an app shortcut can be changed", s.shortcut(for: .openApp2) == custom)
    model.removeAppShortcut(.openApp2)
    model.addAppShortcuts(["com.apple.mail"])
    check("the next app there starts with the default, not the old one's combination", s.app(for: .openApp2) == "com.apple.mail" && s.shortcut(for: .openApp2) == digit(2))
    s.setShortcut(nil, for: .openApp2)
    check("cleared: the app stays, without a shortcut", s.app(for: .openApp2) == "com.apple.mail" && s.shortcut(for: .openApp2) == nil)
    s.setShortcut(digit(5), for: .leftThird)
    model.addAppShortcuts(["com.apple.Notes"])
    check("a combination the user gave another action isn't taken over", s.app(for: .openApp5) == "com.apple.Notes" && s.shortcut(for: .openApp5) == nil && s.shortcut(for: .leftThird) == digit(5))
    model.restoreDefaultShortcuts()
    check("Restore Defaults brings the combinations back and keeps the apps",
          model.appShortcuts.map(\.app.id) == [safari, "com.apple.mail", reminders, finder, "com.apple.Notes"] && model.appShortcuts.map { s.shortcut(for: $0.action) } == (1...5).map(digit))
    check("four left to add", model.canAddAppShortcut)
    model.addAppShortcuts(["com.apple.Maps", "com.apple.Terminal", "com.apple.Photos", "com.apple.Music"])
    check("nine apps: full", !model.canAddAppShortcut && model.appShortcuts.count == 9)
    check("setApp ignores other actions", { s.setApp("x.y", for: .center); return s.app(for: .center) == nil && s.shortcut(for: .center) == HotkeyAction.center.defaultCombo }())

    // MARK: Notes
    check("no note as a rule", model.note(for: .openApp1) == nil)
    s.excludedBundleIDs = [safari]
    check("excluded app: says what doesn't work", model.note(for: .openApp1)?.text == "Excluded app: its shortcut can’t take you back" && model.note(for: .openApp1)?.isProblem == false)
    check("…and still counts as active", model.standingNote(for: .openApp1) == nil)
    s.excludedBundleIDs = []

    // MARK: What a press does. Real apps are only compared, and stand-ins open and activate them
    let apps = NSWorkspace.shared.runningApplications.filter { $0.activationPolicy == .regular && !$0.isHidden && $0.bundleIdentifier != nil }
    if apps.count < 3 {
        skip("what a press does", because: "takes three running apps, there are \(apps.count)")
    } else {
        let a = apps[0], b = apps[1], c = apps[2]
        var front: NSRunningApplication? = a
        var hasWindow = true
        var calls: [String] = []
        func name(_ app: NSRunningApplication) -> String { app == a ? "a" : app == b ? "b" : app == c ? "c" : "?" }
        func make() -> AppSwitcher {
            calls = []; hasWindow = true
            return AppSwitcher(system: .init(
                frontmostApp: { front },
                hasWindowOnScreen: { _ in hasWindow },
                open: { id in calls.append("open " + (apps.first { $0.bundleIdentifier == id }.map(name) ?? id)) },
                activate: { calls.append("activate " + name($0)) }))
        }
        var sw = make()
        front = b
        sw.shortcutPressed(.openApp1, bundleID: a.bundleIdentifier!)
        check("another app in front: the app is opened / brought forward", calls == ["open a"], "\(calls)")
        sw = make(); front = nil
        sw.shortcutPressed(.openApp1, bundleID: a.bundleIdentifier!)
        check("no app in front: same", calls == ["open a"])
        sw = make(); front = a
        sw.appCameToFront(c); sw.appCameToFront(b); sw.appCameToFront(a)
        sw.shortcutPressed(.openApp1, bundleID: a.bundleIdentifier!)
        check("already in front: back to the app before it", calls == ["activate b"], "\(calls)")
        sw.appCameToFront(b); front = b
        sw.shortcutPressed(.openApp2, bundleID: b.bundleIdentifier!)
        check("and from there back again", calls == ["activate b", "activate a"], "\(calls)")
        spin(AppSwitcher.switchTimeout + 0.2)
        sw = make(); front = a; hasWindow = false
        sw.appCameToFront(b); sw.appCameToFront(a)
        sw.shortcutPressed(.openApp1, bundleID: a.bundleIdentifier!)
        check("in front without a window: opened, to get one", calls == ["open a"], "\(calls)")
        sw = make(); front = a
        sw.appCameToFront(a); sw.appCameToFront(.current)
        sw.shortcutPressed(.openApp1, bundleID: a.bundleIdentifier!)
        check("nothing to go back to (MacQoL itself doesn't count): nothing happens", calls.isEmpty, "\(calls)")
        sw = make(); front = b
        sw.start()
        front = a; sw.appCameToFront(a)
        sw.shortcutPressed(.openApp1, bundleID: a.bundleIdentifier!)
        check("the app in front when MacQoL starts counts as the one before", calls == ["activate b"], "\(calls)")

        // Going back when macOS ignores it
        sw = make(); front = a
        sw.appCameToFront(b); sw.appCameToFront(a)
        sw.shortcutPressed(.openApp1, bundleID: a.bundleIdentifier!)
        spin(AppSwitcher.switchTimeout + 0.2)
        check("macOS didn't switch: opened instead", calls == ["activate b", "open b"], "\(calls)")
        sw = make(); front = a
        sw.appCameToFront(b); sw.appCameToFront(a)
        sw.shortcutPressed(.openApp1, bundleID: a.bundleIdentifier!)
        front = b; sw.appCameToFront(b)
        spin(AppSwitcher.switchTimeout + 0.2)
        check("macOS switched: nothing more", calls == ["activate b"], "\(calls)")
        sw = make(); front = a
        sw.appCameToFront(b); sw.appCameToFront(a)
        sw.shortcutPressed(.openApp1, bundleID: a.bundleIdentifier!)
        front = b; sw.appCameToFront(b)
        front = a; sw.appCameToFront(a)
        spin(AppSwitcher.switchTimeout + 0.2)
        check("switched, and the user was quicker coming back: left alone", calls == ["activate b"], "\(calls)")
    }

    // MARK: Which apps have a window on screen, only read
    func agreesWithTheWindowList() -> Bool {
        let listed = Set((CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] ?? [])
            .filter { ($0[kCGWindowLayer as String] as? NSNumber)?.intValue == 0 }
            .compactMap { ($0[kCGWindowOwnerPID as String] as? NSNumber)?.int32Value })
        return NSWorkspace.shared.runningApplications.filter { $0.activationPolicy == .regular }
            .allSatisfy { AppSwitcher.System.hasWindowOnScreen(pid: $0.processIdentifier) == listed.contains($0.processIdentifier) }
    }
    // A window may come or go between the two looks
    check("agrees with the window list for every running app", (1...5).contains { _ in agreesWithTheWindowList() })
    check("no window for a process that isn't there", !AppSwitcher.System.hasWindowOnScreen(pid: 999_999))

    // MARK: How the tab looks
    for a in HotkeyAction.appShortcuts { s.setApp(nil, for: a) }
    let built = SettingsWindowController.makeWindow(registry: StubRegistry(), diagnosticsSources: .standIn())
    built.window.orderFrontRegardless()
    built.model.selectedTab = .shortcuts
    built.window.setContentSize(NSSize(width: 580, height: 520))
    spin(0.9)
    savePicture(of: built.window, withTitleBar: true, "app-shortcuts-none")
    built.model.addAppShortcuts([safari, calendar, reminders, finder])
    s.excludedBundleIDs = [calendar]
    spin(0.9)
    savePicture(of: built.window, withTitleBar: true, "app-shortcuts")
    built.window.setContentSize(NSSize(width: 520, height: 520))
    spin(0.9)
    savePicture(of: built.window, withTitleBar: true, "app-shortcuts-narrow")

    NotificationCenter.default.removeObserver(token)
}
