import ApplicationServices
import Cocoa
import SwiftUI
import UniformTypeIdentifiers

// MARK: - Window

/// The Settings window, opened from the menu bar menu. SwiftUI content in a plain AppKit window, because
/// MacQoL is an accessory app without a SwiftUI app lifecycle.
final class SettingsWindowController: NSObject, NSWindowDelegate {
    static let shared = SettingsWindowController()

    private var window: NSWindow?
    /// The app that was in front before Settings opened; it gets focus back when Settings closes.
    private weak var appToReactivate: NSRunningApplication?

    /// The window's size when there's room for it; on smaller screens it starts smaller and its form scrolls.
    static let idealContentSize = NSSize(width: 560, height: 830)

    func show(registry: ShortcutRegistry) {
        let window: NSWindow
        if let existing = self.window {
            window = existing
        } else {
            window = Self.makeWindow(registry: registry)
            window.delegate = self
            self.window = window
        }
        // Fit the screen being worked on: the window is reused and may last have been on another display
        let mouse = NSEvent.mouseLocation
        if let screen = NSScreen.screens.first(where: { NSMouseInRect(mouse, $0.frame, false) }) ?? NSScreen.main {
            Self.place(window, within: screen.visibleFrame)
        }
        if !NSApp.isActive {
            appToReactivate = NSWorkspace.shared.frontmostApplication
        }
        // The system may hold back an accessory app's activation (then the window opened behind other
        // apps' windows and took a second click): ask for it, and bring the window up regardless.
        NSApp.activate(ignoringOtherApps: true)
        window.makeKeyAndOrderFront(nil)
        window.orderFrontRegardless()
    }

    /// Builds the window. Separate from `show` so tests can create it offscreen.
    static func makeWindow(registry: ShortcutRegistry) -> NSWindow {
        let model = SettingsModel(registry: registry)
        let hosting = NSHostingController(rootView: SettingsView(model: model))
        // The window only takes the content's minimum size; its height is left to the screen and the user
        hosting.sizingOptions = [.minSize]
        let window = SettingsWindow(contentViewController: hosting)
        window.title = "MacQoL Settings"
        window.styleMask = [.titled, .closable, .resizable]
        window.isReleasedWhenClosed = false
        window.setContentSize(idealContentSize)
        model.hostWindow = window
        return window
    }

    /// Shrinks `window` to fit `visible` if it's too big, and moves it fully inside if it isn't already.
    static func place(_ window: NSWindow, within visible: CGRect) {
        let area = visible.insetBy(dx: 8, dy: 8)
        var frame = window.frame
        frame.size.width = max(window.minSize.width, min(frame.width, area.width))
        frame.size.height = max(window.minSize.height, min(frame.height, area.height))
        if !area.contains(frame) {
            frame.origin = CGPoint(x: area.midX - frame.width / 2, y: area.midY - frame.height / 2)
        }
        window.setFrame(frame, display: false)
    }

    func windowWillClose(_ notification: Notification) {
        // Ends a recording in progress, which brings the global shortcuts back
        window?.makeFirstResponder(nil)
        // An accessory app keeps focus after its last window closes; hand it back
        if let app = appToReactivate, app != NSRunningApplication.current {
            app.activate()
        }
        appToReactivate = nil
    }
}

/// Closes with ⌘W: an accessory app has no menu bar to provide it.
private final class SettingsWindow: NSWindow {
    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        if super.performKeyEquivalent(with: event) {
            return true
        }
        let modifiers = event.modifierFlags.intersection([.command, .option, .control, .shift])
        if modifiers == .command, event.charactersIgnoringModifiers?.lowercased() == "w" {
            performClose(nil)
            return true
        }
        return false
    }
}

// MARK: - Model

/// Bridges `Settings`, `FeatureGate` and the shortcut registry to SwiftUI. Re-renders on every change,
/// whether it came from this window or from the menu bar menu.
final class SettingsModel: ObservableObject {
    struct AppInfo: Identifiable {
        let id: String // bundle identifier
        let name: String
        let icon: NSImage
    }

    struct Note {
        let text: String
        let isProblem: Bool
    }

    enum Tab: Hashable {
        case general
        case shortcuts
        case excludedApps
    }

