import Cocoa

// What the groups share.

private(set) var checks = (passed: 0, failed: 0)

/// Something that has to hold. `detail` is for seeing what was there instead.
func check(_ name: String, _ ok: Bool, _ detail: String = "") {
    print("\(ok ? "PASS" : "FAIL")  \(name)\(detail.isEmpty ? "" : " — \(detail)")")
    fflush(stdout) // So the last line before a crash arrives
    if ok {
        checks.passed += 1
    } else {
        checks.failed += 1
    }
}

/// Something that can't be checked on this Mac, or not right now.
func skip(_ name: String, because reason: String) {
    print("SKIP  \(name) — \(reason)")
}

/// Worth knowing, but nothing that can be right or wrong.
func note(_ text: String) {
    print("NOTE  \(text)")
}

var isScreenLocked: Bool {
    (CGSessionCopyCurrentDictionary() as? [String: Any])?["CGSSessionScreenIsLocked"] as? Bool ?? false
}

/// Whether this is the Intel version of the tests on an Apple silicon Mac.
var isTranslated: Bool {
    var value: Int32 = 0
    var size = MemoryLayout<Int32>.size
    return sysctlbyname("sysctl.proc_translated", &value, &size, nil, 0) == 0 && value == 1
}

/// Lets timers, animations and work waiting for the main thread run.
func spin(_ seconds: TimeInterval = 0.3) {
    RunLoop.main.run(until: Date().addingTimeInterval(seconds))
}

/// Reads the text and codes in a picture the way MacQoL does: in the background, while other things go on. On the main
/// thread of a program that does nothing else, Vision sometimes never comes back (5 times in about 48,000 pictures, and
/// not once in 80,000 otherwise).
func readText(_ image: CGImage, scale: CGFloat) -> VisionReader.Result {
    let timer = Timer.scheduledTimer(withTimeInterval: 0.45, repeats: true) { _ in }
    defer { timer.invalidate() }
    var result: VisionReader.Result?
    DispatchQueue.global(qos: .userInitiated).async {
        let read = try! VisionReader.read(image, scale: scale)
        DispatchQueue.main.async { result = read }
    }
    while result == nil {
        RunLoop.main.run(mode: .default, before: Date().addingTimeInterval(0.1))
    }
    return result!
}

/// A new, empty folder, gone when the group is done.
func newFolder(_ name: String) -> URL {
    let folder = Isolation.folder.appendingPathComponent("folders/\(name)", isDirectory: true)
    try! FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    return folder
}

func permissions(of url: URL) -> Int {
    (try? FileManager.default.attributesOfItem(atPath: url.path)[.posixPermissions] as? Int) ?? -1
}

// MARK: - Pictures, for looking at

/// Saved in .build/tests/pictures.
func savePicture(_ image: CGImage, _ name: String) {
    let folder = Bundle.main.executableURL!.deletingLastPathComponent().appendingPathComponent("pictures", isDirectory: true)
    try! FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    try! NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:])!.write(to: folder.appendingPathComponent("\(name).png"))
}

/// Draws what the window shows. Captures nothing, so it needs no permission.
func savePicture(of window: NSWindow, withTitleBar: Bool = false, background: NSColor? = nil, _ name: String) {
    let view = withTitleBar ? window.contentView!.superview! : window.contentView!
    let scale: CGFloat = 2, size = view.bounds.size
    let context = CGContext(data: nil, width: Int(size.width * scale), height: Int(size.height * scale), bitsPerComponent: 8, bytesPerRow: 0,
                            space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
    context.scaleBy(x: scale, y: scale)
    if let background {
        context.setFillColor(background.cgColor)
        context.fill(CGRect(origin: .zero, size: size))
    }
    (view.layer ?? view.superview!.layer!).render(in: context)
    savePicture(context.makeImage()!, name)
}

// MARK: - Stand-ins

/// Registers no shortcuts.
final class StubRegistry: ShortcutRegistry {
    var failing: Set<HotkeyAction> = []
    func registrationFailed(for action: HotkeyAction) -> Bool { failing.contains(action) }
    func suspend() {}
    func resume() {}
}

extension DiagnosticsSources {
    /// Reads no log and leaves the clipboard alone.
    static func standIn(
        tapState: @escaping () -> DiagnosticsSnapshot.TapState = { .running },
        log: [String] = [],
        copy: @escaping (String) -> Void = { _ in }
    ) -> DiagnosticsSources {
        DiagnosticsSources(tapState: tapState, readLog: { _ in log }, copyToClipboard: copy)
    }
}

/// A live pin without a window to follow.
final class StandInFeed: PinFeed {
    var onPicture: ((CGImage) -> Void)?
    var onEnd: ((PinFeedEnd) -> Void)?
    private(set) var calls: [String] = []
    func start() { calls.append("start") }
    func stop() { calls.append("stop") }
}
