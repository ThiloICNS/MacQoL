import Cocoa
import CoreMedia
import ScreenCaptureKit

/// Pins whose edges are pulled: how far they go, what they show meanwhile and at the end, and whether anything jumps. The
/// window is a stand-in with a made-up page. Captures and scrolls nothing real, and leaves the mouse and the clipboard alone.
func testLongPins() {
    testPullGeometry()

    // A window of 700×500 points at 2x, with a tool bar and a field to type in. The pin shows 400×250 points of it
    let page = Canvas.page(width: 1400, height: 6000, seed: 11, hasGaps: false)
    let scene = Scene(page: page, overlays: [Overlay(CGRect(x: 0, y: 0, width: 1400, height: 80), .bar(1400, 80, "Tools")),
                                             Overlay(CGRect(x: 0, y: 900, width: 1400, height: 100), .bar(1400, 100, "Write a message"))], height: 1000)
    let part = CGRect(x: 200, y: 100, width: 400, height: 250)

    var live: [StandInFeed] = []
    func newPin(_ window: StandInWindow, _ part: CGRect? = part, size: CGSize? = nil, placement: CGRect? = nil, picture: CGImage? = nil) -> (pin: PinnedScreenshotWindow, panel: NSPanel) {
        let before = Set(NSApp.windows.map(ObjectIdentifier.init)), size = size ?? part?.size ?? CGSize(width: 400, height: 250)
        let image = NSImage(size: size), rep = NSBitmapImageRep(cgImage: picture ?? part.map { window.shown($0) } ?? Canvas.page(width: Int(size.width * 2), height: Int(size.height * 2), seed: 4).image)
        rep.size = size
        image.addRepresentation(rep)
        let source = part.map { PinSource(windowID: 7, part: $0, placement: placement ?? CGRect(origin: .zero, size: size)) }
        let pin = PinnedScreenshotWindow(image: image, initialAppKitOrigin: NSWindow.offScreen, pointSize: size, source: source, makeFeed: { window.live.append($0); live.append(StandInFeed()); return live.last }, longPins: window.system)
        pin.pasteboard = NSPasteboard(name: NSPasteboard.Name("MacQoLTests-\(UUID().uuidString)"))
        pin.show()
        let panel = NSApp.windows.first { !before.contains(ObjectIdentifier($0)) && $0.contentView?.menu != nil } as! NSPanel
        window.follow(pin, panel)
        return (pin, panel)
    }
    func label() -> String { (NSApp.windows.first { $0.isVisible && $0.frame.height == PullLabel.height && $0.contentView is NSVisualEffectView }?.contentView?.subviews.compactMap { $0 as? NSTextField }.first?.stringValue) ?? "none" }
    func item(_ panel: NSPanel, _ title: String) -> NSMenuItem? { panel.contentView!.menu!.items.first { $0.title == title } }
    func longView(_ panel: NSPanel) -> LongPictureView? { panel.contentView!.subviews.compactMap { $0 as? LongPictureView }.first }
    func pixels(_ image: NSImage) -> Canvas { Canvas((image.representations[0] as! NSBitmapImageRep).cgImage!) }
    func wait(_ seconds: TimeInterval, until isDone: () -> Bool) { let end = Date().addingTimeInterval(seconds); while !isDone(), Date() < end { spin(0.01) } }
    func event(_ type: NSEvent.EventType, in panel: NSPanel, at point: NSPoint = .zero, clicks: Int = 1) -> NSEvent {
        NSEvent.mouseEvent(with: type, location: point, modifierFlags: [], timestamp: 0, windowNumber: panel.windowNumber, context: nil, eventNumber: 0, clickCount: clicks, pressure: 1)!
    }
    func wheel(_ flags: CGEventFlags, _ lines: Int32, _ units: CGScrollEventUnit = .line) -> NSEvent {
        let event = CGEvent(scrollWheelEvent2Source: nil, units: units, wheelCount: 1, wheel1: lines, wheel2: 0, wheel3: 0)!
        event.flags = flags
        return NSEvent(cgEvent: event)!
    }
    /// Whether the pin's picture is exactly these rows and columns of the page, or of what the window showed at first.
    func shows(_ pin: PinnedScreenshotWindow, _ page: Canvas = page, rows: Range<Int>, columns: Range<Int> = 400..<1200, allowing: Int = 0) -> (Bool, String) {
        let picture = pixels(pin.image), truth = page.cropped(columns, rows.clamped(to: 0..<page.height))
        let wrong = picture.rowsDiffering(from: truth, columns: 0..<(truth.width - 40))
        let isRight = picture.width == truth.width && picture.height == truth.height && wrong.count <= allowing
        if !isRight, picture.width == truth.width { savePicture(picture.besides(truth, around: wrong.first ?? 0), "wrong-long-pin") }
        return (isRight, "\(picture.width)×\(picture.height), wanted \(truth.width)×\(truth.height), \(wrong.count) rows wrong\(wrong.first.map { " from \($0) on" } ?? "")")
    }
    /// Its first and last row of the page.
    func rows(_ pin: PinnedScreenshotWindow) -> Range<Int> { let area = pin.area; return Int((area.minY * 2).rounded())..<Int((area.maxY * 2).rounded()) }
    let first = scene.picture(at: 0, 1)

    /// Takes these edges, moves the mouse there as a hand does, holds it until something's done, and lets go. Watches the
    /// pin all the time, and what changes when it's let go.
    @discardableResult
    func pull(_ pin: PinnedScreenshotWindow, _ panel: NSPanel, _ edges: PinEdges, in window: StandInWindow, from start: CGPoint, to end: CGPoint, for time: TimeInterval = 8, until isDone: () -> Bool = { true }) -> Watch {
        let watch = Watch(pin, edges, window)
        window.putMouse(at: start)
        window.isMouseDown = true
        pin.startPulling(edges)
        spin(0.02)
        for step in 1...15 {
            let part = CGFloat(step) / 15
            window.putMouse(at: CGPoint(x: start.x + (end.x - start.x) * part, y: start.y + (end.y - start.y) * part))
            spin(0.01)
        }
        spin(0.06)
        wait(time, until: isDone)
        window.isMouseDown = false
        wait(6) { !pin.isPulled }
        watch.end(panel)
        spin(0.08)
        window.onTick = nil
        return watch
    }

    // MARK: Within the window
    var window = StandInWindow(scene)
    var (pin, panel) = newPin(window)
    let grips = panel.contentView!.subviews.compactMap { $0 as? PinGrips }.first!
    check("the edges and corners of a pin can be pulled", pin.edges(at: NSPoint(x: 200, y: 2)) == .bottom && pin.edges(at: NSPoint(x: 200, y: 120)).isEmpty)
    grips.alphaValue = 1
    grips.highlighted = [.bottom, .right]
    spin(0.3)
    savePicture(of: panel, "pin-grips")
    let before = pin.image
    window.putMouse(at: CGPoint(x: 600, y: 350))
    window.isMouseDown = true
    panel.contentView!.mouseDown(with: event(.leftMouseDown, in: panel, at: NSPoint(x: 399, y: 1), clicks: 2))
    window.putMouse(at: CGPoint(x: 601, y: 348))
    spin(0.1)
    check("taken, also twice in a row: isn't closed, and nothing changes yet", pin.isPulled && panel.isVisible && panel.alphaValue == 1 && panel.frame.size == part.size && window.feeds.isEmpty && label() == "none")
    window.isMouseDown = false
    wait(1) { !pin.isPulled }
    check("let go again: just a click", !pin.isPulled && pin.image === before && window.feeds.isEmpty)
    var watch = pull(pin, panel, [.bottom, .right], in: window, from: CGPoint(x: 600, y: 350), to: CGPoint(x: 660, y: 420))
    var (isRight, detail) = shows(pin, first, rows: 200..<840, columns: 400..<1320)
    var from = 0
    check("pulled out: shows that much of the window", isRight && pin.part == CGRect(x: 200, y: 100, width: 460, height: 320) && panel.frame.size == pin.part.size && !pin.isLong, "\(detail), \(pin.part)")
    check("the window shows it meanwhile, without being scrolled", watch.wasSeeThrough && window.posted.isEmpty && window.uncovered.count == 1, "\(window.posted.count) times")
    check("says how large it is", watch.said.contains("460 × 320") && label() == "none", watch.said.last ?? "")
    check("and nothing jumps", watch.isSmooth, watch.detail)
    window.follow(pin, panel)
    let feeds = window.feeds.count
    watch = pull(pin, panel, [.left, .top], in: window, from: CGPoint(x: 200, y: 100), to: CGPoint(x: 250, y: 160))
    (isRight, detail) = shows(pin, first, rows: 320..<840, columns: 500..<1320)
    check("smaller: a part of the same picture, without a new one", isRight && pin.part == CGRect(x: 250, y: 160, width: 410, height: 260) && window.feeds.count == feeds && watch.isSmooth && !watch.wasSeeThrough, "\(detail), \(pin.part), \(watch.detail)")
    window.follow(pin, panel)
    window.jump(to: 3000)
    watch = pull(pin, panel, .left, in: window, from: CGPoint(x: 250, y: 200), to: CGPoint(x: 200, y: 200))
    (isRight, detail) = shows(pin, first, rows: 320..<840, columns: 400..<1320)
    check("larger again, as far as that goes: still the same one, even if the window shows something else", isRight && window.feeds.count == feeds && watch.isSmooth, "\(detail), \(watch.detail)")
    pin.closeSelf()
    window = StandInWindow(scene)
    (pin, panel) = newPin(window)
    panel.setFrameOrigin(NSPoint(x: panel.frame.minX + 9, y: panel.frame.minY - 6))
    panel.contentView!.scrollWheel(with: wheel([], 5, .pixel))
    pull(pin, panel, .right, in: window, from: CGPoint(x: 600, y: 200), to: CGPoint(x: 660, y: 200))
    (isRight, detail) = shows(pin, first, rows: 200..<700, columns: 400..<1320)
    check("moved and zoomed a little by accident: is in its place again, and gets larger", isRight && pin.part == CGRect(x: 200, y: 100, width: 460, height: 250) && panel.frame.size == pin.part.size, "\(detail), \(panel.frame.size)")
    window.follow(pin, panel)
    watch = pull(pin, panel, .bottom, in: window, from: CGPoint(x: 400, y: 350), to: CGPoint(x: 400, y: 400))
    (isRight, detail) = shows(pin, first, rows: 200..<800, columns: 400..<1320)
    check("one edge after the other", isRight && watch.isSmooth, "\(detail), \(watch.detail)")
    pin.closeSelf()

    // MARK: Past the window's end, with room below it
    window = StandInWindow(scene, below: 600)
    (pin, panel) = newPin(window)
    watch = pull(pin, panel, .bottom, in: window, from: CGPoint(x: 400, y: 350), to: CGPoint(x: 400, y: 800)) { isAsLong(pin, 1400) }
    (isRight, detail) = shows(pin, rows: 200..<1600)
    check("pulled past the window's end: the page goes on there, up to the mouse", isRight && !pin.isLong && panel.frame.size == CGSize(width: 400, height: 700), "\(detail), \(panel.frame.size)")
    check("the edge stays at the mouse, and nothing else moves", watch.isSmooth, watch.detail)
    check("the window is scrolled smoothly, not in leaps", !window.posted.isEmpty && window.posted.allSatisfy { abs($0) <= 60 }, "\(window.posted.count) times, at most \(window.posted.map(abs).max() ?? 0) points")
    check("and the mouse is left alone", window.mouseMoves == 0)
    watch = pull(pin, panel, .bottom, in: window, from: CGPoint(x: 400, y: 800), to: CGPoint(x: 400, y: 1000)) { isAsLong(pin, 1800) }
    (isRight, detail) = shows(pin, rows: 200..<2000)
    check("pulled again: goes on from there", isRight && watch.isSmooth, "\(detail), \(watch.detail)")
    watch = pull(pin, panel, .bottom, in: window, from: CGPoint(x: 400, y: 1000), to: CGPoint(x: 400, y: 600))
    (isRight, detail) = shows(pin, rows: 200..<1200)
    check("pulled back in: that's cut off", isRight && watch.isSmooth && panel.frame.height == 500, "\(detail), \(watch.detail)")
    watch = pull(pin, panel, .top, in: window, from: CGPoint(x: 400, y: 100), to: CGPoint(x: 400, y: 150))
    (isRight, detail) = shows(pin, rows: 300..<1200)
    check("the upper edge, too", isRight && watch.isSmooth, "\(detail), \(watch.detail)")
    watch = pull(pin, panel, .left, in: window, from: CGPoint(x: 200, y: 300), to: CGPoint(x: 250, y: 300))
    (isRight, detail) = shows(pin, rows: 300..<1200, columns: 500..<1200)
    check("and the sides", isRight && watch.isSmooth, "\(detail), \(watch.detail)")
    watch = pull(pin, panel, .left, in: window, from: CGPoint(x: 250, y: 300), to: CGPoint(x: 150, y: 300))
    (isRight, detail) = shows(pin, rows: 300..<1200)
    check("what was scrolled can't get wider than it was, and says so", isRight && watch.said.last == "Long pins can't get wider", "\(detail), \(watch.said.last ?? "")")
    pin.closeSelf()
    window = StandInWindow(scene, below: 600)
    (pin, panel) = newPin(window)
    watch = pull(pin, panel, [.bottom, .right], in: window, from: CGPoint(x: 600, y: 350), to: CGPoint(x: 640, y: 700)) { isAsLong(pin, 1200) }
    (isRight, detail) = shows(pin, rows: 200..<1400, columns: 400..<1280)
    check("it's scrolled where the pin was at first", !window.scrolledAt.isEmpty && window.scrolledAt.allSatisfy { $0 == CGPoint(x: 400, y: 225) }, "\(window.scrolledAt.first ?? .zero)")
    check("a corner: longer and wider at once", isRight && watch.isSmooth, "\(detail), \(watch.detail)")
    pin.closeSelf()

    // MARK: At the end of the screen
    // Most windows are as large as the screen. The mouse can't go any further then
    window = StandInWindow(scene)
    (pin, panel) = newPin(window)
    let bottom = panel.frame.minY - 150
    watch = pull(pin, panel, .bottom, in: window, from: CGPoint(x: 400, y: 345), to: CGPoint(x: 400, y: 499.5)) { isAsLong(pin, 900) }
    (isRight, detail) = shows(pin, rows: rows(pin))
    check("held where the screen ends: the pin grows upward", isRight && !pin.isLong && rows(pin).lowerBound == 200 && rows(pin).count > 800 && rows(pin).count <= 1000, "\(detail)")
    check("it's as large as what it shows", panel.frame.height * 2 == CGFloat(rows(pin).count) && watch.lastFrame?.minY == bottom, "\(panel.frame.size)")
    check("evenly, and nothing jumps when it's let go", watch.isSmooth && watch.fastest < 30, "\(watch.detail), at most \(watch.fastest) points at once")
    pin.closeSelf()
    window = StandInWindow(scene)
    (pin, panel) = newPin(window)
    watch = pull(pin, panel, .bottom, in: window, from: CGPoint(x: 400, y: 345), to: CGPoint(x: 400, y: 499.5), for: 12) { isAsLong(pin, 2800) }
    (isRight, detail) = shows(pin, rows: rows(pin))
    check("longer than the screen: as large as that, and the rest is inside", pin.isLong && isRight && rows(pin).count >= 2800 && panel.frame.size == CGSize(width: 400, height: 500), "\(detail), \(panel.frame.size)")
    check("shows its end then, as before", abs(pin.part.maxY - pin.area.maxY) < 1 && watch.isSmooth && watch.fastest < 30, "\(pin.part), \(watch.detail), at most \(watch.fastest) points at once")
    var view = longView(panel)!
    check("there, too", abs(view.place - (pin.part.minY - pin.area.minY) * 2) < 2, "\(view.place)")
    // Its corner, with the mouse right at the end of the screen, where it can't be moved any further
    window.putMouse(at: window.pointOfScreen(NSPoint(x: panel.frame.maxX - 3, y: panel.frame.minY + 0.5)))
    window.isMouseDown = true
    let grownBefore = rows(pin).upperBound, heldFrom = Date()
    pin.startPulling([.bottom, .right])
    wait(3) { pin.pull?.place != nil && (pin.pull?.place.rows.upperBound ?? 0) * 2 > CGFloat(grownBefore) + 40 }
    let heldFor = Date().timeIntervalSince(heldFrom)
    window.isMouseDown = false
    wait(3) { !pin.isPulled }
    (isRight, detail) = shows(pin, rows: rows(pin))
    check("held there without moving the mouse, also at a corner: goes on soon", heldFor < 1 && isRight && rows(pin).upperBound > grownBefore, "after \(String(format: "%.2f", heldFor)) s, \(detail)")
    let grownTo = rows(pin).upperBound
    watch = pull(pin, panel, .bottom, in: window, from: window.pointOfScreen(NSPoint(x: panel.frame.midX, y: panel.frame.minY + 5)), to: window.pointOfScreen(NSPoint(x: panel.frame.midX, y: panel.frame.minY + 0.5)), for: 20) { watch.said.last == "The page ends here" || label() == "The page ends here" }
    (isRight, detail) = shows(pin, rows: 200..<5900)
    check("held again: goes on from there, up to the page's end", grownTo < 5900 && isRight && watch.isSmooth, "\(detail), \(watch.detail)")
    check("where it says so", watch.said.contains("The page ends here"), watch.said.suffix(3).joined(separator: ", "))
    watch = pull(pin, panel, .bottom, in: window, from: window.pointOfScreen(NSPoint(x: panel.frame.midX, y: panel.frame.minY + 5)), to: window.pointOfScreen(NSPoint(x: panel.frame.midX, y: panel.frame.minY + 105)))
    (isRight, detail) = shows(pin, rows: 200..<5700)
    check("pulled in: cuts off its end", isRight && pin.isLong && panel.frame.height == 400 && watch.isSmooth, "\(detail), \(watch.detail)")
    watch = pull(pin, panel, .right, in: window, from: window.pointOfScreen(NSPoint(x: panel.frame.maxX - 2, y: panel.frame.midY)), to: window.pointOfScreen(NSPoint(x: panel.frame.maxX - 52, y: panel.frame.midY)))
    (isRight, detail) = shows(pin, rows: 200..<5700, columns: 400..<1100)
    check("its sides can be cut off, too", isRight && pin.isLong && watch.isSmooth, "\(detail), \(watch.detail)")
    pull(pin, panel, .right, in: window, from: window.pointOfScreen(NSPoint(x: panel.frame.maxX - 2, y: panel.frame.midY)), to: window.pointOfScreen(NSPoint(x: panel.frame.maxX + 48, y: panel.frame.midY)))
    check("and come back", shows(pin, rows: 200..<5700).0, shows(pin, rows: 200..<5700).1)

    // MARK: Using a long pin
    view = longView(panel)!
    view.flashScrollers()
    spin(0.1)
    let hits = [2, 8, 16].map { panel.contentView!.hitTest(NSPoint(x: panel.frame.width - $0, y: 150)) }
    check("its scroller isn't in the way of its edge", hits[0] is NSScroller == false && hits[1] is NSScroller == false && (hits[2] is NSScroller || view.verticalScroller!.frame.maxX <= view.bounds.width - 11), "\(hits.map { $0.map { "\(type(of: $0))" } ?? "nothing" }), scroller at \(view.verticalScroller!.frame)")
    view.contentView.scroll(to: NSPoint(x: 0, y: 700))
    let rep = view.bitmapImageRepForCachingDisplay(in: view.bounds)!
    view.cacheDisplay(in: view.bounds, to: rep)
    let now = Canvas(rep.cgImage!), expected = page.cropped(400..<1200, 1600..<(1600 + 800))
    check("scrolled: shows what's there, sharply", now.width != 800 || now.rowsDiffering(from: expected, columns: 0..<760, tolerance: 4, atLeast: 20).count < 6, "\(now.width)×\(now.height)")
    view.contentView.scroll(to: NSPoint(x: 0, y: 700.3))
    view.reflectScrolledClipView(view.contentView)
    let stop = view.contentView.bounds.minY * panel.backingScaleFactor
    check("only stops at whole pixels, or it would be blurred", abs(stop - stop.rounded()) < 0.001 && abs(stop / panel.backingScaleFactor - 700.3) < 1, "\(stop)")
    view.contentView.scroll(to: NSPoint(x: 0, y: 700))
    savePicture(of: panel, "long-pin")
    let size = panel.frame.size
    view.scrollWheel(with: wheel(.maskCommand, 5))
    let zoomed = panel.frame.width / 400, full = view.documentView!.frame.height
    check("⌘ and scrolling zooms, and it still shows the same part", zoomed > 1.01 && abs(full - 2750 * zoomed) < 3 && abs(view.contentView.bounds.minY / full - 700 / 2750) < 0.01, "\(panel.frame.size), \(view.contentView.bounds.minY) of \(full)")
    view.scrollWheel(with: wheel(.maskAlternate, -5))
    check("⌥ and scrolling makes it see-through", panel.alphaValue < 1)
    let reset = item(panel, "Reset Size (100%)")!
    NSApp.sendAction(reset.action!, to: reset.target, from: nil)
    check("reset: as before", panel.frame.size == size && panel.alphaValue == 1)
    let copy = item(panel, "Copy Image")!
    NSApp.sendAction(copy.action!, to: copy.target, from: nil)
    wait(4) { pin.pasteboard.data(forType: .png) != nil }
    let copied = pin.pasteboard.data(forType: .png).flatMap { NSBitmapImageRep(data: $0) }
    check("copies all of it", copied?.pixelsWide == 800 && copied?.pixelsHigh == 5500 && copied?.size.width == 400, "\(copied?.pixelsWide ?? 0)×\(copied?.pixelsHigh ?? 0)")
    var read: NSImage?
    pin.onExtractOCR = { read = $0 }
    let extract = item(panel, "Extract Text or QR Code")!
    NSApp.sendAction(extract.action!, to: extract.target, from: nil)
    check("reads the text of all of it", read === pin.image)
    pin.setLive(true)
    check("can't go live: that shows the window as it is", !pin.isLive && item(panel, "Live")?.isHidden == true)
    // In the middle of it, an edge only changes how much of it can be seen
    watch = pull(pin, panel, .bottom, in: window, from: window.pointOfScreen(NSPoint(x: panel.frame.midX, y: panel.frame.minY + 2)), to: window.pointOfScreen(NSPoint(x: panel.frame.midX, y: panel.frame.minY + 82)))
    check("in its middle, an edge only changes how much can be seen", shows(pin, rows: 200..<5700).0 && panel.frame.height == 320 && pin.part.minY == 800 && watch.isSmooth, "\(pin.part), \(watch.detail)")
    var isClosed = false
    pin.onClose = { _ in isClosed = true }
    longView(panel)!.documentView!.mouseDown(with: event(.leftMouseDown, in: panel, at: NSPoint(x: 200, y: 100), clicks: 2))
    check("clicks on the long picture reach the pin: a double-click closes it", isClosed && !panel.isVisible)

    // MARK: Upward
    window = StandInWindow(scene, at: 3000)
    (pin, panel) = newPin(window)
    watch = pull(pin, panel, .top, in: window, from: CGPoint(x: 400, y: 105), to: CGPoint(x: 400, y: 0.5), for: 12) { isAsLong(pin, 1800) }
    from = 3000 + rows(pin).lowerBound
    (isRight, detail) = shows(pin, rows: from..<3700)
    check("the upper edge at the screen's upper end: grows down, then inside, without the tool bar", isRight && pin.isLong && 3700 - from > 1790 && panel.frame.size == CGSize(width: 400, height: 500), "\(detail), \(panel.frame.size)")
    check("shows its beginning, and nothing jumps", pin.part.minY == pin.area.minY && longView(panel)?.place == 0 && watch.isSmooth && watch.fastest < 30, "\(watch.detail), at most \(watch.fastest) points at once")
    pin.closeSelf()

    // MARK: Moved, zoomed, or without a window
    window = StandInWindow(scene, below: 600)
    (pin, panel) = newPin(window)
    panel.setFrameOrigin(NSPoint(x: panel.frame.minX + 90, y: panel.frame.minY + 50))
    func handle(_ edges: PinEdges) -> CGPoint {
        window.pointOfScreen(NSPoint(x: edges.contains(.left) ? panel.frame.minX : edges.contains(.right) ? panel.frame.maxX : panel.frame.midX,
                                     y: edges.contains(.top) ? panel.frame.maxY : edges.contains(.bottom) ? panel.frame.minY : panel.frame.midY))
    }
    func moved(_ point: CGPoint, _ dx: CGFloat, _ dy: CGFloat) -> CGPoint { CGPoint(x: point.x + dx, y: point.y + dy) }
    watch = pull(pin, panel, [.top, .right], in: window, from: handle([.top, .right]), to: moved(handle([.top, .right]), -100, 50))
    (isRight, detail) = shows(pin, first, rows: 300..<700, columns: 400..<1000)
    check("one that was moved: can be cropped", isRight && window.feeds.isEmpty && watch.isSmooth, "\(detail), \(watch.detail)")
    watch = pull(pin, panel, .bottom, in: window, from: handle(.bottom), to: moved(handle(.bottom), 0, 400)) { isAsLong(pin, 1200) }
    (isRight, detail) = shows(pin, rows: 300..<1500, columns: 400..<1000)
    check("and gets larger as well, wherever it is", isRight && watch.isSmooth && !watch.wasSeeThrough, "\(detail), \(watch.detail)")
    pin.closeSelf()
    // A real screenshot isn't quite the same as what the window's pictures show
    window = StandInWindow(scene, below: 600)
    var shot = Canvas(window.shown(CGRect(x: 199.5, y: 100.5, width: 400, height: 250)))
    for i in shot.data.indices {
        let pixel = shot.data[i], parts = [16, 8, 0].map { UInt32(Double(pixel >> UInt32($0) & 0xFF) * 0.96) }
        shot.data[i] = 0xFF00_0000 | parts[0] << 16 | parts[1] << 8 | parts[2]
    }
    (pin, panel) = newPin(window, picture: shot.image)
    panel.setFrameOrigin(NSPoint(x: panel.frame.minX + 90, y: panel.frame.minY + 50))
    watch = pull(pin, panel, .bottom, in: window, from: handle(.bottom), to: moved(handle(.bottom), 0, 400)) { isAsLong(pin, 1300) }
    (isRight, detail) = shows(pin, rows: 200..<1500)
    check("also if the screenshot is a pixel off, and a little darker", isRight, "\(detail), \(watch.said.last ?? "")")
    pin.closeSelf()
    window = StandInWindow(scene, below: 600)
    (pin, panel) = newPin(window)
    panel.setFrameOrigin(NSPoint(x: panel.frame.minX + 90, y: panel.frame.minY + 50))
    for _ in 0..<12 { panel.contentView!.scrollWheel(with: wheel([], 1)) }
    let large = panel.frame.size, zoom = large.width / 400
    watch = pull(pin, panel, .bottom, in: window, from: handle(.bottom), to: moved(handle(.bottom), 0, (150 * zoom).rounded()))
    let longer = panel.frame.size, back = item(panel, "Reset Size (100%)")!
    NSApp.sendAction(back.action!, to: back.target, from: nil)
    (isRight, detail) = shows(pin, first, rows: 200..<(200 + pixels(pin.image).height))
    check("one that was zoomed, too, and it's sharp at 100% again", zoom > 1.3 && isRight && abs(longer.height - large.height - 150 * zoom) < 2 && panel.frame.size == CGSize(width: 400, height: pin.part.height) && pixels(pin.image).height == Int(pin.part.height * 2), "\(large) → \(longer) → \(panel.frame.size), \(detail)")
    pin.closeSelf()
    (pin, panel) = newPin(window)
    panel.setFrameOrigin(NSPoint(x: panel.frame.minX + 90, y: panel.frame.minY + 50))
    let kept = pin.image
    window.jump(to: 3000)
    watch = pull(pin, panel, .bottom, in: window, from: handle(.bottom), to: moved(handle(.bottom), 0, 100)) { label() == "Its window shows something else now" }
    check("moved, and its window shows something else: stays as it was, and says why", pixels(pin.image).rowsDiffering(from: pixels(kept), columns: 0..<800).isEmpty && panel.frame.size == part.size && watch.said.last == "Its window shows something else now", "\(panel.frame.size), \(watch.said.last ?? "")")
    pin.closeSelf()
    (pin, panel) = newPin(window, nil)
    watch = pull(pin, panel, [.bottom, .left], in: window, from: handle([.bottom, .left]), to: moved(handle([.bottom, .left]), 40, -30))
    check("no window known: can be cropped", panel.frame.size == CGSize(width: 360, height: 220) && pixels(pin.image).width == 720 && pixels(pin.image).height == 440 && watch.isSmooth, "\(panel.frame.size), \(watch.detail)")
    watch = pull(pin, panel, [.bottom, .left], in: window, from: handle([.bottom, .left]), to: moved(handle([.bottom, .left]), -90, 90))
    check("and gets back what it had, but no more", panel.frame.size == CGSize(width: 400, height: 250) && watch.said.last == "That's all there is", "\(panel.frame.size), \(watch.said.last ?? "")")
    pin.closeSelf()

    // MARK: Windows of all kinds
    for (name, start, change) in [
        ("one that glides", 0, { $0.glide = 5 }),
        ("one that draws new parts late", 0, { $0.isLate = true }),
        ("one that takes it the other way round", 1500, { $0.isReversed = true }),
        ("one that only scrolls under the mouse", 0, { $0.isDeaf = true })
    ] as [(String, Int, (StandInWindow) -> Void)] {
        window = StandInWindow(scene, at: start, below: 700)
        change(window)
        (pin, panel) = newPin(window)
        watch = pull(pin, panel, .bottom, in: window, from: CGPoint(x: 400, y: 350), to: CGPoint(x: 400, y: 1050), for: 12) { isAsLong(pin, 1900) }
        (isRight, detail) = shows(pin, rows: (start + 200)..<(start + 2100))
        check("\(name): nothing's missing or wrong", isRight, detail)
        check("the edge follows the hand, and the mouse is where that left it", watch.isSmooth && window.isMouseWithHand && (window.mouseMoves == 0) == !window.isDeaf, "\(watch.detail), \(window.pointOfMouse), moved \(window.mouseMoves) times")
        pin.closeSelf()
    }
    // The mouse is over the window, but over a field to type in: there, some apps don't scroll what's above it
    for (name, dead) in [("over a page", nil), ("over a field to type in", 440)] as [(String, CGFloat?)] {
        window = StandInWindow(scene)
        window.isDeaf = true
        window.deadFrom = dead
        (pin, panel) = newPin(window)
        watch = pull(pin, panel, .bottom, in: window, from: CGPoint(x: 400, y: 345), to: CGPoint(x: 400, y: 499.5), for: 12) { isAsLong(pin, 1500) }
        (isRight, detail) = shows(pin, rows: rows(pin))
        check("at the screen's end, only with the mouse, and that's \(name): grows as well", isRight && rows(pin).count >= 1500 && watch.isSmooth && window.isMouseWithHand && (window.mouseMoves > 0) == (dead != nil), "\(detail), \(watch.detail), moved \(window.mouseMoves) times")
        watch = pull(pin, panel, .bottom, in: window, from: window.pointOfScreen(NSPoint(x: panel.frame.midX, y: panel.frame.minY + 5)), to: window.pointOfScreen(NSPoint(x: panel.frame.midX, y: panel.frame.minY + 0.5))) { isAsLong(pin, 1900) }
        check("and again, now that it's known how", rows(pin).count >= 1900 && shows(pin, rows: rows(pin)).0 && watch.isSmooth && window.isMouseWithHand, watch.detail)
        pin.closeSelf()
    }
    // A quick move back to the middle of what was selected, which is where the window is scrolled
    window = StandInWindow(scene)
    (pin, panel) = newPin(window)
    watch = pull(pin, panel, .bottom, in: window, from: CGPoint(x: 400, y: 345), to: CGPoint(x: 400, y: 499.5)) {
        guard isAsLong(pin, 1000) else { return false }
        window.putMouse(at: CGPoint(x: 400, y: 230))
        spin(0.1)
        return true
    }
    check("back again in one go: the edge comes along", abs((watch.lastFrame?.height ?? 0) - panel.frame.height) < 1 && panel.frame.minY > panel.frame.maxY - 500 && pin.part.height < 400, "\(panel.frame.size), \(watch.detail)")
    pin.closeSelf()
    // While the mouse is somewhere else for that, the hand goes on
    window = StandInWindow(scene, below: 900)
    window.isDeaf = true
    (pin, panel) = newPin(window)
    watch = pull(pin, panel, .bottom, in: window, from: CGPoint(x: 400, y: 350), to: CGPoint(x: 400, y: 600)) {
        guard isAsLong(pin, 1000) else { return false }
        for y in stride(from: 610, through: 1000, by: 10) { window.putMouse(at: CGPoint(x: 400, y: CGFloat(y))); spin(0.01) }
        wait(4) { isAsLong(pin, 1800) }
        return true
    }
    (isRight, detail) = shows(pin, rows: 200..<2000)
    check("the edge still follows the hand then", isRight && watch.isSmooth && window.isMouseWithHand && window.mouseMoves > 0, "\(detail), \(watch.detail), moved \(window.mouseMoves) times")
    pin.closeSelf()
    window = StandInWindow(scene)
    window.movesMouse = true
    (pin, panel) = newPin(window)
    watch = pull(pin, panel, .bottom, in: window, from: CGPoint(x: 400, y: 345), to: CGPoint(x: 400, y: 499.5), for: 12) { isAsLong(pin, 1500) }
    check("should the mouse go along after all: that's noticed, undone, and done otherwise", rows(pin).count >= 1500 && shows(pin, rows: rows(pin)).0 && watch.isSmooth && window.isMouseWithHand, "\(watch.detail), \(window.pointOfMouse)")
    pin.closeSelf()
    // A page that loads more once one is at its end
    window = StandInWindow(scene)
    window.loadedUpTo = 600
    (pin, panel) = newPin(window)
    var pausedAt = 0
    watch = pull(pin, panel, .bottom, in: window, from: CGPoint(x: 400, y: 345), to: CGPoint(x: 400, y: 499.5), for: 12) {
        if pausedAt == 0, label() == "The page ends here" {
            pausedAt = window.offset
            window.loadedUpTo = nil
        }
        return isAsLong(pin, 2000)
    }
    check("a page that loads more at its end: goes on by itself", pausedAt == 600 && rows(pin).count >= 2000 && shows(pin, rows: rows(pin)).0 && watch.isSmooth, "paused at \(pausedAt), \(rows(pin)), \(watch.detail)")
    pin.closeSelf()
    // At its end already, as chats usually are: that's found out without moving the mouse
    window = StandInWindow(scene, at: scene.end)
    (pin, panel) = newPin(window)
    let heldAt = Date()
    watch = pull(pin, panel, .bottom, in: window, from: CGPoint(x: 400, y: 345), to: CGPoint(x: 400, y: 499.5)) { label() == "The page ends here" }
    check("at its end already: says so soon, and leaves the window and the mouse where they are", watch.said.last == "The page ends here" && Date().timeIntervalSince(heldAt) < 4 && window.offset == scene.end && window.mouseMoves == 0 && panel.frame.height == 400, "after \(String(format: "%.1f", Date().timeIntervalSince(heldAt))) s, window at \(window.offset) of \(scene.end), \(panel.frame.size)")
    pin.closeSelf()

    var gappy = page
    gappy.data.replaceSubrange((1500 * 1400)..<(2200 * 1400), with: [UInt32](repeating: 0xFFFF_FFFF, count: 700 * 1400))
    window = StandInWindow(Scene(page: gappy, overlays: scene.overlays, height: 1000), below: 1500)
    (pin, panel) = newPin(window)
    watch = pull(pin, panel, .bottom, in: window, from: CGPoint(x: 400, y: 350), to: CGPoint(x: 400, y: 1700), for: 12) { isAsLong(pin, 3200) }
    (isRight, detail) = shows(pin, gappy, rows: 200..<3400)
    check("a large empty area: as large as it is", isRight, detail)
    pin.closeSelf()

    // Hardly anything to go by: a picture, and then only empty space for longer than the window is high
    var sparse = Canvas.solid(1400, 6000, 0xFFFF_FFFF)
    sparse.draw(.gradient(800, 300), at: CGPoint(x: 400, y: 500))
    sparse.draw(.gradient(800, 300, hue: 0.1), at: CGPoint(x: 400, y: 1150))
    window = StandInWindow(Scene(page: sparse, overlays: scene.overlays, height: 1000), below: 1500)
    (pin, panel) = newPin(window)
    watch = pull(pin, panel, .bottom, in: window, from: CGPoint(x: 400, y: 350), to: CGPoint(x: 400, y: 1700), for: 12) { label() == "Can't follow the page any further" }
    (isRight, detail) = shows(pin, sparse, rows: rows(pin))
    check("hardly anything to go by: goes as far as it can, and says so", isRight && rows(pin).count > 1300 && watch.said.last == "Can't follow the page any further", "\(detail), \(watch.said.last ?? "")")
    pin.closeSelf()

    // MARK: When something's in the way
    window = StandInWindow(scene, below: 1600)
    (pin, panel) = newPin(window)
    pull(pin, panel, .bottom, in: window, from: CGPoint(x: 400, y: 350), to: CGPoint(x: 400, y: 700)) { isAsLong(pin, 1200) }
    window.jump(to: window.offset - 300)
    watch = pull(pin, panel, .bottom, in: window, from: CGPoint(x: 400, y: 700), to: CGPoint(x: 400, y: 800)) { isAsLong(pin, 1400) }
    (isRight, detail) = shows(pin, rows: 200..<1600)
    check("scrolled a little by hand meanwhile: goes on all the same", isRight && watch.isSmooth, "\(detail), \(watch.detail)")
    let long = pixels(pin.image)
    window.jump(to: 4900)
    // Further than the window was scrolled ahead
    watch = pull(pin, panel, .bottom, in: window, from: CGPoint(x: 400, y: 800), to: CGPoint(x: 400, y: 2000)) { label() == "Its window shows something else now" }
    check("scrolled far away: keeps what it has, and says why", rows(pin).lowerBound == 200 && rows(pin).upperBound >= 1600 && watch.said.last == "Its window shows something else now" && pixels(pin.image).cropped(0..<800, 0..<1400).rowsDiffering(from: long, columns: 0..<760).isEmpty, "\(rows(pin)), \(watch.said.last ?? "")")
    pin.closeSelf()
    window = StandInWindow(scene)
    window.isSilent = true
    (pin, panel) = newPin(window)
    let unchanged = pin.image
    pull(pin, panel, .bottom, in: window, from: CGPoint(x: 400, y: 350), to: CGPoint(x: 400, y: 380))
    check("no picture comes: the pin is as it was", !pin.isPulled && pixels(pin.image).rowsDiffering(from: pixels(unchanged), columns: 0..<800).isEmpty && panel.frame.size == part.size && label() == "none", "\(panel.frame.size)")
    window.isSilent = false
    pin.closeSelf()
    window = StandInWindow(scene, below: 1500)
    (pin, panel) = newPin(window)
    watch = pull(pin, panel, .bottom, in: window, from: CGPoint(x: 400, y: 350), to: CGPoint(x: 400, y: 1700)) {
        guard window.offset > 700 else { return false }
        window.feeds.last?.onEnd?(.windowClosed)
        spin(1)
        return true
    }
    (isRight, detail) = shows(pin, rows: rows(pin))
    check("window closed meanwhile: goes back to what there is, and says why", isRight && rows(pin).count > 1000 && rows(pin).count < 3200 && watch.said.last == "Its window was closed", "\(detail), \(watch.said.last ?? "")")
    check("not at once, but in many small steps", watch.stepsBack > 8, "\(watch.stepsBack) steps")
    pin.closeSelf()
    (pin, panel) = newPin(window)
    window.putMouse(at: CGPoint(x: 400, y: 350))
    window.isMouseDown = true
    pin.startPulling(.bottom)
    window.putMouse(at: CGPoint(x: 400, y: 400))
    spin(0.1)
    pin.closeSelf()
    spin(0.1)
    check("closing the pin ends it", !pin.isPulled && !panel.isVisible && label() == "none" && !NSApp.windows.contains { $0.isVisible && $0.ignoresMouseEvents && $0.contentView?.layer?.sublayers?.count == 1 })
    window.isMouseDown = false

    // MARK: Past the window's edge, and live
    window = StandInWindow(scene)
    (pin, panel) = newPin(window, CGRect(x: 300, y: 100, width: 400, height: 250), size: CGSize(width: 440, height: 250), placement: CGRect(x: 0, y: 0, width: 400, height: 250))
    check("selected past the window's edge: lies in its place", pin.part == CGRect(x: 300, y: 100, width: 440, height: 250))
    pull(pin, panel, .bottom, in: window, from: CGPoint(x: 400, y: 350), to: CGPoint(x: 400, y: 400))
    (isRight, detail) = shows(pin, first, rows: 200..<800, columns: 600..<1400)
    check("pulled: only the window's part from then on", isRight && panel.frame.size == CGSize(width: 400, height: 300), "\(detail), \(panel.frame.size)")
    pin.closeSelf()
    // Goes 50 points below the window's lower end
    window = StandInWindow(scene, below: 600)
    (pin, panel) = newPin(window, CGRect(x: 200, y: 350, width: 400, height: 150), size: CGSize(width: 400, height: 200), placement: CGRect(x: 0, y: 0, width: 400, height: 150))
    pull(pin, panel, .left, in: window, from: CGPoint(x: 200, y: 400), to: CGPoint(x: 250, y: 400))
    check("cropped: keeps what's beyond the window", pin.part == CGRect(x: 250, y: 350, width: 350, height: 200) && pixels(pin.image).width == 700 && window.feeds.isEmpty, "\(pin.part)")
    pin.setLive(true)
    check("live: follows the window's part of it", window.live.last == PinSource(windowID: 7, part: CGRect(x: 250, y: 350, width: 350, height: 150), placement: CGRect(x: 0, y: 0, width: 350, height: 150)), "\(String(describing: window.live.last))")
    pin.setLive(false)
    pin.closeSelf()
    window = StandInWindow(scene)
    (pin, panel) = newPin(window)
    pin.setLive(true)
    pull(pin, panel, .right, in: window, from: CGPoint(x: 600, y: 200), to: CGPoint(x: 650, y: 200))
    check("a live pin is live again after that, with its new part", pin.isLive && window.live.last?.part == CGRect(x: 200, y: 100, width: 450, height: 250), "\(window.live.last.map { "\($0.part)" } ?? "none")")
    window.jump(to: 2000)
    live.last?.onPicture?(window.shown(pin.part))
    pin.setLive(false)
    window.follow(pin, panel)
    pull(pin, panel, .right, in: window, from: CGPoint(x: 650, y: 200), to: CGPoint(x: 600, y: 200))
    (isRight, detail) = shows(pin, rows: 2200..<2700)
    check("no longer live, and smaller: a part of its last picture", isRight, detail)
    pin.closeSelf()

    check("while it's pulled, a pin looks exactly as it does afterwards", Watch.compared > 25, "\(Watch.compared) times")
    testLabel()
    testWindowScroll()
    testReadingWindows()
}

