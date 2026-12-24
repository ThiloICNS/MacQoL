import Cocoa
import WebKit

/// Long pins: joining the pictures of a page that's being scrolled. With made-up pages, and with real ones that WebKit
/// draws where nobody sees them. Captures nothing.
func testJoinedPages() {
    let page = Canvas.page(width: 1400, height: 9000, seed: 7)

    // MARK: Things in front of the page
    let header = Overlay(CGRect(x: 0, y: 0, width: 1400, height: 120), .bar(1400, 120, "Header · Search · Sign in"))
    let footer = Overlay(CGRect(x: 0, y: 1340, width: 1400, height: 160), .bar(1400, 160, "Write a message"))
    let sidebar = Overlay(CGRect(x: 0, y: 0, width: 336, height: 1500), .sidebar(336, 1500))
    let pill = Overlay(CGRect(x: 600, y: 140, width: 200, height: 50), .bar(200, 50, "Today"))
    let button = Overlay(CGRect(x: 1200, y: 1200, width: 90, height: 90), .bar(90, 90, "↓"))
    let scenes: [(name: String, scene: Scene)] = [
        ("plain page", Scene(page: page)),
        ("header, footer and a blinking cursor", Scene(page: page, overlays: [header, footer], cursor: CGPoint(x: 60, y: 1400))),
        ("header, sidebar and scroll bar", Scene(page: page, overlays: [sidebar, header], hasScrollBar: true)),
        ("chat: something floating, and what's under the mouse lights up",
         Scene(page: page, overlays: [header, footer, pill, button], hasScrollBar: true, cursor: CGPoint(x: 60, y: 1400), mouse: 700))
    ]
    for (name, scene) in scenes {
        for (speed, step) in [("slowly", 60), ("normally", 400), ("fast", 900)] {
            var ride = Ride(scene)
            ride.scroll(to: scene.end, by: 1...step)
            // Where something floats in front of the page, the edges of it may leave traces, the more the faster
            let traces = [60: 0.01, 400: 1, 900: 3][step]!
            ride.check("\(name), scrolled \(speed)", allowing: scene.mouse == nil ? 0 : traces)
        }
    }

    var night = Ride(Scene(page: page.inverted, overlays: [Overlay(header.rect, header.picture.inverted), Overlay(footer.rect, footer.picture.inverted)]))
    night.scroll(to: night.scene.end, by: 5...280)
    night.check("light text on black")

    // MARK: Up, down and too fast
    let all = Scene(page: page, overlays: [header, footer])
    var ride = Ride(all, from: 3000)
    ride.scroll(to: 4200, by: 20...300)
    ride.scroll(to: 1100, by: 20...300)
    ride.scroll(to: 5600, by: 20...300)
    ride.check("started in the middle, scrolled down, up and down again")

    ride = Ride(all)
    ride.scroll(to: 1500, by: 20...300)
    ride.jump(to: 4500)
    check("too fast: that's noticed", ride.steps.last == .lost, "\(ride.steps.suffix(3))")
    ride.jump(to: 5200)
    ride.scroll(to: 1800, by: 100...300)
    check("scrolled back: goes on where it was", ride.steps.last != .lost && ride.steps.contains(.lost))
    ride.scroll(to: 3000, by: 20...300)
    ride.check("nothing's missing and nothing's wrong after that")

    ride = Ride(all)
    ride.scroll(to: 2000, by: 20...300)
    ride.jump(to: 7000)
    ride.check("scrolled on too fast: ends where the gap would be", to: 2000)

    var mistaken: [String] = []
    for seed in 1...4 {
        let page = Canvas.page(width: 1400, height: 9000, seed: UInt64(seed))
        for target in stride(from: 3000, to: 7400, by: 400) {
            var ride = Ride(Scene(page: page, overlays: [header, footer]))
            ride.scroll(to: 1000, by: 100...300)
            ride.jump(to: target)
            if ride.steps.last != .lost { mistaken.append("\(seed): \(target)") }
        }
    }
    check("a jump to somewhere else is never taken for scrolling", mistaken.isEmpty, "\(mistaken)")

    ride = Ride(all)
    for _ in 0..<5 { ride.jump(to: 0) }
    check("not scrolled: just the picture", ride.joiner.picture()?.height == 1500 && ride.joiner.counts.moved == 0)

    ride = Ride(all)
    ride.scroll(to: 1200, by: 20...300)
    let halfway = Canvas(ride.joiner.picture()!), kept = ride.joiner.picture()!
    ride.scroll(to: 2600, by: 20...300)
    check("a picture taken halfway doesn't change any more", Canvas(kept).data == halfway.data && kept.height == 2700)
    let middle = Canvas(ride.joiner.picture(of: 700..<1900)!), all2 = Canvas(ride.joiner.picture()!)
    check("any part of the page can be had, as far as it's known", middle.data == all2.cropped(0..<1400, 700..<1900).data && ride.joiner.picture(of: 9000..<9100) == nil && ride.joiner.picture(of: -50..<100)?.height == 100)
    ride.check("and it can go on after that")

    // MARK: Pages that mislead
    var repeating = page
    for y in [900, 2300, 3700, 5100] { repeating.draw(.gradient(1200, 420), at: CGPoint(x: 100, y: y)) }
    for y in stride(from: 6000, to: 7200, by: 60) { repeating.draw(.bar(1200, 60, "same    same    same"), at: CGPoint(x: 100, y: y)) }
    ride = Ride(Scene(page: repeating, overlays: [header]))
    ride.scroll(to: ride.scene.end, by: 5...280)
    ride.check("the same picture and table row again and again")

    ride = Ride(Scene(page: repeating, overlays: [header], isNoisy: true))
    ride.scroll(to: ride.scene.end, by: 5...280)
    ride.check("pictures with a trace of noise that's never the same", tolerance: 3)

    // Pictures that are gray boxes until they've been on screen for a while
    var loading = page
    let places = [700, 1900, 2600, 3900, 5400, 6900]
    for y in places { loading.draw(.solid(1200, 440, 0xFFE8_E8E8), at: CGPoint(x: 100, y: y)) }
    ride = Ride(Scene(page: loading, overlays: [header]))
    var loaded = Set<Int>()
    while ride.offset < ride.scene.end {
        ride.scroll(to: min(ride.scene.end, ride.offset + 150), by: 10...150)
        for y in places where y < ride.offset + 1300 && !loaded.contains(y) {
            loaded.insert(y)
            ride.scene.page.draw(.gradient(1200, 440, hue: CGFloat(y % 100) / 100), at: CGPoint(x: 100, y: y))
        }
    }
    ride.jump(to: ride.scene.end)
    ride.check("pictures that load while scrolling", allowing: 0.02)

    // MARK: Sizes
    for (w, h) in [(40, 64), (47, 300), (80, 60), (200, 90), (321, 120)] {
        let part = Canvas.page(width: w, height: 3000, seed: 5, size: 16)
        var ride = Ride(Scene(page: part, height: h))
        ride.scroll(to: 900, by: 1...max(1, h / 5))
        ride.check("a small area, \(w)×\(h)", ignoring: w >= 320 ? 40 : 0)
    }
    ride = Ride(Scene(page: Canvas.page(width: 32, height: 600, seed: 5, size: 16), height: 32))
    ride.scroll(to: 300, by: 1...10)
    check("the smallest area does no harm", (ride.joiner.picture()?.width ?? 32) == 32)
    let tiny = Canvas.solid(31, 200, 0xFFFF_FFFF)
    check("too small to make anything of", tiny.withFrame { PageJoiner($0) } == nil)

    let endless = Canvas.page(width: 300, height: 34_000, seed: 3, size: 16, hasGaps: false)
    ride = Ride(Scene(page: endless, height: 600))
    ride.scroll(to: 33_000, by: 60...120, until: .full)
    let longest = ride.joiner.picture()
    check("stops when it's as long as it can get", ride.steps.last == .full && (longest?.height ?? 0) > 31_000 && (longest?.height ?? 0) <= PageJoiner.maxHeight, "\(longest?.height ?? 0)")

    var clear = page
    for i in clear.data.indices where clear.data[i] == 0xFFFF_FFFF { clear.data[i] = 0x8080_8080 }
    ride = Ride(Scene(page: clear))
    ride.scroll(to: 2000, by: 20...300)
    let seeThrough = ride.joiner.picture()
    check("a see-through window stays that way", seeThrough?.alphaInfo == .premultipliedFirst && Canvas(seeThrough!).data.contains(0x8080_8080))
    check("an opaque one has no alpha", longest?.alphaInfo == .noneSkipFirst)

    // MARK: Speed
    let large = Canvas.page(width: 2880, height: 6000, seed: 2)
    ride = Ride(Scene(page: large, height: 1800))
    ride.scroll(to: ride.scene.end, by: 50...150)
    ride.check("a large area")
    note("a 2880×1800 picture takes \(ride.time)")

    testRealPages()
}

