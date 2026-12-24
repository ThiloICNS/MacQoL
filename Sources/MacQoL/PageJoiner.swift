import CoreGraphics
import Foundation

/// One picture of a page, in the pixels macOS delivers: blue, green, red and alpha bytes. The pixels are only there
/// while it's being handed over.
struct PageFrame {
    let width: Int
    let height: Int
    /// From one row to the next, in pixels.
    let rowLength: Int
    let pixels: UnsafePointer<UInt32>
    var colorSpace: CGColorSpace?
    /// How many pixels a point has.
    var scale: CGFloat = 1
}

/// Joins pictures of a page that's being scrolled into one long picture.
///
/// Every picture is divided into fields: 16 pixels wide, one high. What two pictures have in common tells how far the
/// page moved in between. A field that moved along shows the page; one that didn't shows something in front of it: a
/// header, a sidebar, a floating button, the highlight under the mouse. Those are left out wherever the page was seen
/// without them, so a header comes only once, at the top, and a footer at the end.
///
/// Not for the main thread: a picture takes some milliseconds.
final class PageJoiner {
    enum Step: Equatable {
        /// The page is where it was.
        case still
        /// It moved up by that many rows of pixels, or down.
        case moved(Int)
        /// It has too little in common with the last picture to tell where it belongs, so it's left out. The next one
        /// is compared with the last one that did fit.
        case lost
        /// The long picture can't get any longer.
        case full
    }

    /// Many apps don't take pictures higher than 32,767 pixels.
    static let maxHeight = 32_000
    /// 256 MB, should all of it be needed.
    static let maxPixels = 64_000_000
    /// Narrower or lower ones show too little.
    static let minSize = 32

    let width: Int
    let height: Int
    /// The first and last row so far, counted from the first picture's top.
    private(set) var top = 0
    private(set) var bottom: Int
    private(set) var counts = (pictures: 1, moved: 0, lost: 0)

    /// Where the last picture's top is on the page.
    private(set) var position = 0
    private var direction = 0

    private let maxRows: Int
    private let columns: Int
    /// The columns at the right edge are left out when looking for how far the page moved: macOS's scroll bar moves
    /// there, and not along with the page.
    private let usedColumns: Int
    private let groups: Int
    private let page: Page
    private let first: UnsafeMutablePointer<UInt32>
    private let firstLooks: [UInt32]
    private let colorSpace: CGColorSpace
    private var isOpaque: Bool
    private var last: Fields
    private var next: Fields

    // For every field of the pictures, how often it showed the page, how often something else, and how often something
    // that stayed where it was
    private var seenPage: [Int32]
    private var seenOther: [Int32]
    private var seenStill: [Int32]
    /// The same for the last movement alone: 1 if it was something else, -1 if it was the page.
    private var signs: [Int8]
    /// How many movements more spoke against a row showing the page than for it.
    private var doubts: [Int]
    /// How many rows at the pictures' top and bottom don't move along with the page.
    private(set) var header = 0
    private(set) var footer = 0
    /// The page's rows that have been seen, without the header and footer of the pictures furthest up and down. What was
    /// at the first picture's top and bottom counts as the page until the page has moved that way.
    var content: Range<Int> {
        let first = top < 0 ? top + header : 0, end = bottom > height ? bottom - footer : height
        return first..<max(first, end)
    }

    /// Whether the page is what a row usually shows. It isn't in headers and footers.
    private var showsPage: [Bool]
    /// Which columns don't move along: a sidebar.
    private var staysPut: [Bool]
    /// For every column, the lowest row in the upper half, and the highest in the lower half, where something surely
    /// stayed put. An empty area beyond it belongs to it.
    private var stillAbove: [Int]
    private var stillBelow: [Int]
    private var kinds: [Kind]
    private var sidebars: [Range<Int>] = []
    private var emptyRows: [Range<Int>: Int] = [:]

