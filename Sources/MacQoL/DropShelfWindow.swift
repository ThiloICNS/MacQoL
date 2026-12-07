import Cocoa
import ImageIO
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

    private static let acceptedTypes: [NSPasteboard.PasteboardType] =
        [.fileURL, .URL, .string] + DropShelfWindow.imageDataTypes + DropShelfWindow.convertibleImageTypes

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        registerForDraggedTypes(Self.acceptedTypes)
    }

    required init?(coder: NSCoder) {
        super.init(coder: coder)
        registerForDraggedTypes(Self.acceptedTypes)
    }

    /// Whether the drag started on the shelf itself (a row or the Drag All pill). Dropped back here, it would
    /// add its items a second time and then count as a finished drag-out, which empties the shelf.
    private func isFromThisShelf(_ sender: NSDraggingInfo) -> Bool {
        guard let source = sender.draggingSource as? NSView else { return false }
        return source.window === window
    }

    override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation {
        guard !isFromThisShelf(sender) else { return [] }
        isDragInside = true
        return .copy
    }

    override func draggingExited(_ sender: NSDraggingInfo?) {
        isDragInside = false
    }

    override func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
        isDragInside = false
        guard !isFromThisShelf(sender) else { return false }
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
    /// The IDs of the items the drag carried, and whether another app took them.
    var onDragCompleted: ((Set<UUID>, Bool) -> Void)?
    let label = NSTextField(labelWithString: "")

    /// Where the button went down. The drag starts only once the mouse has moved from there, so a plain
    /// click never starts one.
    private var mouseDownPoint: NSPoint?
    private var draggedIDs: Set<UUID> = []
    private static let dragThreshold: CGFloat = 3

    override var wantsUpdateLayer: Bool { true }

    /// The shelf moves by its background; a drag that starts here is for the items.
    override var mouseDownCanMoveWindow: Bool { false }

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

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool {
        true
    }

    /// The label is only decoration: the whole pill takes the mouse, so it alone decides that a drag here
    /// drags the items rather than moving the shelf.
    override func hitTest(_ point: NSPoint) -> NSView? {
        super.hitTest(point) == nil ? nil : self
    }

    func draggingSession(_ session: NSDraggingSession, sourceOperationMaskFor context: NSDraggingContext) -> NSDragOperation {
        .copy
    }

    func draggingSession(_ session: NSDraggingSession, endedAt screenPoint: NSPoint, operation: NSDragOperation) {
        let ids = draggedIDs
        draggedIDs = []
        onDragCompleted?(ids, operation != [])
    }

    override func mouseDown(with event: NSEvent) {
        mouseDownPoint = event.locationInWindow
    }

    override func mouseDragged(with event: NSEvent) {
        guard let start = mouseDownPoint else { return }
        let point = event.locationInWindow
        guard hypot(point.x - start.x, point.y - start.y) >= Self.dragThreshold else { return }
        mouseDownPoint = nil
        guard let items = itemsProvider?(), !items.isEmpty else { return }

        let origin = convert(start, from: nil)
        let draggingItems: [NSDraggingItem] = items.enumerated().map { idx, shelfItem in
            let item = NSDraggingItem(pasteboardWriter: shelfItem.url as NSURL)
            let offset = CGFloat(min(idx, 4)) * 4
            item.setDraggingFrame(
                NSRect(x: origin.x - 16 + offset, y: origin.y - 16 + offset, width: 32, height: 32),
                contents: shelfItem.icon
            )
            return item
        }
        draggedIDs = Set(items.map(\.id))
        beginDraggingSession(with: draggingItems, event: event, source: self)
    }

    override func mouseUp(with event: NSEvent) {
        mouseDownPoint = nil
    }
}

/// Floating Dropover/Yoink-style temporary file/image/text shelf (⌃⌥D or shake mouse while dragging).
///
/// Dropped images and text become files in the shelf's own temporary folder. They're written on a
/// background queue, because the main thread also runs MacQoL's mouse event tap. That folder is emptied at
/// quit and, in case MacQoL didn't quit cleanly, again at the next launch; the shelf never deletes anything
/// outside it.
final class DropShelfWindow: NSObject, NSTableViewDataSource, NSTableViewDelegate {
    static let shared = DropShelfWindow()

