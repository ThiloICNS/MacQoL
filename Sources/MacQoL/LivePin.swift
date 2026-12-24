import Cocoa
import CoreMedia
import ScreenCaptureKit
import VideoToolbox

// MARK: - Where a pin comes from

/// The part of another app's window that a pin shows, so that the pin can follow it live.
struct PinSource: Equatable {
    let windowID: CGWindowID
    /// In points, from the window's top left.
    let part: CGRect
    /// Where that part is in the pin, in points from the pin's top left: all of it, unless the selection went
    /// past the window's edge.
    let placement: CGRect

    /// A window on screen, in Quartz coordinates.
    struct Window {
        let id: CGWindowID
        let ownerPID: pid_t
        let layer: Int
        let alpha: Double
        let bounds: CGRect
    }

    /// For a selected area (Quartz coordinates): the window in front at its center. Nil if there's none, or if
    /// it's one of MacQoL's own, such as another pin. `windows` from front to back.
    static func find(selection: CGRect, windows: [Window], ownPID: pid_t) -> PinSource? {
        let center = CGPoint(x: selection.midX, y: selection.midY)
        guard let window = front(of: windows, at: center), window.ownerPID != ownPID else { return nil }
        let shown = selection.intersection(window.bounds)
        return PinSource(
            windowID: window.id,
            part: shown.offsetBy(dx: -window.bounds.minX, dy: -window.bounds.minY),
            placement: shown.offsetBy(dx: -selection.minX, dy: -selection.minY)
        )
    }

    /// For a whole window that was clicked at `point` (pressing Space while capturing does that): `size` is the
    /// captured picture's, which has to be the window's.
    static func find(clickedAt point: CGPoint, size: CGSize, windows: [Window], ownPID: pid_t) -> PinSource? {
        guard let window = front(of: windows, at: point), window.ownerPID != ownPID,
              abs(window.bounds.width - size.width) <= 2, abs(window.bounds.height - size.height) <= 2 else {
            return nil
        }
        let all = CGRect(origin: .zero, size: window.bounds.size)
        return PinSource(windowID: window.id, part: all, placement: all)
    }

    /// The window that was clicked at `point`, to tell from its size: also menus and other things on top of the
    /// windows. `windows` from front to back.
    static func clicked(at point: CGPoint, size: CGSize, windows: [Window]) -> Window? {
        windows.first {
            $0.alpha > 0 && $0.bounds.contains(point)
                && abs($0.bounds.width - size.width) <= 2 && abs($0.bounds.height - size.height) <= 2
        }
    }

    /// Whether `window` is on screen where it was, with nothing to speak of in front of it.
    static func isInPlainSight(_ window: Window, windows: [Window]) -> Bool {
        guard let index = windows.firstIndex(where: { $0.id == window.id }), windows[index].bounds == window.bounds else {
            return false
        }
        return !isCovered(window.bounds, by: windows[..<index])
    }

    /// Whether `windows` cover more than a little of `area`.
    static func isCovered(_ area: CGRect, by windows: some Sequence<Window>) -> Bool {
        // The Dock and the menu bar have windows as big as the screen, which are mostly empty
        let systemLayers = Int(CGWindowLevelForKey(.dockWindow))...Int(CGWindowLevelForKey(.statusWindow))
        let covered = windows
            .filter { $0.alpha > 0 && !systemLayers.contains($0.layer) }
            .map { $0.bounds.intersection(area) }
            .reduce(0) { $0 + ($1.isNull ? 0 : $1.width * $1.height) }
        return covered >= 0.05 * area.width * area.height
    }

    /// Not the Dock, the menu bar or anything above them.
    private static func front(of windows: [Window], at point: CGPoint) -> Window? {
        windows.first {
            $0.layer >= 0 && $0.layer < Int(CGWindowLevelForKey(.dockWindow)) && $0.alpha > 0 && $0.bounds.contains(point)
        }
    }

    /// From front to back. Reads no window titles, so it needs no permission.
    static func windowsOnScreen() -> [Window] {
        let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] ?? []
        return list.compactMap { info in
            guard let id = info[kCGWindowNumber as String] as? CGWindowID,
                  let pid = info[kCGWindowOwnerPID as String] as? pid_t,
                  let dict = info[kCGWindowBounds as String] as? NSDictionary,
                  let bounds = CGRect(dictionaryRepresentation: dict as CFDictionary) else {
                return nil
            }
            return Window(
                id: id,
                ownerPID: pid,
                layer: info[kCGWindowLayer as String] as? Int ?? 0,
                alpha: info[kCGWindowAlpha as String] as? Double ?? 1,
                bounds: bounds
            )
        }
    }
}