    let registry: ShortcutRegistry
    /// For attaching the app chooser as a sheet.
    weak var hostWindow: NSWindow?

    // View state lives here rather than in SwiftUI `@State`: with the macOS 27 SDK `@State` is a macro,
    // and the Command Line Tools don't ship the SwiftUI macro plugin.
    @Published var selectedTab: Tab
    @Published var excludedSelection = Set<String>()

    /// Why the shortcut the user just tried to assign was refused, shown under that action's row.
    @Published private var rejection: (action: HotkeyAction, message: String)?
    private var observers: [NSObjectProtocol] = []

    init(registry: ShortcutRegistry, selectedTab: Tab = .general) {
        self.registry = registry
        self.selectedTab = selectedTab
        let center = NotificationCenter.default
        for name in [Settings.didChangeNotification, FeatureGate.didChangeNotification, .macQoLHotkeysDidChange] {
            observers.append(center.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                self?.objectWillChange.send()
            })
        }
    }

    deinit {
        observers.forEach(NotificationCenter.default.removeObserver)
    }

    // MARK: General

    func binding(_ keyPath: ReferenceWritableKeyPath<Settings, Bool>) -> Binding<Bool> {
        Binding(
            get: { Settings.shared[keyPath: keyPath] },
            set: { Settings.shared[keyPath: keyPath] = $0 }
        )
    }

    var isPaused: Binding<Bool> {
        Binding(
            get: { FeatureGate.shared.isPaused },
            set: { FeatureGate.shared.isPaused = $0 }
        )
    }

    // MARK: Shortcuts

    func shortcut(for action: HotkeyAction) -> KeyCombo? {
        Settings.shared.shortcut(for: action)
    }

    /// Why `combo` can't be assigned to `action`, or nil if it can.
    func rejectionReason(for combo: KeyCombo, action: HotkeyAction) -> String? {
        let modifiers = combo.modifierFlags
        if modifiers == .option || modifiers == [.option, .shift] {
            // On Mac layouts these type characters (⌥L is "@" on German) and move by word in text
            return "Add ⌘ or ⌃: ⌥ and ⌥⇧ alone are needed for typing and text editing"
        }
        if let other = HotkeyAction.allCases.first(where: { $0 != action && Settings.shared.shortcut(for: $0) == combo }) {
            return "\(combo.displayString) is already used by “\(other.title)”"
        }
        return nil
    }

    func setShortcut(_ combo: KeyCombo?, for action: HotkeyAction) {
        if let combo, let reason = rejectionReason(for: combo, action: action) {
            NSSound.beep()
            rejection = (action, reason)
            return
        }
        rejection = nil
        Settings.shared.setShortcut(combo, for: action)
    }

    func restoreDefaultShortcuts() {
        rejection = nil
        Settings.shared.resetAllShortcuts()
    }

    /// Global shortcuts are released while a field records, so the field receives the keys.
    func recordingChanged(_ isRecording: Bool) {
        if isRecording {
            rejection = nil
            registry.suspend()
        } else {
            // Deferred: recording can end while SwiftUI is removing the field (switching tabs)
            DispatchQueue.main.async { [registry] in
                registry.resume()
            }
        }
    }

    func note(for action: HotkeyAction) -> Note? {
        if let rejection, rejection.action == action {
            return Note(text: rejection.message, isProblem: true)
        }
        if !action.isFeatureEnabled, let feature = action.featureName {
            return Note(text: "Inactive: “\(feature)” is off in General", isProblem: false)
        }
        if action.needsAccessibility && !AXIsProcessTrusted() {
            return Note(text: "Inactive until MacQoL has Accessibility permission", isProblem: true)
        }
        if registry.registrationFailed(for: action) {
            return Note(text: "Couldn’t register: another app may use this shortcut", isProblem: true)
        }
        return nil
    }

    // MARK: Excluded apps

    var excludedApps: [AppInfo] {
        Settings.shared.excludedBundleIDs.map(Self.appInfo(for:))
    }

    /// Regular apps that are running and not excluded yet, for the Add menu.
    var runningAppsToAdd: [AppInfo] {
        let excluded = Set(Settings.shared.excludedBundleIDs)
        var seen = Set<String>()
        return NSWorkspace.shared.runningApplications
            .compactMap { app -> AppInfo? in
                guard app.activationPolicy == .regular,
                      let id = app.bundleIdentifier,
                      id != Bundle.main.bundleIdentifier,
                      !excluded.contains(id),
                      seen.insert(id).inserted else {
                    return nil
                }
                return AppInfo(id: id, name: app.localizedName ?? id, icon: app.icon ?? Self.genericAppIcon)
            }
            .sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
    }

    func addExcluded(_ bundleIDs: [String]) {
        var list = Settings.shared.excludedBundleIDs
        for id in bundleIDs where !list.contains(id) {
            list.append(id)
        }
        Settings.shared.excludedBundleIDs = list
    }

    func removeExcluded(_ bundleIDs: Set<String>) {
        Settings.shared.excludedBundleIDs = Settings.shared.excludedBundleIDs.filter { !bundleIDs.contains($0) }
    }

    func chooseAppsToExclude() {
        let panel = NSOpenPanel()
        panel.title = "Choose Apps to Exclude"
        panel.prompt = "Exclude"
        panel.allowedContentTypes = [.application]
        panel.allowsMultipleSelection = true
        panel.canChooseDirectories = false
        panel.directoryURL = URL(fileURLWithPath: "/Applications", isDirectory: true)
        let finish: (NSApplication.ModalResponse) -> Void = { [weak self] response in
            guard response == .OK else { return }
            self?.addExcluded(panel.urls.compactMap { Bundle(url: $0)?.bundleIdentifier })
        }
        if let window = hostWindow {
            // Attached to the Settings window rather than floating free
            panel.beginSheetModal(for: window, completionHandler: finish)
        } else {
            finish(panel.runModal())
        }
    }

    private static let genericAppIcon = NSWorkspace.shared.icon(for: .application)

    private static func appInfo(for bundleID: String) -> AppInfo {
        guard let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID) else {
            return AppInfo(id: bundleID, name: bundleID, icon: genericAppIcon)
        }
        var name = FileManager.default.displayName(atPath: url.path)
        if name.hasSuffix(".app") {
            name.removeLast(4)
        }
        return AppInfo(id: bundleID, name: name, icon: NSWorkspace.shared.icon(forFile: url.path))
    }
}

