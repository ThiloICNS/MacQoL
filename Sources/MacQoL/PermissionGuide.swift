import Cocoa
import SwiftUI

/// The steps that let MacQoL control other apps, for macOS 27.3 and later: macOS no longer asks, and the list in
/// System Settings where people add MacQoL suggests allowing it for single apps only. The window stays next to
/// System Settings meanwhile and closes once MacQoL may control all apps. Main thread only.
final class PermissionGuide: NSObject, NSWindowDelegate {
    static let shared = PermissionGuide(system: .live)

    /// So tests can run without opening System Settings or taking anyone's keyboard focus.
    struct System {
        var access: () -> AccessibilityHelper.Access
        var openSettings: () -> Void
        /// Brings the window in front of other apps' windows.
        var present: (NSWindow) -> Void
        var confirm: () -> Void
        /// How often the window looks whether MacQoL is allowed by now.
        var refreshInterval: TimeInterval = 1
    }

    struct Content: Equatable {
        let title: String
        let reason: String
        let steps: [String]
    }

    final class Model: ObservableObject {
        @Published fileprivate(set) var content: Content
        fileprivate(set) var openSettings: () -> Void = {}
        fileprivate(set) var close: () -> Void = {}

        init(content: Content) {
            self.content = content
        }
    }

    static let footnote = """
        macOS warns you about everything an app with this permission could do. MacQoL uses it to find and move \
        windows, to follow the mouse and to paste. It never sees what you type, and it never goes online.

        If nothing changes here once you’re done, quit MacQoL and open it again.
        """

    private let system: System
    private let model: Model
    private(set) var window: NSWindow?
    private var refreshTimer: Timer?
    /// The app that was in front before; it gets focus back when the window closes while MacQoL is active. Held
    /// strongly: NSWorkspace doesn't keep the app objects it hands out alive.
    private var appToReactivate: NSRunningApplication?

    init(system: System) {
        self.system = system
        model = Model(content: Self.content(for: .none))
        super.init()
        model.openSettings = system.openSettings
        model.close = { [weak self] in self?.window?.close() }
    }

    /// Whether there is something to explain: macOS doesn't do it itself, and MacQoL isn't allowed everywhere.
    static var isNeeded: Bool {
        AccessibilityHelper.isAddedByHand && AccessibilityHelper.access != .allApps
    }

    static func content(for access: AccessibilityHelper.Access) -> Content {
        guard access == .someApps else {
            return Content(
                title: "MacQoL needs your permission",
                reason: "To move windows and paste for you, MacQoL has to control other apps. Only you can allow that:",
                steps: [
                    "Click **Open System Settings** below.",
                    "Click **+** and choose **MacQoL**.",
                    "Don’t use **Choose Apps**, because MacQoL works with the windows of all your apps. Pick the other button, which overrides the system protections.",
                    "Confirm the warnings."
                ]
            )
        }
        return Content(
            title: "MacQoL is allowed for some apps only",
            reason: "macOS reports that MacQoL may only control the apps you picked. In all others, its window shortcuts and pasting do nothing, and its mouse features may be off. If that’s fine, or if MacQoL works everywhere anyway, leave it as it is. Otherwise:",
            steps: [
                "Click **Open System Settings** below.",
                "Select **MacQoL** in the list and click **−**.",
                "Click **+** and choose **MacQoL** again.",
                "This time, don’t use **Choose Apps**. Pick the other button, which overrides the system protections, and confirm the warnings."
            ]
        )
    }

    func show() {
        let access = system.access()
        guard access != .allApps else { return }
        model.content = Self.content(for: access)

        let window = self.window ?? makeWindow()
        self.window = window
        if !window.isVisible {
            // Out of the way of System Settings, near MacQoL's icon in the menu bar
            let mouse = NSEvent.mouseLocation
            if let area = (NSScreen.screens.first { NSMouseInRect(mouse, $0.frame, false) } ?? NSScreen.main)?.visibleFrame {
                window.setFrameTopLeftPoint(NSPoint(x: area.maxX - window.frame.width - 24, y: area.maxY - 24))
            }
            appToReactivate = NSApp.isActive ? nil : NSWorkspace.shared.frontmostApplication
        }
        system.present(window)

        refreshTimer?.invalidate()
        refreshTimer = Timer.scheduledTimer(withTimeInterval: system.refreshInterval, repeats: true) { [weak self] _ in
            self?.refresh()
        }
    }

    private func refresh() {
        let access = system.access()
        guard access != .allApps else {
            window?.close()
            system.confirm()
            return
        }
        let content = Self.content(for: access)
        if content != model.content {
            model.content = content
        }
    }

    private func makeWindow() -> NSWindow {
        let hosting = NSHostingController(rootView: PermissionGuideView(model: model))
        hosting.sizingOptions = [.preferredContentSize]
        let window = NSWindow(contentViewController: hosting)
        window.title = "Set Up MacQoL"
        window.styleMask = [.titled, .closable]
        window.level = .floating // The steps have to stay in view while System Settings is in front
        window.isReleasedWhenClosed = false
        window.delegate = self
        window.setContentSize(hosting.view.fittingSize)
        return window
    }

    func windowWillClose(_ notification: Notification) {
        refreshTimer?.invalidate()
        refreshTimer = nil
        if NSApp.isActive, let app = appToReactivate, app != .current {
            app.activate()
        }
        appToReactivate = nil
    }
}

extension PermissionGuide.System {
    static let live = PermissionGuide.System(
        access: { AccessibilityHelper.access },
        openSettings: { AccessibilityHelper.openPrivacySettings() },
        present: { window in
            NSApp.activate(ignoringOtherApps: true)
            window.makeKeyAndOrderFront(nil)
            window.orderFrontRegardless()
        },
        confirm: { HUDToast.show("✓ MacQoL can control other apps now", duration: 3) }
    )
}

private struct PermissionGuideView: View {
    @ObservedObject var model: PermissionGuide.Model

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack(spacing: 12) {
                Image(nsImage: NSApp.applicationIconImage)
                    .resizable()
                    .frame(width: 48, height: 48)
                Text(model.content.title)
                    .font(.title2.bold())
            }
            Text(model.content.reason)
            VStack(alignment: .leading, spacing: 10) {
                ForEach(Array(model.content.steps.enumerated()), id: \.offset) { index, step in
                    HStack(alignment: .firstTextBaseline, spacing: 10) {
                        Text("\(index + 1)")
                            .bold()
                            .foregroundStyle(Color.accentColor)
                            .frame(width: 12)
                        Text(LocalizedStringKey(step)) // For the bold parts
                    }
                }
            }
            Text(PermissionGuide.footnote)
                .font(.callout)
                .foregroundStyle(.secondary)
            HStack {
                Spacer()
                Button("Not Now", action: model.close)
                    .keyboardShortcut(.cancelAction)
                Button("Open System Settings", action: model.openSettings)
                    .keyboardShortcut(.defaultAction)
            }
        }
        .fixedSize(horizontal: false, vertical: true)
        .padding(20)
        .frame(width: 440)
    }
}
