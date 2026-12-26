import AppKit

/// Agents learn their own speed: a task closed far outside the
/// agent's from–to ("15–30 мин", took 39) asks the agent why, and what it
/// would do differently; its lessons come back to it before its next
/// estimates for the same project. Every task closed with an estimate is
/// recorded, so the agent also sees how its estimates land overall.
///
/// A project is what the note's title names before the colon
/// ("Project: задачи с 22.11" -> "Project"): every agent writing that board,
/// on either Mac and across the notes of each period, learns together.
struct EstimateRecord: Codable, Equatable {
    var id: String
    var at: Date
    var project: String
    var agent: String
    var task: String
    /// Minutes, as the agent said.
    var from: Double
    var to: Double
    /// Seconds the task's spinner turned.
    var took: Double
    /// done, partial, failed.
    var outcome: String
    var verdict: EstimateVerdict
    var lesson: String?

    var wire: [String: Any] {
        var d: [String: Any] = ["id": id, "at": at.timeIntervalSince1970, "project": project, "agent": agent, "task": task,
                                "from": from, "to": to, "took": took, "outcome": outcome, "verdict": verdict.rawValue]
        if let lesson { d["lesson"] = lesson }
        return d
    }

    init(id: String = UUID().uuidString, at: Date, project: String, agent: String, task: String,
         from: Double, to: Double, took: Double, outcome: String, verdict: EstimateVerdict, lesson: String? = nil) {
        (self.id, self.at, self.project, self.agent, self.task) = (id, at, project, agent, task)
        (self.from, self.to, self.took, self.outcome, self.verdict, self.lesson) = (from, to, took, outcome, verdict, lesson)
    }

    /// The numbers are checked as a task's estimate is (26.12: a record with
    /// 1e19 minutes was kept on disk and trapped in `Int()` before every prompt).
    init?(wire d: [String: Any]) {
        guard let id = d["id"] as? String, let at = (d["at"] as? Double).flatMap(TaskEstimate.validTime),
              let project = d["project"] as? String,
              let task = d["task"] as? String, let from = d["from"] as? Double, let to = d["to"] as? Double,
              TaskEstimate.validMinutes(from, to),
              let took = d["took"] as? Double, took.isFinite, took >= 0, took <= TaskEstimate.maxSeconds,
              let verdict = (d["verdict"] as? String).flatMap(EstimateVerdict.init) else { return nil }
        self.init(id: id, at: at, project: project, agent: (d["agent"] as? String) ?? "",
                  task: task, from: from, to: to, took: took, outcome: (d["outcome"] as? String) ?? "done",
                  verdict: verdict, lesson: d["lesson"] as? String)
    }
}

enum EstimateVerdict: String, Codable {
    case within, over, under
}

final class EstimateHistory {
    static let shared = EstimateHistory(url: NoteJournal.shared.directory.appendingPathComponent("estimate-history.json"))

    /// Past the top by more than a fifth, or under the bottom by more than
    /// a fifth, and by two minutes at least: a "2-5m" task done in one
    /// minute is no lesson.
    static let overBy = 1.2
    static let underBy = 0.8
    static let minGap: TimeInterval = 120
    /// Records kept (the oldest go first).
    static let keep = 400
    /// Closed tasks the overview counts, and lessons it repeats.
    static let window = 20
    static let lessonsShown = 5
    /// A turn's end is held this many times for one missing review.
    static let stopHolds = 2

    let url: URL
    private var loaded = false
    private var all: [EstimateRecord] = []
    /// Misses without a lesson yet, per writer (`term:<id>`): record id ->
    /// how many times its Stop was held for it.
    private var owed: [String: [String: Int]] = [:]

    init(url: URL) { self.url = url }

    var records: [EstimateRecord] { load(); return all }

    static func verdict(from: Double, to: Double, took: TimeInterval, outcome: String) -> EstimateVerdict {
        let top = to * 60, bottom = from * 60
        if took > top * overBy, took - top >= minGap { return .over }
        // Not finished: going fast says nothing.
        if outcome == "done", took < bottom * underBy, bottom - took >= minGap { return .under }
        return .within
    }

