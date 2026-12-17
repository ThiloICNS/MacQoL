import Cocoa

/// How the drop shelf names and reads what's dropped on it, with a clipboard of its own.
func testDropShelf() {
    // MARK: What a piece of text is called
    check("whitespace only: no name", DropShelfWindow.snippetLabel(for: "  \n\t ") == nil)
    check("whitespace collapsed, slash replaced", DropShelfWindow.snippetLabel(for: "  hello \n\n world/path  ") == "hello world-path")
    check("24 characters at most", DropShelfWindow.snippetLabel(for: "abcdefghijklmnopqrstuvwxyz0123") == "abcdefghijklmnopqrstuvwx")
    let line = "lorem ipsum\tdolor  sit amet\n"
    let long = String(repeating: line, count: 20_000_000 / line.utf8.count)
    let start = CFAbsoluteTimeGetCurrent()
    let name = DropShelfWindow.snippetLabel(for: long)
    let milliseconds = (CFAbsoluteTimeGetCurrent() - start) * 1000
    check("20 MB of text don't take long (looking at all of it took 566 ms)", name == "lorem ipsum dolor sit am" && milliseconds < 200, String(format: "%.1f ms", milliseconds))

    // MARK: What its file is called: nothing from the text, which may be private
    let secret = "hunter2 is my password, very private"
    let fileName = DropShelfWindow.snippetDiskName(at: Date(timeIntervalSince1970: 1_796_000_000))
    check("never the dropped text", !fileName.contains("hunter2") && !fileName.contains("password"), fileName)
    check("no colons or slashes, and .txt", !fileName.contains(":") && !fileName.contains("/") && fileName.hasSuffix(".txt") && fileName.hasPrefix("Text Snippet "))
    check("the shelf still shows the first words", DropShelfWindow.snippetLabel(for: secret)?.hasPrefix("hunter2") == true)

    // MARK: Text, links and files
    let board = NSPasteboard(name: NSPasteboard.Name("MacQoL-test-\(UUID().uuidString)"))
    defer { board.releaseGlobally() }
    let link = NSPasteboardItem()
    link.setString("https://example.com/paper.pdf", forType: .URL)
    board.clearContents()
    board.writeObjects([link])
    check("a link dropped without text keeps its address", DropShelfWindow.droppedText(on: board) == "https://example.com/paper.pdf")
    board.clearContents()
    board.setString("plain words", forType: .string)
    check("text is taken as it is", DropShelfWindow.droppedText(on: board) == "plain words")
    board.clearContents()
    board.writeObjects([NSURL(fileURLWithPath: "/tmp/some-file.txt")])
    check("a file isn't turned into text", DropShelfWindow.droppedText(on: board) == nil)
}
