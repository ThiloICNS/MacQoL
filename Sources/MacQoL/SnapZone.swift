import Cocoa

enum SnapZone: Equatable {
    case maximize
    case leftHalf
    case rightHalf
    case topHalf
    case bottomHalf
    case leftThird
    case centerThird
    case rightThird
    case leftTwoThirds
    case rightTwoThirds
    case topLeftQuarter
    case topRightQuarter
    case bottomLeftQuarter
    case bottomRightQuarter

    /// Compute the target rect in AppKit screen coordinates (origin bottom-left of primary screen).
    func targetAppKitFrame(on screen: NSScreen) -> CGRect {
        targetAppKitFrame(in: screen.visibleFrame)
    }

    /// The zone within `v`, a screen's visible frame in AppKit coordinates. Halves, thirds and quarters
    /// tile it exactly: the last piece in each direction takes the rounding remainder.
    func targetAppKitFrame(in v: CGRect) -> CGRect {
        let halfW = floor(v.width / 2.0)
        let halfH = floor(v.height / 2.0)
        let third = floor(v.width / 3.0)

        switch self {
        case .maximize:
            return v
        case .leftHalf:
            return CGRect(x: v.minX, y: v.minY, width: halfW, height: v.height)
        case .rightHalf:
            return CGRect(x: v.minX + halfW, y: v.minY, width: v.width - halfW, height: v.height)
        case .topHalf:
            return CGRect(x: v.minX, y: v.minY + halfH, width: v.width, height: v.height - halfH)
        case .bottomHalf:
            return CGRect(x: v.minX, y: v.minY, width: v.width, height: halfH)
        case .leftThird:
            return CGRect(x: v.minX, y: v.minY, width: third, height: v.height)
        case .centerThird:
            return CGRect(x: v.minX + third, y: v.minY, width: third, height: v.height)
        case .rightThird:
            return CGRect(x: v.minX + 2 * third, y: v.minY, width: v.width - 2 * third, height: v.height)
        case .leftTwoThirds:
            return CGRect(x: v.minX, y: v.minY, width: 2 * third, height: v.height)
        case .rightTwoThirds:
            return CGRect(x: v.minX + third, y: v.minY, width: v.width - third, height: v.height)
        case .topLeftQuarter:
            return CGRect(x: v.minX, y: v.minY + halfH, width: halfW, height: v.height - halfH)
        case .topRightQuarter:
            return CGRect(x: v.minX + halfW, y: v.minY + halfH, width: v.width - halfW, height: v.height - halfH)
        case .bottomLeftQuarter:
            return CGRect(x: v.minX, y: v.minY, width: halfW, height: halfH)
        case .bottomRightQuarter:
            return CGRect(x: v.minX + halfW, y: v.minY, width: v.width - halfW, height: halfH)
        }
    }

    /// Pressing a half shortcut again steps through these sizes.
    var sizeCycle: [SnapZone]? {
        switch self {
        case .leftHalf: return [.leftHalf, .leftTwoThirds, .leftThird]
        case .rightHalf: return [.rightHalf, .rightTwoThirds, .rightThird]
        default: return nil
        }
    }

    /// The zone a shortcut should apply: if the window is still where MacQoL's last snap in the same cycle
    /// left it, the next size in that cycle, otherwise `requested` itself. Going by the last zone rather than
    /// the window's size keeps cycling even when an app won't take a size exactly (minimum widths, rounding).
    static func cycled(_ requested: SnapZone, last: SnapZone?, windowUnchanged: Bool) -> SnapZone {
        guard let cycle = requested.sizeCycle,
              windowUnchanged,
              let last,
              let index = cycle.firstIndex(of: last) else {
            return requested
        }
        return cycle[(index + 1) % cycle.count]
    }

    /// Detect which snap zone (if any) a cursor position in Quartz coordinates falls into.
    static func detect(atQuartzPoint point: CGPoint, edgeThreshold: CGFloat = 12, cornerSize: CGFloat = 90) -> (SnapZone, NSScreen)? {
        guard let screen = AccessibilityHelper.screen(containingQuartzPoint: point) else {
            return nil
        }

        let screenQuartz = AccessibilityHelper.appKitToQuartz(screen.frame)
        let visibleQuartz = AccessibilityHelper.appKitToQuartz(screen.visibleFrame)

        let distLeft = point.x - screenQuartz.minX
        let distRight = screenQuartz.maxX - point.x
        let distTop = point.y - screenQuartz.minY
        let distVisibleTop = point.y - visibleQuartz.minY
        let distBottom = screenQuartz.maxY - point.y

        let nearLeft = distLeft <= edgeThreshold
        let nearRight = distRight <= edgeThreshold
        // Top edge triggers when touching either the physical top of the screen or the menu bar bottom
        let nearTop = distTop <= edgeThreshold || (distVisibleTop >= -edgeThreshold && distVisibleTop <= edgeThreshold && point.y <= visibleQuartz.minY + edgeThreshold)
        let nearBottom = distBottom <= edgeThreshold

        // Corners first
        if (nearLeft && distTop <= cornerSize) || (nearTop && distLeft <= cornerSize) {
            return (.topLeftQuarter, screen)
        }
        if (nearRight && distTop <= cornerSize) || (nearTop && distRight <= cornerSize) {
            return (.topRightQuarter, screen)
        }
        if (nearLeft && distBottom <= cornerSize) || (nearBottom && distLeft <= cornerSize) {
            return (.bottomLeftQuarter, screen)
        }
        if (nearRight && distBottom <= cornerSize) || (nearBottom && distRight <= cornerSize) {
            return (.bottomRightQuarter, screen)
        }

        // Edges
        if nearTop {
            return (.maximize, screen)
        }
        if nearLeft {
            return (.leftHalf, screen)
        }
        if nearRight {
            return (.rightHalf, screen)
        }

        return nil
    }
}
