import Cocoa
import QuartzCore

/// What a pin shows: a part of a page. That's what its window shows, or would if it were higher. Everything counts in points
/// from where the window's top left corner was on the page when the pin was made.
struct PinContent {
    /// The last picture that was taken.
    var picture: CGImage?
    /// What it's a picture of. The pin may show less of it.
    var taken: CGRect
    /// What belongs to the pin.
    var area: CGRect
    /// What of that can be seen: fewer rows if it's longer than the pin.
    var view: CGRect

    init(picture: CGImage?, taken: CGRect, area: CGRect? = nil, view: CGRect? = nil) {
        self.picture = picture
        self.taken = taken
        self.area = area ?? taken
        self.view = view ?? self.area
    }

    var isLong: Bool { area.height > view.height + 0.5 }

    var pixelsPerPoint: CGFloat { CGFloat(picture?.width ?? 0) / max(1, taken.width) }

    /// Only that part of the picture.
    func cut(_ part: CGRect) -> CGImage? {
        let scale = pixelsPerPoint
        guard let picture, scale > 0 else { return nil }
        return picture.cropping(to: CGRect(
            x: ((part.minX - taken.minX) * scale).rounded(), y: ((part.minY - taken.minY) * scale).rounded(),
            width: (part.width * scale).rounded(), height: (part.height * scale).rounded()
        ))
    }
}

/// Follows the mouse with a pin's edges until it's let go. As far as the last picture that was taken goes, that only
/// changes how much of it the pin shows. Beyond it, the window is asked for more, and scrolled if it doesn't show that.
final class PinPull {
    /// The pin when its edges were taken.
    struct Start {
        let frame: NSRect
        let zoom: CGFloat
        let content: PinContent
        /// Set if the window that the pin was made of is there.
        let window: Window?
        /// What's known of the window's page.
        let page: LongPinCapture?
        let opacity: CGFloat
        let border: CGColor?
    }

    struct Window {
        let id: CGWindowID
        /// Quartz coordinates.
        let frame: CGRect
        /// Whether the pin lies over what it shows of it.
        let isBelow: Bool
        /// Where to scroll it (points from its top left): at what was selected at first. Elsewhere may be a sidebar.
        let selection: CGRect
    }

    enum End {
        /// Just a click.
        case click
        /// The pin shows that from now on, there. `page` is set if the window was asked for it.
        case pulled(PinContent, frame: NSRect, page: LongPinCapture?)
    }

    private let edges: PinEdges
    private let system: LongPinSystem
    /// What the pin is like. Asked once the edges move; from then on, the stage shows the pin instead.
    private let begin: () -> Start?
    private let onEnd: (End) -> Void

    private let firstMouse: NSPoint
    private let startTime = CACurrentMediaTime()
    private var clock: PullClock?
    private var lastTime = CACurrentMediaTime()
    /// How far the hand has moved the mouse, how much further than it can go, and when the mouse was put elsewhere last.
    private var moved = CGVector.zero
    private var surplus = CGVector.zero
    private var jumps = (count: 0, time: 0.0)
    /// Where the window is scrolled.
    private var aim: NSPoint?
    private var isReleased = false
    private var releaseTime = 0.0
    /// For the log: how often the screen showed something new since the edges move, and since when they do.
    private var shown = (count: 0, since: 0.0)

    // Once the edges move
    private var start: Start?
    private var geometry: PullGeometry!
    private(set) var stage: PullStage?
    private let label = PullLabel()
    private(set) var place: PullGeometry.Place!
    private var limits: PullGeometry.Limits!
    /// Set if the window can be asked for more: its columns that count, and its whole height; in points from its top left.
    private var strip: CGRect?
    /// Set if that goes on with what's known of its page already.
    private var page: LongPinCapture?
    /// What to say where the pin can't go on, unless something else turns out.
    private var limit = "That's all there is"
    /// How far the pin has grown at the end of the screen, since when it's held there, and what's left of a point.
    private var grown: CGFloat = 0
    private var heldSince: TimeInterval?
    private var fraction: CGFloat = 0
    private var capture: LongPinCapture?
    /// Known when the pull began: going beyond means scrolling, so that's done ahead.
    private var knownAtFirst: Range<Int>?
    private var progress = (known: 0..<0, time: 0.0)
    private var isFinishing = false

