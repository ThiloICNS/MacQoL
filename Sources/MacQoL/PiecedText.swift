import CoreGraphics

/// Lines of text read from overlapping pieces of a picture, put together as if it had been read in one go.
///
/// Where pieces overlap, both show the same words, and a line that goes on into the next piece usually ends there in
/// the middle of a word. So of two readings of a line, one gives the text up to a place where both agree, and the other
/// the text from there on. Rather two lines than a wrong one: without such a place, they stay apart.
struct PiecedText {
    struct Word: Equatable {
        var text: String
        /// In pixels from the top left corner of the whole picture.
        var box: CGRect
        /// What comes before it in its line: a space, or nothing in scripts without spaces.
        var separator = " "
        /// It reaches the left or right edge of its piece, so it may go on in the next one.
        var isCutLeft = false
        var isCutRight = false
    }

    struct Line: Equatable {
        /// From left to right, also if the text runs to the left.
        var words: [Word]
        var box: CGRect
        /// As in Arabic.
        var runsLeft = false
        /// Vision's.
        var confidence: Float = 1

        var text: String {
            let words = runsLeft ? self.words.reversed() : self.words
            return words.enumerated().map { $0 == 0 ? $1.text : $1.separator + $1.text }.joined()
        }
    }

    /// Sorted by their top edges, so those in the same row are found quickly.
    private(set) var lines: [Line] = []

    /// Adds a line, or what's new in it if other pieces showed part of it already.
    mutating func add(_ line: Line) {
        var line = line
        for index in indices(near: line.box).reversed() {
            if let joined = Self.join(lines[index], line) {
                line = joined
                lines.remove(at: index)
            }
        }
        insert(line)
    }

    /// Adds a line of large text, read in the picture as a whole, if the pieces showed only scraps of it.
    mutating func addLarge(_ line: Line) {
        let there = lines.indices.filter { line.box.contains(CGPoint(x: lines[$0].box.midX, y: lines[$0].box.midY)) }
        // Otherwise the pieces showed it, or it's several lines of small text, taken for one
        guard there.reduce(0, { $0 + lines[$1].box.width }) < line.box.width * 0.8 else { return }
        for index in there.reversed() where line.text.localizedCaseInsensitiveContains(lines[index].text) {
            lines.remove(at: index)
        }
        insert(line)
    }

    /// Joins lines that are only a space apart: Vision sometimes ends a line between two words.
    mutating func joinNeighbors() {
        let fromTheLeft = lines.sorted { $0.box.minX < $1.box.minX }
        lines = []
        for line in fromTheLeft {
            if let index = indices(near: line.box).first(where: { Self.isNext(line, after: lines[$0]) }) {
                let before = lines.remove(at: index)
                insert(Line(words: before.words + line.words, box: before.box.union(line.box), runsLeft: before.runsLeft || line.runsLeft))
            } else {
                insert(line)
            }
        }
    }

    private static func isNext(_ line: Line, after before: Line) -> Bool {
        let height = min(line.box.height, before.box.height)
        let letter = (line.box.width + before.box.width) / CGFloat(max(line.text.count + before.text.count, 1))
        return abs(line.box.minX - before.box.maxX) < letter * 1.1 && abs(line.box.midY - before.box.midY) < height * 0.3
            && max(line.box.height, before.box.height) < height * 1.6
    }

    // MARK: - Sorted lines

    private mutating func insert(_ line: Line) {
        lines.insert(line, at: firstIndex(below: line.box.minY))
    }

    /// The lines that can be in the same row as `box`: higher than three times its height isn't the same row any more.
    private func indices(near box: CGRect) -> Range<Int> {
        firstIndex(below: box.minY - box.height * 3)..<firstIndex(below: box.maxY)
    }

    private func firstIndex(below y: CGFloat) -> Int {
        var range = lines.indices
        while !range.isEmpty {
            let middle = range.lowerBound + range.count / 2
            range = lines[middle].box.minY > y ? range.lowerBound..<middle : middle + 1..<range.upperBound
        }
        return range.lowerBound
    }

    // MARK: - Two readings of a line

    /// Nil if they show different lines, or if it isn't clear how they go together.
    static func join(_ a: Line, _ b: Line) -> Line? {
        let height = min(a.box.height, b.box.height), slack = height * 0.4
        guard min(a.box.maxY, b.box.maxY) - max(a.box.minY, b.box.minY) > height * 0.6,
              max(a.box.height, b.box.height) < height * 3,
              a.box.minX < b.box.maxX, b.box.minX < a.box.maxX,
              let aFirst = a.words.first, let aLast = a.words.last, let bFirst = b.words.first, let bLast = b.words.last else { return nil }

        // Which one shows more of the line at an end: the one that goes farther, or that isn't cut there. 1 for `a`, -1 for
        // `b`, 0 for neither
        func compare(_ lead: CGFloat, _ isACut: Bool, _ isBCut: Bool) -> Int {
            guard abs(lead) < slack else { return lead > 0 ? 1 : -1 }
            return isACut == isBCut ? 0 : isBCut ? 1 : -1
        }
        let start = compare(b.box.minX - a.box.minX, aFirst.isCutLeft, bFirst.isCutLeft)
        let end = compare(a.box.maxX - b.box.maxX, aLast.isCutRight, bLast.isCutRight)
        if start == 0, end == 0 {
            return a.confidence >= b.confidence ? a : b
        }
        if start * end >= 0 {
            // One shows all of the other, unless that's something in a gap of it
            let (more, less) = start + end > 0 ? (a, b) : (b, a)
            let isShown = less.words.allSatisfy { word in
                more.words.contains { $0.box.minX < word.box.maxX && $0.box.maxX > word.box.minX }
            }
            return isShown ? more : nil
        }

        let (left, right) = start > 0 ? (a, b) : (b, a)
        let runsLeft = left.words.count > right.words.count ? left.runsLeft : right.runsLeft
        let words = (runsLeft ? nil : joinAtSharedText(left.words, right.words)) ?? joinBetweenWords(left.words, right.words, slack: slack)
        return words.map {
            Line(words: $0, box: a.box.union(b.box), runsLeft: runsLeft, confidence: min(a.confidence, b.confidence))
        }
    }