/// The same page twice: scrolled through, picture by picture, and in one tall picture.
private func testRealPages() {
    let body = Handbook.html
    for (name, style, isSeeThrough) in [("a page with header and sidebar", "header{background:#f3f5f8}", false),
                                        ("one with a see-through header", "header{background:rgba(255,255,255,.7);-webkit-backdrop-filter:blur(12px)}", true)] {
        let web = WebPage(size: NSSize(width: 900, height: 640), html: body.replacingOccurrences(of: "/*style*/", with: style))
        let end = web.number("document.documentElement.scrollHeight") - 640
        let start = web.picture()
        guard let joiner = start.withFrame(scale: 2, { PageJoiner($0) }) else { return check("WebKit: \(name)", false, "\(start.width)×\(start.height)") }
        var y = 0.0, lost = 0, random = Random(3)
        while y < end {
            y = min(end, y + Double(random.next(10...150)))
            web.scroll(to: y)
            if web.picture().withFrame(scale: 2, { joiner.add($0) }) == .lost { lost += 1 }
        }
        let long = joiner.picture().map { Canvas($0) }
        let tall = web.tallPicture()
        let differing = long.map { $0.rowsDiffering(from: tall, columns: 0..<(tall.width - 40), tolerance: 12, atLeast: 8) }
        long.map { savePicture($0.image, "joined-\(isSeeThrough ? "see-through" : "solid")") }
        let count = differing?.count ?? .max
        check("WebKit: \(name)", lost == 0 && long?.height == tall.height && count <= (isSeeThrough ? tall.height / 200 : 0),
              "\(long?.height ?? 0) of \(tall.height) rows, \(count) differ, \(lost) lost; \(joiner.summary)")
        if let long, let first = differing?.first { savePicture(long.besides(tall, around: first), "wrong-WebKit-\(isSeeThrough)") }
    }
}

