import Cocoa

/// Edges of a pin that are being pulled. Two of them are a corner.
struct PinEdges: OptionSet {
    let rawValue: Int
    static let top = PinEdges(rawValue: 1), bottom = PinEdges(rawValue: 2), left = PinEdges(rawValue: 4), right = PinEdges(rawValue: 8)

    init(rawValue: Int) {
        self.rawValue = rawValue
    }

    /// Those near `point`, if any.
    init(at point: NSPoint, in bounds: NSRect) {
        // On small pins less, so that there's room left for moving them
        let reach = min(10, min(bounds.width, bounds.height) / 6), corner = 2.5 * reach
        self = []
        guard bounds.insetBy(dx: -1, dy: -1).contains(point), !bounds.insetBy(dx: reach, dy: reach).contains(point) else { return }
        // Near a corner, both of its edges
        if point.y <= bounds.minY + corner, point.y <= bounds.minY + reach || point.x <= bounds.minX + reach || point.x >= bounds.maxX - reach { insert(.bottom) }
        if point.y >= bounds.maxY - corner, point.y >= bounds.maxY - reach || point.x <= bounds.minX + reach || point.x >= bounds.maxX - reach { insert(.top) }
        if point.x <= bounds.minX + corner, point.x <= bounds.minX + reach || point.y <= bounds.minY + reach || point.y >= bounds.maxY - reach { insert(.left) }
        if point.x >= bounds.maxX - corner, point.x >= bounds.maxX - reach || point.y <= bounds.minY + reach || point.y >= bounds.maxY - reach { insert(.right) }
    }

    /// For the log.
    var names: String {
        [(PinEdges.top, "top"), (.bottom, "bottom"), (.left, "left"), (.right, "right")].filter { contains($0.0) }.map { $0.1 }.joined(separator: " ")
    }

    var cursor: NSCursor {
        if #available(macOS 15.0, *) {
            switch self {
            case .top: return .frameResize(position: .top, directions: .all)
            case .bottom: return .frameResize(position: .bottom, directions: .all)
            case .left: return .frameResize(position: .left, directions: .all)
            case .right: return .frameResize(position: .right, directions: .all)
            case [.top, .left]: return .frameResize(position: .topLeft, directions: .all)
            case [.top, .right]: return .frameResize(position: .topRight, directions: .all)
            case [.bottom, .left]: return .frameResize(position: .bottomLeft, directions: .all)
            case [.bottom, .right]: return .frameResize(position: .bottomRight, directions: .all)
            default: return .arrow
            }
        }
        if isEmpty { return .arrow }
        return isDisjoint(with: [.left, .right]) ? .resizeUpDown : .resizeLeftRight
    }
}

/// Where a pin is and what it shows while its edges are pulled. They stay at the mouse, and what the pin shows stays where
/// it is on screen. Only at the end of the screen, that's not possible: then the pin grows the other way, and once there's
/// no room left, its picture moves on inside it.
struct PullGeometry {
    let edges: PinEdges
    /// The pin's frame when its edges were taken.
    let frame: NSRect
    /// What it showed then, in points of a page, which count from its top left.
    let view: CGRect
    /// From where to where its picture went. That's more than `view` if it's longer than the pin.
    let rows: ClosedRange<CGFloat>
    /// How large a point of the page is on screen.
    let zoom: CGFloat
    /// Where on screen a pin may be.
    let room: NSRect

    /// As far as the page goes, or as is known of it.
    struct Limits: Equatable {
        var columns: ClosedRange<CGFloat>
        var rows: ClosedRange<CGFloat>
    }

    struct Place: Equatable {
        var frame: NSRect
        var view: CGRect
        var rows: ClosedRange<CGFloat>
        /// The pulled edge is where the screen ends, and would go on.
        var isAtScreenEnd = false
        /// The mouse is well beyond the limits.
        var isAtLimit = false

        /// All of the pin's part of the page.
        var area: CGRect {
            CGRect(x: view.minX, y: rows.lowerBound, width: view.width, height: rows.upperBound - rows.lowerBound)
        }
    }

    init(edges: PinEdges, frame: NSRect, view: CGRect, rows: ClosedRange<CGFloat>, zoom: CGFloat = 1, room: NSRect) {
        self.edges = edges
        self.frame = frame
        self.view = view
        self.rows = rows
        self.zoom = zoom
        self.room = room.union(frame)
    }

    /// The same without what's beyond `area` at the edges that aren't pulled.
    func cut(to area: CGRect) -> PullGeometry {
        let left = edges.contains(.left) ? 0 : max(0, area.minX - view.minX), right = edges.contains(.right) ? 0 : max(0, view.maxX - area.maxX)
        let top = edges.contains(.top) ? 0 : max(0, area.minY - view.minY), bottom = edges.contains(.bottom) ? 0 : max(0, view.maxY - area.maxY)
        guard left + right < view.width, top + bottom < view.height else { return self }
        return PullGeometry(
            edges: edges,
            frame: NSRect(x: frame.minX + left * zoom, y: frame.minY + bottom * zoom, width: frame.width - (left + right) * zoom, height: frame.height - (top + bottom) * zoom),
            view: CGRect(x: view.minX + left, y: view.minY + top, width: view.width - left - right, height: view.height - top - bottom),
            rows: (rows.lowerBound + top)...(rows.upperBound - bottom), zoom: zoom, room: room
        )
    }

