import Cocoa

/// Plain-text paste (⌘⇧V): puts the clipboard's plain text on the pasteboard, pastes, then puts the
/// original (rich) content back.
///
/// The plain text has to stay on the pasteboard until the target app has read it, so the original items
/// are restored `restoreDelay` after the paste was actually sent (sending may wait, e.g. until the
/// shortcut's modifier keys are released). If plain-text paste fires again before the restore (a double
/// press, or a press while the first one is still waiting), the saved snapshot of the *original* content is
/// reused. Taking a new snapshot then would capture MacQoL's own plain-text stand-in, and the rich content
/// would be lost.
final class PlainTextPaster {
    /// Marks MacQoL's temporary plain text so clipboard managers (including MacQoL's own history) skip it.
    static let transientType = NSPasteboard.PasteboardType("org.nspasteboard.TransientType")

    private typealias Snapshot = [[NSPasteboard.PasteboardType: Data]]

    /// The original content waiting to be put back.
    private struct Pending {
        let items: Snapshot
        /// The pasteboard's change count right after MacQoL wrote the plain text.
        let changeCount: Int
        /// Scheduled once the paste has actually been sent.
        var restore: DispatchWorkItem?
    }

    private let pasteboard: NSPasteboard
    private let restoreDelay: TimeInterval
    private let beforeOverwrite: () -> Void
    private let sendPaste: (_ didSend: @escaping () -> Void) -> Void
    private let didWritePasteboard: () -> Void
    private var pending: Pending?

    /// - Parameters:
    ///   - beforeOverwrite: called before MacQoL replaces the pasteboard, so the clipboard history can record
    ///     a copy made less than one poll interval ago.
    ///   - sendPaste: posts ⌘V to the frontmost app, possibly a little later, and calls `didSend` right
    ///     after posting it.
    ///   - didWritePasteboard: called after each pasteboard write, so the clipboard history can ignore it.
    init(
        pasteboard: NSPasteboard = .general,
        restoreDelay: TimeInterval = 0.18,
        beforeOverwrite: @escaping () -> Void = {},
        sendPaste: @escaping (_ didSend: @escaping () -> Void) -> Void,
        didWritePasteboard: @escaping () -> Void = {}
    ) {
        self.pasteboard = pasteboard
        self.restoreDelay = restoreDelay
        self.beforeOverwrite = beforeOverwrite
        self.sendPaste = sendPaste
        self.didWritePasteboard = didWritePasteboard
    }

    /// Call on the main thread.
    func paste() {
        let pb = pasteboard

        // MacQoL's plain-text stand-in is still on the pasteboard from a moment ago:
        // paste it again and keep the snapshot of the original content.
        if let current = pending, pb.changeCount == current.changeCount {
            current.restore?.cancel()
            pending?.restore = nil
            send(expecting: current.changeCount)
            return
        }

        // Nothing pending, or the user copied something else since: start from what's there now.
        pending?.restore?.cancel()
        pending = nil

        guard let plainText = pb.string(forType: .string) else {
            // Nothing text-like on the clipboard; fall back to a normal paste
            sendPaste {}
            return
        }

        beforeOverwrite()
        let original = Self.snapshot(of: pb)
        pb.clearContents()
        pb.setString(plainText, forType: .string)
        pb.setData(Data(), forType: Self.transientType)
        didWritePasteboard()

        if !original.isEmpty {
            pending = Pending(items: original, changeCount: pb.changeCount, restore: nil)
        }
        send(expecting: pb.changeCount)
    }

    private func send(expecting changeCount: Int) {
        sendPaste { [weak self] in
            self?.scheduleRestore(expecting: changeCount)
        }
    }

    private func scheduleRestore(expecting changeCount: Int) {
        // A newer paste may have taken over meanwhile; it schedules its own restore
        guard let current = pending, current.changeCount == changeCount else { return }
        current.restore?.cancel()

        let work = DispatchWorkItem { [weak self] in
            guard let self, let pending = self.pending, pending.changeCount == changeCount else { return }
            self.pending = nil
            // Don't overwrite something the user copied in the meantime
            guard self.pasteboard.changeCount == changeCount else { return }
            self.pasteboard.clearContents()
            self.pasteboard.writeObjects(pending.items.map { dict in
                let item = NSPasteboardItem()
                for (type, data) in dict {
                    item.setData(data, forType: type)
                }
                return item
            })
            self.didWritePasteboard()
        }
        pending?.restore = work
        DispatchQueue.main.asyncAfter(deadline: .now() + restoreDelay, execute: work)
    }

    private static func snapshot(of pb: NSPasteboard) -> Snapshot {
        (pb.pasteboardItems ?? []).map { item in
            var dict: [NSPasteboard.PasteboardType: Data] = [:]
            for type in item.types {
                if let data = item.data(forType: type) {
                    dict[type] = data
                }
            }
            return dict
        }
    }
}
