import AppKit

/// Two Claude terminals docked side by side and linked (0.4.64, on demand
/// since 0.4.66): each agent may read its partner's conversation and hand
/// it a prompt (`qeeplctl partner`), but only when its user asks. A sync
/// UserPromptSubmit hook (`qeeplctl link-context`) tells a linked Claude
/// that it has a partner and how to reach it. Linking is a click on the
/// knob over the seam between two neighbouring Claude terminals; the same
/// knob unlinks, and moving the windows apart breaks the link.
/// A terminal of the other Mac docked to one here (0.4.130): that Mac
/// keeps its Claude's state here and takes prompts through `say`.
struct CrossPartner {
    let peer: String
    var title: String
    let mac: String
    let connection: ObjectIdentifier
    var state = "idle"
    var turns = 0
    var hooked = true
    var conversation = ""
    let say: (_ text: String, _ from: String) -> Void
}

struct TerminalLink: Equatable {
    var a: String
    var b: String

    func other(than id: String) -> String? { id == a ? b : (id == b ? a : nil) }
    func has(_ id: String) -> Bool { id == a || id == b }
    static func == (l: TerminalLink, r: TerminalLink) -> Bool { Set([l.a, l.b]) == Set([r.a, r.b]) }
}

/// Where two windows meet: the gap between them and which side is which.
struct LinkSeam {
    /// The gap rect (may be zero-wide when the grid gap is 0).
    var gap: NSRect
    /// Side by side (gap is vertical) or stacked (gap is horizontal).
    var vertical: Bool
    var knob: NSPoint { NSPoint(x: gap.midX, y: gap.midY) }

    /// Neighbours sharing at least `minOverlap` of edge, at most `maxGap` apart.
    static func between(_ a: NSRect, _ b: NSRect) -> LinkSeam? {
        let maxGap: CGFloat = 24, minOverlap: CGFloat = 120
        let (l, r) = a.minX <= b.minX ? (a, b) : (b, a)
        let dx = r.minX - l.maxX
        let y0 = max(l.minY, r.minY), y1 = min(l.maxY, r.maxY)
        if dx >= 0, dx <= maxGap, y1 - y0 >= minOverlap {
            return LinkSeam(gap: NSRect(x: l.maxX, y: y0, width: dx, height: y1 - y0), vertical: true)
        }
        let (t, u) = a.minY <= b.minY ? (a, b) : (b, a)
        let dy = u.minY - t.maxY
        let x0 = max(t.minX, u.minX), x1 = min(t.maxX, u.maxX)
        if dy >= 0, dy <= maxGap, x1 - x0 >= minOverlap {
            return LinkSeam(gap: NSRect(x: x0, y: t.maxY, width: x1 - x0, height: dy), vertical: false)
        }
        return nil
    }
}

/// The overlay above the windows that draws linked seams ("two edges": a
/// blue rail inside each window's facing edge, a soft fill across the gap,
/// a link-2 knob in the middle) and the faint knob of a seam you could link.
/// Transparent to the mouse except over a knob.
final class LinkLayerView: NSView, CursorProviding {
    override var isFlipped: Bool { true }
    weak var controller: CanvasViewController?

    static let knobSize: CGFloat = 34
    /// The dock's colour is the theme's secondary accent: computed, so a new theme reaches every seam.
    static var blue: NSColor { Palette.secondary }
    /// How strongly the band between the rails takes the dock's colour.
    static let bandAlpha: CGFloat = 0.22
    static var hoverBlue: NSColor { Palette.secondarySoft }

