import AppKit

/// A note docked to a Claude terminal (0.4.108): the agent follows the note
/// by itself, nothing is ever typed into its terminal.
///  - After each of its steps (PostToolUse hook) the person's new answers
///    ride along with the step's result.
///  - It cannot end a turn while an open task the person answered has no
///    reply from it (Stop hook), once per answer, so it never loops.
///  - Idle, it keeps `qeeplctl note-watch` running in the background; that
///    ends when the person answers, and Claude Code wakes the agent.
final class NoteFeed {
    /// Answers already shown to the agent.
    var seen: Set<String> = []
    /// Answers it was already kept working for at a Stop.
    var raised: Set<String> = []
    /// When each answer text was first seen (a draft settles after 30 s).
    var firstSeen: [String: Date] = [:]
    /// Last poll of its `note-watch`: alive when recent.
    var lastWatch: Date?
    /// The waiter Claude's Stop hook runs in the background (0.4.216,
    /// `qeeplctl note-wake`, by process id): the newest one watches, an older
    /// one, or one started before the agent's next step, leaves.
    var waker: Int?
    var wakerSince: Date?
    /// Its waiter asked a moment ago: an answer would wake this agent.
    var isWaiting: Bool { lastWatch.map { Date().timeIntervalSince($0) < 60 } ?? false }
    var wakersSeen: [Int] = []
    /// What the waiter was last handed (28.11: an answer marked seen went
    /// into a socket the waiter had already given up on, Qeepl's main thread
    /// busy with the note's edit, and woke nobody). A waiter that got it
    /// exits; the same one asking again did not, so it is handed again.
    var handed: (waker: Int, text: String)?
    /// The agent's last own step or prompt (not a subagent's).
    var busyAt: Date?
    /// Asked once per user prompt to leave the watcher running.
    var askedForWatch = false
    /// Notes this agent was told how to keep (0.4.132): the rules and the
    /// first steps go once, the moment it is docked, not with its next prompt.
    var briefed: Set<String> = []
    /// When a briefed note stopped being docked (0.4.205): it is forgotten
    /// only after `briefGrace`. A restart of the Mac that owns the note drops
    /// the dock for a second, and every agent got the whole briefing again.
    var briefedLostAt: [String: Date] = [:]
    static let briefGrace: TimeInterval = 600

    func keepBriefed(_ linked: Set<String>, now: Date = Date()) {
        for id in briefed where !linked.contains(id) && briefedLostAt[id] == nil { briefedLostAt[id] = now }
        for id in linked { briefedLostAt[id] = nil }
        let expired = briefedLostAt.filter { now.timeIntervalSince($0.value) > Self.briefGrace }.map(\.key)
        briefed.subtract(expired)
        for id in expired { briefedLostAt[id] = nil }
    }
    /// Other agents on each note it was told about.
    var knownCoWriters: [String: Set<String>] = [:]
    /// Tasks this agent added, changed or answered in, per note (0.4.146):
    /// with two agents on one note neither hears answers in the tasks the
    /// other wrote in, or in their sections. In memory only, so after a
    /// restart tasks nobody claims go to every agent on the note.
    var mine: [String: Set<String>] = [:]
    /// Steps held back in a row because nothing of its spins (0.4.159).
    var spinDenials = 0

    /// A Claude terminal wrote these tasks of a note (`term:<id>` writers only).
    static func touched(note: String, writer: String, tasks: [String]) {
        guard writer.hasPrefix("term:"), !tasks.isEmpty else { return }
        of(String(writer.dropFirst(5))).mine[note, default: []].formUnion(tasks)
    }

    /// The terminal this feed belongs to.
    var terminal = ""

    static var byTerminal: [String: NoteFeed] = [:]
    static func of(_ terminal: String) -> NoteFeed {
        if let f = byTerminal[terminal] { return f }
        let f = NoteFeed()
        f.terminal = terminal
        byTerminal[terminal] = f
        return f
    }

    var watching: Bool { lastWatch.map { Date().timeIntervalSince($0) < 15 } ?? false }
}

