import Cocoa

/// Minimal standard menu bar so text fields in accessory windows (Clipboard History search, Scratchpad,
/// NSOpenPanel) get standard Cut / Copy / Paste / Select All / Undo / Redo key equivalents without beeping.
private func buildStandardMainMenu() -> NSMenu {
    let mainMenu = NSMenu()

    let appItem = NSMenuItem()
    let appMenu = NSMenu()
    // Keep keyEquivalent empty here so ⌘Q in a floating non-activating panel never silently kills the menu-bar daemon;
    // the status-bar menu itself still provides Quit MacQoL (⌘Q) while open.
    appMenu.addItem(withTitle: "Quit MacQoL", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "")
    appItem.submenu = appMenu
    mainMenu.addItem(appItem)

    let editItem = NSMenuItem()
    let editMenu = NSMenu(title: "Edit")
    editMenu.addItem(withTitle: "Undo", action: Selector(("undo:")), keyEquivalent: "z")
    let redo = NSMenuItem(title: "Redo", action: Selector(("redo:")), keyEquivalent: "z")
    redo.keyEquivalentModifierMask = [.command, .shift]
    editMenu.addItem(redo)
    editMenu.addItem(.separator())
    editMenu.addItem(withTitle: "Cut", action: #selector(NSText.cut(_:)), keyEquivalent: "x")
    editMenu.addItem(withTitle: "Copy", action: #selector(NSText.copy(_:)), keyEquivalent: "c")
    editMenu.addItem(withTitle: "Paste", action: #selector(NSText.paste(_:)), keyEquivalent: "v")
    editMenu.addItem(withTitle: "Select All", action: #selector(NSText.selectAll(_:)), keyEquivalent: "a")
    editItem.submenu = editMenu
    mainMenu.addItem(editItem)

    let windowItem = NSMenuItem()
    let windowMenu = NSMenu(title: "Window")
    windowMenu.addItem(withTitle: "Close", action: #selector(NSWindow.performClose(_:)), keyEquivalent: "w")
    windowItem.submenu = windowMenu
    mainMenu.addItem(windowItem)

    return mainMenu
}

let app = NSApplication.shared
app.setActivationPolicy(.accessory)
app.mainMenu = buildStandardMainMenu()

let delegate = AppDelegate()
app.delegate = delegate
app.run()