/// Whether a pin that's being pulled has so many rows of the page, and shows what can be seen of them.
private func isAsLong(_ pin: PinnedScreenshotWindow, _ rows: Int) -> Bool {
    guard let pull = pin.pull, let place = pull.place, let stage = pull.stage else { return false }
    return Int(place.area.height * 2) >= rows && stage.hasPage(Int(place.view.minY * 2)..<Int(place.view.maxY * 2))
}

/// Looks at a pin for every picture the screen would show while it's being pulled.
private final class Watch {
    private(set) var said: [String] = []
    private(set) var wasSeeThrough = false
    /// How many points it grew from one picture to the next without the mouse, at most.
    private(set) var fastest: CGFloat = 0
    private(set) var lastFrame: NSRect?
    /// How often it got a little smaller by itself.
    private(set) var stepsBack = 0
    private var lastHand = CGPoint.zero
    /// What the stage showed when it was let go.
    private(set) var picture: Canvas?
    private var problems: [String] = []
    private var last: PullGeometry.Place?
    private weak var pin: PinnedScreenshotWindow?
    private let edges: PinEdges

    var isSmooth: Bool { problems.isEmpty && last != nil }
    var detail: String { problems.isEmpty ? "smooth" : "\(problems.count) problems, first: \(problems[0])" }

