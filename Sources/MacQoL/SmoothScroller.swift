import Cocoa

final class SmoothScroller {
    /// Custom userData marker on synthetic events so EventManager never re-processes them.
    static let syntheticEventTag: Int64 = 0x4D514F4C // "MQOL"

    private let queue = DispatchQueue(label: "com.local.MacQoL.smoothScroller", qos: .userInteractive)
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
            self.currentFlags = flags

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
        let stepY = remainingY * smoothingFactor
        let stepX = remainingX * smoothingFactor

        remainingY -= stepY
        remainingX -= stepX

        let emitY = Int32(stepY.rounded())
        let emitX = Int32(stepX.rounded())

        if emitY != 0 || emitX != 0 {
            postSmoothScroll(pixelY: emitY, pixelX: emitX, flags: currentFlags)
        }

        if abs(remainingY) < 0.35 && abs(remainingX) < 0.35 {
            remainingY = 0
            remainingX = 0
            stopTimer()
        }
    }

    private func postSmoothScroll(pixelY: Int32, pixelX: Int32, flags: CGEventFlags) {
        guard let event = CGEvent(
            scrollWheelEvent2Source: nil,
            units: .pixel,
            wheelCount: 2,
            wheel1: pixelY,
            wheel2: pixelX,
            wheel3: 0
        ) else {
            return
        }

        event.setIntegerValueField(.eventSourceUserData, value: Self.syntheticEventTag)
        // Preserve modifiers like Command (zoom) or Shift while scrolling
        let relevantFlags = flags.intersection([.maskCommand, .maskShift, .maskAlternate, .maskControl])
        if !relevantFlags.isEmpty {
            event.flags = relevantFlags
        }
        event.post(tap: .cghidEventTap)
    }
}
