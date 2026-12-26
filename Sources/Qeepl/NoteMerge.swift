import Foundation

/// Line-level three-way merge for notes (0.4.99).
///
/// An agent rewrites a note from ITS copy of the text (`theirs`), while the
/// person may have typed comments into the window since (`ours`). `note-set`
/// used to replace the whole text, so everything typed after the agent's
/// copy vanished. Now the app keeps the text each writer last wrote or read
/// (`base`) and merges: the agent's edits relative to its base land, every
/// line the person added or changed stays. When both touched the same lines
/// the agent's version comes first and the person's new lines follow it, so
/// nothing a person wrote is ever dropped by an agent.
enum NoteMerge {
    struct Result: Equatable {
        var text: String
        /// Lines the person had that the agent's text lacked and that were kept.
        var keptLines: Int
        /// Regions both sides changed.
        var conflicts: Int
    }

    /// base[start..<end] replaced by `lines` on one side.
    struct Hunk: Equatable {
        var start: Int
        var end: Int
        var lines: [String]
        var isInsertion: Bool { start == end }
    }

    static func lines(_ text: String) -> [String] { text.components(separatedBy: "\n") }

    // MARK: - Diff

    /// Hunks turning `a` into `b`, from a longest common subsequence of lines.
    static func diff(_ a: [String], _ b: [String]) -> [Hunk] {
        let n = a.count, m = b.count
        // Trim the common head and tail first: an agent update usually
        // touches a few lines of a long note, and the DP is quadratic.
        var head = 0
        while head < n, head < m, a[head] == b[head] { head += 1 }
        var tail = 0
        while tail < n - head, tail < m - head, a[n - 1 - tail] == b[m - 1 - tail] { tail += 1 }
        let an = n - head - tail, bm = m - head - tail
        if an == 0 && bm == 0 { return [] }
        if an == 0 || bm == 0 {
            return [Hunk(start: head, end: head + an, lines: Array(b[head..<(head + bm)]))]
        }
        // Lines as ints for a cheap DP.
        var ids: [String: Int] = [:]
        func id(_ s: String) -> Int {
            if let v = ids[s] { return v }
            let v = ids.count; ids[s] = v; return v
        }
        let x = (0..<an).map { id(a[head + $0]) }
        let y = (0..<bm).map { id(b[head + $0]) }
        // A big rewrite of a big note (512 KB notes, 0.4.143): the table
        // would take hundreds of MB and seconds. Lines found once on each
        // side anchor the alignment; only the gaps between get the table.
        if an * bm > maxDiffCells {
            return hunks(from: anchoredMatches(x, 0..<an, y, 0..<bm), an: an, bm: bm, head: head, b: b)
        }
        // lcs[i][j] = LCS length of x[i...] and y[j...]
        let w = bm + 1
        var lcs = [Int32](repeating: 0, count: (an + 1) * w)
        for i in stride(from: an - 1, through: 0, by: -1) {
            for j in stride(from: bm - 1, through: 0, by: -1) {
                lcs[i * w + j] = x[i] == y[j] ? lcs[(i + 1) * w + j + 1] + 1
                    : max(lcs[(i + 1) * w + j], lcs[i * w + j + 1])
            }
        }
        var hunks: [Hunk] = []
        var i = 0, j = 0, pi = 0, pj = 0
        func flush(_ ei: Int, _ ej: Int) {
            if ei > pi || ej > pj {
                hunks.append(Hunk(start: head + pi, end: head + ei,
                                  lines: (pj..<ej).map { b[head + $0] }))
            }
        }
        while i < an && j < bm {
            if x[i] == y[j] {
                flush(i, j)
                i += 1; j += 1; pi = i; pj = j
            } else if lcs[(i + 1) * w + j] >= lcs[i * w + j + 1] {
                i += 1
            } else {
                j += 1
            }
        }
        flush(an, bm)
        return hunks
    }

    /// The most table cells one diff may use (16 MB): a 2000-line rewrite.
    static var maxDiffCells = 4_000_000

    /// Hunks from aligned line pairs (ascending in both).
    private static func hunks(from matches: [(Int, Int)], an: Int, bm: Int, head: Int, b: [String]) -> [Hunk] {
        var out: [Hunk] = []
        var pi = 0, pj = 0
        for (i, j) in matches + [(an, bm)] {
            if i > pi || j > pj {
                out.append(Hunk(start: head + pi, end: head + i, lines: (pj..<j).map { b[head + $0] }))
            }
            pi = i + 1
            pj = j + 1
        }
        return out
    }

    /// Patience alignment: lines unique in both ranges, the longest run of
    /// them in the same order, and the same inside every gap; a gap small
    /// enough gets the exact table, one with no anchor stays a replacement.
    static func anchoredMatches(_ x: [Int], _ xr: Range<Int>, _ y: [Int], _ yr: Range<Int>, depth: Int = 0) -> [(Int, Int)] {
        var xs = xr.lowerBound, xe = xr.upperBound, ys = yr.lowerBound, ye = yr.upperBound
        var front: [(Int, Int)] = [], back: [(Int, Int)] = []
        while xs < xe, ys < ye, x[xs] == y[ys] { front.append((xs, ys)); xs += 1; ys += 1 }
        while xe > xs, ye > ys, x[xe - 1] == y[ye - 1] { back.insert((xe - 1, ye - 1), at: 0); xe -= 1; ye -= 1 }
        guard xs < xe, ys < ye else { return front + back }
        if (xe - xs) * (ye - ys) <= maxDiffCells {
            return front + lcsMatches(x, xs..<xe, y, ys..<ye) + back
        }
        var cx: [Int: (count: Int, at: Int)] = [:], cy: [Int: (count: Int, at: Int)] = [:]
        for i in xs..<xe { cx[x[i], default: (0, i)].count += 1 }
        for j in ys..<ye { cy[y[j], default: (0, j)].count += 1 }
        let pairs = (xs..<xe).compactMap { i -> (Int, Int)? in
            guard cx[x[i]]?.count == 1, let c = cy[x[i]], c.count == 1 else { return nil }
            return (i, c.at)
        }
        // Longest increasing run of the y positions (patience sorting).
        var tails: [Int] = [], prev = [Int](repeating: -1, count: pairs.count)
        for (k, p) in pairs.enumerated() {
            var lo = 0, hi = tails.count
            while lo < hi { let mid = (lo + hi) / 2; if pairs[tails[mid]].1 < p.1 { lo = mid + 1 } else { hi = mid } }
            if lo > 0 { prev[k] = tails[lo - 1] }
            if lo == tails.count { tails.append(k) } else { tails[lo] = k }
        }
        var chain: [(Int, Int)] = []
        var k = tails.last ?? -1
        while k >= 0 { chain.insert(pairs[k], at: 0); k = prev[k] }
        guard !chain.isEmpty, depth < 64 else { return front + back }
        var mid: [(Int, Int)] = []
        var pi = xs, pj = ys
        for (i, j) in chain {
            mid += anchoredMatches(x, pi..<i, y, pj..<j, depth: depth + 1)
            mid.append((i, j))
            pi = i + 1
            pj = j + 1
        }
        mid += anchoredMatches(x, pi..<xe, y, pj..<ye, depth: depth + 1)
        return front + mid + back
    }