    /// How far ahead of the edge the window is scrolled, so that the page is there when the edge gets there.
    private static let reserve: CGFloat = 400

    init(_ edges: PinEdges, system: LongPinSystem, begin: @escaping () -> Start?, onEnd: @escaping (End) -> Void) {
        self.edges = edges
        self.system = system
        self.begin = begin
        self.onEnd = onEnd
        firstMouse = AccessibilityHelper.quartzToAppKit(system.mouse())
        clock = system.makeClock(firstMouse) { [weak self] in
            self?.goOn()
        }
    }

    /// Ends it without a result.
    func cancel() {
        clock?.stop()
        clock = nil
        label.close()
        capture?.stop()
        stage?.close()
    }

    /// For every picture the screen shows.
    private func goOn() {
        guard !isFinishing, clock != nil else { return }
        let now = CACurrentMediaTime(), passed = min(now - lastTime, 0.1)
        lastTime = now
        followMouse(now)
        if start == nil {
            // An unsteady hand may move it a little with a click. At the end of the screen, the mouse can't be moved further
            let distance = max(edges.isDisjoint(with: [.left, .right]) ? 0 : abs(moved.dx), edges.isDisjoint(with: [.top, .bottom]) ? 0 : abs(moved.dy))
            let isHeldAtEnd = now - startTime > 0.4 && isAtScreenEnd
            guard distance >= 3 || isHeldAtEnd else {
                if isReleased {
                    finish(.click)
                }
                return
            }
            guard let start = begin() else { return finish(.click) }
            take(start)
            shown.since = now
            heldSince = isHeldAtEnd ? startTime : nil
        }
        shown.count += 1
        let status = capture?.status
        limits = eased(farthest(status), passed)
        grow(status, now, passed)
        place = geometry.place(moved: moved, grown: grown, within: limits)
        ask(status)
        show(status)
        if isReleased {
            finishIfDone(status, now)
        } else {
            say(status)
        }
    }

    private func followMouse(_ now: TimeInterval) {
        guard !isReleased else { return }
        // If the mouse had to be put somewhere else to scroll the window, the edges still follow the hand. Asked in this order,
        // and not while it's on its way: that happens in the background
        let place = AccessibilityHelper.quartzToAppKit(system.mouse()), status = capture?.status
        if let status, status.mouseJumps != jumps.count {
            jumps = (status.mouseJumps, now)
        }
        let shift = status?.mouseShift ?? .zero
        // Nor if it leapt to where the window is scrolled, as long as that may happen: no hand does that
        let leapt = status?.mayMoveMouse == true && aim.map { hypot(place.x - $0.x, place.y - $0.y) < 40 && hypot(mouse.x - $0.x, mouse.y - $0.y) > 100 } ?? false
        if !leapt, jumps.count == 0 || now - jumps.time > 0.1 {
            moved = CGVector(dx: place.x - shift.dx - firstMouse.x - surplus.dx, dy: place.y + shift.dy - firstMouse.y - surplus.dy)
            if shift != .zero, let stage {
                // The end of the screen doesn't stop the hand then
                let area = stage.frame.insetBy(dx: -30, dy: -30), wanted = moved
                moved.dx = min(max(moved.dx, area.minX - firstMouse.x), area.maxX - firstMouse.x)
                moved.dy = min(max(moved.dy, area.minY - firstMouse.y), area.maxY - firstMouse.y)
                surplus.dx += wanted.dx - moved.dx
                surplus.dy += wanted.dy - moved.dy
            }
        }
        if !system.isMouseDown() {
            isReleased = true
            releaseTime = now
        }
    }

    private var mouse: NSPoint {
        NSPoint(x: firstMouse.x + moved.dx, y: firstMouse.y + moved.dy)
    }

    private var isAtScreenEnd: Bool {
        let room = system.room(firstMouse, nil)
        return edges.contains(.top) && mouse.y > room.maxY - 12 || edges.contains(.bottom) && mouse.y < room.minY + 12
    }

