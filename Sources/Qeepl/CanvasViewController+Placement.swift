import AppKit
import SwiftTerm

/// Agents arrange the canvas themselves (0.4.143): move a window into a
/// cell, swap two, stand beside another window and dock to it, wake a
/// locked terminal, find a window by its title or what it shows. The grid
/// rules are a drag's; the camera, focus and mouse stay with the person.
extension CanvasViewController {
    enum Side: String, CaseIterable { case right, left, below, above }

    /// The topmost sleeping window at a world point (Option+drag moves it).
    func lockedWindow(at p: NSPoint) -> CanvasWindowView? {
        canvasWindows.last { $0.isLocked && !$0.isClosing && $0.frame.contains(p) }
    }

    /// The terminal the request came from (`qeeplctl` in a Qeepl shell).
    func callerWindowID(_ request: [String: Any]) -> String? {
        let writer = noteWriter(request)
        return writer.hasPrefix("term:") ? String(writer.dropFirst(5)) : nil
    }

    /// A window by id or a unique id prefix (8+ characters, as logs print it).
    func windowByID(_ id: String) -> CanvasWindowView? {
        if let w = canvasWindows.first(where: { $0.id == id }) { return w }
        guard id.count >= 8 else { return nil }
        let hits = canvasWindows.filter { $0.id.hasPrefix(id) || $0.id.hasPrefix("mirror-" + id) }
        return hits.count == 1 ? hits[0] : nil
    }

    /// Cells of `span` touching `t` on `side`, the aligned one first.
    static func slots(beside t: CanvasGrid.Slot, span: (cols: Int, rows: Int), side: Side) -> [CanvasGrid.Slot] {
        let alongRows = Array((t.row - span.rows + 1)...(t.row + t.rows - 1)).sorted { abs($0 - t.row) < abs($1 - t.row) }
        let alongCols = Array((t.col - span.cols + 1)...(t.col + t.cols - 1)).sorted { abs($0 - t.col) < abs($1 - t.col) }
        switch side {
        case .right: return alongRows.map { CanvasGrid.Slot(col: t.col + t.cols, row: $0, cols: span.cols, rows: span.rows) }
        case .left: return alongRows.map { CanvasGrid.Slot(col: t.col - span.cols, row: $0, cols: span.cols, rows: span.rows) }
        case .below: return alongCols.map { CanvasGrid.Slot(col: $0, row: t.row + t.rows, cols: span.cols, rows: span.rows) }
        case .above: return alongCols.map { CanvasGrid.Slot(col: $0, row: t.row - span.rows, cols: span.cols, rows: span.rows) }
        }
    }

    /// A window that may hand its cell to another: not locked (unless it
    /// idles, `idleLocked`), not docked (that would break someone's pair),
    /// not held by the mouse.
    func mayGiveUpPlace(_ o: CanvasWindowView, now: Date = Date()) -> Bool {
        (!o.isLocked || idleLocked(o, now: now)) && !o.isClosing && !o.isLinked && !o.isBeingDragged
    }

    static let idleForMove: TimeInterval = 30 * 60

    /// A locked window of this Mac nobody used, that printed nothing and
    /// had no agent turn for half an hour: an agent may move it aside for
    /// its own window, never resize or close it.
    func idleLocked(_ o: CanvasWindowView, now: Date = Date()) -> Bool {
        guard o.isLocked, !o.isMirror, now.timeIntervalSince(o.lastUsedAt) > Self.idleForMove else { return false }
        if let pane = o.contentPane as? TerminalPane, now.timeIntervalSince(pane.lastOutputAt) < Self.idleForMove { return false }
        switch o.agentState { case .working, .asking: return false; default: return true }
    }

    struct Placement {
        let slot: CanvasGrid.Slot
        /// The window whose cell it takes; it moves into the mover's old one.
        let displaced: CanvasWindowView?
    }

