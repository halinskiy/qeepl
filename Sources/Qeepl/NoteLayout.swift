import AppKit

// MARK: The order Qeepl keeps
//
// "On top what is being done now (the task with the spinner). Then the tasks
// with a poll. Then the plain ones that wait. Then the failed ones. Then the
// half done. Done ones go to the archive right away; the Done section at the
// bottom. Make it so no agent can get around this." And: "The For the agent
// block always at the very bottom; under it only the folded lists, Later
// and the Done archive."
//
// Qeepl applies this itself to every agent write, to a new note, to the
// other Mac's agent edits and (every few seconds) to the person's own
// edits, so the order no longer depends on an agent remembering a rule.
extension NoteText {
    /// Rank of a task inside its group: spinner, poll, open, failed, half
    /// done, done. A poll is an open task whose field holds answer options.
    static func layoutRank(box: String, field: [String]) -> Int {
        switch box.lowercased() {
        case ">": return 0
        case " ":
            guard field.contains(where: isOptionLine) else { return 2 }
            // A poll the agent already took the answer of waits on the agent,
            // not the person: below the open tasks.
            return pollSettled(field) ? 3 : 1
        case "!": return 4
        case "~": return 5
        default: return 6
        }
    }

    /// The person answered the last options and the agent spoke after that:
    /// the poll is folded and waits on the agent (0.4.166). New options
    /// from the agent open it again.
    static func pollSettled(_ field: [String]) -> Bool {
        guard let last = field.lastIndex(where: isOptionLine), last + 1 < field.count else { return false }
        var answered = false
        for l in field[(last + 1)...] {
            let said = !fieldBody([l]).trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            if isAgentComment(l) {
                if answered, said { return true }
            } else if said {
                answered = true
            }
        }
        return false
    }

    /// The whole order at once; the same text when it is already in order.
    /// `doneAt` dates the tasks it moves into Done (now when unknown).
    /// `archive: false` leaves done tasks where they are (the other Mac's
    /// note: its owner archives them with the days it knows).
    /// `previous`: the note before this change, so a heading that just
    /// lost its last task goes whatever it is called (0.4.143).
    /// `holding`: tasks (by `taskKey`) the person is in right now: a poll
    /// among them stays where it is and open even once the agent took its
    /// answer (30.11: Kostya was adding to his answer, the agent replied to the
    /// first part, the poll folded and went down, and he could not find it).
    /// The last answers of `enforceLayout`: an edit from the other Mac lays
    /// out the same texts three or four times (base, this copy, the edit,
    /// the merge), each pass a tenth of a second on a 300 KB note (30.11).
    private struct LayoutKey: Equatable {
        let text: String, previous: String?, archive: Bool, holding: Set<String>, day: Date
    }
    private static var layoutCache: [(key: LayoutKey, result: String)] = []
    private static let layoutCacheLock = NSLock()

    static func enforceLayout(_ text: String, doneAt: (String) -> Date?, archive: Bool = true,
                              previous: String? = nil, holding: Set<String> = [],
                              now: Date = Date(), calendar: Calendar = .current) -> String {
        // A task just marked done goes into Done under the day it was done:
        // that answer depends on `doneAt`, so it is not kept.
        if archive, hasDoneOutsideArchive(text) {
            return laidOutAnew(text, doneAt: doneAt, archive: archive, previous: previous, holding: holding,
                               now: now, calendar: calendar)
        }
        let key = LayoutKey(text: text, previous: previous, archive: archive, holding: holding,
                            day: calendar.startOfDay(for: now))
        layoutCacheLock.lock()
        let hit = layoutCache.first { $0.key == key }?.result
        layoutCacheLock.unlock()
        if let hit { return hit }
        let result = laidOutAnew(text, doneAt: doneAt, archive: archive, previous: previous, holding: holding,
                                 now: now, calendar: calendar)
        layoutCacheLock.lock()
        layoutCache.removeAll { $0.key == key }
        layoutCache.insert((key, result), at: 0)
        if layoutCache.count > 6 { layoutCache.removeLast() }
        layoutCacheLock.unlock()
        return result
    }