// MARK: - Pictures

private extension PageJoiner {
    /// All of the page.
    func picture() -> CGImage? { picture(of: top..<bottom) }
}

private struct Random {
    private var state: UInt64
    init(_ seed: UInt64) { state = seed }
    mutating func next(_ range: ClosedRange<Int>) -> Int {
        state = state &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
        return range.lowerBound + Int((state >> 33) % UInt64(range.count))
    }
}

/// A picture as plain pixels.
struct Canvas {
    let width: Int, height: Int
    var data: [UInt32]

    static func solid(_ width: Int, _ height: Int, _ color: UInt32) -> Canvas {
        Canvas(width: width, height: height, data: Array(repeating: color, count: width * height))
    }

    init(width: Int, height: Int, data: [UInt32]) {
        self.width = width; self.height = height; self.data = data
    }

    init(_ image: CGImage) {
        self = .drawn(image.width, image.height, isClear: true) { $0.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height)) }
    }

    static func drawn(_ width: Int, _ height: Int, isClear: Bool = false, _ draw: (CGContext) -> Void) -> Canvas {
        var canvas = solid(width, height, isClear ? 0 : 0xFFFF_FFFF)
        canvas.data.withUnsafeMutableBytes {
            draw(CGContext(data: $0.baseAddress, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4,
                           space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue)!)
        }
        return canvas
    }

    /// Drawn with AppKit, from the top left.
    private static func painted(_ width: Int, _ height: Int, _ paint: () -> Void) -> Canvas {
        drawn(width, height) { context in
            context.translateBy(x: 0, y: CGFloat(height)); context.scaleBy(x: 1, y: -1)
            NSGraphicsContext.saveGraphicsState()
            NSGraphicsContext.current = NSGraphicsContext(cgContext: context, flipped: true)
            paint()
            NSGraphicsContext.restoreGraphicsState()
        }
    }

    static func bar(_ width: Int, _ height: Int, _ text: String) -> Canvas {
        painted(width, height) {
            NSColor(srgbRed: 0.92, green: 0.94, blue: 0.97, alpha: 1).setFill(); NSRect(x: 0, y: 0, width: width, height: height).fill()
            NSColor.gray.setFill(); NSRect(x: 0, y: height - 2, width: width, height: 2).fill()
            (text as NSString).draw(at: NSPoint(x: 24, y: height / 2 - 18), withAttributes: [.font: NSFont.boldSystemFont(ofSize: 28)])
        }
    }

    static func sidebar(_ width: Int, _ height: Int) -> Canvas {
        painted(width, height) {
            NSColor(srgbRed: 0.97, green: 0.96, blue: 0.93, alpha: 1).setFill(); NSRect(x: 0, y: 0, width: width, height: height).fill()
            NSColor.lightGray.setFill(); NSRect(x: width - 2, y: 0, width: 2, height: height).fill()
            for i in 0..<(height / 90) { ("Channel \(i * 7919 % 100)" as NSString).draw(at: NSPoint(x: 24, y: 130 + i * 70), withAttributes: [.font: NSFont.systemFont(ofSize: 26)]) }
        }
    }

    static func gradient(_ width: Int, _ height: Int, hue: CGFloat = 0.6) -> Canvas {
        painted(width, height) {
            NSGradient(starting: NSColor(hue: hue, saturation: 0.7, brightness: 0.7, alpha: 1), ending: NSColor(hue: hue + 0.4, saturation: 0.6, brightness: 0.95, alpha: 1))!
                .draw(in: NSRect(x: 0, y: 0, width: width, height: height), angle: 60)
        }
    }

    /// Paragraphs, headings, tables with rows that repeat, empty space and pictures.
    static func page(width: Int, height: Int, seed: UInt64, size: CGFloat = 28, hasGaps: Bool = true) -> Canvas {
        var random = Random(seed)
        let words = "window layout clipboard shelf mouse scroll page picture header menu light shadow button number table value small large every other before after under above".split(separator: " ")
        let line = Int(size * 1.5)
        let margin = width > 200 ? 40 : 2
        func text(_ string: String, _ y: Int, _ font: NSFont) { (string as NSString).draw(at: NSPoint(x: margin, y: y), withAttributes: [.font: font]) }
        // The sidebar is 336 wide, so the text starts right of it
        let left = width > 1000 ? 340 : 0
        return painted(width, height) {
            let shift = NSAffineTransform(); shift.translateX(by: CGFloat(left), yBy: 0); shift.concat()
            var y = width > 1000 ? 160 : 8
            let start = y
            while y < height - 80 {
                switch y == start ? 9 : random.next(0...9) {
                case 0: text("Heading \(random.next(0...900))", y, .boldSystemFont(ofSize: size * 1.5)); y += line * 2
                case 1: for i in 0..<6 { text("Row   same   same   \(i == 5 ? random.next(0...99) : 1)", y, .systemFont(ofSize: size)); y += line }
                case 2: y += hasGaps ? random.next(100...260) : line
                case 3:
                    Canvas.gradient(max(20, width - left - 120), line * 6, hue: CGFloat(random.next(0...9)) / 10).paint(at: NSPoint(x: margin, y: y)); y += line * 7
                default:
                    for _ in 0..<random.next(3...7) { text((0..<random.next(5...9)).map { _ in String(words[random.next(0...(words.count - 1))]) }.joined(separator: " "), y, .systemFont(ofSize: size)); y += line }
                    y += line
                }
            }
        }
    }

    private func paint(at point: NSPoint) {
        NSImage(cgImage: image, size: NSSize(width: width, height: height)).draw(in: NSRect(x: point.x, y: point.y, width: CGFloat(width), height: CGFloat(height)), from: .zero, operation: .copy, fraction: 1, respectFlipped: true, hints: [.interpolation: NSNumber(value: NSImageInterpolation.none.rawValue)])
    }

    var image: CGImage {
        var data = data
        return data.withUnsafeMutableBytes {
            CGContext(data: $0.baseAddress, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                      bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue)!.makeImage()!
        }
    }

    func cropped(_ columns: Range<Int>, _ rows: Range<Int>) -> Canvas {
        var part = Canvas.solid(columns.count, rows.count, 0)
        for (i, y) in rows.enumerated() {
            part.data.replaceSubrange((i * columns.count)..<((i + 1) * columns.count), with: data[(y * width + columns.lowerBound)..<(y * width + columns.upperBound)])
        }
        return part
    }

    /// Its colors the other way round.
    var inverted: Canvas {
        Canvas(width: width, height: height, data: data.map { ($0 & 0xFF00_0000) | (~$0 & 0x00FF_FFFF) })
    }

    mutating func draw(_ other: Canvas, at point: CGPoint) {
        let x = Int(point.x), count = min(other.width, width - x)
        for y in 0..<other.height where Int(point.y) + y < height {
            let target = (Int(point.y) + y) * width + x
            data.replaceSubrange(target..<(target + count), with: other.data[(y * other.width)..<(y * other.width + count)])
        }
    }

    func withFrame<T>(scale: CGFloat = 2, _ use: (PageFrame) -> T) -> T {
        data.withUnsafeBufferPointer { use(PageFrame(width: width, height: height, rowLength: width, pixels: $0.baseAddress!, scale: scale)) }
    }

    /// The rows in which at least so many pixels differ by more than `tolerance`.
    func rowsDiffering(from other: Canvas, columns: Range<Int>, tolerance: Int = 0, atLeast: Int = 1, except: [CGRect] = []) -> [Int] {
        guard width == other.width else { return Array(0..<height) }
        return (0..<min(height, other.height)).filter { y in
            var count = 0
            for x in columns where data[y * width + x] != other.data[y * width + x] {
                let a = data[y * width + x], b = other.data[y * width + x]
                let differs = [0, 8, 16].contains { abs(Int((a >> $0) & 255) - Int((b >> $0) & 255)) > tolerance }
                if differs, !except.contains(where: { $0.contains(CGPoint(x: x, y: y)) }) { count += 1 }
                if count >= atLeast { return true }
            }
            return false
        }
    }

    /// Part of this picture and of `other`, next to each other, for looking at what's wrong.
    func besides(_ other: Canvas, around row: Int) -> CGImage {
        let rows = 900, start = max(0, min(row - 200, min(height, other.height) - rows))
        var both = Canvas.solid(width * 2 + 20, rows, 0xFFFF_0000)
        for (canvas, x) in [(self, 0), (other, width + 20)] {
            for y in 0..<min(rows, canvas.height - start) {
                both.data.replaceSubrange((y * both.width + x)..<(y * both.width + x + width), with: canvas.data[((start + y) * width)..<((start + y + 1) * width)])
            }
        }
        return both.image
    }
}

