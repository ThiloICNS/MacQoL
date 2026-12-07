import Carbon.HIToolbox
import Cocoa
import UniformTypeIdentifiers

private final class NonActivatingPanel: NSPanel {
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }
}

final class ClipboardHistoryPanel: NSObject, NSTextFieldDelegate, NSTableViewDataSource, NSTableViewDelegate {
    static let shared = ClipboardHistoryPanel(manager: .shared)

    var onPasteRequested: ((_ plainTextOnly: Bool) -> Void)?

    private let manager: ClipboardManager
    private var panel: NonActivatingPanel!
    private var searchField: NSTextField!
    private var tableView: NSTableView!
    private var emptyLabel: NSTextField!

    private var filteredEntries: [ClipboardEntry] = []
    /// The app to paste into. Held strongly (NSWorkspace doesn't keep the object alive) and cleared on close.
    private var previousApp: NSRunningApplication?
    private var localKeyMonitor: Any?
    /// A ⌘1–9 press waiting for its digit to be released.
    private var pendingQuickPaste: (keyCode: UInt16, entryID: UUID)?

    init(manager: ClipboardManager) {
        self.manager = manager
        super.init()
        buildPanel()
    }

    func toggle() {
        if panel.isVisible {
            close()
        } else {
            show()
        }
    }

    func show() {
        manager.checkPasteboard()
        previousApp = NSWorkspace.shared.frontmostApplication
        refresh()

        // Position near top-center of the screen containing the mouse cursor
        let mouse = NSEvent.mouseLocation
        let screen = NSScreen.screens.first(where: { NSMouseInRect(mouse, $0.frame, false) }) ?? NSScreen.main
        if let v = screen?.visibleFrame {
            let w: CGFloat = 540
            let h: CGFloat = 400
            let x = floor(v.midX - w / 2.0)
            let y = floor(v.minY + v.height * 0.62 - h / 2.0)
            panel.setFrame(CGRect(x: x, y: max(v.minY + 24, y), width: w, height: h), display: true)
        }

        panel.makeKeyAndOrderFront(nil)
        panel.makeFirstResponder(searchField)

        installLocalKeyMonitor()
    }

    /// Clears the search and lists the history afresh.
    func refresh() {
        searchField.stringValue = ""
        reloadFilteredEntries()
    }

    func close() {
        pendingQuickPaste = nil
        previousApp = nil // a paste reads it before closing
        removeLocalKeyMonitor()
        panel.orderOut(nil)
    }

    // MARK: - UI Construction

    private func buildPanel() {
        let rect = NSRect(x: 0, y: 0, width: 540, height: 400)
        panel = NonActivatingPanel(
            contentRect: rect,
            styleMask: [.nonactivatingPanel, .borderless],
            backing: .buffered,
            defer: false
        )
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        panel.level = .popUpMenu
        panel.collectionBehavior = [.canJoinAllSpaces, .transient, .fullScreenAuxiliary]
        panel.isMovableByWindowBackground = true

        NotificationCenter.default.addObserver(
            self,
            selector: #selector(panelDidResignKey),
            name: NSWindow.didResignKeyNotification,
            object: panel
        )

        let effectView = NSVisualEffectView(frame: rect)
        effectView.material = .hudWindow
        effectView.blendingMode = .behindWindow
        effectView.state = .active
        effectView.wantsLayer = true
        effectView.layer?.cornerRadius = 14
        effectView.layer?.masksToBounds = true
        effectView.layer?.borderWidth = 1
        effectView.layer?.borderColor = NSColor.separatorColor.cgColor
        effectView.autoresizingMask = [.width, .height]

        // Search icon + field
        let iconView = NSImageView(frame: NSRect(x: 16, y: rect.height - 40, width: 18, height: 18))
        iconView.image = NSImage(systemSymbolName: "magnifyingglass", accessibilityDescription: "Search")
        iconView.contentTintColor = .secondaryLabelColor
        iconView.autoresizingMask = [.minYMargin]
        effectView.addSubview(iconView)

        searchField = NSTextField(frame: NSRect(x: 42, y: rect.height - 43, width: rect.width - 58, height: 24))
        searchField.placeholderString = "Search clipboard history…"
        searchField.isBordered = false
        searchField.drawsBackground = false
        searchField.focusRingType = .none
        searchField.font = .systemFont(ofSize: 15, weight: .regular)
        searchField.delegate = self
        searchField.autoresizingMask = [.width, .minYMargin]
        effectView.addSubview(searchField)

        let topSep = NSBox(frame: NSRect(x: 0, y: rect.height - 54, width: rect.width, height: 1))
        topSep.boxType = .separator
        topSep.autoresizingMask = [.width, .minYMargin]
        effectView.addSubview(topSep)

        // Scrollable TableView
        let scrollView = NSScrollView(frame: NSRect(x: 0, y: 28, width: rect.width, height: rect.height - 82))
        scrollView.drawsBackground = false
        scrollView.hasVerticalScroller = true
        scrollView.autohidesScrollers = true
        scrollView.autoresizingMask = [.width, .height]

        tableView = NSTableView(frame: scrollView.bounds)
        tableView.headerView = nil
        tableView.backgroundColor = .clear
        tableView.rowHeight = 44
        tableView.intercellSpacing = NSSize(width: 0, height: 2)
        tableView.style = .inset
        tableView.dataSource = self
        tableView.delegate = self
        tableView.target = self
        tableView.doubleAction = #selector(handleDoubleClick)
        // A click selects a row but leaves the keyboard with the search field, which handles ↵, ⇧↵, the
        // arrow keys and typing. Were the list to take focus, ↵ would only beep.
        tableView.refusesFirstResponder = true

        let col = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("ClipCol"))
        col.width = rect.width - 24
        tableView.addTableColumn(col)