    /// Image formats written to disk unchanged, in order of preference: an original GIF, PNG, JPEG or HEIC
    /// over a TIFF that the source may have converted it to.
    fileprivate static let imageDataTypes: [NSPasteboard.PasteboardType] =
        [UTType.gif, .png, .jpeg, .heic, .tiff].map { NSPasteboard.PasteboardType($0.identifier) }
    /// Other image data NSImage can read (PDF, BMP, …), converted to PNG.
    fileprivate static let convertibleImageTypes: [NSPasteboard.PasteboardType] =
        NSImage.imageTypes.map { NSPasteboard.PasteboardType($0) }.filter { !imageDataTypes.contains($0) }

    /// The shelf's own folder for dropped images and text.
    private static let temporaryFolder = FileManager.default.temporaryDirectory
        .appendingPathComponent("MacQoL-Shelf", isDirectory: true)
    /// Set once an earlier session's leftovers are gone (main thread).
    private static var leftoversRemoved = false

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
    /// Temporary files that were dragged out at least once. The app that took one may read it later or keep
    /// its path, so it stays on disk until quit, even after it has left the shelf.
    private var handedOutURLs: Set<URL> = []
    /// Bumped when the shelf is cleared, so a drop still being written then isn't added afterwards.
    private var generation = 0
    /// Writes dropped images and text, one at a time in drop order.
    private let ioQueue = DispatchQueue(label: "com.local.MacQoL.dropShelf", qos: .userInitiated)

