import AppKit

/// Guests edit a note of the shared canvas (0.4.473). The owner allows it for
/// one note at a time, off for every note until then: what stands in a note is
/// read by the agents docked to it. The page gets the note's live tasks and
/// plain lines, never the archive or the agent's own `%%` notes, and says what
/// it wants changed; only this Mac changes the note.
extension CanvasShare {
    static let guestTextLimit = 2000
    static let guestItemsLimit = 300

    func canEdit(_ w: CanvasWindowView) -> Bool {
        Self.allows(.edit) && w.contentPane is NotePane && state?.edit?.contains(w.id) == true && shownWindows().contains { $0 === w }
    }

    func letEdit(_ w: CanvasWindowView, _ on: Bool) {
        guard var s = state, w.contentPane is NotePane, !on || Self.allows(.edit) else { return }
        var ids = Set(s.edit ?? [])
        if on { ids.insert(w.id) } else { ids.remove(w.id) }
        s.edit = ids.isEmpty ? nil : ids.sorted()
        noteRevisions[w.id] = nil
        state = s
        Log.info("share", "guests \(on ? "may" : "may no longer") edit note \(w.id.prefix(8))")
    }

    /// What a guest may read and change, top to bottom.
    static func items(of text: String) -> [[String: Any]] {
        let ls = NoteMerge.lines(text)
        let hidden = hiddenLines(ls)
        let tasks = Dictionary(NoteText.tasks(in: text).map { ($0.line, $0) }, uniquingKeysWith: { a, _ in a })
        var out: [[String: Any]] = []
        for (i, l) in ls.enumerated() where !hidden.contains(i) && out.count < guestItemsLimit {
            if let t = tasks[i] {
                var e: [String: Any] = ["k": "task", "text": t.text, "box": t.box]
                let talk = t.thread.filter { !$0.text.isEmpty }.suffix(20).map { ["agent": $0.agent, "text": String($0.text.prefix(4000))] as [String: Any] }
                if !talk.isEmpty { e["thread"] = talk }
                if !t.options.isEmpty, !t.answered { e["options"] = t.options }
                out.append(e)
            } else if !NoteText.isComment(l), !NoteMerge.isBlank(l) {
                out.append(["k": isHead(ls, i) ? "head" : "line", "text": l])
            }
        }
        return out
    }

    /// The archive and the agent's `%%` notes: never shown to a guest.
    static func hiddenLines(_ ls: [String]) -> IndexSet {
        var hidden = IndexSet()
        for r in NoteText.archiveBlocks(ls) { hidden.insert(integersIn: r) }
        for b in NoteText.serviceBlocks(ls) { hidden.insert(integersIn: b.span) }
        return hidden
    }

    /// Every plain line counts as a heading in a note; here only the title
    /// and a line right over tasks are, the rest is text to edit.
    static func isHead(_ ls: [String], _ i: Int) -> Bool {
        let next = ls[(i + 1)...].first { !NoteMerge.isBlank($0) }
        return i == 0 || (NoteText.isHeading(ls[i], index: i) && next.map(NoteText.isTask) == true)
    }

    func notes(_ w: CanvasWindowView) -> String? {
        guard canEdit(w), let pane = w.contentPane as? NotePane else { return nil }
        return Self.json(["t": "note", "id": w.id, "items": Self.items(of: pane.text)])
    }

    /// A guest's words as lines of a note: nothing that opens a block, speaks
    /// as an agent or makes a box of its own.
    static func guestLines(_ said: String) -> [String] {
        String(said.prefix(guestTextLimit)).components(separatedBy: .newlines).compactMap { line in
            var l = String(line.unicodeScalars.filter { !CharacterSet.controlCharacters.contains($0) }).trimmingCharacters(in: .whitespaces)
            // Until nothing changes (26.12): `[ ] > yes` lost its box and
            // stood as the person's comment, `[ ] %%` opened a block.
            while true {
                let was = l
                while let c = l.first, ">%:".contains(c) { l = String(l.dropFirst()).trimmingCharacters(in: .whitespaces) }
                while NoteText.isTask(l) { l = String(l.dropFirst(3)).trimmingCharacters(in: .whitespaces) }
                if l == was { break }
            }
            return l.isEmpty || l.hasPrefix(">") || l.hasPrefix("%%") || l.hasPrefix(":::") ? nil : l
        }
    }

