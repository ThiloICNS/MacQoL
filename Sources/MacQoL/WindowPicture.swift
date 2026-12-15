import CoreGraphics

/// Makes pictures of single windows solid.
///
/// macOS captures a window without what shines through it from behind, so pop-ups, menus and sidebars come out
/// see-through. On another background than their own, such a picture looks wrong, up to light text on white. This
/// fills those areas, with the window as it looked on screen if that's known, and keeps its rounded corners.
enum WindowPicture {
    /// How a picture's see-through areas get filled.
    struct Filling: Equatable {
        /// The opacity (0–255) from which on something belongs to the window. What's fainter is the smooth edge
        /// of its outline.
        let solidFrom: Int
        /// Off if most of the picture is empty: then the window's outline can't be told from its opacity, and
        /// all of the picture gets filled.
        let keepsOutline: Bool
        /// Whether something dark goes behind it.
        let isDark: Bool
    }

    /// `image` without see-through areas, or `image` itself if it has none worth mentioning. `onScreen` is only
    /// asked if it has: for a picture of the same area as it looked on screen, where nothing is see-through. It's
    /// used only if it fits. `report` gets what was found and done, in numbers, for the log.
    static func solid(
        _ image: CGImage,
        inDarkMode: Bool,
        report: (String) -> Void = { _ in },
        onScreen: () -> CGImage? = { nil }
    ) -> CGImage {
        guard hasAlpha(image), let pixels = Pixels(image) else {
            report("\(image.width)×\(image.height) px, solid")
            return image
        }
        let survey = Survey(pixels)
        let found = "\(image.width)×\(image.height) px, \(survey.summary)"
        guard let filling = filling(for: pixels, survey, inDarkMode: inDarkMode) else {
            report("\(found): left as it is")
            return image
        }
        let plain = filling.isDark ? "a plain dark background" : "a plain light background"
        var screen: Pixels?
        if let picture = onScreen() {
            screen = Pixels(picture, space: pixels.context.colorSpace).flatMap { fits($0, pixels) ? $0 : nil }
            report("\(found): given " + (screen != nil ? "its look on screen" : "\(plain), the screen showed something else"))
        } else {
            report("\(found): given \(plain)")
        }
        fill(pixels, filling, onScreen: screen)
        return pixels.context.makeImage() ?? image
    }

    /// How see-through a picture is, for the log.
    static func summary(of image: CGImage) -> String {
        let summary = hasAlpha(image) ? Pixels(image).map { Survey($0).summary } ?? "unreadable" : "solid"
        return "\(image.width)×\(image.height) px, \(summary)"
    }

    /// Does the same for one picture after another of the same window. Once there was something to fill, it's
    /// filled the same way in all that follow, so that they don't flicker.
    struct Series {
        let inDarkMode: Bool
        private(set) var filling: Filling?

        init(inDarkMode: Bool) {
            self.inDarkMode = inDarkMode
        }

        /// `report` as above, but only when it starts filling.
        mutating func solid(_ image: CGImage, report: (String) -> Void = { _ in }) -> CGImage {
            guard hasAlpha(image), let pixels = Pixels(image) else { return image }
            if filling == nil {
                let survey = Survey(pixels)
                filling = WindowPicture.filling(for: pixels, survey, inDarkMode: inDarkMode)
                if let filling {
                    report("\(survey.summary): given a plain \(filling.isDark ? "dark" : "light") background")
                }
            }
            guard let filling else { return image }
            fill(pixels, filling, onScreen: nil)
            return pixels.context.makeImage() ?? image
        }
    }

    // MARK: - Pixels

    /// A picture's pixels as blue, green, red, alpha bytes, the colors already multiplied by the alpha.
    private final class Pixels {
        let context: CGContext
        let bytes: UnsafeMutablePointer<UInt8>
        let width: Int
        let height: Int
        let bytesPerRow: Int

        init?(_ image: CGImage, space: CGColorSpace? = nil) {
            let own = image.colorSpace.flatMap { $0.model == .rgb ? $0 : nil }
            guard let space = space ?? own ?? CGColorSpace(name: CGColorSpace.sRGB),
                  let context = CGContext(
                    data: nil, width: image.width, height: image.height, bitsPerComponent: 8, bytesPerRow: 0, space: space,
                    bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue
                  ),
                  let data = context.data else {
                return nil
            }
            context.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
            self.context = context
            bytes = data.assumingMemoryBound(to: UInt8.self)
            width = image.width
            height = image.height
            bytesPerRow = context.bytesPerRow
        }

        func alpha(_ x: Int, _ y: Int) -> Int {
            Int(bytes[y * bytesPerRow + x * 4 + 3])
        }
    }

    /// How opaque a picture is, from some 100,000 pixels spread over it.
    private struct Survey {
        /// Every how many pixels it looked.
        let step: Int
        private(set) var sampled = 0
        private(set) var visible = 0
        private(set) var seeThrough = 0
        /// The opacity (0–255) that most see-through pixels have.
        let usualAlpha: Int

