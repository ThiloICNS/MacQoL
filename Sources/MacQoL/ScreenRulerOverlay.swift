import Cocoa

extension ScreenRulerOverlay {
    /// RGBA8 copy of the screen snapshot for fast pixel reads (row 0 = top of the screen).
    struct PixelBuffer {
        let width: Int
        let height: Int
        private let bytes: [UInt8]

        init?(cgImage: CGImage) {
            let w = cgImage.width
            let h = cgImage.height
            guard w > 0, h > 0 else { return nil }
            var data = [UInt8](repeating: 0, count: w * h * 4)
            let ok = data.withUnsafeMutableBytes { buffer -> Bool in
                guard let ctx = CGContext(
                    data: buffer.baseAddress,
                    width: w,
                    height: h,
                    bitsPerComponent: 8,
                    bytesPerRow: w * 4,
                    space: CGColorSpaceCreateDeviceRGB(),
                    bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
                ) else {
                    return false
                }
                ctx.draw(cgImage, in: CGRect(x: 0, y: 0, width: w, height: h))
                return true
            }
            guard ok else { return nil }
            width = w
            height = h
            bytes = data
        }

        /// Sum of absolute RGB differences between two pixels.
        @inline(__always)
        func difference(_ x1: Int, _ y1: Int, _ x2: Int, _ y2: Int) -> Int {
            let a = (y1 * width + x1) * 4
            let b = (y2 * width + x2) * 4
            return abs(Int(bytes[a]) - Int(bytes[b]))
                + abs(Int(bytes[a + 1]) - Int(bytes[b + 1]))
                + abs(Int(bytes[a + 2]) - Int(bytes[b + 2]))
        }
    }

    /// A measurement: the size in points as shown, and the exact size in screen pixels, which ⌥-click copies.
    /// (101 px on a 2× screen is 50.5 pt: rounding to points first and scaling back would give 102 px.)
    struct Reading: Equatable {
        let widthPt: CGFloat
        let heightPt: CGFloat
        let widthPx: Int
        let heightPx: Int

        private var roundedPoints: (width: Int, height: Int) {
            (max(1, Int(widthPt.rounded())), max(1, Int(heightPt.rounded())))
        }

        /// The label next to the cursor.
        var label: String {
            let pt = roundedPoints
            return "\(pt.width) × \(pt.height) pt  (\(widthPx) × \(heightPx) px)"
        }

        /// What a click copies: points, or with ⌥ the measured pixels.
        func clipboardText(usePixels: Bool) -> String {
            if usePixels {
                return "\(widthPx) × \(heightPx) px"
            }
            let pt = roundedPoints
            return "\(pt.width) × \(pt.height) pt"
        }
    }

    /// The edges found around a point (view coordinates) and the reading between them.
    struct EdgeSpan {
        let left: CGFloat
        let right: CGFloat
        let bottom: CGFloat
        let top: CGFloat
        let reading: Reading
    }

    /// Walks out from `viewPt` along its row and column until the color differs from the pixel under it by
    /// `threshold`. The view shows the whole snapshot, so view points map linearly to snapshot pixels.
    static func edgeSpan(in px: PixelBuffer, viewSize: CGSize, at viewPt: NSPoint, threshold: Int = 36) -> EdgeSpan? {
        guard viewSize.width > 0, viewSize.height > 0 else { return nil }
        let pxW = px.width
        let pxH = px.height
        let x = min(max(viewPt.x, 0), viewSize.width)
        let y = min(max(viewPt.y, 0), viewSize.height)
        let cx = max(0, min(pxW - 1, Int((x / viewSize.width) * CGFloat(pxW))))
        // Pixel row 0 is the top; view y = 0 is the bottom
        let cy = max(0, min(pxH - 1, Int(((viewSize.height - y) / viewSize.height) * CGFloat(pxH))))

        var leftPx = cx
        while leftPx > 0, px.difference(cx, cy, leftPx - 1, cy) < threshold { leftPx -= 1 }
        var rightPx = cx
        while rightPx < pxW - 1, px.difference(cx, cy, rightPx + 1, cy) < threshold { rightPx += 1 }
        var topPx = cy
        while topPx > 0, px.difference(cx, cy, cx, topPx - 1) < threshold { topPx -= 1 }
        var bottomPx = cy
        while bottomPx < pxH - 1, px.difference(cx, cy, cx, bottomPx + 1) < threshold { bottomPx += 1 }

        let ptPerPxX = viewSize.width / CGFloat(pxW)
        let ptPerPxY = viewSize.height / CGFloat(pxH)
        let widthPx = rightPx - leftPx + 1
        let heightPx = bottomPx - topPx + 1

        return EdgeSpan(
            left: CGFloat(leftPx) * ptPerPxX,
            right: CGFloat(rightPx + 1) * ptPerPxX,
            bottom: viewSize.height - CGFloat(bottomPx + 1) * ptPerPxY,
            top: viewSize.height - CGFloat(topPx) * ptPerPxY,
            reading: Reading(
                widthPt: CGFloat(widthPx) * ptPerPxX,
                heightPt: CGFloat(heightPx) * ptPerPxY,
                widthPx: widthPx,
                heightPx: heightPx
            )
        )
    }

