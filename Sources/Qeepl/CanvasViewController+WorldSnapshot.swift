import AppKit

/// Cache by pane identity and revision: untouched notes are never read or parsed.
final class WorldSnapshotBuilder {
    private struct NoteCache {
        var pane: ObjectIdentifier
        var revision: Int
        var tasks: [WorldTask]
    }
    private var notes: [String: NoteCache] = [:]
    private var profile: String?

    func reset() { notes.removeAll(); profile = nil }

    func snapshot(_ controller: CanvasViewController) -> WorldSnapshot {
        let currentProfile = controller.session.activeProfileID
        if profile != currentProfile { notes.removeAll(); profile = currentProfile }
        let allLinks = controller.links + controller.remoteLinks
        var tasks: [WorldTask] = []
        let windows = controller.canvasWindows.map { window -> WorldWindow in
            if let note = window.contentPane as? NotePane {
                let identity = ObjectIdentifier(note)
                if notes[window.id]?.pane != identity || notes[window.id]?.revision != note.textRevision {
                    var occurrences: [String: Int] = [:]
                    let entries = NoteText.tasks(in: note.text).map { task -> WorldTask in
                        let ordinal = occurrences[task.text, default: 0]
                        occurrences[task.text] = ordinal + 1
                        let state = task.archived || ![" ", ">"].contains(task.box) ? "closed"
                            : (task.box == ">" ? "working" : "queued")
                        return WorldTask(noteID: window.id, id: task.text + "#\(ordinal)", text: task.text, state: state)
                    }
                    notes[window.id] = NoteCache(pane: identity, revision: note.textRevision, tasks: entries)
                }
                tasks += notes[window.id]?.tasks ?? []
            }
            // Use state already held by the views. Do not scan process trees
            // or parse terminal transcripts on the subscription cadence.
            let pane = window.contentPane as? TerminalPane
            let remote = window.contentPane as? RemoteTerminalPane
            let lastAgent = MainActor.assumeIsolated { pane?.simple?.lastAgent ?? remote?.simple?.lastAgent }
            let cachedAgent = pane?.knownAgentKind ?? lastAgent
            let frozen = pane?.frozenCommand
            let codex = window.remoteCodex || cachedAgent == "codex" || frozen.map(TerminalPane.isCodexCommand) == true
            let claude = window.remoteClaude || pane?.claudeSessionID != nil || cachedAgent == "claude"
                || frozen.map { TerminalPane.claudeCommand($0) != nil } == true || window.hookDriven
            let isMirror = window.kind == .remote || window.isNoteMirror
            return WorldWindow(id: window.id, title: window.title,
                               x: window.frame.minX, y: window.frame.minY,
                               w: window.frame.width, h: window.frame.height,
                               type: window.isNoteMirror ? "remote-note" : window.kind.rawValue,
                               agent: codex ? "codex" : (claude ? "claude" : nil),
                               agentState: window.agentState.rawValue,
                               workKind: window.agentState == .working ? window.worldWorkKind : nil,
                               asleep: window.isLocked,
                               dockedTo: Set(allLinks.compactMap { $0.other(than: window.id) }).sorted(),
                               mirror: isMirror, connected: !window.isOfflineMirror)
        }.sorted { $0.id < $1.id }
        let ids = Set(windows.map(\.id))
        notes = notes.filter { ids.contains($0.key) }
        let camera = controller.camera()
        return WorldSnapshot(profile: currentProfile, windows: windows,
                             camera: WorldCamera(x: camera.center.x, y: camera.center.y, zoom: camera.zoom),
                             tasks: tasks.sorted { $0.key < $1.key })
    }
}
