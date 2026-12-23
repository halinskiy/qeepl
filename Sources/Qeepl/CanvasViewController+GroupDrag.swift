import AppKit

/// Docked windows move together (0.4.146): dragging one
/// window of a docked group carries every window docked to it, directly or
/// through the others. On the drop the group keeps its shape; a window it
/// lands on takes the place the group left, as one window dropped on another
/// swaps with it, and only when it does not fit there steps
/// aside into free cells, along the drag first, a docked group of them as
/// one. While dragging, blue cells show where those windows go
/// (`planGroupDrop`, the same plan the drop runs). To move one window alone,
/// undock it first.
extension CanvasViewController {
    /// `w` and everything docked to it through any chain of docks. Asleep
    /// (locked) windows of the group go along (0.4.175): left
    /// behind, they broke the dock without a word.
    func dockedGroup(of w: CanvasWindowView, among pool: [CanvasWindowView]? = nil, touching: Bool = true) -> [CanvasWindowView] {
        let windows = pool ?? canvasWindows
        // Nodes: linked windows move on their own, their lines follow.
        if DockMode.isNodes { return windows.filter { $0 === w && !$0.isClosing } }
        var ids: Set<String> = [w.id]
        var queue = [w.id]
        // Default: only pairs that touch go together; a pair apart is not a
        // dock (22.12: a drop lit windows across the canvas).
        let pairs = touching ? allLinks.filter { seam(of: $0) != nil } : allLinks
        while let id = queue.popLast() {
            for l in pairs where l.has(id) {
                if let o = l.other(than: id), ids.insert(o).inserted { queue.append(o) }
            }
        }
        return windows.filter { ids.contains($0.id) && !$0.isClosing }
    }

    /// Which side of a docked pair sleeps: `first`
    /// is the left or upper window, the seam's first rail.
    func sleepingSides(of link: TerminalLink, seam: LinkSeam? = nil) -> (first: Bool, second: Bool, both: Bool) {
        let a = canvasWindows.first { $0.id == link.a }, b = canvasWindows.first { $0.id == link.b }
        let both = a?.seamSleeps == true && b?.seamSleeps == true
        guard let seam = seam ?? self.seam(of: link) else { return (false, false, both) }
        var first = false, second = false
        for w in [a, b].compactMap({ $0 }) where w.seamSleeps {
            let isFirst = seam.vertical ? w.frame.midX < seam.gap.midX : w.frame.midY < seam.gap.midY
            if isFirst { first = true } else { second = true }
        }
        return (first, second, both)
    }

    func beginGroupDrag(_ w: CanvasWindowView) {
        beginLayoutStep()
        dragGroup = w.isSelected ? [] : dockedGroup(of: w).filter { $0 !== w }.map { ($0, $0.frame) }
        dragSelection = w.isSelected ? selectionWithDocks() : []
    }

    func moveDragGroup(by delta: NSPoint) {
        for (o, _) in dragGroup { o.frame = o.frame.offsetBy(dx: delta.x, dy: delta.y) }
    }

    /// Cells the group lands on: each window's start cell moved by the
    /// leader's cell move, so the group keeps its shape exactly.
    private func groupTargets(_ w: CanvasWindowView, from start: NSRect,
                              others: [(window: CanvasWindowView, start: NSRect)]) -> (moves: [(CanvasWindowView, CanvasGrid.Slot)], dc: Int, dr: Int) {
        let s0 = CanvasGrid.slot(nearest: start)
        let now = CanvasGrid.slot(nearest: w.frame)
        let dc = now.col - s0.col, dr = now.row - s0.row
        func moved(_ f: NSRect) -> CanvasGrid.Slot {
            var s = CanvasGrid.slot(nearest: f)
            s.col += dc
            s.row += dr
            return s
        }
        return ([(w, moved(start))] + others.map { ($0.window, moved($0.start)) }, dc, dr)
    }

    /// Where a drop puts every window: the dragged ones (`moves`) and the
    /// ones they land on (`placed`). The drop and the cells shown while
    /// dragging come from this one plan, so what is shown is what happens
    /// (a pair dropped on a window sent it far away, unseen).
    struct DropPlan {
        var moves: [(CanvasWindowView, CanvasGrid.Slot)] = []
        var placed: [(CanvasWindowView, CanvasGrid.Slot)] = []
    }