    private static func laidOutAnew(_ text: String, doneAt: (String) -> Date?, archive: Bool,
                                    previous: String?, holding: Set<String>,
                                    now: Date, calendar: Calendar) -> String {
        var t = text
        if let lifted = liftTasksOutOfServiceBlocks(t) { t = lifted }
        t = hoistPolls(t, holding: holding)
        t = hoistWorking(t)
        t = sortTaskGroups(t, holding: holding)
        if archive, hasDoneOutsideArchive(t),
           let archived = archiveByDate(t, move: { $0.box == "x" }, doneAt: doneAt, now: now, calendar: calendar) {
            t = archived
        }
        t = dropEmptySections(t, previous: previous)
        t = arrangeTail(t)
        t = dropBlankLinesUnderTitle(t)
        return t
    }

    /// A `[x]` not yet in Done, found without parsing every task and its
    /// thread (30.11: that parse of a 300 KB note was the most of a layout pass).
    static func hasDoneOutsideArchive(_ text: String) -> Bool {
        guard text.contains("[x]") || text.contains("[X]") else { return false }
        let ls = NoteMerge.lines(text)
        let done = doneBlocks(ls)
        return ls.indices.contains { i in box(of: ls[i])?.lowercased() == "x" && !done.contains { $0.contains(i) } }
    }

    // MARK: Polls on top
    //
    // "Questions with a poll are still not at the very top of the note but in
    // some section at the bottom. Even in the QUESTIONS section they must be
    // at the very top: otherwise you cannot tell there is a poll in a note."

    static let questionHeadings: Set<String> = ["ВОПРОСЫ", "QUESTIONS"]

    /// Every open task with a poll goes into the QUESTIONS section, and that
    /// section stands right under the title (made when there is none). The
    /// archive, folded sections and the agent's `%%` notes are left alone.
    /// The same text when already so (0.4.156).
    static func hoistPolls(_ text: String, holding: Set<String> = []) -> String {
        let ls = NoteMerge.lines(text)
        guard let title = ls.firstIndex(where: { !NoteMerge.isBlank($0) }) else { return text }
        let tail = tailLines(ls)
        let headings = taskHeadings(text)
        func isHeading(_ i: Int) -> Bool {
            i != title && !tail.contains(i) && !NoteMerge.isBlank(ls[i]) && !isTask(ls[i]) && !isComment(ls[i])
                && (isCapsHeading(ls[i]) || headings.contains(ls[i].trimmingCharacters(in: .whitespaces)))
        }
        func fieldEnd(_ i: Int) -> Int {
            var j = i + 1
            while j < ls.count, isComment(ls[j]) { j += 1 }
            return j
        }
        // Open polls of the body that wait for the person; the ones the agent
        // already took the answer of (settled) do not stay on top (24.11).
        var polls: [Range<Int>] = []
        var settled: [Range<Int>] = []
        var i = title + 1
        while i < ls.count {
            if !tail.contains(i), isTask(ls[i]), box(of: ls[i]) == " " {
                let end = fieldEnd(i)
                let field = Array(ls[(i + 1)..<end])
                if field.contains(where: isOptionLine) {
                    if pollSettled(field), !holding.contains(taskKey(ls[i]) ?? "") { settled.append(i..<end) } else { polls.append(i..<end) }
                }
                i = end
            } else { i += 1 }
        }
        let q = ls.indices.first { isHeading($0) && questionHeadings.contains(ls[$0].trimmingCharacters(in: .whitespaces).uppercased()) }
        guard !polls.isEmpty || q != nil else { return text }
        // The QUESTIONS section: its heading to the next heading or tail block.
        var section: Range<Int>?
        if let q {
            var end = q + 1
            while end < ls.count, !isHeading(end), !tail.contains(end) { end += 1 }
            while end > q + 1, NoteMerge.isBlank(ls[end - 1]) { end -= 1 }
            section = q..<end
        }
        // Tasks in work stand above QUESTIONS (24.11): the section opens the
        // note after them.
        var firstAfterTitle = ls[(title + 1)...].firstIndex { !NoteMerge.isBlank($0) }
        while let f = firstAfterTitle, isTask(ls[f]), box(of: ls[f]) == ">" {
            firstAfterTitle = ls[fieldEnd(f)...].firstIndex { !NoteMerge.isBlank($0) }
        }
        // Settled polls in QUESTIONS go down to the end of the other tasks.
        let settledUp = section.map { s in settled.filter { s.contains($0.lowerBound) } } ?? []
        if !settledUp.isEmpty, let lowered = lowerSettled(ls, settledUp, questions: section!, isHeading: isHeading, tail: tail) {
            return hoistPolls(lowered, holding: holding)
        }
        if let section, firstAfterTitle == section.lowerBound,
           polls.allSatisfy({ section.contains($0.lowerBound) }) { return text }
        if section == nil, polls.isEmpty { return text }
        // No QUESTIONS section and the polls already open the note: they are on top.
        if section == nil, let first = firstAfterTitle {
            var k = first
            var leading = 0
            while k < ls.count {
                if NoteMerge.isBlank(ls[k]) { k += 1; continue }
                guard let r = polls.first(where: { $0.lowerBound == k }) else { break }
                leading += 1
                k = r.upperBound
            }
            if leading == polls.count { return text }
        }
        // Rebuild: title, QUESTIONS (polls first), the rest as it was.
        let moved = Set(polls.flatMap { Array($0) }).union(section.map { Set($0) } ?? [])
        let cyrillic = text.unicodeScalars.contains { (0x0400...0x04FF).contains($0.value) }
        let heading = q.map { ls[$0] } ?? (cyrillic ? "ВОПРОСЫ" : "QUESTIONS")
        var block = [heading]
        block += polls.flatMap { Array(ls[$0]) }
        if let section {
            block += ls[(section.lowerBound + 1)..<section.upperBound].indices
                .filter { k in !polls.contains(where: { $0.contains(k) }) }.map { ls[$0] }
        }
        while let last = block.last, NoteMerge.isBlank(last) { block.removeLast() }
        var rest: [String] = []
        for k in (title + 1)..<ls.count where !moved.contains(k) { rest.append(ls[k]) }
        while let first = rest.first, NoteMerge.isBlank(first) { rest.removeFirst() }
        // Blank lines left in a row where a block was taken out.
        var squeezed: [String] = []
        for l in rest where !(NoteMerge.isBlank(l) && squeezed.last.map(NoteMerge.isBlank) == true) { squeezed.append(l) }
        var out = Array(ls[...title]) + block
        if !squeezed.isEmpty { out += [""] + squeezed }
        return out.joined(separator: "\n")
    }

