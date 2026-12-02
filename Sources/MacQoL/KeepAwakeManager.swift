import Foundation
import IOKit.pwr_mgt

final class KeepAwakeManager {
    static let shared = KeepAwakeManager()

    private var assertionID: IOPMAssertionID = 0
    private var isAssertionActive = false
    private var expirationDate: Date?
    private var expirationTimer: Timer?

    var onStateChanged: (() -> Void)?

    private init() {}

    var isActive: Bool {
        isAssertionActive
    }

    var statusDescription: String {
        guard isAssertionActive else { return "Off" }
        guard let exp = expirationDate else { return "On (Indefinite)" }
        let remaining = max(0, Int(ceil(exp.timeIntervalSinceNow / 60.0)))
        if remaining >= 60 {
            let h = remaining / 60
            let m = remaining % 60
            return m > 0 ? "On (\(h)h \(m)m left)" : "On (\(h)h left)"
        }
        return "On (\(remaining)m left)"
    }

    func enable(durationSeconds: TimeInterval? = nil) {
        // Clear any previous timer
        expirationTimer?.invalidate()
        expirationTimer = nil

        if !isAssertionActive {
            let reason = "MacQoL Keep Awake" as CFString
            let result = IOPMAssertionCreateWithName(
                kIOPMAssertionTypePreventUserIdleDisplaySleep as CFString,
                IOPMAssertionLevel(kIOPMAssertionLevelOn),
                reason,
                &assertionID
            )
            if result == kIOReturnSuccess {
                isAssertionActive = true
            } else {
                NSLog("MacQoL: Failed to create IOPMAssertion (code \(result))")
                return
            }
        }

        if let duration = durationSeconds, duration > 0 {
            expirationDate = Date().addingTimeInterval(duration)
            expirationTimer = Timer.scheduledTimer(withTimeInterval: duration, repeats: false) { [weak self] _ in
                self?.disable()
            }
        } else {
            expirationDate = nil
        }

        onStateChanged?()
    }

    func disable() {
        expirationTimer?.invalidate()
        expirationTimer = nil
        expirationDate = nil

        if isAssertionActive {
            IOPMAssertionRelease(assertionID)
            assertionID = 0
            isAssertionActive = false
        }

        onStateChanged?()
    }

    func toggle() {
        if isAssertionActive {
            disable()
        } else {
            enable(durationSeconds: nil)
        }
    }
}
