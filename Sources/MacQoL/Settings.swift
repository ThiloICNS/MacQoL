import Foundation
import ServiceManagement

/// An external display, known again when it's reconnected.
struct ExternalDisplay: Identifiable, Equatable {
    /// Its vendor, model and serial number.
    let id: String
    let name: String

    static func == (a: ExternalDisplay, b: ExternalDisplay) -> Bool {
        a.id == b.id
    }
}

final class Settings {
    static let shared = Settings()

    /// Posted (on the calling thread, which is always main) after any setting changes.
    static let didChangeNotification = Notification.Name("MacQoL.SettingsDidChange")

    private let defaults = UserDefaults.standard

    private enum Keys {
        static let invertMouseScroll = "invertMouseScroll"
        static let smoothMouseScroll = "smoothMouseScroll"
        static let mouseSideButtons = "mouseSideButtons"
        static let doubleClickMaximize = "doubleClickMaximize"
        static let dragToSnap = "dragToSnap"
        static let unsnapOnDrag = "unsnapOnDrag"
        static let modifierDrag = "modifierDrag"
        static let snapShortcuts = "snapShortcuts"
        static let cycleSnapSizes = "cycleSnapSizes"
        static let plainTextPaste = "plainTextPaste"
        static let clipboardHistory = "clipboardHistory"
        static let screenTools = "screenTools"
        static let scratchpad = "scratchpad"
        static let dropShelfShake = "dropShelfShake"
        static let excludedBundleIDs = "excludedBundleIDs"
        static let skipClipboardHistoryForExcludedApps = "skipClipboardHistoryForExcludedApps"
        static let shortcutPrefix = "shortcut."
        static let appPrefix = "app."
        static let layoutsForDisplays = "layoutsForDisplays"
        static let textRecognitionBuild = "textRecognitionBuild"
    }

    private init() {
        defaults.register(defaults: [
            Keys.invertMouseScroll: true,
            Keys.smoothMouseScroll: true,
            Keys.mouseSideButtons: true,
            Keys.doubleClickMaximize: true,
            Keys.dragToSnap: true,
            Keys.unsnapOnDrag: true,
            Keys.modifierDrag: true,
            Keys.snapShortcuts: true,
            Keys.cycleSnapSizes: true,
            Keys.plainTextPaste: true,
            Keys.clipboardHistory: true,
            Keys.screenTools: true,
            Keys.scratchpad: true,
            Keys.dropShelfShake: true,
            Keys.skipClipboardHistoryForExcludedApps: true
        ])
    }

    private func setBool(_ value: Bool, forKey key: String) {
        defaults.set(value, forKey: key)
        didChange()
    }

    private func didChange() {
        NotificationCenter.default.post(name: Self.didChangeNotification, object: nil)
    }

    var invertMouseScroll: Bool {
        get { defaults.bool(forKey: Keys.invertMouseScroll) }
        set { setBool(newValue, forKey: Keys.invertMouseScroll) }
    }

    var smoothMouseScroll: Bool {
        get { defaults.bool(forKey: Keys.smoothMouseScroll) }
        set { setBool(newValue, forKey: Keys.smoothMouseScroll) }
    }

    var mouseSideButtons: Bool {
        get { defaults.bool(forKey: Keys.mouseSideButtons) }
        set { setBool(newValue, forKey: Keys.mouseSideButtons) }
    }

    var doubleClickMaximize: Bool {
        get { defaults.bool(forKey: Keys.doubleClickMaximize) }
        set { setBool(newValue, forKey: Keys.doubleClickMaximize) }
    }

    var dragToSnap: Bool {
        get { defaults.bool(forKey: Keys.dragToSnap) }
        set { setBool(newValue, forKey: Keys.dragToSnap) }
    }

    var unsnapOnDrag: Bool {
        get { defaults.bool(forKey: Keys.unsnapOnDrag) }
        set { setBool(newValue, forKey: Keys.unsnapOnDrag) }
    }

    var modifierDrag: Bool {
        get { defaults.bool(forKey: Keys.modifierDrag) }
        set { setBool(newValue, forKey: Keys.modifierDrag) }
    }

    var snapShortcuts: Bool {
        get { defaults.bool(forKey: Keys.snapShortcuts) }
        set { setBool(newValue, forKey: Keys.snapShortcuts) }
    }

    /// Repeating Left/Right Half steps through ½ → ⅔ → ⅓ of the screen.
    var cycleSnapSizes: Bool {
        get { defaults.bool(forKey: Keys.cycleSnapSizes) }
        set { setBool(newValue, forKey: Keys.cycleSnapSizes) }
    }

    var plainTextPaste: Bool {
        get { defaults.bool(forKey: Keys.plainTextPaste) }
        set { setBool(newValue, forKey: Keys.plainTextPaste) }
    }

    var clipboardHistory: Bool {
        get { defaults.bool(forKey: Keys.clipboardHistory) }
        set { setBool(newValue, forKey: Keys.clipboardHistory) }
    }

    var screenTools: Bool {
        get { defaults.bool(forKey: Keys.screenTools) }
        set { setBool(newValue, forKey: Keys.screenTools) }
    }

    var scratchpad: Bool {
        get { defaults.bool(forKey: Keys.scratchpad) }
        set { setBool(newValue, forKey: Keys.scratchpad) }
    }

    var dropShelfShake: Bool {
        get { defaults.bool(forKey: Keys.dropShelfShake) }
        set { setBool(newValue, forKey: Keys.dropShelfShake) }
    }

