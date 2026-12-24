import Cocoa

// Pins that are larger than what was selected, up to longer than the screen: MacQoL scrolls the window that a pin shows
// and joins its pictures into one. `PageJoiner` does the joining, and `PinPull` decides how much is needed.

/// The calls that make a pin larger, so that tests can do without a window, screen recording, the mouse and other apps.
struct LongPinSystem {
    var makeFeed: (PinSource) -> PageFeed?
    /// Where a window is on screen (Quartz coordinates), and whose it is. Nil if it's closed, minimized or in another Space.
    /// From any thread, as are the next four.
    var window: (CGWindowID) -> (frame: CGRect, owner: pid_t)?
    /// Brings the window to the front if something covers `area` (Quartz coordinates). Returns whether it had to.
    var uncover: (CGWindowID, _ area: CGRect) -> Bool
    /// Scrolls by some points, further down the page or up if negative: a window, or if that's nil, what's under the mouse.
    /// Returns false if that's not possible.
    var scroll: (_ points: Int, WindowScroll.Target?) -> Bool
    /// Where the mouse is (Quartz coordinates).
    var mouse: () -> CGPoint
    var moveMouse: (CGPoint) -> Void
    /// The left button.
    var isMouseDown: () -> Bool
    /// Where a pin may be on the screen with the mouse (all in AppKit coordinates): beside the menu bar and the Dock, unless
    /// its window is in full screen.
    var room: (_ mouse: NSPoint, _ window: NSRect?) -> NSRect
    /// Calls something for every picture that screen shows.
    var makeClock: (_ mouse: NSPoint, @escaping () -> Void) -> PullClock
    /// How long to wait for the first picture.
    var patience: TimeInterval = 5
    let experience = Experience()

    /// What was found out while scrolling: how it works with an app's windows.
    final class Experience {
        var ways: [pid_t: LongPinCapture.Way] = [:]
        /// Should it turn out that the mouse goes along with what an app is told directly.
        var directMovesMouse = false
    }

    static let live: LongPinSystem = {
        let source = CGEventSource(stateID: .privateState)
        func screen(at mouse: NSPoint) -> NSScreen? {
            NSScreen.screens.first { NSMouseInRect(mouse, $0.frame, false) } ?? NSScreen.main
        }
        return LongPinSystem(
            makeFeed: PinFeeds.makePageFeed,
            window: { id in
                let list = CGWindowListCopyWindowInfo([.optionIncludingWindow], id) as? [[String: Any]] ?? []
                guard let info = list.first(where: { $0[kCGWindowNumber as String] as? CGWindowID == id }),
                      info[kCGWindowIsOnscreen as String] as? Bool == true,
                      let owner = info[kCGWindowOwnerPID as String] as? pid_t,
                      let bounds = info[kCGWindowBounds as String] as? NSDictionary else {
                    return nil
                }
                return CGRect(dictionaryRepresentation: bounds as CFDictionary).map { ($0, owner) }
            },
            uncover: bringToFront,
            scroll: { points, target in
                guard let target else {
                    SmoothScroller.post(pixelY: Int32(-points), pixelX: 0, flags: [], source: source)
                    return true
                }
                guard let event = WindowScroll.event(by: points, for: target, source: source) else { return false }
                event.postToPid(target.owner)
                return true
            },
            mouse: { CGEvent(source: nil)?.location ?? .zero },
            moveMouse: { CGWarpMouseCursorPosition($0) },
            isMouseDown: { NSEvent.pressedMouseButtons & 1 == 1 },
            room: { mouse, window in
                guard let screen = screen(at: mouse) else { return .infinite }
                return Self.room(on: screen.frame, visible: screen.visibleFrame, window: window)
            },
            makeClock: { PullClock(screen: screen(at: $0), action: $1) }
        )
    }()

    /// macOS counts the Dock's place as taken in full screen, too.
    static func room(on screen: NSRect, visible: NSRect, window: NSRect?) -> NSRect {
        guard let window, window.minX <= screen.minX, window.maxX >= screen.maxX, window.minY <= screen.minY else { return visible }
        return visible.union(window.intersection(screen))
    }

    private static func bringToFront(_ id: CGWindowID, ifCovered area: CGRect) -> Bool {
        let windows = PinSource.windowsOnScreen().filter { $0.ownerPID != ProcessInfo.processInfo.processIdentifier }
        guard let index = windows.firstIndex(where: { $0.id == id }), PinSource.isCovered(area, by: windows[..<index]) else { return false }
        let pid = windows[index].ownerPID
        NSRunningApplication(processIdentifier: pid)?.activate(options: [.activateAllWindows])
        // Of the app's windows, this one first. In the background, as the app may take a while to answer
        DispatchQueue.global(qos: .userInitiated).async {
            let app = AXUIElementCreateApplication(pid)
            AXUIElementSetMessagingTimeout(app, 1)
            var value: CFTypeRef?
            guard AXUIElementCopyAttributeValue(app, kAXWindowsAttribute as CFString, &value) == .success,
                  let window = (value as? [AXUIElement])?.first(where: { AccessibilityHelper.windowID(of: $0) == id }) else {
                return
            }
            AXUIElementPerformAction(window, kAXRaiseAction as CFString)
        }
        return true
    }
}