// MARK: - Views

struct SettingsView: View {
    @ObservedObject var model: SettingsModel

    var body: some View {
        TabView(selection: $model.selectedTab) {
            GeneralSettingsView(model: model)
                .tabItem { Text("General") }
                .tag(SettingsModel.Tab.general)
            ShortcutSettingsView(model: model)
                .tabItem { Text("Shortcuts") }
                .tag(SettingsModel.Tab.shortcuts)
            ExcludedAppsSettingsView(model: model)
                .tabItem { Text("Excluded Apps") }
                .tag(SettingsModel.Tab.excludedApps)
        }
        .padding()
        .frame(
            minWidth: 520, idealWidth: SettingsWindowController.idealContentSize.width, maxWidth: .infinity,
            minHeight: 400, idealHeight: SettingsWindowController.idealContentSize.height, maxHeight: .infinity
        )
    }
}

private struct GeneralSettingsView: View {
    @ObservedObject var model: SettingsModel

    var body: some View {
        Form {
            Section {
                Toggle("Pause MacQoL", isOn: model.isPaused)
                Toggle("Launch at Login", isOn: model.binding(\.launchAtLogin))
            } footer: {
                Text("While paused, shortcuts and the mouse and window features are off. Clipboard history and Keep Awake keep running.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Section("Windows") {
                Toggle("Double-click title bar to maximize / restore", isOn: model.binding(\.doubleClickMaximize))
                Toggle("Drag to screen edges and corners to snap", isOn: model.binding(\.dragToSnap))
                Toggle("Restore size when dragging a snapped window away", isOn: model.binding(\.unsnapOnDrag))
                Toggle("⌃⌘ + drag to move, ⌃⌘ + right-drag to resize", isOn: model.binding(\.modifierDrag))
                Toggle("Window snapping shortcuts", isOn: model.binding(\.snapShortcuts))
                Toggle("Repeat Left/Right Half to cycle ½ → ⅔ → ⅓", isOn: model.binding(\.cycleSnapSizes))
            }
            Section("Mouse") {
                Toggle("Invert scroll wheel (trackpad unaffected)", isOn: model.binding(\.invertMouseScroll))
                Toggle("Smooth scrolling for mouse wheels", isOn: model.binding(\.smoothMouseScroll))
                Toggle("Side buttons go back / forward", isOn: model.binding(\.mouseSideButtons))
            }
            Section("Clipboard & Screen") {
                Toggle("Record clipboard history", isOn: model.binding(\.clipboardHistory))
                Toggle("Plain-text paste shortcut", isOn: model.binding(\.plainTextPaste))
                Toggle("Screen tool shortcuts (OCR, pin, color picker)", isOn: model.binding(\.screenTools))
            }
        }
        .formStyle(.grouped)
    }
}

private struct ShortcutSettingsView: View {
    @ObservedObject var model: SettingsModel

