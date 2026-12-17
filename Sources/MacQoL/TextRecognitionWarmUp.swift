import CoreGraphics
import CoreText
import Foundation

/// Has macOS prepare its text recognition for MacQoL before anyone waits for it. Main thread only.
///
/// The first time an app reads text, and again after every macOS update, macOS prepares its models for that app: 25 s for
/// Latin letters, even on a fast Mac, and 13 s each for Arabic and Devanagari, which any text can seem to need. So a
/// while after it starts, MacQoL reads a few words in each, once for every build of macOS.
final class TextRecognitionWarmUp {
    static let shared = TextRecognitionWarmUp()

    struct Script: Equatable {
        let name: String
        let sample: String

        /// The one people need most comes first.
        static let all = [
            Script(name: "Latin", sample: "Hello World"),
            Script(name: "Arabic", sample: "مرحبا بالعالم"),
            Script(name: "Devanagari", sample: "नमस्ते दुनिया")
        ]
    }

    struct Delays {
        /// MacQoL often starts while the user logs in, when the Mac has enough to do.
        var start: TimeInterval = 60
        /// Until it looks again whether it's in someone's way.
        var whileBusy: TimeInterval = 10
    }

    /// What it needs from outside, so tests can stand in for it.
    struct World {
        /// The macOS build this Mac runs, and the one it was done for last.
        var build: () -> String?
        var lastBuild: () -> String?
        var remember: (String) -> Void
        /// Someone is extracting text, or may do so again soon: they would have to wait for the next script.
        var isBusy: () -> Bool
        /// Reads `sample`, off the main thread. Calls back with false if that didn't work.
        var read: (_ sample: String, _ completion: @escaping (Bool) -> Void) -> Void
    }

    private let world: World
    private let delays: Delays
    private var remaining = Script.all
    private var times: [String] = []
    private var isStarted = false

    init(world: World = .live, delays: Delays = Delays()) {
        self.world = world
        self.delays = delays
    }

    func start() {
        guard !isStarted, let build = world.build(), build != world.lastBuild() else { return }
        isStarted = true
        prepareNext(for: build, after: delays.start)
    }

    private func prepareNext(for build: String, after delay: TimeInterval) {
        DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [weak self] in
            self?.prepareNext(for: build)
        }
    }

    private func prepareNext(for build: String) {
        guard let script = remaining.first else {
            world.remember(build)
            Log.text.notice("Text recognition is ready for macOS \(build, privacy: .public): \(self.times.joined(separator: ", "), privacy: .public)")
            return
        }
        guard !world.isBusy() else {
            prepareNext(for: build, after: delays.whileBusy)
            return
        }
        let started = Date()
        world.read(script.sample) { [weak self] isDone in
            guard let self else { return }
            guard isDone else {
                // Once more when MacQoL starts the next time
                Log.text.notice("Preparing text recognition failed (\(script.name, privacy: .public))")
                return
            }
            self.times.append(String(format: "%@ %.1f s", script.name, Date().timeIntervalSince(started)))
            self.remaining.removeFirst()
            self.prepareNext(for: build)
        }
    }

    /// `sample`, as it would look on a Retina display.
    static func picture(of sample: String) -> CGImage? {
        let size = CGSize(width: 600, height: 120)
        guard let context = CGContext(
            data: nil, width: Int(size.width), height: Int(size.height), bitsPerComponent: 8, bytesPerRow: 0,
            space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue
        ) else { return nil }
        context.setFillColor(CGColor(gray: 1, alpha: 1))
        context.fill(CGRect(origin: .zero, size: size))
        // Core Text, as this runs off the main thread. Without a color, text is black
        let font = CTFontCreateUIFontForLanguage(.system, 40, nil) ?? CTFontCreateWithName("Helvetica" as CFString, 40, nil)
        let text = NSAttributedString(string: sample, attributes: [NSAttributedString.Key(kCTFontAttributeName as String): font])
        context.textPosition = CGPoint(x: 30, y: 45)
        CTLineDraw(CTLineCreateWithAttributedString(text), context)
        return context.makeImage()
    }
}

extension TextRecognitionWarmUp.World {
    static let live = TextRecognitionWarmUp.World(
        build: { macOSBuild },
        lastBuild: { Settings.shared.textRecognitionBuild },
        remember: { Settings.shared.textRecognitionBuild = $0 },
        isBusy: {
            let tools = ScreenToolsManager.shared
            let hasJustExtracted = tools.lastExtraction.map { Date().timeIntervalSince($0) < 60 } ?? false
            return tools.isCapturing || BackgroundReader.shared.isReading || hasJustExtracted
        },
        read: { sample, completion in
            // Not at a lower priority: that would take twice as long, also for an Extract Text that has to wait for it
            BackgroundReader.shared.read(at: .utility) {
                guard let picture = TextRecognitionWarmUp.picture(of: sample) else { return false }
                return (try? VisionReader.read(picture, scale: 2)) != nil
            } completion: { completion($0 == true) }
        }
    )

    /// Like 26A434. An update changes it, also one that leaves the version number alone.
    private static var macOSBuild: String? {
        var size = 0
        guard sysctlbyname("kern.osversion", nil, &size, nil, 0) == 0, size > 0 else { return nil }
        var name = [CChar](repeating: 0, count: size)
        guard sysctlbyname("kern.osversion", &name, &size, nil, 0) == 0 else { return nil }
        return String(cString: name)
    }
}