/// Follows a strip of a window, from its top to its bottom, and joins what it shows into one page. If more of the page is
/// wanted than the window shows, it scrolls the window: smoothly, faster if there's a longer way to go. Can be started
/// again later, to go on from where it ended. For the main thread; the work goes on in the background.
final class LongPinCapture {
    enum Direction {
        case up, down
    }

    struct Status: Equatable {
        /// Whether a picture has arrived since `start`, and is part of the page.
        var hasArrived = false
        /// Whether, besides, the window stands still, and all that's wanted is known, or can't be had.
        var isResting = false
        /// The rows of the page that are known, in pixels, without the window's headers and footers. 0 is where the window's
        /// top was at first.
        var known = 0..<0
        /// Whether the page was found to go no further.
        var endsAbove = false
        var endsBelow = false
        /// Whether the window has been elsewhere on the page than at first.
        var hasMoved = false
        /// How many pixels a point has.
        var scale: CGFloat = 1
        /// How far the mouse is from where the hand would have it, because it has to be over the window to scroll it, and how
        /// often that has changed.
        var mouseShift = CGVector.zero
        var mouseJumps = 0
        /// Set as long as it isn't known whether the mouse goes along with what the window's app is told directly.
        var mayMoveMouse = false
        /// Why nothing more will come.
        var failure: Failure?
    }

    enum Failure: Equatable {
        /// The picture can't get any longer.
        case full
        /// The window shows something else than the page.
        case lost
        /// While scrolling, there was nothing to tell from how far the page moved: only empty space, perhaps.
        case astray
        case resized, tooSmall, noPicture
        case feed(PinFeedEnd)

        /// What to tell the user.
        var message: String {
            switch self {
            case .full: return "That's as long as a pin can get"
            case .lost: return "Its window shows something else now"
            case .astray: return "Can't follow the page any further"
            case .resized: return "Its window changed its size"
            case .tooSmall: return "That area is too small"
            case .noPicture, .feed(.failed): return "macOS shows no picture of its window"
            case .feed(.windowClosed): return "Its window was closed"
            case .feed(.stoppedByUser): return "The capture was stopped"
            case .feed(.notAllowed): return "That needs Screen Recording permission"
            }
        }
    }

    /// Parts of the page that look different now.
    struct Tiles {
        let pictures: [(index: Int, rows: Range<Int>, picture: CGImage)]
        /// What color the page has at its first and its last known row.
        let above: CGColor?
        let below: CGColor?
    }

    /// The page's rows are handed over in pieces of so many.
    static let tileHeight = 512

    /// The strip: the window's whole height.
    let source: PinSource
    /// Called on the main thread.
    var onTiles: ((Tiles) -> Void)?
    private let system: LongPinSystem
    private var feed: PageFeed?

    private let lock = NSLock()
    private var current = Status()
    private var wanted: Wanted?
    private var shown: Shown?
    private var isSending = false
    private var isFollowing = false

    private struct Wanted: Equatable {
        let rows: Range<Int>
        let area: CGRect
    }

    private struct Shown: Equatable {
        let rows: Range<Int>
        let start: Int
    }

    // Only for `queue`
    private let queue = DispatchQueue(label: "com.local.MacQoL.longpin", qos: .userInteractive)
    private var joiner: PageJoiner?
    private var isOver = true
    private var expected: (picture: CGImage, part: CGRect)?
    private var time = (sum: 0.0, longest: 0.0)
    private var ride: Ride?
    private var timer: DispatchSourceTimer?
    /// What the window shows now.
    private var still: StillPicture?
    private var movedAt: TimeInterval = 0
    /// Since when what the window shows doesn't fit the page.
    private var lostSince: TimeInterval?
    /// Since when there's nothing to scroll for.
    private var idleSince: TimeInterval?
    /// When to look again whether the page still ends there: it may have loaded more.
    private var retryAt: TimeInterval = 0
    /// Which version of which rows the main thread has.
    private var sent: [Int: (rows: Range<Int>, version: Int)] = [:]
    /// Fills what's see-through in the same way everywhere.
    private var filling = WindowPicture.Series(inDarkMode: false)

    init(source: PinSource, system: LongPinSystem) {
        self.source = source
        self.system = system
    }

    deinit {
        timer?.cancel()
    }

    /// How it goes. Never waits for a picture that's being joined.
    var status: Status {
        lock.lock()
        defer { lock.unlock() }
        return current
    }

    private func setStatus(_ change: (inout Status) -> Void) {
        lock.lock()
        change(&current)
        lock.unlock()
    }

