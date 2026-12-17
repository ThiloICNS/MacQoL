import Cocoa
import SwiftUI

/// What Settings → Diagnostics shows and copies.
func testDiagnostics() {
    // MARK: A newer build copied over a running one
    let launch = Date(timeIntervalSinceReferenceDate: 800_000_000)
    check("binary written 5 min after launch: outdated", Diagnostics.isOutdated(launchedAt: launch, executableModified: launch + 300))
    check("binary from before the launch: current", !Diagnostics.isOutdated(launchedAt: launch, executableModified: launch - 60))
    check("copied and launched within seconds: current", !Diagnostics.isOutdated(launchedAt: launch, executableModified: launch + 4))
    check("unknown dates: not flagged", !Diagnostics.isOutdated(launchedAt: nil, executableModified: launch))

    // MARK: Signing (reads signatures only)
    let finder = Diagnostics.signing(ofCodeAt: URL(fileURLWithPath: "/System/Library/CoreServices/Finder.app"))
    check("Finder: signed with a certificate, and its name is read", { if case .certificate(let name) = finder { return !name.isEmpty }; return false }(), "\(finder)")
    let own = Diagnostics.signing(ofCodeAt: Bundle.main.executableURL!)
    #if arch(arm64)
    check("a freshly built program: ad-hoc", own == .adHoc, "\(own)")
    #else
    check("a freshly built program: not signed, on Intel", own == .unsigned, "\(own)")
    #endif

    // MARK: The report
    var snap = DiagnosticsSnapshot(
        access: .allApps, screenRecordingReported: false, tapState: .switchedOff, isPaused: false,
        activeShortcutCount: 21,
        shortcutProblems: [.init(action: "Screen Ruler", combo: "⌃⌥M", note: "Couldn’t register: another app may use this shortcut")],
        excludedAppCount: 3, appVersion: "1.0.0 (1)", signing: .certificate("MacQoL Local Signing"),
        executableModified: launch - 60, launchedAt: launch, macOSVersion: "Version 27.0.1", macModel: "Mac14,2",
        keyboardLayout: "ABC", displays: ["1440×900 pt @2x (main)"])
    var text = Diagnostics.report(snap, logLines: ["09:41:12 windows: Window shortcut leftHalf pressed, com.example.app in front"], logSince: launch, now: launch + 100)
    for needle in ["signed with “MacQoL Local Signing”", "\(AccessibilityHelper.permissionName): granted", "Screen Recording: macOS reports not granted",
                   "switched off by macOS", "Screen Ruler (⌃⌥M): Couldn’t register", "Excluded apps: 3", "Keyboard layout: ABC",
                   "Log since MacQoL started at", "1 line", "Window shortcut leftHalf pressed"] {
        check("report has “\(needle)”", text.contains(needle))
    }
    check("report: no newer-build warning when current", !text.contains("newer build"))
    check("report: no home paths", !text.contains(NSHomeDirectory()) && !text.contains("/Users/"))
    snap.executableModified = launch + 600
    text = Diagnostics.report(snap, logLines: [], logSince: launch, now: launch + 700)
    check("report warns about a newer build on disk", text.contains("A newer build is on disk") && text.contains("0 lines"))

    // MARK: A long-running copy: the report shows the last 300 lines and says so
    let manyLines = (1...350).map { "10:00:00 windows: line \($0)" }
    let capped = Diagnostics.report(snap, logLines: manyLines, logSince: launch, now: launch + 100)
    check("capped log: header says how many are shown", capped.contains("350 lines, the last 300 shown"))
    check("capped log: the newest lines are the ones kept", capped.contains("line 350") && !capped.contains("line 50\n"))

    // MARK: The tab's shortcut line groups problems by cause
    let waiting = "Inactive until MacQoL has “Accessibility”"
    let many = (1...15).map { DiagnosticsSnapshot.ShortcutProblem(action: "Action \($0)", combo: nil, note: waiting) }
    let one = DiagnosticsSnapshot.ShortcutProblem(action: "Screen Ruler", combo: "⌃⌥M", note: "Couldn’t register: another app may use this shortcut")
    check("many with one cause: counted, not listed", Diagnostics.shortcutSummary(active: 7, problems: many + [one])
          == "7 active; 15 shortcuts: inactive until MacQoL has “Accessibility”; Screen Ruler: couldn’t register: another app may use this shortcut",
          Diagnostics.shortcutSummary(active: 7, problems: many + [one]))
    check("no problems: just the count", Diagnostics.shortcutSummary(active: 22, problems: []) == "22 active")

    // MARK: Reading MacQoL's own log back (this process)
    let marker = "test-\(UUID().uuidString.prefix(8))"
    let since = Date().addingTimeInterval(-2)
    Log.windows.notice("Diagnostics test \(marker, privacy: .public)")
    spin(0.5)
    let lines = Diagnostics.recentLogLines(since: since)
    check("log line written now is read back", lines.contains { $0.contains(marker) }, "\(lines.count) lines")
    check("log lines carry time and category", lines.first { $0.contains(marker) }?.range(of: #"^\d\d:\d\d:\d\d windows: "#, options: .regularExpression) != nil)

    // MARK: Copy Diagnostics; the real clipboard must not change
    let registry = StubRegistry()
    registry.failing = [.center]
    var copied: [String] = []
    let generalBefore = NSPasteboard.general.changeCount
    let built = SettingsWindowController.makeWindow(registry: registry, diagnosticsSources: .standIn(log: ["10:00:00 clipboard: stub line"], copy: { copied.append($0) }))
    let model = built.model
    model.refreshDiagnostics()
    check("snapshot uses the injected tap state", model.diagnostics?.tapState == .running)
    check("a failed shortcut shows as a problem, from the Shortcuts tab's notes", model.diagnostics?.shortcutProblems.contains { $0.action == HotkeyAction.center.title } == true,
          "\(model.diagnostics?.shortcutProblems.map(\.action) ?? [])")
    model.copyDiagnostics()
    spin(0.8)
    check("Copy Diagnostics hands the report to the clipboard source", copied.count == 1 && copied[0].contains("stub line") && copied[0].hasPrefix("MacQoL diagnostics"))
    check("the real clipboard didn't change", NSPasteboard.general.changeCount == generalBefore)

    // MARK: Shown again with Diagnostics still selected: refreshed, and a just-refused combination isn't a problem
    var tap: DiagnosticsSnapshot.TapState = .running
    let built2 = SettingsWindowController.makeWindow(registry: registry, diagnosticsSources: .standIn(tapState: { tap }))
    built2.model.selectedTab = .diagnostics
    built2.model.refreshDiagnostics()
    tap = .switchedOff
    built2.model.windowWillShow()
    check("window shown again with the tab selected: refreshed", built2.model.diagnostics?.tapState == .switchedOff)
    check("with nothing refused, every shortcut's note is unchanged by the split",
          HotkeyAction.allCases.allSatisfy { built2.model.note(for: $0)?.text == built2.model.standingNote(for: $0)?.text })

    // MARK: How the tabs look at the minimum width
    let window = built.window
    window.orderFrontRegardless()
    window.setContentSize(NSSize(width: 520, height: 760))
    for (tab, name) in [(SettingsModel.Tab.diagnostics, "diagnostics"), (.general, "general")] {
        model.selectedTab = tab
        spin(0.8)
        savePicture(of: window, withTitleBar: true, name)
    }
}
