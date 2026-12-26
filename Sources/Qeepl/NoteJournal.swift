import Foundation

/// Per-note files beside the session (0.4.99), in `<support>/notes/`:
/// - `<id>.txt`: the note's current text, written a moment after every
///   change. The session file saves the whole canvas on a 1.2–5 s debounce;
///   this one makes typed text durable at once.
/// - `<id>.history.jsonl`: versions around every agent write and every
///   few seconds of typing, newest last, capped. Nothing an agent replaces
///   is ever unrecoverable.
/// - `bases.json`: per note, the text each writer (agent terminal) last
///   wrote or read: the base of the three-way merge in `note-set`.
final class NoteJournal {
    static let shared = NoteJournal()

    struct Entry: Codable {
        var t: Date
        var source: String
        var text: String
    }

    private(set) var directory: URL
    private var bases: [String: [String: String]] = [:]
    private var pendingText: [String: String] = [:]
    private var textTimer: Timer?
    private var basesTimer: Timer?
    private var lastSnapshot: [String: (date: Date, text: String)] = [:]
    static let historyLimit = 120

    init(directory: URL = SessionStore.directory.appendingPathComponent("notes", isDirectory: true)) {
        self.directory = directory
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        if let data = try? Data(contentsOf: basesURL),
           let decoded = try? JSONDecoder().decode([String: [String: String]].self, from: data) {
            bases = decoded
        }
        if let data = try? Data(contentsOf: timesURL),
           let decoded = try? JSONDecoder().decode([String: [String: TaskTimes]].self, from: data) {
            times = decoded
        }
        if let data = try? Data(contentsOf: confirmedURL),
           let decoded = try? JSONDecoder().decode([String: [String: [String]]].self, from: data) {
            confirmed = decoded
        }
    }

    private var basesURL: URL { directory.appendingPathComponent("bases.json") }
    private var timesURL: URL { directory.appendingPathComponent("task-times.json") }
    private var confirmedURL: URL { directory.appendingPathComponent("confirmed.json") }

    // MARK: - Task times (0.4.107)
    //
    // When each task appeared and when it last changed: its wording, box,
    // field, section or archive. Kept per note by task text; a task reworded
    // in place keeps its date of birth.

    struct TaskTimes: Codable, Equatable {
        var created: Date
        var updated: Date
        var sig: String
        /// When it became `[x]` (0.4.119): its day heading in the archive.
        /// Nil while not done.
        var done: Date? = nil
    }

    /// The moment a done task was finished, when it was seen happen (a
    /// task already done when Qeepl first saw the note has none).
    func doneAt(note id: String, key: String) -> Date? { times[id]?[key]?.done }

    private var times: [String: [String: TaskTimes]] = [:]
    private var timesTimer: Timer?

    func taskTimes(note id: String, key: String) -> TaskTimes? { times[id]?[key] }

    /// Every task's dates of the note, for its mirror on the other Mac (0.4.125).
    func allTaskTimes(note id: String) -> [String: TaskTimes] { times[id] ?? [:] }

    static func signature(_ t: NoteText.Task) -> String {
        ([t.box, t.archived ? "archived" : "", t.section ?? ""] + t.thread.map { ($0.agent ? ">> " : "> ") + $0.text })
            .joined(separator: "\u{1F}")
    }

    /// Notes from before 0.4.107: dates from the history file, the rest from
    /// the time the note was last written.
    private func seedTimes(_ id: String) -> [String: TaskTimes] {
        var out: [String: TaskTimes] = [:]
        for entry in history(id) {
            for t in NoteText.tasks(in: entry.text) {
                let sig = Self.signature(t)
                let isDone = t.box == "x"
                if var known = out[t.text] {
                    if known.sig != sig {
                        if isDone, !known.sig.hasPrefix("x\u{1F}") { known.done = entry.t }
                        known.sig = sig
                        known.updated = entry.t
                    }
                    if !isDone { known.done = nil }
                    out[t.text] = known
                } else {
                    out[t.text] = TaskTimes(created: entry.t, updated: entry.t, sig: sig, done: nil)
                }
            }
        }
        return out
    }

