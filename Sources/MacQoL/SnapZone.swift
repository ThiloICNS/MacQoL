import Cocoa

enum SnapZone: Equatable {
    case maximize
    case leftHalf
    case rightHalf
    case topLeftQuarter
    case topRightQuarter
    case bottomLeftQuarter
    case bottomRightQuarter

    /// Compute the target rect in AppKit screen coordinates (origin bottom-left of primary screen).
    func targetAppKitFrame(on screen: NSScreen) -> CGRect {
        let v = screen.visibleFrame
        let halfW = floor(v.width / 2.0)
        let halfH = floor(v.height / 2.0)

        switch self {
        case .maximize:
            return v
        case .leftHalf:
            return CGRect(x: v.minX, y: v.minY, width: halfW, height: v.height)
        case .rightHalf:
            return CGRect(x: v.minX + halfW, y: v.minY, width: v.width - halfW, height: v.height)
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