    init(_ pin: PinnedScreenshotWindow, _ edges: PinEdges, _ window: StandInWindow) {
        self.pin = pin
        self.edges = edges
        window.onTick = { [weak self, unowned window] in self?.look(window) }
    }

    private func look(_ window: StandInWindow) {
        guard let pull = pin?.pull, let stage = pull.stage, let place = pull.place else { return }
        wasSeeThrough = wasSeeThrough || stage.isSeeThrough
        if let text = (NSApp.windows.first { $0.isVisible && $0.frame.height == PullLabel.height && $0.contentView is NSVisualEffectView }?.contentView?.subviews.compactMap { $0 as? NSTextField }.first?.stringValue), said.last != text { said.append(text) }
        if let last, place.frame.height < last.frame.height - 0.6, window.hand == lastHand { stepsBack += 1 }
        lastHand = window.hand
        if let last {
            // What the pin shows stays where it is on screen, unless it grows at the end of the screen
            let moved = (place.frame.maxY + place.view.minY) - (last.frame.maxY + last.view.minY)
            let isPulledUp = edges.contains(.top)
            if place.isAtScreenEnd || last.isAtScreenEnd {
                fastest = max(fastest, abs(moved))
                let edge = isPulledUp ? place.frame.maxY - last.frame.maxY : place.frame.minY - last.frame.minY
                if abs(edge) > 40 { problems.append("the edge leapt by \(edge) at the end of the screen") }
                if (isPulledUp ? -moved : moved) < -0.6 { problems.append("went back by \(moved)") }
            } else if abs(moved) > 0.6, !place.isAtLimit {
                problems.append("its picture moved by \(moved), \(last.frame) → \(place.frame)")
            }
        }
        last = place
        lastFrame = place.frame
        if !window.isMouseDown, !stage.isSeeThrough {
            let width = Int(place.frame.width * 2), height = Int(place.frame.height * 2)
            picture = Canvas.drawn(width, height) {
                $0.scaleBy(x: 2, y: 2)
                stage.pin.render(in: $0)
            }
        }
    }