    private func take(_ start: Start) {
        self.start = start
        let content = start.content
        let window = start.window.map { AccessibilityHelper.quartzToAppKit($0.frame) }, room = system.room(firstMouse, window)
        geometry = PullGeometry(edges: edges, frame: start.frame, view: content.view, rows: content.area.minY...content.area.maxY,
                                zoom: start.zoom, room: room)
        if let window = start.window {
            let left = edges.contains(.left) ? 0 : max(0, content.area.minX)
            let right = edges.contains(.right) ? window.frame.width : min(window.frame.width, content.area.maxX)
            let needed = CGRect(x: left, y: 0, width: max(0, right - left), height: window.frame.height)
            let seen = start.page?.source.part ?? .zero
            if start.page?.status.hasMoved == true {
                // What has been scrolled can't be had in other columns, or in a window of another size
                page = seen.height == needed.height ? start.page : nil
                strip = page?.source.part
                limit = page == nil ? LongPinCapture.Failure.resized.message : "Long pins can't get wider"
            } else if needed.width >= 1 {
                page = seen.height == needed.height && seen.insetBy(dx: -0.1, dy: 0).contains(needed) ? start.page : nil
                strip = page?.source.part ?? needed
            }
        }
        let stage = PullStage(around: start.frame.union(room).union(window ?? room), opacity: start.opacity, border: start.border)
        self.stage = stage
        let last = (edges.contains(.top) ? content.area.minY : content.area.maxY) - content.taken.minY
        stage.background = content.picture?.color(ofRow: Int(last * content.pixelsPerPoint) - (edges.contains(.top) ? 0 : 1))
    }

    // MARK: How far it goes

    /// As far as the edges can go.
    private func farthest(_ status: LongPinCapture.Status?) -> PullGeometry.Limits {
        let taken = start!.content.taken
        var columns = taken.minX...taken.maxX, rows = taken.minY...taken.maxY
        if let strip, status?.failure == nil {
            columns = min(taken.minX, strip.minX)...max(taken.maxX, strip.maxX)
            rows = -.infinity ... .infinity
        }
        if let status, !status.known.isEmpty, let strip {
            let first = CGFloat(status.known.lowerBound) / status.scale, last = CGFloat(status.known.upperBound) / status.scale
            columns = strip.minX...strip.maxX
            rows = (status.endsAbove || status.failure != nil ? first : -.infinity)...(status.endsBelow || status.failure != nil ? last : .infinity)
        }
        return PullGeometry.Limits(columns: columns, rows: rows)
    }

    /// Once it turns out that there's less than the pin shows already, its edge goes back there, but not at once.
    private func eased(_ farthest: PullGeometry.Limits, _ passed: TimeInterval) -> PullGeometry.Limits {
        guard let place, let limits else { return farthest }
        func ease(_ shown: CGFloat, _ limit: CGFloat, _ last: CGFloat) -> CGFloat {
            let from = min(shown, last)
            guard limit < from else { return limit }
            let next = limit + (from - limit) * CGFloat(exp(-14 * passed))
            return next - limit < 0.5 ? limit : next
        }
        let first = -ease(-limits.rows.lowerBound, -farthest.rows.lowerBound, -place.rows.lowerBound)
        let last = ease(limits.rows.upperBound, farthest.rows.upperBound, place.rows.upperBound)
        return PullGeometry.Limits(columns: farthest.columns, rows: min(first, last)...max(first, last))
    }

    /// Held at the end of the screen, the pin grows on: slowly at first. Never faster than the page comes, so that no part
    /// of it is missing.
    private func grow(_ status: LongPinCapture.Status?, _ now: TimeInterval, _ passed: TimeInterval) {
        guard let place else { return }
        guard !isReleased, place.isAtScreenEnd else {
            heldSince = nil
            return
        }
        let since = heldSince ?? now, time = now - since - 0.3
        heldSince = since
        guard time > 0 else { return }
        let taken = start!.content.taken, isUp = edges.contains(.top)
        var known = isUp ? -taken.minY : taken.maxY
        if let status, !status.known.isEmpty {
            known = (isUp ? -CGFloat(status.known.lowerBound) : CGFloat(status.known.upperBound)) / status.scale
        }
        let last = isUp ? -place.rows.lowerBound : place.rows.upperBound
        let wanted = fraction + CGFloat(min(min(350 + max(0, time - 0.5) * 500, 1400) * passed, 24)), step = wanted.rounded(.down)
        // If the page comes later than that, or a picture is left out, the pin grows slower, but it doesn't leap
        grown += max(0, min(step, (known - last).rounded(.down)))
        fraction = wanted - step
    }

