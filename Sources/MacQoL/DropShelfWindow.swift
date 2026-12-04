import Cocoa
import UniformTypeIdentifiers

struct ShelfItem: Identifiable {
    let id = UUID()
    let url: URL
    let displayName: String
    let icon: NSImage
    let isTemporary: Bool
}

private final class ShelfDropReceivingView: NSVisualEffectView {
    var onDropPasteboard: ((NSPasteboard) -> Bool)?
    var isDragInside = false {
        didSet { needsDisplay = true }
    }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        registerForDraggedTypes([.fileURL, .png, .tiff, .URL, .string])
    }

    required init?(coder: NSCoder) {
        super.init(coder: coder)
        registerForDraggedTypes([.fileURL, .png, .tiff, .URL, .string])
    }

    override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation {
        isDragInside = true
        return .copy
    }

    override func draggingExited(_ sender: NSDraggingInfo?) {
        isDragInside = false
    }

    override func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
        isDragInside = false
        return onDropPasteboard?(sender.draggingPasteboard) ?? false
    }

    override func draw(_ dirtyRect: NSRect) {
        super.draw(dirtyRect)
        guard isDragInside else { return }
        let inset = bounds.insetBy(dx: 5, dy: 5)
        let path = NSBezierPath(roundedRect: inset, xRadius: 10, yRadius: 10)
        path.lineWidth = 2
        NSColor.controlAccentColor.setStroke()
        path.stroke()
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        effectiveAppearance.performAsCurrentDrawingAppearance {
            layer?.borderColor = NSColor.separatorColor.cgColor
        }
    }
}

private final class DraggablePillView: NSView, NSDraggingSource {
    var itemsProvider: (() -> [ShelfItem])?
    var onDragCompleted: ((Bool) -> Void)?
    let label = NSTextField(labelWithString: "")

    override var wantsUpdateLayer: Bool { true }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        layer?.cornerRadius = 8

        label.font = .systemFont(ofSize: 12, weight: .semibold)
        label.textColor = .white
        label.alignment = .center
        label.frame = NSRect(x: 8, y: 6, width: frameRect.width - 16, height: 16)
        label.autoresizingMask = [.width]
        addSubview(label)
    }

    override func updateLayer() {
        layer?.backgroundColor = NSColor.controlAccentColor.cgColor
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    func draggingSession(_ session: NSDraggingSession, sourceOperationMaskFor context: NSDraggingContext) -> NSDragOperation {
        .copy
    }

    func draggingSession(_ session: NSDraggingSession, endedAt screenPoint: NSPoint, operation: NSDragOperation) {
        onDragCompleted?(operation != [])
    }

    override func mouseDown(with event: NSEvent) {
        guard let items = itemsProvider?(), !items.isEmpty else { return }
        let draggingItems: [NSDraggingItem] = items.enumerated().map { idx, shelfItem in
            let item = NSDraggingItem(pasteboardWriter: shelfItem.url as NSURL)
            let icon = shelfItem.icon
            let offset = CGFloat(min(idx, 4)) * 4
            item.setDraggingFrame(NSRect(x: offset, y: offset, width: 32, height: 32), contents: icon)
            return item
        }
        beginDraggingSession(with: draggingItems, event: event, source: self)
    }
}

/// Floating Dropover/Yoink-style temporary file/image/text shelf (⌃⌥D or shake mouse while dragging).
final class DropShelfWindow: NSObject, NSTableViewDataSource, NSTableViewDelegate, NSDraggingSource {
    static let shared = DropShelfWindow()

    private var panel: NSPanel!
    private var rootView: ShelfDropReceivingView!
    private var headerLabel: NSTextField!
    private var lockButton: NSButton!
    private var dragAllPill: DraggablePillView!
    private var scrollView: NSScrollView!
    private var tableView: NSTableView!
    private var emptyHintLabel: NSTextField!

    private var items: [ShelfItem] = []
    private var keepItemsAfterDragOut = false
    private var draggedOutIDs: Set<UUID> = []
    private var pendingTempCleanupURLs: Set<URL> = []

    private override init() {
        super.init()
        buildPanel()
    }

    var isVisible: Bool {
        panel.isVisible
    }

    func toggle() {
        if panel.isVisible {
            close()
        } else {
            showNearCursor()
        }
    }