    /// It was let go: the pin has to be where the stage showed it, as large, and with the same in it.
    func end(_ panel: NSPanel) {
        guard let last, let pin else { return }
        if abs(panel.frame.width - last.frame.width) > 0.6 || abs(panel.frame.height - last.frame.height) > 0.6 { problems.append("\(last.frame.size) → \(panel.frame.size) when it was let go") }
        if abs(pin.part.minY - last.view.minY) > 0.6 || abs(pin.part.height - last.view.height) > 0.6 || abs(pin.area.height - last.area.height) > 0.6 { problems.append("shows \(pin.part) instead of \(last.view) when it was let go") }
        // What one sees is what one gets: every pixel, except for the border and the round corners
        guard problems.isEmpty, let picture, let shown = (pin.image.representations.first as? NSBitmapImageRep)?.cgImage, shown.width == picture.width else { return }
        let first = Int(((pin.part.minY - pin.area.minY) * 2).rounded())
        let pinned = Canvas(shown).cropped(0..<picture.width, first..<min(shown.height, first + picture.height))
        guard pinned.height == picture.height else { return problems.append("\(pinned.height) rows instead of \(picture.height)") }
        let wrong = picture.cropped(20..<(picture.width - 20), 20..<(picture.height - 20)).rowsDiffering(from: pinned.cropped(20..<(picture.width - 20), 20..<(picture.height - 20)), columns: 0..<(picture.width - 40), tolerance: 2)
        if !wrong.isEmpty {
            problems.append("\(wrong.count) rows look different than before it was let go, from \(wrong[0] + 20) on")
            savePicture(picture.besides(pinned, around: wrong[0]), "wrong-stage")
        }
        Self.compared += 1
    }