    private var isGrowing: Bool {
        heldSince.map { lastTime - $0 > 0.3 } ?? false
    }

    // MARK: Asking the window

    /// Whether the last picture has all of that.
    private func hasTaken(_ area: CGRect) -> Bool {
        start!.content.taken.insetBy(dx: -0.5, dy: -0.5).contains(area)
    }

    private func ask(_ status: LongPinCapture.Status?) {
        guard let window = start?.window, let strip else { return }
        guard let capture else {
            if !hasTaken(place.area) || (isGrowing && isAtTakenEnd) {
                startCapture(window, strip)
            }
            return
        }
        guard let status, !status.known.isEmpty, status.hasArrived || status.failure != nil || page != nil else { return }
        let rows = pixels(place.rows, status.scale)
        let visible = pixels(place.view.minY...place.view.maxY, status.scale), margin = LongPinCapture.tileHeight
        let knownAtFirst = knownAtFirst ?? status.known
        self.knownAtFirst = knownAtFirst
        var wanted = rows
        if !isReleased {
            let reserve = Int(Self.reserve * status.scale)
            if edges.contains(.bottom), isGrowing || rows.upperBound > knownAtFirst.upperBound {
                wanted = wanted.lowerBound..<(wanted.upperBound + reserve)
            } else if edges.contains(.top), isGrowing || rows.lowerBound < knownAtFirst.lowerBound {
                wanted = (wanted.lowerBound - reserve)..<wanted.upperBound
            }
        }
        let needsMore = wanted.lowerBound < status.known.lowerBound || wanted.upperBound > status.known.upperBound
        if stage?.isSeeThrough == true, !needsMore, !isReleased, status.failure == nil {
            // The window shows all of it, right there
            return
        }
        capture.show((visible.lowerBound - margin)..<(visible.upperBound + margin), start: pixels(start!.content.area.minY...start!.content.area.minY + 1, status.scale).lowerBound)
        guard status.failure == nil, stage?.hasPage(visible.clamped(to: status.known)) == true else { return }
        if stage?.isSeeThrough == true {
            // From here on, the pin shows the page itself: the window won't stay as it is
            capture.keepPage()
            stage?.isSeeThrough = false
        }
        let inside = CGRect(origin: .zero, size: window.frame.size), selection = window.selection.intersection(inside)
        let area = (selection.isEmpty ? inside.insetBy(dx: inside.width / 4, dy: inside.height / 4) : selection).offsetBy(dx: window.frame.minX, dy: window.frame.minY)
        aim = AccessibilityHelper.quartzToAppKit(CGPoint(x: area.midX, y: area.midY))
        capture.want(wanted, aimingAt: area)
    }

    /// Whether the pulled edge is where the last picture ends.
    private var isAtTakenEnd: Bool {
        let taken = start!.content.taken
        return edges.contains(.top) ? place.rows.lowerBound < taken.minY + 1 : place.rows.upperBound > taken.maxY - 1
    }

    private func pixels(_ rows: ClosedRange<CGFloat>, _ scale: CGFloat) -> Range<Int> {
        let first = Int((rows.lowerBound * scale).rounded())
        return first..<max(first + 1, first + Int(((rows.upperBound - rows.lowerBound) * scale).rounded()))
    }

    private func startCapture(_ window: Window, _ strip: CGRect) {
        let content = start!.content
        let known = page
        if known == nil {
            // From now on, it's only the window's part
            geometry = geometry.cut(to: strip)
        }
        let capture = known ?? LongPinCapture(source: PinSource(windowID: window.id, part: strip, placement: CGRect(origin: .zero, size: strip.size)), system: system)
        self.strip = capture.source.part
        self.capture = capture
        capture.onTiles = { [weak self] in
            self?.stage?.show($0, strip: strip, scale: capture.status.scale, isUp: self?.edges.contains(.top) == true)
        }
        // A new pin lies over its window: that shows best what there is, and right away. One that was moved has to be compared
        let isBelow = window.isBelow && known == nil
        let area = content.taken.offsetBy(dx: -strip.minX, dy: 0)
        guard capture.start(expecting: known == nil && !isBelow ? content.picture : nil, at: area, followingWindow: isBelow) else {
            self.capture = nil
            self.strip = nil
            return
        }
        progress = (0..<0, lastTime)
        if isBelow {
            stage?.isSeeThrough = true
            _ = system.uncover(window.id, content.area.offsetBy(dx: window.frame.minX, dy: window.frame.minY))
        }
    }

