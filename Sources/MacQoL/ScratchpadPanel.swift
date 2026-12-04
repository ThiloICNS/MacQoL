import Cocoa

private final class ScratchpadWindow: NSPanel {
    var onEscapeOrCloseShortcut: (() -> Void)?

    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        let mods = event.modifierFlags.intersection([.command, .option, .control, .shift])
        if mods == .command, event.charactersIgnoringModifiers?.lowercased() == "w" {
            onEscapeOrCloseShortcut?()
            return true
        }
        return super.performKeyEquivalent(with: event)
    }

    override func cancelOperation(_ sender: Any?) {
        onEscapeOrCloseShortcut?()
    }
}

/// Persistent 3-page floating scratchpad (⌃⌥N) stored privately in Application Support.
final class ScratchpadPanel: NSObject, NSTextViewDelegate, NSWindowDelegate {
    static let shared = ScratchpadPanel()

    private struct State: Codable {
        var pages: [String]
        var selectedIndex: Int
        var isFloating: Bool
    }

    private var panel: ScratchpadWindow!
    private var textView: NSTextView!
    private var countLabel: NSTextField!
    private var pinButton: NSButton!
    private var tabButtons: [NSButton] = []

    private var state = State(pages: ["", "", ""], selectedIndex: 0, isFloating: true)
    private var saveWorkItem: DispatchWorkItem?
    private let workQueue = DispatchQueue(label: "com.local.MacQoL.scratchpad", qos: .utility)
    private weak var appToReactivate: NSRunningApplication?
    private var localKeyMonitor: Any?
    private var resignObserver: NSObjectProtocol?
    private var isHiding = false

    private let tabColors: [NSColor] = [.systemBlue, .systemIndigo, .systemOrange]

    private override init() {
        super.init()
        loadState()
        buildPanel()
        resignObserver = NotificationCenter.default.addObserver(
            forName: NSApplication.didResignActiveNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            self?.appToReactivate = nil
        }
    }

    func toggle() {
        if panel.isVisible && panel.isKeyWindow {
            hide()
        } else {
            show()
        }
    }

    func show() {
        if !NSApp.isActive {
            appToReactivate = NSWorkspace.shared.frontmostApplication
        }
        if !panel.isVisible {
            positionIfFirstOpen()
        }
        NSApp.activate(ignoringOtherApps: true)
        panel.makeKeyAndOrderFront(nil)
        panel.orderFrontRegardless()
        panel.makeFirstResponder(textView)
        installKeyMonitor()
    }

    func hide() {
        guard !isHiding else { return }
        isHiding = true
        defer { isHiding = false }
        removeKeyMonitor()
        flushPendingWrites()
        let wasActive = NSApp.isActive
        let previousApp = appToReactivate
        appToReactivate = nil
        if panel.isVisible {
            panel.orderOut(nil)
        }
        if wasActive, let app = previousApp, app != NSRunningApplication.current {
            app.activate()
        }
    }

    func flushPendingWrites() {
        if saveWorkItem != nil {
            persistNow()
        }
        workQueue.sync {}
    }

    // MARK: - UI Construction

