import Foundation

/// A note docked to an ssh terminal (14.12): Claude on the server works in it
/// like the agents on this Mac. It has no qeepl MCP and no socket of Qeepl's,
/// so it runs a small script there (`tool`) that leaves a request in the
/// session's outbox; the follower (`RemoteTalk`) carries it here and the
/// answer back. The person's answers in the note are typed into its box, the
/// way a docked terminal's words are.
enum ServerNotes {
    /// The command lines an agent on a server may send; everything else of
    /// Qeepl stays out of its reach.
    static let commands: Set<String> = ["note-get", "note-set", "task-add", "task-update", "task-reply"]

    /// ~/.qeepl/bin/qeepl-note there: JSON in, JSON out.
    static let tool = #"""
    #!/bin/sh
    # Qeepl (qeepl.app): the note docked to this session's terminal on the Mac.
    # qeepl-note SESSION <<'JSON' ... JSON    (or the JSON as the last argument)
    s=$1; d=$HOME/.qeepl; o=$d/outbox/$s; i=$d/inbox/$s
    if [ -z "$s" ] || [ ! -d "$i" ]; then echo '{"ok":false,"error":"no such Qeepl session: use the command as Qeepl gave it"}'; exit 1; fi
    if [ ! -s "$d/link/$s.md" ]; then echo '{"ok":false,"error":"no note is docked to this terminal now, or the Mac is not connected"}'; exit 1; fi
    shift
    n=$$-$(date +%s).note
    if [ $# -gt 0 ]; then printf '%s\n' "$*" > "$o/$n.tmp"; else cat > "$o/$n.tmp"; fi
    mv "$o/$n.tmp" "$o/$n" || exit 1
    k=0
    while [ $k -lt 60 ]; do
      if [ -f "$i/$n" ]; then cat "$i/$n"; echo; rm -f "$i/$n"; exit 0; fi
      sleep 0.5 2>/dev/null || sleep 1
      k=$((k+1))
    done
    rm -f "$o/$n"
    echo '{"ok":false,"error":"the Mac did not answer in 30 s, nothing was changed: try again"}'; exit 1
    """#

    /// The request as the agent wrote it, with nothing in it that would name
    /// another caller. MCP names pass too: it may know them from a Mac.
    static func request(_ body: String, caller: String) -> [String: Any]? {
        guard let raw = try? JSONSerialization.jsonObject(with: Data(body.utf8)) as? [String: Any],
              var cmd = raw["cmd"] as? String else { return nil }
        if cmd.hasPrefix("qeepl_") { cmd = cmd.dropFirst("qeepl_".count).replacingOccurrences(of: "_", with: "-") }
        guard commands.contains(cmd) else { return nil }
        var request = raw.filter { !$0.key.hasPrefix("_") }
        request["cmd"] = cmd
        request["caller"] = caller
        return request
    }

    /// What was already said to a server's agent, kept over restarts of
    /// Qeepl: typed into its box again, each update would start a turn there.
    static func firstTime(_ what: String, defaults: UserDefaults = .standard) -> Bool {
        let mark = String(what.utf8.reduce(UInt64(14_695_981_039_346_656_037)) { ($0 ^ UInt64($1)) &* 1_099_511_628_211 }, radix: 36)
        var told = defaults.stringArray(forKey: toldKey) ?? []
        guard !told.contains(mark) else { return false }
        told.append(mark)
        defaults.set(Array(told.suffix(600)), forKey: toldKey)
        return true
    }
    static let toldKey = "serverNotes.told"
}

extension CanvasViewController {
    /// How an agent on a server reaches the notes docked to its terminal `id`.
    func serverNoteContext(for id: String, session: String) -> String? {
        let notes = workNotes(of: id), sources = sourceNotes(of: id)
        guard !notes.isEmpty || !sources.isEmpty else { return nil }
        func named(_ list: [(CanvasWindowView, NotePane)]) -> String {
            list.map { w, _ in "\"\(w.title.isEmpty ? "Note" : w.title)\"" + (notes.count + sources.count > 1 ? " (id \(w.id))" : "") }.joined(separator: ", ")
        }
        let run = "~/.qeepl/bin/qeepl-note \(session)"
        var parts: [String] = []
        if !notes.isEmpty {
            let others = notes.flatMap { coWriters(of: $0.0, besides: id) }
            let me = canvasWindows.first { $0.id == id }.map { Self.agentName($0.title) } ?? "Server"
            let host = canvasWindows.first { $0.id == id }?.sshHost ?? "server"
            parts.append("""
            Qeepl: this terminal is docked to the \(notes.count == 1 ? "note" : "notes") \(named(notes)), the person's live task board for your work here. \
            You read and write it with one command in Bash; it takes JSON and prints JSON:
            \(run) <<'JSON'
            {"cmd":"note-get"}
            JSON
            The other requests, the same way:
            {"cmd":"task-add","section":"SECTION","tasks":["one task per piece of work"]}
            {"cmd":"task-update","task":"part of its text","working":true,"estimate":"5-15m"} when you start it, then "done":true, "partial":true or "failed":true with a one-line "comment"
            {"cmd":"task-reply","task":"part of its text","text":"a question or an answer to the person","options":["only for","clear choices"],"recommended":"clear choices"}
            {"cmd":"note-set","text":"whole note"} only for the title (first line) of an empty note
            \(notes.count > 1 ? "Add \"id\" to say which note. " : "")\
            Keep it current by yourself: put your work in as tasks in the person's language, let the one you are on spin, close each one you touched in the same turn, and ask the person there, not here. \
            Their answers are typed into your box as "Qeepl note ...".\(others.isEmpty ? ""
                : " \(others.joined(separator: ", ")) \(others.count == 1 ? "writes" : "write") in it too: keep yours under one heading of your own, \"\(me) · \(host)\", and leave the other tasks alone.")
            """)
        }
        if !sources.isEmpty {
            parts.append("""
            Qeepl: the person's own \(sources.count == 1 ? "note" : "notes") \(named(sources)) \(sources.count == 1 ? "is" : "are") docked to this terminal as a source to read, never to write in: \
            \(run) '{"cmd":"note-get"\(notes.count + sources.count > 1 ? ",\"id\":\"…\"" : "")}'
            """)
        }
        return parts.joined(separator: "\n\n")
    }

    /// A request of the note tool on a server, from the terminal `id`. The
    /// same gates as for an agent here: only notes docked to that terminal.
    func serverNoteReply(_ body: String, from id: String) -> [String: Any] {
        guard var request = ServerNotes.request(body, caller: id) else {
            return ["ok": false, "error": "send one JSON object with \"cmd\": note-get, task-add, task-update, task-reply or note-set"]
        }
        if (request["id"] as? String ?? "").isEmpty {
            guard let note = workNotes(of: id).first ?? sourceNotes(of: id).first else {
                return ["ok": false, "error": "no note is docked to this terminal now"]
            }
            request["id"] = note.0.id
        }
        var reply = handleNoteControl(request) ?? ["ok": false, "error": "unknown request"]
        // The tasks say it all; the whole text with the archive only when asked.
        if request["cmd"] as? String == "note-get", (request["full"] as? Bool) != true {
            reply["text"] = nil
            if let tasks = reply["tasks"] as? [[String: Any]] { reply["tasks"] = tasks.filter { ($0["archived"] as? Bool) != true } }
        }
        return reply
    }

    /// What waits to be typed into the box of the Claude on a server: how to
    /// use the note, when its hook there does not say it before each prompt,
    /// and the person's new answers. Called every 2 s; nil when nothing new.
    func serverNoteNews(for id: String, conversation: String, context: String?, told: Bool) -> String? {
        let notes = workNotes(of: id)
        guard !notes.isEmpty else { return nil }
        let feed = NoteFeed.of(id)
        var parts: [String] = []
        if !told, let context, ServerNotes.firstTime("brief|\(id)|\(conversation)|" + notes.map(\.0.id).sorted().joined(separator: ",")) {
            parts.append(context + "\nStart now: read the note and put your current work in it.")
        }
        var others = false
        for (w, pane) in notes {
            let new = awaitingAnswers(note: w, pane: pane, feed: feed).filter { $0.settled && !feed.seen.contains($0.sig) }
            feed.seen.formUnion(new.map(\.sig))
            let fresh = new.filter { ServerNotes.firstTime("answer|\(id)|" + $0.sig) }
            guard !fresh.isEmpty else { continue }
            parts.append(Self.describe(fresh, note: w))
            others = others || !coWriters(of: w, besides: id).isEmpty
            Log.info("note", "note \(w.id.prefix(8)): \(fresh.count) answer(s) typed to the server's agent in \(id.prefix(8))")
        }
        guard !parts.isEmpty else { return nil }
        if parts.last?.hasPrefix("Qeepl note") == true {
            parts.append("Answer under each one (task-reply), do what they ask and close the task."
                         + (others ? " A task of the other agent's: leave it to them." : ""))
        }
        return parts.joined(separator: "\n\n")
    }
}

extension TerminalPane {
    /// Types the note's news into the server Claude's box and sends it: never
    /// into a menu of its, never over words the person is writing there.
    func passServerNoteNews(context: String?) {
        guard let id = windowID, let w = enclosingCanvasWindow, let controller = w.controller, let talk = remoteTalk,
              let copy = talk.copy, let reads = talk.readsLink,
              !w.isLocked, w.agentState != .asking, Date().timeIntervalSince(typedAt ?? .distantPast) > 5,
              boxTakesWords else { return }
        guard let news = controller.serverNoteNews(for: id, conversation: (copy as NSString).lastPathComponent, context: context, told: reads) else { return }
        sendRaw(Data("\u{1b}[200~\(news)\u{1b}[201~".utf8))
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) { [weak self] in self?.sendRaw(Data("\r".utf8)) }
    }

    /// Claude's box is on the screen and empty.
    var boxTakesWords: Bool { (terminal as? PaneTerminalView)?.inputSelection?.boxIsEmpty == true }
}
