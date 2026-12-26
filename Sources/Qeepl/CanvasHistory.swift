import AppKit

/// Undo and redo on the canvas, as in Figma (0.4.203): ⌘Z puts
/// back the last rearrangement of windows or brings back the last closed
/// window, ⌘⇧Z does it again, ⌘⇧T reopens the last closed window whatever
/// came after it. Text keeps its own ⌘Z: a note or canvas text being edited
/// gets the keys first.
enum CanvasStep {
    /// Frames of the windows a drop (or a resize) moved, before and after,
    /// and the gap they stand at (26.12): after a change of Window Gap or
    /// docking mode they go back to the same cells at the gap then.
    case layout(before: [String: NSRect], after: [String: NSRect], gap: CGFloat)
    /// A window the person or an agent closed.
    case closed(ClosedWindow)
    /// A window of the other Mac closed from here (01.12: ⌘Z brought back
    /// older windows of this Mac instead): the Mac it lives on keeps it in its
    /// own history, ⌘Z here asks that Mac for it back. `peer` is the note's
    /// owner for a note, nil for a terminal of the connected host.
    case closedThere(id: String, note: Bool, peer: String?)
}

/// What brings a closed window back: its saved record (the same one the
/// session keeps) and, for a terminal, what it showed.
struct ClosedWindow {
    var record: SessionWindow
    var replay: Data?
    /// The gap its frame stands at (26.12): it reopens on the same cells.
    var gap: CGFloat
}

extension CanvasViewController {
    static let historyLimit = 50

    /// Frames of this canvas's windows (the other Mac's included: a drop
    /// moves them too, and their frames go back to it the same way).
    func layoutFrames() -> [String: NSRect] {
        var out: [String: NSRect] = [:]
        for w in canvasWindows where !w.isClosing { out[w.id] = w.frame }
        return out
    }

    /// At the start of a drag or a resize.
    func beginLayoutStep() {
        guard !isRestoring else { return }
        layoutStepStart = layoutFrames()
    }

    /// At the drop: what moved becomes one step.
    func endLayoutStep() {
        guard let before = layoutStepStart else { return }
        layoutStepStart = nil
        let after = layoutFrames()
        var b: [String: NSRect] = [:], a: [String: NSRect] = [:]
        for (id, f) in after where before[id].map({ $0 != f }) == true {
            b[id] = before[id]
            a[id] = f
        }
        guard !a.isEmpty else { return }
        pushStep(.layout(before: b, after: a, gap: CanvasGrid.gap))
    }

    func pushStep(_ step: CanvasStep) {
        lastStepAt = Date()
        undoSteps.append(step)
        if undoSteps.count > Self.historyLimit { undoSteps.removeFirst(undoSteps.count - Self.historyLimit) }
        redoSteps.removeAll()
    }

    /// Kept when a window closes: the session record and the screen.
    func rememberClosed(_ w: CanvasWindowView) {
        guard !isRestoring, !w.isMirror, [.terminal, .note].contains(w.kind) else { return }
        var record = SessionWindow(id: w.id, type: w.kind.rawValue,
                                   x: w.frame.minX, y: w.frame.minY, w: w.frame.width, h: w.frame.height,
                                   title: w.title, url: nil, cwd: nil, text: nil)
        var replay: Data?
        if let t = w.contentPane as? TerminalPane {
            record.cwd = t.currentWorkingDirectory()
            record.resume = t.isFrozen ? t.frozenCommand : t.resumableCommand()
            replay = t.outputRing
        }
        if let n = w.contentPane as? NotePane {
            record.text = n.text
            record.color = n.colorId
            record.created = n.createdAt.timeIntervalSince1970
        }
        pushStep(.closed(ClosedWindow(record: record, replay: replay, gap: CanvasGrid.gap)))
    }

    @discardableResult
    func undoCanvas() -> Bool {
        guard let step = undoSteps.popLast() else { return false }
        lastStepAt = Date()
        switch step {
        case .layout(let before, let after, let gap):
            applyFrames(before.mapValues { CanvasGrid.regapped($0, from: gap) })
            redoSteps.append(.layout(before: before, after: after, gap: gap))
        case .closed(let c):
            if reopen(c) != nil { redoSteps.append(.closed(c)) }
        case .closedThere(let id, let note, let peer):
            let asked = note ? noteSync.askToReopen(id: id, peer: peer) : RemoteClient.shared.requestReopenHostWindow(id: id)
            if asked { redoSteps.append(step) }
        }
        return true
    }

