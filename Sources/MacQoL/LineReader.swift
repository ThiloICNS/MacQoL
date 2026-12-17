import CoreGraphics
import Vision

/// Reads the lines of text in an area of a picture with Vision, the right way up.
struct LineReader {
    /// Where the text runs to, going by the shapes of its letters (which is to the right in Arabic, too).
    enum Direction {
        case right, up, down
        /// Upside down.
        case left
    }

    struct Line {
        let text: VNRecognizedText
        /// In pixels from the top left corner of the picture, as `place`.
        let box: CGRect
        /// Of the letters, also if they're sideways.
        let height: CGFloat
        let direction: Direction
        /// Where a part of the text is.
        let place: (Range<String.Index>) -> CGRect?

        fileprivate func covers(_ other: Line) -> Bool {
            box.intersection(other.box).width > min(box.width, other.box.width) / 2
                && abs(box.midY - other.box.midY) < other.height / 2
        }
    }

    let image: CGImage
    /// Pixels per point.
    let scale: CGFloat

    var bounds: CGRect {
        CGRect(x: 0, y: 0, width: image.width, height: image.height)
    }

    /// The lines, read with the area at `size` pixels per point. `others` are done along with that.
    ///
    /// Vision often takes numbers in a table for upside down: it reads 98'9L instead of 16.86, and misses some. At another
    /// size it doesn't, or not the same ones, so then it's shown the area again. (Text that really is upside down stays
    /// that way, and Vision reads it well.)
    func read(_ area: CGRect, size: CGFloat, alongWith others: [VNRequest] = []) throws -> [Line] {
        let first = try recognize(area, size: size, alongWith: others)
        guard first.contains(where: { $0.direction == .left }) else { return first }

        var lines: [Line] = [], upsideDown: [Line] = []
        func add(_ found: [Line]) {
            let known = lines, knownUpsideDown = upsideDown
            lines += found.filter { line in line.direction != .left && !known.contains { $0.covers(line) } }
            upsideDown += found.filter { line in line.direction == .left && !knownUpsideDown.contains { $0.covers(line) } }
            upsideDown.removeAll { line in lines.contains { $0.covers(line) } }
        }
        // At one pixel per point, hardly ever everything is taken for upside down. But small text is read less exactly then
        for other: CGFloat in [2, 1.5, 2.5, 1] {
            add(abs(other - size) < 0.1 ? first : try recognize(area, size: other))
            if upsideDown.isEmpty { break }
        }
        add(first) // For what only that shows
        return lines + upsideDown
    }

    /// All lines as Vision sees them, with the area at `size` pixels per point.
    func recognize(_ area: CGRect, size: CGFloat, alongWith others: [VNRequest] = []) throws -> [Line] {
        guard let picture = picture(of: area, scaledBy: size / scale) else { return [] }
        let request = VNRecognizeTextRequest()
        request.recognitionLevel = .accurate
        request.usesLanguageCorrection = true
        request.automaticallyDetectsLanguage = true
        try VNImageRequestHandler(cgImage: picture, options: [:]).perform([request] + others)

        // Vision counts from the bottom left, from 0 to 1
        func point(_ p: CGPoint) -> CGPoint {
            CGPoint(x: area.minX + p.x * area.width, y: area.minY + (1 - p.y) * area.height)
        }
        func box(_ b: CGRect) -> CGRect {
            CGRect(origin: point(CGPoint(x: b.minX, y: b.maxY)), size: CGSize(width: b.width * area.width, height: b.height * area.height))
        }
        return (request.results ?? []).compactMap { result in
            guard let text = result.topCandidates(1).first, !text.string.isEmpty else { return nil }
            let start = point(result.topLeft), end = point(result.topRight), below = point(result.bottomLeft)
            let isSideways = abs(end.y - start.y) > abs(end.x - start.x)
            return Line(
                text: text, box: box(result.boundingBox), height: hypot(below.x - start.x, below.y - start.y),
                direction: isSideways ? (end.y < start.y ? .up : .down) : (end.x < start.x ? .left : .right),
                place: { range in
                    guard let place = try? text.boundingBox(for: range)?.boundingBox, place.width > 0 else { return nil }
                    return box(place)
                }
            )
        }
    }

    private func picture(of area: CGRect, scaledBy factor: CGFloat) -> CGImage? {
        let part = area == bounds ? image : image.cropping(to: area)
        // Never redrawn for next to nothing: `scale` is a little off if the picture's size in points had to be rounded
        guard let part, abs(factor - 1) > 0.05 else { return part }
        let size = CGSize(width: (area.width * factor).rounded(), height: (area.height * factor).rounded())
        guard let context = CGContext(
            data: nil, width: Int(size.width), height: Int(size.height), bitsPerComponent: 8, bytesPerRow: 0,
            space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue
        ) else { return part }
        context.interpolationQuality = .high
        context.draw(part, in: CGRect(origin: .zero, size: size))
        return context.makeImage()
    }
}
