import AppKit

/// Two ways to dock (0.4.480). Adjacent: a click on the seam between two
/// windows that touch, and a docked group moves as one. Nodes: any two
/// windows link wherever they stand, by a line drawn from one window's edge
/// to the other; each window moves on its own and its lines follow. Nodes
/// has its own, wider gap between windows (`CanvasGrid.nodeGap`, 64 unless
/// the person set another in Nodes) so the lines run
/// in the gaps, never over or under a window.
enum DockMode: String, CaseIterable {
    case adjacent, nodes

    private static let key = "DockMode"
    /// Read with every gap (`CanvasGrid.gap`): kept in memory (26.12).
    private static let setting = CachedDefault<DockMode> {
        DockMode(rawValue: UserDefaults.standard.string(forKey: key) ?? "") ?? .adjacent
    }

    static var current: DockMode {
        get { setting.value }
        set {
            UserDefaults.standard.set(newValue.rawValue, forKey: key)
            setting.forget()
        }
    }

    static var isNodes: Bool { current == .nodes }

    /// When the mode or a gap last changed on either Mac (seconds since
    /// 1970). Macs before 0.4.525 take the other Mac's choice when it is
    /// later by this clock (0.4.484).
    static var changedAt: Double {
        get { UserDefaults.standard.double(forKey: "DockModeAt") }
        set { UserDefaults.standard.set(newValue, forKey: "DockModeAt") }
    }

    /// The choice of mode and gaps as both Macs order it (26.12): a Lamport
    /// count of the changes seen (a change here counts one past every change
    /// seen), then the time of the change, then the id of the Mac that made
    /// it. Any two choices compare the same way on both Macs, so the two
    /// always end on one. Before, the later wall clock won, and two Macs
    /// that never changed it (both at 0) kept different gaps.
    struct Version: Comparable {
        var clock: Int
        var at: Double
        var mac: String
        static func < (a: Version, b: Version) -> Bool { (a.clock, a.at, a.mac) < (b.clock, b.at, b.mac) }
    }

    static var version: Version {
        get {
            let d = UserDefaults.standard
            return Version(clock: d.integer(forKey: "DockModeClock"), at: changedAt,
                           mac: d.string(forKey: "DockModeMac") ?? NoteSync.shared.selfID)
        }
        set {
            UserDefaults.standard.set(newValue.clock, forKey: "DockModeClock")
            changedAt = newValue.at
            UserDefaults.standard.set(newValue.mac, forKey: "DockModeMac")
        }
    }

    /// The person changed the mode or a gap here.
    static func changedHere(now: Double = Date().timeIntervalSince1970) {
        version = Version(clock: version.clock + 1, at: now, mac: NoteSync.shared.selfID)
    }

    /// The version a `dock-mode` message carries; nil from a Mac before
    /// 0.4.525 (it sends only `at`).
    static func version(of obj: [String: Any]) -> Version? {
        guard let at = (obj["at"] as? NSNumber)?.doubleValue, at.isFinite,
              let c = (obj["clock"] as? NSNumber)?.doubleValue, c >= 0, c < 9e15,
              let clock = Int(exactly: c.rounded()), let mac = obj["mac"] as? String, !mac.isEmpty else { return nil }
        return Version(clock: clock, at: at, mac: mac)
    }

    /// What goes to the other Mac (`dock-mode`).
    static var wire: [String: Any] {
        let v = version
        return ["mode": current.rawValue, "gap": Double(CanvasGrid.chosenGap), "nodeGap": Double(CanvasGrid.nodeGap),
                "at": v.at, "clock": v.clock, "mac": v.mac]
    }

    var title: String { self == .adjacent ? "Default" : "Nodes" }
}

/// A link's line in Nodes mode: out of one window's edge into the gap, along
/// the gaps (rows and columns of the grid), into the other window's edge.
struct NodeRoute: Equatable {
    var points: [CGPoint]
    /// Where the unlink knob sits: the middle of the longest stretch.
    var knob: CGPoint

