import Cocoa
import CoreImage

/// Reading text in large pictures: cutting them into pieces, putting the lines together again, their order, and whole
/// screens full of text, drawn. Also numbers that Vision takes for upside down, in small pictures too. Captures nothing.
func testLargePictures() {
    testPieces()
    testSeams()
    testRandomLines()
    testReadingOrder()
    if isTranslated {
        skip("reading large pictures", because: "macOS can't do it for Intel programs on Apple silicon")
    } else {
        testScreens()
        testUpsideDown()
    }
}

private func blank(_ width: Int, _ height: Int) -> CGImage {
    CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(),
              bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!.makeImage()!
}

private func testPieces() {
    for (width, height, scale) in [(1920, 1080, 1), (3440, 1440, 1), (3024, 1964, 2), (5120, 2880, 2), (6016, 3384, 2), (500, 4000, 2), (1601, 300, 2)] as [(Int, Int, CGFloat)] {
        let pieces = LargePictureReader(image: blank(width, height), scale: scale).pieces
        let columns = Set(pieces.map(\.minX)).sorted(), rows = Set(pieces.map(\.minY)).sorted(), size = pieces[0].size
        func overlaps(_ starts: [CGFloat], _ length: CGFloat) -> Bool { zip(starts, starts.dropFirst()).allSatisfy { $0 + length - $1 >= 128 * scale - 1 } }
        check("\(width)×\(height) at \(Int(scale))x: \(pieces.count) pieces, all of it, with overlap",
              pieces.allSatisfy { $0.size == size && $0.width <= 650 * scale && $0.height <= 650 * scale } && pieces.count == columns.count * rows.count
              && columns.first == 0 && rows.first == 0 && pieces.last!.maxX == CGFloat(width) && pieces.last!.maxY == CGFloat(height)
              && overlaps(columns, size.width) && overlaps(rows, size.height), "\(Int(size.width))×\(Int(size.height))")
    }
    check("up to 800 points: in one go, as ever", !LargePictureReader.isNeeded(for: blank(1600, 1600), scale: 2) && !LargePictureReader.isNeeded(for: blank(800, 600), scale: 1)
          && LargePictureReader.isNeeded(for: blank(1602, 100), scale: 2) && LargePictureReader.isNeeded(for: blank(800, 900), scale: 1))
}

// MARK: - Putting lines together

/// What Vision makes of the part of a line that a piece shows. All letters are 10 wide, lines 20 high. A letter that's cut
/// is missing, or read as something else (`edge`).
private func seen(_ text: String, x: CGFloat = 0, y: CGFloat = 100, from: CGFloat = 0, to: CGFloat = .infinity, edge: String = "", confidence: Float = 1) -> PiecedText.Line {
    let letters = Array(text)
    var words: [PiecedText.Word] = [], index = 0
    while index < letters.count {
        guard letters[index] != " " else { index += 1; continue }
        let end = letters[index...].firstIndex(of: " ") ?? letters.count
        let box = CGRect(x: x + CGFloat(index) * 10, y: y, width: CGFloat(end - index) * 10, height: 20), shown = box.intersection(CGRect(x: from, y: 0, width: to - from, height: 1000))
        if !shown.isNull, shown.width > 0 {
            let first = Int(((shown.minX - box.minX) / 10).rounded(.up)), last = Int(((shown.maxX - box.minX) / 10).rounded(.down))
            let part = first < last ? String(letters[(index + first)..<(index + last)]) : ""
            let word = (shown.minX > box.minX ? edge : "") + part + (shown.maxX < box.maxX ? edge : "")
            if !word.isEmpty {
                words.append(.init(text: word, box: shown, isCutLeft: from > 0 && shown.minX < from + 5, isCutRight: shown.maxX > to - 5))
            }
        }
        index = end
    }
    return PiecedText.Line(words: words, box: words.reduce(.null) { $0.union($1.box) }, confidence: confidence)
}

private func together(_ lines: PiecedText.Line...) -> [String] {
    var text = PiecedText()
    lines.forEach { text.add($0) }
    return text.lines.sorted { ($0.box.minY, $0.box.minX) < ($1.box.minY, $1.box.minX) }.map(\.text)
}