        scrollView.documentView = tableView
        effectView.addSubview(scrollView)

        // Empty state label
        emptyLabel = NSTextField(labelWithString: "No matching clipboard items")
        emptyLabel.font = .systemFont(ofSize: 13)
        emptyLabel.textColor = .secondaryLabelColor
        emptyLabel.alignment = .center
        emptyLabel.frame = NSRect(x: 20, y: rect.height / 2 - 12, width: rect.width - 40, height: 24)
        emptyLabel.isHidden = true
        effectView.addSubview(emptyLabel)

        // Footer hint bar
        let botSep = NSBox(frame: NSRect(x: 0, y: 27, width: rect.width, height: 1))
        botSep.boxType = .separator
        botSep.autoresizingMask = [.width]
        effectView.addSubview(botSep)

        let footer = NSTextField(labelWithString: "↵ Paste   ⇧↵ Plain Text   ⌘1–9 Quick Paste   ⌘P Pin   ⌘⌫ Delete   ⎋ Close")
        footer.font = .systemFont(ofSize: 11)
        footer.textColor = .tertiaryLabelColor
        footer.lineBreakMode = .byTruncatingTail
        footer.frame = NSRect(x: 16, y: 6, width: rect.width - 32, height: 16)
        footer.autoresizingMask = [.width]
        effectView.addSubview(footer)

