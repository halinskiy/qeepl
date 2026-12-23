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
        w.contentPane is NotePane && state?.edit?.contains(w.id) == true && shownWindows().contains { $0 === w }
    }

    func letEdit(_ w: CanvasWindowView, _ on: Bool) {
        guard var s = state, w.contentPane is NotePane else { return }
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
        var hidden = IndexSet()
        for r in NoteText.archiveBlocks(ls) { hidden.insert(integersIn: r) }
        for b in NoteText.serviceBlocks(ls) { hidden.insert(integersIn: b.span) }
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
                // Every plain line counts as a heading in a note; here only the
                // title and a line right over tasks are, the rest is text to edit.
                let next = ls[(i + 1)...].first { !NoteMerge.isBlank($0) }
                let head = i == 0 || (NoteText.isHeading(l, index: i) && next.map(NoteText.isTask) == true)
                out.append(["k": head ? "head" : "line", "text": l])
            }
        }
        return out
    }

    func notes(_ w: CanvasWindowView) -> String? {
        guard canEdit(w), let pane = w.contentPane as? NotePane else { return nil }
        return Self.json(["t": "note", "id": w.id, "items": Self.items(of: pane.text)])
    }

    /// A guest's words as lines of a note: nothing that opens a block, speaks
    /// as an agent or makes a box of its own.
    static func guestLines(_ said: String) -> [String] {
        String(said.prefix(guestTextLimit)).components(separatedBy: .newlines).map { line in
            var l = String(line.unicodeScalars.filter { !CharacterSet.controlCharacters.contains($0) }).trimmingCharacters(in: .whitespaces)
            while let c = l.first, ">%:".contains(c) { l = String(l.dropFirst()).trimmingCharacters(in: .whitespaces) }
            while NoteText.isTask(l) { l = String(l.dropFirst(3)).trimmingCharacters(in: .whitespaces) }
            return l
        }.filter { !$0.isEmpty }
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
        switch op {
        case "done":
            guard has("task") else { return gone }
            text = NoteText.updateTask(in: pane.text, number: nil, match: was, newText: nil, done: m["on"] as? Bool ?? true, partial: nil)
        case "text":
            guard !lines.isEmpty else { return "A task needs words." }
            guard has("task") else { return gone }
            text = NoteText.updateTask(in: pane.text, number: nil, match: was, newText: lines.joined(separator: " "), done: nil, partial: nil)
        case "line":
            guard has("line") else { return gone }
            var ls = NoteMerge.lines(pane.text)
            guard !lines.isEmpty, let i = ls.firstIndex(of: was) else { return lines.isEmpty ? "A line needs words." : gone }
            ls.replaceSubrange(i...i, with: lines)
            text = ls.joined(separator: "\n")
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
            if let why = pane.replyForPerson(task: was, text: said.joined(separator: "\n")) {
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
        changed(w, pane, op)
        return nil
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
