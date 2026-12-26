import AppKit
import SwiftTerm

// The simple view of a Claude terminal (0.4.241): what the person asked, the
// few words Claude writes between its steps and its answer, without the
// commands, code and tool output in between. Claude's own bottom stays the
// real terminal: the "✻ Doodling…" line, the input box between its two rules
// and the model and limits under it. Only the part above is drawn anew.

/// Claude's bottom on the screen.
enum ClaudeScreen {
    /// Claude shows its detailed transcript (ctrl+o, ctrl+r in older Claude):
    /// no box, every tool's output, and keys do nothing but Esc.
    /// Its line is the last Claude draws, with blank rows under it.
    static func isTranscript(_ screen: [String]) -> Bool {
        screen.lazy.map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }.reversed().prefix(3)
            .contains { $0.hasPrefix("Showing detailed transcript") }
    }

    /// Claude has quit under its last box: it says goodbye with "Resume this
    /// session with:" and the shell's prompt follows, the old box above.
    static func quitBelow(_ screen: [String], from top: Int) -> Bool {
        guard top < screen.count else { return false }
        return screen[top...].contains { $0.hasPrefix("Resume this session with") }
    }

    enum Bottom: Equatable {
        /// The input box: everything from this row down stays the terminal.
        case input(top: Int)
        /// A menu instead of the box (Claude's question or permission, or one
        /// the person opened): from `top` down it stays the terminal, as in a
        /// plain terminal (01.12: the pills Qeepl drew instead hid Claude's
        /// field for words and the descriptions of the options).
        /// `cut`: Claude cut its question to the window, `top` is its options' row.
        case menu(top: Int, claudes: Bool, cut: Bool)
        /// Not Claude's screen as we know it: the plain terminal shows.
        case none
    }

    /// The marks Claude puts before its "Doodling…" word while it works.
    static let spinners: Set<Character> = ["·", "✢", "✳", "✶", "✻", "✽", "*", "∗"]

    /// A rule of Claude's box. In a named session the upper one carries the
    /// name at its right end ("──── Metagistics ─"); a name as wide as the
    /// window leaves no rule in front of it (" Раскладка, заявись. … ─",
    /// /branch names sessions with the whole first prompt). Read only by its
    /// "──", such a box was never found and the simple view stayed off (17.12).
    static func isRule(_ row: String) -> Bool {
        let t = row.trimmingCharacters(in: .whitespaces)
        return t.hasPrefix("──") || (t.count >= 8 && t.hasSuffix(" ─"))
    }

    static func bottom(_ rows: [String]) -> Bottom {
        if let top = inputTop(rows) { return .input(top: top) }
        if let menu = AskScreen.menu(rows) { return .menu(top: menu.top, claudes: menu.claudes, cut: menu.cut) }
        if let top = panelInPlaceOfBox(rows) { return .menu(top: top, claudes: false, cut: false) }
        return .none
    }

    /// A panel Claude draws in place of its box: Esc Esc ("Rewind", the
    /// prompts to go back to, or "Nothing to rewind to yet."), "/usage" while
    /// it is idle. Its last line is Claude's keys for it ("↑/↓ to navigate ·
    /// Enter to continue · Esc to cancel"), in a named session a rule in the
    /// session's colour closes it, the name on it. The panel's upper rule, or
    /// 0 when it begins above the window. Not found, the view gave the whole
    /// window to the raw terminal (07.12).
    static func panelInPlaceOfBox(_ rows: [String]) -> Int? {
        func blank(_ i: Int) -> Bool { rows[i].trimmingCharacters(in: .whitespaces).isEmpty }
        var k = rows.count - 1
        while k >= 0, blank(k) { k -= 1 }
        if k >= 0, isRule(rows[k]) {
            k -= 1
            while k >= 0, blank(k) { k -= 1 }
        }
        guard k >= 0, let hint = panelHintRow(rows, at: k) else { return nil }
        return panelRule(rows, above: hint)
    }

    /// The row of a panel's keys line ending at row `k`: on that row, or
    /// wrapped from the row above in a narrow window, at a word ("… Esc to" /
    /// "close") or at the window's edge ("… Esc t" / "o close").
    static func panelHintRow(_ rows: [String], at k: Int) -> Int? {
        if isPanelHint(rows[k]) { return k }
        guard k > 0 else { return nil }
        let above = String(rows[k - 1].reversed().drop { $0 == " " }.reversed())
        let words = above.trimmingCharacters(in: .whitespaces) + " " + rows[k].trimmingCharacters(in: .whitespaces)
        return isPanelHint(words) || isPanelHint(above + rows[k]) ? k - 1 : nil
    }

    /// A panel's own upper rule: the last rule above its keys that starts
    /// at the window's left edge, or 0 when the panel begins above the
    /// window. Rules inside a panel are indented ("/effort" draws its
    /// slider as "──▲──" in the middle): taken for the panel's top, they
    /// left its title and the half above under the view (09.12).
    static func panelRule(_ rows: [String], above k: Int) -> Int {
        var r = k - 1
        while r >= 0 {
            if rows[r].hasPrefix("──") { return r }
            r -= 1
        }
        return 0
    }

    /// The last line of a panel of Claude's: its keys, ending in "Esc to …"
    /// ("Esc to cancel", "Esc to close", "Esc to go back"; every panel of
    /// Claude Code 2.1.340 recorded in `Fixtures/ClaudePanels`). Claude Code
    /// 2.1.346 writes them small ("esc to close"): matched with a capital
    /// only, every panel gave the whole window to the raw terminal (12.12).
    static func isPanelHint(_ row: String) -> Bool {
        let line = row.trimmingCharacters(in: .whitespaces)
        // Small, it ends the line, as Claude's keys do: agy writes "esc to
        // cancel   auto · Gemini …" under its box, and that is no panel.
        if panelHints.contains(where: { line.contains($0) || line.lowercased().hasSuffix($0.lowercased()) }) { return true }
        guard let r = line.range(of: "Esc to ", options: [.backwards, .caseInsensitive]) else { return false }
        let tail = line[r.upperBound...]
        return !tail.isEmpty && tail.count <= 12 && tail.allSatisfy { $0.isLetter || $0 == " " }
    }

    /// The prompt picked in Claude's rewind, from its confirmation ("Restore
    /// to the point before you sent this message:", the prompt under it with
    /// "│ " before each row, its age last): the prompt's first row.
    static func rewindPick(_ rows: [String]) -> String? {
        guard let head = rows.lastIndex(where: { $0.contains("to the point before you sent this message") }) else { return nil }
        for row in rows[(head + 1)...] {
            let line = row.trimmingCharacters(in: .whitespaces)
            if line.isEmpty { continue }
            guard line.hasPrefix("│") else { return nil }
            let words = line.dropFirst().trimmingCharacters(in: .whitespaces)
            if words.isEmpty || (words.hasPrefix("(") && words.hasSuffix("ago)")) { continue }
            return words
        }
        return nil
    }

    /// The row of the input box's upper rule.
    static func ruleRow(_ rows: [String]) -> Int? {
        var i = rows.count - 1
        while i > 0 {
            if isBoxLine(rows, i) { return i - 1 }
            i -= 1
        }
        return nil
    }

    /// The last row of Claude's bottom that counts where it sits: the box,
    /// the two lines under it (the status line, the mode) and a list Claude
    /// opens under the box ("/…", "@…"). Hints further down ("ctrl+y to
    /// paste deleted text", tips, "/rc") come and go: counted, they moved the
    /// whole terminal a row each time (30.11); now they go under the edge.
    static func bottomEnd(_ rows: [String]) -> Int? {
        guard let upper = ruleRow(rows), upper + 2 < rows.count,
              let lower = ((upper + 2)..<rows.count).first(where: { isRule(rows[$0]) }) else { return nil }
        var end = min(rows.count - 1, lower + 2)
        if lower + 3 < rows.count {
            for r in (lower + 3)..<rows.count {
                // The list starts at the left; "/rc" (Remote Control) stands
                // at the right edge and is a hint (30.11: taken for the list,
                // it kept every hint above it in sight).
                if isListRow(rows[r]) { end = r }
            }
        }
        return end
    }

    /// A row of the list Claude opens under its box while "/…" or "@…" is
    /// typed: from the left, a "/" or "@" name, the chosen one after "❯", a
    /// long name cut at its start to "…" ("…hog:finding-deleted-feature-flags").
    static func isListRow(_ row: String) -> Bool {
        let indent = row.prefix { $0 == " " }.count
        guard indent <= 4 else { return false }
        let line = row.trimmingCharacters(in: .whitespaces)
        return ["/", "@", "❯", "…"].contains { line.hasPrefix($0) }
    }

    /// The last row of such a list open under the box whose lower rule is
    /// `lower`, or nil with no list.
    static func listEnd(_ rows: [String], lower: Int) -> Int? {
        guard lower + 1 < rows.count, ((lower + 1)..<rows.count).contains(where: { isListRow(rows[$0]) }),
              let end = bottomEnd(rows), end > lower else { return nil }
        return end
    }

    /// "❯" right under a rule with a rule further down: the first line of
    /// Claude's box. While "/…" is typed, the "❯" of the list under the box
    /// ("❯ /model") sits right under the box's lower rule too, but nothing
    /// closes it below (29.11: the view covered the real box and its "/mo").
    /// A prompt typed as a list ("❯ 1. Да, можно…") is the box too: Claude's
    /// menus put a title or their question between their rule and the first
    /// option. Until 0.4.365 such a line counted as a menu's option, and
    /// while the person typed a numbered answer the view gave way to the raw
    /// terminal, back only once it was sent (06.12).
    /// In shell mode ("!" typed first) Claude draws "!" in place of "❯";
    /// read only as "❯", the box was not found and the window went back to
    /// the raw terminal while the person typed a command (10.12).
    static func isBoxLine(_ rows: [String], _ i: Int) -> Bool {
        guard i > 0, i < rows.count else { return false }
        let line = rows[i].trimmingCharacters(in: .whitespaces)
        guard line.hasPrefix("❯") || line.hasPrefix("!"), isRule(rows[i - 1]) else { return false }
        return rows[(i + 1)...].contains { isRule($0) }
    }

    /// The top of the input box (its upper rule), or the spinner line above
    /// it while Claude works; nil without an input box on the screen.
    static func inputTop(_ rows: [String]) -> Int? {
        var i = rows.count - 1
        while i > 0 {
            if isBoxLine(rows, i) { break }
            i -= 1
        }
        guard i > 0 else { return nil }
        // While Claude works, all from its "✻ Doodling…" line down stays the
        // terminal: tips, its todo list and the prompts the person queued
        // meanwhile (grey, "press … to send") live between it and the box.
        let top = i - 1
        var j = top - 1
        // Claude's todo list and long queued prompts sit between its spinner
        // and its box: the spinner can be far above (29.11: within 14 rows it
        // was not found, and the view covered "✻ Hashing…").
        while j >= 0, top - j <= 80 {
            if isSpinner(rows[j]) { return queuedTop(rows, above: j) }
            j -= 1
        }
        return panelTop(rows, aboveBox: top) ?? runningCommandTop(rows, aboveBox: top) ?? top
    }

    /// A "!" command the person runs stands right above Claude's box while
    /// it runs, with no spinner of Claude's: "! git push", "⎿  Running… (2s)",
    /// "(ctrl+b twice to run in background)". It stays the terminal: Claude's
    /// file has it only once it is done, and the view covered it with the
    /// conversation, so a command typed seemed lost (11.12, Kostya: "не
    /// показало в чате команды которые я вводил через !").
    static func runningCommandTop(_ rows: [String], aboveBox top: Int) -> Int? {
        var k = top - 1
        while k >= 0, top - k <= 4 {
            let line = rows[k].trimmingCharacters(in: .whitespaces)
            if line.hasPrefix("⎿"), line.contains("Running…") {
                var p = k - 1
                while p >= 0, k - p <= 30, !isCommandStart(rows[p]) { p -= 1 }
                return p >= 0 && isCommandStart(rows[p]) ? p : nil
            }
            k -= 1
        }
        return nil
    }

    /// The first row of a "!" command as Claude shows it, from the left.
    static func isCommandStart(_ row: String) -> Bool {
        row.hasPrefix("! ") && row.count > 2
    }

    /// The first row of a prompt or a "!" command waiting in Claude's queue.
    static func isQueuedStart(_ row: String) -> Bool {
        row.hasPrefix("❯") || isCommandStart(row)
    }

    /// Words of the last line of a panel Claude opens over its box ("/usage",
    /// "/status", "/model", "/config" …).
    static let panelHints = ["Esc to close", "Esc to cancel", "Esc to exit", "Esc to go back"]

    /// A panel the person opened while Claude works stands between its
    /// spinner and its box, with "Esc to close" as its last line. When it is
    /// taller than the window the spinner goes over the top edge and only the
    /// panel is above the box (03.12: "/usage" sent mid-turn, the view drew
    /// the conversation over it, and the limits were nowhere to be seen).
    /// The panel's upper rule, or 0 when the panel begins above the window.
    static func panelTop(_ rows: [String], aboveBox top: Int) -> Int? {
        var k = top - 1
        while k >= 0, rows[k].trimmingCharacters(in: .whitespaces).isEmpty, top - k <= 3 { k -= 1 }
        guard k >= 0, top - k <= 3, let hint = panelHintRow(rows, at: k) else { return nil }
        return panelRule(rows, above: hint)
    }

    /// Prompts the person sent while Claude works wait right above its
    /// spinner line: "❯ words", their continuation, "⎿  Queued · ctrl+enter
    /// to send now". They stay the terminal too (0.4.247: the simple view
    /// covered them, and a prompt seemed lost).
    static func queuedTop(_ rows: [String], above spinner: Int) -> Int {
        var top = spinner
        var k = spinner - 1
        while k >= 0 {
            while k >= 0, rows[k].trimmingCharacters(in: .whitespaces).isEmpty { k -= 1 }
            guard k >= 0 else { break }
            let line = rows[k].trimmingCharacters(in: .whitespaces)
            guard line.hasPrefix("⎿"), line.contains("Queued") else { break }
            // A "!" command waits as "! git push" (11.12: read only as "❯",
            // the view covered it and the command seemed lost).
            var p = k - 1
            while p >= 0, !isQueuedStart(rows[p]), k - p < 40 { p -= 1 }
            guard p >= 0, isQueuedStart(rows[p]) else { break }
            top = p
            k = p - 1
        }
        return top
    }

    /// The prompts waiting in Claude's queue from `top` down to its spinner
    /// line, as typed (wrapped rows joined), and that spinner's row.
    static func queued(_ rows: [String], from top: Int) -> (prompts: [String], spinner: Int)? {
        var prompts: [String] = []
        var current: String?
        var k = top
        while k < rows.count {
            let line = rows[k].trimmingCharacters(in: .whitespaces)
            if isSpinner(rows[k]) {
                if let current { prompts.append(current) }
                return prompts.isEmpty ? nil : (prompts, k)
            }
            if rows[k].hasPrefix("❯") {
                if let current { prompts.append(current) }
                current = String(line.dropFirst()).trimmingCharacters(in: .whitespaces)
            } else if isCommandStart(rows[k]) {
                if let current { prompts.append(current) }
                current = "! " + String(line.dropFirst()).trimmingCharacters(in: .whitespaces)
            } else if line.hasPrefix("⎿") {
                if let c = current { prompts.append(c) }
                current = nil
            } else if !line.isEmpty, let c = current {
                current = c + " " + line
            }
            k += 1
        }
        return nil
    }

    /// The prompt Claude is answering, as its screen shows it above the
    /// spinner ("❯ words" and their wrapped rows), the queued ones skipped:
    /// it is on the screen the moment it is sent, Claude's file has it later.
    static func sentPrompt(_ rows: [String], above spinner: Int) -> String? {
        var k = spinner - 1
        while k >= 0, spinner - k < 80 {
            if rows[k].hasPrefix("❯") {
                var text = String(rows[k].trimmingCharacters(in: .whitespaces).dropFirst()).trimmingCharacters(in: .whitespaces)
                var j = k + 1
                // A Reply typed into the box over ssh is "> quote", an empty
                // line, then the words: the screen shows the empty line too,
                // and only the quote showed until Claude's file came (11.12).
                // An empty row goes on while an indented row of the prompt
                // follows it; the quote keeps its own lines for `ReplyQuote`.
                var gap = false
                while j < spinner {
                    let line = rows[j].trimmingCharacters(in: .whitespaces)
                    if line.isEmpty {
                        let next = j + 1 < spinner ? rows[j + 1] : ""
                        let more = next.trimmingCharacters(in: .whitespaces)
                        guard text.hasPrefix(">"), next.hasPrefix(" "), !more.isEmpty, !more.hasPrefix("⎿") else { break }
                        gap = true
                        j += 1
                        continue
                    }
                    if line.hasPrefix("⎿") || rows[j].hasPrefix("❯") || !rows[j].hasPrefix(" ") { break }
                    text += gap ? "\n\n" + line : (line.hasPrefix(">") && text.hasPrefix(">") ? "\n" : " ") + line
                    gap = false
                    j += 1
                }
                let queued = j < spinner && rows[j].trimmingCharacters(in: .whitespaces).hasPrefix("⎿")
                    && rows[j].contains("Queued")
                if !queued, !text.isEmpty { return text }
            }
            k -= 1
        }
        return nil
    }

    /// "✶ Onioning… (4m 47s · ↓ 6.8k tokens)": a mark, one word, an ellipsis.
    /// Or, in its place while Claude waits on the API, "✻ Waiting for API
    /// response · will retry in 1m 32s · check your network" (30.11: not seen
    /// as the spinner, the view covered it and the prompt waiting in the
    /// queue, which came back only when Claude took it).
    static func isSpinner(_ row: String) -> Bool {
        let line = row.trimmingCharacters(in: .whitespaces)
        guard let c = line.first, spinners.contains(c) else { return false }
        let word = line.dropFirst().drop(while: { $0 == " " })
        if let end = word.firstIndex(of: "…"), word.startIndex != end {
            let head = word[..<end]
            if !head.contains(" ") { return true }
            // A few words, then the time: "✻ Compacting conversation… (3s)"
            // (01.12: covered, the window looked idle while Claude compacted).
            if head.split(separator: " ").count <= 3, word[word.index(after: end)...].hasPrefix(" (") { return true }
        }
        return apiWaits.contains { word.contains($0) }
    }

    /// Claude is compacting the conversation: its working line says so, or,
    /// while that request waits for the API, the line under it ("⎿
    /// Compacting at auto window (400k tokens) · /autocompact to configure").
    static func isCompacting(_ rows: [String]) -> Bool {
        guard let rule = ruleRow(rows) else { return false }
        var j = rule - 1
        while j >= 0, rule - j <= 80 {
            if isSpinner(rows[j]) {
                return rows[j].contains("Compacting") || rows[(j + 1)..<rule].contains {
                    let line = $0.trimmingCharacters(in: .whitespaces)
                    return line.hasPrefix("⎿") && line.contains("Compacting at ")
                }
            }
            j -= 1
        }
        return false
    }

    /// Claude's line says a request got nothing back yet: it waits for the
    /// API by its own words, or compacts for `patience` seconds without a
    /// token (one that goes on counts them: "(4s · ↓ 313 tokens)").
    static func unanswered(_ rows: [String]) -> Bool {
        guard let rule = ruleRow(rows) else { return false }
        for j in stride(from: rule - 1, through: max(0, rule - 80), by: -1) where isSpinner(rows[j]) {
            let line = rows[j]
            if apiWaits.contains(where: { line.contains($0) }) { return true }
            guard line.contains("Compacting"), !line.contains("token") else { return false }
            return (seconds(in: line) ?? 0) >= patience
        }
        return false
    }
    static let patience = 20

    /// "(16s" and "(1m 23s" of Claude's line.
    static func seconds(in line: String) -> Int? {
        guard let open = line.range(of: " (") else { return nil }
        var total: Int?
        for word in line[open.upperBound...].prefix(while: { $0 != "·" && $0 != ")" }).split(separator: " ") {
            guard let unit = word.last, let n = Int(word.dropLast()), let k = ["s": 1, "m": 60, "h": 3600][String(unit)] else { break }
            total = (total ?? 0) + n * k
        }
        return total
    }

    /// The command Claude is on: the last "❯ /…" over its line.
    static func lastCommand(_ rows: [String]) -> String? {
        guard let rule = ruleRow(rows), let row = rows[..<rule].last(where: { $0.hasPrefix("❯ ") }) else { return nil }
        let words = row.dropFirst(2).trimmingCharacters(in: .whitespaces)
        return words.hasPrefix("/") ? words.components(separatedBy: " ").first : nil
    }

    /// Claude Code 2.1.33x's lines in the spinner's place while a request
    /// waits or is tried again.
    static let apiWaits = ["Waiting for API response", " · will retry in ", " · next try in ", "No response from the API"]
}

extension ClaudeScreen {
    /// The colour of Claude's input box as its output draws it: two rules of
    /// one colour with ❯ between them (the box the person chose a colour for
    /// with /color). nil when this output holds no whole box; `.some(nil)`
    /// when the box is in the terminal's plain colour.
    static func inputRuleColor(in data: Data) -> NSColor?? {
        let bytes = [UInt8](data)
        let rule: [UInt8] = [0xE2, 0x94, 0x80]
        let prompt: [UInt8] = [0xE2, 0x9D, 0xAF]
        guard bytes.count >= 12 else { return nil }
        func at(_ i: Int, _ seq: [UInt8]) -> Bool {
            i >= 0 && i + seq.count <= bytes.count && bytes[i..<i + seq.count].elementsEqual(seq)
        }
        // Where each run of ─ starts and the colour set right before it.
        var runs: [(pos: Int, color: NSColor?)] = []
        var i = 0
        while i + 6 <= bytes.count {
            if at(i, rule), at(i + 3, rule), !at(i - 3, rule) {
                runs.append((i, sgrColor(bytes, before: i)))
                i += 6
            } else {
                i += 1
            }
        }
        guard runs.count >= 2 else { return nil }
        for k in stride(from: runs.count - 1, to: 0, by: -1) {
            let a = runs[k - 1], b = runs[k]
            guard b.pos - a.pos < 8000, a.color == b.color else { continue }
            var j = a.pos
            while j < b.pos { if at(j, prompt) { return .some(a.color) }; j += 1 }
        }
        return nil
    }

    /// The foreground colour of the SGR sequence that ends right at `end`.
    private static func sgrColor(_ bytes: [UInt8], before end: Int) -> NSColor? {
        guard end > 2, bytes[end - 1] == UInt8(ascii: "m") else { return nil }
        var s = end - 2
        while s > max(0, end - 48), !(bytes[s] == 0x1B && bytes[s + 1] == UInt8(ascii: "[")) { s -= 1 }
        guard bytes[s] == 0x1B else { return nil }
        let params = String(decoding: bytes[(s + 2)..<(end - 1)], as: UTF8.self).split(separator: ";").map { Int($0) ?? 0 }
        var color: NSColor?
        var p = 0
        while p < params.count {
            switch params[p] {
            case 38 where p + 4 < params.count && params[p + 1] == 2:
                color = NSColor(srgbRed: CGFloat(params[p + 2]) / 255, green: CGFloat(params[p + 3]) / 255, // color: data
                                blue: CGFloat(params[p + 4]) / 255, alpha: 1)
                p += 4
            case 38 where p + 2 < params.count && params[p + 1] == 5:
                color = xterm(params[p + 2])
                p += 2
            case 30...37: color = xterm(params[p] - 30)
            case 90...97: color = xterm(params[p] - 90 + 8)
            case 0, 39: color = nil
            default: break
            }
            p += 1
        }
        return color
    }

    private static func xterm(_ n: Int) -> NSColor {
        let basic: [UInt32] = [0x000000, 0xCD3131, 0x0DBC79, 0xE5E510, 0x2472C8, 0xBC3FBC, 0x11A8CD, 0xE5E5E5,
                               0x666666, 0xF14C4C, 0x23D18B, 0xF5F543, 0x3B8EEA, 0xD670D6, 0x29B8DB, 0xFFFFFF]
        if n < 16 { return NSColor(hex: basic[max(0, n)]) } // color: data
        if n >= 232 { let g = CGFloat(8 + 10 * (min(n, 255) - 232)) / 255; return NSColor(srgbRed: g, green: g, blue: g, alpha: 1) } // color: data
        let i = n - 16, steps: [CGFloat] = [0, 95, 135, 175, 215, 255]
        return NSColor(srgbRed: steps[i / 36] / 255, green: steps[(i / 6) % 6] / 255, blue: steps[i % 6] / 255, alpha: 1) // color: data
    }
}

/// One exchange: the person's prompt, Claude's words between its steps and,
/// once the turn is over, its answer (the last words it wrote).
struct SimpleTurn: Equatable {
    var prompt: String
    var notes: [String] = []
    /// The notes Claude stopped on (by index): said to the person, never
    /// folded into steps (01.12: "Да, для Cromwell Wilkes мы делаем инвойс…"
    /// was folded because one more message came after it).
    var said: Set<Int> = []
    var answer: String?
    /// When the prompt was sent, from Claude's file (the tick's time).
    var at: Date?
    /// When Claude last wrote in this turn: "✻ Done in … · 6:14 AM".
    var doneAt: Date?
    /// Sent while Claude works: waiting in its queue, read off the screen.
    var queued = false
    /// Queued while Claude compacts the conversation: it goes after that,
    /// and "send now" does nothing until then.
    var afterCompact = false
    /// Pictures pasted with the prompt (keys in SimpleImages).
    var images: [String] = []
    /// Stopped with Esc: "Interrupted" in place of "Done in".
    var interrupted = false
    /// Ended by Claude's question, answered in the next turn: "Asked" in
    /// place of "Done in".
    var asked = false
    /// Claude works on it and no line of its own says so on the screen: the
    /// view writes "Working…" under it.
    var working = false
    /// The program is starting again (a thaw, a restore): "Starting Claude…"
    /// under the conversation while it prints the old one before its box.
    var starting: String?
    /// Claude shows its detailed transcript: the view stays over it and says
    /// how to go back.
    var transcript = false
    /// The conversation is still being read from its file: "Reading the
    /// conversation…" until it is here.
    var reading = false
    /// Return was pressed and the words still stand in Claude's box: it runs
    /// its hooks before it takes them, seconds on a busy Mac. "Sending…".
    var sending = false
    /// A command Claude Code ran by itself ("/context", "! ls") and what it
    /// printed: no Claude in it, no "Done in".
    var local = false
    /// Nothing came after the prompt yet: Claude has not begun on it, or
    /// gave it back to the box (Esc before it began writes nothing more).
    var untouched = false
    /// The notes that are Claude's tool calls, in a few words ("Run the
    /// tests", "Edit SimpleView.swift"): each call is a step of its own, the
    /// latest one is what Claude does right now.
    var tools: Set<Int> = []
    /// Claude's words the prompt replies to: drawn over the prompt's words
    /// as the reply bar over Claude's box showed them.
    var quote: String?
    /// Claude Code's own lines among the notes (by index), with their mark:
    /// "⏺ Background command … completed", "∷ Stop hook reported a problem" (12.12).
    var events: [Int: String] = [:]
    /// A turn opened by Claude Code's own line, not a prompt (a background
    /// command that finished, "∷ Conversation compacted"): its mark; the
    /// line is `prompt`.
    var event: String?

    /// Claude's agents at work now (`SubagentLog`), on the latest turn only:
    /// listed under it, as Claude Code lists them under its box (12.12).
    var agents: [SubagentLog.Agent] = []

    /// The note is Claude's words, not a tool call nor Claude Code's line.
    func isWords(_ i: Int) -> Bool { !tools.contains(i) && events[i] == nil }

    /// A tool call's step; one that starts an agent is a line in sight,
    /// "⏺ Agent "Check the logs" started", as Claude Code shows it (12.12:
    /// it was one of the folded steps and nothing told an agent went off).
    mutating func addStep(_ doing: String, agent: Bool, workflow: Bool = false) {
        if workflow {
            notes.append(L("Workflow \"%@\" started", doing))
            events[notes.count - 1] = ClaudeEvents.task
        } else if agent {
            notes.append(L("Agent \"%@\" started", doing))
            events[notes.count - 1] = ClaudeEvents.task
        } else {
            notes.append(doing)
            tools.insert(notes.count - 1)
        }
    }
}

/// Reply on the simple view (0.4.419): the words quoted wait over Claude's
/// box and go to Claude with the prompt through Qeepl's UserPromptSubmit hook
/// (`qeeplctl link-context`), not typed into the box. Claude's file keeps
/// them as the hook's record right after the prompt, where the simple view
/// finds them again.
enum ReplyQuote {
    static let mark = "Qeepl reply: the person's message answers these words of yours"
    static let markBytes = Array(mark.utf8)
    /// Longer quotes are cut: the hook's text has to stay small.
    static let limit = 6000

    /// Whether the quote belongs to this prompt. Claude runs the same hook
    /// for its own notices and for what other agents type, so the words that
    /// stood in the box at Return have to be in the prompt. The box can lag
    /// behind the keys (or show a paste as "[Pasted text #1]"): with nothing
    /// to compare, a moment ago is enough, unless the prompt is no person's.
    static func belongs(typed: String, prompt: String?, age: TimeInterval) -> Bool {
        guard let prompt else { return age < 60 }
        var parts: [String] = []
        var rest = typed[...]
        while let tag = rest.range(of: #"\[(Image|Pasted text|\.\.\.Truncated)[^\]]*\]"#, options: .regularExpression) {
            parts.append(String(rest[..<tag.lowerBound]))
            rest = rest[tag.upperBound...]
        }
        parts.append(String(rest))
        let letters = parts.map { String(CleanCopy.skeleton(Array($0)).chars) }.filter { !$0.isEmpty }
        guard !letters.isEmpty else {
            let start = prompt.trimmingCharacters(in: .whitespacesAndNewlines)
            let notice = (start.hasPrefix("<") && !start.hasPrefix("<pasted_content")) || start.hasPrefix("[from ")
            return age < 60 && !notice
        }
        var said = String(CleanCopy.skeleton(Array(prompt)).chars)[...]
        for part in letters {
            guard let at = said.range(of: part) else { return false }
            said = said[at.upperBound...]
        }
        return true
    }

    static func context(_ words: String) -> String {
        var quoted = words.trimmingCharacters(in: .whitespacesAndNewlines)
        if quoted.count > limit { quoted = String(quoted.prefix(limit)) + "…" }
        let lines = quoted.components(separatedBy: .newlines).map { $0.isEmpty ? ">" : "> " + $0 }
        return mark + ", which they quoted:\n" + lines.joined(separator: "\n")
    }

    /// The quoted words in a hook's text, nil without them.
    static func words(in context: String) -> String? {
        guard let at = context.range(of: mark) else { return nil }
        var out: [String] = []
        for line in context[at.upperBound...].components(separatedBy: "\n").dropFirst() {
            guard line.hasPrefix(">") else { break }
            out.append(line.hasPrefix("> ") ? String(line.dropFirst(2)) : String(line.dropFirst()))
        }
        let words = out.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
        return words.isEmpty ? nil : words
    }

    /// The quoted words in a record of Claude's file.
    static func fromRecord<S: Sequence>(_ line: S) -> String? where S.Element == UInt8 {
        guard let obj = try? JSONSerialization.jsonObject(with: Data(line)) as? [String: Any],
              obj["isSidechain"] as? Bool != true,
              let attachment = obj["attachment"] as? [String: Any],
              attachment["hookEvent"] as? String == "UserPromptSubmit" else { return nil }
        let parts = attachment["content"] as? [String] ?? (attachment["content"] as? String).map { [$0] } ?? []
        return parts.lazy.compactMap(words(in:)).first
    }

    /// "> " lines at the start of a prompt, as Reply typed them into Claude's
    /// box before (and still does for Codex and a Claude without Qeepl's
    /// hooks): the quote and the words under it.
    static func leading(_ prompt: String) -> (quote: String, words: String)? {
        let lines = prompt.components(separatedBy: "\n")
        let n = lines.prefix { $0.hasPrefix(">") }.count
        guard n > 0 else { return nil }
        let quote = lines.prefix(n).map { $0.hasPrefix("> ") ? String($0.dropFirst(2)) : String($0.dropFirst()) }
            .joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
        let words = lines.dropFirst(n).joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
        guard !quote.isEmpty, !words.isEmpty else { return nil }
        return (quote, words)
    }
}