    private static var now: TimeInterval {
        TimeInterval(DispatchTime.now().uptimeNanoseconds) / 1_000_000_000
    }

    // MARK: Start and end

    /// Follows the window from now on. If `picture` is given, the window has to show the same in that part of the strip.
    /// With `followingWindow`, the page is just what the window shows, until it's scrolled. Returns false if that's not
    /// possible.
    func start(expecting picture: CGImage? = nil, at part: CGRect = .zero, followingWindow: Bool = false) -> Bool {
        guard let feed = system.makeFeed(source) else { return false }
        self.feed = feed
        let inDarkMode = NSApplication.shared.isInDarkMode
        lock.lock()
        wanted = nil
        shown = nil
        isSending = false
        isFollowing = followingWindow
        current.hasArrived = false
        current.isResting = false
        current.endsAbove = false
        current.endsBelow = false
        current.mouseShift = .zero
        current.mouseJumps = 0
        current.mayMoveMouse = false
        current.failure = nil
        lock.unlock()
        queue.async { [self] in
            isOver = false
            still = nil
            ride = nil
            lostSince = nil
            retryAt = 0
            sent = [:]
            expected = picture.map { ($0, part) }
            idleSince = nil
            filling = WindowPicture.Series(inDarkMode: inDarkMode)
            timer?.cancel()
            let timer = DispatchSource.makeTimerSource(queue: queue)
            timer.schedule(deadline: .now(), repeating: .milliseconds(8), leeway: .milliseconds(1))
            timer.setEventHandler { [weak self] in
                self?.goOn()
            }
            self.timer = timer
            timer.resume()
        }
        feed.onPage = { [weak self] frame in
            guard let self else { return }
            // The feed waits, and leaves out what comes meanwhile
            self.queue.sync { self.receive(frame) }
        }
        feed.onEnd = { [weak self] reason in
            self?.queue.async { self?.fail(.feed(reason)) }
        }
        feed.start()
        return true
    }

    /// Scrolls the window as long as these rows of the page aren't known, or lets it stand still. `area` is what to aim at
    /// (Quartz coordinates).
    func want(_ rows: Range<Int>?, aimingAt area: CGRect = .zero) {
        let new = rows.map { Wanted(rows: $0, area: area) }
        lock.lock()
        if new != wanted {
            wanted = new
            current.isResting = false
        }
        lock.unlock()
    }

    /// Hands over these rows of the page to `onTiles` from now on, whenever they change. `start` is where the long picture
    /// begins that they are a part of.
    func show(_ rows: Range<Int>, start: Int) {
        lock.lock()
        shown = Shown(rows: rows, start: start)
        lock.unlock()
    }

    /// The page is what has been handed over; from now on, anything else the window shows has to fit it.
    func keepPage() {
        lock.lock()
        isFollowing = false
        lock.unlock()
    }

    func stop() {
        feed?.stop()
        feed = nil
        onTiles = nil
        queue.async { [self] in
            endRide()
            isOver = true
            timer?.cancel()
            timer = nil
            still = nil
            expected = nil
            let end = status.failure.map { ", ended: \($0)" } ?? ""
            if let joiner {
                let average = time.sum / Double(max(1, joiner.counts.pictures - 1))
                let times = String(format: "%.1f ms each, at most %.1f", average, time.longest)
                Log.pins.notice("Long pin: \(joiner.summary, privacy: .public), \(times, privacy: .public)\(end, privacy: .public)")
            } else {
                Log.pins.notice("Long pin: no picture\(end, privacy: .public)")
            }
        }
    }

    /// Hands over these rows of the page in one picture, on the main thread; nil if they aren't known.
    func picture(of rows: Range<Int>, _ completion: @escaping (CGImage?) -> Void) {
        queue.async { [self] in
            let picture = joiner?.picture(of: rows).map { filling.solid($0) }
            DispatchQueue.main.async {
                completion(picture)
            }
        }
    }

    /// Nothing more will come from the window. What's known of the page can still be shown.
    private func fail(_ failure: Failure) {
        guard !isOver, status.failure == nil else { return }
        endRide()
        still = nil
        setStatus { $0.failure = failure }
    }

    // MARK: Going on

    /// How a window can be scrolled, best first.
    enum Way: String {
        /// Its app is told directly. The mouse doesn't matter.
        case direct
        /// Where the mouse is, if that's over the window.
        case mouse
        /// The mouse is put over the window, and back afterwards.
        case movedMouse
    }

    /// Scrolling in one direction.
    private struct Ride {
        let direction: Direction
        let start: TimeInterval
        let window: (frame: CGRect, owner: pid_t)
        var way: Way
        /// What to aim at (Quartz coordinates).
        var area: CGRect
        /// Set if it had no effect there, and whether it has any at all is tried by scrolling a little in the other
        /// direction.
        var testedAt: Int?
        /// Where the mouse was before the app was told directly for the first time.
        var mouseBefore: CGPoint?
        /// -1 if the window takes it the other way round.
        var sign = 1
        var hasWorked = false
        /// Points a second, at most.
        var speed: Double
        var lastTime: TimeInterval
        /// What's left of a point.
        var rest = 0.0
        /// In points: all in all, and since the page moved last.
        var total = 0
        var sinceMoved = 0
        /// Since the page moved last, or since something else is tried.
        var quietSince: TimeInterval
        var losses = 0
    }

