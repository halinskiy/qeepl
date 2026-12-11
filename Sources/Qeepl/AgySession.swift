import AppKit
import Darwin

// Google's Antigravity CLI (`agy`, Gemini models) as an agent of the canvas
// (0.4.372), next to Claude and Codex.
//  - Its conversation: each running agy keeps the database of its current
//    conversation open (~/.gemini/antigravity-cli/conversations/<id>.db), and
//    writes the steps of it as JSON lines to
//    ~/.gemini/antigravity-cli/brain/<id>/.system_generated/logs/transcript.jsonl:
//    the person's prompt (USER_INPUT), the model's words and tool calls
//    (PLANNER_RESPONSE), tool results (GENERIC), notices (SYSTEM_MESSAGE,
//    ERROR_MESSAGE). The simple view reads that file.
//  - Its screen: the box ("> …") between two rules, a line of hints and the
//    model under it, its spinner line above it while it works.
//  - Its hooks (~/.gemini/config/hooks.json): before each model call and at
//    the end of a turn agy runs `qeeplctl agy-hook`, which gives a docked agy
//    the note's context and the person's answers, as Claude's hooks do.

/// agy's file, one step per line, as the simple view's messages.
enum AgyTranscript {
    private static let plainDates: ISO8601DateFormatter = {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime]
        return f
    }()

    static func date(_ value: Any?) -> Date? {
        guard let s = value as? String else { return nil }
        return plainDates.date(from: s) ?? ISO8601DateFormatter.fractional.date(from: s)
    }

    /// One line of the file. A prompt; the model's words before its tool
    /// calls (a step, with what the calls do); its last words with no call
    /// after them, which end the turn. Tool results, thinking, hook notices
    /// and retried errors are left out.
    static func messages<S: StringProtocol>(line: S) -> [ClaudeTranscript.Message] {
        guard let obj = try? JSONSerialization.jsonObject(with: Data(line.utf8)) as? [String: Any] else { return [] }
        return messages(step: obj)
    }

    static func messages(step: [String: Any]) -> [ClaudeTranscript.Message] {
        let at = date(step["created_at"])
        let content = (step["content"] as? String) ?? ""
        switch step["type"] as? String {
        case "USER_INPUT":
            // Only what the person typed: agy also writes notices of its own
            // as input of the system.
            let source = (step["source"] as? String) ?? ""
            guard source != "SYSTEM", source != "MODEL" else { return [] }
            let text = prompt(content)
            guard !text.isEmpty else { return [] }
            return [ClaudeTranscript.Message(user: true, text: text, at: at)]
        case "PLANNER_RESPONSE":
            let words = content.trimmingCharacters(in: .whitespacesAndNewlines)
            let calls = (step["tool_calls"] as? [[String: Any]]) ?? []
            if calls.isEmpty {
                // The model ended without a call: these are its words to the person.
                var out: [ClaudeTranscript.Message] = []
                if !words.isEmpty { out.append(ClaudeTranscript.Message(user: false, text: words, at: at)) }
                out.append(ClaudeTranscript.Message(user: false, text: "", at: at, end: true))
                return out
            }
            var m = ClaudeTranscript.Message(user: false, text: words, at: at)
            m.mark = .tool
            m.doing = calls.compactMap { call in
                (call["name"] as? String).flatMap { label(name: $0, args: call["args"] as? [String: Any] ?? [:]) }
            }.last
            return [m]
        default:
            return []
        }
    }

    /// The person's words in a prompt: agy wraps them in <USER_REQUEST> and
    /// adds blocks of its own (the time, a changed setting).
    static func prompt(_ content: String) -> String {
        if let open = content.range(of: "<USER_REQUEST>"),
           let close = content.range(of: "</USER_REQUEST>", range: open.upperBound..<content.endIndex) {
            return String(content[open.upperBound..<close.lowerBound]).trimmingCharacters(in: .whitespacesAndNewlines)
        }
        var text = content
        while let open = text.range(of: #"<([A-Z][A-Z_]+)>"#, options: .regularExpression) {
            let tag = String(text[open]).dropFirst().dropLast()
            guard let close = text.range(of: "</\(tag)>", range: open.upperBound..<text.endIndex) else { break }
            text.removeSubrange(open.lowerBound..<close.upperBound)
        }
        return text.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// agy writes a call's string arguments JSON-quoted ("\"ls -la\"").
    static func unquote(_ value: Any?) -> String? {
        guard let s = (value as? String)?.trimmingCharacters(in: .whitespacesAndNewlines), !s.isEmpty else { return nil }
        if s.count >= 2, s.hasPrefix("\""), s.hasSuffix("\""),
           let inner = try? JSONSerialization.jsonObject(with: Data(s.utf8), options: .fragmentsAllowed) as? String {
            return inner
        }
        return s
    }

    /// Calls that are agy's own bookkeeping, not work the person follows.
    static let quiet: Set<String> = ["update_steps"]

    /// What a call does, in a few words: the summary agy gave it, else the
    /// file it reads or edits, the command it runs, what it looks for.
    static func label(name: String, args: [String: Any]) -> String? {
        guard !quiet.contains(name) else { return nil }
        func text(_ key: String) -> String? {
            guard let value = unquote(args[key]) else { return nil }
            let first = value.split(whereSeparator: \.isNewline).first.map { $0.trimmingCharacters(in: .whitespaces) } ?? ""
            guard !first.isEmpty else { return nil }
            return first.count > 140 ? String(first.prefix(139)) + "…" : first
        }
        if let summary = text("toolSummary") ?? text("toolAction") { return summary }
        let file = (text("AbsolutePath") ?? text("TargetFile") ?? text("Path")).map { ($0 as NSString).lastPathComponent }
        switch name {
        case "view_file", "read_file": return file.map { L("Read %@", $0) } ?? name
        case "write_to_file", "write_file": return file.map { L("Write %@", $0) } ?? name
        case "replace_file_content", "multi_replace_file_content", "edit_file": return file.map { L("Edit %@", $0) } ?? name
        case "run_command": return text("CommandLine") ?? name
        case "search_web": return text("query").map { L("Search the web for %@", "“" + $0 + "”") } ?? name
        case "grep_search", "code_search": return (text("Query") ?? text("query")).map { L("Search for %@", "“" + $0 + "”") } ?? name
        default: return name.replacingOccurrences(of: "_", with: " ")
        }
    }
}