enum SimpleTranscript {
    /// What Claude Code writes as the person's line when Esc stops a turn
    /// ("[Request interrupted by user]", "… for tool use"); Codex's
    /// `turn_aborted` is read as the same line.
    static let interruptMark = "[Request interrupted"
    private static let pasteMarks = try! NSRegularExpression(pattern: #"</?pasted_content[^>]*>\n?"#)

    /// Hook context Claude Code folds into a prompt is not what the person typed,
    /// nor are the markers around a paste.
    static func clean(_ text: String) -> String {
        var t = pasteMarks.stringByReplacingMatches(in: text, range: NSRange(location: 0, length: (text as NSString).length), withTemplate: "")
        while let open = t.range(of: "<system-reminder>"),
              let close = t.range(of: "</system-reminder>", range: open.upperBound..<t.endIndex) {
            t.removeSubrange(open.lowerBound..<close.upperBound)
        }
        return t.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// The conversation as turns, oldest first. A turn still in work has no
    /// answer yet: all its words are notes.
    static func turns(_ messages: [ClaudeTranscript.Message], working: Bool, keep: Int = 12) -> [SimpleTurn] {
        let messages = activeBranch(messages)
        var out: [SimpleTurn] = []
        // With Claude's end-of-turn records a turn is finished only by one:
        // the agent's state flickers while it works, and "✻ Done in" came and
        // went, shaking the whole view (29.11).
        let marked = messages.contains(where: \.end)
        let prompted = messages.contains { $0.user && !$0.text.hasPrefix(Self.interruptMark) }
        var ended = Set<Int>()
        // The open turn's notes since Claude's last tool call: said to the
        // person if Claude stops on them, steps once a tool follows.
        var sinceTool: [Int] = []
        // Commands the person ran while Claude works go after its turn: its
        // words keep coming into that turn meanwhile.
        var held: [SimpleTurn] = []
        // The turn of the latest prompt, while nothing came after it. Esc
        // before Claude begins puts the prompt back into the box and writes
        // nothing (03.12: "У Димы не открывается Qeepl" hung there as if
        // Claude were on it).
        var quiet: Int?
        // A command put back among older turns, waiting for what it printed.
        var placed: Int?
        func flushHeld() {
            for turn in held {
                out.append(turn)
                ended.insert(out.count - 1)
            }
            held = []
        }
        for m in messages {
            if let quote = m.quote, m.text.isEmpty {
                if let last = out.indices.last, !out[last].local { out[last].quote = quote }
                continue
            }
            // Claude Code's own line (12.12): inside the turn it came in, or
            // between turns on its own. One that wakes Claude (a background
            // command finished) opens the turn of what Claude says next.
            if let glyph = m.event {
                quiet = nil
                placed = nil
                if let last = out.indices.last, !ended.contains(last), !out[last].local {
                    out[last].notes.append(m.text)
                    out[last].events[out[last].notes.count - 1] = glyph
                } else {
                    flushHeld()
                    var turn = SimpleTurn(prompt: m.text, at: m.at)
                    turn.event = glyph
                    if !m.wakes {
                        turn.answer = ""
                        turn.doneAt = m.at
                    }
                    out.append(turn)
                    if !m.wakes { ended.insert(out.count - 1) }
                }
                continue
            }
            if m.local {
                if m.user {
                    var turn = SimpleTurn(prompt: m.text, at: m.at)
                    turn.local = true
                    turn.doneAt = m.at
                    placed = nil
                    // Claude writes a command typed while it works only when
                    // that work stops, even an hour later, with the time it was
                    // typed: it goes back after the turn it was typed in, not
                    // over the latest one (10.12: /color typed at 9:42 came out
                    // at 10:31, under everything since).
                    var at = out.count
                    if let t = m.at {
                        while at > 0, let began = out[at - 1].at, began > t { at -= 1 }
                    }
                    if at < out.count {
                        out.insert(turn, at: at)
                        ended = Set(ended.map { $0 >= at ? $0 + 1 : $0 })
                        ended.insert(at)
                        if let q = quiet, q >= at { quiet = q + 1 }
                        placed = at
                    } else if let last = out.indices.last, !ended.contains(last), !out[last].local { held.append(turn) }
                    else {
                        out.append(turn)
                        ended.insert(out.count - 1)
                    }
                } else if let k = placed, out.indices.contains(k), out[k].local, out[k].answer == nil {
                    out[k].answer = m.text
                    out[k].doneAt = m.at
                    placed = nil
                } else if let k = held.lastIndex(where: { $0.answer == nil }) {
                    held[k].answer = m.text
                    held[k].doneAt = m.at
                } else if let k = out.indices.last, out[k].answer == nil,
                          out[k].local || out[k].prompt.hasPrefix("/") || out[k].prompt.hasPrefix("! ") {
                    // An older Claude Code wrote the command as the person's
                    // line, then what it printed.
                    out[k].answer = m.text
                    out[k].local = true
                    out[k].doneAt = m.at
                    ended.insert(k)
                }
                continue
            }
            let untaken = quiet
            quiet = nil
            placed = nil
            if let mark = m.mark, m.text.isEmpty {
                if mark == .stop, let last = out.indices.last, !ended.contains(last) { out[last].said.formUnion(sinceTool) }
                // Every tool call is a step of its own (07.12: the latest one
                // stood under Claude's words and the next one took its place,
                // and what Claude did in a turn could not be looked back at).
                if mark == .tool, let doing = m.doing, let last = out.indices.last, !ended.contains(last), !out[last].local {
                    out[last].addStep(doing, agent: m.agentCall, workflow: m.workflowCall)
                }
                sinceTool = []
                continue
            }
            if m.end {
                sinceTool = []
                if !out.isEmpty {
                    ended.insert(out.count - 1)
                    if let at = m.at { out[out.count - 1].doneAt = at }
                    // A turn without a prompt began before its first words:
                    // Claude says how long it took.
                    if out[out.count - 1].prompt.isEmpty, let at = m.at, let took = m.took { out[out.count - 1].at = at.addingTimeInterval(-took) }
                }
                flushHeld()
                continue
            }
            let text = clean(m.text)
            guard !text.isEmpty else { continue }
            if m.user {
                // Esc (30.11): the turn ends here, its words stay steps, and
                // it says it was stopped; the block simply vanished before.
                if text.hasPrefix(Self.interruptMark) {
                    if let last = out.indices.last, !ended.contains(last) {
                        ended.insert(last)
                        out[last].interrupted = true
                        if out[last].answer == nil { out[last].answer = "" }
                        if let at = m.at { out[last].doneAt = at }
                    }
                    flushHeld()
                    continue
                }
                // The person answered Claude's question (01.12): the turn so
                // far ends with Claude's words before it, which say what it
                // asks about (folded into its steps they were gone), and the
                // answer is the prompt of what follows.
                if m.answers, let last = out.indices.last, !ended.contains(last) {
                    ended.insert(last)
                    out[last].asked = true
                    if let at = m.at { out[last].doneAt = at }
                }
                sinceTool = []
                flushHeld()
                // A prompt nothing came after, and the next one already: Esc
                // gave it back to the box, or "send now" cut it, and neither
                // writes a word. Sent again as it was, it is one prompt;
                // otherwise it was stopped.
                if !m.answers, let q = untaken, q == out.count - 1, !ended.contains(q), !out[q].local, out[q].notes.isEmpty, out[q].answer == nil {
                    if out[q].prompt == text {
                        out.removeLast()
                    } else {
                        ended.insert(q)
                        out[q].interrupted = true
                        out[q].answer = ""
                        out[q].doneAt = m.at
                    }
                }
                out.append(SimpleTurn(prompt: text, at: m.at, images: m.images))
                if !m.answers { quiet = out.count - 1 }
                continue
            } else {
                // Claude went on by itself after its turn ended (a background
                // task finished, a hook woke it): that is a turn of its own,
                // without a prompt, or its words took the place of the answer.
                // Words before the first prompt are the tail of an older turn,
                // left out; but with no prompt at all, the whole window is one
                // turn that began further back than the file is read (30.11:
                // Codex worked an hour with screenshots, 72 MB after its
                // prompt, and the view dropped everything for the bare terminal).
                if out.isEmpty, prompted { continue }
                if out.isEmpty || ended.contains(out.count - 1) { out.append(SimpleTurn(prompt: "", at: m.at)) }
                out[out.count - 1].notes.append(text)
                out[out.count - 1].doneAt = m.at
                let words = out[out.count - 1].notes.count - 1
                // Claude's question (01.12) is said to the person, and so are
                // its words since its last tool: what the question is about.
                if m.question {
                    out[out.count - 1].said.formUnion(sinceTool + [words])
                    sinceTool = []
                }
                // Words with a tool call in the same record are a step, and the call another.
                else if m.mark == .tool {
                    sinceTool = []
                    if let doing = m.doing { out[out.count - 1].addStep(doing, agent: m.agentCall, workflow: m.workflowCall) }
                } else { sinceTool.append(words) }
            }
        }
        if let q = quiet, q == out.count - 1, !ended.contains(q) { out[q].untouched = true }
        let open = out.lastIndex { !$0.local } ?? -1
        flushHeld()
        for k in out.indices where !out[k].local && (marked ? ended.contains(k) : (k < open || !working)) {
            // The answer is Claude's last words, even with a tool call after them.
            if out[k].answer == nil, let w = out[k].notes.indices.last(where: { out[k].isWords($0) }) {
                out[k].answer = out[k].notes.remove(at: w)
                out[k].said = Set(out[k].said.compactMap { $0 == w ? nil : ($0 > w ? $0 - 1 : $0) })
                out[k].tools = Set(out[k].tools.map { $0 > w ? $0 - 1 : $0 })
                out[k].events = Dictionary(uniqueKeysWithValues: out[k].events.compactMap { $0.key == w ? nil : ($0.key > w ? $0.key - 1 : $0.key, $0.value) })
            }
            // Ended without a word (30.11: Codex told "no need to answer"
            // wrote an empty answer): its Done line still says it was taken
            // and finished, not a prompt hanging there unanswered.
            else if out[k].answer == nil, marked, !out[k].prompt.isEmpty { out[k].answer = "" }
        }
        return Array(out.suffix(keep))
    }
}

extension SimpleTranscript {
    /// Claude's rewind (Esc Esc, "Restore conversation") writes nothing at the
    /// time. The next prompt goes on from where the restored one began, the
    /// same record its parentUuid names, and all from that earlier prompt on
    /// is out of Claude's conversation (07.12: rewound turns stayed in the
    /// simple view). A prompt Claude never began on is left to `turns` (03.12:
    /// taken back into the box and sent again, or stopped).
    static func activeBranch(_ messages: [ClaudeTranscript.Message]) -> [ClaudeTranscript.Message] {
        guard messages.contains(where: { $0.parent != nil }) else { return messages }
        var prompts: [String: Int] = [:]
        var out: [ClaudeTranscript.Message] = []
        out.reserveCapacity(messages.count)
        for m in messages {
            if m.user, !m.local, !m.answers, let parent = m.parent {
                if let q = prompts[parent], q < out.count, out[(q + 1)...].contains(where: { !$0.user }) {
                    out.removeSubrange(q...)
                    prompts = prompts.filter { $0.value < q }
                }
                prompts[parent] = out.count
            }
            out.append(m)
        }
        return out
    }

    /// The last turns' messages: what a mirror on the other Mac needs (0.4.245).
    static func recent(_ messages: [ClaudeTranscript.Message], turns keep: Int = 12) -> [ClaudeTranscript.Message] {
        var users = 0
        for i in stride(from: messages.count - 1, through: 0, by: -1) where messages[i].user {
            users += 1
            if users == keep { return Array(messages[i...]) }
        }
        return messages
    }

    static func encode(_ messages: [ClaudeTranscript.Message]) -> [[String: Any]] {
        messages.map { m in
            var d: [String: Any] = ["u": m.user, "t": m.text]
            if let at = m.at { d["at"] = at.timeIntervalSince1970 }
            if m.end { d["e"] = true }
            if let took = m.took { d["d"] = took }
            if !m.images.isEmpty { d["i"] = m.images }
            if m.answers { d["q"] = true }
            if m.question { d["k"] = true }
            if let mark = m.mark { d["m"] = mark.rawValue }
            if let doing = m.doing { d["w"] = doing }
            if m.agentCall { d["ag"] = true }
            if m.workflowCall { d["wf"] = true }
            if m.local { d["l"] = true }
            if let parent = m.parent { d["p"] = parent }
            if let quote = m.quote { d["r"] = quote }
            if let event = m.event { d["v"] = event }
            if m.wakes { d["wk"] = true }
            return d
        }
    }

    static func decode(_ list: Any?) -> [ClaudeTranscript.Message] {
        (list as? [[String: Any]] ?? []).compactMap { d in
            guard let text = d["t"] as? String else { return nil }
            var m = ClaudeTranscript.Message(user: d["u"] as? Bool ?? false, text: text,
                                             at: (d["at"] as? Double).map { Date(timeIntervalSince1970: $0) },
                                             end: d["e"] as? Bool ?? false, images: d["i"] as? [String] ?? [])
            m.took = d["d"] as? Double
            m.answers = d["q"] as? Bool ?? false
            m.question = d["k"] as? Bool ?? false
            m.mark = (d["m"] as? String).flatMap(ClaudeTranscript.Message.Mark.init(rawValue:))
            m.doing = d["w"] as? String
            m.agentCall = d["ag"] as? Bool ?? false
            m.workflowCall = d["wf"] as? Bool ?? false
            m.local = d["l"] as? Bool ?? false
            m.parent = d["p"] as? String
            m.quote = d["r"] as? String
            m.event = d["v"] as? String
            m.wakes = d["wk"] as? Bool ?? false
            return m
        }
    }
}

/// Claude's file read as it grows: only the new lines, the whole tail again
/// only when the file changes or shrinks.
final class TranscriptFollower {
    private(set) var messages: [ClaudeTranscript.Message] = [] { didSet { revision += 1 } }
    /// Grows with every change of `messages`: the turns built from them are
    /// kept until it does.
    private(set) var revision = 0
    /// Prompts waiting in Claude's queue, whole, from its "queue-operation"
    /// records (the screen cuts a long one to "… +3 lines").
    private(set) var queued: [String] = []
    private static let queueMark = Array("\"queue-operation\"".utf8)

    private static func applyQueue(_ bytes: ArraySlice<UInt8>, to queued: inout [String]) {
        for line in bytes.split(separator: 0x0A, omittingEmptySubsequences: true) where Self.contains(line, Self.queueMark) {
            guard let obj = try? JSONSerialization.jsonObject(with: Data(line)) as? [String: Any],
                  let op = obj["operation"] as? String, let content = obj["content"] as? String else { continue }
            if op == "enqueue" {
                if !content.hasPrefix("<") { queued.append(content) }
            } else if let i = queued.firstIndex(of: content) {
                queued.remove(at: i)
            }
        }
        if queued.count > 20 { queued.removeFirst(queued.count - 20) }
    }
    private var path: String?
    private var offset: UInt64 = 0
    private var rest = Data()
    /// Back from the end until this many prompts are found (0.4.247: a long
    /// session with screenshots had none in its last 3 MB, 355 MB in all, and
    /// the simple view stayed away), within `maxBack` bytes.
    static let wantPrompts = 13
    static let maxBack: UInt64 = 48_000_000
    static let chunk: UInt64 = 4_000_000

    /// Two at a time: thirty windows coming back at once would take every core.
    private static let readers: OperationQueue = {
        let q = OperationQueue()
        q.name = "qeepl.conversations"
        q.maxConcurrentOperationCount = 2
        q.qualityOfService = .userInitiated
        return q
    }()
    /// A file up to this size is read on the spot (tests move it).
    static var readAtOnce: UInt64 = 1_000_000
    private var reading: (path: String, id: Int)?
    private var readings = 0
    /// The end of the file is on its way from another thread: `messages` are
    /// still what they were before.
    var isReading: Bool { reading != nil }

    /// As `follow`, with the long first read of a file off the main thread.
    /// Finding thirteen prompts takes up to 48 MB of it: read where the canvas
    /// is drawn, the windows of a starting Qeepl held the Air for half a
    /// minute (14.12). False while the file is being read; `ready` comes on
    /// the main thread after it. A window in sight goes `first`.
    func follow(_ path: String, first: Bool, ready: @escaping () -> Void) -> Bool {
        if reading?.path == path { return false }
        reading = nil
        guard let size = Self.size(of: path) else { return true }
        guard path != self.path || size < offset, size > Self.readAtOnce else { follow(path); return true }
        readings += 1
        let id = readings
        reading = (path, id)
        let work = BlockOperation { [weak self] in
            let tail = Self.readTail(path, size: size)
            DispatchQueue.main.async {
                // Another file since: this one is nobody's any more.
                guard let self, self.reading?.id == id else { return }
                self.reading = nil
                self.take(tail, of: path)
                ready()
            }
        }
        if first { work.queuePriority = .high }
        Self.readers.addOperation(work)
        return false
    }

    private static func size(of path: String) -> UInt64? {
        ((try? FileManager.default.attributesOfItem(atPath: path))?[.size] as? NSNumber)?.uint64Value
    }

    /// True when new messages came in.
    @discardableResult
    func follow(_ path: String) -> Bool {
        guard let size = Self.size(of: path) else { return false }
        if path != self.path || size < offset {
            take(Self.readTail(path, size: size), of: path)
            return true
        }
        guard size > offset, let h = FileHandle(forReadingAtPath: path) else { return false }
        defer { try? h.close() }
        do { try h.seek(toOffset: offset) } catch { return false }
        guard let data = try? h.read(upToCount: Int(size - offset)), !data.isEmpty else { return false }
        offset += UInt64(data.count)
        let chunk = [UInt8](rest + data)
        guard let newline = chunk.lastIndex(of: 0x0A) else { rest = Data(chunk); return false }
        rest = Data(chunk[(newline + 1)...])
        let found = Self.parse(chunk[..<newline], agy: AgySessions.isTranscript(path))
        Self.applyQueue(chunk[..<newline], to: &queued)
        messages += found
        if messages.count > 4000 { messages.removeFirst(messages.count - 3000) }
        return !found.isEmpty
    }

    private struct Tail {
        var messages: [ClaudeTranscript.Message] = []
        var queued: [String] = []
        /// Read up to here: the end of the last whole line.
        var offset: UInt64
    }

    private func take(_ tail: Tail, of path: String) {
        self.path = path
        rest = Data()
        offset = tail.offset
        queued = tail.queued
        messages = tail.messages
    }

    /// The last prompts and answers, read back from the end in chunks. On any thread.
    private static func readTail(_ path: String, size: UInt64) -> Tail {
        var tail = Tail(offset: size)
        guard let h = FileHandle(forReadingAtPath: path) else { return tail }
        defer { try? h.close() }
        let agy = AgySessions.isTranscript(path)
        var chunks: [[ClaudeTranscript.Message]] = []
        var prompts = 0
        var upper = size
        var carry: [UInt8] = []
        var ended = false
        var newest = true
        while upper > 0, prompts < wantPrompts, size - upper < maxBack {
            let lower = upper > chunk ? upper - chunk : 0
            do { try h.seek(toOffset: lower) } catch { break }
            guard let read = try? h.read(upToCount: Int(upper - lower)) else { break }
            var bytes = [UInt8](read) + carry
            if !ended {
                // Only whole lines; the one still being written comes with
                // follow(), from its start, however long it is.
                if let nl = bytes.lastIndex(of: 0x0A) {
                    tail.offset = lower + UInt64(nl + 1)
                    bytes = Array(bytes[...nl])
                    ended = true
                } else if lower > 0 {
                    carry = []
                    upper = lower
                    continue
                } else {
                    tail.offset = 0
                    break
                }
            }
            // The first line may start before this chunk: it is finished by
            // the next one. A line longer than the chunk (a prompt with a
            // screenshot) goes back whole until its start (26.12: one over
            // 8 MB was lost).
            if lower > 0 {
                guard let nl = bytes.firstIndex(of: 0x0A) else {
                    carry = bytes
                    upper = lower
                    continue
                }
                carry = Array(bytes[..<nl])
                bytes = Array(bytes[(nl + 1)...])
            } else {
                carry = []
            }
            // Pictures decoded on the way go with each chunk.
            let found = autoreleasepool { parse(bytes[...], agy: agy) }
            // The queue is recent: the newest chunk holds what still waits.
            if newest { applyQueue(bytes[...], to: &tail.queued) }
            newest = false
            chunks.append(found)
            prompts += found.filter(\.user).count
            upper = lower
        }
        tail.messages = chunks.reversed().flatMap { $0 }
        return tail
    }

    /// Lines of the file as messages; a tool's result (often a screenshot,
    /// a megabyte of base64) is skipped without parsing.
    private static let turnEnd = Array("\"turn_duration\"".utf8)
    private static let stopMark = Array("\"subtype\":\"stop_hook_summary\"".utf8)
    private static let assistantMark = Array("\"role\":\"assistant\"".utf8)
    private static let sidechain = Array("\"isSidechain\":true".utf8)
    private static let toolUse = Array("\"type\":\"tool_use\"".utf8)
    private static let textPart = Array("\"type\":\"text\"".utf8)
    private static let thinkingPart = Array("\"type\":\"thinking\"".utf8)
    private static let askTool = Array("\"name\":\"AskUserQuestion\"".utf8)

    /// Claude writes the hook's record with its kind near the start, as
    /// `{"parentUuid":…,"attachment":{"type":"hook_additional_context",…`.
    private static let attachmentMark = Array("\"hook_additional_context\"".utf8)
    private static let codexEvent = Array("\"type\":\"event_msg\"".utf8)
    private static let apiRequest = Array("{\"type\":\"api-request".utf8)
    private static let codexItem = Array("\"type\":\"response_item\"".utf8)

    static func parse(_ bytes: ArraySlice<UInt8>, agy: Bool = false) -> [ClaudeTranscript.Message] {
        // agy's file (0.4.372): a step per line. Its tool results can be long
        // (a whole web page): only its prompts and the model's steps are parsed.
        if agy {
            let wanted = [Array("\"USER_INPUT\"".utf8), Array("\"PLANNER_RESPONSE\"".utf8)]
            return bytes.split(separator: 0x0A, omittingEmptySubsequences: true).flatMap { line -> [ClaudeTranscript.Message] in
                guard wanted.contains(where: { contains(line, $0) }) else { return [] }
                return AgyTranscript.messages(line: String(decoding: line, as: UTF8.self))
            }
        }
        let toolResult = Array("\"tool_result\"".utf8)
        var previous: ClaudeTranscript.Message?
        func one(_ line: ArraySlice<UInt8>) -> ClaudeTranscript.Message? {
            // Codex's file (0.4.280): its events carry the conversation, its
            // response items (instructions, tool calls, their output) never.
            if contains(line.prefix(120), codexItem) { return nil }
            if contains(line.prefix(120), codexEvent) {
                guard let m = CodexTranscript.message(line: String(decoding: line, as: UTF8.self), images: true) else { return nil }
                // A Codex that writes a message both ways shows it once.
                defer { previous = m }
                if let p = previous, !m.end, p.user == m.user, p.text == m.text, !p.end { return nil }
                return m
            }
            if line.count > 20_000, contains(line, toolResult) { return nil }
            // The words the prompt replies to, handed to Claude by Qeepl's
            // hook before the prompt: they belong to the prompt above.
            if line.count < 200_000, contains(line.prefix(300), attachmentMark), contains(line, ReplyQuote.markBytes),
               let quote = ReplyQuote.fromRecord(line) {
                var m = ClaudeTranscript.Message(user: false, text: "")
                m.quote = quote
                return m
            }
            // Claude's Stop: what it wrote since its last tool is said to the person.
            if line.count < 8000, contains(line.prefix(600), stopMark), !contains(line.prefix(300), sidechain) {
                return ClaudeTranscript.Message(user: false, text: "", mark: .stop)
            }
            // A tool call (its input can be a whole file: not parsed). Words in
            // the same record before it are a step too.
            if contains(line.prefix(600), assistantMark), !contains(line.prefix(300), sidechain), contains(line, toolUse) {
                let doing = ClaudeToolLabel.label(line: line)
                let agent = ClaudeToolLabel.startsAgent(line: line)
                let workflow = agent ? nil : ClaudeToolLabel.startsWorkflow(line: line)
                guard contains(line, textPart) || contains(line, thinkingPart), var m = ClaudeTranscript.message(line: String(decoding: line, as: UTF8.self), images: true) else {
                    var m = ClaudeTranscript.Message(user: false, text: "", mark: .tool)
                    m.doing = workflow ?? doing
                    m.agentCall = agent
                    m.workflowCall = workflow != nil
                    return m
                }
                m.mark = .tool
                m.doing = workflow ?? doing
                m.agentCall = agent
                m.workflowCall = workflow != nil
                return m
            }
            if line.count < 4000, contains(line, turnEnd),
               let obj = try? JSONSerialization.jsonObject(with: Data(line)) as? [String: Any],
               obj["type"] as? String == "system", obj["subtype"] as? String == "turn_duration" {
                let at = (obj["timestamp"] as? String).flatMap { ISO8601DateFormatter.fractional.date(from: $0) }
                var m = ClaudeTranscript.Message(user: false, text: "", at: at, end: true)
                m.took = (obj["durationMs"] as? Double).map { $0 / 1000 }
                return m
            }
            return ClaudeTranscript.message(line: String(decoding: line, as: UTF8.self), images: true)
        }
        return bytes.split(separator: 0x0A, omittingEmptySubsequences: true).flatMap { line -> [ClaudeTranscript.Message] in
            // Claude Code 2.1.34x keeps a copy of each request's messages
            // ("api-request-blob"): a tool call in it is not a call of its
            // own (12.12: every step stood twice).
            if contains(line.prefix(40), apiRequest) { return [] }
            // Claude's question (01.12): its words, not a step. Claude cuts a
            // long question to the window's height on the screen; read here,
            // the simple view has it whole.
            if contains(line.prefix(600), assistantMark), !contains(line.prefix(300), sidechain), contains(line, askTool),
               let asked = ClaudeTranscript.question(line: String(decoding: line, as: UTF8.self)) {
                return asked
            }
            // Claude Code's own lines between the messages (12.12).
            if !contains(line.prefix(120), codexEvent), !contains(line.prefix(120), codexItem) {
                if let events = ClaudeEvents.messages(line) { return events }
            }
            return one(line).map { [$0] } ?? []
        }
    }

    /// `memmem`: a line with a screenshot in it is a megabyte, and each is searched several times.
    private static func contains(_ hay: ArraySlice<UInt8>, _ needle: [UInt8]) -> Bool {
        guard !needle.isEmpty, hay.count >= needle.count else { return false }
        return hay.withUnsafeBytes { h in
            needle.withUnsafeBytes { n in memmem(h.baseAddress!, h.count, n.baseAddress!, n.count) != nil }
        }
    }
}

/// What Claude does with a tool call, in a few words: the description it
/// gave a command, the file it reads or edits, what it looks for.
enum ClaudeToolLabel {
    /// Tools that are Claude's own bookkeeping, not work the person follows.
    static let quiet: Set<String> = ["ToolSearch", "TodoWrite", "AskUserQuestion", "ExitPlanMode", "EnterPlanMode"]

    /// From a line of Claude's file with a tool call. Its input can be a
    /// whole file (Write): a long line is not parsed, its name and path are
    /// picked out of the bytes.
    static func label(line: ArraySlice<UInt8>) -> String? {
        if line.count <= 64_000,
           let obj = try? JSONSerialization.jsonObject(with: Data(line)) as? [String: Any],
           let message = obj["message"] as? [String: Any],
           let parts = message["content"] as? [[String: Any]],
           let call = parts.last(where: { $0["type"] as? String == "tool_use" }),
           let name = call["name"] as? String {
            return label(name: name, input: call["input"] as? [String: Any] ?? [:])
        }
        guard let start = find(line, Array("\"type\":\"tool_use\"".utf8)),
              let name = string(after: Array("\"name\":\"".utf8), in: line[start...]) else { return nil }
        var input: [String: Any] = [:]
        for key in ["file_path", "description", "notebook_path"] {
            if let value = string(after: Array("\"\(key)\":\"".utf8), in: line[start...]) { input[key] = value }
        }
        return label(name: name, input: input)
    }

    /// The call starts one of Claude's agents (Agent, or Task in older
    /// Claude Code): the last call in the line is one of them.
    static func startsAgent(line: ArraySlice<UInt8>) -> Bool {
        if line.count <= 64_000,
           let obj = try? JSONSerialization.jsonObject(with: Data(line)) as? [String: Any],
           let parts = (obj["message"] as? [String: Any])?["content"] as? [[String: Any]] {
            let call = parts.last { $0["type"] as? String == "tool_use" }
            let name = call?["name"] as? String
            return (name == "Agent" || name == "Task") && !SubagentLog.fetches(call?["input"] as? [String: Any])
        }
        var start = line.startIndex
        var last: Int?
        let key = Array("\"type\":\"tool_use\"".utf8)
        while let at = find(line[start...], key) { last = at; start = at + key.count }
        guard let from = last, let name = string(after: Array("\"name\":\"".utf8), in: line[from...]) else { return false }
        return name == "Agent" || name == "Task"
    }

    /// The call runs a workflow (the Workflow tool, Claude's orchestration):
    /// its words, as Claude Code names it, or nil.
    static func startsWorkflow(line: ArraySlice<UInt8>) -> String? {
        guard find(line, Array("\"name\":\"Workflow\"".utf8)) != nil else { return nil }
        guard line.count <= 256_000,
              let obj = try? JSONSerialization.jsonObject(with: Data(line)) as? [String: Any],
              let parts = (obj["message"] as? [String: Any])?["content"] as? [[String: Any]],
              let call = parts.last(where: { $0["type"] as? String == "tool_use" }),
              call["name"] as? String == "Workflow" else { return line.count > 256_000 ? "workflow" : nil }
        return SubagentLog.workflowWords(call["input"] as? [String: Any] ?? [:])
    }

    static func label(name: String, input: [String: Any]) -> String? {
        guard !quiet.contains(name) else { return nil }
        func text(_ key: String) -> String? {
            guard let value = input[key] as? String else { return nil }
            let first = value.split(whereSeparator: \.isNewline).first.map { $0.trimmingCharacters(in: .whitespaces) } ?? ""
            guard !first.isEmpty else { return nil }
            return first.count > 140 ? String(first.prefix(139)) + "…" : first
        }
        func file(_ key: String = "file_path") -> String? { text(key).map { ($0 as NSString).lastPathComponent } }
        func quoted(_ s: String) -> String { "“" + s + "”" }
        switch name {
        case "Bash": return text("description") ?? text("command")
        case "Read": return file().map { L("Read %@", $0) } ?? name
        case "Edit", "MultiEdit": return file().map { L("Edit %@", $0) } ?? name
        case "Write": return file().map { L("Write %@", $0) } ?? name
        case "NotebookEdit": return file("notebook_path").map { L("Edit %@", $0) } ?? name
        case "Grep": return text("pattern").map { L("Search for %@", quoted($0)) } ?? name
        case "Glob": return text("pattern").map { L("Find %@", quoted($0)) } ?? name
        case "WebSearch": return text("query").map { L("Search the web for %@", quoted($0)) } ?? name
        case "WebFetch":
            guard let url = text("url") else { return name }
            return L("Open %@", URL(string: url)?.host ?? url)
        case "Skill": return text("skill").map { L("Skill %@", $0) } ?? name
        default:
            if let described = text("description") { return described }
            // "mcp__qeepl__qeepl_task_update" → "qeepl · task update".
            let parts = name.components(separatedBy: "__")
            guard parts.count >= 3, parts[0] == "mcp" else { return name }
            let server = parts[1].split(separator: "_").last.map(String.init) ?? parts[1]
            var tool = parts[2...].joined(separator: " ")
            if tool.hasPrefix(server + "_") { tool.removeFirst(server.count + 1) }
            return server + " · " + tool.replacingOccurrences(of: "_", with: " ")
        }
    }

    private static func find(_ hay: ArraySlice<UInt8>, _ needle: [UInt8]) -> Int? { Bytes.find(hay, needle) }

    /// The JSON string right after `key`, up to 400 bytes, escapes read.
    private static func string(after key: [UInt8], in hay: ArraySlice<UInt8>) -> String? {
        guard let at = find(hay, key) else { return nil }
        var i = at + key.count
        var bytes: [UInt8] = [0x22]
        while i < hay.endIndex, bytes.count < 400 {
            let b = hay[i]
            bytes.append(b)
            if b == 0x5C, i + 1 < hay.endIndex { bytes.append(hay[i + 1]); i += 2; continue }
            if b == 0x22 { break }
            i += 1
        }
        guard bytes.last == 0x22, bytes.count > 1 else { return nil }
        return try? JSONSerialization.jsonObject(with: Data(bytes), options: .fragmentsAllowed) as? String
    }
}

/// A cell of SwiftTerm by its own formula (`computeFontDimensions`): the
/// height rounded up to a whole point first, then to the pixel; the width of
/// "W" to the pixel. 29.11: the simple view rounded the height to half a point
/// (15.5 for 16 at 13 pt), half a point a row, a whole row by the box: the
/// rule over the chip stood a row off and "[Image #N]" lit a row above itself.
enum TerminalCell {
    static func size(_ terminal: TerminalView) -> NSSize {
        let f = terminal.font as CTFont
        let height = ceil((CTFontGetAscent(f) + CTFontGetDescent(f) + CTFontGetLeading(f)) * terminal.lineSpacing)
        let scale = terminal.window?.backingScaleFactor ?? NSScreen.main?.backingScaleFactor ?? 1
        let width = terminal.font.advancement(forGlyph: terminal.font.glyph(withName: "W")).width
        return NSSize(width: max(1, (width * scale).rounded() / scale), height: max(1, ceil(height * scale) / scale))
    }

    /// Where SwiftTerm puts the baseline above a cell's bottom (`CellGeometry.baselineOffset`).
    static func baseline(_ terminal: TerminalView) -> CGFloat {
        let f = terminal.font as CTFont
        let descent = CTFontGetDescent(f), leading = CTFontGetLeading(f)
        let natural = ceil(CTFontGetAscent(f) + descent + leading)
        return ceil(descent + leading) + floor(max(0, size(terminal).height - natural) / 2)
    }
}

/// The colors and sizes of the simple view, from the terminal's look.
struct SimpleLook: Equatable {
    var light: Bool
    var size: CGFloat
    var background: NSColor
    var ink: NSColor
    /// The weight of plain words: lighter than the terminal's, so bold stands out.
    var weight: NSFont.Weight = .light
    /// Plain words a step under the ink; bold ones get the full ink.
    var bodyAlpha: CGFloat = 0.92

    var dim: NSColor { ink.withAlphaComponent(0.55) }
    var body: NSColor { ink.withAlphaComponent(bodyAlpha) }
    /// The orange of the profile name under Claude's box ("Claude Boss"):
    /// the ✻ of "Done in", the ● of Claude's messages, "[Image #N]" under the pointer.
    static var claude: NSColor { Palette.primary }
    /// "Interrupted" after Esc, its ✻ too: red in every theme, it is an error.
    static var interrupted: NSColor { Palette.interrupted }
    /// "✻ Done in …": the blue of the dock knob.
    var done: NSColor { Palette.secondary(light: light) }
    var bodyFont: NSFont { .systemFont(ofSize: size, weight: weight) }
    /// The terminal's own font: prompts and Claude's "✻ Done" line.
    var monoFont: NSFont { .monospacedSystemFont(ofSize: max(9, size - 1), weight: .regular) }
    /// Claude's words between its steps: a step quieter than its answer.
    var note: NSColor { ink.withAlphaComponent(0.7) }
    /// The band behind a prompt: Claude's own (#373737) a step darker.
    var promptFill: NSColor { light ? Palette.neutral(0xF0F0F0) : Palette.neutral(0x2D2D2D) }
    var promptFont: NSFont { monoFont }
    var outline: NSColor { ink.withAlphaComponent(light ? 0.22 : 0.26) }
    var link: NSColor { Palette.secondary(light: light) }
    /// Code and paths in Claude's words, as its terminal colours them.
    var code: NSColor { Palette.code.on(light: light) }
    var codeFill: NSColor { light ? Palette.gray(0, alpha: 0.045) : Palette.gray(1, alpha: 0.065) }
    /// Left edge of every line, and the column of Claude's ● before its messages.
    var side: CGFloat { 14 }
    var gutter: CGFloat { round(size * 1.15) }
    var textLeft: CGFloat { side + gutter }
}

extension NSAttributedString.Key {
    /// The first character of a Claude message: its ● is drawn left of it.
    static let simpleDot = NSAttributedString.Key("qeepl.simpleDot")
    /// The first character of a prompt: its tick on the right.
    static let simplePrompt = NSAttributedString.Key("qeepl.simplePrompt")
    /// An empty line with a thin rule across its middle: between turns.
    static let simpleRule = NSAttributedString.Key("qeepl.simpleRule")
    /// "9 steps · 27 min": Claude's words between its steps folded into one
    /// line; the value is the turn's key, a click opens or folds them.
    static let simpleSteps = NSAttributedString.Key("qeepl.simpleSteps")
    /// The opened steps of a turn (its key): they grow in and fold away.
    static let simpleFold = NSAttributedString.Key("qeepl.simpleFold")
    /// The words a sent prompt replied to, at its top (the words): a click
    /// goes to them and lights them a moment, as in Telegram (21.12).
    static let simpleReplyTo = NSAttributedString.Key("qeepl.simpleReplyTo")
    /// Their own paragraph style and ink, kept while they are scaled.
    static let simpleFoldStyle = NSAttributedString.Key("qeepl.simpleFoldStyle")
    static let simpleFoldInk = NSAttributedString.Key("qeepl.simpleFoldInk")
    /// Where the steps' chevron is drawn (its turn's key): it turns as they open.
    static let simpleChevron = NSAttributedString.Key("qeepl.simpleChevron")
    /// The star of "✻ Working…" and "✻ Starting Claude…" (its ink): drawn
    /// turning over the letter, which is left clear.
    static let simpleSpinner = NSAttributedString.Key("qeepl.simpleSpinner")
    /// Steps in a row (their run's number): the dotted line joins their dots.
    static let simpleStepRun = NSAttributedString.Key("qeepl.simpleStepRun")
    /// On the ● of a step run that has steps of the same turn above it, not
    /// shown here: a short dotted tail goes up from it (06.12).
    static let simpleStepTail = NSAttributedString.Key("qeepl.simpleStepTail")
}

/// The conversation as one styled text for a text view (0.4.248): the
/// person's prompts as Claude's grey band, each message of Claude's on its
/// own with a ●, its Markdown read by Apple's parser (headings, lists, code
/// blocks on their own background, tables as tables, quotes), and after a
/// finished turn the line "✻ Done in 41s · 6:14 AM".
struct SimpleDocument {
    let look: SimpleLook
    private(set) var text = NSMutableAttributedString()
    /// The steps in a row (blue ●, nothing between them): one run, joined by
    /// the dotted line, opened or showing while Claude works.
    private var stepRun: (id: Int, start: Int, end: Int)?
    private var stepRuns = 0
    /// Steps of the turn being built so far, shown or folded away.
    var stepsInTurn = 0

    init(look: SimpleLook) { self.look = look }

    /// The width the text is laid out in: tables get it exactly (the text
    /// system ignores a table's right margin when it sizes the table itself).
    var width: CGFloat = 760

    static func build(_ turns: [SimpleTurn], look: SimpleLook, width: CGFloat = 760, open: Set<String> = []) -> NSAttributedString {
        var doc = SimpleDocument(look: look)
        doc.width = width
        for (i, turn) in turns.enumerated() {
            doc.stepsInTurn = 0
            if let glyph = turn.event {
                if i > 0 { doc.addTurnRule() }
                doc.addEvent(glyph, turn.prompt)
            } else if !turn.prompt.isEmpty { doc.addPrompt(turn.prompt, at: turn.at, first: i == 0, queued: turn.queued, afterCompact: turn.afterCompact, images: turn.images, quote: turn.quote) }
            else if i > 0 { doc.addTurnRule() }
            doc.addImages(turn.images, tags: Self.pictureTags(in: turn.prompt))
            // The first words under a prompt stand as far from its band as the band from what was above.
            var gap = turn.prompt.isEmpty ? round(look.size * 0.25) : round(look.size * 0.5)
            // Only what Claude did folds into "N steps", never a word it said
            // (0.4.450). Which of its words were meant for the person was
            // guessed here (a report, a question in the prompt, the words it
            // stopped on), and each wrong guess hid an answer. The guesses
            // are left to the ink and the dot: an answer stands out, a line
            // on the way is quieter, all of them are in sight.
            let foldable = turn.answer != nil ? turn.notes.count : max(0, turn.notes.count - 1)
            // A tool call is a quieter step than words: what Claude did, in a
            // few words, as its terminal prints "⏺ Bash(…)" the moment it
            // starts (05.12: tool after tool without a word showed nothing for
            // minutes). The latest one is what it does right now and stays in
            // sight; the ones before go into the steps (07.12: each took the
            // place of the one before, and they could not be looked back at).
            func step(_ i: Int) {
                doc.addMessage(turn.notes[i], color: turn.tools.contains(i) ? look.dim : look.note, spacing: gap, dot: look.done)
                gap = round(look.size * 0.25)
            }
            var run: [Int] = []
            var runs = 0
            var seconds: TimeInterval?
            // With words between them there are several runs, and the turn's
            // whole time belongs to none of them: "Done in" has it.
            if turn.answer != nil, Self.stepRunCount(turn) == 1, let start = turn.at, let end = turn.doneAt { seconds = end.timeIntervalSince(start) }
            func flush() {
                defer { run = [] }
                guard run.count >= 2 else {
                    run.forEach(step)
                    return
                }
                runs += 1
                let key = runs == 1 ? stepsKey(turn) : stepsKey(turn) + "|\(runs)"
                let isOpen = open.contains(key)
                doc.addSteps(run.count, seconds: runs == 1 ? seconds : nil, key: key, open: isOpen, spacing: gap)
                gap = round(look.size * 0.25)
                if isOpen {
                    let from = doc.text.length
                    run.forEach(step)
                    doc.markFold(key, from: from)
                }
            }
            // Drawn as an answer: words Claude stopped on (01.12), a report,
            // and, asked a question, its first words before any tool (08.12).
            let opening = turn.prompt.contains("?")
                ? turn.notes.indices.first { turn.isWords($0) }.flatMap { i in turn.tools.contains { $0 < i } ? nil : i }
                : nil
            for (i, note) in turn.notes[..<foldable].enumerated() {
                // Claude Code's own line stays in sight, as on its screen (12.12).
                if let glyph = turn.events[i] {
                    flush()
                    doc.addEvent(glyph, note)
                    gap = round(look.size * 0.25)
                    continue
                }
                guard turn.isWords(i) else { run.append(i); continue }
                flush()
                if Self.isReport(note) || turn.said.contains(i) || i == opening {
                    doc.addMessage(note, color: look.body, spacing: gap)
                } else { step(i) }
                gap = round(look.size * 0.25)
            }
            flush()
            for (i, note) in turn.notes.enumerated() where i >= foldable {
                if let glyph = turn.events[i] { doc.addEvent(glyph, note) }
                else if turn.said.contains(i) { doc.addMessage(note, color: look.body, spacing: gap) } else { step(i) }
                gap = round(look.size * 0.25)
            }
            if let answer = turn.answer, !answer.isEmpty { doc.addMessage(answer, color: look.body, spacing: gap) }
            if turn.interrupted, let end = turn.doneAt { doc.addInterrupted(at: end) }
            else if turn.asked, let end = turn.doneAt { doc.addInterrupted(at: end, word: L("Asked you"), color: look.dim, star: SimpleLook.claude) }
            else if turn.answer != nil, !turn.local, !(turn.event != nil && turn.notes.isEmpty && (turn.answer ?? "").isEmpty),
                    let start = turn.at, let end = turn.doneAt { doc.addDone(from: start, to: end) }
            if turn.transcript { doc.addNotice(L("Claude shows its detailed transcript · Esc to go back")) }
            else if let program = turn.starting { doc.addWorking(since: nil, word: L("Starting %@…", program)) }
            else if turn.reading { doc.addWorking(since: nil, word: L("Reading the conversation…")) }
            else if turn.sending { doc.addWorking(since: nil, word: L("Sending…")) }
            else if turn.working { doc.addWorking(since: turn.at) }
            // "Waiting for …" only once Claude's turn is over: while it works,
            // its own line says so (12.12: both stood at once).
            if !turn.agents.isEmpty { doc.addAgents(turn.agents, waiting: turn.answer != nil && !turn.working && turn.starting == nil) }
        }
        if doc.text.string.hasSuffix("\n") { doc.text.deleteCharacters(in: NSRange(location: doc.text.length - 1, length: 1)) }
        return doc.text
    }

    // MARK: Pieces

    private var lineHeight: CGFloat { 1.22 }

    private static let imageTag = try! NSRegularExpression(pattern: #"\[Image #\d+\]"#)

    /// The prompt's "[Image #N]" in order: the pictures' own numbers.
    static func pictureTags(in prompt: String) -> [String] {
        imageTag.matches(in: prompt, range: NSRange(location: 0, length: (prompt as NSString).length))
            .map { (prompt as NSString).substring(with: $0.range) }
    }

    /// The queued prompt's buttons: Claude's own keys for "send now" and for
    /// taking the queue back into the box.
    static let sendQueuedKey = "\u{1}queue-send"
    static let editQueuedKey = "\u{1}queue-edit"

    mutating func addPrompt(_ prompt: String, at: Date?, first: Bool, queued: Bool = false, afterCompact: Bool = false, images: [String] = [], quote: String? = nil) {
        let band = NSTextBlock()
        band.backgroundColor = look.promptFill
        band.setContentWidth(100, type: .percentageValueType)
        band.setWidth(look.side, type: .absoluteValueType, for: .padding, edge: .minX)
        band.setWidth(look.side, type: .absoluteValueType, for: .padding, edge: .maxX)
        band.setWidth(9, type: .absoluteValueType, for: .padding, edge: .minY)
        band.setWidth(9, type: .absoluteValueType, for: .padding, edge: .maxY)
        // The air above the band is a paragraph of its own: the band's
        // margin and its paragraph spacing both draw grey, and every prompt
        // had a tall empty top.
        leaveBlock()
        if !first { addRule() }
        // Claude folds a long waiting prompt into "… +8 lines": the fold is
        // its, not the person's words.
        var words = prompt
        var quote = quote
        if quote == nil, let lead = ReplyQuote.leading(prompt) {
            quote = lead.quote
            words = lead.words
        }
        let start = text.length
        if let quote { addQuote(quote, in: band) }
        let shown = queued ? words.replacingOccurrences(of: #"\s*… \+\d+ lines?\s*$"#, with: " …", options: .regularExpression) : words
        let lines = shown.components(separatedBy: "\n")
        for (k, line) in lines.enumerated() {
            let p = NSMutableParagraphStyle()
            p.textBlocks = [band]
            p.lineHeightMultiple = 1.05
            p.paragraphSpacingBefore = 0
            p.paragraphSpacing = 0
            // A queued prompt looks like a sent one, quieter, with a word saying it waits.
            let attrs: [NSAttributedString.Key: Any] = [.font: look.promptFont, .foregroundColor: queued ? look.dim : look.ink, .paragraphStyle: p]
            let piece = NSMutableAttributedString(string: line, attributes: attrs)
            // Each "[Image #N]" looks the way the box lights it under the pointer,
            // for good and without a click (30.11): the pictures open from
            // their tiles under the prompt, the tag shows where each one went.
            for m in Self.imageTag.matches(in: line, range: NSRange(location: 0, length: (line as NSString).length)) {
                piece.addAttributes([.backgroundColor: SimpleTextView.tagGround, .foregroundColor: SimpleTextView.tagInk], range: m.range)
            }
            piece.append(NSAttributedString(string: "\n", attributes: attrs))
            // How to send it now, on a line of its own under the words, as
            // Claude puts it (30.11: at the end of a long prompt it was missed).
            // Both halves of it are buttons (03.12: a tester looked for a way to
            // send one now, Kostya for a way to take one back).
            if queued, k == lines.count - 1 {
                let hint = NSMutableParagraphStyle()
                hint.textBlocks = [band]
                hint.paragraphSpacingBefore = 4
                let quiet: [NSAttributedString.Key: Any] = [.font: look.promptFont, .foregroundColor: look.dim, .paragraphStyle: hint]
                // While Claude compacts it takes no "send now" at all (13.12,
                // Claude Code 2.1.346): the line says when the prompt goes
                // in place of a button that does nothing.
                let line = NSMutableAttributedString(string: "⎿ " + L("Queued") + " · " + (afterCompact ? L("goes right after compacting") + " · " : ""),
                                                     attributes: quiet)
                let send = afterCompact ? [] : [(L("ctrl+enter to send now"), Self.sendQueuedKey)]
                for (i, (words, key)) in (send + [(L("↑ to edit"), Self.editQueuedKey)]).enumerated() {
                    if i > 0 { line.append(NSAttributedString(string: " · ", attributes: quiet)) }
                    var button = quiet
                    button[.foregroundColor] = look.ink
                    button[.simpleSteps] = key
                    line.append(NSAttributedString(string: words, attributes: button))
                }
                line.append(NSAttributedString(string: "\n", attributes: quiet))
                piece.append(line)
            }
            text.append(piece)
        }
        text.addAttribute(.simplePrompt, value: PromptMeta(text: prompt, at: at), range: NSRange(location: start, length: 1))
    }

    /// The words a prompt replies to, at the top of its band: a line of the
    /// theme's colour on the left and the words beside it, as the reply bar
    /// over Claude's box showed them before the prompt went.
    mutating func addQuote(_ quote: String, in band: NSTextBlock) {
        let bar = NSTextBlock()
        bar.setContentWidth(100, type: .percentageValueType)
        bar.setWidth(SimpleReplyBar.line, type: .absoluteValueType, for: .border, edge: .minX)
        bar.setBorderColor(SimpleLook.claude, for: .minX)
        bar.setWidth(SimpleReplyBar.gap, type: .absoluteValueType, for: .padding, edge: .minX)
        bar.setWidth(2, type: .absoluteValueType, for: .padding, edge: .minY)
        bar.setWidth(2, type: .absoluteValueType, for: .padding, edge: .maxY)
        let p = NSMutableParagraphStyle()
        p.textBlocks = [band, bar]
        p.lineHeightMultiple = 1.08
        let words = quote.trimmingCharacters(in: .whitespacesAndNewlines)
        let attrs: [NSAttributedString.Key: Any] = [.font: look.bodyFont, .foregroundColor: look.note, .paragraphStyle: p, .simpleReplyTo: words]
        text.append(NSAttributedString(string: words + "\n", attributes: attrs))
        // The room under it is a paragraph of the band only: inside the bar
        // it would lengthen the line.
        let gap = NSMutableParagraphStyle()
        gap.textBlocks = [band]
        gap.minimumLineHeight = 8
        gap.maximumLineHeight = 8
        text.append(NSAttributedString(string: "\n", attributes: [.font: NSFont.systemFont(ofSize: 1), .paragraphStyle: gap]))
    }

    /// An empty paragraph exactly this tall, outside any block.
    static func space(_ height: CGFloat) -> NSAttributedString {
        let p = NSMutableParagraphStyle()
        p.minimumLineHeight = height
        p.maximumLineHeight = height
        return NSAttributedString(string: "\n", attributes: [.font: NSFont.systemFont(ofSize: 1), .paragraphStyle: p])
    }

    mutating func addSpace(_ height: CGFloat) { text.append(Self.space(height)) }

    /// Between turns: a thin line with room above and below, so one exchange
    /// ends visibly before the next prompt (29.11).
    mutating func addRule() {
        let rule = NSMutableAttributedString(attributedString: Self.space(round(look.size * 2.2)))
        rule.addAttribute(.simpleRule, value: SimpleLook.claude.withAlphaComponent(0.75),
                          range: NSRange(location: 0, length: rule.length))
        text.append(rule)
    }

    /// A turn Claude began by itself has no band: the line alone parts it
    /// from the turn before.
    mutating func addTurnRule() {
        leaveBlock()
        addRule()
    }

    /// The text so far ends in a code block or a table: spacing inside them
    /// would draw in their fill, so the air under them is a paragraph of its own.
    private mutating func leaveBlock() {
        guard text.length > 0,
              let p = text.attribute(.paragraphStyle, at: text.length - 1, effectiveRange: nil) as? NSParagraphStyle,
              !p.textBlocks.isEmpty else { return }
        addSpace(round(look.size * 0.7))
    }

    /// The pictures of a prompt under its band, each on its own line: as wide
    /// as one cell of the canvas (a third of a window stretched over three),
    /// never wider than the window or the picture itself.
    /// Five square tiles a row, the row as wide as the window's text (one
    /// cell's at most: a third of a window stretched over three), the same
    /// gap between them; more pictures go on in the next row (29.11, variant 5).
    static let tileColumns = 5
    static let tileGap: CGFloat = 4

    static func tileSide(width: CGFloat, look: SimpleLook) -> CGFloat {
        let room = max(40, width - look.side * 2)
        let grid = min(room, CanvasGrid.cell.width - look.side * 2)
        return floor((grid - tileGap * CGFloat(tileColumns - 1)) / CGFloat(tileColumns) * 2) / 2
    }

    mutating func addImages(_ keys: [String], tags: [String] = []) {
        guard !keys.isEmpty else { return }
        let side = Self.tileSide(width: width, look: look)
        let attachment = SimpleImages.shared.tileAttachment(side: side)
        leaveBlock()
        for row in stride(from: 0, to: keys.count, by: Self.tileColumns) {
            let p = NSMutableParagraphStyle()
            p.firstLineHeadIndent = look.side
            p.headIndent = look.side
            p.minimumLineHeight = side
            p.maximumLineHeight = side
            p.paragraphSpacingBefore = row == 0 ? 0 : Self.tileGap
            p.paragraphSpacing = 0
            let line = NSMutableAttributedString()
            let gap = SimpleImages.shared.emptyAttachment(NSSize(width: Self.tileGap, height: 1))
            for i in row..<min(keys.count, row + Self.tileColumns) {
                if i > row {
                    let space = NSMutableAttributedString(attachment: gap)
                    space.addAttributes([.paragraphStyle: p, .font: NSFont.systemFont(ofSize: 1)], range: NSRange(location: 0, length: space.length))
                    line.append(space)
                }
                let piece = NSMutableAttributedString(attachment: attachment)
                piece.addAttributes([.paragraphStyle: p, .simpleImage: keys[i], .font: NSFont.systemFont(ofSize: 1),
                                     .simplePicture: PictureRef(index: i, keys: keys, tags: tags).text],
                                    range: NSRange(location: 0, length: piece.length))
                line.append(piece)
            }
            line.append(NSAttributedString(string: "\n", attributes: [.paragraphStyle: p, .font: NSFont.systemFont(ofSize: 1)]))
            text.append(line)
        }
    }

    /// "Nov 30".
    static let dayFormat: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US")
        f.setLocalizedDateFormatFromTemplate("MMMd")
        return f
    }()

    mutating func addDone(from start: Date, to end: Date) {
        leaveBlock()
        addSpace(round(look.size * 0.45))
        let p = NSMutableParagraphStyle()
        p.firstLineHeadIndent = look.side
        p.headIndent = look.textLeft
        p.tailIndent = -look.side
        p.paragraphSpacingBefore = 0
        p.paragraphSpacing = round(look.size * 0.35)
        let time = DateFormatter.localizedString(from: end, dateStyle: .none, timeStyle: .short)
        let took = Self.duration(end.timeIntervalSince(start))
        // And the day it ended (30.11): a long conversation spans days.
        let day = Self.dayFormat.string(from: end)
        let line = NSMutableAttributedString(string: "✻ " + L("Done in %@ · %@ · %@", took, time, day) + "\n", attributes: [
            .font: look.monoFont, .foregroundColor: look.dim, .paragraphStyle: p])
        // The ✻ in Claude's orange, the times and the day in the dock knob's blue, the words stay quiet.
        line.addAttribute(.foregroundColor, value: SimpleLook.claude, range: NSRange(location: 0, length: 1))
        let ns = line.string as NSString
        for part in [took, time, day] {
            let r = ns.range(of: part, options: .backwards)
            if r.location != NSNotFound { line.addAttribute(.foregroundColor, value: look.done, range: r) }
        }
        text.append(line)
    }

    /// A turn stopped with Esc: "✻ Interrupted · 6:14 PM · Nov 30", the word
    /// in a soft red as Claude writes it, where "Done in" stands otherwise.
    mutating func addInterrupted(at end: Date, word: String = L("Interrupted"), color: NSColor = SimpleLook.interrupted,
                                 star: NSColor = SimpleLook.interrupted) {
        leaveBlock()
        addSpace(round(look.size * 0.45))
        let p = NSMutableParagraphStyle()
        p.firstLineHeadIndent = look.side
        p.headIndent = look.textLeft
        p.tailIndent = -look.side
        p.paragraphSpacingBefore = 0
        p.paragraphSpacing = round(look.size * 0.35)
        let time = DateFormatter.localizedString(from: end, dateStyle: .none, timeStyle: .short)
        let day = Self.dayFormat.string(from: end)
        let line = NSMutableAttributedString(string: "✻ " + word + " · " + time + " · " + day + "\n", attributes: [
            .font: look.monoFont, .foregroundColor: look.dim, .paragraphStyle: p])
        line.addAttribute(.foregroundColor, value: star, range: NSRange(location: 0, length: 1))
        let ns = line.string as NSString
        line.addAttribute(.foregroundColor, value: color, range: ns.range(of: word))
        for part in [time, day] {
            let r = ns.range(of: part, options: .backwards)
            if r.location != NSNotFound { line.addAttribute(.foregroundColor, value: look.done, range: r) }
        }
        text.append(line)
    }

    /// Claude Code's own line (12.12), as its terminal prints it: its mark in
    /// Claude's colour, the words quiet; more lines of it (a Stop hook's
    /// words) under the first.
    mutating func addEvent(_ glyph: String, _ words: String) {
        leaveBlock()
        // "⏺" is drawn as an emoji button without the text-style selector.
        let mark = glyph == ClaudeEvents.task ? glyph + "\u{FE0E}" : glyph
        // The mark stands centred on the column of the messages' ● and the
        // steps' dotted line (17.12: "∷" stood left of it, drawn from the
        // line's edge); its words still start where every line's words do.
        let markInk = SimpleTextView.ink(of: NSAttributedString(string: mark, attributes: [.font: look.monoFont]))
        let messageDot = SimpleTextView.dotInk(SimpleTextView.dotGlyphFont(size: look.size))
        let indent = max(0, SimpleTextView.dotLeft(look) + messageDot.midX - markInk.midX)
        let advance = NSAttributedString(string: mark + " ", attributes: [.font: look.monoFont]).size().width
        let p = NSMutableParagraphStyle()
        p.firstLineHeadIndent = indent
        p.headIndent = look.textLeft
        p.tailIndent = -look.side
        p.lineHeightMultiple = lineHeight
        p.paragraphSpacingBefore = round(look.size * 0.3)
        p.paragraphSpacing = round(look.size * 0.3)
        var rows = words.components(separatedBy: "\n")
        let first = rows.removeFirst()
        let line = NSMutableAttributedString(string: mark + " " + first + "\n", attributes: [
            .font: look.monoFont, .foregroundColor: look.dim, .paragraphStyle: p])
        let markLength = (mark as NSString).length
        line.addAttribute(.foregroundColor, value: SimpleLook.claude, range: NSRange(location: 0, length: markLength))
        line.addAttribute(.kern, value: look.textLeft - indent - advance, range: NSRange(location: markLength, length: 1))
        text.append(line)
        while rows.last?.trimmingCharacters(in: .whitespaces).isEmpty == true { rows.removeLast() }
        guard !rows.isEmpty else { return }
        let under = NSMutableParagraphStyle()
        under.firstLineHeadIndent = look.textLeft
        under.headIndent = look.textLeft
        under.tailIndent = -look.side
        under.lineHeightMultiple = lineHeight
        under.paragraphSpacing = round(look.size * 0.3)
        text.append(NSAttributedString(string: rows.joined(separator: "\n") + "\n", attributes: [
            .font: look.monoFont, .foregroundColor: look.dim, .paragraphStyle: under]))
    }

    /// "✻ Working… · since 11:14 AM": Claude at work, said by the view when no
    /// line of Claude's own shows it.
    /// A line of Qeepl's about Claude's screen, Claude's star still.
    mutating func addNotice(_ word: String) {
        leaveBlock()
        addSpace(round(look.size * 0.45))
        let p = NSMutableParagraphStyle()
        p.firstLineHeadIndent = look.side
        p.headIndent = look.textLeft
        p.tailIndent = -look.side
        p.paragraphSpacing = round(look.size * 0.35)
        let line = NSMutableAttributedString(string: "✻ " + word + "\n", attributes: [
            .font: look.monoFont, .foregroundColor: look.dim, .paragraphStyle: p])
        line.addAttribute(.foregroundColor, value: SimpleLook.claude, range: NSRange(location: 0, length: 1))
        text.append(line)
    }

    mutating func addWorking(since start: Date?, word: String = L("Working…")) {
        leaveBlock()
        addSpace(round(look.size * 0.45))
        let p = NSMutableParagraphStyle()
        p.firstLineHeadIndent = look.side
        p.headIndent = look.textLeft
        p.tailIndent = -look.side
        p.paragraphSpacing = round(look.size * 0.35)
        var words = "✻ " + word
        let time = start.map { DateFormatter.localizedString(from: $0, dateStyle: .none, timeStyle: .short) }
        if let time { words += " · " + L("since %@", time) }
        let line = NSMutableAttributedString(string: words + "\n", attributes: [
            .font: look.monoFont, .foregroundColor: look.dim, .paragraphStyle: p])
        line.addAttribute(.foregroundColor, value: SimpleLook.claude, range: NSRange(location: 0, length: 1 + 1 + (word as NSString).length))
        // The star turns as Claude's own does (11.12: it stood still and
        // nothing showed Claude was at work).
        line.addAttributes([.foregroundColor: NSColor.clear, .simpleSpinner: SimpleLook.claude], range: NSRange(location: 0, length: 1))
        if let time {
            let r = (line.string as NSString).range(of: time, options: .backwards)
            if r.location != NSNotFound { line.addAttribute(.foregroundColor, value: look.done, range: r) }
        }
        text.append(line)
    }

    /// Claude's agents at work (12.12), as Claude Code lists them under its
    /// box: "✻ Waiting for 2 agents to finish" while Claude itself is idle,
    /// then a line for each agent with when it started.
    mutating func addAgents(_ agents: [SubagentLog.Agent], waiting: Bool) {
        if waiting {
            let flows = agents.filter(\.workflow).count
            let others = agents.count - flows
            let word: String
            if flows == 0 { word = others == 1 ? L("Waiting for 1 agent to finish") : L("Waiting for %d agents to finish", others) }
            else if others == 0 { word = flows == 1 ? L("Waiting for 1 workflow to finish") : L("Waiting for %d workflows to finish", flows) }
            else { word = L("Waiting for %d agents and workflows to finish", agents.count) }
            addWorking(since: nil, word: word)
        }
        let p = NSMutableParagraphStyle()
        p.firstLineHeadIndent = look.textLeft
        p.headIndent = look.textLeft + ("◯ " as NSString).size(withAttributes: [.font: look.monoFont]).width
        p.tailIndent = -look.side
        p.lineHeightMultiple = 1.1
        p.paragraphSpacing = round(look.size * 0.2)
        for agent in agents {
            var words = "◯ " + agent.description
            if agent.workflow, agent.total > 0 { words += " · " + L("%d of %d agents done", agent.done, agent.total) }
            let time = agent.since.map { DateFormatter.localizedString(from: $0, dateStyle: .none, timeStyle: .short) }
            if let time { words += " · " + L("since %@", time) }
            let line = NSMutableAttributedString(string: words + "\n", attributes: [
                .font: look.monoFont, .foregroundColor: look.dim, .paragraphStyle: p])
            line.addAttribute(.foregroundColor, value: SimpleLook.claude, range: NSRange(location: 0, length: 1))
            if let time {
                let r = (line.string as NSString).range(of: time, options: .backwards)
                if r.location != NSNotFound { line.addAttribute(.foregroundColor, value: look.done, range: r) }
            }
            text.append(line)
        }
    }

    /// "41s", "3m 5s", "1h 2m", as Claude counts its work.
    static func duration(_ seconds: TimeInterval) -> String {
        let s = max(0, Int(seconds.rounded()))
        let (sec, min, hour) = ("s", "m", "h")
        func part(_ n: Int, _ unit: String) -> String { "\(n)\(unit)" }
        if s < 60 { return part(s, sec) }
        if s < 3600 { return s % 60 == 0 ? part(s / 60, min) : part(s / 60, min) + " " + part(s % 60, sec) }
        return (s % 3600) / 60 == 0 ? part(s / 3600, hour) : part(s / 3600, hour) + " " + part((s % 3600) / 60, min)
    }

    /// How many "N steps" lines a finished turn folds into.
    static func stepRunCount(_ turn: SimpleTurn) -> Int {
        var runs = 0
        var length = 0
        for i in turn.notes.indices {
            if turn.isWords(i) || turn.events[i] != nil { length = 0; continue }
            length += 1
            if length == 2 { runs += 1 }
        }
        return runs
    }

    /// Words written to be read, not a step: a Markdown table, a heading, a
    /// list of three or more, or a long text. Claude's steps are a line or two
    /// ("Данные Clarity собрал, смотрю главную", 40–180 letters); its comparison
    /// with a table was 2 700.
    static func isReport(_ markdown: String) -> Bool {
        if markdown.count >= 500 { return true }
        var items = 0
        var tableRow = false
        for raw in markdown.split(separator: "\n") {
            let line = raw.trimmingCharacters(in: .whitespaces)
            if line.hasPrefix("#") { return true }
            if line.hasPrefix("|"), line.dropFirst().contains("|") {
                // The row of dashes under a table's head.
                if tableRow, line.allSatisfy({ "|-: ".contains($0) }) { return true }
                tableRow = true
            } else {
                tableRow = false
            }
            if line.hasPrefix("- ") || line.hasPrefix("* ") || line.range(of: #"^\d+[.)] "#, options: .regularExpression) != nil {
                items += 1
                if items >= 3 { return true }
            }
        }
        return false
    }

    /// A turn is known by its prompt and when it was sent.
    static func stepsKey(_ turn: SimpleTurn) -> String {
        "\(turn.at?.timeIntervalSince1970 ?? 0)|\(turn.prompt.prefix(80))"
    }

    /// "9 steps · 27 min".
    static func stepsLabel(_ n: Int, seconds: TimeInterval?) -> String {
        var words = n == 1 ? "1 step" : "\(n) steps"
        if let s = seconds, s >= 1 {
            words += " · " + (s < 60 ? "\(Int(s))s" : "\(Int((s / 60).rounded())) min")
        }
        return words
    }

    /// One quiet line for the folded steps: a dot for each in the blue of
    /// the times under a turn (01.12; Claude's orange before), how many and
    /// how long, and a chevron that opens them.
    mutating func addSteps(_ count: Int, seconds: TimeInterval?, key: String, open: Bool, spacing: CGFloat) {
        // Opened, its steps are added one by one and count themselves.
        if !open { stepsInTurn += count }
        leaveBlock()
        let small = NSFont.systemFont(ofSize: round(look.size * 0.5))
        let p = NSMutableParagraphStyle()
        // The first dot stands right over the ● of the messages, where the
        // dotted line comes up from (15.12: it stood off to the left; its
        // glyph is smaller and was drawn from the line's edge).
        let messageDot = SimpleTextView.dotInk(SimpleTextView.dotGlyphFont(size: look.size))
        p.firstLineHeadIndent = max(0, SimpleTextView.dotLeft(look) + messageDot.midX - SimpleTextView.dotInk(small).midX)
        p.headIndent = look.textLeft
        p.tailIndent = -look.side
        p.paragraphSpacingBefore = spacing
        p.paragraphSpacing = round(look.size * 0.15)
        let words = NSFont.systemFont(ofSize: max(10, look.size - 2))
        let line = NSMutableAttributedString()
        for i in 0..<min(count, 14) {
            line.append(NSAttributedString(string: "●", attributes: [
                .font: small, .foregroundColor: look.done, .kern: i == min(count, 14) - 1 ? 8 : 3,
                .baselineOffset: round((words.xHeight - small.xHeight) / 2)]))
        }
        line.append(NSAttributedString(string: Self.stepsLabel(count, seconds: seconds) + "  ", attributes: [
            .font: words, .foregroundColor: look.dim]))
        // Room for the chevron the text view draws: it turns down as the steps open.
        line.append(NSAttributedString(string: "›", attributes: [.font: words, .foregroundColor: NSColor.clear, .simpleChevron: key]))
        line.append(NSAttributedString(string: "\n", attributes: [.font: words]))
        line.addAttribute(.paragraphStyle, value: p, range: NSRange(location: 0, length: line.length))
        line.addAttribute(.simpleSteps, value: key, range: NSRange(location: 0, length: line.length - 1))
        text.append(line)
    }

    /// The opened steps from `from` on: marked with their turn, their own
    /// style and ink kept aside, so they can grow in and fold away.
    mutating func markFold(_ key: String, from: Int) {
        let range = NSRange(location: from, length: text.length - from)
        guard range.length > 0 else { return }
        text.addAttribute(.simpleFold, value: key, range: range)
        text.enumerateAttribute(.paragraphStyle, in: range) { value, r, _ in
            if let style = value { text.addAttribute(.simpleFoldStyle, value: style, range: r) }
        }
        text.enumerateAttribute(.foregroundColor, in: range) { value, r, _ in
            if let ink = value { text.addAttribute(.simpleFoldInk, value: ink, range: r) }
        }
    }

    /// One message of Claude's: its Markdown as paragraphs, a ● at its first
    /// line, orange for the answer, blue for its words between steps (01.12:
    /// the same blue as the folded steps' dots and the times).
    mutating func addMessage(_ markdown: String, color: NSColor, spacing: CGFloat, dot: NSColor = SimpleLook.claude) {
        let before = text.length
        leaveBlock()
        let start = text.length
        SimpleMarkdown.append(markdown, to: text, look: look, color: color, left: look.textLeft,
                              firstSpacing: spacing, width: width)
        guard text.length > start else { return }
        text.addAttribute(.simpleDot, value: dot, range: NSRange(location: start, length: 1))
        guard dot == look.done else { return }
        // Right after the last step, nothing between: the same run.
        if let run = stepRun, run.end == before {
            stepRun = (run.id, run.start, text.length)
        } else {
            stepRuns += 1
            stepRun = (stepRuns, start, text.length)
            // Not the turn's first step: the ones before are folded or said apart.
            if stepsInTurn > 0 { text.addAttribute(.simpleStepTail, value: true, range: NSRange(location: start, length: 1)) }
        }
        stepsInTurn += 1
        if let run = stepRun { text.addAttribute(.simpleStepRun, value: run.id, range: NSRange(location: run.start, length: run.end - run.start)) }
    }
}

/// What a prompt's tick shows.
final class PromptMeta: NSObject {
    let text: String
    let at: Date?
    init(text: String, at: Date?) { self.text = text; self.at = at }
}

/// Claude's Markdown into styled paragraphs. Apple's parser finds the
/// structure (`PresentationIntent`); each block becomes paragraphs with
/// their own style here, because the text system does not lay those out.
enum SimpleMarkdown {
    private static let paths = try! NSRegularExpression(
        pattern: #"(?<![\w/:.@])(~?/[\w.\-]+(?:/[\w.\-]+)+/?|[\w.\-]+(?:/[\w.\-]+)+\.[A-Za-z0-9]{1,8})(?![\w/])"#)
    private static let fileAddresses = try! NSRegularExpression(pattern: #"(?<!\w)file://[^\s<>"'`]+"#)
    /// A bare file name ("demo-reel-final.mp4"): a link only when the file
    /// is found (`SimpleFiles`), so "Node.js" or "e.g." stay words.
    static let names = try! NSRegularExpression(
        pattern: #"(?<![\w/~.\-@:])([\w\-]+(?:\.[\w\-]+)*\.[A-Za-z][A-Za-z0-9]{0,7})(?![\w/])"#)

    /// A path from "/" or "~/" that is on this Mac, as a file URL.
    static func existingFile(_ path: String) -> URL? {
        guard path.hasPrefix("/") || path.hasPrefix("~/") else { return nil }
        let full = (path as NSString).expandingTildeInPath
        return FileManager.default.fileExists(atPath: full) ? URL(fileURLWithPath: full) : nil
    }

    /// A name with spaces ("Product Positioning Plan.pdf") stops the pattern at
    /// its first space, and the path it found is not a file. The words after it
    /// join the path, up to eight, while that makes a file on this Mac; the
    /// longest such file wins (10.12: the plan's PDF in Downloads did not open).
    static func spacedFile(in ns: NSString, from range: NSRange) -> (range: NSRange, file: URL)? {
        let start = ns.substring(with: range)
        guard start.hasPrefix("/") || start.hasPrefix("~/") else { return nil }
        func isSpace(_ c: unichar) -> Bool { c == 0x20 || c == 0x0A || c == 0x09 || c == 0x0D }
        var end = NSMaxRange(range)
        var found: (range: NSRange, file: URL)?
        for _ in 0..<8 {
            guard end < ns.length, ns.character(at: end) == 0x20 else { break }
            var next = end + 1
            while next < ns.length, !isSpace(ns.character(at: next)) { next += 1 }
            guard next > end + 1 else { break }
            end = next
            var candidate = NSRange(location: range.location, length: end - range.location)
            while candidate.length > 1, ".,;:)»\"'".contains(ns.substring(with: NSRange(location: NSMaxRange(candidate) - 1, length: 1))) {
                candidate.length -= 1
            }
            if let file = existingFile(ns.substring(with: candidate)) { found = (candidate, file) }
        }
        return found
    }

    static func append(_ markdown: String, to out: NSMutableAttributedString, look: SimpleLook, color: NSColor,
                       left: CGFloat, firstSpacing: CGFloat, width: CGFloat = 760) {
        let markdown = MarkdownTables.evened(markdown)
        let options = AttributedString.MarkdownParsingOptions(allowsExtendedAttributes: false, interpretedSyntax: .full,
                                                               failurePolicy: .returnPartiallyParsedIfPossible)
        guard let parsed = try? AttributedString(markdown: markdown, options: options) else {
            let p = NSMutableParagraphStyle()
            p.firstLineHeadIndent = left
            p.headIndent = left
            p.paragraphSpacingBefore = firstSpacing
            out.append(NSAttributedString(string: markdown + "\n", attributes: [.font: look.bodyFont,
                                                                                .foregroundColor: color, .paragraphStyle: p]))
            return
        }
        var builder = Builder(look: look, color: color, left: left, firstSpacing: firstSpacing)
        builder.tableWidth = max(120, width - left - look.side)
        // Every number of each numbered list before the first item: the
        // numbers stand right-aligned in a column as wide as the widest.
        for run in parsed.runs {
            guard let components = run.presentationIntent?.components else { continue }
            for (k, c) in components.enumerated() where k + 1 < components.count {
                if case .listItem(let n) = c.kind, case .orderedList = components[k + 1].kind {
                    builder.listNumbers[components[k + 1].identity, default: []].insert(n)
                }
            }
        }
        for run in parsed.runs {
            let piece = String(parsed[run.range].characters)
            // Only web and mail addresses: a link of any other scheme opened files,
            // apps and Qeepl's own remote copies from words Claude wrote.
            builder.add(piece, intent: run.presentationIntent, inline: run.inlinePresentationIntent ?? [],
                        link: OpenLink.markdown(run.link))
        }
        builder.finish()
        out.append(builder.out)
    }

    /// Paragraph by paragraph: a new block (by its identity) starts a new paragraph.
    private struct Builder {
        let look: SimpleLook
        let color: NSColor
        let left: CGFloat
        let firstSpacing: CGFloat
        let out = NSMutableAttributedString()
        private var current = NSMutableAttributedString()
        private var currentBlock: Int?
        private var currentKinds: [PresentationIntent.Kind] = []
        private var seenItems = Set<Int>()
        private var tables: [Int: NSTextTable] = [:]
        private var rows: [Int: (row: Int, lastRowID: Int?)] = [:]
        private var quotes: [Int: NSTextBlock] = [:]
        private var isFirst = true
        /// The last paragraph was a code block, a table or a quote: the next
        /// one keeps its distance itself.
        private var lastWasBlock = false
        private var lastGroup: AnyObject?
        var tableWidth: CGFloat = 600
        /// The numbers of each numbered list, by the list's identity.
        var listNumbers: [Int: Set<Int>] = [:]
        private var numberColumns: [Int: CGFloat] = [:]
        /// The width of this paragraph's number, when it opens a numbered item.
        private var numberWidth: CGFloat?

        init(look: SimpleLook, color: NSColor, left: CGFloat, firstSpacing: CGFloat) {
            self.look = look
            self.color = color
            self.left = left
            self.firstSpacing = firstSpacing
        }

        mutating func add(_ piece: String, intent: PresentationIntent?, inline: InlinePresentationIntent, link: URL?) {
            let components = intent?.components ?? []
            let block = components.first?.identity ?? -1
            if block != currentBlock {
                flush()
                currentBlock = block
                currentKinds = components.map(\.kind)
                identities = components.map(\.identity)
                startBlock(components)
            }
            if inline.contains(.softBreak) { current.append(NSAttributedString(string: " ", attributes: inlineAttributes([], link: nil))); return }
            if inline.contains(.lineBreak) { current.append(NSAttributedString(string: "\u{2028}", attributes: inlineAttributes([], link: nil))); return }
            current.append(NSAttributedString(string: piece, attributes: inlineAttributes(inline, link: link)))
        }

        mutating func finish() { flush() }

        // The kinds, innermost first.
        private var isCode: Bool { currentKinds.contains { if case .codeBlock = $0 { return true }; return false } }
        private var headerLevel: Int? {
            for k in currentKinds { if case .header(let level) = k { return level } }
            return nil
        }
        private var inTable: Bool { currentKinds.contains { if case .table = $0 { return true }; return false } }
        private var inHeaderRow: Bool { currentKinds.contains { if case .tableHeaderRow = $0 { return true }; return false } }
        private var listDepth: Int {
            currentKinds.filter { if case .orderedList = $0 { return true }; if case .unorderedList = $0 { return true }; return false }.count
        }
        private var inQuote: Bool { currentKinds.contains { if case .blockQuote = $0 { return true }; return false } }

        private var baseFont: NSFont {
            if isCode { return look.monoFont }
            if let level = headerLevel {
                let scale: [CGFloat] = [1.5, 1.3, 1.15, 1.05, 1.0, 1.0]
                return .systemFont(ofSize: round(look.size * scale[min(5, max(0, level - 1))]), weight: .bold)
            }
            if inHeaderRow { return .systemFont(ofSize: look.size, weight: .semibold) }
            return look.bodyFont
        }

        private func inlineAttributes(_ inline: InlinePresentationIntent, link: URL?) -> [NSAttributedString.Key: Any] {
            var font = baseFont
            let ink = headerLevel != nil && color != look.note ? look.ink : color
            var attrs: [NSAttributedString.Key: Any] = [.foregroundColor: inQuote ? look.dim : ink]
            // Code and commands in Claude's colour, in the words' own font: a
            // path set in another font stood out of its sentence.
            if inline.contains(.code) || isCode { attrs[.foregroundColor] = look.code }
            if inline.contains(.stronglyEmphasized) {
                font = isCode ? .monospacedSystemFont(ofSize: font.pointSize, weight: .bold)
                    : .systemFont(ofSize: font.pointSize, weight: .semibold)
                if !inline.contains(.code), !isCode {
                    attrs[.foregroundColor] = inQuote ? look.dim : (color == look.note ? look.ink.withAlphaComponent(0.8) : look.ink)
                }
            }
            if inline.contains(.emphasized) { font = NSFontManager.shared.convert(font, toHaveTrait: .italicFontMask) }
            if inline.contains(.strikethrough) { attrs[.strikethroughStyle] = NSUnderlineStyle.single.rawValue }
            if let link {
                attrs[.link] = link
                attrs[.foregroundColor] = look.link
                // Underlined: in a pale theme (Mono) the link's color alone was paler than the words (08.12).
                attrs[.underlineStyle] = NSUnderlineStyle.single.rawValue
            }
            attrs[.font] = font
            return attrs
        }

        /// A list item's mark at its first paragraph.
        private mutating func startBlock(_ components: [PresentationIntent.IntentType]) {
            for c in components {
                if case .listItem(let ordinal) = c.kind, !seenItems.contains(c.identity) {
                    seenItems.insert(c.identity)
                    let ordered = components.contains { if case .orderedList = $0.kind { return true }; return false }
                    let depth = listDepth
                    let mark = ordered ? "\(ordinal)." : (depth > 1 ? "◦" : "•")
                    let attrs = inlineAttributes([], link: nil)
                    if ordered { numberWidth = NSAttributedString(string: mark, attributes: attrs).size().width }
                    current.append(NSAttributedString(string: mark + "\t", attributes: attrs))
                    break
                }
            }
        }

        private mutating func flush() {
            defer { current = NSMutableAttributedString(); numberWidth = nil }
            guard currentBlock != nil else { return }
            var body = current
            if isCode {
                // A code block is one run with its own newlines: line by line, one box.
                let trimmed = body.string.hasSuffix("\n") ? body.attributedSubstring(from: NSRange(location: 0, length: body.length - 1)) : body
                body = NSMutableAttributedString(attributedString: trimmed)
            }
            let p = paragraphStyle()
            let block = !p.textBlocks.isEmpty
            let group: AnyObject? = (p.textBlocks.first as? NSTextTableBlock)?.table ?? p.textBlocks.first
            // A message that opens with a block: its distance from what is
            // above goes in a paragraph of its own, not into the fill; so does
            // the distance between two blocks (a code block, then a table).
            if block, isFirst, firstSpacing > 0 { out.append(SimpleDocument.space(firstSpacing)) }
            if block, !isFirst, lastWasBlock, group !== lastGroup { out.append(SimpleDocument.space(round(look.size * 0.7))) }
            let lines: [NSAttributedString]
            if isCode {
                var parts: [NSAttributedString] = []
                var start = 0
                let ns = body.string as NSString
                while start <= ns.length {
                    let r = ns.range(of: "\n", range: NSRange(location: start, length: ns.length - start))
                    let end = r.location == NSNotFound ? ns.length : r.location
                    parts.append(body.attributedSubstring(from: NSRange(location: start, length: end - start)))
                    if r.location == NSNotFound { break }
                    start = end + 1
                }
                lines = parts
            } else {
                lines = [body]
            }
            for (i, line) in lines.enumerated() {
                let m = NSMutableAttributedString(attributedString: line)
                highlightPaths(m, colour: !isCode && !inTable)
                m.append(NSAttributedString(string: "\n", attributes: [.font: baseFont]))
                let ps = (p.mutableCopy() as! NSMutableParagraphStyle)
                if isCode {
                    ps.paragraphSpacingBefore = i == 0 ? p.paragraphSpacingBefore : 0
                    ps.paragraphSpacing = i == lines.count - 1 ? p.paragraphSpacing : 0
                }
                m.addAttribute(.paragraphStyle, value: ps, range: NSRange(location: 0, length: m.length))
                out.append(m)
            }
            isFirst = false
            lastWasBlock = block
            lastGroup = group
        }

        private mutating func paragraphStyle() -> NSMutableParagraphStyle {
            let p = NSMutableParagraphStyle()
            let size = look.size
            p.lineHeightMultiple = 1.22
            p.tailIndent = -look.side
            p.firstLineHeadIndent = left
            p.headIndent = left
            p.paragraphSpacing = round(size * 0.7)
            p.paragraphSpacingBefore = isFirst ? firstSpacing : (lastWasBlock ? round(size * 0.7) : 0)
            if let level = headerLevel {
                p.lineHeightMultiple = 1.08
                p.paragraphSpacingBefore = isFirst ? firstSpacing : round(size * (level <= 2 ? 1.2 : 0.9))
                p.paragraphSpacing = round(size * 0.35)
            }
            let depth = listDepth
            if depth > 0 {
                let step = round(size * 1.35)
                // A quote block owns the outer margin; its lists use the
                // block's content origin for both indents and tab stops.
                let base = inQuote && !isCode ? 0 : left
                let indent = base + step * CGFloat(depth - 1)
                p.firstLineHeadIndent = indent
                p.headIndent = indent + step
                p.tabStops = [NSTextTab(textAlignment: .left, location: indent + step)]
                p.defaultTabInterval = step
                p.paragraphSpacing = round(size * 0.45)
                // "1. Text" with one space after the number, as it is typed:
                // a step after any number read as a double space. The number
                // ends where the widest number of the list ends, so "9." and
                // "10." keep their words in one column.
                if let column = numberColumn() {
                    let space = NSAttributedString(string: " ", attributes: [.font: look.bodyFont]).size().width
                    let text = indent + column + space
                    p.firstLineHeadIndent = numberWidth.map { indent + column - $0 } ?? text
                    p.headIndent = text
                    p.tabStops = [NSTextTab(textAlignment: .left, location: text)]
                }
            }
            if isCode {
                // A command or code as Claude shows it: its colour, the
                // terminal's font, at the words' margin, no box.
                p.lineHeightMultiple = 1.1
                p.paragraphSpacing = round(size * 0.7)
            }
            if inQuote, !isCode, let id = quoteID {
                let block = quotes[id] ?? {
                    let b = NSTextBlock()
                    b.setContentWidth(100, type: .percentageValueType)
                    b.setWidth(left, type: .absoluteValueType, for: .margin, edge: .minX)
                    b.setWidth(2, type: .absoluteValueType, for: .border, edge: .minX)
                    b.setBorderColor(look.outline, for: .minX)
                    b.setWidth(12, type: .absoluteValueType, for: .padding, edge: .minX)
                    return b
                }()
                quotes[id] = block
                p.textBlocks = [block]
                if depth == 0 {
                    p.firstLineHeadIndent = 0
                    p.headIndent = 0
                }
            }
            if inTable, let cell = tableCell() {
                p.textBlocks = [cell]
                p.firstLineHeadIndent = 0
                p.headIndent = 0
                p.tailIndent = 0
                p.paragraphSpacing = 0
                p.paragraphSpacingBefore = 0
                p.lineHeightMultiple = 1.15
            }
            // A paragraph in a quote: its block draws its edge over the
            // spacing above it too, which showed as an empty line at the top
            // of every quote after the first (03.12). The distance from the
            // block above is a paragraph of its own (`flush`).
            if !p.textBlocks.isEmpty, !inTable { p.paragraphSpacingBefore = 0 }
            if case .thematicBreak = currentKinds.first {
                let b = NSTextBlock()
                b.setContentWidth(100, type: .percentageValueType)
                b.setWidth(left, type: .absoluteValueType, for: .margin, edge: .minX)
                b.setWidth(look.side, type: .absoluteValueType, for: .margin, edge: .maxX)
                b.setWidth(1, type: .absoluteValueType, for: .border, edge: .minY)
                b.setBorderColor(look.outline, for: .minY)
                p.textBlocks = [b]
                p.firstLineHeadIndent = 0
                p.headIndent = 0
            }
            return p
        }

        /// How wide the numbers of the innermost list are, when it is numbered.
        private mutating func numberColumn() -> CGFloat? {
            for (k, kind) in currentKinds.enumerated() {
                switch kind {
                case .unorderedList: return nil
                case .orderedList:
                    let id = identities[k]
                    if let known = numberColumns[id] { return known }
                    let attrs: [NSAttributedString.Key: Any] = [.font: look.bodyFont]
                    let widest = (listNumbers[id] ?? [1]).map { NSAttributedString(string: "\($0).", attributes: attrs).size().width }.max() ?? 0
                    numberColumns[id] = widest
                    return widest
                default: continue
                }
            }
            return nil
        }

        private var quoteID: Int? {
            for (k, kind) in currentKinds.enumerated() { if case .blockQuote = kind { return identities[k] } }
            return nil
        }
        // Identities alongside the kinds (filled with them).
        private var identities: [Int] = []

        private mutating func tableCell() -> NSTextTableBlock? {
            var tableID: Int?, columns = 1, column = 0, rowID: Int?
            for (k, kind) in currentKinds.enumerated() {
                switch kind {
                case .table(let cols): tableID = identities[k]; columns = max(1, cols.count)
                case .tableCell(let c): column = c
                case .tableHeaderRow, .tableRow: rowID = identities[k]
                default: break
                }
            }
            guard let tableID else { return nil }
            let table = tables[tableID] ?? {
                let t = NSTextTable()
                t.numberOfColumns = columns
                t.layoutAlgorithm = .automaticLayoutAlgorithm
                t.collapsesBorders = true
                t.setContentWidth(tableWidth, type: .absoluteValueType)
                t.setWidth(left, type: .absoluteValueType, for: .margin, edge: .minX)
                t.setWidth(round(look.size * 0.3), type: .absoluteValueType, for: .margin, edge: .minY)
                t.setWidth(round(look.size * 0.7), type: .absoluteValueType, for: .margin, edge: .maxY)
                return t
            }()
            tables[tableID] = table
            var state = rows[tableID] ?? (row: -1, lastRowID: nil)
            if state.lastRowID != rowID { state = (state.row + 1, rowID) }
            rows[tableID] = state
            let cell = NSTextTableBlock(table: table, startingRow: state.row, rowSpan: 1, startingColumn: column, columnSpan: 1)
            cell.setWidth(1, type: .absoluteValueType, for: .border)
            cell.setBorderColor(look.outline)
            for edge in [NSRectEdge.minX, .maxX] { cell.setWidth(10, type: .absoluteValueType, for: .padding, edge: edge) }
            for edge in [NSRectEdge.minY, .maxY] { cell.setWidth(6, type: .absoluteValueType, for: .padding, edge: edge) }
            if inHeaderRow { cell.backgroundColor = look.codeFill }
            return cell
        }

        /// Paths in plain words, coloured like code ("docs/x.md", "~/dir").
        /// Any path or file name that is on this Mac is a link as well,
        /// underlined as the other links are: a click opens the file (10.12:
        /// the plan's PDF could only be copied; then a bare
        /// "demo-reel-final.mp4" did nothing). Relative paths and bare names
        /// are found by `SimpleFiles`. In code blocks and tables the colours
        /// stay, only the links are added.
        private func highlightPaths(_ m: NSMutableAttributedString, colour: Bool) {
            let ns = m.string as NSString
            let all = NSRange(location: 0, length: ns.length)
            var taken: [NSRange] = []
            func link(_ file: URL, _ range: NSRange) {
                m.addAttributes([.link: file, .underlineStyle: NSUnderlineStyle.single.rawValue], range: range)
                if colour { m.addAttribute(.foregroundColor, value: look.code, range: range) }
            }
            // An address of a file ("file:///…/index.html", 20.12: only coloured,
            // a click did nothing): the same link as its path.
            for match in SimpleMarkdown.fileAddresses.matches(in: m.string, range: all) {
                var range = match.range
                while range.length > 1, ".,;:!?)]»".contains(ns.substring(with: NSRange(location: NSMaxRange(range) - 1, length: 1))) {
                    range.length -= 1
                }
                taken.append(match.range)
                if m.attribute(.link, at: range.location, effectiveRange: nil) != nil { continue }
                guard let url = URL(string: ns.substring(with: range)), url.isFileURL, url.path.count > 1 else { continue }
                if let window = SimpleFiles.remoteWindow {
                    if let there = RemoteFiles.link(window: window, path: url.path) { link(there, range) }
                } else if FileManager.default.fileExists(atPath: url.path) {
                    link(url, range)
                }
            }
            for match in SimpleMarkdown.paths.matches(in: m.string, range: all) {
                if taken.contains(where: { NSIntersectionRange($0, match.range).length > 0 }) { continue }
                if m.attribute(.link, at: match.range.location, effectiveRange: nil) != nil { continue }
                if colour { m.addAttribute(.foregroundColor, value: look.code, range: match.range) }
                // A sentence's full stop is not part of the name.
                var range = match.range
                while range.length > 1, ".,".contains(ns.substring(with: NSRange(location: NSMaxRange(range) - 1, length: 1))) {
                    range.length -= 1
                }
                taken.append(match.range)
                // A full path of another machine: a click copies it here.
                if let window = SimpleFiles.remoteWindow {
                    let written = ns.substring(with: range)
                    if RemoteFiles.isFullPath(written), let url = RemoteFiles.link(window: window, path: written) {
                        link(url, range)
                        continue
                    }
                }
                var file = SimpleFiles.shared.file(ns.substring(with: range))
                if let spaced = SimpleMarkdown.spacedFile(in: ns, from: range) {
                    range = spaced.range
                    file = spaced.file
                    taken.append(range)
                }
                if let file { link(file, range) }
            }
            for match in SimpleMarkdown.names.matches(in: m.string, range: all) {
                let range = match.range(at: 1)
                if taken.contains(where: { NSIntersectionRange($0, range).length > 0 }) { continue }
                if m.attribute(.link, at: range.location, effectiveRange: nil) != nil { continue }
                if let file = SimpleFiles.shared.file(ns.substring(with: range)) { link(file, range) }
            }
        }
    }
}

/// Markdown tables as agents write them, made whole before parsing: the head
/// row often lacks the cell over the column of row names, so every name sat
/// under the first heading and the table read crooked. A head shorter than
/// the widest row gets empty cells on its left; a short row gets them at its
/// end, as Markdown itself reads it. An empty cell holds a no-break space:
/// the parser gives an empty one no text, and AppKit then lays out the rest
/// of its row as if it were not there, an empty corner cell too.
enum MarkdownTables {
    static let empty = "\u{00A0}"

    static func evened(_ markdown: String) -> String {
        guard markdown.contains("|") else { return markdown }
        var lines = markdown.components(separatedBy: "\n")
        var fence: String?
        var i = 0
        while i < lines.count {
            let trimmed = lines[i].trimmingCharacters(in: .whitespaces)
            if let f = fence {
                if trimmed.hasPrefix(f) { fence = nil }
                i += 1; continue
            }
            if trimmed.hasPrefix("```") || trimmed.hasPrefix("~~~") {
                fence = String(trimmed.prefix(3)); i += 1; continue
            }
            guard i + 1 < lines.count, let head = row(lines[i]), let rule = row(lines[i + 1]),
                  !rule.cells.isEmpty, rule.cells.allSatisfy(isRule), !head.cells.isEmpty else { i += 1; continue }
            var end = i + 2
            var body: [Row] = []
            while end < lines.count, let r = row(lines[end]), r.prefix == head.prefix,
                  !lines[end].trimmingCharacters(in: .whitespaces).isEmpty {
                body.append(r); end += 1
            }
            let width = max(head.cells.count, rule.cells.count, body.map(\.cells.count).max() ?? 0)
            func filled(_ cells: [String]) -> [String] { cells.map { $0.isEmpty ? empty : $0 } }
            let gaps = { (r: Row) in r.cells.count < width || r.cells.contains("") }
            if gaps(head) || rule.cells.count < width {
                lines[i] = head.prefix + line(filled(Array(repeating: "", count: width - head.cells.count) + head.cells))
                lines[i + 1] = rule.prefix + line(Array(repeating: "---", count: width - rule.cells.count) + rule.cells)
            }
            for (k, r) in body.enumerated() where gaps(r) {
                lines[i + 2 + k] = r.prefix + line(filled(r.cells + Array(repeating: "", count: width - r.cells.count)))
            }
            i = end
        }
        return lines.joined(separator: "\n")
    }

    private struct Row { let prefix: String; let cells: [String] }

    /// A line of a table: what stands before it (indent, quote marks) and its
    /// cells; nil without an unescaped pipe.
    private static func row(_ line: String) -> Row? {
        var prefixEnd = line.startIndex
        while prefixEnd < line.endIndex, " \t>".contains(line[prefixEnd]) { prefixEnd = line.index(after: prefixEnd) }
        let prefix = String(line[..<prefixEnd])
        let rest = line[prefixEnd...].trimmingCharacters(in: .whitespaces)
        var cells: [String] = []
        var cell = ""
        var pipes = 0
        var escaped = false
        for ch in rest {
            if escaped { cell.append(ch); escaped = false; continue }
            if ch == "\\" { cell.append(ch); escaped = true; continue }
            if ch == "|" { pipes += 1; cells.append(cell); cell = ""; continue }
            cell.append(ch)
        }
        cells.append(cell)
        guard pipes > 0 else { return nil }
        if rest.hasPrefix("|") { cells.removeFirst() }
        if rest.hasSuffix("|"), !rest.hasSuffix("\\|"), !cells.isEmpty { cells.removeLast() }
        return Row(prefix: prefix, cells: cells.map { $0.trimmingCharacters(in: .whitespaces) })
    }

    private static func isRule(_ cell: String) -> Bool {
        cell.range(of: #"^:?-+:?$"#, options: .regularExpression) != nil
    }

    private static func line(_ cells: [String]) -> String {
        "| " + cells.joined(separator: " | ") + " |"
    }
}

/// Draws the selection in the selection blue whether the text holds the
/// keyboard or not (03.12): grey looked like nothing to copy, while ⌘C in the
/// terminal copies these very words, and while the mouse was still selecting
/// it was grey before it turned blue.
final class SimpleLayoutManager: NSLayoutManager {
    weak var selectionOwner: NSTextView?

    /// AppKit sets the colour before it calls this; `color` only says which.
    override func fillBackgroundRectArray(_ rectArray: UnsafePointer<NSRect>, count rectCount: Int,
                                          forCharacterRange charRange: NSRange, color: NSColor) {
        if let view = selectionOwner, Self.isSelectionColor(color),
           let blue = view.selectedTextAttributes[.backgroundColor] as? NSColor, color != blue,
           view.selectedRanges.contains(where: { NSIntersectionRange($0.rangeValue, charRange).length > 0 }) {
            blue.setFill()
        }
        super.fillBackgroundRectArray(rectArray, count: rectCount, forCharacterRange: charRange, color: color)
    }

    /// The system's selection colours (grey without the keyboard or with the
    /// window behind), never a quote's edge or a tag's ground.
    static func isSelectionColor(_ color: NSColor) -> Bool {
        guard color.type == .catalog else { return false }
        return color.colorNameComponent.lowercased().contains("selected")
    }
}

/// The conversation's text: selectable and copyable; a plain click, typing
/// and a right click go to the terminal under it, so Claude's box keeps the
/// keyboard and its card opens as on the terminal.
final class SimpleTextView: PickableTextView, CursorProviding {
    var onPlainClick: (() -> Void)?
    /// "[Image #N]" was clicked: its picture among the prompt's, and the
    /// window rect of the tag it grows out of.
    var onImageClick: ((PictureRef, NSRect) -> Void)?
    /// The folded steps' line was clicked: its turn's key.
    var onStepsClick: ((String) -> Void)?
    /// A click on the quote of a sent prompt: its words and where it stands.
    var onReplyClick: ((String, Int) -> Void)?
    /// How open a turn's steps are (0 folded, 1 open): the chevron turns
    /// with it, the steps' dots fade with it.
    var foldShown: (String) -> CGFloat = { _ in 0 }
    /// The conversation is drawn for a light terminal.
    var light = false
    /// "[Image #N]" under the pointer: Claude's orange behind it.
    private var hoveredTag: NSRange?
    static var tagGround: NSColor { SimpleLook.claude }
    static let tagInk = Palette.gray(0.1)
    var onKey: ((NSEvent) -> Void)?
    var onRightClick: ((NSEvent) -> Void)?
    /// Words were just picked with the mouse: any older selection elsewhere
    /// in the window (Claude's box) goes, one selection at a time.
    var onSelected: (() -> Void)?
    var onRightRelease: ((NSEvent) -> Void)?
    var dotFont = NSFont.systemFont(ofSize: 13)
    var dotLeft: CGFloat = 14

    override func mouseDown(with event: NSEvent) {
        enclosingCanvasWindow?.pressedInside()
        let p = convert(event.locationInWindow, from: nil)
        if let steps = stepsLine(at: p) { return onStepsClick?(steps.key) ?? () }
        if let reply = replyQuote(at: p) { return onReplyClick?(reply.words, reply.at) ?? () }
        if let tag = imageTag(at: p) {
            if ImageLightbox.mayOpen { onImageClick?(tag.ref, convert(tag.rect, to: nil)) }
            return
        }
        // The keyboard comes here before the mouse selects, not after: the
        // words were grey while they were being picked and turned blue only on
        // the release (03.12). Typing still goes to the terminal (`onKey`).
        window?.makeFirstResponder(self)
        // What Claude writes meanwhile waits for the release.
        hold()
        defer { letGo() }
        super.mouseDown(with: event)
        if selectedRange().length == 0 { return onPlainClick?() ?? () }
        // Words picked: the keyboard stays here, so ⌘C copies just them (29.11),
        // and a selection left in Claude's box no longer answers ⌘C or the
        // card's Copy in their place (03.12, a quote that never copied).
        window?.makeFirstResponder(self)
        onSelected?()
    }

    override func copy(_ sender: Any?) {
        guard let words = Self.copiedWords(of: self) else { return }
        CopyTarget.put(cleanWords?(words) ?? words)
    }

    /// Words that were selected when Claude folded them away: ⌘C still
    /// copies them, until the next press or key.
    var foldedWords: String?

    override func setSelectedRanges(_ ranges: [NSValue], affinity: NSSelectionAffinity, stillSelecting: Bool) {
        foldedWords = nil
        super.setSelectedRanges(ranges, affinity: affinity, stillSelecting: stillSelecting)
    }

    /// The passage as Claude wrote it in its file, paragraphs and lists as
    /// typed (11.12: a list pasted into Telegram had a tab after each number
    /// and no empty line before the next paragraph); nil keeps the words.
    var cleanWords: ((String) -> String?)?

    /// The selected words, a picture's place left out; nil without a selection.
    static func copiedWords(of text: NSTextView) -> String? {
        (paragraphed(text) ?? CopyTarget.selected(in: text) ?? (text as? SimpleTextView)?.foldedWords)?
            // A list item's mark is "1.\t" here, for its column: one space
            // after it, as it is typed.
            .replacingOccurrences(of: #"(?m)^(\d+\.|•|◦)\t"#, with: "$1 ", options: .regularExpression)
    }

    /// The selection with an empty line between paragraphs, as they were
    /// written: here paragraphs part by spacing, not by an empty line, and a
    /// quote of two paragraphs pasted into Telegram as one block (21.12).
    /// Lines of a list or a code block keep one line break.
    static func paragraphed(_ text: NSTextView) -> String? {
        guard let storage = text.textStorage else { return nil }
        let ns = storage.string as NSString
        let picked = text.selectedRanges.map(\.rangeValue).filter { $0.length > 0 && NSMaxRange($0) <= ns.length }
        guard !picked.isEmpty else { return nil }
        func gap(after i: Int) -> Bool {
            let size = (storage.attribute(.font, at: i, effectiveRange: nil) as? NSFont)?.pointSize ?? 13
            let ends = (storage.attribute(.paragraphStyle, at: i, effectiveRange: nil) as? NSParagraphStyle)?.paragraphSpacing ?? 0
            let next = i + 1 < ns.length ? (storage.attribute(.paragraphStyle, at: i + 1, effectiveRange: nil) as? NSParagraphStyle)?.paragraphSpacingBefore ?? 0 : 0
            return max(ends, next) >= size * 0.6
        }
        // UTF-16 units go into the string together: one by one, the two
        // halves of an emoji each became U+FFFD (26.12).
        let parts = picked.map { r -> String in
            var out: [unichar] = []
            for i in r.location..<NSMaxRange(r) {
                let c = ns.character(at: i)
                if c == 0x0A, gap(after: i), out.last != 0x0A, i + 1 < NSMaxRange(r), ns.character(at: i + 1) != 0x0A {
                    out += [0x0A, 0x0A]
                } else if c != 0xFFFC {
                    out.append(c)
                }
            }
            return String(utf16CodeUnits: out, count: out.count)
        }
        let out = parts.joined(separator: "\n")
        return out.isEmpty ? nil : out
    }

    /// Where each turning star goes (the star and the space after it), in
    /// this view, with its font and ink.
    func spinnerPlaces() -> [(rect: NSRect, font: NSFont, ink: NSColor)] {
        guard let lm = layoutManager, let tc = textContainer, let storage = textStorage else { return [] }
        var out: [(NSRect, NSFont, NSColor)] = []
        let origin = textContainerOrigin
        storage.enumerateAttribute(.simpleSpinner, in: NSRange(location: 0, length: storage.length)) { value, range, _ in
            guard let ink = value as? NSColor else { return }
            let chars = NSRange(location: range.location, length: min(2, storage.length - range.location))
            let g = lm.glyphRange(forCharacterRange: chars, actualCharacterRange: nil)
            guard g.length > 0 else { return }
            let line = lm.lineFragmentUsedRect(forGlyphAt: g.location, effectiveRange: nil)
            let box = lm.boundingRect(forGlyphRange: g, in: tc)
            let font = storage.attribute(.font, at: range.location, effectiveRange: nil) as? NSFont ?? .monospacedSystemFont(ofSize: 13, weight: .regular)
            out.append((NSRect(x: box.minX + origin.x, y: line.minY + origin.y, width: box.width, height: line.height).integral, font, ink))
        }
        return out
    }

    /// Where each tile goes: its place in the text, in this view.
    func tilePlaces() -> [(ref: PictureRef, rect: NSRect)] {
        guard let lm = layoutManager, let tc = textContainer, let storage = textStorage else { return [] }
        var out: [(PictureRef, NSRect)] = []
        storage.enumerateAttribute(.simplePicture, in: NSRange(location: 0, length: storage.length)) { value, range, _ in
            guard let ref = PictureRef(value) else { return }
            let g = lm.glyphRange(forCharacterRange: NSRange(location: range.location, length: 1), actualCharacterRange: nil)
            let r = lm.boundingRect(forGlyphRange: g, in: tc).offsetBy(dx: textContainerOrigin.x, dy: textContainerOrigin.y)
            let side = (storage.attribute(.attachment, at: range.location, effectiveRange: nil) as? NSTextAttachment)?.bounds.width ?? r.width
            out.append((ref, NSRect(x: r.minX, y: r.maxY - side, width: side, height: side).integral))
        }
        return out
    }

    func cursor(atWindowPoint point: NSPoint) -> NSCursor? {
        let p = convert(point, from: nil)
        return overTile(p) || imageTag(at: p) != nil || stepsLine(at: p) != nil || replyQuote(at: p) != nil || link(atPoint: p) != nil ? .pointingHand : nil
    }

    /// The folded steps' line under a point: its turn's key and its letters.
    /// The quote at the top of a sent prompt under `p`, if any.
    func replyQuote(at p: NSPoint) -> (words: String, at: Int, range: NSRange)? {
        guard let lm = layoutManager, let tc = textContainer, let storage = textStorage, storage.length > 0 else { return nil }
        let origin = textContainerOrigin
        let g = lm.glyphIndex(for: NSPoint(x: p.x - origin.x, y: p.y - origin.y), in: tc, fractionOfDistanceThroughGlyph: nil)
        let c = lm.characterIndexForGlyph(at: g)
        guard c < storage.length else { return nil }
        var range = NSRange()
        guard let words = storage.attribute(.simpleReplyTo, at: c, longestEffectiveRange: &range,
                                            in: NSRange(location: 0, length: storage.length)) as? String else { return nil }
        let glyphs = lm.glyphRange(forCharacterRange: range, actualCharacterRange: nil)
        let r = lm.boundingRect(forGlyphRange: glyphs, in: tc).offsetBy(dx: origin.x, dy: origin.y).insetBy(dx: -4, dy: -3)
        return r.contains(p) ? (words, range.location, range) : nil
    }

    /// Under the pointer the quote of a sent prompt lights up the way the
    /// reply bar over the box does: its words take the full ink (24.12: no
    /// hover, though a click goes to the words replied to).
    private var hoveredReply: NSRange?
    private func hoverReply(at p: NSPoint?) {
        let now = p.flatMap { replyQuote(at: $0)?.range }
        guard now != hoveredReply, let lm = layoutManager, let storage = textStorage else { return }
        if let old = hoveredReply, NSMaxRange(old) <= storage.length {
            lm.removeTemporaryAttribute(.foregroundColor, forCharacterRange: old)
        }
        hoveredReply = now
        if let now, let ink = storage.attribute(.foregroundColor, at: now.location, effectiveRange: nil) as? NSColor {
            lm.addTemporaryAttributes([.foregroundColor: ink.withAlphaComponent(1)], forCharacterRange: now)
        }
    }

    /// The words moved under a still pointer (built anew, scrolled): the lit
    /// quote is lit again where it now stands, or goes.
    func wordsMoved() {
        if let old = hoveredReply, NSMaxRange(old) <= (textStorage?.length ?? 0) {
            layoutManager?.removeTemporaryAttribute(.foregroundColor, forCharacterRange: old)
        }
        hoveredReply = nil
        guard let window, window.isVisible else { return }
        let p = convert(window.mouseLocationOutsideOfEventStream, from: nil)
        if visibleRect.contains(p), p.x <= visibleRect.maxX - Self.tickStrip, !isCovered(at: window.mouseLocationOutsideOfEventStream) {
            hoverReply(at: p)
        }
    }

    /// Where `words` last stand before `limit`, spaces and line breaks
    /// aside (the view folds lines its own way).
    nonisolated static func find(_ words: String, in string: NSString, before limit: Int) -> NSRange? {
        func skip(_ c: unichar) -> Bool { c == 0xFFFC || c == 0x20 || c == 0x09 || c == 0x0A || c == 0x0D || c == 0xA0 || c == 0x2028 }
        let want = words.utf16.filter { !skip($0) }
        guard !want.isEmpty else { return nil }
        var flat: [unichar] = [], at: [Int] = []
        flat.reserveCapacity(min(limit, string.length))
        for i in 0..<min(limit, string.length) {
            let c = string.character(at: i)
            if !skip(c) { flat.append(c); at.append(i) }
        }
        guard flat.count >= want.count else { return nil }
        var start = flat.count - want.count
        while start >= 0 {
            if flat[start] == want[0], Array(flat[start..<start + want.count]) == want {
                let a = at[start], b = at[start + want.count - 1]
                return NSRange(location: a, length: b - a + 1)
            }
            start -= 1
        }
        return nil
    }

    func stepsLine(at p: NSPoint) -> (key: String, range: NSRange)? {
        guard let lm = layoutManager, let tc = textContainer, let storage = textStorage, storage.length > 0 else { return nil }
        let origin = textContainerOrigin
        let g = lm.glyphIndex(for: NSPoint(x: p.x - origin.x, y: p.y - origin.y), in: tc, fractionOfDistanceThroughGlyph: nil)
        let c = lm.characterIndexForGlyph(at: g)
        guard c < storage.length else { return nil }
        var range = NSRange()
        guard let key = storage.attribute(.simpleSteps, at: c, longestEffectiveRange: &range,
                                          in: NSRange(location: 0, length: storage.length)) as? String else { return nil }
        let glyphs = lm.glyphRange(forCharacterRange: range, actualCharacterRange: nil)
        let r = lm.boundingRect(forGlyphRange: glyphs, in: tc).offsetBy(dx: origin.x, dy: origin.y).insetBy(dx: -4, dy: -3)
        return r.contains(p) ? (key, range) : nil
    }

    /// Under the pointer the folded line brightens, it is a button.
    private var hoveredSteps: NSRange?
    private func hoverSteps(at p: NSPoint?) {
        let now = p.flatMap { stepsLine(at: $0)?.range }
        guard now != hoveredSteps, let lm = layoutManager else { return }
        if let old = hoveredSteps, NSMaxRange(old) <= (textStorage?.length ?? 0) {
            lm.removeTemporaryAttribute(.backgroundColor, forCharacterRange: old)
        }
        hoveredSteps = now
        if let now { lm.addTemporaryAttributes([.backgroundColor: Palette.gray(1, alpha: 0.07)], forCharacterRange: now) }
    }

    /// A picture's tile lies over the text here: the hand, not the I-beam
    /// the text would set on every move under it (29.11).
    func overTile(_ p: NSPoint) -> Bool {
        subviews.contains { $0 is PictureTileView && !$0.isHidden && $0.frame.contains(p) }
    }

    /// "[Image #N]" of a prompt under a point: its picture's key, its letters, where they stand.
    func imageTag(at p: NSPoint) -> (ref: PictureRef, range: NSRange, rect: NSRect)? {
        guard let lm = layoutManager, let tc = textContainer, let storage = textStorage, storage.length > 0 else { return nil }
        let origin = textContainerOrigin
        let g = lm.glyphIndex(for: NSPoint(x: p.x - origin.x, y: p.y - origin.y), in: tc, fractionOfDistanceThroughGlyph: nil)
        let c = lm.characterIndexForGlyph(at: g)
        guard c < storage.length else { return nil }
        var range = NSRange()
        guard let ref = PictureRef(storage.attribute(.simpleImageTag, at: c, longestEffectiveRange: &range,
                                                     in: NSRange(location: 0, length: storage.length))) else { return nil }
        let glyphs = lm.glyphRange(forCharacterRange: range, actualCharacterRange: nil)
        let r = lm.boundingRect(forGlyphRange: glyphs, in: tc).offsetBy(dx: origin.x, dy: origin.y)
        return r.contains(p) ? (ref, range, r) : nil
    }

    /// Lights the tag under the pointer the way the box lights its own.
    private func hoverTag(at p: NSPoint) {
        let now = imageTag(at: p)?.range
        guard now != hoveredTag, let lm = layoutManager else { return }
        if let old = hoveredTag, NSMaxRange(old) <= (textStorage?.length ?? 0) {
            lm.removeTemporaryAttribute(.backgroundColor, forCharacterRange: old)
            lm.removeTemporaryAttribute(.foregroundColor, forCharacterRange: old)
        }
        hoveredTag = now
        if let now {
            lm.addTemporaryAttributes([.backgroundColor: Self.tagGround, .foregroundColor: Self.tagInk], forCharacterRange: now)
        }
    }

    override func mouseExited(with event: NSEvent) {
        hoverSteps(at: nil)
        hoverReply(at: nil)
        hoverTag(at: NSPoint(x: -1000, y: -1000))
        super.mouseExited(with: event)
    }

    /// Moves over the text reach it even when it is not the first responder.
    private var hoverArea: NSTrackingArea?
    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        guard hoverArea == nil else { return }
        let area = NSTrackingArea(rect: .zero, options: [.mouseMoved, .mouseEnteredAndExited, .activeAlways, .inVisibleRect],
                                  owner: self, userInfo: nil)
        addTrackingArea(area)
        hoverArea = area
    }

    /// The first press selects even while Qeepl is behind another app: the
    /// canvas is seen through and clicked into from elsewhere.
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    /// The text cursor everywhere but the strip of the prompt ticks on the
    /// right: there the hand stays, every time (29.11: it flipped to the I-beam).
    static let tickStrip: CGFloat = 30
    override func resetCursorRects() {
        let r = iBeamArea
        if !r.isEmpty { addCursorRect(r, cursor: .iBeam) }
    }

    var iBeamArea: NSRect {
        let r = visibleRect.intersection(bounds)
        return NSRect(x: r.minX, y: r.minY, width: max(0, r.width - Self.tickStrip), height: r.height)
    }

    /// Another view lies over the text here (the pinned prompt, a tick):
    /// its cursor stays, the text sets none (29.11: the hand on the pinned
    /// prompt kept turning into the I-beam).
    func isCovered(at windowPoint: NSPoint) -> Bool {
        guard let content = window?.contentView else { return false }
        let p = content.superview?.convert(windowPoint, from: nil) ?? windowPoint
        guard let hit = content.hitTest(p) else { return false }
        return !(hit === self || hit.isDescendant(of: self))
    }

    override func cursorUpdate(with event: NSEvent) {
        let p = convert(event.locationInWindow, from: nil)
        if p.x > visibleRect.maxX - Self.tickStrip || isCovered(at: event.locationInWindow) { return }
        if overTile(p) || imageTag(at: p) != nil || stepsLine(at: p) != nil || replyQuote(at: p) != nil || link(atPoint: p) != nil { return NSCursor.pointingHand.set() }
        super.cursorUpdate(with: event)
    }

    override func mouseMoved(with event: NSEvent) {
        let p = convert(event.locationInWindow, from: nil)
        if p.x > visibleRect.maxX - Self.tickStrip {
            hoverReply(at: nil)
            return
        }
        if isCovered(at: event.locationInWindow), !overTile(p) {
            hoverSteps(at: nil)
            hoverReply(at: nil)
            return hoverTag(at: NSPoint(x: -1000, y: -1000))
        }
        hoverTag(at: p)
        hoverSteps(at: p)
        hoverReply(at: p)
        if hoveredTag != nil || hoveredSteps != nil || hoveredReply != nil || overTile(p) || link(atPoint: p) != nil { return NSCursor.pointingHand.set() }
        super.mouseMoved(with: event)
    }

    override func keyDown(with event: NSEvent) {
        let mods = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
        if mods.contains(.command) { return super.keyDown(with: event) }
        onKey?(event)
    }

    override func rightMouseDown(with event: NSEvent) { onRightClick?(event) }

    /// Opens a file a link points at (a program shows in Finder); tests put
    /// their own here.
    static var openFile: (URL) -> Void = { OpenLink.file($0) }

    override func clicked(onLink link: Any, at charIndex: Int) {
        if let url = link as? URL, url.isFileURL { return Self.openFile(url) }
        if let url = link as? URL, url.scheme == RemoteFiles.scheme { return RemoteFiles.shared.open(url) }
        super.clicked(onLink: link, at: charIndex)
    }

    func link(atPoint point: NSPoint) -> URL? { linkUnder(convert(point, to: nil))?.url }
    override func rightMouseUp(with event: NSEvent) { onRightRelease?(event) }
    override func menu(for event: NSEvent) -> NSMenu? { nil }

    /// Claude's ● left of each message's first line, as in its terminal.
    override func draw(_ dirtyRect: NSRect) {
        guard let lm = layoutManager, let tc = textContainer, let storage = textStorage, storage.length > 0 else {
            return super.draw(dirtyRect)
        }
        let glyphs = lm.glyphRange(forBoundingRect: dirtyRect.offsetBy(dx: -textContainerOrigin.x, dy: -textContainerOrigin.y), in: tc)
        let chars = lm.characterRange(forGlyphRange: glyphs, actualGlyphRange: nil)
        super.draw(dirtyRect)
        storage.enumerateAttribute(.simpleRule, in: chars) { value, range, _ in
            guard let color = value as? NSColor else { return }
            let line = lm.lineFragmentRect(forGlyphAt: lm.glyphIndexForCharacter(at: range.location), effectiveRange: nil)
            let y = (line.midY + textContainerOrigin.y).rounded() + 0.5
            color.setStroke()
            let path = NSBezierPath()
            path.move(to: NSPoint(x: dotLeft - 1, y: y))
            path.line(to: NSPoint(x: bounds.width - dotLeft + 1, y: y))
            path.lineWidth = 1
            path.stroke()
        }
        storage.enumerateAttribute(.simpleChevron, in: chars) { value, range, _ in
            guard let key = value as? String else { return }
            let g = lm.glyphIndexForCharacter(at: range.location)
            let r = lm.boundingRect(forGlyphRange: NSRange(location: g, length: 1), in: tc)
                .offsetBy(dx: textContainerOrigin.x, dy: textContainerOrigin.y)
            let font = (storage.attribute(.font, at: range.location, effectiveRange: nil) as? NSFont) ?? dotFont
            let line = lm.lineFragmentRect(forGlyphAt: g, effectiveRange: nil)
            let base = line.minY + lm.location(forGlyphAt: g).y + textContainerOrigin.y
            let center = NSPoint(x: r.minX + 4, y: base - font.xHeight / 2)
            let p = foldShown(key)
            let turn = (p * p * (3 - 2 * p)) * .pi / 2
            let path = NSBezierPath()
            for (i, q) in [NSPoint(x: -1.6, y: -3.4), NSPoint(x: 1.8, y: 0), NSPoint(x: -1.6, y: 3.4)].enumerated() {
                let rotated = NSPoint(x: center.x + q.x * cos(turn) - q.y * sin(turn), y: center.y + q.x * sin(turn) + q.y * cos(turn))
                if i == 0 { path.move(to: rotated) } else { path.line(to: rotated) }
            }
            path.lineWidth = 1.3
            path.lineCapStyle = .round
            path.lineJoinStyle = .round
            ((storage.attribute(.simpleSteps, at: max(0, range.location - 1), effectiveRange: nil) != nil
              ? (storage.attribute(.foregroundColor, at: max(0, range.location - 1), effectiveRange: nil) as? NSColor) : nil)
             ?? (light ? Palette.shade : Palette.ink).withAlphaComponent(0.55)).setStroke()
            path.stroke()
        }
        drawStepTimelines(in: chars, storage: storage, layout: lm)
        storage.enumerateAttribute(.simpleDot, in: chars) { value, range, _ in
            guard var color = value as? NSColor else { return }
            if let key = storage.attribute(.simpleFold, at: range.location, effectiveRange: nil) as? String {
                let p = foldShown(key)
                color = color.withAlphaComponent(color.alphaComponent * p * p)
            }
            let mid = dotMiddle(at: range.location, storage: storage, layout: lm)
            let dot = NSAttributedString(string: "●", attributes: [.font: dotGlyphFont, .foregroundColor: color])
            let size = dot.size()
            dot.draw(at: NSPoint(x: dotLeft, y: mid - size.height / 2))
        }
    }

    private var dotGlyphFont: NSFont { Self.dotGlyphFont(size: dotFont.pointSize) }
    /// The ● before a message, for text of `size`.
    static func dotGlyphFont(size: CGFloat) -> NSFont { NSFont.systemFont(ofSize: round(size * 0.62)) }

    /// The ink of the ● from where it is drawn: x from its origin.
    private var dotInk: NSRect { Self.dotInk(dotGlyphFont) }
    static func dotInk(_ glyphFont: NSFont) -> NSRect {
        let font = glyphFont as CTFont
        var chars: [UniChar] = Array("●".utf16)
        var glyphs = [CGGlyph](repeating: 0, count: chars.count)
        guard CTFontGetGlyphsForCharacters(font, &chars, &glyphs, chars.count) else {
            let size = NSAttributedString(string: "●", attributes: [.font: glyphFont]).size()
            return NSRect(x: 0, y: 0, width: size.width, height: size.height * 0.72)
        }
        return CTFontGetBoundingRectsForGlyphs(font, .horizontal, &glyphs, nil, 1)
    }

    /// Where the ● of messages is drawn from, for a look.
    static func dotLeft(_ look: SimpleLook) -> CGFloat { look.side + 1 }

    /// The ink of a short run of text from its origin, a fallback font's
    /// glyph included ("⏺" is not in the mono font).
    static func ink(of string: NSAttributedString) -> NSRect {
        CTLineGetBoundsWithOptions(CTLineCreateWithAttributedString(string), .useGlyphPathBounds)
    }

    /// The middle of the ● of the message starting at `location`, in the view.
    private func dotMiddle(at location: Int, storage: NSTextStorage, layout lm: NSLayoutManager) -> CGFloat {
        let g = lm.glyphIndexForCharacter(at: location)
        let line = lm.lineFragmentRect(forGlyphAt: g, effectiveRange: nil)
        let base = line.minY + lm.location(forGlyphAt: g).y + textContainerOrigin.y
        let font = (storage.attribute(.font, at: location, effectiveRange: nil) as? NSFont) ?? dotFont
        return base - font.xHeight / 2
    }

    /// Steps read as a sequence: a dotted line down from each step's ● to the
    /// next one's (01.12, Kostya: "таймлайн пунктирный"), opened or showing
    /// while Claude works. Opened ones grow in and fade with their fold.
    private func drawStepTimelines(in chars: NSRange, storage: NSTextStorage, layout lm: NSLayoutManager) {
        let all = NSRange(location: 0, length: storage.length)
        var seen = Set<Int>()
        storage.enumerateAttribute(.simpleStepRun, in: chars) { value, range, _ in
            guard let run = value as? Int, seen.insert(run).inserted else { return }
            var whole = NSRange()
            _ = storage.attribute(.simpleStepRun, at: range.location, longestEffectiveRange: &whole, in: all)
            var dots: [(y: CGFloat, color: NSColor, shown: CGFloat)] = []
            var tailTop: CGFloat?
            storage.enumerateAttribute(.simpleDot, in: whole) { value, r, _ in
                guard let color = value as? NSColor else { return }
                let p = (storage.attribute(.simpleFold, at: r.location, effectiveRange: nil) as? String).map(foldShown) ?? 1
                if dots.isEmpty, storage.attribute(.simpleStepTail, at: r.location, effectiveRange: nil) != nil {
                    // Up to the top of the step's line: the room above it stays as it is.
                    let line = lm.lineFragmentRect(forGlyphAt: lm.glyphIndexForCharacter(at: r.location), effectiveRange: nil)
                    tailTop = line.minY + textContainerOrigin.y
                }
                dots.append((dotMiddle(at: r.location, storage: storage, layout: lm), color, p))
            }
            // Through the middle of the ● as drawn, not of its advance: the
            // glyph has room on its right, and the line stood off to that side.
            let ink = dotInk
            let x = dotLeft + ink.midX
            let clear = ink.height / 2 + 3
            // Steps came before this one: a short tail of the same line goes up.
            if let top = tailTop, let first = dots.first, first.y - clear - top >= 3 {
                first.color.withAlphaComponent(first.color.alphaComponent * 0.6 * first.shown * first.shown).setStroke()
                let path = NSBezierPath()
                path.move(to: NSPoint(x: x, y: first.y - clear))
                path.line(to: NSPoint(x: x, y: top))
                path.lineWidth = 2
                path.setLineDash([3, 3], count: 2, phase: 0)
                path.stroke()
            }
            guard dots.count >= 2 else { return }
            for (a, b) in zip(dots, dots.dropFirst()) where b.y - a.y > clear * 2 {
                let p = min(a.shown, b.shown)
                a.color.withAlphaComponent(a.color.alphaComponent * 0.6 * p * p).setStroke()
                let path = NSBezierPath()
                path.move(to: NSPoint(x: x, y: a.y + clear))
                path.line(to: NSPoint(x: x, y: b.y - clear))
                path.lineWidth = 2
                path.setLineDash([3, 3], count: 2, phase: 0)
                path.stroke()
            }
        }
    }
}

/// The conversation in one flipped view: the text and the pictures' tiles.
/// Claude's questions stay its own menu in the terminal under it (01.12).
final class SimpleConversationView: NSView {
    override var isFlipped: Bool { true }

    let text: SimpleTextView
    fileprivate(set) var tiles: [PictureTileView] = []
    /// The turning stars of "✻ Working…" lines, over their letters.
    private(set) var spinners: [CodexSpinnerView] = []
    private var look = SimpleLook(light: false, size: 14, background: Palette.shade, ink: Palette.ink)
    /// Each prompt's band: its top in this view, words and time (the ticks).
    private(set) var prompts: [(y: CGFloat, text: String, at: Date?)] = []
    /// Where the last message of Claude's begins (its ●), from the top.
    private(set) var lastMessageTop: CGFloat?
    override init(frame: NSRect) {
        let storage = NSTextStorage()
        let layout = SimpleLayoutManager()
        storage.addLayoutManager(layout)
        let container = NSTextContainer(size: NSSize(width: frame.width, height: .greatestFiniteMagnitude))
        container.lineFragmentPadding = 0
        container.widthTracksTextView = true
        layout.addTextContainer(container)
        text = SimpleTextView(frame: NSRect(origin: .zero, size: frame.size), textContainer: container)
        layout.selectionOwner = text
        super.init(frame: frame)
        text.isEditable = false
        text.isSelectable = true
        text.drawsBackground = false
        text.isRichText = true
        text.textContainerInset = NSSize(width: 0, height: 12)
        text.isVerticallyResizable = false
        text.isHorizontallyResizable = false
        text.linkTextAttributes = [.cursor: NSCursor.pointingHand]
        addSubview(text)
    }

    required init?(coder: NSCoder) { fatalError("not used") }

    /// Lays the conversation out for this width; returns its height.
    /// Turns whose folded steps the person opened (by `SimpleDocument.stepsKey`).
    var openSteps: Set<String> = []

    /// How far a turn's opened steps are grown in (0…1); missing: all the way.
    var foldProgress: [String: CGFloat] = [:]
    private var builtWidth: CGFloat = 0

    func build(turns: [SimpleTurn], width: CGFloat, look: SimpleLook) -> CGFloat {
        self.look = look
        text.dotFont = .systemFont(ofSize: look.size)
        text.dotLeft = SimpleTextView.dotLeft(look)
        text.light = look.light
        text.selectedTextAttributes = [.backgroundColor: Palette.selection(light: look.light)]
        text.foldShown = { [weak self] key in self?.openSteps.contains(key) == true ? (self?.foldProgress[key] ?? 1) : 0 }
        let doc = SimpleDocument.build(turns, look: look, width: width, open: openSteps)
        // Claude writes while the person selects: what they selected stays
        // selected (it went at every new word, and nothing could be copied).
        if text.textStorage?.isEqual(to: doc) != true {
            let selected = text.selectedRange(), old = selected.length > 0 || quoted != nil ? text.string : ""
            var folded = text.foldedWords
            text.textStorage?.setAttributedString(doc)
            text.wordsMoved()
            // The words replied to stay lit where they went.
            quoted = quoted.flatMap { CopyTarget.moved($0, from: old, to: doc.string) }
            if selected.length > 0 {
                // The words, not their place: steps folded above moved them.
                if let now = CopyTarget.moved(selected, from: old, to: doc.string) {
                    text.setSelectedRange(now)
                } else {
                    folded = (old as NSString).substring(with: selected).replacingOccurrences(of: "\u{FFFC}", with: "")
                    text.setSelectedRange(NSRange(location: 0, length: 0))
                }
            }
            text.foldedWords = folded
        }
        for (key, p) in foldProgress where p < 1 { applyFold(key, p) }
        builtWidth = width
        paintQuoted()
        return relayout()
    }

    /// The words the person replies to (17.12): lit in the theme's main hue
    /// while the reply is open (not as a selection: Костя 17.12), the place
    /// a click on the reply bar goes to.
    private(set) var quoted: NSRange?

    func markQuoted(_ range: NSRange?) {
        let length = (text.string as NSString).length
        if let old = quoted, NSMaxRange(old) <= length {
            text.layoutManager?.removeTemporaryAttribute(.backgroundColor, forCharacterRange: old)
        }
        quoted = range.flatMap { $0.length > 0 && NSMaxRange($0) <= length ? $0 : nil }
        paintQuoted()
    }

    private func paintQuoted() {
        guard let r = quoted, NSMaxRange(r) <= (text.string as NSString).length else { return }
        text.layoutManager?.addTemporaryAttribute(.backgroundColor, value: Palette.quoted(light: look.light), forCharacterRange: r)
    }

    /// Where those words stand in this view, from its top.
    var quotedRect: NSRect? { quoted.flatMap(rect(of:)) }

    private var flashed: NSRange?
    private var flashTimer: Timer?

    /// The words a sent prompt replied to, lit a moment and fading (21.12,
    /// as in Telegram); their place in this view, or nil when they are gone.
    func flashReplied(_ words: String, before limit: Int) -> NSRect? {
        guard let r = SimpleTextView.find(words, in: text.string as NSString, before: limit), let lm = text.layoutManager else { return nil }
        flashTimer?.invalidate()
        if let old = flashed, NSMaxRange(old) <= (text.string as NSString).length {
            lm.removeTemporaryAttribute(.backgroundColor, forCharacterRange: old)
        }
        flashed = r
        let colour = Palette.quoted(light: look.light)
        let base = colour.alphaComponent
        let start = Date()
        lm.addTemporaryAttribute(.backgroundColor, value: colour, forCharacterRange: r)
        flashTimer = Timer.scheduledTimer(withTimeInterval: 1.0 / 30, repeats: true) { [weak self] timer in
            MainActor.assumeIsolated {
                guard let self, let lm = self.text.layoutManager, NSMaxRange(r) <= (self.text.string as NSString).length else { return timer.invalidate() }
                let t = Date().timeIntervalSince(start)
                guard t > 1.2 else { return }
                let k = min(1, (t - 1.2) / 0.6)
                lm.removeTemporaryAttribute(.backgroundColor, forCharacterRange: r)
                if k < 1 {
                    lm.addTemporaryAttribute(.backgroundColor, value: colour.withAlphaComponent(base * (1 - k)), forCharacterRange: r)
                } else {
                    timer.invalidate()
                    self.flashed = nil
                    self.paintQuoted()
                }
            }
        }
        return rect(of: r)
    }

    func rect(of r: NSRange) -> NSRect? {
        guard NSMaxRange(r) <= (text.string as NSString).length,
              let lm = text.layoutManager, let tc = text.textContainer else { return nil }
        lm.ensureLayout(for: tc)
        let glyphs = lm.glyphRange(forCharacterRange: r, actualCharacterRange: nil)
        let box = lm.boundingRect(forGlyphRange: glyphs, in: tc)
            .offsetBy(dx: text.textContainerOrigin.x, dy: text.textContainerOrigin.y)
        return text.convert(box, to: self)
    }

    /// The opened steps of a turn at `p` of their height and ink: each frame
    /// changes only their own paragraphs (the notes' reveal does the same).
    func applyFold(_ key: String, _ p: CGFloat) {
        guard let storage = text.textStorage, let lm = text.layoutManager else { return }
        let all = NSRange(location: 0, length: storage.length)
        let t = p * p * (3 - 2 * p)
        storage.beginEditing()
        storage.enumerateAttribute(.simpleFold, in: all) { value, range, _ in
            guard value as? String == key else { return }
            storage.enumerateAttribute(.simpleFoldStyle, in: range) { value, r, _ in
                guard let style = value as? NSParagraphStyle else { return }
                if t >= 1 { return storage.addAttribute(.paragraphStyle, value: style, range: r) }
                let font = storage.attribute(.font, at: r.location, effectiveRange: nil) as? NSFont ?? .systemFont(ofSize: 14)
                let natural = style.maximumLineHeight > 0 ? style.maximumLineHeight : lm.defaultLineHeight(for: font)
                let m = style.mutableCopy() as! NSMutableParagraphStyle
                m.minimumLineHeight = 0
                m.maximumLineHeight = max(0.01, natural * t)
                m.lineSpacing = style.lineSpacing * t
                m.paragraphSpacing = style.paragraphSpacing * t
                m.paragraphSpacingBefore = style.paragraphSpacingBefore * t
                storage.addAttribute(.paragraphStyle, value: m, range: r)
            }
            storage.enumerateAttribute(.simpleFoldInk, in: range) { value, r, _ in
                guard let ink = value as? NSColor else { return }
                storage.addAttribute(.foregroundColor, value: t >= 1 ? ink : ink.withAlphaComponent(ink.alphaComponent * t * t), range: r)
            }
        }
        storage.endEditing()
    }

    /// Lays out what the text holds now; returns the conversation's height.
    @discardableResult
    func relayout() -> CGFloat {
        let width = builtWidth
        text.frame = NSRect(x: 0, y: 0, width: width, height: 10)
        text.textContainer?.containerSize = NSSize(width: width, height: .greatestFiniteMagnitude)
        guard let lm = text.layoutManager, let tc = text.textContainer else { return 0 }
        lm.ensureLayout(for: tc)
        let used = lm.usedRect(for: tc)
        let textHeight = ceil(used.maxY + text.textContainerInset.height * 2)
        text.frame.size.height = textHeight
        prompts = []
        guard let doc = text.textStorage else { return 0 }
        doc.enumerateAttribute(.simplePrompt, in: NSRange(location: 0, length: doc.length)) { value, range, _ in
            guard let meta = value as? PromptMeta else { return }
            let r = lm.lineFragmentRect(forGlyphAt: lm.glyphIndexForCharacter(at: range.location), effectiveRange: nil)
            prompts.append((r.minY + text.textContainerInset.height, meta.text, meta.at))
        }
        lastMessageTop = nil
        doc.enumerateAttribute(.simpleDot, in: NSRange(location: 0, length: doc.length), options: .reverse) { value, range, stop in
            guard value != nil else { return }
            let r = lm.lineFragmentRect(forGlyphAt: lm.glyphIndexForCharacter(at: range.location), effectiveRange: nil)
            lastMessageTop = r.minY + text.textContainerInset.height
            stop.pointee = true
        }
        placeTiles()
        placeSpinners()
        return textHeight + 10
    }

    private func placeSpinners() {
        let places = text.spinnerPlaces()
        while spinners.count > places.count { spinners.removeLast().removeFromSuperview() }
        while spinners.count < places.count {
            let spinner = CodexSpinnerView()
            spinner.background = .clear
            text.addSubview(spinner)
            spinners.append(spinner)
        }
        for (spinner, place) in zip(spinners, places) {
            spinner.font = place.font
            spinner.ink = place.ink
            spinner.setFrameIfChanged(place.rect)
        }
    }
}

extension SimpleConversationView {
    /// The tiles over their places in the text, the same views kept while
    /// the conversation grows.
    func placeTiles() {
        let places = text.tilePlaces()
        while tiles.count > places.count { tiles.removeLast().removeFromSuperview() }
        while tiles.count < places.count {
            let tile = PictureTileView()
            tile.onOpen = { [weak self] t in
                guard let self, let window = self.window else { return }
                self.open(t.ref, from: t.convert(t.bounds, to: nil), in: window)
            }
            text.addSubview(tile)
            tiles.append(tile)
        }
        for (tile, place) in zip(tiles, places) {
            if tile.frame != place.rect { tile.frame = place.rect }
            tile.show(place.ref, edge: look.outline)
        }
    }

    /// Where the tile of a picture is in the window now, if it is in sight.
    func windowRect(of ref: PictureRef) -> NSRect? {
        guard window != nil, !isHiddenOrHasHiddenAncestor,
              let tile = tiles.first(where: { $0.ref == ref }), text.visibleRect.intersects(tile.frame) else { return nil }
        return tile.convert(tile.bounds, to: nil)
    }

    /// The prompt's pictures over the canvas, from this one; each flies back
    /// to its tile, or where it came from when the tile is out of sight.
    func open(_ ref: PictureRef, from start: NSRect, in window: NSWindow) {
        let shown = ref.keys.enumerated().compactMap { i, k in SimpleImages.shared.image(k).map { (i, $0) } }
        guard let at = shown.firstIndex(where: { $0.0 == ref.index }) else { return }
        let captions = shown.map { ref.tags.indices.contains($0.0) ? ref.tags[$0.0] : "" }
        ImageLightbox.show(gallery: shown.map(\.1), keys: shown.map { ref.keys[$0.0] }, at: at, from: start, in: window,
                           captions: captions) { [weak self] i in
            guard shown.indices.contains(i) else { return nil }
            return self?.windowRect(of: PictureRef(index: shown[i].0, keys: ref.keys, tags: ref.tags)) ?? (i == at ? start : nil)
        }
    }
}

/// The simple view over the top of a Claude terminal: the conversation on
/// the terminal's own background. Its scrolling belongs to the driver: the
/// conversation and Claude's bottom under it move as one, as in a terminal
/// (29.11: the box stood still while the words above it scrolled).
/// The words the person replies to, over Claude's box (0.4.419, as a reply
/// waits over the field in Telegram): a line of the theme's colour, the words
/// beside it, two lines at most, and a cross that drops the quote. The same
/// line and words stand at the top of the prompt once it went.
final class SimpleReplyBar: NSView {
    static let line: CGFloat = 3
    static let gap: CGFloat = 12
    static let lines = 2
    static let pad: CGFloat = 6
    var onClose: (() -> Void)?
    /// A click on the words: the conversation goes to the place replied to (17.12).
    var onOpen: (() -> Void)?
    private(set) var words = ""
    private var look: SimpleLook?
    /// The pointer is over the words: they light up, a click goes to them.
    private(set) var hovered = false { didSet { if hovered != oldValue { needsDisplay = true } } }
    private var top: CGFloat { bounds.height }
    private let close = IconButton(symbol: IconButton.closeSymbol, label: L("Remove the quote"), motion: .turn, pointSize: IconButton.closePointSize)

    override init(frame: NSRect) {
        super.init(frame: frame)
        close.onClick = { [weak self] in self?.onClose?() }
        addSubview(close)
    }

    required init?(coder: NSCoder) { fatalError("not used") }

    func show(_ words: String, look: SimpleLook) {
        guard words != self.words || look != self.look else { return }
        self.words = words
        self.look = look
        measured = nil
        close.tint = look.dim
        needsDisplay = true
        needsLayout = true
    }

    private func attributed(_ look: SimpleLook) -> NSAttributedString {
        let p = NSMutableParagraphStyle()
        p.lineHeightMultiple = 1.08
        p.lineBreakMode = .byWordWrapping
        // One paragraph: the quote's own line breaks would spend its two lines.
        let flat = words.components(separatedBy: .newlines).map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }.joined(separator: " ")
        return NSAttributedString(string: flat, attributes: [.font: look.bodyFont, .foregroundColor: look.note, .paragraphStyle: p])
    }

    private func textRect(width: CGFloat, look: SimpleLook) -> NSRect {
        let x = look.side + Self.line + Self.gap
        return NSRect(x: x, y: Self.pad, width: max(40, width - x - look.side - 24 - 8), height: 0)
    }

    /// Its height at this width: the words' lines, two at most.
    func height(width: CGFloat) -> CGFloat {
        guard let look else { return 0 }
        if let measured, measured.width == width, measured.words == words { return measured.height }
        let r = textRect(width: width, look: look)
        let all = attributed(look).boundingRect(with: NSSize(width: r.width, height: 10_000), options: [.usesLineFragmentOrigin]).height
        let font = look.bodyFont
        let one = ceil((font.ascender - font.descender + font.leading) * 1.08)
        let height = ceil(min(all, one * CGFloat(Self.lines))) + Self.pad * 2
        measured = (width, words, height)
        return height
    }
    private var measured: (width: CGFloat, words: String, height: CGFloat)?

    override func layout() {
        super.layout()
        guard let look else { return }
        close.frame = NSRect(x: bounds.width - look.side - 24, y: (top - 24) / 2, width: 24, height: 24)
    }

    override func draw(_ dirtyRect: NSRect) {
        guard let look else { return }
        look.background.setFill()
        bounds.fill()
        let r = textRect(width: bounds.width, look: look)
        let text = NSRect(x: r.minX, y: Self.pad, width: r.width, height: top - Self.pad * 2)
        SimpleLook.claude.setFill()
        NSRect(x: look.side, y: Self.pad - 1, width: Self.line, height: text.height + 2).fill()
        let words = NSMutableAttributedString(attributedString: attributed(look))
        if hovered { words.addAttribute(.foregroundColor, value: look.ink, range: NSRange(location: 0, length: words.length)) }
        words.draw(with: text, options: [.usesLineFragmentOrigin, .truncatesLastVisibleLine])
    }

    // MARK: Hover and click: to the words replied to

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        for area in trackingAreas { removeTrackingArea(area) }
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .mouseMoved, .cursorUpdate, .activeAlways, .inVisibleRect],
                                       owner: self, userInfo: nil))
    }

    /// Over the words, not over the ✕.
    private func overWords(_ event: NSEvent) -> Bool {
        let p = convert(event.locationInWindow, from: nil)
        return bounds.contains(p) && !close.frame.insetBy(dx: -4, dy: -4).contains(p) && onOpen != nil
    }

    override func mouseEntered(with event: NSEvent) { hovered = overWords(event) }
    override func mouseMoved(with event: NSEvent) { hovered = overWords(event) }
    override func mouseExited(with event: NSEvent) { hovered = false }
    override func cursorUpdate(with event: NSEvent) {
        if overWords(event) { NSCursor.pointingHand.set() } else { super.cursorUpdate(with: event) }
    }
    override func mouseDown(with event: NSEvent) {}
    override func mouseUp(with event: NSEvent) {
        if overWords(event) { onOpen?() }
    }

    override var isFlipped: Bool { true }
}

final class SimpleClaudeView: NSView {
    /// "Reading the conversation…" stands here until its file is read: a
    /// sleeping window does not take that into its picture, it would stay there.
    var isReading = false
    let conversation = SimpleConversationView()
    /// A queued prompt's "send now" or "edit" was clicked.
    var onQueued: ((String) -> Void)?
    private let clip = NSClipView()
    private var turns: [SimpleTurn] = []
    private var look: SimpleLook?
    private var builtWidth: CGFloat = -1
    private var themeObserver: NSObjectProtocol?
    private var filesObserver: NSObjectProtocol?
    /// The names in these words that gave no file when they were laid out.
    private(set) var plainNames: Set<String> = []
    /// How many times the words were laid out (tests).
    private(set) var builds = 0
    /// Lays the words out again for the files found since.
    func redrawLinks() { if look != nil { rebuild() } }
    private var rebuildWaits = false
    /// The folder Claude works in: names it writes are looked for there.
    var folder: () -> String? = { nil }
    /// The window, when Claude runs on another machine (a mirror, ssh): its
    /// full paths are files there, copied here by a click (`RemoteFiles`).
    var remoteWindow: () -> String? = { nil }

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        conversation.text.onLetGo = { [weak self] in if self?.rebuildWaits == true { self?.rebuild() } }
        // A file Spotlight found for a name in this conversation: its link.
        filesObserver = NotificationCenter.default.addObserver(forName: SimpleFiles.found, object: nil, queue: .main) { [weak self] note in
            let names = note.object as? Set<String> ?? []
            MainActor.assumeIsolated {
                guard let self, self.look != nil, !self.plainNames.isDisjoint(with: names) else { return }
                LinkRedraws.add(self)
            }
        }
        // The laid out words carry the theme's accents: lay them out again when it changes.
        themeObserver = NotificationCenter.default.addObserver(forName: .qeeplColorThemeChanged, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { if self?.look != nil { self?.rebuild() } }
        }
        clip.drawsBackground = false
        clip.documentView = conversation
        clip.frame = bounds
        addSubview(clip)
        conversation.text.onStepsClick = { [weak self] key in
            if key == SimpleDocument.sendQueuedKey || key == SimpleDocument.editQueuedKey { self?.onQueued?(key) } else { self?.toggleSteps(key) }
        }
    }

    /// The room over a short conversation (right after /clear it is most of
    /// the window) is the conversation's too: a click there comes back to the
    /// terminal, a drag picks words, the right button has the terminal's
    /// card. Until 14.12 nobody took them and the canvas under the window did.
    override func hitTest(_ point: NSPoint) -> NSView? {
        let hit = super.hitTest(point)
        return hit === clip || hit === conversation ? self : hit
    }
    override func mouseDown(with event: NSEvent) { conversation.text.mouseDown(with: event) }
    override func mouseDragged(with event: NSEvent) {}
    override func mouseUp(with event: NSEvent) {}
    override func rightMouseDown(with event: NSEvent) { conversation.text.rightMouseDown(with: event) }
    override func rightMouseUp(with event: NSEvent) { conversation.text.rightMouseUp(with: event) }
    /// As on the words: the first press works with another app in front.
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    /// A turn's steps grow in under their line and fold away again (29.11:
    /// smoothly both ways); the words below follow frame by frame.
    static let foldDuration: CFTimeInterval = 0.26
    private(set) var foldTimer: Timer?
    private var foldTargets: [String: CGFloat] = [:]
    private var foldTick: CFTimeInterval = 0

    func toggleSteps(_ key: String) {
        let opening = !conversation.openSteps.contains(key) || foldTargets[key] == 0
        if opening, !conversation.openSteps.contains(key) {
            conversation.openSteps.insert(key)
            conversation.foldProgress[key] = 0
            rebuild()
        } else if !opening, conversation.foldProgress[key] == nil {
            conversation.foldProgress[key] = 1
        }
        foldTargets[key] = opening ? 1 : 0
        guard foldTimer == nil else { return }
        foldTick = CACurrentMediaTime()
        // A view gone with its steps half open left the timer ticking for
        // good (26.12): it stops with the view.
        let timer = Timer(timeInterval: 1.0 / 60, repeats: true) { [weak self] timer in
            MainActor.assumeIsolated {
                guard let self else { return timer.invalidate() }
                self.stepFold()
            }
        }
        RunLoop.main.add(timer, forMode: .common)
        foldTimer = timer
    }

    private func stepFold() {
        let now = CACurrentMediaTime()
        let step = CGFloat((now - foldTick) / Self.foldDuration)
        foldTick = now
        var finished: [String] = []
        for (key, target) in foldTargets {
            let current = conversation.foldProgress[key] ?? 1
            let next = target > current ? min(target, current + step) : max(target, current - step)
            conversation.foldProgress[key] = next
            conversation.applyFold(key, next)
            if next == target { finished.append(key) }
        }
        let old = contentHeight
        contentHeight = conversation.relayout()
        // The steps open and fold under their line, which stays where it was
        // clicked, scrolled back or not (30.11: they opened upwards, folded
        // downwards, and the line had to be looked for each time).
        if old > 0, contentHeight != old { onFold?(contentHeight - old) }
        applyLift()
        conversation.text.needsDisplay = true
        for key in finished {
            let target = foldTargets.removeValue(forKey: key)
            conversation.foldProgress.removeValue(forKey: key)
            if target == 0 {
                conversation.openSteps.remove(key)
                let before = contentHeight
                rebuild()
                if contentHeight != before { onFold?(contentHeight - before) }
            }
        }
        if foldTargets.isEmpty {
            foldTimer?.invalidate()
            foldTimer = nil
        }
    }

    required init?(coder: NSCoder) { fatalError("not used") }

    deinit {
        if let themeObserver { NotificationCenter.default.removeObserver(themeObserver) }
        if let filesObserver { NotificationCenter.default.removeObserver(filesObserver) }
    }

    /// The conversation's height, laid out.
    private(set) var contentHeight: CGFloat = 0
    private var picturesShown = 0
    /// How far the conversation is scrolled back from its end, in points.
    var lifted: CGFloat = 0 { didSet { if lifted != oldValue { applyLift(); enclosingCanvasWindow?.markPictureStale() } } }
    /// Room kept empty under the conversation's end, where Claude's "✻" line
    /// stands while it works: the end stays put as the line comes and goes.
    var bottomPad: CGFloat = 0 { didSet { if bottomPad != oldValue { applyLift(); enclosingCanvasWindow?.markPictureStale() } } }
    /// Claude's box stands over the conversation while the person reads
    /// back: the quote stays on it instead of going down with the words.
    var boxFloats = false { didSet { if boxFloats != oldValue { applyLift() } } }

    /// The reply bar right over Claude's box, under Claude's working line
    /// and the room kept for it (11.12: it stood over that room, high above
    /// the box, and over the "✻" line while Claude worked).
    private(set) var replyBar: SimpleReplyBar?
    /// Claude's working line drawn again over the reply bar: with a quote the
    /// view covers the rows down to Claude's box, that line's too.
    let quoteLine = SpinnerLineView()
    /// Where that line stands over the bar (its bottom and height); nil
    /// without a line.
    var quoteLineSpot: (bottom: CGFloat, height: CGFloat)? {
        didSet { if quoteLineSpot?.bottom != oldValue?.bottom || quoteLineSpot?.height != oldValue?.height { applyLift() } }
    }
    /// The ✕ of the reply bar was pressed.
    var onQuoteClosed: (() -> Void)?
    /// The reply bar's words were clicked.
    var onQuoteOpened: (() -> Void)?
    /// The bar went away: Claude's own rows over its box show again.
    var onQuoteGone: (() -> Void)?
    /// The room the bar takes, growing and shrinking with it.
    private var quoteRoom: CGFloat = 0
    private var quoteTarget: CGFloat = 0
    private(set) var quoteTimer: Timer?
    static let quoteDuration: CFTimeInterval = 0.22

    /// Shows the words replied to over Claude's box, or takes them away; the
    /// conversation's end moves up and down with the bar.
    func showQuote(_ words: String?) {
        if let words, let look {
            let bar = replyBar ?? {
                let b = SimpleReplyBar(frame: .zero)
                b.onClose = { [weak self] in self?.onQuoteClosed?() }
                b.onOpen = { [weak self] in self?.onQuoteOpened?() }
                addSubview(b)
                replyBar = b
                return b
            }()
            bar.show(words, look: look)
            quoteTarget = bar.height(width: bounds.width)
        } else {
            quoteTarget = 0
        }
        guard quoteRoom != quoteTarget else { return applyLift() }
        if NSWorkspace.shared.accessibilityDisplayShouldReduceMotion || window == nil {
            quoteRoom = quoteTarget
            finishQuote()
            return
        }
        guard quoteTimer == nil else { return }
        var last = CACurrentMediaTime()
        let timer = Timer(timeInterval: 1.0 / 60, repeats: true) { [weak self] timer in
            MainActor.assumeIsolated {
                guard let self else { return timer.invalidate() }
                let now = CACurrentMediaTime()
                let full = max(1, self.replyBar?.height(width: self.bounds.width) ?? 1)
                let step = CGFloat((now - last) / Self.quoteDuration) * full
                last = now
                self.quoteRoom = self.quoteTarget > self.quoteRoom ? min(self.quoteTarget, self.quoteRoom + step)
                                                                     : max(self.quoteTarget, self.quoteRoom - step)
                self.applyLift()
                if self.quoteRoom == self.quoteTarget { self.finishQuote() }
            }
        }
        RunLoop.main.add(timer, forMode: .common)
        quoteTimer = timer
    }

    private func finishQuote() {
        quoteTimer?.invalidate()
        quoteTimer = nil
        if quoteTarget == 0, replyBar != nil {
            replyBar?.removeFromSuperview()
            replyBar = nil
            onQuoteGone?()
        }
        applyLift()
        enclosingCanvasWindow?.markPictureStale()
    }

    /// The conversation grew while scrolled back: the driver keeps the words
    /// in sight where they were.
    var onGrow: ((CGFloat) -> Void)?
    /// Steps opened or folded by this much: the driver scrolls as much, so
    /// what is above them stays put.
    var onFold: ((CGFloat) -> Void)?

    /// Each prompt's band top in the conversation, and its words and time.
    var prompts: [(y: CGFloat, text: String, at: Date?)] { conversation.prompts }
    /// Where Claude's last message begins in the conversation.
    var lastMessageTop: CGFloat? { conversation.lastMessageTop }

    /// Its clip and conversation, for `SimpleViewDriver.state` (01.12).
    var geometryReport: String {
        String(format: "bounds %.1fx%.1f clip %.1f,%.1f %.1fx%.1f origin %.1f conv %.1f,%.1f %.1fx%.1f origin %.1f",
               bounds.width, bounds.height, clip.frame.minX, clip.frame.minY, clip.frame.width, clip.frame.height,
               clip.bounds.minY, conversation.frame.minX, conversation.frame.minY, conversation.frame.width,
               conversation.frame.height, conversation.bounds.minY)
    }

    /// Shows this conversation; nothing is laid out again when it is the same.
    func show(turns: [SimpleTurn], look: SimpleLook) {
        // A picture that came from the other Mac after its words: laid out again.
        let pictures = turns.reduce(0) { n, t in n + t.images.filter(SimpleImages.shared.has).count }
        guard turns != self.turns || look != self.look || bounds.width != builtWidth
                || pictures != picturesShown else { return }
        picturesShown = pictures
        self.turns = turns
        self.look = look
        layer?.backgroundColor = look.background.cgColor
        rebuild()
    }

    override func setFrameSize(_ newSize: NSSize) {
        let widthChanged = newSize.width != frame.width
        super.setFrameSize(newSize)
        clip.frame = bounds
        if widthChanged, look != nil { rebuild() } else { applyLift() }
    }

    private func rebuild() {
        enclosingCanvasWindow?.markPictureStale()
        guard let look else { return }
        // The person is picking words in it: the text stays as it is until
        // they let go, then shows all that came meanwhile.
        if conversation.text.isHeld {
            rebuildWaits = true
            return applyLift()
        }
        rebuildWaits = false
        let old = contentHeight
        builtWidth = bounds.width
        builds += 1
        SimpleFiles.folder = folder()
        SimpleFiles.remoteWindow = remoteWindow()
        SimpleFiles.missed = []
        contentHeight = conversation.build(turns: turns, width: bounds.width, look: look)
        plainNames = SimpleFiles.missed ?? []
        SimpleFiles.missed = nil
        SimpleFiles.folder = nil
        SimpleFiles.remoteWindow = nil
        if lifted > 0, old > 0, contentHeight > old { onGrow?(contentHeight - old) }
        // A new width or theme: the reply bar takes its new height at once.
        if let bar = replyBar, quoteTarget > 0 {
            bar.show(bar.words, look: look)
            let h = bar.height(width: bounds.width)
            if quoteTimer == nil { quoteRoom = h }
            quoteTarget = h
        }
        applyLift()
    }

    /// The conversation's end sits at the view's bottom, `lifted` points
    /// further down while the person reads back; a short one sits right
    /// above Claude's box.
    /// Negative `lifted`: the conversation's end stands that far above the
    /// view's bottom (the view already covers Claude's "✻" line under it).
    /// The room under the conversation's end: Claude's line, the quote.
    private var endPad: CGFloat {
        // Without Claude's line the quote takes the room kept for it: the
        // conversation's end moves up only by what the quote needs more.
        max(0, -lifted) + (quoteLineSpot == nil ? max(bottomPad, quoteRoom) : bottomPad + quoteRoom)
    }
    /// The conversation's part of the view, over the room under its end.
    var shownHeight: CGFloat { bounds.height - endPad }
    /// Where the conversation may draw (tests).
    var conversationClip: NSRect { clip.frame }

    private func applyLift() {
        let floor = max(0, -lifted)
        let pad = endPad, back = max(0, lifted)
        // Read back, the quote and Claude's line over it go down with the
        // conversation's end, as Claude's own rows do (11.12: they stood on
        // the window's bottom and the words scrolled under them).
        let sink = boxFloats ? 0 : back
        if let bar = replyBar {
            // The bar rises from Claude's box and shows as it does; the room
            // for Claude's line and the conversation's end go up with it.
            let full = max(1, bar.height(width: bounds.width))
            let frame = NSRect(x: 0, y: floor + quoteRoom - full - sink, width: bounds.width, height: full)
            if bar.frame != frame { bar.frame = frame }
            bar.alphaValue = min(1, quoteRoom / full)
        }
        if let spot = quoteLineSpot, replyBar != nil, !boxFloats {
            if quoteLine.superview !== self { addSubview(quoteLine) }
            quoteLine.setFrameIfChanged(NSRect(x: 0, y: floor + quoteRoom + spot.bottom - sink, width: bounds.width, height: spot.height))
            quoteLine.isHidden = false
        } else {
            quoteLine.isHidden = true
        }
        // The conversation ends inside the bar, not on its edge: on a zoomed
        // canvas the two edges shared a pixel, and the words read back showed
        // in a hairline under the bar (17.12).
        var clipFrame = bounds
        if let bar = replyBar, bar.alphaValue >= 1, bar.frame.midY > 0 {
            clipFrame.origin.y = bar.frame.midY
            clipFrame.size.height = max(0, bounds.height - bar.frame.midY)
        }
        if clip.frame != clipFrame { clip.frame = clipFrame }
        let shown = bounds.height - pad
        let offset = max(0, shown - contentHeight)
        let frame = NSRect(x: 0, y: 0, width: bounds.width, height: max(contentHeight + pad, bounds.height))
        let origin = NSPoint(x: 0, y: -offset)
        let moved = conversation.frame != frame || conversation.bounds.origin != origin
        conversation.frame = frame
        conversation.setBoundsOrigin(origin)
        if moved { conversation.needsDisplay = true }
        let top = max(0, contentHeight - shown - back)
        clip.setBoundsOrigin(NSPoint(x: 0, y: offset > 0 ? 0 : top))
        // Scrolling only moves the clip: nothing to draw again (30.11: the
        // whole conversation was drawn anew on every step of the wheel).
    }
}

/// Runs the simple view over one terminal, of this Mac or a mirror of the
/// other Mac's: four times a second it looks at Claude's bottom on the screen
/// and at the conversation, and lays the view over the rest. Work happens
/// only when the output, the conversation or the window changed.
@MainActor
final class SimpleViewDriver {
    let view = SimpleClaudeView()
    private unowned let terminal: TerminalView
    /// ⌘A and Shift+arrows in Claude's box.
    private(set) var selection: InputSelection!
    private unowned let marks: PromptMarksView
    /// Wanted at all (Settings, the window's card).
    var enabled: () -> Bool = { false }
    /// Changes whenever the picture may: output, the conversation, the agent's state.
    var stamp: () -> String = { "" }
    /// The conversation; nil when no Claude runs here.
    var turns: () -> [SimpleTurn]? = { nil }
    /// The conversation is being read from its file on another thread.
    var reading: () -> Bool = { false }
    /// Prompts waiting in Claude's queue, whole (from its file, on this Mac).
    var queuedWhole: () -> [String] = { [] }
    /// Codex's subscription limits for its line under the box (0.4.285).
    var codexStatus: () -> ClaudeStatus? = { nil }
    let codexFooter = CodexFooterView()
    /// Codex's "• Working" bullet, turning (30.11), and its row.
    let codexSpinner = CodexSpinnerView()
    private var codexWorking: Int?
    /// The model Codex's line began with last time: found by it wherever it is.
    private var footerModel: String?
    /// Covers what Claude prints under its two lines ("Image in clipboard ·
    /// ctrl+v to paste", "ctrl+y to paste deleted text"): the air row under its
    /// bottom showed them (30.11), from this row down.
    let hintCover = HintCoverView()
    private var hintsFrom: Int?
    /// Claude's working line kept to one row when Claude wraps it (10.12).
    let spinnerLine = SpinnerLineView()
    /// The rows of a wrapped working line: where it starts and how many.
    private var spinnerSpan: (row: Int, rows: Int)?
    private var footerFound: (row: Int, model: String)?
    var light: () -> Bool = { false }
    /// Keys to the terminal: an answer picked from Claude's menu.
    var send: (Data) -> Void = { _ in }
    /// Claude is in a turn (working or asking): only then is a menu at its
    /// bottom Claude's question. A menu opened at rest is the person's own
    /// command (/model, /resume) and stays Claude's list (29.11).
    var inTurn: () -> Bool = { true }
    /// The shell has the terminal again: the agent quit (local windows know
    /// it from the process; the other Mac's copies by Claude's goodbye).
    var agentQuit: () -> Bool = { false }
    /// The program this window starts again (a thaw, a restore), until its
    /// screen is up: Claude prints the whole old conversation first, and the
    /// raw terminal scrolled through it under nothing (10.12).
    var starting: () -> String? = { nil }
    /// The Codex version here when its conversation file is found (0.4.280):
    /// a Codex screen the view cannot read is then worth an error.
    var codexVersion: () -> String? = { nil }
    /// Words copied off the conversation, as Claude's file has them
    /// (`CleanCopy.fromTranscript`); nil when the file does not hold them.
    var copyFromFile: (String) -> String? = { _ in nil }
    private var unknownSince: Date?
    private var reportedUnknown = false