        init(_ pixels: Pixels) {
            step = max(1, Int((Double(pixels.width * pixels.height) / 100_000).squareRoot()))
            var countByAlpha = [Int](repeating: 0, count: 256)
            for y in stride(from: 0, to: pixels.height, by: step) {
                for x in stride(from: 0, to: pixels.width, by: step) {
                    let alpha = pixels.alpha(x, y)
                    sampled += 1
                    guard alpha > 5 else { continue }
                    visible += 1
                    if alpha < 250 {
                        seeThrough += 1
                        countByAlpha[alpha] += 1
                    }
                }
            }
            usualAlpha = countByAlpha.indices.max { countByAlpha[$0] < countByAlpha[$1] } ?? 0
        }

        var summary: String {
            func percent(_ count: Int) -> String {
                String(format: "%.1f%%", Double(count) * 100 / Double(max(1, sampled)))
            }
            let usual = seeThrough > 0 ? " (mostly \(usualAlpha * 100 / 255)% opaque)" : ""
            return "\(percent(seeThrough)) see-through\(usual), \(percent(sampled - visible)) empty"
        }
    }

    private static func hasAlpha(_ image: CGImage) -> Bool {
        switch image.alphaInfo {
        case .none, .noneSkipFirst, .noneSkipLast: return false
        default: return true
        }
    }

    /// Nil if nothing needs filling: the smooth edges of an ordinary window's corners don't count.
    private static func filling(for pixels: Pixels, _ survey: Survey, inDarkMode: Bool) -> Filling? {
        guard survey.seeThrough * 50 > survey.visible else { return nil }
        let usual = survey.usualAlpha
        let step = survey.step

        // Text and symbols on the see-through area: much more solid than it, and close to it. Clearly light ones
        // ask for a dark background and the other way round; if they don't tell, it's like the rest of the Mac.
        let solid = usual + (255 - usual) / 2
        let reach = 6
        var light = 0
        var dark = 0
        for y in stride(from: 0, to: pixels.height, by: step) {
            for x in stride(from: reach, to: max(reach, pixels.width - reach), by: step) {
                let alpha = pixels.alpha(x, y)
                guard alpha >= solid, pixels.alpha(x - reach, y) < solid || pixels.alpha(x + reach, y) < solid else { continue }
                let pixel = pixels.bytes + y * pixels.bytesPerRow + x * 4
                let brightness = (114 * Int(pixel[0]) + 587 * Int(pixel[1]) + 299 * Int(pixel[2])) / 1000 * 255 / alpha
                if brightness > 180 {
                    light += 1
                } else if brightness < 75 {
                    dark += 1
                }
            }
        }
        let isDark: Bool
        if light > 2 * dark {
            isDark = true
        } else if dark > 2 * light {
            isDark = false
        } else {
            isDark = inDarkMode
        }
        return Filling(solidFrom: max(1, usual / 2), keepsOutline: survey.visible * 2 > survey.sampled, isDark: isDark)
    }

    /// Whether `screen` can be `window` with something shining through it. Where the window is opaque, both have to
    /// look the same; elsewhere, the screen can only be as much brighter as the window lets through. Off if there's
    /// too little to tell by.
    private static func fits(_ screen: Pixels, _ window: Pixels) -> Bool {
        guard screen.width == window.width, screen.height == window.height else { return false }
        let tolerance = 24
        var opaque = (compared: 0, alike: 0)
        var fairlyOpaque = (compared: 0, alike: 0)
        let step = max(1, Int((Double(window.width * window.height) / 100_000).squareRoot()))
        for y in stride(from: 0, to: window.height, by: step) {
            for x in stride(from: 0, to: window.width, by: step) {
                let alpha = window.alpha(x, y)
                guard alpha >= 128 else { continue }
                let w = window.bytes + y * window.bytesPerRow + x * 4
                let s = screen.bytes + y * screen.bytesPerRow + x * 4
                let isAlike = (0..<3).allSatisfy { channel in
                    let least = Int(w[channel])
                    return Int(s[channel]) >= least - tolerance && Int(s[channel]) <= least + 255 - alpha + tolerance
                }
                fairlyOpaque.compared += 1
                fairlyOpaque.alike += isAlike ? 1 : 0
                if alpha >= 230 {
                    opaque.compared += 1
                    opaque.alike += isAlike ? 1 : 0
                }
            }
        }
        let judged = opaque.compared >= 100 ? opaque : fairlyOpaque
        return judged.compared >= 100 && judged.alike * 10 >= judged.compared * 9
    }

    private static func fill(_ pixels: Pixels, _ filling: Filling, onScreen: Pixels?) {
        // About what macOS's own window backgrounds look like
        let background = filling.isDark ? 30 : 236
        for y in 0..<pixels.height {
            var pixel = pixels.bytes + y * pixels.bytesPerRow
            var screen = onScreen.map { $0.bytes + y * $0.bytesPerRow }
            for _ in 0..<pixels.width {
                let alpha = Int(pixel[3])
                let isInside = alpha > 0 || !filling.keepsOutline
                if isInside && (alpha < 255 || screen != nil) {
                    let solid = filling.keepsOutline ? min(255, alpha * 255 / filling.solidFrom) : 255
                    for channel in 0..<3 {
                        let color = screen.map { Int($0[channel]) } ?? Int(pixel[channel]) + background * (255 - alpha) / 255
                        pixel[channel] = UInt8(min(255, color) * solid / 255)
                    }
                    pixel[3] = UInt8(solid)
                }
                pixel += 4
                screen = screen.map { $0 + 4 }
            }
        }
    }
}
