import AppKit

/// FigJam-style minimap in the bottom-right corner: every window as a small
/// block plus the current viewport. It appears while the camera moves and
/// fades out shortly after, so a stray pan or zoom never loses the user.
/// Clicking a spot flies the camera there.
final class MinimapView: NSView, CursorProviding {
    struct Snapshot {
        var windows: [(frame: CGRect, kind: PaneKind, active: Bool, state: AgentState, locked: Bool, linked: Bool, mirror: Bool)]
        var viewport: CGRect
        /// Middle of each link's seam, world coordinates.
        var seams: [CGPoint]
        /// Seams (same order) where a window of the pair sleeps: a moon, not
        /// the link knob.
        var seamAsleep: [Bool] = []
    }

    var snapshotProvider: (() -> Snapshot)?
    var onTap: ((CGPoint) -> Void)?
    private(set) var hovered = false
    private var hoverTracking: NSTrackingArea?

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let hoverTracking { removeTrackingArea(hoverTracking) }
        let tracking = NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect], owner: self)
        addTrackingArea(tracking)
        hoverTracking = tracking
    }

    func cursor(atWindowPoint point: NSPoint) -> NSCursor? { .pointingHand }

    override func resetCursorRects() {
        super.resetCursorRects()
        addCursorRect(bounds, cursor: .pointingHand)
    }

    override func mouseEntered(with event: NSEvent) {
        setHover(true)
        bump()
        NSCursor.pointingHand.set()
    }

    override func mouseExited(with event: NSEvent) {
        setHover(false)
        bump()
    }

    /// The minimap under the pointer: the panel (frame, fill, border,
    /// corners) stays exactly where it is, only the map inside it comes a
    /// little closer from its middle, clipped by the rounded panel, the way a
    /// picture tile does (`PictureTileView.hoverScale`). The layer animates on
    /// its own, so the map is not drawn again for it.
    static let hoverScale: CGFloat = 1.06

    func setHover(_ hovered: Bool) {
        guard hovered != self.hovered else { return }
        self.hovered = hovered
        guard let layer = map.layer else { return }
        let transform = hovered ? Self.centeredScale(Self.hoverScale, of: layer) : CATransform3DIdentity
        let animation = CABasicAnimation(keyPath: "transform")
        animation.fromValue = layer.presentation()?.transform ?? layer.transform
        animation.toValue = transform
        animation.duration = 0.15
        animation.timingFunction = CAMediaTimingFunction(controlPoints: 0.2, 0.85, 0.25, 1)
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        layer.transform = transform
        CATransaction.commit()
        layer.add(animation, forKey: "hover")
    }

    /// A scale about the layer's middle, whatever its anchor point: AppKit
    /// gives a view's layer the anchor in its corner.
    static func centeredScale(_ scale: CGFloat, of layer: CALayer) -> CATransform3D {
        let size = layer.bounds.size
        let dx = (0.5 - layer.anchorPoint.x) * size.width
        let dy = (0.5 - layer.anchorPoint.y) * size.height
        var t = CATransform3DMakeScale(scale, scale, 1)
        t.m41 = (1 - scale) * dx
        t.m42 = (1 - scale) * dy
        return t
    }

    /// The map's own view, under the panel's border.
    let map = MinimapCanvasView()

    /// Everything that asks the minimap to redraw (camera, agent states,
    /// window moves) means the map. The value set, not the getter: a
    /// layer-backed view hands the request to its layer and reads false
    /// right after, so the map never redrew after its first picture (0.4.327).
    override var needsDisplay: Bool {
        willSet { if newValue { map.needsDisplay = true } }
    }

    // World coordinates are y-down (WorldView is flipped); match them so the
    // map never mirrors vertically.
    override var isFlipped: Bool { true }

    private var hideTimer: Timer?
    private(set) var worldToMap = CGAffineTransform.identity
    private var hasTransform = false
    private var themeObserver: NSObjectProtocol?

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        layer?.backgroundColor = Theme.hudBackground.cgColor
        layer?.cornerRadius = 10
        layer?.cornerCurve = .continuous
        layer?.borderWidth = 1
        layer?.borderColor = Theme.hudBorder.cgColor
        // The border is drawn over the sublayers; the corners clip the map
        // when it grows under the pointer.
        layer?.masksToBounds = true
        map.wantsLayer = true   // its own layer from the start, for the hover
        map.frame = bounds
        map.autoresizingMask = [.width, .height]
        map.owner = self
        addSubview(map)
        alphaValue = 0
        // The map's working and docked colors follow the color theme: draw it again when the theme changes.
        themeObserver = NotificationCenter.default.addObserver(forName: .qeeplColorThemeChanged, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.needsDisplay = true }
        }
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    deinit { if let themeObserver { NotificationCenter.default.removeObserver(themeObserver) } }

    /// When the camera last had the map drawn again.
    private(set) var bumpedAt: Date?

    /// Camera moved: refresh and reveal, then fade after a short hold.
    /// Called every frame of a pan/fly (~120 Hz): reuse the hide timer by
    /// pushing its fireDate and skip the reveal animation when already shown,
    /// instead of allocating a fresh Timer and animation group per frame.
    /// The map repaints with every frame of the camera: AppKit draws a view
    /// once per display refresh however often it is asked, and the map is a
    /// few dozen rectangles. Until 0.4.364 it repainted at 30 Hz and the
    /// viewport went in jerks during a pan.
    func bump() {
        guard !isHidden else { return }   // View > Show Minimap off (0.4.213)
        bumpedAt = Date()
        needsDisplay = true
        if alphaValue < 1 {
            NSAnimationContext.runAnimationGroup { ctx in
                ctx.duration = 0.12
                animator().alphaValue = 1
            }
        }
        if let hideTimer, hideTimer.isValid {
            hideTimer.fireDate = Date().addingTimeInterval(1.4)
            return
        }
        hideTimer = Timer.scheduledTimer(withTimeInterval: 1.4, repeats: false) { [weak self] _ in
            guard let self else { return }
            if self.hovered { return }
            NSAnimationContext.runAnimationGroup { ctx in
                ctx.duration = 0.4
                self.animator().alphaValue = 0
            }
        }
    }

    /// Something the map shows changed without the camera moving: the window
    /// in focus, a window moved, opened, closed, locked, docked or an agent's
    /// state. Repainted only while the map is on screen; hidden, it is drawn
    /// fresh when it comes back. Until 0.4.364 only the camera and agents
    /// repainted it, so a click on another window showed on the map only
    /// with the next pan.
    func contentChanged() {
        guard !isHidden, alphaValue > 0 else { return }
        needsDisplay = true
    }

    fileprivate func drawMap(in area: NSRect) {
        guard let snap = snapshotProvider?() else { return }
        // Fit the union of every window plus the viewport into the panel,
        // preserving aspect, so "where am I relative to my windows" is always
        // answerable at a glance.
        var world = snap.viewport
        for w in snap.windows { world = world.union(w.frame) }
        world = world.insetBy(dx: -world.width * 0.06, dy: -world.height * 0.06)
        guard world.width > 1, world.height > 1 else { return }

        let inset = area.insetBy(dx: 8, dy: 8)
        let scale = min(inset.width / world.width, inset.height / world.height)
        let offset = CGPoint(x: inset.midX - world.midX * scale,
                             y: inset.midY - world.midY * scale)
        worldToMap = CGAffineTransform(translationX: offset.x, y: offset.y)
            .scaledBy(x: scale, y: scale)
        hasTransform = true

        for w in snap.windows {
            let r = w.frame.applying(worldToMap)
            let path = NSBezierPath(roundedRect: r, xRadius: 1.5, yRadius: 1.5)
            if w.locked {
                // A sleeping window of a dock is hatched in the link blue
                // the hatching says asleep, the blue
                // says docked. White it passed for a pair at work.
                drawLockedWindow(path, in: r, docked: w.linked)
                continue
            }
            // Linked terminals (option 04 "gap", 0.4.72): link blue with a
            // light edge, green while that one works; a dot on the seam says
            // "two docked terminals", not one tall window.
            // Notes are a dashed outline, not a filled block (option 04
            // "Dashed"): filled they passed for more terminals at a glance.
            // A docked note stays a dashed outline, in the link blue (0.4.135):
            // filled blue it passed for a docked terminal.
            if w.kind == .note {
                drawNoteOutline(in: r, active: w.active, linked: w.linked,
                                waiting: w.state == .asking || w.state == .done)
                continue
            }
            if w.linked {
                // The fill says whether it works, the frame that it is docked
                // (0.4.140): two docked terminals at work were two green blocks,
                // their docking lost under the green.
                // A finished one is red like any finished terminal, its edge
                // still says docked: most terminals sit docked to a note.
                let working = Self.isWorking(w.state)
                let fill = working ? Self.working
                    : w.state == .done ? Palette.minimapDone : Self.linkBlue.withAlphaComponent(0.8)
                fill.setFill()
                path.fill()
                let edge = NSBezierPath(roundedRect: r.insetBy(dx: 0.8, dy: 0.8), xRadius: 1.2, yRadius: 1.2)
                (working ? Self.linkBlue : Self.linkEdge).setStroke()
                edge.lineWidth = working ? 1.6 : 0.65
                edge.stroke()
            } else {
                fillColor(for: w.kind, state: w.state).setFill()
                path.fill()
            }
            // The active window keeps its fill and gets a white edge
            // (0.4.347): a lighter grey block read as one more kind of window.
            if w.active { Self.drawActiveEdge(in: r) }
        }

        // The same knob as on the canvas seam: a blue disc with the link
        // icon, so docked windows read as docked (0.4.118; a dot was barely seen).
        for (i, seam) in snap.seams.enumerated() {
            if i < snap.seamAsleep.count, snap.seamAsleep[i] {
                Self.drawSleepKnob(at: seam.applying(worldToMap))
            } else {
                Self.drawLinkKnob(at: seam.applying(worldToMap), diameter: 13)
            }
        }

        let vp = snap.viewport.applying(worldToMap)
        let vpPath = NSBezierPath(roundedRect: vp, xRadius: 2, yRadius: 2)
        Palette.gray(1.0, alpha: 0.06).setFill()
        vpPath.fill()
        Palette.gray(1.0, alpha: 0.85).setStroke()
        vpPath.lineWidth = 1.5
        vpPath.stroke()
    }

    /// The edge of the window in focus: inside its block, so it never
    /// covers a neighbour, and thinner than the camera's frame.
    static let activeEdge = Palette.gray(1, alpha: 0.95)

    private static func drawActiveEdge(in rect: NSRect) {
        let r = rect.insetBy(dx: 0.6, dy: 0.6)
        guard r.width > 0, r.height > 0 else { return }
        let edge = NSBezierPath(roundedRect: r, xRadius: 1.2, yRadius: 1.2)
        activeEdge.setStroke()
        edge.lineWidth = 1.2
        edge.stroke()
    }

    /// Option 04 "Dashed": the note keeps the window's shape, outlined by
    /// a dashed line with no fill, so it never passes for a terminal.
    /// A note of the other Mac looks like this Mac's own (0.4.347: the
    /// amber said nothing worth the colour).
    /// A note that waits for the person (a poll nobody answered) is a red
    /// dash-dot line: the red of the windows that wait,
    /// not the blue of a docked note, so it reads as "your turn".
    static let waitingNoteRed = Palette.minimapWaiting

    private func drawNoteOutline(in rect: NSRect, active: Bool, linked: Bool = false, waiting: Bool = false) {
        let r = rect.insetBy(dx: 0.5, dy: 0.5)
        guard r.width > 0, r.height > 0 else { return }
        let outline = NSBezierPath(roundedRect: r, xRadius: 1.5, yRadius: 1.5)
        // In focus: the same white edge as a terminal's, whole, in place
        // of the dashes; a note that waits keeps its red.
        if active, !waiting {
            Self.drawActiveEdge(in: rect)
            return
        }
        if waiting {
            Self.waitingNoteRed.setStroke()
            outline.lineWidth = 1.4
            outline.setLineDash([4, 1.6, 1, 1.6], count: 4, phase: 0)
            outline.stroke()
            return
        }
        (linked ? Self.linkBlue.withAlphaComponent(0.85) : Palette.gray(0.85, alpha: 0.45)).setStroke()
        outline.lineWidth = linked ? 1.25 : 1
        outline.setLineDash([2, 1.8], count: 2, phase: 0)
        outline.stroke()
    }

    private func drawLockedWindow(_ outline: NSBezierPath, in rect: NSRect, docked: Bool = false) {
        // Approved option 1: transparent interior, 45-degree lines spaced
        // 5 points apart, and a quiet contour. Anchor the pattern to the HUD
        // so adjacent windows share its phase; canvas zoom never scales it.
        NSGraphicsContext.saveGraphicsState()
        outline.addClip()
        let lines = NSBezierPath()
        let period: CGFloat = 5 * sqrt(2)
        var intercept = floor((rect.minX + rect.minY) / period) * period
        while intercept <= rect.maxX + rect.maxY {
            lines.move(to: NSPoint(x: intercept - rect.minY, y: rect.minY))
            lines.line(to: NSPoint(x: intercept - rect.maxY, y: rect.maxY))
            intercept += period
        }
        (docked ? Self.linkBlue.withAlphaComponent(0.85) : Palette.gray(1, alpha: 0.26)).setStroke()
        lines.lineWidth = docked ? 0.6 : 0.5
        lines.stroke()
        NSGraphicsContext.restoreGraphicsState()
        (docked ? Self.linkBlue.withAlphaComponent(0.45) : Palette.gray(1, alpha: 0.15)).setStroke()
        outline.lineWidth = 0.6
        outline.stroke()
    }

    /// The seam of a pair with a sleeper: a small light moon on a dark disc
    /// the moon of the canvas knob. Lucide's moon
    /// (`M12 3a6 6 0 0 0 9 9 9 9 0 1 1-9-9Z`) is the disc of radius 9 at
    /// (12, 12) without the disc through (12, 3) and (21, 12); the view is
    /// flipped like the icon's own units, so the bite sits top right.
    static func drawSleepKnob(at c: NSPoint) {
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }
        Palette.neutral(0x141416).setFill()
        NSBezierPath(ovalIn: NSRect(x: c.x - 4.6, y: c.y - 4.6, width: 9.2, height: 9.2)).fill()
        let size: CGFloat = 7.4, k = size / 24
        func p(_ x: CGFloat, _ y: CGFloat) -> CGPoint { CGPoint(x: c.x - size / 2 + x * k, y: c.y - size / 2 + y * k) }
        let biteR = 4.5 * 2.0.squareRoot() * k, bite = p(16.5, 7.5)
        ctx.saveGState()
        ctx.addRect(CGRect(x: c.x - size, y: c.y - size, width: size * 2, height: size * 2))
        ctx.addEllipse(in: CGRect(x: bite.x - biteR, y: bite.y - biteR, width: biteR * 2, height: biteR * 2))
        ctx.clip(using: .evenOdd)
        ctx.setFillColor(LinkLayerView.moonBlue.cgColor)
        let o = p(12, 12), r = 9 * k
        ctx.fillEllipse(in: CGRect(x: o.x - r, y: o.y - r, width: r * 2, height: r * 2))
        ctx.restoreGState()
    }

    /// Lucide's link-2 in a blue disc, as `LinkLayerView.makeKnob` draws it.
    static func drawLinkKnob(at c: NSPoint, diameter d: CGFloat) {
        let disc = NSRect(x: c.x - d / 2, y: c.y - d / 2, width: d, height: d)
        Palette.mix(Palette.secondary, over: Palette.shade, 0.25).setFill()
        NSBezierPath(ovalIn: disc.insetBy(dx: -1, dy: -1)).fill()
        LinkLayerView.blue.setFill()
        NSBezierPath(ovalIn: disc).fill()
        // The 24-unit icon scaled into the disc (18 of 34 on the canvas).
        let size = d * 18 / 34
        let k = size / 24
        func p(_ x: CGFloat, _ y: CGFloat) -> NSPoint { NSPoint(x: c.x - size / 2 + x * k, y: c.y - size / 2 + y * k) }
        let icon = NSBezierPath()
        icon.move(to: p(9, 17)); icon.line(to: p(7, 17))
        icon.appendArc(withCenter: p(7, 12), radius: 5 * k, startAngle: 90, endAngle: 270, clockwise: false)
        icon.line(to: p(9, 7))
        icon.move(to: p(15, 7)); icon.line(to: p(17, 7))
        icon.appendArc(withCenter: p(17, 12), radius: 5 * k, startAngle: -90, endAngle: 90, clockwise: false)
        icon.line(to: p(15, 17))
        icon.move(to: p(8, 12)); icon.line(to: p(16, 12))
        icon.lineWidth = max(1, 2.2 * k)
        icon.lineCapStyle = .round
        icon.lineJoinStyle = .round
        Palette.onAccent.setStroke()
        icon.stroke()
    }

    /// A working agent is the theme's primary, the color of its working
    /// title (0.4.390); docked is the theme's secondary. Both follow a change
    /// of theme (the observer in `init` draws the map again).
    static var working: NSColor { Palette.primary(light: false) }
    static var linkBlue: NSColor { Palette.secondary(light: false) }
    static var linkEdge: NSColor { Palette.secondarySoft(light: false).withAlphaComponent(0.68) }

    private static func isWorking(_ state: AgentState) -> Bool {
        switch state {
        case .working, .asking: return true
        default: return false
        }
    }

    private func fillColor(for kind: PaneKind, state: AgentState) -> NSColor {
        switch state {
        case .working, .asking: return Self.working
        case .done: return Palette.minimapDone
        default: break
        }
        // A terminal of the other Mac is grey like this Mac's own (0.4.347):
        // its amber block never told the person anything they needed.
        switch kind {
        case .terminal, .remote: return Palette.gray(1.0, alpha: 0.16)
        case .note: return Palette.gray(0.85, alpha: 0.45)
        }
    }

    override func mouseDown(with event: NSEvent) {}
    override func mouseUp(with event: NSEvent) {
        guard alphaValue > 0.5 else { return }
        let p = convert(event.locationInWindow, from: nil)
        guard bounds.contains(p) else { return }
        guard hasTransform else { return }
        // The map under the pointer is drawn a little closer (hover): the
        // click is read on the map as drawn, not on the panel (26.12: it
        // landed off by up to 6% of the panel from the middle).
        let layer = map.layer
        let scale = layer?.presentation()?.transform.m11 ?? layer?.transform.m11 ?? 1
        let onMap = Self.unzoomed(CGPoint(x: p.x - map.frame.minX, y: p.y - map.frame.minY), in: map.bounds.size, scale: scale)
        onTap?(onMap.applying(worldToMap.inverted()))
    }

    /// A point of the panel on the map scaled by `scale` about its middle.
    static func unzoomed(_ p: CGPoint, in size: CGSize, scale: CGFloat) -> CGPoint {
        guard scale > 0.01, scale.isFinite else { return p }
        let mid = CGPoint(x: size.width / 2, y: size.height / 2)
        return CGPoint(x: mid.x + (p.x - mid.x) / scale, y: mid.y + (p.y - mid.y) / scale)
    }
}

/// The map drawn by `MinimapView`: its own layer, so the hover can scale it
/// inside the panel. Clicks and the cursor belong to the panel.
final class MinimapCanvasView: NSView {
    fileprivate weak var owner: MinimapView?
    override var isFlipped: Bool { true }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
    private(set) var drawCount = 0
    override func draw(_ dirtyRect: NSRect) {
        drawCount += 1
        owner?.drawMap(in: bounds)
    }

    override func setFrameSize(_ newSize: NSSize) {
        super.setFrameSize(newSize)
        // The scale about the middle depends on the size.
        guard owner?.hovered == true, let layer else { return }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        layer.transform = MinimapView.centeredScale(MinimapView.hoverScale, of: layer)
        CATransaction.commit()
    }
}