    /// Codex's file is read but its screen is not, for half a minute out of a
    /// turn: Codex changed its screen. One error per window, with the version,
    /// so the version that broke the view is known; the plain terminal shows.
    private func noteUnknownBottom() {
        guard !reportedUnknown, let version = codexVersion(), !inTurn() else { unknownSince = nil; return }
        let since = unknownSince ?? Date()
        unknownSince = since
        guard Date().timeIntervalSince(since) >= 30 else { return }
        reportedUnknown = true
        Log.error("simple", "\(label()) Codex \(version): its screen is not read, the plain terminal shows")
    }
    private var seen = ""
    /// The question Claude cut to the window that the view opened on.
    private var openedOnQuestion: String?
    /// Terminal rows the view covers, from the top.
    private var coveredRows = 0
    /// Rows of those under the conversation's end: kept for Claude's line.
    private var padRows = 0
    /// Claude's "✻" line and the empty row under it, over its box. The
    /// conversation ends that high whether the line shows or not (03.12:
    /// "the chat still jerks because that line goes away"; 0.4.288 only held
    /// the jump back a moment).
    static let spinnerRoom = 2
    /// The longest line Claude shows at work: "✻ Perambulating… (running
    /// PostToolUse hooks… 1/2 · 16m 12s · ↓ 49.6k tokens · thought for 12s)".
    static let longestLine = 98