    /// Nil if the picture is too small, or if there isn't enough memory.
    init?(_ frame: PageFrame) {
        guard frame.width >= Self.minSize, frame.height >= Self.minSize else { return nil }
        width = frame.width
        height = frame.height
        bottom = frame.height
        maxRows = max(frame.height, min(Self.maxHeight, Self.maxPixels / frame.width))
        columns = frame.width / Field.width
        let scrollBar = frame.width >= 320 ? Int((18 * frame.scale).rounded(.up)) : 0
        usedColumns = max(1, (frame.width - scrollBar) / Field.width)
        groups = max(1, usedColumns / Field.perGroup)
        guard let page = Page(rows: maxRows, width: frame.width, columns: columns) else { return nil }
        self.page = page
        first = .allocate(capacity: frame.width * frame.height)
        colorSpace = frame.colorSpace ?? CGColorSpace(name: CGColorSpace.sRGB)!
        last = Fields(rows: frame.height, columns: columns, groups: groups)
        next = Fields(rows: frame.height, columns: columns, groups: groups)
        seenPage = Array(repeating: 0, count: frame.height * columns)
        seenOther = seenPage
        seenStill = seenPage
        signs = Array(repeating: 0, count: frame.height * columns)
        doubts = Array(repeating: 0, count: frame.height)
        showsPage = Array(repeating: true, count: frame.height)
        staysPut = Array(repeating: false, count: columns)
        stillAbove = Array(repeating: -1, count: columns)
        stillBelow = Array(repeating: frame.height, count: columns)
        kinds = Array(repeating: .page, count: frame.height * columns)
        isOpaque = last.read(frame)
        firstLooks = Array(UnsafeBufferPointer(start: last.hashes, count: frame.height * columns))

        for y in 0..<height {
            memcpy(first + y * width, frame.pixels + y * frame.rowLength, width * 4)
            for column in 0..<columns {
                let field = y * columns + column
                page.show(frame, row: y, at: y, column, .page, look: last.hashes[field], times: 3)
            }
        }
    }

    deinit {
        first.deallocate()
    }

    /// `frame` has to be as big as the first one.
    func add(_ frame: PageFrame) -> Step {
        precondition(frame.width == width && frame.height == height)
        counts.pictures += 1
        page.time += 1
        isOpaque = next.read(frame) && isOpaque
        guard memcmp(next.hashes, last.hashes, height * columns * 4) != 0 else { return .still }

        guard let by = shift() else {
            counts.lost += 1
            return .lost
        }
        if by == 0 {
            update(frame)
        } else {
            guard max(bottom, position + by + height) - min(top, position + by) <= maxRows else { return .full }
            move(frame, by: by)
        }
        swap(&last, &next)
        return by == 0 ? .still : .moved(by)
    }

    // MARK: - How far the page moved

    /// Nil if there's no telling.
    private func shift() -> Int? {
        // If most of it stayed, something small moved, but not the page
        let still = whatStayed()
        guard still.changed * 5 >= still.stayed else { return 0 }
        // Where all rows are there more than once, as in a table, blocks of them may not be
        for blockSize in [1, 24] {
            last.findRows(in: blockSize, usedColumns: usedColumns)
            next.findRows(in: blockSize, usedColumns: usedColumns)
            if let by = bestShift(blockSize: blockSize, changed: still.changed) {
                return by
            }
        }
        // Something changed while the page stayed where it was, a large picture perhaps, or all of it is new. As long as
        // headers and sidebars aren't known, they may be what stayed
        return still.stayed * (counts.moved < 3 ? 2 : 20) >= still.changed ? 0 : nil
    }

