import Cocoa

final class ScreenToolsManager {
    static let shared = ScreenToolsManager()

    private(set) var isCapturing = false
    /// When text was extracted last, whatever came of it.
    private(set) var lastExtraction: Date?
    private var captureStartAppKit: NSPoint?
    private var captureEndAppKit: NSPoint?

    private var activePins: [UUID: PinnedScreenshotWindow] = [:]
    var onPinsCountChanged: (() -> Void)?

    var activePinCount: Int {
        activePins.count
    }

    private init() {}

    // Called from EventManager while interactive screencapture is running so we know exact selection coords
    func recordCaptureMouseDown(quartzPoint: CGPoint) {
        guard isCapturing else { return }
        captureStartAppKit = AccessibilityHelper.quartzToAppKit(quartzPoint)
    }

    func recordCaptureMouseUp(quartzPoint: CGPoint) {
        guard isCapturing else { return }
        captureEndAppKit = AccessibilityHelper.quartzToAppKit(quartzPoint)
    }

    // MARK: - 1. Instant OCR (⌘⇧2)

    func captureAndOCR() {
        runInteractiveCapture { [weak self] capture in
            guard let self, let capture else { return }
            self.recognizeAndCopyText(from: capture.image, lacksPermission: capture.lacksPermission)
        }
    }

    // MARK: - 2. Pin Screenshot (⌘⇧6)

    /// With `live`, the pin is live right away, if what was selected can be.
    func captureAndPin(live: Bool = false) {
        runInteractiveCapture { [weak self] capture in
            guard let self, let capture else { return }
            let pin = PinnedScreenshotWindow(
                image: capture.image,
                initialAppKitOrigin: capture.origin,
                pointSize: capture.pointSize,
                source: capture.source
            )
            pin.onClose = { [weak self] id in
                self?.activePins.removeValue(forKey: id)
                self?.onPinsCountChanged?()
            }
            pin.onCloseAll = { [weak self] in
                self?.closeAllPins()
            }
            pin.onExtractOCR = { [weak self] img in
                self?.recognizeAndCopyText(from: img)
            }
            self.activePins[pin.id] = pin
            self.onPinsCountChanged?()
            pin.show()
            if capture.lacksPermission {
                HUDToast.show(ScreenRulerOverlay.permissionHint, duration: 3)
            }
            if live {
                pin.setLive(true)
                if !pin.isLive {
                    HUDToast.show(PinFeeds.areSupported ? "Pinned, but not live: no app's window there" : "Pinned, but not live: that needs macOS 14")
                }
            }
        }
    }

    func closeAllPins() {
        let pins = Array(activePins.values)
        activePins.removeAll()
        for pin in pins {
            pin.closeSelf()
        }
        onPinsCountChanged?()
    }

    // MARK: - Interactive Area Capture via macOS screencapture

    private struct Capture {
        let image: NSImage
        let pointSize: CGSize
        /// Where it was on screen: its lower left corner in AppKit coordinates. Nil if MacQoL didn't see the mouse
        /// (its event tap isn't running).
        let origin: CGPoint?
        /// The window it shows, if that can be followed live.
        let source: PinSource?
        /// MacQoL doesn't seem to be allowed to record the screen: the picture may show no more than the desktop.
        let lacksPermission: Bool
    }

    /// `selection` and `mouseUp` in AppKit coordinates.
    private static func source(selection: CGRect?, mouseUp: CGPoint?, size: CGSize, windows: [PinSource.Window]) -> PinSource? {
        guard PinFeeds.areSupported else { return nil }
        let ownPID = ProcessInfo.processInfo.processIdentifier
        if let selection {
            return PinSource.find(selection: AccessibilityHelper.appKitToQuartz(selection), windows: windows, ownPID: ownPID)
        }
        guard let mouseUp else { return nil }
        return PinSource.find(clickedAt: quartzPoint(mouseUp), size: size, windows: windows, ownPID: ownPID)
    }

