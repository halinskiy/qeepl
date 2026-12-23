import Foundation

/// The agents a Claude in a terminal started with its Agent tool, read from
/// its conversation file (09.12). Claude runs them inside its own process, so
/// the jobs chip, which lists the agent's child processes, never showed them:
/// the window looked finished ("Done in 14s") while five agents worked on.
///
/// What the file says, Claude Code 2.1.33x:
/// - an assistant `tool_use` named "Agent" (or "Task") with `input.description`;
/// - its `tool_result`: `toolUseResult.status` "async_launched" and its
///   `agentId` for one in the background, anything else once a foreground
///   one is through;
/// - `<task-notification>` with `<task-id>` (the agentId), `<tool-use-id>` and
///   `<status>` each time a background one stops;
/// - a `SendMessage` to its agentId sets it going again.
/// A `Workflow` call (Claude's orchestration, 2.1.346) is one line too: its
/// result has `taskId` and `transcriptDir`, where `journal.jsonl` tells of
/// the agents it started and finished (12.12: the simple view showed nothing
/// of a workflow at work, the terminal "Waiting for 1 dynamic workflow").
struct SubagentLog: Equatable {
    struct Agent: Equatable {
        var description: String
        var since: Date?
        var running: Bool
        /// Its Agent call's tool_use id (`toolUseId` in its meta file).
        var id = ""
        /// 1: Claude's own; 2 and more: an agent's agent.
        var depth = 1
        /// A workflow Claude runs, not one agent.
        var workflow = false
        /// A workflow's folder of its agents (`journal.jsonl`).
        var runDir: String?
        /// A workflow's agents finished and started so far.
        var done = 0
        var total = 0
    }

    private(set) var agents: [String: Agent] = [:]
    private var order: [String] = []
    private var byAgentID: [String: String] = [:]

    /// The ones still at work, oldest first.
    var running: [Agent] { order.compactMap { agents[$0] }.filter(\.running) }
    /// Every call it has read, at work or not.
    var known: Set<String> { Set(agents.keys) }

    /// Calls whose result is still to come (a foreground agent, or one not
    /// yet told launched): the lines worth reading for them.
    var awaited: [String] {
        let launched = Set(byAgentID.values)
        return order.filter { agents[$0]?.running == true && !launched.contains($0) }
    }

    /// Claude reads a web page through an agent of its own making
    /// ("web-fetch"). Its terminal shows one call, "Fetch(https://…)", with no
    /// agent's row (2.1.353): a step like any other, not an agent at work.
    static let fetcher = "web-fetch"
    static func fetches(_ input: [String: Any]?) -> Bool { input?["subagent_type"] as? String == fetcher }

    static let stops: Set<String> = ["completed", "failed", "killed", "stopped", "error", "cancelled"]