extension NSApplication {
    var isInDarkMode: Bool {
        effectiveAppearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
    }
}

// MARK: - Following a window

/// Why a live pin stopped by itself.
enum PinFeedEnd {
    case windowClosed
    /// With macOS's own control in the menu bar.
    case stoppedByUser
    case notAllowed
    case failed

    /// What to tell the user, if anything.
    var message: String? {
        switch self {
        case .windowClosed: return "Live pin stopped: its window was closed"
        case .stoppedByUser: return nil
        case .notAllowed: return "Live pins need Screen Recording permission"
        case .failed: return "Live pin stopped: macOS ended the capture"
        }
    }
}

/// Delivers new pictures of a pin's source as it changes. Everything on the main thread.
protocol PinFeed: AnyObject {
    var onPicture: ((CGImage) -> Void)? { get set }
    /// No more pictures will come. Not called after `stop`.
    var onEnd: ((PinFeedEnd) -> Void)? { get set }
    func start()
    func stop()
}

/// Delivers every picture of a pin's source while it's being scrolled.
protocol PageFeed: AnyObject {
    /// On a queue of its own, one after the other. While one is being looked at, others are left out.
    var onPage: ((PageFrame) -> Void)? { get set }
    /// No more pictures will come. On the main thread, and not after `stop`.
    var onEnd: ((PinFeedEnd) -> Void)? { get set }
    func start()
    func stop()
}

enum PinFeeds {
    static var areSupported: Bool {
        if #available(macOS 14.0, *) {
            return true
        }
        return false
    }

    static func make(for source: PinSource) -> PinFeed? {
        if #available(macOS 14.0, *) {
            return WindowFeed(source: source, picturesPerSecond: 10, qos: .utility)
        }
        return nil
    }

    /// Fast enough for a page that flies by.
    static func makePageFeed(for source: PinSource) -> PageFeed? {
        if #available(macOS 14.0, *) {
            return WindowFeed(source: source, picturesPerSecond: 60, qos: .userInitiated)
        }
        return nil
    }
}

/// Follows one window with ScreenCaptureKit, also while other windows cover it.
@available(macOS 14.0, *)
final class WindowFeed: NSObject, PinFeed, PageFeed {
    var onPicture: ((CGImage) -> Void)?
    /// Set before `start`. Then there's no `onPicture`.
    var onPage: ((PageFrame) -> Void)?
    var onEnd: ((PinFeedEnd) -> Void)?

    private static let maxRestarts = 3

    private let source: PinSource
    private let picturesPerSecond: CMTimeScale
    private let pictureQueue: DispatchQueue
    private var stream: SCStream?
    private var isOver = false
    /// How often it was started again since the last picture.
    private var restarts = 0
    private var windowCheck: Timer?
    /// Picture queue only.
    private var hasLoggedPicture = false
    /// Picture queue only.
    private var pageColors: CGColorSpace?
    /// Picture queue only.
    private var pictures = WindowPicture.Series(inDarkMode: NSApplication.shared.isInDarkMode)

    init(source: PinSource, picturesPerSecond: CMTimeScale, qos: DispatchQoS) {
        self.source = source
        self.picturesPerSecond = picturesPerSecond
        pictureQueue = DispatchQueue(label: "com.local.MacQoL.livepin", qos: qos)
    }

    func start() {
        let id = source.windowID
        SCShareableContent.getExcludingDesktopWindows(true, onScreenWindowsOnly: false) { [weak self] content, error in
            let window = content?.windows.first { $0.windowID == id }
            DispatchQueue.main.async {
                self?.follow(window, error: error)
            }
        }
    }

    func stop() {
        isOver = true
        windowCheck?.invalidate()
        windowCheck = nil
        stream?.stopCapture { _ in }
        stream = nil
    }

    private func end(_ reason: PinFeedEnd) {
        guard !isOver else { return }
        stop()
        onEnd?(reason)
    }

