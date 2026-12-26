import AppKit

/// Docking holds a window's size (0.4.328): a resize never shrinks a window
/// so that one of its docks comes apart; to shrink it that way, undock first.
/// One rule for every side (0.4.329): the new frame must still meet each
/// docked neighbour as a seam, its facing edge in place and enough of the
/// edge shared. A note docked under a terminal shrinks from the bottom; a
/// note beside two stacked terminals stays two cells tall. Growing works as
/// before. The docks in the way flash red.
extension CanvasViewController {
    /// The docks of `w` that a resize from `old` to `new` would break.
    func docksHoldingSize(of w: CanvasWindowView, from old: NSRect, to new: NSRect) -> [TerminalLink] {
        guard Self.shrinks(from: old, to: new), !DockMode.isNodes else { return [] }
        return allLinks.filter { link in
            guard let other = link.other(than: w.id),
                  let partner = canvasWindows.first(where: { $0.id == other }) else { return false }
            return Self.resizeBreaks(old: old, new: new, partner: partner.frame)
        }
    }

    private static let edgeSlack: CGFloat = 0.5

    static func shrinks(from old: NSRect, to new: NSRect) -> Bool {
        new.width < old.width - edgeSlack || new.height < old.height - edgeSlack
    }

    /// Whether resizing a window from `old` to `new` breaks its dock with the
    /// window at `partner`: in the new frame they no longer meet as the seam
    /// they met as (the facing edge left, or too little of it is shared).
    static func resizeBreaks(old: NSRect, new: NSRect, partner: NSRect) -> Bool {
        guard shrinks(from: old, to: new), let was = LinkSeam.between(old, partner) else { return false }
        guard let now = LinkSeam.between(new, partner) else { return true }
        return now.vertical != was.vertical
    }

    /// A live resize to `proposed` that a dock holds: the size nearest the
    /// pointer that keeps every dock, the docks in the way to show red. Cells
    /// step back toward the size the resize started from, which always fits.
    func dockHeldResize(_ w: CanvasWindowView, anchor: NSRect, proposed: NSRect,
                        fromLeft: Bool, fromTop: Bool) -> (frame: NSRect, held: [TerminalLink]) {
        let held = docksHoldingSize(of: w, from: anchor, to: proposed)
        guard !held.isEmpty else { return (proposed, []) }
        let a = CanvasGrid.slot(nearest: anchor), s = CanvasGrid.slot(nearest: proposed)
        let cols = s.cols < a.cols ? Array(s.cols...a.cols) : [s.cols]
        let rows = s.rows < a.rows ? Array(s.rows...a.rows) : [s.rows]
        var best: (frame: NSRect, cells: Int)?
        for c in cols {
            for r in rows {
                var slot = a
                slot.cols = c
                slot.rows = r
                if fromLeft { slot.col = a.col + a.cols - c }
                if fromTop { slot.row = a.row + a.rows - r }
                let f = CanvasGrid.frame(slot)
                guard docksHoldingSize(of: w, from: anchor, to: f).isEmpty else { continue }
                if best == nil || c + r < best!.cells { best = (f, c + r) }
            }
        }
        return (best?.frame ?? anchor, held)
    }

    /// The person or an agent tried to shrink past a dock: the dock says so.
    /// An agent's resize is always a new attempt. The mouse sends one on every
    /// move, so only a dock that just started holding flashes again; one held
    /// all along plays its flash once, and letting go then pushing again
    /// starts it over.
    func showDocksHolding(_ held: [TerminalLink], fromPointer: Bool = false) {
        let keys = Set(held.map(Self.holdKey))
        defer { if fromPointer { pointerHeldDocks = keys } }
        let fresh = fromPointer ? held.filter { !pointerHeldDocks.contains(Self.holdKey($0)) } : held
        guard !fresh.isEmpty else { return }
        linkLayer.flashHolding(fresh)
    }

    /// The pointer's resize is over: its next push is a new attempt.
    func endPointerHold() { pointerHeldDocks = [] }

    private static func holdKey(_ link: TerminalLink) -> String {
        link.a < link.b ? link.a + "|" + link.b : link.b + "|" + link.a
    }