    private static func quartzPoint(_ point: CGPoint) -> CGPoint {
        AccessibilityHelper.appKitToQuartz(CGRect(origin: point, size: .zero)).origin
    }

    /// The selected area, from where the mouse went down and up and the captured picture's size. Nil if the mouse
    /// wasn't dragged. Where it went up is a corner of the area, also if that was moved with Space meanwhile.
    static func selection(from start: CGPoint, to end: CGPoint, size: CGSize) -> CGRect? {
        guard hypot(end.x - start.x, end.y - start.y) > 20 else { return nil }
        return CGRect(
            x: end.x >= start.x ? end.x - size.width : end.x,
            y: end.y >= start.y ? end.y - size.height : end.y,
            width: size.width,
            height: size.height
        )
    }

    /// Runs `screencapture -i` and calls `completion` exactly once, on the main thread.
    /// Every exit path (cancel, launch failure, unreadable file) clears `isCapturing` there too,
    /// so the state the event tap reads is only ever touched on the main thread.
    private func runInteractiveCapture(completion: @escaping (Capture?) -> Void) {
        guard !isCapturing else { return }
        isCapturing = true
        captureStartAppKit = nil
        captureEndAppKit = nil

        DispatchQueue.global(qos: .userInitiated).async {
            // Up to macOS 27.2, macOS itself asks for the permission. Only a warning: the check can be wrong (see
            // ScreenRulerOverlay)
            let lacksPermission = AccessibilityHelper.isAddedByHand && !CGPreflightScreenCaptureAccess()
            // Process, file I/O and decoding stay off the main thread. -i: interactive selection, -o: omit window shadow
            let rep = Self.screencapture(["-i", "-o"])

            DispatchQueue.main.async {
                let startPt = self.captureStartAppKit
                let endPt = self.captureEndAppKit
                self.isCapturing = false

                guard let rep else {
                    if lacksPermission {
                        HUDToast.show(ScreenRulerOverlay.permissionHint, duration: 3)
                    }
                    completion(nil)
                    return
                }

                // Compute exact logical point size accounting for Retina scale factor
                let mouse = NSEvent.mouseLocation
                let screen = NSScreen.screens.first(where: { NSMouseInRect(mouse, $0.frame, false) }) ?? NSScreen.main
                let scale = screen?.backingScaleFactor ?? 2.0
                let pointSize = CGSize(
                    width: max(40, round(CGFloat(rep.pixelsWide) / scale)),
                    height: max(30, round(CGFloat(rep.pixelsHigh) / scale))
                )

                var selection: CGRect?
                if let startPt, let endPt {
                    selection = Self.selection(from: startPt, to: endPt, size: pointSize)
                }
                // Looked up right away, before anything covers it
                let windows = PinSource.windowsOnScreen()
                let source = Self.source(selection: selection, mouseUp: endPt, size: pointSize, windows: windows)
                var clicked: PinSource.Window?
                if selection == nil, let endPt {
                    clicked = PinSource.clicked(at: Self.quartzPoint(endPt), size: pointSize, windows: windows)
                }
                let inDarkMode = NSApp.isInDarkMode

                DispatchQueue.global(qos: .userInitiated).async {
                    let solid = Self.withoutSeeThroughAreas(rep, of: clicked, inDarkMode: inDarkMode)
                    DispatchQueue.main.async {
                        let image = NSImage(size: pointSize)
                        image.addRepresentation(solid)
                        completion(Capture(
                            image: image,
                            pointSize: pointSize,
                            origin: selection?.origin ?? clicked.map { AccessibilityHelper.quartzToAppKit($0.bounds).origin },
                            source: source,
                            lacksPermission: lacksPermission
                        ))
                    }
                }
            }
        }
    }