    private func follow(_ window: SCWindow?, error: Error?) {
        guard !isOver else { return }
        guard let window else {
            if let error {
                stopped(with: error)
            } else {
                end(.windowClosed)
            }
            return
        }
        let filter = SCContentFilter(desktopIndependentWindow: window)
        let scale = CGFloat(filter.pointPixelScale)
        let configuration = SCStreamConfiguration()
        configuration.width = max(1, Int((window.frame.width * scale).rounded()))
        configuration.height = max(1, Int((window.frame.height * scale).rounded()))
        configuration.pixelFormat = kCVPixelFormatType_32BGRA
        configuration.minimumFrameInterval = CMTime(value: 1, timescale: picturesPerSecond)
        configuration.queueDepth = 3
        configuration.showsCursor = false
        configuration.ignoreShadowsSingleWindow = true
        configuration.ignoreGlobalClipSingleWindow = true

        let stream = SCStream(filter: filter, configuration: configuration, delegate: self)
        do {
            try stream.addStreamOutput(self, type: .screen, sampleHandlerQueue: pictureQueue)
        } catch {
            stopped(with: error)
            return
        }
        self.stream = stream
        stream.startCapture { [weak self] error in
            guard let error else { return }
            DispatchQueue.main.async {
                self?.stopped(with: error)
            }
        }
        if windowCheck == nil {
            windowCheck = Timer.scheduledTimer(withTimeInterval: 5, repeats: true) { [weak self] _ in
                guard let self, !Self.windowExists(self.source.windowID) else { return }
                self.end(.windowClosed)
            }
        }
    }

    /// macOS stopped the capture, or didn't start it. It's started again a few times, unless that's pointless.
    private func stopped(with error: Error) {
        guard !isOver else { return }
        stream = nil
        let details = error as NSError
        Log.pins.notice("Live pin: capture stopped, \(details.domain, privacy: .public) \(details.code)")
        switch (error as? SCStreamError)?.code {
        case .userStopped:
            end(.stoppedByUser)
        case .userDeclined:
            end(.notAllowed)
        default:
            guard Self.windowExists(source.windowID) else {
                end(.windowClosed)
                return
            }
            guard restarts < Self.maxRestarts else {
                end(.failed)
                return
            }
            restarts += 1
            DispatchQueue.main.asyncAfter(deadline: .now() + 2) { [weak self] in
                guard let self, !self.isOver else { return }
                self.start()
            }
        }
    }

    private static func windowExists(_ id: CGWindowID) -> Bool {
        let list = CGWindowListCopyWindowInfo([.optionIncludingWindow], id) as? [[String: Any]] ?? []
        return list.contains { $0[kCGWindowNumber as String] as? CGWindowID == id }
    }
}

@available(macOS 14.0, *)
extension WindowFeed: SCStreamDelegate {
    func stream(_ stream: SCStream, didStopWithError error: Error) {
        DispatchQueue.main.async { [weak self] in
            guard let self, self.stream === stream else { return }
            self.stopped(with: error)
        }
    }
}

// MARK: - Pictures

@available(macOS 14.0, *)
extension WindowFeed: SCStreamOutput {
    func stream(_ stream: SCStream, didOutputSampleBuffer sampleBuffer: CMSampleBuffer, of type: SCStreamOutputType) {
        guard type == .screen, let frame = WindowFrame(sampleBuffer) else { return }
        if let onPage {
            pageColors = pageColors ?? frame.colorSpace
            let isUsable = frame.withPage(of: source.part, colorSpace: pageColors, onPage)
            logFirst(frame, isUsable ? "Long pin: first picture" : "Long pin: can't use this picture")
            return
        }
        guard let picture = frame.picture(of: source.part) else { return }
        logFirst(frame, "Live pin: first picture")
        let solid = pictures.solid(picture) { found in
            Log.pins.notice("Live pin: \(found, privacy: .public)")
        }
        DispatchQueue.main.async { [weak self] in
            guard let self, !self.isOver else { return }
            self.restarts = 0
            self.onPicture?(solid)
        }
    }

    private func logFirst(_ frame: WindowFrame, _ what: String) {
        guard !hasLoggedPicture else { return }
        hasLoggedPicture = true
        Log.pins.notice("\(what, privacy: .public), \(frame.summary(of: self.source.part), privacy: .public)")
    }
}

/// One picture of a window from ScreenCaptureKit, and where in it the window is.
struct WindowFrame {
    let pixels: CVPixelBuffer
    /// In points, from the picture's top left.
    let contentRect: CGRect
    /// How big the window is in the picture, compared to on screen.
    let contentScale: CGFloat
    let pixelsPerPoint: CGFloat