    /// The exact longest common subsequence of two small ranges, as pairs.
    private static func lcsMatches(_ x: [Int], _ xr: Range<Int>, _ y: [Int], _ yr: Range<Int>) -> [(Int, Int)] {
        let an = xr.count, bm = yr.count, w = bm + 1
        var lcs = [Int32](repeating: 0, count: (an + 1) * w)
        for i in stride(from: an - 1, through: 0, by: -1) {
            for j in stride(from: bm - 1, through: 0, by: -1) {
                lcs[i * w + j] = x[xr.lowerBound + i] == y[yr.lowerBound + j] ? lcs[(i + 1) * w + j + 1] + 1
                    : max(lcs[(i + 1) * w + j], lcs[i * w + j + 1])
            }
        }
        var out: [(Int, Int)] = []
        var i = 0, j = 0
        while i < an && j < bm {
            if x[xr.lowerBound + i] == y[yr.lowerBound + j] {
                out.append((xr.lowerBound + i, yr.lowerBound + j)); i += 1; j += 1
            } else if lcs[(i + 1) * w + j] >= lcs[i * w + j + 1] { i += 1 } else { j += 1 }
        }
        return out
    }

    /// Lines touched by a diff, a distance for picking the closest version.
    static func distance(_ a: [String], _ b: [String]) -> Int {
        diff(a, b).reduce(0) { $0 + ($1.end - $1.start) + $1.lines.count }
    }

    // MARK: - Merge

    static func merge(base: String, ours: String, theirs: String) -> Result {
        if ours == theirs { return Result(text: ours, keptLines: 0, conflicts: 0) }
        if ours == base { return Result(text: theirs, keptLines: 0, conflicts: 0) }
        if theirs == base { return Result(text: ours, keptLines: 0, conflicts: 0) }
        let b = lines(base), o = lines(ours), t = lines(theirs)
        let ho = diff(b, o), ht = diff(b, t)
        var all: [(side: Int, h: Hunk)] = ho.map { (0, $0) } + ht.map { (1, $0) }
        all.sort { ($0.h.start, $0.h.end, $0.side) < ($1.h.start, $1.h.end, $1.side) }

        func conflict(_ p: Hunk, _ q: Hunk) -> Bool {
            if p.isInsertion && q.isInsertion { return p.start == q.start }
            if p.isInsertion { return q.start < p.start && p.start < q.end }
            if q.isInsertion { return p.start < q.start && q.start < p.end }
            return p.start < q.end && q.start < p.end
        }

        // Group hunks that overlap across sides.
        var groups: [[(side: Int, h: Hunk)]] = []
        for item in all {
            if var last = groups.last,
               last.contains(where: { $0.side != item.side && conflict($0.h, item.h) }) {
                last.append(item)
                groups[groups.count - 1] = last
            } else {
                groups.append([item])
            }
        }
        // A later hunk can reach back into an earlier group only through
        // ranges, which the sort by start already handles; merge any groups
        // whose spans still overlap to be safe.
        var merged: [[(side: Int, h: Hunk)]] = []
        for g in groups {
            if let last = merged.last, crossOverlap(last, g, conflict) {
                merged[merged.count - 1] = last + g
            } else {
                merged.append(g)
            }
        }

        var out: [String] = []
        var floating: [Floating] = []
        var kept = 0, conflicts = 0
        var cursor = 0
        // Agent-side lines that are new: a person's line the agent already
        // copied into its text must not come back twice.
        let theirsNew = Set(ht.flatMap(\.lines).filter { !isBlank($0) })
        for g in merged {
            let gs = g.map(\.h.start).min()!, ge = g.map(\.h.end).max()!
            out.append(contentsOf: b[cursor..<gs])
            cursor = ge
            let sides = Set(g.map(\.side))
            let baseV = Array(b[gs..<ge])
            let oV = apply(g.filter { $0.side == 0 }.map(\.h), to: b, from: gs, to: ge)
            let tV = apply(g.filter { $0.side == 1 }.map(\.h), to: b, from: gs, to: ge)
            if sides == [1] { out.append(contentsOf: tV); continue }
            if sides == [0] {
                // The person's own insertions; skip the ones the agent already
                // carries elsewhere in its text.
                let filtered = oV.filter { baseV.contains($0) || isBlank($0) || !theirsNew.contains($0) }
                out.append(contentsOf: filtered)
                continue
            }
            if oV == tV { out.append(contentsOf: oV); continue }
            conflicts += 1
            if let lineWise = resolveLineWise(baseV, oV, tV) {
                out.append(contentsOf: lineWise)
                continue
            }
            // Agent's version, then whatever the person wrote that the agent
            // didn't carry. Each run of kept lines sticks to the line above it.
            let baseSet = Set(baseV)
            let tSet = Set(tV)
            var region = tV
            var segment: [String] = []
            let outside: String? = gs > 0 ? b[gs - 1] : nil
            var anchor = outside
            var segmentAnchor = anchor
            var front = 0
            func flushSegment() {
                guard !segment.isEmpty else { return }
                kept += segment.count
                if let a = segmentAnchor, a != outside, let idx = region.lastIndex(of: a) {
                    region.insert(contentsOf: segment, at: endOfBlock(region, after: idx))
                } else if let a = segmentAnchor, a != outside {
                    // The anchor left this region (moved or deleted by the
                    // agent): place it after the whole merge, next to it.
                    floating.append(Floating(anchor: a, lines: segment, fallback: out.count + region.count))
                } else {
                    // Right under the line above the region: keep it on top.
                    region.insert(contentsOf: segment, at: front)
                    front += segment.count
                }
                segment = []
            }
            for line in oV {
                let personal = !baseSet.contains(line) && !tSet.contains(line)
                    && !isBlank(line) && !theirsNew.contains(line)
                if personal {
                    if segment.isEmpty { segmentAnchor = anchor }
                    segment.append(line)
                } else {
                    flushSegment()
                    if !isBlank(line) && !isComment(line) { anchor = line }
                }
            }
            flushSegment()
            out.append(contentsOf: region)
        }
        out.append(contentsOf: b[cursor...])
        out = place(floating, in: out)
        out = dropEmptyFieldsBesideText(out)
        return Result(text: out.joined(separator: "\n"), keptLines: kept, conflicts: conflicts)
    }

    /// No base at all (a writer the app never saw, nothing in the history):
    /// every line of the window the agent's text lacks counts as the
    /// person's, unless the agent visibly rewrote it (same task with a
    /// different box or wording). Lossless at the price of an occasional
    /// leftover line.
    static func mergeWithoutBase(ours: String, theirs: String) -> Result {
        if ours == theirs { return Result(text: ours, keptLines: 0, conflicts: 0) }
        let o = lines(ours), t = lines(theirs)
        let tSet = Set(t), oSet = Set(o)
        let tOnly = t.filter { !oSet.contains($0) }
        var synthetic: [String] = []
        for line in o {
            let mine = !tSet.contains(line) && !isBlank(line)
                && !tOnly.contains(where: { similar($0, line) })
            if !mine { synthetic.append(line) }
        }
        return merge(base: synthetic.joined(separator: "\n"), ours: ours, theirs: theirs)
    }

    // MARK: - Helpers