    /// Nil when done, else why not, in words for the page.
    func edit(_ m: [String: Any], by guest: Guest) -> String? {
        guard let id = m["win"] as? String, let w = shownWindows().first(where: { $0.id == id }), canEdit(w),
              let pane = w.contentPane as? NotePane else { return "The owner no longer lets guests edit this note." }
        let gone = "Someone changed this line meanwhile."
        let was = m["item"] as? String ?? "", lines = Self.guestLines(m["text"] as? String ?? "")
        // The archive and the agent's notes are not the guest's to name.
        let items = Self.items(of: pane.text)
        func has(_ kind: String) -> Bool { items.contains { $0["k"] as? String == kind && $0["text"] as? String == was } }
        let op = m["op"] as? String ?? ""
        var text: String?
        var wrote: [String] = []
        switch op {
        case "done":
            guard let t = Self.visibleTask(pane.text, was) else { return gone }
            let on = m["on"] as? Bool ?? true
            text = NoteText.updateTask(in: pane.text, number: t.number, match: nil, newText: nil, done: on, partial: nil)
            if let done = text, done != pane.text {
                text = Self.mark(done, task: t.line, by: guest, L(on ? "marked done by link" : "reopened by link"))
            }
        case "text":
            guard !lines.isEmpty else { return "A task needs words." }
            guard let t = Self.visibleTask(pane.text, was) else { return gone }
            let new = lines.joined(separator: " ")
            text = NoteText.updateTask(in: pane.text, number: t.number, match: nil, newText: new, done: nil, partial: nil)
            if let edited = text, new != t.text {
                let old = t.text.count > 200 ? String(t.text.prefix(200)) + "…" : t.text
                text = Self.mark(edited, task: t.line, by: guest, L("edited by link, was: %@", old))
            }
        case "line":
            guard has("line") else { return gone }
            var ls = NoteMerge.lines(pane.text)
            // The line the guest sees: never a twin of it in the archive or
            // the agent's notes (26.12).
            let hidden = Self.hiddenLines(ls)
            guard !lines.isEmpty, let i = ls.indices.first(where: {
                ls[$0] == was && !hidden.contains($0) && !NoteText.isComment(ls[$0]) && !Self.isHead(ls, $0)
            }) else { return lines.isEmpty ? "A line needs words." : gone }
            ls.replaceSubrange(i...i, with: lines)
            text = ls.joined(separator: "\n")
            wrote = lines
        case "add":
            guard !lines.isEmpty else { return "A task needs words." }
            let task = lines.joined(separator: " ")
            // Whose task it is stays in the note, for the owner and the agents.
            text = NoteText.addTask(to: pane.text, task: task, section: nil, done: false, field: false)
            text = NoteText.addComment(to: text!, task: NoteText.taskKey("[ ] " + task), number: nil,
                                       lines: NoteText.webCommentLines(name: guest.shownName, text: L("added by link")))
        case "reply":
            guard !lines.isEmpty else { return "An answer needs words." }
            guard has("task") else { return gone }
            snapshot(w, pane, guest)
            let said = NoteText.webCommentLines(name: guest.shownName, text: lines.joined(separator: "\n")).map { NoteText.fieldBody([$0]) }
            if let why = pane.replyForPerson(task: was, text: said.joined(separator: "\n"), guest: true) {
                Log.info("share", "a guest's answer was not taken: \(why)")
                return gone
            }
            changed(w, pane, op)
            return nil
        default: return "This page is out of date. Reload it."
        }
        guard let text else { return gone }
        snapshot(w, pane, guest)
        pane.applyExternalText(text)
        // A plain line has no field to carry whose it is: the journal keeps it.
        if !wrote.isEmpty { NoteJournal.shared.markGuestLines(note: w.id, wrote, text: pane.text) }
        changed(w, pane, op)
        return nil
    }

    /// The task the guest sees under that text: never a twin of it in the
    /// archive, a folded section or the agent's notes (26.12).
    static func visibleTask(_ text: String, _ named: String) -> NoteText.Task? {
        let hidden = hiddenLines(NoteMerge.lines(text))
        return NoteText.tasks(in: text).first { $0.text == named && !hidden.contains($0.line) }
    }

    /// A guest's change to a task stays in its field, the way `add` leaves
    /// one (26.12): the owner and the agents docked to the note see it came
    /// by link (`guest: true` and the notice in `note-get`), not from the owner.
    static func mark(_ text: String, task line: Int, by guest: Guest, _ what: String) -> String {
        var ls = NoteMerge.lines(text)
        guard ls.indices.contains(line) else { return text }
        NoteText.insertIntoField(&ls, taskLine: line, NoteText.webCommentLines(name: guest.shownName, text: what))
        return ls.joined(separator: "\n")
    }

    /// The note as it was: the owner brings it back from the history.
    private func snapshot(_ w: CanvasWindowView, _ pane: NotePane, _ guest: Guest) {
        if !w.isNoteMirror { NoteJournal.shared.snapshot(w.id, pane.text, source: "before:web") }
    }

    private func changed(_ w: CanvasWindowView, _ pane: NotePane, _ op: String) {
        w.title = NotePane.titleFrom(text: pane.text)
        controller?.scheduleSessionSave()
        Log.info("share", "note \(w.id.prefix(8)): \(op) by a guest")
    }
}