    static func project(ofTitle title: String) -> String {
        let t = title.trimmingCharacters(in: .whitespacesAndNewlines)
        if let colon = t.firstIndex(of: ":"), colon != t.startIndex {
            return String(t[..<colon]).trimmingCharacters(in: .whitespaces)
        }
        return t.isEmpty ? "note" : t
    }

    /// A task closed with an estimate. A miss is owed a lesson by `writer`.
    @discardableResult
    func close(project: String, agent: String, task: String, from: Double, to: Double, took: TimeInterval,
               outcome: String, writer: String, now: Date = Date()) -> EstimateRecord {
        load()
        let r = EstimateRecord(at: now, project: project, agent: agent, task: task, from: from, to: to, took: took,
                               outcome: outcome, verdict: Self.verdict(from: from, to: to, took: took, outcome: outcome))
        all.append(r)
        if all.count > Self.keep { all.removeFirst(all.count - Self.keep) }
        if r.verdict != .within, writer.hasPrefix("term:") { owed[writer, default: [:]][r.id] = 0 }
        save()
        return r
    }

    /// The agent's lesson for the latest record of this task.
    @discardableResult
    func addLesson(_ lesson: String, project: String, task: String) -> EstimateRecord? {
        load()
        guard let i = all.lastIndex(where: { $0.project == project && $0.task == task }) else { return nil }
        all[i].lesson = lesson
        for w in owed.keys { owed[w]?[all[i].id] = nil }
        save()
        return all[i]
    }

    /// Where a lesson goes. 24.12: an agent closed a task by its number, the
    /// task went into Done with that very write, and the lesson it sent by
    /// the same number landed on the next task (and stayed there).
    enum LessonTarget: Equatable {
        /// The task the agent named.
        case asked
        /// The task whose estimate missed, by its text.
        case other(String)
        /// No estimate to look back at.
        case none
    }

    /// The task named (`key`) keeps the lesson when its latest close missed
    /// and has none yet, or when this call closes it; otherwise the miss this
    /// writer still owes a lesson takes it. A task with no record at all
    /// gives it to the project's latest miss without one (closed this hour).
    func lessonTarget(project: String, task key: String?, writer: String, closing: Bool, now: Date = Date()) -> LessonTarget {
        load()
        if closing, key != nil { return .asked }
        let latest = key.flatMap { k in all.last { $0.project == project && $0.task == k } }
        if let latest, latest.verdict != .within, latest.lesson == nil { return .asked }
        let mine = owed[writer] ?? [:]
        if let p = all.last(where: { $0.project == project && $0.lesson == nil && mine[$0.id] != nil }), p.task != key {
            return .other(p.task)
        }
        if latest != nil { return .asked }
        if let p = all.last(where: { $0.project == project && $0.verdict != .within && $0.lesson == nil
            && now.timeIntervalSince($0.at) < Self.lessonWindow }), p.task != key {
            return .other(p.task)
        }
        return .none
    }

    static let lessonWindow: TimeInterval = 3600

    /// The other Mac's records: new ones join, a lesson written there lands
    /// on the record here.
    func merge(_ incoming: [EstimateRecord]) {
        load()
        var changed = false
        for r in incoming {
            if let i = all.firstIndex(where: { $0.id == r.id }) {
                if r.lesson != nil, all[i].lesson != r.lesson { all[i].lesson = r.lesson; changed = true }
            } else {
                all.append(r)
                changed = true
            }
        }
        guard changed else { return }
        all.sort { $0.at < $1.at }
        if all.count > Self.keep { all.removeFirst(all.count - Self.keep) }
        save()
    }

    /// A miss of this terminal's Claude still without its lesson; each is
    /// owed `stopHolds` held turn ends at most.
    func owedReview(writer: String) -> EstimateRecord? {
        load()
        guard let mine = owed[writer] else { return nil }
        for r in all.reversed() where r.lesson == nil {
            guard let holds = mine[r.id], holds < Self.stopHolds else { continue }
            owed[writer]?[r.id] = holds + 1
            return r
        }
        return nil
    }