    /// `lane` shifts the whole line a few points so lines sharing a gap run
    /// side by side; `blocked` are the other windows a straight line must miss.
    /// `startShift` and `endShift` move the ends along the windows' edges,
    /// so the lines of one window leave it side by side, not from one point.
    static func between(_ a: NSRect, _ b: NSRect, gap: CGFloat, lane: CGFloat = 0, rowLane: CGFloat? = nil, colLane: CGFloat? = nil,
                        startShift: CGFloat = 0, endShift: CGFloat = 0, blocked: [NSRect]) -> NodeRoute {
        let half = gap / 2
        func clear(_ p: CGPoint, _ q: CGPoint) -> Bool {
            let r = NSRect(x: min(p.x, q.x) - 1, y: min(p.y, q.y) - 1, width: abs(p.x - q.x) + 2, height: abs(p.y - q.y) + 2)
            return !blocked.contains { $0.insetBy(dx: 2, dy: 2).intersects(r) }
        }
        // Side by side, nothing between: one straight line across the gap.
        let y0 = max(a.minY, b.minY), y1 = min(a.maxY, b.maxY)
        if y1 - y0 >= 60 {
            let (l, r) = a.minX <= b.minX ? (a, b) : (b, a)
            let y = min(max((y0 + y1) / 2 + lane, y0 + 20), y1 - 20)
            let p = CGPoint(x: l.maxX, y: y), q = CGPoint(x: r.minX, y: y)
            if q.x > p.x, clear(p, q) { return NodeRoute(points: a.minX <= b.minX ? [p, q] : [q, p], knob: mid(p, q)) }
        }
        let x0 = max(a.minX, b.minX), x1 = min(a.maxX, b.maxX)
        if x1 - x0 >= 60 {
            let (t, u) = a.minY <= b.minY ? (a, b) : (b, a)
            let x = min(max((x0 + x1) / 2 + lane, x0 + 20), x1 - 20)
            let p = CGPoint(x: x, y: t.maxY), q = CGPoint(x: x, y: u.minY)
            if q.y > p.y, clear(p, q) { return NodeRoute(points: a.minY <= b.minY ? [p, q] : [q, p], knob: mid(p, q)) }
        }
        // Out of a's top or bottom into the row gap, along it to the column
        // gap beside b, along that to b's middle, into b's side.
        let down = b.midY >= a.midY
        let start = CGPoint(x: min(max(a.midX + startShift, a.minX + 20), a.maxX - 20), y: down ? a.maxY : a.minY)
        let rowY = (down ? a.maxY + half : a.minY - half) + (rowLane ?? lane)
        let fromLeft = b.midX >= a.midX
        let colX = (fromLeft ? b.minX - half : b.maxX + half) + (colLane ?? lane)
        let end = CGPoint(x: fromLeft ? b.minX : b.maxX, y: min(max(b.midY + endShift, b.minY + 20), b.maxY - 20))
        let pts = [start, CGPoint(x: start.x, y: rowY), CGPoint(x: colX, y: rowY), CGPoint(x: colX, y: end.y), end]
        return NodeRoute(points: pts, knob: longestMiddle(pts))
    }

    /// Where an elbowed line runs: the middle of the row gap it follows
    /// (y, from x to x) and of the column gap (x, from y to y).
    static func corridors(_ a: NSRect, _ b: NSRect, gap: CGFloat) -> (row: (y: CGFloat, x0: CGFloat, x1: CGFloat), col: (x: CGFloat, y0: CGFloat, y1: CGFloat))? {
        // Side by side or one above the other: a straight line, no elbow.
        if min(a.maxY, b.maxY) - max(a.minY, b.minY) >= 60 || min(a.maxX, b.maxX) - max(a.minX, b.minX) >= 60 { return nil }
        let half = gap / 2
        let down = b.midY >= a.midY, fromLeft = b.midX >= a.midX
        let rowY = down ? a.maxY + half : a.minY - half
        let colX = fromLeft ? b.minX - half : b.maxX + half
        return ((rowY, min(a.midX, colX), max(a.midX, colX)), (colX, min(rowY, b.midY), max(rowY, b.midY)))
    }

    private static func mid(_ p: CGPoint, _ q: CGPoint) -> CGPoint { CGPoint(x: (p.x + q.x) / 2, y: (p.y + q.y) / 2) }