    private var drawn: [String: CALayer] = [:]
    private var candidate: (a: String, b: String, seam: LinkSeam)?
    private var candidateLayer: CALayer?

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        addTrackingArea(NSTrackingArea(rect: .zero,
            options: [.mouseMoved, .mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect], owner: self))
        NotificationCenter.default.addObserver(self, selector: #selector(colorThemeChanged),
                                               name: .qeeplColorThemeChanged, object: nil)
    }

    /// The seams keep their colours in layers: a new theme repaints them and drops the offered knob.
    @objc private func colorThemeChanged() {
        candidateLayer?.removeFromSuperlayer()
        candidateLayer = nil
        candidate = nil
        if let old = hovered { setHighlighted(old, false) }
        hovered = nil
        refresh()
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    // MARK: Mouse

    private func knobRect(_ p: NSPoint) -> NSRect {
        let s = (Self.knobSize + 8) * (controller?.knobScale ?? 1)
        return NSRect(x: p.x - s / 2, y: p.y - s / 2, width: s, height: s)
    }

    override func hitTest(_ point: NSPoint) -> NSView? {
        let p = convert(point, from: superview)
        guard controller != nil else { return nil }
        if knobs().contains(where: { knobRect($0.knob).contains(p) }) { return self }
        if let candidate, knobRect(candidate.seam.knob).contains(p) { return self }
        if dragFrom != nil { return self }
        if let port, portRect(port.point).contains(p) { return self }
        if endDrag != nil || routeEnd(at: p) != nil { return self }
        if let cut, knobRect(cut.layer.position).contains(p) { return self }
        if routeLine(at: p) != nil { return self }
        return nil
    }

    /// Every seam's knob takes a click and undocks, a pair asleep on both
    /// sides too (from 0.4.175 to 0.4.210 such a pair could
    /// not be undocked at all). Docking a sleeping window is what is not
    /// offered (`linkCandidate`).
    private func knobs() -> [(link: TerminalLink, knob: NSPoint)] {
        guard let controller else { return [] }
        return controller.allLinks.compactMap { link in
            guard let k = controller.linkKnob(of: link) else { return nil }
            return (link, k)
        }
    }

    override func mouseMoved(with event: NSEvent) {
        guard let controller else { return }
        let p = convert(event.locationInWindow, from: nil)
        defer {
            updateHover(at: p)
            updateEndHover(at: p)
            // The hand over a knob on every move: the windows under the link
            // layer set their own cursor and beat its cursor rects (0.4.148).
            if let c = cursor(atWindowPoint: event.locationInWindow) { c.set() }
        }
        updatePort(at: p)
        let found = controller.linkCandidate(near: p)
        if found?.a == candidate?.a, found?.b == candidate?.b {
            if let found, let layer = candidateLayer { place(layer, seam: found.seam) }
            return
        }
        defer { window?.invalidateCursorRects(for: self) }
        candidate = found
        candidateLayer?.removeFromSuperlayer()
        candidateLayer = nil
        if let found {
            let knob = Self.makeKnob(fill: Self.blue.withAlphaComponent(0.55), icon: Palette.shade)
            // Zoomed far out (a 13-inch screen, 0.4.155): the knob keeps a size
            // a pointer can hit.
            let scale = controller.knobScale
            if scale > 1 { knob.setAffineTransform(CGAffineTransform(scaleX: scale, y: scale)) }
            place(knob, seam: found.seam)
            layer?.addSublayer(knob)
            knob.zPosition = 11
            candidateLayer = knob
        }
    }

    override func mouseDown(with event: NSEvent) {
        guard let controller else { return }
        let p = convert(event.locationInWindow, from: nil)
        if let link = knobs().first(where: { knobRect($0.knob).contains(p) })?.link {
            controller.undock(link)
        } else if let cut, knobRect(cut.layer.position).contains(p) {
            let link = cut.link
            hideCut()
            Log.info("link", "line removed with its cross")
            controller.undock(link)
            return
        } else if let end = routeEnd(at: p) {
            beginEndDrag(end, at: p)
            return
        } else if let link = routeLine(at: p) {
            showCut(for: link, at: p)
            return
        } else if let port, portRect(port.point).contains(p) {
            beginLine(from: port)
            return
        } else if let c = candidate, knobRect(c.seam.knob).contains(p) {
            candidate = nil
            candidateLayer?.removeFromSuperlayer()
            candidateLayer = nil
            controller.dock(c.a, c.b)
        }
        hovered = nil
        updateHover(at: p)
    }

    private func overKnob(_ p: NSPoint) -> Bool {
        guard controller != nil else { return false }
        if let c = candidate, knobRect(c.seam.knob).contains(p) { return true }
        if dragFrom != nil { return true }
        if let port, portRect(port.point).contains(p) { return true }
        return knobs().contains { knobRect($0.knob).contains(p) }
    }

    /// The canvas asks the view under the pointer for its cursor before the
    /// resize edges (`canvasCursor`). Without an answer here the knob, which
    /// sits right on two windows' edges, showed the resize arrows (06.12).
    func cursor(atWindowPoint point: NSPoint) -> NSCursor? {
        let p = convert(point, from: nil)
        if endDrag != nil { return .closedHand }
        if overKnob(p) { return .pointingHand }
        if let cut, knobRect(cut.layer.position).contains(p) { return .pointingHand }
        if routeEnd(at: p) != nil { return .openHand }
        return routeLine(at: p) != nil ? .pointingHand : nil
    }

    override func resetCursorRects() {
        guard let controller else { return }
        _ = controller
        for k in knobs() { addCursorRect(knobRect(k.knob), cursor: .pointingHand) }
        if let candidate { addCursorRect(knobRect(candidate.seam.knob), cursor: .pointingHand) }
        if let port { addCursorRect(portRect(port.point), cursor: .pointingHand) }
        for e in routeEnds() { addCursorRect(endRect(e.point), cursor: .openHand) }
        if let cut { addCursorRect(knobRect(cut.layer.position), cursor: .pointingHand) }
    }

    // MARK: Hover

    private weak var hovered: CALayer?

    /// The knob under the pointer grows a little and lights up: the
    /// candidate goes from half to full strength, a linked knob brightens
    /// (0.4.71).
    private func updateHover(at p: NSPoint) {
        var knob: CALayer?
        if let c = candidateLayer, knobRect(c.position).contains(p) {
            knob = c
        } else {
            for g in drawn.values {
                if let k = Self.knob(of: g), knobRect(k.position).contains(p) {
                    knob = k; break
                }
            }
        }
        guard knob !== hovered else { return }
        if let old = hovered { setHighlighted(old, false) }
        hovered = knob
        if let knob {
            setHighlighted(knob, true)
            // The shown icon plays: the link's halves part and snap, the moon rocks.
            (knob.sublayers?.first { ($0.name == "link" || $0.name == "moon") && !$0.isHidden } as? LucideLayer)?.play()
        }
    }

    private func setHighlighted(_ knob: CALayer, _ on: Bool) {
        CATransaction.begin()
        CATransaction.setAnimationDuration(0.15)
        knob.transform = on ? CATransform3DMakeScale(1.15, 1.15, 1) : CATransform3DIdentity
        let asleep = (knob.value(forKey: "asleep") as? Bool) == true
        let base = knob === candidateLayer ? Self.blue.withAlphaComponent(0.55) : (asleep ? Self.sleepFill : Self.blue)
        knob.backgroundColor = (on ? (asleep ? Self.sleepHover : Self.hoverBlue) : base).cgColor
        knob.shadowOpacity = on ? 0.55 : 0.35
        CATransaction.commit()
    }

    override func mouseExited(with event: NSEvent) {
        if let old = hovered { setHighlighted(old, false) }
        hovered = nil
        if endDrag == nil { scaleEnd(hoveredEnd, 1); hoveredEnd = nil }
    }

    /// The knob drawn for a dock, whichever way round the pair is named.
    func knobLayer(of link: TerminalLink) -> CALayer? {
        seamGroup(of: link).flatMap(Self.knob(of:))
    }

    /// The layer group of a link's seam or rail. Its knob is not inside it
    /// since 0.4.486 (all knobs sit in one layer above), so reach the band
    /// and rails through this, not through the knob's superlayer.
    func seamGroup(of link: TerminalLink) -> CALayer? {
        ["s|", "r|"].lazy.compactMap { k in self.drawn[k + link.a + "|" + link.b] ?? self.drawn[k + link.b + "|" + link.a] }.first
    }

    // MARK: Drawing

    /// Rebuilds every linked seam; cheap (a few layers per link).
    func refresh() {
        guard let controller, let root = layer else { return }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        var keep: Set<String> = []
        for link in controller.allLinks {
            // Mid-regap two facing windows show one shape that is the seam
            // at one end and the line at the other (0.4.487).
            if let morph = controller.regapMorph,
               let wa = controller.canvasWindows.first(where: { $0.id == link.a }),
               let wb = controller.canvasWindows.first(where: { $0.id == link.b }),
               let face = Self.facing(wa.frame, wb.frame) {
                let key = "m|" + link.a + "|" + link.b
                keep.insert(key)
                let group = drawn[key] ?? {
                    let g = Self.makeMorph()
                    root.addSublayer(g)
                    liftKnob(of: g)
                    drawn[key] = g
                    return g
                }()
                layoutMorph(group, gap: face.gap, vertical: face.vertical, morph: morph,
                            asleep: wa.seamSleeps || wb.seamSleeps)
                continue
            }
            if let seam = controller.seam(of: link) {
                let key = "s|" + link.a + "|" + link.b
                keep.insert(key)
                let group = drawn[key] ?? {
                    let g = Self.makeSeam()
                    root.addSublayer(g)
                    liftKnob(of: g)
                    drawn[key] = g
                    return g
                }()
                layoutSeam(group, seam: seam, asleep: controller.sleepingSides(of: link, seam: seam))
            } else if DockMode.isNodes || controller.regapAnimating, let route = controller.route(of: link) {
                // Nodes (0.4.480): a line through the gaps. Default draws no
                // line: a pair apart there is over (22.12, it showed as a line).
                let key = "r|" + link.a + "|" + link.b
                keep.insert(key)
                let group = drawn[key] ?? {
                    let g = Self.makeRoute()
                    root.addSublayer(g)
                    liftKnob(of: g)
                    drawn[key] = g
                    return g
                }()
                let asleep = [link.a, link.b].contains { id in controller.canvasWindows.first { $0.id == id }?.seamSleeps == true }
                layoutRoute(group, route: route, asleep: asleep)
            }
        }
        for (key, l) in drawn where !keep.contains(key) {
            l.removeFromSuperlayer()
            Self.knob(of: l)?.removeFromSuperlayer()
            drawn[key] = nil
        }
        if let cut, !controller.allLinks.contains(cut.link) { hideCut() }
        if let c = candidate, let layer = candidateLayer {
            if let s = controller.linkCandidateSeam(c.a, c.b) { place(layer, seam: s) } else {
                layer.removeFromSuperlayer(); candidateLayer = nil; candidate = nil
            }
        }
        CATransaction.commit()
        window?.invalidateCursorRects(for: self)
    }

    // MARK: Seam ⇄ line (0.4.487)

    /// Two windows face each other across a gap (side by side or one above
    /// the other, sharing enough edge): the gap between them, its width may
    /// dip below zero while a spring overshoots.
    static func facing(_ a: NSRect, _ b: NSRect) -> (gap: NSRect, vertical: Bool)? {
        let (l, r) = a.minX <= b.minX ? (a, b) : (b, a)
        let y0 = max(l.minY, r.minY), y1 = min(l.maxY, r.maxY)
        let dx = r.minX - l.maxX
        if dx > -40, dx <= 200, y1 - y0 >= 120 {
            return (NSRect(x: l.maxX, y: y0, width: dx, height: y1 - y0), true)
        }
        let (t, u) = a.minY <= b.minY ? (a, b) : (b, a)
        let x0 = max(t.minX, u.minX), x1 = min(t.maxX, u.maxX)
        let dy = u.minY - t.maxY
        if dy > -40, dy <= 200, x1 - x0 >= 120 {
            return (NSRect(x: x0, y: t.maxY, width: x1 - x0, height: dy), false)
        }
        return nil
    }

    /// Sublayers by name: "goo", "rail1", "rail2", "end1", "end2", "knob".
    private static func makeMorph() -> CALayer {
        let g = CALayer()
        for name in ["goo", "rail1", "rail2", "end1", "end2"] {
            let l = CALayer()
            l.name = name
            if name.hasPrefix("end") { l.bounds = NSRect(x: 0, y: 0, width: 10, height: 10); l.cornerRadius = 5 }
            g.addSublayer(l)
        }
        let knob = makeKnob(fill: blue, icon: Palette.onAccent)
        knob.name = "knob"
        let moon: CALayer
        if let lucide = LucideLayer(name: "moon", size: 18, lineWidth: 2.2) {
            lucide.tint = moonBlue.cgColor
            lucide.position = CGPoint(x: Self.knobSize / 2, y: Self.knobSize / 2)
            moon = lucide
        } else {
            moon = iconLayer(moonPath(), color: moonBlue, name: "moon")
        }
        moon.name = "moon"
        moon.isHidden = true
        knob.addSublayer(moon)
        g.addSublayer(knob)
        return g
    }

    /// How much of a line the shape is (0 the seam, 1 the line) at time t:
    /// to Nodes the seam draws in first, then the parting windows stretch
    /// it; to Default the windows come close first, then it spreads.
    static func lineness(_ morph: (t: CGFloat, toNodes: Bool)) -> CGFloat {
        func smooth(_ x: CGFloat) -> CGFloat { let c = min(max(x, 0), 1); return c * c * (3 - 2 * c) }
        return morph.toNodes ? smooth(morph.t / 0.3) : 1 - smooth((morph.t - 0.55) / 0.45)
    }

    private func layoutMorph(_ g: CALayer, gap: NSRect, vertical: Bool, morph: (t: CGFloat, toNodes: Bool), asleep: Bool) {
        let f = Self.lineness(morph)
        let inset: CGFloat = 28
        // Across the gap (may be a hair below zero) and along the edges.
        let across = vertical ? gap.width : gap.height
        let along = max(0, (vertical ? gap.height : gap.width) - 2 * inset)
        // Slime: short, it is a fat drop; stretched, a thin line.
        let thick = 3 + 9 * max(0, 1 - max(across, 0) / CanvasGrid.nodeGap)
        let ext = along + (thick - along) * f
        let lo = min(vertical ? gap.minX : gap.minY, (vertical ? gap.minX : gap.minY) + across)
        let w = max(abs(across), 2)
        let mid = CGPoint(x: gap.midX, y: gap.midY)
        func rect(acrossAt a: CGFloat, width: CGFloat, along e: CGFloat) -> NSRect {
            vertical ? NSRect(x: a, y: mid.y - e / 2, width: width, height: e)
                     : NSRect(x: mid.x - e / 2, y: a, width: e, height: width)
        }
        let color = asleep ? Self.blue.withAlphaComponent(0.55) : Self.blue
        for l in (g.sublayers ?? []) + [Self.knob(of: g)].compactMap({ $0 }) {
            switch l.name {
            case "goo":
                l.frame = rect(acrossAt: lo, width: w, along: ext)
                l.cornerRadius = min(l.bounds.width, l.bounds.height) / 2 * f
                l.backgroundColor = color.withAlphaComponent(Self.bandAlpha + (1 - Self.bandAlpha) * f).cgColor
            case "rail1", "rail2":
                let at = l.name == "rail1" ? lo - 4 : lo + w + 1
                l.frame = rect(acrossAt: at, width: 3, along: ext)
                l.cornerRadius = 1.5
                l.backgroundColor = color.cgColor
                l.opacity = Float(1 - f)
            case "end1", "end2":
                let at = l.name == "end1" ? lo : lo + w
                l.position = vertical ? CGPoint(x: at, y: mid.y) : CGPoint(x: mid.x, y: at)
                l.backgroundColor = color.cgColor
                l.opacity = Float(f)
            case "knob":
                l.position = mid
                l.setValue(asleep, forKey: "asleep")
                l.sublayers?.first { $0.name == "link" }?.isHidden = asleep
                l.sublayers?.first { $0.name == "moon" }?.isHidden = !asleep
                if l !== hovered { l.backgroundColor = (asleep ? Self.sleepFill : Self.blue).cgColor }
            default: break
            }
        }
    }

    /// Every knob sits above every line (0.4.486): a link's group is one
    /// layer, and the line of a link drawn later crossed an earlier knob.
    private lazy var knobsLayer: CALayer = {
        let l = CALayer()
        l.zPosition = 10
        layer?.addSublayer(l)
        return l
    }()

    private func liftKnob(of g: CALayer) {
        guard let k = g.sublayers?.first(where: { $0.name == "knob" }) else { return }
        k.removeFromSuperlayer()
        knobsLayer.addSublayer(k)
        g.setValue(k, forKey: "knob")
    }

    static func knob(of g: CALayer) -> CALayer? {
        (g.value(forKey: "knob") as? CALayer) ?? g.sublayers?.first { $0.name == "knob" }
    }

    private func place(_ knob: CALayer, seam: LinkSeam) {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        knob.position = seam.knob
        CATransaction.commit()
    }

    /// Sublayers by name: "fill", "rail1", "rail2", "knob".
    private static func makeSeam() -> CALayer {
        let g = CALayer()
        let color = blue
        let fill = CALayer()
        fill.name = "fill"
        fill.backgroundColor = color.withAlphaComponent(bandAlpha).cgColor
        g.addSublayer(fill)
        for name in ["rail1", "rail2"] {
            // A stroked line, so a sleeping side can go dashed (0.4.175).
            let rail = CAShapeLayer()
            rail.name = name
            rail.strokeColor = color.cgColor
            rail.lineWidth = 3
            rail.lineCap = .round
            rail.fillColor = nil
            // No pulse: an endless animation makes WindowServer composite
            // every frame for as long as the link exists (0.4.67).
            g.addSublayer(rail)
        }
        let knob = makeKnob(fill: color, icon: Palette.onAccent)
        knob.name = "knob"
        let moon: CALayer
        if let lucide = LucideLayer(name: "moon", size: 18, lineWidth: 2.2) {
            lucide.tint = moonBlue.cgColor
            lucide.position = CGPoint(x: Self.knobSize / 2, y: Self.knobSize / 2)
            moon = lucide
        } else {
            moon = iconLayer(moonPath(), color: moonBlue, name: "moon")
        }
        moon.name = "moon"
        moon.isHidden = true
        knob.addSublayer(moon)
        g.addSublayer(knob)
        return g
    }

    /// A pair asleep: a moon on the knob instead
    /// of the link, the sleeping window's rail dashed, the band faint; both
    /// asleep, both rails dashed gray (the knob still undocks, 0.4.211).
    static var sleepFill: NSColor { Palette.sleepFill }
    static var sleepHover: NSColor { Palette.sleepHover }
    static var moonBlue: NSColor { Palette.moon }

    /// Lucide's moon: `M12 3a6 6 0 0 0 9 9 9 9 0 1 1-9-9Z` (24 units).
    static func moonPath() -> CGPath {
        let p = CGMutablePath()
        p.move(to: CGPoint(x: 12, y: 3))
        // The bite: the arc a radius of 6 cannot span grows to half the chord.
        p.addArc(center: CGPoint(x: 16.5, y: 7.5), radius: 4.5 * 2.0.squareRoot(), startAngle: 5 * .pi / 4, endAngle: .pi / 4, clockwise: true)
        p.addArc(center: CGPoint(x: 12, y: 12), radius: 9, startAngle: 0, endAngle: 3 * .pi / 2, clockwise: false)
        p.closeSubpath()
        return p
    }

    private func layoutSeam(_ g: CALayer, seam: LinkSeam, asleep: (first: Bool, second: Bool, both: Bool) = (false, false, false)) {
        let rail: CGFloat = 3, inset: CGFloat = 28
        let any = asleep.first || asleep.second
        for l in (g.sublayers ?? []) + [Self.knob(of: g)].compactMap({ $0 }) {
            switch l.name {
            case "fill":
                l.backgroundColor = Self.blue.withAlphaComponent(any ? 0.07 : Self.bandAlpha).cgColor
                // As long as the rails, not the whole shared edge (14.11):
                // the band reads as part of the link, not as a second frame.
                l.frame = seam.vertical
                    ? NSRect(x: seam.gap.minX, y: seam.gap.minY + inset,
                             width: seam.gap.width, height: max(0, seam.gap.height - 2 * inset))
                    : NSRect(x: seam.gap.minX + inset, y: seam.gap.minY,
                             width: max(0, seam.gap.width - 2 * inset), height: seam.gap.height)
            case "rail1":
                l.frame = seam.vertical
                    ? NSRect(x: seam.gap.minX - rail - 1, y: seam.gap.minY + inset,
                             width: rail, height: max(0, seam.gap.height - 2 * inset))
                    : NSRect(x: seam.gap.minX + inset, y: seam.gap.minY - rail - 1,
                             width: max(0, seam.gap.width - 2 * inset), height: rail)
            case "rail2":
                l.frame = seam.vertical
                    ? NSRect(x: seam.gap.maxX + 1, y: seam.gap.minY + inset,
                             width: rail, height: max(0, seam.gap.height - 2 * inset))
                    : NSRect(x: seam.gap.minX + inset, y: seam.gap.maxY + 1,
                             width: max(0, seam.gap.width - 2 * inset), height: rail)
            case "knob":
                l.position = seam.knob
                l.setValue(any, forKey: "asleep")
                l.sublayers?.first { $0.name == "link" }?.isHidden = any
                l.sublayers?.first { $0.name == "moon" }?.isHidden = !any
                if l !== hovered { l.backgroundColor = (any ? Self.sleepFill : Self.blue).cgColor }
            default: break
            }
            if l.name == "rail1" || l.name == "rail2", let shape = l as? CAShapeLayer {
                let sleeps = l.name == "rail1" ? asleep.first : asleep.second
                let line = CGMutablePath()
                let b = shape.bounds
                if seam.vertical {
                    line.move(to: CGPoint(x: b.midX, y: 1.5)); line.addLine(to: CGPoint(x: b.midX, y: max(1.5, b.height - 1.5)))
                } else {
                    line.move(to: CGPoint(x: 1.5, y: b.midY)); line.addLine(to: CGPoint(x: max(1.5, b.width - 1.5), y: b.midY))
                }
                shape.path = line
                shape.strokeColor = (sleeps ? (asleep.both ? Palette.ink.withAlphaComponent(0.25) : Self.blue.withAlphaComponent(0.55)) : Self.blue).cgColor
                shape.lineDashPattern = sleeps ? [6, 5] : nil
                shape.lineCap = sleeps ? .butt : .round
            }
        }
    }

    /// A round knob with Lucide's link-2 icon (24-unit paths, stroke 2).
    static func makeKnob(fill: NSColor, icon: NSColor) -> CALayer {
        let s = knobSize
        let knob = CALayer()
        knob.bounds = NSRect(x: 0, y: 0, width: s, height: s)
        knob.cornerRadius = s / 2
        knob.backgroundColor = fill.cgColor
        knob.shadowColor = Palette.shade.cgColor
        knob.shadowOpacity = 0.35
        knob.shadowRadius = 4
        knob.shadowOffset = .zero

        let path = CGMutablePath()
        // M9 17H7A5 5 0 0 1 7 7h2
        path.move(to: CGPoint(x: 9, y: 17)); path.addLine(to: CGPoint(x: 7, y: 17))
        path.addArc(center: CGPoint(x: 7, y: 12), radius: 5, startAngle: .pi / 2, endAngle: 3 * .pi / 2, clockwise: false)
        path.addLine(to: CGPoint(x: 9, y: 7))
        // M15 7h2a5 5 0 1 1 0 10h-2
        path.move(to: CGPoint(x: 15, y: 7)); path.addLine(to: CGPoint(x: 17, y: 7))
        path.addArc(center: CGPoint(x: 17, y: 12), radius: 5, startAngle: -.pi / 2, endAngle: .pi / 2, clockwise: false)
        path.addLine(to: CGPoint(x: 15, y: 17))
        // line 8,12 → 16,12
        path.move(to: CGPoint(x: 8, y: 12)); path.addLine(to: CGPoint(x: 16, y: 12))

        // Lucide's link-2 in parts: its halves part and snap together under
        // the pointer (0.4.276).
        if let link = LucideLayer(name: "link-2", size: 18, lineWidth: 2.2) {
            link.name = "link"
            link.tint = icon.cgColor
            link.position = CGPoint(x: s / 2, y: s / 2)
            knob.addSublayer(link)
        } else {
            knob.addSublayer(iconLayer(path, color: icon, name: "link"))
        }
        return knob
    }

    // MARK: Nodes (0.4.480)

    /// The port under the pointer: in the gap beside a window's edge, where a
    /// line to another window starts. Shown only there, one at a time.
    private var port: (id: String, point: CGPoint)?
    private var portLayer: CALayer?
    /// A line being drawn from a port to the pointer.
    private var dragFrom: (id: String, point: CGPoint)?
    private var rubber: CAShapeLayer?

    static let portSize: CGFloat = 24

    private func portRect(_ p: CGPoint) -> NSRect {
        let s = (Self.portSize + 12) * (controller?.knobScale ?? 1)
        return NSRect(x: p.x - s / 2, y: p.y - s / 2, width: s, height: s)
    }

    private func updatePort(at p: NSPoint) {
        guard dragFrom == nil else { return }
        // Over a link's knob or a line's end, those win.
        let found = knobs().contains { knobRect($0.knob).contains(p) } || routeEnd(at: p) != nil ? nil : controller?.nodePort(near: p)
        if found?.id == port?.id, let found, let layer = portLayer {
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            layer.position = found.point
            CATransaction.commit()
            port = found
            return
        }
        defer { window?.invalidateCursorRects(for: self) }
        portLayer?.removeFromSuperlayer()
        portLayer = nil
        port = found
        guard let found else { return }
        let layer = Self.makePort()
        let scale = controller?.knobScale ?? 1
        if scale > 1 { layer.setAffineTransform(CGAffineTransform(scaleX: scale, y: scale)) }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        layer.position = found.point
        self.layer?.addSublayer(layer)
        CATransaction.commit()
        layer.zPosition = 11
        portLayer = layer
    }

    private func beginLine(from port: (id: String, point: CGPoint)) {
        dragFrom = port
        let line = CAShapeLayer()
        line.strokeColor = Self.blue.cgColor
        line.fillColor = nil
        line.lineWidth = 3 * (controller?.knobScale ?? 1)
        line.lineCap = .round
        line.lineDashPattern = [8, 6]
        layer?.addSublayer(line)
        rubber = line
        portLayer?.removeFromSuperlayer()
        portLayer = nil
    }

    override func mouseDragged(with event: NSEvent) {
        guard endDrag != nil || dragFrom != nil else { return }
        followPointer()
        // At the edge of the screen the canvas comes along (0.4.486).
        controller?.edgePan(windowPoint: event.locationInWindow) { [weak self] in self?.followPointer() }
    }

    /// The line in the hand, redrawn to where the pointer is now.
    private func followPointer() {
        guard let w = window else { return }
        let p = convert(w.mouseLocationOutsideOfEventStream, from: nil)
        if endDrag != nil { dragEnd(to: p) } else { dragLine(to: p) }
    }

    private func dragLine(to p: NSPoint) {
        guard let from = dragFrom, let controller else { return }
        let target = controller.nodeTarget(at: p, from: from.id)
        let ok = target.map { controller.mayDock(from.id, $0.id) } ?? false
        showTarget(ok ? target : nil)
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        let path = CGMutablePath()
        path.move(to: from.point)
        path.addLine(to: p)
        rubber?.path = path
        // Over a window it may link to, the line goes solid.
        rubber?.lineDashPattern = ok ? nil : [8, 6]
        rubber?.strokeColor = (target != nil && !ok ? Palette.ink.withAlphaComponent(0.35) : Self.blue).cgColor
        CATransaction.commit()
        NSCursor.pointingHand.set()
    }

    override func mouseUp(with event: NSEvent) {
        controller?.stopEdgePan()
        if endDrag != nil { dropEnd(at: convert(event.locationInWindow, from: nil)); return }
        guard let from = dragFrom, let controller else { return }
        let p = convert(event.locationInWindow, from: nil)
        showTarget(nil)
        dragFrom = nil
        rubber?.removeFromSuperlayer()
        rubber = nil
        guard let target = controller.nodeTarget(at: p, from: from.id) else { return }
        if controller.allLinks.contains(TerminalLink(a: from.id, b: target.id)) {
            Toast.shared.show(L("Already linked"), kind: .info, duration: 2)
        } else if controller.mayDock(from.id, target.id) {
            controller.dock(from.id, target.id)
        } else {
            Toast.shared.show(controller.dockRefusal(from.id, target.id), kind: .error, duration: 3)
        }
        updatePort(at: p)
    }

    override func rightMouseDown(with event: NSEvent) {
        let p = convert(event.locationInWindow, from: nil)
        if let link = routeLine(at: p) { showCut(for: link, at: p) } else { super.rightMouseDown(with: event) }
    }

    // MARK: Cutting a line (0.4.486)

    /// A click on a Nodes line (either button) selects it and offers a cross
    /// beside the pointer; the cross removes the link.
    private var cut: (link: TerminalLink, layer: CALayer)?
    var cutButtonPosition: CGPoint? { cut?.layer.position }
    private var cutMonitor: Any?

    private func routeLine(at p: NSPoint) -> TerminalLink? {
        guard let controller, endDrag == nil, dragFrom == nil else { return nil }
        let reach = 6 / max(controller.scrollView.magnification, 0.05)
        // The drawn line, widened to the reach: no route is worked out again.
        for link in controller.allLinks {
            guard let g = drawn["r|" + link.a + "|" + link.b],
                  let path = (g.sublayers?.first { $0.name == "line" } as? CAShapeLayer)?.path,
                  path.boundingBoxOfPath.insetBy(dx: -reach, dy: -reach).contains(p) else { continue }
            if path.copy(strokingWithWidth: reach * 2, lineCap: .round, lineJoin: .round, miterLimit: 1).contains(p) { return link }
        }
        return nil
    }

    private func showCut(for link: TerminalLink, at p: NSPoint) {
        hideCut()
        guard let controller else { return }
        let k = controller.knobScale
        let button = Self.makeKnob(fill: Self.blue, icon: Palette.onAccent)
        button.sublayers?.first { $0.name == "link" }?.removeFromSuperlayer()
        if let x = LucideLayer(name: "x", size: 18, lineWidth: 2.4) {
            x.tint = Palette.onAccent.cgColor
            x.position = CGPoint(x: Self.knobSize / 2, y: Self.knobSize / 2)
            button.addSublayer(x)
        }
        button.zPosition = 12
        // Beside the pointer, down and right, clear of the line.
        let off = (Self.knobSize / 2 + 10) / max(controller.scrollView.magnification, 0.05)
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        button.position = CGPoint(x: p.x + off, y: p.y + off)
        button.transform = CATransform3DMakeScale(0.6 * k, 0.6 * k, 1)
        button.opacity = 0
        layer?.addSublayer(button)
        if let g = drawn["r|" + link.a + "|" + link.b],
           let line = g.sublayers?.first(where: { $0.name == "line" }) as? CAShapeLayer { line.lineWidth = 5 }
        CATransaction.commit()
        CATransaction.begin()
        CATransaction.setAnimationDuration(0.15)
        button.transform = k > 1 ? CATransform3DMakeScale(k, k, 1) : CATransform3DIdentity
        button.opacity = 1
        CATransaction.commit()
        cut = (link, button)
        window?.invalidateCursorRects(for: self)
        // Any other click or Esc lets the line go.
        cutMonitor = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown, .keyDown, .scrollWheel, .magnify]) { [weak self] e in
            guard let self, let cut = self.cut else { return e }
            if e.type == .keyDown {
                if e.keyCode == 53 { self.hideCut(); return nil }
                if e.keyCode == 51 || e.keyCode == 117 { self.hideCut(); self.controller?.undock(cut.link); return nil }
                return e
            }
            if e.type == .leftMouseDown || e.type == .rightMouseDown, e.window === self.window,
               self.knobRect(cut.layer.position).contains(self.convert(e.locationInWindow, from: nil)) { return e }
            self.hideCut()
            return e
        }
    }

    private func hideCut() {
        if let m = cutMonitor { NSEvent.removeMonitor(m); cutMonitor = nil }
        guard let cut else { return }
        self.cut = nil
        cut.layer.removeFromSuperlayer()
        if let g = drawn["r|" + cut.link.a + "|" + cut.link.b],
           let line = g.sublayers?.first(where: { $0.name == "line" }) as? CAShapeLayer { line.lineWidth = 3 }
        window?.invalidateCursorRects(for: self)
    }

    // MARK: Line ends (0.4.486)

    /// An end of a Nodes line: grows under the pointer, gives a little when
    /// pressed, and carries its side of the link to another window.
    private struct RouteEnd {
        let link: TerminalLink
        /// The end at `link.a` (the line's first point).
        let atA: Bool
        let point: CGPoint
        let layer: CALayer
    }

    private weak var hoveredEnd: CALayer?
    private var endDrag: (end: RouteEnd, fixed: (id: String, point: CGPoint), dot: CALayer)?
    private var targetLayer: CALayer?

    private func endRect(_ p: CGPoint) -> NSRect {
        let s = 26 * (controller?.knobScale ?? 1)
        return NSRect(x: p.x - s / 2, y: p.y - s / 2, width: s, height: s)
    }

    private func routeEnds() -> [RouteEnd] {
        guard let controller else { return [] }
        var out: [RouteEnd] = []
        for link in controller.allLinks {
            guard let g = drawn["r|" + link.a + "|" + link.b] else { continue }
            for l in g.sublayers ?? [] where l.name == "end1" || l.name == "end2" {
                out.append(RouteEnd(link: link, atA: l.name == "end1", point: l.position, layer: l))
            }
        }
        return out
    }

    private func routeEnd(at p: NSPoint) -> RouteEnd? {
        guard endDrag == nil, dragFrom == nil else { return nil }
        return routeEnds().filter { endRect($0.point).contains(p) }
            .min { hypot($0.point.x - p.x, $0.point.y - p.y) < hypot($1.point.x - p.x, $1.point.y - p.y) }
    }

    static let endHover: CGFloat = 1.8, endPressed: CGFloat = 1.4

    private func scaleEnd(_ l: CALayer?, _ k: CGFloat) {
        guard let l else { return }
        CATransaction.begin()
        CATransaction.setAnimationDuration(0.15)
        let s = k * (controller?.knobScale ?? 1)
        l.transform = k == 1 ? CATransform3DIdentity : CATransform3DMakeScale(s, s, 1)
        CATransaction.commit()
    }

    private func updateEndHover(at p: NSPoint) {
        guard endDrag == nil else { return }
        let end = overKnob(p) ? nil : routeEnd(at: p)?.layer
        guard end !== hoveredEnd else { return }
        scaleEnd(hoveredEnd, 1)
        hoveredEnd = end
        scaleEnd(end, Self.endHover)
    }

    private func beginEndDrag(_ end: RouteEnd, at p: NSPoint) {
        guard let controller, let route = controller.route(of: end.link) else { return }
        let fixedId = end.atA ? end.link.b : end.link.a
        let fixedPoint = end.atA ? route.points[route.points.count - 1] : route.points[0]
        // The end in the hand: the pressed size, following the pointer.
        let dot = CALayer()
        dot.bounds = end.layer.bounds
        dot.cornerRadius = end.layer.cornerRadius
        dot.backgroundColor = Self.blue.cgColor
        let s = Self.endPressed * controller.knobScale
        let line = CAShapeLayer()
        line.strokeColor = Self.blue.cgColor
        line.fillColor = nil
        line.lineWidth = 3 * controller.knobScale
        line.lineCap = .round
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        dot.position = end.point
        dot.transform = CATransform3DMakeScale(Self.endHover * controller.knobScale, Self.endHover * controller.knobScale, 1)
        if let g = drawn["r|" + end.link.a + "|" + end.link.b] { g.opacity = 0.3; Self.knob(of: g)?.opacity = 0.3 }
        dot.zPosition = 11
        layer?.addSublayer(line)
        layer?.addSublayer(dot)
        CATransaction.commit()
        CATransaction.begin()
        CATransaction.setAnimationDuration(0.12)
        dot.transform = CATransform3DMakeScale(s, s, 1)
        CATransaction.commit()
        rubber = line
        endDrag = (end, (fixedId, fixedPoint), dot)
        hoveredEnd = nil
        dragEnd(to: p)
    }

    /// The window an end may go to: any but its fixed partner that may dock
    /// with it, and the window it came from (dropping there changes nothing).
    private func endTarget(at p: NSPoint) -> (window: CanvasWindowView?, ok: Bool) {
        guard let controller, let drag = endDrag else { return (nil, false) }
        guard let t = controller.nodeTarget(at: p, from: drag.fixed.id) else { return (nil, false) }
        let came = drag.end.atA ? drag.end.link.a : drag.end.link.b
        return (t, t.id == came || controller.mayDock(drag.fixed.id, t.id))
    }

    private func dragEnd(to p: NSPoint) {
        guard let drag = endDrag else { return }
        let target = endTarget(at: p)
        showTarget(target.ok ? target.window : nil)
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        let path = CGMutablePath()
        path.move(to: drag.fixed.point)
        path.addLine(to: p)
        rubber?.path = path
        // Over nothing the line goes red: let go there, it is removed (0.4.486).
        let color = target.window == nil ? Palette.close : (target.ok ? Self.blue : Palette.ink.withAlphaComponent(0.35))
        rubber?.lineDashPattern = target.window != nil && !target.ok ? [8, 6] : nil
        rubber?.strokeColor = color.cgColor
        drag.dot.backgroundColor = color.cgColor
        drag.dot.position = p
        CATransaction.commit()
        NSCursor.closedHand.set()
    }

    private func dropEnd(at p: NSPoint) {
        guard let drag = endDrag, let controller else { return }
        let target = endTarget(at: p)
        endDrag = nil
        showTarget(nil)
        rubber?.removeFromSuperlayer()
        rubber = nil
        drag.dot.removeFromSuperlayer()
        if let g = drawn["r|" + drag.end.link.a + "|" + drag.end.link.b] { g.opacity = 1; Self.knob(of: g)?.opacity = 1 }
        let came = drag.end.atA ? drag.end.link.a : drag.end.link.b
        if target.window == nil {
            Log.info("link", "line end let go over nothing: link removed")
            controller.undock(drag.end.link)
        } else if let t = target.window, t.id != came {
            if controller.allLinks.contains(TerminalLink(a: drag.fixed.id, b: t.id)) {
                Toast.shared.show(L("Already linked"), kind: .info, duration: 2)
            } else if target.ok {
                Log.info("link", "line end moved from \(came.prefix(8)) to \(t.id.prefix(8))")
                controller.undock(drag.end.link)
                controller.dock(drag.fixed.id, t.id)
            } else {
                Toast.shared.show(controller.dockRefusal(drag.fixed.id, t.id), kind: .error, duration: 3)
            }
        }
        refresh()
        updateEndHover(at: p)
        window?.invalidateCursorRects(for: self)
    }

    /// The window a line would go to, tinted in the dock's colour.
    private func showTarget(_ w: CanvasWindowView?) {
        guard let w else {
            targetLayer?.removeFromSuperlayer()
            targetLayer = nil
            return
        }
        let t = targetLayer ?? {
            let l = CALayer()
            l.cornerRadius = Theme.windowCornerRadius
            l.backgroundColor = Self.blue.withAlphaComponent(0.14).cgColor
            l.borderColor = Self.blue.cgColor
            layer?.insertSublayer(l, at: 0)
            targetLayer = l
            return l
        }()
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        t.borderWidth = 3 * (controller?.knobScale ?? 1)
        t.frame = w.frame
        CATransaction.commit()
    }

    /// A small round port with a plus, in the dock's colour.
    static func makePort() -> CALayer {
        let s = portSize
        let port = CALayer()
        port.bounds = NSRect(x: 0, y: 0, width: s, height: s)
        port.cornerRadius = s / 2
        port.backgroundColor = blue.cgColor
        port.shadowColor = Palette.shade.cgColor
        port.shadowOpacity = 0.35
        port.shadowRadius = 4
        port.shadowOffset = .zero
        if let plus = LucideLayer(name: "plus", size: 14, lineWidth: 2.6) {
            plus.tint = Palette.onAccent.cgColor
            plus.position = CGPoint(x: s / 2, y: s / 2)
            port.addSublayer(plus)
        }
        return port
    }

    /// Sublayers by name: "line", "end1", "end2", "knob".
    private static func makeRoute() -> CALayer {
        let g = CALayer()
        let line = CAShapeLayer()
        line.name = "line"
        line.fillColor = nil
        line.lineWidth = 3
        line.lineCap = .round
        line.lineJoin = .round
        g.addSublayer(line)
        for name in ["end1", "end2"] {
            let dot = CALayer()
            dot.name = name
            dot.bounds = NSRect(x: 0, y: 0, width: 10, height: 10)
            dot.cornerRadius = 5
            g.addSublayer(dot)
        }
        let knob = makeKnob(fill: blue, icon: Palette.onAccent)
        knob.name = "knob"
        let moon: CALayer
        if let lucide = LucideLayer(name: "moon", size: 18, lineWidth: 2.2) {
            lucide.tint = moonBlue.cgColor
            lucide.position = CGPoint(x: Self.knobSize / 2, y: Self.knobSize / 2)
            moon = lucide
        } else {
            moon = iconLayer(moonPath(), color: moonBlue, name: "moon")
        }
        moon.name = "moon"
        moon.isHidden = true
        knob.addSublayer(moon)
        g.addSublayer(knob)
        return g
    }

    private func layoutRoute(_ g: CALayer, route: NodeRoute, asleep: Bool) {
        let color = asleep ? Self.blue.withAlphaComponent(0.55) : Self.blue
        for l in (g.sublayers ?? []) + [Self.knob(of: g)].compactMap({ $0 }) {
            switch l.name {
            case "line":
                guard let line = l as? CAShapeLayer else { continue }
                line.path = route.path
                line.strokeColor = color.cgColor
                line.lineDashPattern = asleep ? [6, 5] : nil
            case "end1", "end2":
                l.position = l.name == "end1" ? route.points[0] : route.points[route.points.count - 1]
                l.backgroundColor = color.cgColor
            case "knob":
                l.position = route.knob
                l.setValue(asleep, forKey: "asleep")
                l.sublayers?.first { $0.name == "link" }?.isHidden = asleep
                l.sublayers?.first { $0.name == "moon" }?.isHidden = !asleep
                if l !== hovered { l.backgroundColor = (asleep ? Self.sleepFill : Self.blue).cgColor }
            default: break
            }
        }
    }

    /// A 24-unit icon path stroked in the middle of a knob.
    static func iconLayer(_ path: CGPath, color: NSColor, name: String) -> CAShapeLayer {
        let s = knobSize
        let shape = CAShapeLayer()
        shape.name = name
        let iconSize: CGFloat = 18
        shape.frame = NSRect(x: (s - iconSize) / 2, y: (s - iconSize) / 2, width: iconSize, height: iconSize)
        var t = CGAffineTransform(scaleX: iconSize / 24, y: iconSize / 24)
        shape.path = path.copy(using: &t)
        shape.fillColor = nil
        shape.strokeColor = color.cgColor
        shape.lineWidth = 2.2
        shape.lineCap = .round
        shape.lineJoin = .round
        return shape
    }
}