    private func bestShift(blockSize: Int, changed: Int) -> Int? {
        // Rows that are there only once in both pictures say how far they moved
        var votes = [Int32](repeating: 0, count: 2 * height)
        for group in 0..<groups {
            for (row, y) in next.rows[group] where y >= 0 {
                if let before = last.rows[group][row], before >= 0 {
                    votes[Int(before - y) + height] += 1
                }
            }
        }
        votes[height] = 0
        let likely = votes.indices.filter { votes[$0] >= 6 }.sorted { votes[$0] > votes[$1] }.prefix(8).map { $0 - height }

        // The same picture or table twice on a page can outvote the truth, and a picture that has just loaded speaks
        // against it. So everything both pictures show counts, row by row; and a page doesn't leap or turn around from
        // one picture to the next.
        var best: (by: Int, score: Double)?
        for by in likely {
            let fit = compare(by: by)
            guard fit.agreeing >= 3, fit.fields * 12 >= changed else { continue }
            var score = Double(fit.agreeing) / Double(fit.agreeing + fit.differing)
            // With many rows that are there only once, others may differ: a large picture may just have loaded. The more
            // so if the page goes on as before. What repeats easily fits somewhere else as well
            let goesOn = abs(by - direction) <= max(height / 20, abs(direction) / 2)
            let needed: Double
            switch votes[by + height] {
            case _ where blockSize > 1: needed = 0.8
            case 150...: needed = goesOn ? 0.05 : 0.2
            case 20...: needed = goesOn ? 0.25 : 0.6
            default: needed = 0.6
            }
            guard score >= needed else { continue }
            score -= 0.6 * max(0, Double(abs(by)) / Double(height) - 0.25)
            if by * direction < 0 {
                score -= 0.25
            }
            if best == nil || score > best!.score + 0.01 || (score > best!.score - 0.01 && abs(by) < abs(best!.by)) {
                best = (by, score)
            }
        }
        return best?.by
    }

    /// How many fields of the page look as they did in the last picture, and how many don't. Empty ones don't count,
    /// nor do headers, footers and sidebars as far as they're known.
    private func whatStayed() -> (stayed: Int, changed: Int) {
        var stayed = 0, changed = 0
        for y in stride(from: header, to: height - footer, by: 2) {
            for column in 0..<usedColumns where !staysPut[column] {
                let field = y * columns + column
                // Exactly: a gradient that has moved a little looks almost the same
                if last.hashes[field] != next.hashes[field] {
                    changed += 1
                } else if !next.isPlain[field] {
                    stayed += 1
                }
            }
        }
        return (stayed, changed)
    }

    /// How well the pictures fit if the page moved by that much: how many rows agree, and in how many fields.
    private func compare(by: Int) -> (agreeing: Int, differing: Int, fields: Int) {
        var agreeing = 0, differing = 0, fields = 0
        for y in stride(from: max(0, -by), to: min(height, height - by), by: 2) {
            var yes = 0, no = 0
            for column in 0..<usedColumns {
                let now = y * columns + column, before = now + by * columns
                // What stayed where it was may be a header, and pages are empty in many places: that says nothing
                if Fields.alike(last, now, next, now) { continue }
                if Fields.alike(last, before, next, now) {
                    yes += next.isPlain[now] ? 0 : 1
                } else if !Fields.alike(last, before, next, before) {
                    no += 1
                }
            }
            guard yes + no > 0 else { continue }
            fields += yes
            if yes * 10 >= (yes + no) * 7 {
                agreeing += 1
            } else {
                differing += 1
            }
        }
        return (agreeing, differing, fields)
    }

    // MARK: - What belongs to the page

    /// What a field shows, compared with the last picture.
    private enum Kind: UInt8 {
        /// Moved along with the page.
        case page
        /// Wasn't on screen before.
        case new
        /// Neither moved along nor stayed where it was: a picture that has just loaded, something that came out from
        /// under a header, or the page behind a see-through one.
        case changed
        /// Stayed where it was, but might be the page as well: empty, or a vertical line.
        case blank, line
        /// Stayed where it was while the page moved.
        case covered
    }