    private static func longestMiddle(_ pts: [CGPoint]) -> CGPoint {
        var best = (len: CGFloat(-1), at: pts[0])
        // The first and last stretch are the short stubs out of the windows.
        for i in 1..<(pts.count - 2) {
            let len = hypot(pts[i + 1].x - pts[i].x, pts[i + 1].y - pts[i].y)
            if len > best.len { best = (len, mid(pts[i], pts[i + 1])) }
        }
        return best.at
    }

    /// The line with rounded corners.
    var path: CGPath {
        let p = CGMutablePath()
        p.move(to: points[0])
        if points.count > 2 {
            for i in 1..<(points.count - 1) {
                let a = points[i - 1], c = points[i], n = points[i + 1]
                let r = min(14, hypot(c.x - a.x, c.y - a.y) / 2, hypot(n.x - c.x, n.y - c.y) / 2)
                if r < 1 { p.addLine(to: c) } else { p.addArc(tangent1End: c, tangent2End: n, radius: r) }
            }
        }
        p.addLine(to: points[points.count - 1])
        return p
    }
}

extension CanvasViewController {
    /// The line of a link that is not a seam: every link in Nodes mode, and a
    /// link made in Nodes mode whose windows do not touch after going back.
    /// One pass over the windows and one over the links (26.12: every other
    /// link and every partner looked its windows up in the whole list, for
    /// each line drawn).
    func route(of link: TerminalLink) -> NodeRoute? {
        var byID: [String: CanvasWindowView] = [:]
        for w in canvasWindows where byID[w.id] == nil { byID[w.id] = w }
        guard let a = byID[link.a], let b = byID[link.b] else { return nil }
        let blocked = canvasWindows.filter { $0 !== a && $0 !== b && !$0.isClosing }.map(\.frame)
        let all = allLinks
        // Lines that share a stretch of a gap run side by side, 10 pt apart
        // around its middle; a line alone runs down the middle (0.4.486: each
        // line was shifted by its number, alone too).
        let gap = max(CanvasGrid.gap, 24)
        var rowLane: CGFloat = 0, colLane: CGFloat = 0
        if let mine = NodeRoute.corridors(a.frame, b.frame, gap: gap) {
            var rows: [TerminalLink] = [], cols: [TerminalLink] = []
            for other in all {
                guard let oa = byID[other.a], let ob = byID[other.b],
                      let c = NodeRoute.corridors(oa.frame, ob.frame, gap: gap) else { continue }
                if abs(c.row.y - mine.row.y) < 1, c.row.x0 < mine.row.x1, mine.row.x0 < c.row.x1 { rows.append(other) }
                if abs(c.col.x - mine.col.x) < 1, c.col.y0 < mine.col.y1, mine.col.y0 < c.col.y1 { cols.append(other) }
            }
            func lane(_ list: [TerminalLink]) -> CGFloat {
                guard list.count > 1, let k = list.firstIndex(of: link) else { return 0 }
                return (CGFloat(k) - CGFloat(list.count - 1) / 2) * 10
            }
            rowLane = lane(rows)
            colLane = lane(cols)
        }
        // A window's lines leave it 56 pt apart, in the order of their
        // partners (left to right out of the top or bottom, top to bottom
        // into a side), so they do not cross on the way out.
        func shift(_ w: CanvasWindowView, toward o: CanvasWindowView, byX: Bool) -> CGFloat {
            let partners = all.compactMap { $0.other(than: w.id) }.compactMap { byID[$0] }
                .sorted { byX ? $0.frame.midX < $1.frame.midX : $0.frame.midY < $1.frame.midY }
            guard let k = partners.firstIndex(where: { $0 === o }) else { return 0 }
            return (CGFloat(k) - CGFloat(partners.count - 1) / 2) * 56
        }
        return NodeRoute.between(a.frame, b.frame, gap: gap, rowLane: rowLane, colLane: colLane,
                                 startShift: shift(a, toward: b, byX: true), endShift: shift(b, toward: a, byX: false),
                                 blocked: blocked)
    }

    /// Where a link's knob is: on its seam, else on its line.
    func linkKnob(of link: TerminalLink) -> CGPoint? {
        if let s = seam(of: link) { return s.knob }
        return route(of: link)?.knob
    }

