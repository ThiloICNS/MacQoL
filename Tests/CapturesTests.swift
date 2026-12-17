import Cocoa

/// Filling the see-through areas of captured windows, on drawn stand-ins. Captures nothing.
func testCaptures() {
    let srgb = CGColorSpace(name: CGColorSpace.sRGB)!
    func gray(_ v: CGFloat, _ a: CGFloat = 1) -> CGColor { CGColor(colorSpace: srgb, components: [v, v, v, a])! }
    func rgb(_ r: CGFloat, _ g: CGFloat, _ b: CGFloat, _ a: CGFloat = 1) -> CGColor { CGColor(colorSpace: srgb, components: [r, g, b, a])! }
    func draw(_ w: Int, _ h: Int, alpha: Bool = true, _ body: (CGContext) -> Void) -> CGImage {
        let info = alpha ? CGImageAlphaInfo.premultipliedFirst.rawValue : CGImageAlphaInfo.noneSkipFirst.rawValue
        let c = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0, space: srgb, bitmapInfo: info | CGBitmapInfo.byteOrder32Little.rawValue)!
        body(c); return c.makeImage()!
    }
    /// Strokes like a line of text, `count` letters from `x`, `y`.
    func text(_ c: CGContext, _ color: CGColor, x: Int, y: Int, count: Int) {
        c.setFillColor(color)
        for i in 0..<count { c.fill(CGRect(x: x + i * 14, y: y, width: 3, height: 18)); c.fill(CGRect(x: x + i * 14, y: y + 8, width: 9, height: 3)) }
    }
    func rounded(_ c: CGContext, _ r: CGRect, _ radius: CGFloat, _ color: CGColor) {
        c.addPath(CGPath(roundedRect: r, cornerWidth: radius, cornerHeight: radius, transform: nil)); c.setFillColor(color); c.fillPath()
    }
    func popup(_ material: CGColor?, _ ink: CGColor, w: Int = 400, h: Int = 260) -> CGImage {
        draw(w, h) { c in
            if let material { rounded(c, CGRect(x: 0, y: 0, width: w, height: h), 26, material) }
            for line in 0..<5 { text(c, ink, x: 30, y: 30 + line * 44, count: 22) }
        }
    }
    func at(_ i: CGImage, _ x: Int, _ y: Int) -> (Int, Int, Int, Int) {
        let c = draw(i.width, i.height) { $0.draw(i, in: CGRect(x: 0, y: 0, width: i.width, height: i.height)) }
        let p = CFDataGetBytePtr(c.dataProvider!.data!)! + y * c.bytesPerRow + x * 4
        return (Int(p[2]), Int(p[1]), Int(p[0]), Int(p[3]))
    }
    func near(_ a: (Int, Int, Int, Int), _ b: (Int, Int, Int, Int), _ d: Int = 3) -> Bool { abs(a.0 - b.0) <= d && abs(a.1 - b.1) <= d && abs(a.2 - b.2) <= d && abs(a.3 - b.3) <= d }
    let between = (200, 70)  // between two lines of text (from the top left)
    let letter = (31, 260 - 30 - 5)

    // MARK: Pop-ups
    let darkPopup = popup(gray(0.2, 0.6), gray(1)), dark = WindowPicture.solid(darkPopup, inDarkMode: true)
    check("dark pop-up: solid, and dark", near(at(dark, between.0, between.1), (43, 43, 43, 255)), "\(at(darkPopup, between.0, between.1)) → \(at(dark, between.0, between.1))")
    check("its text stays white", near(at(dark, letter.0, letter.1), (255, 255, 255, 255)), "\(at(dark, letter.0, letter.1))")
    check("its rounded corners stay see-through", at(dark, 0, 0).3 == 0 && at(dark, 399, 0).3 == 0 && at(dark, 0, 259).3 == 0 && at(dark, 399, 259).3 == 0)
    check("…with a smooth edge", (0..<30).contains { x in (0..<30).contains { y in (40...215).contains(at(dark, x, y).3) } })
    let lightPopup = popup(gray(1, 0.7), gray(0)), light = WindowPicture.solid(lightPopup, inDarkMode: true)
    check("light pop-up on a dark Mac: stays light", near(at(light, between.0, between.1), (249, 249, 249, 255)), "\(at(light, between.0, between.1))")
    let glass = popup(gray(1, 0.08), gray(1, 0.85)), clear = WindowPicture.solid(glass, inDarkMode: false)
    check("clear glass with light text: dark behind it, also on a light Mac", at(clear, between.0, between.1).3 == 255 && at(clear, between.0, between.1).0 < 70, "\(at(clear, between.0, between.1))")
    let plainDark = draw(400, 260) { rounded($0, CGRect(x: 0, y: 0, width: 400, height: 260), 26, gray(0.5, 0.5)) }
    check("nothing to go by: like the rest of the Mac", at(WindowPicture.solid(plainDark, inDarkMode: true), 200, 70).0 < 90 && at(WindowPicture.solid(plainDark, inDarkMode: false), 200, 70).0 > 160)

    // MARK: Ordinary windows stay as they are
    let window = draw(900, 600) { c in
        rounded(c, CGRect(x: 0, y: 0, width: 900, height: 600), 24, gray(0.12)); for l in 0..<10 { text(c, gray(0.9), x: 60, y: 40 + l * 50, count: 50) }
    }
    var asked = 0
    check("ordinary window with rounded corners: unchanged", WindowPicture.solid(window, inDarkMode: true, onScreen: { asked += 1; return nil }) === window && asked == 0)
    let small = draw(120, 60) { rounded($0, CGRect(x: 0, y: 0, width: 120, height: 60), 12, gray(0.2)) }
    check("small one too", WindowPicture.solid(small, inDarkMode: true) === small)
    let area = draw(400, 260, alpha: false) { $0.setFillColor(gray(0.4)); $0.fill(CGRect(x: 0, y: 0, width: 400, height: 260)) }
    check("selected area: unchanged", WindowPicture.solid(area, inDarkMode: true) === area)

    // MARK: Sidebars: see-through, next to solid content
    func finder(_ side: CGColor, _ ink: CGColor, _ content: CGColor) -> CGImage {
        draw(1000, 600) { c in
            rounded(c, CGRect(x: 0, y: 0, width: 1000, height: 600), 24, side)
            c.setBlendMode(.copy); c.setFillColor(content); c.fill(CGRect(x: 300, y: 0, width: 676, height: 600)); c.setBlendMode(.normal)
            for l in 0..<11 { c.setFillColor(rgb(0, 0.48, 1)); c.fillEllipse(in: CGRect(x: 30, y: 30 + l * 50, width: 26, height: 26)); text(c, ink, x: 75, y: 34 + l * 50, count: 12) }
            for l in 0..<11 { text(c, ink, x: 340, y: 34 + l * 50, count: 40) }
        }
    }
    let fDark = WindowPicture.solid(finder(gray(0.25, 0.55), gray(0.95), gray(0.12)), inDarkMode: true), fLight = WindowPicture.solid(finder(gray(0.95, 0.6), gray(0.1), gray(1)), inDarkMode: false)
    check("dark window with a sidebar: the sidebar gets dark", at(fDark, 150, 10).3 == 255 && at(fDark, 150, 10).0 < 80, "\(at(fDark, 150, 10))")
    check("light window with a sidebar: light", at(fLight, 150, 10).3 == 255 && at(fLight, 150, 10).0 > 220, "\(at(fLight, 150, 10))")
    check("its content is untouched", near(at(fDark, 600, 10), (31, 31, 31, 255), 1) && near(at(fLight, 600, 10), (255, 255, 255, 255), 1))

    // MARK: As it looked on screen
    /// The pop-up as macOS shows it on something violet.
    func onViolet(_ popup: CGImage, dx: Int = 0) -> CGImage {
        draw(popup.width, popup.height, alpha: false) { c in
            c.setFillColor(rgb(0.4, 0.2, 0.8)); c.fill(CGRect(x: 0, y: 0, width: popup.width, height: popup.height)); c.draw(popup, in: CGRect(x: dx, y: 0, width: popup.width, height: popup.height))
        }
    }
    let screen = onViolet(darkPopup), shown = at(screen, between.0, between.1)
    var reports: [String] = []
    let exact = WindowPicture.solid(darkPopup, inDarkMode: true, report: { reports.append($0) }, onScreen: { asked += 1; return screen })
    check("the log says so, in numbers only", reports.count == 1 && reports[0].range(of: #"^400×260 px, 9\d\.\d% see-through \(mostly 60% opaque\), 0\.\d% empty: given its look on screen$"#, options: .regularExpression) != nil, reports.first ?? "none")
    func usesScreen(_ popup: CGImage, _ s: CGImage) -> Bool { var r = ""; _ = WindowPicture.solid(popup, inDarkMode: true, report: { r = $0 }, onScreen: { s }); return r.hasSuffix("its look on screen") }
    check("another place on screen: not used", !usesScreen(darkPopup, onViolet(popup(gray(0.9), gray(0)))) && !usesScreen(darkPopup, area))
    check("same pop-up, but moved: not used", !usesScreen(darkPopup, onViolet(darkPopup, dx: 5)))
    check("light one, and clear glass: used if they fit", usesScreen(lightPopup, onViolet(lightPopup)) && usesScreen(glass, onViolet(glass)) && !usesScreen(lightPopup, onViolet(darkPopup)) && !usesScreen(glass, onViolet(lightPopup)))
    check("nothing on it to compare by: plain background", !usesScreen(draw(400, 260) { rounded($0, CGRect(x: 0, y: 0, width: 400, height: 260), 26, gray(0.3, 0.3)) }, screen))
    check("known look: used as it is, corners still clean", asked == 1 && near(at(exact, between.0, between.1), shown) && near(at(exact, letter.0, letter.1), (255, 255, 255, 255)) && at(exact, 0, 0).3 == 0, "\(at(exact, between.0, between.1))")
    let other = draw(200, 130, alpha: false) { $0.setFillColor(rgb(1, 0, 0)); $0.fill(CGRect(x: 0, y: 0, width: 200, height: 130)) }
    check("picture of another size: not used", near(at(WindowPicture.solid(darkPopup, inDarkMode: true, onScreen: { other }), between.0, between.1), (43, 43, 43, 255)))

    // MARK: Glass that macOS leaves out altogether: only the text is there
    let bare = popup(nil, gray(1, 0.85))
    let bareSolid = WindowPicture.solid(bare, inDarkMode: true), bareExact = WindowPicture.solid(bare, inDarkMode: true, onScreen: { onViolet(bare) })
    check("only the text captured: all of it gets a background", at(bareSolid, between.0, between.1).3 == 255 && at(bareSolid, between.0, between.1).0 < 60 && at(bareSolid, 0, 0).3 == 255, "\(at(bareSolid, between.0, between.1))")
    check("…or the look on screen", near(at(bareExact, between.0, between.1), (102, 51, 204, 255)) && near(at(bareExact, letter.0, letter.1), at(onViolet(bare), letter.0, letter.1)))

    // MARK: Live pins: one picture after another
    var series = WindowPicture.Series(inDarkMode: false)
    check("live, nothing see-through: unchanged", series.solid(window) === window && series.filling == nil)
    let first = series.solid(darkPopup), kept = series.filling
    var said: [String] = []
    var loud = WindowPicture.Series(inDarkMode: true)
    for picture in [window, darkPopup, darkPopup] { _ = loud.solid(picture) { said.append($0) } }
    check("live: logged once, when it starts filling", said.count == 1 && said[0].hasSuffix("given a plain dark background"), said.first ?? "none")
    check("what a copy logs", WindowPicture.summary(of: dark).hasPrefix("400×260 px, 0.") && WindowPicture.summary(of: area) == "400×260 px, solid", WindowPicture.summary(of: dark))
    check("live, then see-through: filled", kept?.isDark == true && at(first, between.0, between.1).3 == 255)
    let blank = draw(400, 260) { rounded($0, CGRect(x: 0, y: 0, width: 400, height: 260), 26, gray(0.2, 0.6)) }
    check("live, text gone: same background, no flicker", near(at(series.solid(blank), between.0, between.1), at(first, between.0, between.1)) && series.filling == kept)

    // MARK: Which window was clicked, and whether it's all there
    func win(_ id: CGWindowID, _ r: CGRect, layer: Int = 0, alpha: Double = 1) -> PinSource.Window { .init(id: id, ownerPID: 10, layer: layer, alpha: alpha, bounds: r) }
    let menu = win(1, CGRect(x: 100, y: 100, width: 200, height: 130), layer: 101), behind = win(2, CGRect(x: 0, y: 0, width: 900, height: 700))
    let dock = win(3, CGRect(x: 0, y: 0, width: 1512, height: 982), layer: 20), bar = win(4, CGRect(x: 0, y: 0, width: 1512, height: 33), layer: 24)
    let here = CGPoint(x: 150, y: 150), menuSize = CGSize(width: 200, height: 130)
    check("clicked menu found by its size", PinSource.clicked(at: here, size: menuSize, windows: [menu, bar, dock, behind])?.id == 1)
    check("clicked window behind it found by its size", PinSource.clicked(at: here, size: CGSize(width: 900, height: 700), windows: [menu, bar, dock, behind])?.id == 2)
    check("in plain sight below Dock and menu bar windows", PinSource.isInPlainSight(win(5, CGRect(x: 50, y: 50, width: 300, height: 300)), windows: [bar, dock, win(5, CGRect(x: 50, y: 50, width: 300, height: 300)), behind]))
    check("covered by another window: not", !PinSource.isInPlainSight(behind, windows: [menu, win(6, CGRect(x: 0, y: 0, width: 400, height: 400)), behind]))
    check("closed or moved meanwhile: not", !PinSource.isInPlainSight(menu, windows: [behind]) && !PinSource.isInPlainSight(menu, windows: [win(1, CGRect(x: 101, y: 100, width: 200, height: 130), layer: 101)]))

    // MARK: A copy keeps its size
    let feed = StandInFeed(), size = CGSize(width: 200, height: 130), base = NSImage(size: size)
    base.addRepresentation(NSBitmapImageRep(cgImage: darkPopup))
    let pin = PinnedScreenshotWindow(image: base, initialAppKitOrigin: CGPoint(x: -6000, y: -6000), pointSize: size, source: PinSource(windowID: 1, part: CGRect(origin: .zero, size: size), placement: CGRect(origin: .zero, size: size)), makeFeed: { _ in feed })
    pin.setLive(true); feed.onPicture?(dark)
    let png = (pin.image.representations.first as! NSBitmapImageRep).representation(using: .png, properties: [:])!, back = NSBitmapImageRep(data: png)!
    check("copied live pin: 400×260 pixels at 200×130 points", back.pixelsWide == 400 && abs(back.size.width - 200) < 1 && abs(back.size.height - 130) < 1, "\(back.pixelsWide) px, \(back.size.width) pt")
    check("…and still solid with clean corners", back.cgImage.map { at($0, between.0, between.1).3 == 255 && at($0, 0, 0).3 == 0 } == true)
    pin.closeSelf()

    // MARK: Speed
    func ms(_ work: () -> Void) -> Double { let t = CFAbsoluteTimeGetCurrent(); for _ in 0..<5 { work() }; return (CFAbsoluteTimeGetCurrent() - t) / 5 * 1000 }
    let bigOpaque = draw(3444, 2260) { rounded($0, CGRect(x: 0, y: 0, width: 3444, height: 2260), 24, gray(0.2)) }, bigGlass = popup(gray(0.2, 0.6), gray(1), w: 3444, h: 2260), part = popup(gray(0.2, 0.6), gray(1), w: 1928, h: 804)
    var s2 = WindowPicture.Series(inDarkMode: true)
    note(String(format: "time: big opaque window %.1f ms, big see-through one %.1f ms, live part 1928×804 %.1f ms", ms { _ = WindowPicture.solid(bigOpaque, inDarkMode: true) }, ms { _ = WindowPicture.solid(bigGlass, inDarkMode: true) }, ms { _ = s2.solid(part) }))

    // For looking at: before and after on white and on blue
    let sheet = draw(1720, 1180) { c in
        c.setFillColor(gray(1)); c.fill(CGRect(x: 0, y: 590, width: 1720, height: 590)); c.setFillColor(rgb(0.2, 0.45, 0.7)); c.fill(CGRect(x: 0, y: 0, width: 1720, height: 590))
        for (i, p) in [darkPopup, dark, exact, light].enumerated() { for y in [165, 755] { c.draw(p, in: CGRect(x: 20 + i * 425, y: y, width: 400, height: 260)) } }
    }
    savePicture(sheet, "captures-before-after")
}