    private func move(_ frame: PageFrame, by: Int) {
        signs.withUnsafeMutableBufferPointer { _ = memset($0.baseAddress!, 0, $0.count) }
        for y in 0..<height {
            let wasSeen = y + by >= 0 && y + by < height
            for column in 0..<columns {
                let field = y * columns + column, before = field + by * columns
                let stayed = Fields.alike(last, field, next, field)
                if wasSeen, Fields.alike(last, before, next, field) {
                    if stayed {
                        kinds[field] = next.isPlain[field] ? .blank : .line
                    } else {
                        kinds[field] = .page
                        if !next.isPlain[field] {
                            seenPage[field] += 1
                            seenPage[before] += 1
                            signs[field] = -1
                            signs[before] = -1
                        }
                    }
                } else if stayed {
                    // Anything visible has to move with the page. An empty area can't be told from one that did, unless
                    // something else had to take its place
                    if isVisible(y, column) {
                        kinds[field] = .covered
                        seenOther[field] += 1
                        seenStill[field] += 1
                        signs[field] = 1
                    } else if wasSeen, !Fields.alike(last, before, next, before) {
                        kinds[field] = .covered
                        seenOther[field] += 1
                        signs[field] = 1
                    } else {
                        kinds[field] = .blank
                    }
                } else if wasSeen {
                    kinds[field] = .changed
                    // What was in its place before stayed there, so this was under it
                    let other = Fields.alike(last, before, next, before) ? before : field
                    seenOther[other] += 1
                    signs[other] = 1
                } else {
                    kinds[field] = .new
                }
            }
        }
        findHeadersAndSidebars()
        sidebars = findSidebars()

        if counts.moved < 30 {
            // The first picture had nothing to compare with. By now it shows what in it wasn't the page
            for y in 0..<height where y < header || y >= height - footer || counts.moved == 0 {
                for column in 0..<columns where y < header || y >= height - footer || kinds[y * columns + column] == .covered {
                    page.uncover(row: y, column, look: firstLooks[y * columns + column])
                }
            }
        }
        position += by
        direction = by
        counts.moved += 1
        top = min(top, position)
        bottom = max(bottom, position + height)
        for y in 0..<height {
            for column in 0..<columns {
                let field = y * columns + column
                page.show(frame, row: y, at: position + y, column, trust(kinds[field], y: y, column),
                          look: next.hashes[field], isOutermost: isOutermost(y), hasChanged: kinds[field] == .changed)
            }
        }
    }

    /// Whether a field isn't just part of an empty area. A thin line isn't, either.
    private func isVisible(_ y: Int, _ column: Int) -> Bool {
        let field = y * columns + column, reach = 3
        guard next.isPlain[field] else { return true }
        return y >= reach && y < height - reach
            && next.hashes[field - reach * columns] != next.hashes[field] && next.hashes[field + reach * columns] != next.hashes[field]
    }

    /// Whether the page was never further up, for the upper rows of a picture, or further down, for the lower ones. A
    /// header belongs at the top of the long picture and a footer at its end.
    private func isOutermost(_ y: Int) -> Bool {
        y < height / 2 ? position <= top : position + height >= bottom
    }

    /// The rows between header and footer. Where these end is a guess, so the rows next to them don't count.
    private var body: Range<Int> {
        let first = header > 0 ? header + 2 : 0, end = footer > 0 ? height - footer - 2 : height
        return first..<max(first, end)
    }

    private func trust(_ kind: Kind, y: Int, _ column: Int) -> Page.Trust {
        guard kind != .covered, body.contains(y) else { return .covered }
        let field = y * columns + column
        if kind == .page, !next.isPlain[field] { return .page }
        // At the right edge, only the scroll bar comes and goes
        if column >= usedColumns, kind == .new || kind == .changed { return .covered }
        // Once is no rule: that may be a picture that has just loaded
        guard showsPage[y], seenOther[field] <= max(1, seenPage[field]) else { return .doubtful }
        return kind == .blank && (y <= stillAbove[column] || y >= stillBelow[column]) ? .doubtful : .page
    }

    /// Something changed while the page stayed where it was: a picture has loaded, or text is being written.
    private func update(_ frame: PageFrame) {
        for y in 0..<height {
            for column in 0..<columns {
                let field = y * columns + column
                guard !Fields.alike(last, field, next, field) else { continue }
                // At the right edge, only the scroll bar's going away
                let isPage = showsPage[y] && !staysPut[column] && (column < usedColumns || next.isPlain[field])
                page.show(frame, row: y, at: position + y, column, isPage ? .page : .covered,
                          look: next.hashes[field], isOutermost: isOutermost(y), hasChanged: true, times: 3)
            }
        }
    }

