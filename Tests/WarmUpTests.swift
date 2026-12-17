import Cocoa
import Vision

/// Preparing text recognition in the background: when, in which order and how often, with stand-ins for macOS and Vision.
/// And that Vision can read what it's given for that.
func testWarmUp() {
    testWarmUpSteps()
    testWarmUpForReal()
}

/// A Mac that reads only when told to.
private final class Mac {
    var build: String? = "26A434", lastBuild: String?
    var isBusy = false
    /// What it was asked to read, and what to call once it's done.
    private(set) var asked: [String] = []
    private var done: ((Bool) -> Void)?

    func warmUp() -> TextRecognitionWarmUp {
        TextRecognitionWarmUp(world: .init(
            build: { self.build }, lastBuild: { self.lastBuild }, remember: { self.lastBuild = $0 },
            isBusy: { self.isBusy },
            read: { sample, completion in self.asked.append(sample); self.done = completion }
        ), delays: .init(start: 0.3, whileBusy: 0.2))
    }

    /// Vision comes back, with false if it couldn't read.
    func finish(_ isDone: Bool = true) {
        let completion = done
        done = nil
        completion?(isDone)
        spin(0.1)
    }
}

private func testWarmUpSteps() {
    let samples = TextRecognitionWarmUp.Script.all.map(\.sample)
    let mac = Mac(), warmUp = mac.warmUp()
    warmUp.start()
    warmUp.start()
    spin(0.15)
    check("not right after MacQoL starts", mac.asked.isEmpty)
    spin(0.3)
    check("a while later: Latin first, and only that, even if started twice", mac.asked == [samples[0]], "\(mac.asked)")
    spin(0.5)
    check("nothing else until that's done", mac.asked.count == 1)
    mac.finish()
    check("then Arabic", mac.asked == Array(samples[..<2]), "\(mac.asked)")
    mac.finish()
    check("not remembered before all are done", mac.asked == samples && mac.lastBuild == nil)
    mac.finish()
    check("all done: remembered for this build of macOS", mac.lastBuild == "26A434", mac.lastBuild ?? "nothing")
    spin(0.5)
    check("and that's it", mac.asked.count == 3)

    let again = mac.warmUp()
    again.start()
    spin(0.5)
    check("the next time MacQoL starts: nothing to do", mac.asked.count == 3)
    mac.build = "26D5040a"
    let updated = mac.warmUp()
    updated.start()
    spin(0.5)
    check("after a macOS update: again", mac.asked.count == 4)
    mac.finish(); mac.finish(); mac.finish()
    check("…and remembered", mac.asked.count == 6 && mac.lastBuild == "26D5040a")

    let busy = Mac(), patient = busy.warmUp()
    busy.isBusy = true
    patient.start()
    spin(0.9)
    check("someone is selecting or reading: waits", busy.asked.isEmpty)
    busy.isBusy = false
    spin(0.3)
    check("…and starts after that", busy.asked.count == 1)
    busy.isBusy = true // An Extract Text came meanwhile; it goes first
    busy.finish()
    spin(0.5)
    check("also between two scripts", busy.asked.count == 1)
    busy.isBusy = false
    spin(0.3)
    check("…and goes on where it was", busy.asked == Array(samples[..<2]), "\(busy.asked)")

    let failing = Mac(), first = failing.warmUp()
    first.start()
    spin(0.5)
    failing.finish()
    failing.finish(false)
    spin(0.3)
    check("Vision can't: stops, and isn't remembered", failing.asked.count == 2 && failing.lastBuild == nil)
    let second = failing.warmUp()
    second.start()
    spin(0.5)
    check("…so it's tried again the next time", failing.asked.count == 3)

    let unknown = Mac(), nothing = unknown.warmUp()
    unknown.build = nil
    nothing.start()
    spin(0.5)
    check("no build to go by: nothing", unknown.asked.isEmpty)
}

private func testWarmUpForReal() {
    let live = TextRecognitionWarmUp.World.live
    let process = Process(), output = Pipe()
    process.executableURL = URL(fileURLWithPath: "/usr/bin/sw_vers")
    process.arguments = ["-buildVersion"]
    process.standardOutput = output
    try! process.run()
    let build = String(decoding: output.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
    check("the build is macOS's own", !build.isEmpty && live.build() == build, "\(live.build() ?? "nil") / \(build)")

    var announced = 0
    let observer = NotificationCenter.default.addObserver(forName: Settings.didChangeNotification, object: nil, queue: nil) { _ in announced += 1 }
    check("at first, nothing is remembered", live.lastBuild() == nil)
    live.remember("26A434")
    check("then it is, without telling everyone about a new setting", live.lastBuild() == "26A434" && Settings.shared.textRecognitionBuild == "26A434" && announced == 0)
    NotificationCenter.default.removeObserver(observer)

    let comesBack = DispatchSemaphore(value: 0)
    var results: [Int?] = []
    check("nobody is reading", !live.isBusy())
    BackgroundReader.shared.read(at: .userInitiated, limit: 0.5) { comesBack.wait(); return 1 } completion: { results.append($0) }
    check("someone is", live.isBusy())
    spin(0.8)
    check("stuck: given up, and not the moment to prepare anything", results == [nil] && BackgroundReader.shared.isStuck && live.isBusy(), "\(results)")
    comesBack.signal()
    spin(0.2)
    check("back after all: too late for a result, but fine again", results == [nil] && !BackgroundReader.shared.isStuck && !live.isBusy(), "\(results)")

    guard !isTranslated else {
        skip("reading the samples", because: "macOS can't do it for Intel programs on Apple silicon")
        return
    }
    let languages = (try? VNRecognizeTextRequest().supportedRecognitionLanguages()) ?? []
    for (script, language) in zip(TextRecognitionWarmUp.Script.all, ["en", "ar", "hi"]) {
        let picture = TextRecognitionWarmUp.picture(of: script.sample)!
        savePicture(picture, "warm-up-\(script.name.lowercased())")
        guard languages.contains(where: { $0.hasPrefix(language) }) else {
            skip("\(script.name) is read", because: "this macOS can't")
            continue
        }
        let read = readText(picture, scale: 2).lines
        check("\(script.name) is read", read == [script.sample], "\(read)")
    }
    let picture = NSImage(size: NSSize(width: 60, height: 30), flipped: false) { NSColor.white.setFill(); $0.fill(); return true }
    let clipboard = NSPasteboard(name: NSPasteboard.Name("MacQoL-test-\(UUID().uuidString)"))
    defer { clipboard.releaseGlobally() }
    var isDone: Bool?
    live.read(TextRecognitionWarmUp.Script.all[0].sample) { isDone = $0 }
    check("in the background", isDone == nil && live.isBusy())
    while isDone == nil { spin(0.05) }
    check("and says when it's done", isDone == true && !live.isBusy())
    ScreenToolsManager.shared.recognizeAndCopyText(from: picture, pasteboard: clipboard) { _, _ in .init(codes: [], lines: ["a"]) }
    spin(0.3)
    check("someone just extracted text: not now, they may do it again", !BackgroundReader.shared.isReading && live.isBusy())
}