private func testSeams() {
    func checkText(_ name: String, _ found: [String], _ expected: [String]) {
        check(name, found == expected, found == expected ? "" : "\(found)")
    }
    let line = "The quick brown fox jumps over the lazy dog"
    checkText("cut in the middle of a word", together(seen(line, to: 244, edge: "I"), seen(line, from: 116, edge: "|")), [line])
    checkText("cut between two words", together(seen(line, to: 250), seen(line, from: 100)), [line])
    checkText("the other way round, too", together(seen(line, from: 116, edge: "|"), seen(line, to: 244, edge: "I")), [line])
    checkText("seen whole by one piece: once", together(seen(line), seen(line, from: 130, to: 300), seen(line)), [line])
    checkText("in two rows of pieces: once", together(seen(line, to: 244), seen(line, from: 116), seen(line, y: 101, to: 244), seen(line, y: 101, from: 116)), [line])

    let link = "see https://example.com/a/rather/long/path/to/some/page/that/goes/on/and/on.html#section-2 for more"
    checkText("a link longer than what pieces share, over four of them",
              together(seen(link, to: 305, edge: "I"), seen(link, from: 180, to: 485, edge: "t"), seen(link, from: 360, to: 665, edge: ":"), seen(link, from: 540, edge: "j")), [link])

    checkText("a number that's cut in one piece: the whole one", together(seen("123.45", x: 200, to: 254, edge: "5"), seen("123.45", x: 200)), ["123.45"])
    checkText("read differently: the one Vision is surer of", together(seen("948.8ął", confidence: 0.5), seen("948.890")), ["948.890"])
    var apart = seen("self?.refreshMenuState()", from: 70, edge: "r")
    apart.words = [.init(text: "freshMenu", box: CGRect(x: 80, y: 100, width: 90, height: 20)), .init(text: "State", box: CGRect(x: 170, y: 100, width: 50, height: 20), separator: ""),
                   .init(text: "()", box: CGRect(x: 220, y: 100, width: 20, height: 20), separator: "")]
    checkText("taken apart differently", together(seen("self?.refreshMenuState()", to: 195, edge: "l"), apart), ["self?.refreshMenuState()"])

    checkText("two columns stay two", together(seen("left column", x: 0), seen("right column", x: 180)), ["left column", "right column"])
    checkText("lines below each other stay two", together(seen("first line", y: 100), seen("second line", y: 118)), ["first line", "second line"])
    checkText("something in a gap isn't lost", together(seen("Name                Size"), seen("Date", x: 100)), ["Name Size", "Date"])
    checkText("no common text: both are kept", together(seen("abcdefghijklmnopqrstuvwxyz", to: 200), seen("ABCDEFGHIJKLMNOPQRSTUVWXYZ", from: 130)), ["abcdefghijklmnopqrst", "NOPQRSTUVWXYZ"])
    checkText("nor is the rest, if one piece misses a word", together(seen("one two three four five", to: 200), { var l = seen("one two three four five", from: 72); l.words.removeFirst(); l.box = CGRect(x: 140, y: 100, width: 90, height: 20); return l }()), ["one two three four five"])

    // Japanese: Vision gives every character a place of its own, and there are no spaces
    func characters(_ text: String, _ range: Range<Int>) -> PiecedText.Line {
        let words = Array(text).enumerated().filter { range.contains($0.offset) }.map { PiecedText.Word(text: String($1), box: CGRect(x: $0 * 20, y: 100, width: 20, height: 20), separator: $0 == range.lowerBound ? " " : "") }
        return .init(words: words, box: CGRect(x: range.lowerBound * 20, y: 100, width: range.count * 20, height: 20))
    }
    let japanese = "東京都の天気は晴れです文字認識"
    checkText("Japanese: no space at the seam", together(characters(japanese, 0..<9), characters(japanese, 6..<15)), [japanese])
    checkText("…also with only two characters in common", together(characters(japanese, 0..<9), characters(japanese, 7..<15)), [japanese])

    // Arabic: the first word is on the right
    func arabic(_ words: ArraySlice<String>, right: CGFloat) -> PiecedText.Line {
        var x = right, result: [PiecedText.Word] = []
        for word in words { let width = CGFloat(word.count) * 10; result.append(.init(text: word, box: CGRect(x: x - width, y: 100, width: width, height: 20))); x -= width + 10 }
        return .init(words: result.reversed(), box: result.reduce(.null) { $0.union($1.box) }, runsLeft: true)
    }
    let words = ["مرحبا", "بالعالم", "اليوم", "الطقس", "جميل"], right: CGFloat = 800
    checkText("Arabic: from right to left", together(arabic(words[2...], right: right - 140), arabic(words[..<4], right: right)), [words.joined(separator: " ")])

    var text = PiecedText()
    [seen("2026-12-16", x: 0), seen("09:17:39", x: 107), seen("opened the file", x: 196), seen("1.20", x: 400), seen("3.55", x: 470), seen("below", x: 0, y: 130)].forEach { text.add($0) }
    text.joinNeighbors()
    checkText("ended between two words: one line again; cells of a table stay apart", VisionReader.inReadingOrder(text.lines.map { .init(text: $0.text, box: $0.box) }).map(\.text),
              ["2026-12-16 09:17:39 opened the file", "1.20", "3.55", "below"])

    func large(_ text: String, _ box: CGRect) -> PiecedText.Line { .init(words: [.init(text: text, box: box)], box: box) }
    var scraps = PiecedText()
    [large("rly", CGRect(x: 300, y: 130, width: 90, height: 60)), seen("a caption", x: 0, y: 260)].forEach { scraps.add($0) }
    scraps.addLarge(large("Quarterly results", CGRect(x: 50, y: 100, width: 900, height: 120)))
    checkText("large text: the whole line instead of scraps", scraps.lines.map(\.text), ["Quarterly results", "a caption"])
    var small = PiecedText()
    [seen("several lines of small text", y: 100), seen("that look like a single one", y: 124)].forEach { small.add($0) }
    small.addLarge(large("severat thes of smat tet", CGRect(x: 0, y: 98, width: 280, height: 50)))
    checkText("small text taken for large: the small text", small.lines.map(\.text), ["several lines of small text", "that look like a single one"])
}

