# MacQoL

A tiny, native macOS menu-bar utility built in Swift with zero external dependencies.

## Features

### Clipboard & Screen Tools
- **Clipboard History (`⌃⌥V`):** Instant searchable history of the last 80 text & image items (automatically ignores passwords/concealed clipboard items).
  - `↵` Paste · `⇧↵` Paste as Plain Text · `⌘⌫` Delete item · `⎋` Close
- **Instant Screen OCR (`⌘⇧2`):** Select any area on screen (videos, slides, PDFs, images) to extract text locally via Apple Vision and copy it straight to the clipboard.
- **Pinned Screenshots (`⌘⇧6`):** Select any area on screen to float it always-on-top right where you captured it.
  - Drag to move · Scroll to zoom (`30%–350%`) · `⌥`+Scroll to adjust opacity · Double-click (or `×`) to close · Right-click to copy image or run OCR.
- **Plain-Text Paste (`⌘⇧V`):** Strips formatting before pasting and restores the original rich clipboard afterwards.

### Window Management
- **Double-Click Titlebar to Maximize / Restore:** Uses stable `CGWindowID` tracking to reliably toggle between maximized and original window size.
- **Drag-to-Edge Window Snapping:** Drag a window to the top edge (maximize), left/right edges (halves), or screen corners (quarters) with a translucent preview overlay.
- **Unsnap Window on Drag:** Dragging a snapped/maximized window away automatically restores its previous size under the cursor.
- **Modifier + Drag (`⌃⌘`):** Hold `⌃⌘` + left-drag anywhere in a window to move it, or `⌃⌘` + right-drag to resize it.
- **Keyboard Shortcuts:**
  - `⌃⌥←` / `⌃⌥→` — Left / Right half
  - `⌃⌥↑` — Maximize
  - `⌃⌥↓` — Restore previous size (or center)
  - `⌃⌥C` — Center window
  - `⌃⌥⌘←` / `⌃⌥⌘→` — Move window to previous / next monitor

### Mouse & Keep Awake
- **Mouse-Only Scroll Wheel Inversion:** Reverses vertical scrolling only for discrete mouse scroll wheels (`scrollWheelEventIsContinuous == 0`), leaving the Trackpad untouched.
- **Smooth Mouse Scrolling:** 120Hz exponential-decay interpolation for notched mouse wheels (0% idle CPU).
- **Mouse Side Buttons:** Layout-aware mapping of mouse buttons 4 & 5 to Back and Forward (`⌘←`/`⌘→` in browsers, `⌘Ö`/`⌘Ä` or `⌘[`/`⌘]` in Finder).
- **Keep Awake:** Native `IOPMAssertion` to prevent display/system sleep (Indefinitely, 30m, 1h, 2h) with a coffee-cup menu bar indicator.

## Build & Install
```bash
./build.sh
cp -R dist/MacQoL.app /Applications/
open /Applications/MacQoL.app
```
