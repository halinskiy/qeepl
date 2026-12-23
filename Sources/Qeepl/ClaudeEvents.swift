import Foundation

/// Claude Code's own lines between the messages, in plain words, as its
/// terminal prints them (12.12: none of them was in the simple view):
/// "⏺ Background command "…" completed", "∷ Conversation compacted",
/// "※ recap: …", "∷ At your next prompt, Claude will be told it may retry …".
/// What a tool gave back, hook messages and a Stop hook's words are not
/// shown: Qeepl's people do not read code (Kostya, 12.12).
enum ClaudeEvents {
    static let task = "⏺"
    static let note = "∷"
    static let recap = "※"

    private static let marks: [[UInt8]] = [
        "<task-notification>", "\"compact_boundary\"", "\"away_summary\"", "\"permission_retry\"",
        "\"scheduled_task_fire\"",
    ].map { Array($0.utf8) }
    private static let sidechain = Array("\"isSidechain\":true".utf8)

    /// The events in a line of Claude's file, nil when it holds none.
    static func messages(_ line: ArraySlice<UInt8>) -> [ClaudeTranscript.Message]? {
        guard line.count < 400_000, marks.contains(where: { Bytes.contains(line, $0) }),
              !Bytes.contains(line.prefix(300), sidechain),
              let obj = try? JSONSerialization.jsonObject(with: Data(line)) as? [String: Any] else { return nil }
        let at = (obj["timestamp"] as? String).flatMap { ISO8601DateFormatter.fractional.date(from: $0) }
        func event(_ glyph: String, _ words: String, wakes: Bool = false) -> ClaudeTranscript.Message {
            var m = ClaudeTranscript.Message(user: false, text: words.trimmingCharacters(in: .whitespacesAndNewlines), at: at)
            m.event = glyph
            m.wakes = wakes
            return m
        }
        switch obj["type"] as? String {
        case "user":
            // A background command or agent finished while Claude was idle: it
            // wakes Claude with this as its prompt.
            guard let msg = obj["message"] as? [String: Any], obj["isMeta"] as? Bool != true else { return nil }
            let text = text(of: msg["content"])
            guard text.trimmingCharacters(in: .whitespacesAndNewlines).hasPrefix("<task-notification>") else { return nil }
            return [event(task, taskWords(text), wakes: true)]
        case "attachment":
            guard let a = obj["attachment"] as? [String: Any] else { return nil }
            switch a["type"] as? String {
            case "queued_command":
                // The same, arrived while Claude worked.
                guard (a["origin"] as? [String: Any])?["kind"] as? String == "task-notification" else { return nil }
                let text = text(of: a["prompt"])
                guard text.contains("<task-notification>") else { return nil }
                return [event(task, taskWords(text), wakes: true)]
            default: return nil
            }
        case "system":
            let content = (obj["content"] as? String) ?? ""
            switch obj["subtype"] as? String {
            case "compact_boundary": return [event(note, "Conversation compacted")]
            case "away_summary": return [event(recap, "recap: " + content)]
            case "permission_retry": return content.isEmpty ? [] : [event(note, content)]
            case "scheduled_task_fire": return [event(note, content.isEmpty ? "Running scheduled task" : content, wakes: true)]
            default: return nil
            }
        default: return nil
        }
    }

    /// `<summary>Background command "Run tests" completed (exit code 0)</summary>`,
    /// or the task's status when it has no summary.
    static func taskWords(_ text: String) -> String {
        func tag(_ name: String) -> String? {
            guard let open = text.range(of: "<\(name)>"),
                  let close = text.range(of: "</\(name)>", range: open.upperBound..<text.endIndex) else { return nil }
            let words = text[open.upperBound..<close.lowerBound].trimmingCharacters(in: .whitespacesAndNewlines)
            return words.isEmpty ? nil : words
        }
        // "(exit code 0)" says nothing to a person who does not read code.
        if let summary = tag("summary") {
            return summary.replacingOccurrences(of: #"\s*\(exit code \d+\)$"#, with: "", options: .regularExpression)
        }
        return "Background task " + (tag("status") ?? "finished")
    }

    /// The words of a message's content: its text, or its text parts joined.
    static func text(of content: Any?) -> String {
        if let s = content as? String { return s }
        return (content as? [[String: Any]] ?? []).compactMap { $0["type"] as? String == "text" ? $0["text"] as? String : nil }.joined(separator: "\n")
    }
}

/// Byte searches over a line of Claude's file, without parsing it.
enum Bytes {
    static func contains(_ hay: ArraySlice<UInt8>, _ needle: [UInt8]) -> Bool { find(hay, needle) != nil }

    static func find(_ hay: ArraySlice<UInt8>, _ needle: [UInt8]) -> Int? {
        guard hay.count >= needle.count, let first = needle.first else { return nil }
        var i = hay.startIndex
        let last = hay.endIndex - needle.count
        while i <= last {
            if hay[i] == first, hay[i..<(i + needle.count)].elementsEqual(needle) { return i }
            i += 1
        }
        return nil
    }
}