    /// The room over Claude's box while a turn is open: its line as many rows
    /// as it can wrap to in this width, and the empty row under it (05.12:
    /// the line wrapped onto a second row at every tool call, while its
    /// hooks ran, and the view covered its first row for a moment, so it kept
    /// going away; following it moved the whole conversation).
    static func room(open: Bool, cols: Int) -> Int {
        guard open, cols > 0 else { return spinnerRoom }
        let rows = (longestLine + cols - 1) / cols
        return min(4, max(spinnerRoom, rows + 1))
    }
    /// How long Claude's line may be away while it works before ours stands in.
    static var lineGrace: TimeInterval = 2.5
    private var lineGoneSince: Date?
    /// The stand-in is due: the next tick looks again, output or not.
    private var lineWaits = false
    /// Claude redraws the whole screen after a resize or a font change: its
    /// box vanishes or sits lower for a moment. Right after such a change the
    /// view waits this long before it covers more (it jumped for seconds,
    /// 0.4.247); otherwise it covers at once, so Claude's raw output never
    /// shows above its box (it did for a second at every answer). Covering
    /// less (the box grew) is always at once.
    static let settle: TimeInterval = 1.2
    /// Rows the room over Claude's box grew by in this turn, up to `maxGrownRoom`.
    private var grownRoom = 0
    static let maxGrownRoom = 4
    private var pendingSince: Date?
    /// Rows, columns and font when last seen, and when they last changed.
    private var geometry = ""
    private var geometryChangedAt = Date.distantPast
    /// Blank rows under Claude's bottom: the one Claude leaves, and more when
    /// its box got shorter (Option+Enter lines taken back) and Claude does not
    /// move the rest down. The terminal is moved down by them, so the box
    /// always sits at the bottom.
    private var blankRows = 0
    /// Claude's box on the screen: its upper and lower rule rows. Over the
    /// conversation only the box comes up, not the line above it or the
    /// status lines under it (09.12).
    private var boxRules: (upper: Int, lower: Int, list: Int?)?
    /// Where the terminal was put last, and by how much it was moved down.
    private var movedFrame: NSRect?
    private var moved: CGFloat = 0