    private override init() {
        super.init()
        Self.removeLeftoverTemporaryFiles()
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

    // MARK: - Temporary Files

    /// At quit: deletes the shelf's temporary folder, with every dropped image and text in it.
    func cleanupTemporaryFiles() {
        ioQueue.sync {} // A drop still being written mustn't land after the folder is gone
        generation += 1
        items.removeAll()
        handedOutURLs.removeAll()
        try? FileManager.default.removeItem(at: Self.temporaryFolder)
        refreshUI()
    }

    /// Deletes what an earlier session left in the shelf's folder (after a crash or a force quit). Call it at
    /// launch. It does nothing once this session's shelf exists, so it never takes files the shelf shows.
    static func removeLeftoverTemporaryFiles() {
        guard !leftoversRemoved else { return }
        leftoversRemoved = true
        try? FileManager.default.removeItem(at: temporaryFolder)
    }

    /// Whether `url` is in the shelf's own folder, the only place the shelf deletes from.
    private static func isInTemporaryFolder(_ url: URL) -> Bool {
        guard url.deletingLastPathComponent().lastPathComponent == temporaryFolder.lastPathComponent else {
            return false
        }
        let folder = temporaryFolder.resolvingSymlinksInPath().standardizedFileURL.path
        return url.resolvingSymlinksInPath().standardizedFileURL.deletingLastPathComponent().path == folder
    }

    /// Deletes a removed item's file if the shelf made it and no other app was given it.
    private func discardFile(of item: ShelfItem) {
        guard item.isTemporary, !handedOutURLs.contains(item.url), Self.isInTemporaryFolder(item.url) else { return }
        try? FileManager.default.removeItem(at: item.url)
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
        dragAllPill.onDragCompleted = { [weak self] ids, didDrop in
            guard didDrop else { return }
            self?.finishDragOut(of: ids)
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

    /// What a drop that isn't a file becomes. The bytes are read from the drag pasteboard during the drop;
    /// encoding and writing happen on `ioQueue`.
    private enum DroppedContent {
        /// Image data in a format that is kept as it is.
        case imageData(Data)
        /// Image data NSImage can read, converted to PNG.
        case convertedImage(Data)
        case text(String)
    }

    private func acceptDrop(from pb: NSPasteboard) -> Bool {
        // 1. Files. A drop that carries any file URL only ever adds files, never an image or text copy of one
        let urls = pb.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL] ?? []
        if !urls.isEmpty {
            var added = 0
            for url in urls {
                guard let fileURL = (url as NSURL).filePathURL else { continue }
                // Already on the shelf, whether it was dropped as a file or made by the shelf
                if items.contains(where: { $0.url.standardizedFileURL == fileURL.standardizedFileURL }) { continue }
                let icon = NSWorkspace.shared.icon(forFile: fileURL.path)
                items.append(ShelfItem(
                    url: fileURL,
                    displayName: fileURL.lastPathComponent,
                    icon: icon,
                    isTemporary: Self.isInTemporaryFolder(fileURL)
                ))
                added += 1
            }
            if added > 0 {
                refreshUI()
            }
            return added > 0
        }

        // 2. Image data (e.g. from a browser), kept in its own format where possible
        if let type = pb.availableType(from: Self.imageDataTypes), let data = pb.data(forType: type) {
            let ext = UTType(type.rawValue)?.preferredFilenameExtension ?? "img"
            save(.imageData(data), displayName: "Dropped-Image-\(Int(Date().timeIntervalSince1970)).\(ext)")
            return true
        }
        if let type = pb.availableType(from: Self.convertibleImageTypes), let data = pb.data(forType: type) {
            save(.convertedImage(data), displayName: "Dropped-Image-\(Int(Date().timeIntervalSince1970)).png")
            return true
        }

        // 3. Text / URL snippet: the shelf shows its first words, but the file is named neutrally, since the
        //    name goes wherever the file is dragged (and dropped text may be a token or a password)
        if let text = Self.droppedText(on: pb), let label = Self.snippetLabel(for: text) {
            save(.text(text), displayName: label, fileName: Self.snippetDiskName(at: Date()))
            return true
        }
        return false
    }

    /// The text a drop carries: its plain text, or else the address of the links dropped (some apps drag a
    /// link as a URL alone, and the shelf, which accepts URLs, must not then turn it down).
    static func droppedText(on pb: NSPasteboard) -> String? {
        if let text = pb.string(forType: .string), !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return text
        }
        let links = (pb.readObjects(forClasses: [NSURL.self], options: nil) as? [URL] ?? []).filter { !$0.isFileURL }
        return links.isEmpty ? nil : links.map(\.absoluteString).joined(separator: "\n")
    }

    /// The name a dropped text's file gets on disk, e.g. "Text Snippet 2026-12-07 at 09.41.12.txt": the
    /// moment it was dropped, never its content (no colons, which Finder shows as slashes).
    static func snippetDiskName(at date: Date) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyy-MM-dd 'at' HH.mm.ss"
        return "Text Snippet \(formatter.string(from: date)).txt"
    }

    /// The shelf row's label for dropped text: its first words, or nil if it's only whitespace. Only the first
    /// 200 characters are looked at, so a drop of megabytes doesn't run the regex over all of it.
    static func snippetLabel(for text: String) -> String? {
        guard let start = text.rangeOfCharacter(from: CharacterSet.whitespacesAndNewlines.inverted) else {
            return nil
        }
        let head = String(text[start.lowerBound...].prefix(200))
        let preview = head.replacingOccurrences(of: "\\s+", with: " ", options: .regularExpression)
        let shortName = String(preview.prefix(24))
            .trimmingCharacters(in: .whitespaces)
            .replacingOccurrences(of: "/", with: "-")
        return shortName.isEmpty ? "Snippet" : shortName
    }