    /// From all pictures so far: in which rows and columns the page doesn't show.
    private func findHeadersAndSidebars() {
        // Nothing ever moves in a sidebar's columns
        var moves = [Bool](repeating: false, count: columns)
        for column in 0..<columns {
            var page = 0
            for y in 0..<height {
                page += Int(seenPage[y * columns + column])
            }
            moves[column] = page >= 8
        }
        // Every movement counts the same, so that a large picture that loads doesn't make its place look like a header
        for y in 0..<height {
            var sum = 0
            for column in 0..<usedColumns where moves[column] {
                sum += Int(signs[y * columns + column])
            }
            doubts[y] += sum.signum()
        }
        // Below the header and above the footer, the page is seen more often than something else. So they end where
        // the most speaks for them, counted from the edge.
        func depth(_ doubts: some Sequence<Int>) -> Int {
            var sum = 0, most = 0, depth = 0
            for (count, row) in doubts.enumerated() {
                sum += row
                if sum > most {
                    most = sum
                    depth = count + 1
                }
            }
            return depth
        }
        header = depth(doubts)
        footer = min(depth(doubts.reversed()), height - header)
        for y in 0..<height {
            showsPage[y] = body.contains(y) && doubts[y] <= 0
        }
        for column in 0..<columns {
            var stillRows = 0
            stillAbove[column] = -1
            stillBelow[column] = height
            for y in 0..<height where seenStill[y * columns + column] > seenPage[y * columns + column] {
                if y >= header && y < height - footer {
                    stillRows += 1
                }
                if y < height / 2 {
                    stillAbove[column] = y
                } else {
                    stillBelow[column] = min(stillBelow[column], y)
                }
            }
            staysPut[column] = !moves[column] && stillRows >= 8
        }
    }

    // MARK: - The long picture

    /// Changes whenever these rows of the page look different.
    func version(of rows: Range<Int>) -> Int {
        let rows = rows.clamped(to: top..<bottom)
        return rows.reduce(0) { max($0, Int(page.changed(row: $1))) } + sidebars.reduce(0) { $0 + ($1.lowerBound + 1) * 7919 + $1.upperBound * 104_729 }
    }

    /// The most common color of a row: that of an empty area next to it.
    func color(of row: Int) -> CGColor? {
        let row = page.pixels(row: min(max(row, top), bottom - 1))
        var counts: [UInt32: Int] = [:]
        for x in stride(from: 0, to: width, by: max(1, width / 64)) {
            counts[row[x], default: 0] += 1
        }
        guard let pixel = counts.max(by: { $0.value < $1.value })?.key else { return nil }
        let parts = [16, 8, 0].map { CGFloat(pixel >> UInt32($0) & 0xFF) / 255 }
        return CGColor(colorSpace: colorSpace, components: parts + [1])
    }

    /// These rows of the page, as far as they've been seen. It's a copy, so more can be added later. If they're only a part
    /// of the long picture, `start` is where that begins. Nil if there's nothing or not enough memory.
    func picture(of wanted: Range<Int>, start: Int? = nil) -> CGImage? {
        let wanted = wanted.clamped(to: top..<bottom), bytesPerRow = width * 4
        guard !wanted.isEmpty, let copy = malloc(wanted.count * bytesPerRow) else { return nil }
        memcpy(copy, page.pixels(row: wanted.lowerBound), wanted.count * bytesPerRow)
        if counts.moved > 0 {
            // A sidebar comes where the picture begins, as it was next to these rows in the first one
            let start = start ?? wanted.lowerBound
            for sidebar in sidebars {
                showOnce(sidebar, from: ((0..<height).contains(start) ? start : 0) + wanted.lowerBound - start,
                         in: copy.assumingMemoryBound(to: UInt32.self), rows: wanted.count)
            }
        }
        guard let provider = CGDataProvider(dataInfo: nil, data: copy, size: wanted.count * bytesPerRow, releaseData: { _, data, _ in free(UnsafeMutableRawPointer(mutating: data)) }) else {
            free(copy)
            return nil
        }
        let alpha: CGImageAlphaInfo = isOpaque ? .noneSkipFirst : .premultipliedFirst
        return CGImage(width: width, height: wanted.count, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: bytesPerRow, space: colorSpace,
                       bitmapInfo: CGBitmapInfo(rawValue: alpha.rawValue | CGBitmapInfo.byteOrder32Little.rawValue),
                       provider: provider, decode: nil, shouldInterpolate: true, intent: .defaultIntent)
    }