extension CanvasViewController {
    /// Local terminals that can take part in a link: a Claude session known
    /// from its hooks, not locked, not frozen.
    private func linkable(_ id: String) -> CanvasWindowView? {
        guard let w = canvasWindows.first(where: { $0.id == id }), !w.isLocked else { return nil }
        // Windows of the Mac this one is connected to dock there (0.4.126):
        // that Mac checks the pair and its Claude follows the note.
        if w.isNoteMirror { return !w.isOfflineMirror && noteSync.mirror(for: w) != nil ? w : nil }
        if w.isMirror { return !w.isOfflineMirror && RemoteClient.shared.hostID(of: w) != nil ? w : nil }
        // A note docks to a Claude terminal: that Claude follows it (0.4.108).
        // The other Mac's notes dock to its own terminals, not to these.
        if w.kind == .note { return w.isNoteMirror ? nil : w }
        // Any live terminal (0.4.129): an ssh session to a server, Codex, a
        // shell. The pair still needs a Claude here (`linkCandidateSeam`).
        guard w.kind == .terminal, let pane = w.contentPane as? TerminalPane, !pane.isFrozen else { return nil }
        return w
    }

    /// A Claude Code session in this Mac's terminal: the side that gets the
    /// link context and runs `qeeplctl partner`.
    /// An agent that can follow a note: Claude, or Codex through the qeepl
    /// MCP (0.4.284: a note did not dock to Codex at all). A mirror's Codex is
    /// known from its host or from the screen its simple view read.
    func followsNotes(_ w: CanvasWindowView) -> Bool {
        if w.isMirror {
            let seen = (w.contentPane as? RemoteTerminalPane)?.simple?.lastAgent
            return w.remoteClaude || w.hookDriven || w.remoteCodex || seen == "codex" || seen == "agy"
        }
        guard w.kind == .terminal, let pane = w.contentPane as? TerminalPane else { return false }
        return pane.runsClaude || pane.runsCodex || pane.runsAgy || pane.serverClaude
            || pane.simple?.lastAgent == "codex" || pane.simple?.lastAgent == "agy"
    }