    private struct Floating {
        var anchor: String
        var lines: [String]
        var fallback: Int
    }

    private static func crossOverlap(_ a: [(side: Int, h: Hunk)], _ b: [(side: Int, h: Hunk)],
                                     _ conflict: (Hunk, Hunk) -> Bool) -> Bool {
        for x in a { for y in b where x.side != y.side && conflict(x.h, y.h) { return true } }
        return false
    }

    /// base[from..<to] with one side's hunks (all inside that span) applied.
    private static func apply(_ hunks: [Hunk], to b: [String], from: Int, to: Int) -> [String] {
        var out: [String] = []
        var i = from
        for h in hunks.sorted(by: { ($0.start, $0.end) < ($1.start, $1.end) }) {
            if h.start > i { out.append(contentsOf: b[i..<h.start]) }
            out.append(contentsOf: h.lines)
            i = max(i, h.end)
        }
        if i < to { out.append(contentsOf: b[i..<to]) }
        return out
    }

    /// Both changed the same lines one for one: take each line's changed
    /// side, and where both changed one line, combine a ticked box or an
    /// appended comment with the agent's new wording.
    private static func resolveLineWise(_ b: [String], _ o: [String], _ t: [String]) -> [String]? {
        guard b.count == o.count, o.count == t.count, !b.isEmpty else { return nil }
        var out: [String] = []
        for k in 0..<b.count {
            let (bk, ok, tk) = (b[k], o[k], t[k])
            if ok == bk { out.append(tk) }
            else if tk == bk || ok == tk { out.append(ok) }
            else if let c = combine(base: bk, ours: ok, theirs: tk) { out.append(c) }
            else { return nil }
        }
        return out
    }

    static func combine(base: String, ours: String, theirs: String) -> String? {
        var ours = ours
        var box: String?
        if let ob = NoteText.box(of: ours), let bb = NoteText.box(of: base), ob != bb {
            box = ob
            ours = NoteText.setBox(ours, bb)
        }
        var result: String?
        if ours == base {
            result = theirs
        } else if ours.hasPrefix(base), ours.count > base.count {
            result = theirs + ours.dropFirst(base.count)
        }
        guard var r = result else { return nil }
        if let box, NoteText.box(of: r) != nil { r = NoteText.setBox(r, box) }
        return r
    }

    /// Index right after line `idx` and the comment lines that hang under it.
    private static func endOfBlock(_ lines: [String], after idx: Int) -> Int {
        var k = idx + 1
        while k < lines.count, isComment(lines[k]), !NoteText.isEmptyComment(lines[k]) { k += 1 }
        return k
    }

    private static func place(_ floating: [Floating], in lines: [String]) -> [String] {
        guard !floating.isEmpty else { return lines }
        var out = lines
        // Back to front, so earlier fallback offsets stay valid.
        for f in floating.reversed() {
            let matches = out.indices.filter { out[$0] == f.anchor }
            let loose = matches.isEmpty
                ? out.indices.filter { NoteText.taskKey(out[$0]) != nil && NoteText.taskKey(out[$0]) == NoteText.taskKey(f.anchor) }
                : matches
            if loose.count == 1, let idx = loose.first {
                out.insert(contentsOf: f.lines, at: endOfBlock(out, after: idx))
            } else {
                // The agent dropped the anchor: keep it with the person's lines
                // so the comment still says what it is about.
                out.insert(contentsOf: [f.anchor] + f.lines, at: min(f.fallback, out.count))
            }
        }
        return out
    }

    /// An agent's empty comment field next to the person's filled one is a
    /// leftover placeholder: a field with text needs no empty twin.
    static func dropEmptyFieldsBesideText(_ lines: [String]) -> [String] {
        var out: [String] = []
        var i = 0
        while i < lines.count {
            guard isComment(lines[i]) else { out.append(lines[i]); i += 1; continue }
            var j = i
            while j < lines.count, isComment(lines[j]) { j += 1 }
            let block = Array(lines[i..<j])
            let filled = block.filter { !NoteText.isEmptyComment($0) }
            out.append(contentsOf: filled.isEmpty ? [block[0]] : filled)
            // Under an agent's reply the person keeps a line to answer in.
            if let last = filled.last, NoteText.isAgentComment(last) { out.append(NoteText.emptyField) }
            i = j
        }
        return out
    }

    static func isBlank(_ s: String) -> Bool { s.trimmingCharacters(in: .whitespaces).isEmpty }
    static func isComment(_ s: String) -> Bool { NoteText.isComment(s) }

    /// Same task with a different box, or nearly the same wording.
    static func similar(_ a: String, _ b: String) -> Bool {
        if let ka = NoteText.taskKey(a), let kb = NoteText.taskKey(b), ka == kb { return true }
        let x = Array(a.trimmingCharacters(in: .whitespaces)), y = Array(b.trimmingCharacters(in: .whitespaces))
        guard !x.isEmpty, !y.isEmpty else { return false }
        if x.count > 400 || y.count > 400 { return false }
        let longer = max(x.count, y.count)
        if abs(x.count - y.count) * 4 > longer { return false }
        // Levenshtein, two rows.
        var prev = Array(0...y.count), cur = [Int](repeating: 0, count: y.count + 1)
        for i in 1...x.count {
            cur[0] = i
            for j in 1...y.count {
                cur[j] = min(prev[j] + 1, cur[j - 1] + 1, prev[j - 1] + (x[i - 1] == y[j - 1] ? 0 : 1))
            }
            swap(&prev, &cur)
        }
        return Double(prev[y.count]) / Double(longer) <= 0.25
    }
}

/// Note text conventions shared by the pane, IPC and merge: `[ ] ` tasks and
/// `> ` comment fields under them (0.4.99).
enum NoteText {
    /// `[ ]` open, `[x]` done, `[~]` half done, `[!]` not done: the agent
    /// could not do it and says why in the comment field (0.4.101); `[>]` an
    /// agent works on it right now, drawn as a spinner (0.4.103).
    private static let boxRegex = try! NSRegularExpression(pattern: "^([ \\t]*)\\[([ xX~!>])\\](?= )")
    /// `> ` the person's line in a comment field, `>> ` an agent's (0.4.105).
    private static let commentRegex = try! NSRegularExpression(pattern: "^[ \\t]*>>?( |$)")
    private static let agentCommentRegex = try! NSRegularExpression(pattern: "^[ \\t]*>>( |$)")

    static func box(of line: String) -> String? {
        let ns = line as NSString
        guard let m = boxRegex.firstMatch(in: line, range: NSRange(location: 0, length: ns.length)) else { return nil }
        return ns.substring(with: m.range(at: 2)).lowercased()
    }

    static func setBox(_ line: String, _ box: String) -> String {
        let ns = line as NSString
        guard let m = boxRegex.firstMatch(in: line, range: NSRange(location: 0, length: ns.length)) else { return line }
        return ns.replacingCharacters(in: m.range(at: 2), with: box)
    }

    static func isTask(_ line: String) -> Bool { box(of: line) != nil }

    /// Live tasks whose last options wait for the person's answer (0.4.160).
    static func unansweredPolls(in text: String) -> [String] {
        tasks(in: text).filter { !$0.archived && $0.fold == nil && ($0.box == " " || $0.box == ">")
            && !$0.options.isEmpty && !$0.answered }.map(\.text)
    }

