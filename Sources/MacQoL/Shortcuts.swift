import Carbon
import Cocoa

// MARK: - Key combination

/// A keyboard shortcut: a virtual key code plus Carbon modifier flags (`cmdKey`, `optionKey`, ...).
struct KeyCombo: Equatable, Hashable {
    let keyCode: UInt32
    let carbonModifiers: UInt32

    init(keyCode: UInt32, carbonModifiers: UInt32) {
        self.keyCode = keyCode
        self.carbonModifiers = carbonModifiers
    }

    init(keyCode: UInt16, modifierFlags: NSEvent.ModifierFlags) {
        var modifiers: UInt32 = 0
        if modifierFlags.contains(.control) { modifiers |= UInt32(controlKey) }
        if modifierFlags.contains(.option) { modifiers |= UInt32(optionKey) }
        if modifierFlags.contains(.shift) { modifiers |= UInt32(shiftKey) }
        if modifierFlags.contains(.command) { modifiers |= UInt32(cmdKey) }
        self.init(keyCode: UInt32(keyCode), carbonModifiers: modifiers)
    }

    init?(dictionary: [String: Any]) {
        guard let keyCode = dictionary["keyCode"] as? Int,
              let modifiers = dictionary["modifiers"] as? Int else {
            return nil
        }
        self.init(keyCode: UInt32(keyCode), carbonModifiers: UInt32(modifiers))
    }

    /// For UserDefaults.
    var dictionary: [String: Int] {
        ["keyCode": Int(keyCode), "modifiers": Int(carbonModifiers)]
    }

    var modifierFlags: NSEvent.ModifierFlags {
        var flags: NSEvent.ModifierFlags = []
        if carbonModifiers & UInt32(controlKey) != 0 { flags.insert(.control) }
        if carbonModifiers & UInt32(optionKey) != 0 { flags.insert(.option) }
        if carbonModifiers & UInt32(shiftKey) != 0 { flags.insert(.shift) }
        if carbonModifiers & UInt32(cmdKey) != 0 { flags.insert(.command) }
        return flags
    }

    /// e.g. "⌃⌥V". Main thread only (reads the current keyboard layout).
    var displayString: String {
        Self.symbols(for: modifierFlags) + keyName
    }

    /// Modifier symbols in the order macOS menus use.
    static func symbols(for flags: NSEvent.ModifierFlags) -> String {
        var symbols = ""
        if flags.contains(.control) { symbols += "⌃" }
        if flags.contains(.option) { symbols += "⌥" }
        if flags.contains(.shift) { symbols += "⇧" }
        if flags.contains(.command) { symbols += "⌘" }
        return symbols
    }

    /// The key's label on the current keyboard layout (e.g. "Z" for key code 16 on a German layout).
    var keyName: String {
        if let special = Self.specialKeyNames[Int(keyCode)] {
            return special
        }
        return Self.character(for: keyCode)?.uppercased() ?? "Key \(keyCode)"
    }

    /// F1–F20 may be used without ⌘, ⌥ or ⌃.
    var isFunctionKey: Bool {
        Self.functionKeyCodes.contains(Int(keyCode))
    }

    // MARK: Key tables

    private static let functionKeyCodes: [Int] = [
        kVK_F1, kVK_F2, kVK_F3, kVK_F4, kVK_F5, kVK_F6, kVK_F7, kVK_F8, kVK_F9, kVK_F10,
        kVK_F11, kVK_F12, kVK_F13, kVK_F14, kVK_F15, kVK_F16, kVK_F17, kVK_F18, kVK_F19, kVK_F20
    ]

    private static let specialKeyNames: [Int: String] = {
        var names: [Int: String] = [
            kVK_Return: "↩",
            kVK_ANSI_KeypadEnter: "⌤",
            kVK_Tab: "⇥",
            kVK_Space: "Space",
            kVK_Delete: "⌫",
            kVK_ForwardDelete: "⌦",
            kVK_Escape: "⎋",
            kVK_LeftArrow: "←",
            kVK_RightArrow: "→",
            kVK_UpArrow: "↑",
            kVK_DownArrow: "↓",
            kVK_Home: "↖",
            kVK_End: "↘",
            kVK_PageUp: "⇞",
            kVK_PageDown: "⇟",
            kVK_Help: "Help"
        ]
        for (index, code) in functionKeyCodes.enumerated() {
            names[code] = "F\(index + 1)"
        }
        return names
    }()

    /// The character a key produces on the current keyboard layout, without modifiers.
    /// Main thread only (Text Input Sources APIs).
    static func character(for keyCode: UInt32) -> String? {
        if let character = character(for: keyCode, source: TISCopyCurrentKeyboardLayoutInputSource()?.takeRetainedValue()) {
            return character
        }
        // e.g. while a non-Latin input method is active
        return character(for: keyCode, source: TISCopyCurrentASCIICapableKeyboardLayoutInputSource()?.takeRetainedValue())
    }