    func isLocalClaude(_ w: CanvasWindowView) -> Bool {
        w.kind == .terminal && (w.contentPane as? TerminalPane)?.runsClaude == true
    }

    func seam(of link: TerminalLink) -> LinkSeam? {
        guard let a = canvasWindows.first(where: { $0.id == link.a }),
              let b = canvasWindows.first(where: { $0.id == link.b }) else { return nil }
        return LinkSeam.between(a.frame, b.frame)
    }

    func linkCandidateSeam(_ a: String, _ b: String) -> LinkSeam? {
        guard let wa = linkable(a), let wb = linkable(b), mayDock(wa, wb) else { return nil }
        return LinkSeam.between(wa.frame, wb.frame)
    }

    /// Why two windows do not link, in a few words (0.4.486: the toast with
    /// every rule ran across the screen).
    func dockRefusal(_ a: String, _ b: String) -> String {
        let ws = [a, b].compactMap { id in canvasWindows.first { $0.id == id } }
        if ws.contains(where: { $0.seamSleeps }) { return L("A sleeping window does not link") }
        if ws.count == 2, ws.allSatisfy({ $0.kind == .note }) { return L("Two notes do not link") }
        return L("A note links only to Claude or Codex")
    }

    /// Whether these two may dock at all, wherever they stand (0.4.143:
    /// an agent checks it before moving a window beside the other).
    func mayDock(_ a: String, _ b: String) -> Bool {
        guard let wa = linkable(a), let wb = linkable(b) else { return false }
        return mayDock(wa, wb)
    }