    /// So many times, that was looked at.
    private(set) static var compared = 0
}

private func testPullGeometry() {
    let bounds = NSRect(x: 0, y: 0, width: 400, height: 250)
    check("which edges are under the mouse", [(200, 3, PinEdges.bottom), (200, 247, .top), (8, 120, .left), (395, 120, .right), (3, 3, [.bottom, .left]), (397, 246, [.top, .right]), (20, 2, [.bottom, .left]), (200, 120, []), (30, 30, [])]
        .allSatisfy { PinEdges(at: NSPoint(x: $0.0, y: $0.1), in: bounds) == $0.2 })
    check("a small pin can still be moved", PinEdges(at: NSPoint(x: 20, y: 15), in: NSRect(x: 0, y: 0, width: 40, height: 30)).isEmpty)

    // 500×300 points on a screen of 1500×900
    let screen = NSRect(x: 0, y: 0, width: 1500, height: 900), frame = NSRect(x: 100, y: 400, width: 500, height: 300), view = CGRect(x: 50, y: 1000, width: 500, height: 300)
    let far = PullGeometry.Limits(columns: 0...1000, rows: -.infinity ... .infinity)
    func geometry(_ edges: PinEdges, rows: ClosedRange<CGFloat> = 1000...1300, zoom: CGFloat = 1) -> PullGeometry { PullGeometry(edges: edges, frame: frame, view: view, rows: rows, zoom: zoom, room: screen) }
    func isPlace(_ place: PullGeometry.Place, _ frame: NSRect, _ view: CGRect, _ rows: ClosedRange<CGFloat>) -> Bool { place.frame == frame && place.view == view && place.rows == rows }

    var place = geometry([.bottom, .right]).place(moved: CGVector(dx: 50.3, dy: -100.4), within: far)
    check("the edges are where the mouse is, in whole points", isPlace(place, NSRect(x: 100, y: 300, width: 550, height: 400), CGRect(x: 50, y: 1000, width: 550, height: 400), 1000...1400) && !place.isAtScreenEnd && !place.isAtLimit, "\(place)")
    place = geometry([.top, .left]).place(moved: CGVector(dx: 20, dy: 60), within: far)
    check("the others stay, and so does the picture", isPlace(place, NSRect(x: 120, y: 400, width: 480, height: 360), CGRect(x: 70, y: 940, width: 480, height: 360), 940...1300), "\(place)")
    place = geometry([.top, .right]).place(moved: CGVector(dx: -900, dy: -900), within: far)
    check("not past each other", place.frame.size == CGSize(width: 40, height: 40) && place.frame.origin == NSPoint(x: 100, y: 400))
    place = geometry([.bottom, .left]).place(moved: CGVector(dx: -200, dy: -150), within: PullGeometry.Limits(columns: 0...1000, rows: 500...1400))
    check("no further than the page goes", isPlace(place, NSRect(x: 50, y: 300, width: 550, height: 400), CGRect(x: 0, y: 1000, width: 550, height: 400), 1000...1400) && place.isAtLimit, "\(place)")

    place = geometry(.bottom).place(moved: CGVector(dx: 0, dy: -450), grown: 120, within: far)
    check("at the end of the screen, it grows the other way", isPlace(place, NSRect(x: 100, y: 0, width: 500, height: 820), CGRect(x: 50, y: 1000, width: 500, height: 820), 1000...1820) && place.isAtScreenEnd, "\(place)")
    place = geometry(.bottom).place(moved: CGVector(dx: 0, dy: -400), grown: 700, within: far)
    check("as far as there's room, and then its picture moves on inside", isPlace(place, NSRect(x: 100, y: 0, width: 500, height: 900), CGRect(x: 50, y: 1500, width: 500, height: 900), 1000...2400), "\(place)")
    place = geometry(.top).place(moved: CGVector(dx: 0, dy: 300), grown: 600, within: far)
    check("upward as well", isPlace(place, NSRect(x: 100, y: 0, width: 500, height: 900), CGRect(x: 50, y: 200, width: 500, height: 900), 200...1300) && place.isAtScreenEnd, "\(place)")
    place = geometry(.bottom).place(moved: CGVector(dx: 0, dy: -100), grown: 700, within: far)
    check("back from there: only the edge moves with the mouse", isPlace(place, NSRect(x: 100, y: 300, width: 500, height: 600), CGRect(x: 50, y: 1500, width: 500, height: 600), 1000...2100), "\(place)")

    let long: ClosedRange<CGFloat> = 200...1300
    place = geometry(.bottom, rows: long).place(moved: CGVector(dx: 0, dy: 100), within: far)
    check("a long one, at its end: that's cut off", isPlace(place, NSRect(x: 100, y: 500, width: 500, height: 200), CGRect(x: 50, y: 1000, width: 500, height: 200), 200...1200), "\(place)")
    place = geometry(.top, rows: long).place(moved: CGVector(dx: 0, dy: 100), within: far)
    check("elsewhere: only more of it can be seen", isPlace(place, NSRect(x: 100, y: 400, width: 500, height: 400), CGRect(x: 50, y: 900, width: 500, height: 400), long), "\(place)")
    place = geometry(.bottom, rows: long).place(moved: CGVector(dx: 0, dy: -400), grown: 50, within: far)
    check("growing, it stays as high as it is", isPlace(place, NSRect(x: 100, y: 0, width: 500, height: 700), CGRect(x: 50, y: 1050, width: 500, height: 700), 200...1750), "\(place)")
    place = PullGeometry(edges: .bottom, frame: NSRect(x: 100, y: 400, width: 1000, height: 600), view: view, rows: 1000...1300, zoom: 2, room: screen).place(moved: CGVector(dx: 0, dy: -101), within: far)
    check("zoomed: in points of the page", isPlace(place, NSRect(x: 100, y: 298, width: 1000, height: 702), CGRect(x: 50, y: 1000, width: 500, height: 351), 1000...1351), "\(place)")
    let shown = NSRect(x: 0, y: 70, width: 1500, height: 800)
    check("beside the Dock and the menu bar, except in full screen", LongPinSystem.room(on: screen, visible: shown, window: NSRect(x: 0, y: 70, width: 1500, height: 800)) == shown
        && LongPinSystem.room(on: screen, visible: shown, window: NSRect(x: 200, y: -50, width: 900, height: 600)) == shown && LongPinSystem.room(on: screen, visible: shown, window: nil) == shown
        && LongPinSystem.room(on: screen, visible: shown, window: screen) == screen && LongPinSystem.room(on: screen, visible: shown, window: NSRect(x: 0, y: 0, width: 1500, height: 862)) == NSRect(x: 0, y: 0, width: 1500, height: 870))
    let cut = geometry(.bottom).cut(to: CGRect(x: 80, y: 0, width: 400, height: 1200))
    check("without what's beyond the window, except where it's pulled", cut.frame == NSRect(x: 130, y: 400, width: 400, height: 300) && cut.view == CGRect(x: 80, y: 1000, width: 400, height: 300), "\(cut.frame) \(cut.view)")
}