    /// The note's text as it is now: new tasks get their date of birth,
    /// changed ones a new update time. Called whenever the text is written.
    /// While the person types (a keystroke under 2 s ago) a parse at most
    /// every 2 s and one after it, for every caller (26.12: each state sent
    /// to the other Mac parsed the whole note, eight times a second).
    /// `exact`: the times of this very write (an agent's task update, Return).
    func trackTasks(_ id: String, _ text: String, now: Date = Date(), exact: Bool = false) {
        if !exact, let typed = typedAt[id], (0..<Self.typingTrackGap).contains(now.timeIntervalSince(typed)),
           now.timeIntervalSince(trackedAt[id] ?? .distantPast) < Self.typingTrackGap {
            trackLater[id] = text
            scheduleTrackLater()
            return
        }
        trackNow(id, text, now: now)
    }

    private func trackNow(_ id: String, _ text: String, now: Date) {
        trackedAt[id] = now
        trackLater[id] = nil
        var known = times[id] ?? seedTimes(id)
        let fallback = times[id] == nil
            ? ((try? FileManager.default.attributesOfItem(atPath: textURL(id).path))?[.modificationDate] as? Date ?? now)
            : now
        let tasks = NoteText.tasks(in: text)
        countSpins(id, tasks, now: now)
        let current = Set(tasks.map(\.text))
        let gone = known.filter { !current.contains($0.key) }
        // A task deleted while it spun leaves no section to go back to (26.12).
        loadSpinOrigins()
        if let origins = spinOrigins[id], origins.keys.contains(where: { !current.contains($0) }) {
            let kept = origins.filter { current.contains($0.key) }
            spinOrigins[id] = kept.isEmpty ? nil : kept
            if let data = try? JSONEncoder().encode(spinOrigins) { try? data.write(to: spinOriginsURL, options: .atomic) }
        }
        var next: [String: TaskTimes] = [:]
        for t in tasks {
            let sig = Self.signature(t)
            let isDone = t.box == "x"
            if var k = known[t.text] {
                if k.sig != sig {
                    let wasDone = k.sig.hasPrefix("x\u{1F}")
                    k.sig = sig
                    k.updated = max(k.updated, fallback)
                    if isDone, !wasDone { k.done = k.updated }
                }
                // Ticked after Qeepl began to watch the note: that change.
                if isDone, k.done == nil, k.updated > k.created { k.done = k.updated }
                if !isDone { k.done = nil }
                next[t.text] = k
            } else if gone.count == 1, tasks.count == known.count, let old = gone.first {
                // Reworded in place: the same task, changed now.
                next[t.text] = TaskTimes(created: old.value.created, updated: now, sig: sig,
                                         done: isDone ? (old.value.done ?? now) : nil)
            } else {
                // Done at first sight of a note: when is unknown.
                next[t.text] = TaskTimes(created: fallback, updated: fallback, sig: sig,
                                         done: isDone && times[id] != nil ? fallback : nil)
            }
        }
        known = next
        guard times[id] != known else { return }
        times[id] = known
        timesChanged.insert(id)
        timesTimer?.invalidate()
        timesTimer = Timer.scheduledTimer(withTimeInterval: 1, repeats: false) { [weak self] _ in self?.saveTimes() }
    }

    func saveTimes() {
        timesTimer?.invalidate()
        timesTimer = nil
        guard let data = try? JSONEncoder().encode(times) else { return }
        try? data.write(to: timesURL, options: .atomic)
    }

    // MARK: - Estimates (0.4.164)
    //
    // The agent's from–to for a task and the time its spinner turned, per
    // note by task text. Counted here, on every write of the note's text:
    // a spinner set, cleared, stopped with a turn or by a restart all pass.

    private var estimates: [String: [String: TaskEstimate]] = [:]
    private var estimatesLoaded = false
    private var estimatesTimer: Timer?
    private var estimatesURL: URL { directory.appendingPathComponent("estimates.json") }

    func estimate(note: String, key: String) -> TaskEstimate? {
        loadEstimates()
        return estimates[note]?[key]
    }

    func allEstimates(note: String) -> [String: TaskEstimate] {
        loadEstimates()
        return estimates[note] ?? [:]
    }

    /// The agent's word: a new estimate keeps the time already spent;
    /// a task that spins now starts its clock.
    func setEstimate(note: String, key: String, from: Double, to: Double, spinning: Bool, now: Date = Date()) {
        loadEstimates()
        var e = estimates[note]?[key] ?? TaskEstimate(from: from, to: to)
        if e.firstFrom == nil, e.from != from || e.to != to { (e.firstFrom, e.firstTo) = (e.from, e.to) }
        (e.from, e.to) = (from, to)
        if spinning, e.since == nil { e.since = now }
        estimates[note, default: [:]][key] = e
        scheduleEstimatesSave()
    }