    func summonFromShake(atQuartzPoint quartzPt: CGPoint) {
        guard !panel.isVisible else { return }
        let appKitPt = AccessibilityHelper.quartzToAppKit(quartzPt)
        show(centeredNear: appKitPt)
    }

    func showNearCursor() {
        show(centeredNear: NSEvent.mouseLocation)
    }

    private func show(centeredNear pt: NSPoint) {
        let screen = NSScreen.screens.first(where: { NSMouseInRect(pt, $0.frame, false) }) ?? NSScreen.main
        let w = panel.frame.width
        let h = panel.frame.height
        var origin = NSPoint(x: round(pt.x - w / 2), y: round(pt.y - h / 2))
        if let v = screen?.visibleFrame {
            origin.x = max(v.minX + 12, min(v.maxX - w - 12, origin.x))
            origin.y = max(v.minY + 12, min(v.maxY - h - 12, origin.y))
        }
        panel.setFrameOrigin(origin)
        panel.orderFrontRegardless()
        refreshUI()
    }

    @objc func close() {
        panel.orderOut(nil)
    }

    func cleanupTemporaryFiles() {
        for item in items where item.isTemporary {
            try? FileManager.default.removeItem(at: item.url)
        }
        items.removeAll()
        for url in pendingTempCleanupURLs {
            try? FileManager.default.removeItem(at: url)
        }
        pendingTempCleanupURLs.removeAll()
        if let dir = tempDirectory {
            try? FileManager.default.removeItem(at: dir)
        }
    }

    /// Receiving apps (browsers, Slack, Mail) often read dropped file URLs asynchronously
    /// shortly after the drag session ends, so keep temporary files alive briefly on disk.
    private func scheduleDeferredTempCleanup(for urls: [URL]) {
        guard !urls.isEmpty else { return }
        for url in urls {
            pendingTempCleanupURLs.insert(url)
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 60) { [weak self] in
            for url in urls {
                if self?.items.contains(where: { $0.url == url }) == true { continue }
                try? FileManager.default.removeItem(at: url)
                self?.pendingTempCleanupURLs.remove(url)
            }
        }
    }

    // MARK: - UI Construction

    private func buildPanel() {
        let rect = NSRect(x: 0, y: 0, width: 270, height: 240)
        panel = NSPanel(
            contentRect: rect,
            styleMask: [.nonactivatingPanel, .borderless],
            backing: .buffered,
            defer: false
        )
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        panel.level = .floating
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        panel.isMovableByWindowBackground = true

        rootView = ShelfDropReceivingView(frame: rect)
        rootView.material = .hudWindow
        rootView.blendingMode = .behindWindow
        rootView.state = .active
        rootView.wantsLayer = true
        rootView.layer?.cornerRadius = 14
        rootView.layer?.masksToBounds = true
        rootView.layer?.borderWidth = 1
        rootView.layer?.borderColor = NSColor.separatorColor.cgColor
        rootView.onDropPasteboard = { [weak self] pb in
            self?.acceptDrop(from: pb) ?? false
        }

        // Header bar
        headerLabel = NSTextField(labelWithString: "Drop Shelf")
        headerLabel.font = .systemFont(ofSize: 12, weight: .semibold)
        headerLabel.frame = NSRect(x: 12, y: rect.height - 28, width: 150, height: 16)
        rootView.addSubview(headerLabel)

        lockButton = NSButton(frame: NSRect(x: rect.width - 82, y: rect.height - 30, width: 22, height: 20))
        lockButton.isBordered = false
        lockButton.toolTip = "Keep items on shelf after dragging out"
        lockButton.target = self
        lockButton.action = #selector(toggleLock)
        rootView.addSubview(lockButton)

        let clearBtn = NSButton(frame: NSRect(x: rect.width - 56, y: rect.height - 30, width: 22, height: 20))
        clearBtn.isBordered = false
        clearBtn.image = NSImage(systemSymbolName: "trash", accessibilityDescription: "Clear Shelf")
        clearBtn.toolTip = "Clear all items"
        clearBtn.target = self
        clearBtn.action = #selector(clearShelf)
        rootView.addSubview(clearBtn)

        let closeBtn = NSButton(frame: NSRect(x: rect.width - 30, y: rect.height - 30, width: 20, height: 20))
        closeBtn.isBordered = false
        closeBtn.image = NSImage(systemSymbolName: "xmark.circle.fill", accessibilityDescription: "Close")
        closeBtn.target = self
        closeBtn.action = #selector(close)
        rootView.addSubview(closeBtn)

        // Drag All pill
        dragAllPill = DraggablePillView(frame: NSRect(x: 12, y: rect.height - 64, width: rect.width - 24, height: 28))
        dragAllPill.itemsProvider = { [weak self] in self?.items ?? [] }
        dragAllPill.onDragCompleted = { [weak self] didDrop in
            guard let self, didDrop, !self.keepItemsAfterDragOut else { return }
            let tempURLs = self.items.filter(\.isTemporary).map(\.url)
            self.items.removeAll()
            self.scheduleDeferredTempCleanup(for: tempURLs)
            self.refreshUI()
            self.close()
        }
        rootView.addSubview(dragAllPill)

        // Items Table
        scrollView = NSScrollView(frame: NSRect(x: 8, y: 10, width: rect.width - 16, height: rect.height - 80))
        scrollView.drawsBackground = false
        scrollView.hasVerticalScroller = true
        scrollView.autohidesScrollers = true

        tableView = NSTableView(frame: scrollView.bounds)
        tableView.headerView = nil
        tableView.backgroundColor = .clear
        tableView.rowHeight = 30
        tableView.style = .plain
        tableView.dataSource = self
        tableView.delegate = self
        tableView.setDraggingSourceOperationMask(.copy, forLocal: false)

        let col = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("ShelfCol"))
        col.width = scrollView.bounds.width - 8
        tableView.addTableColumn(col)
        scrollView.documentView = tableView
        rootView.addSubview(scrollView)