    // MARK: Showing it

    private func show(_ status: LongPinCapture.Status?) {
        guard let stage, let start else { return }
        if status?.failure != nil, stage.isSeeThrough {
            stage.isSeeThrough = false
        }
        stage.lay(place, zoom: start.zoom)
        stage.showOwn(start.content, isHidden: stage.isSeeThrough && !hasTaken(place.area))
    }

    private func say(_ status: LongPinCapture.Status?) {
        var text = "\(Int(place.view.width).formatted()) × \(Int(place.area.height).formatted())"
        let isUp = edges.contains(.top), rows = limits.rows
        let isHeldAtLimit = isGrowing && (isUp ? place.rows.lowerBound < rows.lowerBound + 1 : place.rows.upperBound > rows.upperBound - 1)
        if place.isAtLimit || isHeldAtLimit {
            if let failure = status?.failure {
                text = failure.message
            } else if isUp && status?.endsAbove == true || edges.contains(.bottom) && status?.endsBelow == true {
                text = "The page ends here"
            } else if strip == nil || start?.page?.status.hasMoved == true {
                text = limit
            }
        }
        label.show(text, at: mouse, pulling: edges)
    }

    // MARK: Done

    private func finishIfDone(_ status: LongPinCapture.Status?, _ now: TimeInterval) {
        guard let start, let stage else { return }
        let isSettled = limits.rows == farthest(status).rows
        guard let capture, let status, !(hasTaken(place.area) && (stage.isSeeThrough || status.known.isEmpty)) else {
            // The last picture has all of it
            guard isSettled || self.capture == nil else { return }
            explain(status?.failure)
            return finish(.pulled(PinContent(picture: start.content.picture, taken: start.content.taken, area: place.area, view: place.view), frame: place.frame, page: nil))
        }
        if status.known != progress.known {
            progress = (status.known, now)
        }
        let rows = pixels(place.rows, status.scale)
        if status.failure == nil {
            // As long as something comes, there's hope
            let waited = now - max(progress.time, releaseTime)
            if !status.hasArrived, waited > system.patience {
                HUDToast.show(LongPinCapture.Failure.noPicture.message, duration: 3)
                return finish(.pulled(PinContent(picture: start.content.picture, taken: start.content.taken, area: start.content.area, view: start.content.view), frame: start.frame, page: nil))
            }
            guard status.isResting || (status.hasArrived && waited > 2) else { return }
        }
        guard isSettled, !stage.isSeeThrough, let strip else { return }
        isFinishing = true
        explain(status.failure)
        let known = rows.clamped(to: status.known)
        capture.picture(of: known) { [weak self] picture in
            guard let self, self.clock != nil else { return }
            guard let picture else { return self.finish(.click) }
            // As wide as the strip: the pin may show less of it
            let first = CGFloat(known.lowerBound) / status.scale, height = CGFloat(picture.height) / status.scale
            let taken = CGRect(x: strip.minX, y: first, width: strip.width, height: height)
            // The same as before, unless something is missing
            let place = self.geometry.place(moved: self.moved, grown: self.grown, within: PullGeometry.Limits(columns: taken.minX...taken.maxX, rows: taken.minY...taken.maxY))
            self.finish(.pulled(PinContent(picture: picture, taken: taken, area: place.area, view: place.view), frame: place.frame, page: capture))
        }
    }

    /// If it was let go before that could be said next to the mouse.
    private func explain(_ failure: LongPinCapture.Failure?) {
        let farthest = geometry.place(moved: moved, grown: grown, within: PullGeometry.Limits(columns: -.infinity ... .infinity, rows: -.infinity ... .infinity))
        guard let failure, label.text != failure.message, farthest.area.height > place.area.height + 12 || farthest.area.width > place.area.width + 12 else { return }
        HUDToast.show(failure.message, duration: 3)
    }

    /// The stage has to stay in front of the pin.
    func bringToFront() {
        stage?.bringToFront()
    }