/// Which conversation the agy in a terminal is in: the one whose database it
/// holds open. Its file sits in the brain folder of the same app folder.
enum AgySessions {
    static var appData: URL {
        FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".gemini/antigravity-cli")
    }

    static func isTranscript(_ path: String) -> Bool {
        path.hasSuffix("/.system_generated/logs/transcript.jsonl") && path.contains("/brain/")
    }

    /// The conversations an open file list names: `…/conversations/<id>.db`,
    /// with the app folder they belong to.
    static func conversations(in openFiles: [String]) -> [(appData: String, id: String)] {
        var out: [(String, String)] = []
        for path in openFiles where path.hasSuffix(".db") {
            let dir = (path as NSString).deletingLastPathComponent
            guard (dir as NSString).lastPathComponent == "conversations" else { continue }
            let id = ((path as NSString).lastPathComponent as NSString).deletingPathExtension
            guard UUID(uuidString: id) != nil, !out.contains(where: { $0.1 == id }) else { continue }
            out.append(((dir as NSString).deletingLastPathComponent, id))
        }
        return out
    }

    static func transcript(appData: String, conversation id: String) -> String {
        (appData as NSString).appendingPathComponent("brain/\(id)/.system_generated/logs/transcript.jsonl")
    }

    /// The file of the conversation the agy with this pid is in; with several
    /// open (it switched, or keeps a subagent's), the one written last.
    static func transcriptPath(pid: pid_t) -> String? {
        transcriptPath(openFiles: CodexSessions.openFiles(pid))
    }

    static func transcriptPath(openFiles: [String]) -> String? {
        // agy keeps the conversation's database open only while it talks to
        // the model; its folder in brain/ stays open as long as the
        // conversation is on the screen (07.12: after an error the view lost
        // the file and went away).
        let held = openFiles.compactMap { file -> String? in
            guard let range = file.range(of: "/brain/") else { return nil }
            let id = file[range.upperBound...].prefix { $0 != "/" }
            guard !id.isEmpty else { return nil }
            return String(file[..<range.upperBound]) + id + "/.system_generated/logs/transcript.jsonl"
        }
        let paths = Set(conversations(in: openFiles).map { transcript(appData: $0.appData, conversation: $0.id) } + held)
            .filter { FileManager.default.fileExists(atPath: $0) }
        return paths.max { modified($0) < modified($1) }
    }

    private static func modified(_ path: String) -> Date {
        ((try? FileManager.default.attributesOfItem(atPath: path))?[.modificationDate] as? Date) ?? .distantPast
    }
}