private func testLabel() {
    let screen = NSRect(x: 0, y: 80, width: 1500, height: 900)
    func corner(_ x: CGFloat, _ y: CGFloat, _ edges: PinEdges) -> NSPoint { PullLabel.frame(at: NSPoint(x: x, y: y), pulling: edges, in: screen, width: 170).origin }
    check("label: beside the mouse, on the outside of the edge", corner(700, 500, .bottom) == NSPoint(x: 615, y: 442) && corner(700, 500, .top) == NSPoint(x: 615, y: 516)
        && corner(700, 500, .left) == NSPoint(x: 514, y: 483) && corner(700, 500, .right) == NSPoint(x: 716, y: 483) && corner(700, 500, [.bottom, .right]) == NSPoint(x: 716, y: 442))
    check("on the other side, if there's no room", corner(700, 100, .bottom) == NSPoint(x: 615, y: 116) && corner(700, 960, .top) == NSPoint(x: 615, y: 902)
        && corner(100, 500, .left) == NSPoint(x: 116, y: 483) && corner(1450, 500, .right) == NSPoint(x: 1264, y: 483))
    // The mouse may be over the Dock
    check("always on the screen", [(3, 20), (1499, 20), (1499, 979), (0, 979)].allSatisfy { x, y in
        [PinEdges.top, .bottom, .left, .right, [.top, .left], [.bottom, .right]].allSatisfy { screen.contains(PullLabel.frame(at: NSPoint(x: x, y: y), pulling: $0, in: screen, width: 170)) }
    })
    let label = PullLabel(), texts = ["40 × 40", "12,345 px long", "The page ends here", "Zoomed pins can't get larger"]
    check("as wide as its text needs", texts.allSatisfy { text in
        label.show(text, at: NSPoint(x: 700, y: 500), pulling: .bottom)
        let shown = NSApp.windows.first { $0.isVisible && $0.frame.height == PullLabel.height }!, field = shown.contentView!.subviews.compactMap { $0 as? NSTextField }.first!
        if text == texts.last { spin(0.1); savePicture(of: shown, "pull-label") }
        return field.stringValue == text && field.frame.width >= field.intrinsicContentSize.width
    })
    label.close()
}

