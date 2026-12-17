import os

/// Diagnostics for what MacQoL can't see from outside, mainly how apps react to window changes.
/// Only decisions and failures are logged, plus a line per window or app shortcut, so that a shortcut that
/// never arrived can be told apart from one that found no window. Read them with:
///
///     log show --last 10m --predicate 'subsystem == "com.local.MacQoL"'
///
/// or copy them with Settings → Diagnostics → Copy Diagnostics.
enum Log {
    static let subsystem = "com.local.MacQoL"
    static let windows = Logger(subsystem: subsystem, category: "windows")
    /// App shortcuts: which one and what came of it, never the app's name.
    static let apps = Logger(subsystem: subsystem, category: "apps")
    /// Live pins: sizes and why they stopped, never what they show.
    static let pins = Logger(subsystem: subsystem, category: "pins")
    /// Text recognition: whether macOS has prepared it and how long that took, never what was read.
    static let text = Logger(subsystem: subsystem, category: "text")
    /// Never names, paths or other clipboard contents: only counts, types and results.
    static let clipboard = Logger(subsystem: subsystem, category: "clipboard")
}