    private func mayDock(_ wa: CanvasWindowView, _ wb: CanvasWindowView) -> Bool {
        guard wa !== wb,
              [PaneKind.terminal, .remote].contains(wa.kind) || [PaneKind.terminal, .remote].contains(wb.kind) else { return false }
        if wa.isMirror != wb.isMirror {
            guard let here = [wa, wb].first(where: { !$0.isMirror }), let there = [wa, wb].first(where: { $0.isMirror }) else { return false }
            switch (here.kind, there.kind) {
            case (.terminal, .remote):
                // A terminal here and one of the other Mac (0.4.130): whichever
                // side runs Claude reads and drives the other (0.4.131: any two).
                return true
            case (.terminal, .note):
                // A Claude (or Codex) here follows a note of the other Mac
                // (0.4.132): its writes go there and merge like any agent's.
                return isLocalClaude(here) || followsNotes(here)
            case (.note, .remote):
                // The other Mac's Claude or Codex follows a note of this one (0.4.132).
                return followsNotes(there)
            default:
                return false
            }
        }
        // Any two terminals dock (0.4.131): a Claude there now or later reads
        // and drives the other. A note needs a Claude here: it follows the note.
        if !wa.isMirror, wa.kind == .note || wb.kind == .note {
            return [wa, wb].contains(where: { isLocalClaude($0) || followsNotes($0) })
        }
        return true
    }

    /// The unlinked seam under the pointer (within a knob's reach of its middle line).
    /// Docking works down to this zoom. Until 0.4.155 it stopped below the
    /// low-detail zoom (50%), and on a 13-inch screen with six windows the
    /// canvas sits around 44%: a tester could not dock at all.
    static let dockMinZoom: CGFloat = 0.3
    /// Nodes' plus shows much further out (0.4.486): with many windows the
    /// far end of a line is only on screen when zoomed out.
    static let nodeMinZoom: CGFloat = 0.1

    /// How much the dock knob grows so it stays at least 24 pt on screen.
    var knobScale: CGFloat {
        max(1, 24 / (LinkLayerView.knobSize * max(scrollView.magnification, 0.05)))
    }

    func linkCandidate(near p: NSPoint) -> (a: String, b: String, seam: LinkSeam)? {
        guard scrollView.magnification >= Self.dockMinZoom else { return nil }
        let reach = LinkLayerView.knobSize * knobScale
        // A window can be docked to several neighbours (0.4.121): only the
        // pair itself must not be linked yet.
        let terms = canvasWindows.filter { w in
            (w.kind == .terminal || w.kind == .note || w.kind == .remote) && w.frame.insetBy(dx: -reach, dy: -reach).contains(p)
        }
        guard terms.count >= 2 else { return nil }
        for i in 0..<terms.count {
            for j in (i + 1)..<terms.count {
                // Geometry first: the process check below costs syscalls.
                // A sleeping window is not offered for docking:
                // its seam only undocks.
                guard !terms[i].seamSleeps, !terms[j].seamSleeps,
                      !allLinks.contains(TerminalLink(a: terms[i].id, b: terms[j].id)),
                      let s = LinkSeam.between(terms[i].frame, terms[j].frame) else { continue }
                let hot = s.vertical
                    ? abs(p.x - s.gap.midX) <= reach / 2 && p.y >= s.gap.minY && p.y <= s.gap.maxY
                    : abs(p.y - s.gap.midY) <= reach / 2 && p.x >= s.gap.minX && p.x <= s.gap.maxX
                if hot, linkCandidateSeam(terms[i].id, terms[j].id) != nil { return (terms[i].id, terms[j].id, s) }
            }
        }
        return nil
    }

    /// `toast`: false when the person who docked sits at the other Mac
    /// (its own toast says it there).
    func link(_ a: String, _ b: String, toast: Bool = true) {
        // Other links of these windows stay (0.4.121): one terminal can be
        // docked to a note and to another terminal at once.
        guard !links.contains(TerminalLink(a: a, b: b)) else { return }
        links.append(TerminalLink(a: a, b: b))
        Log.info("link", "\(a.prefix(8)) <-> \(b.prefix(8))")
        let pair = [a, b].compactMap { id in canvasWindows.first { $0.id == id } }
        Telemetry.shared.track(pair.contains { $0.kind == .note } ? "note_link" : "terminal_link")
        if toast { Toast.shared.show(dockWords(pair), kind: .success, duration: 3, glyph: .link) }
        linksChanged()
    }

    /// What a new dock gives, by what stands on its sides: the toast spoke of
    /// Claude following the note for a Codex too, and for a note of the
    /// person's own, which an agent only reads.
    func dockWords(_ pair: [CanvasWindowView]) -> String {
        let note = pair.first { $0.kind == .note }?.contentPane as? NotePane
        return Self.dockWords(agents: pair.compactMap(dockedAgent),
                              ownNote: note.map { !$0.agentNote && !Self.isEmptyNote($0.text) })
    }

    /// `ownNote`: nil without a note in the pair, true when the person wrote it.
    static func dockWords(agents: [String], ownNote: Bool?) -> String {
        if let ownNote {
            let who = agents.first ?? L("The agent")
            return ownNote ? L("%@ reads this note", who) : L("%@ follows this note", who)
        }
        switch agents.count {
        case 2: return L("Terminals linked")
        case 1: return L("Linked to %@", agents[0])
        default: return L("Terminals linked")
        }
    }

    /// The agent in a terminal, by name; nil for a shell and for a note.
    private func dockedAgent(_ w: CanvasWindowView) -> String? {
        guard w.kind != .note, isLocalClaude(w) || followsNotes(w) else { return nil }
        let pane = w.contentPane as? TerminalPane
        let seen = pane?.simple?.lastAgent ?? (w.contentPane as? RemoteTerminalPane)?.simple?.lastAgent
        if isLocalClaude(w) || w.remoteClaude { return "Claude" }
        if w.remoteCodex || pane?.runsCodex == true || seen == "codex" { return "Codex" }
        if pane?.runsAgy == true || seen == "agy" { return "Gemini" }
        return "Claude"
    }

    func unlink(_ link: TerminalLink, toast: Bool = true) {
        let had = links.contains(link)
        let pair = [link.a, link.b].compactMap { id in canvasWindows.first { $0.id == id } }
        links.removeAll { $0 == link }
        Log.info("link", "\(link.a.prefix(8)) x \(link.b.prefix(8))")
        // Undocking said nothing (0.4.498): a pair coming apart now gets its
        // short toast too, like a dock.
        if had, toast { Toast.shared.show(undockWords(pair), kind: .info, duration: 3, glyph: .unlink) }
        linksChanged()
    }

    func undockWords(_ pair: [CanvasWindowView]) -> String {
        Self.undockWords(agents: pair.compactMap(dockedAgent), note: pair.contains { $0.kind == .note })
    }

    static func undockWords(agents: [String], note: Bool) -> String {
        if note { return L("Note undocked") }
        return agents.count == 1 ? L("Unlinked from %@", agents[0]) : L("Terminals unlinked")
    }

    /// A dock or undock asked of the other Mac shows its toast here, where
    /// the person clicked, once the other Mac's pairs come back with it.
    func toastAskedDocks(before: [TerminalLink], now: [TerminalLink], at time: Date = Date()) {
        askedDocks.removeAll { time.timeIntervalSince($0.at) > 15 }
        askedDocks.removeAll { asked in
            let pair = [asked.link.a, asked.link.b].compactMap { id in canvasWindows.first { $0.id == id } }
            if asked.docks, now.contains(asked.link), !before.contains(asked.link) {
                Toast.shared.show(dockWords(pair), kind: .success, duration: 3, glyph: .link)
                return true
            }
            if !asked.docks, before.contains(asked.link), !now.contains(asked.link) {
                Toast.shared.show(undockWords(pair), kind: .info, duration: 3, glyph: .unlink)
                return true
            }
            return false
        }
    }

    func linksChanged() {
        syncLinkedFlags()
        linkLayer.refresh()
        scheduleSessionSave()
        RemoteBridge.shared.linksChanged()
        RemoteClient.shared.syncCrossLinks()
    }

    /// Docked pairs drawn here: this Mac's own and the mirrored Mac's (0.4.126).
    var allLinks: [TerminalLink] { links + remoteLinks }

    /// The mirrored Mac's docked pairs, in mirror window ids.
    func setRemoteLinks(_ pairs: [TerminalLink]) {
        guard pairs != remoteLinks else { return }
        let before = remoteLinks
        remoteLinks = pairs
        toastAskedDocks(before: before, now: pairs)
        syncLinkedFlags()
        linkLayer.refresh()
    }

    /// A knob between two windows was clicked: dock them here, or on the
    /// Mac they live on.
    func dock(_ a: String, _ b: String) {
        let wa = canvasWindows.first { $0.id == a }, wb = canvasWindows.first { $0.id == b }
        if let wa, let wb, wa.isMirror && wb.isMirror {
            if RemoteClient.shared.requestLink(wa, wb) { askedDocks.append((TerminalLink(a: a, b: b), true, Date())) }
        } else {
            // Here, or one here and one of the other Mac: the link lives here
            // and `linksChanged` tells the other Mac about a cross one.
            link(a, b)
        }
    }

    func undock(_ l: TerminalLink) {
        if remoteLinks.contains(l) {
            if RemoteClient.shared.requestUnlink(l) { askedDocks.append((l, false, Date())) }
        } else { unlink(l) }
    }

    /// The other Mac docked one of its terminals to one here, or undid it.
    func crossPartnersChanged() {
        syncLinkedFlags()
        linkLayer.refresh()
    }

    func syncLinkedFlags() {
        let ids = Set(allLinks.flatMap { [$0.a, $0.b] }).union(crossPartners.keys).union(crossNotes.keys)
        for w in canvasWindows { w.isLinked = ids.contains(w.id) }
        // An undocked note is told about again when docked again (0.4.132).
        for (terminal, feed) in NoteFeed.byTerminal where !feed.briefed.isEmpty {
            feed.keepBriefed(Set(linkedNotes(of: terminal).map(\.0.id)))
        }
    }

