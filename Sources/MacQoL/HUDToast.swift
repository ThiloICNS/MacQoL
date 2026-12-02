import Cocoa

final class HUDToast {
    static let shared = HUDToast()

    private let window: NSPanel
    private let label: NSTextField
    private var hideWorkItem: DispatchWorkItem?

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

    func show(_ message: String, duration: TimeInterval = 1.5) {
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            self.hideWorkItem?.cancel()
            self.label.stringValue = message
            self.label.sizeToFit()

            let width = max(180, min(420, self.label.frame.width + 40))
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
            self.window.setFrame(rect, display: true)
            self.label.frame = NSRect(x: 16, y: floor((height - self.label.frame.height) / 2.0), width: width - 32, height: self.label.frame.height)

            self.window.orderFrontRegardless()
            NSAnimationContext.runAnimationGroup { ctx in
                ctx.duration = 0.14
                self.window.animator().alphaValue = 1
            }

            let work = DispatchWorkItem { [weak self = self] in
                guard let self else { return }
                NSAnimationContext.runAnimationGroup({ ctx in
                    ctx.duration = 0.22
                    self.window.animator().alphaValue = 0
                }, completionHandler: {
                    if self.window.alphaValue == 0 {
                        self.window.orderOut(nil)
                    }
                })
            }
            self.hideWorkItem = work
            DispatchQueue.main.asyncAfter(deadline: .now() + duration, execute: work)
        }
    }
}