    /// A task's text without indent and box, to recognise it after a tick.
    static func taskKey(_ line: String) -> String? {
        guard isTask(line), let close = line.firstIndex(of: "]") else { return nil }
        return line[line.index(after: close)...].trimmingCharacters(in: .whitespaces)
    }

    static func isComment(_ line: String) -> Bool {
        commentRegex.firstMatch(in: line, range: NSRange(location: 0, length: (line as NSString).length)) != nil
    }

    /// A line an agent wrote in a comment field: `>> text`. The app writes
    /// it for `task-update comment`; the field draws it as the agent's row.
    static func isAgentComment(_ line: String) -> Bool {
        agentCommentRegex.firstMatch(in: line, range: NSRange(location: 0, length: (line as NSString).length)) != nil
    }

    static let agentPrefix = ">> "

    // MARK: Answer options (0.4.116)
    //
    // An agent can offer choices under its question: `>> ( ) 44 px`. The
    // note draws them as radio buttons; picking one writes it as the
    // person's answer in the field (`> 44 px`), confirmed. Their own words
    // go in the same field.

    static let optionPrefix = "( ) "
    /// The option the agent recommends: its circle is drawn green.
    static let recommendedPrefix = "(+) "

    static func isOptionLine(_ line: String) -> Bool {
        guard isAgentComment(line) else { return false }
        let body = commentBody(line)
        return body.hasPrefix(optionPrefix) || body.hasPrefix(recommendedPrefix)
    }

    static func isRecommendedOption(_ line: String) -> Bool {
        isAgentComment(line) && commentBody(line).hasPrefix(recommendedPrefix)
    }

    static func optionText(_ line: String) -> String {
        String(commentBody(line).dropFirst(optionPrefix.count)).trimmingCharacters(in: .whitespaces)
    }

    /// The option the person's answer names, if it names one.
    static func chosenOption(_ options: [String], answer: String) -> String? {
        let a = answer.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !a.isEmpty else { return nil }
        if let whole = options.first(where: { $0.lowercased() == a }) { return whole }
        // An option marked for the person from chat, with their own words
        // under it in the same turn (0.4.169).
        let first = a.split(separator: "\n").first.map { $0.trimmingCharacters(in: .whitespaces) } ?? ""
        return options.first { $0.lowercased() == first }
    }

    /// Text of a comment line after its `> ` (or `>> `) marker.
    static func commentBody(_ line: String) -> String {
        guard isComment(line), let gt = line.firstIndex(of: ">") else { return line }
        var rest = line[line.index(after: gt)...]
        if rest.first == ">" { rest = rest.dropFirst() }
        if rest.first == " " { rest = rest.dropFirst() }
        return String(rest)
    }

    static func isEmptyComment(_ line: String) -> Bool {
        isComment(line) && commentBody(line).trimmingCharacters(in: .whitespaces).isEmpty
    }

    static let emptyField = "> "

    /// Every task line gets a comment field under it, if it has none yet,
    /// and a field that ends with an agent's line gets an empty line for the
    /// person's answer (0.4.105).
    static func ensureFields(_ text: String) -> String {
        let ls = NoteMerge.lines(text)
        var out: [String] = []
        for (i, line) in ls.enumerated() {
            out.append(line)
            if isTask(line), !(i + 1 < ls.count && isComment(ls[i + 1])) { out.append(emptyField) }
            if isAgentComment(line), !(i + 1 < ls.count && isComment(ls[i + 1])) { out.append(emptyField) }
        }
        return out.joined(separator: "\n")
    }

    /// Runs of a comment field: consecutive lines of one speaker.
    static func runs(_ lines: [String]) -> [(agent: Bool, range: Range<Int>)] {
        var out: [(agent: Bool, range: Range<Int>)] = []
        var i = 0
        while i < lines.count {
            let agent = isAgentComment(lines[i])
            var j = i + 1
            while j < lines.count, isAgentComment(lines[j]) == agent { j += 1 }
            out.append((agent, i..<j))
            i = j
        }
        return out
    }

    /// Puts `new` lines into the field under the task at `taskLine`: in place
    /// of an empty field, else after what is there but above the empty line
    /// left for the person's answer.
    static func insertIntoField(_ ls: inout [String], taskLine: Int, _ new: [String]) {
        let start = taskLine + 1
        var end = start
        while end < ls.count, isComment(ls[end]) { end += 1 }
        if ls[start..<end].allSatisfy(isEmptyComment) {
            ls.replaceSubrange(start..<end, with: new)
            return
        }
        var at = end
        while at > start, isEmptyComment(ls[at - 1]), !isAgentComment(ls[at - 1]) { at -= 1 }
        ls.insert(contentsOf: new, at: at)
    }

    struct Entry {
        var agent: Bool
        var text: String
        /// A guest's line from the share page (26.12), in `talk` only.
        var guest = false
        /// A person's words in `talk`: the bodies whose confirmation means
        /// they were sent (their turn up to them, and on over guests' lines).
        var sentAs: [String] = []
    }

    struct Task {
        var number: Int
        var line: Int
        var box: String
        var text: String
        /// What the person wrote in the field (agents' lines left out).
        var comment: String
        /// The field as a conversation, in order (0.4.105).
        var thread: [Entry] = []
        /// Choices the agent offered last, and which one the person picked (0.4.116).
        var options: [String] = []
        var recommended: String?
        var chosen: String?
        /// The person wrote after the last options (0.4.160).
        var answered = false
        var section: String?
        /// Inside the `::: Done` archive (0.4.102).
        var archived = false
        /// Inside a collapsible section like `::: Отложено` (0.4.132): its title.
        var fold: String?
        /// The field as agents read it (26.12): a guest's line from the share
        /// page apart from the person's words, never taken for them.
        var talk: [Entry] = []
        /// The person's words when the field ends with their turn (guests'
        /// lines left out), with the bodies that mean they were sent.
        var reply: Entry?
        /// The last turn when a guest's line ends it: the whole turn, and the
        /// bodies of what the person wrote above that line.
        var guestTail: (above: [String], body: String)?

        /// The turn to show sent after a guest's line came in, or nil: only
        /// when what the person wrote above it was sent already, so a guest
        /// never sends the person's draft (26.12).
        func guestSent(_ isConfirmed: (String) -> Bool) -> String? {
            guard let g = guestTail, g.above.contains(where: { $0.isEmpty || isConfirmed($0) }) else { return nil }
            return g.body
        }
    }