    /// Settled polls out of QUESTIONS to the end of the last section of
    /// tasks below it (nil when there is none: they stay, sorted last).
    private static func lowerSettled(_ ls: [String], _ settled: [Range<Int>], questions: Range<Int>,
                                     isHeading: (Int) -> Bool, tail: Set<Int>) -> String? {
        // The end of the body's tasks: the last task line (with its field)
        // outside QUESTIONS and the tail.
        var lastEnd: Int?
        var i = questions.upperBound
        while i < ls.count {
            if !tail.contains(i), isTask(ls[i]) {
                var j = i + 1
                while j < ls.count, isComment(ls[j]) { j += 1 }
                lastEnd = j
                i = j
            } else { i += 1 }
        }
        guard let at = lastEnd else { return nil }
        let moved = Set(settled.flatMap { Array($0) })
        let items = settled.flatMap { Array(ls[$0]) }
        var out: [String] = []
        for idx in ls.indices {
            if idx == at { out += items }
            if !moved.contains(idx) { out.append(ls[idx]) }
        }
        if at >= ls.count { out += items }
        var squeezed: [String] = []
        for l in out where !(NoteMerge.isBlank(l) && squeezed.last.map(NoteMerge.isBlank) == true) { squeezed.append(l) }
        return squeezed.joined(separator: "\n")
    }

    // MARK: The task in work on top
    //
    // 0.4.160: right under the polls. 0.4.166, once answered polls folded and
    // piled up there: "the tasks in work at the very top, that is the most
    // important". Every `[>]` task of the body goes right under the title,
    // above QUESTIONS and every section. When its spinner stops,
    // Qeepl puts it back into the section it came from (`returnToSection`,
    // the place is remembered by `NoteJournal.spinOrigin`).