    /// The columns at the left and right that stay put. Empty ones between them and the page don't belong to them.
    private func findSidebars() -> [Range<Int>] {
        let moving = (0..<columns).filter { column in (0..<height).contains { seenPage[$0 * columns + column] > 0 } }
        guard let first = moving.first, let last = moving.last else { return [] }
        var sidebars: [Range<Int>] = []
        if let end = (0..<first).last(where: { staysPut[$0] }) { sidebars.append(0..<(end + 1)) }
        if let start = (last..<columns).first(where: { staysPut[$0] }) { sidebars.append(start..<columns) }
        return sidebars
    }

    /// A sidebar is there in every picture. It's shown at the top, as in the first one from row `y` on, and goes on empty.
    private func showOnce(_ sidebar: Range<Int>, from y: Int, in picture: UnsafeMutablePointer<UInt32>, rows: Int) {
        let start = sidebar.lowerBound * Field.width
        let end = sidebar.upperBound == columns ? width : sidebar.upperBound * Field.width
        let empty = emptyRow(in: start..<end)
        for row in 0..<rows {
            memcpy(picture + row * width + start, first + ((0..<height).contains(y + row) ? y + row : empty) * width + start, (end - start) * 4)
        }
    }

    /// Where the first picture shows an empty row of a sidebar: the one there are most of.
    private func emptyRow(in pixels: Range<Int>) -> Int {
        if let known = emptyRows[pixels] { return known }
        var count: [UInt64: (rows: Int, first: Int)] = [:]
        for y in 0..<height {
            var row = Field.seed
            for x in pixels {
                row = Field.mix(row, UInt64(first[y * width + x]))
            }
            count[row, default: (0, y)].rows += 1
        }
        let empty = count.values.max { $0.rows < $1.rows }!.first
        emptyRows[pixels] = empty
        return empty
    }

    /// For the log: numbers only.
    var summary: String {
        let sidebars = sidebars.map { String($0.count * Field.width) }.joined(separator: " and ")
        return "\(width)×\(height) px, \(counts.pictures) pictures, \(counts.moved) moved, \(counts.lost) lost, \(bottom - top) rows, "
            + "header \(header), footer \(footer), sidebars \(sidebars.isEmpty ? "none" : sidebars)"
    }
}

// MARK: - Fields

private enum Field {
    static let width = 16
    /// So many next to each other are looked for together.
    static let perGroup = 6
    static let seed: UInt64 = 0x9E37_79B9_7F4A_7C15

    @inline(__always) static func mix(_ hash: UInt64, _ value: UInt64) -> UInt64 {
        let mixed = (hash ^ value) &* 0xD6E8_FEB8_6659_FD93
        return mixed ^ (mixed &>> 32)
    }
}

/// What's needed of a picture to compare it with another one.
private final class Fields {
    private let rowCount: Int
    private let columns: Int
    private let groups: Int
    /// Of all pixels in a field.
    let hashes: UnsafeMutablePointer<UInt32>
    /// How bright a field is in four places, for telling pixels that differ by a trace only from others: gradients are
    /// drawn with noise.
    private let looks: UnsafeMutablePointer<SIMD4<UInt8>>
    /// Whether a field has only one color.
    let isPlain: UnsafeMutablePointer<Bool>
    /// For every group of columns, where which row of pixels is, or block of rows. -1 if it's there more than once.
    private(set) var rows: [[UInt64: Int32]]
    /// How many rows the blocks have; 0 if they haven't been looked for yet.
    private var foundIn = 0

    init(rows: Int, columns: Int, groups: Int) {
        rowCount = rows
        self.columns = columns
        self.groups = groups
        hashes = .allocate(capacity: rows * columns)
        looks = .allocate(capacity: rows * columns)
        isPlain = .allocate(capacity: rows * columns)
        self.rows = Array(repeating: [:], count: groups)
    }

    deinit {
        hashes.deallocate()
        looks.deallocate()
        isPlain.deallocate()
    }

    @inline(__always) static func alike(_ a: Fields, _ i: Int, _ b: Fields, _ j: Int) -> Bool {
        if a.hashes[i] == b.hashes[j] { return true }
        let x = a.looks[i], y = b.looks[j]
        return all((pointwiseMax(x, y) &- pointwiseMin(x, y)) .<= 4)
    }