/// Notes where it's scrolled.
private final class ScrollProbe: NSView {
    var got: [(place: NSPoint, by: CGFloat)] = []
    override func scrollWheel(with event: NSEvent) { got.append((convert(event.locationInWindow, from: nil), event.scrollingDeltaY)) }
}

/// Events for a window, made here and given to this program's own windows: nothing is sent to other apps or the screen.
private func testWindowScroll() {
    let probes = [ScrollProbe(), ScrollProbe()]
    let windows = probes.map { probe -> NSWindow in
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 400, height: 300), styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = probe
        window.orderFrontRegardless()
        return window
    }
    let frame = AccessibilityHelper.appKitToQuartz(windows[0].frame)
    let target = WindowScroll.Target(window: CGWindowID(windows[0].windowNumber), owner: getpid(), frame: frame, place: CGPoint(x: frame.minX + 150, y: frame.minY + 200))
    let event = WindowScroll.event(by: 30, for: target, source: CGEventSource(stateID: .privateState))
    check("an event for a window can be made", event != nil)
    guard let event, let arrived = NSEvent(cgEvent: event) else { return }
    NSApp.sendEvent(arrived)
    let place = NSPoint(x: 150, y: windows[0].frame.height - 200)
    check("it gets there, to the right place, though another window is in front of it", probes[0].got.count == 1 && probes[1].got.isEmpty && probes[0].got.first?.place == place && probes[0].got.first?.by == -30, "\(probes[0].got), \(probes[1].got.count) for the other one, wanted \(place)")
    check("MacQoL knows it as its own, and it holds no keys", event.getIntegerValueField(.eventSourceUserData) == SmoothScroller.syntheticEventTag && event.flags.isDisjoint(with: [.maskCommand, .maskShift, .maskAlternate, .maskControl]) && event.timestamp > 0)
    windows.forEach { $0.close() }
}

private func testReadingWindows() {
    var pixelBuffer: CVPixelBuffer?
    CVPixelBufferCreate(nil, 400, 300, kCVPixelFormatType_32BGRA, [kCVPixelBufferIOSurfacePropertiesKey: [:]] as CFDictionary, &pixelBuffer)
    CVPixelBufferLockBaseAddress(pixelBuffer!, [])
    let base = CVPixelBufferGetBaseAddress(pixelBuffer!)!.assumingMemoryBound(to: UInt32.self), rowLength = CVPixelBufferGetBytesPerRow(pixelBuffer!) / 4
    for y in 0..<300 { for x in 0..<400 { base[y * rowLength + x] = 0xFF00_0000 | UInt32(y) << 12 | UInt32(x) } }
    CVPixelBufferUnlockBaseAddress(pixelBuffer!, [])
    let frame = WindowFrame(completeBuffer(pixelBuffer!, scale: 2))
    var corner: (first: UInt32, last: UInt32, width: Int, height: Int, scale: CGFloat)?
    let isUsable = frame?.withPage(of: CGRect(x: 50, y: 25, width: 100, height: 75), colorSpace: nil) {
        corner = ($0.pixels[0], $0.pixels[($0.height - 1) * $0.rowLength + $0.width - 1], $0.width, $0.height, $0.scale)
    }
    check("the right part of a window, without copying", isUsable == true && corner?.first == 0xFF00_0000 | 50 << 12 | 100 && corner?.last == 0xFF00_0000 | 199 << 12 | 299 && corner?.width == 200 && corner?.height == 150 && corner?.scale == 2)
    var called = false
    check("nothing if the window doesn't show all of it", frame?.withPage(of: CGRect(x: 150, y: 100, width: 100, height: 75), colorSpace: nil) { _ in called = true } == false && !called)
    // Two ways to say that a picture has a P3 display's colors: both have to come out as in a live pin
    for (name, key, value) in [("a color space", kCVImageBufferCGColorSpaceKey, CGColorSpace(name: CGColorSpace.displayP3)! as CFTypeRef), ("primaries", kCVImageBufferColorPrimariesKey, kCVImageBufferColorPrimaries_P3_D65 as CFTypeRef)] {
        CVBufferSetAttachment(pixelBuffer!, key, value, .shouldPropagate)
        if name == "primaries" { CVBufferSetAttachment(pixelBuffer!, kCVImageBufferTransferFunctionKey, kCVImageBufferTransferFunction_sRGB, .shouldPropagate) }
        let live = frame?.picture(of: CGRect(x: 0, y: 0, width: 200, height: 150))?.colorSpace
        check("the same colors as a live pin, given as \(name)", frame?.colorSpace != nil && frame?.colorSpace == live, "\(frame?.colorSpace?.name.map { $0 as String } ?? "nil"), \(live?.name.map { $0 as String } ?? "nil")")
        CVBufferRemoveAllAttachments(pixelBuffer!)
    }
    func covering(_ bounds: CGRect) -> [PinSource.Window] { [PinSource.Window(id: 1, ownerPID: 1, layer: 0, alpha: 1, bounds: bounds)] }
    let area = CGRect(x: 0, y: 0, width: 100, height: 100)
    check("only what covers the area counts", PinSource.isCovered(area, by: covering(CGRect(x: 50, y: 50, width: 100, height: 100))) && !PinSource.isCovered(area, by: covering(CGRect(x: 200, y: 50, width: 100, height: 100))))
}

/// A sample buffer as ScreenCaptureKit delivers it, for a window that fills it.
private func completeBuffer(_ pixels: CVPixelBuffer, scale: CGFloat) -> CMSampleBuffer {
    var format: CMVideoFormatDescription?, buffer: CMSampleBuffer?
    CMVideoFormatDescriptionCreateForImageBuffer(allocator: nil, imageBuffer: pixels, formatDescriptionOut: &format)
    var timing = CMSampleTimingInfo(duration: .invalid, presentationTimeStamp: .zero, decodeTimeStamp: .invalid)
    CMSampleBufferCreateReadyWithImageBuffer(allocator: nil, imageBuffer: pixels, formatDescription: format!, sampleTiming: &timing, sampleBufferOut: &buffer)
    let info = (CMSampleBufferGetSampleAttachmentsArray(buffer!, createIfNecessary: true)! as NSArray)[0] as! NSMutableDictionary
    info[SCStreamFrameInfo.status.rawValue] = SCFrameStatus.complete.rawValue
    info[SCStreamFrameInfo.contentScale.rawValue] = 1.0
    info[SCStreamFrameInfo.scaleFactor.rawValue] = scale
    return buffer!
}