/// agy's bottom on the screen, in the terms of Claude's (`ClaudeScreen.Bottom`):
///
///     ⢿  Thinking... 12s
///     ──────────────────────────────
///     > the prompt being typed
///     ──────────────────────────────
///     ? for shortcuts        auto · Gemini 4 Hydrogen · high
enum AgyScreen {
    /// The box: the lowest pair of rules near the end with "> …" right under
    /// the upper one. No such box (a permission question, a panel): the
    /// plain terminal shows it.
    static func bottom(_ rows: [String]) -> ClaudeScreen.Bottom {
        // agy draws inline: under a short conversation the rest of the window is empty.
        guard let end = rows.lastIndex(where: { !$0.trimmingCharacters(in: .whitespaces).isEmpty }) else { return .none }
        let rules = (max(0, end - 24)...end).filter { isRule(rows[$0]) }
        // The lowest two: higher up a rule under agy's banner has the first
        // prompt under it, just like the box.
        guard rules.count >= 2 else { return .none }
        let lower = rules[rules.count - 1], upper = rules[rules.count - 2]
        guard lower - upper >= 2, lower - upper <= 12, isBoxRow(rows[upper + 1]) else { return .none }
        // Under the box only agy's hints, or a list it opened under them.
        let below = rows[(lower + 1)...].filter { !$0.trimmingCharacters(in: .whitespaces).isEmpty }
        guard below.count <= 12 else { return .none }
        return .input(top: top(rows, upper: upper))
    }

    static func isRule(_ row: String) -> Bool {
        let t = row.trimmingCharacters(in: .whitespaces)
        return t.count >= 8 && t.allSatisfy { $0 == "─" }
    }

    /// ">" alone (an empty box), or "> " and the words in it.
    static func isBoxRow(_ row: String) -> Bool {
        row == ">" || row.hasPrefix("> ") || row.trimmingCharacters(in: .whitespaces) == ">"
    }

    /// The box's upper rule, or agy's own lines right above it: its spinner
    /// line ("⢿  Thinking... 12s", "Model unavailable, retrying") and its
    /// notices ("┃ Auto is now the default agent mode … esc to dismiss").
    /// They stay the terminal: they say what agy does right now.
    static func top(_ rows: [String], upper: Int) -> Int {
        var top = upper
        var k = upper - 1
        while k >= 0, upper - k <= 10 {
            let t = rows[k].trimmingCharacters(in: .whitespaces)
            if isStatus(t) { top = k; k -= 1; continue }
            if t.isEmpty, k > 0, isStatus(rows[k - 1].trimmingCharacters(in: .whitespaces)) { k -= 1; continue }
            break
        }
        return top
    }

    static func isStatus(_ trimmed: String) -> Bool {
        guard let first = trimmed.unicodeScalars.first else { return false }
        return (0x2800...0x28FF).contains(first.value) || first == "┃"
    }
}

/// Qeepl's hooks for agy, in the hooks file every agy of this Mac reads
/// (~/.gemini/config/hooks.json): before each model call (PreInvocation) and
/// when a turn ends (Stop). Outside a Qeepl terminal they answer `{}` at once.
enum AgyHooks {
    static var home = FileManager.default.homeDirectoryForCurrentUser
    static var configDirectory: URL { home.appendingPathComponent(".gemini/config") }
    static var file: URL { configDirectory.appendingPathComponent("hooks.json") }

    /// agy reads the hook's answer from its output: it always gets a JSON object.
    static let command = "[ -z \"$QEEPL_WINDOW_ID\" ] && echo '{}' || qeeplctl agy-hook 2>/dev/null || echo '{}'"
    static let name = "qeepl"

    static var spec: [String: Any] {
        let handler: [String: Any] = ["type": "command", "command": command, "timeout": 5]
        return ["PreInvocation": [handler], "Stop": [handler]]
    }