    /// Returns whether the picture is opaque.
    func read(_ frame: PageFrame) -> Bool {
        foundIn = 0
        let parts = 8
        var isOpaque = [Bool](repeating: true, count: parts)
        isOpaque.withUnsafeMutableBufferPointer { isOpaque in
            let isOpaque = isOpaque.baseAddress!
            DispatchQueue.concurrentPerform(iterations: parts) { part in
                var opacity: UInt32 = .max
                for y in (part * rowCount / parts)..<((part + 1) * rowCount / parts) {
                    opacity &= readRow(y, of: frame)
                }
                isOpaque[part] = opacity >> 24 == 255
            }
        }
        return !isOpaque.contains(false)
    }

    private func readRow(_ y: Int, of frame: PageFrame) -> UInt32 {
        let row = frame.pixels + y * frame.rowLength
        var opacity = SIMD4<UInt32>(repeating: .max)
        for column in 0..<columns {
            let pixels = UnsafeRawPointer(row + column * Field.width), one = SIMD4<UInt32>(repeating: row[column * Field.width])
            var hash = SIMD4<UInt32>(0x9E37_79B1, 0x85EB_CA77, 0xC2B2_AE3D, 0x27D4_EB2F)
            var different = SIMD4<UInt32>.zero, look = SIMD4<UInt8>.zero
            for place in 0..<4 {
                let four = pixels.loadUnaligned(fromByteOffset: place * 16, as: SIMD4<UInt32>.self)
                hash = (hash ^ four) &* 0x9E37_79B1
                hash ^= hash &>> 15
                different |= four ^ one
                opacity &= four
                let redAndBlue = (four & 0x00FF_00FF).wrappedSum(), green = ((four &>> 8) & 0xFF).wrappedSum()
                look[place] = UInt8(truncatingIfNeeded: ((redAndBlue >> 16) &+ (redAndBlue & 0xFFFF) &+ 2 &* green) >> 4)
            }
            var all = Field.mix(Field.mix(Field.seed, UInt64(hash[0]) << 32 | UInt64(hash[1])), UInt64(hash[2]) << 32 | UInt64(hash[3]))
            if column == columns - 1 {
                // The last field has the pixels that are left over, too
                for x in (columns * Field.width)..<frame.width {
                    all = Field.mix(all, UInt64(row[x]))
                    different |= SIMD4(repeating: row[x]) ^ one
                    opacity &= SIMD4(repeating: row[x])
                }
            }
            let field = y * columns + column
            hashes[field] = UInt32(truncatingIfNeeded: all)
            looks[field] = look
            isPlain[field] = different == .zero
        }
        return opacity[0] & opacity[1] & opacity[2] & opacity[3]
    }

    /// Notes where which block of so many rows is, for each group of columns. Empty ones are left out.
    func findRows(in blockSize: Int, usedColumns: Int) {
        guard blockSize != foundIn else { return }
        foundIn = blockSize
        rows.withUnsafeMutableBufferPointer { rows in
            let rows = rows.baseAddress!
            DispatchQueue.concurrentPerform(iterations: groups) { group in
                let columnsOfGroup = (group * usedColumns / groups)..<((group + 1) * usedColumns / groups)
                var found: [UInt64: Int32] = [:]
                found.reserveCapacity(rowCount)
                // The rows of a block, each shifted by one more bit, so that the first can be taken out again
                var hashes = [UInt64](repeating: 0, count: rowCount), block: UInt64 = 0, visible = 0
                for y in 0..<rowCount {
                    var row = Field.seed, isEmpty = true
                    for field in (y * columns + columnsOfGroup.lowerBound)..<(y * columns + columnsOfGroup.upperBound) {
                        row = Field.mix(row, UInt64(self.hashes[field]))
                        isEmpty = isEmpty && isPlain[field]
                    }
                    hashes[y] = isEmpty ? row & ~1 : row | 1
                    block = (block << 1 | block >> 63) ^ hashes[y]
                    visible += isEmpty ? 0 : 1
                    if y >= blockSize {
                        let gone = hashes[y - blockSize]
                        block ^= gone << UInt64(blockSize) | gone >> UInt64(64 - blockSize)
                        visible -= Int(gone & 1)
                    }
                    if y >= blockSize - 1, visible > 0 {
                        found[block] = found[block] == nil ? Int32(y) : -1
                    }
                }
                rows[group] = found
            }
        }
    }
}