/// Something that stays where it is while the page moves.
struct Overlay {
    let rect: CGRect
    let picture: Canvas
    init(_ rect: CGRect, _ picture: Canvas) { self.rect = rect; self.picture = picture }
}

/// A page behind a window.
struct Scene {
    var page: Canvas
    var overlays: [Overlay] = []
    var hasScrollBar = false
    var cursor: CGPoint?
    /// Where the mouse is: what's under it lights up, 120 rows of the page at a time.
    var mouse: Int?
    var isNoisy = false
    var height = 1500
    var end: Int { page.height - height }

    /// What's on screen as picture number `n`, scrolled to `offset`.
    func picture(at offset: Int, _ n: Int) -> Canvas {
        let w = page.width
        var picture = Canvas(width: w, height: height, data: Array(page.data[(offset * w)..<((offset + height) * w)]))
        if let lit = lit(at: offset) {
            for i in (lit.lowerBound * w)..<(lit.upperBound * w) where picture.data[i] == 0xFFFF_FFFF { picture.data[i] = 0xFFEE_F4FF }
        }
        for overlay in overlays { picture.draw(overlay.picture, at: overlay.rect.origin) }
        if let cursor, n % 2 == 0 { picture.draw(.solid(3, 34, 0xFF00_0000), at: cursor) }
        if hasScrollBar {
            let length = max(60, height * height / page.height)
            picture.draw(.solid(14, length, 0xFF9A_9A9A), at: CGPoint(x: w - 18, y: (height - length) * offset / max(1, end)))
        }
        if isNoisy {
            // Only in pictures
            for i in stride(from: n % 3, to: picture.data.count, by: 3) {
                let color = picture.data[i], blue = Int(color & 0xFF), red = Int((color >> 16) & 0xFF)
                if abs(blue - red) > 12, blue < 255 { picture.data[i] += 1 }
            }
        }
        return picture
    }