    /// A field as agents read it (26.12): `> Name (web): …` lines are a
    /// guest's from the share page, never the person's, whatever they say.
    static func agentView(_ field: [String]) -> (talk: [Entry], reply: Entry?, guestTail: (above: [String], body: String)?) {
        var talk: [Entry] = []
        var reply: Entry?
        var tail: (above: [String], body: String)?
        for r in runs(field) {
            let run = Array(field[r.range])
            reply = nil
            tail = nil
            if r.agent {
                let body = fieldBody(run)
                if !body.isEmpty { talk.append(Entry(agent: true, text: body)) }
                continue
            }
            var person: [String] = []
            var last: Entry?
            var i = 0
            while i < run.count {
                if isGuestLine(run[i]) {
                    talk.append(Entry(agent: false, text: fieldBody([run[i]]), guest: true))
                    i += 1
                    continue
                }
                var j = i
                while j < run.count, !isGuestLine(run[j]) { j += 1 }
                person += run[i..<j]
                let text = fieldBody(Array(run[i..<j]))
                if !text.isEmpty {
                    // Return sends the whole turn: these words and the lines above.
                    var e = j
                    var sent = [fieldBody(Array(run[0..<e]))]
                    while e < run.count, isGuestLine(run[e]) || isEmptyComment(run[e]) {
                        e += 1
                        sent.append(fieldBody(Array(run[0..<e])))
                    }
                    last = Entry(agent: false, text: text, sentAs: sent)
                    talk.append(last!)
                }
                i = j
            }
            reply = last.map { Entry(agent: false, text: fieldBody(person), sentAs: $0.sentAs) }
            let k = run.lastIndex { !isGuestLine($0) && !isEmptyComment($0) }.map { $0 + 1 } ?? 0
            if run[k...].contains(where: isGuestLine) {
                tail = ((k..<run.count).map { fieldBody(Array(run[0..<$0])) }, fieldBody(run))
            }
        }
        return (talk, reply, tail)
    }

    // MARK: Archive (0.4.102)
    //
    // Finished tasks pile up and hide what an agent still works on. An
    // agent moves them (with their comment fields) into a block at the end
    // of the note:
    //     ::: Done
    //     [x] task
    //     > comment
    //     :::
    // The note shows the block as one collapsed row with a count, the shared
    // page as a dropdown. Plain text underneath, like everything else.

    static let archiveTitle = "Done"

    static func isArchiveStart(_ line: String) -> Bool {
        line.hasPrefix(":::") && !line.dropFirst(3).trimmingCharacters(in: .whitespaces).isEmpty
    }

    static func isArchiveEnd(_ line: String) -> Bool {
        line.trimmingCharacters(in: .whitespaces) == ":::"
    }

    // Collapsible sections (0.4.132). `::: Done` is the archive Qeepl keeps
    // by itself; any other `::: Title` … `:::` is a section the person or
    // an agent made (`::: Отложено` for tasks put off with no date). It
    // folds the same way, its tasks stay live and keep their order.
    static let doneTitles: Set<String> = ["done", "готово", "сделано", "архив", "archive"]

    static func blockTitle(_ line: String) -> String {
        String(line.drop { $0 == ":" }).trimmingCharacters(in: .whitespaces)
    }

    static func isDoneHeader(_ line: String) -> Bool {
        isArchiveStart(line) && doneTitles.contains(blockTitle(line).lowercased())
    }

    /// The Done archive's blocks.
    static func doneBlocks(_ ls: [String]) -> [Range<Int>] {
        archiveBlocks(ls).filter { isDoneHeader(ls[$0.lowerBound]) }
    }

    /// Collapsible sections other than Done.
    static func foldBlocks(_ ls: [String]) -> [Range<Int>] {
        archiveBlocks(ls).filter { !isDoneHeader(ls[$0.lowerBound]) }
    }

    /// Puts task lines at the end of the section titled `fold`, or into a
    /// new one right above the Done archive (at the end without one).
    static func insertIntoFold(_ item: [String], fold: String, lines ls: inout [String]) {
        let title = fold.trimmingCharacters(in: .whitespaces)
        if let block = foldBlocks(ls).first(where: { blockTitle(ls[$0.lowerBound]).lowercased() == title.lowercased() }) {
            let end = isArchiveEnd(ls[block.upperBound - 1]) ? block.upperBound - 1 : block.upperBound
            ls.insert(contentsOf: item, at: end)
        } else if let done = doneBlocks(ls).first {
            var at = done.lowerBound
            while at > 0, NoteMerge.isBlank(ls[at - 1]) { at -= 1 }
            let gapAfter = at == done.lowerBound
            ls.insert(contentsOf: (at > 0 ? [""] : []) + [":::" + " " + title] + item + [":::"] + (gapAfter ? [""] : []), at: at)
        } else {
            while let last = ls.last, NoteMerge.isBlank(last) { ls.removeLast() }
            ls += (ls.isEmpty ? [] : [""]) + [":::" + " " + title] + item + [":::"]
        }
    }

    /// Moves a task with its field into the section `fold`, or back to the
    /// live list (under `section` when given) when `fold` is empty. A
    /// section left without tasks goes. Nil when there is no such task.
    static func moveTask(in text: String, number: Int?, match: String?, fold: String, section: String? = nil) -> String? {
        var ls = NoteMerge.lines(text)
        let trailingEmpty = ls.last == ""
        if trailingEmpty { ls.removeLast() }
        let all = tasks(in: ls.joined(separator: "\n")).filter { !$0.archived }
        var picked: Task?
        if let number { picked = all.first { $0.number == number } }
        else if let match, !match.isEmpty {
            let needle = match.lowercased()
            picked = all.first { $0.text.lowercased() == needle } ?? all.first { $0.text.lowercased().contains(needle) }
        }
        guard let t = picked else { return nil }
        let target = fold.trimmingCharacters(in: .whitespaces)
        if (t.fold ?? "").lowercased() == target.lowercased() { return text }
        var j = t.line + 1
        while j < ls.count, isComment(ls[j]) { j += 1 }
        let item = Array(ls[t.line..<j])
        ls.removeSubrange(t.line..<j)
        if let from = t.fold,
           let block = foldBlocks(ls).first(where: { blockTitle(ls[$0.lowerBound]).lowercased() == from.lowercased() }),
           !ls[block].contains(where: isTask) {
            var lo = block.lowerBound
            while lo > 0, NoteMerge.isBlank(ls[lo - 1]) { lo -= 1 }
            ls.removeSubrange(lo..<block.upperBound)
            if lo < ls.count, lo > 0, isArchiveStart(ls[lo]) { ls.insert("", at: lo) }
        }
        if target.isEmpty { insertItem(item, section: section, lines: &ls) }
        else { insertIntoFold(item, fold: target, lines: &ls) }
        if trailingEmpty { ls.append("") }
        return ls.joined(separator: "\n")
    }

    /// Line ranges of archive blocks, header and closing line included (an
    /// unclosed block runs to the end of the note).
    static func archiveBlocks(_ ls: [String]) -> [Range<Int>] {
        var out: [Range<Int>] = []
        var i = 0
        while i < ls.count {
            guard isArchiveStart(ls[i]) else { i += 1; continue }
            var j = i + 1
            while j < ls.count, !isArchiveEnd(ls[j]), !isArchiveStart(ls[j]) { j += 1 }
            let end = j < ls.count && isArchiveEnd(ls[j]) ? j + 1 : j
            out.append(i..<end)
            i = end
        }
        return out
    }

    static func isHeading(_ line: String, index: Int) -> Bool {
        guard index > 0, !NoteMerge.isBlank(line), !isTask(line), !isComment(line),
              !line.hasPrefix(":::"), !line.hasPrefix("%%") else { return false }
        return !(line.first?.isWhitespace ?? false)
    }