    /// Switches the docking mode. The windows part (or close up again) to the
    /// mode's gap in one short animation, the camera riding along with the
    /// window it looks at; links stay.
    /// The mode goes to the other Mac too (0.4.484): each Mac parts or
    /// closes up its own windows by the same cells, so the shared canvas
    /// keeps its layout. Before, only this Mac's windows parted and the
    /// other Mac's stayed, half the canvas far off (21.12).
    @discardableResult
    func setDockMode(_ mode: DockMode, at: Double? = nil) -> Bool {
        guard mode != DockMode.current else {
            if let at { DockMode.changedAt = max(DockMode.changedAt, at) }
            return true
        }
        let old = CanvasGrid.gap
        DockMode.current = mode
        if let at { DockMode.changedAt = at } else { DockMode.changedHere() }
        if at == nil { RemoteClient.shared.dockModeChanged(); RemoteBridge.shared.dockModeChanged() }
        regapQuietUntil = Date().addingTimeInterval(4)
        regap(from: old, animated: true)
        linkLayer.refresh()
        Log.info("link", "docking mode \(mode.rawValue)\(at == nil ? "" : " (from the other Mac)")")
        Telemetry.shared.track("dock_mode", ["mode": mode.rawValue])
        return true
    }

    /// A frame of the other Mac for a mirror that is parting with this
    /// Mac's windows right now: kept as the end of its move.
    func holdRegapFrame(_ w: CanvasWindowView, _ rect: NSRect) -> Bool {
        guard regapAnimating, regapMoving.contains(w.id) else { return false }
        regapHeld[w.id] = rect
        return true
    }

    /// A little spring (0.4.487): the windows overshoot by about 9% and
    /// settle, like something elastic pulling them; exactly 0 at 0 and 1 at 1.
    static func springy(_ t: CGFloat) -> CGFloat {
        t >= 1 ? 1 : 1 - exp(-6 * t) * cos(2.5 * .pi * t)
    }

    /// Back in Default a link whose windows do not touch is removed
    /// (Kostya 21.12, for now): one toast, Undo goes back to Nodes with them.
    func dropFarLinks() {
        guard !DockMode.isNodes else { return }
        let far = links.filter { seam(of: $0) == nil }
        guard !far.isEmpty else { return }
        links.removeAll { far.contains($0) }
        linksChanged()
        Log.info("link", "Default: \(far.count) far link(s) removed")
        Toast.shared.show(far.count == 1 ? L("Far link removed") : L("%d far links removed", far.count), kind: .info, duration: 6,
                          button: ToastButton(title: L("Undo")) { [weak self] in
                              guard let self else { return }
                              self.setDockMode(.nodes)
                              for l in far where !self.links.contains(l) { self.links.append(l) }
                              self.linksChanged()
                          })
    }

    static var regapDuration: Double = 0.75
    static var lastRegapReport = ""

    /// The windows' share of the regap's time: to Nodes they wait while the
    /// seam draws in to a drop, then part; to Default they come together
    /// first and the line spreads into the seam after (`lineness`).
    static func windowsPart(_ t: CGFloat, toNodes: Bool) -> CGFloat {
        toNodes ? min(max((t - 0.3) / 0.7, 0), 1) : min(max(t / 0.65, 0), 1)
    }