    /// The rows on screen that are lit up.
    func lit(at offset: Int) -> Range<Int>? {
        mouse.map { mouse in
            let start = (offset + mouse) / 120 * 120 - offset
            return max(0, start)..<min(height, start + 120)
        }
    }

    /// The long picture from the top of `first` to the end of `last`: what stays put comes once, at the top or the end.
    func truth(from first: Int, to last: Int) -> Canvas {
        let w = page.width
        var long = Canvas(width: w, height: last - first + height, data: Array(page.data[(first * w)..<((last + height) * w)]))
        for overlay in overlays {
            if overlay.rect.minX == 0, overlay.rect.height >= CGFloat(height) { // A sidebar goes on empty
                let empty = Canvas(width: overlay.picture.width, height: 1, data: Array(overlay.picture.data[0..<overlay.picture.width]))
                for y in 0..<long.height { long.draw(empty, at: CGPoint(x: 0, y: y)) }
            }
            let isBelow = overlay.rect.minY > CGFloat(height) / 2
            long.draw(overlay.picture, at: CGPoint(x: overlay.rect.minX, y: overlay.rect.minY + (isBelow ? CGFloat(last - first) : 0)))
        }
        return long
    }
}

/// Scrolls through a scene and joins what's on screen.
struct Ride {
    var scene: Scene
    let joiner: PageJoiner
    private(set) var offset: Int
    private(set) var steps: [PageJoiner.Step] = []
    private var first: Int, last: Int
    private var count = 1, random = Random(99)
    private var times: [Double] = []

