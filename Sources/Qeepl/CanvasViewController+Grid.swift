import AppKit

/// Grid placement (0.4.21): see `CanvasGrid`.
extension CanvasViewController {
    /// Cells taken by windows other than `excluding`.
    func takenSlots(excluding: [CanvasWindowView] = []) -> [CanvasGrid.Slot] {
        canvasWindows.filter { w in !excluding.contains { $0 === w } }
            .map { CanvasGrid.slot(nearest: $0.frame) }
    }

    /// Final frame of a new window: an asked-for frame lands in the nearest
    /// free cell (drop point, context menu, IPC); no frame means a
    /// cell next to the windows already there.
    func gridFrame(_ proposed: NSRect?, kind: PaneKind,
                   preserveFrame: Bool = false) -> NSRect {
        // Reopening is not a new placement. The saved geometry wins over
        // z-order, new grid preferences, overlaps and reconnecting mirrors.
        if preserveFrame, let proposed { return CanvasWindowView.sanitizedFrame(proposed, kind: kind) }
        let taken = takenSlots() + restoringFrames.map { CanvasGrid.slot(nearest: $0) }
        if let proposed {
            let target = CanvasGrid.slot(nearest: CanvasWindowView.sanitizedFrame(proposed, kind: kind))
            return CanvasGrid.frame(CanvasGrid.nearestFree(to: target, taken: taken))
        }
        let span = CanvasGrid.span(for: kind)
        return CanvasGrid.frame(spawnSlot(span: span, taken: taken))
    }

    /// Next to the active window (else a selected one, else the one closest
    /// to the camera): right, below, left, above; no room there, the same
    /// around the following windows in Ctrl+Tab order; failing all of that,
    /// the nearest free cell. Never off in empty space.
    private func spawnSlot(span: (cols: Int, rows: Int), taken: [CanvasGrid.Slot]) -> CanvasGrid.Slot {
        let windows = canvasWindows
        let center = camera().center
        let centered = CanvasGrid.slot(nearest: NSRect(x: center.x - CanvasGrid.cell.width / 2,
                                                       y: center.y - CanvasGrid.cell.height / 2,
                                                       width: 1, height: 1),
                                       span: span)
        guard !windows.isEmpty else { return centered }
        let first = activeWindow
            ?? windows.first(where: { $0.isSelected })
            ?? windows.min { a, b in
                hypot(a.frame.midX - center.x, a.frame.midY - center.y)
                    < hypot(b.frame.midX - center.x, b.frame.midY - center.y)
            }!
        let ordered = orderedForCycling()
        let start = ordered.firstIndex(where: { $0 === first }) ?? 0
        for step in 0..<ordered.count {
            let a = CanvasGrid.slot(nearest: ordered[(start + step) % ordered.count].frame)
            let candidates = [
                CanvasGrid.Slot(col: a.col + a.cols, row: a.row, cols: span.cols, rows: span.rows),
                CanvasGrid.Slot(col: a.col, row: a.row + a.rows, cols: span.cols, rows: span.rows),
                CanvasGrid.Slot(col: a.col - span.cols, row: a.row, cols: span.cols, rows: span.rows),
                CanvasGrid.Slot(col: a.col, row: a.row - span.rows, cols: span.cols, rows: span.rows),
            ]
            if let c = candidates.first(where: { CanvasGrid.isFree($0, taken: taken) }) { return c }
        }
        var near = CanvasGrid.slot(nearest: first.frame)
        near.cols = span.cols
        near.rows = span.rows
        return CanvasGrid.nearestFree(to: near, taken: taken)
    }

    /// End of a window drag: the window settles into the nearest cell.
    /// Dropped onto other windows, they exchange places when the occupants
    /// fit in the vacated cells. A group drag settles each moved window into
    /// the nearest free cells.
    func settleDrag(_ w: CanvasWindowView, from start: NSRect) {
        if !dragGroup.isEmpty {
            let group = dragGroup
            dragGroup = []
            settleGroup(w, from: start, others: group)
            return
        }
        let movers = selectionMovers(w)
        dragSelection = []
        if movers.count > 1 {
            var taken = takenSlots(excluding: movers)
            for m in [w] + movers.filter({ $0 !== w }) {
                let s = CanvasGrid.nearestFree(to: CanvasGrid.slot(nearest: m.frame), taken: taken)
                taken.append(s)
                setGridFrame(m, CanvasGrid.frame(s))
            }
            return
        }
        let plan = planSingleDrop(w, from: start)
        for (m, s) in plan.moves { setGridFrame(m, CanvasGrid.frame(s)) }
        for (o, s) in plan.placed { setGridFrame(o, CanvasGrid.frame(s)) }
        if !plan.placed.isEmpty {
            Log.info("grid", "swapped \(w.kind.rawValue) \(w.id.prefix(8)) with \(plan.placed.count) window(s)")
        }
    }

