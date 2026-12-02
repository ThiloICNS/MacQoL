import Foundation
import ServiceManagement

final class Settings {
    static let shared = Settings()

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
        static let plainTextPaste = "plainTextPaste"
        static let clipboardHistory = "clipboardHistory"
        static let screenTools = "screenTools"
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
            Keys.plainTextPaste: true,
            Keys.clipboardHistory: true,
            Keys.screenTools: true
        ])
    }

    var invertMouseScroll: Bool {
        get { defaults.bool(forKey: Keys.invertMouseScroll) }
        set { defaults.set(newValue, forKey: Keys.invertMouseScroll) }
    }

    var smoothMouseScroll: Bool {
        get { defaults.bool(forKey: Keys.smoothMouseScroll) }
        set { defaults.set(newValue, forKey: Keys.smoothMouseScroll) }
    }

    var mouseSideButtons: Bool {
        get { defaults.bool(forKey: Keys.mouseSideButtons) }
        set { defaults.set(newValue, forKey: Keys.mouseSideButtons) }
    }

    var doubleClickMaximize: Bool {
        get { defaults.bool(forKey: Keys.doubleClickMaximize) }
        set { defaults.set(newValue, forKey: Keys.doubleClickMaximize) }
    }

    var dragToSnap: Bool {
        get { defaults.bool(forKey: Keys.dragToSnap) }
        set { defaults.set(newValue, forKey: Keys.dragToSnap) }
    }

    var unsnapOnDrag: Bool {
        get { defaults.bool(forKey: Keys.unsnapOnDrag) }
        set { defaults.set(newValue, forKey: Keys.unsnapOnDrag) }
    }

    var modifierDrag: Bool {
        get { defaults.bool(forKey: Keys.modifierDrag) }
        set { defaults.set(newValue, forKey: Keys.modifierDrag) }
    }

    var snapShortcuts: Bool {
        get { defaults.bool(forKey: Keys.snapShortcuts) }
        set { defaults.set(newValue, forKey: Keys.snapShortcuts) }
    }

    var plainTextPaste: Bool {
        get { defaults.bool(forKey: Keys.plainTextPaste) }
        set { defaults.set(newValue, forKey: Keys.plainTextPaste) }
    }

    var clipboardHistory: Bool {
        get { defaults.bool(forKey: Keys.clipboardHistory) }
        set { defaults.set(newValue, forKey: Keys.clipboardHistory) }
    }

    var screenTools: Bool {
        get { defaults.bool(forKey: Keys.screenTools) }
        set { defaults.set(newValue, forKey: Keys.screenTools) }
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
        }
    }
}