    init(_ scene: Scene, from start: Int = 0) {
        self.scene = scene
        offset = start; first = start; last = start
        joiner = scene.picture(at: start, 1).withFrame { PageJoiner($0)! }
    }

    mutating func jump(to target: Int) {
        offset = target
        count += 1
        let picture = scene.picture(at: offset, count), start = Date()
        steps.append(picture.withFrame { joiner.add($0) })
        times.append(Date().timeIntervalSince(start) * 1000)
        if steps.last != .lost, steps.last != .full { first = min(first, offset); last = max(last, offset) }
    }

    mutating func scroll(to target: Int, by range: ClosedRange<Int>, until end: PageJoiner.Step? = nil) {
        while offset != target, end == nil || steps.last != end {
            let step = random.next(range)
            jump(to: target > offset ? min(target, offset + step) : max(target, offset - step))
        }
    }

    var time: String { String(format: "%.1f ms, at most %.1f", times.reduce(0, +) / Double(times.count), times.max()!) }

    /// Compares the long picture with what it has to be, except where something floats in front of the page at the first
    /// or last place. Allows for some percent of the pixels to be wrong.
    func check(_ name: String, to end: Int? = nil, tolerance: Int = 0, ignoring edge: Int? = nil, allowing: Double = 0) {
        guard let image = joiner.picture() else { return MacQoLTests_check(name, false, "no long picture") }
        let long = Canvas(image), truth = scene.truth(from: first, to: end ?? last)
        let floating = scene.overlays.filter { $0.rect.width < CGFloat(scene.page.width) / 2 && $0.rect.height < CGFloat(scene.height) }.flatMap { overlay in
            [overlay.rect, overlay.rect.offsetBy(dx: 0, dy: CGFloat(long.height - scene.height))].map { $0.insetBy(dx: -16, dy: -100) }
        }
        // What was under the mouse at first and at last may be lit up
        let lit = [first, offset].compactMap { place in
            scene.lit(at: place).map { CGRect(x: 0, y: place - first + $0.lowerBound, width: long.width, height: $0.count) }
        }
        let cursor = scene.cursor.map { [CGRect(x: $0.x, y: $0.y + CGFloat(long.height - scene.height), width: 3, height: 34)] } ?? []
        let columns = 0..<(long.width - (edge ?? (scene.hasScrollBar ? 48 : 0))), except = floating + cursor + lit
        let differing = long.rowsDiffering(from: truth, columns: columns, tolerance: tolerance, except: except)
        var share = 0.0
        if !differing.isEmpty, long.height == truth.height {
            var wrong = 0
            for y in differing {
                for x in columns where long.data[y * long.width + x] != truth.data[y * long.width + x] && !except.contains(where: { $0.contains(CGPoint(x: x, y: y)) }) { wrong += 1 }
            }
            share = Double(wrong) * 100 / Double(long.data.count)
        }
        let isRight = long.height == truth.height && share <= allowing && (allowing > 0 || differing.isEmpty)
        MacQoLTests_check(name, isRight, differing.isEmpty && isRight ? "" : "\(long.height) of \(truth.height) rows, \(String(format: "%.2f", share))% wrong in \(differing.count) rows from \(differing.first ?? 0) on; \(joiner.summary)")
        if !isRight { savePicture(long.besides(truth, around: differing.first ?? 0), "wrong-\(name.filter { $0.isLetter || $0.isNumber }.suffix(40))") }
    }
}