/// Lines of any kind, cut anywhere, come out as they were.
private func testRandomLines() {
    var state: UInt64 = 2026
    func random(_ n: Int) -> Int { state = state &* 6364136223846793005 &+ 1442695040888963407; return Int((state >> 33) % UInt64(n)) }
    let alphabet = Array("abcdefghijklmnopqrstuvwxyzABCDEFGHJKLMNPQRSTUVWXYZ0123456789./-_():")
    var wrong: [String] = []
    let started = Date()
    for _ in 0..<2000 {
        let text = (0..<(1 + random(14))).map { _ in String((0..<(random(5) == 0 ? 10 + random(60) : 1 + random(9))).map { _ in alphabet[random(alphabet.count)] }) }.joined(separator: " ")
        let x = CGFloat(random(700)), size: CGFloat = 650, step: CGFloat = 522 - CGFloat(random(80)), end = x + CGFloat(text.count) * 10
        var lines: [PiecedText.Line] = [], start: CGFloat = 0
        while start < end {
            if start + size > x + 10 {
                lines.append(seen(text, x: x, y: 100 + CGFloat(random(3)), from: start, to: start + size, edge: ["", "|", "l", "."][random(4)]))
            }
            start += step
        }
        var pieced = PiecedText()
        (random(2) == 0 ? lines : lines.reversed()).filter { !$0.words.isEmpty }.forEach { pieced.add($0) }
        if pieced.lines.map(\.text) != [text] {
            wrong.append("“\(text)” → \(pieced.lines.map(\.text))")
        }
    }
    check("2000 random lines, cut anywhere, with wrong letters at the cuts", wrong.isEmpty, wrong.isEmpty ? "" : "\(wrong.count) wrong, e.g. \(wrong[0])")

    var cells = PiecedText()
    for x in [0, 522, 1044] { for y in [0, 522] { for row in 0..<40 { for column in 0..<20 {
        let box = CGRect(x: column * 80 + 5, y: row * 28 + 4, width: 60, height: 20)
        if CGRect(x: x, y: y, width: 650, height: 650).contains(box) { cells.add(.init(words: [.init(text: "\(row).\(column)", box: box)], box: box)) }
    } } } }
    check("a table: every cell once", cells.lines.count == 800 && Set(cells.lines.map(\.text)).count == 800, "\(cells.lines.count)")
    note(String(format: "time: %.0f ms for all of them", Date().timeIntervalSince(started) * 1000))
}

