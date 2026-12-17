import Cocoa
import SwiftUI

/// The permission to control other apps: what it's called, what MacQoL says about it, and the window with the steps.
func testPermission() {
    typealias Access = AccessibilityHelper.Access
    let original = "Accessibility", renamed = "Device Control and Data Access", split = "System & App Protection Override"

    // MARK: What depends on the macOS version
    for (major, minor, patch, name) in [
        (13, 0, 0, original), (14, 8, 1, original), (15, 7, 0, original), (16, 0, 0, original), (26, 0, 0, original), (26, 9, 9, original),
        (27, 0, 0, renamed), (27, 0, 1, renamed), (27, 2, 9, renamed),
        (27, 3, 0, split), (27, 3, 1, split), (27, 10, 0, split), (28, 0, 0, split), (28, 2, 0, split)
    ] {
        let version = OperatingSystemVersion(majorVersion: major, minorVersion: minor, patchVersion: patch)
        let found = AccessibilityHelper.permissionName(on: version)
        check("macOS \(major).\(minor).\(patch): its name", found == name, found)
        check("macOS \(major).\(minor).\(patch): \(name == split ? "people add MacQoL themselves" : "macOS asks")",
              AccessibilityHelper.isAddedByHand(on: version) == (name == split))
    }

    // MARK: On this Mac
    let here = ProcessInfo.processInfo.operatingSystemVersion
    let name = AccessibilityHelper.permissionName
    let settings = Bundle(path: "/System/Library/ExtensionKit/Extensions/SecurityPrivacyExtension.appex")
    if AccessibilityHelper.isAddedByHand {
        skip("the name is the one System Settings shows", because: "where macOS 27.3 keeps it isn't known")
    } else if let shown = settings?.localizedString(forKey: "ACCESSIBILITY", value: "", table: "Localizable"), !shown.isEmpty {
        check("the name is the one System Settings shows", name == shown, "\(name) / \(shown)")
    } else {
        skip("the name is the one System Settings shows", because: "not found in macOS \(here.majorVersion).\(here.minorVersion)")
    }
    check("looking up a system constant works", AccessibilityHelper.systemString("kAXTrustedCheckOptionPrompt") == "AXTrustedCheckOptionPrompt")
    check("an unknown one gives nothing", AccessibilityHelper.systemString("kAXNoSuchConstant") == nil)
    let canTellApart = AccessibilityHelper.systemString("kAXTrustedCheckOptionTargetBundleIdentifier") != nil
        && AccessibilityHelper.systemString("kAXTrustedCheckTargetAllApplications") != nil
    check("macOS can tell “some apps” from “all apps” from 27.3 on", canTellApart == AccessibilityHelper.isAddedByHand, "\(canTellApart)")
    if !AccessibilityHelper.isAddedByHand {
        check("before that: no steps to show, and allowed means everywhere", !PermissionGuide.isNeeded && AccessibilityHelper.access == .none
              && { StandIn.isTrusted = true; defer { StandIn.isTrusted = false }; return AccessibilityHelper.access == .allApps }())
    }

    // MARK: What macOS's two answers mean
    for (isTrusted, forAllApps, access) in [
        (false, nil, .none), (false, false, .none), (false, true, .none),
        (true, nil, .allApps), (true, false, .someApps), (true, true, .allApps)
    ] as [(Bool, Bool?, Access)] {
        check("allowed: \(isTrusted), for all apps: \(forAllApps.map { "\($0)" } ?? "unknown")",
              AccessibilityHelper.access(isTrusted: isTrusted, isTrustedForAllApps: forAllApps) == access, "\(access)")
    }

    // MARK: What MacQoL says about it
    func report(_ access: Access, _ tapState: DiagnosticsSnapshot.TapState) -> String {
        let snapshot = DiagnosticsSnapshot(
            access: access, screenRecordingReported: true, tapState: tapState, isPaused: false, activeShortcutCount: 5, shortcutProblems: [],
            excludedAppCount: 0, appVersion: "1.0 (1)", signing: .adHoc, executableModified: nil, launchedAt: nil, macOSVersion: "Version 27.0",
            macModel: "Mac", keyboardLayout: "ABC", displays: []
        )
        return Diagnostics.report(snapshot, logLines: [], logSince: nil, now: Date())
    }
    check("report: not granted", report(.none, .notInstalled).contains("\n  \(name): not granted\n"))
    check("report: some apps only", report(.someApps, .notInstalled).contains("\n  \(name): macOS reports it granted for some apps only\n"))
    check("report: granted", report(.allApps, .running).contains("\n  \(name): granted\n"))
    check("report: why the mouse features are off", report(.none, .notInstalled).contains("not running (needs “\(name)”)"))
    if name != original {
        check("report: the old name is gone", ![report(.none, .notInstalled), report(.allApps, .running)].contains { $0.contains(original) })
    }
    check("report: what an ad-hoc signature means", report(.none, .notInstalled).contains("ad-hoc signed (needs its permissions again after every build)"))

    let font = NSFont.systemFont(ofSize: 13, weight: .medium) // As HUDToast, which shows up to 388 pt of text
    for name in [original, renamed, split] {
        for purpose in ["save layouts", "apply layouts"] {
            let width = ("Grant “\(name)” to \(purpose)" as NSString).size(withAttributes: [.font: font]).width
            check("message fits: “\(name)” to \(purpose)", width <= 380, "\(Int(width)) pt")
        }
    }

    let built = SettingsWindowController.makeWindow(registry: StubRegistry(), diagnosticsSources: .standIn(tapState: { .notInstalled }))
    let note = built.model.standingNote(for: .leftHalf)
    check("a window shortcut says what it's waiting for", note?.text == "Inactive until MacQoL has “\(name)”" && note?.isProblem == true, note?.text ?? "no note")
    StandIn.isTrusted = true
    check("allowed: nothing to say", built.model.standingNote(for: .leftHalf) == nil)
    StandIn.isTrusted = false
    built.window.orderFrontRegardless()
    for (tab, height, file) in [(SettingsModel.Tab.diagnostics, 460, "permission-diagnostics"), (.shortcuts, 620, "permission-shortcuts")] {
        built.model.selectedTab = tab
        built.window.setContentSize(NSSize(width: 520, height: height))
        spin(0.9)
        savePicture(of: built.window, withTitleBar: true, file)
    }
    built.window.orderOut(nil)

    testPermissionGuide()
}

