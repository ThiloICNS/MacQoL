import Cocoa

/// The messages at the bottom of the screen: those that disappear by themselves, the one that stays until something slow
/// is done, and how Extract Text uses both. With a stand-in for the text recognition and a clipboard of its own.
func testMessages() {
    testStandingMessage()
    testExtractTextMessages()
    testStuckRecognition()
}

private var panel: NSWindow? {
    NSApp.windows.first { $0 is NSPanel && $0.level == .statusBar }
}

/// The message on screen right now, also while it fades in or out.
private func shown() -> String? {
    guard let panel, panel.isVisible else { return nil }
    return panel.contentView?.subviews.compactMap { $0 as? NSTextField }.first?.stringValue
}

/// What is on screen during the next `seconds`, in order: messages, and "–" while there is none.
private func watch(_ seconds: TimeInterval) -> [String] {
    var seen: [String] = []
    let end = Date().addingTimeInterval(seconds)
    while Date() < end {
        spin(0.01)
        let now = shown() ?? "–"
        if seen.last != now {
            seen.append(now)
        }
    }
    return seen
}

private func testStandingMessage() {
    func checkSeen(_ name: String, _ seen: [String], _ expected: [String]) {
        check(name, seen == expected, seen.joined(separator: " → "))
    }

    HUDToast.show("Ready", duration: 0.2)
    checkSeen("a message comes and goes", watch(1), ["Ready", "–"])

    HUDToast.begin("Working…").end(with: "Done", duration: 0.5)
    checkSeen("over at once: only how it went", watch(1.2), ["Done", "–"])

    let long = HUDToast.begin("Working…")
    checkSeen("slow: nothing at first", watch(0.35), ["–"])
    checkSeen("…then the message", watch(0.4), ["–", "Working…"])
    savePicture(of: panel!, background: .darkGray, "message-working")
    checkSeen("it stays longer than others do", watch(2.5), ["Working…"])
    if CGDisplayIsAsleep(CGMainDisplayID()) == 0 {
        check("…and can be seen", panel?.alphaValue == 1)
    } else {
        skip("it can be seen", because: "nothing fades in while the display sleeps")
    }
    HUDToast.show("Copied", duration: 0.5)
    checkSeen("another message has its time, then it's back", watch(1), ["Copied", "Working…"])
    long.end(with: "Done", duration: 0.5)
    checkSeen("over: how it went, then nothing", watch(1.2), ["Done", "–"])

    HUDToast.show("Copied", duration: 1)
    let late = HUDToast.begin("Working…")
    checkSeen("a message that's already there isn't cut short", watch(0.8), ["Copied"])
    checkSeen("…and then it's the turn of the one that stays", watch(0.5), ["Copied", "Working…"])
    HUDToast.show("Copied", duration: 1)
    spin(0.2)
    late.end(with: "Done", duration: 0.5)
    checkSeen("over while another message is there: doesn't come back", watch(1.2), ["Done", "–"])

    let first = HUDToast.begin("First…"), second = HUDToast.begin("Second…")
    spin(0.7)
    first.end(with: "First done", duration: 0.5)
    checkSeen("two at once, one over: the other's message", watch(1), ["First done", "Second…"])
    second.end(with: "Second done", duration: 0.5)
    checkSeen("…both over: nothing", watch(1.2), ["Second done", "–"])

    // Over from another thread, just when the message would come up
    for i in 0..<60 {
        let close = HUDToast.begin("Working…", after: 0.05)
        DispatchQueue.global().asyncAfter(deadline: .now() + 0.04 + Double(i % 20) * 0.001) {
            close.end(with: "Done", duration: 0.2)
        }
    }
    spin(0.2)
    checkSeen("over just as it comes up: never left standing", watch(0.8), ["Done", "–"])
}