struct AwaitingAnswer {
    let number: Int
    let task: String
    let answer: String
    let sig: String
    let settled: Bool
    let fresh: Bool
}

extension CanvasViewController {
    /// The docked notes an agent works in: its own and empty ones (an empty
    /// note becomes the agent's when it writes there). The person's own note
    /// is a source to read: no spinner rule, no waiting for its answers.
    func workNotes(of terminalID: String) -> [(CanvasWindowView, NotePane)] {
        linkedNotes(of: terminalID).filter { $0.1.agentNote || Self.isEmptyNote($0.1.text) }
    }

    /// The person's own notes docked to this terminal.
    func sourceNotes(of terminalID: String) -> [(CanvasWindowView, NotePane)] {
        linkedNotes(of: terminalID).filter { !$0.1.agentNote && !Self.isEmptyNote($0.1.text) }
    }

    /// The notes docked to this terminal (0.4.121: one or several).
    func linkedNotes(of terminalID: String) -> [(CanvasWindowView, NotePane)] {
        var out: [(CanvasWindowView, NotePane)] = partners(of: terminalID).compactMap { p in
            guard p.kind == .note, let pane = p.contentPane as? NotePane else { return nil }
            return (p, pane)
        }
        // Notes of the Mac connected to this one, docked there to this
        // terminal's mirror (0.4.132): followed here through their mirrors.
        for noteID in (crossNotes[terminalID] ?? [:]).keys {
            if let w = canvasWindows.first(where: { $0.id == "mirror-" + noteID }), let pane = w.contentPane as? NotePane,
               !out.contains(where: { $0.0 === w }) {
                out.append((w, pane))
            }
        }
        // A pair the other Mac reports (its note docked to this terminal),
        // also when its `cross-note` has not come again since a restart
        // (24.11: `note-watch` said "not docked" to a docked Helper and the
        // person's answers woke nobody).
        for link in remoteLinks {
            guard let other = link.other(than: terminalID),
                  let w = canvasWindows.first(where: { $0.id == other }), w.kind == .note,
                  let pane = w.contentPane as? NotePane, !out.contains(where: { $0.0 === w }) else { continue }
            out.append((w, pane))
        }
        return out
    }


    /// Open tasks whose thread ends with the person's words: the agent owes
    /// them a reply or the work.
    func awaitingAnswers(note w: CanvasWindowView, pane: NotePane, feed: NoteFeed, now: Date = Date()) -> [AwaitingAnswer] {
        var out: [AwaitingAnswer] = []
        var live = Set<String>()
        let tasks = NoteText.tasks(in: pane.text)
        // Everything but what another agent docked to this note wrote in, and
        // its sections (0.4.362). Until then only its own tasks went, and
        // `mine` lives in memory: after a restart another agent closed one
        // task, and the answer in the task it had worked on all day woke
        // nobody (05.12).
        let ownTasks = feed.mine[w.id] ?? []
        let ownSections = Set(tasks.filter { ownTasks.contains($0.text) }.compactMap(\.section))
        let theirTasks = NoteFeed.byTerminal.values
            .filter { $0 !== feed && !($0.mine[w.id] ?? []).isEmpty
                && linkedNotes(of: $0.terminal).contains { $0.0 === w } }
            .reduce(into: Set<String>()) { $0.formUnion($1.mine[w.id] ?? []) }
            .subtracting(ownTasks)
        let theirSections = Set(tasks.filter { theirTasks.contains($0.text) }.compactMap(\.section)).subtracting(ownSections)
        for t in tasks where !t.archived && t.box != "x" {
            // The person's words only: a guest's line from the share page is
            // never their answer and wakes nobody (26.12).
            guard let last = t.reply else { continue }
            if !ownTasks.contains(t.text),
               theirTasks.contains(t.text) || (t.section.map(theirSections.contains) ?? false) { continue }
            // Two agents on one note (0.4.123): a task another one is on
            // (its spinner) is not handed to this one.
            if t.box == ">", let owner = NoteWorking.shared.owner(note: w.id, task: t.text),
               owner != "term:" + feed.terminal { continue }
            let sig = w.id + "\u{1F}" + t.text + "\u{1F}" + last.text
            live.insert(sig)
            let first = feed.firstSeen[sig] ?? now
            feed.firstSeen[sig] = first
            // A note of the other Mac: its owner keeps the confirmations (0.4.132).
            // Only a sent answer (Return) reaches the agent (05.12): a pause
            // of 30 s handed over half-written ones.
            let confirmed = last.sentAs.contains { body in
                pane.remote?.isConfirmed(key: "task:" + t.text, answer: body)
                    ?? NoteJournal.shared.isConfirmed(note: w.id, key: "task:" + t.text, answer: body)
            }
            out.append(AwaitingAnswer(number: t.number, task: t.text, answer: last.text, sig: sig,
                                      settled: confirmed, fresh: !confirmed))
        }
        // Forget only this note's answers that are gone: other docked notes
        // keep theirs (0.4.121).
        let mine = w.id + "\u{1F}"
        feed.firstSeen = feed.firstSeen.filter { !$0.key.hasPrefix(mine) || live.contains($0.key) }
        return out
    }