    /// A window counts as standing still when it hasn't changed for so many seconds. In some, something small keeps moving:
    /// then it's enough if the page hasn't for that long.
    private static let stillness = 0.06, pageStillness = 0.25
    /// How long to wait for that at first, and before giving up on what doesn't fit the page.
    private static let longestWait = 0.6
    /// If the page doesn't move for so long, scrolling has no effect; it may take an app a while. Longer if it did before.
    private static let noEffect = (atFirst: 0.3, later: 0.7)
    /// Points a second. Faster than that, some apps show the page half drawn.
    private static let speed = (lowest: 240.0, highest: 2600.0)
    /// Points for trying whether scrolling has any effect.
    private static let test = 8
    /// Where the page was found to end.
    private var pageEnd: (direction: Direction, position: Int)?

    private func receive(_ frame: PageFrame) {
        guard !isOver, status.failure == nil else { return }
        if let size = joiner.map({ ($0.width, $0.height) }) ?? still.map({ ($0.width, $0.height) }), size != (frame.width, frame.height) {
            fail(.resized)
        } else if let still {
            still.update(frame, at: Self.now)
        } else {
            still = StillPicture(frame, at: Self.now)
        }
    }

    /// Every few milliseconds, on `queue`.
    private func goOn() {
        guard !isOver else { return }
        let now = Self.now
        if let still {
            let stands = now - still.changedAt > Self.stillness
            if !status.hasArrived {
                guard stands || now - still.arrivedAt > Self.longestWait else { return sendTiles() }
                arrive(still, now)
            } else if still.hasChanged {
                take(still, now, stands: stands)
            }
        }
        if let still, status.hasArrived {
            scroll(now)
            rest(now, still)
        }
        sendTiles()
    }

    private func arrive(_ still: StillPicture, _ now: TimeInterval) {
        still.hasChanged = false
        if let expected, !still.frame.shows(expected.picture, at: expected.part) {
            return fail(.lost)
        }
        guard join(still.frame, now) else { return fail(.lost) }
        setStatus { $0.hasArrived = true }
    }

    /// The window shows something else than before.
    private func take(_ still: StillPicture, _ now: TimeInterval, stands: Bool) {
        lock.lock()
        let isFollowing = isFollowing
        lock.unlock()
        if isFollowing {
            // Only what it shows last counts
            guard stands || now - still.changingSince > Self.pageStillness / 2 else { return }
            still.hasChanged = false
            joiner = nil
            sent = [:]
            _ = join(still.frame, now)
            return
        }
        still.hasChanged = false
        if join(still.frame, now) {
            lostSince = nil
        } else {
            lostSince = lostSince ?? now
        }
    }

    /// Adds what the window shows to the page. The first picture begins it. Returns false if it doesn't fit.
    private func join(_ frame: PageFrame, _ now: TimeInterval) -> Bool {
        guard let joiner else {
            joiner = PageJoiner(frame)
            if joiner == nil {
                fail(.tooSmall)
            }
            setStatus(of: joiner, frame.scale)
            return true
        }
        let step = joiner.add(frame), took = (Self.now - now) * 1000
        time = (time.sum + took, max(time.longest, took))
        setStatus(of: joiner, frame.scale)
        switch step {
        case .moved(let by): pageMoved(by, now)
        case .still: break
        case .lost: return false
        case .full: fail(.full)
        }
        return true
    }

    private func setStatus(of joiner: PageJoiner?, _ scale: CGFloat) {
        guard let joiner else { return }
        setStatus {
            $0.known = joiner.content
            $0.hasMoved = joiner.counts.moved > 0
            $0.scale = scale
        }
    }

    // MARK: Scrolling

    private func pageMoved(_ by: Int, _ now: TimeInterval) {
        movedAt = now
        guard let ride else { return }
        if (by > 0) == (ride.direction == .down) {
            system.experience.ways[ride.window.owner] = ride.way
            self.ride?.mouseBefore = nil
            self.ride?.hasWorked = true
            setStatus { $0.mayMoveMouse = false }
            self.ride?.testedAt = nil
            self.ride?.losses = 0
            // From here on, the page may go on
            setStatus {
                if ride.direction == .down { $0.endsBelow = false } else { $0.endsAbove = false }
            }
        } else if let position = ride.testedAt {
            // It does work, just not in the direction that's wanted
            system.experience.ways[ride.window.owner] = ride.way
            post(Double(Self.test))
            return pageEnds(ride, at: position, now)
        } else if !ride.hasWorked {
            self.ride?.sign = -ride.sign
        } else {
            return
        }
        self.ride?.sinceMoved = 0
        self.ride?.quietSince = now
    }