    /// Where it is with the mouse `moved` that far since the edges were taken. At the end of the screen, it has `grown` by
    /// so many points of the page. Sizes are in whole points, or a picture would have to be scaled a little, which blurs it.
    func place(moved: CGVector, grown: CGFloat = 0, within limits: Limits) -> Place {
        var place = Place(frame: frame, view: view, rows: rows)
        let smallest = min(40, 40 / zoom).rounded(.up)
        if !edges.isDisjoint(with: [.left, .right]) {
            let isLeft = edges.contains(.left)
            let wanted = ((isLeft ? -moved.dx : moved.dx) / zoom).rounded()
            let most = (isLeft ? view.minX - limits.columns.lowerBound : limits.columns.upperBound - view.maxX).rounded(.down)
            let more = min(max(wanted, min(0, smallest - view.width)), most)
            place.view.size.width += more
            place.frame.size.width += more * zoom
            if isLeft {
                place.view.origin.x -= more
                place.frame.origin.x -= more * zoom
            }
            place.isAtLimit = wanted > most + 12
        }
        if !edges.isDisjoint(with: [.top, .bottom]) {
            // Everything counts in the direction of the pull here, on the screen and on the page
            let isUp = edges.contains(.top)
            let near = isUp ? frame.minY : -frame.maxY, far = isUp ? frame.maxY : -frame.minY
            let nearEnd = isUp ? room.minY : -room.maxY, farEnd = isUp ? room.maxY : -room.minY
            let first = isUp ? -view.maxY : view.minY, last = isUp ? -view.minY : view.maxY
            let begin = isUp ? -rows.upperBound : rows.lowerBound, end = isUp ? -rows.lowerBound : rows.upperBound
            let limit = isUp ? -limits.rows.lowerBound : limits.rows.upperBound

            let mouse = far + (isUp ? moved.dy : -moved.dy)
            place.isAtScreenEnd = mouse > farEnd - 1
            let wanted = ((min(mouse, farEnd) - far) / zoom).rounded(), most = (limit - last).rounded(.down)
            place.isAtLimit = place.isAtLimit || (mouse - far) / zoom + grown > most + 12
            let more = min(max(wanted, min(0, smallest - (last - first))), most)
            let extra = max(0, min(grown, most - more))
            // Unless it's longer than the pin, all of its picture is to be seen
            let newNear = first < begin + 1 && last > end - 1 ? max(near - extra * zoom, nearEnd) : near
            let newFar = far + more * zoom
            let newFirst = first + extra - (near - newNear) / zoom, newLast = last + more + extra
            // An edge is where the picture ends, or if there's more of it, only where one stops seeing it
            let newEnd = last > end - 1 ? newLast : max(end, newLast)

            place.frame.origin.y = isUp ? newNear : -newFar
            place.frame.size.height = newFar - newNear
            place.view.origin.y = isUp ? -newLast : newFirst
            place.view.size.height = newLast - newFirst
            place.rows = isUp ? -newEnd...(-begin) : begin...newEnd
        }
        return place
    }
}

/// Shows where a pin can be pulled: a bar in the middle of each edge and an angle in each corner. In the accent color with
/// a light rim, so that it can be seen on everything.
final class PinGrips: NSView {
    /// The edges under the mouse.
    var highlighted: PinEdges = [] {
        didSet { needsDisplay = needsDisplay || highlighted != oldValue }
    }

    /// The mouse is for what's below.
    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    override func draw(_ dirtyRect: NSRect) {
        let area = bounds.insetBy(dx: 5, dy: 5)
        guard area.width > 60, area.height > 40 else { return }
        for edge in [PinEdges.top, .bottom, .left, .right] {
            let isLevel = edge == .top || edge == .bottom, length = min(36, (isLevel ? area.width : area.height) / 4)
            let path = NSBezierPath()
            switch edge {
            case .top, .bottom:
                let y = edge == .top ? area.maxY : area.minY
                path.move(to: NSPoint(x: area.midX - length / 2, y: y))
                path.line(to: NSPoint(x: area.midX + length / 2, y: y))
            default:
                let x = edge == .left ? area.minX : area.maxX
                path.move(to: NSPoint(x: x, y: area.midY - length / 2))
                path.line(to: NSPoint(x: x, y: area.midY + length / 2))
            }
            stroke(path, isHighlighted: highlighted == edge)
        }
        for corner in [PinEdges([.top, .left]), [.top, .right], [.bottom, .left], [.bottom, .right]] {
            let x = corner.contains(.left) ? area.minX : area.maxX, y = corner.contains(.top) ? area.maxY : area.minY, length: CGFloat = 12
            let path = NSBezierPath()
            path.move(to: NSPoint(x: x + (corner.contains(.left) ? length : -length), y: y))
            path.line(to: NSPoint(x: x, y: y))
            path.line(to: NSPoint(x: x, y: y + (corner.contains(.top) ? -length : length)))
            stroke(path, isHighlighted: highlighted == corner)
        }
    }

    private func stroke(_ path: NSBezierPath, isHighlighted: Bool) {
        path.lineCapStyle = .round
        path.lineJoinStyle = .round
        let width: CGFloat = isHighlighted ? 6.5 : 4
        for (color, width) in [(NSColor.black.withAlphaComponent(0.25), width + 4), (.white, width + 3), (.controlAccentColor, width)] {
            path.lineWidth = width
            color.setStroke()
            path.stroke()
        }
    }
}
