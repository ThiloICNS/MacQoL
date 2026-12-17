import Cocoa

/// The notes: loading, saving, undo and counting words, in folders of its own.
func testScratchpad() {
    let fm = FileManager.default
    func notesFile(_ dir: URL) -> URL { dir.appendingPathComponent("scratchpad.json") }
    @discardableResult
    func writeNotes(_ json: String, to dir: URL) -> Data {
        let data = Data(json.utf8)
        try! data.write(to: notesFile(dir))
        return data
    }
    func setAside(in dir: URL) -> [URL] {
        ((try? fm.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil)) ?? [])
            .filter { $0.lastPathComponent.hasPrefix("scratchpad.unreadable-") }
            .sorted { $0.lastPathComponent < $1.lastPathComponent }
    }
    func type(_ text: String, into pad: ScratchpadPanel) {
        let tv = pad.textView!
        pad.panelWindow.makeFirstResponder(tv)
        tv.setSelectedRange(NSRange(location: (tv.string as NSString).length, length: 0))
        tv.insertText(text, replacementRange: NSRange(location: NSNotFound, length: 0))
        spin(0.05) // ends the undo group, as the end of an event would
    }

    // MARK: Loading
    do {
        // Exactly the shape the previous version wrote (JSONEncoder of pages/selectedIndex/isFloating)
        let dir = newFolder("current-shape")
        let original = writeNotes(#"{"pages":["alpha","beta\nline 2","gamma"],"selectedIndex":1,"isFloating":false}"#, to: dir)
        let pad = ScratchpadPanel(storageDirectory: dir, frameAutosaveName: nil)
        check("current file shape: all three notes load", pad.notes == ["alpha", "beta\nline 2", "gamma"])
        check("current file shape: selected note and pin load", pad.selectedNoteIndex == 1 && !pad.isAlwaysOnTop)
        check("current file shape: selected note is in the editor", pad.textView.string == "beta\nline 2")
        check("current file shape: file left as is", (try? Data(contentsOf: notesFile(dir))) == original && setAside(in: dir).isEmpty)
    }
    do {
        let dir = newFolder("missing-fields")
        writeNotes(#"{"pages":["one","two"]}"#, to: dir)
        let pad = ScratchpadPanel(storageDirectory: dir, frameAutosaveName: nil)
        check("missing fields: notes kept, third page added", pad.notes == ["one", "two", ""])
        check("missing fields: selection and pin get their defaults", pad.selectedNoteIndex == 0 && pad.isAlwaysOnTop)
        check("missing fields: nothing set aside", setAside(in: dir).isEmpty)
    }
    do {
        let dir = newFolder("odd-fields")
        writeNotes(#"{"pages":["x","y","z"],"selectedIndex":"two","isFloating":"yes","fontSize":14}"#, to: dir)
        let pad = ScratchpadPanel(storageDirectory: dir, frameAutosaveName: nil)
        check("mistyped settings and an unknown field: notes kept, settings default", pad.notes == ["x", "y", "z"] && pad.selectedNoteIndex == 0 && pad.isAlwaysOnTop)
        check("mistyped settings: nothing set aside", setAside(in: dir).isEmpty)
    }
    do {
        let dir = newFolder("index-out-of-range")
        writeNotes(#"{"pages":["a"],"selectedIndex":7,"isFloating":true}"#, to: dir)
        let pad = ScratchpadPanel(storageDirectory: dir, frameAutosaveName: nil)
        check("out-of-range selection is clamped", pad.notes == ["a", "", ""] && pad.selectedNoteIndex == 2)
    }

    // MARK: Unreadable files
    do {
        let dir = newFolder("unreadable")
        let original = writeNotes(#"{"pages": ["my precious note", "#, to: dir) // cut off mid-write
        let pad = ScratchpadPanel(storageDirectory: dir, frameAutosaveName: nil)
        let aside = setAside(in: dir)
        check("unreadable: file moved aside", aside.count == 1 && !fm.fileExists(atPath: notesFile(dir).path))
        check("unreadable: starts with empty notes", pad.notes == ["", "", ""])
        type("fresh", into: pad)
        pad.flushPendingWrites()
        check("unreadable: set-aside file unchanged after a save", aside.count == 1 && (try? Data(contentsOf: aside[0])) == original)
        let saved = (try? JSONSerialization.jsonObject(with: Data(contentsOf: notesFile(dir)))) as? [String: Any]
        check("unreadable: new notes saved under the usual name", (saved?["pages"] as? [String]) == ["fresh", "", ""])
        check("saved file keeps the shape older versions read", Set(saved?.keys.map { $0 } ?? []) == ["pages", "selectedIndex", "isFloating"])
        check("saved file is 0600 in a 0700 folder", permissions(of: notesFile(dir)) == 0o600 && permissions(of: dir) == 0o700)
    }
    do {
        let dir = newFolder("no-pages")
        let original = writeNotes(#"{"notes":["renamed by some future version"],"selectedIndex":0}"#, to: dir)
        let pad = ScratchpadPanel(storageDirectory: dir, frameAutosaveName: nil)
        type("x", into: pad)
        pad.flushPendingWrites()
        let aside = setAside(in: dir)
        check("file without readable notes: set aside, not saved over", aside.count == 1 && (try? Data(contentsOf: aside[0])) == original)
    }
    do {
        let dir = newFolder("twice")
        let first = writeNotes("not json at all", to: dir)
        _ = ScratchpadPanel(storageDirectory: dir, frameAutosaveName: nil)
        let second = writeNotes("{ still not json", to: dir)
        _ = ScratchpadPanel(storageDirectory: dir, frameAutosaveName: nil)
        let contents = Set(setAside(in: dir).compactMap { try? Data(contentsOf: $0) })
        check("two unreadable files in the same second: both kept", contents == [first, second])
    }

    // MARK: Undo per note
    do {
        let dir = newFolder("undo")
        writeNotes(#"{"pages":["","Shopping list: milk, eggs, bread",""],"selectedIndex":0,"isFloating":true}"#, to: dir)
        let pad = ScratchpadPanel(storageDirectory: dir, frameAutosaveName: nil)
        let tv = pad.textView!
        let undo = Selector(("undo:")), redo = Selector(("redo:"))
        type("hello world", into: pad)
        pad.selectNote(1)
        check("note 2 shown after switching", tv.string == "Shopping list: milk, eggs, bread")
        check("note 2 has no undo history (editor and window agree)", tv.undoManager?.canUndo == false && pad.panelWindow.undoManager?.canUndo == false)
        // Edit ▸ Undo (⌘Z) sends undo: up the responder chain from the editor
        _ = tv.tryToPerform(undo, with: nil)
        spin(0.05)
        check("⌘Z in note 2 can't touch it", tv.string == "Shopping list: milk, eggs, bread")
        check("note 1 keeps its text", pad.notes[0] == "hello world")
        pad.selectNote(0)
        let undid = tv.tryToPerform(undo, with: nil)
        spin(0.05)
        check("note 1's own undo still works and the saved state follows it", undid && tv.string == "" && pad.notes[0] == "")
        _ = tv.tryToPerform(redo, with: nil)
        spin(0.05)
        check("redo works and the saved state follows it", tv.string == "hello world" && pad.notes[0] == "hello world")
        pad.selectNote(1)
        type(" + tea", into: pad)
        pad.selectNote(0)
        _ = tv.tryToPerform(undo, with: nil)
        spin(0.05)
        check("⌘Z in note 1 leaves note 2's new typing alone", pad.notes[1] == "Shopping list: milk, eggs, bread + tea")
        pad.selectNote(1)
        _ = tv.tryToPerform(undo, with: nil)
        spin(0.05)
        check("note 2's ⌘Z undoes only its own typing", tv.string == "Shopping list: milk, eggs, bread")
        pad.flushPendingWrites()
        let saved = (try? JSONSerialization.jsonObject(with: Data(contentsOf: notesFile(dir)))) as? [String: Any]
        check("saved file matches what the editors show", (saved?["pages"] as? [String]) == ["", "Shopping list: milk, eggs, bread", ""])
    }

    // MARK: Word count
    for sample in ["", "   ", "one", " two  words\n", "tabs\tand\nnew\r\nlines", "naïve café — 😀 ok", "a\u{00A0}b"] {
        let expected = sample.split { $0.isWhitespace || $0.isNewline }.count
        check("countWords matches split for \(sample.debugDescription)", ScratchpadPanel.countWords(in: sample) == expected)
    }
}
