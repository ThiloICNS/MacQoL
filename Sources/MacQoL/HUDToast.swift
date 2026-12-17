import Cocoa

/// Small message near the bottom of the screen: one that disappears by itself (`show`), or one that stays until
/// something slow is done (`begin`).
///
/// Call both from any thread. The panel is only ever created and touched on the main
/// thread: AppKit throws ("NSWindow should only be instantiated on the main thread!") otherwise.
final class HUDToast {
    private static let shared = HUDToast()

    private let window: NSPanel
    private let label: NSTextField
    /// Set while the message on screen is one that disappears by itself.
    private var hideWorkItem: DispatchWorkItem?
    /// Set while the last message fades out.
    private var removeWorkItem: DispatchWorkItem?
    /// What's slow at the moment, oldest first.
    private var ongoing: [Ongoing] = []

    /// Shows `message` for `duration` seconds. Safe to call from any thread.
    static func show(_ message: String, duration: TimeInterval = 1.5) {
        DispatchQueue.main.async {
            shared.present(message, duration: duration)
        }
    }

    /// For something that's usually quick but can take long: shows `message` only if it isn't over within `delay`
    /// seconds, and then until `end(with:)`. Another message meanwhile takes its place just for its own duration. Safe
    /// to call from any thread.
    static func begin(_ message: String, after delay: TimeInterval = 0.5) -> Ongoing {
        let ongoing = Ongoing(message: message)
        DispatchQueue.main.asyncAfter(deadline: .now() + delay) {
            guard !ongoing.isOver else { return }
            shared.ongoing.append(ongoing)
            // A message that's already there isn't cut short
            if shared.hideWorkItem == nil {
                shared.present(message, duration: nil)
            }
        }
        return ongoing
    }

    /// What `begin` was called for.
    final class Ongoing {
        fileprivate let message: String
        /// Only used on the main thread, so `message` can't come up after the outcome.
        fileprivate private(set) var isOver = false

        fileprivate init(message: String) {
            self.message = message
        }

        /// It's over: shows how it went, for `duration` seconds. Safe to call from any thread.
        func end(with outcome: String, duration: TimeInterval = 1.5) {
            DispatchQueue.main.async {
                self.isOver = true
                shared.ongoing.removeAll { $0 === self }
                shared.present(outcome, duration: duration)
            }
        }
    }

    private init() {
        window = NSPanel(
            contentRect: NSRect(x: 0, y: 0, width: 260, height: 40),
            styleMask: [.nonactivatingPanel, .borderless],
            backing: .buffered,
            defer: false
        )
        window.isOpaque = false
        window.backgroundColor = .clear
        window.level = .statusBar
        window.ignoresMouseEvents = true
        window.hasShadow = true
        window.collectionBehavior = [.canJoinAllSpaces, .transient, .fullScreenAuxiliary]
        window.alphaValue = 0

        let effect = NSVisualEffectView(frame: window.contentView!.bounds)
        effect.material = .hudWindow
        effect.state = .active
        effect.wantsLayer = true
        effect.layer?.cornerRadius = 20
        effect.layer?.masksToBounds = true
        effect.autoresizingMask = [.width, .height]

        label = NSTextField(labelWithString: "")
        label.font = .systemFont(ofSize: 13, weight: .medium)
        label.textColor = .labelColor
        label.alignment = .center
        label.autoresizingMask = [.width]
        effect.addSubview(label)

        window.contentView = effect
    }

    /// Shows `message` for `duration` seconds, or until the next one if that's nil.
    private func present(_ message: String, duration: TimeInterval?) {
        hideWorkItem?.cancel()
        hideWorkItem = nil
        removeWorkItem?.cancel()
        label.stringValue = message
        label.sizeToFit()

        let width = max(180, min(420, label.frame.width + 40))
        let height: CGFloat = 40

        let mouse = NSEvent.mouseLocation
        let screen = NSScreen.screens.first(where: { NSMouseInRect(mouse, $0.frame, false) }) ?? NSScreen.main
        let v = screen?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1440, height: 900)

        let rect = NSRect(
            x: floor(v.midX - width / 2.0),
            y: floor(v.minY + 64),
            width: width,
            height: height
        )
        window.setFrame(rect, display: true)
        label.frame = NSRect(x: 16, y: floor((height - label.frame.height) / 2.0), width: width - 32, height: label.frame.height)

        window.orderFrontRegardless()
        NSAnimationContext.runAnimationGroup { ctx in
            ctx.duration = 0.14
            self.window.animator().alphaValue = 1
        }

        guard let duration else { return }
        let work = DispatchWorkItem { [weak self] in
            self?.messageExpired()
        }
        hideWorkItem = work
        DispatchQueue.main.asyncAfter(deadline: .now() + duration, execute: work)
    }

    /// Brings back the message of what's still going on, if anything is.
    private func messageExpired() {
        hideWorkItem = nil
        if let ongoing = ongoing.last {
            present(ongoing.message, duration: nil)
            return
        }
        let duration = 0.22
        NSAnimationContext.runAnimationGroup { ctx in
            ctx.duration = duration
            self.window.animator().alphaValue = 0
        }
        // Not when the animation is done: it stops while the display sleeps, and could then take a later message away
        let work = DispatchWorkItem { [weak self] in
            self?.window.orderOut(nil)
        }
        removeWorkItem = work
        DispatchQueue.main.asyncAfter(deadline: .now() + duration, execute: work)
    }
}
