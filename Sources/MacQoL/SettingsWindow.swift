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
    private var model: SettingsModel?
    /// The app that was in front before Settings opened; it gets focus back when Settings closes while active.
    /// Held strongly: NSWorkspace doesn't keep the app object it hands out alive, so a weak reference is
    /// already nil by the time Settings closes. Cleared after use.
    private var appToReactivate: NSRunningApplication?
    private var resignObserver: NSObjectProtocol?
    private var otherAppObserver: NSObjectProtocol?

    /// The window's size when there's room for it; on smaller screens it starts smaller and its form scrolls.
    static let idealContentSize = NSSize(width: 580, height: 760)

    func show(registry: ShortcutRegistry, tab: SettingsModel.Tab? = nil) {
        let window: NSWindow
        if let existing = self.window {
            window = existing
        } else {
            let built = Self.makeWindow(registry: registry)
            window = built.window
            self.model = built.model
            window.delegate = self
            self.window = window
        }
        if let tab {
            model?.selectedTab = tab
        }
        model?.windowWillShow()

        // Fit the screen being worked on: the window is reused and may last have been on another display
        let mouse = NSEvent.mouseLocation
        if let screen = NSScreen.screens.first(where: { NSMouseInRect(mouse, $0.frame, false) }) ?? NSScreen.main {
            Self.place(window, within: screen.visibleFrame)
        }
        if !NSApp.isActive {
            appToReactivate = NSWorkspace.shared.frontmostApplication
        }
        installResignObserverIfNeeded()

        // The system may hold back an accessory app's activation (then the window opened behind other
        // apps' windows and took a second click): ask for it, and bring the window up regardless.
        NSApp.activate(ignoringOtherApps: true)
        window.makeKeyAndOrderFront(nil)
        window.orderFrontRegardless()
    }

    private func installResignObserverIfNeeded() {
        guard resignObserver == nil else { return }
        resignObserver = NotificationCenter.default.addObserver(
            forName: NSApplication.didResignActiveNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            // User switched to another app while Settings stayed open: don't yank focus back to an older app later
            self?.appToReactivate = nil
        }
        // macOS may hold back MacQoL's activation when Settings opens; then MacQoL never resigns, and only
        // another app becoming active tells that the user moved on. (Not "the window lost focus": its own
        // app chooser sheet takes focus too.)
        otherAppObserver = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didActivateApplicationNotification,
            object: nil,
            queue: .main
        ) { [weak self] note in
            let app = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication
            if app != NSRunningApplication.current {
                self?.appToReactivate = nil
            }
        }
    }

    /// Builds the window. Separate from `show` so tests can create it offscreen.
    static func makeWindow(
        registry: ShortcutRegistry,
        diagnosticsSources: DiagnosticsSources = .live
    ) -> (window: NSWindow, model: SettingsModel) {
        let model = SettingsModel(registry: registry, diagnosticsSources: diagnosticsSources)
        let hosting = NSHostingController(rootView: SettingsView(model: model))
        // The window only takes the content's minimum size; its height is left to the screen and the user
        hosting.sizingOptions = [.minSize]
        let window = SettingsWindow(contentViewController: hosting)
        window.title = "MacQoL Settings"
        window.styleMask = [.titled, .closable, .resizable]
        window.isReleasedWhenClosed = false
        window.setContentSize(idealContentSize)
        model.hostWindow = window
        return (window, model)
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
        // Only hand focus back when MacQoL itself is currently active
        if NSApp.isActive, let app = appToReactivate, app != NSRunningApplication.current {
            app.activate()
        }
        appToReactivate = nil
    }
}