private func testReadingOrder() {
    func order(_ lines: [(String, CGFloat, CGFloat, CGFloat)]) -> String { // Text, left, top, height
        VisionReader.inReadingOrder(lines.map { .init(text: $0.0, box: CGRect(x: $0.1, y: $0.2, width: 50, height: $0.3)) }).map(\.text).joined(separator: " ")
    }
    // Until 1.0.1, lines less than 1.8 % of the picture apart counted as one row: on a screen, that's the next line
    check("lines of a page, the second one indented less", order([("a", 40, 100, 20), ("b", 10, 118, 20), ("c", 30, 136, 20), ("d", 0, 154, 20)]) == "a b c d")
    check("a row of a table, one cell with a lower edge", order([("2.", 80, 101, 14), ("1.", 0, 103, 20), ("3.", 160, 100, 14), ("4.", 0, 130, 20)]) == "1. 2. 3. 4.")
    check("two columns: row by row", order([("a2", 200, 100, 20), ("b1", 0, 124, 20), ("a1", 0, 101, 20), ("b2", 200, 123, 20)]) == "a1 a2 b1 b2")
    check("a small caption beside large text, below its middle", order([("small", 300, 140, 16), ("LARGE", 0, 90, 60)]) == "LARGE small")
}

// MARK: - With Vision

/// A screen with text in two columns, over it a line as wide as the screen; all in usual sizes.
private func screen(_ width: Int, _ height: Int, scale: CGFloat, dark: Bool) -> (image: CGImage, lines: [String]) {
    let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(),
                            bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
    context.setFillColor(dark ? CGColor(gray: 0.12, alpha: 1) : .white)
    context.fill(CGRect(x: 0, y: 0, width: width, height: height))
    NSGraphicsContext.saveGraphicsState()
    defer { NSGraphicsContext.restoreGraphicsState() }
    NSGraphicsContext.current = NSGraphicsContext(cgContext: context, flipped: false)
    func draw(_ text: String, _ x: CGFloat, _ y: CGFloat, _ font: NSFont) {
        NSAttributedString(string: text, attributes: [.font: font, .foregroundColor: dark ? NSColor.white : .black])
            .draw(at: NSPoint(x: x * scale, y: CGFloat(height) - (y + font.pointSize / scale * 1.25) * scale))
    }
    let font = NSFont.systemFont(ofSize: 13 * scale), columns = CGFloat(width) / scale / 2
    let subjects = ["The meeting", "A new window", "Our laboratory", "This picture", "The next train", "Every Friday", "The old bridge"]
    let verbs = ["begins at", "was moved to", "stays open until", "belongs to", "arrives after", "is finished by"]
    var lines: [String] = []
    var wide = "Wide:"
    while ((wide + " number 1234") as NSString).size(withAttributes: [.font: font]).width < CGFloat(width) - 60 * scale { wide += " number \(1000 + lines.count * 7 + wide.count)" }
    draw(wide, 20, 10, font)
    lines.append(wide)
    var y: CGFloat = 40, row = 0
    while y + 30 < CGFloat(height) / scale {
        for column in 0..<2 {
            let number = row * 2 + column, text = "\(subjects[number % 7]) \(verbs[number % 6]) \(number + 10) and then \(subjects[(number + 3) % 7].lowercased()) \(verbs[(number / 7) % 6]) \(number + 500)."
            draw(text, 20 + CGFloat(column) * columns + CGFloat(row % 4) * 18, y, font)
            lines.append(text)
        }
        y += 19
        row += 1
    }
    return (context.makeImage()!, lines)
}

/// A spreadsheet full of numbers.
private struct Spreadsheet {
    let image: CGImage
    /// Row by row, with their places in pixels from the top left corner.
    private let cells: [(text: String, box: CGRect)]