    /// Writes a dropped image or text to the shelf's folder in the background, then adds it to the shelf,
    /// labeled `displayName`. The file is named `fileName` (by default the label).
    private func save(_ content: DroppedContent, displayName: String, fileName: String? = nil) {
        let url = Self.temporaryFolder.appendingPathComponent("\(UUID().uuidString.prefix(6))-\(fileName ?? displayName)")
        let dropGeneration = generation
        ioQueue.async { [weak self] in
            let written = Self.write(content, to: url)
            DispatchQueue.main.async {
                guard let written else {
                    HUDToast.show("Couldn't keep the dropped item")
                    return
                }
                guard let self, self.generation == dropGeneration else {
                    // The shelf was cleared while this was being written
                    try? FileManager.default.removeItem(at: url)
                    return
                }
                let icon = written.thumbnail.map { NSImage(cgImage: $0, size: .zero) }
                    ?? NSWorkspace.shared.icon(forFile: url.path)
                self.items.append(ShelfItem(url: url, displayName: displayName, icon: icon, isTemporary: true))
                self.refreshUI()
            }
        }
    }

    private struct WrittenFile {
        /// A small picture for the row, for images.
        let thumbnail: CGImage?
    }

    /// Background queue. Writes the file (only this user may read it), or returns nil if it couldn't.
    private static func write(_ content: DroppedContent, to url: URL) -> WrittenFile? {
        let data: Data
        switch content {
        case .imageData(let raw):
            data = raw
        case .convertedImage(let raw):
            guard let png = pngData(fromImageData: raw) else { return nil }
            data = png
        case .text(let text):
            data = Data(text.utf8)
        }
        do {
            try FileManager.default.createDirectory(
                at: temporaryFolder,
                withIntermediateDirectories: true,
                attributes: [.posixPermissions: 0o700]
            )
            try? FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: temporaryFolder.path)
            try data.write(to: url, options: .atomic)
            try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
        } catch {
            return nil
        }
        if case .text = content {
            return WrittenFile(thumbnail: nil)
        }
        return WrittenFile(thumbnail: thumbnail(of: data))
    }

    /// Background queue: NSImage also reads formats ImageIO can't (PDF); the result is rendered to PNG.
    private static func pngData(fromImageData data: Data) -> Data? {
        guard let image = NSImage(data: data),
              let tiff = image.tiffRepresentation,
              let rep = NSBitmapImageRep(data: tiff) else {
            return nil
        }
        return rep.representation(using: .png, properties: [:])
    }

    /// Decoded at icon size, so the full image is never kept in memory for the row.
    private static func thumbnail(of data: Data) -> CGImage? {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil) else { return nil }
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: 64
        ]
        return CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary)
    }

    // MARK: - Actions & Table Drag-Out

    @objc private func toggleLock() {
        keepItemsAfterDragOut.toggle()
        refreshUI()
    }

    @objc private func clearShelf() {
        items.forEach(discardFile(of:))
        items.removeAll()
        generation += 1 // Drops still being written are discarded rather than added after the clear
        refreshUI()
    }

    @objc private func removeSingleRow(_ sender: NSButton) {
        let row = sender.tag
        guard items.indices.contains(row) else { return }
        discardFile(of: items.remove(at: row))
        refreshUI()
    }

    /// After items were dragged into another app. Their files stay on disk until quit, because that app may
    /// read them later or keep their path. Unless the shelf is locked, the items leave it.
    private func finishDragOut(of ids: Set<UUID>) {
        for item in items where ids.contains(item.id) && item.isTemporary {
            handedOutURLs.insert(item.url)
        }
        guard !keepItemsAfterDragOut else { return }
        items.removeAll { ids.contains($0.id) }
        refreshUI()
        if items.isEmpty {
            close()
        }
    }

    func numberOfRows(in tableView: NSTableView) -> Int {
        items.count
    }

    func tableView(_ tableView: NSTableView, pasteboardWriterForRow row: Int) -> NSPasteboardWriting? {
        guard items.indices.contains(row) else { return nil }
        draggedOutIDs.insert(items[row].id)
        return items[row].url as NSURL
    }

    func tableView(_ tableView: NSTableView, draggingSession session: NSDraggingSession, endedAt screenPoint: NSPoint, operation: NSDragOperation) {
        let ids = draggedOutIDs
        draggedOutIDs.removeAll()
        guard operation != [] else { return }
        finishDragOut(of: ids)
    }

    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        guard items.indices.contains(row) else { return nil }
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
