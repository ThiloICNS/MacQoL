import Cocoa
import Vision

final class ScreenToolsManager {
    static let shared = ScreenToolsManager()

    private(set) var isCapturing = false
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
        runInteractiveCapture { [weak self] image, _, _ in
            guard let self, let image else { return }
            self.recognizeAndCopyText(from: image)
        }
    }

    // MARK: - 2. Pin Screenshot (⌘⇧6)

    func captureAndPin() {
        runInteractiveCapture { [weak self] image, pointSize, selectionOrigin in
            guard let self, let image, let pointSize else { return }
            let pin = PinnedScreenshotWindow(
                image: image,
                initialAppKitOrigin: selectionOrigin,
                pointSize: pointSize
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

    /// Runs `screencapture -i` and calls `completion` exactly once, on the main thread.
    /// Every exit path (cancel, launch failure, unreadable file) clears `isCapturing` there too,
    /// so the state the event tap reads is only ever touched on the main thread.
    private func runInteractiveCapture(completion: @escaping (NSImage?, CGSize?, CGPoint?) -> Void) {
        guard !isCapturing else { return }
        isCapturing = true
        captureStartAppKit = nil
        captureEndAppKit = nil

        let tempURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("macqol_capture_\(UUID().uuidString).png")

        DispatchQueue.global(qos: .userInitiated).async {
            // Process, file I/O and decoding stay off the main thread
            let rep = Self.captureSelection(to: tempURL)

            DispatchQueue.main.async {
                let startPt = self.captureStartAppKit
                let endPt = self.captureEndAppKit
                self.isCapturing = false

                guard let rep else {
                    completion(nil, nil, nil)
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

                let image = NSImage(size: pointSize)
                image.addRepresentation(rep)

                // If user dragged a rectangle, place the pin at the exact bottom-left of their drag rect
                var origin: CGPoint?
                if let s = startPt, let e = endPt, hypot(e.x - s.x, e.y - s.y) > 20 {
                    origin = CGPoint(x: min(s.x, e.x), y: min(s.y, e.y))
                }

                completion(image, pointSize, origin)
            }
        }
    }

    /// Blocking: runs the interactive capture and returns the decoded selection, or nil if it was
    /// cancelled or failed.
    private static func captureSelection(to tempURL: URL) -> NSBitmapImageRep? {
        defer { try? FileManager.default.removeItem(at: tempURL) }

        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: "/usr/sbin/screencapture")
        // -i: interactive selection, -x: silent, -o: omit window shadow
        proc.arguments = ["-i", "-x", "-o", tempURL.path]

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

    func recognizeAndCopyText(from image: NSImage) {
        guard let cgImage = image.cgImage(forProposedRect: nil, context: nil, hints: nil) else {
            HUDToast.show("OCR failed to read image")
            return
        }

        DispatchQueue.global(qos: .userInitiated).async {
            let request = VNRecognizeTextRequest()
            request.recognitionLevel = .accurate
            request.usesLanguageCorrection = true
            request.automaticallyDetectsLanguage = true

            let handler = VNImageRequestHandler(cgImage: cgImage, options: [:])
            do {
                try handler.perform([request])
            } catch {
                HUDToast.show("OCR error: \(error.localizedDescription)")
                return
            }

            let observations = request.results ?? []
            // Sort top-to-bottom (Vision normalized Y has 0 at bottom, 1 at top), then left-to-right
            let sorted = observations.sorted { a, b in
                let yDiff = abs(a.boundingBox.midY - b.boundingBox.midY)
                if yDiff > 0.018 {
                    return a.boundingBox.midY > b.boundingBox.midY
                }
                return a.boundingBox.minX < b.boundingBox.minX
            }

            let lines = sorted.compactMap { $0.topCandidates(1).first?.string }
            let fullText = lines.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)

            guard !fullText.isEmpty else {
                HUDToast.show("No text found in selection")
                return
            }

            DispatchQueue.main.async {
                let pb = NSPasteboard.general
                pb.clearContents()
                pb.setString(fullText, forType: .string)
                let count = lines.count
                HUDToast.show("✓ Copied \(count) \(count == 1 ? "line" : "lines") (OCR)")
            }
        }
    }
}
