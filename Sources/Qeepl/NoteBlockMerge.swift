import Foundation

/// A line merge that keeps every task whole (23.11). Pro came up on a new
/// version and lifted the polls of a note into QUESTIONS while an agent on
/// the Air changed the same note in the old order: the line merge saw a
/// moved block on one side and an edit on the other, kept both, and a
/// task's field turned up twice under another task. When the line merge
/// repeats lines that neither side has that often, the note is merged again
/// with each task and its field as one piece: the order of the tasks is
/// merged on their own, then each task's lines.
extension NoteMerge {
    static func mergeKeepingTasksWhole(base: String, ours: String, theirs: String) -> String {
        let plain = merge(base: base, ours: ours, theirs: theirs).text
        let extra = repeats(plain, ours: ours, theirs: theirs)
        guard extra > 0, let whole = mergeTasks(base: base, ours: ours, theirs: theirs),
              repeats(whole, ours: ours, theirs: theirs) < extra else { return plain }
        Log.info("notes", "line merge repeated \(extra) line(s), merged task by task")
        return whole
    }

    /// Lines the merge has more often than either side has them; empty
    /// field markers do not count.
    static func repeats(_ merged: String, ours: String, theirs: String) -> Int {
        func counts(_ t: String) -> [String: Int] {
            var c: [String: Int] = [:]
            for l in lines(t) {
                let s = l.trimmingCharacters(in: .whitespaces)
                if s.isEmpty || s == ">" || s == ">>" { continue }
                c[l, default: 0] += 1
            }
            return c
        }
        let o = counts(ours), t = counts(theirs)
        return counts(merged).reduce(0) { $0 + max(0, $1.value - max(o[$1.key] ?? 0, t[$1.key] ?? 0)) }
    }

    /// One piece of a note: a task with its field, or any other single line.
    private struct Piece {
        let key: String
        let lines: [String]
        var isTask: Bool { key.hasPrefix(taskMark) }
    }
    private static let taskMark = "\u{1}task\u{1}"

    private static func pieces(_ text: String) -> [Piece] {
        let ls = lines(text)
        var out: [Piece] = []
        var seen: [String: Int] = [:]
        var i = 0
        while i < ls.count {
            guard let k = NoteText.taskKey(ls[i]) else {
                out.append(Piece(key: ls[i], lines: [ls[i]]))
                i += 1
                continue
            }
            var j = i + 1
            while j < ls.count, NoteText.isComment(ls[j]) { j += 1 }
            let n = seen[k, default: 0]
            seen[k] = n + 1
            out.append(Piece(key: taskMark + k + "\u{1}\(n)", lines: Array(ls[i..<j])))
            i = j
        }
        return out
    }

    static func mergeTasks(base: String, ours: String, theirs: String) -> String? {
        let pb = pieces(base), po = pieces(ours), pt = pieces(theirs)
        func byKey(_ p: [Piece]) -> [String: [String]] {
            Dictionary(p.map { ($0.key, $0.lines) }, uniquingKeysWith: { a, _ in a })
        }
        let bb = byKey(pb), bo = byKey(po), bt = byKey(pt)
        let skeleton = { (p: [Piece]) in p.map(\.key).joined(separator: "\n") }
        var keys = lines(merge(base: skeleton(pb), ours: skeleton(po), theirs: skeleton(pt)).text)

        // The task before this one in a list of keys.
        func taskBefore(_ i: Int, in ks: [String]) -> String? {
            ks[..<i].last { $0.hasPrefix(taskMark) }
        }
        // Each task once: where ours has it (that order is the note here).
        var counts: [String: Int] = [:]
        for k in keys where k.hasPrefix(taskMark) { counts[k, default: 0] += 1 }
        let oursKeys = po.map(\.key)
        for (k, n) in counts where n > 1 {
            let at = keys.indices.filter { keys[$0] == k }
            let want = oursKeys.firstIndex(of: k).flatMap { taskBefore($0, in: oursKeys) }
            let keep = at.first { taskBefore($0, in: keys) == want } ?? at[0]
            for i in at.reversed() where i != keep { keys.remove(at: i) }
        }
        // A task that went from the order but that a side changed stays:
        // an answer or a reply is never lost.
        for (side, other) in [(po, bt), (pt, bo)] {
            let sideKeys = side.map(\.key)
            for (i, p) in side.enumerated() where p.isTask && !keys.contains(p.key) {
                let changed = bb[p.key] != p.lines || (other[p.key] != nil && other[p.key] != bb[p.key])
                guard changed else { continue }
                let before = sideKeys[..<i].last { keys.contains($0) }
                let at = before.flatMap { b in keys.firstIndex(of: b).map { $0 + 1 } } ?? min(1, keys.count)
                keys.insert(p.key, at: at)
            }
        }
        var out: [String] = []
        for k in keys {
            guard k.hasPrefix(taskMark) else { out.append(k); continue }
            switch (bo[k], bt[k]) {
            case let (o?, t?):
                let merged = bb[k].map { merge(base: $0.joined(separator: "\n"), ours: o.joined(separator: "\n"),
                                                theirs: t.joined(separator: "\n")) }
                    ?? mergeWithoutBase(ours: o.joined(separator: "\n"), theirs: t.joined(separator: "\n"))
                out += lines(merged.text)
            case let (o?, nil): out += o
            case let (nil, t?): out += t
            default: break
            }
        }
        return out.joined(separator: "\n")
    }
}