    func showGroupFeedback(for w: CanvasWindowView, own: NSRect) {
        let plan = planGroupDrop(w, from: own, others: dragGroup)
        let movers = plan.moves.map(\.0)
        var occupied = Set<CanvasGrid.Slot>()
        for o in takenSlots(excluding: movers) { occupied.formUnion(Self.cells(of: o)) }
        var marks: [(rect: NSRect, mark: GuideOverlayView.CellMark)] = []
        for (_, s) in plan.moves {
            for c in Self.cells(of: s) {
                marks.append((overlayRect(CanvasGrid.frame(c)), occupied.contains(c) ? .swap : .target))
            }
        }
        marks += displacedMarks(plan.placed)
        snapOverlay.cellRadius = 8 * scrollView.magnification
        snapOverlay.cells = marks
    }

    /// Blue: where each window in the way goes on the drop.
    func displacedMarks(_ placed: [(CanvasWindowView, CanvasGrid.Slot)]) -> [(rect: NSRect, mark: GuideOverlayView.CellMark)] {
        placed.flatMap { _, s in
            Self.cells(of: s).map { (rect: overlayRect(CanvasGrid.frame($0)), mark: GuideOverlayView.CellMark.displaced) }
        }
    }

    func settleGroup(_ w: CanvasWindowView, from start: NSRect,
                     others: [(window: CanvasWindowView, start: NSRect)]) {
        let plan = planGroupDrop(w, from: start, others: others)
        for (m, s) in plan.moves { setGridFrame(m, CanvasGrid.frame(s)) }
        for (o, s) in plan.placed { setGridFrame(o, CanvasGrid.frame(s)) }
        if !plan.placed.isEmpty {
            Log.info("grid", "docked group of \(plan.moves.count) moved, \(plan.placed.count) window(s) stepped aside")
        }
        validateLinks()
    }

