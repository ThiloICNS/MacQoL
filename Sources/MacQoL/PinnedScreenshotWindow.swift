import Cocoa

private final class PinnedPanel: NSPanel {
    var onCopyShortcut: (() -> Void)?
    var onCloseShortcut: (() -> Void)?
    var onYieldFocus: (() -> Void)?
    var onKeyStateChanged: ((Bool) -> Void)?

    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }

    override func becomeKey() {
        super.becomeKey()
        onKeyStateChanged?(true)
    }

    override func resignKey() {
        super.resignKey()
        onKeyStateChanged?(false)
    }

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        let mods = event.modifierFlags.intersection([.command, .option, .control, .shift])
        if mods == .command {
            switch event.charactersIgnoringModifiers?.lowercased() {
            case "c":
                onCopyShortcut?()
                return true
            case "w":
                onCloseShortcut?()
                return true
            default:
                // Not swallowed: hand the keyboard back and let the shortcut go its normal way
                onYieldFocus?()
                return false
            }
        }
        return super.performKeyEquivalent(with: event)
    }

    override func cancelOperation(_ sender: Any?) {
        onYieldFocus?()
    }

    override func keyDown(with event: NSEvent) {
        onYieldFocus?()
    }
}

private final class PinContentView: NSView {
    var onScroll: ((NSEvent) -> Void)?
    var onDoubleClick: (() -> Void)?
    var onHoverChanged: ((Bool) -> Void)?
    var onCopy: (() -> Void)?
    var onAppearanceChanged: (() -> Void)?
    /// After the pin was dragged somewhere (not just clicked).
    var onMoved: (() -> Void)?

    private var trackingArea: NSTrackingArea?

    override var acceptsFirstResponder: Bool { true }

    @objc func copy(_ sender: Any?) {
        onCopy?()
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        onAppearanceChanged?()
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let existing = trackingArea {
            removeTrackingArea(existing)
        }
        let area = NSTrackingArea(
            rect: bounds,
            options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect],
            owner: self,
            userInfo: nil
        )
        addTrackingArea(area)
        trackingArea = area
    }

    override func mouseEntered(with event: NSEvent) {
        onHoverChanged?(true)
    }

    override func mouseExited(with event: NSEvent) {
        onHoverChanged?(false)
    }

    override func mouseDown(with event: NSEvent) {
        if event.clickCount == 2 {
            onDoubleClick?()
            return
        }
        guard let window else { return }
        // A click gives the pin the keyboard (for ⌘C and ⌘W); a drag gives it back once the pin is moved
        let startOrigin = window.frame.origin
        window.makeKey()
        window.performDrag(with: event)
        if window.frame.origin != startOrigin {
            onMoved?()
        }
    }

    override func scrollWheel(with event: NSEvent) {
        onScroll?(event)
    }
}

final class PinnedScreenshotWindow: NSObject {
    let id = UUID()
    private let panel: PinnedPanel
    private var rootView: PinContentView!
    /// What the pin shows, and what copying it and reading its text use.
    private(set) var image: NSImage {
        didSet { imageView?.image = image }
    }
    private var imageView: NSImageView?
    private let originalPointSize: CGSize
    private var currentScale: CGFloat = 1.0
    private var closeButton: NSButton!

    /// Where the pin was captured; nil if it can't be made live.
    private let source: PinSource?
    private let makeFeed: (PinSource) -> PinFeed?
    /// Set while the pin is live.
    private var feed: PinFeed?
    private var liveButton: NSButton?
    private var liveMenuItem: NSMenuItem?

    var onClose: ((UUID) -> Void)?
    var onCloseAll: (() -> Void)?
    var onExtractOCR: ((NSImage) -> Void)?