    /// A dragged rectangle (view points), converted with the snapshot's own pixels per point.
    static func dragReading(
        from start: NSPoint,
        to end: NSPoint,
        viewSize: CGSize,
        pixels: PixelBuffer?,
        fallbackScale: CGFloat
    ) -> Reading {
        let widthPt = abs(end.x - start.x)
        let heightPt = abs(end.y - start.y)
        var pxPerPtX = fallbackScale
        var pxPerPtY = fallbackScale
        if let pixels, viewSize.width > 0, viewSize.height > 0 {
            pxPerPtX = CGFloat(pixels.width) / viewSize.width
            pxPerPtY = CGFloat(pixels.height) / viewSize.height
        }
        return Reading(
            widthPt: widthPt,
            heightPt: heightPt,
            widthPx: max(1, Int((widthPt * pxPerPtX).rounded())),
            heightPx: max(1, Int((heightPt * pxPerPtY).rounded()))
        )
    }
}

/// Borderless panels can't become key by default, so ⎋ would never arrive.
private final class RulerPanel: NSPanel {
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }
}

/// Transparent drawing layer on top of the frozen screenshot (which sits in an NSImageView below, so a
/// mouse move only redraws the measurement lines, not the whole screen).
final class RulerCanvasView: NSView {
    var pixels: ScreenRulerOverlay.PixelBuffer?
    /// Pixels per point when there's no snapshot to take it from.
    var scaleFactor: CGFloat = 2.0

    var onFinishMeasurement: ((_ reading: ScreenRulerOverlay.Reading, _ usePixels: Bool) -> Void)?
    var onCancel: (() -> Void)?

    private var hoverPoint: NSPoint?
    private var hoverSpan: ScreenRulerOverlay.EdgeSpan?
    private var dragStart: NSPoint?
    private var dragCurrent: NSPoint?
    private var trackingArea: NSTrackingArea?

    override var acceptsFirstResponder: Bool { true }
    override var isOpaque: Bool { false }

    override func resetCursorRects() {
        addCursorRect(bounds, cursor: .crosshair)
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let existing = trackingArea {
            removeTrackingArea(existing)
        }
        let area = NSTrackingArea(
            rect: bounds,
            options: [.mouseMoved, .activeAlways, .inVisibleRect],
            owner: self,
            userInfo: nil
        )
        addTrackingArea(area)
        trackingArea = area
    }

    override func keyDown(with event: NSEvent) {
        if event.keyCode == 53 { // Escape
            onCancel?()
        }
    }

    override func rightMouseDown(with event: NSEvent) {
        onCancel?()
    }

    override func mouseMoved(with event: NSEvent) {
        let pt = convert(event.locationInWindow, from: nil)
        hoverPoint = pt
        hoverSpan = raycastEdges(at: pt)
        needsDisplay = true
    }

    override func mouseDown(with event: NSEvent) {
        let pt = convert(event.locationInWindow, from: nil)
        dragStart = pt
        dragCurrent = pt
        hoverPoint = pt
        needsDisplay = true
    }