    /// Which way to scroll, how far, and what to aim at.
    private func way(for wanted: Wanted?, _ status: Status, _ now: TimeInterval) -> (direction: Direction, points: Double, area: CGRect)? {
        guard let wanted, let joiner else { return nil }
        let known = joiner.content
        // The window may be elsewhere on the page now, and has to go there first
        if wanted.rows.upperBound > known.upperBound, !status.endsBelow || now > retryAt {
            let way = wanted.rows.upperBound - (joiner.position + joiner.height - joiner.footer)
            return (.down, Double(way) / Double(status.scale), wanted.area)
        }
        if wanted.rows.lowerBound < known.lowerBound, !status.endsAbove || now > retryAt {
            let way = joiner.position + joiner.header - wanted.rows.lowerBound
            return (.up, Double(way) / Double(status.scale), wanted.area)
        }
        return nil
    }

    private func scroll(_ now: TimeInterval) {
        lock.lock()
        let wanted = wanted, status = current
        lock.unlock()
        guard let joiner, status.failure == nil else { return }
        guard let (direction, points, area) = way(for: wanted, status, now) else {
            idleSince = idleSince ?? now
            ride?.sinceMoved = 0
            ride?.quietSince = now
            ride?.lastTime = now
            if wanted == nil {
                endRide()
            }
            if let lostSince, now - lostSince > Self.longestWait {
                // Not because of too much scrolling
                fail(.lost)
            }
            return
        }
        idleSince = nil
        if ride?.direction != direction {
            endRide()
            guard let window = system.window(source.windowID) else { return }
            ride = Ride(direction: direction, start: now, window: window, way: .direct, area: area, speed: Self.speed.highest, lastTime: now, quietSince: now)
            if let known = system.experience.ways[window.owner] ?? (system.experience.directMovesMouse ? .mouse : nil), known != .direct {
                take(known, now)
            }
        }
        ride?.area = area
        if let before = ride?.mouseBefore, hypot(before.x - area.midX, before.y - area.midY) > 8,
           case let mouse = system.mouse(), hypot(mouse.x - area.midX, mouse.y - area.midY) < 2 {
            system.experience.directMovesMouse = true
            system.moveMouse(before)
            take(.mouse, now)
        }
        guard let ride, now >= ride.lastTime else { return }
        let part = Double(ride.sinceMoved) * Double(status.scale) / Double(joiner.height)
        let isQuiet = now - ride.quietSince > (ride.hasWorked ? Self.noEffect.later : Self.noEffect.atFirst) && (ride.sinceMoved > 0 || ride.testedAt != nil)
        if let lostSince, part > 0.3 || isQuiet {
            findBack(ride, since: lostSince, now)
        } else if isQuiet {
            hadNoEffect(ride, now)
        } else if part < 0.4 {
            // That's how much may be on its way, or the page might leap too far. A single picture that doesn't fit isn't a
            // reason to stop: a little further on, it's often clear again how far the page moved
            let speed = min(max(points * 10, Self.speed.lowest), ride.speed, lostSince == nil ? .infinity : 800)
            // In small steps even if joining takes long, or it wouldn't look smooth
            post(min(speed * (now - ride.lastTime), 40))
            self.ride?.lastTime = now
        }
    }

    /// Scrolls by some more points in that direction, or back if it's less than 0.
    private func post(_ points: Double) {
        guard var ride else { return }
        ride.rest += points
        let whole = Int(ride.rest)
        guard whole != 0 else {
            self.ride = ride
            return
        }
        ride.rest -= Double(whole)
        ride.total += abs(whole)
        ride.sinceMoved += whole
        self.ride = ride
        let middle = CGPoint(x: ride.area.midX, y: ride.area.midY)
        var target: WindowScroll.Target?
        switch ride.way {
        case .direct:
            if system.experience.ways[ride.window.owner] == nil, ride.mouseBefore == nil {
                // Whether that really leaves the mouse alone has to be seen first
                self.ride?.mouseBefore = system.mouse()
                setStatus { $0.mayMoveMouse = true }
            }
            target = WindowScroll.Target(window: source.windowID, owner: ride.window.owner, frame: ride.window.frame, place: middle)
        case .mouse:
            // Somewhere else, it would scroll something else
            guard ride.window.frame.contains(system.mouse()) else { return take(.movedMouse, Self.now) }
        case .movedMouse:
            if !ride.area.insetBy(dx: 2, dy: 2).contains(system.mouse()) {
                moveMouse(to: middle)
            }
        }
        if !system.scroll(whole * ride.sign * (ride.direction == .down ? 1 : -1), target) {
            take(.mouse, Self.now)
        }
    }