    private func countSpins(_ id: String, _ tasks: [NoteText.Task], now: Date) {
        loadEstimates()
        guard let known = estimates[id], !known.isEmpty else { return }
        let boxes = Dictionary(tasks.map { ($0.text, $0.box) }, uniquingKeysWith: { a, _ in a })
        var next: [String: TaskEstimate] = [:]
        for (key, var e) in known {
            // A task deleted or reworded: its estimate goes with it.
            guard let box = boxes[key] else { continue }
            if box == ">" {
                if e.since == nil { e.since = now }
            } else if let since = e.since {
                e.spent += max(0, now.timeIntervalSince(since))
                e.since = nil
            }
            next[key] = e
        }
        guard next != known else { return }
        estimates[id] = next.isEmpty ? nil : next
        scheduleEstimatesSave()
    }

    private func loadEstimates() {
        guard !estimatesLoaded else { return }
        estimatesLoaded = true
        if let data = try? Data(contentsOf: estimatesURL),
           let decoded = try? JSONDecoder().decode([String: [String: TaskEstimate]].self, from: data) {
            estimates = decoded
        }
    }

    private func scheduleEstimatesSave() {
        estimatesTimer?.invalidate()
        estimatesTimer = Timer.scheduledTimer(withTimeInterval: 1, repeats: false) { [weak self] _ in self?.saveEstimates() }
    }

    func saveEstimates() {
        estimatesTimer?.invalidate()
        estimatesTimer = nil
        guard estimatesLoaded, let data = try? JSONEncoder().encode(estimates) else { return }
        try? data.write(to: estimatesURL, options: .atomic)
    }

    // MARK: - Where a task in work came from (0.4.160)

    /// Per note, task -> the section it stood in before its spinner put it
    /// under the polls: it goes back there when the spinner stops, after a
    /// restart too.
    private var spinOrigins: [String: [String: String]] = [:]
    private var spinOriginsLoaded = false
    private var spinOriginsURL: URL { directory.appendingPathComponent("spin-origins.json") }

    func spinOrigin(note: String, key: String) -> String? {
        loadSpinOrigins()
        return spinOrigins[note]?[key]
    }

    func setSpinOrigin(note: String, key: String, heading: String?) {
        loadSpinOrigins()
        guard spinOrigins[note]?[key] != heading else { return }
        spinOrigins[note, default: [:]][key] = heading
        if spinOrigins[note]?.isEmpty == true { spinOrigins[note] = nil }
        if let data = try? JSONEncoder().encode(spinOrigins) { try? data.write(to: spinOriginsURL, options: .atomic) }
    }

    private func loadSpinOrigins() {
        guard !spinOriginsLoaded else { return }
        spinOriginsLoaded = true
        if let data = try? Data(contentsOf: spinOriginsURL),
           let decoded = try? JSONDecoder().decode([String: [String: String]].self, from: data) {
            spinOrigins = decoded
        }
    }

    // MARK: - Lines a guest wrote (26.12)

    /// Per note, plain lines a guest of the canvas link wrote. A task keeps
    /// its guest's mark in its field; a plain line has none, so `note-get`
    /// names these for the agents (`guestLines`). Only lines still in the
    /// note are kept.
    private var guestLines: [String: [String]] = [:]
    private var guestLinesLoaded = false
    private var guestLinesURL: URL { directory.appendingPathComponent("guest-lines.json") }
    static let guestLinesLimit = 200

    func markGuestLines(note id: String, _ lines: [String], text: String) {
        loadGuestLines()
        let present = Set(NoteMerge.lines(text))
        var kept = (guestLines[id] ?? []).filter(present.contains)
        // A blank line is nobody's: it would name every blank line of the note.
        for l in lines where present.contains(l) && !kept.contains(l) && !l.trimmingCharacters(in: .whitespaces).isEmpty { kept.append(l) }
        guestLines[id] = kept.isEmpty ? nil : Array(kept.suffix(Self.guestLinesLimit))
        saveGuestLines()
    }

    /// The lines of `text` a guest wrote, top to bottom, each once.
    func guestLines(note id: String, in text: String) -> [String] {
        loadGuestLines()
        guard let marked = guestLines[id], !marked.isEmpty else { return [] }
        let mine = Set(marked)
        var seen = Set<String>()
        return NoteMerge.lines(text).filter { mine.contains($0) && seen.insert($0).inserted }
    }