    /// Where the drop of one window puts it and the windows it lands on
    /// (the drop and the blue cells while dragging share it).
    func planSingleDrop(_ w: CanvasWindowView, from start: NSRect) -> DropPlan {
        let others = canvasWindows.filter { $0 !== w && !$0.isClosing }
        let target = CanvasGrid.slot(nearest: w.frame)
        let origin = CanvasGrid.slot(nearest: start)
        let occupants = others.filter { CanvasGrid.overlaps(CanvasGrid.slot(nearest: $0.frame), target) }
        func aside() -> DropPlan {
            DropPlan(moves: [(w, CanvasGrid.nearestFree(to: target, taken: takenSlots(excluding: [w])))])
        }
        if occupants.isEmpty, CanvasGrid.isFree(target, taken: []) { return DropPlan(moves: [(w, target)]) }
        guard target != origin else { return aside() }
        // Docked windows go as one: a window dropped on one of
        // a docked group exchanges places with the whole group, moved back by
        // this window's move, or lands beside it; it never takes one window
        // out of its dock. A group with a sleeper swaps too and stays asleep (0.4.198).
        var unit: [CanvasWindowView] = []
        for o in occupants {
            for m in dockedGroup(of: o) where m !== w && !unit.contains(where: { $0 === m }) { unit.append(m) }
        }
        if unit.count > occupants.count {
            guard !unit.contains(where: { $0.isBeingDragged }) else { return aside() }
            var taken = takenSlots(excluding: [w] + unit) + [target]
            var backs: [CanvasGrid.Slot] = []
            for o in unit {
                var s = CanvasGrid.slot(nearest: o.frame)
                s.col += origin.col - target.col
                s.row += origin.row - target.row
                // No room for the dock where the window stood: the dock and
                // what stands there trade places as blocks, else the dock
                // goes whole to the nearest room around that place (11.12: a
                // drop on a docked window went aside and nothing lit up).
                guard s.col >= 0, s.row >= 0, CanvasGrid.isFree(s, taken: taken) else {
                    if let plan = blockSwap(w, to: target, from: origin, others: others) { return plan }
                    guard let fit = Self.nearestFit(unit.map { CanvasGrid.slot(nearest: $0.frame) },
                                                    by: (origin.col - target.col, origin.row - target.row),
                                                    taken: takenSlots(excluding: [w] + unit) + [target]) else { return aside() }
                    return DropPlan(moves: [(w, target)], placed: Array(zip(unit, fit)))
                }
                taken.append(s)
                backs.append(s)
            }
            return DropPlan(moves: [(w, target)], placed: Array(zip(unit, backs)))
        }
        // Windows of another size trade places as blocks or shift like a
        // list; same-size windows swap as before.
        if occupants.contains(where: { o in
            let s = CanvasGrid.slot(nearest: o.frame)
            return s.cols != target.cols || s.rows != target.rows
        }), let plan = blockSwap(w, to: target, from: origin, others: others) {
            return plan
        }
        // A lone sleeping window swaps (0.4.30).
        if occupants.count == 1, let o = occupants.first {
            var back = CanvasGrid.slot(nearest: o.frame)
            back.col = origin.col
            back.row = origin.row
            let rest = takenSlots(excluding: [w, o])
            if CanvasGrid.isFree(back, taken: rest + [target]) {
                return DropPlan(moves: [(w, target)], placed: [(o, back)])
            }
        }
        if occupants.count > 1, CanvasGrid.isFree(target, taken: []) {
            let slots = occupants.map { CanvasGrid.slot(nearest: $0.frame) }
            // Only exchange a group contained in the destination footprint.
            // Translating it back preserves top/bottom and left/right order,
            // including mixed spans and gaps between the smaller windows.
            let contained = slots.allSatisfy {
                $0.col >= target.col && $0.row >= target.row
                    && $0.col + $0.cols <= target.col + target.cols
                    && $0.row + $0.rows <= target.row + target.rows
            }
            let rest = takenSlots(excluding: [w] + occupants) + [target]
            func translated(_ dx: Int, _ dy: Int) -> [CanvasGrid.Slot]? {
                guard contained else { return nil }
                let backs = slots.map {
                    CanvasGrid.Slot(col: $0.col + dx, row: $0.row + dy, cols: $0.cols, rows: $0.rows)
                }
                var taken = rest
                for back in backs {
                    guard CanvasGrid.isFree(back, taken: taken) else { return nil }
                    taken.append(back)
                }
                return backs
            }
            var backs = translated(origin.col - target.col, origin.row - target.row)
            // A one-column move of a 2×2 pane leaves only one column vacant.
            // Translating relative to the destination puts its neighbours in
            // the shared column. Fit the intact group in the actually vacated
            // part of the old footprint, preserving every relative position.
            if backs == nil, contained,
               let left = slots.map(\.col).min(), let top = slots.map(\.row).min(),
               let right = slots.map({ $0.col + $0.cols }).max(),
               let bottom = slots.map({ $0.row + $0.rows }).max(),
               right - left <= origin.cols, bottom - top <= origin.rows {
                outer: for row in origin.row...(origin.row + origin.rows - (bottom - top)) {
                    for col in origin.col...(origin.col + origin.cols - (right - left)) {
                        if let fit = translated(col - left, row - top) {
                            backs = fit
                            break outer
                        }
                    }
                }
            }
            // Preflight the entire exchange: failure must not move half a group.
            if let backs { return DropPlan(moves: [(w, target)], placed: Array(zip(occupants, backs))) }
        }
        if let plan = blockSwap(w, to: target, from: origin, others: others) { return plan }
        return aside()
    }