    /// Where `w` stands beside `target`: a free cell first, sides in the
    /// given order; else the cell of one window that may give it up, a
    /// window of this Mac before one of the other Mac.
    func placement(of w: CanvasWindowView, beside target: CanvasWindowView, sides: [Side]) -> Placement? {
        let own = CanvasGrid.slot(nearest: w.frame)
        let t = CanvasGrid.slot(nearest: target.frame)
        let taken = takenSlots(excluding: [w])
        let cands = sides.flatMap { Self.slots(beside: t, span: (own.cols, own.rows), side: $0) }
            .filter { $0.col >= 0 && $0.row >= 0 }
        if let free = cands.first(where: { CanvasGrid.isFree($0, taken: taken) }) {
            return Placement(slot: free, displaced: nil)
        }
        for mirrors in [false, true] {
            for c in cands {
                let occ = canvasWindows.filter { $0 !== w && !$0.isClosing && CanvasGrid.overlaps(CanvasGrid.slot(nearest: $0.frame), c) }
                guard occ.count == 1, let o = occ.first, o !== target, o.isMirror == mirrors, mayGiveUpPlace(o) else { continue }
                return Placement(slot: c, displaced: o)
            }
        }
        return nil
    }

    /// Moves `w` (and the window it displaces into its old cell). Returns
    /// what happened, with the docks that broke because a pair no longer touches.
    @discardableResult
    func apply(_ p: Placement, to w: CanvasWindowView) -> [String: Any] {
        let before = allLinks.filter { l in l.has(w.id) || (p.displaced.map { l.has($0.id) } ?? false) }
        let origin = CanvasGrid.slot(nearest: w.frame)
        setGridFrame(w, CanvasGrid.frame(p.slot))
        var reply: [String: Any] = ["ok": true, "id": w.id]
        if let o = p.displaced {
            var back = CanvasGrid.slot(nearest: o.frame)
            back.col = origin.col
            back.row = origin.row
            let rest = takenSlots(excluding: [w, o]) + [p.slot]
            let s = CanvasGrid.isFree(back, taken: rest) ? back : CanvasGrid.nearestFree(to: back, taken: rest)
            setGridFrame(o, CanvasGrid.frame(s))
            reply["swapped"] = o.id
            Log.info("grid", "agent moved \(w.kind.rawValue) \(w.id.prefix(8)) into the cell of \(o.kind.rawValue) \(o.id.prefix(8))")
        } else {
            Log.info("grid", "agent moved \(w.kind.rawValue) \(w.id.prefix(8)) to cell \(p.slot.col),\(p.slot.row)")
        }
        validateLinks()
        let now = allLinks
        let broken = before.filter { !now.contains($0) }
        if !broken.isEmpty { reply["undocked"] = broken.map { [$0.a, $0.b] } }
        reply["frame"] = Self.frameInfo(w.frame)
        scheduleSessionSave()
        return reply
    }

    static func frameInfo(_ f: NSRect) -> [String: Double] {
        ["x": Double(f.minX), "y": Double(f.minY), "w": Double(f.width), "h": Double(f.height)]
    }

    private func sides(_ request: [String: Any]) -> [Side] {
        guard let s = request["side"] as? String, let side = Side(rawValue: s) else { return Side.allCases }
        return [side] + Side.allCases.filter { $0 != side }
    }

    /// The window an agent acts on: `id`, else its own terminal.
    private func subject(_ request: [String: Any]) -> CanvasWindowView? {
        if let id = request["id"] as? String, !id.isEmpty { return windowByID(id) }
        return callerWindowID(request).flatMap(windowByID)
    }

    /// A new note beside the asking terminal, docked to it (`note` with
    /// `dock: true`): its board right where it works.
    func dockNewNote(_ note: CanvasWindowView, request: [String: Any]) -> [String: Any] {
        let to = (request["beside"] as? String).flatMap(windowByID) ?? callerWindowID(request).flatMap(windowByID)
        guard let terminal = to, terminal.kind == .terminal || terminal.kind == .remote else {
            return ["docked": false, "dockError": "no terminal to dock to: run it from a Qeepl terminal or give beside"]
        }
        var reply: [String: Any] = [:]
        if linkCandidateSeam(terminal.id, note.id) == nil {
            guard let p = placement(of: note, beside: terminal, sides: sides(request)) else {
                return ["docked": false, "dockError": "no cell beside the terminal: every neighbour is locked, docked or larger"]
            }
            let moved = apply(p, to: note)
            if let o = moved["swapped"] { reply["swapped"] = o }
        }
        guard linkCandidateSeam(terminal.id, note.id) != nil else {
            return reply.merging(["docked": false, "dockError": "a note docks to a terminal running Claude here"]) { $1 }
        }
        dock(terminal.id, note.id)
        Log.info("link", "agent made note \(note.id.prefix(8)) beside \(terminal.id.prefix(8)) and docked it")
        return reply.merging(["docked": true, "terminal": terminal.id]) { $1 }
    }