    // MARK: Archive by date (0.4.119)
    //
    // Done tasks go straight into the archive (22.11; until then they
    // waited an hour in place). Inside it they sit under a heading per day
    // they were done, newest day first:
    //     ::: Done
    //     17 ноября
    //     [x] task
    //     > field
    //     16 ноября
    //     ...
    //     :::

    static let monthsRU = ["января", "февраля", "марта", "апреля", "мая", "июня", "июля", "августа",
                           "сентября", "октября", "ноября", "декабря"]
    static let monthsEN = ["January", "February", "March", "April", "May", "June", "July", "August",
                           "September", "October", "November", "December"]
    static let earlierRU = "Раньше", earlierEN = "Earlier"

    static func dateHeading(_ date: Date, russian: Bool, now: Date = Date(), calendar: Calendar = .current) -> String {
        let c = calendar.dateComponents([.year, .month, .day], from: date)
        let month = (russian ? monthsRU : monthsEN)[(c.month ?? 1) - 1]
        let sameYear = c.year == calendar.component(.year, from: now)
        // Capitals, like the section headings agents write ("В РАБОТЕ").
        return ("\(c.day ?? 1) \(month)" + (sameYear ? "" : " \(c.year ?? 0)")).uppercased()
    }

    static func isDateHeading(_ line: String) -> Bool {
        let t = line.trimmingCharacters(in: .whitespaces).lowercased()
        if t == earlierRU.lowercased() || t == earlierEN.lowercased() { return true }
        let parts = t.split(separator: " ")
        let month = parts.count > 1 ? String(parts[1]) : ""
        guard parts.count == 2 || parts.count == 3, let d = Int(parts[0]), (1...31).contains(d),
              monthsRU.contains(month) || monthsEN.map({ $0.lowercased() }).contains(month) else { return false }
        return parts.count == 2 || Int(parts[2]) != nil
    }

    /// Moves the tasks `move` picks into the archive (made when there
    /// is none) and lays the archive out by day done. Nil when nothing changes.
    static func archiveByDate(_ text: String, move: (Task) -> Bool, doneAt: (String) -> Date?,
                              now: Date = Date(), calendar: Calendar = .current) -> String? {
        var ls = NoteMerge.lines(text)
        let trailingEmpty = ls.last == ""
        if trailingEmpty { ls.removeLast() }
        let all = tasks(in: ls.joined(separator: "\n"))
        // Only Done: other sections keep their place and order (0.4.132).
        let blocks = doneBlocks(ls)
        let moving = all.filter { !$0.archived && move($0) }
        guard !moving.isEmpty || !blocks.isEmpty else { return nil }
        let russian = text.unicodeScalars.contains { (0x0400...0x04FF).contains($0.value) }

        struct Piece { let key: String; let lines: [String]; let date: Date?; let order: Int }
        var pieces: [Piece] = []
        var other: [String] = []
        var drop = Set<Int>()
        var header = ":::" + " " + archiveTitle
        for (b, block) in blocks.enumerated() {
            if b == 0 { header = ls[block.lowerBound] }
            let end = isArchiveEnd(ls[block.upperBound - 1]) ? block.upperBound - 1 : block.upperBound
            var i = block.lowerBound + 1
            while i < end {
                if let key = taskKey(ls[i]) {
                    var j = i + 1
                    while j < end, isComment(ls[j]) { j += 1 }
                    pieces.append(Piece(key: key, lines: Array(ls[i..<j]), date: doneAt(key), order: pieces.count))
                    i = j
                    continue
                }
                if !NoteMerge.isBlank(ls[i]), !isDateHeading(ls[i]) { other.append(ls[i]) }
                i += 1
            }
            drop.formUnion(block)
        }
        for t in moving {
            var j = t.line + 1
            while j < ls.count, isComment(ls[j]) { j += 1 }
            pieces.append(Piece(key: t.text, lines: Array(ls[t.line..<j]), date: doneAt(t.text) ?? now, order: -1 - t.number))
            drop.formUnion(t.line..<j)
        }
        var rest = ls.enumerated().filter { !drop.contains($0.offset) }.map(\.element)
        while let last = rest.last, NoteMerge.isBlank(last) { rest.removeLast() }

        // Newest day first; within a day the latest done first.
        let dated = pieces.filter { $0.date != nil }.sorted {
            $0.date! != $1.date! ? $0.date! > $1.date! : $0.order < $1.order
        }
        let undated = pieces.filter { $0.date == nil }.sorted { $0.order < $1.order }
        var archive = [header]
        var currentDay: DateComponents?
        for p in dated {
            let day = calendar.dateComponents([.year, .month, .day], from: p.date!)
            if day != currentDay {
                archive.append(dateHeading(p.date!, russian: russian, now: now, calendar: calendar))
                currentDay = day
            }
            archive += p.lines
        }
        if !undated.isEmpty {
            if !dated.isEmpty { archive.append((russian ? earlierRU : earlierEN).uppercased()) }
            archive += undated.flatMap(\.lines)
        }
        archive += other + [":::"]
        var out = rest + (rest.isEmpty ? [] : [""]) + archive
        if trailingEmpty { out.append("") }
        let result = out.joined(separator: "\n")
        return result == text ? nil : result
    }

    static func tasks(in text: String) -> [Task] {
        let ls = NoteMerge.lines(text)
        var out: [Task] = []
        var section: String?
        let archive = doneBlocks(ls)
        let folds = foldBlocks(ls)
        var i = 0
        while i < ls.count {
            let line = ls[i]
            let archived = archive.contains { $0.contains(i) }
            let fold = folds.first { $0.contains(i) }.map { blockTitle(ls[$0.lowerBound]) }
            if !archived, fold == nil, isHeading(line, index: i) { section = line.trimmingCharacters(in: .whitespaces) }
            if let b = box(of: line), let key = taskKey(line) {
                var j = i + 1
                while j < ls.count, isComment(ls[j]) { j += 1 }
                let field = Array(ls[(i + 1)..<j])
                let thread = runs(field).map { Entry(agent: $0.agent, text: fieldBody(Array(field[$0.range]))) }
                    .filter { !$0.text.isEmpty }
                // A guest's line from the share page is not the person's comment (26.12).
                let mine = field.filter { !isAgentComment($0) && !isGuestLine($0) }
                var task = Task(number: out.count + 1, line: i, box: b, text: key,
                                comment: fieldBody(mine), thread: thread,
                                section: archived || fold != nil ? nil : section, archived: archived)
                task.fold = fold
                (task.talk, task.reply, task.guestTail) = agentView(field)
                // The last group of options and the person's answer after it.
                if let lastOption = field.lastIndex(where: isOptionLine) {
                    var first = lastOption
                    while first > 0, isOptionLine(field[first - 1]) { first -= 1 }
                    task.options = field[first...lastOption].map(optionText)
                    task.recommended = field[first...lastOption].first(where: isRecommendedOption).map(optionText)
                    // The person's turn after the agent's (its words after
                    // the options in the same turn are skipped, 0.4.135).
                    // A guest's words never pick an option for the person (26.12).
                    let after = field[(lastOption + 1)...].drop(while: isAgentComment).prefix { !isAgentComment($0) }
                        .filter { !isGuestLine($0) }
                    task.chosen = chosenOption(task.options, answer: fieldBody(Array(after)))
                    task.answered = !fieldBody(Array(after)).isEmpty
                }
                out.append(task)
                i = j
                continue
            }
            i += 1
        }
        return out
    }

