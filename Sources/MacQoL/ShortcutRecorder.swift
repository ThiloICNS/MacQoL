import Carbon
import Cocoa
import SwiftUI

/// SwiftUI wrapper around `ShortcutRecorderView`.
struct ShortcutRecorder: NSViewRepresentable {
    var title: String
    var combo: KeyCombo?
    var onChange: (KeyCombo?) -> Void
    var onRecordingChange: (Bool) -> Void

    func makeNSView(context: Context) -> ShortcutRecorderView {
        let view = ShortcutRecorderView()
        update(view)
        return view
    }

    func updateNSView(_ view: ShortcutRecorderView, context: Context) {
        update(view)
    }

    private func update(_ view: ShortcutRecorderView) {
        view.onChange = onChange
        view.onRecordingChange = onRecordingChange
        view.setAccessibilityLabel("\(title) shortcut")
        if view.combo != combo {
            view.combo = combo
        }
    }
}

/// A field that records a keyboard shortcut: click it (or press Space while it's focused), then press the
/// combination. ⎋ cancels, ⌫ clears.
///
/// Recording ends on every way out: the field losing focus, its window losing key status or closing, the
/// app deactivating, or the field leaving its window. `onRecordingChange` reports each start and end exactly
/// once, so the caller can release MacQoL's global shortcuts while recording and restore them afterwards.
final class ShortcutRecorderView: NSView {
    var combo: KeyCombo? {
        didSet { refresh() }
    }
    var onChange: ((KeyCombo?) -> Void)?
    var onRecordingChange: ((Bool) -> Void)?

    private(set) var isRecording = false {
        didSet {
            guard isRecording != oldValue else { return }
            liveModifiers = []
            refresh()
            onRecordingChange?(isRecording)
        }
    }

    private static let shortcutModifiers: NSEvent.ModifierFlags = [.command, .option, .control, .shift]