    /// Windows of different heights or widths trade places as blocks (30.11:
    /// a one-cell terminal dropped on a two-cell one went aside, the two-cell
    /// one had no room where the small one stood). The block at the target
    /// grows until every window it touches lies inside it, the same block at
    /// the start grows with it, and the two blocks exchange their windows,
    /// each keeping its place inside its block.
    func blockSwap(_ w: CanvasWindowView, to target: CanvasGrid.Slot, from origin: CanvasGrid.Slot,
                   others: [CanvasWindowView]) -> DropPlan? {
        let dc = target.col - origin.col, dr = target.row - origin.row
        func shifted(_ s: CanvasGrid.Slot, _ k: Int) -> CanvasGrid.Slot {
            CanvasGrid.Slot(col: s.col + k * dc, row: s.row + k * dr, cols: s.cols, rows: s.rows)
        }
        func union(_ a: CanvasGrid.Slot, _ b: CanvasGrid.Slot) -> CanvasGrid.Slot {
            let col = min(a.col, b.col), row = min(a.row, b.row)
            return CanvasGrid.Slot(col: col, row: row, cols: max(a.col + a.cols, b.col + b.cols) - col,
                                   rows: max(a.row + a.rows, b.row + b.rows) - row)
        }
        let slots = others.map { ($0, CanvasGrid.slot(nearest: $0.frame)) }
        // Something took the window's old cells while it was carried: no place to trade.
        guard !slots.contains(where: { CanvasGrid.overlaps($0.1, origin) }) else { return nil }
        var block = target
        while true {
            // A few cells at most: past that a drop would reshuffle half the canvas.
            guard block.cols <= Self.blockSwapLimit, block.rows <= Self.blockSwapLimit else { return nil }
            let start = shifted(block, -1)
            // A move along the window's own row or column: a list, not two blocks.
            guard !CanvasGrid.overlaps(block, start) else { return lineShift(w, to: target, from: origin, slots: slots) }
            var grown = block
            for (o, s) in slots {
                let inBlock = CanvasGrid.overlaps(s, block), inStart = CanvasGrid.overlaps(s, start)
                if inBlock { grown = union(grown, s) }
                if inStart { grown = union(grown, shifted(s, 1)) }
                // A docked window brings its whole dock into its block.
                guard inBlock || inStart else { continue }
                for m in dockedGroup(of: o, among: others) where m !== o {
                    let ms = CanvasGrid.slot(nearest: m.frame)
                    grown = union(grown, inBlock ? ms : shifted(ms, 1))
                }
            }
            if grown == block { break }
            block = grown
        }
        let start = shifted(block, -1)
        var placed: [(CanvasWindowView, CanvasGrid.Slot)] = []
        for (o, s) in slots {
            if CanvasGrid.overlaps(s, block) { placed.append((o, shifted(s, -1))) }
            if CanvasGrid.overlaps(s, start) { placed.append((o, shifted(s, 1))) }
        }
        guard !placed.isEmpty, start.col >= 0, start.row >= 0, mayShift(placed.map(\.0)) else { return nil }
        return DropPlan(moves: [(w, target)], placed: placed)
    }