    // MARK: - Words for the agent

    private static func took(_ r: EstimateRecord) -> String {
        r.took < 60 ? "under a minute" : TaskEstimate.duration(r.took, russian: false)
    }

    private static func range(_ r: EstimateRecord) -> String { TaskEstimate.range(from: r.from, to: r.to, russian: false) }

    private static func times(_ x: Double) -> String { String(format: "%.1f", x) }

    /// What the agent is asked right after closing a task outside its estimate.
    static func reviewRequest(_ r: EstimateRecord, note: String) -> String {
        let what = r.verdict == .over
            ? "\"\(r.task)\" was \(range(r)), it took \(took(r)), ×\(times(r.took / (r.to * 60))) of the top\(r.outcome == "done" ? "" : ", and it is not finished"). Look back at this task: what took the time you did not see coming?"
            : "\"\(r.task)\" was \(range(r)), it took only \(took(r)), well under the bottom. Look back at this task: what did you count on that it did not need?"
        return "Your estimate missed: \(what) "
            + "Write the lesson in one or two lines, in the person's language, as what you will do differently when you estimate the next task "
            + "(not a retelling of the task): qeepl_task_update {id: \"\(note)\", task: \"\(r.task)\", lesson: \"…\"}. "
            + "It goes into the task's field for the person, and Qeepl gives your lessons back to you before your next estimates for \"\(r.project)\"."
    }

    /// How the estimates for a project land, and the lessons from its
    /// misses, newest first. Nil while nothing missed lately.
    func calibration(project: String) -> String? {
        load()
        let mine = all.filter { $0.project == project }
        let recent = mine.suffix(Self.window)
        let lessons = mine.reversed().filter { $0.lesson != nil }.prefix(Self.lessonsShown)
        guard recent.contains(where: { $0.verdict != .within }) || !lessons.isEmpty else { return nil }
        let over = recent.filter { $0.verdict == .over }, under = recent.filter { $0.verdict == .under }
        func median(_ xs: [Double]) -> Double { let s = xs.sorted(); return s.isEmpty ? 0 : s[s.count / 2] }
        var line = "Qeepl: your estimates for \"\(project)\" (the last \(recent.count) tasks closed with one): \(recent.count - over.count - under.count) in range"
        if !over.isEmpty {
            line += ", \(over.count) took longer than the top (typically ×\(Self.times(median(over.map { $0.took / ($0.to * 60) }))) of it)"
        }
        if !under.isEmpty {
            line += ", \(under.count) went faster than the bottom (typically ×\(Self.times(median(under.map { $0.took / max(60, $0.from * 60) }))) of it)"
        }
        line += "."
        if !lessons.isEmpty {
            line += " Lessons from the misses, newest first:\n" + lessons.map {
                "- \"\(String($0.task.prefix(80)))\" (\(Self.range($0)), took \(Self.took($0))): \($0.lesson ?? "")"
            }.joined(separator: "\n")
        }
        return line + "\nGive each next estimate with them in mind: a from–to the real time will land in."
    }

    // MARK: - Disk

    private func load() {
        guard !loaded else { return }
        loaded = true
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .secondsSince1970
        if let data = try? Data(contentsOf: url), let read = try? decoder.decode([EstimateRecord].self, from: data) { all = read }
    }

    private func save() {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .secondsSince1970
        guard let data = try? encoder.encode(all) else { return }
        try? data.write(to: url, options: .atomic)
    }
}