    @discardableResult
    func redoCanvas() -> Bool {
        guard let step = redoSteps.popLast() else { return false }
        lastStepAt = Date()
        switch step {
        case .layout(let before, let after, let gap):
            applyFrames(after.mapValues { CanvasGrid.regapped($0, from: gap) })
            undoSteps.append(.layout(before: before, after: after, gap: gap))
        case .closed(let c):
            // Closing it again records it as a new step, without wiping redo.
            let rest = redoSteps
            if let w = canvasWindows.first(where: { $0.id == c.record.id && !$0.isClosing }) { closeWindow(w) }
            redoSteps = rest
        case .closedThere(let id, _, _):
            let rest = redoSteps
            if let w = canvasWindows.first(where: { !$0.isClosing && $0.isMirror && ($0.id == "mirror-" + id || RemoteClient.shared.hostID(of: $0) == id) }) {
                closeWindow(w)
            }
            redoSteps = rest
        }
        return true
    }

    /// ⌘⇧T: the last closed window, even if windows moved after it.
    @discardableResult
    func reopenClosedWindow() -> Bool {
        guard let i = undoSteps.lastIndex(where: {
            switch $0 { case .closed, .closedThere: return true; default: return false }
        }) else { return false }
        let step = undoSteps.remove(at: i)
        switch step {
        case .closed(let c): return reopen(c) != nil
        case .closedThere(let id, let note, let peer):
            return note ? noteSync.askToReopen(id: id, peer: peer) : RemoteClient.shared.requestReopenHostWindow(id: id)
        default: return false
        }
    }

    /// The other Mac asks for a window of this Mac it closed (its ⌘Z): it
    /// comes back from this Mac's history, where its close put it.
    @discardableResult
    func reopenClosed(id: String) -> Bool {
        guard let i = undoSteps.lastIndex(where: { if case .closed(let c) = $0 { return c.record.id == id }; return false }),
              case .closed(let c) = undoSteps[i] else { return false }
        undoSteps.remove(at: i)
        return reopen(c) != nil
    }

    @objc func reopenClosedWindowAction(_ sender: Any?) { reopenClosedWindow() }

    func applyFrames(_ frames: [String: NSRect]) {
        for (id, f) in frames {
            guard let w = canvasWindows.first(where: { $0.id == id && !$0.isClosing }) else { continue }
            setGridFrame(w, f)
        }
        windowMetadataChanged()
        scheduleSessionSave()
        if canvasWindows.contains(where: { $0.isMirror }) { scheduleMirrorOverlapCheck() }
    }

    /// Back where it was if that place is free, else beside it; a terminal
    /// with its screen and its agent's conversation, a note from the archive.
    private func reopen(_ c: ClosedWindow) -> CanvasWindowView? {
        let r = c.record
        let frame = CanvasGrid.regapped(NSRect(x: r.x, y: r.y, width: r.w, height: r.h), from: c.gap)
        let free = CanvasGrid.isFree(CanvasGrid.slot(nearest: frame), taken: takenSlots(excluding: []))
        let w: CanvasWindowView
        if r.type == PaneKind.note.rawValue {
            if let archived = allArchivedNotes.first(where: { $0.id == r.id }) {
                w = restoreArchivedNote(archived, frame: frame, focus: true, preserveFrame: free)
            } else {
                w = addNote(text: r.text ?? "", title: r.title, frame: frame, focus: true,
                            id: canvasWindows.contains { $0.id == r.id } ? UUID().uuidString : r.id,
                            color: r.color, preserveFrame: free,
                            created: r.created.map { Date(timeIntervalSince1970: $0) })
            }
        } else {
            let id = canvasWindows.contains { $0.id == r.id } ? UUID().uuidString : r.id
            w = addTerminal(cwd: r.cwd, command: r.resume, title: r.title, frame: frame, focus: true,
                            id: id, replay: c.replay, preserveFrame: free)
        }
        Log.info("window", "\(r.type) \(r.id.prefix(8)) reopened")
        Telemetry.shared.track("window_reopen", ["kind": r.type])
        return w
    }
}