    override func mouseDragged(with event: NSEvent) {
        let pt = convert(event.locationInWindow, from: nil)
        dragCurrent = pt
        hoverPoint = pt
        needsDisplay = true
    }

    override func mouseUp(with event: NSEvent) {
        let pt = convert(event.locationInWindow, from: nil)
        let usePixels = event.modifierFlags.contains(.option)

        if let start = dragStart, hypot(pt.x - start.x, pt.y - start.y) >= 4 {
            onFinishMeasurement?(dragReading(from: start, to: pt), usePixels)
        } else if let span = raycastEdges(at: pt) {
            onFinishMeasurement?(span.reading, usePixels)
        } else {
            onCancel?()
        }
    }

    // MARK: - Smart Contrast Edge Raycast

    private func raycastEdges(at viewPt: NSPoint) -> ScreenRulerOverlay.EdgeSpan? {
        guard let pixels else { return nil }
        return ScreenRulerOverlay.edgeSpan(in: pixels, viewSize: bounds.size, at: viewPt)
    }

    private func dragReading(from start: NSPoint, to end: NSPoint) -> ScreenRulerOverlay.Reading {
        ScreenRulerOverlay.dragReading(from: start, to: end, viewSize: bounds.size, pixels: pixels, fallbackScale: scaleFactor)
    }

    // MARK: - Drawing

    override func draw(_ dirtyRect: NSRect) {
        let accent = NSColor.systemCyan
        var labelText: String?
        var anchorPoint: NSPoint?

        if let s = dragStart, let c = dragCurrent, hypot(c.x - s.x, c.y - s.y) >= 4 {
            let rect = NSRect(
                x: min(s.x, c.x),
                y: min(s.y, c.y),
                width: abs(c.x - s.x),
                height: abs(c.y - s.y)
            )
            accent.withAlphaComponent(0.16).setFill()
            rect.fill()

            let path = NSBezierPath(rect: rect)
            path.lineWidth = 1.5
            accent.setStroke()
            path.stroke()

            labelText = dragReading(from: s, to: c).label
            anchorPoint = c
        } else if let pt = hoverPoint, let span = hoverSpan {
            accent.setStroke()

            let hLine = NSBezierPath()
            hLine.lineWidth = 1.5
            hLine.move(to: NSPoint(x: span.left, y: pt.y))
            hLine.line(to: NSPoint(x: span.right, y: pt.y))
            hLine.move(to: NSPoint(x: span.left, y: pt.y - 5))
            hLine.line(to: NSPoint(x: span.left, y: pt.y + 5))
            hLine.move(to: NSPoint(x: span.right, y: pt.y - 5))
            hLine.line(to: NSPoint(x: span.right, y: pt.y + 5))
            hLine.stroke()

            let vLine = NSBezierPath()
            vLine.lineWidth = 1.5
            vLine.move(to: NSPoint(x: pt.x, y: span.bottom))
            vLine.line(to: NSPoint(x: pt.x, y: span.top))
            vLine.move(to: NSPoint(x: pt.x - 5, y: span.bottom))
            vLine.line(to: NSPoint(x: pt.x + 5, y: span.bottom))
            vLine.move(to: NSPoint(x: pt.x - 5, y: span.top))
            vLine.line(to: NSPoint(x: pt.x + 5, y: span.top))
            vLine.stroke()

            labelText = span.reading.label
            anchorPoint = pt
        }

        if let text = labelText, let pt = anchorPoint {
            drawHUDPill(text: text, near: pt)
        }
    }

    private func drawHUDPill(text: String, near pt: NSPoint) {
        let attrs: [NSAttributedString.Key: Any] = [
            .font: NSFont.monospacedDigitSystemFont(ofSize: 12, weight: .semibold),
            .foregroundColor: NSColor.white
        ]
        let size = (text as NSString).size(withAttributes: attrs)
        let padX: CGFloat = 10
        let padY: CGFloat = 5
        let pillW = size.width + padX * 2
        let pillH = size.height + padY * 2

        var x = pt.x + 16
        var y = pt.y - pillH - 14
        if x + pillW > bounds.maxX - 8 { x = pt.x - pillW - 16 }
        if y < bounds.minY + 8 { y = pt.y + 16 }

        let pillRect = NSRect(x: x, y: y, width: pillW, height: pillH)
        let bg = NSBezierPath(roundedRect: pillRect, xRadius: 7, yRadius: 7)
        NSColor(calibratedWhite: 0.08, alpha: 0.88).setFill()
        bg.fill()
        NSColor(calibratedWhite: 1.0, alpha: 0.2).setStroke()
        bg.lineWidth = 1
        bg.stroke()

        (text as NSString).draw(at: NSPoint(x: x + padX, y: y + padY), withAttributes: attrs)
    }
}