    static func describe(_ list: [AwaitingAnswer], note w: CanvasWindowView) -> String {
        let title = w.title.isEmpty ? "note" : w.title
        let lines = list.map { a in
            "- task \(a.number) \"\(String(a.task.prefix(140)))\": \(String(a.answer.prefix(800)))"
        }
        return "Qeepl note \"\(title)\" (id \(w.id)): the person answered:\n" + lines.joined(separator: "\n")
    }

    /// What a Claude docked to notes is told before each prompt.
    func noteLinkContext(for terminalID: String, rewake: Bool = false) -> String? {
        let notes = workNotes(of: terminalID)
        let sources = sourceNotes(of: terminalID).map { w, _ in "\"\(w.title.isEmpty ? "note" : w.title)\" (id \(w.id))" }
        let sourceText = sources.isEmpty ? nil : "Qeepl: the person's own \(sources.count == 1 ? "note" : "notes") \(sources.joined(separator: ", ")) \(sources.count == 1 ? "is" : "are") docked to this terminal as a source: read \(sources.count == 1 ? "it" : "them") with qeepl_note_get when it helps, never write in \(sources.count == 1 ? "it" : "them"). Report and ask right here in the terminal."
        guard !notes.isEmpty else { return sourceText }
        let feed = NoteFeed.of(terminalID)
        feed.askedForWatch = false
        feed.raised = []
        feed.busyAt = Date()
        let brief = noteBriefing(terminal: terminalID, notes: notes, feed: feed)
        let named = notes.map { w, _ in "\"\(w.title.isEmpty ? "note" : w.title)\" (id \(w.id))" }.joined(separator: ", ")
        let waking = rewake
            ? "When your turn ends, Qeepl watches the note for you and wakes you when the person answers: start nothing for it."
            : "Before you end a turn, keep `qeeplctl note-watch` running in the background (Bash with run_in_background: true): it ends when the person answers, and that wakes you."
        var text = """
        Qeepl: this terminal is docked to the Qeepl \(notes.count == 1 ? "note" : "notes") \(named), the person's task board for your work here. \
        Follow the note rules of the qeepl MCP. The person answers in the note while you work: their new answers reach you after your steps, \
        and you cannot end a turn while an open task they answered has no reply from you (do it, or say in its field why not). \(waking)
        """
        for (w, pane) in notes {
            let waiting = awaitingAnswers(note: w, pane: pane, feed: feed).filter { !$0.fresh }
            if !waiting.isEmpty {
                text += "\n\n" + Self.describe(waiting, note: w)
                feed.seen.formUnion(waiting.map(\.sig))
            }
            // Before each prompt: the person may be answering a poll in this very message.
            if let polls = Self.pollsWaiting(pane.text, note: w) { text += "\n\n" + polls }
            if NoteText.serviceBlocks(pane.text.components(separatedBy: "\n")).isEmpty {
                text += "\n\nThe note \"\(w.title)\" has no `%% For the agent` block yet: start it in this turn with the sources, links and paths of your work, one line each."
            }
        }
        // How its estimates land, and its lessons from the misses.
        if let calibration = estimateCalibration(notes: notes) { text += "\n\n" + calibration }
        if let sourceText { text += "\n\n" + sourceText }
        return brief.map { $0 + "\n\n" + text } ?? text
    }

