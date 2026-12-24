import Foundation

// Runs MacQoL's tests; ./scripts/test.sh builds this program and starts it. Each group gets a process of its own, so
// it can't affect the next one, with a home folder and settings that only exist as long as the group runs.

let groups: [(name: String, run: () -> Void)] = [
    ("AppShortcuts", testAppShortcuts),
    ("Captures", testCaptures),
    ("Clipboard", testClipboard),
    ("Diagnostics", testDiagnostics),
    ("DropShelf", testDropShelf),
    ("JoinedPages", testJoinedPages),
    ("LargePictures", testLargePictures),
    ("Layouts", testLayouts),
    ("LivePins", testLivePins),
    ("LongPins", testLongPins),
    ("Messages", testMessages),
    ("MouseHook", testMouseHook),
    ("Permission", testPermission),
    ("Scratchpad", testScratchpad),
    ("ScreenTools", testScreenTools),
    ("Shortcuts", testShortcuts),
    ("Snapping", testSnapping),
    ("TitleBar", testTitleBar),
    ("WarmUp", testWarmUp)
]

let arguments = Array(CommandLine.arguments.dropFirst())

// One group, in its own process
if arguments.count == 3, arguments[0] == "--group", let group = groups.first(where: { $0.name == arguments[1] }) {
    Isolation.begin(in: URL(fileURLWithPath: arguments[2], isDirectory: true))
    group.run()
    exit(checks.failed == 0 ? 0 : 1)
}

/// What a group printed, and how it ended.
struct Outcome {
    var lines: [String] = []
    /// Nil if it got to its end.
    var problem: String?

    func count(_ kind: String) -> Int {
        lines.filter { $0.hasPrefix(kind) }.count
    }
}

/// A group at work. `outcome` is there once `done` has been signaled.
final class Run {
    var outcome = Outcome()
    let done = DispatchSemaphore(value: 0)
}

func runInOwnProcess(_ name: String) -> Outcome {
    let folder = FileManager.default.temporaryDirectory.appendingPathComponent("MacQoLTests-\(UUID().uuidString)", isDirectory: true)
    try! FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: folder) }

    // macOS prepares text recognition for 20 s the first time: keep that for the next run
    let caches = Bundle.main.executableURL!.deletingLastPathComponent().appendingPathComponent("caches", isDirectory: true)
    try! FileManager.default.createDirectory(at: caches, withIntermediateDirectories: true)
    try! FileManager.default.createDirectory(at: folder.appendingPathComponent("Library"), withIntermediateDirectories: true)
    try! FileManager.default.createSymbolicLink(at: folder.appendingPathComponent("Library/Caches"), withDestinationURL: caches)

    // What macOS and crashes write goes to a file, shown only if the group didn't get to its end
    let errors = folder.appendingPathComponent("errors.txt")
    FileManager.default.createFile(atPath: errors.path, contents: nil)

    let process = Process(), output = Pipe()
    process.executableURL = Bundle.main.executableURL
    process.arguments = ["--group", name, folder.path]
    process.environment = ProcessInfo.processInfo.environment.merging(["CFFIXED_USER_HOME": folder.path]) { $1 }
    process.standardOutput = output
    process.standardError = try! FileHandle(forWritingTo: errors)
    try! process.run()
    let started = Date(), limit: TimeInterval = 240 // The first time, that takes most of it on a slow Mac
    let stop = DispatchWorkItem { process.terminate() }
    DispatchQueue.global().asyncAfter(deadline: .now() + limit, execute: stop)
    let data = output.fileHandleForReading.readDataToEndOfFile()
    process.waitUntilExit()
    stop.cancel()

    var outcome = Outcome(lines: String(decoding: data, as: UTF8.self).split(separator: "\n").map(String.init))
    let last = outcome.lines.last.map { ", after: \($0)" } ?? ""
    if process.terminationReason == .uncaughtSignal {
        outcome.problem = (Date().timeIntervalSince(started) < limit ? "crashed" : "took over four minutes") + last
    } else if process.terminationStatus != 0, outcome.count("FAIL") == 0 {
        outcome.problem = "stopped early" + last
    } else if outcome.count("PASS") + outcome.count("FAIL") == 0 {
        outcome.problem = "checked nothing"
    }
    if outcome.problem != nil, let written = try? String(contentsOf: errors, encoding: .utf8) {
        outcome.lines += written.split(separator: "\n").suffix(5).map { "ERROR \($0)" }
    }
    return outcome
}

// All groups, or those named
if let unknown = arguments.first(where: { name in !groups.contains { $0.name == name } }) {
    print("There is no group “\(unknown)”. There are: \(groups.map(\.name).joined(separator: ", "))")
    exit(2)
}
let chosen = groups.map(\.name).filter { arguments.isEmpty || arguments.contains($0) }

// Several at a time, as most of them wait for timers, and printed in their order
let workers = OperationQueue()
workers.maxConcurrentOperationCount = max(2, ProcessInfo.processInfo.activeProcessorCount / 2)
let runs = chosen.map { name in (name: name, run: Run()) }
for (name, run) in runs {
    workers.addOperation {
        run.outcome = runInOwnProcess(name)
        run.done.signal()
    }
}

var passed = 0, failed = 0, skipped = 0, broken = 0
for (name, run) in runs {
    run.done.wait()
    let outcome = run.outcome
    let (ok, bad, left) = (outcome.count("PASS"), outcome.count("FAIL"), outcome.count("SKIP"))
    passed += ok; failed += bad; skipped += left
    let summary = ["\(ok) passed", bad > 0 ? "\(bad) FAILED" : nil, left > 0 ? "\(left) skipped" : nil].compactMap { $0 }
    print("\(name.padding(toLength: 14, withPad: " ", startingAt: 0))\(summary.joined(separator: ", "))")
    // Every check of a group asked for by name, else only what needs a look
    for line in outcome.lines where !arguments.isEmpty || ["FAIL", "SKIP", "ERROR"].contains(where: line.hasPrefix) {
        print("    \(line)")
    }
    if let problem = outcome.problem {
        broken += 1
        print("    FAIL  \(name) \(problem)")
    }
}
print("")
print(failed + broken == 0 ? "All \(passed) checks passed." : "\(failed + broken) FAILED, \(passed) passed.", terminator: "")
print(skipped > 0 ? " \(skipped) skipped." : "")
exit(failed + broken == 0 ? 0 : 1)