    init(width: Int, height: Int, scale: CGFloat, fontSize: CGFloat, dark: Bool) {
        let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(),
                                bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
        func fill(_ rect: CGRect, gray: CGFloat) {
            context.setFillColor(CGColor(gray: gray, alpha: 1))
            context.fill(CGRect(x: rect.minX, y: CGFloat(height) - rect.maxY, width: rect.width, height: rect.height))
        }
        fill(CGRect(x: 0, y: 0, width: width, height: height), gray: dark ? 0.12 : 1)
        NSGraphicsContext.saveGraphicsState()
        defer { NSGraphicsContext.restoreGraphicsState() }
        NSGraphicsContext.current = NSGraphicsContext(cgContext: context, flipped: false)
        let columnWidth = 92 * scale, rowHeight = (fontSize * 1.75 * scale).rounded(), line = max(1, scale / 2)
        var state: UInt64 = 7, cells: [(text: String, box: CGRect)] = []
        for row in 0..<Int(CGFloat(height) / rowHeight) {
            for column in 0..<Int(CGFloat(width) / columnWidth) {
                let x = CGFloat(column) * columnWidth, y = CGFloat(row) * rowHeight
                var text = row == 0 ? "Series \(column + 1)" : "Sample \(row)"
                if row > 0, column > 0 {
                    state = state &* 6364136223846793005 &+ 1442695040888963407
                    text = String(format: "%.2f", Double((state >> 33) % 100000) / 100)
                }
                let font = NSFont.systemFont(ofSize: fontSize * scale, weight: row == 0 ? .semibold : .regular)
                let cell = NSAttributedString(string: text, attributes: [.font: font, .foregroundColor: NSColor(white: dark ? 0.88 : 0.08, alpha: 1)])
                let box = CGRect(origin: CGPoint(x: x + 8 * scale, y: y + (rowHeight - fontSize * scale * 1.2) / 2), size: cell.size())
                cell.draw(at: NSPoint(x: box.minX, y: CGFloat(height) - box.maxY))
                cells.append((text, box))
                fill(CGRect(x: x + columnWidth, y: y, width: line, height: rowHeight), gray: dark ? 0.2 : 0.9)
            }
            fill(CGRect(x: 0, y: CGFloat(row + 1) * rowHeight, width: CGFloat(width), height: line), gray: dark ? 0.2 : 0.9)
        }
        image = context.makeImage()!
        self.cells = cells
    }

    /// As if someone had selected only that area; with the cells that are completely in it.
    func part(_ x: Int, _ y: Int, _ width: Int, _ height: Int) -> (image: CGImage, cells: [String]) {
        let area = CGRect(x: x, y: y, width: width, height: height)
        return (image.cropping(to: area)!, cells.filter { area.contains($0.box) }.map(\.text))
    }
}

/// At least 98 % have to be exactly right, as Vision doesn't read the same picture the same every time. Nothing that's
/// right may be in the wrong place or there twice.
private func checkRead(_ name: String, _ read: [String], _ expected: [String]) {
    let known = Set(expected), right = read.filter { known.contains($0) }
    let example = read.first { !known.contains($0) }.map { ", e.g. “\($0)”" } ?? ""
    check("\(name): everything", Double(right.count) >= Double(expected.count) * 0.98 && Double(read.count) <= Double(expected.count) * 1.02,
          "\(right.count) of \(expected.count) right, \(read.count - right.count) wrong\(example)")
    var rest = expected[...]
    let misplaced = right.first { text in
        guard let index = rest.firstIndex(of: text) else { return true }
        rest = rest[(index + 1)...]
        return false
    }
    check("\(name): in order", misplaced == nil, misplaced ?? "")
}