    /// The drop of a docked group. The group keeps its shape. A window in
    /// its way, with whatever is docked to it, takes the place the group
    /// left: moved back by the group's move (an exchange), else anywhere in
    /// the left cells; only when it fits neither it steps aside, along the
    /// drag first. A sleeping window swaps like an awake one and stays asleep
    /// (with most windows asleep nothing could be rearranged);
    /// only a window someone holds stays put, the group then lands at the
    /// nearest offset clear of it.
    func planGroupDrop(_ w: CanvasWindowView, from start: NSRect,
                       others: [(window: CanvasWindowView, start: NSRect)]) -> DropPlan {
        var (moves, dc, dr) = groupTargets(w, from: start, others: others)
        let movers = moves.map(\.0)
        let startSlots = [CanvasGrid.slot(nearest: start)] + others.map { CanvasGrid.slot(nearest: $0.start) }
        let fixed = canvasWindows.filter { o in !o.isClosing && !movers.contains { $0 === o } }
        var groups: [ObjectIdentifier: [CanvasWindowView]] = [:]
        func group(_ o: CanvasWindowView) -> [CanvasWindowView] {
            if let g = groups[ObjectIdentifier(o)] { return g }
            let g = dockedGroup(of: o, among: fixed)
            for m in g { groups[ObjectIdentifier(m)] = g }
            return g
        }
        // Windows that cannot be pushed: held by a mouse (here or on the other
        // Mac), or docked to one that is. Sleeping ones move (0.4.198).
        let pinnedIDs = Set(fixed.filter { o in group(o).contains { $0.isBeingDragged } }.map(ObjectIdentifier.init))
        func isPinned(_ o: CanvasWindowView) -> Bool { pinnedIDs.contains(ObjectIdentifier(o)) }
        func units(on targets: [CanvasGrid.Slot]) -> [[CanvasWindowView]] {
            var out: [[CanvasWindowView]] = []
            for o in fixed where targets.contains(where: { CanvasGrid.overlaps(CanvasGrid.slot(nearest: o.frame), $0) })
                && !out.contains(where: { $0.contains { $0 === o } }) {
                out.append(group(o))
            }
            return out
        }
        func cells(_ slots: [CanvasGrid.Slot]) -> Set<CanvasGrid.Slot> { Set(slots.flatMap { Self.cells(of: $0) }) }
        /// The unit in the place the group left, its shape kept: moved back
        /// by the group's move, else inside the left cells nearest to that.
        func swapPlace(_ unit: [CanvasWindowView], targets: [CanvasGrid.Slot], taken: [CanvasGrid.Slot],
                       dc: Int, dr: Int) -> [CanvasGrid.Slot]? {
            let slots = unit.map { CanvasGrid.slot(nearest: $0.frame) }
            func shifted(_ x: Int, _ y: Int) -> [CanvasGrid.Slot]? {
                let m = slots.map { s -> CanvasGrid.Slot in var t = s; t.col += x; t.row += y; return t }
                guard m.allSatisfy({ $0.col >= 0 && $0.row >= 0 }) else { return nil }
                var t = taken
                for s in m {
                    guard CanvasGrid.isFree(s, taken: t) else { return nil }
                    t.append(s)
                }
                return m
            }
            if dc != 0 || dr != 0, let back = shifted(-dc, -dr) { return back }
            let left = cells(startSlots).subtracting(cells(targets))
            guard !left.isEmpty, let minC = slots.map(\.col).min(), let minR = slots.map(\.row).min() else { return nil }
            var best: ([CanvasGrid.Slot], Int)?
            for v in left.sorted(by: { ($0.row, $0.col) < ($1.row, $1.col) }) {
                let x = v.col - minC, y = v.row - minR
                guard let m = shifted(x, y), cells(m).isSubset(of: left) else { continue }
                let d = (x + dc) * (x + dc) + (y + dr) * (y + dr)
                if d < (best?.1 ?? .max) { best = (m, d) }
            }
            return best?.0
        }
        func slotsOf(_ ws: [CanvasWindowView]) -> [CanvasGrid.Slot] { ws.map { CanvasGrid.slot(nearest: $0.frame) } }
        var targets = moves.map(\.1)
        // A pinned window in the way keeps its place: the group lands at the
        // nearest offset clear of every pinned window.
        if units(on: targets).contains(where: { $0.contains(where: isPinned) }) {
            let immovable = slotsOf(fixed.filter(isPinned))
            func clear(_ shift: (Int, Int)) -> Bool {
                moves.allSatisfy { m in
                    var s = m.1; s.col += shift.0; s.row += shift.1
                    return s.col >= 0 && s.row >= 0 && !immovable.contains { CanvasGrid.overlaps($0, s) }
                }
            }
            var best: (Int, Int)?
            search: for radius in 1...60 {
                for x in -radius...radius {
                    for y in -radius...radius where max(abs(x), abs(y)) == radius && clear((x, y)) {
                        best = (x, y); break search
                    }
                }
            }
            let shift = best ?? (-dc, -dr)
            moves = moves.map { m in var s = m.1; s.col += shift.0; s.row += shift.1; return (m.0, s) }
            dc += shift.0; dr += shift.1
            targets = moves.map(\.1)
        }
        // Each window in the way moves with its own docked group.
        let stepping = units(on: targets).filter { u in !u.contains(where: isPinned) }
        let steppingIDs = Set(stepping.flatMap { $0.map(ObjectIdentifier.init) })
        var taken = slotsOf(fixed.filter { !steppingIDs.contains(ObjectIdentifier($0)) }) + targets
        let primary: (Int, Int) = abs(dc) >= abs(dr) && dc != 0 ? (dc > 0 ? 1 : -1, 0) : (dr != 0 ? (0, dr > 0 ? 1 : -1) : (0, 1))
        let sides: [(Int, Int)] = [primary, (0, 1), (primary.1, primary.0), (-primary.1, -primary.0), (0, -1), (-primary.0, -primary.1)]
        var placed: [(CanvasWindowView, CanvasGrid.Slot)] = []
        for unit in stepping {
            let slots = slotsOf(unit)
            var choice = swapPlace(unit, targets: targets, taken: taken, dc: dc, dr: dr)
            if choice == nil {
                func free(_ d: (Int, Int), _ k: Int) -> [CanvasGrid.Slot]? {
                    let moved = slots.map { s -> CanvasGrid.Slot in var t = s; t.col += d.0 * k; t.row += d.1 * k; return t }
                    guard moved.allSatisfy({ $0.col >= 0 && $0.row >= 0 }) else { return nil }
                    return moved.allSatisfy({ CanvasGrid.isFree($0, taken: taken) }) ? moved : nil
                }
                var bestK = Int.max
                for (i, d) in sides.enumerated() where d != (0, 0) {
                    for k in 1...40 where k < bestK {
                        if let m = free(d, k) {
                            // Along the drag wins unless another side is much closer.
                            if i == 0 && k <= 6 { choice = m; bestK = 0 } else if k < bestK { choice = m; bestK = k }
                            break
                        }
                    }
                    if bestK == 0 { break }
                }
            }
            let result = choice ?? slots.map { s in CanvasGrid.nearestFree(to: s, taken: taken) }
            taken += result
            placed += zip(unit, result).map { ($0, $1) }
        }
        return DropPlan(moves: moves, placed: placed)
    }
}