    init(terminal: TerminalView, marks: PromptMarksView, in host: NSView) {
        self.terminal = terminal
        self.marks = marks
        view.isHidden = true
        let text = view.conversation.text
        text.onPlainClick = { [weak terminal] in terminal?.window?.makeFirstResponder(terminal) }
        text.onKey = { [weak terminal, weak text] event in
            guard let terminal else { return }
            text?.foldedWords = nil
            terminal.window?.makeFirstResponder(terminal)
            terminal.keyDown(with: event)
        }
        (terminal as? PaneTerminalView)?.simpleSelection = { [weak self] in
            guard let self, self.isShown else { return nil }
            return self.spinnerLine.pickedWords ?? self.view.quoteLine.pickedWords
                ?? SimpleTextView.copiedWords(of: self.view.conversation.text)
        }
        (terminal as? PaneTerminalView)?.simpleCopy = { [weak self] words in self?.copyFromFile(words) ?? words }
        text.cleanWords = { [weak self] words in self?.copyFromFile(words) }
        (terminal as? PaneTerminalView)?.simpleReply = { [weak self] in
            guard let self, self.isShown, let words = SimpleTextView.copiedWords(of: self.view.conversation.text),
                  !words.isEmpty else { return }
            self.reply(quoting: words)
        }
        (terminal as? PaneTerminalView)?.simpleDeselect = { [weak self] in
            self?.view.conversation.text.setSelectedRange(NSRange(location: 0, length: 0))
            self?.spinnerLine.deselect()
            self?.view.quoteLine.deselect()
        }
        for line in [spinnerLine, view.quoteLine] {
            line.terminal = terminal
            line.onSelected = { [weak self, weak terminal] in
                self?.view.conversation.text.setSelectedRange(NSRange(location: 0, length: 0))
                (terminal as? PaneTerminalView)?.inputSelection?.clear()
                (terminal as? PaneTerminalView)?.dropHeldSelection()
                terminal?.selectNone()
            }
        }
        (terminal as? PaneTerminalView)?.simpleDismissFloating = { [weak self] in self?.dismissFloating() ?? false }
        (terminal as? PaneTerminalView)?.simplePersonTyped = { [weak self] in self?.personTyped() }
        text.onImageClick = { [weak self] ref, tag in
            guard let self, let window = self.view.window, let image = SimpleImages.shared.image(ref.key) else { return }
            // From the tag: it grows out of it in its own proportions.
            let h = max(tag.height, 16) * 3
            let w = h * image.size.width / max(1, image.size.height)
            let start = NSRect(x: tag.midX - w / 2, y: tag.midY - h / 2, width: w, height: h)
            self.view.conversation.open(ref, from: start, in: window)
        }
        text.onRightClick = { [weak terminal, weak text] event in
            let link = text?.linkUnder(event.locationInWindow)
            (terminal as? PaneTerminalView)?.rightClickFromAbove = true
            (terminal as? PaneTerminalView)?.rightClickedLink = link?.url
            terminal?.rightMouseDown(with: event)
            if let text, let link { LinkCard.light(text, link.range, while: CardMenu.current) }
        }
        view.onQueued = { [weak self] key in
            guard let self else { return }
            self.terminal.window?.makeFirstResponder(self.terminal)
            // ctrl+x ctrl+s is Claude's "send now" on any terminal: its
            // ctrl+enter needs the terminal to tell it from Return.
            if key == SimpleDocument.sendQueuedKey { if !self.selection.sendNow() { self.send(Data([0x18, 0x13])) } } else { self.selection.takeBackQueued(stop: false) }
        }
        text.onSelected = { [weak self, weak terminal] in
            (terminal as? PaneTerminalView)?.inputSelection?.clear()
            self?.spinnerLine.deselect()
            self?.view.quoteLine.deselect()
        }
        text.onRightRelease = { [weak terminal] event in terminal?.rightMouseUp(with: event) }

        // Right above the terminal, under the prompt ticks: they stay over it.
        host.addSubview(view, positioned: .above, relativeTo: terminal)
        codexFooter.isHidden = true
        codexFooter.terminal = terminal
        host.addSubview(codexFooter, positioned: .above, relativeTo: terminal)
        codexSpinner.isHidden = true
        host.addSubview(codexSpinner, positioned: .above, relativeTo: terminal)
        hintCover.isHidden = true
        host.addSubview(hintCover, positioned: .above, relativeTo: terminal)
        spinnerLine.isHidden = true
        host.addSubview(spinnerLine, positioned: .above, relativeTo: terminal)
        selection = InputSelection(terminal: terminal, in: host)
        selection.send = { [weak self] data in self?.send(data) }
        (terminal as? PaneTerminalView)?.inputSelection = selection
        // The terminal moved down under the view ends inside the pane.
        host.clipsToBounds = true
        marks.simpleMarks = { [weak self] in
            guard let self, !self.view.isHidden else { return nil }
            return self.promptMarks()
        }
        marks.simpleColumn = { [weak self] in self?.railColumn() }
        marks.simplePinned = { [weak self] in self?.pinnedPrompt() }
        marks.simpleJump = { [weak self] mark in self?.jump(toRow: mark.row) }
        view.onQuoteClosed = { [weak self] in
            guard let self else { return }
            self.setQuote(nil)
            self.terminal.window?.makeFirstResponder(self.terminal)
        }
        view.onQuoteGone = { [weak self] in self?.tick() }
        view.onQuoteOpened = { [weak self] in self?.showQuoted() }
        view.conversation.text.onReplyClick = { [weak self] words, at in self?.showReplied(words, at: at) }
        view.onGrow = { [weak self] grown in
            guard let self, self.lift > 0 else { return }
            self.lift += grown
            self.place()
        }
        view.onFold = { [weak self] change in
            guard let self else { return }
            self.lift = max(0, self.lift + change)
            self.place()
        }
    }