    private func take(_ way: Way, _ now: TimeInterval) {
        guard let area = ride?.area, let before = ride?.way else { return }
        let reason = system.experience.directMovesMouse ? ", the mouse went along" : ""
        Log.pins.notice("Long pin: scrolling \(before.rawValue, privacy: .public) doesn't do\(reason, privacy: .public), now \(way.rawValue, privacy: .public)")
        ride?.way = way
        ride?.testedAt = nil
        ride?.mouseBefore = nil
        setStatus { $0.mayMoveMouse = false }
        ride?.sinceMoved = 0
        ride?.rest = 0
        // With the mouse, whatever is in front is scrolled. If the window has to come to the front first, that takes a moment
        let start = way != .direct && system.uncover(source.windowID, area) ? now + 0.3 : now
        ride?.quietSince = start
        ride?.lastTime = start
    }

    /// It went too far, or there's only empty space: back a little, and slower from then on.
    private func findBack(_ ride: Ride, since: TimeInterval, _ now: TimeInterval) {
        guard let still, now - max(since, still.changedAt) > 0.12 else { return }
        guard ride.losses < 5 else { return fail(.astray) }
        self.ride?.losses += 1
        self.ride?.speed = max(Self.speed.lowest, ride.speed / 2)
        self.ride?.rest = 0
        post(-Double(max(20, ride.sinceMoved / 2)))
        lostSince = now
    }

    /// The page didn't move: it ends there, or it has to be scrolled in another way.
    private func hadNoEffect(_ ride: Ride, _ now: TimeInterval) {
        guard let joiner else { return }
        let endedHere = pageEnd.map { $0 == (ride.direction, joiner.position) } ?? false
        if ride.hasWorked || endedHere || system.experience.ways[ride.window.owner] == ride.way {
            pageEnds(ride, at: joiner.position, now)
        } else if ride.testedAt == nil {
            // Nobody knows yet whether this app can be scrolled that way
            self.ride?.testedAt = joiner.position
            self.ride?.sinceMoved = 0
            self.ride?.rest = 0
            self.ride?.quietSince = now
            self.ride?.lastTime = now + Self.noEffect.atFirst
            post(-Double(Self.test))
        } else if ride.way == .movedMouse {
            pageEnds(ride, at: joiner.position, now)
        } else {
            take(ride.way == .direct && ride.window.frame.contains(system.mouse()) ? .mouse : .movedMouse, now)
        }
    }

    private func pageEnds(_ ride: Ride, at position: Int, _ now: TimeInterval) {
        pageEnd = (ride.direction, position)
        // Not if the mouse would have to jump for it
        retryAt = ride.way == .movedMouse ? .infinity : now + 1
        setStatus {
            if ride.direction == .down { $0.endsBelow = true } else { $0.endsAbove = true }
        }
        endRide()
    }

    private func endRide() {
        putMouseBack()
        guard let ride else { return }
        if ride.total != 0 {
            Log.pins.notice("""
                Long pin: scrolled \(String(describing: ride.direction), privacy: .public) by \(ride.total) points \
                in \(String(format: "%.1f", Self.now - ride.start), privacy: .public) s, way: \(ride.way.rawValue, privacy: .public), \
                \(ride.hasWorked ? "worked" : "nothing moved", privacy: .public)\(ride.sign < 0 ? ", the other way round" : "", privacy: .public)
                """)
        }
        self.ride = nil
    }

    private func moveMouse(to place: CGPoint) {
        let mouse = system.mouse()
        // Said before it happens, so that nobody takes it for the hand's doing
        setStatus {
            $0.mouseShift.dx += place.x - mouse.x
            $0.mouseShift.dy += place.y - mouse.y
            $0.mouseJumps += 1
        }
        system.moveMouse(place)
    }

    /// To where it would be if it had never been moved.
    private func putMouseBack() {
        let shift = status.mouseShift, mouse = system.mouse()
        guard shift != .zero else { return }
        setStatus {
            $0.mouseShift = .zero
            $0.mouseJumps += 1
        }
        system.moveMouse(CGPoint(x: mouse.x - shift.dx, y: mouse.y - shift.dy))
    }

    private func rest(_ now: TimeInterval, _ still: StillPicture) {
        let idleSince = idleSince ?? now
        let stands = now - max(still.changedAt, idleSince) > Self.stillness && !still.hasChanged || now - max(movedAt, idleSince) > Self.pageStillness
        lock.lock()
        current.isResting = current.failure == nil && stands && lostSince == nil && way(for: wanted, current, 0) == nil
        lock.unlock()
    }

    // MARK: Showing it

    private static func tile(_ row: Int) -> Int {
        Int((Double(row) / Double(tileHeight)).rounded(.down))
    }