/// Interactive screen ruler (⌃⌥M): hover to measure contrast edges or drag a box; click/release copies the size.
final class ScreenRulerOverlay {
    static let shared = ScreenRulerOverlay()

    /// `screencapture` gets this long. A hung capture would otherwise keep `isStarting` set, and with it
    /// MacQoL's own click features off (EventManager skips them while measuring).
    private static let captureTimeout: TimeInterval = 5
    private static let permissionHint = "Allow MacQoL in Privacy & Security → Screen Recording"

    private var panel: RulerPanel?
    private var isStarting = false
    private var cursorPushed = false
    private var resignObserver: NSObjectProtocol?
    /// Strong on purpose: NSWorkspace doesn't keep the instance alive, so a weak reference was already gone
    /// when the ruler closed. Cleared after use.
    private var previousApp: NSRunningApplication?
    /// Screen Recording looked off when this measurement started: say so once the overlay is gone.
    private var permissionHintPending = false

    var isMeasuring: Bool {
        panel != nil || isStarting
    }

    private init() {}

    func start() {
        DispatchQueue.main.async {
            if self.panel != nil {
                self.close()
                return
            }
            guard !self.isStarting else { return }

            let mouse = NSEvent.mouseLocation
            guard let screen = NSScreen.screens.first(where: { NSMouseInRect(mouse, $0.frame, false) }) ?? NSScreen.main else {
                return
            }
            self.isStarting = true

            let screenAppKitFrame = screen.frame
            let screenQuartzRect = AccessibilityHelper.appKitToQuartz(screenAppKitFrame)
            let scale = screen.backingScaleFactor
            self.previousApp = NSApp.isActive ? nil : NSWorkspace.shared.frontmostApplication

            let tempURL = FileManager.default.temporaryDirectory
                .appendingPathComponent("macqol_ruler_\(UUID().uuidString).png")

            DispatchQueue.global(qos: .userInitiated).async {
                // Only a warning: the check can be wrong (it may stay false until MacQoL restarts after access
                // was granted), and a capture that works must not be blocked
                let mayLackPermission = !CGPreflightScreenCaptureAccess()
                let outcome = Self.captureScreen(quartzRect: screenQuartzRect, to: tempURL)
                var image: NSImage?
                var pixels: PixelBuffer?
                if case .captured(let rep) = outcome, let cg = rep.cgImage {
                    let img = NSImage(size: screenAppKitFrame.size)
                    img.addRepresentation(rep)
                    image = img
                    pixels = PixelBuffer(cgImage: cg)
                }

                DispatchQueue.main.async {
                    self.isStarting = false
                    guard let image, let pixels else {
                        self.previousApp = nil
                        if case .timedOut = outcome {
                            HUDToast.show("Screen Ruler: the screen capture timed out")
                        } else {
                            HUDToast.show(mayLackPermission ? Self.permissionHint : "Screen Ruler couldn't capture the screen")
                        }
                        return
                    }
                    // Not shown now: a toast sits beneath the overlay (and one shown before capturing would have
                    // been frozen into the snapshot), so the hint follows when the overlay closes
                    self.permissionHintPending = mayLackPermission
                    self.presentOverlay(on: screenAppKitFrame, image: image, pixels: pixels, scale: scale)
                }
            }
        }
    }

    private enum CaptureOutcome {
        case captured(NSBitmapImageRep)
        case failed
        case timedOut
    }

