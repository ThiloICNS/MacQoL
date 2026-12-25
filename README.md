# MacQoL

**PowerToys-style utilities for macOS in one small menu-bar app:** window snapping and saved layouts, a clipboard history, text recognition (OCR) anywhere on screen, pinned, live and scrolling screenshots, a drop shelf, app shortcuts, a color picker, a screen ruler, and better scrolling for mice.

Free and open source (MIT). Native Swift without dependencies, no account, and no network access: nothing you copy, capture or type leaves your Mac. "QoL" is for quality of life.

**[Website](https://thiloicns.github.io/MacQoL/)** · **[Download](https://github.com/ThiloICNS/MacQoL/releases/latest)** · [![Mentioned in Awesome Mac](https://awesome.re/mentioned-badge.svg)](https://github.com/jaywcjlove/awesome-mac#menu-bar-tools)

![MacQoL's clipboard history, a shortcut per app, live pins, drop shelf and scratchpad](docs/overview.png)

## What it can stand in for

| If you use… | MacQoL has |
|---|---|
| Rectangle, Magnet | Window snapping by dragging and by shortcut: halves, thirds, quarters, other displays |
| Moom | Saved window layouts, also applied by themselves when a display is connected |
| Maccy, Paste | Clipboard history with search, pinned items, formatted text, images and files |
| TextSniper | Text and QR codes from any area of the screen |
| CleanShot X | Screenshots that float above other windows, live ones that keep updating, and long ones of pages that scroll |
| Dropover, Yoink | A shelf for files, images and text while you drag them elsewhere |
| PixelSnap | A ruler that finds edges by itself |
| Mos, Scroll Reverser | Smooth scrolling and a reversed wheel for mice, with the trackpad left alone |
| Amphetamine | Keeping the Mac awake, for a set time or until you stop it |
| BetterTouchTool | Its window snapping and clipboard history |
| PowerToys on Windows | Much of FancyZones, Workspaces, Text Extractor, Color Picker, Screen Ruler, Awake and Crop And Lock |

It doesn't do trackpad gestures (BetterTouchTool), annotations or screen recording (CleanShot X), or syncing between Macs (Paste). MacQoL has no connection to any of these apps or their makers.

## Shortcuts and settings

All shortcuts below are the defaults; you can change or clear any of them in **Settings → Shortcuts** (`⌘,` from the menu). Static feature toggles live cleanly in **Settings**, keeping the menu-bar dropdown focused on quick actions, layouts and live status.

## Features

### Clipboard, Scratchpad, Shelf & Screen Tools
- **Clipboard History (`⌃⌥V`):** Instant searchable history of the last 80 copied texts, images and files, plus any you pin (automatically ignores passwords/concealed clipboard items).
  - Text keeps its formatting (RTF and HTML), so it pastes formatted; `⇧↵` pastes it as plain text.
  - Copied files paste as files again (in Finder, say); `⇧↵` pastes their paths. Files that were moved or deleted since are left out. The first time you paste files from Desktop, Documents or Downloads, macOS asks whether MacQoL may access that folder (see Permissions); that time the files are only copied, so press `⌘V` yourself.
  - Pinned items (`⌘P`) stay at the top in the order you pinned them, never drop out of the history, and are kept by **Clear Clipboard History**. Delete one with `⌘⌫`.
  - The newest 60 texts and file copies, and all pinned ones, are kept across restarts, in a file only your user account can read; images (pinned ones too) are kept until you quit. Text copies larger than 1 MB are skipped; for text over 100 KB, or formatting over 512 KB, only the plain text is kept.
  - `↵` Paste · `⇧↵` Paste as Plain Text · `⌘1`–`⌘9` Paste one of the first nine items · `⌘P` Pin / Unpin · `⌘⌫` Delete item · `⎋` Close
- **Floating Scratchpad (`⌃⌥N`):** Persistent 3-page quick-note window (`⌘1`–`⌘3` switches notes, optional Always-on-Top pin, auto-saved privately under `chmod 0600`).
- **Drop Shelf (`⌃⌥D` or shake mouse while dragging):** Temporary floating shelf (Dropover/Yoink-style) for parking files, browser images and text snippets across Spaces or apps, then dragging them out together. A dropped text becomes a file named after the moment it was dropped, never after its content (like `Text Snippet 2026-12-07 at 09.41.12.txt`, after a short random prefix that keeps two drops in the same second apart); the shelf shows its first words.
- **Extract Text or QR Code (`⇧⌘2`):** Select any area on screen (videos, slides, PDFs, images), up to a whole screen of text, to read it locally via Apple Vision and copy the result straight to the clipboard. QR codes (and Aztec, Data Matrix and PDF417 codes) are read too: a selection that is mostly a code copies its content, such as the link, and one with more text around it copies the text followed by the code's content. After a macOS update, macOS has to prepare its text recognition for MacQoL again, which can take a minute; MacQoL has that done in the background, a minute after it starts.
- **Pinned Screenshots (`⇧⌘6`):** Select any area on screen to float it always-on-top right where you captured it.
  - A new pin doesn't take the keyboard, so you keep typing in your app. Click a pin, then `⌘C` copies it to the clipboard and `⌘W` closes it; after dragging a pin, the keyboard goes back to your app · Drag to move · Scroll to zoom (`30%–350%`) · `⌥`+Scroll to adjust opacity · Double-click or `×` to close · Right-click to copy the image or extract its text or QR code.
  - Press `Space` while selecting to pick a whole window, menu or pop-up instead of an area. Where it's see-through, the pin isn't: it shows what it looked like on screen (a live pin, a plain background), so that a copy looks right wherever you paste it.
  - **Live pins (`⌥⇧⌘6`, macOS 14 or later):** pin an area live, or make a pin live by clicking the rings in its corner (move the mouse over it) or choosing **Live** from its right-click menu. The pin then keeps showing that part of the window it was captured from, also while other windows cover it, and its border turns red. Switched off, it keeps the last picture. In another tab of that window, it shows that tab: to watch one tab while using another, give it a window of its own. Some apps stop drawing while their window is completely covered, minimized or in another Space; the pin waits with them. It isn't offered where a pin shows no app's window, or one of MacQoL's.
  - **Pull its edges:** move the mouse over a pin, and grips appear at its edges and corners. Pull them in to show less, or out to show more of its window (macOS 14 or later), also after you've moved or zoomed the pin.
  - **Long pins, or scrolling screenshots (macOS 14 or later):** pull the lower or upper edge past the window's end, and the page goes on there: MacQoL scrolls the window along and joins what it shows into one picture. Where the screen ends, keep holding the edge, and the pin grows on by itself until you let go or the page ends. It stays as large as it is; what doesn't fit on the screen is inside, to scroll through (`⌘`+Scroll to zoom). Copying it or extracting its text takes all of it, up to 32,000 pixels (less if it's very wide). Headers and sidebars appear only once; floating buttons and what moves by itself, such as a video, can leave traces, and where there's hardly anything to go by, such as a large empty area, it may end earlier.
- **Screen Ruler (`⌃⌥M`):** Hover inside any UI element or figure to measure automatic contrast-detected edges (`pt` & `px`), or drag a custom rectangle; click/release copies dimensions (`⌥`-click copies pixels).
- **Color Picker (`⌃⌥P`):** Click anywhere on screen with the magnifier to copy that color as a hex code (`#RRGGBB`, sRGB). `⎋` cancels.
- **Plain-Text Paste (`⇧⌘V`):** Strips formatting before pasting and restores the original rich clipboard afterwards, also when pressed several times in a row.

### Window Management & Workspace Layouts
![A window dragged to the left edge of the screen snaps to that half, then shortcuts make it wider and narrower, move it to a corner, fill the screen and bring the old size back](docs/snapping.gif)

<sub>This is a re-creation, not a recording. You can try it yourself on the [website](https://thiloicns.github.io/MacQoL/).</sub>

- **Workspace Window Layouts:** Save multi-app window arrangements proportionally (`Window Layouts ▸ Save Current Window Layout…` or **Settings → Layouts**) so they adapt seamlessly between laptop and external monitors. Assign optional global shortcuts to the first three slots. Applying a layout opens apps that aren't running, shows apps hidden with `⌘H`, and has apps that are running without a window open one (as a click on their Dock icon does). Windows of excluded apps are saved without their titles.
  - **When a display is connected:** in **Settings → Layouts**, pick a layout for an external display while it's connected. Each time you connect that display again, the layout is applied a few seconds later. It moves only windows that are open then, without opening apps, and other displays (a projector, say) are left alone.
- **App Shortcuts:** Give up to nine apps a shortcut of their own under **Settings → Shortcuts → Apps** (`⌃⌥1`–`⌃⌥9`, unless you choose others). It brings the app to the front as a click on its Dock icon does: opened if it isn't running, shown if it's hidden, with a window if it has none. Press it again to go back to the app you came from.
- **Double-Click Titlebar to Maximize / Restore:** Uses stable `CGWindowID` tracking to reliably toggle between maximized and original window size. A window snapped to a half, third or quarter is maximized too; double-clicking it again restores its size from before it was snapped.
- **Drag-to-Edge Window Snapping:** Drag a window to the top edge (maximize), left/right edges (halves), or screen corners (quarters) with a translucent preview overlay.
- **Unsnap Window on Drag:** Dragging a snapped/maximized window away automatically restores its previous size under the cursor (unless you've resized it by hand since).
- **Modifier + Drag (`⌃⌘`):** Hold `⌃⌘` + left-drag anywhere in a window to move it, or `⌃⌘` + right-drag to resize it. A `⌃⌘`-click without dragging still reaches the app (e.g. Xcode's jump to definition).
- **Keyboard Shortcuts:**
  - `⌃⌥←` / `⌃⌥→` — Left / Right half. Press again to cycle through two thirds and one third of the screen (as long as you haven't moved or resized the window in between); this can be switched off in **Settings → General**.
  - `⌃⌥⇧↑` / `⌃⌥⇧↓` — Top / Bottom half
  - `⌃⌥U` / `⌃⌥I` / `⌃⌥J` / `⌃⌥K` — Top left / Top right / Bottom left / Bottom right quarter
  - `⌃⌥F` — Center third
  - `⌃⌥↑` — Maximize
  - `⌃⌥↓` — Restore previous size (or center)
  - `⌃⌥C` — Center window
  - `⌃⌥⌘←` / `⌃⌥⌘→` — Move window to the display on the left / right
  - Left / Right third, Left / Right two thirds, and Saved Layouts 1–3 have no default shortcut; assign one in **Settings → Shortcuts**.

### Mouse & Keep Awake
- **Mouse-Only Scroll Wheel Inversion:** Reverses vertical scrolling only for discrete mouse scroll wheels (`scrollWheelEventIsContinuous == 0`), leaving the Trackpad untouched.
- **Smooth Mouse Scrolling:** 120Hz exponential-decay interpolation for notched mouse wheels (0% idle CPU, isolated event source so coasting never triggers accidental `⌘`-zoom).
- **Mouse Side Buttons:** Mouse buttons 4 & 5 go Back and Forward in Safari and Finder: `⌘[`/`⌘]` where the keyboard layout has plain `[` `]` keys, otherwise `⌘←`/`⌘→` in Safari and `⌘Ö`/`⌘Ä` in Finder (German-style layouts such as "ABC – QWERTZ"). Other apps get the buttons unchanged: Chrome, Firefox and other browsers handle them themselves.
- **Keep Awake:** Native `IOPMAssertion` to prevent display/system sleep (Indefinitely, 30m, 1h, 2h) with a coffee-cup menu bar indicator.

### Settings, Pause & Excluded Apps
- **Settings window (`⌘,` in the menu):** five tabs (**General**, **Layouts**, **Shortcuts**, **Excluded Apps**, **Diagnostics**). Click a shortcut field and press the new combination; `⌫` clears it, `⎋` cancels. Combinations already used by another action, or using only `⌥`/`⌥⇧` (which macOS needs for typing), are refused, and one that macOS won't register is flagged. If an update brings a new default that you've already given to another action, your choice is kept and the new action starts without a shortcut.
- **Pause MacQoL:** from the menu (or a shortcut you assign) switches off all shortcuts and the mouse and window features until you resume. Clipboard history and Keep Awake keep running. MacQoL always starts unpaused.
- **Excluded apps:** while an excluded app is in front, MacQoL's shortcuts and mouse and window features are off, so the app gets your keys and clicks unchanged. (An excluded app's own shortcut still brings it to the front, but can't take you back.) Copies made in an excluded app also stay out of the clipboard history (this can be switched off). Add apps in **Settings → Excluded Apps**, or use **Disable in ‹App›** in the menu for the app in front.

## Permissions
- **Controlling other apps:** needed for the mouse and window features and for shortcuts that act on other apps (pasting, moving windows); those shortcuts stay inactive until it's granted, so their keys reach your apps unchanged. macOS calls it **System & App Protection Override** from 27.3 on, **Device Control and Data Access** on 27.0 to 27.2, and **Accessibility** before that; if you allowed it before updating, it stays allowed. macOS 27 warns about everything an app with this permission could do, such as reading your data and watching what you type. MacQoL uses it to find and move windows, to follow the mouse and to paste; it never sees what you type, because its shortcuts are registered as system hot keys.
- **Screen Recording:** text/QR code extraction, pins and the screen ruler capture the screen with macOS's `screencapture` tool; live pins and those you pull larger capture one window with ScreenCaptureKit, for which macOS may ask again. If captures come back empty, check MacQoL under **Privacy & Security → Screen & System Audio Recording** (just **Screen Recording** on older versions). If it isn't listed there, add it with **+**.
- **Files & Folders (Desktop, Documents, Downloads):** pasting copied files from the clipboard history. The app you paste into can only open them if MacQoL may open them too, so macOS asks once per folder. If you refused, allow MacQoL under **Privacy & Security → Files & Folders**.

## Install
MacQoL needs macOS 13 Ventura or later, on Apple silicon or Intel.

Download the zip from the [latest release](https://github.com/ThiloICNS/MacQoL/releases/latest), open it, and move MacQoL to your Applications folder. MacQoL isn't checked by Apple, because that takes a paid developer account, so macOS blocks it the first time:

1. Open MacQoL and dismiss the warning.
2. Go to **System Settings → Privacy & Security**, scroll down to the line about MacQoL, and click **Open Anyway**. (On macOS 13 and 14, right-click MacQoL and choose **Open** instead.)
3. Let MacQoL control other apps, so it can move windows and paste (see [Permissions](#permissions)).
   - **Up to macOS 27.2:** MacQoL asks you, and you allow it.
   - **macOS 27.3 or later:** macOS no longer asks, so MacQoL shows you the steps. Under **System Settings → Privacy & Security → System & App Protection Override** (not **Accessibility**, which is for screen readers and the like), click **+** and choose MacQoL. Then pick the button that overrides the system protections and confirm the warnings. **Choose Apps** isn't enough, because MacQoL moves the windows of all your apps. [Apple explains the choice here](https://support.apple.com/149699).

To update, quit MacQoL and replace it with the new one. macOS may block the new one again (steps 1 and 2). MacQoL keeps its permissions.

## Build it yourself
This takes Xcode 15 or later, or just its Command Line Tools (Swift 5.9 or later). To install the tools: `xcode-select --install`.

Once, so macOS keeps MacQoL's permissions across rebuilds:
```bash
./scripts/create-signing-cert.sh
```

Then for each build (quit MacQoL first):
```bash
./build.sh
cp -R dist/MacQoL.app /Applications/
open /Applications/MacQoL.app
```

`create-signing-cert.sh` adds a self-signed code-signing certificate, "MacQoL Local Signing", to your login keychain, and `build.sh` signs with it whenever it's there. Apple doesn't know it, so it can't replace a developer account. The first build after creating it may ask whether `codesign` may use the key: choose **Always Allow**.

Without the certificate, builds are ad-hoc signed. macOS then treats every rebuild as a new app, so after each install you have to remove MacQoL from the list under **Privacy & Security** where you allowed it (see [Permissions](#permissions)) and add it again. Switching to the certificate needs that one last time.

`./scripts/test.sh` builds and runs the tests, which takes about a minute. They use MacQoL's real code, but a home folder, settings and clipboards of their own, so MacQoL can stay open meanwhile. `./scripts/test.sh Layouts` runs one group and shows every check; the groups are the files in `Tests/`. One test takes the keyboard for a second.

## Troubleshooting
- **Something doesn't work:** **Settings → Diagnostics** shows MacQoL's permissions, whether its mouse and window features are running, and which shortcuts have a problem. **Copy Diagnostics** puts a report on the clipboard to paste into a bug report: those details, your macOS version, keyboard layout and displays, and MacQoL's log since it started. It holds no clipboard, note or screen contents; log lines about window shortcuts name the app that was in front.
- **`Invalid manifest` with `Undefined symbols … PackageDescription.Package.__allocating_init`:** the Swift toolchain on that Mac is broken, not MacQoL. Its compiler and its package library come from different versions (often after an interrupted update), so every Swift package fails to build there. Point the command line at Xcode with `sudo xcode-select -s /Applications/Xcode.app/Contents/Developer`, or reinstall the Command Line Tools: `sudo rm -rf /Library/Developer/CommandLineTools`, then `xcode-select --install`. To check, build an empty package (`swift package init --type executable && swift build` in an empty folder): it fails the same way.
- **MacQoL loses its permissions with every build:** run `./scripts/create-signing-cert.sh` once (see above).
- **A new build doesn't seem to take effect:** quit MacQoL before copying it to /Applications. If it's still running, `open` only brings the old copy to the front, and copying over a running app can get it killed. **Settings → Diagnostics** says so when the copy on disk is newer than the one running.
