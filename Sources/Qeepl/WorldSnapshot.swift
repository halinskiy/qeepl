import Foundation

struct WorldCamera: Codable, Equatable {
    var x: Double
    var y: Double
    var zoom: Double
}

struct WorldWindow: Codable, Equatable {
    var id: String
    var title: String
    var x: Double
    var y: Double
    var w: Double
    var h: Double
    var type: String
    var agent: String?
    var agentState: String
    var workKind: String?
    var asleep: Bool
    var dockedTo: [String]
    var mirror: Bool
    var connected: Bool

    // Optional agent fields are explicit nulls in the wire contract.
    enum CodingKeys: String, CodingKey {
        case id, title, x, y, w, h, type, agent, agentState, workKind, asleep, dockedTo, mirror, connected
    }
    func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(id, forKey: .id); try c.encode(title, forKey: .title)
        try c.encode(x, forKey: .x); try c.encode(y, forKey: .y)
        try c.encode(w, forKey: .w); try c.encode(h, forKey: .h)
        try c.encode(type, forKey: .type); try c.encode(agent, forKey: .agent)
        try c.encode(agentState, forKey: .agentState); try c.encode(workKind, forKey: .workKind)
        try c.encode(asleep, forKey: .asleep); try c.encode(dockedTo, forKey: .dockedTo)
        try c.encode(mirror, forKey: .mirror); try c.encode(connected, forKey: .connected)
    }
}

struct WorldTask: Codable, Equatable {
    var noteID: String
    var id: String
    var text: String
    var state: String
    var key: String { noteID + "\u{0}" + id }
}

struct WorldTaskEvent: Codable, Equatable {
    var event: String
    var noteID: String
    var id: String
    var text: String
    var state: String
    init(_ event: String, task: WorldTask) {
        self.event = event; noteID = task.noteID; id = task.id; text = task.text; state = task.state
    }
}

struct WorldFrame: Codable {
    var ok = true
    var type: String
    var version = 1
    var sequence: UInt64
    var profile: String
    var windows: [WorldWindow]?
    var camera: WorldCamera?
    var tasks: [WorldTask]?
    var upsert: [WorldWindow]?
    var removed: [String]?
    var taskEvents: [WorldTaskEvent]?
}

struct WorldSnapshot: Equatable {
    var profile: String
    var windows: [WorldWindow]
    var camera: WorldCamera
    var tasks: [WorldTask]

    func frame(after old: WorldSnapshot?, sequence: UInt64) -> WorldFrame? {
        guard let old, old.profile == profile else {
            return WorldFrame(type: "snapshot", sequence: sequence, profile: profile,
                              windows: windows, camera: camera, tasks: tasks)
        }
        guard self != old else { return nil }
        // Two windows with one id (a repeated `open` from the other Mac)
        // ended the app here (26.12): the first one counts.
        let previous = Dictionary(old.windows.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        let ids = Set(windows.map(\.id))
        let upsert = windows.filter { previous[$0.id] != $0 }
        let removed = old.windows.map(\.id).filter { !ids.contains($0) }
        let previousTasks = Dictionary(old.tasks.map { ($0.key, $0) }, uniquingKeysWith: { a, _ in a })
        let taskIDs = Set(tasks.map(\.key))
        var events: [WorldTaskEvent] = []
        for task in tasks {
            let before = previousTasks[task.key]
            if before == nil { events.append(WorldTaskEvent("added", task: task)) }
            if before?.state != task.state, task.state == "working" || task.state == "closed" {
                events.append(WorldTaskEvent(task.state, task: task))
            } else if let before, before != task {
                events.append(WorldTaskEvent("updated", task: task))
            }
        }
        events += old.tasks.filter { !taskIDs.contains($0.key) }.map { WorldTaskEvent("removed", task: $0) }
        return WorldFrame(type: "delta", sequence: sequence, profile: profile,
                          camera: camera == old.camera ? nil : camera, upsert: upsert,
                          removed: removed, taskEvents: events)
    }

    static func workKind(tool: String) -> String? {
        switch tool.lowercased() {
        case "read", "readfile", "read_file": return "read"
        case "grep", "glob", "search", "websearch", "webfetch": return "search"
        case "edit", "write", "multiedit", "apply_patch": return "edit"
        case "bash", "exec_command", "shell": return "command"
        case "task", "agent", "spawn_agent": return "subagents"
        case "": return nil
        default: return tool
        }
    }
}