    // MARK: Scrolling as in a terminal

    /// How far the person scrolled back from the end, in points. The first
    /// part of it moves Claude's bottom down out of the window, the rest
    /// scrolls the conversation: the two move as one, as in a terminal.
    private(set) var lift: CGFloat = 0
    /// How far Claude's bottom goes down when reading back: until only the
    /// upper rule of its box is left on the window's edge, a thin line in its
    /// colour (29.11: Kostya liked it in a window and wants it everywhere).
    private var pushCap: CGFloat = 0
    /// The pane's height for the terminal, points.
    private var paneHeight: CGFloat = 0
    /// The view's height at the end (lift 0).
    private var restHeight: CGFloat = 0

    /// How far it can be read back: Claude's bottom out of the window, then
    /// the conversation to its start.
    private var maxLift: CGFloat {
        floating ? max(0, view.contentHeight - restHeight) : pushCap + max(0, view.contentHeight - (restHeight + pushCap))
    }
    /// The whole of it, conversation and Claude's bottom, as one length.
    private var totalHeight: CGFloat { paneHeight + maxLift }

    /// A wheel or trackpad over the window (Option+scroll on the canvas).
    func scroll(_ event: NSEvent) {
        guard isShown else { return }
        let cell = rowHeight
        let dy = event.hasPreciseScrollingDeltas ? event.scrollingDeltaY : event.scrollingDeltaY * cell
        scroll(by: dy)
    }