    private func finish(_ end: End) {
        if let status = capture?.status {
            let ends = (status.endsAbove ? ", ends above" : "") + (status.endsBelow ? ", ends below" : "")
            Log.pins.notice("""
                Pulled at the \(self.edges.names, privacy: .public): mouse \(Int(self.moved.dx)),\(Int(self.moved.dy)), grown by \(Int(self.grown)), \
                rows \(Int(self.place.rows.lowerBound * status.scale)) to \(Int(self.place.rows.upperBound * status.scale)), \
                known \(status.known.lowerBound) to \(status.known.upperBound)\(ends, privacy: .public), \
                \(Int(Double(self.shown.count) / max(0.01, self.lastTime - self.shown.since))) pictures a second
                """)
        }
        clock?.stop()
        clock = nil
        label.close()
        capture?.stop()
        onEnd(end)
        // The pin itself shows it now, below the stage. As soon as that's on screen, the stage can go
        if let stage {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.06) {
                stage.close()
            }
        }
    }
}

// MARK: - The stage

/// Shows a pin while its edges are pulled, in place of the pin itself: in a window as large as the screen, in which
/// everything moves at once. If the pin's window were resized for every picture the screen shows, what's in it would wobble.
final class PullStage {
    /// Whether one sees the window below instead of the pin's picture.
    var isSeeThrough = false {
        didSet {
            pin.backgroundColor = isSeeThrough ? nil : background
            shadow.isHidden = isSeeThrough
        }
    }
    /// Where nothing is known of the page yet.
    var background: CGColor? {
        didSet { pin.backgroundColor = isSeeThrough ? nil : background }
    }

    /// Where it is on screen.
    let frame: NSRect
    private let panel: NSPanel
    let pin = CALayer()
    private let shadow = CALayer()
    private let ownPieces = CALayer(), pagePieces = CALayer()
    private var place: PullGeometry.Place?
    private var zoom: CGFloat = 1
    /// Pieces of the pin's last picture, and of the page. In points of the page.
    private var own: [Int: Piece] = [:]
    private var tiles: [Int: (rows: Range<Int>, piece: Piece)] = [:]

    private struct Piece {
        let area: CGRect
        let layer: CALayer
    }

    init(around frame: NSRect, opacity: CGFloat, border: CGColor?) {
        self.frame = frame
        panel = NSPanel(contentRect: frame, styleMask: [.nonactivatingPanel, .borderless], backing: .buffered, defer: false)
        panel.ignoresMouseEvents = true
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = false
        panel.hidesOnDeactivate = false
        panel.level = .floating
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        panel.alphaValue = opacity
        let view = NSView(frame: NSRect(origin: .zero, size: frame.size))
        view.wantsLayer = true
        panel.contentView = view
        pin.masksToBounds = true
        pin.cornerRadius = 8
        pin.borderWidth = 1.5
        pin.borderColor = border
        pin.addSublayer(ownPieces)
        pin.addSublayer(pagePieces)
        shadow.shadowOpacity = 0.3
        shadow.shadowRadius = 12
        shadow.shadowOffset = CGSize(width: 0, height: -7)
        view.layer?.addSublayer(shadow)
        view.layer?.addSublayer(pin)
    }

    func close() {
        panel.orderOut(nil)
    }

    func bringToFront() {
        panel.orderFrontRegardless()
    }

    private func withoutAnimation(_ change: () -> Void) {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        change()
        CATransaction.commit()
    }

    func lay(_ place: PullGeometry.Place, zoom: CGFloat) {
        guard place != self.place else { return }
        self.place = place
        self.zoom = zoom
        withoutAnimation {
            pin.frame = place.frame.offsetBy(dx: -frame.minX, dy: -frame.minY)
            shadow.frame = pin.frame
            shadow.shadowPath = CGPath(roundedRect: pin.bounds, cornerWidth: 8, cornerHeight: 8, transform: nil)
            for piece in own.values {
                lay(piece)
            }
            for tile in tiles.values {
                lay(tile.piece)
            }
        }
        if !panel.isVisible {
            panel.orderFrontRegardless()
        }
    }

