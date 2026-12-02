import Carbon
import Cocoa

/// Mouse buttons 4 and 5 as Back and Forward, for the apps that don't handle them themselves.
///
/// Only Finder and Safari get keystrokes. Every other app gets the buttons unchanged: Chromium browsers and
/// Firefox handle them natively, and the ⌘←/⌘→ MacQoL used to send everywhere moved the cursor to the start
/// or end of the line whenever a text field had focus.
enum SideButtons {
    private static let finder = "com.apple.finder"
    private static let safariApps: Set<String> = ["com.apple.Safari", "com.apple.SafariTechnologyPreview"]

    /// A pair of keys for Back and Forward.
    struct Keys: Equatable {
        let back: CGKeyCode
        let forward: CGKeyCode
    }

    /// What the active keyboard layout offers for the usual Back/Forward shortcuts. Key codes are key
    /// positions: on "ABC – QWERTZ" or German layouts the US "[" key types "ü", so the layout has to be asked.
    struct Layout: Equatable {
        /// Keys that type "[" and "]" without modifiers (US, UK, ABC…), if any.
        var brackets: Keys?
        /// Keys that type "ö" and "ä" (German-style layouts), if any.
        var umlauts: Keys?
    }

    /// Whether MacQoL turns the buttons into keystrokes for this app (decided while the button is down,
    /// so its release is only held back when the press was).
    static func handles(_ bundleID: String?) -> Bool {
        guard let bundleID else { return false }
        return bundleID == finder || safariApps.contains(bundleID)
    }

    /// The Back (or Forward) keystroke for `bundleID`, or nil to leave the button to the app.
    static func keystroke(for bundleID: String?, back: Bool, layout: Layout) -> (keyCode: CGKeyCode, flags: CGEventFlags)? {
        guard let bundleID, handles(bundleID) else { return nil }
        func pick(_ keys: Keys) -> CGKeyCode { back ? keys.back : keys.forward }

        // ⌘[ / ⌘]: both apps' Back/Forward, and in Safari they work while a text field has focus too
        if let brackets = layout.brackets {
            return (pick(brackets), .maskCommand)
        }
        if bundleID == finder {
            // Without plain [ ] keys Finder's Back/Forward sit on ⌘Ö / ⌘Ä (German-style layouts)
            return (pick(layout.umlauts ?? Keys(back: 33, forward: 30)), .maskCommand)
        }
        // Safari: ⌘← / ⌘→ go back and forward on any layout (outside text fields)
        return (back ? 123 : 124, .maskCommand)
    }

    private static var cachedLayout: (sourceID: String, layout: Layout)?

    /// The active layout's keys, worked out once per keyboard layout. Main thread only (Text Input Sources).
    static func currentLayout() -> Layout {
        let sourceID = currentLayoutID() ?? ""
        if let cached = cachedLayout, cached.sourceID == sourceID {
            return cached.layout
        }
        var keyForCharacter: [String: CGKeyCode] = [:]
        for code in 0..<128 {
            if let character = KeyCombo.character(for: UInt32(code)), keyForCharacter[character] == nil {
                keyForCharacter[character] = CGKeyCode(code)
            }
        }
        func keys(_ back: String, _ forward: String) -> Keys? {
            guard let backKey = keyForCharacter[back], let forwardKey = keyForCharacter[forward] else { return nil }
            return Keys(back: backKey, forward: forwardKey)
        }
        let layout = Layout(brackets: keys("[", "]"), umlauts: keys("ö", "ä"))
        cachedLayout = (sourceID, layout)
        return layout
    }

    private static func currentLayoutID() -> String? {
        guard let source = TISCopyCurrentKeyboardLayoutInputSource()?.takeRetainedValue(),
              let idPointer = TISGetInputSourceProperty(source, kTISPropertyInputSourceID) else {
            return nil
        }
        return Unmanaged<CFString>.fromOpaque(idPointer).takeUnretainedValue() as String
    }
}