    /// Positive: back towards the beginning.
    func scroll(by dy: CGFloat) {
        guard isShown, dy != 0 else { return }
        glideTimer?.invalidate()
        let next = max(0, min(maxLift, lift + dy))
        guard next != lift else { return }
        lift = next
        // Down to the end the box is where it always is.
        if lift == 0 { floating = false }
        place()
        view.conversation.text.wordsMoved()
        marks.simpleScrolled()
    }

    /// Claude's box stands over the bottom of the window while the person
    /// reads back: typing no longer takes them to the end (09.12, a tester had to
    /// scroll all the way back to the place she was answering). The
    /// conversation keeps its place; Enter sends and goes to the end, Esc puts
    /// the box away again.
    private(set) var floating = false
    /// Claude shows a menu or a panel in place of its box: keys answer it,
    /// so the person must see it, not a box over what they read.
    private(set) var bottomIsMenu = false

    /// The person typed. Read back, Claude's box comes up over the bottom of
    /// the window and the conversation stays; at a menu, back to the end, as
    /// a terminal does.
    func personTyped() {
        glideTimer?.invalidate()
        guard lift != 0 else { return }
        if bottomIsMenu || !isShown {
            floating = false
            lift = 0
        } else {
            guard !floating else { return }
            floating = true
        }
        place()
    }

    /// Reply on the right-click card: the words picked in the conversation
    /// go into Claude's box as a quote, the box comes up over the place they
    /// were read at, and the person writes under them.
    func reply(quoting words: String) {
        guard !bottomIsMenu else { return }
        terminal.window?.makeFirstResponder(terminal)
        let picked = view.conversation.text.selectedRange()
        view.conversation.text.setSelectedRange(NSRange(location: 0, length: 0))
        if lift != 0, !floating { floating = true; place() }
        // Codex, agy and a Claude without Qeepl's hooks get the quote typed
        // into their box, as before.
        guard lastAgent == "claude", quotesThroughHook() else {
            send(Data(("\u{1B}[200~" + Self.quote(words) + "\u{1B}[201~").utf8))
            return
        }
        setQuote(words.trimmingCharacters(in: .whitespacesAndNewlines))
        view.conversation.markQuoted(picked.length > 0 ? picked : nil)
    }

    /// The words the person replies to (0.4.419): they wait over Claude's
    /// box, not in it, until the prompt goes.
    private(set) var replyQuote: String?
    /// Return was pressed with a quote. Claude's UserPromptSubmit hook takes it
    /// from here (`takeSentQuote`), seconds later on a busy Mac, and until then
    /// it stays over the box: it leaves the screen only when Claude has it.
    /// Until 0.4.450 it left at Return and came back after four seconds; a
    /// hook later than that found nothing, and the message went without it.
    private var quoteSent: SentQuote?
    struct SentQuote {
        var words: String
        /// What stood in the box at Return, to know the prompt by.
        var typed: String
        var at: Date
    }
    /// The quote can go through Qeepl's hook: a Claude reporting through
    /// hooks, here or on a host that takes quotes.
    var quotesThroughHook: () -> Bool = { false }
    /// A window of the other Mac hands the quote to its host right before the
    /// Return, so the host's hook has it.
    var handQuote: ((String) -> Void)?

    func setQuote(_ words: String?) {
        let words = words.flatMap { $0.isEmpty ? nil : $0 }
        replyQuote = words
        if words != nil { quoteSent = nil }
        if words == nil { view.conversation.markQuoted(nil) }
        view.showQuote(words)
        // The rows down to Claude's box are covered while a quote shows.
        tick()
        terminal.enclosingCanvasWindow?.markPictureStale()
    }

    /// The hook asks for the quote of the prompt just sent.
    func takeSentQuote(prompt: String? = nil) -> String? {
        guard let sent = quoteSent,
              ReplyQuote.belongs(typed: sent.typed, prompt: prompt, age: Date().timeIntervalSince(sent.at)) else { return nil }
        quoteSent = nil
        if replyQuote == sent.words { setQuote(nil) }
        return sent.words
    }

    /// The host's side of a window of the other Mac: its quote came with the Return.
    func quoteArrived(_ words: String) {
        quoteSent = SentQuote(words: words, typed: typedWords() ?? "", at: Date())
    }

    /// What the person typed into Claude's box; "" for its grey hint.
    private func typedWords() -> String? {
        guard let selection, let text = selection.boxText() else { return nil }
        return selection.boxIsEmpty ? "" : text
    }

    /// The other Mac's hook took the quote of this window's mirror when the
    /// words it went with left the box there.
    private func mirrorQuoteWent() {
        guard handQuote != nil, var sent = quoteSent, let now = typedWords() else { return }
        if sent.typed.isEmpty {
            if !now.isEmpty { sent.typed = now; quoteSent = sent }
            return
        }
        // A command has no hook to take it, and the quote waits for the words.
        guard !sent.typed.hasPrefix("/"), !now.contains(sent.typed) else { return }
        quoteSent = nil
        if replyQuote == sent.words { setQuote(nil) }
    }

    /// A prompt on its way: what stood in the box at Return, until it leaves.
    private var leaving: (typed: String, at: Date)?
    /// Shown as "Sending…" once it has stood there this long, and no longer
    /// than Claude waits for its hooks.
    static let sendingAfter: TimeInterval = 0.8
    static let sendingLimit: TimeInterval = 30

    private func isSending() -> Bool {
        guard var going = leaving else { return false }
        let age = Date().timeIntervalSince(going.at)
        let now = typedWords() ?? ""
        // The last letters can reach the box after Return did.
        if age < Self.sendingAfter, !now.isEmpty, now.hasPrefix(going.typed) {
            going.typed = now
            leaving = going
            return false
        }
        guard now == going.typed, age < Self.sendingLimit else { leaving = nil; return false }
        return true
    }

    /// A click on the reply bar: the words replied to come to the middle of
    /// the view, Claude's box staying over the bottom with the quote (17.12).
    func showQuoted() {
        guard let rect = view.conversation.quotedRect else { return }
        show(rect)
    }

    /// The words a sent prompt replied to come to the middle, lit a moment.
    func showReplied(_ words: String, at: Int) {
        guard isShown, let rect = view.conversation.flashReplied(words, before: at) else { return }
        show(rect)
    }

    /// `rect` of the conversation to the middle of the view, gliding.
    func show(_ rect: NSRect) {
        guard isShown else { return }
        glideTimer?.invalidate()
        let from = lift, wasFloating = floating
        floating = true
        // `lifted` follows `lift` one to one once it moves at all: two steps find it.
        var target = lift
        for _ in 0..<2 {
            let want = view.contentHeight - view.shownHeight / 2 - rect.midY
            target = max(0, min(maxLift, target + (want - view.lifted)))
            lift = target
            place()
        }
        // Back where it was for the glide; at the end the box is in its place either way.
        lift = from
        place()
        floating = wasFloating || target > 0
        glide(to: target)
    }

    /// Esc with a quote over the box drops the quote, as in Telegram; the next
    /// Esc is Claude's.
    func dropQuote() -> Bool {
        guard replyQuote != nil else { return false }
        quoteSent = nil
        setQuote(nil)
        return true
    }

    /// "> " before every line, an empty line after: Claude reads it as the
    /// words the person answers.
    nonisolated static func quote(_ words: String) -> String {
        let lines = words.trimmingCharacters(in: .whitespacesAndNewlines).components(separatedBy: .newlines)
        return lines.map { $0.isEmpty ? ">" : "> " + $0 }.joined(separator: "\n") + "\n\n"
    }

    /// Enter in the box over the conversation: the prompt goes, and the
    /// window to the end to show it, as before.
    func personSent() {
        // A command typed while Claude works ("/effort high") reaches Claude
        // at once but its file only when the turn is cut: it shows in the
        // conversation right away, as sent (10.12: the person saw nothing
        // and could not tell it went).
        if inTurn(), let command = selection?.commandToRun() {
            // What was under the box as it went, and a little before: its
            // list of commands hid the word of the command before (12.12:
            // "/model" took "Set effort level…" when the list went away).
            let screen = selection?.screen ?? []
            let seen = Set(Self.underBox(screen)).union(recentUnder.keys)
            sentCommands.append(SentCommand(text: command, at: Date(), under: seen))
            if sentCommands.count > 8 { sentCommands.removeFirst() }
        }
        if let words = replyQuote {
            quoteSent = SentQuote(words: words, typed: typedWords() ?? "", at: Date())
            handQuote?(words)
        }
        // A command or a line break ("\\" before Return) is no prompt going.
        if lastAgent == "claude", !inTurn(), let typed = typedWords(),
           !typed.isEmpty, !typed.hasPrefix("/"), !typed.hasPrefix("!"), !typed.hasSuffix("\\") {
            leaving = (typed, Date())
        } else { leaving = nil }
        guard floating else { return }
        floating = false
        lift = 0
        place()
    }

    /// Commands sent while Claude worked, not yet in Claude's file.
    private(set) var sentCommands: [SentCommand] = []

    struct SentCommand {
        var text: String
        var at: Date
        /// The lines under Claude's box as it was sent, and just before.
        var under: Set<String>
        /// What Claude said of it ("Set effort level to high…", "Kept model
        /// as Opus 5.5"): while it works it says so for a moment under its
        /// box, under the view's edge (12.12: "no word whether the command
        /// went through").
        var result: String?
    }