    /// Layers count from the bottom, pages from the top.
    private func lay(_ piece: Piece) {
        guard let place else { return }
        piece.layer.frame = CGRect(x: (piece.area.minX - place.view.minX) * zoom, y: place.frame.height - (piece.area.maxY - place.view.minY) * zoom,
                                   width: piece.area.width * zoom, height: piece.area.height * zoom)
    }

    private func piece(_ picture: CGImage, _ area: CGRect, in pieces: CALayer) -> Piece {
        let piece = Piece(area: area, layer: CALayer())
        piece.layer.contents = picture
        piece.layer.contentsGravity = .resize
        lay(piece)
        pieces.addSublayer(piece.layer)
        return piece
    }

    /// Shows as much of the pin's last picture as there's to see.
    func showOwn(_ content: PinContent, isHidden: Bool) {
        guard let place, content.pixelsPerPoint > 0 else { return }
        withoutAnimation {
            let height = CGFloat(LongPinCapture.tileHeight) / content.pixelsPerPoint
            // One more at either end. The pin may have grown far beyond the picture
            let first = Int(((place.view.minY - content.taken.minY) / height).rounded(.down)) - 1, last = Int(((place.view.maxY - content.taken.minY) / height).rounded(.up)) + 1
            let needed = isHidden ? 0..<0 : (first..<last).clamped(to: 0..<Int((content.taken.height / height).rounded(.up)))
            for (index, piece) in own where !needed.contains(index) {
                piece.layer.removeFromSuperlayer()
                own[index] = nil
            }
            for index in needed where own[index] == nil {
                let area = CGRect(x: content.taken.minX, y: content.taken.minY + CGFloat(index) * height, width: content.taken.width, height: height).intersection(content.taken)
                if let picture = content.cut(area) {
                    own[index] = piece(picture, area, in: ownPieces)
                }
            }
        }
    }

    /// Shows parts of the page. The rest of it stays as it is.
    func show(_ tiles: LongPinCapture.Tiles, strip: CGRect, scale: CGFloat, isUp: Bool) {
        withoutAnimation {
            for (index, rows, picture) in tiles.pictures {
                let area = CGRect(x: strip.minX, y: CGFloat(rows.lowerBound) / scale, width: strip.width, height: CGFloat(rows.count) / scale)
                if let old = self.tiles[index], old.rows == rows {
                    old.piece.layer.contents = picture
                } else {
                    self.tiles[index]?.piece.layer.removeFromSuperlayer()
                    self.tiles[index] = (rows, piece(picture, area, in: pagePieces))
                }
            }
            if let place {
                // What's far away can be had again
                let far = place.view.height + 2 * CGFloat(LongPinCapture.tileHeight) / scale
                for (index, tile) in self.tiles where tile.piece.area.maxY < place.view.minY - far || tile.piece.area.minY > place.view.maxY + far {
                    tile.piece.layer.removeFromSuperlayer()
                    self.tiles[index] = nil
                }
            }
            background = (isUp ? tiles.above : tiles.below) ?? background
        }
    }

    /// Whether it can show these rows of the page.
    func hasPage(_ rows: Range<Int>) -> Bool {
        var next = rows.lowerBound
        for tile in tiles.values.map(\.rows).sorted(by: { $0.lowerBound < $1.lowerBound }) where tile.lowerBound <= next {
            next = max(next, tile.upperBound)
        }
        return next >= rows.upperBound
    }
}

/// Says how large a pin is getting, next to the mouse.
final class PullLabel {
    static let height: CGFloat = 34

    private let panel: NSPanel
    private let label = NSTextField(labelWithString: "")

    init() {
        let size = NSSize(width: 100, height: Self.height)
        panel = NSPanel(contentRect: NSRect(origin: .zero, size: size), styleMask: [.nonactivatingPanel, .borderless],
                        backing: .buffered, defer: false)
        panel.ignoresMouseEvents = true
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        panel.hidesOnDeactivate = false
        panel.level = .floating
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]