    /// A window dragged along its own column (or row) onto neighbours of
    /// another size: they close up into the place it left, and it lands right
    /// after them, the way an item moves in a list.
    private func lineShift(_ w: CanvasWindowView, to target: CanvasGrid.Slot, from origin: CanvasGrid.Slot,
                           slots: [(CanvasWindowView, CanvasGrid.Slot)]) -> DropPlan? {
        let dc = target.col - origin.col, dr = target.row - origin.row
        guard (dc == 0) != (dr == 0) else { return nil }
        let vertical = dc == 0
        func along(_ s: CanvasGrid.Slot) -> (start: Int, length: Int) { vertical ? (s.row, s.rows) : (s.col, s.cols) }
        func across(_ s: CanvasGrid.Slot) -> (start: Int, length: Int) { vertical ? (s.col, s.cols) : (s.row, s.rows) }
        func moved(_ s: CanvasGrid.Slot, by k: Int) -> CanvasGrid.Slot {
            var s = s
            if vertical { s.row += k } else { s.col += k }
            return s
        }
        let own = along(origin), side = across(origin), to = along(target)
        let forward = (vertical ? dr : dc) > 0
        // The stretch the window passes over, grown until it holds whole windows.
        var lo = forward ? own.start + own.length : to.start
        var hi = forward ? to.start + to.length : own.start
        guard lo < hi else { return nil }
        var passed: [(CanvasWindowView, CanvasGrid.Slot)] = []
        while true {
            guard hi - lo <= Self.blockSwapLimit else { return nil }
            passed = slots.filter { _, s in
                let a = along(s), x = across(s)
                return a.start < hi && lo < a.start + a.length && x.start < side.start + side.length && side.start < x.start + x.length
            }
            var nlo = lo, nhi = hi
            for (_, s) in passed {
                let a = along(s), x = across(s)
                // Wider than the window's own line: no list to shift.
                guard x.start >= side.start, x.start + x.length <= side.start + side.length else { return nil }
                nlo = min(nlo, a.start)
                nhi = max(nhi, a.start + a.length)
            }
            if forward ? nlo < own.start + own.length : nhi > own.start { return nil }
            if nlo == lo, nhi == hi { break }
            lo = nlo
            hi = nhi
        }
        guard !passed.isEmpty, mayShift(passed.map(\.0)) else { return nil }
        let placed = passed.map { ($0.0, moved($0.1, by: forward ? -own.length : own.length)) }
        let landing = moved(origin, by: forward ? hi - own.length - own.start : lo - own.start)
        return DropPlan(moves: [(w, landing)], placed: placed)
    }

    /// Windows a drop may move: none in someone's hand, and no dock torn apart.
    private func mayShift(_ moved: [CanvasWindowView]) -> Bool {
        for o in moved {
            if o.isBeingDragged || o.isRemotelyDragged { return false }
            for m in dockedGroup(of: o) where m !== o && !moved.contains(where: { $0 === m }) { return false }
        }
        return true
    }

    static let blockSwapLimit = 4

    /// Where a dock goes whole, keeping its shape: moved by `move`, or by the
    /// nearest offset from there where every window of it fits.
    static func nearestFit(_ slots: [CanvasGrid.Slot], by move: (dc: Int, dr: Int),
                           taken: [CanvasGrid.Slot], reach: Int = 8) -> [CanvasGrid.Slot]? {
        for radius in 0...reach {
            var best: (slots: [CanvasGrid.Slot], distance: Int)?
            for dx in -radius...radius {
                for dy in -radius...radius where max(abs(dx), abs(dy)) == radius {
                    let moved = slots.map {
                        CanvasGrid.Slot(col: $0.col + move.dc + dx, row: $0.row + move.dr + dy, cols: $0.cols, rows: $0.rows)
                    }
                    guard moved.allSatisfy({ $0.col >= 0 && $0.row >= 0 }) else { continue }
                    var t = taken
                    var fits = true
                    for m in moved {
                        guard CanvasGrid.isFree(m, taken: t) else { fits = false; break }
                        t.append(m)
                    }
                    let distance = dx * dx + dy * dy
                    if fits, distance < (best?.distance ?? .max) { best = (moved, distance) }
                }
            }
            if let best { return best.slots }
        }
        return nil
    }