// MARK: - Stand-ins

/// Delivers what it's told to, on a queue of its own as the real one does.
final class StandInPageFeed: PageFeed {
    var onPage: ((PageFrame) -> Void)?
    var onEnd: ((PinFeedEnd) -> Void)?
    var onStart: (() -> Void)?
    private(set) var calls: [String] = []
    private let queue = DispatchQueue(label: "stand-in feed")
    func start() { calls.append("start"); onStart?() }
    func stop() { calls.append("stop") }
    func show(_ picture: Canvas) { queue.sync { picture.withFrame(scale: 2) { onPage?($0) } } }
}

/// A window with a page that can be scrolled, a mouse, and what macOS does for them. None of it is on screen.
final class StandInWindow {
    // How it takes being scrolled
    /// Goes only a part of the way with every picture: one of so many.
    var glide = 1
    /// What's new comes up empty first.
    var isLate = false
    var isReversed = false
    /// How much further it goes than it's asked to. Browsers do.
    var gain = 1.0
    /// Its app doesn't take what it's told directly. Then only what's under the mouse is scrolled.
    var isDeaf = false
    /// The mouse goes to where it's told directly to scroll.
    var movesMouse = false
    /// Where the mouse has no effect, in points from the window's top: a field to type in, perhaps.
    var deadFrom: CGFloat?
    /// Delivers no pictures.
    var isSilent = false
    /// Its page goes no further yet, in pixels.
    var loadedUpTo: Int?
    /// Something small in it changes all the time.
    var isBusy = false
    /// See-through at its corners, as macOS's windows are.
    var isRound = false

    /// Where the mouse is, and where it would be if only the hand had moved it. Asked from two threads.
    private(set) var mouse: CGPoint {
        get { lock.withLock { mousePlace } }
        set { lock.withLock { mousePlace = newValue } }
    }
    private var mousePlace = CGPoint.zero
    private let lock = NSLock()
    private(set) var hand = CGPoint.zero
    private(set) var mouseMoves = 0
    var isMouseDown = false
    /// How many points it was asked to scroll, each time.
    var posted: [Int] { queue.sync { events } }
    var feeds: [StandInPageFeed] { queue.sync { allFeeds } }
    private var allFeeds: [StandInPageFeed] = []
    private var asked: [PinSource] = []
    private(set) var uncovered: [CGRect] = []
    /// What live pins follow.
    var live: [PinSource] = []
    /// Quartz coordinates.
    private(set) var frame: CGRect
    /// After every picture the screen would show.
    var onTick: (() -> Void)?

    private let scene: Scene
    private let queue = DispatchQueue(label: "stand-in window")
    private var events: [Int] = []
    private var places: [CGPoint] = []
    /// Where it was told directly to scroll, in points from its top left.
    var scrolledAt: [CGPoint] { queue.sync { places } }
    private var place: Int
    private var target: Int
    private var isRunning = false
    private var ticks = 0
    /// How much of the screen is below the window.
    private let below: CGFloat
    /// How far down the page it is, in pixels.
    var offset: Int { queue.sync { place } }

    init(_ scene: Scene, at place: Int = 0, below: CGFloat = 0) {
        self.scene = scene
        self.place = place
        self.below = below
        target = place
        frame = CGRect(x: 0, y: 0, width: scene.page.width / 2, height: scene.height / 2)
    }

    /// The tests show every pin at the same place off the screen, so the window has to go under it.
    func follow(_ pin: PinnedScreenshotWindow, _ panel: NSPanel) {
        let corner = AccessibilityHelper.appKitToQuartz(panel.frame).origin
        frame.origin = CGPoint(x: corner.x - pin.part.minX, y: corner.y - pin.part.minY)
    }

    var isMouseWithHand: Bool { hypot(mouse.x - hand.x, mouse.y - hand.y) < 0.01 }

    /// The hand moves the mouse there from where it was, wherever the mouse has been put meanwhile. Points from the window's
    /// top left.
    func putMouse(at point: CGPoint) {
        let place = CGPoint(x: frame.minX + point.x, y: frame.minY + point.y), before = hand
        lock.withLock {
            mousePlace = isMouseDown ? CGPoint(x: mousePlace.x + place.x - before.x, y: mousePlace.y + place.y - before.y) : place
        }
        hand = place
    }

    var pointOfMouse: CGPoint {
        CGPoint(x: mouse.x - frame.minX, y: mouse.y - frame.minY)
    }

    func pointOfScreen(_ point: NSPoint) -> CGPoint {
        let place = AccessibilityHelper.appKitToQuartz(CGRect(origin: point, size: .zero)).origin
        return CGPoint(x: place.x - frame.minX, y: place.y - frame.minY)
    }

    /// What it shows in that part.
    func shown(_ part: CGRect) -> CGImage {
        scene.picture(at: offset, 1).cropped(Int(part.minX * 2)..<Int(part.maxX * 2), Int(part.minY * 2)..<Int(part.maxY * 2)).image
    }

    /// As if the user had scrolled it there.
    func jump(to place: Int) {
        queue.sync {
            self.place = place
            target = place
        }
    }

    var system: LongPinSystem {
        LongPinSystem(
            makeFeed: { [self] source in
                let feed = StandInPageFeed()
                queue.sync {
                    allFeeds.append(feed)
                    asked.append(source)
                }
                // The first picture comes by itself
                feed.onStart = { [self] in
                    queue.asyncAfter(deadline: .now() + 0.05) {
                        self.draw(isFirst: true)
                        self.keepBusy(feed)
                    }
                }
                return feed
            },
            window: { [self] in $0 == 7 ? (frame, 77) : nil },
            uncover: { [self] _, area in uncovered.append(area); return false },
            scroll: { [self] points, target in scroll(points, target) },
            mouse: { [self] in mouse },
            moveMouse: { [self] in mouse = $0; mouseMoves += 1 },
            isMouseDown: { [self] in isMouseDown },
            room: { [self] _, _ in AccessibilityHelper.quartzToAppKit(CGRect(x: frame.minX, y: frame.minY, width: frame.width, height: frame.height + below)) },
            makeClock: { [self] _, action in PullClock(screen: nil) { action(); self.onTick?() } },
            patience: 0.6
        )
    }

    private func scroll(_ points: Int, _ target: WindowScroll.Target?) -> Bool {
        if let target {
            if movesMouse {
                mouse = target.place
                usleep(30_000) // Joining a large window's pictures takes as long. Until then, nobody puts the mouse back
            }
            queue.async { self.places.append(CGPoint(x: target.place.x - target.frame.minX, y: target.place.y - target.frame.minY)) }
            guard !isDeaf, target.window == 7, target.owner == 77, target.frame == frame, frame.contains(target.place) else { return true }
        } else {
            guard frame.contains(mouse), mouse.y - frame.minY < deadFrom ?? .infinity else { return true }
        }
        queue.async { [self] in
            events.append(points)
            self.target = min(max(0, self.target + Int((Double(points) * gain).rounded()) * (isReversed ? -2 : 2)), loadedUpTo ?? scene.end)
            run()
        }
        return true
    }

    private func run() {
        guard !isRunning, place != target else { return }
        isRunning = true
        queue.asyncAfter(deadline: .now() + 0.012) { [self] in
            isRunning = false
            let way = target - place
            place += abs(way) > 4 ? way / glide / 2 * 2 : way
            draw()
            run()
        }
    }

    private func keepBusy(_ feed: StandInPageFeed) {
        guard isBusy, allFeeds.last === feed, !feed.calls.contains("stop") else { return }
        ticks += 1
        draw()
        queue.asyncAfter(deadline: .now() + 0.03) { self.keepBusy(feed) }
    }

    private func draw(isFirst: Bool = false) {
        guard !isSilent, let feed = allFeeds.last, let part = asked.last?.part else { return }
        let columns = Int(part.minX * 2)..<Int(part.maxX * 2), rows = Int(part.minY * 2)..<Int(part.maxY * 2), place = place
        var picture = scene.picture(at: place, 1).cropped(columns, rows)
        if isBusy {
            picture.draw(.solid(24, 24, 0xFF00_0000 | UInt32(ticks * 37 % 256) << 8), at: CGPoint(x: 60, y: 400))
        }
        if isRound, columns.lowerBound == 0 {
            for y in 0..<40 {
                for x in 0..<(40 - y) {
                    picture.data[y * picture.width + x] = 0
                    picture.data[(picture.height - 1 - y) * picture.width + x] = 0
                }
            }
        }
        guard isLate, !isFirst else { return feed.show(picture) }
        var late = picture
        late.draw(.solid(late.width, 100, 0xFFFF_FFFF), at: CGPoint(x: 0, y: 800))
        feed.show(late)
        queue.asyncAfter(deadline: .now() + 0.03) { if self.place == place { feed.show(picture) } }
    }
}