    private func loadGuestLines() {
        guard !guestLinesLoaded else { return }
        guestLinesLoaded = true
        if let data = try? Data(contentsOf: guestLinesURL),
           let decoded = try? JSONDecoder().decode([String: [String]].self, from: data) {
            guestLines = decoded
        }
    }

    private func saveGuestLines() {
        if let data = try? JSONEncoder().encode(guestLines) { try? data.write(to: guestLinesURL, options: .atomic) }
    }

    // MARK: - Confirmed answers (0.4.105)

    /// Per note, field key -> the answers the person confirmed there with
    /// Return (each of their replies in a thread), newest last.
    private var confirmed: [String: [String: [String]]] = [:]

    /// Field key -> confirmed answers of the note, for its mirror (0.4.125).
    func confirmedAnswers(note id: String) -> [String: [String]] { confirmed[id] ?? [:] }

    /// Fields of one note with answers kept, past which those of tasks no
    /// longer in it go (26.12): every task ever answered kept its list, and
    /// the file, written whole on every Return, only grew.
    static let confirmedFieldsLimit = 400

    func isConfirmed(note id: String, key: String, answer: String) -> Bool {
        !answer.isEmpty && (confirmed[id]?[key]?.contains(answer) ?? false)
    }

    /// Return in a comment field: the note's text and the confirmation are
    /// on disk when this returns; it throws when either write failed.
    func confirm(note id: String, key: String, body: String, text: String) throws {
        pendingText[id] = nil
        trackTasks(id, text, exact: true)
        try Data(text.utf8).write(to: textURL(id), options: .atomic)
        var next = confirmed
        var list = next[id]?[key] ?? []
        list.removeAll { $0 == body }
        list.append(body)
        if list.count > 30 { list.removeFirst(list.count - 30) }
        next[id, default: [:]][key] = list
        if let fields = next[id], fields.count > Self.confirmedFieldsLimit {
            let live = Set(NoteText.tasks(in: text).map { "task:" + $0.text })
            next[id] = fields.filter { $0.key == key || live.contains($0.key) }
        }
        try JSONEncoder().encode(next).write(to: confirmedURL, options: .atomic)
        confirmed = next
    }
    func textURL(_ id: String) -> URL { directory.appendingPathComponent("\(id).txt") }
    func historyURL(_ id: String) -> URL { directory.appendingPathComponent("\(id).history.jsonl") }

    // MARK: - Current text

    /// Called on every change of a note's text; lands on disk within 0.25 s.
    func textChanged(_ id: String, _ text: String, source: String = "user") {
        pendingText[id] = text
        if source != "user" { agentEdited.insert(id) } else { typedAt[id] = Date() }
        if textTimer == nil {
            textTimer = Timer.scheduledTimer(withTimeInterval: 0.25, repeats: false) { [weak self] _ in
                self?.flushText()
            }
        }
        if source == "user" { throttledSnapshot(id, text) }
    }

    func flushText() {
        textTimer?.invalidate()
        textTimer = nil
        let pending = pendingText
        pendingText = [:]
        let now = Date()
        for (id, text) in pending {
            // Task times parse the whole note: an agent's edit at once, a
            // person's typing at most every 2 s and once after it (0.4.212:
            // four parses a second were a tenth of the main thread).
            if agentEdited.remove(id) != nil || now.timeIntervalSince(trackedAt[id] ?? .distantPast) >= Self.typingTrackGap {
                trackNow(id, text, now: now)
            } else {
                trackLater[id] = text
                scheduleTrackLater()
            }
            do { try Data(text.utf8).write(to: textURL(id), options: .atomic) }
            catch { Log.error("note", "journal \(id.prefix(8)) write failed: \(error.localizedDescription)") }
        }
    }

    static let typingTrackGap: TimeInterval = 2
    private var agentEdited = Set<String>()
    private var typedAt: [String: Date] = [:]
    private var trackedAt: [String: Date] = [:]
    private var trackLater: [String: String] = [:]
    private var trackTimer: Timer?
    private var timesChanged = Set<String>()
    /// Task times changed by a parse that waited for typing to pause: the
    /// other Mac's copy is told (`NoteSync`).
    var onTimesChanged: ((String) -> Void)?

    private func scheduleTrackLater() {
        guard trackTimer == nil else { return }
        trackTimer = Timer.scheduledTimer(withTimeInterval: Self.typingTrackGap, repeats: false) { [weak self] _ in
            self?.trackTimer = nil
            self?.trackPending()
        }
    }