/// What Extract Text (⇧⌘2 and in a pin's menu) says and copies, however long the recognition takes.
private func testExtractTextMessages() {
    let clipboard = NSPasteboard(name: NSPasteboard.Name("MacQoL-test-\(UUID().uuidString)"))
    defer { clipboard.releaseGlobally() }
    let picture = NSImage(size: NSSize(width: 60, height: 30), flipped: false) { NSColor.white.setFill(); $0.fill(); return true }
    let twoLines = VisionReader.Result(codes: [], lines: ["Hello World", "Second line"])
    struct Broken: LocalizedError { var errorDescription: String? { "it broke" } }

    /// Has the picture read, by a stand-in that's done after `seconds`. Returns what was on screen until then, and after.
    func extract(taking seconds: TimeInterval, lacksPermission: Bool = false, _ outcome: @escaping () throws -> VisionReader.Result) -> (before: [String], after: [String], early: String?) {
        clipboard.clearContents()
        clipboard.setString("from before", forType: .string)
        ScreenToolsManager.shared.recognizeAndCopyText(from: picture, lacksPermission: lacksPermission, pasteboard: clipboard) { _, _ in
            Thread.sleep(forTimeInterval: seconds)
            return try outcome()
        }
        let before = watch(seconds - 0.05), early = clipboard.string(forType: .string)
        spin(0.15)
        return (before, watch(lacksPermission ? 3.5 : 2), early)
    }

    for seconds in [0.1, 0.35] { // As usual, and as a whole 5K display full of text
        let quick = extract(taking: seconds) { twoLines }
        check("read in \(seconds) s: only the result", quick.before == ["–"] && quick.after == ["✓ Copied 2 lines (OCR)", "–"], "\(quick.before) \(quick.after)")
    }
    check("…and copied", clipboard.string(forType: .string) == "Hello World\nSecond line")

    let slow = extract(taking: 3) { twoLines }
    check("read in 3 s: says that it's reading until the result is there", slow.before == ["–", "Reading text…"] && slow.after == ["✓ Copied 2 lines (OCR)", "–"], "\(slow.before) \(slow.after)")
    check("…and only copies then", slow.early == "from before" && clipboard.string(forType: .string) == "Hello World\nSecond line")

    let code = extract(taking: 1) { .init(codes: ["https://example.com"], lines: []) }
    check("slow, a QR code", code.before.last == "Reading text…" && code.after == ["✓ Copied link from QR code", "–"], "\(code.before) \(code.after)")
    let failed = extract(taking: 1) { throw Broken() }
    check("slow, then an error", failed.before.last == "Reading text…" && failed.after == ["OCR error: it broke", "–"], "\(failed.before) \(failed.after)")
    let nothing = extract(taking: 1) { .init(codes: [], lines: []) }
    check("slow, then nothing found", nothing.before.last == "Reading text…" && nothing.after == ["No text or code found in selection", "–"], "\(nothing.before) \(nothing.after)")
    check("…which leaves the clipboard alone", clipboard.string(forType: .string) == "from before")
    let denied = extract(taking: 1, lacksPermission: true) { .init(codes: [], lines: []) }
    check("slow, without Screen Recording: says so", denied.before.last == "Reading text…" && denied.after == [ScreenRulerOverlay.permissionHint, "–"], "\(denied.before) \(denied.after)")
}

/// When Vision doesn't come back.
private func testStuckRecognition() {
    let clipboard = NSPasteboard(name: NSPasteboard.Name("MacQoL-test-\(UUID().uuidString)"))
    defer { clipboard.releaseGlobally() }
    clipboard.clearContents()
    clipboard.setString("from before", forType: .string)
    let picture = NSImage(size: NSSize(width: 60, height: 30), flipped: false) { NSColor.white.setFill(); $0.fill(); return true }
    let stuck = ScreenToolsManager.stuckMessage, comesBack = DispatchSemaphore(value: 0)
    var asked = 0
    func extract(_ read: @escaping () -> Void) {
        ScreenToolsManager.shared.recognizeAndCopyText(from: picture, pasteboard: clipboard, limit: 1) { _, _ in
            DispatchQueue.main.async { asked += 1 }
            read()
            return .init(codes: [], lines: ["late"])
        }
    }

    extract { comesBack.wait() }
    let seen = watch(1.5)
    check("stuck: says so after the limit, and what helps", seen == ["–", "Reading text…", stuck], "\(seen)")
    let width = (stuck as NSString).size(withAttributes: [.font: NSFont.systemFont(ofSize: 13, weight: .medium)]).width
    check("that message fits", width <= 380, "\(Int(width)) pt")
    spin(4)
    check("and goes", shown() == nil)

    extract {}
    let again = watch(0.5)
    check("asked again: says it at once, without trying", again == [stuck] && asked == 1, "\(again), tried \(asked)×")
    spin(4)
    comesBack.signal()
    let late = watch(1)
    check("back after all: too late, the clipboard stays as it is", late == ["–"] && clipboard.string(forType: .string) == "from before", "\(late)")
    extract {}
    let works = watch(0.5)
    check("…but the next one works", works.last == "✓ Copied 1 line (OCR)" && asked == 2 && clipboard.string(forType: .string) == "late", "\(works)")
}