        let effect = NSVisualEffectView(frame: NSRect(origin: .zero, size: size))
        effect.material = .hudWindow
        effect.state = .active
        effect.wantsLayer = true
        effect.layer?.cornerRadius = 10
        effect.layer?.masksToBounds = true
        label.font = .monospacedDigitSystemFont(ofSize: 13, weight: .medium)
        label.alignment = .center
        label.lineBreakMode = .byTruncatingTail
        label.frame = NSRect(x: 8, y: 8, width: size.width - 16, height: 18)
        label.autoresizingMask = .width
        effect.addSubview(label)
        panel.contentView = effect
    }

    /// Beside the mouse, on the outside of the edges that it pulls, or on the other side if there's no room.
    static func frame(at mouse: NSPoint, pulling edges: PinEdges, in screen: NSRect, width: CGFloat) -> NSRect {
        let gap: CGFloat = 16, area = screen.insetBy(dx: 8, dy: 8)
        var place = NSPoint(x: mouse.x - width / 2, y: mouse.y - height / 2)
        let left = mouse.x - gap - width, right = mouse.x + gap
        if edges.contains(.left) {
            place.x = left >= area.minX ? left : right
        } else if edges.contains(.right) {
            place.x = right + width <= area.maxX ? right : left
        }
        // The mouse pointer is drawn below its tip
        let above = mouse.y + gap, below = mouse.y - gap - 8 - height
        if edges.contains(.bottom) {
            place.y = below >= area.minY ? below : above
        } else if edges.contains(.top) {
            place.y = above + height <= area.maxY ? above : below
        }
        return NSRect(x: min(max(place.x, area.minX), area.maxX - width).rounded(),
                      y: min(max(place.y, area.minY), area.maxY - height).rounded(), width: width, height: height)
    }

    var text: String { label.stringValue }

    func show(_ text: String, at mouse: NSPoint, pulling edges: PinEdges) {
        if label.stringValue != text {
            label.stringValue = text
        }
        let screen = NSScreen.screens.first { NSMouseInRect(mouse, $0.frame, false) } ?? NSScreen.main
        let width = max(100, label.intrinsicContentSize.width.rounded(.up) + 28)
        let frame = Self.frame(at: mouse, pulling: edges, in: screen?.visibleFrame ?? .infinite, width: width)
        if panel.frame != frame || !panel.isVisible {
            panel.setFrame(frame, display: true)
            panel.orderFrontRegardless()
        }
    }

    func close() {
        panel.orderOut(nil)
    }
}

/// Calls something for every picture a screen shows.
final class PullClock: NSObject {
    private let action: () -> Void
    private var link: AnyObject?
    private var timer: Timer?

    init(screen: NSScreen?, action: @escaping () -> Void) {
        self.action = action
        super.init()
        if #available(macOS 14.0, *), let screen {
            let link = screen.displayLink(target: self, selector: #selector(tick))
            link.add(to: .main, forMode: .common)
            self.link = link
        } else {
            let timer = Timer(timeInterval: 1 / 120, repeats: true) { [weak self] _ in
                self?.tick()
            }
            RunLoop.main.add(timer, forMode: .common)
            self.timer = timer
        }
    }

    @objc private func tick() {
        action()
    }

    func stop() {
        if #available(macOS 14.0, *) {
            (link as? CADisplayLink)?.invalidate()
        }
        link = nil
        timer?.invalidate()
        timer = nil
    }
}

extension CGImage {
    /// The most common color in a row of pixels, counted from the top.
    func color(ofRow row: Int) -> CGColor? {
        guard let part = cropping(to: CGRect(x: 0, y: min(max(row, 0), height - 1), width: width, height: 1)) else { return nil }
        var pixels = [UInt32](repeating: 0, count: 64)
        let space = CGColorSpace(name: CGColorSpace.sRGB)!
        pixels.withUnsafeMutableBytes { bytes in
            let context = CGContext(data: bytes.baseAddress, width: 64, height: 1, bitsPerComponent: 8, bytesPerRow: 256, space: space,
                                    bitmapInfo: CGImageAlphaInfo.noneSkipFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue)
            context?.interpolationQuality = .none
            context?.draw(part, in: CGRect(x: 0, y: 0, width: 64, height: 1))
        }
        let counts = Dictionary(pixels.map { ($0 & 0xFF_FFFF, 1) }, uniquingKeysWith: +)
        guard let pixel = counts.max(by: { $0.value < $1.value })?.key else { return nil }
        return CGColor(colorSpace: space, components: [16, 8, 0].map { CGFloat(pixel >> UInt32($0) & 0xFF) / 255 } + [1])
    }
}
