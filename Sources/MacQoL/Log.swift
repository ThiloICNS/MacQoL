import os

/// Diagnostics for what MacQoL can't see from outside, mainly how apps react to window changes.
/// Only decisions and failures are logged, not ordinary events. Read them with:
///
///     log show --last 10m --predicate 'subsystem == "com.local.MacQoL"'
enum Log {
    static let windows = Logger(subsystem: "com.local.MacQoL", category: "windows")
}
