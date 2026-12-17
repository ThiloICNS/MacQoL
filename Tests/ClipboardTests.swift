import Carbon.HIToolbox
import Cocoa

/// The clipboard history and its panel, with clipboards and folders of its own.
func testClipboard() {
    let historyFile = "clipboard_history.json"

    // MARK: Old history files still load
    // In the shape an early version wrote: text entries only, nil fields left out, dates as seconds since 2001
    let oldShape = """
    [{"id":"6F1B1E4C-8C3A-4F7E-9A51-2B7D1C3E4F50","kind":"text","text":"hello world","sourceApp":"Safari","timestamp":786000000.5},
     {"id":"0A1B2C3D-4E5F-4061-8293-A4B5C6D7E8F9","kind":"text","text":"second line\\nwith newline","timestamp":785999000}]
    """
    let decodedOld = ClipboardManager.decodeHistory(oldShape.data(using: .utf8)!)
    check("old file decodes", decodedOld?.count == 2, "\(decodedOld?.count ?? -1) entries")
    if let e = decodedOld?.first {
        check("old entry keeps its fields", e.text == "hello world" && e.sourceApp == "Safari" && e.kind == .text
              && e.id.uuidString == "6F1B1E4C-8C3A-4F7E-9A51-2B7D1C3E4F50" && abs(e.timestamp.timeIntervalSinceReferenceDate - 786000000.5) < 0.001)
        check("old entry: new fields empty", e.rtfData == nil && e.htmlData == nil && e.filePaths == nil && !e.isPinned)
    }
    let dirOld = newFolder("old")
    try! oldShape.data(using: .utf8)!.write(to: dirOld.appendingPathComponent(historyFile))
    let pbOld = NSPasteboard(name: NSPasteboard.Name("MacQoL-test-\(UUID().uuidString)"))
    let mOld = ClipboardManager(pasteboard: pbOld, storageDirectory: dirOld)
    check("old file loads into the manager", mOld.entries.map(\.text) == ["hello world", "second line\nwith newline"])
    let withUnknown = """
    [{"id":"6F1B1E4C-8C3A-4F7E-9A51-2B7D1C3E4F50","kind":"text","text":"a","timestamp":1},
     {"id":"1F1B1E4C-8C3A-4F7E-9A51-2B7D1C3E4F50","kind":"hologram","timestamp":2},
     {"id":"2F1B1E4C-8C3A-4F7E-9A51-2B7D1C3E4F50","kind":"text","text":"c","timestamp":3}]
    """
    check("an entry it can't read is skipped, the rest kept", ClipboardManager.decodeHistory(withUnknown.data(using: .utf8)!)?.compactMap(\.text) == ["a", "c"])
    let dirBad = newFolder("bad")
    try! "this is not json".data(using: .utf8)!.write(to: dirBad.appendingPathComponent(historyFile))
    let mBad = ClipboardManager(pasteboard: pbOld, storageDirectory: dirBad)
    check("unreadable file: set aside, not overwritten", mBad.entries.isEmpty
          && FileManager.default.fileExists(atPath: dirBad.appendingPathComponent("clipboard_history.unreadable.json").path)
          && !FileManager.default.fileExists(atPath: dirBad.appendingPathComponent(historyFile).path))
    pbOld.releaseGlobally()

    // MARK: Capture and paste back, on a private pasteboard
    let pb = NSPasteboard(name: NSPasteboard.Name("MacQoL-test-\(UUID().uuidString)"))
    defer { pb.releaseGlobally() }
    let dir = newFolder("main")
    let m = ClipboardManager(pasteboard: pb, storageDirectory: dir)
    func put(_ string: String?, rtf: Data? = nil, html: Data? = nil, extra: [NSPasteboard.PasteboardType: Data] = [:]) {
        pb.clearContents()
        let item = NSPasteboardItem()
        if let string { item.setString(string, forType: .string) }
        if let rtf { item.setData(rtf, forType: .rtf) }
        if let html { item.setData(html, forType: .html) }
        for (type, data) in extra { item.setData(data, forType: type) }
        pb.writeObjects([item])
        m.checkPasteboard()
    }
    let bold = NSAttributedString(string: "Bold text", attributes: [.font: NSFont.boldSystemFont(ofSize: 12)])
    let rtf = try! bold.data(from: NSRange(location: 0, length: bold.length), documentAttributes: [.documentType: NSAttributedString.DocumentType.rtf])
    let html = "<b>Bold text</b>".data(using: .utf8)!
    put("Bold text", rtf: rtf, html: html)
    let rich = m.entries.first!
    check("formatted text keeps RTF and HTML", rich.kind == .text && rich.text == "Bold text" && rich.rtfData == rtf && rich.htmlData == html && rich.hasFormatting)
    check("paste back: text, RTF and HTML", m.copyEntryToPasteboard(rich, plainTextOnly: false)
          && pb.string(forType: .string) == "Bold text" && pb.data(forType: .rtf) == rtf && pb.data(forType: .html) == html)
    let countBefore = m.entries.count
    m.checkPasteboard()
    check("its own paste isn't recorded again", m.entries.count == countBefore)
    check("plain-text paste: text only", m.copyEntryToPasteboard(rich, plainTextOnly: true)
          && pb.string(forType: .string) == "Bold text" && pb.data(forType: .rtf) == nil && pb.data(forType: .html) == nil, "\(pb.types ?? [])")
    put("Bold text")
    check("same text copied plain: one entry, latest copy's (no) formatting", m.entries.filter { $0.text == "Bold text" }.count == 1
          && m.entries.first?.id == rich.id && m.entries.first?.hasFormatting == false)
    put("Bold text", rtf: rtf, html: html)
    put("Big RTF", rtf: Data(repeating: 65, count: 600 * 1024), html: html)
    check("oversized RTF dropped, text and HTML kept", m.entries.first?.text == "Big RTF" && m.entries.first?.rtfData == nil && m.entries.first?.htmlData == html)
    let longText = String(repeating: "x", count: 150_000)
    put(longText, rtf: rtf, html: html)
    check("text over 100 KB: kept without formatting", m.entries.first?.text == longText && m.entries.first?.hasFormatting == false)
    put("secret", extra: [NSPasteboard.PasteboardType("org.nspasteboard.ConcealedType"): Data()])
    check("concealed copy ignored", m.entries.first?.text == longText)

    // Files: plain file URLs, Finder-style reference URLs, and names on the pasteboard as text
    let filesDir = newFolder("files")
    let a = filesDir.appendingPathComponent("Report.pdf").path, b = filesDir.appendingPathComponent("Photo.png").path
    let folder = filesDir.appendingPathComponent("Folder").path
    FileManager.default.createFile(atPath: a, contents: Data("a".utf8))
    FileManager.default.createFile(atPath: b, contents: Data("b".utf8))
    try! FileManager.default.createDirectory(atPath: folder, withIntermediateDirectories: true)
    pb.clearContents()
    pb.writeObjects([NSURL(fileURLWithPath: a), NSURL(fileURLWithPath: b)])
    m.checkPasteboard()
    let files = m.entries.first!
    check("files recorded as files", files.kind == .files && files.filePaths == [a, b], "\(files.kind) \(files.filePaths ?? [])")
    check("files title", files.displayTitle == "Report.pdf + 1 more", files.displayTitle)
    let refURL = (NSURL(fileURLWithPath: a).fileReferenceURL() as NSURL?)!
    pb.clearContents()
    let finderItem = NSPasteboardItem()
    finderItem.setString(refURL.absoluteString!, forType: .fileURL)
    finderItem.setString("Report.pdf", forType: .string)
    pb.writeObjects([finderItem])
    m.checkPasteboard()
    check("Finder-style copy (reference URL, name as text) → resolved path, not text", m.entries.first?.kind == .files
          && m.entries.first?.filePaths == [String(cString: realpath(a, nil))],
          "\(refURL.absoluteString ?? "") → \(m.entries.first?.filePaths ?? [])")
    check("files paste back as file URLs", m.copyEntryToPasteboard(files, plainTextOnly: false)
          && ClipboardManager.filePaths(on: pb) == [a, b])
    check("files as plain text: their paths", m.copyEntryToPasteboard(files, plainTextOnly: true) && pb.string(forType: .string) == "\(a)\n\(b)")
    try! FileManager.default.removeItem(atPath: b)
    check("files aren't checked on disk: a deleted one is still handed over", m.copyEntryToPasteboard(files, plainTextOnly: false)
          && ClipboardManager.filePaths(on: pb) == [a, b])
    try! FileManager.default.removeItem(atPath: a)
    check("an entry without paths pastes nothing", !m.copyEntryToPasteboard(ClipboardEntry(kind: .files, sourceApp: nil, timestamp: Date(), filePaths: []), plainTextOnly: false))
    pb.clearContents()
    pb.writeObjects([NSURL(fileURLWithPath: folder)])
    m.checkPasteboard()
    let folderEntry = m.entries.first!
    check("a folder is recorded with a trailing slash", folderEntry.kind == .files && folderEntry.filePaths == [folder + "/"] && folderEntry.displayTitle == "Folder",
          "\(folderEntry.filePaths ?? []) \(folderEntry.displayTitle)")
    check("…and pastes back as a folder URL", m.copyEntryToPasteboard(folderEntry, plainTextOnly: false)
          && (pb.readObjects(forClasses: [NSURL.self], options: nil) as? [NSURL])?.first?.hasDirectoryPath == true)
    check("only the files the panel could open are handed over", m.copyEntryToPasteboard(ClipboardEntry(kind: .files, sourceApp: nil, timestamp: Date(), filePaths: ["/x/a.pdf", "/x/b.pdf"]), plainTextOnly: false, onlyFiles: ["/x/b.pdf"])
          && ClipboardManager.filePaths(on: pb) == ["/x/b.pdf"])
    check("search finds files by name", files.matches(query: "report") && !files.matches(query: "zebra"))

    // Images (encoded on the work queue)
    let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 4, pixelsHigh: 3, bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true,
                               isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
    let png = rep.representation(using: .png, properties: [:])!
    pb.clearContents()
    pb.setData(png, forType: .png)
    m.checkPasteboard()
    spin(0.5)
    let image = m.entries.first!
    check("image recorded", image.kind == .image && image.imageWidth == 4 && image.imageHeight == 3)

    // Cloud-only files aren't opened (their flags are read first); ordinary and missing files as before
    let plainFile = filesDir.appendingPathComponent("plain.txt").path
    FileManager.default.createFile(atPath: plainFile, contents: Data("x".utf8))
    check("an ordinary file is opened and handed over", ClipboardHistoryPanel.access(toFileAt: plainFile) == .openable)
    check("a missing file is left out", ClipboardHistoryPanel.access(toFileAt: filesDir.appendingPathComponent("gone.txt").path) == .unavailable)
    check("the cloud-only flag is the system's SF_DATALESS (0x40000000)", UInt32(SF_DATALESS) == 0x4000_0000)

    // MARK: Pins
    m.togglePin(id: rich.id)
    m.togglePin(id: files.id)
    m.togglePin(id: image.id)
    let order = ClipboardManager.displayOrder(m.entries)
    check("pinned first, in pin order", order.prefix(3).map(\.id) == [rich.id, files.id, image.id], order.prefix(4).map(\.displayTitle).joined(separator: ", "))
    for i in 1...85 { put("filler \(i)") }
    let pinnedNow = m.entries.filter(\.isPinned).map(\.id)
    check("pins survive the 80-item limit", Set(pinnedNow) == Set([rich.id, files.id, image.id]) && m.entries.filter { !$0.isPinned }.count == 80,
          "\(m.entries.count) entries")
    check("pinned entry re-copied stays pinned, same place", { put("Bold text", rtf: rtf); return m.entries.first(where: { $0.id == rich.id })?.isPinned == true
          && ClipboardManager.displayOrder(m.entries).first?.id == rich.id }())
    m.flushPendingWrites()
    let saved = ClipboardManager.decodeHistory(try! Data(contentsOf: dir.appendingPathComponent(historyFile)))!
    check("file keeps pinned text and files plus the newest 60 others", saved.count == 62 && saved.filter(\.isPinned).count == 2
          && saved.filter { !$0.isPinned }.count == 60, "\(saved.count) saved")
    check("images aren't written to the file, even pinned", !saved.contains { $0.kind == .image })
    check("file keeps formatting, paths and pins", saved.first { $0.id == rich.id }?.rtfData == rtf && saved.first { $0.id == files.id }?.filePaths == [a, b])
    let mode = permissions(of: dir.appendingPathComponent(historyFile))
    check("history file is private (0600)", mode == 0o600, String(mode, radix: 8))
    let reloaded = ClipboardManager(pasteboard: pb, storageDirectory: dir)
    check("restart: pinned entries come back pinned, in order", ClipboardManager.displayOrder(reloaded.entries).prefix(2).map(\.id) == [rich.id, files.id]
          && reloaded.entries.count == 62)
    let kept = m.clearAll()
    check("Clear keeps pinned (3), drops the rest", kept == 3 && m.entries.count == 3 && m.entries.allSatisfy(\.isPinned))
    m.togglePin(id: files.id)
    check("unpinned: joins the others at the top", m.entries.first?.id == files.id && m.entries.first?.isPinned == false
          && ClipboardManager.displayOrder(m.entries).map(\.id) == [rich.id, image.id, files.id])
    m.remove(id: rich.id)
    check("a pinned entry can be deleted", !m.entries.contains { $0.id == rich.id })

    // MARK: Pure ordering and trimming
    let t0 = Date(timeIntervalSinceReferenceDate: 1000)
    func e(_ s: String, pinnedAt: Double? = nil) -> ClipboardEntry {
        ClipboardEntry(kind: .text, text: s, sourceApp: nil, timestamp: t0, pinnedAt: pinnedAt.map { Date(timeIntervalSinceReferenceDate: $0) })
    }
    let mixed = [e("new"), e("pinned second", pinnedAt: 20), e("mid"), e("pinned first", pinnedAt: 10), e("old")]
    check("display order: pins by pin time, then newest first", ClipboardManager.displayOrder(mixed).compactMap(\.text)
          == ["pinned first", "pinned second", "new", "mid", "old"])
    check("trim keeps pins beyond the limit", ClipboardManager.trimmed(mixed, keepingUnpinned: 1).compactMap(\.text) == ["new", "pinned second", "pinned first"])

    // MARK: ⌘1–9
    typealias P = ClipboardHistoryPanel
    let topRow = [kVK_ANSI_1, kVK_ANSI_2, kVK_ANSI_3, kVK_ANSI_4, kVK_ANSI_5, kVK_ANSI_6, kVK_ANSI_7, kVK_ANSI_8, kVK_ANSI_9]
    check("⌘1–⌘9 on the top row", topRow.enumerated().allSatisfy { P.quickPasteIndex(keyCode: UInt16($0.element), modifiers: .command) == $0.offset })
    check("⌘ + keypad digits", P.quickPasteIndex(keyCode: UInt16(kVK_ANSI_Keypad3), modifiers: [.command, .numericPad]) == 2)
    check("Caps Lock doesn't matter", P.quickPasteIndex(keyCode: UInt16(kVK_ANSI_1), modifiers: [.command, .capsLock]) == 0)
    check("⇧⌘1, ⌥⌘1, plain 1 and ⌘0 do nothing", P.quickPasteIndex(keyCode: UInt16(kVK_ANSI_1), modifiers: [.command, .shift]) == nil
          && P.quickPasteIndex(keyCode: UInt16(kVK_ANSI_1), modifiers: [.command, .option]) == nil
          && P.quickPasteIndex(keyCode: UInt16(kVK_ANSI_1), modifiers: []) == nil
          && P.quickPasteIndex(keyCode: UInt16(kVK_ANSI_0), modifiers: .command) == nil)

    // MARK: How the panel looks, with pins, files, formatting and an image
    let pbR = NSPasteboard(name: NSPasteboard.Name("MacQoL-test-\(UUID().uuidString)"))
    defer { pbR.releaseGlobally() }
    let mR = ClipboardManager(pasteboard: pbR, storageDirectory: newFolder("render"))
    func putR(_ s: String, rtf: Data? = nil) { pbR.clearContents(); let i = NSPasteboardItem(); i.setString(s, forType: .string); if let rtf { i.setData(rtf, forType: .rtf) }; pbR.writeObjects([i]); mR.checkPasteboard() }
    for s in ["git commit -m \"Fix the thing\"", "https://example.com/a/very/long/path/that/keeps/going/and/going/until/it/must/be/truncated/somewhere", "Meeting notes: agenda, owners, next steps"] { putR(s) }
    putR("Bold text from a web page", rtf: rtf)
    FileManager.default.createFile(atPath: filesDir.appendingPathComponent("Quarterly Report.pdf").path, contents: Data("x".utf8))
    pbR.clearContents(); pbR.writeObjects([NSURL(fileURLWithPath: filesDir.appendingPathComponent("Quarterly Report.pdf").path), NSURL(fileURLWithPath: folder)]); mR.checkPasteboard()
    pbR.clearContents(); pbR.setData(png, forType: .png); mR.checkPasteboard(); spin(0.5)
    putR("Address: 1 Example Street, 12345 Exampletown")
    mR.togglePin(id: mR.entries.first { $0.text?.hasPrefix("Address") == true }!.id)
    mR.togglePin(id: mR.entries.first { $0.kind == .files }!.id)
    let panel = ClipboardHistoryPanel(manager: mR)
    panel.refresh()
    let window = NSApp.windows.first { $0 is NSPanel }!
    window.setContentSize(NSSize(width: 540, height: 400))
    window.orderFrontRegardless()
    spin(0.6)
    savePicture(of: window, background: .windowBackgroundColor, "clipboard-panel")

    // MARK: A click selects a row but leaves the keyboard with the search field (↵ only beeped after a click)
    // Needs the keyboard for a second, which macOS doesn't give away while the screen is locked
    guard !isScreenLocked else {
        skip("a click selects the row, and ↵ still pastes", because: "the screen is locked")
        return
    }
    func descendants(of view: NSView) -> [NSView] { view.subviews + view.subviews.flatMap(descendants) }
    let views = descendants(of: window.contentView!)
    let search = views.compactMap { $0 as? NSTextField }.first { $0.placeholderString == "Search clipboard history…" }!
    let table = views.compactMap { $0 as? NSTableView }.first!
    func click(row: Int) {
        let r = table.rect(ofRow: row)
        let p = table.convert(NSPoint(x: r.midX, y: r.midY), to: nil)
        let t = ProcessInfo.processInfo.systemUptime
        let down = NSEvent.mouseEvent(with: .leftMouseDown, location: p, modifierFlags: [], timestamp: t, windowNumber: window.windowNumber,
                                      context: nil, eventNumber: 1, clickCount: 1, pressure: 1)!
        let up = NSEvent.mouseEvent(with: .leftMouseUp, location: p, modifierFlags: [], timestamp: t + 0.05, windowNumber: window.windowNumber,
                                    context: nil, eventNumber: 2, clickCount: 1, pressure: 0)!
        NSApp.postEvent(up, atStart: false) // ends the table's mouse tracking loop
        window.sendEvent(down)
        spin(0.2)
    }
    func keyboardInSearchField() -> Bool {
        let responder = window.firstResponder
        return responder === search || (responder as? NSTextView)?.delegate === search
    }
    func responderName() -> String { window.firstResponder.map { "\(type(of: $0))" } ?? "none" }
    window.makeKeyAndOrderFront(nil)
    spin(0.2)
    let fixOn = table.refusesFirstResponder
    table.refusesFirstResponder = false // control: the table as it was
    window.makeFirstResponder(search)
    click(row: 3)
    check("control, fix off: a click takes the keyboard to the list (the bug)", !keyboardInSearchField(), "\(responderName()), row \(table.selectedRow)")
    table.refusesFirstResponder = fixOn
    window.makeFirstResponder(search)
    click(row: 2)
    check("a click selects the row", table.selectedRow == 2, "row \(table.selectedRow)")
    check("…and the keyboard stays in the search field, so ↵ pastes", fixOn && keyboardInSearchField(), responderName())
    window.orderOut(nil)
}
