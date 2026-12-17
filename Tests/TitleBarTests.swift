import Cocoa

/// Double-clicks on title bars, on made-up windows. Asks no app anything and moves nothing.
func testTitleBar() {
    // MARK: Both clicks have to be on the title bar. "A"/"B": a window's title bar, nil: something else
    func run(_ clicks: [(Int, String?)]) -> (hits: [Int], asked: Int) {
        var d = TitlebarDoubleClick<String>(isSame: ==), hits: [Int] = [], asked = 0
        for (i, c) in clicks.enumerated() where d.mouseDown(clickCount: c.0, titlebarWindow: { asked += 1; return c.1 }) != nil { hits.append(i + 1) }
        return (hits, asked)
    }
    check("double-click on the title bar", run([(1, "A"), (2, "A")]).hits == [2])
    check("two in a row: maximizes and restores", run([(1, "A"), (2, "A"), (3, "A"), (4, "A")]).hits == [2, 4])
    check("single clicks: nothing", run([(1, "A"), (1, "A"), (1, "A")]).hits.isEmpty)
    let onTab = run([(1, nil), (2, "A")])
    check("tab, then its × while the browser is busy (taken for title bar): nothing", onTab.hits.isEmpty)
    check("…and the second click isn't held up by asking the app", onTab.asked == 1)
    check("closing tabs with quick clicks on ×", run([(1, nil), (2, "A"), (3, nil), (4, "A"), (5, nil), (6, "A")]).hits.isEmpty)
    check("title bar, then a button that moved there", run([(1, "A"), (2, nil)]).hits.isEmpty)
    check("the last tab closed, then the title bar of the window behind", run([(1, "A"), (2, "B")]).hits.isEmpty)
    check("a click elsewhere in between starts over", run([(1, "A"), (1, nil), (2, "A")]).hits.isEmpty)
    var paused = TitlebarDoubleClick<String>(isSame: ==)
    _ = paused.mouseDown(clickCount: 1) { "A" }; paused.reset()
    check("paused in between: nothing", paused.mouseDown(clickCount: 2) { "A" } == nil)

    // MARK: What counts as the title bar: from the element the app names up to its window
    final class Node { let role: String?; let parent: Node?; init(_ role: String?, _ parent: Node? = nil) { self.role = role; self.parent = parent } }
    func control(_ node: Node) -> Bool? { AccessibilityHelper.isOnControl(node) { ($0.role, $0.parent) } }
    let window = Node("AXWindow"), toolbar = Node("AXToolbar", window), strip = Node("AXTabGroup", toolbar), tab = Node("AXRadioButton", strip)
    check("the window itself, a toolbar, the empty tab strip, the window's title: title bar", [window, toolbar, strip, Node("AXStaticText", window)].allSatisfy { control($0) == false })
    check("a tab, and its × button: not", control(tab) == true && control(Node("AXButton", tab)) == true)
    check("a tab's icon or title: not (this counted as title bar before)", control(Node("AXImage", tab)) == true && control(Node("AXStaticText", Node("AXGroup", tab))) == true)
    check("address field, its text: not", control(Node("AXStaticText", Node("AXTextField", toolbar))) == true)
    check("a row of a list up there: not", control(Node("AXStaticText", Node("AXCell", Node("AXRow", Node("AXOutline", window))))) == true)
    var deep = Node("AXWebArea", window); for _ in 0..<15 { deep = Node("AXGroup", deep) }
    var looks = 0
    check("title bars drawn as web pages (Slack, Claude): title bar, after a few looks", AccessibilityHelper.isOnControl(deep) { looks += 1; return ($0.role, $0.parent) } == false && looks == 6, "\(looks) looks")
    check("app doesn't answer: unknown", AccessibilityHelper.isOnControl(deep) { _ in nil } == nil)
    check("element without role or parent: title bar, as before", control(Node(nil)) == false)
    let frame = CGRect(x: 100, y: 50, width: 1000, height: 700)
    func area(_ x: CGFloat, _ y: CGFloat) -> Bool { AccessibilityHelper.isInTitlebarArea(CGPoint(x: x, y: y), ofWindowAt: frame) }
    check("the strip at the top, right of the window buttons", area(500, 60) && area(500, 106) && !area(500, 107) && !area(500, 49) && !area(150, 60) && area(172, 60))
}
