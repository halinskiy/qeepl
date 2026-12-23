import AppKit

/// One canvas on two Macs (0.4.140). Every window belongs to one Mac and is
/// mirrored on the other at exactly the same world coordinates, so both
/// canvases show the same layout by construction. The only conflict is two
/// windows of different Macs on the same spot: then exactly one Mac moves
/// its own window aside, and the move reaches the other Mac as an ordinary
/// frame event.
///
/// Who moves (both Macs evaluate the same rule and agree):
/// - a locked window never moves; against a locked mirror the window here
///   gives way;
/// - a Mac whose window the other Mac does not see (a one-way connection:
///   terminals and browsers travel only to a Mac that is connected to this
///   one) gives way, the other one cannot know about the conflict;
/// - otherwise the Mac with the larger peer id (`NoteSync.selfID`) gives way.
/// Only the giving Mac ever moves windows, so the two never chase each other.
extension CanvasViewController {
    /// The person holds a window here (moving or resizing it): frames sent
    /// to the other Mac now are marked `drag`, and it moves nothing of its
    /// own for them until the drop (0.4.160: SPV jumped aside
    /// while he only carried another window over it).
    var isPersonDragging: Bool { canvasWindows.contains { $0.isBeingDragged } }

    /// The drop: the frames sent marked `drag` go once more unmarked, so the
    /// other Mac settles them, even those the drop did not move.
    func dragFinished() {
        lowerCarriedWindows()
        stopEdgePan()
        endDragWatch()
        endLayoutStep()
        RemoteBridge.shared.resendDraggedFrames()
        RemoteClient.shared.resendDraggedFrames()
        noteSync.resendDraggedFrames()
        if canvasWindows.contains(where: { $0.isMirror }) { scheduleMirrorOverlapCheck() }
    }

    /// Coalesced: a snapshot attaches dozens of mirrors in one go.
    func scheduleMirrorOverlapCheck() {
        guard !overlapCheckScheduled else { return }
        overlapCheckScheduled = true
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { [weak self] in
            guard let self else { return }
            self.overlapCheckScheduled = false
            self.resolveMirrorOverlaps()
        }
    }

    /// Two frames of windows that would draw over each other (touching edges
    /// at gap 0 do not count).
    static func framesOverlap(_ a: NSRect, _ b: NSRect) -> Bool {
        a.insetBy(dx: 2, dy: 2).intersects(b.insetBy(dx: 2, dy: 2))
    }

    /// Moves this Mac's windows off the other Mac's ones, where this Mac is
    /// the one to give way. Returns how many windows moved.
    @discardableResult
    func resolveMirrorOverlaps() -> Int {
        guard restoringWindows.isEmpty else { return 0 }
        // Nothing gives way while the person carries windows here:
        // the windows docked to the one in the hand ride along without
        // being "in the hand" themselves, and the other Mac's notes kept
        // jumping off them mid-drag. The drop decides (`dragFinished` checks).
        guard !isPersonDragging else { return 0 }
        // Windows parting or closing up for a docking mode pass over others
        // on their way: only where they land counts (0.4.481).
        guard !regapping, !regapAnimating, Date() > regapQuietUntil else { return 0 }
        // A window in someone's hand on the other Mac is not in the way yet:
        // only its drop counts (0.4.160).
        let mirrors = canvasWindows.filter {
            $0.isMirror && !$0.isClosing && !$0.isOfflineMirror && !$0.isBeingDragged && !$0.isRemotelyDragged
        }
        guard !mirrors.isEmpty else { return 0 }
        var moved = 0
        var later = false
        var done = Set<ObjectIdentifier>()
        for w in canvasWindows where !w.isMirror && !w.isClosing && !w.isBeingDragged && !w.isRemotelyDragged {
            guard !done.contains(ObjectIdentifier(w)) else { continue }
            if let t = w.remoteMovedAt, Date().timeIntervalSince(t) < 0.6 { later = true; continue }
            // Its own dock partner is never in its way: an overlap between
            // them is a frame of the other Mac's half still on its way
            // (27.11: the Project note left its terminal for one).
            let group = dockedGroup(of: w, touching: false)
            let hits = mirrors.filter { m in Self.framesOverlap(m.frame, w.frame) && !group.contains { $0 === m } }
            guard !hits.isEmpty, hits.contains(where: { givesWay(w, to: $0) }) else { continue }
            if group.count > 1 {
                // A docked group gives way as one, never one window of it.
                for g in group { done.insert(ObjectIdentifier(g)) }
                guard !group.contains(where: { $0.isBeingDragged || $0.isRemotelyDragged }),
                      let shift = freeShift(for: group) else { continue }
                Log.info("grid", "docked group of \(group.count) with \(w.kind.rawValue) \(w.id.prefix(8)) gives way to \(hits[0].hostBadge ?? "the other Mac")'s window")
                for g in group { g.frame = g.frame.offsetBy(dx: shift.width, dy: shift.height) }
                moved += group.count
                continue
            }
            let target = freeFrame(near: w)
            guard target != w.frame else { continue }
            Log.info("grid", "\(w.kind.rawValue) \(w.id.prefix(8)) gives way to \(hits[0].hostBadge ?? "the other Mac")'s window")
            w.frame = target
            moved += 1
        }
        if moved > 0 { windowMetadataChanged() }
        if later { scheduleMirrorOverlapCheck() }
        return moved
    }