    /// An agent's name from its terminal's title, without the status mark
    /// Claude Code puts in front (◐ ◑ ◒ ◓ while working, ✳ when idle, a
    /// braille spinner): the mark changes all the time, and a name with it
    /// made each agent look new to the others every turn (0.4.147).
    static func agentName(_ title: String) -> String {
        let marks: Set<Unicode.Scalar> = ["·", "*", "•", "✳", "✻", "✽", "✶", "✢", "✦", "◐", "◑", "◒", "◓"]
        var scalars = Substring(title).unicodeScalars[...]
        while let s = scalars.first {
            if s.properties.isWhitespace { scalars = scalars.dropFirst(); continue }
            guard marks.contains(s) || (0x2800...0x28FF).contains(s.value) else { break }
            scalars = scalars.dropFirst()
            // Text/emoji presentation belongs to the removed status mark, not the name.
            if let selector = scalars.first, selector.value == 0xFE0E || selector.value == 0xFE0F {
                scalars = scalars.dropFirst()
            }
        }
        let name = String(String.UnicodeScalarView(scalars)).trimmingCharacters(in: .whitespaces)
        return name.isEmpty ? "terminal" : name
    }

    /// Agents other than `terminal` docked to this note, as names.
    func coWriters(of w: CanvasWindowView, besides terminal: String) -> [String] {
        var out: [String] = []
        for p in partners(of: w.id) where p.id != terminal && (p.kind == .terminal || p.kind == .remote) {
            out.append("\"\(Self.agentName(p.title))\"" + (p.kind == .remote ? " on the Mac \"\(p.hostBadge ?? "connected to this one")\"" : ""))
        }
        for (t, notes) in crossNotes where t != terminal && notes.keys.contains(where: { "mirror-" + $0 == w.id }) {
            if let tw = canvasWindows.first(where: { $0.id == t }) { out.append("\"\(Self.agentName(tw.title))\"") }
        }
        if w.isNoteMirror { out.append("the agents of the Mac \"\(w.hostBadge ?? "connected to this one")\" that keep it") }
        return out
    }