    private static func character(for keyCode: UInt32, source: TISInputSource?) -> String? {
        guard let source,
              let layoutPointer = TISGetInputSourceProperty(source, kTISPropertyUnicodeKeyLayoutData) else {
            return nil
        }
        let layoutData = Unmanaged<CFData>.fromOpaque(layoutPointer).takeUnretainedValue() as Data
        var deadKeyState: UInt32 = 0
        var characters = [UniChar](repeating: 0, count: 4)
        var length = 0
        let status = layoutData.withUnsafeBytes { buffer -> OSStatus in
            guard let base = buffer.baseAddress else { return OSStatus(paramErr) }
            return UCKeyTranslate(
                base.assumingMemoryBound(to: UCKeyboardLayout.self),
                UInt16(keyCode),
                UInt16(kUCKeyActionDisplay),
                0,
                UInt32(LMGetKbdType()),
                OptionBits(kUCKeyTranslateNoDeadKeysMask),
                &deadKeyState,
                characters.count,
                &length,
                &characters
            )
        }
        guard status == noErr, length > 0 else { return nil }
        let string = String(utf16CodeUnits: characters, count: length)
        return string.trimmingCharacters(in: .whitespacesAndNewlines.union(.controlCharacters)).isEmpty ? nil : string
    }
}

// MARK: - Actions

/// Everything MacQoL can bind to a global shortcut.
enum HotkeyAction: String, CaseIterable {
    case clipboardHistory
    case plainTextPaste
    case toggleScratchpad
    case toggleDropShelf
    case extractText
    case pinArea
    case pinAreaLive
    case pickColor
    case screenRuler
    case leftHalf
    case rightHalf
    case topHalf
    case bottomHalf
    case leftThird
    case centerThird
    case rightThird
    case leftTwoThirds
    case rightTwoThirds
    case topLeftQuarter
    case topRightQuarter
    case bottomLeftQuarter
    case bottomRightQuarter
    case maximize
    case restore
    case center
    case previousDisplay
    case nextDisplay
    case applyWorkspace1
    case applyWorkspace2
    case applyWorkspace3
    case openApp1
    case openApp2
    case openApp3
    case openApp4
    case openApp5
    case openApp6
    case openApp7
    case openApp8
    case openApp9
    case togglePause

    enum Group: CaseIterable {
        case apps
        case clipboardAndScreen
        case windows
        case general

        var title: String {
            switch self {
            case .apps: return "Apps"
            case .clipboardAndScreen: return "Clipboard, Notes & Screen"
            case .windows: return "Windows & Layouts"
            case .general: return "General"
            }
        }
    }

    /// Shortcuts that move or resize windows.
    var isWindowAction: Bool {
        switch self {
        case .leftHalf, .rightHalf, .topHalf, .bottomHalf,
             .leftThird, .centerThird, .rightThird, .leftTwoThirds, .rightTwoThirds,
             .topLeftQuarter, .topRightQuarter, .bottomLeftQuarter, .bottomRightQuarter,
             .maximize, .restore, .center, .previousDisplay, .nextDisplay,
             .applyWorkspace1, .applyWorkspace2, .applyWorkspace3:
            return true
        case .clipboardHistory, .plainTextPaste, .toggleScratchpad, .toggleDropShelf,
             .extractText, .pinArea, .pinAreaLive, .pickColor, .screenRuler, .togglePause,
             .openApp1, .openApp2, .openApp3, .openApp4, .openApp5,
             .openApp6, .openApp7, .openApp8, .openApp9:
            return false
        }
    }

    /// Shortcuts that bring an app the user picked to the front (`Settings.app(for:)`). Without an app they
    /// have no combination, so their keys stay free.
    var isAppShortcut: Bool {
        Self.appShortcuts.contains(self)
    }

    static let appShortcuts: [HotkeyAction] = [
        .openApp1, .openApp2, .openApp3, .openApp4, .openApp5, .openApp6, .openApp7, .openApp8, .openApp9
    ]

    var group: Group {
        if isWindowAction {
            return .windows
        }
        if isAppShortcut {
            return .apps
        }
        return self == .togglePause ? .general : .clipboardAndScreen
    }