        // Empty state hint
        emptyHintLabel = NSTextField(labelWithString: "Drop files, images\nor text here")
        emptyHintLabel.font = .systemFont(ofSize: 13, weight: .medium)
        emptyHintLabel.textColor = .secondaryLabelColor
        emptyHintLabel.alignment = .center
        emptyHintLabel.maximumNumberOfLines = 2
        emptyHintLabel.frame = NSRect(x: 20, y: 88, width: rect.width - 40, height: 44)
        rootView.addSubview(emptyHintLabel)

        panel.contentView = rootView
        refreshUI()
    }

    private func refreshUI() {
        let count = items.count
        headerLabel.stringValue = count == 0 ? "Drop Shelf" : "Drop Shelf (\(count))"
        dragAllPill.isHidden = (count == 0)
        dragAllPill.label.stringValue = count == 1 ? "Drag Item Out" : "Drag All \(count) Items"
        scrollView.isHidden = (count == 0)
        emptyHintLabel.isHidden = (count > 0)

        let lockSym = keepItemsAfterDragOut ? "lock.fill" : "lock.open"
        lockButton.image = NSImage(systemSymbolName: lockSym, accessibilityDescription: "Lock")
        lockButton.contentTintColor = keepItemsAfterDragOut ? .controlAccentColor : .secondaryLabelColor

        tableView.reloadData()
    }

    // MARK: - Accepting Drops

    private var tempDirectory: URL? {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("MacQoL-Shelf", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        try? FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: dir.path)
        return dir
    }

    private func acceptDrop(from pb: NSPasteboard) -> Bool {
        var added = 0

        // 1. Real files
        if let urls = pb.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL], !urls.isEmpty {
            for url in urls {
                guard let fileURL = (url as NSURL).filePathURL else { continue }
                if items.contains(where: { !$0.isTemporary && $0.url == fileURL }) { continue }
                let icon = NSWorkspace.shared.icon(forFile: fileURL.path)
                items.append(ShelfItem(url: fileURL, displayName: fileURL.lastPathComponent, icon: icon, isTemporary: false))
                added += 1
            }
        }

        // 2. Dropped image (e.g. from browser) when no file URLs were present
        if added == 0, let image = NSImage(pasteboard: pb),
           let tiff = image.tiffRepresentation,
           let rep = NSBitmapImageRep(data: tiff),
           let png = rep.representation(using: .png, properties: [:]),
           let dir = tempDirectory {
            let displayName = "Dropped-Image-\(Int(Date().timeIntervalSince1970)).png"
            let fileURL = dir.appendingPathComponent("\(UUID().uuidString.prefix(6))-\(displayName)")
            if (try? png.write(to: fileURL, options: .atomic)) != nil {
                try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: fileURL.path)
                items.append(ShelfItem(url: fileURL, displayName: displayName, icon: image, isTemporary: true))
                added += 1
            }
        }

        // 3. Dropped text / URL snippet
        if added == 0, let str = pb.string(forType: .string), !str.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
           let dir = tempDirectory {
            let preview = str.trimmingCharacters(in: .whitespacesAndNewlines)
                .replacingOccurrences(of: "\\s+", with: " ", options: .regularExpression)
            let shortName = String(preview.prefix(24)).replacingOccurrences(of: "/", with: "-")
            let fileName = "\(shortName.isEmpty ? "Snippet" : shortName).txt"
            let fileURL = dir.appendingPathComponent("\(UUID().uuidString.prefix(6))-\(fileName)")
            if (try? Data(str.utf8).write(to: fileURL, options: .atomic)) != nil {
                try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: fileURL.path)
                let icon = NSWorkspace.shared.icon(for: .plainText)
                items.append(ShelfItem(url: fileURL, displayName: fileName, icon: icon, isTemporary: true))
                added += 1
            }
        }

        if added > 0 {
            refreshUI()
            return true
        }
        return false
    }

    // MARK: - Actions & Table Drag-Out

    @objc private func toggleLock() {
        keepItemsAfterDragOut.toggle()
        refreshUI()
    }

    @objc private func clearShelf() {
        for item in items where item.isTemporary {
            try? FileManager.default.removeItem(at: item.url)
        }
        items.removeAll()
        refreshUI()
    }

    @objc private func removeSingleRow(_ sender: NSButton) {
        let row = sender.tag
        guard items.indices.contains(row) else { return }
        let removed = items.remove(at: row)
        if removed.isTemporary {
            try? FileManager.default.removeItem(at: removed.url)
        }
        refreshUI()
    }

    func numberOfRows(in tableView: NSTableView) -> Int {
        items.count
    }

    func tableView(_ tableView: NSTableView, pasteboardWriterForRow row: Int) -> NSPasteboardWriting? {
        guard items.indices.contains(row) else { return nil }
        draggedOutIDs.insert(items[row].id)
        return items[row].url as NSURL
    }

    func draggingSession(_ session: NSDraggingSession, sourceOperationMaskFor context: NSDraggingContext) -> NSDragOperation {
        .copy
    }

    func tableView(_ tableView: NSTableView, draggingSession session: NSDraggingSession, endedAt screenPoint: NSPoint, operation: NSDragOperation) {
        defer { draggedOutIDs.removeAll() }
        guard operation != [], !keepItemsAfterDragOut else { return }
        let tempURLs = items.filter { draggedOutIDs.contains($0.id) && $0.isTemporary }.map(\.url)
        items.removeAll { draggedOutIDs.contains($0.id) }
        scheduleDeferredTempCleanup(for: tempURLs)
        refreshUI()
        if items.isEmpty {
            close()
        }
    }

    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        let item = items[row]
        let width = tableView.bounds.width
        let cell = NSView(frame: NSRect(x: 0, y: 0, width: width, height: 30))

        let img = NSImageView(frame: NSRect(x: 4, y: 5, width: 20, height: 20))
        img.image = item.icon
        img.imageScaling = .scaleProportionallyUpOrDown
        cell.addSubview(img)

        let title = NSTextField(labelWithString: item.displayName)
        title.font = .systemFont(ofSize: 12)
        title.lineBreakMode = .byTruncatingMiddle
        title.frame = NSRect(x: 28, y: 6, width: width - 54, height: 17)
        title.autoresizingMask = [.width]
        cell.addSubview(title)

        let del = NSButton(frame: NSRect(x: width - 22, y: 6, width: 18, height: 18))
        del.isBordered = false
        del.image = NSImage(systemSymbolName: "xmark", accessibilityDescription: "Remove")
        del.contentTintColor = .tertiaryLabelColor
        del.tag = row
        del.target = self
        del.action = #selector(removeSingleRow(_:))
        del.autoresizingMask = [.minXMargin]
        cell.addSubview(del)

        return cell
    }
}