    /// IPC `resize` (0.4.328): a window's size in grid cells, the edge
    /// opposite `from` staying put. A dock that would come apart refuses it
    /// and names the windows in the way.
    func handleResizeControl(_ request: [String: Any], window w: CanvasWindowView) -> [String: Any] {
        guard !w.isLocked else { return ["ok": false, "error": "the window is locked; wake it first"] }
        let a = CanvasGrid.slot(nearest: w.frame)
        var s = a
        if let c = request["cols"] as? Int { s.cols = c }
        if let r = request["rows"] as? Int { s.rows = r }
        guard (1...12).contains(s.cols), (1...12).contains(s.rows) else {
            return ["ok": false, "error": "cols and rows are whole cells, 1 to 12"]
        }
        let from = (request["from"] as? String)?.lowercased() ?? ""
        if from.contains("left") { s.col = a.col + a.cols - s.cols }
        if from.contains("top") || from.contains("above") { s.row = a.row + a.rows - s.rows }
        let f = CanvasGrid.frame(s)
        let held = docksHoldingSize(of: w, from: w.frame, to: f)
        if !held.isEmpty {
            showDocksHolding(held)
            let ids = held.compactMap { $0.other(than: w.id) }
            return ["ok": false, "heldBy": ids,
                    "error": "docked to \(ids.joined(separator: ", ")): this size would undock them; undock first (qeepl_undock), or keep at least the cells shared with them"]
        }
        beginLayoutStep()
        setGridFrame(w, f)
        settleResize(w)
        endLayoutStep()
        windowMetadataChanged()
        scheduleLinkValidation()
        Log.info("window", "agent resized \(w.id.prefix(8)) to \(s.cols)x\(s.rows)")
        return ["ok": true, "id": w.id, "cols": s.cols, "rows": s.rows,
                "frame": ["x": Double(f.minX), "y": Double(f.minY), "w": Double(f.width), "h": Double(f.height)]]
    }
}

extension LinkLayerView {
    /// The dock's own blue turned coral: the same brightness and saturation,
    /// only the hue moves (0.4.331). The system red #FF453A shouted, a
    /// darkened one (0.4.328) was lost on the dark canvas.
    static var holdRed: NSColor { Palette.refusal }
    static let holdRedTime: CFTimeInterval = 0.7
    static let holdBackTime: CFTimeInterval = 0.2

    /// The whole dock that holds a window's size goes coral, band, both rails
    /// and knob, as strong as its blue; the knob gives a short pulse and its
    /// icon shakes. The colour stays a moment and fades back to the dock's
    /// own. A new attempt starts it over.
    func flashHolding(_ held: [TerminalLink]) {
        let total = Self.holdRedTime + Self.holdBackTime
        let hold = NSNumber(value: Self.holdRedTime / total)
        func back(_ layer: CALayer, _ keyPath: String, red: CGColor, to base: CGColor?) {
            let a = CAKeyframeAnimation(keyPath: keyPath)
            a.values = [red, red, base ?? red]
            a.keyTimes = [0, hold, 1]
            a.duration = total
            a.timingFunctions = [CAMediaTimingFunction(name: .linear), CAMediaTimingFunction(name: .easeInEaseOut)]
            layer.add(a, forKey: "hold")
        }
        for link in held {
            guard let knob = knobLayer(of: link), let seam = seamGroup(of: link) else { continue }
            for part in seam.sublayers ?? [] {
                switch part.name {
                case "fill":
                    back(part, "backgroundColor", red: Self.holdRed.withAlphaComponent(Self.bandAlpha).cgColor, to: part.backgroundColor)
                case "rail1", "rail2":
                    if let rail = part as? CAShapeLayer {
                        back(rail, "strokeColor", red: Self.holdRed.cgColor, to: rail.strokeColor)
                    }
                default: break
                }
            }
            back(knob, "backgroundColor", red: Self.holdRed.cgColor, to: knob.backgroundColor)
            let pulse = CAKeyframeAnimation(keyPath: "transform.scale")
            pulse.values = [0, 0.2, 0]
            pulse.keyTimes = [0, 0.35, 1]
            pulse.duration = 0.28
            pulse.timingFunctions = [CAMediaTimingFunction(name: .easeOut), CAMediaTimingFunction(name: .easeInEaseOut)]
            pulse.isAdditive = true
            knob.add(pulse, forKey: "holdPulse")
            let icon = knob.sublayers?.first { ($0.name == "link" || $0.name == "moon") && !$0.isHidden } ?? knob
            let shake = CAKeyframeAnimation(keyPath: "transform.translation.x")
            shake.values = [0, -4, 4, -4, 4, -3, 3, -1.5, 0]
            shake.duration = 0.4
            shake.isAdditive = true
            icon.add(shake, forKey: "holdShake")
        }
    }
}