    var title: String {
        switch self {
        case .clipboardHistory: return "Clipboard History"
        case .plainTextPaste: return "Paste as Plain Text"
        case .toggleScratchpad: return "Scratchpad"
        case .toggleDropShelf: return "Drop Shelf"
        case .extractText: return "Extract Text or QR Code"
        case .pinArea: return "Pin Screen Area"
        case .pinAreaLive: return "Pin Screen Area Live"
        case .pickColor: return "Pick Color"
        case .screenRuler: return "Screen Ruler"
        case .leftHalf: return "Left Half"
        case .rightHalf: return "Right Half"
        case .topHalf: return "Top Half"
        case .bottomHalf: return "Bottom Half"
        case .leftThird: return "Left Third"
        case .centerThird: return "Center Third"
        case .rightThird: return "Right Third"
        case .leftTwoThirds: return "Left Two Thirds"
        case .rightTwoThirds: return "Right Two Thirds"
        case .topLeftQuarter: return "Top Left Quarter"
        case .topRightQuarter: return "Top Right Quarter"
        case .bottomLeftQuarter: return "Bottom Left Quarter"
        case .bottomRightQuarter: return "Bottom Right Quarter"
        case .maximize: return "Maximize"
        case .restore: return "Restore Previous Size"
        case .center: return "Center"
        case .previousDisplay: return "Move to Previous Display"
        case .nextDisplay: return "Move to Next Display"
        case .applyWorkspace1: return "Apply Saved Layout 1"
        case .applyWorkspace2: return "Apply Saved Layout 2"
        case .applyWorkspace3: return "Apply Saved Layout 3"
        // Not the app's name: titles also go into the copied diagnostics. Settings shows the name.
        case .openApp1: return "App Shortcut 1"
        case .openApp2: return "App Shortcut 2"
        case .openApp3: return "App Shortcut 3"
        case .openApp4: return "App Shortcut 4"
        case .openApp5: return "App Shortcut 5"
        case .openApp6: return "App Shortcut 6"
        case .openApp7: return "App Shortcut 7"
        case .openApp8: return "App Shortcut 8"
        case .openApp9: return "App Shortcut 9"
        case .togglePause: return "Pause / Resume MacQoL"
        }
    }

    var defaultCombo: KeyCombo? {
        let controlOption = UInt32(controlKey | optionKey)
        let controlOptionShift = UInt32(controlKey | optionKey | shiftKey)
        let commandShift = UInt32(cmdKey | shiftKey)
        let controlOptionCommand = UInt32(controlKey | optionKey | cmdKey)
        switch self {
        case .clipboardHistory: return KeyCombo(keyCode: UInt32(kVK_ANSI_V), carbonModifiers: controlOption)
        case .plainTextPaste: return KeyCombo(keyCode: UInt32(kVK_ANSI_V), carbonModifiers: commandShift)
        case .toggleScratchpad: return KeyCombo(keyCode: UInt32(kVK_ANSI_N), carbonModifiers: controlOption)
        case .toggleDropShelf: return KeyCombo(keyCode: UInt32(kVK_ANSI_D), carbonModifiers: controlOption)
        case .extractText: return KeyCombo(keyCode: UInt32(kVK_ANSI_2), carbonModifiers: commandShift)
        case .pinArea: return KeyCombo(keyCode: UInt32(kVK_ANSI_6), carbonModifiers: commandShift)
        case .pinAreaLive: return KeyCombo(keyCode: UInt32(kVK_ANSI_6), carbonModifiers: commandShift | UInt32(optionKey))
        case .pickColor: return KeyCombo(keyCode: UInt32(kVK_ANSI_P), carbonModifiers: controlOption)
        // Not ⇧⌘7: on German-style layouts that's ⌘/ (toggle comment in Xcode, VS Code and JetBrains IDEs)
        case .screenRuler: return KeyCombo(keyCode: UInt32(kVK_ANSI_M), carbonModifiers: controlOption)
        case .leftHalf: return KeyCombo(keyCode: UInt32(kVK_LeftArrow), carbonModifiers: controlOption)
        case .rightHalf: return KeyCombo(keyCode: UInt32(kVK_RightArrow), carbonModifiers: controlOption)
        case .topHalf: return KeyCombo(keyCode: UInt32(kVK_UpArrow), carbonModifiers: controlOptionShift)
        case .bottomHalf: return KeyCombo(keyCode: UInt32(kVK_DownArrow), carbonModifiers: controlOptionShift)
        // Quarters and the center third as in Rectangle; the other thirds are reached by repeating a half
        case .topLeftQuarter: return KeyCombo(keyCode: UInt32(kVK_ANSI_U), carbonModifiers: controlOption)
        case .topRightQuarter: return KeyCombo(keyCode: UInt32(kVK_ANSI_I), carbonModifiers: controlOption)
        case .bottomLeftQuarter: return KeyCombo(keyCode: UInt32(kVK_ANSI_J), carbonModifiers: controlOption)
        case .bottomRightQuarter: return KeyCombo(keyCode: UInt32(kVK_ANSI_K), carbonModifiers: controlOption)
        case .centerThird: return KeyCombo(keyCode: UInt32(kVK_ANSI_F), carbonModifiers: controlOption)
        case .leftThird, .rightThird, .leftTwoThirds, .rightTwoThirds: return nil
        case .maximize: return KeyCombo(keyCode: UInt32(kVK_UpArrow), carbonModifiers: controlOption)
        case .restore: return KeyCombo(keyCode: UInt32(kVK_DownArrow), carbonModifiers: controlOption)
        case .center: return KeyCombo(keyCode: UInt32(kVK_ANSI_C), carbonModifiers: controlOption)
        case .previousDisplay: return KeyCombo(keyCode: UInt32(kVK_LeftArrow), carbonModifiers: controlOptionCommand)
        case .nextDisplay: return KeyCombo(keyCode: UInt32(kVK_RightArrow), carbonModifiers: controlOptionCommand)
        case .applyWorkspace1, .applyWorkspace2, .applyWorkspace3: return nil
        case .openApp1: return KeyCombo(keyCode: UInt32(kVK_ANSI_1), carbonModifiers: controlOption)
        case .openApp2: return KeyCombo(keyCode: UInt32(kVK_ANSI_2), carbonModifiers: controlOption)
        case .openApp3: return KeyCombo(keyCode: UInt32(kVK_ANSI_3), carbonModifiers: controlOption)
        case .openApp4: return KeyCombo(keyCode: UInt32(kVK_ANSI_4), carbonModifiers: controlOption)
        case .openApp5: return KeyCombo(keyCode: UInt32(kVK_ANSI_5), carbonModifiers: controlOption)
        case .openApp6: return KeyCombo(keyCode: UInt32(kVK_ANSI_6), carbonModifiers: controlOption)
        case .openApp7: return KeyCombo(keyCode: UInt32(kVK_ANSI_7), carbonModifiers: controlOption)
        case .openApp8: return KeyCombo(keyCode: UInt32(kVK_ANSI_8), carbonModifiers: controlOption)
        case .openApp9: return KeyCombo(keyCode: UInt32(kVK_ANSI_9), carbonModifiers: controlOption)
        case .togglePause: return nil
        }
    }