    /// The lines under Claude's box: its status line and those below it.
    /// The status line's own words count from its right part on, after a
    /// wide gap, where Claude puts a word of its own.
    nonisolated static func underBox(_ rows: [String]) -> [String] {
        guard let upper = ClaudeScreen.ruleRow(rows),
              let lower = ((upper + 1)..<rows.count).first(where: { ClaudeScreen.isRule(rows[$0]) }) else { return [] }
        var out: [String] = []
        for (k, row) in rows[(lower + 1)...].enumerated() {
            if k < 2 {
                // The status line and the mode line: their right part.
                guard let gap = row.range(of: #"\S\s{4,}(\S.*)$"#, options: .regularExpression) else { continue }
                let right = row[gap].dropFirst().trimmingCharacters(in: .whitespaces)
                if !right.isEmpty { out.append(right) }
            } else {
                let line = row.trimmingCharacters(in: .whitespaces)
                if !line.isEmpty, !ClaudeScreen.isListRow(row) { out.append(line) }
            }
        }
        return out
    }

    /// Claude's word on a command just sent: a new line under its box,
    /// not another command's. One that names the command ("Set effort
    /// level…" for /effort, "Kept model as…" for /model) at once; any other
    /// only once the box has settled (`late`): the effort mark on the status
    /// line changes with /effort ("● high · may wait for your next
    /// message") and is no word on it (12.12).
    nonisolated static func commandResult(command: String, before: Set<String>, taken: Set<String> = [], now: [String], late: Bool = true) -> String? {
        let name = String((command.split(separator: " ").first ?? "").dropFirst()).lowercased()
        let new = now.filter { line in
            !before.contains(line) && !taken.contains(line) && !line.hasPrefix("/") && line.count > 3
                && !line.contains("· /effort") && line.range(of: effortMark, options: .regularExpression) == nil
        }
        if !name.isEmpty, let own = new.first(where: { $0.lowercased().contains(name) }) { return own }
        return late ? new.first : nil
    }

    /// Claude's effort mark on its status line: "◐ medium", "● high · …".
    nonisolated private static let effortMark = #"^[◐◑◒◓●○◉⬤◯]\s*(low|medium|high|xhigh|max)\b"#

    /// The lines under Claude's box in the last half minute.
    private var recentUnder: [String: Date] = [:]

    func noteCommandResults(_ screen: [String]) {
        let now = Self.underBox(screen)
        let at = Date()
        recentUnder = recentUnder.filter { at.timeIntervalSince($0.value) < 30 }
        guard sentCommands.contains(where: { $0.result == nil }) else {
            for line in now { recentUnder[line] = at }
            return
        }
        guard !now.isEmpty else { return }
        for k in sentCommands.indices where sentCommands[k].result == nil && at.timeIntervalSince(sentCommands[k].at) < 20 {
            let taken = Set(sentCommands.compactMap(\.result))
            if let said = Self.commandResult(command: sentCommands[k].text, before: sentCommands[k].under, taken: taken,
                                             now: now, late: at.timeIntervalSince(sentCommands[k].at) > 1.5) {
                sentCommands[k].result = said
            }
        }
        for line in now { recentUnder[line] = at }
    }

    /// Puts each command sent while Claude worked after the turn it was
    /// typed in, until Claude's file has it (then the file's own turn shows).
    func placeSentCommands(_ turns: inout [SimpleTurn]) {
        sentCommands.removeAll { sent in
            let name = sent.text.split(separator: " ").first.map(String.init) ?? sent.text
            return Date().timeIntervalSince(sent.at) > 7200 || turns.contains {
                $0.local && $0.prompt.hasPrefix(name) && ($0.at.map { $0 >= sent.at.addingTimeInterval(-5) } ?? true)
            }
        }
        for sent in sentCommands {
            var turn = SimpleTurn(prompt: sent.text)
            turn.local = true
            turn.at = sent.at
            // Drawn as Claude's file draws a command's output, once it has it.
            turn.answer = sent.result.map(ClaudeTranscript.fenced)
            var at = turns.count
            while at > 0, let began = turns[at - 1].at, began > sent.at { at -= 1 }
            turns.insert(turn, at: at)
        }
    }

    /// Esc with the box over the conversation puts the box away and keeps
    /// the place; false: no box up, Esc is Claude's.
    func dismissFloating() -> Bool {
        if dropQuote() { return true }
        guard floating else { return false }
        floating = false
        place()
        return true
    }

    /// A screen is this much of the window: a few lines of each screen show
    /// again on the next one, so reading back never skips a line.
    static let peekPage: CGFloat = 0.8

    /// Draws the window read `pages` screens further back (the bot's ▲ ▼,
    /// 0.4.367) and goes back to where it was before the screen shows
    /// anything; `atStart`: that reached the conversation's beginning.
    func peek<T>(pages: Int, _ draw: (_ atStart: Bool) -> T) -> T {
        guard isShown, pages > 0 else { return draw(showsStart) }
        let old = lift
        lift = min(maxLift, old + CGFloat(pages) * paneHeight * Self.peekPage)
        place()
        defer {
            lift = old
            place()
        }
        return draw(showsStart)
    }

    /// Draws the window read `y` points further back than it stands (a guest of
    /// a shared canvas, 0.4.470), then goes back to where it was. `total`: the
    /// length the guest saw last; what Claude wrote since lies under the words
    /// they read, so their place moves up by it.
    func peek<T>(y: CGFloat, total: CGFloat?, _ draw: (_ y: CGFloat, _ total: CGFloat) -> T) -> T {
        guard isShown else { return draw(0, 0) }
        let old = lift
        let grown = y > 0 ? max(0, totalHeight - (total ?? totalHeight)) : 0
        lift = max(0, min(maxLift, old + y + grown))
        if lift != old { place() }
        defer {
            if lift != old {
                lift = old
                place()
            }
        }
        return draw(lift - old, totalHeight)
    }

    /// The conversation's first words are in the window: the words show the
    /// rest height plus the lift, whether Claude's bottom slid out or not.
    var showsStart: Bool { lift >= maxLift || lift + restHeight >= view.contentHeight - 1 }

    /// The ticks: each prompt's band on the one length.
    private func promptMarks() -> (marks: [PromptMark], lines: Int) {
        let pad = max(0, restHeight - view.contentHeight)
        let marks = view.prompts.map { PromptMark(row: Int(($0.y + pad).rounded()), text: PromptScan.collapse($0.text), at: $0.at) }
        return (marks, Int(totalHeight.rounded()))
    }

    /// A tick or the pinned prompt was clicked: the prompt glides to the top.
    private func jump(toRow row: Int) {
        glide(to: max(0, min(maxLift, totalHeight - paneHeight - (CGFloat(row) - 8))))
    }

    private var glideTimer: Timer?

    /// Eases `lift` to a target in a quarter of a second.
    private func glide(to target: CGFloat) {
        glideTimer?.invalidate()
        let from = lift, start = CACurrentMediaTime()
        let duration = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion ? 0 : 0.28
        guard duration > 0, abs(target - from) > 1 else {
            lift = target
            place()
            return marks.simpleScrolled()
        }
        let t = Timer(timeInterval: 1.0 / 60, repeats: true) { [weak self] timer in
            MainActor.assumeIsolated {
                guard let self else { return timer.invalidate() }
                let k = min(1, (CACurrentMediaTime() - start) / duration)
                let eased = 1 - pow(1 - k, 3)
                self.lift = from + (target - from) * CGFloat(eased)
                self.place()
                self.marks.simpleScrolled()
                if k >= 1 { timer.invalidate() }
            }
        }
        RunLoop.main.add(t, forMode: .common)
        glideTimer = t
    }

    /// Scrolled back: the prompt of the turn read at the top of the view,
    /// unless a prompt's band is already in its first lines.
    private func pinnedPrompt() -> PromptMark? {
        guard isShown, lift > 0, let marks = Optional(promptMarks().marks), !marks.isEmpty else { return nil }
        let top = totalHeight - paneHeight - lift
        let near = rowHeight * 2
        if marks.contains(where: { CGFloat($0.row) >= top - 2 && CGFloat($0.row) <= top + near }) { return nil }
        return marks.last { CGFloat($0.row) < top }
    }

    /// The ticks' column and the knob: where the window is on the one length.
    private func railColumn() -> PromptRailView.Column? {
        guard isShown, paneHeight > 0 else { return nil }
        let inset = PromptRailView.inset
        let slot = NSRect(x: marks.bounds.width - 11, y: inset, width: 7, height: max(1, marks.bounds.height - inset * 2))
        let total = totalHeight
        let top = total - paneHeight - lift
        let knob = NSRect(x: slot.minX, y: slot.minY + top / total * slot.height,
                          width: slot.width, height: max(12, paneHeight / total * slot.height))
        return .init(slot: slot, knob: knob, knobShown: total > paneHeight + 1 && Date().timeIntervalSince(marks.lastScrolled) < 1.2)
    }

    var isShown: Bool {
        if !view.isHidden { return true }
        guard let box = terminal.enclosingCanvasWindow else { return false }
        return box.sleepHid.contains(where: { $0 === view }) || box.motionHid.contains(where: { $0 === view })
    }

    /// A terminal row's height exactly as SwiftTerm lays it out: rounded up
    /// to the screen's pixel, not to a whole point (29.11: on a Retina screen
    /// the view's edge drifted half a point per row, and slices of the
    /// terminal's own rows showed under the last prompt).
    var rowHeight: CGFloat { TerminalCell.size(terminal).height }

    /// A Claude terminal with the view on: the wheel belongs to the view even
    /// in a moment it is hidden, so the terminal never slides into its history.
    /// The wheel is the view's while it is shown, and for a moment after it
    /// went away (Claude redraws, the view comes back): the terminal under it
    /// must not slip into its history then. Hidden for longer (a menu of
    /// Claude's, no box on the screen) the terminal scrolls as a terminal
    /// (30.11: with a question of Claude's open the wheel did nothing).
    var ownsWheel: Bool {
        isShown || (enabled() && hasConversation && Date().timeIntervalSince(hiddenAt) < Self.wheelGrace)
    }
    static let wheelGrace: TimeInterval = 2
    /// Claude's conversation was found at the last look.
    private var hasConversation = false

    /// The host view joined or left a window: the checks run only while it is in one.
    func windowChanged(_ window: NSWindow?) {
        if window != nil { SimpleClock.shared.add(self) } else { SimpleClock.shared.remove(self) }
    }

    /// Look again on the next tick, even if nothing seems to have changed.
    func reset() { seen = "" }

    /// Its file has been read (`reading`): the words come now, not at the clock's next look.
    func conversationRead() {
        seen = ""
        lastTick = .distantPast
        tick()
    }

    /// Which window this is, for the log.
    var label: () -> String = { "" }
    /// Why the view is not shown (29.11: the other Mac's copy of a window
    /// showed the plain terminal and nothing said why). In the log when it
    /// changes, and in `terminal-read`.
    private(set) var hiddenBecause = "not looked yet"
    private var lastTurns = 0
    /// The last turn shown has its answer; whose screen was read ("claude",
    /// "codex"): the daily check reads them (`terminal-read`, 0.4.280).
    private var lastAnswered = false
    private(set) var lastAgent = ""

    var state: [String: Any] {
        ["shown": isShown, "enabled": enabled(), "conversation": hasConversation, "turns": lastTurns,
         "answered": lastAnswered, "agent": lastAgent,
         "covered": coveredRows, "pad": padRows, "blank": blankRows, "lift": Double(lift), "hidden": isShown ? "" : hiddenBecause,
         "quote": replyQuote ?? "", "quoteSent": quoteSent?.words ?? "", "geometry": geometryReport]
    }

    /// Where everything over the terminal stands, in the pane's points, and
    /// what shows of it: to find what covers words that went missing at some
    /// zoom on a person's Mac without touching it (01.12).
    private var geometryReport: [String: Any] {
        func r(_ v: NSView?) -> String {
            guard let v else { return "-" }
            let f = v.frame
            return String(format: "%.1f,%.1f %.1fx%.1f%@%@", f.minX, f.minY, f.width, f.height,
                          v.isHidden ? " hidden" : "", v.alphaValue < 1 ? String(format: " a%.2f", v.alphaValue) : "")
        }
        var out: [String: Any] = ["view": r(view), "terminal": r(terminal), "pane": r(terminal.superview),
                                  "rest": Double(restHeight), "paneHeight": Double(paneHeight), "moved": Double(moved),
                                  "content": Double(view.contentHeight), "lifted": Double(view.lifted),
                                  "zoom": Double(terminal.enclosingCanvasWindow?.controller?.seenZoom ?? 0)]
        if let host = terminal.superview, let i = host.subviews.firstIndex(of: terminal) {
            out["over"] = host.subviews[(i + 1)...].map { "\(type(of: $0)) \(r($0))" }
            out["under"] = host.subviews[..<i].map { "\(type(of: $0)) \(r($0))" }
        }
        out["marks"] = marks.geometryReport
        out["inside"] = view.geometryReport
        return out
    }

    /// The pane's margin over a terminal of this Mac (TerminalPane.layoutTerminal).
    static let topGap: CGFloat = 4

    func place() {
        let cell = rowHeight
        // The frame the pane gave the terminal: ours moved down, or a new one.
        var base = terminal.frame
        if let movedFrame, movedFrame == terminal.frame { base.origin.y += moved }
        // Also the part of a row the terminal leaves empty under its last
        // one: the box then sits right at the bottom of the window.
        // Some air stays under Claude's last line, as in a terminal (29.11:
        // "auto mode on" sat on the window's edge).
        let rest = max(0, base.height - CGFloat(terminal.terminalDimensions.rows) * cell)
        let trailing = CGFloat(blankRows) * cell + rest
        // Codex's last row is under its line, which ours covers: nothing to
        // press down, or our line lost its air under it at the window's edge (30.11).
        let air = round(cell * 0.9)
        var down: CGFloat = 0
        if isShown, footerFound == nil {
            down = min(max(0, trailing - air), max(0, base.height - CGFloat(coveredRows + 3) * cell))
            // No blank row under Claude (an ssh server's Claude) and the rows
            // fill the terminal to the pixel (a window of the other Mac): the
            // mode line sat on the window's edge (17.12). The terminal goes up
            // instead, its top rows under the view, for the same air.
            if trailing < air, coveredRows > 0 { down = -min(air - trailing, CGFloat(coveredRows) * cell) }
        }
        var frame = base
        frame.origin.y -= down
        if terminal.frame.origin != frame.origin {
            terminal.setFrameOrigin(frame.origin)
            terminal.enclosingCanvasWindow?.markPictureStale()
        }
        movedFrame = frame
        moved = down
        let h = min(base.height, CGFloat(coveredRows) * cell + down)
        // A window of the other Mac lays the host's rows out at the pane's
        // bottom and leaves the rest of its height above the terminal: the
        // conversation reaches up to the pane's top as on a window of this
        // Mac (29.11: a gap of lines stood between the title bar and the
        // pinned prompt, with words scrolling through it).
        let paneTop = terminal.superview?.bounds.maxY ?? (base.maxY + Self.topGap)
        var above = !isShown ? 0 : max(0, paneTop - Self.topGap - base.maxY)
        // Moved up, the terminal's top row stays under the view up to the pane's top.
        if down < 0 { above = max(above, min(-down, max(0, paneTop - base.maxY))) }
        paneHeight = base.height + above
        restHeight = h + above
        // Read back, Claude's whole bottom slides out under the window's
        // edge, past the pane's margin under the terminal, and the words
        // follow (29.11: no rule left on the edge after all).
        let margin = max(0, base.minY - (terminal.superview?.bounds.minY ?? base.minY))
        pushCap = max(0, base.height + margin - h)
        if !isShown { floating = false }
        lift = !isShown ? 0 : min(lift, maxLift)
        if lift == 0 { floating = false }
        // Read back: Claude's bottom goes down until its rule is a line on
        // the edge, then the conversation scrolls, as one length. With the box
        // up over the conversation it stays in place: the words above keep
        // their place on the screen, since the view's top does not move and
        // its end moves up with the box by as much as `lifted` grows.
        var push = floating ? 0 : min(lift, pushCap)
        var tall = h
        if floating, let box = boxRules {
            // Only Claude's box over the conversation: the rows under its
            // lower rule go under the window's edge, the ones over its upper
            // rule (Claude's line, tips) under the view. A list open under
            // the box ("/sim" typed) comes up with it, or there was nothing
            // to pick from.
            let lowerBottom = frame.maxY - CGFloat((box.list ?? box.lower) + 1) * cell
            push = max(0, lowerBottom - (terminal.superview?.bounds.minY ?? base.minY))
            tall = max(h, down + CGFloat(box.upper) * cell)
        }
        if push > 0 {
            frame.origin.y -= push
            terminal.setFrameOrigin(frame.origin)
            movedFrame = frame
            moved = down + push
        }
        (terminal as? PaneTerminalView)?.coveredHeight = !isShown ? 0 : CGFloat(coveredRows) * cell
        // Set only when it changed: setting the same frame still lays the
        // conversation out, on every output of every working agent (30.11).
        let viewFrame = NSRect(x: base.minX, y: base.maxY - (tall + push), width: base.width, height: tall + push + above)
        if view.frame != viewFrame { view.frame = viewFrame }
        placeFooter()
        placeMarks()
        selection?.draw()
        selection?.tags.refreshHover()
        view.boxFloats = floating
        view.lifted = floating ? max(0, lift - push - (tall - h)) : lift - push
        view.bottomPad = isShown ? CGFloat(padRows) * cell : 0
        // The ticks stand over the whole window: they do not move as it
        // scrolls. Up to the pane's top, so the pinned prompt sits right
        // under the title bar and no words show above it.
        marks.setFrameIfChanged(!isShown ? base : NSRect(x: base.minX, y: base.minY, width: base.width, height: max(base.height, paneTop - base.minY)))
        marks.pinPad = !isShown ? 0 : max(0, paneTop - (base.maxY + above))
        // The terminal's own scroller would scroll what never scrolls here:
        // the ticks are the only thing to press on that edge.
        terminal.subviews.first { $0 is NSScroller }?.isHidden = isShown
    }

    /// The same prompt as the screen wraps it and as Claude's file keeps it.
    /// Letters and digits only: the screen drops Markdown's backticks and
    /// asterisks, and wraps lines where the file had none.
    nonisolated static func same(_ written: String, _ shown: String) -> Bool {
        let a = CleanCopy.skeleton(Array(SimpleTranscript.clean(written))).chars
        let b = CleanCopy.skeleton(Array(shown)).chars
        let n = min(a.count, b.count, 48)
        return n > 0 && a.prefix(n) == b.prefix(n)
    }

    /// Prompts Esc gave back to the box before Claude began on them, by
    /// time and text: never shown again, as in plain Claude.
    private var takenBack: Set<String> = []
    nonisolated static func takeBackKey(_ turn: SimpleTurn) -> String {
        "\(turn.at?.timeIntervalSince1970 ?? 0)|\(turn.prompt)"
    }

    /// The prompt picked in Claude's rewind (Esc Esc), until the box shows
    /// whether it was restored: restored, the prompt is put back into the box.
    private var rewindPick: (prompt: String, seen: Date)?
    /// Claude went back to before this prompt. Its file says so only with the
    /// next prompt, and till then the simple view showed the rewound answer
    /// as if nothing happened (07.12).
    private var rewound: (prompt: String, since: Date)?

    private func followRewind(_ screen: [String], bottom: ClaudeScreen.Bottom, turns: inout [SimpleTurn]) {
        if case .menu = bottom, let pick = ClaudeScreen.rewindPick(screen) {
            rewindPick = (pick, Date())
        } else if let pick = rewindPick, case .input = bottom {
            if let box = selection.boxText(), !box.isEmpty, Self.same(pick.prompt, box) {
                rewound = (pick.prompt, Date())
                rewindPick = nil
            } else if Date().timeIntervalSince(pick.seen) > 3 {
                rewindPick = nil
            }
        }
        guard let cut = rewound else { return }
        if let shown = Self.rewound(turns, before: cut.prompt, since: cut.since) { turns = shown } else { rewound = nil }
    }

    /// The turns from before the prompt Claude was rewound to; nil once a
    /// prompt came after the rewind (Claude's file has the branch then).
    nonisolated static func rewound(_ turns: [SimpleTurn], before prompt: String, since: Date) -> [SimpleTurn]? {
        guard !turns.contains(where: { ($0.at ?? .distantPast) > since }) else { return nil }
        guard let k = turns.lastIndex(where: { !$0.local && !$0.prompt.isEmpty && same($0.prompt, prompt) }) else { return turns }
        return Array(turns[..<k])
    }

    /// No box on the screen while shown: keep the view a moment, then hide.
    private func holdOn() {
        let since = pendingSince ?? Date()
        pendingSince = since
        if Date().timeIntervalSince(since) >= Self.settle { hide("no Claude box on the screen") }
    }

    /// Codex's line over its own, from the row under its box to the pane's bottom.
    private func placeFooter() {
        guard let found = footerFound, isShown, let host = codexFooter.superview else { codexFooter.isHidden = true; return }
        let cell = rowHeight
        let top = terminal.frame.maxY - CGFloat(found.row) * cell
        let bottom = host.bounds.minY
        codexFooter.rowHeight = cell
        codexFooter.left = TerminalCell.size(terminal).width * 2
        codexFooter.setFrameIfChanged(NSRect(x: terminal.frame.minX, y: bottom, width: terminal.frame.width, height: max(0, top - bottom)))
        codexFooter.isHidden = top <= bottom
    }

    /// The turning bullet over Codex's "• Working"; the cover over Claude's hints.
    private func placeMarks() {
        let cell = rowHeight
        if let row = codexWorking, isShown {
            let width = TerminalCell.size(terminal).width
            codexSpinner.font = terminal.font
            codexSpinner.setFrameIfChanged(NSRect(x: terminal.frame.minX, y: terminal.frame.maxY - CGFloat(row + 1) * cell,
                                                  width: ceil(width * 1.6), height: cell))
            codexSpinner.isHidden = false
        } else {
            codexSpinner.isHidden = true
        }
        if let from = hintsFrom, isShown, let host = hintCover.superview {
            let top = terminal.frame.maxY - CGFloat(from) * cell
            let bottom = host.bounds.minY
            hintCover.setFrameIfChanged(NSRect(x: terminal.frame.minX, y: bottom, width: terminal.frame.width, height: max(0, top - bottom)))
            hintCover.isHidden = top <= bottom
        } else {
            hintCover.isHidden = true
        }
        if let span = spinnerSpan, isShown, !spinnerLine.cells.isEmpty {
            spinnerLine.font = terminal.font
            spinnerLine.cellWidth = TerminalCell.size(terminal).width
            spinnerLine.cellHeight = cell
            spinnerLine.setFrameIfChanged(NSRect(x: terminal.frame.minX, y: terminal.frame.maxY - CGFloat(span.row + span.rows) * cell,
                                                 width: terminal.frame.width, height: CGFloat(span.rows) * cell))
            spinnerLine.isHidden = false
        } else {
            spinnerLine.isHidden = true
            spinnerLine.deselect()
        }
        if view.quoteLine.isHidden { view.quoteLine.deselect() }
    }

    /// A row of Claude's working line wrapped under its first. Claude starts
    /// it at the left edge or one or two spaces in ("↓ 37.0k tokens)",
    /// " · 0s)", "  · ↓ 49.4k tokens · thought for 3s)"); what Claude puts
    /// under the line starts with "⎿" (a tip, the todo list) and goes on
    /// further in.
    static func continuesSpinner(_ row: String) -> Bool {
        let indent = row.prefix { $0 == " " }.count
        let rest = row.dropFirst(indent)
        guard indent <= 2, let first = rest.first, first != "⎿" else { return false }
        return !ClaudeScreen.isRule(row) && !ClaudeScreen.isSpinner(row)
    }

    private func hide(_ reason: String) {
        seen = ""
        pendingSince = nil
        if reason != hiddenBecause {
            if !quiet, isShown || reason != "off" { Log.info("simple", "\(label()) hidden: \(reason)") }
            hiddenBecause = reason
        }
        footerFound = nil
        codexFooter.isHidden = true
        codexWorking = nil
        hintsFrom = nil
        codexSpinner.isHidden = true
        hintCover.isHidden = true
        spinnerSpan = nil
        spinnerLine.isHidden = true
        // Hidden for the camera's picture already: hidden by us now, so the
        // picture's end leaves them so (26.12: the view came back for a tick).
        var hiddenForPicture = false
        if let box = view.enclosingCanvasWindow, !box.motionHid.isEmpty {
            hiddenForPicture = box.motionHid.contains { $0 === view }
            for v in [view, codexFooter, codexSpinner, hintCover, spinnerLine] as [NSView] { box.keepHiddenAfterMotion(v) }
        }
        guard !view.isHidden || hiddenForPicture else { return }
        view.isHidden = true
        view.enclosingCanvasWindow?.markPictureStale()
        hiddenAt = Date()
        place()
        marks.refresh()
    }

    /// When the view last went away: a view gone for a moment keeps the wheel.
    private var hiddenAt = Date.distantPast
    /// Shown and hidden for a picture only: nothing in the log.
    private var quiet = false

    /// A window out of sight (parked off the screen, its panel unhidden for
    /// the moment by the caller) has its view hidden. A picture of the window
    /// (⌘⇧C, snapshots, the bot's) is what the person would see there
    /// (0.4.332): the view looks at once, `draw` runs, and the view goes
    /// again. Quietly: the bot's map takes such pictures every few seconds.
    func lookedAtOutOfSight<T>(_ draw: () -> T) -> T {
        guard !isShown, enabled() else { return draw() }
        quiet = true
        defer { quiet = false }
        lastTick = .distantPast
        seen = ""
        tick()
        let shown = isShown
        defer { if shown { hide("not in sight") } }
        return draw()
    }

    private var lastTick = Date.distantPast
    private var tickQueued = false

    /// New output: look at once (at most every 30 ms), so Claude's box that
    /// grows while the person types is never under the view, not even for a
    /// quarter of a second.
    func outputArrived() {
        guard isShown || enabled() else { return }
        // At once only where the person types (the box grows under the
        // view); elsewhere four times a second: every output of every working
        // agent at 30 ms kept the main thread busy and the canvas stalled (30.11).
        let typing = NSApp.isActive && terminal.window?.firstResponder === terminal
        // While the camera moves, the clock looks once it stops (01.12).
        if !typing, SimpleClock.cameraMoving { return }
        let gap = typing ? 0.03 : 0.25
        let since = Date().timeIntervalSince(lastTick)
        if since >= gap { return tick() }
        // Claude's bottom changed its rows (its line wrapped, a row came or
        // went under its box): placed in this very pass, with the output that
        // moved it. A quarter of a second later the box jumped a row and back
        // on every tool call (05.12).
        if isShown, bottomMoved() { return tick() }
        guard !tickQueued else { return }
        tickQueued = true
        DispatchQueue.main.asyncAfter(deadline: .now() + max(0.03, gap - since)) { [weak self] in
            self?.tickQueued = false
            self?.tick()
        }
    }

    /// The kinds of the rows at the bottom of the screen when last placed:
    /// rule, Claude's line, text or empty, from the bottom up.
    private var bottomShape = ""
    static let shapeRows = 14

    static func shape(_ rows: [String]) -> String {
        String(rows.suffix(shapeRows).reversed().map { row -> Character in
            if ClaudeScreen.isRule(row) { return "r" }
            if ClaudeScreen.isSpinner(row) { return "s" }
            return row.trimmingCharacters(in: .whitespaces).isEmpty ? "e" : "t"
        })
    }

    private func bottomMoved() -> Bool {
        let rows = terminal.terminalDimensions.rows
        guard rows > 0, !bottomShape.isEmpty else { return false }
        return Self.shape(terminal.visibleRowsText(max(0, rows - Self.shapeRows)..<rows)) != bottomShape
    }

    func tick() {
        // The window shows its picture while the canvas moves: nothing to
        // look at, and hiding the view now would flash the raw terminal when
        // the picture goes (30.11).
        if terminal.enclosingCanvasWindow?.panStill != nil { return }
        // Claude draws its bottom as one frame (DECSET 2026), and a frame can come in pieces (the other Mac's
        // output, a long pty read): read half drawn, rows of a tool's output had already gone in above the box
        // and the box itself was not drawn yet, so the terminal moved four rows and back in a tenth of a second
        // (08.12). Looked at again once the frame is whole.
        if terminal.synchronizedOutputActive {
            if !tickQueued {
                tickQueued = true
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.03) { [weak self] in
                    self?.tickQueued = false
                    self?.tick()
                }
            }
            return
        }
        // Asleep and drawn into the window's still: not shown again until the
        // window wakes. Before it is drawn in, it stays live. Only this view
        // counts: a still drawn with the ticks alone, before the view came (a
        // window asleep right after Qeepl started), kept the raw terminal
        // until the person came to the window (09.12).
        if let w = terminal.enclosingCanvasWindow, w.sleepView != nil {
            if w.sleepHid.contains(where: { $0 === view }) { return }
            // Shown over a still without it (it came after the window fell
            // asleep, as after a restart): into the still with it.
            if isShown { StillComposer.shared.add(w) }
        }
        // A window out of sight (elsewhere on the canvas) is looked at once a
        // second: every output of every working agent read its screen and its
        // conversation, and panning the canvas stuttered (30.11, the Pro).
        // So is a sleeping one (its terminal hidden under a still).
        if terminal.isHiddenOrHasHiddenAncestor || terminal.visibleRect.isEmpty, Date().timeIntervalSince(lastTick) < 1 { return }
        lastTick = Date()
        // A sleeping window hides its terminal under a still (zoomed out,
        // locked): the view stays over it, the screen is read all the same.
        guard enabled() else { return hide("off") }
        guard terminal.window != nil, view.superview?.isHiddenOrHasHiddenAncestor == false else { return hide("not in sight") }
        // Claude gone and the shell back at its prompt: the old box stays on
        // the screen above it, and the view kept the conversation over a
        // shell nobody could see; every key went into it (08.12).
        // Starting again, the shell has the terminal for a while before the
        // program does, and the old screen stays above: the view stays.
        let startingUp = starting()
        if startingUp == nil, agentQuit() { return hide("the agent quit, the shell is back") }
        let rows = terminal.terminalDimensions.rows
        // Scrolled back into history: the person reads the real terminal.
        let atEnd = !terminal.canScroll || terminal.scrollPosition >= 0.999
        mirrorQuoteWent()
        let sending = isSending()
        let key = "\(sending)|\(stamp())|\(rows)|\(Int(terminal.frame.width))x\(Int(terminal.frame.height))|\(light())|\(terminal.font.pointSize)|\(atEnd)|\(startingUp ?? "")|\(view.replyBar != nil)"
        guard key != seen else { return }
        guard var turns = turns() else { hasConversation = false; return hide("no conversation (Claude's file, or the other Mac's talk)") }
        hasConversation = true
        // Its file is being read: what stands here stays till then, and a
        // window that has nothing yet covers the raw terminal and says so.
        if reading() {
            if isShown { return }
            turns = [SimpleTurn(prompt: "", reading: true)]
            view.isReading = true
        } else {
            view.isReading = false
        }
        // Esc before Claude began gave the prompt back to the box; its file
        // still has it, as if sent. Plain Claude takes it off the screen, so
        // the view drops it too, also once the person changed it in the box
        // (07.12: «Ну всё там» fixed to «Ну что там» stayed in the chat) and
        // after the next prompt, where the file makes it a stopped turn.
        turns.removeAll { takenBack.contains(Self.takeBackKey($0)) && $0.notes.isEmpty && ($0.untouched || $0.interrupted) }
        // Changed in the box, it is known by Claude standing still under it:
        // no spinner, and the turn over or the prompt older than a moment
        // (the next prompt typed while Claude starts is not a take-back).
        if let last = turns.last, last.untouched, let box = selection.boxText(), !box.isEmpty,
           Self.same(last.prompt, box)
            || (!terminal.visibleRowsText(0..<max(0, rows)).contains(where: ClaudeScreen.isSpinner)
                && (!inTurn() || Date().timeIntervalSince(last.at ?? .distantPast) > 3)) {
            takenBack.insert(Self.takeBackKey(last))
            turns.removeLast()
        }
        // Scrolled back (a wheel before the view showed): back to the end,
        // the view is how this terminal is read. Away, the view leaves the
        // terminal where the person scrolled it (01.12: every new line of
        // Claude's threw it back to the end, and what Claude asked about
        // above its question could not be read).
        if !atEnd {
            guard isShown || startingUp != nil else { return hide("the person reads the terminal's history") }
            terminal.scroll(toPosition: 1)
        }
        let screen = terminal.visibleRowsText(0..<max(0, rows))
        var menu = false
        var cutQuestion: String?
        var wanted: Int
        // Claude's bottom, or else Codex's ("›" box, 0.4.280): the screen
        // says whose it is, on the other Mac's copy too.
        var bottom = ClaudeScreen.bottom(screen)
        var codex = false
        if bottom == .none, case .input(let top) = CodexScreen.bottom(screen) { bottom = .input(top: top); codex = true }
        // agy's ("> " between two rules, 0.4.372): as Codex's, its box and
        // all under it stay the terminal.
        var agy = false
        if bottom == .none, case .input(let top) = AgyScreen.bottom(screen) { bottom = .input(top: top); codex = true; agy = true }
        // Starting, the whole terminal is under the conversation: the old box
        // above the restore mark and what the program prints before its own.
        if startingUp != nil { bottom = .input(top: rows); codex = false; agy = false }
        // Claude's detailed transcript (ctrl+o; ctrl+r before Claude 2):
        // the view stays over it as over a start, and says Esc goes back. It
        // let the raw transcript through, and the person's keys did nothing
        // until Esc (a tester, 17.12).
        let transcript = startingUp == nil && bottom == .none && !turns.isEmpty && ClaudeScreen.isTranscript(screen)
        if transcript { bottom = .input(top: rows) }
        if !codex, startingUp == nil, !transcript { followRewind(screen, bottom: bottom, turns: &turns) }
        switch bottom {
        case .input(let top) where codex:
            wanted = top
        case .input(let top) where ClaudeScreen.quitBelow(screen, from: top):
            return hide("the agent quit, the shell is back")
        case .input(let top):
            selection?.matchPictures(screen)
            // The prompt just sent, from the screen: Claude's file has it a
            // moment later, and it showed a second late (29.11).
            if let spinner = screen[top..<screen.count].firstIndex(where: ClaudeScreen.isSpinner) {
                if let sent = ClaudeScreen.sentPrompt(screen, above: spinner),
                   !(turns.last.map { Self.same($0.prompt, sent) } ?? false) {
                    turns.append(SimpleTurn(prompt: sent))
                } else if turns.last?.answer != nil {
                    // Working again after the turn ended, with no prompt: a
                    // turn of Claude's own starts, its line shows at once.
                    turns.append(SimpleTurn(prompt: ""))
                }
            }
            noteCommandResults(screen)
            placeSentCommands(&turns)
            // Prompts waiting in Claude's queue: shown as prompts, quieter.
            if let waiting = ClaudeScreen.queued(screen, from: top) {
                wanted = waiting.spinner
                let whole = queuedWhole()
                let compacting = ClaudeScreen.isCompacting(screen)
                turns += waiting.prompts.map { shown in
                    var turn = SimpleTurn(prompt: whole.first { Self.same($0, shown) } ?? shown, queued: true)
                    turn.afterCompact = compacting
                    return turn
                }
            } else {
                wanted = top
            }
            // Claude at work must always show (01.12: "Compacting conversation…"
            // was not taken for its line and went under the view; the window
            // looked idle and Kostya nearly restarted both Macs). Busy by its
            // own word under the box ("esc to interrupt") or by its state, with
            // no line of its own left in sight: the view says so itself.
            // Only once its line has been gone a while: Claude takes it away
            // for a moment between steps, and a line of ours coming and going
            // with it moved the conversation (03.12).
            let spinning = screen[min(wanted, screen.count)...].contains(where: ClaudeScreen.isSpinner)
            if sending, !spinning, !turns.isEmpty { turns[turns.count - 1].sending = true }
            let busy = screen.suffix(4).contains { $0.contains("esc to interrupt") } || (inTurn() && turns.last?.answer == nil)
            if busy, !spinning {
                let since = lineGoneSince ?? Date()
                lineGoneSince = since
                if Date().timeIntervalSince(since) >= Self.lineGrace, !turns.isEmpty { turns[turns.count - 1].working = true }
                else { lineWaits = true }
            } else {
                lineGoneSince = nil
            }
        case .menu(let top, _, let cut):
            // Every menu and panel of Claude's stays under the conversation,
            // the person's own too (07.12: Esc Esc, Claude's rewind, gave the
            // whole window back to the raw terminal; so did "/model" and the
            // like while Claude was idle).
            // Claude's own menu stays in sight under the conversation, as in a
            // plain terminal: its question whole, the options' descriptions and
            // its field for words (01.12). A menu that fills the window is the
            // window's bottom all the same: the wheel moves it down and the
            // conversation above it comes in, as under the input box.
            // A panel of the person's own taller than the window (/permissions
            // with its list of rules after a rule is added) is the whole
            // window: under the view only its last rows showed, the person's
            // keys went into its search, and the box seemed dead (07.12).
            if top == 0, !inTurn() {
                return hide("Claude's panel fills the window")
            }
            wanted = top; menu = true
            // Once a question: Claude scrolls the rows as the person moves
            // through the options, the question stays the same.
            if cut { cutQuestion = turns.last?.notes.last ?? turns.last?.prompt ?? "" }
        case .none:
            noteUnknownBottom()
            guard isShown else { return hide("no Claude box on the screen") }
            return holdOn()
        }
        unknownSince = nil
        if let program = startingUp, !turns.isEmpty {
            turns[turns.count - 1].starting = program
            turns[turns.count - 1].working = false
        }
        if transcript {
            turns[turns.count - 1].transcript = true
            turns[turns.count - 1].working = false
        }
        lastTurns = turns.count
        lastAnswered = turns.last?.answer != nil
        lastAgent = menu ? lastAgent : (agy ? "agy" : (codex ? "codex" : "claude"))
        bottomIsMenu = menu
        // A menu came while the box was up (a permission, a question): it is
        // what the keys answer now, so the window goes to it.
        if menu, floating {
            floating = false
            lift = 0
            place()
        }
        guard wanted > 0 || menu, !turns.isEmpty else { return hide("nothing to show") }
        let shape = "\(rows)x\(terminal.terminalDimensions.cols)|\(terminal.font.pointSize)"
        if shape != geometry { geometry = shape; geometryChangedAt = Date() }
        if isShown, wanted > coveredRows, !menu, Date().timeIntervalSince(geometryChangedAt) < Self.settle {
            // Lower than before right after a resize: wait until it stays there.
            let since = pendingSince ?? Date()
            pendingSince = since
            guard Date().timeIntervalSince(since) >= Self.settle else { return }
        }
        pendingSince = nil
        // The conversation ends `room` rows over Claude's box: without its
        // line the view covers those rows empty, with it they are the line.
        // Claude's line is never under the view (05.12: it kept vanishing and
        // the terminal jerked): until then a row or three more under it were
        // held a moment, and held meant covered.
        var lastText = screen.lastIndex { !$0.trimmingCharacters(in: .whitespaces).isEmpty } ?? (rows - 1)
        hintsFrom = nil
        if !codex, !menu, let end = ClaudeScreen.bottomEnd(screen) {
            if lastText > end { hintsFrom = end + 1 }
            lastText = min(lastText, end)
        }
        // The blank rows really under Claude's bottom. In a terminal of this
        // Mac Claude leaves one there; in tmux over ssh it leaves none, and
        // counting one anyway put its mode line on the window's edge.
        let under = max(0, rows - 1 - lastText)
        let blank = menu ? min(1, under) : under
        let open = turns.last.map { $0.answer == nil && !$0.local } ?? false
        if !open { grownRoom = 0 }

        // Reply's quote stands right over Claude's box, under its working
        // line (11.12): the view covers the rows down to the box, and the
        // line is drawn again over the quote.
        var quoteLine: (row: Int, rows: Int)?
        if view.replyBar != nil, !menu, !codex, let rule = ClaudeScreen.ruleRow(screen), rule > wanted {
            if ClaudeScreen.isSpinner(screen[wanted]) {
                var rows = 1
                while rows < 3, wanted + rows < rule, Self.continuesSpinner(screen[wanted + rows]) { rows += 1 }
                quoteLine = (wanted, rows)
            }
            wanted = rule
        }
        var pad = 0
        if !menu, !codex, let rule = ClaudeScreen.ruleRow(screen), rule >= wanted {
            let room = Self.room(open: open, cols: terminal.terminalDimensions.cols)
            // Rows Claude puts under its line (a tip, its todo list) keep
            // their room till the turn ends: the conversation moves once, not
            // up and back each time they come and go.
            if open, wanted < screen.count, ClaudeScreen.isSpinner(screen[wanted]) {
                grownRoom = min(Self.maxGrownRoom, max(grownRoom, rule - wanted - room))
            }
            pad = max(0, wanted - max(0, rule - room - (open ? grownRoom : 0)))
        }
        if let line = quoteLine, let rule = ClaudeScreen.ruleRow(screen) {
            let look = TerminalLook.of(light: light())
            view.quoteLine.background = look.background
            view.quoteLine.font = terminal.font
            view.quoteLine.cellWidth = TerminalCell.size(terminal).width
            view.quoteLine.cellHeight = rowHeight
            view.quoteLine.show((line.row..<(line.row + line.rows)).map {
                SpinnerLineView.cells(of: terminal, row: $0, look: look)
            }, columns: terminal.terminalDimensions.cols)
            view.quoteLineSpot = (CGFloat(rule - line.row - line.rows) * rowHeight, CGFloat(line.rows) * rowHeight)
        } else {
            view.quoteLineSpot = nil
        }
        // Claude's working line wrapped: drawn again as one row (`SpinnerLineView`).
        spinnerSpan = nil
        if !menu, !codex, let rule = ClaudeScreen.ruleRow(screen), wanted < rule, ClaudeScreen.isSpinner(screen[wanted]) {
            var rows = 1
            while rows < 3, wanted + rows < rule, Self.continuesSpinner(screen[wanted + rows]) { rows += 1 }
            if rows > 1 {
                spinnerSpan = (wanted, rows)
                let look = TerminalLook.of(light: light())
                spinnerLine.background = look.background
                spinnerLine.show((wanted..<(wanted + rows)).map {
                    SpinnerLineView.cells(of: terminal, row: $0, look: look)
                }, columns: terminal.terminalDimensions.cols)
            }
        }
        // Claude's bottom moving a row (its line wrapping while hooks run, a tool's rows coming in above) is
        // followed in the same pass as Claude's frame, so its box never moves on the screen. Until 0.4.385 a
        // move of a row was held for 0.8 s: the box went up or down a row with Claude's frame and came back only
        // when the hold ran out, at every tool call (08.12, recorded on the Pro). Following at once was late only
        // while frames were read half drawn, which `synchronizedOutputActive` now waits out.
        coveredRows = wanted
        padRows = pad
        codexWorking = codex && !agy && wanted < screen.count && CodexScreen.isWorking(screen[wanted]) ? wanted : nil
        blankRows = blank
        boxRules = nil
        if !codex, !menu, let upper = ClaudeScreen.ruleRow(screen),
           let lower = ((upper + 2)..<max(upper + 2, screen.count)).first(where: { ClaudeScreen.isRule(screen[$0]) }) {
            boxRules = (upper, lower, ClaudeScreen.listEnd(screen, lower: lower))
        }
        bottomShape = Self.shape(screen)
        seen = lineWaits ? "" : key
        lineWaits = false
        let look = TerminalLook.of(light: light())
        if !isShown {
            if !quiet { Log.info("simple", "\(label()) shown (was: \(hiddenBecause))") }
            view.enclosingCanvasWindow?.markPictureStale()
            // Over a sleeping window's still: into the still with it.
            if !quiet, let w = view.enclosingCanvasWindow, w.sleepView != nil { StillComposer.shared.add(w) }
        }
        hiddenBecause = ""
        view.isHidden = false
        footerFound = codex && !agy ? CodexScreen.footer(screen, model: footerModel) : nil
        if let found = footerFound { footerModel = found.model }
        if let found = footerFound {
            let simpleLook = SimpleLook(light: light(), size: terminal.font.pointSize + 1, background: look.background, ink: look.foreground)
            let words = CodexLimits.painted(model: found.model, status: codexStatus(), font: terminal.font, ink: simpleLook.dim, light: light())
            words.append(NSAttributedString(string: " · ", attributes: [.font: terminal.font, .foregroundColor: simpleLook.dim]))
            words.append(NSAttributedString(string: "Codex", attributes: [.font: terminal.font, .foregroundColor: simpleLook.link]))
            codexFooter.line = words
            codexFooter.background = look.background
            codexSpinner.ink = simpleLook.link
            codexSpinner.background = look.background
        }
        hintCover.background = look.background
        place()
        view.show(turns: turns, look: SimpleLook(light: light(), size: terminal.font.pointSize + 1,
                                                          background: look.background, ink: look.foreground))
        openOnQuestion(cutQuestion)
    }

    /// Claude cut its question to the window's height (01.12, a window: a
    /// five-line question showed as "│ обеих играх?" over the options, and
    /// Kostya could not tell what he was asked). The conversation has it
    /// whole: the first time, the view opens on it, the options under it,
    /// Claude's bottom moved down as by the wheel; the wheel or a key brings
    /// the whole menu back.
    private func openOnQuestion(_ question: String?) {
        guard let question else { openedOnQuestion = nil; return }
        guard question != openedOnQuestion else { return }
        openedOnQuestion = question
        guard isShown, lift == 0, let top = view.lastMessageTop else { return }
        let cell = rowHeight
        // Under the prompt pinned on top once it is read back.
        let need = view.contentHeight - top + round(cell * 0.5) + PinnedPromptView.height(terminal.font) - restHeight
        // Four rows of the options stay in sight under it.
        let room = paneHeight - restHeight - 4 * cell
        let target = max(0, min(need, room, maxLift))
        guard target > 0 else { return }
        lift = target
        place()
        // The ticks and the pinned prompt follow, as after the wheel.
        marks.simpleScrolled()
    }
}

/// One clock for every window's simple view (01.12): forty-six timers at
/// 4 Hz each were 3–9% of the Pro's main thread while the camera moved.
/// It ticks four times a second and stays quiet while the camera moves:
/// nothing a window shows changes with the camera, the first tick after it
/// stops looks at everything.
@MainActor
final class SimpleClock {
    static let shared = SimpleClock()
    /// When the canvas camera last moved (pan, zoom, a fly-to).
    static var cameraMovedAt = Date.distantPast
    static var cameraMoving: Bool { Date().timeIntervalSince(cameraMovedAt) < 0.3 }

    private final class Entry { weak var driver: SimpleViewDriver?; init(_ d: SimpleViewDriver) { driver = d } }
    private var entries: [Entry] = []
    private var timer: Timer?

    func add(_ driver: SimpleViewDriver) {
        entries.removeAll { $0.driver == nil || $0.driver === driver }
        entries.append(Entry(driver))
        guard timer == nil else { return }
        let t = Timer(timeInterval: 0.25, repeats: true) { _ in MainActor.assumeIsolated { SimpleClock.shared.fire() } }
        RunLoop.main.add(t, forMode: .common)
        timer = t
    }

    func remove(_ driver: SimpleViewDriver) {
        entries.removeAll { $0.driver == nil || $0.driver === driver }
    }

    private func fire() {
        guard !Self.cameraMoving else { return }
        entries.removeAll { $0.driver == nil }
        for e in entries { e.driver?.tick() }
    }
}

/// Changes of the conversation files, told by the system (01.12): reading
/// each file's size four times a second in every window cost the main
/// thread a file call per look. A watcher on the file bumps a number when
/// it is written, and the number is what the simple view compares.
@MainActor
final class FileChanges {
    static let shared = FileChanges()
    private var watched: [String: (source: DispatchSourceFileSystemObject, revision: Int)] = [:]
    private var serial = 0

    /// A number that changes whenever the file is written, moved or removed;
    /// nil when it cannot be watched (then compare its size yourself).
    func revision(of path: String) -> Int? {
        if let w = watched[path] { return w.revision }
        if watched.count >= 256 { watched.values.forEach { $0.source.cancel() }; watched = [:] }
        let fd = open(path, O_EVTONLY)
        guard fd >= 0 else { return nil }
        let source = DispatchSource.makeFileSystemObjectSource(fileDescriptor: fd, eventMask: [.write, .extend, .delete, .rename, .revoke, .attrib],
                                                               queue: .main)
        source.setEventHandler { [weak self] in
            MainActor.assumeIsolated {
                guard let self, let w = self.watched[path] else { return }
                self.serial += 1
                // Moved or removed: the next look opens the file anew.
                if !w.source.data.isDisjoint(with: [.delete, .rename, .revoke]) {
                    w.source.cancel()
                    self.watched[path] = nil
                } else {
                    self.watched[path]?.revision = self.serial
                }
            }
        }
        source.setCancelHandler { close(fd) }
        source.resume()
        serial += 1
        watched[path] = (source, serial)
        return serial
    }
}

/// A plain patch of the terminal's background over rows the simple view
/// leaves out; clicks go through to the terminal.
final class HintCoverView: NSView {
    var background = Palette.shade { didSet { if background != oldValue { needsDisplay = true } } }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
    override func draw(_ dirtyRect: NSRect) {
        background.setFill()
        bounds.fill()
    }
}

extension NSView {
    /// A frame set again on every tick, even unchanged, made AppKit lay out
    /// and recompute the window's tracking areas each time (30.11: part of a
    /// main thread busy 97% of the time while the canvas moved).
    func setFrameIfChanged(_ rect: NSRect) {
        if frame != rect { frame = rect }
    }
}