    /// Blocking, so call it off the main thread: `screencapture` of `quartzRect`, stopped after `captureTimeout`.
    private static func captureScreen(quartzRect: CGRect, to tempURL: URL) -> CaptureOutcome {
        defer { try? FileManager.default.removeItem(at: tempURL) }
        let rectArg = "\(Int(quartzRect.minX)),\(Int(quartzRect.minY)),\(Int(quartzRect.width)),\(Int(quartzRect.height))"
        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: "/usr/sbin/screencapture")
        proc.arguments = ["-x", "-R", rectArg, tempURL.path]
        let exited = DispatchSemaphore(value: 0)
        proc.terminationHandler = { _ in exited.signal() }

        do {
            try proc.run()
        } catch {
            return .failed
        }
        if exited.wait(timeout: .now() + captureTimeout) == .timedOut {
            proc.terminate()
            if exited.wait(timeout: .now() + 1) == .timedOut {
                kill(proc.processIdentifier, SIGKILL)
                _ = exited.wait(timeout: .now() + 1)
            }
            return .timedOut
        }

        guard proc.terminationStatus == 0,
              let data = try? Data(contentsOf: tempURL),
              let rep = NSBitmapImageRep(data: data) else {
            return .failed
        }
        return .captured(rep)
    }

    private func presentOverlay(on frame: CGRect, image: NSImage, pixels: PixelBuffer, scale: CGFloat) {
        let win = RulerPanel(
            contentRect: frame,
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        win.level = .screenSaver
        win.isOpaque = true
        win.hasShadow = false
        win.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        win.acceptsMouseMovedEvents = true

        let bounds = NSRect(origin: .zero, size: frame.size)
        let root = NSView(frame: bounds)

        let imageView = NSImageView(frame: bounds)
        imageView.image = image
        imageView.imageScaling = .scaleAxesIndependently
        imageView.autoresizingMask = [.width, .height]
        root.addSubview(imageView)

        let canvas = RulerCanvasView(frame: bounds)
        canvas.pixels = pixels
        canvas.scaleFactor = scale
        canvas.autoresizingMask = [.width, .height]
        canvas.onFinishMeasurement = { [weak self] reading, usePixels in
            self?.finishMeasurement(copying: reading.clipboardText(usePixels: usePixels))
        }
        canvas.onCancel = { [weak self] in
            self?.close()
        }
        root.addSubview(canvas)

        win.contentView = root
        panel = win

        NSApp.activate(ignoringOtherApps: true)
        win.makeKeyAndOrderFront(nil)
        win.orderFrontRegardless()
        win.makeFirstResponder(canvas)
        NSCursor.crosshair.push()
        cursorPushed = true

        // ⌘Tab, a Space switch or any other app taking over must never leave a frozen screenshot on top
        resignObserver = NotificationCenter.default.addObserver(
            forName: NSApplication.didResignActiveNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            // Another app has focus now: don't pull the previous one in front of it
            self?.close(handingBackFocus: false)
        }
    }

    private func finishMeasurement(copying text: String) {
        let pb = NSPasteboard.general
        pb.clearContents()
        pb.setString(text, forType: .string)
        let showPermissionHint = permissionHintPending
        permissionHintPending = false
        close()
        HUDToast.show("✓ Copied \(text)")
        if showPermissionHint {
            // After the confirmation, which a second toast would otherwise replace at once
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.7) {
                HUDToast.show(Self.permissionHint, duration: 3)
            }
        }
    }

    func close() {
        close(handingBackFocus: true)
    }

    private func close(handingBackFocus: Bool) {
        guard let win = panel else { return }
        // Decided before the overlay goes: focus is only handed back while MacQoL still has it
        let hasFocus = win.isKeyWindow || NSApp.isActive
        panel = nil
        if let observer = resignObserver {
            NotificationCenter.default.removeObserver(observer)
            resignObserver = nil
        }
        if cursorPushed {
            NSCursor.pop()
            cursorPushed = false
        }
        win.orderOut(nil)
        let app = previousApp
        previousApp = nil
        if handingBackFocus, hasFocus, let app, app != NSRunningApplication.current {
            app.activate()
        }
        if permissionHintPending {
            permissionHintPending = false
            HUDToast.show(Self.permissionHint, duration: 3)
        }
    }
}
