import Carbon
import Cocoa

/// The default shortcuts, and what happens to them when the user picks others. Registers none.
func testShortcuts() {
    // MARK: Default shortcuts
    let s = Settings.shared
    let defaults = HotkeyAction.allCases.compactMap { a in a.defaultCombo.map { (a, $0) } }
    check("all default combos are distinct", Set(defaults.map(\.1)).count == defaults.count, "\(defaults.count) defaults")
    let newOnes: [HotkeyAction] = [.topHalf, .bottomHalf, .topLeftQuarter, .topRightQuarter, .bottomLeftQuarter, .bottomRightQuarter, .centerThird, .pickColor]
    check("thirds and two-thirds have no default (reached by cycling)", [HotkeyAction.leftThird, .rightThird, .leftTwoThirds, .rightTwoThirds].allSatisfy { $0.defaultCombo == nil })
    let ctrlOptF = HotkeyAction.centerThird.defaultCombo!
    s.setShortcut(ctrlOptF, for: .center)   // the user had already given ⌃⌥F to Center
    check("a combo you chose wins over a new default", s.shortcut(for: .center) == ctrlOptF && s.shortcut(for: .centerThird) == nil)
    s.setShortcut(HotkeyAction.center.defaultCombo, for: .center)
    check("…and the default comes back once it's free", s.shortcut(for: .centerThird) == ctrlOptF)
    check("cycling is on by default", s.cycleSnapSizes)
    check("only window actions and plain paste need the permission", HotkeyAction.allCases.filter { !$0.needsAccessibility } == [.clipboardHistory, .toggleScratchpad, .toggleDropShelf, .extractText, .pinArea, .pinAreaLive, .pickColor, .screenRuler] + HotkeyAction.appShortcuts + [.togglePause])
    check("new window actions are gated by the snapping switch", newOnes.filter { $0 != .pickColor }.allSatisfy { $0.isWindowAction && $0.featureName == "Window snapping shortcuts" })
    check("live pin: ⌥⇧⌘6, a screen tool", HotkeyAction.pinAreaLive.defaultCombo == KeyCombo(keyCode: UInt32(kVK_ANSI_6), carbonModifiers: UInt32(cmdKey | shiftKey | optionKey))
          && HotkeyAction.pinAreaLive.featureName == HotkeyAction.pinArea.featureName && HotkeyAction.pinAreaLive.group == .clipboardAndScreen)
    check("color picker is a screen tool", HotkeyAction.pickColor.featureName == "Screen tool shortcuts (OCR, pin, color picker, ruler)")
    check("ruler default is ⌃⌥M (not ⇧⌘7, which is ⌘/ on QWERTZ)", HotkeyAction.screenRuler.defaultCombo == KeyCombo(keyCode: UInt32(kVK_ANSI_M), carbonModifiers: UInt32(controlKey | optionKey)))
}