    /// A linked window moved: judge the link once it has settled (the drop
    /// animates into its cell) and the mouse is up, never mid-drag.
    func scheduleLinkValidation() {
        linkValidation?.cancel()
        let item = DispatchWorkItem { [weak self] in
            guard let self else { return }
            if NSEvent.pressedMouseButtons != 0 { self.scheduleLinkValidation() } else { self.validateLinks() }
        }
        linkValidation = item
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.4, execute: item)
    }

    /// After a move or resize settles: links whose windows no longer touch break.
    func validateLinks() {
        guard restoringWindows.isEmpty else { return }
        let before = links.count
        let ids = Set(canvasWindows.map(\.id))
        var away: [TerminalLink] = []
        var settling = false
        links.removeAll { link in
            guard ids.contains(link.a), ids.contains(link.b) else {
                // A window of the other Mac is away (its restart, a reconnect,
                // this Mac's restart before the mirrors are back): the pair
                // waits for it instead of being forgotten (0.4.144).
                if [link.a, link.b].allSatisfy({ ids.contains($0) || $0.hasPrefix("mirror-") }) { away.append(link) }
                return true
            }
            // Nodes: a link holds wherever its windows stand. Default: a pair
            // apart is over, whoever moved (22.12: a window of the other Mac
            // went back by a late snapshot, no move here, and the pair stayed
            // as a line). A window still on its way waits for the next check.
            guard !DockMode.isNodes, !regapping, !regapAnimating, seam(of: link) == nil else { return false }
            let pair = canvasWindows.filter { $0.id == link.a || $0.id == link.b }
            if pair.contains(where: { $0.isBeingDragged || $0.isRemotelyDragged || $0.remoteMovedAt.map { Date().timeIntervalSince($0) < 1.5 } == true }) {
                settling = true
                return false
            }
            return true
        }
        movedLinkWindows = []
        if settling { DispatchQueue.main.asyncAfter(deadline: .now() + 1.6) { [weak self] in self?.scheduleLinkValidation() } }
        for l in away where !dormantLinks.contains(where: { $0.link == l }) {
            dormantLinks.append((l, Date()))
            Log.info("link", "\(l.a.prefix(8)) <-> \(l.b.prefix(8)) waits for the other Mac's window")
        }
        if links.count != before { linksChanged() } else { syncLinkedFlags(); linkLayer.refresh() }
    }

    /// A mirror came (back): docks that waited for it are made again when the
    /// two still touch (in Nodes always); when they do not, the pair is over.
    func scheduleDormantLinkCheck() {
        guard !dormantLinks.isEmpty, !dormantCheckScheduled else { return }
        dormantCheckScheduled = true
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { [weak self] in
            guard let self else { return }
            self.dormantCheckScheduled = false
            self.wakeDormantLinks()
        }
    }

    func wakeDormantLinks() {
        guard restoringWindows.isEmpty, !dormantLinks.isEmpty else { return }
        let ids = Set(canvasWindows.filter { !$0.isClosing }.map(\.id))
        var woke = false
        dormantLinks.removeAll { d in
            if Date().timeIntervalSince(d.since) > Self.dormantLinkLifetime { return true }
            guard ids.contains(d.link.a), ids.contains(d.link.b) else { return false }
            // Default: only while the two still touch. Nodes: a link holds
            // wherever its windows stand (25.12: at a restart every pair with
            // the other Mac's windows went, apart by the node gap as always).
            if DockMode.isNodes || seam(of: d.link) != nil, !links.contains(d.link) {
                links.append(d.link)
                woke = true
                Log.info("link", "\(d.link.a.prefix(8)) <-> \(d.link.b.prefix(8)) docked again: the other Mac's window is back")
            }
            return true
        }
        if woke { linksChanged() } else { scheduleSessionSave() }
    }

    static let dormantLinkLifetime: TimeInterval = 14 * 86_400

    /// The other Mac closed this window for good: its pairs are over.
    func forgetLinks(of id: String) {
        dormantLinks.removeAll { $0.link.has(id) }
        let before = links.count
        links.removeAll { $0.has(id) }
        if links.count != before { linksChanged() }
    }

    /// Every window docked to `id` (0.4.121: several at once).
    func partners(of id: String) -> [CanvasWindowView] {
        links.compactMap { $0.other(than: id) }.compactMap { other in canvasWindows.first { $0.id == other } }
    }

    /// The terminal docked to `id`; with several, the one named by `to`
    /// (its title or the start of its id).
    func terminalPartner(of id: String, to: String? = nil) -> Result<CanvasWindowView, PartnerError> {
        let terms = partners(of: id).filter { $0.kind == .terminal || $0.kind == .remote }
        guard !terms.isEmpty else { return .failure(.none) }
        if let to, !to.isEmpty {
            let raw = to.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            let needle = Self.partnerName(to)
            if let hit = terms.first(where: { $0.id.lowercased() == raw })
                ?? terms.first(where: { Self.partnerName($0.title) == needle })
                ?? terms.first(where: { $0.id.lowercased().hasPrefix(raw) })
                ?? terms.first(where: { Self.partnerName($0.title).contains(needle) }) { return .success(hit) }
            return .failure(.notFound(terms.map(\.title)))
        }
        if terms.count == 1 { return .success(terms[0]) }
        return .failure(.several(terms.map(\.title)))
    }

    /// A window's name as the person says it: "⠙ Qeepl Hepler | sam" and
    /// "✳ Qeepl" carry the agent's spinner in front.
    static func partnerName(_ title: String) -> String {
        agentName(title).lowercased()
    }

    enum PartnerError: Error {
        case none, notFound([String]), several([String])
        var message: String {
            switch self {
            case .none: return "this terminal is not linked to another terminal (dock it to one and click the link knob)"
            case .notFound(let names): return "no linked terminal by that name; linked: " + names.map { "\"\($0)\"" }.joined(separator: ", ")
            case .several(let names): return "linked to several terminals, pick one with --to: " + names.map { "\"\($0)\"" }.joined(separator: ", ")
            }
        }
    }

    /// What a linked Claude is told before each prompt (sync hook): who its
    /// partner is and the commands that reach it. Nil when not linked.
    func linkContext(for id: String, rewake: Bool = false, prompt: String? = nil) -> String? {
        guard let window = canvasWindows.first(where: { $0.id == id }), window.kind == .terminal else { return nil }
        var parts: [String] = []
        // Reply's quote of the prompt just sent (0.4.419): Claude reads the
        // words the person answers, and its file keeps them for the simple view.
        if let words = (window.contentPane as? TerminalPane)?.simple?.takeSentQuote(prompt: prompt) {
            parts.append(ReplyQuote.context(words))
        }
        let terms = partners(of: id).filter { $0.kind == .terminal || $0.kind == .remote }
        var names: [String] = []
        var elsewhere = false
        if let cross = crossPartners[id] {
            elsewhere = true
            names.append("\"\(cross.title.isEmpty ? "terminal" : cross.title)\" (\(cross.hooked ? "a Claude Code agent" : "a terminal") on the Mac \"\(cross.mac)\": it can reach you the same way)")
        }
        if !terms.isEmpty || !names.isEmpty {
            // What runs next door (0.4.129): a Claude here, an ssh session to a
            // server (often Claude Code there, no hooks back), anything else;
            // a terminal of the other Mac (0.4.130).
            names += terms.map { t -> String in
                let name = "\"\(t.title.isEmpty ? "terminal" : t.title)\""
                if t.kind == .remote {
                    elsewhere = true
                    return name + " (\(t.hookDriven || t.remoteClaude ? "a Claude Code agent" : "a terminal") on the Mac \"\(t.hostBadge ?? "connected to this one")\")"
                }
                if isLocalClaude(t) { return name + " (another Claude Code agent on this Mac)" }
                if let host = t.sshHost {
                    // Its follower carries what the agent there writes (`serverLinkContext`).
                    if (t.contentPane as? TerminalPane)?.remoteTalk != nil {
                        return name + " (an ssh session to \(host), Claude Code on that server: you read its screen and type to it; it writes to you through Qeepl, its words come typed into your box as \"[from \(t.title)]\")"
                    }
                    return name + " (an ssh session to \(host): whatever runs there, often Claude Code on that server; it cannot reach you, you read its screen and type to it)"
                }
                let what = (t.contentPane as? TerminalPane)?.busyReason() ?? "a shell"
                return name + " (a terminal running \(what))"
            }
            let count = names.count
            parts.append("""
            Qeepl: this terminal is linked to \(count == 1 ? "a neighbouring terminal" : "neighbouring terminals") \(names.joined(separator: ", ")). \
            Use \(count == 1 ? "it" : "them") only when the user asks to involve the other side. \
            `qeeplctl partner read [N]` prints its recent conversation (a Claude here) or its screen (anything else) and state; \
            `qeeplctl partner say "<text>"` types it there and presses Enter, add `--wait` to block until it answers (a Claude: its next turn; anything else: its output goes quiet) and print the answer.\(count > 1 ? " With several, name one: `--to \"<title>\"`." : "") \
            \(Self.partnerRules(otherMac: elsewhere ? RemoteClient.shared.hostLoad?.host ?? "" : nil))
            """)
        }
        if let note = noteLinkContext(for: id, rewake: rewake) { parts.append(note) }
        if let prompt, TelegramText.isFromPhone(prompt) { parts.append(TelegramText.phoneRules) }
        return parts.isEmpty ? nil : parts.joined(separator: "\n\n")
    }

    /// How agents work across a link (0.4.498): every exchange costs both sides,
    /// so it is settled in one; files of the other Mac are read where they are.
    /// `otherMac`: nil with no partner there, else its ssh address ("" unknown).
    static func partnerRules(otherMac: String?) -> String {
        var rules = "Each exchange costs both sides tokens: hand over a whole task at once (what to do, which files, what counts as done) and answer it in full; "
            + "no back-and-forth over small things, and a disputed point goes to the person (a poll in the note), not into another round between you."
        if let otherMac {
            let ssh = otherMac.isEmpty ? "over ssh" : "over ssh (`ssh \(otherMac) 'cat <path>'`)"
            rules += " Files of the other Mac stay there: read them where they are \(ssh), do not copy them over; "
                + "send a file only for an answer too long for the screen."
        }
        return rules
    }

    /// The other Mac's terminal docked to `id`, when it is the one meant: no
    /// partner here, or `to` names it (0.4.130).
    func crossPartner(of id: String, to: String?) -> CrossPartner? {
        guard let cross = crossPartners[id] else { return nil }
        if let to, !to.isEmpty {
            let raw = to.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            let needle = Self.partnerName(to)
            let here = partners(of: id).filter { $0.kind == .terminal || $0.kind == .remote }
            if here.contains(where: { $0.id.lowercased() == raw }) { return nil }
            if cross.peer.lowercased() == raw || Self.partnerName(cross.title) == needle { return cross }
            // A partner here named exactly so is the one meant (30.11: "Qeepl"
            // reached "Qeepl Hepler | sam" of the other Mac, not "Qeepl").
            if here.contains(where: { Self.partnerName($0.title) == needle }) { return nil }
            if cross.peer.lowercased().hasPrefix(raw) { return cross }
            return Self.partnerName(cross.title).contains(needle) ? cross : nil
        }
        return partners(of: id).contains { $0.kind == .terminal || $0.kind == .remote } ? nil : cross
    }

    /// What a terminal here shows the other Mac's Claude docked to it:
    /// a Claude's state, turns and recent dialogue, or its screen.
    func partnerStateOfLocal(_ w: CanvasWindowView) -> (state: String, turns: Int, hooked: Bool, text: String) {
        guard let pane = w.contentPane as? TerminalPane else { return ("idle", 0, false, "") }
        if let path = pane.claudeTranscript, let convo = ClaudeTranscript.recent(path: path, messages: 12), !convo.isEmpty {
            return (w.agentState.rawValue, pane.claudeTurns, true, convo)
        }
        let t = pane.terminal
        let screen = t.visibleRowsText(0..<max(0, t.terminalDimensions.rows)).joined(separator: "\n")
        if let last = pane.claudeLastAnswer { return (w.agentState.rawValue, pane.claudeTurns, true, "assistant: " + last) }
        return (w.agentState.rawValue, pane.claudeTurns, isLocalClaude(w), screen)
    }

    /// Pastes a prompt from the other Mac into a terminal here and submits
    /// it: only a terminal docked to a mirror of that Mac (26.12: any
    /// unlocked terminal took it). False when nothing was pasted.
    @discardableResult
    func pasteFromPartner(into id: String, text: String, from: String) -> Bool {
        guard isDockedToOtherMac(id) else {
            Log.warn("link", "say from the other Mac refused: \(id.prefix(8)) is not docked to it")
            return false
        }
        guard let w = canvasWindows.first(where: { $0.id == id }), let pane = w.contentPane as? TerminalPane,
              !pane.isFrozen, !w.isLocked else { return false }
        pane.sendRaw(Data("\u{1b}[200~[from \(from)]\n\(text)\u{1b}[201~".utf8))
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) { [weak pane] in pane?.sendRaw(Data("\r".utf8)) }
        Errands.shared.answeredBy(from, to: id)
        Errands.shared.asked(id, by: from)
        Log.info("link", "say from \(from) -> \(id.prefix(8)) \(text.count) chars")
        return true
    }

    /// A terminal here docked to a terminal of the other Mac (its mirror).
    func isDockedToOtherMac(_ id: String) -> Bool {
        canvasWindows.contains { $0.id == id && $0.kind == .terminal }
            && partners(of: id).contains { $0.kind == .remote }
    }

    /// The partner's state and recent conversation (`qeeplctl partner read`).
    func partnerRead(for id: String, messages: Int, to: String? = nil) -> [String: Any] {
        if let cross = crossPartner(of: id, to: to) {
            var out: [String: Any] = ["ok": true, "id": cross.peer, "title": cross.title, "state": cross.state, "turns": cross.turns,
                                      "hooked": cross.hooked, "mac": cross.mac]
            out[cross.hooked ? "conversation" : "screen"] = cross.conversation.isEmpty ? "(nothing yet)" : cross.conversation
            return out
        }
        let found = terminalPartner(of: id, to: to)
        if case .success(let p) = found, let mirror = p.contentPane as? RemoteTerminalPane {
            // A terminal of the other Mac: its screen and the state its hooks report.
            let t = mirror.terminal
            return ["ok": true, "id": p.id, "title": p.title, "state": p.agentState.rawValue, "turns": p.agentTurns,
                    "hooked": p.hookDriven || p.remoteClaude, "lastOutput": mirror.lastOutputAt.timeIntervalSince1970,
                    "mac": p.hostBadge ?? "", "screen": t.visibleRowsText(0..<max(0, t.terminalDimensions.rows)).joined(separator: "\n")]
        }
        guard case .success(let p) = found, let pane = p.contentPane as? TerminalPane else {
            if case .failure(let e) = found { return ["ok": false, "error": e.message] }
            return ["ok": false, "error": "this terminal is not linked"]
        }
        var out: [String: Any] = ["ok": true, "id": p.id, "title": p.title, "state": p.agentState.rawValue,
                                  "turns": pane.claudeTurns,
                                  // Without hooks (ssh, Codex) `--wait` watches the output go quiet.
                                  "hooked": isLocalClaude(p) || p.hookDriven,
                                  "lastOutput": pane.lastOutputAt.timeIntervalSince1970]
        if let host = p.sshHost { out["ssh"] = host }
        if let path = pane.claudeTranscript,
           let convo = ClaudeTranscript.recent(path: path, messages: max(1, min(messages, 60))), !convo.isEmpty {
            out["conversation"] = convo
        } else if let last = pane.claudeLastAnswer {
            out["conversation"] = "assistant: " + last
        } else {
            let t = pane.terminal
            let rows = max(0, t.terminalDimensions.rows)
            out["screen"] = t.visibleRowsText(0..<rows).joined(separator: "\n")
        }
        return out
    }

    /// What an agent on a server, in the ssh terminal `id`, is told of the
    /// terminal docked to it and how to write to it: Qeepl writes it to the
    /// server and its hook there puts it before each prompt (`RemoteTalk`).
    /// Nil with nothing docked.
    func serverLinkContext(for id: String, outbox: String) -> String? {
        guard let me = canvasWindows.first(where: { $0.id == id }) else { return nil }
        let terms = partners(of: id).filter { $0.kind == .terminal || $0.kind == .remote }
        guard let first = terms.first else { return nil }
        let mine = me.title.isEmpty ? "ssh terminal" : me.title
        let names = terms.map { p -> String in
            let what = isLocalClaude(p) || p.hookDriven || p.remoteClaude ? "a Claude Code agent" : "a terminal"
            return "\"\(p.title.isEmpty ? "terminal" : p.title)\" (\(what) on that Mac)"
        }
        let to = terms.count > 1
            ? " Begin the file with a line \"to: NAME\" naming which of them it is for."
            : ""
        let answer = first.title.isEmpty ? "terminal" : first.title
        return """
        Qeepl: this session runs in the Qeepl terminal "\(mine)" on the person's Mac, docked to \
        \(terms.count == 1 ? "the terminal" : "the terminals") \(names.joined(separator: " and ")). Use \(terms.count == 1 ? "it" : "them") \
        only when the user asks to involve the other side. To send a message, write the text to a new file in \(outbox)/ \
        (write NAME.tmp, then mv it to NAME.txt; one file per message).\(to) Within a few seconds Qeepl types it into that \
        terminal as "[from \(mine)]" and presses Enter. Answers come back the same way, typed into your box as \
        "[from \(answer)]". Files for it: put them where it can fetch them over ssh and give their paths.
        """
    }

    /// A message the agent on a server left (`serverLinkContext`): a first
    /// line "to: NAME" picks the docked terminal it is for.
    static func serverMessage(_ raw: String) -> (to: String?, text: String) {
        let lines = raw.components(separatedBy: "\n")
        guard let head = lines.first,
              let r = head.range(of: #"^\s*to\s*:\s*"#, options: [.regularExpression, .caseInsensitive]) else { return (nil, raw) }
        let name = head[r.upperBound...].trimmingCharacters(in: .whitespaces)
        guard !name.isEmpty else { return (nil, raw) }
        return (name, lines.dropFirst().joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines))
    }

    /// Pastes a prompt into the partner and submits it (`qeeplctl partner say`).
    func partnerSay(from id: String, text: String, to: String? = nil) -> [String: Any] {
        let message = text.trimmingCharacters(in: .whitespacesAndNewlines)
        let sayer = canvasWindows.first(where: { $0.id == id })
        let label = (sayer?.title.isEmpty ?? true) ? "linked terminal" : sayer!.title
        if let cross = crossPartner(of: id, to: to) {
            guard !message.isEmpty else { return ["ok": false, "error": "text is required"] }
            cross.say(message, label + " on " + RemoteBridge.advertisedName)
            Log.info("link", "say \(id.prefix(8)) -> \(cross.peer.prefix(8)) on \(cross.mac), \(message.count) chars")
            if cross.hooked { Errands.shared.record(caller: id, partner: cross.title, partnerID: cross.peer, startTurns: cross.turns) }
            return ["ok": true, "id": cross.peer, "turns": cross.turns, "hooked": cross.hooked, "at": Date().timeIntervalSince1970,
                    "title": cross.title]
        }
        let found = terminalPartner(of: id, to: to)
        if case .success(let p) = found, let mirror = p.contentPane as? RemoteTerminalPane {
            guard !p.isOfflineMirror, !p.isLocked else { return ["ok": false, "error": "the other Mac is offline or the terminal is locked"] }
            guard !message.isEmpty else { return ["ok": false, "error": "text is required"] }
            mirror.onInput?(Data("\u{1b}[200~[from \(label) on \(RemoteBridge.advertisedName)]\n\(message)\u{1b}[201~".utf8))
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) { [weak mirror] in mirror?.onInput?(Data("\r".utf8)) }
            Log.info("link", "say \(id.prefix(8)) -> mirror \(p.id.prefix(8)) \(message.count) chars")
            if p.hookDriven || p.remoteClaude { Errands.shared.record(caller: id, partner: p.title, partnerID: p.id, startTurns: p.agentTurns) }
            return ["ok": true, "id": p.id, "turns": p.agentTurns, "hooked": p.hookDriven || p.remoteClaude, "at": Date().timeIntervalSince1970,
                    "title": p.title]
        }
        guard let me = canvasWindows.first(where: { $0.id == id }),
              case .success(let p) = found, let pane = p.contentPane as? TerminalPane else {
            if case .failure(let e) = found { return ["ok": false, "error": e.message] }
            return ["ok": false, "error": "this terminal is not linked"]
        }
        guard !pane.isFrozen, !p.isLocked else { return ["ok": false, "error": "the partner is locked or frozen"] }
        guard !message.isEmpty else { return ["ok": false, "error": "text is required"] }
        let from = me.title.isEmpty ? "linked terminal" : me.title
        // Bracketed paste keeps a multi-line prompt one prompt; Enter goes
        // separately, once Claude has taken the paste in.
        pane.sendRaw(Data("\u{1b}[200~[from \(from)]\n\(message)\u{1b}[201~".utf8))
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) { [weak pane] in
            pane?.sendRaw(Data("\r".utf8))
        }
        Log.info("link", "say \(id.prefix(8)) -> \(p.id.prefix(8)) \(message.count) chars")
        Errands.shared.answeredBy(from, to: p.id, senderID: id)
        Errands.shared.asked(p.id, by: from, senderID: id)
        if isLocalClaude(p) || p.hookDriven { Errands.shared.record(caller: id, partner: p.title, partnerID: p.id, startTurns: pane.claudeTurns) }
        return ["ok": true, "id": p.id, "turns": pane.claudeTurns, "hooked": isLocalClaude(p) || p.hookDriven,
                "at": Date().timeIntervalSince1970, "title": p.title]
    }
}

