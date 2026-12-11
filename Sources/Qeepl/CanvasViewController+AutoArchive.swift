import AppKit

/// Qeepl keeps the order of every note itself: agents' writes
/// are laid out as they land (`laidOut`), and this pass does the same for
/// the person's own edits every few seconds: tasks by status, done ones
/// straight into Done (no hour's wait any more, 0.4.119 had one), the
/// agent's `%%` notes, the folded sections, Done at the bottom.
extension CanvasViewController {
    static let layoutPassInterval: TimeInterval = 3
    /// The other Mac's person typing in a copy: their edits arrive in bits,
    /// the note keeps still until they paused this long.
    static let peerTypingPause: TimeInterval = 6

    func startAutoArchive() {
        let t = Timer(timeInterval: Self.layoutPassInterval, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.autoArchiveDoneTasks() }
        }
        t.tolerance = 0.5
        RunLoop.main.add(t, forMode: .common)
    }

    func autoArchiveDoneTasks(now: Date = Date()) {
        refreshPollAttention()
        for w in canvasWindows where w.kind == .note && !w.isClosing && !w.isNoteMirror {
            guard let pane = w.contentPane as? NotePane else { continue }
            // Not even read when its characters did not change (0.4.202).
            if laidOutRevisions[w.id] == pane.textRevision, laidOutTexts[w.id] != nil { continue }
            let text = pane.text
            // Nothing changed since the last pass: nothing to do (notes run
            // to hundreds of KB, the pass every few seconds).
            if laidOutTexts[w.id] == text { laidOutRevisions[w.id] = pane.textRevision; continue }
            // Never under the person's caret while they type in that note,
            // nor while the other Mac's person types in its copy.
            if w === activeWindow, pane.textView.window?.firstResponder === pane.textView, pane.textView.window?.isKeyWindow == true { continue }
            if let at = noteSync.personEditAt[w.id], now.timeIntervalSince(at) < Self.peerTypingPause { continue }
            let id = w.id
            let ordered = NoteText.enforceLayout(text, doneAt: { NoteJournal.shared.doneAt(note: id, key: $0) },
                                                 previous: laidOutTexts[w.id], now: now)
            laidOutTexts[w.id] = ordered
            guard ordered != text else { continue }
            let before = NoteText.tasks(in: text).filter(\.archived).count
            NoteJournal.shared.snapshot(id, text, source: "before:layout")
            pane.applyExternalText(ordered)
            scheduleSessionSave()
            let moved = NoteText.tasks(in: ordered).filter(\.archived).count - before
            Log.info("note", "note \(id.prefix(8)) put in order" + (moved > 0 ? ", \(moved) done task(s) into Done" : ""))
        }
    }
}