    /// Live resize: the size steps by whole cells. The edge opposite the
    /// dragged one stays put (top-left for the right and bottom grips).
    func gridResizeFrame(_ proposed: NSRect, anchor: NSRect, fromLeft: Bool = false, fromTop: Bool = false,
                         minimum: (Int, Int) = (1, 1)) -> NSRect {
        let span = CanvasGrid.span(of: proposed.size)
        let a = CanvasGrid.slot(nearest: anchor)
        var s = a
        s.cols = max(minimum.0, span.cols)
        s.rows = max(minimum.1, span.rows)
        if fromLeft { s.col = a.col + a.cols - s.cols }
        if fromTop { s.row = a.row + a.rows - s.rows }
        return CanvasGrid.frame(s)
    }

    /// End of a resize: anything the resize pushed, or now overlaps, moves
    /// to the nearest free cell.
    func settleResize(_ w: CanvasWindowView) {
        setGridFrame(w, CanvasGrid.frame(CanvasGrid.slot(nearest: w.frame)))
        // Locked windows never move: they claim their cells first.
        var taken = [CanvasGrid.slot(nearest: w.frame)]
            + canvasWindows.filter { $0 !== w && $0.isLocked }.map { CanvasGrid.slot(nearest: $0.frame) }
        for o in canvasWindows where o !== w && !o.isMirror && !o.isLocked {
            let s = CanvasGrid.nearestFree(to: CanvasGrid.slot(nearest: o.frame), taken: taken)
            taken.append(s)
            setGridFrame(o, CanvasGrid.frame(s))
        }
    }

    /// Moves every window onto the grid (launch, gap change): each keeps its
    /// cells, conflicts take the nearest free ones.
    /// The gap is the same on both Macs (0.4.485): a change here goes to
    /// the other Mac, which parts its own windows by the same cells; `at`
    /// comes with the other Mac's change.
    func setGridGap(_ gap: CGFloat, at: Double? = nil) {
        let old = CanvasGrid.gap
        let chosen = CanvasGrid.chosenGap
        CanvasGrid.gap = gap
        if CanvasGrid.chosenGap != chosen {
            if let at { DockMode.changedAt = at } else { DockMode.changedHere() }
            if at == nil { RemoteClient.shared.dockModeChanged(); RemoteBridge.shared.dockModeChanged() }
        }
        // In Nodes mode the chosen gap waits under the wider one.
        guard CanvasGrid.gap != old else { return }
        regapQuietUntil = Date().addingTimeInterval(4)
        // Cells keep their index, so far from the world origin a few points
        // of gap move every window by thousands: the camera rides along with
        // the window it looks at, which keeps its spot on screen. Mirrors
        // move here at once too (0.4.486), not when the other Mac's frames come.
        regap(from: old, animated: false)
        Log.info("grid", "gap \(Int(old)) -> \(Int(gap))")
        Telemetry.shared.track("grid_gap", ["gap": Int(gap)])
    }

    /// The gap of Nodes mode (0.4.514), the same way as `setGridGap`: it
    /// goes to the other Mac, and in Nodes the windows part or close up to
    /// it at once; in Default it waits for Nodes.
    func setNodeGap(_ gap: CGFloat, at: Double? = nil) {
        let old = CanvasGrid.gap
        let before = CanvasGrid.nodeGap
        CanvasGrid.nodeGap = gap
        guard CanvasGrid.nodeGap != before else { return }
        if let at { DockMode.changedAt = at } else { DockMode.changedHere() }
        if at == nil { RemoteClient.shared.dockModeChanged(); RemoteBridge.shared.dockModeChanged() }
        guard CanvasGrid.gap != old else { return }
        regapQuietUntil = Date().addingTimeInterval(4)
        regap(from: old, animated: false)
        Log.info("grid", "node gap \(Int(old)) -> \(Int(CanvasGrid.gap))")
        Telemetry.shared.track("grid_gap", ["gap": Int(CanvasGrid.gap), "mode": "nodes"])
    }