    /// The feature switch that has to be on for this shortcut to be live (shown in Settings when it's off).
    var featureName: String? {
        switch self {
        case .applyWorkspace1, .applyWorkspace2, .applyWorkspace3:
            return nil
        default:
            break
        }
        if isWindowAction {
            return "Window snapping shortcuts"
        }
        switch self {
        case .clipboardHistory: return "Record clipboard history"
        case .plainTextPaste: return "Plain-text paste shortcut"
        case .toggleScratchpad: return "Floating scratchpad shortcut"
        case .extractText, .pinArea, .pinAreaLive, .pickColor, .screenRuler:
            return "Screen tool shortcuts (OCR, pin, color picker, ruler)"
        default: return nil
        }
    }

    var isFeatureEnabled: Bool {
        switch self {
        case .applyWorkspace1, .applyWorkspace2, .applyWorkspace3:
            return true
        default:
            break
        }
        if isWindowAction {
            return Settings.shared.snapShortcuts
        }
        switch self {
        case .clipboardHistory: return Settings.shared.clipboardHistory
        case .plainTextPaste: return Settings.shared.plainTextPaste
        case .toggleScratchpad: return Settings.shared.scratchpad
        case .extractText, .pinArea, .pinAreaLive, .pickColor, .screenRuler: return Settings.shared.screenTools
        default: return true
        }
    }

    /// Stays live while MacQoL is paused or an excluded app is in front.
    var worksWhileSuspended: Bool {
        self == .togglePause
    }

    /// Acts on other apps (posts a keystroke or moves windows), which macOS only allows with Accessibility
    /// permission. Until it's granted these shortcuts aren't registered, so their keys reach apps unchanged.
    var needsAccessibility: Bool {
        isWindowAction || self == .plainTextPaste
    }

    /// Stable numeric ID for `RegisterEventHotKey`.
    var hotKeyID: UInt32 {
        UInt32((Self.allCases.firstIndex(of: self) ?? 0) + 1)
    }

    init?(hotKeyID: UInt32) {
        let index = Int(hotKeyID) - 1
        guard Self.allCases.indices.contains(index) else { return nil }
        self = Self.allCases[index]
    }
}

// MARK: - What the Settings window sees of the hot key system

extension Notification.Name {
    /// Posted after MacQoL's global shortcuts were (re-)registered.
    static let macQoLHotkeysDidChange = Notification.Name("MacQoL.HotkeysDidChange")
}

/// A protocol, so the Settings window can be built (and rendered in tests) without registering
/// real global shortcuts.
protocol ShortcutRegistry: AnyObject {
    func registrationFailed(for action: HotkeyAction) -> Bool
    /// Releases all global shortcuts while a shortcut field records, so the field receives the keys.
    func suspend()
    func resume()
}