/// The window with the steps, with a stand-in for macOS.
private func testPermissionGuide() {
    typealias Access = AccessibilityHelper.Access
    var access = Access.none, asked = 0, opened = 0, confirmed = 0
    var presented: [CGRect] = []
    let guide = PermissionGuide(system: .init(
        access: { asked += 1; return access },
        openSettings: { opened += 1 },
        present: { presented.append($0.frame); $0.orderFrontRegardless() },
        confirm: { confirmed += 1 },
        refreshInterval: 0.1
    ))
    func press(_ key: String, code: UInt16, in window: NSWindow) {
        let event = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: window.windowNumber, context: nil,
                                     characters: key, charactersIgnoringModifiers: key, isARepeat: false, keyCode: code)!
        _ = window.performKeyEquivalent(with: event)
        spin(0.15)
    }
    func savePictures(of window: NSWindow, _ name: String) {
        for (appearance, suffix) in [(NSAppearance.Name.darkAqua, "dark"), (.aqua, "light")] {
            window.appearance = NSAppearance(named: appearance)
            spin(0.5)
            savePicture(of: window, withTitleBar: true, "\(name)-\(suffix)")
        }
    }

    access = .allApps
    guide.show()
    check("allowed everywhere: no window", guide.window == nil && presented.isEmpty)

    NSApp.applicationIconImage = NSImage(contentsOfFile: "Resources/AppIcon.icns") // For the pictures
    access = .none
    guide.show()
    spin()
    guard let window = guide.window, let placed = presented.first else {
        check("not allowed: the window is there", false)
        return
    }
    check("not allowed: the window is there", window.isVisible && presented.count == 1)
    let mouse = NSEvent.mouseLocation
    let area = (NSScreen.screens.first { NSMouseInRect(mouse, $0.frame, false) } ?? NSScreen.main!).visibleFrame
    check("at the top right of the screen", area.contains(placed) && abs(placed.maxX - (area.maxX - 24)) < 1 && abs(placed.maxY - (area.maxY - 24)) < 1,
          "\(placed) in \(area)")
    check("stays above System Settings", window.level == .floating)
    let height = window.frame.height
    check("as high as its text", window.frame.width >= 440 && height > 300 && height < 620, "\(Int(window.frame.width))×\(Int(height))")
    savePictures(of: window, "permission-steps")

    press("\r", code: 36, in: window)
    check("↵ opens System Settings, and the window stays", opened == 1 && window.isVisible, "opened \(opened)×")

    let top = window.frame.maxY, before = asked
    access = .someApps
    spin(0.6)
    check("it looks again by itself", asked > before + 2, "\(asked - before)×")
    check("some apps only: other steps", window.isVisible && window.frame.height != height && confirmed == 0, "height \(Int(height)) → \(Int(window.frame.height))")
    check("its top stays where it was", abs(window.frame.maxY - top) < 1, "\(top) → \(window.frame.maxY)")
    savePictures(of: window, "permission-some-apps")

    access = .none
    spin(0.4)
    check("taken off the list meanwhile: the steps for adding it", window.isVisible && confirmed == 0 && abs(window.frame.height - height) < 1, "height \(Int(window.frame.height))")
    access = .allApps
    spin(0.4)
    check("all apps: closes and says so, once", !window.isVisible && confirmed == 1, "confirmed \(confirmed)×")
    let done = asked
    spin(0.5)
    check("and stops looking", asked == done)

    access = .none
    guide.show()
    spin()
    check("opens again when asked to", guide.window === window && window.isVisible && presented.count == 2)
    guide.show()
    spin(0.2)
    check("asked twice: still one window", window.isVisible && presented.count == 3)
    press("\u{1b}", code: 53, in: window)
    check("⎋ (Not Now) closes it without a word", !window.isVisible && confirmed == 1 && opened == 1)
    let closed = asked
    spin(0.4)
    check("and it stops looking then too", asked == closed)

    let missing = PermissionGuide.content(for: .none), limited = PermissionGuide.content(for: .someApps)
    check("four steps each, different ones", missing.steps.count == 4 && limited.steps.count == 4 && missing != limited)
    check("both warn about “Choose Apps”", [missing, limited].allSatisfy { $0.steps.contains { $0.contains("Choose Apps") } })
    // Apple's support article and the apps that name the other button don't agree
    check("neither quotes the other button", ![missing, limited].contains { $0.steps.contains { $0.contains("Bypass") || $0.contains("Override System") } })
}
