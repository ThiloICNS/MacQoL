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
        if let special = Self.specialKeys[Int(keyCode)] {
            return special.name
        }
        return Self.character(for: keyCode)?.uppercased() ?? "Key \(keyCode)"
    }

    /// For `NSMenuItem.keyEquivalent`, or nil if the key can't be shown in a menu.
    var menuKeyEquivalent: (key: String, modifiers: NSEvent.ModifierFlags)? {
        if let special = Self.specialKeys[Int(keyCode)] {
            return special.menuKey.map { ($0, modifierFlags) }
        }
        return Self.character(for: keyCode).map { ($0.lowercased(), modifierFlags) }
    }

    /// F1–F20 may be used without ⌘, ⌥ or ⌃.
    var isFunctionKey: Bool {
        Self.functionKeyCodes.contains(Int(keyCode))
    }

    // MARK: Key tables

    private struct SpecialKey {
        let name: String
        let menuKey: String?
    }

    private static let functionKeyCodes: [Int] = [
        kVK_F1, kVK_F2, kVK_F3, kVK_F4, kVK_F5, kVK_F6, kVK_F7, kVK_F8, kVK_F9, kVK_F10,
        kVK_F11, kVK_F12, kVK_F13, kVK_F14, kVK_F15, kVK_F16, kVK_F17, kVK_F18, kVK_F19, kVK_F20
    ]

    private static func character(fromUnicode value: Int) -> String {
        UnicodeScalar(UInt32(value)).map { String(Character($0)) } ?? ""
    }

    private static let specialKeys: [Int: SpecialKey] = {
        var keys: [Int: SpecialKey] = [
            kVK_Return: SpecialKey(name: "↩", menuKey: "\r"),
            kVK_ANSI_KeypadEnter: SpecialKey(name: "⌤", menuKey: character(fromUnicode: NSEnterCharacter)),
            kVK_Tab: SpecialKey(name: "⇥", menuKey: "\t"),
            kVK_Space: SpecialKey(name: "Space", menuKey: " "),
            kVK_Delete: SpecialKey(name: "⌫", menuKey: character(fromUnicode: NSBackspaceCharacter)),
            kVK_ForwardDelete: SpecialKey(name: "⌦", menuKey: character(fromUnicode: NSDeleteFunctionKey)),
            kVK_Escape: SpecialKey(name: "⎋", menuKey: "\u{1b}"),
            kVK_LeftArrow: SpecialKey(name: "←", menuKey: character(fromUnicode: NSLeftArrowFunctionKey)),
            kVK_RightArrow: SpecialKey(name: "→", menuKey: character(fromUnicode: NSRightArrowFunctionKey)),
            kVK_UpArrow: SpecialKey(name: "↑", menuKey: character(fromUnicode: NSUpArrowFunctionKey)),
            kVK_DownArrow: SpecialKey(name: "↓", menuKey: character(fromUnicode: NSDownArrowFunctionKey)),
            kVK_Home: SpecialKey(name: "↖", menuKey: character(fromUnicode: NSHomeFunctionKey)),
            kVK_End: SpecialKey(name: "↘", menuKey: character(fromUnicode: NSEndFunctionKey)),
            kVK_PageUp: SpecialKey(name: "⇞", menuKey: character(fromUnicode: NSPageUpFunctionKey)),
            kVK_PageDown: SpecialKey(name: "⇟", menuKey: character(fromUnicode: NSPageDownFunctionKey)),
            kVK_Help: SpecialKey(name: "Help", menuKey: character(fromUnicode: NSHelpFunctionKey))
        ]
        for (index, code) in functionKeyCodes.enumerated() {
            keys[code] = SpecialKey(name: "F\(index + 1)", menuKey: character(fromUnicode: NSF1FunctionKey + index))
        }
        return keys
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
    case extractText
    case pinArea
    case leftHalf
    case rightHalf
    case maximize
    case restore
    case center
    case previousDisplay
    case nextDisplay
    case togglePause

    enum Group: CaseIterable {
        case clipboardAndScreen
        case windows
        case general

        var title: String {
            switch self {
            case .clipboardAndScreen: return "Clipboard & Screen"
            case .windows: return "Windows"
            case .general: return "General"
            }
        }
    }

    var group: Group {
        switch self {
        case .clipboardHistory, .plainTextPaste, .extractText, .pinArea:
            return .clipboardAndScreen
        case .leftHalf, .rightHalf, .maximize, .restore, .center, .previousDisplay, .nextDisplay:
            return .windows
        case .togglePause:
            return .general
        }
    }

    var title: String {
        switch self {
        case .clipboardHistory: return "Clipboard History"
        case .plainTextPaste: return "Paste as Plain Text"
        case .extractText: return "Extract Text (OCR)"
        case .pinArea: return "Pin Screen Area"
        case .leftHalf: return "Left Half"
        case .rightHalf: return "Right Half"
        case .maximize: return "Maximize"
        case .restore: return "Restore Previous Size"
        case .center: return "Center"
        case .previousDisplay: return "Move to Previous Display"
        case .nextDisplay: return "Move to Next Display"
        case .togglePause: return "Pause / Resume MacQoL"
        }
    }

    var defaultCombo: KeyCombo? {
        let controlOption = UInt32(controlKey | optionKey)
        let commandShift = UInt32(cmdKey | shiftKey)
        let controlOptionCommand = UInt32(controlKey | optionKey | cmdKey)
        switch self {
        case .clipboardHistory: return KeyCombo(keyCode: UInt32(kVK_ANSI_V), carbonModifiers: controlOption)
        case .plainTextPaste: return KeyCombo(keyCode: UInt32(kVK_ANSI_V), carbonModifiers: commandShift)
        case .extractText: return KeyCombo(keyCode: UInt32(kVK_ANSI_2), carbonModifiers: commandShift)
        case .pinArea: return KeyCombo(keyCode: UInt32(kVK_ANSI_6), carbonModifiers: commandShift)
        case .leftHalf: return KeyCombo(keyCode: UInt32(kVK_LeftArrow), carbonModifiers: controlOption)
        case .rightHalf: return KeyCombo(keyCode: UInt32(kVK_RightArrow), carbonModifiers: controlOption)
        case .maximize: return KeyCombo(keyCode: UInt32(kVK_UpArrow), carbonModifiers: controlOption)
        case .restore: return KeyCombo(keyCode: UInt32(kVK_DownArrow), carbonModifiers: controlOption)
        case .center: return KeyCombo(keyCode: UInt32(kVK_ANSI_C), carbonModifiers: controlOption)
        case .previousDisplay: return KeyCombo(keyCode: UInt32(kVK_LeftArrow), carbonModifiers: controlOptionCommand)
        case .nextDisplay: return KeyCombo(keyCode: UInt32(kVK_RightArrow), carbonModifiers: controlOptionCommand)
        case .togglePause: return nil
        }
    }

    /// The feature switch that has to be on for this shortcut to be live (shown in Settings when it's off).
    var featureName: String? {
        switch self {
        case .clipboardHistory: return "Record clipboard history"
        case .plainTextPaste: return "Plain-text paste shortcut"
        case .extractText, .pinArea: return "Screen OCR & pin shortcuts"
        case .leftHalf, .rightHalf, .maximize, .restore, .center, .previousDisplay, .nextDisplay:
            return "Window snapping shortcuts"
        case .togglePause: return nil
        }
    }

    var isFeatureEnabled: Bool {
        switch self {
        case .clipboardHistory: return Settings.shared.clipboardHistory
        case .plainTextPaste: return Settings.shared.plainTextPaste
        case .extractText, .pinArea: return Settings.shared.screenTools
        case .leftHalf, .rightHalf, .maximize, .restore, .center, .previousDisplay, .nextDisplay:
            return Settings.shared.snapShortcuts
        case .togglePause: return true
        }
    }

    /// Stays live while MacQoL is paused or an excluded app is in front.
    var worksWhileSuspended: Bool {
        self == .togglePause
    }

    /// Acts on other apps (posts a keystroke or moves windows), which macOS only allows with Accessibility
    /// permission. Until it's granted these shortcuts aren't registered, so their keys reach apps unchanged.
    var needsAccessibility: Bool {
        switch self {
        case .plainTextPaste, .leftHalf, .rightHalf, .maximize, .restore, .center, .previousDisplay, .nextDisplay:
            return true
        case .clipboardHistory, .extractText, .pinArea, .togglePause:
            return false
        }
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