    /// Adds `[ ] text` with an empty comment field at the end of `section`
    /// (a heading line containing that text) or of the note's last task run.
    static func addTask(to text: String, task: String, section: String?, done: Bool, field: Bool, fold: String? = nil) -> String {
        var ls = NoteMerge.lines(text)
        let item = [(done ? "[x] " : "[ ] ") + task] + (field ? [emptyField] : [])
        let trailingEmpty = ls.last == ""
        if trailingEmpty { ls.removeLast() }
        if let fold, !fold.trimmingCharacters(in: .whitespaces).isEmpty {
            insertIntoFold(item, fold: fold, lines: &ls)
        } else {
            insertItem(item, section: section, lines: &ls)
        }
        if trailingEmpty { ls.append("") }
        return ls.joined(separator: "\n")
    }

    /// Task lines at the end of `section` or of the note's last task run.
    static func insertItem(_ item: [String], section: String?, lines ls: inout [String]) {
        var insertAt: Int?
        // New tasks never land inside the archive.
        let archiveStart = archiveBlocks(ls).first?.lowerBound
        let live = archiveStart ?? ls.count
        if let section, !section.isEmpty {
            let needle = section.lowercased()
            if let h = ls.indices.first(where: { $0 < live && isHeading(ls[$0], index: $0) && ls[$0].lowercased().contains(needle) }) {
                var k = h + 1
                var lastItem = h
                // The agent's own notes end a section too (0.4.112): tasks
                // landed inside `%% …` and were drawn as its text.
                while k < live, !isHeading(ls[k], index: k), !isServiceStart(ls[k]), !isLegacyServiceHeading(ls[k]) {
                    if isTask(ls[k]) || isComment(ls[k]) || !NoteMerge.isBlank(ls[k]) { lastItem = k }
                    k += 1
                }
                insertAt = lastItem + 1
            } else if let archiveStart {
                var at = archiveStart
                while at > 0, NoteMerge.isBlank(ls[at - 1]) { at -= 1 }
                let head = (at > 0 ? [""] : []) + [section]
                ls.insert(contentsOf: head, at: at)
                insertAt = at + head.count
            } else {
                ls += (ls.last.map(NoteMerge.isBlank) ?? true ? [] : [""]) + [section]
                insertAt = ls.count
            }
        } else if let lastTask = ls.indices.last(where: { i in
            i < live && isTask(ls[i]) && !serviceBlocks(ls).contains { $0.span.contains(i) } }) {
            var k = lastTask + 1
            while k < live, isComment(ls[k]) { k += 1 }
            insertAt = k
        } else if let archiveStart {
            var at = archiveStart
            while at > 0, NoteMerge.isBlank(ls[at - 1]) { at -= 1 }
            insertAt = at
        }
        var at = insertAt ?? ls.count
        // Never inside the agent's own notes: before them instead.
        if let block = serviceBlocks(ls).first(where: { $0.span.contains(at) && at > $0.label }) {
            at = block.label
            while at > 0, NoteMerge.isBlank(ls[at - 1]) { at -= 1 }
        }
        ls.insert(contentsOf: item, at: at)
    }

    /// Tasks (with their fields) that sit inside the agent's `%% …` notes
    /// move to just before that block. Nil when there were none (0.4.112).
    static func liftTasksOutOfServiceBlocks(_ text: String) -> String? {
        var ls = NoteMerge.lines(text)
        var changed = false
        var i = 0
        while i < ls.count {
            guard isServiceStart(ls[i]) else { i += 1; continue }
            // The fence's own extent, tasks or not.
            var end = i + 1
            while end < ls.count, !isServiceEnd(ls[end]), !isServiceStart(ls[end]), !isArchiveStart(ls[end]) { end += 1 }
            var moved: [String] = []
            var keep: [String] = []
            var k = i + 1
            while k < end {
                if isTask(ls[k]) {
                    moved.append(ls[k])
                    k += 1
                    while k < end, isComment(ls[k]) { moved.append(ls[k]); k += 1 }
                } else {
                    keep.append(ls[k])
                    k += 1
                }
            }
            if moved.isEmpty { i = end; continue }
            changed = true
            ls.replaceSubrange((i + 1)..<end, with: keep)
            var at = i
            while at > 0, NoteMerge.isBlank(ls[at - 1]) { at -= 1 }
            ls.insert(contentsOf: moved, at: at)
            i += moved.count + keep.count + 1
        }
        return changed ? ls.joined(separator: "\n") : nil
    }

    /// Puts `lines` (already `> ` prefixed) into the comment field of the
    /// task with that text (or number), filling an empty field or adding
    /// below what is there. Without a task: under a "Comments" heading at
    /// the end of the note.
    static func addComment(to text: String, task: String?, number: Int?, lines new: [String]) -> String {
        var ls = NoteMerge.lines(text)
        let all = tasks(in: text)
        let target = task.flatMap { key in all.first { $0.text == key } }
            ?? (task == nil ? nil : number.flatMap { n in all.first { $0.number == n } })
        if let target {
            insertIntoField(&ls, taskLine: target.line, new)
            return ls.joined(separator: "\n")
        }
        let trailingEmpty = ls.last == ""
        if trailingEmpty { ls.removeLast() }
        if !ls.contains(where: { $0.trimmingCharacters(in: .whitespaces) == "Comments" }) {
            if let last = ls.last, !NoteMerge.isBlank(last) { ls.append("") }
            ls.append("Comments")
        }
        ls.append(contentsOf: new)
        if trailingEmpty { ls.append("") }
        return ls.joined(separator: "\n")
    }

    /// `[>]` back to `[ ]` for the tasks whose text is in `keys` (all of
    /// them when nil): nobody works on them any more. Nil when unchanged.
    static func clearWorking(in text: String, keys: Set<String>?) -> String? {
        var ls = NoteMerge.lines(text)
        var changed = false
        for i in ls.indices where box(of: ls[i]) == ">" {
            if let keys, let k = taskKey(ls[i]), !keys.contains(k) { continue }
            ls[i] = setBox(ls[i], " ")
            changed = true
        }
        return changed ? ls.joined(separator: "\n") : nil
    }