// MARK: - The page

/// The page's pixels as far as they're known, with room above and below the first picture. macOS only provides the
/// memory that's really written to.
private final class Page {
    /// How sure it is that a field of a picture shows the page.
    enum Trust: UInt8, Comparable {
        case none
        /// Something in front of the page.
        case covered
        case doubtful
        case page

        static func < (a: Trust, b: Trust) -> Bool { a.rawValue < b.rawValue }
    }

    /// What a field looks like, and what it looked like otherwise. Most of the time, a page is seen as it is, and only
    /// for a while with something in front of it. So what's seen more often is right.
    private struct Note {
        var look: UInt32
        var other: UInt32
        var count: UInt8
        var otherCount: UInt8
        var trust: Trust
    }

    private let rows: Int
    private let width: Int
    private let columns: Int
    private let pixels: UnsafeMutablePointer<UInt32>
    private let notes: UnsafeMutablePointer<Note>
    /// When a row looked different for the last time.
    private let changes: UnsafeMutablePointer<UInt32>
    var time: UInt32 = 1

    /// For rows from `-rows` up to `rows`.
    init?(rows: Int, width: Int, columns: Int) {
        guard let pixels = calloc(2 * rows * width, MemoryLayout<UInt32>.stride) else { return nil }
        guard let notes = calloc(2 * rows * columns, MemoryLayout<Note>.stride) else {
            free(pixels)
            return nil
        }
        changes = .allocate(capacity: 2 * rows)
        changes.initialize(repeating: 0, count: 2 * rows)
        self.rows = rows
        self.width = width
        self.columns = columns
        self.pixels = pixels.assumingMemoryBound(to: UInt32.self)
        self.notes = notes.assumingMemoryBound(to: Note.self) // All zero: nothing known
    }

    deinit {
        free(pixels)
        free(notes)
        changes.deallocate()
    }

    func pixels(row: Int) -> UnsafeMutablePointer<UInt32> {
        pixels + (row + rows) * width
    }

    func changed(row: Int) -> UInt32 {
        changes[row + rows]
    }

    /// Shows what the page's row `target` looks like in `column`: as in `row` of `frame`. Something in front of the page
    /// replaces something else there only if it's `isOutermost`. If the page itself `hasChanged`, how often it looked
    /// otherwise before doesn't count much.
    @inline(__always) func show(
        _ frame: PageFrame, row: Int, at target: Int, _ column: Int, _ trust: Trust, look: UInt32,
        isOutermost: Bool = false, hasChanged: Bool = false, times: UInt8 = 1
    ) {
        let note = notes + (target + rows) * columns + column
        if trust > note.pointee.trust {
            note.pointee.count = times
            note.pointee.otherCount = 0
        } else if trust < note.pointee.trust {
            return
        } else if trust == .covered {
            guard isOutermost else { return }
        } else {
            if look == note.pointee.look {
                note.pointee.count = min(note.pointee.count, 250) + times
                return
            }
            if hasChanged {
                note.pointee.count = min(note.pointee.count, 1)
            }
            let count = look == note.pointee.other ? min(note.pointee.otherCount, 250) + times : times
            note.pointee.other = look
            note.pointee.otherCount = count
            guard count > note.pointee.count else { return }
            note.pointee.other = note.pointee.look
            note.pointee.otherCount = note.pointee.count
            note.pointee.count = count
        }
        note.pointee.look = look
        note.pointee.trust = trust
        changes[target + rows] = time
        let x = column * Field.width, count = column == columns - 1 ? width - x : Field.width
        memcpy(pixels(row: target) + x, frame.pixels + row * frame.rowLength + x, count * 4)
    }

    /// `look` has turned out to be something in front of the page, if that's still what's known.
    func uncover(row: Int, _ column: Int, look: UInt32) {
        let note = notes + (row + rows) * columns + column
        if note.pointee.look == look {
            note.pointee.trust = min(note.pointee.trust, .covered)
        }
    }
}