    private func buildPanel() {
        let rect = NSRect(x: 0, y: 0, width: 380, height: 300)
        panel = ScratchpadWindow(
            contentRect: rect,
            styleMask: [.titled, .closable, .resizable, .fullSizeContentView, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        panel.title = "Scratchpad"
        panel.titleVisibility = .hidden
        panel.titlebarAppearsTransparent = true
        panel.isReleasedWhenClosed = false
        panel.minSize = NSSize(width: 260, height: 200)
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        panel.delegate = self
        panel.setFrameAutosaveName("MacQoLScratchpadWindow")
        panel.onEscapeOrCloseShortcut = { [weak self] in
            self?.hide()
        }
        applyWindowLevel()

        let effect = NSVisualEffectView(frame: rect)
        effect.material = .popover
        effect.blendingMode = .behindWindow
        effect.state = .active
        effect.autoresizingMask = [.width, .height]

        // Header controls (right of traffic lights)
        let headerY = rect.height - 32
        for idx in 0..<3 {
            let btn = NSButton(frame: NSRect(x: 82 + CGFloat(idx) * 56, y: headerY, width: 50, height: 22))
            btn.bezelStyle = .recessed
            btn.isBordered = true
            btn.title = "Note \(idx + 1)"
            btn.font = .systemFont(ofSize: 11, weight: .semibold)
            btn.tag = idx
            btn.target = self
            btn.action = #selector(selectTabButton(_:))
            btn.autoresizingMask = [.minYMargin]
            effect.addSubview(btn)
            tabButtons.append(btn)
        }

        let copyBtn = NSButton(frame: NSRect(x: rect.width - 62, y: headerY, width: 24, height: 22))
        copyBtn.isBordered = false
        copyBtn.image = NSImage(systemSymbolName: "doc.on.doc", accessibilityDescription: "Copy Note")
        copyBtn.toolTip = "Copy current note"
        copyBtn.target = self
        copyBtn.action = #selector(copyCurrentNote)
        copyBtn.autoresizingMask = [.minXMargin, .minYMargin]
        effect.addSubview(copyBtn)

        pinButton = NSButton(frame: NSRect(x: rect.width - 34, y: headerY, width: 24, height: 22))
        pinButton.isBordered = false
        pinButton.toolTip = "Keep Scratchpad always on top"
        pinButton.target = self
        pinButton.action = #selector(toggleAlwaysOnTop)
        pinButton.autoresizingMask = [.minXMargin, .minYMargin]
        effect.addSubview(pinButton)

        let topSep = NSBox(frame: NSRect(x: 0, y: rect.height - 38, width: rect.width, height: 1))
        topSep.boxType = .separator
        topSep.autoresizingMask = [.width, .minYMargin]
        effect.addSubview(topSep)

        // Text Editor
        let scrollView = NSScrollView(frame: NSRect(x: 0, y: 24, width: rect.width, height: rect.height - 62))
        scrollView.drawsBackground = false
        scrollView.hasVerticalScroller = true
        scrollView.autohidesScrollers = true
        scrollView.autoresizingMask = [.width, .height]

        let contentSize = scrollView.contentSize
        textView = NSTextView(frame: NSRect(origin: .zero, size: contentSize))
        textView.minSize = NSSize(width: 0, height: contentSize.height)
        textView.maxSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude)
        textView.isVerticallyResizable = true
        textView.isHorizontallyResizable = false
        textView.autoresizingMask = [.width]
        textView.textContainer?.containerSize = NSSize(width: contentSize.width, height: CGFloat.greatestFiniteMagnitude)
        textView.textContainer?.widthTracksTextView = true
        textView.textContainerInset = NSSize(width: 10, height: 10)
        textView.drawsBackground = false
        textView.isRichText = false
        textView.allowsUndo = true
        textView.isAutomaticQuoteSubstitutionEnabled = false
        textView.isAutomaticDashSubstitutionEnabled = false
        textView.font = .monospacedSystemFont(ofSize: 13, weight: .regular)
        textView.textColor = .labelColor
        textView.delegate = self

        scrollView.documentView = textView
        effect.addSubview(scrollView)

        // Footer status bar
        let botSep = NSBox(frame: NSRect(x: 0, y: 23, width: rect.width, height: 1))
        botSep.boxType = .separator
        botSep.autoresizingMask = [.width]
        effect.addSubview(botSep)

        countLabel = NSTextField(labelWithString: "")
        countLabel.font = .systemFont(ofSize: 11)
        countLabel.textColor = .tertiaryLabelColor
        countLabel.frame = NSRect(x: 12, y: 4, width: rect.width - 24, height: 15)
        countLabel.autoresizingMask = [.width]
        effect.addSubview(countLabel)

        panel.contentView = effect
        refreshUIForCurrentState()
    }

    private func positionIfFirstOpen() {
        guard panel.frame.origin == .zero else { return }
        let mouse = NSEvent.mouseLocation
        let screen = NSScreen.screens.first(where: { NSMouseInRect(mouse, $0.frame, false) }) ?? NSScreen.main
        if let v = screen?.visibleFrame {
            let w = panel.frame.width
            let h = panel.frame.height
            panel.setFrameOrigin(NSPoint(x: floor(v.maxX - w - 32), y: floor(v.maxY - h - 40)))
        }
    }

    private func applyWindowLevel() {
        panel?.level = state.isFloating ? .floating : .normal
    }

    private func refreshUIForCurrentState() {
        let idx = max(0, min(2, state.selectedIndex))
        textView.string = state.pages[idx]
        for (i, btn) in tabButtons.enumerated() {
            btn.contentTintColor = (i == idx) ? tabColors[i] : .secondaryLabelColor
            btn.state = (i == idx) ? .on : .off
        }
        let symbol = state.isFloating ? "pin.fill" : "pin"
        pinButton.image = NSImage(systemSymbolName: symbol, accessibilityDescription: "Pin")
        pinButton.contentTintColor = state.isFloating ? .controlAccentColor : .secondaryLabelColor
        updateCounts()
    }

    private func updateCounts() {
        let str = textView.string
        let chars = str.count
        let words = str.split { $0.isWhitespace || $0.isNewline }.count
        countLabel.stringValue = "\(words) \(words == 1 ? "word" : "words") · \(chars) chars   (⌘1–3 switch notes · ⎋ hide)"
    }

    // MARK: - Actions & Delegates

    @objc private func selectTabButton(_ sender: NSButton) {
        switchToTab(sender.tag)
    }

    private func switchToTab(_ index: Int) {
        guard (0..<3).contains(index), index != state.selectedIndex else { return }
        state.pages[state.selectedIndex] = textView.string
        state.selectedIndex = index
        refreshUIForCurrentState()
        schedulePersist()
    }

    @objc private func copyCurrentNote() {
        let str = textView.string
        guard !str.isEmpty else {
            HUDToast.show("Scratchpad note is empty")
            return
        }
        let pb = NSPasteboard.general
        pb.clearContents()
        pb.setString(str, forType: .string)
        HUDToast.show("✓ Scratchpad note copied")
    }

    @objc private func toggleAlwaysOnTop() {
        state.isFloating.toggle()
        applyWindowLevel()
        refreshUIForCurrentState()
        schedulePersist()
    }

    func textDidChange(_ notification: Notification) {
        state.pages[state.selectedIndex] = textView.string
        updateCounts()
        schedulePersist()
    }

    func windowWillClose(_ notification: Notification) {
        hide()
    }

    private func installKeyMonitor() {
        removeKeyMonitor()
        localKeyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            guard let self, self.panel.isKeyWindow else { return event }
            let mods = event.modifierFlags.intersection([.command, .option, .control, .shift])
            if mods == .command {
                switch event.charactersIgnoringModifiers {
                case "1": self.switchToTab(0); return nil
                case "2": self.switchToTab(1); return nil
                case "3": self.switchToTab(2); return nil
                default: break
                }
            }
            return event
        }
    }