    /// The parses that waited for typing to pause, now (the timer, quitting).
    func trackPending(now: Date = Date()) {
        let later = trackLater
        trackLater = [:]
        for (id, text) in later {
            timesChanged.remove(id)
            trackNow(id, text, now: now)
            if timesChanged.remove(id) != nil { onTimesChanged?(id) }
        }
    }

    /// The journal's text when it is newer than the session's copy of it
    /// (the app ended before the session save caught up).
    func newerText(_ id: String, than sessionText: String, sessionSaved: Date?) -> String? {
        let url = textURL(id)
        guard let attrs = try? FileManager.default.attributesOfItem(atPath: url.path),
              let modified = attrs[.modificationDate] as? Date,
              let text = try? String(contentsOf: url, encoding: .utf8),
              text != sessionText else { return nil }
        if let sessionSaved, modified <= sessionSaved { return nil }
        return text
    }

    // MARK: - History

    /// Every new version, as it is written: the other Mac keeps a copy of
    /// this note's history (0.4.125, `NoteSync`).
    var onEntry: ((String, Entry) -> Void)?

    func snapshot(_ id: String, _ text: String, source: String) {
        if let last = lastSnapshot[id], last.text == text { return }
        lastSnapshot[id] = (Date(), text)
        let entry = Entry(t: Date(), source: source, text: text)
        guard var line = try? JSONEncoder().encode(entry) else { return }
        line.append(0x0A)
        Self.append(line, to: historyURL(id))
        if let n = historyLines[id] { historyLines[id] = n + 1 }
        trimHistory(id)
        onEntry?(id, entry)
    }

    /// Adds bytes at the end of a file, making the file when it is missing.
    /// Throwing calls only (0.4.171): the old `seekToEndOfFile` and `write`
    /// raise an Objective-C exception on any I/O error (a full disk), and
    /// that ends the app.
    static func append(_ data: Data, to url: URL) {
        guard FileManager.default.fileExists(atPath: url.path) else {
            try? data.write(to: url, options: .atomic)
            return
        }
        do {
            let handle = try FileHandle(forWritingTo: url)
            defer { try? handle.close() }
            try handle.seekToEnd()
            try handle.write(contentsOf: data)
        } catch {
            Log.error("note", "history \(url.lastPathComponent.prefix(8)) append failed: \(error.localizedDescription)")
        }
    }

    /// Versions a note brought from the other Mac (restored here from its
    /// archive, 0.4.125): they go before what this Mac wrote since.
    func importHistory(_ id: String, _ entries: [Entry]) {
        guard !entries.isEmpty else { return }
        let all = (entries + history(id)).sorted { $0.t < $1.t }.suffix(Self.historyLimit)
        let encoder = JSONEncoder()
        var data = Data()
        for e in all { if let l = try? encoder.encode(e) { data.append(l); data.append(0x0A) } }
        try? data.write(to: historyURL(id), options: .atomic)
        historyLines[id] = nil
    }

    /// While a person types: a checkpoint at most every 8 s.
    private func throttledSnapshot(_ id: String, _ text: String) {
        if let last = lastSnapshot[id], Date().timeIntervalSince(last.date) < 8 { return }
        snapshot(id, text, source: "user")
    }

    func history(_ id: String) -> [Entry] {
        guard let data = try? Data(contentsOf: historyURL(id)) else { return [] }
        let decoder = JSONDecoder()
        return data.split(separator: 0x0A).compactMap { try? decoder.decode(Entry.self, from: Data($0)) }
    }

    /// Versions in each history file, counted once and then kept up to
    /// date (0.4.171): a working note's history is tens of MB, and every
    /// write read and decoded it whole on the main thread only to see
    /// whether it was over the limit.
    private var historyLines: [String: Int] = [:]

    /// One version per line: JSON keeps a text's line breaks escaped.
    static func lineCount(_ url: URL) -> Int {
        guard let data = try? Data(contentsOf: url, options: .mappedIfSafe) else { return 0 }
        return data.withUnsafeBytes { raw in raw.reduce(0) { $1 == 0x0A ? $0 + 1 : $0 } }
    }