    private func sendTiles() {
        lock.lock()
        let shown = isSending ? nil : shown
        lock.unlock()
        guard let shown, let joiner else { return }
        let rows = shown.rows.clamped(to: joiner.top..<joiner.bottom)
        let indices = rows.isEmpty ? 0..<0 : Self.tile(rows.lowerBound)..<(Self.tile(rows.upperBound - 1) + 1)
        sent = sent.filter { indices.contains($0.key) }
        var pictures: [(index: Int, rows: Range<Int>, picture: CGImage)] = []
        for index in indices {
            let part = (index * Self.tileHeight..<(index + 1) * Self.tileHeight).clamped(to: joiner.top..<joiner.bottom)
            let version = joiner.version(of: part)
            if let before = sent[index], before == (part, version) { continue }
            guard let picture = joiner.picture(of: part, start: shown.start) else { continue }
            sent[index] = (part, version)
            pictures.append((index, part, filling.solid(picture)))
        }
        guard !pictures.isEmpty else { return }
        let known = joiner.content
        let tiles = Tiles(pictures: pictures, above: joiner.color(of: known.lowerBound), below: joiner.color(of: known.upperBound - 1))
        lock.lock()
        isSending = true
        lock.unlock()
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            self.onTiles?(tiles)
            self.lock.lock()
            self.isSending = false
            self.lock.unlock()
        }
    }
}

private extension PageFrame {
    /// Whether it shows the same as `picture`, in that part (points from its top left). Not to the pixel: macOS's
    /// screenshots and its pictures of a window can differ in color a little, and where the selection was is known from the
    /// mouse, so it may be a pixel or two off.
    func shows(_ picture: CGImage, at part: CGRect) -> Bool {
        let whole = CGRect(x: (part.minX * scale).rounded(), y: (part.minY * scale).rounded(), width: (part.width * scale).rounded(), height: (part.height * scale).rounded())
        let area = whole.intersection(CGRect(x: 0, y: 0, width: width, height: height)), block = 8
        guard area.width >= CGFloat(block), area.height >= CGFloat(block), let context = CGContext(
            data: nil, width: Int(area.width), height: Int(area.height), bitsPerComponent: 8, bytesPerRow: 0,
            space: colorSpace ?? CGColorSpace(name: CGColorSpace.sRGB)!,
            bitmapInfo: CGImageAlphaInfo.noneSkipFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue
        ) else {
            return false
        }
        context.draw(picture, in: CGRect(x: whole.minX - area.minX, y: area.maxY - whole.maxY, width: whole.width, height: whole.height))
        guard let data = context.data else { return false }
        let other = data.assumingMemoryBound(to: UInt32.self), otherLength = context.bytesPerRow / 4
        let these = pixels + Int(area.minY) * rowLength + Int(area.minX)
        /// How bright a block is on average, and how much that varies in it.
        func look(_ pixels: UnsafePointer<UInt32>, _ rowLength: Int) -> (mean: Int, range: Int) {
            var sum = 0, low = 255, high = 0
            for y in 0..<block {
                for x in 0..<block {
                    let green = Int(pixels[y * rowLength + x] >> 8 & 0xFF)
                    sum += green
                    low = min(low, green)
                    high = max(high, green)
                }
            }
            return (sum / (block * block), high - low)
        }
        func isSame(right: Int, down: Int) -> Bool {
            var alike = 0, different = 0
            for y in stride(from: 2, to: Int(area.height) - block - 1, by: block) {
                for x in stride(from: 2, to: Int(area.width) - block - 1, by: block) {
                    let a = look(these + (y + down) * rowLength + x + right, rowLength), b = look(other + y * otherLength + x, otherLength)
                    if abs(a.mean - b.mean) > 14 || abs(a.range - b.range) > 56 {
                        different += 1
                    } else if max(a.range, b.range) > 24 {
                        // Empty areas are alike everywhere, so they don't say much
                        alike += 1
                    }
                }
            }
            return different == 0 || alike >= different * 4
        }
        let near = [0, 1, -1, 2, -2]
        return near.contains { down in near.contains { isSame(right: $0, down: down) } }
    }
}

/// What a window shows now, kept because a feed's pictures are only there for a moment.
private final class StillPicture {
    let width: Int
    let height: Int
    let arrivedAt: TimeInterval
    private(set) var changedAt: TimeInterval
    /// Since this was last set to false.
    var hasChanged = false
    /// When the first of those changes was.
    private(set) var changingSince: TimeInterval
    private let pixels: UnsafeMutablePointer<UInt32>
    private let colorSpace: CGColorSpace?
    let scale: CGFloat

    init(_ frame: PageFrame, at time: TimeInterval) {
        width = frame.width
        height = frame.height
        colorSpace = frame.colorSpace
        scale = frame.scale
        arrivedAt = time
        changedAt = time
        changingSince = time
        pixels = .allocate(capacity: frame.width * frame.height)
        for y in 0..<height {
            memcpy(pixels + y * width, frame.pixels + y * frame.rowLength, width * 4)
        }
    }

    deinit {
        pixels.deallocate()
    }