    func setGridFrame(_ w: CanvasWindowView, _ f: NSRect) {
        guard w.frame != f else { return }
        w.frame = f
        windowMetadataChanged()
    }

    // MARK: - Cell feedback (WGrid's DragFeedback)

    /// Shows the grid while `w` is dragged (`resizing: false`, `own` = where
    /// it started) or resized (`own` = its cells before the resize).
    func showGridFeedback(for w: CanvasWindowView, own: NSRect, resizing: Bool) {
        if !resizing, !dragGroup.isEmpty { showGroupFeedback(for: w, own: own); return }
        let movers = selectionMovers(w)
        let ownSlot = CanvasGrid.slot(nearest: own)
        var occupied: [CanvasGrid.Slot: Bool] = [:]
        for o in takenSlots(excluding: movers) {
            for c in Self.cells(of: o) { occupied[c] = true }
        }
        let ownCells = Set(Self.cells(of: ownSlot))
        var marks: [CanvasGrid.Slot: GuideOverlayView.CellMark] = [:]
        if resizing {
            for c in Self.cells(of: CanvasGrid.slot(nearest: w.frame)) where !ownCells.contains(c) {
                marks[c] = occupied[c] == true ? .swap : .target
            }
        } else if movers.count == 1 {
            // Where the drop really puts the window, and in blue where the
            // windows it lands on go.
            let plan = planSingleDrop(w, from: own)
            let landing = plan.moves.first?.1 ?? CanvasGrid.slot(nearest: w.frame)
            let cells = Self.cells(of: landing)
            if !cells.allSatisfy(ownCells.contains) {
                for c in cells { marks[c] = plan.placed.isEmpty ? .target : .swap }
            }
            // Every window the drop moves lights up where it stands, and its
            // new place shows in blue (11.12: of a dock or a tall window only
            // the cells under the cursor lit, or nothing).
            for (o, _) in plan.placed {
                for c in Self.cells(of: CanvasGrid.slot(nearest: o.frame)) where marks[c] == nil { marks[c] = .swap }
            }
            for (_, s) in plan.placed { for c in Self.cells(of: s) where marks[c] == nil { marks[c] = .displaced } }
        } else {
            let target = CanvasGrid.slot(nearest: w.frame)
            let cells = Self.cells(of: target)
            if !cells.allSatisfy(ownCells.contains) {
                let swap = cells.contains { occupied[$0] == true }
                for c in cells { marks[c] = swap ? .swap : .target }
            }
        }
        // Every visible free cell, the way WGrid outlines the whole grid.
        let visible = scrollView.documentVisibleRect
        let p = CanvasGrid.pitch
        let c0 = Int((visible.minX / p.width).rounded(.down)), c1 = Int((visible.maxX / p.width).rounded(.up))
        let r0 = Int((visible.minY / p.height).rounded(.down)), r1 = Int((visible.maxY / p.height).rounded(.up))
        var out: [(rect: NSRect, mark: GuideOverlayView.CellMark)] = []
        if (c1 - c0 + 1) * (r1 - r0 + 1) <= 2_000 {
            for c in c0...c1 {
                for r in r0...r1 {
                    let cell = CanvasGrid.Slot(col: c, row: r, cols: 1, rows: 1)
                    guard marks[cell] == nil, occupied[cell] != true, !ownCells.contains(cell) else { continue }
                    out.append((overlayRect(CanvasGrid.frame(cell)), .available))
                }
            }
        }
        for (cell, mark) in marks { out.append((overlayRect(CanvasGrid.frame(cell)), mark)) }
        snapOverlay.cellRadius = 8 * scrollView.magnification
        snapOverlay.cells = out
    }

    func clearGridFeedback() {
        snapOverlay.cells = []
        endPointerHold()
    }

    func overlayRect(_ world: NSRect) -> NSRect {
        snapOverlay.convert(world, from: worldView)
    }

    /// The single cells a slot covers.
    static func cells(of s: CanvasGrid.Slot) -> [CanvasGrid.Slot] {
        var out: [CanvasGrid.Slot] = []
        for c in s.col..<(s.col + s.cols) {
            for r in s.row..<(s.row + s.rows) { out.append(CanvasGrid.Slot(col: c, row: r, cols: 1, rows: 1)) }
        }
        return out
    }
}
