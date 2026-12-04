import ApplicationServices
import Carbon
import Cocoa

/// Global shortcuts via Carbon `RegisterEventHotKey`.
///
/// Unlike the old event-tap handling this needs no Accessibility permission, never sees ordinary
/// keystrokes, and can't be delayed by work on MacQoL's main thread. Registered hot keys should also keep
/// working while another app has Secure Input on, which blinds event taps (untested).
final class HotkeyManager: ShortcutRegistry {
    static let shared = HotkeyManager()
    static let signature: OSType = 0x4D514F4C // "MQOL"

    /// Called on the main thread when a shortcut is pressed. A held shortcut fires once.
    var onAction: ((HotkeyAction) -> Void)?

    private var eventHandler: EventHandlerRef?
    private var registered: [HotkeyAction: (combo: KeyCombo, ref: EventHotKeyRef)] = [:]
    private var failed: Set<HotkeyAction> = []
    /// When each currently held shortcut went down (cleared on release).
    private var heldSince: [HotkeyAction: CFAbsoluteTime] = [:]
    private var suspendCount = 0
    private var observers: [NSObjectProtocol] = []

    /// A press for a shortcut still marked as held is ignored (key repeat, or a re-fire while the keys are
    /// down), unless the mark is older than this: then the release was probably missed and it's a new press.
    private let staleHoldInterval: CFTimeInterval = 2.0

    var registeredActions: Set<HotkeyAction> {
        Set(registered.keys)
    }

    func start() {
        installEventHandlerIfNeeded()
        if observers.isEmpty {
            let center = NotificationCenter.default
            for name in [Settings.didChangeNotification, FeatureGate.didChangeNotification] {
                observers.append(center.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                    self?.refresh()
                })
            }
        }
        refresh()
    }

    // MARK: - ShortcutRegistry

    func registrationFailed(for action: HotkeyAction) -> Bool {
        failed.contains(action)
    }

    func suspend() {
        suspendCount += 1
        refresh()
    }

    func resume() {
        suspendCount = max(0, suspendCount - 1)
        refresh()
    }

    // MARK: - Registration

    /// Re-registers exactly the shortcuts that should be live right now, keeping unchanged active
    /// registrations intact so held keys (such as togglePause) still receive their release event.
    func refresh() {
        var desired: [HotkeyAction: KeyCombo] = [:]
        if suspendCount == 0 {
            let suspended = FeatureGate.shared.isSuspended
            let trusted = AXIsProcessTrusted()
            for action in HotkeyAction.allCases {
                guard action.isFeatureEnabled,
                      !suspended || action.worksWhileSuspended,
                      trusted || !action.needsAccessibility,
                      let combo = Settings.shared.shortcut(for: action) else {
                    continue
                }
                desired[action] = combo
            }
        }

        // Unregister any action no longer desired or whose key combo changed
        for (action, current) in registered where desired[action] != current.combo {
            UnregisterEventHotKey(current.ref)
            registered.removeValue(forKey: action)
            heldSince[action] = nil
        }

        failed.removeAll()
        for (action, combo) in desired {
            if registered[action] != nil {
                continue
            }
            var ref: EventHotKeyRef?
            let id = EventHotKeyID(signature: Self.signature, id: action.hotKeyID)
            let status = RegisterEventHotKey(combo.keyCode, combo.carbonModifiers, id, GetApplicationEventTarget(), 0, &ref)
            if status == noErr, let ref {
                registered[action] = (combo, ref)
            } else {
                failed.insert(action)
                NSLog("MacQoL: Couldn't register \(combo.displayString) for \(action.rawValue) (status \(status))")
            }
        }
        NotificationCenter.default.post(name: .macQoLHotkeysDidChange, object: nil)
    }

    /// A shortcut went down or up. Kept apart from the Carbon callback so it can be exercised directly.
    func handleHotKey(id: UInt32, pressed: Bool, at time: CFAbsoluteTime = CFAbsoluteTimeGetCurrent()) {
        guard let action = HotkeyAction(hotKeyID: id) else { return }
        guard pressed else {
            heldSince[action] = nil
            return
        }
        // Key repeat, or a re-fire while the keys are still down (e.g. if MacQoL's own synthetic ⌘V were
        // matched against a held ⌘⇧V): fire once per press.
        if let since = heldSince[action], time - since < staleHoldInterval {
            return
        }
        heldSince[action] = time
        onAction?(action)
    }

    private func installEventHandlerIfNeeded() {
        guard eventHandler == nil else { return }
        var eventTypes = [
            EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed)),
            EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyReleased))
        ]
        let status = InstallEventHandler(
            GetApplicationEventTarget(),
            hotKeyEventHandler,
            eventTypes.count,
            &eventTypes,
            Unmanaged.passUnretained(self).toOpaque(),
            &eventHandler
        )
        if status != noErr {
            NSLog("MacQoL: Couldn't install the hot key handler (status \(status))")
        }
    }
}

/// Carbon callback for shortcut presses and releases (main thread).
private func hotKeyEventHandler(
    _ nextHandler: EventHandlerCallRef?,
    _ event: EventRef?,
    _ userData: UnsafeMutableRawPointer?
) -> OSStatus {
    guard let event, let userData else { return OSStatus(eventNotHandledErr) }
    var hotKeyID = EventHotKeyID()
    let status = GetEventParameter(
        event,
        EventParamName(kEventParamDirectObject),
        EventParamType(typeEventHotKeyID),
        nil,
        MemoryLayout<EventHotKeyID>.size,
        nil,
        &hotKeyID
    )
    guard status == noErr, hotKeyID.signature == HotkeyManager.signature else {
        return OSStatus(eventNotHandledErr)
    }
    let manager = Unmanaged<HotkeyManager>.fromOpaque(userData).takeUnretainedValue()
    manager.handleHotKey(id: hotKeyID.id, pressed: GetEventKind(event) == UInt32(kEventHotKeyPressed))
    return noErr
}
