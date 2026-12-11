import AppKit

/// A new poll cannot be missed ("I only see at the end that a
/// poll was there, and it holds the work up"). A note with a poll nobody
/// answered gets what a terminal that waits gets: the red frame, the Needs You
/// chip, the Dock badge and the menu bar count, a notification with the chime
/// while Qeepl is in the background. In front, a new poll also shows a toast.
/// Visiting the note does not clear it; answering every poll there does
/// (0.4.160).
extension CanvasViewController {
    func refreshPollAttention() {
        var seen = Set<String>()
        for w in canvasWindows where w.kind == .note && !w.isClosing {
            seen.insert(w.id)
            guard let pane = w.contentPane as? NotePane else { continue }
            // Unchanged since the last scan: nothing to read (0.4.202).
            if pollScanRevisions[w.id] == pane.textRevision { continue }
            pollScanRevisions[w.id] = pane.textRevision
            let text = pane.text
            let open = NoteText.unansweredPolls(in: text)
            let fresh = open.filter { !w.pendingPolls.contains($0) }
            w.pendingPolls = Set(open)
            guard let newest = fresh.last ?? (w.attention == nil ? open.last : nil) else {
                if open.isEmpty, w.attention == .asking { w.setAttention(nil) }
                continue
            }
            w.setAttention(.asking, message: L("Poll: %@", newest))
            if !fresh.isEmpty, NSApp.isActive, !w.isWatched {
                Toast.shared.show(L("New poll in \u{201C}%@\u{201D}", "\(w.title)"), kind: .info, duration: 5,
                                  button: ToastButton(title: L("Open")) { [weak self, weak w] in
                                      if let w, !w.isClosing { self?.flyToWindow(w) }
                                  })
            }
            Log.info("note", "note \(w.id.prefix(8)): \(fresh.count) new poll(s), \(open.count) waiting")
        }
        if pollScanRevisions.count > seen.count { pollScanRevisions = pollScanRevisions.filter { seen.contains($0.key) } }
    }
}
