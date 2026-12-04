import Cocoa

/// Picks a color anywhere on screen with the system's magnifier loupe and copies it as a hex value.
enum ColorPicker {
    /// Held while the loupe is open.
    private static var sampler: NSColorSampler?

    static var isPicking: Bool {
        sampler != nil
    }

    static func pick() {
        DispatchQueue.main.async {
            guard sampler == nil else { return }
            let previousApp = NSApp.isActive ? nil : NSWorkspace.shared.frontmostApplication
            let sampler = NSColorSampler()
            self.sampler = sampler

            // Activate so the loupe reliably receives ⎋ to cancel in accessory mode
            NSApp.activate(ignoringOtherApps: true)

            sampler.show { color in
                DispatchQueue.main.async {
                    Self.sampler = nil
                    if let previousApp, previousApp != NSRunningApplication.current {
                        previousApp.activate()
                    }
                    guard let color else { return } // ⎋ cancels
                    guard let hex = hexString(for: color) else {
                        HUDToast.show("Couldn't read that color")
                        return
                    }
                    let pb = NSPasteboard.general
                    pb.clearContents()
                    pb.setString(hex, forType: .string)
                    HUDToast.show("✓ Copied \(hex)")
                }
            }
        }
    }

    /// "#RRGGBB" in sRGB (the space hex colors are read in), or nil if the color can't be converted.
    /// Colors outside sRGB (from a wide-gamut display) are clamped.
    static func hexString(for color: NSColor) -> String? {
        guard let rgb = color.usingColorSpace(.sRGB) else { return nil }
        func byte(_ component: CGFloat) -> Int {
            Int((min(max(component, 0), 1) * 255).rounded())
        }
        return String(format: "#%02X%02X%02X", byte(rgb.redComponent), byte(rgb.greenComponent), byte(rgb.blueComponent))
    }
}