/// Reads the tail of a Claude Code transcript (JSONL) as plain dialogue.
enum ClaudeTranscript {
    /// The last answer per file and request, while the file stays the same
    /// (0.4.171): a pair docked across two Macs asked every 2 s, and each
    /// time up to 3 MB of JSON lines were read and parsed again.
    private static var cache: [String: (size: UInt64, modified: Date, result: String?)] = [:]

    static func recent(path: String, messages: Int, maxChars: Int = 16_000) -> String? {
        let key = "\(messages)|\(maxChars)|\(path)"
        let attrs = try? FileManager.default.attributesOfItem(atPath: path)
        guard let size = (attrs?[.size] as? NSNumber)?.uint64Value,
              let modified = attrs?[.modificationDate] as? Date else { return read(path: path, messages: messages, maxChars: maxChars) }
        if let hit = cache[key], hit.size == size, hit.modified == modified { return hit.result }
        let result = read(path: path, messages: messages, maxChars: maxChars)
        if cache.count >= 32 { cache.removeAll() }
        cache[key] = (size, modified, result)
        return result
    }

    /// One message of the conversation, as Claude wrote it (the
    /// prompt marks take their times from here, a clean copy its words).
    struct Message: Equatable {
        var user: Bool
        var text: String
        var at: Date?
        /// Claude's record that a turn ended ("turn_duration"): no words.
        var end = false
        /// Pictures pasted with a prompt, by their key in SimpleImages.
        var images: [String] = []
        /// How long the ended turn took, by Claude ("durationMs").
        var took: TimeInterval?
        /// The person's answer to Claude's question (AskUserQuestion), not a
        /// prompt typed into the box.
        var answers = false
        /// No words, a moment of the turn: Claude called a tool, or stopped
        /// (its Stop hooks ran). Words followed by a tool are its steps; words
        /// it stopped on are said to the person.
        var mark: Mark?
        enum Mark: String { case tool, stop }
        /// Claude Code's own line about the session (`ClaudeEvents`, 12.12):
        /// its mark ("⏺", "∷", "※"), the line itself in `text`.
        var event: String?
        /// The event wakes Claude (a background command finished): what
        /// Claude says next is its turn.
        var wakes = false
        /// With a tool's mark: what Claude does with it, in a few words
        /// ("Run the full test suite", "Edit SimpleView.swift").
        var doing: String?
        /// With a tool's mark: the call starts one of Claude's agents (the
        /// Agent or Task tool, 12.12): its line stays in sight.
        var agentCall = false
        /// With a tool's mark: the call runs a workflow of Claude's (its
        /// orchestration, 12.12): its line stays in sight, `doing` its words.
        var workflowCall = false
        /// Claude's question to the person (AskUserQuestion), whole: its
        /// header and words, as the screen may not show them.
        var question = false
        /// A command Claude Code runs by itself ("/context", "/usage", "! ls"):
        /// from the person, the command; from Claude, what it printed.
        var local = false
        /// The person's prompt: the record of Claude's file it follows (its
        /// parentUuid). A prompt following the same record as an earlier one
        /// means Claude was rewound to before that one.
        var parent: String?
        /// Claude's words the person's prompt above replies to (Reply on the
        /// simple view): Qeepl handed them with the prompt, no words of its own.
        var quote: String?
    }

    /// The pictures among a message's parts, kept in SimpleImages.
    static func imageKeys(_ parts: [[String: Any]]) -> [String] {
        parts.compactMap { part in
            guard part["type"] as? String == "image", let source = part["source"] as? [String: Any],
                  source["type"] as? String == "base64", let b64 = source["data"] as? String else { return nil }
            return SimpleImages.shared.add(base64: b64)
        }
    }

    /// What was read of a file: its messages with the offset of their line,
    /// and where its last whole line ends. While Claude writes, the file
    /// grows every second and the prompt rail asked twice a second: 3 MB
    /// read and parsed each time (26.12). Now only what was added is.
    private struct Parsed {
        var size: UInt64
        var modified: Date
        var file: Int
        var lines: [(offset: UInt64, message: Message)] = []
        var end: UInt64 = 0
        var result: [Message] = []
    }
    private static var messageCache: [String: Parsed] = [:]
    static let messageWindow: UInt64 = 3_000_000
    /// Bytes the last `messages(path:)` read, for tests.
    private(set) static var lastRead = 0

    /// The person's prompts and Claude's answers in the last 3 MB of the
    /// file, oldest first; tool calls, tool results and meta lines left out.
    static func messages(path: String) -> [Message] {
        let attrs = try? FileManager.default.attributesOfItem(atPath: path)
        guard let size = (attrs?[.size] as? NSNumber)?.uint64Value,
              let modified = attrs?[.modificationDate] as? Date else { return [] }
        let file = (attrs?[.systemFileNumber] as? NSNumber)?.intValue ?? 0
        lastRead = 0
        var state = messageCache[path]
        if let hit = state, hit.size == size, hit.modified == modified, hit.file == file { return hit.result }
        guard let h = FileHandle(forReadingAtPath: path) else { return [] }
        defer { try? h.close() }
        let start = size > messageWindow ? size - messageWindow : 0
        // Only a file that grew goes on from where it was; one rewritten or
        // shorter is read again.
        if let old = state, old.file != file || old.size > size || old.end > size || old.end < start {
            state = nil
        }
        var parsed = state ?? Parsed(size: size, modified: modified, file: file, end: start)
        try? h.seek(toOffset: parsed.end)
        let data: Data
        if parsed.end == size {
            // Touched, nothing added: what was read stands. A read of 0 bytes
            // gives nil, and the prompt marks lost their times (26.12 re-review).
            data = Data()
        } else {
            guard let read = try? h.read(upToCount: Int(size - parsed.end)) else { return [] }
            data = read
        }
        lastRead = data.count
        var lineStart = 0
        var tail: Message?
        let bytes = [UInt8](data)
        while lineStart < bytes.count {
            let newline = bytes[lineStart...].firstIndex(of: 0x0a)
            let line = String(decoding: bytes[lineStart..<(newline ?? bytes.count)], as: UTF8.self)
            let m = message(line: line)
            guard let newline else { tail = m; break } // a line still being written
            if let m { parsed.lines.append((parsed.end + UInt64(lineStart), m)) }
            lineStart = newline + 1
        }
        parsed.end += UInt64(lineStart)
        if let first = parsed.lines.firstIndex(where: { $0.offset >= start }), first > 0 {
            parsed.lines.removeFirst(first)
        } else if parsed.lines.last.map({ $0.offset < start }) == true {
            parsed.lines.removeAll()
        }
        parsed.size = size
        parsed.modified = modified
        parsed.result = parsed.lines.map(\.message) + (tail.map { [$0] } ?? [])
        if messageCache[path] == nil, messageCache.count >= 16 { messageCache.removeAll() }
        messageCache[path] = parsed
        return parsed.result
    }