    static func hoistWorking(_ text: String) -> String {
        let ls = NoteMerge.lines(text)
        guard let title = ls.firstIndex(where: { !NoteMerge.isBlank($0) }) else { return text }
        let tail = tailLines(ls)
        func fieldEnd(_ i: Int) -> Int {
            var j = i + 1
            while j < ls.count, isComment(ls[j]) { j += 1 }
            return j
        }
        var working: [Range<Int>] = []
        var i = title + 1
        while i < ls.count {
            if !tail.contains(i), isTask(ls[i]), box(of: ls[i]) == ">" {
                let end = fieldEnd(i)
                working.append(i..<end)
                i = end
            } else { i += 1 }
        }
        guard !working.isEmpty else { return text }
        // Right under the title, above the polls and every section (24.11,
        // the second time: "the tasks in work at the very top, that
        // is the most important").
        let slot = title + 1
        // Already there: the tasks in work follow the slot one after another.
        var k = slot, found = 0
        while let r = working.first(where: { $0.lowerBound == k }) { found += 1; k = r.upperBound }
        if found == working.count { return text }
        let moved = Set(working.flatMap { Array($0) })
        let items = working.flatMap { Array(ls[$0]) }
        var out: [String] = []
        var after: Int?
        for idx in ls.indices {
            if idx == slot { out += items; after = out.count }
            if !moved.contains(idx) { out.append(ls[idx]) }
        }
        if slot >= ls.count { out += items }
        // Under the title a section heading may follow them: a blank line first.
        if let a = after, a < out.count, !NoteMerge.isBlank(out[a]), !isTask(out[a]) { out.insert("", at: a) }
        // Blank lines left in a row where a task was taken out.
        var squeezed: [String] = []
        for l in out where !(NoteMerge.isBlank(l) && squeezed.last.map(NoteMerge.isBlank) == true) { squeezed.append(l) }
        return squeezed.joined(separator: "\n")
    }

    /// Puts a task (with its field) back at the top of the section `heading`,
    /// made again at the end of the body when it went. Nil when the task is
    /// not found, is a poll (polls live in QUESTIONS) or already stands there.
    static func returnToSection(_ text: String, key: String, heading: String) -> String? {
        var ls = NoteMerge.lines(text)
        let trailingEmpty = ls.last == ""
        if trailingEmpty { ls.removeLast() }
        let all = tasks(in: ls.joined(separator: "\n"))
        guard let t = all.first(where: { $0.text == key && !$0.archived && $0.fold == nil }),
              t.options.isEmpty || t.answered, t.section?.trimmingCharacters(in: .whitespaces) != heading else { return nil }
        var j = t.line + 1
        while j < ls.count, isComment(ls[j]) { j += 1 }
        let item = Array(ls[t.line..<j])
        ls.removeSubrange(t.line..<j)
        let title = ls.firstIndex { !NoteMerge.isBlank($0) } ?? 0
        let tail = tailLines(ls)
        if let h = ls.indices.first(where: { $0 != title && !tail.contains($0) && ls[$0].trimmingCharacters(in: .whitespaces) == heading }) {
            ls.insert(contentsOf: item, at: h + 1)
        } else {
            // The section went with its last task: made again above the tail.
            var at = ls.indices.first { tail.contains($0) } ?? ls.count
            while at > title + 1, NoteMerge.isBlank(ls[at - 1]) { at -= 1 }
            ls.insert(contentsOf: [""] + [heading] + item + (at < ls.count ? [""] : []), at: at)
        }
        if trailingEmpty { ls.append("") }
        return ls.joined(separator: "\n")
    }

    // MARK: Empty sections and the line under the title
    //
    // "If no tasks are left in a section, the section goes, at the moment
    // its tasks leave, even if a task for it comes a second later: then it
    // is simply made again." And: no empty lines between the title and the
    // first section.

    /// Lines that belong to the tail blocks: the agent's notes, the folded
    /// sections and Done. Nothing in them is a section heading.
    private static func tailLines(_ ls: [String]) -> Set<Int> {
        var tail = Set<Int>()
        for b in serviceBlocks(ls) { tail.formUnion(b.span) }
        for b in foldBlocks(ls) + doneBlocks(ls) { tail.formUnion(b) }
        return tail
    }

    private static func isCapsHeading(_ line: String) -> Bool {
        let t = line.trimmingCharacters(in: .whitespaces)
        let letters = t.unicodeScalars.filter { CharacterSet.letters.contains($0) }
        return letters.count >= 2 && t == t.uppercased()
    }

    /// Headings of the body that have a task right under them.
    static func taskHeadings(_ text: String) -> Set<String> {
        let ls = NoteMerge.lines(text)
        let tail = tailLines(ls)
        let title = ls.firstIndex { !NoteMerge.isBlank($0) }
        var out = Set<String>()
        for i in ls.indices where i != title && !tail.contains(i) && !NoteMerge.isBlank(ls[i]) && !isTask(ls[i]) && !isComment(ls[i]) {
            if let n = ls[(i + 1)...].firstIndex(where: { !NoteMerge.isBlank($0) }), !tail.contains(n), isTask(ls[n]) {
                out.insert(ls[i].trimmingCharacters(in: .whitespaces))
            }
        }
        return out
    }