    /// What a Claude is told once when a note is docked to it (0.4.132):
    /// docking alone did not make agents keep the note the way the
    /// Project board is kept. Nil when it knows already;
    /// a short word when another agent joined one of its notes.
    func noteBriefing(terminal: String, notes: [(CanvasWindowView, NotePane)], feed: NoteFeed) -> String? {
        let ids = Set(notes.map(\.0.id))
        feed.keepBriefed(ids)
        feed.knownCoWriters = feed.knownCoWriters.filter { ids.contains($0.key) }
        let me = canvasWindows.first { $0.id == terminal }
        let mac = noteSync.selfName()
        let own = "\(me.map { Self.agentName($0.title) } ?? "Agent") · \(mac)"
        let fresh = notes.filter { !feed.briefed.contains($0.0.id) }
        var parts: [String] = []
        if !fresh.isEmpty {
            let named = fresh.map { w, _ in
                "\"\(w.title.isEmpty ? "note" : w.title)\" (id \(w.id)"
                    + (w.isNoteMirror ? ", a note of the Mac \"\(w.hostBadge ?? "connected to this one")\": your writes go there and merge" : "") + ")"
            }.joined(separator: ", ")
            let others = fresh.flatMap { coWriters(of: $0.0, besides: terminal) }
            parts.append("""
            Qeepl: this terminal was just docked to the note \(named). From now on it is the person's live board for your work here; keep it current by yourself, without being asked. Keep all of it in this note: never start another note for this work (qeepl_note from this terminal refuses).
            1. Now, before your next step: read it (qeepl_note_get) and put your work in it with qeepl_task_add, one task per piece of work: what you are doing in this session and what you plan next.\(fresh.contains { $0.1.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
                ? " An empty note gets a title first: qeepl_note_set {id, text} with a short title as the first line and your tasks under it." : "") \(others.isEmpty
                ? "Group them under short section headings in capitals (for example В РАБОТЕ, ДАЛЬШЕ, ВОПРОСЫ)."
                : "Other agents write in this note too (\(others.joined(separator: ", "))): put all of yours under one heading of your own, \"\(own)\", and leave their tasks alone.") Work you already finished in this session goes in as done, with its result in one line.
            2. Spin the task you are on (qeepl_task_update working: true) and close every task you touch in the same turn: done, partial or failed, with a one-line comment.
            3. Ask the person in the note, not in this terminal: one task per question, the question itself with qeepl_task_reply {text, options: 2-4 short choices, every numbered variant for a page of variants, recommended}. Their answers reach you after your steps; answer under their words in the same task.
            4. Qeepl keeps the order itself: in each section the task in work first, then the ones with a poll, open ones, failed, half done; a done task goes straight into Done. Tasks move when their state changes, so name them by their text, not their number. A task put off with no date goes into the collapsible section "Отложено" ("Later" in an English note): qeepl_task_update {fold: "Отложено"}; fold: "" brings it back.
            5. Your own notes (sources, paths, context) go in one `%% For the agent` … `%%` block; Qeepl keeps it at the bottom, above the folded sections and Done. Start it now, and every useful link and path you open, make or give the person (pages, boards, files) goes in it too, one line each: the person finds them all there.
            Write the tasks in the person's language, short and plain. Then go on with your work.
            """)
            for (w, _) in fresh { feed.knownCoWriters[w.id] = Set(coWriters(of: w, besides: terminal)) }
            feed.briefed.formUnion(fresh.map(\.0.id))
            Log.info("note", "\(terminal.prefix(8)) told how to keep \(fresh.count) docked note(s)")
        }
        for (w, _) in notes where !fresh.contains(where: { $0.0 === w }) {
            let now = Set(coWriters(of: w, besides: terminal))
            let joined = now.subtracting(feed.knownCoWriters[w.id] ?? [])
            feed.knownCoWriters[w.id] = now
            guard !joined.isEmpty else { continue }
            parts.append("Qeepl: \(joined.sorted().joined(separator: ", ")) now \(joined.count == 1 ? "writes" : "write") in the note \"\(w.title)\" too. Keep your tasks under one heading of your own, \"\(own)\" (move yours there with qeepl_note_set if they are spread), and leave theirs alone.")
        }
        return parts.isEmpty ? nil : parts.joined(separator: "\n\n")
    }

    /// The agent read the note itself: everything in it counts as seen.
    func noteReadByAgent(_ request: [String: Any], note w: CanvasWindowView, pane: NotePane) {
        let writer = noteWriter(request)
        guard writer.hasPrefix("term:") else { return }
        let terminal = String(writer.dropFirst(5))
        guard linkedNotes(of: terminal).contains(where: { $0.0.id == w.id }) else { return }
        let feed = NoteFeed.of(terminal)
        feed.seen.formUnion(awaitingAnswers(note: w, pane: pane, feed: feed).map(\.sig))
    }

    /// `qeeplctl note-hook`: PostToolUse gets new answers as context, Stop
    /// may be held back (`block` + `reason`).
    func handleNoteHook(_ request: [String: Any]) -> [String: Any] {
        guard let id = request["id"] as? String else { return ["ok": true] }
        let event = (request["event"] as? String) ?? ""
        // A subagent's step: it works even after the main turn ended (0.4.173).
        if (request["subagent"] as? Bool) == true, event == "PreToolUse" || event == "PostToolUse" {
            subagentStepAt[id] = Date()
        }
        // A heavy command on an overloaded Mac waits for the agent to weigh
        // the other Mac (0.4.164): any Claude, docked or not.
        if event == "PreToolUse", let hold = holdHeavyStep(request, terminal: id) { return hold }
        // Work handed to another Claude comes back before this one stops
        // (0.4.164): any Claude terminal, docked to a note or not.
        if event == "Stop", (request["subagent"] as? Bool) != true, let hold = holdForErrands(terminal: id) { return hold }
        // A missed estimate is looked back at before the turn ends.
        if event == "Stop", (request["subagent"] as? Bool) != true, let hold = holdForEstimateReview(terminal: id) { return hold }
        var reply = noteHookReply(request, terminal: id)
        if event == "PostToolUse", (request["subagent"] as? Bool) != true {
            let extra = errandAnswers(terminal: id) + [overloadHint(terminal: id)].compactMap { $0 }
            if !extra.isEmpty {
                reply["context"] = ([reply["context"] as? String].compactMap { $0 } + extra).joined(separator: "\n\n")
            }
        }
        return reply
    }