    private var liveModifiers: NSEvent.ModifierFlags = []
    private let label = NSTextField(labelWithString: "")
    private let clearButton = NSButton()
    private var observers: [NSObjectProtocol] = []

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        setUp()
    }

    required init?(coder: NSCoder) {
        super.init(coder: coder)
        setUp()
    }

    deinit {
        observers.forEach(NotificationCenter.default.removeObserver)
        if isRecording {
            onRecordingChange?(false)
        }
    }

    private func setUp() {
        label.alignment = .center
        label.font = .systemFont(ofSize: NSFont.smallSystemFontSize + 1)
        label.lineBreakMode = .byTruncatingTail
        addSubview(label)

        clearButton.isBordered = false
        clearButton.image = NSImage(systemSymbolName: "xmark.circle.fill", accessibilityDescription: "Clear shortcut")
        clearButton.imagePosition = .imageOnly
        clearButton.contentTintColor = .tertiaryLabelColor
        clearButton.target = self
        clearButton.action = #selector(clearShortcut)
        addSubview(clearButton)

        setAccessibilityElement(true)
        setAccessibilityRole(.button)
        refresh()
    }

    // MARK: Appearance

    override var intrinsicContentSize: NSSize {
        NSSize(width: 150, height: 24)
    }

    override var acceptsFirstResponder: Bool { true }

    override var focusRingMaskBounds: NSRect { bounds }

    override func drawFocusRingMask() {
        NSBezierPath(roundedRect: bounds, xRadius: 6, yRadius: 6).fill()
    }

    override func layout() {
        super.layout()
        let buttonSize: CGFloat = 14
        clearButton.frame = NSRect(
            x: bounds.maxX - buttonSize - 6,
            y: floor((bounds.height - buttonSize) / 2),
            width: buttonSize,
            height: buttonSize
        )
        // Keep the text centred: reserve the button's width on both sides when it's shown
        let reserved: CGFloat = clearButton.isHidden ? 6 : buttonSize + 10
        let labelHeight = ceil(label.fittingSize.height)
        label.frame = NSRect(
            x: reserved,
            y: floor((bounds.height - labelHeight) / 2),
            width: max(0, bounds.width - 2 * reserved),
            height: labelHeight
        )
    }

    override func draw(_ dirtyRect: NSRect) {
        let inset: CGFloat = isRecording ? 1 : 0.5
        let path = NSBezierPath(roundedRect: bounds.insetBy(dx: inset, dy: inset), xRadius: 6, yRadius: 6)
        NSColor.controlBackgroundColor.setFill()
        path.fill()
        path.lineWidth = isRecording ? 2 : 1
        (isRecording ? NSColor.controlAccentColor : NSColor.separatorColor).setStroke()
        path.stroke()
    }

    private func refresh() {
        if isRecording {
            label.stringValue = liveModifiers.isEmpty ? "Type shortcut…" : KeyCombo.symbols(for: liveModifiers) + "…"
            label.textColor = .secondaryLabelColor
        } else if let combo {
            label.stringValue = combo.displayString
            label.textColor = .labelColor
        } else {
            label.stringValue = "Record Shortcut"
            label.textColor = .tertiaryLabelColor
        }
        clearButton.isHidden = isRecording || combo == nil
        setAccessibilityValue(label.stringValue)
        needsLayout = true
        needsDisplay = true
    }

    // MARK: Recording

    func startRecording() {
        guard !isRecording else { return }
        if window?.firstResponder !== self {
            window?.makeFirstResponder(self)
        }
        isRecording = true
    }

    func stopRecording() {
        isRecording = false
    }

    override func mouseDown(with event: NSEvent) {
        startRecording()
    }

    override func resignFirstResponder() -> Bool {
        stopRecording()
        return super.resignFirstResponder()
    }

    override func viewWillMove(toWindow newWindow: NSWindow?) {
        super.viewWillMove(toWindow: newWindow)
        observers.forEach(NotificationCenter.default.removeObserver)
        observers.removeAll()
        if newWindow == nil {
            stopRecording()
        }
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        guard let window else { return }
        let center = NotificationCenter.default
        let stop: (Notification) -> Void = { [weak self] _ in self?.stopRecording() }
        observers.append(center.addObserver(forName: NSWindow.didResignKeyNotification, object: window, queue: .main, using: stop))
        observers.append(center.addObserver(forName: NSWindow.willCloseNotification, object: window, queue: .main, using: stop))
        observers.append(center.addObserver(forName: NSApplication.didResignActiveNotification, object: nil, queue: .main, using: stop))
    }

    override func keyDown(with event: NSEvent) {
        if isRecording {
            record(event)
        } else if event.keyCode == UInt16(kVK_Space) || event.keyCode == UInt16(kVK_Return) {
            startRecording()
        } else {
            super.keyDown(with: event)
        }
    }

    /// ⌘-combinations arrive here before `keyDown`.
    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        guard isRecording, window?.firstResponder === self else {
            return super.performKeyEquivalent(with: event)
        }
        record(event)
        return true
    }

    override func flagsChanged(with event: NSEvent) {
        guard isRecording else {
            super.flagsChanged(with: event)
            return
        }
        liveModifiers = event.modifierFlags.intersection(Self.shortcutModifiers)
        refresh()
    }

    private func record(_ event: NSEvent) {
        let modifiers = event.modifierFlags.intersection(Self.shortcutModifiers)
        let keyCode = Int(event.keyCode)

        if modifiers.isEmpty && keyCode == kVK_Escape {
            stopRecording()
            return
        }
        if modifiers.isEmpty && (keyCode == kVK_Delete || keyCode == kVK_ForwardDelete) {
            stopRecording()
            onChange?(nil)
            return
        }

        let candidate = KeyCombo(keyCode: event.keyCode, modifierFlags: modifiers)
        // A shortcut without ⌘, ⌥ or ⌃ would swallow ordinary typing everywhere (function keys excepted)
        guard candidate.isFunctionKey || !modifiers.isDisjoint(with: [.command, .option, .control]) else {
            NSSound.beep()
            return
        }
        stopRecording()
        onChange?(candidate)
    }

    @objc private func clearShortcut() {
        onChange?(nil)
    }
}