        panel.contentView = effectView
    }

    @objc private func panelDidResignKey() {
        close()
    }

    // MARK: - Filtering & Selection

    /// Pinned entries first (in the order they were pinned), then the rest, newest first. Selects `id` if
    /// it's still listed, else the first row.
    private func reloadFilteredEntries(selecting id: UUID? = nil) {
        pendingQuickPaste = nil
        let q = searchField.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        filteredEntries = ClipboardManager.displayOrder(manager.entries).filter { $0.matches(query: q) }
        tableView.reloadData()
        emptyLabel.isHidden = !filteredEntries.isEmpty

        guard !filteredEntries.isEmpty else { return }
        let row = id.flatMap { id in filteredEntries.firstIndex { $0.id == id } } ?? 0
        tableView.selectRowIndexes(IndexSet(integer: row), byExtendingSelection: false)
        tableView.scrollRowToVisible(row)
    }

    private func moveSelection(by delta: Int) {
        guard !filteredEntries.isEmpty else { return }
        let current = tableView.selectedRow >= 0 ? tableView.selectedRow : 0
        let next = max(0, min(filteredEntries.count - 1, current + delta))
        tableView.selectRowIndexes(IndexSet(integer: next), byExtendingSelection: false)
        tableView.scrollRowToVisible(next)
    }

    private var selectedEntry: ClipboardEntry? {
        let row = tableView.selectedRow
        guard row >= 0, row < filteredEntries.count else { return nil }
        return filteredEntries[row]
    }

    private func confirmSelection(plainTextOnly: Bool) {
        guard let entry = selectedEntry else {
            close()
            return
        }
        paste(entry, plainTextOnly: plainTextOnly)
    }

    private func paste(_ entry: ClipboardEntry, plainTextOnly: Bool) {
        let targetApp = previousApp
        close()

        if entry.kind == .files && !plainTextOnly {
            pasteFiles(entry, into: targetApp)
            return
        }
        guard manager.copyEntryToPasteboard(entry, plainTextOnly: plainTextOnly) else {
            HUDToast.show("Nothing to paste")
            return
        }
        sendPaste(to: targetApp, plainTextOnly: plainTextOnly)
    }

    /// The app that gets the paste can only open files MacQoL may open itself. In Desktop, Documents and
    /// Downloads that takes the user's permission, which macOS asks for the first time MacQoL opens a file
    /// there; the question waits for an answer, so the files are opened off the main thread. Files that
    /// can't be opened (moved, deleted, or permission refused) are left out.
    private func pasteFiles(_ entry: ClipboardEntry, into targetApp: NSRunningApplication?) {
        let paths = entry.filePaths ?? []
        let started = CFAbsoluteTimeGetCurrent()
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            let access = paths.map { ($0, Self.access(toFileAt: $0)) }
            let usable = access.filter { $0.1 != .unavailable }.map(\.0)
            let cloudOnly = access.filter { $0.1 == .cloudOnly }.count
            let waited = CFAbsoluteTimeGetCurrent() - started
            DispatchQueue.main.async {
                guard let self else { return }
                Log.clipboard.notice("History paste: \(usable.count - cloudOnly) of \(paths.count) file(s) could be opened, \(cloudOnly) cloud-only (not opened), checked in \(Int(waited * 1000)) ms")
                guard !usable.isEmpty,
                      self.manager.copyEntryToPasteboard(entry, plainTextOnly: false, onlyFiles: usable) else {
                    HUDToast.show("Can't open those files. Moved or deleted? Or allow MacQoL under Privacy & Security → Files & Folders")
                    return
                }
                // After a permission question focus may be anywhere by now; and cloud-only files weren't opened,
                // so MacQoL's own paste may not reach them (pressing ⌘V does): don't paste blindly
                guard waited < 0.4, cloudOnly == 0 else {
                    HUDToast.show("✓ Copied — press ⌘V to paste")
                    return
                }
                self.sendPaste(to: targetApp, plainTextOnly: false)
            }
        }
    }

    enum FileAccess: Equatable {
        case openable
        /// Kept only in the cloud (iCloud Drive with "Optimize Mac Storage", OneDrive, Google Drive): not opened.
        case cloudOnly
        case unavailable
    }

    /// Whether MacQoL may hand the file over. Its flags are read first, which doesn't open it: opening a file
    /// that's only in the cloud may make macOS download all of it before the paste can go on.
    static func access(toFileAt path: String) -> FileAccess {
        var info = stat()
        if lstat(path, &info) == 0, info.st_flags & UInt32(SF_DATALESS) != 0 {
            return .cloudOnly
        }
        return canOpen(path) ? .openable : .unavailable
    }

    private static func canOpen(_ path: String) -> Bool {
        let fd = Darwin.open(path, O_RDONLY | O_NONBLOCK)
        guard fd >= 0 else { return false }
        Darwin.close(fd)
        return true
    }

    private func sendPaste(to targetApp: NSRunningApplication?, plainTextOnly: Bool) {
        targetApp?.activate()

        guard AccessibilityHelper.isTrusted else {
            HUDToast.show("✓ Copied — press ⌘V to paste")
            return
        }

        DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) { [weak self] in
            self?.onPasteRequested?(plainTextOnly)
        }
    }

    private func deleteSelected() {
        let row = tableView.selectedRow
        guard let entry = selectedEntry else { return }
        manager.remove(id: entry.id)
        reloadFilteredEntries()
        if !filteredEntries.isEmpty {
            let nextRow = min(row, filteredEntries.count - 1)
            tableView.selectRowIndexes(IndexSet(integer: nextRow), byExtendingSelection: false)
        }
    }

    private func togglePinSelected() {
        guard let entry = selectedEntry else { return }
        manager.togglePin(id: entry.id)
        // The entry moves; keep it selected, so ↵ pastes the same one
        reloadFilteredEntries(selecting: entry.id)
    }

    @objc private func handleDoubleClick() {
        let shift = NSEvent.modifierFlags.contains(.shift)
        confirmSelection(plainTextOnly: shift)
    }

    // MARK: - Keyboard Handling

    /// The row (0–8) that ⌘1–⌘9 pastes, from the top row of digits or the numeric keypad; nil for any other
    /// key or modifiers. Caps Lock and the keypad's own flag don't count.
    static func quickPasteIndex(keyCode: UInt16, modifiers: NSEvent.ModifierFlags) -> Int? {
        guard modifiers.intersection([.command, .shift, .option, .control]) == .command else { return nil }
        let topRow = [kVK_ANSI_1, kVK_ANSI_2, kVK_ANSI_3, kVK_ANSI_4, kVK_ANSI_5, kVK_ANSI_6, kVK_ANSI_7, kVK_ANSI_8, kVK_ANSI_9]
        let keypad = [kVK_ANSI_Keypad1, kVK_ANSI_Keypad2, kVK_ANSI_Keypad3, kVK_ANSI_Keypad4, kVK_ANSI_Keypad5,
                      kVK_ANSI_Keypad6, kVK_ANSI_Keypad7, kVK_ANSI_Keypad8, kVK_ANSI_Keypad9]
        let code = Int(keyCode)
        return topRow.firstIndex(of: code) ?? keypad.firstIndex(of: code)
    }

    private func installLocalKeyMonitor() {
        removeLocalKeyMonitor()
        localKeyMonitor = NSEvent.addLocalMonitorForEvents(matching: [.keyDown, .keyUp, .flagsChanged]) { [weak self] event in
            guard let self, self.panel.isVisible else { return event }
            return self.handleKey(event) ? nil : event
        }
    }

    /// Returns true if the event was handled here.
    private func handleKey(_ event: NSEvent) -> Bool {
        // ⌘1–9 paste once the digit is released, so a held digit can't repeat into the app that gets the
        // paste (as ⌘1, a tab switch in browsers)
        if event.type == .keyUp {
            guard let pending = pendingQuickPaste, pending.keyCode == event.keyCode else { return false }
            finishQuickPaste()
            return true
        }
        if event.type == .flagsChanged {
            // AppKit may hold back a key-up while ⌘ is down. So also paste when ⌘ is released and the digit
            // is already up; if it's still down, its key-up (now without ⌘) finishes the paste.
            if let pending = pendingQuickPaste, !event.modifierFlags.contains(.command),
               !CGEventSource.keyState(.hidSystemState, key: CGKeyCode(pending.keyCode)) {
                finishQuickPaste()
            }
            return false
        }

        if !event.isARepeat {
            pendingQuickPaste = nil
        }

        if let index = Self.quickPasteIndex(keyCode: event.keyCode, modifiers: event.modifierFlags) {
            if !event.isARepeat, index < filteredEntries.count {
                pendingQuickPaste = (event.keyCode, filteredEntries[index].id)
                tableView.selectRowIndexes(IndexSet(integer: index), byExtendingSelection: false)
                tableView.scrollRowToVisible(index)
            }
            return true
        }

        let mods = event.modifierFlags.intersection([.command, .shift, .option, .control])
        // ⌘P -> Pin / unpin
        if mods == .command && (event.characters?.lowercased() == "p" || event.charactersIgnoringModifiers?.lowercased() == "p") {
            togglePinSelected()
            return true
        }
        // ⌘⌫ -> Delete item
        if mods == .command && event.keyCode == UInt16(kVK_Delete) {
            deleteSelected()
            return true
        }
        // ⇧↵ -> Paste plain text
        if mods == .shift && (event.keyCode == UInt16(kVK_Return) || event.keyCode == UInt16(kVK_ANSI_KeypadEnter)) {
            confirmSelection(plainTextOnly: true)
            return true
        }
        // Esc -> Close
        if event.keyCode == UInt16(kVK_Escape) {
            close()
            return true
        }
        return false
    }

    private func finishQuickPaste() {
        guard let pending = pendingQuickPaste else { return }
        pendingQuickPaste = nil
        if let entry = filteredEntries.first(where: { $0.id == pending.entryID }) {
            paste(entry, plainTextOnly: false)
        }
    }

    private func removeLocalKeyMonitor() {
        if let monitor = localKeyMonitor {
            NSEvent.removeMonitor(monitor)
            localKeyMonitor = nil
        }
    }

    func controlTextDidChange(_ obj: Notification) {
        reloadFilteredEntries()
    }

    func control(_ control: NSControl, textView: NSTextView, doCommandBy commandSelector: Selector) -> Bool {
        switch commandSelector {
        case #selector(NSResponder.moveDown(_:)):
            moveSelection(by: 1)
            return true
        case #selector(NSResponder.moveUp(_:)):
            moveSelection(by: -1)
            return true
        case #selector(NSResponder.insertNewline(_:)):
            let shift = NSEvent.modifierFlags.contains(.shift)
            confirmSelection(plainTextOnly: shift)
            return true
        case #selector(NSResponder.cancelOperation(_:)):
            close()
            return true
        default:
            return false
        }
    }

    // MARK: - NSTableView DataSource & Delegate

    func numberOfRows(in tableView: NSTableView) -> Int {
        filteredEntries.count
    }

    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        let entry = filteredEntries[row]
        let cellID = NSUserInterfaceItemIdentifier("ClipRowCell")
        let width = tableView.bounds.width
        let container = NSView(frame: NSRect(x: 0, y: 0, width: width, height: 44))
        container.identifier = cellID

        // Thumbnail, file icon or SF Symbol icon
        let thumbView = NSImageView(frame: NSRect(x: 8, y: 8, width: 28, height: 28))
        thumbView.imageScaling = .scaleProportionallyUpOrDown
        switch entry.kind {
        case .image:
            if let data = entry.imagePNGData, let img = NSImage(data: data) {
                thumbView.image = img
                thumbView.wantsLayer = true
                thumbView.layer?.cornerRadius = 4
                thumbView.layer?.masksToBounds = true
            }
        case .files:
            thumbView.image = Self.icon(forFileAt: entry.filePaths?.first ?? "")
        case .text:
            thumbView.image = NSImage(systemSymbolName: "doc.on.clipboard", accessibilityDescription: nil)
            thumbView.contentTintColor = .secondaryLabelColor
        }
        container.addSubview(thumbView)

        // Right-hand side: ⌘1–⌘9 for the first nine rows, and a pin for pinned entries
        var trailing = width - 12
        if row < 9 {
            let hint = NSTextField(labelWithString: "⌘\(row + 1)")
            hint.font = .monospacedDigitSystemFont(ofSize: 11, weight: .medium)
            hint.textColor = .tertiaryLabelColor
            hint.alignment = .right
            hint.frame = NSRect(x: trailing - 30, y: 14, width: 30, height: 16)
            hint.autoresizingMask = [.minXMargin]
            container.addSubview(hint)
            trailing -= 34
        }
        if entry.isPinned {
            let pin = NSImageView(frame: NSRect(x: trailing - 14, y: 15, width: 14, height: 14))
            pin.image = NSImage(systemSymbolName: "pin.fill", accessibilityDescription: "Pinned")
            pin.contentTintColor = .secondaryLabelColor
            pin.autoresizingMask = [.minXMargin]
            container.addSubview(pin)
            trailing -= 18
        }

        // Main preview text
        let titleLabel = NSTextField(labelWithString: entry.displayTitle)
        titleLabel.font = .systemFont(ofSize: 13, weight: .medium)
        titleLabel.lineBreakMode = .byTruncatingTail
        titleLabel.frame = NSRect(x: 44, y: 21, width: trailing - 48, height: 18)
        titleLabel.autoresizingMask = [.width]
        container.addSubview(titleLabel)

        // Subtitle (source app + relative time, and whether it keeps formatting)
        let rel = RelativeDateTimeFormatter()
        rel.unitsStyle = .abbreviated
        let timeStr = rel.localizedString(for: entry.timestamp, relativeTo: Date())
        let meta = [entry.sourceApp, timeStr, entry.hasFormatting ? "Formatted" : nil].compactMap { $0 }.joined(separator: " · ")

        let subLabel = NSTextField(labelWithString: meta)
        subLabel.font = .systemFont(ofSize: 11)
        subLabel.textColor = .secondaryLabelColor
        subLabel.lineBreakMode = .byTruncatingTail
        subLabel.frame = NSRect(x: 44, y: 4, width: trailing - 48, height: 15)
        subLabel.autoresizingMask = [.width]
        container.addSubview(subLabel)

        return container
    }

    /// A file's icon by its extension (trailing "/" marks directories), so drawing rows never touches the disk.
    private static func icon(forFileAt path: String) -> NSImage {
        if path.hasSuffix("/") {
            let trimmed = String(path.dropLast())
            let ext = (trimmed as NSString).pathExtension
            if !ext.isEmpty, let type = UTType(filenameExtension: ext), type.conforms(to: .package) {
                return NSWorkspace.shared.icon(for: type)
            }
            return NSWorkspace.shared.icon(for: .folder)
        }
        let ext = (path as NSString).pathExtension
        let type = ext.isEmpty ? UTType.data : (UTType(filenameExtension: ext) ?? .data)
        return NSWorkspace.shared.icon(for: type)
    }
}
