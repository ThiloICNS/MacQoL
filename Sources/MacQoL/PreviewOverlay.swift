import Cocoa

final class PreviewOverlay {
    private let window: NSWindow
    private let borderView: NSView
    private var isVisible = false
    private var currentRect: CGRect = .zero

    init() {
        window = NSWindow(
            contentRect: .zero,
            styleMask: [.borderless],
            backing: .buffered,
            defer: false
        )
        window.isOpaque = false
        window.backgroundColor = .clear
        window.level = .floating
        window.ignoresMouseEvents = true
        window.hasShadow = false
        window.collectionBehavior = [.canJoinAllSpaces, .transient, .ignoresCycle]
        window.alphaValue = 0

        borderView = NSView(frame: .zero)
        borderView.wantsLayer = true
        borderView.layer?.cornerRadius = 12
        borderView.layer?.borderWidth = 2
        borderView.layer?.backgroundColor = NSColor.controlAccentColor.withAlphaComponent(0.16).cgColor
        borderView.layer?.borderColor = NSColor.controlAccentColor.withAlphaComponent(0.75).cgColor
        borderView.autoresizingMask = [.width, .height]

        window.contentView = borderView
    }

    func show(frame appKitFrame: CGRect) {
        let insetFrame = appKitFrame.insetBy(dx: 6, dy: 6)
        guard !isVisible || insetFrame != currentRect else { return }
        currentRect = insetFrame

        // Refresh accent color in case system appearance changed
        borderView.layer?.backgroundColor = NSColor.controlAccentColor.withAlphaComponent(0.16).cgColor
        borderView.layer?.borderColor = NSColor.controlAccentColor.withAlphaComponent(0.75).cgColor

        if !isVisible {
            isVisible = true
            window.setFrame(insetFrame, display: true)
            window.alphaValue = 0
            window.orderFrontRegardless()
            NSAnimationContext.runAnimationGroup { ctx in
                ctx.duration = 0.12
                ctx.timingFunction = CAMediaTimingFunction(name: .easeOut)
                window.animator().alphaValue = 1
            }
        } else {
            NSAnimationContext.runAnimationGroup { ctx in
                ctx.duration = 0.12
                ctx.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
                window.animator().setFrame(insetFrame, display: true)
            }
        }
    }

    func hide() {
        guard isVisible else { return }
        isVisible = false
        currentRect = .zero

        NSAnimationContext.runAnimationGroup({ ctx in
            ctx.duration = 0.10
            window.animator().alphaValue = 0
        }, completionHandler: { [weak self] in
            guard let self, !self.isVisible else { return }
            self.window.orderOut(nil)
        })
    }
}