    /// A section heading with nothing under it (the next thing is another
    /// heading, a tail block or the end) goes: a capitals heading always
    /// (ВОПРОСЫ, В РАБОТЕ), any other one when it had tasks in `previous`.
    /// A folded section left with nothing inside goes too; Done stays.
    static func dropEmptySections(_ text: String, previous: String?) -> String {
        var ls = NoteMerge.lines(text)
        let tail = tailLines(ls)
        let title = ls.firstIndex { !NoteMerge.isBlank($0) }
        let had = previous.map(taskHeadings) ?? []
        func plain(_ i: Int) -> Bool {
            i != title && !tail.contains(i) && !NoteMerge.isBlank(ls[i]) && !isTask(ls[i]) && !isComment(ls[i])
        }
        func next(_ i: Int) -> Int? { ls[(i + 1)...].firstIndex { !NoteMerge.isBlank($0) } }
        func heading(_ i: Int) -> Bool {
            guard plain(i) else { return false }
            if isCapsHeading(ls[i]) { return true }
            if let n = next(i), !tail.contains(n), isTask(ls[n]) { return true }
            return false
        }
        var drop = Set<Int>()
        for i in ls.indices where plain(i) {
            let name = ls[i].trimmingCharacters(in: .whitespaces)
            guard isCapsHeading(ls[i]) || had.contains(name) else { continue }
            guard let n = next(i) else { drop.insert(i); continue }
            if tail.contains(n) || heading(n) { drop.insert(i) }
        }
        for b in foldBlocks(ls) where b.count >= 2 && isArchiveEnd(ls[b.upperBound - 1]) {
            if ls[(b.lowerBound + 1)..<(b.upperBound - 1)].allSatisfy(NoteMerge.isBlank) { drop.formUnion(b) }
        }
        guard !drop.isEmpty else { return text }
        // A blank line that only separated a dropped block goes with it.
        for i in drop.sorted() {
            var j = i + 1
            while drop.contains(j) { j += 1 }
            if j < ls.count, NoteMerge.isBlank(ls[j]), i == 0 || NoteMerge.isBlank(ls[i - 1]) || i - 1 == title { drop.insert(j) }
        }
        ls = ls.indices.filter { !drop.contains($0) }.map { ls[$0] }
        return ls.joined(separator: "\n")
    }

    /// No empty lines between the title and what follows it. A note that
    /// is only a title (the person may be about to type) stays as it is.
    static func dropBlankLinesUnderTitle(_ text: String) -> String {
        var ls = NoteMerge.lines(text)
        guard let title = ls.firstIndex(where: { !NoteMerge.isBlank($0) }),
              let next = ls[(title + 1)...].firstIndex(where: { !NoteMerge.isBlank($0) }),
              next > title + 1 else { return text }
        ls.removeSubrange((title + 1)..<next)
        return ls.joined(separator: "\n")
    }

    /// Each run of tasks (with their fields; blank lines between them do not
    /// end it) sorted by rank, stably. Live tasks and those in sections like
    /// `::: Отложено`; the Done archive and the agent's `%%` notes stay as
    /// they are. A run already in order is left untouched, blank lines and all.
    static func sortTaskGroups(_ text: String, holding: Set<String> = []) -> String {
        var ls = NoteMerge.lines(text)
        let done = doneBlocks(ls)
        let service = serviceBlocks(ls).filter { isServiceStart(ls[$0.label]) }.map(\.span)
        func frozen(_ i: Int) -> Bool { done.contains { $0.contains(i) } || service.contains { $0.contains(i) } }

        struct Item { var lines: [String]; var rank: Int }
        // The task in work leads everywhere (24.11); settled polls rank after
        // the open tasks (`layoutRank`).
        var i = 0
        var changed = false
        while i < ls.count {
            guard isTask(ls[i]), !frozen(i) else { i += 1; continue }
            let start = i
            var items: [Item] = []
            var end = i
            var k = i
            while true {
                var j = k + 1
                while j < ls.count, isComment(ls[j]) { j += 1 }
                let field = Array(ls[(k + 1)..<j])
                let held = holding.contains(taskKey(ls[k]) ?? "")
                items.append(Item(lines: Array(ls[k..<j]), rank: held ? min(1, layoutRank(box: box(of: ls[k]) ?? " ", field: field)) : layoutRank(box: box(of: ls[k]) ?? " ", field: field)))
                end = j
                // Blank lines between two tasks keep the run going.
                var n = j
                while n < ls.count, NoteMerge.isBlank(ls[n]) { n += 1 }
                guard n < ls.count, isTask(ls[n]), !frozen(n) else { break }
                k = n
            }
            let ranks = items.map(\.rank)
            if zip(ranks, ranks.dropFirst()).contains(where: { $0 > $1 }) {
                let sorted = items.enumerated().sorted { a, b in
                    a.element.rank != b.element.rank ? a.element.rank < b.element.rank : a.offset < b.offset
                }.flatMap(\.element.lines)
                ls.replaceSubrange(start..<end, with: sorted)
                i = start + sorted.count
                changed = true
            } else {
                i = end
            }
        }
        return changed ? ls.joined(separator: "\n") : text
    }