    /// IPC `move`, `resize`, `dock`, `undock`, `wake`, `find`; nil for other commands.
    func handlePlacementControl(_ request: [String: Any]) -> [String: Any]? {
        let cmd = request["cmd"] as? String ?? ""
        switch cmd {
        case "move":
            guard let w = subject(request) else { return ["ok": false, "error": "window not found (id, or run it from a Qeepl terminal)"] }
            guard !w.isLocked else { return ["ok": false, "error": "the window is locked; wake it first"] }
            if let to = request["to"] as? String {
                guard let target = windowByID(to), target !== w else { return ["ok": false, "error": "target window not found"] }
                guard let p = placement(of: w, beside: target, sides: sides(request)) else {
                    return ["ok": false, "error": "no cell beside it: every neighbour is locked, docked or larger than one cell"]
                }
                return apply(p, to: w)
            }
            if let other = request["swap"] as? String {
                guard let o = windowByID(other), o !== w else { return ["ok": false, "error": "window to swap with not found"] }
                // The checks of any other move (26.12): a docked window or one
                // the person is dragging keeps its place too.
                guard mayGiveUpPlace(o) else {
                    let why = o.isLinked ? "that window is docked; undock it first"
                        : o.isBeingDragged ? "that window is being dragged"
                        : o.isClosing ? "that window is closing" : "that window is locked and was used in the last 30 minutes"
                    return ["ok": false, "error": why]
                }
                var slot = CanvasGrid.slot(nearest: o.frame)
                let own = CanvasGrid.slot(nearest: w.frame)
                slot.cols = own.cols
                slot.rows = own.rows
                return apply(Placement(slot: slot, displaced: o), to: w)
            }
            guard let x = (request["x"] as? NSNumber)?.doubleValue, let y = (request["y"] as? NSNumber)?.doubleValue else {
                return ["ok": false, "error": "give to (a window to stand beside), swap (a window to change places with), or x and y"]
            }
            var target = CanvasGrid.slot(nearest: NSRect(x: x, y: y, width: w.frame.width, height: w.frame.height))
            let own = CanvasGrid.slot(nearest: w.frame)
            target.cols = own.cols
            target.rows = own.rows
            let taken = takenSlots(excluding: [w])
            if CanvasGrid.isFree(target, taken: taken) { return apply(Placement(slot: target, displaced: nil), to: w) }
            let occ = canvasWindows.filter { $0 !== w && !$0.isClosing && CanvasGrid.overlaps(CanvasGrid.slot(nearest: $0.frame), target) }
            if occ.count == 1, let o = occ.first, mayGiveUpPlace(o) {
                return apply(Placement(slot: target, displaced: o), to: w)
            }
            return apply(Placement(slot: CanvasGrid.nearestFree(to: target, taken: taken), displaced: nil), to: w)

        case "resize":
            guard let w = subject(request) else { return ["ok": false, "error": "window not found (id, or run it from a Qeepl terminal)"] }
            return handleResizeControl(request, window: w)

        case "dock":
            guard let w = subject(request) else { return ["ok": false, "error": "window not found (id, or run it from a Qeepl terminal)"] }
            guard let to = request["to"] as? String, let target = windowByID(to), target !== w else {
                return ["ok": false, "error": "to: the terminal or note to dock to"]
            }
            if allLinks.contains(TerminalLink(a: w.id, b: target.id)) { return ["ok": true, "docked": true, "already": true] }
            for x in [w, target] where x.isLocked {
                return ["ok": false, "error": "\(x.id) is locked; wake it first"]
            }
            guard mayDock(w.id, target.id) else {
                return ["ok": false, "error": "these two cannot dock: two terminals, or a note and a Claude terminal, both awake"]
            }
            // Nodes: the two link where they stand.
            if DockMode.isNodes {
                dock(w.id, target.id)
                Log.info("link", "agent linked \(w.id.prefix(8)) to \(target.id.prefix(8))")
                return ["ok": true, "docked": true]
            }
            var reply: [String: Any] = ["ok": true]
            if linkCandidateSeam(w.id, target.id) == nil {
                // Who moves: asked (`self` / `other`), else the one with no
                // other dock, so a pair already working stays whole; this one
                // when both or neither are docked.
                let otherMoves: Bool
                switch request["move"] as? String {
                case "other": otherMoves = true
                case "self": otherMoves = false
                default: otherMoves = w.isLinked && !target.isLinked
                }
                let (mover, anchor) = otherMoves ? (target, w) : (w, target)
                guard let p = placement(of: mover, beside: anchor, sides: sides(request)) else {
                    return ["ok": false, "error": "no cell beside it: every neighbour is locked, docked or larger than one cell"]
                }
                reply = apply(p, to: mover)
                reply["moved"] = mover.id
            }
            guard linkCandidateSeam(w.id, target.id) != nil else {
                reply["ok"] = false
                reply["error"] = "moved, but the two do not touch along an edge"
                return reply
            }
            dock(w.id, target.id)
            reply["docked"] = true
            Log.info("link", "agent docked \(w.id.prefix(8)) to \(target.id.prefix(8))")
            return reply

        case "undock":
            guard let w = subject(request) else { return ["ok": false, "error": "window not found"] }
            let from = (request["from"] as? String).flatMap(windowByID)
            let pairs = allLinks.filter { l in l.has(w.id) && (from.map { l.has($0.id) } ?? true) }
            pairs.forEach(undock)
            return ["ok": true, "undocked": pairs.map { [$0.a, $0.b] }]

        case "wake":
            guard let id = request["id"] as? String, let w = windowByID(id) else { return ["ok": false, "error": "window not found"] }
            let frozen = (w.contentPane as? TerminalPane)?.isFrozen == true
            guard w.isLocked || frozen else { return ["ok": true, "awake": true, "already": true] }
            setLocked(w, false)
            if frozen, w.isLocked == false, let pane = w.contentPane as? TerminalPane, pane.isFrozen {
                pane.thaw(command: resumeForThaw(w))
            }
            Log.info("window", "agent woke \(w.kind.rawValue) \(w.id.prefix(8))")
            return ["ok": true, "awake": true, "id": w.id, "title": w.title]

        case "find":
            let query = ((request["query"] as? String) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            guard !query.isEmpty else { return ["ok": false, "error": "query is required"] }
            let limit = min(max((request["limit"] as? Int) ?? 20, 1), 100)
            let found = canvasWindows.compactMap { findMatch($0, query: query) }.prefix(limit)
            return ["ok": true, "windows": Array(found)]

        default:
            return nil
        }
    }

    /// Where `query` shows up in a window: title, folder, the screen of a
    /// terminal (a locked one shows its saved history), Claude's last
    /// answer, a note's text, a page address.
    private func findMatch(_ w: CanvasWindowView, query: String) -> [String: Any]? {
        var fields: [(String, String)] = [("title", w.title)]
        if let t = w.contentPane as? TerminalPane {
            fields.append(("folder", t.isFrozen ? t.startCwd : t.currentWorkingDirectory()))
            if let last = t.claudeLastAnswer { fields.append(("answer", last)) }
            fields.append(("screen", screenText(t.terminal)))
        } else if let r = w.contentPane as? RemoteTerminalPane {
            fields.append(("screen", screenText(r.terminal)))
        } else if let n = w.contentPane as? NotePane {
            fields.append(("text", n.text))
        }
        guard let (field, text) = fields.first(where: { $0.1.range(of: query, options: [.caseInsensitive, .diacriticInsensitive]) != nil }),
              let r = text.range(of: query, options: [.caseInsensitive, .diacriticInsensitive]) else { return nil }
        let lo = text.index(r.lowerBound, offsetBy: -60, limitedBy: text.startIndex) ?? text.startIndex
        let hi = text.index(r.upperBound, offsetBy: 60, limitedBy: text.endIndex) ?? text.endIndex
        var d: [String: Any] = ["id": w.id, "type": typeName(w), "title": w.title, "match": field,
                                "snippet": text[lo..<hi].replacingOccurrences(of: "\n", with: " "),
                                "locked": w.isLocked, "docked": w.isLinked, "frame": Self.frameInfo(w.frame)]
        if let t = w.contentPane as? TerminalPane {
            d["frozen"] = t.isFrozen
            d["claude"] = t.runsClaude || t.frozenCommand.map { TerminalPane.claudeCommand($0) != nil } == true
        }
        if let host = w.hostBadge { d["host"] = host }
        return d
    }

    private func typeName(_ w: CanvasWindowView) -> String {
        if w.isNoteMirror { return "remote-note" }
        return w.kind.rawValue
    }

    private func screenText(_ t: TerminalView) -> String {
        let rows = t.terminalDimensions.rows
        return t.visibleRowsText(0..<max(0, rows)).joined(separator: "\n")
    }
}