    /// agy (or Antigravity) is on this Mac.
    static var present: Bool { FileManager.default.fileExists(atPath: configDirectory.path) }

    /// Into the hooks file, keeping every other named hook in it. Nothing is
    /// written when Qeepl's hook is there as it is.
    static func installIfPresent() {
        guard present else { return }
        do { try install() } catch { Log.error("activity", "agy hooks failed: \(error)") }
    }

    static func install() throws {
        var json: [String: Any] = [:]
        if let data = try? Data(contentsOf: file), !data.isEmpty {
            guard let existing = try JSONSerialization.jsonObject(with: data) as? [String: Any] else {
                throw NSError(domain: "AgyHooks", code: 1, userInfo: [NSLocalizedDescriptionKey: "\(file.path) is not a JSON object"])
            }
            json = existing
        }
        if let current = json[name] as? [String: Any], NSDictionary(dictionary: current).isEqual(to: spec) { return }
        json[name] = spec
        let data = try JSONSerialization.data(withJSONObject: json, options: [.prettyPrinted, .sortedKeys])
        try FileManager.default.createDirectory(at: configDirectory, withIntermediateDirectories: true)
        try data.write(to: file, options: .atomic)
        Log.info("activity", "agy hooks in \(file.path)")
    }

    /// The qeepl MCP in agy's own config (`agy mcp add` writes it there).
    static func hasQeeplMCP() -> Bool {
        guard let data = try? Data(contentsOf: configDirectory.appendingPathComponent("mcp_config.json")),
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return false }
        return (json["mcpServers"] as? [String: Any])?["qeepl"] != nil
    }
}

extension CanvasViewController {
    /// What Claude is told to run with Bash in the background, in agy's
    /// words: agy wakes when a command it left running in the background ends.
    static func forAgy(_ text: String) -> String {
        text.replacingOccurrences(of: "(Bash with run_in_background: true)", with: "(run_command, left running in the background)")
            .replacingOccurrences(of: "with Bash run_in_background: true", with: "as a command left running in the background (run_command)")
    }

    /// `qeeplctl agy-hook` from an agy in one of the terminals. Before the
    /// first model call of a prompt it gets what a Claude gets with its
    /// prompt (a docked note's rules, answers, polls); before the next calls
    /// the person's new answers; its Stop may be held for an answer it owes.
    func handleAgyHook(_ request: [String: Any]) -> [String: Any] {
        guard let id = request["id"] as? String,
              let w = canvasWindows.first(where: { $0.id == id && !$0.isMirror }),
              let pane = w.contentPane as? TerminalPane else { return ["ok": true] }
        // The hook names transcript_full.jsonl (tool output whole); the steps
        // I read are in transcript.jsonl next to it.
        if let named = request["transcript"] as? String {
            let path = named.hasSuffix("/transcript_full.jsonl")
                ? (named as NSString).deletingLastPathComponent + "/transcript.jsonl" : named
            if AgySessions.isTranscript(path) { pane.agyHookTranscript = path }
        }
        switch (request["event"] as? String) ?? "" {
        case "PreInvocation":
            let input = (request["input"] as? String) ?? ""
            let first = ((request["invocation"] as? Int) ?? 0) == 0 || pane.agyLastInput != input
            pane.agyLastInput = input
            if first {
                w.applyHookEvent(event: "UserPromptSubmit", tool: "", type: "", message: nil)
                NoteFeed.byTerminal[id]?.spinDenials = 0
                return ["ok": true, "context": linkContext(for: id).map(Self.forAgy) as Any]
            }
            w.applyHookEvent(event: "PostToolUse", tool: "", type: "", message: nil)
            var reply = handleNoteHook(["id": id, "event": "PostToolUse", "tool": "", "input": ""])
            if let context = reply["context"] as? String { reply["context"] = Self.forAgy(context) }
            return reply
        case "Stop":
            var reply = handleNoteHook(["id": id, "event": "Stop", "active": (request["active"] as? Bool) ?? false])
            if let reason = reply["reason"] as? String { reply["reason"] = Self.forAgy(reason) }
            if (reply["block"] as? Bool) != true {
                pane.agyLastInput = nil
                w.applyHookEvent(event: "Stop", tool: "", type: "", message: nil)
                stopSpinners(of: id)
            }
            return reply
        default:
            return ["ok": true]
        }
    }
}
