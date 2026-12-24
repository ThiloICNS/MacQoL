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
    /// Which edges can be pulled at a point.
    var edges: ((NSPoint) -> PinEdges)?
    var onPull: ((PinEdges) -> Void)?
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
            options: [.mouseEnteredAndExited, .mouseMoved, .activeAlways, .inVisibleRect],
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
        NSCursor.arrow.set()
    }

    override func mouseMoved(with event: NSEvent) {
        (edges?(convert(event.locationInWindow, from: nil)) ?? []).cursor.set()
    }

    override func mouseDown(with event: NSEvent) {
        // First: pulling twice in a row isn't a double-click
        if let edges = edges?(convert(event.locationInWindow, from: nil)), !edges.isEmpty {
            onPull?(edges)
            return
        }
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
    /// What the pin shows, and what copying it and reading its text use. If the pin is longer than the screen, all of it.
    private(set) var image: NSImage {
        didSet { imageView?.image = isLong ? nil : image }
    }
    private var imageView: NSImageView?
    /// How big the pin is at 100%.
    private var originalPointSize: CGSize
    private var currentScale: CGFloat = 1.0
    private var closeButton: NSButton!
    /// Where copying it puts it.
    var pasteboard = NSPasteboard.general

    /// Where the pin was captured; nil if it can't be made live or longer.
    private var source: PinSource?
    private let makeFeed: (PinSource) -> PinFeed?
    /// Set while the pin is live.
    private var feed: PinFeed?
    private var liveButton: NSButton?
    private var liveMenuItem: NSMenuItem?

    private let longPins: LongPinSystem
    /// Set while edges are being pulled.
    private(set) var pull: PinPull?
    /// How see-through the pin is when it isn't being pulled.
    private var opacity: CGFloat = 1
    private let grips = PinGrips()
    private var content: PinContent
    /// The window that the pin was made of, and which part of it can be on the pin without scrolling (points from its top
    /// left).
    private let windowID: CGWindowID?
    private var windowShare: CGRect?
    /// What was selected of it at first.
    private let selection: CGRect
    /// What has been seen of the window's page.
    private var page: LongPinCapture?
    /// Set if the picture is longer than the pin.
    private var longView: LongPictureView?

    var onClose: ((UUID) -> Void)?
    var onCloseAll: (() -> Void)?
    var onExtractOCR: ((NSImage) -> Void)?

    init(
        image: NSImage,
        initialAppKitOrigin: CGPoint?,
        pointSize: CGSize,
        source: PinSource? = nil,
        makeFeed: @escaping (PinSource) -> PinFeed? = PinFeeds.make,
        longPins: LongPinSystem = .live
    ) {
        self.image = image
        self.originalPointSize = pointSize
        self.source = source
        self.makeFeed = makeFeed
        self.longPins = longPins
        windowID = source?.windowID
        windowShare = source?.part
        selection = source?.part ?? .zero
        // Reaches beyond the window if the selection did
        let corner = source.map { CGPoint(x: $0.part.minX - $0.placement.minX, y: $0.part.minY - $0.placement.minY) } ?? .zero
        content = PinContent(picture: image.cgImage(forProposedRect: nil, context: nil, hints: nil), taken: CGRect(origin: corner, size: pointSize))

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
        if source != nil {
            let button = makeHoverButton(symbol: "livephoto", label: "Live", action: #selector(toggleLive))
            button.setFrameOrigin(NSPoint(x: pointSize.width - 54, y: pointSize.height - 28))
            root.addSubview(button)
            liveButton = button
        }
        grips.frame = root.bounds
        grips.autoresizingMask = [.width, .height]
        grips.alphaValue = 0
        root.addSubview(grips, positioned: .below, relativeTo: closeButton)

        root.onDoubleClick = { [weak self] in
            self?.closeSelf()
        }
        root.onHoverChanged = { [weak self] hovering in
            guard let self, !self.isPulled else { return }
            NSAnimationContext.runAnimationGroup { ctx in
                ctx.duration = 0.12
                self.closeButton.animator().alphaValue = hovering ? 1.0 : 0.0
                self.liveButton?.animator().alphaValue = hovering ? 1.0 : 0.0
                self.grips.animator().alphaValue = hovering ? 1.0 : 0.0
                if !hovering {
                    self.grips.highlighted = []
                }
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
        root.edges = { [weak self] point in
            let edges = self?.edges(at: point) ?? []
            self?.grips.highlighted = edges
            return edges
        }
        root.onPull = { [weak self] edges in
            self?.startPulling(edges)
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
            guard !isLong, !isPulled, let source, let feed = makeFeed(source) else { return }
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
        content = PinContent(picture: picture, taken: content.area)
        page = nil // It has changed since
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
        // A long picture isn't what the window shows now. Narrow pins have no room for the button; the menu has it too
        let isPossible = !isLong && source != nil
        liveButton?.isHidden = !isPossible || isPulled || originalPointSize.width < 60
        liveMenuItem?.isHidden = !isPossible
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

    // MARK: - Pulling the edges

    var isPulled: Bool {
        pull != nil
    }

    var isLong: Bool {
        longView != nil
    }

    /// What can be seen of its page.
    var part: CGRect {
        content.view
    }

    /// All that belongs to it.
    var area: CGRect {
        content.area
    }

    /// The edges at `point` that can be pulled.
    func edges(at point: NSPoint) -> PinEdges {
        isPulled ? [] : PinEdges(at: point, in: rootView.bounds)
    }

    /// Where on screen (AppKit coordinates) a part of a window is, with the window at `window` (Quartz).
    static func area(of part: CGRect, in window: CGRect) -> NSRect {
        AccessibilityHelper.quartzToAppKit(part.offsetBy(dx: window.minX, dy: window.minY))
    }

    /// Lets these edges follow the mouse until it's let go.
    func startPulling(_ edges: PinEdges) {
        guard !isPulled, !edges.isEmpty else { return }
        var wasLive = false
        pull = PinPull(edges, system: longPins, begin: { [weak self] in
            guard let self, self.content.picture != nil else { return nil }
            wasLive = self.isLive
            self.setLive(false)
            let start = self.pullStart
            self.setHover(false)
            edges.cursor.set()
            self.panel.ignoresMouseEvents = true
            // The stage shows the pin from now on, as soon as it's on screen
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.03) { [weak self] in
                guard let self, let pull = self.pull else { return }
                self.panel.alphaValue = 0
                self.yieldKeyFocus()
                pull.bringToFront()
            }
            return start
        }, onEnd: { [weak self] end in
            self?.endPulling(end, wasLive: wasLive)
        })
        opacity = panel.alphaValue
    }

    /// The pin as it is now, for pulling its edges.
    private var pullStart: PinPull.Start {
        var content = content, frame = panel.frame, zoom = currentScale, window: PinPull.Window?
        if let longView, content.isLong {
            // It may have been scrolled
            let first = content.area.minY + longView.place / max(1, content.pixelsPerPoint)
            content.view.origin.y = min(max(first.rounded(), content.area.minY), content.area.maxY - content.view.height)
        }
        if let id = windowID, let place = longPins.window(id)?.frame {
            // A little beside its place counts, too, and so does a little zoom: that happens by accident
            let area = Self.area(of: content.area, in: place), isHardlyZoomed = abs(currentScale - 1) < 0.05
            let isBelow = page?.status.hasMoved != true && isHardlyZoomed && abs(frame.midX - area.midX) < 16 && abs(frame.midY - area.midY) < 16
            if isBelow {
                frame = area
                zoom = 1
            }
            window = PinPull.Window(id: id, frame: place, isBelow: isBelow, selection: selection)
        }
        return PinPull.Start(frame: frame, zoom: zoom, content: content, window: window, page: page,
                             opacity: panel.alphaValue, border: rootView.layer?.borderColor)
    }

    private func endPulling(_ end: PinPull.End, wasLive: Bool) {
        pull = nil
        switch end {
        case .click:
            panel.alphaValue = opacity
            panel.ignoresMouseEvents = false
            updateLiveControls()
            if wasLive {
                setLive(true)
            }
            panel.makeKey()
        case .pulled(let new, let frame, let page):
            let before = content
            let scale = abs(frame.width - new.view.width) < 0.5 ? 1 : frame.width / new.view.width
            if let page {
                self.page = page
                windowShare = page.source.part
            }
            content = new
            currentScale = scale
            originalPointSize = new.view.size
            // What has been scrolled isn't where it was in the window
            source = self.page?.status.hasMoved == true ? nil : window(for: new.area)
            panel.setFrame(scale == 1 ? frame : frame.integral, display: true)
            showContent()
            panel.alphaValue = opacity
            panel.ignoresMouseEvents = false
            // The mouse may have left the pin meanwhile, or come back
            setHover(NSMouseInRect(NSEvent.mouseLocation, panel.frame, false))
            updateLiveControls()
            panel.invalidateShadow()
            Log.pins.notice("""
                Pin pulled: \(Int(before.view.width))×\(Int(before.view.height)) → \(Int(new.view.width))×\(Int(new.view.height)) points, \
                \(Int(new.area.height)) in all, \(page == nil ? "cut" : "captured", privacy: .public), \(self.pixelsWide)×\(self.pixelsHigh) px
                """)
            if wasLive {
                setLive(true)
            }
        }
    }

    /// The window's share of an area, if the window still shows it where it was.
    private func window(for area: CGRect) -> PinSource? {
        guard let windowShare, case let shown = windowShare.intersection(area), shown.width > 0, shown.height > 0, let windowID else { return nil }
        return PinSource(windowID: windowID, part: shown, placement: shown.offsetBy(dx: -area.minX, dy: -area.minY))
    }

    private func setHover(_ isHovering: Bool) {
        for view in [closeButton, liveButton, grips] as [NSView?] {
            view?.alphaValue = isHovering ? 1 : 0
        }
        if !isHovering {
            grips.highlighted = []
        }
    }

    private var pixelsWide: Int { image.representations.first?.pixelsWide ?? 0 }
    private var pixelsHigh: Int { image.representations.first?.pixelsHigh ?? 0 }

    /// Shows what belongs to the pin of the last picture that was taken.
    private func showContent() {
        guard let picture = content.cut(content.area) else { return }
        longView?.removeFromSuperview()
        longView = nil
        if content.isLong {
            let view = LongPictureView(frame: rootView.bounds, picture: picture, onModifiedScroll: { [weak self] in
                self?.handleScroll($0)
            })
            view.autoresizingMask = [.width, .height]
            view.place = (content.view.minY - content.area.minY) * content.pixelsPerPoint
            rootView.addSubview(view, positioned: .below, relativeTo: grips)
            longView = view
        }
        let rep = NSBitmapImageRep(cgImage: picture)
        rep.size = content.area.size
        let new = NSImage(size: rep.size)
        new.addRepresentation(rep)
        image = new
    }

    @objc func closeSelf() {
        pull?.cancel()
        pull = nil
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
        guard !isLong else {
            copyLongImage()
            return
        }
        let rep = (image.representations.first as? NSBitmapImageRep)
            ?? image.tiffRepresentation.flatMap { NSBitmapImageRep(data: $0) }
        guard let rep, let png = rep.representation(using: .png, properties: [:]) else { return }
        pasteboard.clearContents()
        pasteboard.setData(png, forType: .png)
        if let picture = rep.cgImage {
            Log.pins.notice("Pin copied\(self.isLive ? " (live)" : "", privacy: .public): \(WindowPicture.summary(of: picture), privacy: .public)")
        }
        HUDToast.show("✓ Pin copied to clipboard")
        yieldKeyFocus()
    }

    /// Encoding a long picture can take a second, too long for the main thread.
    private func copyLongImage() {
        guard let picture = (image.representations.first as? NSBitmapImageRep)?.cgImage else { return }
        let size = image.size
        let copying = HUDToast.begin("Copying…")
        DispatchQueue.global(qos: .userInitiated).async { [pasteboard] in
            let rep = NSBitmapImageRep(cgImage: picture)
            rep.size = size
            let png = rep.representation(using: .png, properties: [:])
            DispatchQueue.main.async {
                guard let png else {
                    copying.end(with: "Couldn't copy the pin")
                    return
                }
                pasteboard.clearContents()
                pasteboard.setData(png, forType: .png)
                Log.pins.notice("Pin copied (long): \(picture.width)×\(picture.height) px, \(png.count) bytes")
                copying.end(with: "✓ Pin copied to clipboard")
            }
        }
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