    private func removeKeyMonitor() {
        if let monitor = localKeyMonitor {
            NSEvent.removeMonitor(monitor)
            localKeyMonitor = nil
        }
    }

    // MARK: - Persistence

    private lazy var storageURL: URL? = {
        guard let appSupport = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first else {
            return nil
        }
        let dir = appSupport.appendingPathComponent("MacQoL", isDirectory: true)
        let file = dir.appendingPathComponent("scratchpad.json")
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        try? FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: dir.path)
        try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: file.path)
        return file
    }()

    private func schedulePersist() {
        saveWorkItem?.cancel()
        let work = DispatchWorkItem { [weak self] in
            self?.persistNow()
        }
        saveWorkItem = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.4, execute: work)
    }

    private func persistNow() {
        saveWorkItem?.cancel()
        saveWorkItem = nil
        guard let url = storageURL else { return }
        let snapshot = state
        workQueue.async {
            if let data = try? JSONEncoder().encode(snapshot) {
                try? data.write(to: url, options: .atomic)
                try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
            }
        }
    }

    private func loadState() {
        guard let url = storageURL,
              let data = try? Data(contentsOf: url),
              var decoded = try? JSONDecoder().decode(State.self, from: data) else {
            return
        }
        while decoded.pages.count < 3 {
            decoded.pages.append("")
        }
        decoded.selectedIndex = max(0, min(2, decoded.selectedIndex))
        state = decoded
    }
}
