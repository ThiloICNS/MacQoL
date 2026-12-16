import Carbon.HIToolbox
import Cocoa
import OSLog
import Security

/// What Settings → Diagnostics shows and what Copy Diagnostics puts on the clipboard. Read only through calls
/// that never prompt: nothing here asks macOS for a permission or probes a protected folder.
struct DiagnosticsSnapshot: Equatable {
    enum TapState: Equatable {
        /// MacQoL's mouse event tap is installed and on.
        case running
        /// Installed, but macOS switched it off (MacQoL turns it back on within 15 s).
        case switchedOff
        /// Not installed: it needs Accessibility permission.
        case notInstalled
    }

    enum Signing: Equatable {
        /// Signed with a certificate (its name): macOS keeps MacQoL's permissions across builds.
        case certificate(String)
        /// Ad-hoc signed: macOS treats every build as a new app, which needs its permissions again.
        case adHoc
        case unsigned
        case unknown
    }

    struct ShortcutProblem: Equatable {
        let action: String
        let combo: String?
        let note: String
    }

    var access: AccessibilityHelper.Access
    /// What `CGPreflightScreenCaptureAccess` says; it can stay false until MacQoL restarts after access is given.
    var screenRecordingReported: Bool
    var tapState: TapState
    var isPaused: Bool
    var activeShortcutCount: Int
    var shortcutProblems: [ShortcutProblem]
    var excludedAppCount: Int

    // Report only: where MacQoL runs
    var appVersion: String
    var signing: Signing
    var executableModified: Date?
    var launchedAt: Date?
    var macOSVersion: String
    var macModel: String
    var keyboardLayout: String
    var displays: [String]

    /// A newer build was copied over MacQoL while it ran: what's running isn't what's on disk.
    var runningCopyIsOutdated: Bool {
        Diagnostics.isOutdated(launchedAt: launchedAt, executableModified: executableModified)
    }
}

/// Where Settings gets what it can't read itself, so tests can stand in for each.
struct DiagnosticsSources {
    var tapState: () -> DiagnosticsSnapshot.TapState
    /// Blocking (call it off the main thread): MacQoL's own log lines since `since`.
    var readLog: (_ since: Date) -> [String]
    /// Puts the report on the clipboard, keeping it out of MacQoL's clipboard history.
    var copyToClipboard: (String) -> Void

    static var live = DiagnosticsSources(
        tapState: { Diagnostics.tapState() },
        readLog: { Diagnostics.recentLogLines(since: $0) },
        copyToClipboard: { text in
            let pb = NSPasteboard.general
            pb.clearContents()
            pb.setString(text, forType: .string)
            ClipboardManager.shared.ignoreCurrentChangeCount()
        }
    )
}

enum Diagnostics {
    /// Set at launch by AppDelegate, which owns the event tap.
    static var tapState: () -> DiagnosticsSnapshot.TapState = { .notInstalled }

    /// Whether the executable on disk is newer than the running process, by more than `tolerance` (copying
    /// and launching take a moment).
    static func isOutdated(launchedAt: Date?, executableModified: Date?, tolerance: TimeInterval = 10) -> Bool {
        guard let launchedAt, let executableModified else { return false }
        return executableModified.timeIntervalSince(launchedAt) > tolerance
    }

    /// How the app or binary at `url` is signed.
    static func signing(ofCodeAt url: URL) -> DiagnosticsSnapshot.Signing {
        var staticCode: SecStaticCode?
        guard SecStaticCodeCreateWithPath(url as CFURL, [], &staticCode) == errSecSuccess, let staticCode else {
            return .unknown
        }
        var info: CFDictionary?
        guard SecCodeCopySigningInformation(staticCode, SecCSFlags(rawValue: kSecCSSigningInformation), &info) == errSecSuccess,
              let dict = info as? [String: Any] else {
            return .unknown
        }
        if let certificates = dict[kSecCodeInfoCertificates as String] as? [SecCertificate], let leaf = certificates.first {
            return .certificate(SecCertificateCopySubjectSummary(leaf) as String? ?? "a certificate")
        }
        return dict[kSecCodeInfoIdentifier as String] == nil ? .unsigned : .adHoc
    }

