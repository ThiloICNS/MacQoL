import CoreGraphics
import Vision

/// Reads the text in pictures that are too large for Vision, a whole screen, say.
///
/// Vision scales a picture down to look for text in it. Text in usual sizes gets so small on a whole screen that Vision
/// finds only part of it, or nothing at all, and doesn't say so. Here it gets the picture in overlapping pieces, one
/// after the other (several at once aren't faster), and `PiecedText` puts their lines together.
struct LargePictureReader {
    // In points, as text is about the same size in them on every display

    /// Up to this width and height, Vision reads a picture well in one go.
    static let wholeSize: CGFloat = 800
    static let pieceSize: CGFloat = 650
    /// Longer than most words, and more than twice as high as `largeText`.
    static let overlap: CGFloat = 128
    /// Text this high may be cut in every piece. Then it's read in the picture as a whole.
    static let largeText: CGFloat = 40

    private let reader: LineReader

    /// `scale` is how many pixels of the image make a point.
    init(image: CGImage, scale: CGFloat) {
        reader = LineReader(image: image, scale: scale)
    }

    static func isNeeded(for image: CGImage, scale: CGFloat) -> Bool {
        CGFloat(max(image.width, image.height)) > wholeSize * scale
    }

    /// Blocking. The lines are in no particular order.
    func read() throws -> [VisionReader.Line] {
        var texts: [LineReader.Direction: PiecedText] = [:]
        for piece in pieces {
            // Vision leaves large buffers behind
            try autoreleasepool {
                // Enlarged if the display isn't Retina: Vision misreads more of such small text
                for found in try reader.read(piece, size: 2) {
                    if let line = self.line(found, in: piece) {
                        texts[found.direction.isSideways ? found.direction : .right, default: PiecedText()].add(line)
                    }
                }
            }
        }
        for direction in texts.keys {
            texts[direction]?.joinNeighbors()
        }

        // As small as a piece, the whole picture shows only its large text
        let bounds = reader.bounds, size = 2 * Self.pieceSize * reader.scale / max(bounds.width, bounds.height)
        for found in try reader.recognize(bounds, size: size) where found.direction == .right && found.height > Self.largeText * reader.scale * 0.9 {
            let line = PiecedText.Line(words: [.init(text: found.text.string, box: found.box)], box: found.box)
            texts[.right, default: PiecedText()].addLarge(line)
        }
        return texts.flatMap { direction, text in
            text.lines.map { VisionReader.Line(text: $0.text, box: $0.box.applying(direction.turn.inverted())) }
        }
    }

    /// Row by row, in pixels from the top left corner.
    var pieces: [CGRect] {
        let size = Int(Self.pieceSize * reader.scale), overlap = Int(Self.overlap * reader.scale)
        func parts(of length: Int) -> [(start: Int, length: Int)] {
            guard length > size else { return [(0, length)] }
            let count = Int((Double(length - overlap) / Double(size - overlap)).rounded(.up))
            let part = Int((Double(length + (count - 1) * overlap) / Double(count)).rounded(.up))
            return (0..<count).map { (min($0 * (part - overlap), length - part), part) }
        }
        return parts(of: reader.image.height).flatMap { y in
            parts(of: reader.image.width).map { x in CGRect(x: x.start, y: y.start, width: x.length, height: y.length) }
        }
    }

    /// The line, turned to run to the right. Nil if another piece, or the picture as a whole, shows more of it.
    private func line(_ line: LineReader.Line, in piece: CGRect) -> PiecedText.Line? {
        let turn = line.direction.turn, box = line.box.applying(turn)
        let piece = piece.applying(turn), bounds = reader.bounds.applying(turn), edge = line.height * 0.15
        let isCutAbove = piece.minY > bounds.minY && box.minY < piece.minY + edge
        let isCutBelow = piece.maxY < bounds.maxY && box.maxY > piece.maxY - edge
        guard !isCutAbove, !isCutBelow else { return nil }

        let words = self.words(of: line, in: piece, bounds: bounds)
        if line.height > Self.largeText * reader.scale, words.contains(where: { $0.isCutLeft || $0.isCutRight }) {
            return nil
        }
        let runsLeft = words[words.count - 1].box.midX < words[0].box.midX
        return PiecedText.Line(
            words: runsLeft ? words.reversed() : words, box: box, runsLeft: runsLeft, confidence: line.text.confidence
        )
    }

    /// In reading order, at least one. All places are turned, as the line is.
    private func words(of line: LineReader.Line, in piece: CGRect, bounds: CGRect) -> [PiecedText.Word] {
        let string = line.text.string, turn = line.direction.turn, edge = line.height * 0.25
        func word(_ range: Range<String.Index>, _ place: CGRect, separator: String = " ") -> PiecedText.Word {
            let box = place.applying(turn)
            return PiecedText.Word(
                text: String(string[range]), box: box, separator: separator,
                isCutLeft: piece.minX > bounds.minX && box.minX < piece.minX + edge,
                isCutRight: piece.maxX < bounds.maxX && box.maxX > piece.maxX - edge
            )
        }
        var words: [PiecedText.Word] = []
        for part in string.split(whereSeparator: \.isWhitespace) {
            guard let box = line.place(part.startIndex..<part.endIndex) else {
                return [word(string.startIndex..<string.endIndex, line.box)]
            }
            // For a single character, Vision gives the place of its whole word. But it has words of its own: it takes
            // 16.86 apart sometimes, and in Japanese, say, each character is one.
            func place(_ index: String.Index) -> CGRect { line.place(index..<string.index(after: index)) ?? box }
            var start = part.startIndex, startPlace = place(start)
            if max(startPlace.width, startPlace.height) < max(box.width, box.height) * 0.9 {
                for index in part.indices.dropFirst() where place(index) != startPlace {
                    words.append(word(start..<index, startPlace, separator: start == part.startIndex ? " " : ""))
                    (start, startPlace) = (index, place(index))
                }
            }
            let isWhole = start == part.startIndex
            words.append(word(start..<part.endIndex, isWhole ? box : startPlace, separator: isWhole ? " " : ""))
        }
        return words.isEmpty ? [word(string.startIndex..<string.endIndex, line.box)] : words
    }
}

private extension LineReader.Direction {
    var isSideways: Bool { self == .up || self == .down }

    /// Turns the picture so that sideways text (beside a chart, say) runs to the right, too.
    var turn: CGAffineTransform {
        switch self {
        case .right, .left: return .identity
        case .up: return CGAffineTransform(a: 0, b: 1, c: -1, d: 0, tx: 0, ty: 0)
        case .down: return CGAffineTransform(a: 0, b: -1, c: 1, d: 0, tx: 0, ty: 0)
        }
    }
}