/// `check`, for where there's a method of that name.
private func MacQoLTests_check(_ name: String, _ ok: Bool, _ detail: String = "") {
    check(name, ok, detail)
}

// MARK: - Real pages

/// A page in WebKit that nobody sees.
private final class WebPage: NSObject, WKNavigationDelegate {
    private let view: WKWebView
    private let window: NSWindow
    private var isLoaded = false

    init(size: NSSize, html: String) {
        view = WKWebView(frame: NSRect(origin: .zero, size: size))
        window = NSWindow(contentRect: NSRect(x: -20000, y: -20000, width: size.width, height: size.height), styleMask: .borderless, backing: .buffered, defer: false)
        super.init()
        view.navigationDelegate = self
        window.contentView = view
        view.loadHTMLString(html, baseURL: nil)
        wait { self.isLoaded }
        spin(0.3)
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) { isLoaded = true }

    private func wait(_ condition: () -> Bool) {
        let end = Date().addingTimeInterval(20)
        while !condition(), Date() < end { RunLoop.main.run(mode: .default, before: Date().addingTimeInterval(0.01)) }
    }

    func number(_ script: String) -> Double {
        var result: Double?
        view.evaluateJavaScript(script) { value, _ in result = (value as? NSNumber)?.doubleValue ?? -1 }
        wait { result != nil }
        return result ?? -1
    }

    func scroll(to y: Double) { _ = number("window.scrollTo(0, \(y)); window.scrollY") }

    func picture() -> Canvas {
        var result: Canvas?
        let configuration = WKSnapshotConfiguration()
        configuration.afterScreenUpdates = true
        view.takeSnapshot(with: configuration) { image, _ in
            result = image?.cgImage(forProposedRect: nil, context: nil, hints: nil).map { Canvas($0) } ?? .solid(1, 1, 0)
        }
        wait { result != nil }
        return result ?? .solid(1, 1, 0)
    }

    /// All of the page at once.
    func tallPicture() -> Canvas {
        scroll(to: 0)
        view.setFrameSize(NSSize(width: view.frame.width, height: number("document.documentElement.scrollHeight")))
        spin(0.5)
        return picture()
    }
}

private enum Handbook {
    static let html = """
    <!doctype html><html lang="en"><head><meta charset="utf-8"><style>
    html{overflow-y:scroll}body{margin:0;font:16px -apple-system;color:#222;background:#fff}
    header{position:sticky;top:0;height:56px;display:flex;align-items:center;padding:0 24px;z-index:5;border-bottom:1px solid #ccc}/*style*/
    main{display:flex}nav{position:sticky;top:57px;width:190px;height:583px;padding:20px;box-sizing:border-box;background:#fafafa;align-self:flex-start}
    article{flex:1;padding:20px 30px}pre{background:#f0f0f0;padding:12px}td{border:1px solid #bbb;padding:6px 14px}
    .picture{height:220px;margin:16px 0;background:linear-gradient(120deg,#36a,#c63 60%,#fd6)}
    </style></head><body><header><b>Handbook</b>&nbsp;· Search · Sign in</header><main><nav>Start<br>Install<br>Windows<br>Clipboard<br>Pins</nav><article id="a"></article></main><script>
    let s=5;const r=n=>{s=(s*48271)%2147483647;return s%n},w="window layout clipboard shelf mouse scroll page picture menu light shadow number table value small large every other before after".split(" ");
    let h="";for(let i=0;i<24;i++){const k=i%6;if(k==0)h+=`<h2>Part ${i}</h2>`;else if(k==2)h+=`<pre>for x in 0..&lt;${r(90)} {\\n    print(${r(900)})\\n}</pre>`;else if(k==3)h+="<table>"+"<tr><td>same</td><td>same</td><td>same</td></tr>".repeat(5)+`<tr><td>${r(99)}</td><td>${r(99)}</td><td>x</td></tr></table>`;else if(k==4)h+=`<div class="picture"></div>`;else{h+="<p>";for(let j=0;j<60+r(50);j++)h+=w[r(w.length)]+" ";h+="</p>"}}
    a.innerHTML=h;
    </script></body></html>
    """
}
