import os

/// Diagnostics for what MacQoL can't see from outside, mainly how apps react to window changes.
/// Only decisions and failures are logged, plus one line per window shortcut, so that a shortcut that never
/// arrived can be told apart from one that found no window. Read them with:
///
///     log show --last 10m --predicate 'subsystem == "com.local.MacQoL"'
///
/// or copy them with Settings → Diagnostics → Copy Diagnostics.
enum Log {
    static let subsystem = "com.local.MacQoL"
    static let windows = Logger(subsystem: subsystem, category: "windows")
    /// Never names, paths or other clipboard contents: only counts, types and results.
    static let clipboard = Logger(subsystem: subsystem, category: "clipboard")
}