    private struct Letter {
        let character: Character
        /// The index of its word.
        let word: Int
        /// About where it is: as if all letters of a word were equally wide.
        let x: CGFloat
    }

    private static func letters(_ words: [Word]) -> [Letter] {
        words.enumerated().flatMap { index, word in
            word.text.enumerated().map { position, character in
                let share = (CGFloat(position) + 0.5) / CGFloat(word.text.count)
                return Letter(character: character, word: index, x: word.box.minX + word.box.width * share)
            }
        }
    }

    /// The text of `left` up to the middle of the longest text that both have in the same place, then that of `right`:
    /// at the edges of their pieces, both can be wrong. Nil if they share fewer than four letters.
    private static func joinAtSharedText(_ left: [Word], _ right: [Word]) -> [Word]? {
        let a = letters(left), b = letters(right)
        guard !a.isEmpty, !b.isEmpty else { return nil }
        let start = right[0].box.minX, letter = (right[right.count - 1].box.maxX - start) / CGFloat(b.count)
        var best = (length: 3, a: 0, b: 0)
        var lengths = [Int](repeating: 0, count: b.count + 1) // Of the shared text that ends with a[i] and b[j - 1]
        for i in a.indices where a[i].x > start - letter * 3 {
            for j in b.indices.reversed() {
                let isShared = a[i].character == b[j].character && abs(a[i].x - b[j].x) < letter * 3
                lengths[j + 1] = isShared ? lengths[j] + 1 : 0
                if lengths[j + 1] > best.length {
                    best = (lengths[j + 1], i, j)
                }
            }
        }
        guard best.length > 3 else { return nil }

        // Change over after a[i], before b[j]: as near to the middle as both agree whether there's a space
        func endsWord(_ letters: [Letter], _ index: Int) -> Bool { letters[index].word != letters[index + 1].word }
        let places = (1..<best.length).map { (i: best.a - best.length + $0, j: best.b - best.length + $0 + 1) }
            .sorted { abs($0.i - best.a + best.length / 2) < abs($1.i - best.a + best.length / 2) }
        let place = places.first { endsWord(a, $0.i) == endsWord(b, $0.j - 1) } ?? places[0]
        let before = a[place.i].word, after = b[place.j].word
        guard !endsWord(b, place.j - 1) else { return Array(left[...before] + right[after...]) }

        let beginning = a[...place.i].filter { $0.word == before }.map(\.character)
        let ending = b[place.j...].filter { $0.word == after }.map(\.character)
        let word = Word(
            text: String(beginning + ending), box: left[before].box.union(right[after].box), separator: left[before].separator,
            isCutLeft: left[before].isCutLeft, isCutRight: right[after].isCutRight
        )
        return left[..<before] + [word] + right[(after + 1)...]
    }

    /// The words of `left` up to a place where both start or end a word, then those of `right`. Nil if there's none, as
    /// when a word is longer than what the pieces share.
    private static func joinBetweenWords(_ left: [Word], _ right: [Word], slack: CGFloat) -> [Word]? {
        let middle = (right[0].box.minX + left[left.count - 1].box.maxX) / 2
        var best: (words: [Word], score: CGFloat)?
        for i in 0...left.count where i == 0 || !left[i - 1].isCutRight {
            for j in 0...right.count where j == right.count || !right[j].isCutLeft {
                let starts = i < left.count && j < right.count && abs(left[i].box.minX - right[j].box.minX) < slack
                let ends = i > 0 && j > 0 && abs(left[i - 1].box.maxX - right[j - 1].box.maxX) < slack
                guard starts || ends else { continue }
                var words = Array(left[..<i] + right[j...])
                if starts, j == 0 {
                    words[i].separator = left[i].separator // The first word of a line doesn't know
                }
                // The place that keeps the most, in case one reading misses a word; then the one farthest from the edges
                let place = starts ? right[j].box.minX : left[i - 1].box.maxX
                let score = words.reduce(0) { $0 + $1.box.width } - abs(place - middle) * 0.01
                if score > best?.score ?? 0 {
                    best = (words, score)
                }
            }
        }
        return best?.words
    }
}