    /// One line of the file as a prompt or an answer; nil for tool calls,
    /// tool results and meta lines.
    static func message<S: StringProtocol>(line: S, images: Bool = false) -> Message? {
        // A prompt the person sent while Claude worked is not a user message
        // in the file but an attachment, "queued_command" (29.11: every prompt
        // sent mid-turn was missing from the simple view).
        if line.contains("\"queued_command\""), let queued = queuedPrompt(line, images: images) { return queued }
        if line.contains("\"local_command\""), let local = localCommand(line: line) { return local }
        guard line.contains("\"message\""),
              let obj = try? JSONSerialization.jsonObject(with: Data(line.utf8)) as? [String: Any],
              let type = obj["type"] as? String, type == "user" || type == "assistant",
              obj["isMeta"] as? Bool != true, obj["isCompactSummary"] as? Bool != true,
              obj["isSidechain"] as? Bool != true,
              let msg = obj["message"] as? [String: Any] else { return nil }
        let at = (obj["timestamp"] as? String).flatMap { ISO8601DateFormatter.fractional.date(from: $0) }
        if type == "user", let answered = questionAnswers(obj) {
            var m = Message(user: true, text: answered, at: at)
            m.answers = true
            return m
        }
        var text = ""
        var pictures: [String] = []
        if let s = msg["content"] as? String { text = s }
        else if let parts = msg["content"] as? [[String: Any]] {
            let claudes = type == "assistant" && (msg["model"] as? String)?.contains("claude") == true
            text = parts.compactMap { words(ofBlock: $0, claudes: claudes) }.joined(separator: "\n")
            if images, type == "user" { pictures = imageKeys(parts) }
        }
        if type == "user", let local = command(in: text, at: at) { return local }
        // Claude Code's own stand-in when a turn woken by a background agent's
        // report has nothing to say (model "<synthetic>"): its screen never
        // shows it, and the simple view showed it after every report (09.12).
        if type == "assistant", msg["model"] as? String == "<synthetic>", isNoResponse(text) { return nil }
        guard let said = spoken(text) else { return nil }
        var m = Message(user: type == "user", text: said, at: at, images: pictures)
        if type == "user" { m.parent = obj["parentUuid"] as? String }
        return m
    }

    /// The words of one block of a message. What Claude says between its tool
    /// calls comes as plain text or, since Claude Code 2.1.3xx, as a
    /// "thinking" block with words in it; its screen prints both as "⏺ …",
    /// and the simple view knew only the first: an answer to the person's
    /// question, given while Claude worked, showed nowhere at all (0.4.450).
    /// Claude's own reasoning comes with an empty block. Another model behind
    /// Claude Code (`claudes` false) does put its reasoning there.
    /// A kind of block not known here still shows its words, and is reported.
    static func words(ofBlock block: [String: Any], claudes: Bool) -> String? {
        let type = block["type"] as? String ?? ""
        switch type {
        case "text": return block["text"] as? String
        case "thinking":
            guard claudes, let said = (block["thinking"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines), !said.isEmpty else { return nil }
            return said
        default:
            guard !quietBlocks.contains(type), !type.hasSuffix("tool_use"), !type.hasSuffix("tool_result") else { return nil }
            reportBlock(type)
            return claudes ? block["text"] as? String : nil
        }
    }

    private static let quietBlocks: Set<String> = ["", "redacted_thinking", "image", "document", "fallback"]
    private static let blockLock = NSLock()
    nonisolated(unsafe) private static var reportedBlocks: Set<String> = []

    /// Once per kind: a new Claude Code writes something Qeepl has not seen.
    private static func reportBlock(_ type: String) {
        blockLock.lock()
        let new = reportedBlocks.insert(type).inserted
        blockLock.unlock()
        if new { Log.error("simple", "Claude's file has a block of a new kind: \(type.prefix(40))") }
    }

    static func isNoResponse(_ text: String) -> Bool {
        text.trimmingCharacters(in: .whitespacesAndNewlines) == "No response requested."
    }

    /// `{"type":"system","subtype":"local_command","content":"<command-name>/context</command-name>…"}`
    /// and the record with what it printed (Claude Code 2.1.33x).
    static func localCommand<S: StringProtocol>(line: S) -> Message? {
        guard let obj = try? JSONSerialization.jsonObject(with: Data(line.utf8)) as? [String: Any],
              obj["type"] as? String == "system", obj["subtype"] as? String == "local_command",
              obj["isSidechain"] as? Bool != true, let content = obj["content"] as? String else { return nil }
        let at = (obj["timestamp"] as? String).flatMap { ISO8601DateFormatter.fractional.date(from: $0) }
        return command(in: content, at: at, ranByItself: true)
    }

    /// The person's slash command or `!` command, or what it printed, from
    /// Claude Code's tags. These were all left out as Claude Code's own lines,
    /// and the simple view covered "/context" and the like printed on the
    /// screen with nothing in their place (03.12). A command that hands Claude
    /// a prompt ("/loop", a skill) is a prompt like any other.
    static func command(in text: String, at: Date?, ranByItself: Bool = false) -> Message? {
        func tag(_ name: String) -> String? {
            guard let open = text.range(of: "<\(name)>"),
                  let close = text.range(of: "</\(name)>", range: open.upperBound..<text.endIndex) else { return nil }
            return String(text[open.upperBound..<close.lowerBound])
        }
        if let name = tag("command-name")?.trimmingCharacters(in: .whitespacesAndNewlines), name.hasPrefix("/") {
            let args = tag("command-args")?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            var m = Message(user: true, text: args.isEmpty ? name : name + " " + args, at: at)
            m.local = ranByItself
            return m
        }
        if let input = tag("bash-input")?.trimmingCharacters(in: .whitespacesAndNewlines), !input.isEmpty {
            var m = Message(user: true, text: "! " + input, at: at)
            m.local = true
            return m
        }
        let printed = [tag("local-command-stdout"), tag("local-command-stderr"), tag("bash-stdout"), tag("bash-stderr")].compactMap { $0 }
        guard !printed.isEmpty else { return nil }
        let out = printed.map(plainText).filter { !$0.isEmpty }.joined(separator: "\n")
        var m = Message(user: false, text: out.isEmpty ? "" : fenced(out), at: at)
        m.local = true
        return m
    }

    private static let escapes = try! NSRegularExpression(pattern: #"\x1B(\[[0-?]*[ -/]*[@-~]|\][^\x07\x1B]*(\x07|\x1B\\)|[@-_])"#)

    /// Terminal text without its colours and the like.
    static func plainText(_ text: String) -> String {
        let plain = escapes.stringByReplacingMatches(in: text, range: NSRange(location: 0, length: (text as NSString).length), withTemplate: "")
        return plain.split(separator: "\n", omittingEmptySubsequences: false)
            .map { $0.replacingOccurrences(of: "\\s+$", with: "", options: .regularExpression) }
            .joined(separator: "\n").trimmingCharacters(in: .newlines)
    }

    /// As a code block: printed for a terminal, it keeps its columns.
    static func fenced(_ text: String) -> String {
        var fence = "```"
        while text.contains(fence) { fence += "`" }
        return fence + "\n" + text + "\n" + fence
    }

    /// A record with Claude's question (AskUserQuestion): its words before the
    /// question, then the question whole, its header first (01.12: Claude cut
    /// a five-line question to the window's height, "│ обеих играх?", and
    /// the simple view never showed questions, only the answers; Kostya could
    /// not tell what he was asked).
    static func question(line: String) -> [Message]? {
        guard let obj = try? JSONSerialization.jsonObject(with: Data(line.utf8)) as? [String: Any],
              obj["type"] as? String == "assistant", obj["isSidechain"] as? Bool != true,
              let msg = obj["message"] as? [String: Any], let parts = msg["content"] as? [[String: Any]] else { return nil }
        let at = (obj["timestamp"] as? String).flatMap { ISO8601DateFormatter.fractional.date(from: $0) }
        var out: [Message] = []
        let words = parts.compactMap { $0["type"] as? String == "text" ? $0["text"] as? String : nil }.joined(separator: "\n")
        if let said = spoken(words) { out.append(Message(user: false, text: said, at: at)) }
        for part in parts where part["type"] as? String == "tool_use" && part["name"] as? String == "AskUserQuestion" {
            let questions = ((part["input"] as? [String: Any])?["questions"] as? [[String: Any]]) ?? []
            let text = questions.compactMap { q -> String? in
                guard let words = (q["question"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines), !words.isEmpty else { return nil }
                guard let header = (q["header"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines), !header.isEmpty else { return words }
                return "**\(header)**\n\n\(words)"
            }.joined(separator: "\n\n")
            guard !text.isEmpty else { continue }
            var m = Message(user: false, text: text, at: at)
            m.question = true
            out.append(m)
        }
        return out.contains(where: \.question) ? out : nil
    }

    /// What the person answered Claude's questions, from the result of its
    /// AskUserQuestion: a picked option's label or the words they typed, one
    /// line per question in Claude's order (01.12: the answer was nowhere in
    /// the simple view, it looked as if Claude asked the same thing twice).
    static func questionAnswers(_ obj: [String: Any]) -> String? {
        guard let result = obj["toolUseResult"] as? [String: Any],
              let answers = result["answers"] as? [String: Any], !answers.isEmpty else { return nil }
        let order = (result["questions"] as? [[String: Any]] ?? []).compactMap { $0["question"] as? String }
        let keys = order.filter { answers[$0] != nil } + answers.keys.filter { !order.contains($0) }.sorted()
        let words = keys.compactMap { (answers[$0] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
        return words.isEmpty ? nil : words.joined(separator: "\n")
    }

    /// What a person or Claude said, or nil for Claude Code's own lines
    /// (`<command-name>`, `<local-command-stdout>`, `<task-notification>` …).
    /// A prompt that begins with pasted text begins with a tag too: Claude Code
    /// wraps a paste in `<pasted_content>`, so the marks go before the check
    /// (30.11: every prompt that started with a paste, and every prompt another
    /// agent typed in, was missing from the simple view).
    static func spoken(_ text: String) -> String? {
        let said = SimpleTranscript.clean(text)
        return said.isEmpty || said.hasPrefix("<") ? nil : said
    }

    /// `{"type":"attachment","attachment":{"type":"queued_command","prompt":…,"origin":{"kind":"human"}}}`:
    /// the prompt as text (a string, or text parts beside pasted images).
    static func queuedPrompt<S: StringProtocol>(_ line: S, images: Bool = false) -> Message? {
        guard let obj = try? JSONSerialization.jsonObject(with: Data(line.utf8)) as? [String: Any],
              obj["type"] as? String == "attachment", obj["isSidechain"] as? Bool != true,
              let a = obj["attachment"] as? [String: Any], a["type"] as? String == "queued_command",
              (a["origin"] as? [String: Any])?["kind"] as? String ?? "human" == "human" else { return nil }
        var text = ""
        var pictures: [String] = []
        if let s = a["prompt"] as? String { text = s }
        else if let parts = a["prompt"] as? [[String: Any]] {
            text = parts.compactMap { $0["type"] as? String == "text" ? $0["text"] as? String : nil }.joined(separator: "\n")
            if images { pictures = imageKeys(parts) }
        }
        guard let said = spoken(text) else { return nil }
        let stamp = (obj["timestamp"] as? String) ?? (a["timestamp"] as? String)
        return Message(user: true, text: said, at: stamp.flatMap { ISO8601DateFormatter.fractional.date(from: $0) }, images: pictures)
    }

    private static func read(path: String, messages: Int, maxChars: Int) -> String? {
        guard let h = FileHandle(forReadingAtPath: path) else { return nil }
        defer { try? h.close() }
        let size = (try? h.seekToEnd()) ?? 0
        let window: UInt64 = 3_000_000
        try? h.seek(toOffset: size > window ? size - window : 0)
        guard let data = try? h.readToEnd() else { return nil }
        var out: [String] = []
        for line in String(decoding: data, as: UTF8.self).split(separator: "\n").reversed() {
            guard out.count < messages,
                  let obj = try? JSONSerialization.jsonObject(with: Data(line.utf8)) as? [String: Any],
                  let type = obj["type"] as? String, type == "user" || type == "assistant",
                  obj["isMeta"] as? Bool != true,
                  // The summary Claude Code injects after compacting context
                  // is not something the person said (0.4.75).
                  obj["isCompactSummary"] as? Bool != true,
                  let msg = obj["message"] as? [String: Any] else { continue }
            var raw = ""
            if let s = msg["content"] as? String { raw = s }
            else if let parts = msg["content"] as? [[String: Any]] {
                raw = parts.compactMap { $0["type"] as? String == "text" ? $0["text"] as? String : nil }
                    .joined(separator: "\n")
            }
            guard var text = spoken(raw) else { continue }
            if text.count > 3000 { text = String(text.prefix(3000)) + " …" }
            out.append("\(type): \(text)")
        }
        var result = out.reversed().joined(separator: "\n\n")
        if result.count > maxChars { result = "… " + String(result.suffix(maxChars)) }
        return result
    }
}
