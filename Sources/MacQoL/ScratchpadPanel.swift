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
    static let shared = ScratchpadPanel(storageDirectory: ScratchpadPanel.defaultStorageDirectory)

    /// Application Support/MacQoL, where `shared` keeps scratchpad.json.
    static var defaultStorageDirectory: URL? {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first?
            .appendingPathComponent("MacQoL", isDirectory: true)
    }

    static let pageCount = 3

    private struct State: Codable {
        var pages: [String]
        var selectedIndex: Int
        var isFloating: Bool

        init(pages: [String] = Array(repeating: "", count: ScratchpadPanel.pageCount),
             selectedIndex: Int = 0,
             isFloating: Bool = true) {
            self.pages = pages
            self.selectedIndex = selectedIndex
            self.isFloating = isFloating
        }

        /// The notes themselves have to decode: a file without readable `pages` is set aside, never saved over.
        /// Everything else falls back to its default, so a field added or changed later can't cost the notes.
        init(from decoder: Decoder) throws {
            let container = try decoder.container(keyedBy: CodingKeys.self)
            pages = try container.decode([String].self, forKey: .pages)
            selectedIndex = (try? container.decodeIfPresent(Int.self, forKey: .selectedIndex)) ?? 0
            isFloating = (try? container.decodeIfPresent(Bool.self, forKey: .isFloating)) ?? true
        }

        /// At least one page per tab and a tab that exists.
        func normalized() -> State {
            var copy = self
            while copy.pages.count < ScratchpadPanel.pageCount {
                copy.pages.append("")
            }
            copy.selectedIndex = max(0, min(ScratchpadPanel.pageCount - 1, copy.selectedIndex))
            return copy
        }
    }

    private let storageDirectory: URL?
    private let frameAutosaveName: String?

    private var panel: ScratchpadWindow!
    private(set) var textView: NSTextView!
    private var countLabel: NSTextField!
    private var pinButton: NSButton!
    private var tabButtons: [NSButton] = []

    private var state = State()
    /// One undo history per note: the editor is shared, so with a single history ⌘Z after switching notes
    /// replayed the other note's edits on this one.
    private let undoManagers: [UndoManager] = (0..<ScratchpadPanel.pageCount).map { _ in UndoManager() }
    private var saveWorkItem: DispatchWorkItem?
    private let workQueue = DispatchQueue(label: "com.local.MacQoL.scratchpad", qos: .utility)
    /// Set when the notes file exists but could neither be read nor moved aside: saving would replace notes
    /// that were never loaded, so nothing is saved this session.
    private var isSavingBlocked = false
    /// Said once, on the next show, when the saved notes couldn't be read.
    private var pendingLoadWarning: String?

    private let countQueue = DispatchQueue(label: "com.local.MacQoL.scratchpad.count", qos: .utility)
    private var wordCountWorkItem: DispatchWorkItem?
    private var wordCountGeneration = 0
    private var lastWordCount = 0

    /// Strong on purpose: NSWorkspace doesn't keep the instance alive, so a weak reference was already gone
    /// when the panel hid. Cleared after use and whenever MacQoL loses focus.
    private var appToReactivate: NSRunningApplication?
    private var localKeyMonitor: Any?
    private var resignObserver: NSObjectProtocol?
    private var isHiding = false

    private let tabColors: [NSColor] = [.systemBlue, .systemIndigo, .systemOrange]

    /// `storageDirectory` holds scratchpad.json (`shared` uses Application Support/MacQoL). Tests pass a
    /// temporary folder and no `frameAutosaveName`, so they never touch the real notes or window position.
    init(storageDirectory: URL?, frameAutosaveName: String? = "MacQoLScratchpadWindow") {
        self.storageDirectory = storageDirectory
        self.frameAutosaveName = frameAutosaveName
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
        // Undo and redo may not send textDidChange, so follow them here too
        for manager in undoManagers {
            NotificationCenter.default.addObserver(
                self, selector: #selector(undoManagerDidChangeText(_:)), name: .NSUndoManagerDidUndoChange, object: manager
            )
            NotificationCenter.default.addObserver(
                self, selector: #selector(undoManagerDidChangeText(_:)), name: .NSUndoManagerDidRedoChange, object: manager
            )
        }
    }

    deinit {
        if let observer = resignObserver {
            NotificationCenter.default.removeObserver(observer)
        }
        if let monitor = localKeyMonitor {
            NSEvent.removeMonitor(monitor)
        }
        saveWorkItem?.cancel()
        wordCountWorkItem?.cancel()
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
        if let warning = pendingLoadWarning {
            pendingLoadWarning = nil
            HUDToast.show(warning, duration: 4)
        }
    }

    func hide() {
        guard !isHiding else { return }
        isHiding = true
        defer { isHiding = false }
        removeKeyMonitor()
        // Queued, not waited for: only flushPendingWrites (at quit) may block on the disk
        if saveWorkItem != nil {
            persistNow()
        }
        // Hand focus back only while MacQoL still has it, so a panel closed later never pulls an old app forward
        let hasFocus = panel.isKeyWindow || NSApp.isActive
        let previousApp = appToReactivate
        appToReactivate = nil
        if panel.isVisible {
            panel.orderOut(nil)
        }
        if hasFocus, let app = previousApp, app != NSRunningApplication.current {
            app.activate()
        }
    }

    /// Saves anything pending and waits until it's on disk. Blocks the main thread: for quitting only.
    func flushPendingWrites() {
        if saveWorkItem != nil || textView.string != state.pages[state.selectedIndex] {
            persistNow()
        }
        workQueue.sync {}
    }

    // MARK: - Read-only state (tests)

    var notes: [String] { state.pages }
    var selectedNoteIndex: Int { state.selectedIndex }
    var isAlwaysOnTop: Bool { state.isFloating }
    var panelWindow: NSWindow { panel }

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
        if let frameAutosaveName {
            panel.setFrameAutosaveName(frameAutosaveName)
        }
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
        for idx in 0..<Self.pageCount {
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
        loadSelectedNoteIntoEditor()
        refreshChrome()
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

    /// Puts the selected note in the editor. Only for a note switch (or the first load): replacing the text of
    /// the note being edited would leave its undo history pointing at text that's gone.
    private func loadSelectedNoteIntoEditor() {
        textView.breakUndoCoalescing()
        textView.string = state.pages[state.selectedIndex]
        textView.breakUndoCoalescing()
        updateCounts(wordCountDelay: 0)
    }

    /// Tab buttons and pin; leaves the text alone.
    private func refreshChrome() {
        let idx = state.selectedIndex
        for (i, btn) in tabButtons.enumerated() {
            btn.contentTintColor = (i == idx) ? tabColors[i] : .secondaryLabelColor
            btn.state = (i == idx) ? .on : .off
        }
        let symbol = state.isFloating ? "pin.fill" : "pin"
        pinButton.image = NSImage(systemSymbolName: symbol, accessibilityDescription: "Pin")
        pinButton.contentTintColor = state.isFloating ? .controlAccentColor : .secondaryLabelColor
    }

    /// Characters at once (the text storage knows its length); words off the main thread once typing pauses,
    /// since counting them walks the whole note.
    private func updateCounts(wordCountDelay: TimeInterval = 0.3) {
        renderCountLabel()
        scheduleWordCount(after: wordCountDelay)
    }

    private func renderCountLabel() {
        let chars = textView.textStorage?.length ?? 0
        let words = lastWordCount
        countLabel.stringValue = "\(words) \(words == 1 ? "word" : "words") · \(chars) chars   (⌘1–3 switch notes · ⎋ hide)"
    }

    private func scheduleWordCount(after delay: TimeInterval) {
        wordCountWorkItem?.cancel()
        wordCountGeneration += 1
        let generation = wordCountGeneration
        let work = DispatchWorkItem { [weak self] in
            guard let self else { return }
            // Bridging copies the text storage's string, so the count works on a snapshot
            let text = self.textView.string
            self.countQueue.async { [weak self] in
                let words = ScratchpadPanel.countWords(in: text)
                DispatchQueue.main.async {
                    guard let self, generation == self.wordCountGeneration else { return }
                    self.lastWordCount = words
                    self.renderCountLabel()
                }
            }
        }
        wordCountWorkItem = work
        DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: work)
    }

    /// Runs of non-whitespace, as splitting on whitespace and newlines would count them, without allocating.
    static func countWords(in text: String) -> Int {
        var count = 0
        var inWord = false
        for scalar in text.unicodeScalars {
            if scalar.properties.isWhitespace {
                inWord = false
            } else if !inWord {
                inWord = true
                count += 1
            }
        }
        return count
    }

    // MARK: - Actions & Delegates

    @objc private func selectTabButton(_ sender: NSButton) {
        selectNote(sender.tag)
    }

    /// Shows note `index` (0–2). Each note keeps its own text and undo history.
    func selectNote(_ index: Int) {
        guard (0..<Self.pageCount).contains(index), index != state.selectedIndex else { return }
        state.pages[state.selectedIndex] = textView.string
        // Close the typing still open in this note's history before the next note's becomes current
        textView.breakUndoCoalescing()
        state.selectedIndex = index
        loadSelectedNoteIntoEditor()
        refreshChrome()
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
        refreshChrome()
        schedulePersist()
    }

    func textDidChange(_ notification: Notification) {
        editorTextDidChange()
    }

    @objc private func undoManagerDidChangeText(_ notification: Notification) {
        guard (notification.object as? UndoManager) === currentUndoManager else { return }
        editorTextDidChange()
    }

    private func editorTextDidChange() {
        state.pages[state.selectedIndex] = textView.string
        updateCounts()
        schedulePersist()
    }

    private var currentUndoManager: UndoManager {
        undoManagers[state.selectedIndex]
    }

    /// The editor's undo history is the selected note's.
    func undoManager(for view: NSTextView) -> UndoManager? {
        currentUndoManager
    }

    /// Edit ▸ Undo may ask the window rather than the editor: same history.
    func windowWillReturnUndoManager(_ window: NSWindow) -> UndoManager? {
        currentUndoManager
    }

    /// The user moved on (another app, or another window): forget which app to hand focus back to. As a
    /// non-activating panel, the Scratchpad can have focus while MacQoL itself never becomes active, so
    /// MacQoL losing focus isn't a signal it can rely on; without this, clicking × much later pulled that
    /// long-gone app back to the front.
    func windowDidResignKey(_ notification: Notification) {
        appToReactivate = nil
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
                case "1": self.selectNote(0); return nil
                case "2": self.selectNote(1); return nil
                case "3": self.selectNote(2); return nil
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
        guard let dir = storageDirectory else { return nil }
        let fm = FileManager.default
        try? fm.createDirectory(at: dir, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        try? fm.setAttributes([.posixPermissions: 0o700], ofItemAtPath: dir.path)
        let file = dir.appendingPathComponent("scratchpad.json")
        try? fm.setAttributes([.posixPermissions: 0o600], ofItemAtPath: file.path)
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

    /// Snapshots the notes (main thread) and writes them on the serial work queue.
    private func persistNow() {
        saveWorkItem?.cancel()
        saveWorkItem = nil
        guard let url = storageURL, !isSavingBlocked else { return }
        // Undo and redo may not send textDidChange: take the editor's text as it is now
        state.pages[state.selectedIndex] = textView.string
        let snapshot = state
        workQueue.async {
            guard let data = try? JSONEncoder().encode(snapshot) else { return }
            try? data.write(to: url, options: .atomic)
            // An atomic write replaces the file, so restrict it again after every write
            try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
        }
    }

    private func loadState() {
        guard let url = storageURL else { return }
        let data: Data
        do {
            data = try Data(contentsOf: url)
        } catch {
            // No file yet is a first run. One that exists but can't be read must not be saved over.
            if FileManager.default.fileExists(atPath: url.path) {
                setAsideUnreadableFile(at: url)
            }
            return
        }
        guard let decoded = try? JSONDecoder().decode(State.self, from: data) else {
            setAsideUnreadableFile(at: url)
            return
        }
        state = decoded.normalized()
    }

    /// Moves a notes file this version can't read out of the way rather than overwrite it with the next save.
    /// Each one gets a name of its own, so an earlier set-aside file is never replaced.
    private func setAsideUnreadableFile(at url: URL) {
        let fm = FileManager.default
        let dir = url.deletingLastPathComponent()
        let stamp = Int(Date().timeIntervalSince1970)
        var target = dir.appendingPathComponent("scratchpad.unreadable-\(stamp).json")
        var suffix = 2
        while fm.fileExists(atPath: target.path) {
            target = dir.appendingPathComponent("scratchpad.unreadable-\(stamp)-\(suffix).json")
            suffix += 1
        }
        do {
            try fm.moveItem(at: url, to: target)
            pendingLoadWarning = "Scratchpad couldn't read its notes and kept the file aside"
        } catch {
            isSavingBlocked = true
            pendingLoadWarning = "Scratchpad can't read its notes file, so it won't save"
        }
    }
}