private func testScreens() {
    for (name, width, height, scale, dark) in [("a 5K display", 5120, 2880, 2, false), ("a display that isn't Retina", 2560, 1440, 1, true)] as [(String, Int, Int, CGFloat, Bool)] {
        let (image, lines) = screen(width, height, scale: scale, dark: dark), started = Date()
        let read = readText(image, scale: scale).lines
        note(String(format: "time: %@, %d lines in %.1f s", name as NSString, lines.count, Date().timeIntervalSince(started)))
        checkRead("\(name) full of text", read, lines)
    }

    // Numbers: Vision takes whole pieces of such a table for upside down
    let table = Spreadsheet(width: 2560, height: 1440, scale: 1, fontSize: 12, dark: true), all = table.part(0, 0, 2560, 1440), tableStarted = Date()
    let numbers = readText(all.image, scale: 1).lines
    note(String(format: "time: a table, %d cells in %.1f s", all.cells.count, Date().timeIntervalSince(tableStarted)))
    checkRead("a table of numbers, not Retina", numbers, all.cells)

    // A title too high for any piece, a code across two of them, a label on its side, and small text
    let width = 3456, height = 2234, scale: CGFloat = 2
    let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
    context.setFillColor(.white)
    context.fill(CGRect(x: 0, y: 0, width: width, height: height))
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(cgContext: context, flipped: false)
    for (text, size, x, y) in [("Quarterly results 2026", 150, 100, 620), ("Two new laboratories opened in Geneva and Lyon", 26, 120, 500), ("Source: internal report, page 17", 22, 120, 440), ("Please do not hand this out", 22, 120, 400)] as [(String, CGFloat, CGFloat, CGFloat)] {
        NSAttributedString(string: text, attributes: [.font: NSFont.systemFont(ofSize: size * scale / 2), .foregroundColor: NSColor.black]).draw(at: NSPoint(x: x * scale, y: y * scale))
    }
    context.translateBy(x: 90, y: 750)
    context.rotate(by: .pi / 2)
    NSAttributedString(string: "Relative humidity of the air in the new laboratories", attributes: [.font: NSFont.systemFont(ofSize: 13 * scale), .foregroundColor: NSColor.black]).draw(at: .zero)
    context.rotate(by: -.pi / 2)
    context.translateBy(x: -90, y: -750)
    NSGraphicsContext.restoreGraphicsState()
    let filter = CIFilter(name: "CIQRCodeGenerator")!
    filter.setValue(Data("https://example.com/macqol".utf8), forKey: "inputMessage")
    let code = filter.outputImage!.transformed(by: CGAffineTransform(scaleX: 9, y: 9))
    context.draw(CIContext().createCGImage(code, from: code.extent)!, in: CGRect(x: 1050, y: 250, width: code.extent.width, height: code.extent.height))
    let slide = readText(context.makeImage()!, scale: scale)
    let label = "Relative humidity of the air in the new laboratories"
    check("a slide: large title and small text", slide.lines.filter { $0 != label } == ["Quarterly results 2026", "Two new laboratories opened in Geneva and Lyon", "Source: internal report, page 17", "Please do not hand this out"], "\(slide.lines)")
    check("…and a label on its side, over two pieces", slide.lines.contains(label), "\(slide.lines)")
    check("…and its QR code, once", slide.codes == ["https://example.com/macqol"], "\(slide.codes)")
}

private func testUpsideDown() {
    // Until 1.0.1, 31 of 70, 35 of 110, none of 70 and none of 115 were right. At two pixels per point, the last two are
    // upside down again; the third is at 1.5, too
    for (name, scale, fontSize, dark, x, y, width, height) in [
        ("not Retina", 1, 12, true, 1932, 252, 460, 294), ("not Retina, larger", 1, 12, true, 184, 945, 460, 462),
        ("Retina", 2, 13, false, 171, 1221, 1330, 478), ("Retina, dark", 2, 14, true, 771, 371, 1142, 1184)
    ] as [(String, CGFloat, CGFloat, Bool, Int, Int, Int, Int)] {
        let table = Spreadsheet(width: scale == 1 ? 2560 : 3000, height: scale == 1 ? 1440 : 2000, scale: scale, fontSize: fontSize, dark: dark)
        let (image, cells) = table.part(x, y, width, height), known = Set(cells)
        check("numbers, \(name): small enough to be read in one go", !LargePictureReader.isNeeded(for: image, scale: scale))
        // Without the cells at the edges that were selected only in part
        checkRead("numbers, \(name)", readText(image, scale: scale).lines.filter { known.contains($0) }, cells)
    }

    // Text that really is upside down
    let size = NSSize(width: 900, height: 260)
    let context = CGContext(data: nil, width: 900, height: 260, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
    context.setFillColor(.white)
    context.fill(CGRect(origin: .zero, size: size))
    context.translateBy(x: size.width, y: size.height)
    context.rotate(by: .pi)
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(cgContext: context, flipped: false)
    for (text, y) in [("Hello World", 160), ("Second line here", 90)] {
        NSAttributedString(string: text, attributes: [.font: NSFont.systemFont(ofSize: 40), .foregroundColor: NSColor.black]).draw(at: NSPoint(x: 40, y: y))
    }
    NSGraphicsContext.restoreGraphicsState()
    for scale in [1, 2] as [CGFloat] {
        let read = readText(context.makeImage()!, scale: scale).lines
        check("text that is upside down, at \(Int(scale))x: still read, once", read.sorted() == ["Hello World", "Second line here"], "\(read)")
    }
}