    private func trimHistory(_ id: String) {
        let url = historyURL(id)
        let count = historyLines[id] ?? Self.lineCount(url)
        historyLines[id] = count
        guard count > Self.historyLimit,
              let attrs = try? FileManager.default.attributesOfItem(atPath: url.path),
              let size = attrs[.size] as? Int, size > 64_000,
              let data = try? Data(contentsOf: url) else { return }
        // Cut by lines: the newest versions stay byte for byte, nothing is
        // decoded and encoded again.
        let keep = data.split(separator: 0x0A).suffix(Self.historyLimit * 3 / 4)
        var out = Data()
        out.reserveCapacity(keep.reduce(0) { $0 + $1.count + 1 })
        for line in keep { out.append(contentsOf: line); out.append(0x0A) }
        try? out.write(to: url, options: .atomic)
        historyLines[id] = keep.count
    }

    // MARK: - Merge bases

    func base(note id: String, writer: String) -> String? { bases[id]?[writer] }

    func setBase(note id: String, writer: String, text: String) {
        if bases[id]?[writer] == text { return }
        bases[id, default: [:]][writer] = text
        scheduleBasesSave()
    }

    /// For a writer with no base: the agent-written version closest to its
    /// new text, which is most likely the copy it worked from.
    func closestAgentVersion(note id: String, to incoming: String) -> String? {
        // Only texts agents themselves sent: a version holding the person's
        // lines would make those lines look deleted by the agent.
        let candidates = history(id).filter { $0.source.hasPrefix("agent") || $0.source.hasPrefix("create") }.map(\.text)
        guard !candidates.isEmpty else { return nil }
        let target = NoteMerge.lines(incoming)
        var best: (text: String, d: Int)?
        for c in Set(candidates) {
            let d = NoteMerge.distance(NoteMerge.lines(c), target)
            if best == nil || d < best!.d { best = (c, d) }
        }
        return best?.text
    }

    private func scheduleBasesSave() {
        basesTimer?.invalidate()
        basesTimer = Timer.scheduledTimer(withTimeInterval: 0.3, repeats: false) { [weak self] _ in
            self?.saveBases()
        }
    }

    func saveBases() {
        basesTimer?.invalidate()
        basesTimer = nil
        guard let data = try? JSONEncoder().encode(bases) else { return }
        try? data.write(to: basesURL, options: .atomic)
    }

    /// A profile copied under fresh window ids (26.12): each note's text,
    /// history, task times, estimates, confirmed answers, spinner sections,
    /// guests' lines and merge bases go to its fresh id too, the bases under the fresh ids
    /// of their writers. What only the old ids had stays theirs.
    func copy(ids: [String: String]) {
        flushText()
        loadEstimates()
        loadSpinOrigins()
        loadGuestLines()
        let fm = FileManager.default
        func remap<V>(_ store: inout [String: V]) -> Bool {
            var changed = false
            for (old, new) in ids { if let v = store[old] { store[new] = v; changed = true } }
            return changed
        }
        for (old, new) in ids {
            for (from, to) in [(textURL(old), textURL(new)), (historyURL(old), historyURL(new))]
            where fm.fileExists(atPath: from.path) {
                try? fm.removeItem(at: to)
                do { try fm.copyItem(at: from, to: to) } catch {
                    Log.error("note", "journal \(old.prefix(8)) not copied for the new profile: \(error.localizedDescription)")
                }
            }
            if let writers = bases[old] {
                bases[new] = Dictionary(writers.map { (ids[$0.key] ?? $0.key, $0.value) }, uniquingKeysWith: { a, _ in a })
            }
        }
        if remap(&times) { saveTimes() }
        if remap(&estimates) { saveEstimates() }
        if remap(&confirmed), let data = try? JSONEncoder().encode(confirmed) { try? data.write(to: confirmedURL, options: .atomic) }
        if remap(&spinOrigins), let data = try? JSONEncoder().encode(spinOrigins) { try? data.write(to: spinOriginsURL, options: .atomic) }
        if remap(&guestLines) { saveGuestLines() }
        saveBases()
    }

    func flushAll() {
        flushText()
        // Quitting: a parse that waited for typing to pause is done now,
        // or the last changes' times were lost (26.12).
        trackTimer?.invalidate()
        trackTimer = nil
        trackPending()
        saveBases()
        saveTimes()
        stopSpinClocks()
        saveEstimates()
    }

    /// Quitting: spinners are cleared at the next launch, the time Qeepl
    /// was closed is not the agent's work.
    func stopSpinClocks(now: Date = Date()) {
        guard estimatesLoaded else { return }
        for (note, list) in estimates {
            for (key, e) in list where e.since != nil {
                var e = e
                e.spent += max(0, now.timeIntervalSince(e.since!))
                e.since = nil
                estimates[note]?[key] = e
            }
        }
    }
}