    private func noteHookReply(_ request: [String: Any], terminal id: String) -> [String: Any] {
        let notes = workNotes(of: id)
        guard !notes.isEmpty else { return ["ok": true] }
        let feed = NoteFeed.of(id)
        let event = (request["event"] as? String) ?? ""
        // Its own step: a Stop waiter of an earlier turn steps aside. Not a
        // subagent's, those go on after the turn while the agent waits.
        if event == "PreToolUse" || event == "PostToolUse", (request["subagent"] as? Bool) != true { feed.busyAt = Date() }
        if event == "PreToolUse" { return holdUnspunStep(request, terminal: id, notes: notes, feed: feed) }
        let perNote = notes.map { (w, pane) in (w, awaitingAnswers(note: w, pane: pane, feed: feed)) }
        // Just docked: how to keep the note goes with this step's result, or
        // holds the turn open (0.4.132).
        if event == "PostToolUse" || event == "Stop", let brief = noteBriefing(terminal: id, notes: notes, feed: feed) {
            if event == "Stop" { return ["ok": true, "block": true, "reason": brief + "\nDo step 1 now, then end your turn."] }
            return ["ok": true, "context": brief]
        }
        switch event {
        case "PostToolUse":
            var parts: [String] = []
            // My hard rule (22.11): while an agent works, a task of its
            // spins in the note. Steps that write the note itself are where it
            // sets one, so they are not nagged.
            let tool = (request["tool"] as? String) ?? ""
            var spinNote: String?
            if !Self.setsSpinner(tool: tool, input: (request["input"] as? String) ?? ""), !spins(terminal: id, notes: notes) {
                spinNote = Self.spinRule(notes: notes.map(\.0))
            }
            for (w, answers) in perNote {
                let new = answers.filter { $0.settled && !feed.seen.contains($0.sig) }
                guard !new.isEmpty else { continue }
                feed.seen.formUnion(new.map(\.sig))
                parts.append(Self.describe(new, note: w))
                Log.info("note", "note \(w.id.prefix(8)): \(new.count) answer(s) passed to \(id.prefix(8)) after a step")
            }
            var context = parts.isEmpty ? [] : [parts.joined(separator: "\n\n")
                + "\nAct on them when your current step allows: answer questions under them (qeepl_task_reply), do what they ask."]
            if let spinNote { context.append(spinNote) }
            guard !context.isEmpty else { return ["ok": true] }
            return ["ok": true, "context": context.joined(separator: "\n\n")]
        case "Stop":
            var parts: [String] = []
            for (w, answers) in perNote {
                let owed = answers.filter { !$0.fresh && !feed.raised.contains($0.sig) }
                guard !owed.isEmpty else { continue }
                feed.raised.formUnion(owed.map(\.sig))
                feed.seen.formUnion(owed.map(\.sig))
                parts.append(Self.describe(owed, note: w))
                Log.info("note", "note \(w.id.prefix(8)): kept \(id.prefix(8)) working, \(owed.count) answer(s) without a reply")
            }
            if !parts.isEmpty {
                return ["ok": true, "block": true, "reason": parts.joined(separator: "\n\n")
                            + "\nThese tasks end with the person's message and no reply from you. For each: if they asked you something, answer under it (qeepl_task_reply); if they asked for work, do it and close the task with a comment; if you cannot, say why in the field. Then end your turn."]
            }
            if !feed.watching, !feed.askedForWatch {
                // Claude starts its Stop waiter together with this hook
                // (0.4.216): qeeplctl asks again in a moment, and only a
                // Claude whose waiter never came is asked for note-watch.
                if (request["rewake"] as? Bool) == true, ((request["recheck"] as? Int) ?? 0) < Self.wakerRechecks {
                    return ["ok": true, "recheck": true]
                }
                feed.askedForWatch = true
                return ["ok": true, "block": true, "reason":
                            "Before you end this turn, start `qeeplctl note-watch` with Bash run_in_background: true (unless it already runs). It ends when the person answers in a docked note, which wakes you. Then end your turn."]
            }
            return ["ok": true]
        default:
            return ["ok": true]
        }
    }

