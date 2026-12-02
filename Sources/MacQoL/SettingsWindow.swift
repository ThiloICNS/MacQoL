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

    func show(registry: ShortcutRegistry) {
        if window == nil {
            let view = SettingsView(model: SettingsModel(registry: registry))
            let window = SettingsWindow(contentViewController: NSHostingController(rootView: view))
            window.title = "MacQoL Settings"
            window.styleMask = [.titled, .closable]
            window.isReleasedWhenClosed = false
            window.delegate = self
            window.center()
            self.window = window
        }
        if !NSApp.isActive {
            appToReactivate = NSWorkspace.shared.frontmostApplication
        }
        if #available(macOS 14.0, *) {
            NSApp.activate()
        } else {
            NSApp.activate(ignoringOtherApps: true)
        }
        window?.makeKeyAndOrderFront(nil)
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
        guard panel.runModal() == .OK else { return }
        addExcluded(panel.urls.compactMap { Bundle(url: $0)?.bundleIdentifier })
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
        .frame(width: 560, height: 760)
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
            }
            Section("Mouse") {
                Toggle("Invert scroll wheel (trackpad unaffected)", isOn: model.binding(\.invertMouseScroll))
                Toggle("Smooth scrolling for mouse wheels", isOn: model.binding(\.smoothMouseScroll))
                Toggle("Side buttons go back / forward", isOn: model.binding(\.mouseSideButtons))
            }
            Section("Clipboard & Screen") {
                Toggle("Record clipboard history", isOn: model.binding(\.clipboardHistory))
                Toggle("Plain-text paste shortcut", isOn: model.binding(\.plainTextPaste))
                Toggle("Screen OCR & pin shortcuts", isOn: model.binding(\.screenTools))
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
            Text("While one of these apps is in front, MacQoL's shortcuts and mouse and window features are off, so the app gets your keys, clicks and scrolling unchanged. Clipboard history keeps recording.")
                .font(.callout)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)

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
