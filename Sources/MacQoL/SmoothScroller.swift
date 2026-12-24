import Cocoa

final class SmoothScroller {
    /// Custom userData marker on synthetic events so EventManager never re-processes them.
    static let syntheticEventTag: Int64 = 0x4D514F4C // "MQOL"

    private let queue = DispatchQueue(label: "com.local.MacQoL.smoothScroller", qos: .userInteractive)
    private let privateSource = CGEventSource(stateID: .privateState)
    private var timer: DispatchSourceTimer?

    private var remainingY: Double = 0
    private var remainingX: Double = 0
    private var currentFlags: CGEventFlags = []

    /// Pixels scrolled per discrete mouse-wheel notch.
    private let pixelsPerNotch: Double = 36.0
    /// Fraction of remaining distance consumed per ~8ms tick (higher = snappier, lower = floatier).
    private let smoothingFactor: Double = 0.22

    func enqueue(deltaY: Double, deltaX: Double, flags: CGEventFlags) {
        queue.async { [weak self] in
            guard let self else { return }

            // If scroll direction reversed abruptly, clear opposing momentum for snappy response
            if (deltaY > 0 && self.remainingY < 0) || (deltaY < 0 && self.remainingY > 0) {
                self.remainingY = 0
            }
            if (deltaX > 0 && self.remainingX < 0) || (deltaX < 0 && self.remainingX > 0) {
                self.remainingX = 0
            }

            self.remainingY += deltaY * self.pixelsPerNotch
            self.remainingX += deltaX * self.pixelsPerNotch
            self.currentFlags = flags.intersection([.maskShift, .maskAlternate])

            self.startTimerIfNeeded()
        }
    }

    func stop() {
        queue.async { [weak self] in
            self?.remainingY = 0
            self?.remainingX = 0
            self?.stopTimer()
        }
    }

    private func startTimerIfNeeded() {
        guard timer == nil else { return }
        let t = DispatchSource.makeTimerSource(queue: queue)
        t.schedule(deadline: .now(), repeating: .milliseconds(8), leeway: .milliseconds(1))
        t.setEventHandler { [weak self] in
            self?.tick()
        }
        timer = t
        t.resume()
    }

    private func stopTimer() {
        timer?.cancel()
        timer = nil
    }

    private func tick() {
        let emitY: Int32
        if abs(remainingY) < 1.0 {
            emitY = Int32(remainingY.rounded())
            remainingY = 0
        } else {
            let step = remainingY * smoothingFactor
            let rounded = Int32(step.rounded())
            emitY = rounded != 0 ? rounded : (remainingY > 0 ? 1 : -1)
            remainingY -= Double(emitY)
        }

        let emitX: Int32
        if abs(remainingX) < 1.0 {
            emitX = Int32(remainingX.rounded())
            remainingX = 0
        } else {
            let step = remainingX * smoothingFactor
            let rounded = Int32(step.rounded())
            emitX = rounded != 0 ? rounded : (remainingX > 0 ? 1 : -1)
            remainingX -= Double(emitX)
        }

        if emitY != 0 || emitX != 0 {
            postSmoothScroll(pixelY: emitY, pixelX: emitX, flags: currentFlags)
        }

        if remainingY == 0 && remainingX == 0 {
            stopTimer()
        }
    }

    private func postSmoothScroll(pixelY: Int32, pixelX: Int32, flags: CGEventFlags) {
        Self.post(pixelY: pixelY, pixelX: pixelX, flags: flags, source: privateSource)
    }

    /// Scrolls what's under the mouse, as a trackpad would.
    static func post(pixelY: Int32, pixelX: Int32, flags: CGEventFlags, source: CGEventSource?) {
        guard let event = CGEvent(
            scrollWheelEvent2Source: source,
            units: .pixel,
            wheelCount: 2,
            wheel1: pixelY,
            wheel2: pixelX,
            wheel3: 0
        ) else {
            return
        }

        event.setIntegerValueField(.eventSourceUserData, value: syntheticEventTag)
        // Always set flags explicitly (including empty []) on privateSource so pressing ⌘C/⌘W during
        // the momentum tail never inherits live HID .maskCommand ("zoom bomb").
        event.flags = flags
        event.post(tap: .cghidEventTap)
    }
}