    /// Nil if the buffer doesn't hold a new picture; many only say that nothing has changed.
    init?(_ sampleBuffer: CMSampleBuffer) {
        guard sampleBuffer.isValid,
              let pixels = sampleBuffer.imageBuffer,
              let attachments = CMSampleBufferGetSampleAttachmentsArray(sampleBuffer, createIfNecessary: false) as? [[SCStreamFrameInfo: Any]],
              let info = attachments.first,
              let status = info[.status] as? Int,
              SCFrameStatus(rawValue: status) == .complete else {
            return nil
        }
        self.pixels = pixels
        let pixelsPerPoint = max(1, info[.scaleFactor] as? CGFloat ?? 1)
        self.pixelsPerPoint = pixelsPerPoint
        contentScale = info[.contentScale] as? CGFloat ?? 1
        contentRect = (info[.contentRect] as? NSDictionary).flatMap { CGRect(dictionaryRepresentation: $0 as CFDictionary) }
            ?? CGRect(x: 0, y: 0, width: CGFloat(CVPixelBufferGetWidth(pixels)) / pixelsPerPoint,
                      height: CGFloat(CVPixelBufferGetHeight(pixels)) / pixelsPerPoint)
    }

    /// Where `part` of the window (points from its top left) is in the picture, in whole pixels from its top left.
    func pixelRect(of part: CGRect) -> CGRect {
        let scale = contentScale * pixelsPerPoint
        return CGRect(
            x: (contentRect.minX * pixelsPerPoint + part.minX * scale).rounded(),
            y: (contentRect.minY * pixelsPerPoint + part.minY * scale).rounded(),
            width: max(1, (part.width * scale).rounded()),
            height: max(1, (part.height * scale).rounded())
        )
    }

    func picture(of part: CGRect) -> CGImage? {
        var whole: CGImage?
        guard VTCreateCGImageFromCVPixelBuffer(pixels, options: nil, imageOut: &whole) == noErr, let whole else { return nil }
        return Self.cut(pixelRect(of: part), from: whole)
    }

    /// As in the pictures of live pins.
    var colorSpace: CGColorSpace? {
        var whole: CGImage?
        VTCreateCGImageFromCVPixelBuffer(pixels, options: nil, imageOut: &whole)
        return whole?.colorSpace
    }

    /// Hands over the pixels of `part` of the window, without copying them. Returns false if that's not possible, for
    /// example because the window doesn't show all of it any more.
    func withPage(of part: CGRect, colorSpace: CGColorSpace?, _ use: (PageFrame) -> Void) -> Bool {
        let rect = pixelRect(of: part)
        guard CVPixelBufferGetPixelFormatType(pixels) == kCVPixelFormatType_32BGRA,
              CGRect(x: 0, y: 0, width: CVPixelBufferGetWidth(pixels), height: CVPixelBufferGetHeight(pixels)).contains(rect),
              CVPixelBufferLockBaseAddress(pixels, .readOnly) == kCVReturnSuccess else {
            return false
        }
        defer { CVPixelBufferUnlockBaseAddress(pixels, .readOnly) }
        guard let base = CVPixelBufferGetBaseAddress(pixels) else { return false }
        let rowLength = CVPixelBufferGetBytesPerRow(pixels) / 4
        use(PageFrame(
            width: Int(rect.width), height: Int(rect.height), rowLength: rowLength,
            pixels: UnsafePointer(base.assumingMemoryBound(to: UInt32.self)) + Int(rect.minY) * rowLength + Int(rect.minX),
            colorSpace: colorSpace,
            scale: contentScale * pixelsPerPoint
        ))
        return true
    }

    /// `rect` of `image` (pixels from its top left) as a picture of its own, which no longer holds on to
    /// `image`. Beyond the image's edges it's transparent.
    static func cut(_ rect: CGRect, from image: CGImage) -> CGImage? {
        guard let context = CGContext(
            data: nil, width: Int(rect.width), height: Int(rect.height), bitsPerComponent: 8, bytesPerRow: 0,
            space: image.colorSpace ?? CGColorSpace(name: CGColorSpace.sRGB)!,
            bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue
        ) else {
            return nil
        }
        context.interpolationQuality = .none
        // Core Graphics counts from the bottom left
        context.draw(image, in: CGRect(x: -rect.minX, y: rect.maxY - CGFloat(image.height),
                                       width: CGFloat(image.width), height: CGFloat(image.height)))
        return context.makeImage()
    }

    /// For the log.
    func summary(of part: CGRect) -> String {
        func text(_ r: CGRect) -> String { "\(Int(r.minX)),\(Int(r.minY)) \(Int(r.width))×\(Int(r.height))" }
        return "\(CVPixelBufferGetWidth(pixels))×\(CVPixelBufferGetHeight(pixels)) px, window at \(text(contentRect)) pt, "
            + "scale \(contentScale) × \(pixelsPerPoint), part \(text(part)) pt = \(text(pixelRect(of: part))) px"
    }
}