    /// `frame` has to be as big as the first one.
    func update(_ frame: PageFrame, at time: TimeInterval) {
        var isDifferent = false
        for y in 0..<height {
            let old = pixels + y * width, new = frame.pixels + y * frame.rowLength
            if memcmp(old, new, width * 4) != 0 {
                memcpy(old, new, width * 4)
                isDifferent = true
            }
        }
        if isDifferent {
            changingSince = hasChanged ? changingSince : time
            hasChanged = true
            changedAt = time
        }
    }

    var frame: PageFrame {
        PageFrame(width: width, height: height, rowLength: width, pixels: pixels, colorSpace: colorSpace, scale: scale)
    }
}

// MARK: - The long picture

/// A picture that's longer than its pin, to scroll through.
final class LongPictureView: NSScrollView {
    /// For scrolling while ⌘ or ⌥ is held, which doesn't move the picture.
    private let onModifiedScroll: (NSEvent) -> Void
    private let page: PageView

    init(frame: NSRect, picture: CGImage, onModifiedScroll: @escaping (NSEvent) -> Void) {
        self.onModifiedScroll = onModifiedScroll
        page = PageView(picture)
        super.init(frame: frame)
        drawsBackground = false
        borderType = .noBorder
        hasVerticalScroller = true
        autohidesScrollers = true
        super.scrollerStyle = .overlay
        // Clear of the pin's edges, which can be pulled, and of its buttons
        scrollerInsets = NSEdgeInsets(top: 32, left: 0, bottom: 12, right: 12)
        contentView = SharpClipView()
        contentView.drawsBackground = false
        documentView = page
        fitPage(at: 0)
    }

    /// The picture's first visible row of pixels.
    var place: CGFloat {
        get { contentView.bounds.minY * CGFloat(page.picture.width) / max(1, frame.width) }
        set { fitPage(at: newValue / CGFloat(page.picture.height)) }
    }

    /// Stops at whole pixels only: anywhere between, the picture would be blurred.
    private final class SharpClipView: NSClipView {
        override func constrainBoundsRect(_ proposed: NSRect) -> NSRect {
            let bounds = super.constrainBoundsRect(proposed)
            return NSRect(origin: sharp(bounds.origin), size: bounds.size)
        }

        override func setBoundsOrigin(_ origin: NSPoint) {
            super.setBoundsOrigin(sharp(origin))
        }

        override func scroll(to origin: NSPoint) {
            super.scroll(to: sharp(origin))
        }

        private func sharp(_ origin: NSPoint) -> NSPoint {
            let scale = window?.backingScaleFactor ?? 2
            return NSPoint(x: origin.x, y: (origin.y * scale).rounded() / scale)
        }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    /// Always lies over the picture: beside it, it would make the picture narrower than the pin.
    override var scrollerStyle: NSScroller.Style {
        get { .overlay }
        set { super.scrollerStyle = .overlay }
    }

    override func scrollWheel(with event: NSEvent) {
        if event.modifierFlags.isDisjoint(with: [.command, .option]) {
            super.scrollWheel(with: event)
        } else {
            onModifiedScroll(event)
        }
    }

    /// The part that's shown stays the same when the pin is zoomed.
    override func setFrameSize(_ size: NSSize) {
        let place = page.frame.height > 0 ? contentView.bounds.minY / page.frame.height : 0
        super.setFrameSize(size)
        fitPage(at: place)
    }

    private func fitPage(at place: CGFloat) {
        page.setFrameSize(NSSize(width: frame.width, height: frame.width * CGFloat(page.picture.height) / CGFloat(page.picture.width)))
        contentView.scroll(to: NSPoint(x: 0, y: min(place * page.frame.height, max(0, page.frame.height - frame.height))))
        reflectScrolledClipView(contentView)
    }

    private final class PageView: NSView {
        let picture: CGImage

        init(_ picture: CGImage) {
            self.picture = picture
            super.init(frame: .zero)
        }

        @available(*, unavailable)
        required init?(coder: NSCoder) {
            fatalError("init(coder:) has not been implemented")
        }

        override var isFlipped: Bool { true }

        /// Only the part that's needed: all of it may be 32,000 pixels high.
        override func draw(_ dirtyRect: NSRect) {
            guard let context = NSGraphicsContext.current?.cgContext, bounds.width > 0 else { return }
            let scale = CGFloat(picture.width) / bounds.width
            let first = max(0, (dirtyRect.minY * scale).rounded(.down)), last = min(CGFloat(picture.height), (dirtyRect.maxY * scale).rounded(.up))
            guard last > first, let part = picture.cropping(to: CGRect(x: 0, y: first, width: CGFloat(picture.width), height: last - first)) else { return }
            context.saveGState()
            context.interpolationQuality = .high
            // Core Graphics draws from the bottom up
            context.translateBy(x: 0, y: (first + last) / scale)
            context.scaleBy(x: 1, y: -1)
            context.draw(part, in: CGRect(x: 0, y: first / scale, width: bounds.width, height: (last - first) / scale))
            context.restoreGState()
        }
    }
}
