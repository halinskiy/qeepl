import Foundation

/// The agent's lines in a note are its words (24.11: "I must not be
/// able to erase the options Claude gives me"; a backspace had eaten half of
/// one). A person's edit may not change a `>> ` line in part, add to it or
/// join it with another line; such a line goes away only together with its
/// task (deleting the task, or a selection over the whole task). Agents
/// write through their own path (`applyExternalText`) and are not checked.
extension NoteText {
    static func editKeepsAgentLines(_ text: NSString, range: NSRange, replacement: String) -> Bool {
        let length = text.length
        let r0 = range.location, r1 = NSMaxRange(range)
        guard r0 >= 0, r1 <= length else { return true }
        let rep = replacement as NSString
        let repStartsLine = rep.length > 0 && rep.character(at: 0) == 0x0A
        let repEndsLine = rep.length > 0 && rep.character(at: rep.length - 1) == 0x0A
        func isLineStart(_ i: Int) -> Bool { i == 0 || text.character(at: i - 1) == 0x0A }

        // The lines the edit can reach: from the one before it to the one after.
        var start = text.lineRange(for: NSRange(location: max(0, min(r0, length) - (r0 > 0 ? 1 : 0)), length: 0)).location
        start = min(start, text.lineRange(for: NSRange(location: min(r0, length), length: 0)).location)
        var i = start
        while i <= length {
            let line = text.lineRange(for: NSRange(location: min(i, length), length: 0))
            let raw = text.substring(with: line)
            let hasNL = raw.hasSuffix("\n")
            let content = hasNL ? String(raw.dropLast()) : raw
            let ls = line.location, le = ls + (content as NSString).length
            if isComment(content), !isAgentComment(content) {
                // The person's line: its text is theirs, its `> ` marker is the
                // field (24.11: clearing an answer took the answer line with it).
                let m = content.hasPrefix("> ") ? 2 : 1
                let markerEnd = ls + m
                let prevStart = ls > 0 ? text.lineRange(for: NSRange(location: ls - 1, length: 0)).location : nil
                let prev = prevStart.map { text.substring(with: NSRange(location: $0, length: ls - 1 - $0)) }
                if range.length == 0 {
                    if ls < r0 && r0 < markerEnd { return false }
                    if r0 == ls && !replacement.isEmpty && !repEndsLine { return false }
                } else if r1 == ls && r0 < ls {
                    if !isLineStart(r0) && !repEndsLine { return false }
                } else if r0 < markerEnd && r1 > ls {
                    let task = owningTask(of: ls, in: text)
                    let taskCovered = task.map { r0 <= $0.location && r1 >= NSMaxRange($0) } ?? false
                    let samePerson = prev.map { isComment($0) && !isAgentComment($0) } ?? false
                    let designedJoin = r0 == ls - 1 && r1 == markerEnd && samePerson
                    let answerSlot = prev.map(isAgentComment) ?? false
                    let lineGone = (r0 <= ls - 1 && r1 >= le) || (r0 <= ls && r1 >= le + (hasNL ? 1 : 0) && hasNL)
                    if !(taskCovered || designedJoin || (lineGone && !answerSlot && replacement.isEmpty)) { return false }
                }
            }
            if isAgentComment(content) {
                if range.length == 0 {
                    if ls < r0 && r0 < le { return false }
                    if r0 == le && !replacement.isEmpty && !repStartsLine { return false }
                    if r0 == ls && !replacement.isEmpty && !repEndsLine { return false }
                } else if r1 <= ls {
                    // Ends where the line starts: it would join what is left before.
                    if r1 == ls && !isLineStart(r0) && !repEndsLine { return false }
                } else if hasNL && r0 >= le + 1 {
                    // After this line.
                } else if r0 >= le {
                    // Only its line break: what follows would join it.
                    let joins = r1 < length && text.character(at: r1) != 0x0A
                    if (joins && !repStartsLine) || (!replacement.isEmpty && !repStartsLine) { return false }
                } else if r0 <= ls && r1 >= le {
                    // All of it: only with its task.
                    if let task = owningTask(of: ls, in: text), !(r0 <= task.location && r1 >= NSMaxRange(task)) { return false }
                    // Whatever stays before and after must not run into one line with the replacement.
                } else {
                    return false
                }
            }
            if NSMaxRange(line) > r1 + 1 || NSMaxRange(line) >= length { break }
            i = NSMaxRange(line)
        }
        return true
    }

    /// A person's edit refused by `editKeepsAgentLines` that stays on one of
    /// their field lines: the part of it after the `> ` marker, so clearing an
    /// answer clears its text and keeps the line. Nil when nothing of it may go.
    static func fieldTextPart(_ text: NSString, range: NSRange) -> NSRange? {
        guard range.location <= text.length else { return nil }
        let line = text.lineRange(for: NSRange(location: range.location, length: 0))
        let raw = text.substring(with: line)
        let content = raw.hasSuffix("\n") ? String(raw.dropLast()) : raw
        guard isComment(content), !isAgentComment(content) else { return nil }
        let markerEnd = line.location + (content.hasPrefix("> ") ? 2 : 1)
        let le = line.location + (content as NSString).length
        guard NSMaxRange(range) <= NSMaxRange(line) else { return nil }
        let from = max(range.location, markerEnd), to = min(NSMaxRange(range), le)
        return to > from || (range.length == 0 && from <= le) ? NSRange(location: from, length: max(0, to - from)) : nil
    }

    /// The task line (its text, no line break) whose field holds the line at `ls`.
    private static func owningTask(of ls: Int, in text: NSString) -> NSRange? {
        var k = ls
        while k > 0 {
            let line = text.lineRange(for: NSRange(location: k - 1, length: 0))
            let t = text.substring(with: line).trimmingCharacters(in: .newlines)
            if isTask(t) { return NSRange(location: line.location, length: (t as NSString).length) }
            guard isComment(t) else { return nil }
            k = line.location
        }
        return nil
    }
}
