import Cocoa

/// Scrolls a window wherever the mouse is, by telling its app directly. An event that's sent to the screen instead takes the
/// mouse with it to where it's aimed at.
enum WindowScroll {
    struct Target: Equatable {
        let window: CGWindowID
        let owner: pid_t
        /// Where the window is on screen, and which place in it is to be scrolled (Quartz coordinates).
        let frame: CGRect
        let place: CGPoint
    }

    /// Further down the page by some points, or up if negative; as a trackpad would. Nil if macOS writes down its events in
    /// another way than it did so far.
    static func event(by points: Int, for target: Target, source: CGEventSource?) -> CGEvent? {
        guard let event = CGEvent(scrollWheelEvent2Source: source, units: .pixel, wheelCount: 2, wheel1: Int32(-points), wheel2: 0, wheel3: 0) else {
            return nil
        }
        event.location = target.place
        // What macOS adds to an event on its way to a window: which one it's for (51 isn't in its headers) ...
        for field in [51, CGEventField.mouseEventWindowUnderMousePointer.rawValue, CGEventField.mouseEventWindowUnderMousePointerThatCanHandleThisEvent.rawValue] {
            CGEventField(rawValue: field).map { event.setIntegerValueField($0, value: Int64(target.window)) }
        }
        // ... and where in it, from its top left. That can only be set in an event that's written down: two numbers, and the
        // field is 57
        guard var data = event.data as Data?, let field = data.range(of: Data([0x00, 0x02, 0xC0, 0x39])), data.count >= field.upperBound + 8 else {
            return nil
        }
        let place = [target.place.x - target.frame.minX, target.place.y - target.frame.minY].flatMap { withUnsafeBytes(of: Float($0).bitPattern.bigEndian, Array.init) }
        data.replaceSubrange(field.upperBound..<field.upperBound + 8, with: place)
        guard let event = CGEvent(withDataAllocator: nil, data: data as CFData) else { return nil }
        event.flags = []
        event.timestamp = clock_gettime_nsec_np(CLOCK_UPTIME_RAW)
        event.setIntegerValueField(.eventSourceUserData, value: SmoothScroller.syntheticEventTag)
        return event
    }
}
