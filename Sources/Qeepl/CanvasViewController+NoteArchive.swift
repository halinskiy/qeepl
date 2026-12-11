import AppKit

extension CanvasViewController {
    // MARK: - Note archive (0.4.93)

    /// A person creating a note (Option+Cmd+N, New Note, New Note Here) gets
    /// the note window at once; with anything in the archive, the window
    /// opens on the picker (0.4.96: inside the note, not a panel over the
    /// canvas). Typing searches or titles, Enter restores or starts the note,
    /// Esc drops the still empty note. Focus going elsewhere (moving the
    /// note, a click on another window) leaves the picker in it (0.4.160).
    func newNoteByPerson(frame: NSRect?) {
        if notePicker.isOpen, let host = notePicker.host, !host.isClosing {
            view.window?.makeFirstResponder(notePicker.field)
            return
        }
        let w = addNote(frame: frame)
        let archived = allArchivedNotes
        guard !archived.isEmpty, let pane = w.contentPane as? NotePane else { return }
        w.layoutSubtreeIfNeeded()
        notePicker.host = w
        let c = Theme.noteColor(pane.colorId)
        notePicker.open(notes: archived, dark: NotePane.darkNotes,
                        maxRows: Int((pane.bounds.height - NoteArchivePicker.chromeHeight) / NoteArchivePicker.rowHeight),
                        embeddedIn: c.background)
        notePicker.frame = pane.bounds
        notePicker.autoresizingMask = [.width, .height]
        pane.addSubview(notePicker, positioned: .above, relativeTo: nil)
        view.window?.makeFirstResponder(notePicker.field)
        notePicker.didFocus()
        Telemetry.shared.track("note_picker_open", ["archived": archived.count])
    }

    /// This Mac's closed notes and the other Mac's (0.4.125), newest first.
    var allArchivedNotes: [ArchivedNote] {
        (NoteArchive.shared.notes + noteSync.peerArchive).sorted { $0.created > $1.created }
    }

    /// The picker fills its note; the note's own resize carries it.
    func layoutNotePicker() {}

    func finishNotePicker(_ choice: NoteArchivePicker.Choice) {
        let host = notePicker.host
        notePicker.host = nil
        notePicker.removeFromSuperview()
        guard let host, !host.isClosing, let pane = host.contentPane as? NotePane else { return }
        switch choice {
        case .cancel:
            closeWindow(host, archive: false)
            if let w = activeWindow, !w.isClosing, w !== host { activateWindow(w, raise: false, focus: true) }
            else { view.window?.makeFirstResponder(worldView) }
        case .blank(let title):
            if let title { pane.text = title + "\n"; host.title = NotePane.titleFrom(text: pane.text) }
            activateWindow(host, raise: false, focus: true)
            pane.moveCaretToEnd()
            scheduleSessionSave()
            Telemetry.shared.track("note_new", ["titled": title != nil])
        case .restore(let note):
            let frame = host.frame
            closeWindow(host, archive: false)
            if note.peer != nil {
                noteSync.restorePeerArchived(note, frame: frame, focus: true, preserveFrame: true)
            } else {
                restoreArchivedNote(note, frame: frame, focus: true, preserveFrame: true)
            }
        }
    }

    /// Back on the canvas with its text, color and creation date; it leaves
    /// the archive until it is closed again.
    @discardableResult
    func restoreArchivedNote(_ note: ArchivedNote, frame: NSRect?, focus: Bool,
                             preserveFrame: Bool = false) -> CanvasWindowView {
        let id = canvasWindows.contains { $0.id == note.id } ? UUID().uuidString : note.id
        let w = addNote(text: note.text, frame: frame, focus: focus, id: id, color: note.color,
                        preserveFrame: preserveFrame, created: note.created)
        NoteArchive.shared.remove(id: note.id)
        Log.info("archive", "note \(note.id.prefix(8)) restored")
        Telemetry.shared.track("note_restore", ["tasks": note.total, "done": note.done])
        return w
    }

    /// Closing a note keeps it: the text goes to the archive. Empty notes
    /// and other windows have nothing to keep (true). False only when the
    /// archive could not be written.
    @discardableResult
    func archiveNote(_ w: CanvasWindowView) -> Bool {
        guard w.kind == .note, !w.isNoteMirror, let pane = w.contentPane as? NotePane,
              !pane.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return true }
        return NoteArchive.shared.add(id: w.id, title: w.title, text: pane.text, color: pane.colorId,
                                      created: pane.createdAt)
    }

    /// IPC `note-archive`: the archive for agents (reports of finished work).
    func noteArchiveReply(includeText: Bool) -> [String: Any] {
        let iso = ISO8601DateFormatter.shared
        let notes: [[String: Any]] = allArchivedNotes.map { n in
            var d: [String: Any] = ["id": n.id, "title": n.title, "created": iso.string(from: n.created),
                                    "closed": iso.string(from: n.closed), "done": n.done, "total": n.total]
            if let color = n.color { d["color"] = color }
            // Closed on the other Mac (0.4.125); restoring brings it here.
            if let host = n.host { d["host"] = host }
            if includeText { d["text"] = n.text }
            return d
        }
        return ["ok": true, "notes": notes]
    }
}
