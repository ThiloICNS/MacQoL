import Cocoa

/// Keeps a test away from the MacQoL that's installed here, and from the person using the Mac.
enum Isolation {
    private(set) static var folder = URL(fileURLWithPath: "/")

    /// Ends the program unless everything is in place: MacQoL's shared objects read and write real files otherwise.
    static func begin(in folder: URL) {
        self.folder = folder

        // Files: the process that started this one moved the home folder (CFFIXED_USER_HOME)
        let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        guard support.resolvingSymlinksInPath().path.hasPrefix(folder.resolvingSymlinksInPath().path + "/") else {
            stop("the home folder is the real one")
        }

        // Settings: macOS keeps them apart from the home folder, so they get a file here
        let settings = UserDefaults(suiteName: folder.appendingPathComponent("settings").path)!
        let standard = class_getClassMethod(UserDefaults.self, NSSelectorFromString("standardUserDefaults"))!
        method_setImplementation(standard, imp_implementationWithBlock({ _ in settings } as @convention(block) (AnyObject) -> UserDefaults))
        guard UserDefaults.standard === settings else {
            stop("the settings are the real ones")
        }

        // Windows: shown far outside the screen, messages at its bottom edge too
        for (shown, offScreen) in [
            (#selector(NSWindow.orderFrontRegardless), #selector(NSWindow.offScreenOrderFrontRegardless)),
            (#selector(NSWindow.orderFront(_:)), #selector(NSWindow.offScreenOrderFront(_:))),
            (#selector(NSWindow.makeKeyAndOrderFront(_:)), #selector(NSWindow.offScreenMakeKeyAndOrderFront(_:)))
        ] {
            method_exchangeImplementations(class_getInstanceMethod(NSWindow.self, shown)!, class_getInstanceMethod(NSWindow.self, offScreen)!)
        }
        NSApplication.shared.setActivationPolicy(.accessory)
    }

    static func stop(_ reason: String) -> Never {
        print("FAIL  stopped: \(reason)")
        exit(1)
    }
}

extension NSWindow {
    static let offScreen = NSPoint(x: -9000, y: -9000)

    // Once exchanged, each calls the original under its own name
    @objc fileprivate func offScreenOrderFrontRegardless() {
        setFrameOrigin(Self.offScreen)
        offScreenOrderFrontRegardless()
    }

    @objc fileprivate func offScreenOrderFront(_ sender: Any?) {
        setFrameOrigin(Self.offScreen)
        offScreenOrderFront(sender)
    }

    @objc fileprivate func offScreenMakeKeyAndOrderFront(_ sender: Any?) {
        setFrameOrigin(Self.offScreen)
        offScreenMakeKeyAndOrderFront(sender)
    }
}