    /// Blocking: a window that was clicked (a pop-up, say) is captured see-through where it is; this makes the
    /// picture solid, as it looked on screen if `window` is still there to see.
    private static func withoutSeeThroughAreas(_ rep: NSBitmapImageRep, of window: PinSource.Window?, inDarkMode: Bool) -> NSBitmapImageRep {
        guard let picture = rep.cgImage else { return rep }
        let what = window.map { "window on layer \($0.layer)" } ?? "area"
        let solid = WindowPicture.solid(picture, inDarkMode: inDarkMode, report: { found in
            Log.pins.notice("Captured \(what, privacy: .public): \(found, privacy: .public)")
        }, onScreen: {
            guard let window else { return nil }
            let area = [window.bounds.minX, window.bounds.minY, window.bounds.width, window.bounds.height].map { String(Int($0)) }
            let screen = screencapture(["-R" + area.joined(separator: ",")])?.cgImage
            return PinSource.isInPlainSight(window, windows: PinSource.windowsOnScreen()) ? screen : nil
        })
        guard solid !== picture else { return rep }
        let result = NSBitmapImageRep(cgImage: solid)
        result.size = rep.size
        return result
    }

    /// Blocking: runs macOS's `screencapture` and returns the decoded picture, or nil if it was cancelled or
    /// failed.
    private static func screencapture(_ arguments: [String]) -> NSBitmapImageRep? {
        let tempURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("macqol_capture_\(UUID().uuidString).png")
        defer { try? FileManager.default.removeItem(at: tempURL) }

        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: "/usr/sbin/screencapture")
        proc.arguments = arguments + ["-x", tempURL.path] // -x: silent

        do {
            try proc.run()
            proc.waitUntilExit()
        } catch {
            return nil
        }

        guard proc.terminationStatus == 0,
              let data = try? Data(contentsOf: tempURL) else {
            return nil
        }
        return NSBitmapImageRep(data: data)
    }

    // MARK: - Vision OCR

    static let stuckMessage = "Text recognition got stuck. Quit MacQoL and open it again"

    /// Copies the text and codes in `image` and says how that went. Tests pass a pasteboard of their own, and a `read`
    /// that takes as long as they like.
    func recognizeAndCopyText(
        from image: NSImage,
        lacksPermission: Bool = false,
        pasteboard: NSPasteboard = .general,
        limit: TimeInterval = BackgroundReader.limit,
        read: @escaping (_ image: CGImage, _ scale: CGFloat) throws -> VisionReader.Result = VisionReader.read
    ) {
        guard !BackgroundReader.shared.isStuck else {
            HUDToast.show(Self.stuckMessage, duration: 4)
            return
        }
        guard let cgImage = image.cgImage(forProposedRect: nil, context: nil, hints: nil) else {
            HUDToast.show("OCR failed to read image")
            return
        }
        // A very narrow or low selection has more points than it should (see `pointSize`), but only in that direction
        let scale = max(CGFloat(cgImage.width) / max(image.size.width, 1), CGFloat(cgImage.height) / max(image.size.height, 1))

        // Usually takes 0.1 s, or a few seconds for a whole screen. But it can take up to a minute if macOS has to prepare
        // its models first (see `TextRecognitionWarmUp`)
        let reading = HUDToast.begin("Reading text…")
        BackgroundReader.shared.read(at: .userInitiated, limit: limit) { () -> (text: String?, message: String, duration: TimeInterval) in
            do {
                if let content = VisionReader.clipboardContent(for: try read(cgImage, scale)) {
                    return (content.text, content.message, 1.5)
                }
                return lacksPermission ? (nil, ScreenRulerOverlay.permissionHint, 3) : (nil, "No text or code found in selection", 1.5)
            } catch {
                return (nil, "OCR error: \(error.localizedDescription)", 1.5)
            }
        } completion: { outcome in
            self.lastExtraction = Date()
            guard let outcome else {
                reading.end(with: Self.stuckMessage, duration: 4)
                return
            }
            if let text = outcome.text {
                pasteboard.clearContents()
                pasteboard.setString(text, forType: .string)
            }
            reading.end(with: outcome.message, duration: outcome.duration)
        }
    }
}
