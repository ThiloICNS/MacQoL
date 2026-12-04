import Cocoa

/// RGBA8 copy of the screen snapshot for fast pixel reads (row 0 = top of the screen).
private struct PixelBuffer {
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

/// Borderless panels can't become key by default, so ⎋ would never arrive.
private final class RulerPanel: NSPanel {
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }
}

/// Transparent drawing layer on top of the frozen screenshot (which sits in an NSImageView below, so a
/// mouse move only redraws the measurement lines, not the whole screen).
private final class RulerCanvasView: NSView {
    var pixels: PixelBuffer?
    var scaleFactor: CGFloat = 2.0

    var onFinishMeasurement: ((_ widthPt: Int, _ heightPt: Int, _ usePixels: Bool) -> Void)?
    var onCancel: (() -> Void)?

    private struct EdgeSpan {
        let left: CGFloat
        let right: CGFloat
        let bottom: CGFloat
        let top: CGFloat
    }

    private var hoverPoint: NSPoint?
    private var hoverSpan: EdgeSpan?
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
            let w = Int(abs(pt.x - start.x).rounded())
            let h = Int(abs(pt.y - start.y).rounded())
            onFinishMeasurement?(max(1, w), max(1, h), usePixels)
        } else if let edges = raycastEdges(at: pt) {
            let w = Int((edges.right - edges.left).rounded())
            let h = Int((edges.top - edges.bottom).rounded())
            onFinishMeasurement?(max(1, w), max(1, h), usePixels)
        } else {
            onCancel?()
        }
    }

    // MARK: - Smart Contrast Edge Raycast

    private func raycastEdges(at viewPt: NSPoint) -> EdgeSpan? {
        guard let px = pixels, bounds.width > 0, bounds.height > 0 else { return nil }
        let pxW = px.width
        let pxH = px.height
        let cx = max(0, min(pxW - 1, Int((viewPt.x / bounds.width) * CGFloat(pxW))))
        // Pixel row 0 is the top; view y = 0 is the bottom
        let cy = max(0, min(pxH - 1, Int(((bounds.height - viewPt.y) / bounds.height) * CGFloat(pxH))))
        let threshold = 36

        var leftPx = cx
        while leftPx > 0, px.difference(cx, cy, leftPx - 1, cy) < threshold { leftPx -= 1 }
        var rightPx = cx
        while rightPx < pxW - 1, px.difference(cx, cy, rightPx + 1, cy) < threshold { rightPx += 1 }
        var topPx = cy
        while topPx > 0, px.difference(cx, cy, cx, topPx - 1) < threshold { topPx -= 1 }
        var bottomPx = cy
        while bottomPx < pxH - 1, px.difference(cx, cy, cx, bottomPx + 1) < threshold { bottomPx += 1 }

        let toPtX = bounds.width / CGFloat(pxW)
        let toPtY = bounds.height / CGFloat(pxH)

        return EdgeSpan(
            left: CGFloat(leftPx) * toPtX,
            right: CGFloat(rightPx + 1) * toPtX,
            bottom: bounds.height - CGFloat(bottomPx + 1) * toPtY,
            top: bounds.height - CGFloat(topPx) * toPtY
        )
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

            labelText = label(widthPt: rect.width, heightPt: rect.height)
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

            labelText = label(widthPt: span.right - span.left, heightPt: span.top - span.bottom)
            anchorPoint = pt
        }

        if let text = labelText, let pt = anchorPoint {
            drawHUDPill(text: text, near: pt)
        }
    }

    private func label(widthPt: CGFloat, heightPt: CGFloat) -> String {
        let wPt = Int(widthPt.rounded())
        let hPt = Int(heightPt.rounded())
        let wPx = Int((widthPt * scaleFactor).rounded())
        let hPx = Int((heightPt * scaleFactor).rounded())
        return "\(wPt) × \(hPt) pt  (\(wPx) × \(hPx) px)"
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

/// Interactive screen ruler (⇧⌘7): hover to measure contrast edges or drag a box; click/release copies the size.
final class ScreenRulerOverlay {
    static let shared = ScreenRulerOverlay()

    private var panel: RulerPanel?
    private var isStarting = false
    private var cursorPushed = false
    private var resignObserver: NSObjectProtocol?
    private weak var previousApp: NSRunningApplication?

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
                defer { try? FileManager.default.removeItem(at: tempURL) }
                let rectArg = "\(Int(screenQuartzRect.minX)),\(Int(screenQuartzRect.minY)),\(Int(screenQuartzRect.width)),\(Int(screenQuartzRect.height))"
                let proc = Process()
                proc.executableURL = URL(fileURLWithPath: "/usr/sbin/screencapture")
                proc.arguments = ["-x", "-R", rectArg, tempURL.path]

                var image: NSImage?
                var pixels: PixelBuffer?
                if (try? proc.run()) != nil {
                    proc.waitUntilExit()
                    if proc.terminationStatus == 0,
                       let data = try? Data(contentsOf: tempURL),
                       let rep = NSBitmapImageRep(data: data),
                       let cg = rep.cgImage {
                        let img = NSImage(size: screenAppKitFrame.size)
                        img.addRepresentation(rep)
                        image = img
                        pixels = PixelBuffer(cgImage: cg)
                    }
                }

                DispatchQueue.main.async {
                    self.isStarting = false
                    guard let image, let pixels else {
                        HUDToast.show("Screen Ruler needs Screen Recording permission")
                        return
                    }
                    self.presentOverlay(on: screenAppKitFrame, image: image, pixels: pixels, scale: scale)
                }
            }
        }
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
        canvas.onFinishMeasurement = { [weak self] wPt, hPt, usePixels in
            let text: String
            if usePixels {
                let wPx = Int((CGFloat(wPt) * scale).rounded())
                let hPx = Int((CGFloat(hPt) * scale).rounded())
                text = "\(wPx) × \(hPx) px"
            } else {
                text = "\(wPt) × \(hPt) pt"
            }
            let pb = NSPasteboard.general
            pb.clearContents()
            pb.setString(text, forType: .string)
            self?.close()
            HUDToast.show("✓ Copied \(text)")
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
            self?.close()
        }
    }

    func close() {
        guard let win = panel else { return }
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
        if let app = previousApp, app != NSRunningApplication.current {
            app.activate()
        }
        previousApp = nil
    }
}