/// Closes with ⌘W. MacQoL's hidden main menu has a Close item too; handling it here keeps Settings
/// closable by keyboard whatever that menu holds.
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
        case layouts
        case shortcuts
        case excludedApps
        case diagnostics
    }

    let registry: ShortcutRegistry
    /// For attaching the app chooser as a sheet.
    weak var hostWindow: NSWindow?

    // View state lives here rather than in SwiftUI `@State`: with the macOS 27 SDK `@State` is a macro,
    // and the Command Line Tools don't ship the SwiftUI macro plugin.
    @Published var selectedTab: Tab
    @Published var excludedSelection = Set<String>()
    @Published var newLayoutName: String = ""

    /// Why the shortcut the user just tried to assign was refused, shown under that action's row.
    @Published private var rejection: (action: HotkeyAction, message: String)?
    private var observers: [NSObjectProtocol] = []

    init(registry: ShortcutRegistry, selectedTab: Tab = .general, diagnosticsSources: DiagnosticsSources = .live) {
        self.registry = registry
        self.selectedTab = selectedTab
        self.diagnosticsSources = diagnosticsSources
        let center = NotificationCenter.default
        let names: [Notification.Name] = [
            Settings.didChangeNotification,
            FeatureGate.didChangeNotification,
            .macQoLHotkeysDidChange,
            WorkspaceManager.didChangeNotification,
            NSApplication.didChangeScreenParametersNotification // For the displays in the Layouts tab
        ]
        for name in names {
            observers.append(center.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                self?.objectWillChange.send()
            })
        }
        // Back from System Settings, a permission may have changed
        observers.append(center.addObserver(forName: NSApplication.didBecomeActiveNotification, object: nil, queue: .main) { [weak self] _ in
            guard let self, self.selectedTab == .diagnostics else { return }
            self.refreshDiagnostics()
        })
    }

    // MARK: Diagnostics

    private let diagnosticsSources: DiagnosticsSources
    /// What the Diagnostics tab shows; read when it opens and when MacQoL comes back to the front.
    @Published private(set) var diagnostics: DiagnosticsSnapshot?
    @Published private(set) var isCopyingDiagnostics = false

    func refreshDiagnostics() {
        diagnostics = makeDiagnosticsSnapshot()
    }

    /// The window is reused, and SwiftUI doesn't tell a tab it appeared again when the window is shown with
    /// that tab still selected: refresh Diagnostics here.
    func windowWillShow() {
        if selectedTab == .diagnostics {
            refreshDiagnostics()
        }
    }

    private func makeDiagnosticsSnapshot() -> DiagnosticsSnapshot {
        Diagnostics.snapshot(
            tapState: diagnosticsSources.tapState(),
            isPaused: FeatureGate.shared.isPaused,
            shortcut: { Settings.shared.shortcut(for: $0) },
            note: { [self] action in standingNote(for: action).map { ($0.text, $0.isProblem) } },
            excludedAppCount: Settings.shared.excludedBundleIDs.count
        )
    }

    /// Reads MacQoL's log off the main thread, then copies the report.
    func copyDiagnostics() {
        guard !isCopyingDiagnostics else { return }
        isCopyingDiagnostics = true
        let snapshot = makeDiagnosticsSnapshot()
        diagnostics = snapshot
        let since = snapshot.launchedAt ?? Date().addingTimeInterval(-3600)
        let sources = diagnosticsSources
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            let lines = sources.readLog(since)
            DispatchQueue.main.async {
                let report = Diagnostics.report(snapshot, logLines: lines, logSince: snapshot.launchedAt, now: Date())
                sources.copyToClipboard(report)
                self?.isCopyingDiagnostics = false
                HUDToast.show("✓ Diagnostics copied (\(lines.count) log \(lines.count == 1 ? "line" : "lines"))")
            }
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

    func clearClipboardHistory() {
        let keptPinned = ClipboardManager.shared.clearAll()
        switch keptPinned {
        case 0: HUDToast.show("Clipboard history cleared")
        case 1: HUDToast.show("Clipboard history cleared (1 pinned item kept)")
        default: HUDToast.show("Clipboard history cleared (\(keptPinned) pinned items kept)")
        }
    }

    // MARK: Shortcuts

    func shortcut(for action: HotkeyAction) -> KeyCombo? {
        Settings.shared.shortcut(for: action)
    }

    /// Why `combo` can't be assigned to `action`, or nil if it can.
    func rejectionReason(for combo: KeyCombo, action: HotkeyAction) -> String? {
        let modifiers = combo.modifierFlags
        if !combo.isFunctionKey && (modifiers == .option || modifiers == [.option, .shift]) {
            // On Mac layouts these type characters (⌥L is "@" on German) and move by word in text
            return "Add ⌘ or ⌃: ⌥ and ⌥⇧ alone are needed for typing and text editing"
        }
        if let other = HotkeyAction.allCases.first(where: { $0 != action && Settings.shared.shortcut(for: $0) == combo }) {
            return "\(combo.displayString) is already used by “\(name(of: other))”"
        }
        return nil
    }

    /// What Settings calls an action: an app shortcut goes by its app.
    private func name(of action: HotkeyAction) -> String {
        Settings.shared.app(for: action).map { Self.appInfo(for: $0).name } ?? action.title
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
        if let note = standingNote(for: action) {
            return note
        }
        // Not a standing note, which would count the shortcut as inactive in Diagnostics
        if let app = Settings.shared.app(for: action), Settings.shared.excludedBundleIDs.contains(app) {
            return Note(text: "Excluded app: its shortcut can’t take you back", isProblem: false)
        }
        return nil
    }

    /// The note about the shortcut as it is, without a combination just refused while recording.
    func standingNote(for action: HotkeyAction) -> Note? {
        if !action.isFeatureEnabled, let feature = action.featureName {
            return Note(text: "Inactive: “\(feature)” is off in General", isProblem: false)
        }
        if action.needsAccessibility && !AXIsProcessTrusted() {
            return Note(text: "Inactive until MacQoL has “\(AccessibilityHelper.permissionName)”", isProblem: true)
        }
        if registry.registrationFailed(for: action) {
            return Note(text: "Couldn’t register: another app may use this shortcut", isProblem: true)
        }
        return nil
    }

    // MARK: App shortcuts

    struct AppShortcut: Identifiable {
        let action: HotkeyAction
        let app: AppInfo
        var id: HotkeyAction { action }
    }

    var appShortcuts: [AppShortcut] {
        HotkeyAction.appShortcuts.compactMap { action in
            Settings.shared.app(for: action).map { AppShortcut(action: action, app: Self.appInfo(for: $0)) }
        }
    }

    /// The first app shortcut without an app.
    private var freeAppShortcut: HotkeyAction? {
        HotkeyAction.appShortcuts.first { Settings.shared.app(for: $0) == nil }
    }

    var canAddAppShortcut: Bool {
        freeAppShortcut != nil
    }

    private var appsWithShortcut: Set<String> {
        Set(HotkeyAction.appShortcuts.compactMap { Settings.shared.app(for: $0) })
    }

    var runningAppsWithoutShortcut: [AppInfo] {
        runningApps(except: appsWithShortcut)
    }

    func addAppShortcuts(_ bundleIDs: [String]) {
        rejection = nil
        for id in bundleIDs where id != Bundle.main.bundleIdentifier && !appsWithShortcut.contains(id) {
            guard let action = freeAppShortcut else {
                HUDToast.show("Only \(HotkeyAction.appShortcuts.count) apps can have a shortcut")
                return
            }
            Settings.shared.setApp(id, for: action)
        }
    }

    func removeAppShortcut(_ action: HotkeyAction) {
        rejection = nil
        Settings.shared.setApp(nil, for: action)
    }

    func chooseAppsForShortcuts() {
        chooseApps(title: "Choose Apps for Shortcuts", prompt: "Add") { [weak self] in
            self?.addAppShortcuts($0)
        }
    }

    // MARK: Layouts (Workspaces)

    var layouts: [WorkspaceSnapshot] {
        WorkspaceManager.shared.snapshots
    }

    /// The external displays to pick a layout for: those connected now, and those that have one.
    var displays: [ExternalDisplay] {
        let withLayout = Settings.shared.displaysWithLayout.filter { layoutID(for: $0).wrappedValue != nil }
        return Self.displaysToList(connected: ExternalDisplay.connected, withLayout: withLayout)
    }

    static func displaysToList(connected: [ExternalDisplay], withLayout: [ExternalDisplay]) -> [ExternalDisplay] {
        (connected + withLayout).reduce(into: []) { list, display in
            if !list.contains(display) {
                list.append(display)
            }
        }
    }

    /// The id of the layout to apply when `display` is connected. Nil also when that layout was deleted since.
    func layoutID(for display: ExternalDisplay) -> Binding<UUID?> {
        Binding(
            get: { [self] in layouts.first { $0.id == Settings.shared.layout(for: display) }?.id },
            set: { Settings.shared.setLayout($0, for: display) }
        )
    }

    func saveCurrentLayout() {
        let name = newLayoutName.trimmingCharacters(in: .whitespacesAndNewlines)
        let targetName = name.isEmpty ? "Workspace \(layouts.count + 1)" : name
        // The windows are read off the main thread; clear the name once the layout is actually saved
        WorkspaceManager.shared.captureCurrent(name: targetName) { [weak self] snapshot in
            if snapshot != nil {
                self?.newLayoutName = ""
            }
        }
    }

    // MARK: Excluded apps

    var excludedApps: [AppInfo] {
        Settings.shared.excludedBundleIDs.map(Self.appInfo(for:))
    }

    /// Regular apps that are running and not excluded yet, for the Add menu.
    var runningAppsToAdd: [AppInfo] {
        runningApps(except: Set(Settings.shared.excludedBundleIDs))
    }

    /// The regular apps that are running, by name, without MacQoL and those in `excluded`.
    private func runningApps(except excluded: Set<String>) -> [AppInfo] {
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
        chooseApps(title: "Choose Apps to Exclude", prompt: "Exclude") { [weak self] in
            self?.addExcluded($0)
        }
    }

    /// Asks for apps in an open panel and hands on their bundle identifiers, unless it's cancelled.
    private func chooseApps(title: String, prompt: String, then use: @escaping ([String]) -> Void) {
        let panel = NSOpenPanel()
        panel.title = title
        panel.prompt = prompt
        panel.allowedContentTypes = [.application]
        panel.allowsMultipleSelection = true
        panel.canChooseDirectories = false
        panel.directoryURL = URL(fileURLWithPath: "/Applications", isDirectory: true)
        let finish: (NSApplication.ModalResponse) -> Void = { response in
            guard response == .OK else { return }
            use(panel.urls.compactMap { Bundle(url: $0)?.bundleIdentifier })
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
            LayoutsSettingsView(model: model)
                .tabItem { Text("Layouts") }
                .tag(SettingsModel.Tab.layouts)
            ShortcutSettingsView(model: model)
                .tabItem { Text("Shortcuts") }
                .tag(SettingsModel.Tab.shortcuts)
            ExcludedAppsSettingsView(model: model)
                .tabItem { Text("Excluded Apps") }
                .tag(SettingsModel.Tab.excludedApps)
            DiagnosticsSettingsView(model: model)
                .tabItem { Text("Diagnostics") }
                .tag(SettingsModel.Tab.diagnostics)
        }
        .padding()
        .frame(
            minWidth: 520, idealWidth: SettingsWindowController.idealContentSize.width, maxWidth: .infinity,
            minHeight: 420, idealHeight: SettingsWindowController.idealContentSize.height, maxHeight: .infinity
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
            // Second, so Clear Clipboard History is in view without scrolling: the whole tab needs about
            // 950 pt, more than a laptop screen shows
            Section("Clipboard, Notes & Screen") {
                Toggle("Record clipboard history", isOn: model.binding(\.clipboardHistory))
                Toggle("Plain-text paste shortcut", isOn: model.binding(\.plainTextPaste))
                Toggle("Floating scratchpad shortcut", isOn: model.binding(\.scratchpad))
                Toggle("Screen tool shortcuts (OCR, pin, color picker, ruler)", isOn: model.binding(\.screenTools))
                HStack {
                    Text("Removes unpinned clipboard items; pinned items are kept.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    Spacer()
                    Button("Clear Clipboard History") {
                        model.clearClipboardHistory()
                    }
                }
            }
            Section("Windows") {
                Toggle("Double-click title bar to maximize / restore", isOn: model.binding(\.doubleClickMaximize))
                Toggle("Drag to screen edges and corners to snap", isOn: model.binding(\.dragToSnap))
                Toggle("Restore size when dragging a snapped window away", isOn: model.binding(\.unsnapOnDrag))
                Toggle("⌃⌘ + drag to move, ⌃⌘ + right-drag to resize", isOn: model.binding(\.modifierDrag))
                Toggle("Window snapping shortcuts", isOn: model.binding(\.snapShortcuts))
                Toggle("Repeat Left/Right Half to cycle ½ → ⅔ → ⅓", isOn: model.binding(\.cycleSnapSizes))
            }
            Section("Mouse & Dragging") {
                Toggle("Invert scroll wheel (trackpad unaffected)", isOn: model.binding(\.invertMouseScroll))
                Toggle("Smooth scrolling for mouse wheels", isOn: model.binding(\.smoothMouseScroll))
                Toggle("Side buttons go back / forward", isOn: model.binding(\.mouseSideButtons))
                Toggle("Shake mouse while dragging files/images to summon Drop Shelf", isOn: model.binding(\.dropShelfShake))
            }
        }
        .formStyle(.grouped)
    }
}

private struct LayoutsSettingsView: View {
    @ObservedObject var model: SettingsModel

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Save arrangements of your open windows (stored proportionally so they adapt between laptop and external displays). You can trigger saved layouts from the menu bar or assign shortcuts to the first three slots in Shortcuts.")
                .font(.callout)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)

            HStack(spacing: 8) {
                TextField("Layout name (e.g. Paper Writing, Coding)…", text: $model.newLayoutName)
                    .textFieldStyle(.roundedBorder)
                Button("Save Current Windows") {
                    model.saveCurrentLayout()
                }
            }

            List {
                ForEach(Array(model.layouts.enumerated()), id: \.element.id) { index, snapshot in
                    HStack(spacing: 10) {
                        VStack(alignment: .leading, spacing: 2) {
                            HStack(spacing: 6) {
                                Text(snapshot.name)
                                    .font(.headline)
                                if index < 3 {
                                    Text("Slot \(index + 1)")
                                        .font(.caption2)
                                        .padding(.horizontal, 6)
                                        .padding(.vertical, 1)
                                        .background(Color.secondary.opacity(0.15))
                                        .clipShape(Capsule())
                                }
                            }
                            Text(snapshot.summary)
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                        Spacer()
                        Button("Apply") {
                            WorkspaceManager.shared.apply(snapshot)
                        }
                        Button("Update") {
                            WorkspaceManager.shared.captureCurrent(name: snapshot.name, replacingID: snapshot.id)
                        }
                        .help("Overwrite this layout with currently visible windows")
                        Button(role: .destructive) {
                            WorkspaceManager.shared.remove(id: snapshot.id)
                        } label: {
                            Image(systemName: "trash")
                        }
                        .buttonStyle(.borderless)
                        .help("Delete layout")
                    }
                    .padding(.vertical, 4)
                }
            }
            .listStyle(.bordered(alternatesRowBackgrounds: true))
            .overlay {
                if model.layouts.isEmpty {
                    Text("No saved window layouts yet")
                        .foregroundStyle(.secondary)
                }
            }

            VStack(alignment: .leading, spacing: 6) {
                ForEach(model.displays) { display in
                    HStack {
                        Text("When “\(display.name)” is connected, apply")
                            .lineLimit(1)
                            .truncationMode(.middle)
                        Picker("Layout for \(display.name)", selection: model.layoutID(for: display)) {
                            Text("No Layout").tag(UUID?.none)
                            ForEach(model.layouts) { snapshot in
                                Text(snapshot.name).tag(UUID?.some(snapshot.id))
                            }
                        }
                        .labelsHidden()
                        .frame(maxWidth: 180)
                        .disabled(model.layouts.isEmpty)
                        Spacer(minLength: 0)
                    }
                }
                Text(model.displays.isEmpty
                    ? "Connect an external display to pick a layout that’s applied whenever it’s connected again."
                    : "Only windows that are open then are moved; no apps are opened.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
        .padding(8)
    }
}

private struct ShortcutSettingsView: View {
    @ObservedObject var model: SettingsModel

    var body: some View {
        Form {
            ForEach(HotkeyAction.Group.allCases, id: \.self) { group in
                if group == .apps {
                    AppShortcutsSection(model: model)
                } else {
                    Section(group.title) {
                        ForEach(HotkeyAction.allCases.filter { $0.group == group }, id: \.self) { action in
                            ShortcutRow(model: model, action: action)
                        }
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

/// The apps that have a shortcut of their own. Only these rows can be added and removed.
private struct AppShortcutsSection: View {
    @ObservedObject var model: SettingsModel

    var body: some View {
        Section {
            ForEach(model.appShortcuts) { shortcut in
                ShortcutRow(model: model, action: shortcut.action, app: shortcut.app)
            }
            HStack {
                Menu("Add App") {
                    ForEach(model.runningAppsWithoutShortcut) { app in
                        Button(app.name) {
                            model.addAppShortcuts([app.id])
                        }
                    }
                    Divider()
                    Button("Choose from Applications…") {
                        model.chooseAppsForShortcuts()
                    }
                }
                .fixedSize()
                .disabled(!model.canAddAppShortcut)
                Spacer()
            }
        } header: {
            Text(HotkeyAction.Group.apps.title)
        } footer: {
            Text("Press an app’s shortcut to bring the app to the front. Press it again to go back to the app you came from.")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
    }
}

private struct ShortcutRow: View {
    @ObservedObject var model: SettingsModel
    let action: HotkeyAction
    /// For an app shortcut: its app.
    var app: SettingsModel.AppInfo?

    var body: some View {
        LabeledContent {
            HStack(spacing: 8) {
                ShortcutRecorder(
                    title: app?.name ?? action.title,
                    combo: model.shortcut(for: action),
                    onChange: { model.setShortcut($0, for: action) },
                    onRecordingChange: { model.recordingChanged($0) }
                )
                .frame(width: 150, height: 24)
                // Form rows align label and content on their text baselines, and SwiftUI doesn't read
                // one from the AppKit field: place it at the field's text (about 16 pt down in 24 pt).
                .alignmentGuide(.firstTextBaseline) { _ in 16 }
                .alignmentGuide(.lastTextBaseline) { _ in 16 }
                if let app {
                    Button {
                        model.removeAppShortcut(action)
                    } label: {
                        Image(systemName: "minus.circle")
                    }
                    .buttonStyle(.borderless)
                    .help("Remove \(app.name)")
                }
            }
        } label: {
            HStack(spacing: 8) {
                if let app {
                    Image(nsImage: app.icon)
                        .resizable()
                        .frame(width: 18, height: 18)
                }
                VStack(alignment: .leading, spacing: 2) {
                    Text(app?.name ?? action.title)
                    if let note = model.note(for: action) {
                        Text(note.text)
                            .font(.caption)
                            .foregroundStyle(note.isProblem ? Color.red : Color.secondary)
                    }
                }
            }
        }
    }
}

/// Permissions and status at a glance, and Copy Diagnostics for reporting a problem. Everything shown is read
/// without prompting; details about the Mac are only in the copied report.
private struct DiagnosticsSettingsView: View {
    @ObservedObject var model: SettingsModel

    var body: some View {
        Form {
            if let d = model.diagnostics {
                Section("Permissions") {
                    StatusRow(
                        title: AccessibilityHelper.permissionName,
                        state: accessState(d.access),
                        detail: accessDetail(d.access),
                        action: PermissionGuide.isNeeded
                            ? ("Show Steps…", { PermissionGuide.shared.show() })
                            : ("Open Settings…", { AccessibilityHelper.openPrivacySettings() })
                    )
                    StatusRow(
                        title: "Screen Recording",
                        state: d.screenRecordingReported ? .good : .warning,
                        detail: d.screenRecordingReported
                            ? "macOS reports it granted"
                            : "macOS reports it not granted (this can lag until MacQoL restarts). Text extraction, pins and the ruler need it",
                        action: ("Open Settings…", { AccessibilityHelper.openPrivacySettings("Privacy_ScreenCapture") })
                    )
                    StatusRow(
                        title: "Files & Folders",
                        state: .neutral,
                        detail: "macOS asks the first time you paste files from Desktop, Documents or Downloads",
                        action: ("Open Settings…", { AccessibilityHelper.openPrivacySettings("Privacy_FilesAndFolders") })
                    )
                }
                Section("Status") {
                    if d.runningCopyIsOutdated {
                        StatusRow(
                            title: "Newer build installed",
                            state: .bad,
                            detail: "The MacQoL on disk is newer than the one running: quit MacQoL and open it again",
                            action: nil
                        )
                    }
                    StatusRow(
                        title: "Mouse and window features",
                        state: d.tapState == .running ? .good : (d.tapState == .switchedOff ? .warning : .bad),
                        detail: Diagnostics.tapText(d.tapState).prefix(1).uppercased() + Diagnostics.tapText(d.tapState).dropFirst(),
                        action: nil
                    )
                    StatusRow(
                        title: "Shortcuts",
                        state: d.shortcutProblems.isEmpty ? .good : .warning,
                        detail: Diagnostics.shortcutSummary(active: d.activeShortcutCount, problems: d.shortcutProblems),
                        action: nil
                    )
                    if d.isPaused {
                        StatusRow(title: "Paused", state: .warning, detail: "Shortcuts and the mouse and window features are off", action: nil)
                    }
                }
                Section {
                    HStack(alignment: .top) {
                        Text("Copies these details, the Mac's setup and MacQoL's log since it started, for reporting a problem. No clipboard, note or screen contents; lines about window shortcuts name the app that was in front.")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                        Spacer()
                        Button("Copy Diagnostics") {
                            model.copyDiagnostics()
                        }
                        .disabled(model.isCopyingDiagnostics)
                    }
                }
            }
        }
        .formStyle(.grouped)
        .onAppear {
            model.refreshDiagnostics()
        }
    }

    private func accessState(_ access: AccessibilityHelper.Access) -> StatusRow.State {
        switch access {
        case .none: return .bad
        case .someApps: return .warning
        case .allApps: return .good
        }
    }

    private func accessDetail(_ access: AccessibilityHelper.Access) -> String {
        switch access {
        case .none: return "Not granted: the mouse and window features and pasting are off"
        case .someApps: return "macOS reports it granted for some apps only: in all others, window shortcuts and pasting do nothing"
        case .allApps: return "Granted"
        }
    }
}

private struct StatusRow: View {
    enum State {
        case good, warning, bad, neutral
    }

    let title: String
    let state: State
    let detail: String
    let action: (String, () -> Void)?

    var body: some View {
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: symbol)
                .foregroundStyle(color)
                .frame(width: 16)
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                Text(detail)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer()
            if let action {
                Button(action.0, action: action.1)
            }
        }
    }

    private var symbol: String {
        switch state {
        case .good: return "checkmark.circle.fill"
        case .warning: return "exclamationmark.triangle.fill"
        case .bad: return "xmark.circle.fill"
        case .neutral: return "info.circle"
        }
    }

    private var color: Color {
        switch state {
        case .good: return .green
        case .warning: return .orange
        case .bad: return .red
        case .neutral: return .secondary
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