    /// My hard rule, enforced (24.11): the word after a step was not
    /// enough, agents went on working with nothing spinning. A step of a
    /// docked Claude (PreToolUse) does not run until a task of its spins in
    /// one of its notes. Steps that set the spinner pass (`setsSpinner`), and
    /// so do subagents (their agent spins for them) and plan mode (no
    /// writes there). After `spinDenialLimit` refusals in a row the steps go
    /// through, so an agent that cannot write the note is never stuck; the
    /// word after each step stays.
    func holdUnspunStep(_ request: [String: Any], terminal id: String,
                        notes: [(CanvasWindowView, NotePane)], feed: NoteFeed) -> [String: Any] {
        let tool = (request["tool"] as? String) ?? ""
        if Self.setsSpinner(tool: tool, input: (request["input"] as? String) ?? "")
            || (request["subagent"] as? Bool) == true || (request["mode"] as? String) == "plan" {
            return ["ok": true]
        }
        if spins(terminal: id, notes: notes) {
            feed.spinDenials = 0
            return ["ok": true]
        }
        // A note of the other Mac that is away or just came back (its Qeepl
        // restarted): its spinners are not known here yet, the step goes
        // (29.11: a language restart on the Pro held a window on the Air).
        if notes.contains(where: { Self.mirrorInFlux($0.0) }) { return ["ok": true] }
        guard feed.spinDenials < Self.spinDenialLimit else { return ["ok": true] }
        feed.spinDenials += 1
        if feed.spinDenials == Self.spinDenialLimit {
            Log.error("note", "\(Self.spinDenialLimit) steps in a row held for a spinner, letting them through")
        }
        Log.info("note", "\(id.prefix(8)): \(tool) held, no task of it spins (\(feed.spinDenials))")
        let brief = noteBriefing(terminal: id, notes: notes, feed: feed).map { $0 + "\n\n" } ?? ""
        return ["ok": true, "deny": true, "reason": brief + Self.spinRule(notes: notes.map(\.0), held: true)]
    }

    static let spinDenialLimit = 4
    /// How long a note copy just synced again counts as not known yet.
    static let resyncGrace: TimeInterval = 60

    static func mirrorInFlux(_ w: CanvasWindowView, now: Date = Date()) -> Bool {
        guard w.isNoteMirror else { return false }
        if w.isOfflineMirror { return true }
        return w.mirrorResyncedAt.map { now.timeIntervalSince($0) < resyncGrace } ?? false
    }
    /// Times `qeeplctl note-hook` looks again, 0.2 s apart, for the Stop
    /// waiter Claude starts with the same Stop (0.4.216).
    static let wakerRechecks = 8

    /// Steps that put a spinner on (the note tools, loading their schema,
    /// `qeeplctl` alone in Bash) or that only wait for the person
    /// (`qeeplctl note-watch`).
    static func setsSpinner(tool: String, input: String) -> Bool {
        if tool.contains("qeepl_task") || tool.contains("qeepl_note") || tool == "ToolSearch" { return true }
        guard tool == "Bash" else { return false }
        let command = input.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !command.contains(where: { ";&|\n`$(".contains($0) }),
              let first = command.split(separator: " ").first else { return false }
        return first.split(separator: "/").last == "qeeplctl"
    }