extension CanvasViewController {
    /// After a `task-update`: a task closed with an estimate is recorded and,
    /// when it missed, the agent is asked for its lesson (`estimateReview`);
    /// a `lesson` lands on the record; a task started with an estimate gets
    /// how the project's estimates landed (`calibration`).
    func reviewEstimate(_ request: [String: Any], note w: CanvasWindowView, pane: NotePane, original: NoteText.Task?,
                        key: String?, lesson: String?, lessonKey: String?, writer: String, reply: inout [String: Any]) {
        let project = EstimateHistory.project(ofTitle: w.title)
        let history = EstimateHistory.shared
        defer {
            if let lesson, !lesson.isEmpty, let lessonKey, let r = history.addLesson(lesson, project: project, task: lessonKey) {
                noteSync.sendEstimateRecords([r])
                reply["lesson"] = "saved: Qeepl gives it back to you before your next estimates for \"\(project)\""
                if lessonKey != key {
                    reply["lesson"] = "saved under \"\(lessonKey)\", the task whose estimate missed (task numbers shift when a done task goes into Done: name a task by its text). Qeepl gives it back to you before your next estimates for \"\(project)\""
                }
            }
        }
        guard let key else { return }
        let closing = request["failed"] as? Bool == true ? "failed"
            : request["partial"] as? Bool == true ? "partial"
            : request["done"] as? Bool == true ? "done" : nil
        if let closing, let original, !["x", "~", "!"].contains(original.box), let e = pane.taskEstimate(key), e.elapsed() > 0 {
            let agent = writer.hasPrefix("term:")
                ? canvasWindows.first { $0.id == String(writer.dropFirst(5)) }.map { Self.agentName($0.title) } ?? "agent"
                : writer
            let r = history.close(project: project, agent: agent, task: key, from: e.first.from, to: e.first.to, took: e.elapsed(),
                                  outcome: closing, writer: writer)
            if r.verdict != .within, lesson == nil {
                reply["estimateReview"] = EstimateHistory.reviewRequest(r, note: w.id)
            }
            noteSync.sendEstimateRecords([r])
            Log.info("note", "estimate \(r.verdict.rawValue) for \(project): \(TaskEstimate.whole(r.from))-\(TaskEstimate.whole(r.to)) min, took \(TaskEstimate.whole(r.took / 60)) min")
        }
        if request["working"] as? Bool == true, request["estimate"] != nil, let calibration = history.calibration(project: project) {
            reply["calibration"] = calibration + " If this estimate ignores them, give it again (estimate)."
        }
    }

    /// The Stop of a Claude that missed an estimate and has not looked back
    /// at it yet is held, at most `EstimateHistory.stopHolds` times.
    func holdForEstimateReview(terminal id: String) -> [String: Any]? {
        guard let r = EstimateHistory.shared.owedReview(writer: "term:" + id) else { return nil }
        let note = linkedNotes(of: id).first { EstimateHistory.project(ofTitle: $0.0.title) == r.project }?.0.id
            ?? canvasWindows.first { $0.kind == .note && EstimateHistory.project(ofTitle: $0.title) == r.project }?.id ?? "<note id>"
        Log.info("note", "\(id.prefix(8)) held for the review of a missed estimate")
        return ["ok": true, "block": true, "reason": "Before you end this turn: " + EstimateHistory.reviewRequest(r, note: note) + " Then end your turn."]
    }

    /// Lessons and how the estimates land, for each project of the notes
    /// docked to a terminal (before each prompt of its Claude).
    func estimateCalibration(notes: [(CanvasWindowView, NotePane)]) -> String? {
        var seen = Set<String>(), parts: [String] = []
        for (w, _) in notes {
            let project = EstimateHistory.project(ofTitle: w.title)
            guard seen.insert(project).inserted, let c = EstimateHistory.shared.calibration(project: project) else { continue }
            parts.append(c)
        }
        return parts.isEmpty ? nil : parts.joined(separator: "\n\n")
    }
}

extension NoteSync {
    /// Estimate records to the other Mac (0.4.174): agents on both Macs
    /// write the same boards and learn from each other's misses.
    func sendEstimateRecords(_ records: [EstimateRecord], on only: Channel? = nil) {
        guard !records.isEmpty else { return }
        for ch in only.map({ [$0] }) ?? channels where ch.subscribed && ch.isOpen {
            ch.op("est-records", ["records": records.map(\.wire)])
        }
    }

    func receiveEstimateRecords(_ msg: [String: Any]) {
        EstimateHistory.shared.merge(((msg["records"] as? [[String: Any]]) ?? []).compactMap(EstimateRecord.init(wire:)))
    }
}