    /// Main thread. `notes` gives each shortcut's problem, as the Shortcuts tab shows it.
    static func snapshot(
        tapState: DiagnosticsSnapshot.TapState,
        isPaused: Bool,
        shortcut: (HotkeyAction) -> KeyCombo?,
        note: (HotkeyAction) -> (text: String, isProblem: Bool)?,
        excludedAppCount: Int,
        bundle: Bundle = .main
    ) -> DiagnosticsSnapshot {
        var active = 0
        var problems: [DiagnosticsSnapshot.ShortcutProblem] = []
        for action in HotkeyAction.allCases {
            let combo = shortcut(action)
            if let note = note(action) {
                if note.isProblem, combo != nil {
                    problems.append(.init(action: action.title, combo: combo?.displayString, note: note.text))
                }
            } else if combo != nil {
                active += 1
            }
        }
        let info = bundle.infoDictionary ?? [:]
        let version = "\(info["CFBundleShortVersionString"] as? String ?? "?") (\(info["CFBundleVersion"] as? String ?? "?"))"
        let executableModified = bundle.executableURL.flatMap {
            try? $0.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate
        }
        return DiagnosticsSnapshot(
            access: AccessibilityHelper.access,
            screenRecordingReported: CGPreflightScreenCaptureAccess(),
            tapState: tapState,
            isPaused: isPaused,
            activeShortcutCount: active,
            shortcutProblems: problems,
            excludedAppCount: excludedAppCount,
            appVersion: version,
            signing: signing(ofCodeAt: bundle.bundleURL),
            executableModified: executableModified,
            launchedAt: NSRunningApplication.current.launchDate,
            macOSVersion: ProcessInfo.processInfo.operatingSystemVersionString,
            macModel: macModel(),
            keyboardLayout: keyboardLayoutName(),
            displays: NSScreen.screens.map { screen in
                let size = screen.frame.size
                let main = screen == NSScreen.screens.first ? " (main)" : ""
                return "\(Int(size.width))×\(Int(size.height)) pt @\(Int(screen.backingScaleFactor))x\(main)"
            }
        )
    }

    /// Blocking: MacQoL's log lines since `since`, newest last (the report shows the last of them). A store for
    /// the current process only reaches back to this launch.
    static func recentLogLines(since: Date) -> [String] {
        guard let store = try? OSLogStore(scope: .currentProcessIdentifier),
              let entries = try? store.getEntries(at: store.position(date: since)) else {
            return []
        }
        let time = DateFormatter()
        time.locale = Locale(identifier: "en_US_POSIX")
        time.dateFormat = "HH:mm:ss"
        var lines: [String] = []
        for case let entry as OSLogEntryLog in entries where entry.subsystem == Log.subsystem && entry.date >= since {
            lines.append("\(time.string(from: entry.date)) \(entry.category): \(entry.composedMessage)")
        }
        return lines
    }