    /// The nearest whole-cell offset at which every window of `group` sits
    /// on no window outside it; nil when there is none nearby.
    func freeShift(for group: [CanvasWindowView]) -> NSSize? {
        let others = canvasWindows.filter { o in !o.isClosing && !group.contains { $0 === o } }.map(\.frame)
        let p = CanvasGrid.pitch
        func fits(_ dc: Int, _ dr: Int) -> Bool {
            group.allSatisfy { g in
                let f = g.frame.offsetBy(dx: CGFloat(dc) * p.width, dy: CGFloat(dr) * p.height)
                return f.minX >= 0 && f.minY >= 0 && f.maxX <= Self.worldSize && f.maxY <= Self.worldSize
                    && !others.contains { Self.framesOverlap($0, f) }
            }
        }
        for radius in 1...200 {
            var best: ((Int, Int), Int)?
            for dc in -radius...radius {
                for dr in -radius...radius where max(abs(dc), abs(dr)) == radius {
                    let d = dc * dc + dr * dr
                    if d < (best?.1 ?? .max), fits(dc, dr) { best = ((dc, dr), d) }
                }
            }
            if let best { return NSSize(width: CGFloat(best.0.0) * p.width, height: CGFloat(best.0.1) * p.height) }
        }
        return nil
    }

    /// True when the window here is the one to move off `mirror`.
    func givesWay(_ w: CanvasWindowView, to mirror: CanvasWindowView) -> Bool {
        // An awake window gives way to a sleeping one. Two sleepers go by the
        // rules of two awake windows: until 17.12 a sleeping window never
        // moved, and after a restart, every window asleep on both Macs, ten
        // pairs stood on each other for good (a drop there swapped nothing).
        if w.isLocked != mirror.isLocked { return mirror.isLocked }
        guard let other = ownerPeer(of: mirror) else { return true }  // an older Mac: it never moves
        let seen = w.kind == .note || RemoteBridge.shared.subscriberPeers.contains(other)
        guard seen else { return true }
        return noteSync.selfID > other
    }

    /// The Mac a mirror comes from, by its stable peer id.
    func ownerPeer(of mirror: CanvasWindowView) -> String? {
        if mirror.isNoteMirror { return noteSync.mirror(for: mirror)?.peerID }
        return RemoteClient.shared.hostPeerID
    }

    /// The nearest grid place of the window's size that overlaps no other
    /// window (by frame, so a different grid gap on the other Mac cannot
    /// leave a sliver of overlap that would trigger another move).
    func freeFrame(near w: CanvasWindowView) -> NSRect {
        let others = canvasWindows.filter { $0 !== w && !$0.isClosing }.map(\.frame)
        let start = CanvasGrid.slot(nearest: w.frame)
        func free(_ s: CanvasGrid.Slot) -> NSRect? {
            guard s.col >= 0, s.row >= 0 else { return nil }
            let f = CanvasGrid.frame(s)
            guard f.maxX <= Self.worldSize, f.maxY <= Self.worldSize,
                  !others.contains(where: { Self.framesOverlap($0, f) }) else { return nil }
            return f
        }
        if let f = free(start) { return f }
        for radius in 1...400 {
            var best: (NSRect, Int)?
            for dc in -radius...radius {
                for dr in -radius...radius where max(abs(dc), abs(dr)) == radius {
                    var s = start
                    s.col += dc
                    s.row += dr
                    let d = dc * dc + dr * dr
                    if d < (best?.1 ?? .max), let f = free(s) { best = (f, d) }
                }
            }
            if let best { return best.0 }
        }
        return w.frame
    }
}