    /// The end of the note in its fixed order: the text and tasks, then the
    /// agent's `%% …` notes, then the folded sections (`::: Отложено`…),
    /// then `::: Done` last. Unchanged when already so.
    static func arrangeTail(_ text: String) -> String {
        var ls = NoteMerge.lines(text)
        let trailingEmpty = ls.last == ""
        if trailingEmpty { ls.removeLast() }
        let service = serviceBlocks(ls).filter { isServiceStart(ls[$0.label]) }
        let folds = foldBlocks(ls)
        let done = doneBlocks(ls)
        guard !service.isEmpty || !folds.isEmpty || !done.isEmpty else { return text }
        var tail = Set<Int>()
        for b in service { tail.formUnion(b.span) }
        for b in folds + done { tail.formUnion(b) }
        let lastBody = ls.indices.last { !tail.contains($0) && !NoteMerge.isBlank(ls[$0]) } ?? -1
        // Already in order: every service block after the body, every
        // section after them, Done after the sections.
        let serviceStarts = service.map(\.span.lowerBound), serviceEnd = service.map(\.span.upperBound).max() ?? -1
        let foldStarts = folds.map(\.lowerBound), foldEnd = folds.map(\.upperBound).max() ?? -1
        if serviceStarts.allSatisfy({ $0 > lastBody }),
           foldStarts.allSatisfy({ $0 >= serviceEnd && $0 > lastBody }),
           done.allSatisfy({ $0.lowerBound >= max(serviceEnd, foldEnd) && $0.lowerBound > lastBody }) {
            return text
        }
        // Blank lines that followed a moved block go with it.
        var body: [String] = []
        var afterTail = false
        for i in ls.indices {
            if tail.contains(i) { afterTail = true; continue }
            if afterTail, NoteMerge.isBlank(ls[i]) { continue }
            afterTail = false
            body.append(ls[i])
        }
        while let last = body.last, NoteMerge.isBlank(last) { body.removeLast() }
        var out = body
        func append(_ block: [String]) {
            var b = block
            while let last = b.last, NoteMerge.isBlank(last) { b.removeLast() }
            guard !b.isEmpty else { return }
            if !out.isEmpty { out.append("") }
            out += b
        }
        for b in service {
            var block = Array(ls[b.span])
            while let last = block.last, NoteMerge.isBlank(last) { block.removeLast() }
            if let last = block.last, !isServiceEnd(last) { block.append("%%") }
            append(block)
        }
        for b in folds { append(Array(ls[b])) }
        for b in done { append(Array(ls[b])) }
        if trailingEmpty { out.append("") }
        return out.joined(separator: "\n")
    }
}

/// How much a note weighs against what Qeepl takes in one agent write
/// (0.4.143: a whole note of up to 512 KB in one `note-set`; 0.4.160: 1 MB,
/// 24.11, a meeting transcript went in three notes).
enum NoteSize {
    static let limit = 1024 * 1024

    static func format(_ bytes: Int) -> String {
        if bytes < 1024 { return "<1 KB" }
        if bytes >= 1024 * 1024 { return String(format: "%.1f MB", Double(bytes) / 1024 / 1024).replacingOccurrences(of: ".0 MB", with: " MB") }
        return "\(Int((Double(bytes) / 1024).rounded())) KB"
    }

    enum Level { case quiet, half, near }

    /// Yellow from half the limit, red from 85 %.
    static func level(_ bytes: Int) -> Level {
        if bytes >= limit * 85 / 100 { return .near }
        if bytes >= limit / 2 { return .half }
        return .quiet
    }

    static func color(_ bytes: Int, quiet: NSColor) -> NSColor {
        switch level(bytes) {
        case .quiet: return quiet
        case .half: return Palette.caution
        case .near: return Palette.errorSoft
        }
    }
}
