import Cocoa
import CoreMedia
import ScreenCaptureKit

/// Live pins: which window a pin follows, reading its pictures, and the pin itself with a stand-in for the window.
/// Captures nothing.
func testLivePins() {
    // MARK: Where a pin comes from
    func win(_ id: CGWindowID, _ r: CGRect, pid: pid_t = 10, layer: Int = 0, alpha: Double = 1) -> PinSource.Window { .init(id: id, ownerPID: pid, layer: layer, alpha: alpha, bounds: r) }
    let back = win(1, CGRect(x: 100, y: 50, width: 800, height: 600))
    let sel = CGRect(x: 300, y: 250, width: 200, height: 100)
    func find(_ r: CGRect, _ w: [PinSource.Window]) -> PinSource? { PinSource.find(selection: r, windows: w, ownPID: 99) }
    check("selection inside a window", find(sel, [back]) == PinSource(windowID: 1, part: CGRect(x: 200, y: 200, width: 200, height: 100), placement: CGRect(x: 0, y: 0, width: 200, height: 100)))
    check("the window in front wins", find(sel, [win(2, CGRect(x: 350, y: 200, width: 300, height: 300)), back])?.windowID == 2)
    check("menu bar, Dock and invisible windows don't count", find(sel, [win(3, sel, layer: 25), win(4, sel, alpha: 0), win(5, sel, layer: -2147483603), back])?.windowID == 1)
    check("over MacQoL's own window: not live", find(sel, [win(6, sel, pid: 99), back]) == nil)
    check("no window there: not live", find(CGRect(x: 2000, y: 0, width: 50, height: 50), [back]) == nil)
    check("past the window's edge: the part inside, in its place", find(CGRect(x: 50, y: 0, width: 200, height: 200), [back])
          == PinSource(windowID: 1, part: CGRect(x: 0, y: 0, width: 150, height: 150), placement: CGRect(x: 50, y: 50, width: 150, height: 150)))
    check("clicked window: all of it", PinSource.find(clickedAt: CGPoint(x: 500, y: 300), size: CGSize(width: 800, height: 600), windows: [back], ownPID: 99)
          == PinSource(windowID: 1, part: CGRect(x: 0, y: 0, width: 800, height: 600), placement: CGRect(x: 0, y: 0, width: 800, height: 600)))
    check("clicked window of another size: not live", PinSource.find(clickedAt: CGPoint(x: 500, y: 300), size: CGSize(width: 400, height: 300), windows: [back], ownPID: 99) == nil)
    typealias ST = ScreenToolsManager
    let size = CGSize(width: 200, height: 100), want = CGRect(x: 100, y: 300, width: 200, height: 100)
    check("selection dragged in any direction", [(CGPoint(x: 100, y: 400), CGPoint(x: 300, y: 300)), (CGPoint(x: 300, y: 300), CGPoint(x: 100, y: 400)),
          (CGPoint(x: 100, y: 300), CGPoint(x: 300, y: 400)), (CGPoint(x: 300, y: 400), CGPoint(x: 100, y: 300))].allSatisfy { ST.selection(from: $0.0, to: $0.1, size: size) == want })
    check("selection moved with Space before letting go", ST.selection(from: CGPoint(x: 40, y: 400), to: CGPoint(x: 300, y: 300), size: size) == want)
    check("a click isn't a selection", ST.selection(from: CGPoint(x: 100, y: 100), to: CGPoint(x: 103, y: 101), size: size) == nil)
    check("windows on screen are read", !PinSource.windowsOnScreen().isEmpty, "\(PinSource.windowsOnScreen().count)")

    // MARK: Pictures
    typealias RGB = (UInt8, UInt8, UInt8)
    let red: RGB = (255, 0, 0), green: RGB = (0, 255, 0), blue: RGB = (0, 0, 255), white: RGB = (255, 255, 255)
    func pixelBuffer(_ w: Int, _ h: Int, _ color: (Int, Int) -> RGB) -> CVPixelBuffer {
        var b: CVPixelBuffer?
        CVPixelBufferCreate(nil, w, h, kCVPixelFormatType_32BGRA, [kCVPixelBufferIOSurfacePropertiesKey: [:]] as CFDictionary, &b)
        CVPixelBufferLockBaseAddress(b!, [])
        let base = CVPixelBufferGetBaseAddress(b!)!.assumingMemoryBound(to: UInt8.self), row = CVPixelBufferGetBytesPerRow(b!)
        for y in 0..<h { for x in 0..<w { let c = color(x, y); let p = y * row + x * 4; base[p] = c.2; base[p + 1] = c.1; base[p + 2] = c.0; base[p + 3] = 255 } }
        CVPixelBufferUnlockBaseAddress(b!, [])
        return b!
    }
    func buffer(_ pixels: CVPixelBuffer, status: SCFrameStatus, content: CGRect?, contentScale: CGFloat, factor: CGFloat) -> CMSampleBuffer {
        var f: CMVideoFormatDescription?
        CMVideoFormatDescriptionCreateForImageBuffer(allocator: nil, imageBuffer: pixels, formatDescriptionOut: &f)
        var t = CMSampleTimingInfo(duration: .invalid, presentationTimeStamp: .zero, decodeTimeStamp: .invalid), b: CMSampleBuffer?
        CMSampleBufferCreateReadyWithImageBuffer(allocator: nil, imageBuffer: pixels, formatDescription: f!, sampleTiming: &t, sampleBufferOut: &b)
        let d = (CMSampleBufferGetSampleAttachmentsArray(b!, createIfNecessary: true)! as NSArray)[0] as! NSMutableDictionary
        d[SCStreamFrameInfo.status.rawValue] = status.rawValue
        d[SCStreamFrameInfo.contentScale.rawValue] = contentScale
        d[SCStreamFrameInfo.scaleFactor.rawValue] = factor
        if let content { d[SCStreamFrameInfo.contentRect.rawValue] = content.dictionaryRepresentation }
        return b!
    }
    func color(_ image: CGImage?, _ x: Int, _ y: Int) -> String {
        guard let image, let c = NSBitmapImageRep(cgImage: image).colorAt(x: x, y: y)?.usingColorSpace(.deviceRGB) else { return "none" }
        if c.alphaComponent < 0.1 { return "clear" }
        switch (c.redComponent > 0.6, c.greenComponent > 0.6, c.blueComponent > 0.6) {
        case (true, false, false): return "red"; case (false, true, false): return "green"; case (false, false, true): return "blue"; case (true, true, true): return "white"
        default: return "\(c)"
        }
    }
    // A 200×150 pt window at 2x: red, green / blue, white quarters
    let quarters = pixelBuffer(400, 300) { x, y in y < 150 ? (x < 200 ? red : green) : (x < 200 ? blue : white) }
    let full = CGRect(x: 0, y: 0, width: 200, height: 150)
    let frame = WindowFrame(buffer(quarters, status: .complete, content: full, contentScale: 1, factor: 2))
    check("a new picture is read", frame?.contentRect == full && frame?.pixelsPerPoint == 2 && frame?.contentScale == 1)
    check("“nothing changed” isn't a picture", WindowFrame(buffer(quarters, status: .idle, content: full, contentScale: 1, factor: 2)) == nil)
    check("suspended or blank isn't either", [SCFrameStatus.blank, .suspended, .stopped].allSatisfy { WindowFrame(buffer(quarters, status: $0, content: full, contentScale: 1, factor: 2)) == nil })
    check("where the window is, if macOS doesn't say: all of it", WindowFrame(buffer(quarters, status: .complete, content: nil, contentScale: 1, factor: 2))?.contentRect == full)
    let tr = frame?.picture(of: CGRect(x: 100, y: 0, width: 100, height: 75)), bl = frame?.picture(of: CGRect(x: 0, y: 75, width: 100, height: 75))
    check("top right part", tr?.width == 200 && tr?.height == 150 && [color(tr, 2, 2), color(tr, 197, 147)] == ["green", "green"])
    check("bottom left part", bl?.width == 200 && [color(bl, 2, 2), color(bl, 197, 147)] == ["blue", "blue"])
    let mid = frame?.picture(of: CGRect(x: 50, y: 50, width: 100, height: 50))
    check("middle part, right way up", [color(mid, 5, 5), color(mid, 195, 5), color(mid, 5, 95), color(mid, 195, 95)] == ["red", "green", "blue", "white"])
    let over = frame?.picture(of: CGRect(x: 150, y: 100, width: 100, height: 100))
    check("window shrank: the rest stays empty", [color(over, 10, 10), color(over, 190, 10), color(over, 10, 190)] == ["white", "clear", "clear"], "\([color(over, 10, 10), color(over, 190, 10), color(over, 10, 190)])")
    // The window grew to 400×300 pt: macOS scales it down into the same picture
    let grown = WindowFrame(buffer(quarters, status: .complete, content: full, contentScale: 0.5, factor: 2))
    check("window grew: its part is found at the new scale", grown?.pixelRect(of: CGRect(x: 200, y: 0, width: 100, height: 75)) == CGRect(x: 200, y: 0, width: 100, height: 75))
    // The window is off-center in the picture
    let shifted = WindowFrame(buffer(quarters, status: .complete, content: CGRect(x: 10, y: 5, width: 180, height: 140), contentScale: 1, factor: 2))
    check("window not in the picture's corner", shifted?.pixelRect(of: CGRect(x: 0, y: 0, width: 20, height: 10)) == CGRect(x: 20, y: 10, width: 40, height: 20))
    check("log line holds only sizes", frame?.summary(of: CGRect(x: 100, y: 0, width: 100, height: 75)) == "400×300 px, window at 0,0 200×150 pt, scale 1.0 × 2.0, part 100,0 100×75 pt = 200,0 200×150 px", frame?.summary(of: CGRect(x: 100, y: 0, width: 100, height: 75)) ?? "nil")

    // MARK: The pin
    func solid(_ c: NSColor, _ w: Int, _ h: Int) -> CGImage {
        let x = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        x.setFillColor(c.cgColor); x.fill(CGRect(x: 0, y: 0, width: w, height: h)); return x.makeImage()!
    }
    func nsimage(_ cg: CGImage, _ size: CGSize) -> NSImage { let i = NSImage(size: size); i.addRepresentation(NSBitmapImageRep(cgImage: cg)); return i }
    func now(_ pin: PinnedScreenshotWindow, _ x: Int, _ y: Int) -> String { color(pin.image.cgImage(forProposedRect: nil, context: nil, hints: nil), x, y) }
    let pinSize = CGSize(width: 240, height: 120), offscreen = CGPoint(x: -6000, y: -6000)
    let redShot = nsimage(solid(NSColor(srgbRed: 1, green: 0, blue: 0, alpha: 1), 480, 240), pinSize)
    let greenCG = solid(NSColor(srgbRed: 0, green: 1, blue: 0, alpha: 1), 480, 240)
    var feeds: [StandInFeed] = []
    let whole = PinSource(windowID: 1, part: CGRect(origin: CGPoint(x: 20, y: 30), size: pinSize), placement: CGRect(origin: .zero, size: pinSize))
    let pin = PinnedScreenshotWindow(image: redShot, initialAppKitOrigin: offscreen, pointSize: pinSize, source: whole, makeFeed: { _ in let f = StandInFeed(); feeds.append(f); return f })
    pin.show()
    check("a new pin isn't live", !pin.isLive && feeds.isEmpty && now(pin, 10, 10) == "red")
    pin.setLive(true)
    check("switched on: starts following", pin.isLive && feeds.count == 1 && feeds[0].calls == ["start"])
    feeds[0].onPicture?(greenCG)
    check("shows the new picture", now(pin, 10, 10) == "green" && pin.image.size == pinSize)
    var read: NSImage?
    pin.onExtractOCR = { read = $0 }
    let panel = NSApp.windows.first { $0.frame.origin.x < -5000 && $0.contentView?.menu != nil }!
    let menu = panel.contentView!.menu!
    func item(_ title: String) -> NSMenuItem? { menu.items.first { $0.title == title } }
    NSApp.sendAction(item("Extract Text or QR Code")!.action!, to: item("Extract Text or QR Code")!.target, from: nil)
    check("Extract Text reads what the pin shows now", read === pin.image && now(pin, 10, 10) == "green")
    check("menu: Live is ticked", item("Live")?.state == .on)
    func render(_ file: String) {
        for b in panel.contentView!.subviews where b is NSButton { b.alphaValue = 1 }
        spin(0.3)
        savePicture(of: panel, file)
    }
    render("pin-live")
    NSApp.sendAction(item("Live")!.action!, to: item("Live")!.target, from: nil)
    check("switched off in the menu: stops, keeps the last picture", !pin.isLive && feeds[0].calls == ["start", "stop"] && now(pin, 10, 10) == "green" && item("Live")?.state == .off)
    feeds[0].onPicture?(solid(.blue, 480, 240))
    check("a late picture changes nothing", now(pin, 10, 10) == "green")
    render("pin-still")
    pin.setLive(true)
    feeds[1].onEnd?(.stoppedByUser)
    check("ended by itself: not live any more", !pin.isLive && item("Live")?.state == .off)
    pin.setLive(true)
    check("can be switched on again", pin.isLive && feeds.count == 3 && feeds[2].calls == ["start"])
    pin.closeSelf()
    check("closing the pin stops it", !pin.isLive && feeds[2].calls == ["start", "stop"])
    let still = PinnedScreenshotWindow(image: redShot, initialAppKitOrigin: offscreen, pointSize: pinSize, source: nil, makeFeed: { _ in StandInFeed() })
    still.setLive(true)
    check("no window known: can't go live", !still.isLive)
    // Part of the pin only: the selection went past the window's edge
    let partial = PinSource(windowID: 1, part: CGRect(x: 0, y: 0, width: 120, height: 60), placement: CGRect(x: 0, y: 0, width: 120, height: 60))
    let feed = StandInFeed()
    let edge = PinnedScreenshotWindow(image: redShot, initialAppKitOrigin: offscreen, pointSize: pinSize, source: partial, makeFeed: { _ in feed })
    edge.setLive(true)
    feed.onPicture?(solid(NSColor(srgbRed: 0, green: 1, blue: 0, alpha: 1), 240, 120))
    check("beyond the window, the pin keeps its first picture", [now(edge, 10, 10), now(edge, 400, 10), now(edge, 10, 200)] == ["green", "red", "red"], "\([now(edge, 10, 10), now(edge, 400, 10), now(edge, 10, 200)])")
    edge.closeSelf()
    check("nothing to say when the user stopped it in the menu bar", PinFeedEnd.stoppedByUser.message == nil && PinFeedEnd.windowClosed.message != nil && PinFeedEnd.notAllowed.message != nil)
}