    /// Every window, this Mac's and the other Mac's, to its cell at the
    /// current gap, from the gap `old` it stands at now. Animated (a change
    /// of docking mode): `regapDuration`, 0.75 s, the windows springing into
    /// place (`springy`, about 9% past and back) within their share of it
    /// (`windowsPart`); else at once (Window Gap).
    /// One at a time (26.12): a regap still under way jumps to its end
    /// first, so this one starts from whole cells at `old`. Before, a mode
    /// change and a Window Gap step within 0.75 s ran together, and the
    /// first one's timer left the windows on its own gap's cells.
    func regap(from old: CGFloat, animated: Bool) {
        guard CanvasGrid.gap != old else { return }
        finishRegap()
        let target = CanvasGrid.gap
        let cam = camera()
        let anchor = activeWindow ?? canvasWindows.min { a, b in
            hypot(a.frame.midX - cam.center.x, a.frame.midY - cam.center.y)
                < hypot(b.frame.midX - cam.center.x, b.frame.midY - cam.center.y)
        }
        let before = anchor?.frame.origin
        // Mirrors move here too, by the same rule as on their own Mac: the
        // other Mac's frames would come late and choppy, and the camera
        // rides with a window of this Mac, so they flew off for a moment.
        var taken: [CanvasGrid.Slot] = [], takenMirrors: [CanvasGrid.Slot] = []
        var moves: [(w: CanvasWindowView, from: NSRect, to: NSRect)] = []
        for w in canvasWindows where !w.isClosing {
            let start = CanvasGrid.slot(nearest: w.frame, gap: old)
            let s: CanvasGrid.Slot
            if w.isMirror {
                s = CanvasGrid.nearestFree(to: start, taken: takenMirrors)
                takenMirrors.append(s)
            } else {
                s = CanvasGrid.nearestFree(to: start, taken: taken)
                taken.append(s)
            }
            moves.append((w, w.frame, CanvasGrid.frame(s)))
        }
        regapMoving = Set(moves.filter { $0.w.isMirror }.map(\.w.id))
        regapHeld = [:]
        let anchorMove = moves.first { $0.w === anchor }
        func step(_ k: CGFloat) {
            // A regap is not a move of the person's: it never breaks a link.
            regapping = true
            for m in moves where !m.w.isClosing {
                // Where the other Mac has put it, once it said so.
                let to = regapHeld[m.w.id] ?? m.to
                let f = NSRect(x: m.from.minX + (to.minX - m.from.minX) * k, y: m.from.minY + (to.minY - m.from.minY) * k,
                               width: m.from.width + (to.width - m.from.width) * k, height: m.from.height + (to.height - m.from.height) * k)
                // On whole pixels of the screen, like the camera: a window
                // moved by a fraction has its text drawn again on every frame
                // (0.4.489: the regap stuttered on a full canvas).
                m.w.frame = k >= 1 ? to : NSRect(origin: pixelSnapped(f.origin), size: f.size)
            }
            regapping = false
            // Once per frame, also while the windows wait and only the seam
            // draws in (0.4.489: nothing redrew it then, so to Nodes it jumped).
            linkLayer.refresh()
            minimap.contentChanged()
            if let a = anchorMove, let before {
                setCamera(center: CGPoint(x: cam.center.x + a.w.frame.minX - before.x, y: cam.center.y + a.w.frame.minY - before.y),
                          zoom: cam.zoom)
            }
        }
        func settle() {
            regapMoving = []
            regapHeld = [:]
            // At the gap they stand at: when a newer regap cuts this one
            // short, the gap has already changed again.
            for m in moves where !m.w.isClosing {
                if m.w.isNoteMirror { noteSync.mirrorSettled(m.w, gap: target) }
                else if !m.w.isMirror { RemoteBridge.shared.windowFrameChanged(m.w, gap: target); noteSync.ownFrameChanged(m.w, gap: target) }
            }
        }
        guard animated else { step(1); settle(); windowMetadataChanged(); return }
        regapAnimating = true
        // Seams and lines flow into each other on the way (0.4.487).
        let toNodes = target > old
        regapMorph = (0, toNodes)
        let t0 = CACurrentMediaTime(), duration = Self.regapDuration
        var frames = 0, worst = 0.0, total = 0.0
        func end() {
            Self.lastRegapReport = "regap \(moves.count) windows: \(frames) frames, step \(String(format: "%.1f", total / Double(max(frames, 1)))) ms avg, \(String(format: "%.1f", worst)) ms worst"
            Log.info("dock", Self.lastRegapReport)
            step(1)
            regapMorph = nil
            regapAnimating = false
            settle()
            if !toNodes { dropFarLinks() }
            linkLayer.refresh()
            windowMetadataChanged()
        }
        let timer = Timer(timeInterval: 1.0 / 60, repeats: true) { [weak self] timer in
            guard let self else { timer.invalidate(); return }
            let t = min(1, (CACurrentMediaTime() - t0) / duration)
            self.regapMorph = (CGFloat(t), toNodes)
            let s0 = CACurrentMediaTime()
            step(Self.springy(Self.windowsPart(CGFloat(t), toNodes: toNodes)))
            let took = (CACurrentMediaTime() - s0) * 1000
            frames += 1; total += took; worst = max(worst, took)
            if t >= 1 { self.finishRegap() }
        }
        regapRun = (timer, end)
        RunLoop.main.add(timer, forMode: .default)
    }

