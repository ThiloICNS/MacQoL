import Cocoa

/// Posts synthetic keystrokes, tagged so MacQoL's own event tap passes them through untouched.
enum SyntheticKeys {
    static func post(keyCode: CGKeyCode, flags: CGEventFlags) {
        guard let down = CGEvent(keyboardEventSource: nil, virtualKey: keyCode, keyDown: true),
              let up = CGEvent(keyboardEventSource: nil, virtualKey: keyCode, keyDown: false) else {
            return
        }
        down.flags = flags
        up.flags = flags
        down.setIntegerValueField(.eventSourceUserData, value: SmoothScroller.syntheticEventTag)
        up.setIntegerValueField(.eventSourceUserData, value: SmoothScroller.syntheticEventTag)
        down.post(tap: .cghidEventTap)
        up.post(tap: .cghidEventTap)
    }

    /// ⌘V (key code 9 is the V key position on ANSI/ISO layouts).
    static func paste() {
        post(keyCode: 9, flags: .maskCommand)
    }

    /// Posts ⌘V once ⇧, ⌥ and ⌃ are no longer held (or after `timeout`), then calls `didSend`.
    ///
    /// A shortcut such as ⇧⌘V fires while its keys are still down, and a keystroke posted at that moment can
    /// pick up the held ⇧. It then arrives as ⇧⌘V, which MacQoL's own shortcut (or the app) takes instead of
    /// pasting. ⌘ may stay held: the posted keystroke is ⌘V anyway.
    static func pasteAfterModifiersRelease(timeout: TimeInterval = 1.5, didSend: @escaping () -> Void = {}) {
        let deadline = CFAbsoluteTimeGetCurrent() + timeout
        func attempt() {
            let held = CGEventSource.flagsState(.hidSystemState).intersection([.maskShift, .maskAlternate, .maskControl])
            if held.isEmpty || CFAbsoluteTimeGetCurrent() >= deadline {
                paste()
                didSend()
            } else {
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.015) {
                    attempt()
                }
            }
        }
        attempt()
    }
}