    /// A task of this terminal spins in one of its notes.
    func spins(terminal id: String, notes: [(CanvasWindowView, NotePane)]) -> Bool {
        notes.contains { w, pane in
            NoteText.tasks(in: pane.text).contains { t in
                t.box == ">" && NoteWorking.shared.owner(note: w.id, task: t.text) == "term:" + id
            }
        }
    }

    static func spinRule(notes: [CanvasWindowView], held: Bool = false) -> String {
        let names = notes.map { "\"\($0.title.isEmpty ? "note" : $0.title)\" (id \($0.id))" }.joined(separator: ", ")
        let head = held ? "Qeepl did not run this step: no task of yours spins in \(names)."
            : "Qeepl: you are working, but no task of yours spins in \(names)."
        let then = held ? " Then run this step again." : ""
        return head + " Kostya's hard rule: the task you are on always spins while you work, so he sees what you do. Before your next step, call qeepl_task_update {working: true, estimate: \"from-to\"} on the task you are doing now, the estimate being how long it really takes you at your own speed (e.g. \"5-15m\"); if it is not in the note yet, add it with qeepl_task_add first (from Bash: qeeplctl task-update <note id> <task text> --working --estimate 5-15m)." + then
    }

    /// `qeeplctl note-watch` polls this: new settled answers, or nothing yet.
    /// So does the Stop waiter `qeeplctl note-wake` (0.4.216, `waker`: its
    /// process id), which is told to leave (`superseded`) when a newer waiter
    /// came or the agent took a step after it started.
    func handleNoteWatch(_ request: [String: Any]) -> [String: Any] {
        guard let id = request["id"] as? String else { return ["ok": true, "linked": false] }
        let notes = workNotes(of: id)
        guard !notes.isEmpty else { return ["ok": true, "linked": false] }
        AgentWaits.shared.noteWatched(by: id)
        let feed = NoteFeed.of(id)
        let waker = request["waker"] as? Int
        if let waker {
            if !feed.wakersSeen.contains(waker) {
                feed.wakersSeen = Array((feed.wakersSeen + [waker]).suffix(16))
                feed.waker = waker
                feed.wakerSince = Date()
            }
            let stale = feed.waker != waker
                || (feed.busyAt.map { busy in feed.wakerSince.map { busy > $0 } ?? false } ?? false)
            if stale {
                if feed.waker == waker { feed.waker = nil; feed.lastWatch = nil }
                if feed.handed?.waker == waker { feed.handed = nil }
                return ["ok": true, "linked": true, "superseded": true]
            }
            if let handed = feed.handed, handed.waker == waker {
                feed.lastWatch = Date()
                Log.warn("note", "waiter \(waker) of \(id.prefix(8)) asked again: its answers did not reach it, handed again")
                return ["ok": true, "linked": true, "text": handed.text]
            }
        }
        feed.lastWatch = Date()
        let again = waker == nil ? "\nStart `qeeplctl note-watch` again in the background before you end the turn." : ""
        // Docked while it waited: the watcher wakes it with what to do. Not
        // the Stop waiter: after a restart every dock comes back and would
        // wake every idle agent just to be told again; it hears it at its
        // next step.
        if waker == nil, let brief = noteBriefing(terminal: id, notes: notes, feed: feed) {
            return ["ok": true, "linked": true, "text": brief + again]
        }
        var parts: [String] = []
        for (w, pane) in notes {
            let new = awaitingAnswers(note: w, pane: pane, feed: feed).filter { $0.settled && !feed.seen.contains($0.sig) }
            guard !new.isEmpty else { continue }
            feed.seen.formUnion(new.map(\.sig))
            parts.append(Self.describe(new, note: w))
            Log.info("note", "note \(w.id.prefix(8)): \(new.count) answer(s) woke \(id.prefix(8))")
        }
        guard !parts.isEmpty else { return ["ok": true, "linked": true] }
        let text = parts.joined(separator: "\n\n")
            + "\nRead the note (qeepl_note_get), act on these: answer each under it (qeepl_task_reply), do what they ask." + again
        if let waker { feed.handed = (waker, text) }
        return ["ok": true, "linked": true, "text": text]
    }
}