    /// The regap under way, if any, to its end at once.
    func finishRegap() {
        guard let run = regapRun else { return }
        regapRun = nil
        run.timer.invalidate()
        run.finish()
    }
}

extension CanvasViewController {
    /// The port under the pointer in Nodes mode: the pointer in the gap
    /// beside a window's edge (not at a corner), the port on that edge where
    /// the pointer is. The nearest edge wins.
    func nodePort(near p: NSPoint) -> (id: String, point: CGPoint)? {
        guard DockMode.isNodes, scrollView.magnification >= Self.nodeMinZoom else { return nil }
        let live = canvasWindows.filter { !$0.isClosing }
        guard !live.contains(where: { $0.frame.contains(p) }) else { return nil }
        // Zoomed out the whole gap reaches an edge: a few pixels on screen.
        let reach = max(CanvasGrid.gap / 2, 12 / max(scrollView.magnification, 0.05))
        let out: CGFloat = 14, inset: CGFloat = 28
        var best: (id: String, point: CGPoint, d: CGFloat)?
        for w in live where !w.seamSleeps && !w.isLocked && [PaneKind.terminal, .note, .remote].contains(w.kind) {
            let f = w.frame
            guard f.insetBy(dx: -reach, dy: -reach).contains(p) else { continue }
            let cx = min(max(p.x, f.minX + inset), f.maxX - inset), cy = min(max(p.y, f.minY + inset), f.maxY - inset)
            let inX = p.x >= f.minX && p.x <= f.maxX, inY = p.y >= f.minY && p.y <= f.maxY
            var hit: (CGPoint, CGFloat)?
            if inY, p.x < f.minX { hit = (CGPoint(x: f.minX - out, y: cy), f.minX - p.x) }
            if inY, p.x > f.maxX { hit = (CGPoint(x: f.maxX + out, y: cy), p.x - f.maxX) }
            if inX, p.y < f.minY { hit = (CGPoint(x: cx, y: f.minY - out), f.minY - p.y) }
            if inX, p.y > f.maxY { hit = (CGPoint(x: cx, y: f.maxY + out), p.y - f.maxY) }
            if let (pt, d) = hit, d < (best?.d ?? .infinity) { best = (w.id, pt, d) }
        }
        return best.map { ($0.id, $0.point) }
    }

    /// The window a line drawn from `from` ends on.
    func nodeTarget(at p: NSPoint, from: String) -> CanvasWindowView? {
        canvasWindows.last { $0.id != from && !$0.isClosing && $0.frame.contains(p) }
    }
}

extension CanvasViewController {
    /// The other Mac's docking mode and gaps (`dock-mode`, on every hello
    /// both ways and on every change): taken when its version is the greater
    /// (`DockMode.Version`), so two Macs end on one choice. A Mac before
    /// 0.4.525 sends no version: its choice is taken when it is later by the
    /// clock, as before (two of them that never changed it stay apart).
    /// The gaps are held to the ranges of the sliders.
    func receiveDockMode(_ obj: [String: Any]) {
        guard let raw = obj["mode"] as? String, let mode = DockMode(rawValue: raw),
              let at = (obj["at"] as? NSNumber)?.doubleValue, at.isFinite else { return }
        let theirs = DockMode.version(of: obj)
        if let theirs {
            guard theirs > DockMode.version else { return }
        } else {
            guard at > DockMode.changedAt else { return }
        }
        // The gap first, the mode after: each Mac parts its windows the same way.
        if let gap = (obj["gap"] as? NSNumber).flatMap({ CanvasGrid.clampGap(CGFloat($0.doubleValue)) }), gap != CanvasGrid.chosenGap {
            setGridGap(gap, at: at)
        }
        if let n = (obj["nodeGap"] as? NSNumber).map({ CGFloat($0.doubleValue) }), n.isFinite, n > 0,
           case let gap = CanvasGrid.clampNodeGap(n), gap != CanvasGrid.nodeGap {
            setNodeGap(gap, at: at)
        }
        setDockMode(mode, at: at)
        if let theirs { DockMode.version = theirs }
    }
}