    mutating func read<S: StringProtocol>(line: S) {
        let calls = line.contains("\"tool_use\"")
            && (line.contains("\"name\":\"Agent\"") || line.contains("\"name\":\"Task\"") || line.contains("\"name\":\"SendMessage\"")
                || line.contains("\"name\":\"Workflow\""))
        let results = line.contains("\"tool_result\"") && !agents.isEmpty
        let notes = line.contains("<task-notification>") && !agents.isEmpty
        guard calls || results || notes else { return }
        // A JSON writer may escape the slash of a closing tag.
        if notes { readNotifications(String(line).replacingOccurrences(of: "<\\/", with: "</")) }
        guard calls || results,
              let obj = try? JSONSerialization.jsonObject(with: Data(line.utf8)) as? [String: Any],
              // Not the copies of requests Claude Code keeps ("api-request-blob"):
              // they repeat old calls without their times.
              let type = obj["type"] as? String, type == "assistant" || type == "user",
              obj["isSidechain"] as? Bool != true,
              let msg = obj["message"] as? [String: Any],
              let parts = msg["content"] as? [[String: Any]] else { return }
        let at = (obj["timestamp"] as? String).flatMap { ISO8601DateFormatter.fractional.date(from: $0) }
        for part in parts {
            switch part["type"] as? String {
            case "tool_use":
                guard let id = part["id"] as? String, let input = part["input"] as? [String: Any] else { continue }
                switch part["name"] as? String {
                case "Agent", "Task":
                    if Self.fetches(input) { continue }
                    let words = (input["description"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
                    if agents[id] == nil { order.append(id) }
                    agents[id] = Agent(description: words.isEmpty ? (input["subagent_type"] as? String ?? "agent") : words,
                                       since: at, running: true, id: id)
                case "Workflow":
                    if agents[id] == nil { order.append(id) }
                    agents[id] = Agent(description: Self.workflowWords(input), since: at, running: true, id: id, workflow: true)
                case "SendMessage":
                    if let to = input["to"] as? String, let tid = byAgentID[to], agents[tid] != nil {
                        agents[tid]?.running = true
                        agents[tid]?.since = at
                    }
                default: break
                }
            case "tool_result":
                guard let tid = part["tool_use_id"] as? String, agents[tid] != nil else { continue }
                let result = obj["toolUseResult"] as? [String: Any]
                if result?["status"] as? String == "async_launched",
                   let agentID = result?["agentId"] as? String ?? result?["taskId"] as? String {
                    byAgentID[agentID] = tid
                    if let dir = result?["transcriptDir"] as? String { agents[tid]?.runDir = dir }
                } else {
                    agents[tid]?.running = false
                }
            default: break
            }
        }
    }

    /// A workflow in a few words, as Claude Code names it under its call:
    /// its script's `meta.description`, else its name.
    static func workflowWords(_ input: [String: Any]) -> String {
        let script = input["script"] as? String ?? ""
        for key in ["description", "name"] {
            let pattern = key + #":\s*(['"`])((?:(?!\1).)+)\1"#
            if let r = script.range(of: pattern, options: .regularExpression) {
                let found = String(script[r])
                if let q = found.firstIndex(where: { "'\"`".contains($0) }) {
                    let words = found[found.index(after: q)..<found.index(before: found.endIndex)]
                    let line = words.trimmingCharacters(in: .whitespaces)
                    if !line.isEmpty { return line }
                }
            }
        }
        if let name = input["name"] as? String, !name.isEmpty { return name }
        return "workflow"
    }

    /// A workflow's agents from its journal: those with a result (or an
    /// error) and all it started.
    static func workflowProgress(journal: String) -> (done: Int, total: Int) {
        var started = Set<String>(), ended = Set<String>()
        for line in journal.split(separator: "\n") {
            guard let o = try? JSONSerialization.jsonObject(with: Data(line.utf8)) as? [String: Any],
                  let id = o["agentId"] as? String else { continue }
            switch o["type"] as? String {
            case "started": started.insert(id)
            case "result", "error", "failed", "killed", "cancelled": ended.insert(id)
            default: break
            }
        }
        return (ended.intersection(started).count, started.count)
    }

    private mutating func readNotifications(_ line: String) {
        func tag(_ name: String, in text: Substring) -> String? {
            guard let open = text.range(of: "<\(name)>"), let close = text.range(of: "</\(name)>", range: open.upperBound..<text.endIndex) else { return nil }
            return String(text[open.upperBound..<close.lowerBound]).trimmingCharacters(in: .whitespacesAndNewlines)
        }
        var rest = line[...]
        while let open = rest.range(of: "<task-notification>") {
            let end = rest.range(of: "</task-notification>", range: open.upperBound..<rest.endIndex)?.upperBound ?? rest.endIndex
            let note = rest[open.upperBound..<end]
            rest = rest[end...]
            guard let status = tag("status", in: note), Self.stops.contains(status) else { continue }
            let tid = tag("tool-use-id", in: note).flatMap { agents[$0] == nil ? nil : $0 }
                ?? tag("task-id", in: note).flatMap { byAgentID[$0] }
            if let tid { agents[tid]?.running = false }
        }
    }
}

/// Claude's own record of each agent it started, at any depth, an agent's
/// agents too: `<conversation>/subagents/agent-<id>.meta.json`, with
/// `"finished": true` once it is through (Claude Code 2.1.33x). The
/// conversation's log tells only of Claude's own agents (10.12: the agents a
/// forked agent started never showed in the chip).
struct SubagentMeta: Equatable {
    var toolUseID: String
    var description: String
    var depth: Int
    var finished: Bool
    /// The file's time: while it is unfinished, when the agent started.
    var at: Date

    init(toolUseID: String, description: String, depth: Int, finished: Bool, at: Date) {
        self.toolUseID = toolUseID
        self.description = description
        self.depth = depth
        self.finished = finished
        self.at = at
    }

    init?(json: Data, at: Date) {
        guard let o = try? JSONSerialization.jsonObject(with: json) as? [String: Any],
              let id = o["toolUseId"] as? String, o["agentType"] as? String != SubagentLog.fetcher else { return nil }
        let words = (o["description"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        self.init(toolUseID: id, description: words.isEmpty ? (o["agentType"] as? String ?? "agent") : words,
                  depth: (o["spawnDepth"] as? NSNumber)?.intValue ?? 1,
                  finished: (o["finished"] as? Bool) == true, at: at)
    }

    /// The agents at work: the log's, unless their meta file says they are
    /// through, and the unfinished ones the log does not tell of, started
    /// since this Claude did (an older Claude took its agents with it).
    static func merge(log: SubagentLog, metas: [SubagentMeta], started: Date?) -> [SubagentLog.Agent] {
        let finished = Set(metas.filter(\.finished).map(\.toolUseID))
        let known = log.known
        var out = log.running.filter { !finished.contains($0.id) }
        for m in metas.sorted(by: { $0.at < $1.at }) where !m.finished && !known.contains(m.toolUseID) {
            out.append(SubagentLog.Agent(description: m.description, since: m.at, running: true, id: m.toolUseID, depth: m.depth))
        }
        for k in out.indices where out[k].workflow {
            guard let dir = out[k].runDir,
                  let journal = try? String(contentsOfFile: dir + "/journal.jsonl", encoding: .utf8) else { continue }
            (out[k].done, out[k].total) = SubagentLog.workflowProgress(journal: journal)
        }
        guard let started else { return out }
        return out.filter { a in a.since.map { $0 >= started } ?? true }
    }
}

/// Reads a terminal's conversation file as it grows, for its `SubagentLog`,
/// off the main thread: conversations run to hundreds of megabytes.
final class SubagentWatch: @unchecked Sendable {
    private static let queue = DispatchQueue(label: "qeepl.subagents", qos: .utility)
    private var reader = SubagentReader()
    private var latest: [SubagentLog.Agent] = []
    private var reading = false

    /// The agents at work as last read; starts the next read. `metas`: the
    /// meta files as a server sent them (`RemoteTalk`); nil reads them next
    /// to the conversation.
    func running(path: String?, started: Date? = nil, metas remote: [SubagentMeta]? = nil) -> [SubagentLog.Agent] {
        if path == nil { latest = [] }
        guard !reading else { return latest }
        reading = true
        Self.queue.async { [self] in
            _ = reader.read(path: path)
            let metas = remote ?? path.map { reader.metas(of: $0) } ?? []
            let now = path == nil ? [] : SubagentMeta.merge(log: reader.log, metas: metas, started: started)
            DispatchQueue.main.async { [self] in
                latest = now
                reading = false
            }
        }
        return latest
    }
}

/// The reading itself: from where it stopped, whole lines only, a line
/// turned into text only when its bytes may be about an agent.
struct SubagentReader {
    private var path: String?
    private var offset: UInt64 = 0
    private var rest = Data()
    private(set) var log = SubagentLog()
    /// Meta files read, by name, with the time they were read at.
    private var metaCache: [String: (at: Date, meta: SubagentMeta?)] = [:]
    /// Where a file seen for the first time is read from its end: agents
    /// started further back have long finished. A Claude with pictures in
    /// its conversation writes megabytes a minute.
    static var firstRead: UInt64 = 32 << 20

    private static let marks = ["\"name\":\"Agent\"", "\"name\":\"Task\"", "\"name\":\"SendMessage\"", "\"name\":\"Workflow\"",
                                "<task-notification>", "async_launched"].map { Data($0.utf8) }
    private static let copies = ["\"type\":\"api-request", "\"type\":\"data-flow"].map { Data($0.utf8) }

    /// The meta files beside a conversation (`SubagentMeta`), each read
    /// again only when it changed.
    mutating func metas(of path: String) -> [SubagentMeta] {
        let dir = (path as NSString).deletingPathExtension + "/subagents"
        let fm = FileManager.default
        guard let names = try? fm.contentsOfDirectory(atPath: dir) else { metaCache = [:]; return [] }
        var out: [SubagentMeta] = []
        var seen: [String: (at: Date, meta: SubagentMeta?)] = [:]
        for name in names where name.hasSuffix(".meta.json") {
            let file = dir + "/" + name
            guard let at = (try? fm.attributesOfItem(atPath: file))?[.modificationDate] as? Date else { continue }
            let entry: (at: Date, meta: SubagentMeta?)
            if let cached = metaCache[name], cached.at == at {
                entry = cached
            } else {
                entry = (at, fm.contents(atPath: file).flatMap { SubagentMeta(json: $0, at: at) })
            }
            seen[name] = entry
            if let m = entry.meta { out.append(m) }
        }
        metaCache = seen
        return out
    }

    mutating func read(path: String?) -> [SubagentLog.Agent] {
        guard let path else { self = SubagentReader(); return [] }
        if path != self.path { self = SubagentReader(); self.path = path }
        guard let handle = FileHandle(forReadingAtPath: path) else { return log.running }
        defer { try? handle.close() }
        let size = (try? handle.seekToEnd()) ?? 0
        if size < offset { self = SubagentReader(); self.path = path }
        var start = offset
        var partial = false
        if size > start + Self.firstRead {
            start = size - Self.firstRead
            partial = true
            rest = Data()
        }
        guard size > start else { return log.running }
        try? handle.seek(toOffset: start)
        guard let data = try? handle.read(upToCount: Int(size - start)) else { return log.running }
        offset = start + UInt64(data.count)
        var chunk = rest + data
        guard let last = chunk.lastIndex(of: 0x0A) else { rest = chunk; return log.running }
        rest = Data(chunk[(last + 1)...])
        chunk = chunk[..<last]
        var lines = chunk.split(separator: 0x0A, omittingEmptySubsequences: true)
        if partial, !lines.isEmpty { lines.removeFirst() }
        for line in lines {
            let head = line.prefix(48)
            if Self.copies.contains(where: { head.range(of: $0) != nil }) { continue }
            let awaited = log.awaited.map { Data($0.utf8) }
            guard Self.marks.contains(where: { line.range(of: $0) != nil })
                    || awaited.contains(where: { line.range(of: $0) != nil }),
                  let text = String(data: line, encoding: .utf8) else { continue }
            log.read(line: text)
        }
        return log.running
    }
}
