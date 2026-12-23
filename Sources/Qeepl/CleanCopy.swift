import Foundation

/// What ⌘C in a terminal puts on the clipboard (a copied
/// answer of Claude came out torn at the window's width and indented, unfit
/// for Telegram or a letter). Claude breaks its lines itself, with real line
/// breaks and a two-space margin, so the terminal cannot tell a broken
/// sentence from a new line.
///
/// 1. The words Claude wrote are in its conversation file: the selection is
///    found there by its letters and digits alone (the screen shows rendered
///    markdown) and that passage is copied, paragraphs and lists as written,
///    emphasis marks dropped.
/// 2. Otherwise (a command's output, a terminal of the other Mac) the lines
///    are joined by the rule Claude broke them with: a break is soft when the
///    next word would not have fitted. Blank lines, list items and indented
///    code stay as they are.
enum CleanCopy {
    static func text(_ selection: String, cols: Int, messages: [ClaudeTranscript.Message]) -> String {
        if let original = fromTranscript(selection, messages: messages) { return original }
        return rejoin(selection, cols: cols)
    }

    // MARK: From Claude's file

    static func fromTranscript(_ selection: String, messages: [ClaudeTranscript.Message]) -> String? {
        let needle = skeleton(Array(selection)).chars
        guard needle.count >= 12 else { return nil }
        for message in messages.suffix(60).reversed() {
            let chars = Array(message.text)
            let (hay, index) = skeleton(chars)
            guard hay.count >= needle.count, let at = find(needle, in: hay) else { continue }
            var start = index[at]
            var end = index[at + needle.count - 1]
            let sel = selection.trimmingCharacters(in: .whitespacesAndNewlines)
            // Punctuation the skeleton left out at either end of the selection.
            if let first = sel.first, !first.isLetter, !first.isNumber {
                var n = 0
                while start > 0, n < 3, isMark(chars[start - 1]) { start -= 1; n += 1 }
            }
            if let last = sel.last, !last.isLetter, !last.isNumber {
                var n = 0
                while end + 1 < chars.count, n < 3, isMark(chars[end + 1]) { end += 1; n += 1 }
            }
            return plain(String(chars[start...end]))
        }
        return nil
    }

    private static func isMark(_ c: Character) -> Bool { !c.isLetter && !c.isNumber && !c.isWhitespace }

    /// Letters and digits only, lowercased, with where each came from.
    static func skeleton(_ chars: [Character]) -> (chars: [Character], index: [Int]) {
        var out: [Character] = []
        var index: [Int] = []
        out.reserveCapacity(chars.count)
        for (i, c) in chars.enumerated() where c.isLetter || c.isNumber {
            out.append(Character(c.lowercased()))
            index.append(i)
        }
        return (out, index)
    }

    /// The last place `needle` starts in `hay` (the newest mention wins).
    private static func find(_ needle: [Character], in hay: [Character]) -> Int? {
        guard let head = needle.first else { return nil }
        var i = hay.count - needle.count
        while i >= 0 {
            if hay[i] == head, hay[i..<(i + needle.count)].elementsEqual(needle) { return i }
            i -= 1
        }
        return nil
    }

    /// Markdown as plain text: no **, __ or `, no # before a heading.
    static func plain(_ markdown: String) -> String {
        var lines = markdown.components(separatedBy: "\n").map { line -> String in
            var l = line
            if let r = l.range(of: #"^\s{0,3}#{1,6}\s+"#, options: .regularExpression) { l.removeSubrange(r) }
            // A quote's mark: its words as they read (21.12).
            if let r = l.range(of: #"^\s{0,3}>\s?"#, options: .regularExpression) { l.removeSubrange(r) }
            return l.replacingOccurrences(of: "**", with: "")
                .replacingOccurrences(of: "__", with: "")
                .replacingOccurrences(of: "`", with: "")
        }
        while lines.last?.trimmingCharacters(in: .whitespaces).isEmpty == true { lines.removeLast() }
        return lines.joined(separator: "\n").trimmingCharacters(in: .whitespaces)
    }

    // MARK: By the width rule

    static func rejoin(_ selection: String, cols: Int) -> String {
        var lines = selection.components(separatedBy: "\n").map { line -> String in
            var l = line
            while l.last == " " { l.removeLast() }
            return l
        }
        // Claude's markers at the start of a block: "⏺ " before an answer,
        // "⎿  " before a command's output.
        for marker in ["⏺ ", "⎿  "] {
            for i in lines.indices {
                let t = lines[i].drop(while: { $0 == " " })
                if t.hasPrefix(marker) {
                    let lead = lines[i].count - t.count
                    lines[i] = String(repeating: " ", count: lead + 2) + t.dropFirst(marker.count)
                }
            }
        }
        // The margin all non-blank lines share comes off. The first line is
        // left out of it: a selection usually starts inside its line, right
        // after the margin or mid-sentence (28.11: "  " stayed on every line
        // after the first, and they read as indented code, so nothing joined).
        let indent = { (l: String) in l.prefix(while: { $0 == " " }).count }
        let words = lines.indices.filter { !lines[$0].trimmingCharacters(in: .whitespaces).isEmpty }
        let after = words.dropFirst()
        let margin = (after.isEmpty ? words[...] : after).map { indent(lines[$0]) }.min() ?? 0
        let cutFirst = words.first.map { indent(lines[$0]) < margin } ?? false
        let width = max(20, cols - margin - 2)
        var out: [String] = []
        var screenLine: String?   // the last line as the screen had it, not as joined
        for (k, raw) in lines.enumerated() {
            let line = String(raw.dropFirst(min(margin, indent(raw))))
            // The cut first line is shorter than the screen's: its width tells nothing.
            let lenient = cutFirst && k == (words.first ?? -1) + 1
            if let prev = screenLine, !out.isEmpty, soft(after: prev, next: line, width: width, cut: lenient) {
                out[out.count - 1] += " " + line.trimmingCharacters(in: .whitespaces)
            } else {
                out.append(line)
            }
            screenLine = line
        }
        return out.joined(separator: "\n").trimmingCharacters(in: .newlines)
    }

    /// The break after `prev` was made by wrapping: both lines hold words,
    /// `next` is no list item and no deeper indent, and its first word would
    /// not have fitted on `prev`.
    static func soft(after prev: String, next: String, width: Int, cut: Bool = false) -> Bool {
        let p = prev.trimmingCharacters(in: .whitespaces), n = next.trimmingCharacters(in: .whitespaces)
        guard !p.isEmpty, !n.isEmpty else { return false }
        if n.range(of: #"^([-*•]|\d+[.)])\s"#, options: .regularExpression) != nil { return false }
        let prevIndent = prev.prefix(while: { $0 == " " }).count
        let nextIndent = next.prefix(while: { $0 == " " }).count
        // A list item's continuation sits under its words; deeper is code.
        let listIndent = p.range(of: #"^([-*•]|\d+[.)])\s"#, options: .regularExpression).map { p.distance(from: p.startIndex, to: $0.upperBound) } ?? 0
        if nextIndent > prevIndent + listIndent { return false }
        if cut { return true }
        let firstWord = n.prefix(while: { !$0.isWhitespace }).count
        return prev.count + 1 + firstWord > width - 4
    }
}
