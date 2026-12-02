import Cocoa

private final class NonActivatingPanel: NSPanel {
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }
}

final class ClipboardHistoryPanel: NSObject, NSTextFieldDelegate, NSTableViewDataSource, NSTableViewDelegate {
    static let shared = ClipboardHistoryPanel()

    var onPasteRequested: ((_ plainTextOnly: Bool) -> Void)?

    private var panel: NonActivatingPanel!
    private var searchField: NSTextField!
    private var tableView: NSTableView!
    private var emptyLabel: NSTextField!

    private var filteredEntries: [ClipboardEntry] = []
    private weak var previousApp: NSRunningApplication?
    private var localKeyMonitor: Any?

    private override init() {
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
        previousApp = NSWorkspace.shared.frontmostApplication
        searchField.stringValue = ""
        reloadFilteredEntries()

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

    func close() {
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

        let footer = NSTextField(labelWithString: "↵ Paste   ⇧↵ Plain Text   ⌘⌫ Delete   ⎋ Close")
        footer.font = .systemFont(ofSize: 11)
        footer.textColor = .tertiaryLabelColor
        footer.frame = NSRect(x: 16, y: 6, width: rect.width - 32, height: 16)
        footer.autoresizingMask = [.width]
        effectView.addSubview(footer)

        panel.contentView = effectView
    }

    @objc private func panelDidResignKey() {
        close()
    }

    // MARK: - Filtering & Selection

    private func reloadFilteredEntries() {
        let q = searchField.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        filteredEntries = ClipboardManager.shared.entries.filter { $0.matches(query: q) }
        tableView.reloadData()
        emptyLabel.isHidden = !filteredEntries.isEmpty

        if !filteredEntries.isEmpty {
            tableView.selectRowIndexes(IndexSet(integer: 0), byExtendingSelection: false)
            tableView.scrollRowToVisible(0)
        }
    }

    private func moveSelection(by delta: Int) {
        guard !filteredEntries.isEmpty else { return }
        let current = tableView.selectedRow >= 0 ? tableView.selectedRow : 0
        let next = max(0, min(filteredEntries.count - 1, current + delta))
        tableView.selectRowIndexes(IndexSet(integer: next), byExtendingSelection: false)
        tableView.scrollRowToVisible(next)
    }

    private func confirmSelection(plainTextOnly: Bool) {
        let row = tableView.selectedRow
        guard row >= 0, row < filteredEntries.count else {
            close()
            return
        }
        let entry = filteredEntries[row]
        let targetApp = previousApp
        close()

        ClipboardManager.shared.copyEntryToPasteboard(entry, plainTextOnly: plainTextOnly)
        targetApp?.activate()

        DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) { [weak self] in
            self?.onPasteRequested?(plainTextOnly)
        }
    }

    private func deleteSelected() {
        let row = tableView.selectedRow
        guard row >= 0, row < filteredEntries.count else { return }
        let entry = filteredEntries[row]
        ClipboardManager.shared.remove(id: entry.id)
        reloadFilteredEntries()
        if !filteredEntries.isEmpty {
            let nextRow = min(row, filteredEntries.count - 1)
            tableView.selectRowIndexes(IndexSet(integer: nextRow), byExtendingSelection: false)
        }
    }

    @objc private func handleDoubleClick() {
        let shift = NSEvent.modifierFlags.contains(.shift)
        confirmSelection(plainTextOnly: shift)
    }

    // MARK: - Keyboard Handling

    private func installLocalKeyMonitor() {
        removeLocalKeyMonitor()
        localKeyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            guard let self, self.panel.isVisible else { return event }
            let mods = event.modifierFlags.intersection(.deviceIndependentFlagsMask)

            // ⌘⌫ -> Delete item
            if mods == .command && event.keyCode == 51 {
                self.deleteSelected()
                return nil
            }
            // ⇧↵ -> Paste plain text
            if mods == .shift && (event.keyCode == 36 || event.keyCode == 76) {
                self.confirmSelection(plainTextOnly: true)
                return nil
            }
            // Esc -> Close
            if event.keyCode == 53 {
                self.close()
                return nil
            }
            return event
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
        let container = NSView(frame: NSRect(x: 0, y: 0, width: tableView.bounds.width, height: 44))
        container.identifier = cellID

        // Thumbnail or SF Symbol icon
        let thumbView = NSImageView(frame: NSRect(x: 8, y: 8, width: 28, height: 28))
        thumbView.imageScaling = .scaleProportionallyUpOrDown
        if entry.kind == .image, let data = entry.imagePNGData, let img = NSImage(data: data) {
            thumbView.image = img
            thumbView.wantsLayer = true
            thumbView.layer?.cornerRadius = 4
            thumbView.layer?.masksToBounds = true
        } else {
            thumbView.image = NSImage(systemSymbolName: "doc.on.clipboard", accessibilityDescription: nil)
            thumbView.contentTintColor = .secondaryLabelColor
        }
        container.addSubview(thumbView)

        // Main preview text
        let titleLabel = NSTextField(labelWithString: entry.displayTitle)
        titleLabel.font = .systemFont(ofSize: 13, weight: .medium)
        titleLabel.lineBreakMode = .byTruncatingTail
        titleLabel.frame = NSRect(x: 44, y: 21, width: tableView.bounds.width - 64, height: 18)
        titleLabel.autoresizingMask = [.width]
        container.addSubview(titleLabel)

        // Subtitle (source app + relative time)
        let rel = RelativeDateTimeFormatter()
        rel.unitsStyle = .abbreviated
        let timeStr = rel.localizedString(for: entry.timestamp, relativeTo: Date())
        let meta = [entry.sourceApp, timeStr].compactMap { $0 }.joined(separator: " · ")

        let subLabel = NSTextField(labelWithString: meta)
        subLabel.font = .systemFont(ofSize: 11)
        subLabel.textColor = .secondaryLabelColor
        subLabel.lineBreakMode = .byTruncatingTail
        subLabel.frame = NSRect(x: 44, y: 4, width: tableView.bounds.width - 64, height: 15)
        subLabel.autoresizingMask = [.width]
        container.addSubview(subLabel)

        return container
    }
}