    /// An answer that is a comment from the share page.
    static func isWebComment(_ answer: String) -> Bool {
        answer.range(of: #"^[^\n]{1,80} \(web\): "#, options: .regularExpression) != nil
    }

    /// A line a guest wrote on the share page (26.12): `> Name (web): …`.
    static func isGuestLine(_ line: String) -> Bool {
        isComment(line) && !isAgentComment(line) && isWebComment(commentBody(line))
    }

    /// A comment from the share page as one note line: "> Name (web): text".
    /// One line whatever the guest typed (26.12): a second line read as the
    /// person's own words.
    static func webCommentLines(name: String, text: String) -> [String] {
        let body = oneLine(text)
        guard !body.isEmpty else { return [] }
        return ["> \(guestName(name)) (web): \(body)"]
    }

    /// A guest's name in a note: one line, 60 characters at most.
    static func guestName(_ name: String) -> String {
        let n = String(oneLine(name).prefix(60)).trimmingCharacters(in: .whitespaces)
        return n.isEmpty ? "Guest" : n
    }

    /// Every line break (U+2028 and the like too) a space, no control characters.
    static func oneLine(_ s: String) -> String {
        s.components(separatedBy: .newlines)
            .map { String($0.unicodeScalars.filter { !CharacterSet.controlCharacters.contains($0) }).trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }.joined(separator: " ")
    }

    /// Edits one task line (its wording or its box) and can add a line to its
    /// comment field (`comment`, e.g. why it failed); what is in the field
    /// already stays.
    static func updateTask(in text: String, number: Int?, match: String?,
                           newText: String?, done: Bool?, partial: Bool?,
                           failed: Bool? = nil, comment: String? = nil, working: Bool? = nil) -> String? {
        var ls = NoteMerge.lines(text)
        let all = tasks(in: text)
        let target: Task?
        if let number { target = all.first { $0.number == number } }
        else if let match, !match.isEmpty {
            let needle = match.lowercased()
            target = all.first { $0.text.lowercased() == needle } ?? all.first { $0.text.lowercased().contains(needle) }
        } else { target = nil }
        guard let target else { return nil }
        var line = ls[target.line]
        if let newText, let close = line.firstIndex(of: "]") {
            line = String(line[...close]) + " " + newText
        }
        if failed == true { line = setBox(line, "!") }
        else if partial == true { line = setBox(line, "~") }
        else if let done { line = setBox(line, done ? "x" : " ") }
        else if let working {
            if working { line = setBox(line, ">") }
            else if box(of: line) == ">" { line = setBox(line, " ") }
        }
        ls[target.line] = line
        if let comment {
            let body = comment.components(separatedBy: "\n").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
            if !body.isEmpty {
                // The agent's row, and under it a line for the answer (0.4.105).
                insertIntoField(&ls, taskLine: target.line, body.map { agentPrefix + $0 })
                var end = target.line + 1
                while end < ls.count, isComment(ls[end]) { end += 1 }
                if isAgentComment(ls[end - 1]) { ls.insert(emptyField, at: end) }
            }
        }
        return ls.joined(separator: "\n")
    }

    // MARK: The agent's own notes (0.4.105)
    //
    // Sources, rules, context an agent keeps for itself, fenced:
    //     %% For the agent
    //     Sources: calls on 13.11
    //     %%
    // The note draws the block in a dashed frame with its title on the line,
    // apart from the tasks and the archive. A heading an agent wrote for
    // itself before the fence existed ("ДЛЯ МЕНЯ (служебное)") counts too.

    struct ServiceBlock: Equatable {
        /// The fence or heading line: its text is the frame's title.
        var label: Int
        /// The lines inside, without blank lines at the end.
        var content: Range<Int>
        /// Every line the block spans, closing fence and blanks included.
        var span: Range<Int>
    }

    static func isServiceStart(_ line: String) -> Bool { line.hasPrefix("%%") && !isServiceEnd(line) }
    static func isServiceEnd(_ line: String) -> Bool { line.trimmingCharacters(in: .whitespaces) == "%%" }

    static func isLegacyServiceHeading(_ line: String) -> Bool {
        // Cheap checks first: every line of a 300 KB note goes through here
        // several times on each agent write (30.11).
        guard let first = line.first, !first.isWhitespace, line.utf8.count <= 240, line.count <= 60,
              !isTask(line), !isComment(line) else { return false }
        let t = line.lowercased()
        return t.contains("служебн") || t.contains("for the agent") || t.contains("agent notes")
    }

    /// The frame's title: what follows `%%`, or the heading itself.
    static func serviceTitle(_ line: String) -> String {
        let t = (isServiceStart(line) ? String(line.dropFirst(2)) : line).trimmingCharacters(in: .whitespaces)
        return t.isEmpty ? "For the agent" : t
    }

    /// Links and paths in what an agent just wrote to the person that its
    /// `%%` block does not hold yet (30.11: two docked agents gave boards and
    /// files in their replies and kept no block, the links were scattered).
    static func linksMissingFromAgentBlock(_ text: String, said: String) -> [String] {
        let found = linkPattern.matches(in: said, range: NSRange(location: 0, length: (said as NSString).length)).map {
            (said as NSString).substring(with: $0.range).trimmingCharacters(in: CharacterSet(charactersIn: ".,;:!?»)]'\"`"))
        }
        guard !found.isEmpty else { return [] }
        let ls = text.components(separatedBy: "\n")
        let kept = serviceBlocks(ls).map { ls[$0.content].joined(separator: "\n") }.joined(separator: "\n")
        var out: [String] = []
        for link in found where link.count > 3 && !kept.contains(link) && !out.contains(link) { out.append(link) }
        return out
    }

    private static let linkPattern = try! NSRegularExpression(pattern: #"(https?://[^\s<>"'`»]+|~/[^\s<>"'`»]+|/Users/[^\s<>"'`»]+)"#)

    static func serviceBlocks(_ ls: [String]) -> [ServiceBlock] {
        var out: [ServiceBlock] = []
        var i = 0
        while i < ls.count {
            let fenced = isServiceStart(ls[i])
            guard fenced || isLegacyServiceHeading(ls[i]) else { i += 1; continue }
            var j = i + 1
            if fenced {
                // A task inside means the block ended above it.
                while j < ls.count, !isServiceEnd(ls[j]), !isServiceStart(ls[j]), !isArchiveStart(ls[j]), !isTask(ls[j]) { j += 1 }
            } else {
                // Up to the next task, archive, fence or section heading.
                func headingAt(_ k: Int) -> Bool {
                    let line = ls[k].trimmingCharacters(in: .whitespaces)
                    let letters = line.unicodeScalars.filter { CharacterSet.letters.contains($0) }
                    let caps = !letters.isEmpty && line == line.uppercased()
                    let nextTask = ls[(k + 1)...].first { !NoteMerge.isBlank($0) }.map(isTask) ?? false
                    return !line.isEmpty && (caps || nextTask)
                }
                while j < ls.count, !isTask(ls[j]), !isArchiveStart(ls[j]), !isServiceStart(ls[j]), !headingAt(j) { j += 1 }
            }
            var end = j
            while end > i + 1, NoteMerge.isBlank(ls[end - 1]) { end -= 1 }
            let closed = fenced && j < ls.count && isServiceEnd(ls[j])
            out.append(ServiceBlock(label: i, content: (i + 1)..<end, span: i..<(closed ? j + 1 : j)))
            i = closed ? j + 1 : j
        }
        return out
    }

    // MARK: Confirmed answers (0.4.105)
    //
    // Return in a comment field confirms what the person wrote there. The
    // field is known by the task above it, so it keeps its tick when an
    // agent rewrites the note around it or ticks the task.

    /// Which field a comment block is: "task:<text>" of the task above it,
    /// else the line above it.
    static func fieldKey(above line: String?) -> String {
        guard let line else { return "top" }
        if let key = taskKey(line) { return "task:" + key }
        return "line:" + line.trimmingCharacters(in: .whitespaces)
    }

    /// The text of comment lines as agents get it.
    static func fieldBody(_ lines: [String]) -> String {
        lines.map(commentBody).joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
    }
}