    var body: some View {
        Form {
            ForEach(HotkeyAction.Group.allCases, id: \.self) { group in
                Section(group.title) {
                    ForEach(HotkeyAction.allCases.filter { $0.group == group }, id: \.self) { action in
                        ShortcutRow(model: model, action: action)
                    }
                }
            }
            Section {
                HStack {
                    Text("Click a field, then press the new shortcut. ⌫ clears it, ⎋ cancels.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    Spacer()
                    Button("Restore Defaults") {
                        model.restoreDefaultShortcuts()
                    }
                }
            }
        }
        .formStyle(.grouped)
    }
}

private struct ShortcutRow: View {
    @ObservedObject var model: SettingsModel
    let action: HotkeyAction

    var body: some View {
        LabeledContent {
            ShortcutRecorder(
                title: action.title,
                combo: model.shortcut(for: action),
                onChange: { model.setShortcut($0, for: action) },
                onRecordingChange: { model.recordingChanged($0) }
            )
            .frame(width: 150, height: 24)
            // Form rows align label and content on their text baselines, and SwiftUI doesn't read
            // one from the AppKit field: place it at the field's text (about 16 pt down in 24 pt).
            .alignmentGuide(.firstTextBaseline) { _ in 16 }
            .alignmentGuide(.lastTextBaseline) { _ in 16 }
        } label: {
            VStack(alignment: .leading, spacing: 2) {
                Text(action.title)
                if let note = model.note(for: action) {
                    Text(note.text)
                        .font(.caption)
                        .foregroundStyle(note.isProblem ? Color.red : Color.secondary)
                }
            }
        }
    }
}

private struct ExcludedAppsSettingsView: View {
    @ObservedObject var model: SettingsModel

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("While one of these apps is in front, MacQoL's shortcuts and mouse and window features are off, so the app gets your keys, clicks and scrolling unchanged.")
                .font(.callout)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)

            Toggle("Don't record clipboard history from these apps", isOn: model.binding(\.skipClipboardHistoryForExcludedApps))
            Text("Also covers copies made just before switching away from one of them.")
                .font(.caption)
                .foregroundStyle(.secondary)

            List(selection: $model.excludedSelection) {
                ForEach(model.excludedApps) { app in
                    HStack(spacing: 8) {
                        Image(nsImage: app.icon)
                            .resizable()
                            .frame(width: 18, height: 18)
                        Text(app.name)
                        Spacer()
                        Text(app.id)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    .tag(app.id)
                }
            }
            .listStyle(.bordered(alternatesRowBackgrounds: true))
            .overlay {
                if model.excludedApps.isEmpty {
                    Text("No excluded apps")
                        .foregroundStyle(.secondary)
                }
            }

            HStack {
                Menu("Add App") {
                    ForEach(model.runningAppsToAdd) { app in
                        Button(app.name) {
                            model.addExcluded([app.id])
                        }
                    }
                    Divider()
                    Button("Choose from Applications…") {
                        model.chooseAppsToExclude()
                    }
                }
                .fixedSize()
                Button("Remove") {
                    model.removeExcluded(model.excludedSelection)
                    model.excludedSelection.removeAll()
                }
                .disabled(model.excludedSelection.isEmpty)
                Spacer()
            }
        }
        .padding(8)
    }
}