    var launchAtLogin: Bool {
        get {
            SMAppService.mainApp.status == .enabled
        }
        set {
            do {
                if newValue {
                    try SMAppService.mainApp.register()
                } else {
                    try SMAppService.mainApp.unregister()
                }
            } catch {
                NSLog("MacQoL: Failed to update Launch at Login: \(error.localizedDescription)")
            }
            didChange()
        }
    }

    /// The macOS build for which text recognition has been prepared (see `TextRecognitionWarmUp`). Not a setting, so
    /// changing it isn't announced.
    var textRecognitionBuild: String? {
        get { defaults.string(forKey: Keys.textRecognitionBuild) }
        set { defaults.set(newValue, forKey: Keys.textRecognitionBuild) }
    }

    // MARK: - Excluded apps

    /// Bundle identifiers of apps in which MacQoL's shortcuts and mouse/window features are off
    /// while the app is in front.
    var excludedBundleIDs: [String] {
        get { defaults.stringArray(forKey: Keys.excludedBundleIDs) ?? [] }
        set {
            defaults.set(newValue, forKey: Keys.excludedBundleIDs)
            didChange()
        }
    }

    /// Copies made in an excluded app stay out of the clipboard history (people often exclude exactly
    /// the apps whose clipboard content is sensitive).
    var skipClipboardHistoryForExcludedApps: Bool {
        get { defaults.bool(forKey: Keys.skipClipboardHistoryForExcludedApps) }
        set { setBool(newValue, forKey: Keys.skipClipboardHistoryForExcludedApps) }
    }

    // MARK: - Shortcuts

    /// The shortcut for `action`, or nil if it has none. Stored as: no key = the default,
    /// an empty dictionary = cleared, otherwise a `KeyCombo` dictionary.
    func shortcut(for action: HotkeyAction) -> KeyCombo? {
        // An app shortcut without an app leaves its combination free for apps and other shortcuts
        if action.isAppShortcut && app(for: action) == nil {
            return nil
        }
        if let stored = defaults.dictionary(forKey: Keys.shortcutPrefix + action.rawValue) {
            return KeyCombo(dictionary: stored)
        }
        guard let combo = action.defaultCombo else { return nil }
        // A default added in a later version gives way to a combination the user already chose for another
        // action (otherwise one of the two would fail to register)
        let chosenElsewhere = HotkeyAction.allCases.contains { $0 != action && customShortcut(for: $0) == combo }
        return chosenElsewhere ? nil : combo
    }

    /// The combination the user set for `action`, if any (not its default).
    private func customShortcut(for action: HotkeyAction) -> KeyCombo? {
        defaults.dictionary(forKey: Keys.shortcutPrefix + action.rawValue).flatMap { KeyCombo(dictionary: $0) }
    }

    func setShortcut(_ combo: KeyCombo?, for action: HotkeyAction) {
        let key = Keys.shortcutPrefix + action.rawValue
        if combo == action.defaultCombo {
            defaults.removeObject(forKey: key)
        } else {
            defaults.set(combo?.dictionary ?? [:], forKey: key)
        }
        didChange()
    }

    func resetAllShortcuts() {
        for action in HotkeyAction.allCases {
            defaults.removeObject(forKey: Keys.shortcutPrefix + action.rawValue)
        }
        didChange()
    }

    // MARK: - Layouts

    /// Which saved layout to apply when an external display is connected: by the display's id, its name and
    /// the layout's id (`WorkspaceSnapshot.id`). For certain displays only, so that connecting a projector
    /// doesn't put windows on it.
    private var layoutsForDisplays: [String: [String: String]] {
        defaults.dictionary(forKey: Keys.layoutsForDisplays) as? [String: [String: String]] ?? [:]
    }

    /// The layout to apply when `display` is connected, if any. It may since have been deleted.
    func layout(for display: ExternalDisplay) -> UUID? {
        layoutsForDisplays[display.id]?["layout"].flatMap(UUID.init(uuidString:))
    }

    func setLayout(_ layout: UUID?, for display: ExternalDisplay) {
        var all = layoutsForDisplays
        all[display.id] = layout.map { ["name": display.name, "layout": $0.uuidString] }
        defaults.set(all, forKey: Keys.layoutsForDisplays)
        didChange()
    }

    /// The displays that have a layout, by name.
    var displaysWithLayout: [ExternalDisplay] {
        layoutsForDisplays
            .map { ExternalDisplay(id: $0.key, name: $0.value["name"] ?? "") }
            .sorted { ($0.name, $0.id) < ($1.name, $1.id) }
    }

    // MARK: - App shortcuts

    /// The app that `action`, an app shortcut, brings to the front (its bundle identifier), or nil if none has
    /// been picked. Each shortcut stores its own app, so taking one away doesn't shift the others.
    func app(for action: HotkeyAction) -> String? {
        action.isAppShortcut ? defaults.string(forKey: Keys.appPrefix + action.rawValue) : nil
    }

    /// Picks the app for `action`. Nil takes it away, along with a combination chosen for it: the next app
    /// there starts with the default one.
    func setApp(_ bundleID: String?, for action: HotkeyAction) {
        guard action.isAppShortcut else { return }
        if let bundleID {
            defaults.set(bundleID, forKey: Keys.appPrefix + action.rawValue)
        } else {
            defaults.removeObject(forKey: Keys.appPrefix + action.rawValue)
            defaults.removeObject(forKey: Keys.shortcutPrefix + action.rawValue)
        }
        didChange()
    }
}