    /// The text Copy Diagnostics puts on the clipboard, with the last `maxLogLines` of `logLines`.
    static func report(_ s: DiagnosticsSnapshot, logLines: [String], logSince: Date?, now: Date, maxLogLines: Int = 300) -> String {
        let stamp = DateFormatter()
        stamp.locale = Locale(identifier: "en_US_POSIX")
        stamp.dateFormat = "yyyy-MM-dd HH:mm:ss"
        func date(_ d: Date?) -> String { d.map(stamp.string(from:)) ?? "unknown" }

        var out: [String] = []
        out.append("MacQoL diagnostics, \(stamp.string(from: now))")
        out.append("No clipboard, note or screen contents. Log lines for window shortcuts name the app that was in front.")
        out.append("")
        out.append("MacQoL \(s.appVersion), \(signingText(s.signing))")
        out.append("Built \(date(s.executableModified)), running since \(date(s.launchedAt))")
        if s.runningCopyIsOutdated {
            out.append("! A newer build is on disk than the one running: quit MacQoL and open it again.")
        }
        out.append("\(s.macOSVersion), \(s.macModel)")
        out.append("Keyboard layout: \(s.keyboardLayout)")
        out.append("Displays: \(s.displays.joined(separator: ", "))")
        out.append("")
        out.append("Permissions")
        out.append("  \(AccessibilityHelper.permissionName): \(accessText(s.access))")
        out.append("  Screen Recording: macOS reports \(s.screenRecordingReported ? "granted" : "not granted") (can lag until MacQoL restarts)")
        out.append("  Files & Folders: macOS asks the first time you paste files from Desktop, Documents or Downloads")
        out.append("")
        out.append("Status")
        out.append("  Mouse and window features: \(tapText(s.tapState))")
        out.append("  Paused: \(s.isPaused ? "yes" : "no")")
        out.append("  Shortcuts: \(s.activeShortcutCount) active")
        for problem in s.shortcutProblems {
            out.append("    \(problem.action)\(problem.combo.map { " (\($0))" } ?? ""): \(problem.note)")
        }
        out.append("  Excluded apps: \(s.excludedAppCount)")
        out.append("")
        let since = logSince.map { " since MacQoL started at \(stamp.string(from: $0))" } ?? ""
        let shown = logLines.suffix(maxLogLines)
        let count = "\(logLines.count) \(logLines.count == 1 ? "line" : "lines")"
        out.append("Log\(since): \(count)\(shown.count < logLines.count ? ", the last \(shown.count) shown" : "")")
        out.append(contentsOf: shown.map { "  " + $0 })
        return out.joined(separator: "\n") + "\n"
    }

    /// The Diagnostics tab's shortcut line: problems grouped by cause, naming the shortcuts only when few share
    /// one (without Accessibility, most of them do).
    static func shortcutSummary(active: Int, problems: [DiagnosticsSnapshot.ShortcutProblem]) -> String {
        var causes: [String] = []
        var actionsByCause: [String: [String]] = [:]
        for problem in problems {
            if actionsByCause[problem.note] == nil {
                causes.append(problem.note)
            }
            actionsByCause[problem.note, default: []].append(problem.action)
        }
        let parts = causes.map { cause -> String in
            let actions = actionsByCause[cause] ?? []
            let lowered = cause.prefix(1).lowercased() + cause.dropFirst()
            return actions.count <= 3 ? "\(actions.joined(separator: ", ")): \(lowered)" : "\(actions.count) shortcuts: \(lowered)"
        }
        return (["\(active) active"] + parts).joined(separator: "; ")
    }

    static func signingText(_ signing: DiagnosticsSnapshot.Signing) -> String {
        switch signing {
        case .certificate(let name): return "signed with “\(name)”"
        case .adHoc: return "ad-hoc signed (needs its permissions again after every build)"
        case .unsigned: return "not signed"
        case .unknown: return "signing unknown"
        }
    }

    private static func accessText(_ access: AccessibilityHelper.Access) -> String {
        switch access {
        case .none: return "not granted"
        case .someApps: return "macOS reports it granted for some apps only"
        case .allApps: return "granted"
        }
    }

    static func tapText(_ state: DiagnosticsSnapshot.TapState) -> String {
        switch state {
        case .running: return "running"
        case .switchedOff: return "switched off by macOS (MacQoL turns them back on within 15 s)"
        case .notInstalled: return "not running (needs “\(AccessibilityHelper.permissionName)”)"
        }
    }

    private static func macModel() -> String {
        var size = 0
        sysctlbyname("hw.model", nil, &size, nil, 0)
        guard size > 0 else { return "unknown Mac" }
        var buffer = [CChar](repeating: 0, count: size)
        sysctlbyname("hw.model", &buffer, &size, nil, 0)
        return String(cString: buffer)
    }

    private static func keyboardLayoutName() -> String {
        guard let source = TISCopyCurrentKeyboardLayoutInputSource()?.takeRetainedValue(),
              let pointer = TISGetInputSourceProperty(source, kTISPropertyLocalizedName) else {
            return "unknown"
        }
        return Unmanaged<CFString>.fromOpaque(pointer).takeUnretainedValue() as String
    }
}