    init(
        image: NSImage,
        initialAppKitOrigin: CGPoint?,
        pointSize: CGSize,
        source: PinSource? = nil,
        makeFeed: @escaping (PinSource) -> PinFeed? = PinFeeds.make
    ) {
        self.image = image
        self.originalPointSize = pointSize
        self.source = source
        self.makeFeed = makeFeed

        let startOrigin: CGPoint
        if let origin = initialAppKitOrigin {
            startOrigin = origin
        } else {
            let mouse = NSEvent.mouseLocation
            startOrigin = CGPoint(x: floor(mouse.x - pointSize.width / 2), y: floor(mouse.y - pointSize.height / 2))
        }

        let rect = NSRect(origin: startOrigin, size: pointSize)
        panel = PinnedPanel(
            contentRect: rect,
            styleMask: [.nonactivatingPanel, .borderless],
            backing: .buffered,
            defer: false
        )
        super.init()

        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        panel.hidesOnDeactivate = false
        panel.allowsToolTipsWhenApplicationIsInactive = true
        panel.level = .floating
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        panel.onCopyShortcut = { [weak self] in
            self?.copyImage()
        }
        panel.onCloseShortcut = { [weak self] in
            self?.closeSelf()
        }
        panel.onYieldFocus = { [weak self] in
            self?.yieldKeyFocus()
        }
        panel.onKeyStateChanged = { [weak self] _ in
            self?.updateBorderAppearance()
        }

        let root = PinContentView(frame: NSRect(origin: .zero, size: pointSize))
        self.rootView = root
        root.wantsLayer = true
        root.layer?.cornerRadius = 8
        root.layer?.masksToBounds = true
        root.autoresizingMask = [.width, .height]
        updateBorderAppearance()

        let imgView = NSImageView(frame: root.bounds)
        imgView.image = image
        imgView.imageScaling = .scaleAxesIndependently
        imgView.autoresizingMask = [.width, .height]
        root.addSubview(imgView)
        imageView = imgView

        closeButton = makeHoverButton(symbol: "xmark", label: "Close", action: #selector(closeSelf))
        closeButton.setFrameOrigin(NSPoint(x: pointSize.width - 28, y: pointSize.height - 28))
        root.addSubview(closeButton)
        // Narrower pins have no room for it; their context menu has it too
        if source != nil, pointSize.width >= 60 {
            let button = makeHoverButton(symbol: "livephoto", label: "Live", action: #selector(toggleLive))
            button.setFrameOrigin(NSPoint(x: pointSize.width - 54, y: pointSize.height - 28))
            root.addSubview(button)
            liveButton = button
        }

        root.onDoubleClick = { [weak self] in
            self?.closeSelf()
        }
        root.onHoverChanged = { [weak self] hovering in
            NSAnimationContext.runAnimationGroup { ctx in
                ctx.duration = 0.12
                self?.closeButton.animator().alphaValue = hovering ? 1.0 : 0.0
                self?.liveButton?.animator().alphaValue = hovering ? 1.0 : 0.0
            }
        }
        root.onScroll = { [weak self] event in
            self?.handleScroll(event)
        }
        root.onCopy = { [weak self] in
            self?.copyImage()
        }
        root.onAppearanceChanged = { [weak self] in
            self?.updateBorderAppearance()
        }
        root.onMoved = { [weak self] in
            self?.yieldKeyFocus()
        }

        root.menu = buildContextMenu()
        panel.contentView = root
        updateLiveControls()
    }

    /// A round button in the pin's top right corner, shown while the mouse is over the pin.
    private func makeHoverButton(symbol: String, label: String, action: Selector) -> NSButton {
        let button = NSButton(frame: NSRect(x: 0, y: 0, width: 22, height: 22))
        button.bezelStyle = .circular
        button.isBordered = false
        button.wantsLayer = true
        button.layer?.backgroundColor = NSColor.black.withAlphaComponent(0.6).cgColor
        button.layer?.cornerRadius = 11
        button.image = NSImage(systemSymbolName: symbol, accessibilityDescription: label)
        button.contentTintColor = .white
        button.target = self
        button.action = action
        button.autoresizingMask = [.minXMargin, .minYMargin]
        button.alphaValue = 0
        return button
    }

    // MARK: - Live

    /// A live pin keeps showing the part of the window it was captured from. Switched off, it keeps the last
    /// picture.
    var isLive: Bool {
        feed != nil
    }

    @objc private func toggleLive() {
        setLive(!isLive)
    }

    func setLive(_ live: Bool) {
        guard live != isLive else { return }
        if live {
            guard let source, let feed = makeFeed(source) else { return }
            feed.onPicture = { [weak self] in
                self?.show($0)
            }
            feed.onEnd = { [weak self] reason in
                self?.feed = nil
                self?.updateLiveControls()
                if let message = reason.message {
                    HUDToast.show(message)
                }
            }
            self.feed = feed
            feed.start()
        } else {
            feed?.stop()
            feed = nil
        }
        updateLiveControls()
    }

    private func show(_ picture: CGImage) {
        guard isLive, let source else { return }
        var picture = picture
        let fillsPin = source.placement.insetBy(dx: -1, dy: -1).contains(CGRect(origin: .zero, size: originalPointSize))
        if !fillsPin, let whole = Self.insert(picture, at: source.placement, into: image) {
            picture = whole
        }
        let rep = NSBitmapImageRep(cgImage: picture)
        rep.size = originalPointSize // Or a copy would be pasted twice as big from a Retina display
        let updated = NSImage(size: originalPointSize)
        updated.addRepresentation(rep)
        image = updated
    }

    /// `picture` put into `image` at `placement` (points from its top left), for a pin that also shows something
    /// besides the window.
    static func insert(_ picture: CGImage, at placement: CGRect, into image: NSImage) -> CGImage? {
        guard let base = image.cgImage(forProposedRect: nil, context: nil, hints: nil), image.size.width > 0,
              let context = CGContext(
                data: nil, width: base.width, height: base.height, bitsPerComponent: 8, bytesPerRow: 0,
                space: picture.colorSpace ?? CGColorSpace(name: CGColorSpace.sRGB)!,
                bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue
              ) else {
            return nil
        }
        let scale = CGFloat(base.width) / image.size.width
        // Core Graphics counts from the bottom left
        let target = CGRect(x: placement.minX * scale, y: CGFloat(base.height) - placement.maxY * scale,
                            width: placement.width * scale, height: placement.height * scale)
        context.draw(base, in: CGRect(x: 0, y: 0, width: base.width, height: base.height))
        context.clear(target)
        context.draw(picture, in: target)
        return context.makeImage()
    }

    private func updateLiveControls() {
        liveButton?.contentTintColor = isLive ? .systemRed : .white
        liveButton?.toolTip = isLive ? "Stop updating this pin" : "Keep this pin up to date (live)"
        liveMenuItem?.state = isLive ? .on : .off
        updateBorderAppearance()
    }

    /// Shows the pin without taking the keyboard: whatever is typed next still goes to the app in front.
    /// Clicking the pin gives it the keyboard (⌘C copies it, ⌘W closes it).
    func show() {
        panel.makeFirstResponder(rootView)
        panel.orderFrontRegardless()
        updateBorderAppearance()
    }

    /// Hands keyboard focus back to the underlying app while keeping the floating pin on screen,
    /// so pressing ⌘V right after ⌘C pastes straight into the active app.
    private func yieldKeyFocus() {
        guard panel.isVisible, panel.isKeyWindow else { return }
        panel.orderOut(nil)
        panel.orderFrontRegardless()
        updateBorderAppearance()
    }

    private func updateBorderAppearance() {
        guard let rootView else { return }
        let isFocused = panel.isKeyWindow
        rootView.effectiveAppearance.performAsCurrentDrawingAppearance {
            rootView.layer?.borderWidth = isFocused ? 2.0 : 1.5
            // A live pin's red border is its only mark: anything on the picture would cover part of it
            rootView.layer?.borderColor = (isLive ? NSColor.systemRed : NSColor.controlAccentColor)
                .withAlphaComponent(isFocused || isLive ? 0.95 : 0.55)
                .cgColor
        }
    }

    @objc func closeSelf() {
        setLive(false)
        panel.orderOut(nil)
        onClose?(id)
    }

    // MARK: - Zoom & Opacity via Scroll

    private func handleScroll(_ event: NSEvent) {
        let delta = event.scrollingDeltaY
        guard abs(delta) > 0.01 else { return }

        // Hold Option (⌥) + Scroll to adjust opacity
        if event.modifierFlags.contains(.option) {
            let step = delta * (event.hasPreciseScrollingDeltas ? 0.004 : 0.04)
            panel.alphaValue = max(0.25, min(1.0, panel.alphaValue + step))
            return
        }

        // Scroll to resize around center
        let factor = event.hasPreciseScrollingDeltas ? (1.0 + delta * 0.004) : (1.0 + delta * 0.04)
        let newScale = max(0.30, min(3.5, currentScale * factor))
        applyScale(newScale)
    }

    private func applyScale(_ scale: CGFloat) {
        currentScale = scale
        let oldFrame = panel.frame
        let newW = round(originalPointSize.width * scale)
        let newH = round(originalPointSize.height * scale)
        let newFrame = NSRect(
            x: round(oldFrame.midX - newW / 2.0),
            y: round(oldFrame.midY - newH / 2.0),
            width: newW,
            height: newH
        )
        panel.setFrame(newFrame, display: true)
    }

    // MARK: - Context Menu

    private func buildContextMenu() -> NSMenu {
        let menu = NSMenu()

        let copyImg = NSMenuItem(title: "Copy Image", action: #selector(copyImage), keyEquivalent: "c")
        copyImg.keyEquivalentModifierMask = [.command]
        copyImg.target = self
        menu.addItem(copyImg)

        let ocrItem = NSMenuItem(title: "Extract Text or QR Code", action: #selector(extractOCR), keyEquivalent: "")
        ocrItem.target = self
        menu.addItem(ocrItem)

        if source != nil {
            let liveItem = NSMenuItem(title: "Live", action: #selector(toggleLive), keyEquivalent: "")
            liveItem.target = self
            menu.addItem(liveItem)
            liveMenuItem = liveItem
        }

        menu.addItem(.separator())

        let resetSize = NSMenuItem(title: "Reset Size (100%)", action: #selector(resetScale), keyEquivalent: "")
        resetSize.target = self
        menu.addItem(resetSize)

        let opacityMenu = NSMenu()
        for pct in [100, 75, 50, 30] {
            let item = NSMenuItem(title: "\(pct)%", action: #selector(setOpacityPreset(_:)), keyEquivalent: "")
            item.tag = pct
            item.target = self
            opacityMenu.addItem(item)
        }
        let opacityParent = NSMenuItem(title: "Opacity (⌥+Scroll)", action: nil, keyEquivalent: "")
        opacityParent.submenu = opacityMenu
        menu.addItem(opacityParent)

        menu.addItem(.separator())

        let closeItem = NSMenuItem(title: "Close Pin", action: #selector(closeSelf), keyEquivalent: "w")
        closeItem.keyEquivalentModifierMask = [.command]
        closeItem.target = self
        menu.addItem(closeItem)

        let closeAllItem = NSMenuItem(title: "Close All Pins", action: #selector(closeAllPins), keyEquivalent: "")
        closeAllItem.target = self
        menu.addItem(closeAllItem)

        return menu
    }

    @objc private func copyImage() {
        let rep = (image.representations.first as? NSBitmapImageRep)
            ?? image.tiffRepresentation.flatMap { NSBitmapImageRep(data: $0) }
        guard let rep, let png = rep.representation(using: .png, properties: [:]) else { return }
        let pb = NSPasteboard.general
        pb.clearContents()
        pb.setData(png, forType: .png)
        if let picture = rep.cgImage {
            Log.pins.notice("Pin copied\(self.isLive ? " (live)" : "", privacy: .public): \(WindowPicture.summary(of: picture), privacy: .public)")
        }
        HUDToast.show("✓ Pin copied to clipboard")
        yieldKeyFocus()
    }

    @objc private func extractOCR() {
        onExtractOCR?(image)
    }

    @objc private func resetScale() {
        panel.alphaValue = 1.0
        applyScale(1.0)
    }

    @objc private func setOpacityPreset(_ sender: NSMenuItem) {
        panel.alphaValue = CGFloat(sender.tag) / 100.0
    }

    @objc private func closeAllPins() {
        onCloseAll?()
    }
}
