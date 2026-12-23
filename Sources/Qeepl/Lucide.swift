import AppKit
import QuartzCore

/// Lucide's icons (lucide.dev, ISC licence) drawn as layers in their own
/// 24-unit box, each with a motion that plays on what the icon means
/// (0.4.276, Kostya chose them on the page `?v=icons`): the cross grows a
/// little and settles, the lock's shackle opens and clicks shut, scissors
/// snip, a check is written again. Parts move, not the whole glyph, and every
/// motion starts and ends at rest. The canvas tools keep their own icons.
enum Lucide {
    enum Shape {
        case path(String)
        case circle(CGFloat, CGFloat, CGFloat)
        case rect(CGFloat, CGFloat, CGFloat, CGFloat, CGFloat)
        case line(CGFloat, CGFloat, CGFloat, CGFloat)
    }

    /// A piece of an icon that moves on its own, around `origin` (24 units, y down).
    struct Part {
        var id: String
        var origin = CGPoint(x: 12, y: 12)
        var shapes: [Shape]
        var hidden = false
        var lineWidth: CGFloat?
        var clip: Shape?
    }

    /// The Lucide icon standing for an SF Symbol name used in Qeepl, or nil.
    static func name(forSymbol symbol: String) -> String? {
        [
            "xmark": "x", "lock": "lock", "lock.fill": "lock", "lock.open": "lock",
            "chevron.left": "chevron-left", "chevron.right": "chevron-right",
            "chevron.down": "chevron-down", "chevron.up": "chevron-up",
            "plus": "plus", "minus": "minus", "magnifyingglass": "search", "folder": "folder",
            "checkmark": "check", "doc.on.doc": "copy", "doc.on.clipboard": "clipboard-paste",
            "arrowshape.turn.up.left": "reply",
            "scissors": "scissors", "selection.pin.in.out": "text-select",
            "textformat.size.larger": "a-arrow-up", "textformat.size.smaller": "a-arrow-down",
            "note.text": "notepad-text", "apple.terminal": "square-terminal",
            "laptopcomputer": "laptop-minimal", "square.and.arrow.up": "share",
            "arrow.up.forward.square": "square-arrow-out-up-right", "questionmark": "question-mark",
            "moon": "moon", "moon.fill": "moon", "checklist": "list-checks", "arrow.up": "arrow-up", "sun.max": "sun", "sun.max.fill": "sun",
        ][symbol]
    }

    static func parts(_ name: String) -> [Part]? {
        let p = { (id: String, o: CGPoint, s: [Shape]) in Part(id: id, origin: o, shapes: s) }
        let c = CGPoint(x: 12, y: 12)
        switch name {
        case "x": return [p("x", c, [.path("M18 6 6 18"), .path("m6 6 12 12")])]
        case "lock": return [p("body", CGPoint(x: 12, y: 16.5), [.rect(3, 11, 18, 11, 2)]),
                             p("sh", CGPoint(x: 7, y: 11), [.path("M7 11V7a5 5 0 0 1 10 0v4")])]
        case "chevron-left": return [p("c", c, [.path("m15 18-6-6 6-6")])]
        case "chevron-right": return [p("c", c, [.path("m9 18 6-6-6-6")])]
        case "chevron-down": return [p("c", c, [.path("m6 9 6 6 6-6")])]
        case "chevron-up": return [p("c", c, [.path("m18 15-6-6-6 6")])]
        case "plus": return [p("p", c, [.path("M5 12h14"), .path("M12 5v14")])]
        case "minus": return [p("m", c, [.path("M5 12h14")])]
        // The handle of a row that moves (preset rows, 0.4.281).
        case "grip-vertical":
            return [p("g", c, [.circle(9, 12, 1), .circle(9, 5, 1), .circle(9, 19, 1),
                               .circle(15, 12, 1), .circle(15, 5, 1), .circle(15, 19, 1)])]
        case "image-plus":
            return [p("frame", c, [.path("M21 11.5V19a2 2 0 0 1-2 2H5a2 2 0 0 1-2-2V5a2 2 0 0 1 2-2h7.5"), .path("m21 15-3.086-3.086a2 2 0 0 0-2.828 0L6 21"), .circle(9, 9, 2)]),
                    p("plus", CGPoint(x: 19, y: 5), [.path("M16 5h6"), .path("M19 2v6")])]
        case "search": return [p("s", c, [.path("m21 21-4.34-4.34"), .circle(11, 11, 8)])]
        case "folder":
            var open = p("open", c, [.path("m6 14 1.5-2.9A2 2 0 0 1 9.24 10H20a2 2 0 0 1 1.94 2.5l-1.54 6a2 2 0 0 1-1.95 1.5H4a2 2 0 0 1-2-2V5a2 2 0 0 1 2-2h3.9a2 2 0 0 1 1.69.9l.81 1.2a2 2 0 0 0 1.67.9H18a2 2 0 0 1 2 2v2")])
            open.hidden = true
            return [p("closed", c, [.path("M20 20a2 2 0 0 0 2-2V8a2 2 0 0 0-2-2h-7.9a2 2 0 0 1-1.69-.9L9.6 3.9A2 2 0 0 0 7.93 3H4a2 2 0 0 0-2 2v13a2 2 0 0 0 2 2Z")]), open]
        case "check": return [p("ck", c, [.path("M20 6 9 17l-5-5")])]
        case "history": return [p("ring", c, [.path("M3 12a9 9 0 1 0 9-9 9.75 9.75 0 0 0-6.74 2.74L3 8"), .path("M3 3v5h5")]),
                                p("hands", c, [.path("M12 7v5l4 2")])]
        case "arrow-up": return [p("a", c, [.path("m5 12 7-7 7 7"), .path("M12 19V5")])]
        case "list-checks":
            return [p("lines", c, [.path("M13 5h8"), .path("M13 12h8"), .path("M13 19h8")]),
                    p("ticks", CGPoint(x: 6, y: 12), [.path("m3 17 2 2 4-4"), .path("m3 7 2 2 4-4")])]
        case "copy": return [p("f", c, [.rect(8, 8, 14, 14, 2)]),
                             p("b", c, [.path("M4 16c-1.1 0-2-.9-2-2V4c0-1.1.9-2 2-2h10c1.1 0 2 .9 2 2")])]
        case "reply":
            return [p("stem", c, [.path("M20 18v-2a4 4 0 0 0-4-4H4")]), p("head", c, [.path("m9 17-5-5 5-5")])]
        case "clipboard-paste":
            return [p("still", c, [.path("M16 4h2a2 2 0 0 1 2 2v1.344"), .path("M8 4H6a2 2 0 0 0-2 2v14a2 2 0 0 0 2 2h12a2 2 0 0 0 1.793-1.113")]),
                    p("clip", c, [.rect(8, 2, 8, 4, 1)]),
                    p("a", c, [.path("M11 14h10"), .path("m17 18 4-4-4-4")])]
        case "scissors": return [p("a", c, [.circle(6, 6, 3), .path("M8.12 8.12 12 12"), .path("M14.8 14.8 20 20")]),
                                 p("b", c, [.circle(6, 18, 3), .path("M20 4 8.12 15.88")])]
        case "text-select":
            return [p("fr", c, ["M14 21h1", "M14 3h1", "M19 3a2 2 0 0 1 2 2", "M21 14v1", "M21 19a2 2 0 0 1-2 2", "M21 9v1",
                                "M3 14v1", "M3 9v1", "M5 21a2 2 0 0 1-2-2", "M5 3a2 2 0 0 0-2 2", "M9 21h1", "M9 3h1"].map { .path($0) }),
                    p("l1", c, [.path("M7 8h8")]), p("l2", c, [.path("M7 12h10")]), p("l3", c, [.path("M7 16h6")])]
        case "a-arrow-up", "a-arrow-down":
            let letter = p("A", CGPoint(x: 6.5, y: 16), [.path("m2 16 4.039-9.69a.5.5 0 0 1 .923 0L11 16"), .path("M3.304 13h6.392")])
            let arrow = name == "a-arrow-up" ? "m14 11 4-4 4 4" : "m14 12 4 4 4-4"
            return [letter, p("ar", c, [.path(arrow), .path("M18 16V7")])]
        // The For the agent tab's cards (0.4.419): a file, a log, a page.
        case "file-code":
            return [p("still", c, [.path("M15 2H6a2 2 0 0 0-2 2v16a2 2 0 0 0 2 2h12a2 2 0 0 0 2-2V7z"), .path("M14 2v4a2 2 0 0 0 2 2h4")]),
                    p("L", c, [.path("M10 12.5 8 15l2 2.5")]), p("R", c, [.path("m14 12.5 2 2.5-2 2.5")])]
        case "scroll-text":
            return [p("still", c, [.path("M19 17V5a2 2 0 0 0-2-2H4"),
                                   .path("M8 21h12a2 2 0 0 0 2-2v-1a1 1 0 0 0-1-1H11a1 1 0 0 0-1 1v1a2 2 0 1 1-4 0V5a2 2 0 1 0-4 0v2a1 1 0 0 0 1 1h3")]),
                    p("l1", c, [.path("M15 8h-5")]), p("l2", c, [.path("M15 12h-5")])]
        case "globe":
            return [p("still", c, [.circle(12, 12, 10), .path("M2 12h20")]),
                    p("mer", c, [.path("M12 2a14.5 14.5 0 0 0 0 20 14.5 14.5 0 0 0 0-20")])]
        case "notepad-text":
            return [p("still", c, [.path("M8 2v4"), .path("M12 2v4"), .path("M16 2v4"), .rect(4, 4, 16, 18, 2)]),
                    p("l1", c, [.path("M8 10h6")]), p("l2", c, [.path("M8 14h8")]), p("l3", c, [.path("M8 18h5")])]
        case "square-terminal":
            return [p("pr", c, [.path("m7 11 2-2-2-2")]), p("cu", c, [.path("M11 13h4")]), p("still", c, [.rect(3, 3, 18, 18, 2)])]
        case "laptop-minimal":
            var glint = p("gl", c, [.path("M6 17 10 3")])
            glint.hidden = true
            glint.lineWidth = 2.6
            glint.clip = .rect(4, 5, 16, 10, 1)
            return [p("still", c, [.rect(3, 4, 18, 12, 2), .line(2, 20, 22, 20)]), glint]
        case "share": return [p("box", c, [.path("M4 12v8a2 2 0 0 0 2 2h12a2 2 0 0 0 2-2v-8")]),
                              p("ar", c, [.path("M12 2v13"), .path("m16 6-4-4-4 4")])]
        case "square-arrow-out-up-right":
            return [p("still", c, [.path("M21 13v6a2 2 0 0 1-2 2H5a2 2 0 0 1-2-2V5a2 2 0 0 1 2-2h6")]),
                    p("ar", c, [.path("m21 3-9 9"), .path("M15 3h6v6")])]
        case "question-mark": return [p("q", CGPoint(x: 12, y: 19), [.path("M12 15c0-2.48 5-2.99 5-6.5a5 4.5 0 00-10 0"), .path("M12 20h.01")])]
        case "moon": return [p("m", c, [.path("M20.985 12.486a9 9 0 1 1-9.473-9.472c.405-.022.617.46.402.803a6 6 0 0 0 8.268 8.268c.344-.215.825-.004.803.401")])]
        case "link-2": return [p("L", c, [.path("M9 17H7A5 5 0 0 1 7 7h2")]), p("R", c, [.path("M15 7h2a5 5 0 1 1 0 10h-2")]),
                               p("M", c, [.line(8, 12, 16, 12)])]
        case "sun":
            return [p("c", c, [.circle(12, 12, 4)]),
                    p("r", c, ["M12 2v2", "M12 20v2", "m4.93 4.93 1.41 1.41", "m17.66 17.66 1.41 1.41", "M2 12h2", "M20 12h2",
                               "m6.34 17.66-1.41 1.41", "m19.07 4.93-1.41 1.41"].map { .path($0) })]
        default: return nil
        }
    }

    /// The icon as a still picture, for places that show an image (a button's
    /// image, a field's glass): a template, so AppKit tints it as before.
    static func image(_ name: String, size: CGFloat, lineWidth: CGFloat = 2, color: NSColor? = nil) -> NSImage? {
        guard let parts = parts(name) else { return nil }
        let image = NSImage(size: NSSize(width: size, height: size), flipped: true) { rect in
            guard let ctx = NSGraphicsContext.current?.cgContext else { return false }
            ctx.scaleBy(x: rect.width / 24, y: rect.height / 24)
            stroke(parts, lineWidth: lineWidth, color: color ?? Palette.shade, in: ctx)
            return true
        }
        image.isTemplate = color == nil
        return image
    }

    private static func stroke(_ parts: [Part], lineWidth: CGFloat, color: NSColor, in ctx: CGContext) {
        ctx.setLineCap(.round)
        ctx.setLineJoin(.round)
        ctx.setStrokeColor(color.cgColor)
        for part in parts where !part.hidden {
            ctx.setLineWidth(part.lineWidth ?? lineWidth)
            ctx.addPath(cgPath(part.shapes))
            ctx.strokePath()
        }
    }

    /// The icon as lines, for a view's own `draw` on the canvas. An image
    /// drawn there becomes pixels at the zoom of that moment: drawn while the
    /// canvas was far out, the cross of a red task stayed a smear after the
    /// zoom back in, until something redrew the card (0.4.450). Lines are
    /// made sharp again at every zoom, as text is.
    static func draw(_ name: String, in rect: NSRect, lineWidth: CGFloat = 2, color: NSColor) {
        guard let parts = parts(name), let here = NSGraphicsContext.current else { return }
        let ctx = here.cgContext
        ctx.saveGState()
        defer { ctx.restoreGState() }
        // The icon's own y goes down.
        ctx.translateBy(x: rect.minX, y: here.isFlipped ? rect.minY : rect.maxY)
        ctx.scaleBy(x: rect.width / 24, y: (here.isFlipped ? 1 : -1) * rect.height / 24)
        stroke(parts, lineWidth: lineWidth, color: color, in: ctx)
    }

    static func cgPath(_ shapes: [Shape]) -> CGPath {
        let out = CGMutablePath()
        for s in shapes {
            switch s {
            case .path(let d): out.addPath(SVGPathData.parse(d))
            case .circle(let x, let y, let r): out.addEllipse(in: CGRect(x: x - r, y: y - r, width: r * 2, height: r * 2))
            case .rect(let x, let y, let w, let h, let r):
                out.addRoundedRect(in: CGRect(x: x, y: y, width: w, height: h), cornerWidth: r, cornerHeight: r)
            case .line(let x1, let y1, let x2, let y2):
                out.move(to: CGPoint(x: x1, y: y1))
                out.addLine(to: CGPoint(x: x2, y: y2))
            }
        }
        return out
    }
}

/// SVG path data in its own coordinates (y down): every command, absolute
/// and relative, smooth curves and arcs (Lucide uses them all).
enum SVGPathData {
    static func parse(_ d: String) -> CGPath {
        let path = CGMutablePath()
        let chars = Array(d.utf8)
        var i = 0
        func skip() { while i < chars.count, chars[i] == 32 || chars[i] == 44 || chars[i] == 10 || chars[i] == 9 { i += 1 } }
        func isCommand(_ c: UInt8) -> Bool { (c >= 65 && c <= 90 || c >= 97 && c <= 122) && c != 101 && c != 69 }
        func number() -> CGFloat? {
            skip()
            guard i < chars.count, !isCommand(chars[i]) else { return nil }
            let start = i
            if chars[i] == 45 || chars[i] == 43 { i += 1 }
            var dot = false, exp = false
            while i < chars.count {
                let c = chars[i]
                if c >= 48 && c <= 57 { i += 1 }
                else if c == 46, !dot, !exp { dot = true; i += 1 }
                else if (c == 101 || c == 69), !exp { exp = true; i += 1; if i < chars.count, chars[i] == 45 || chars[i] == 43 { i += 1 } }
                else { break }
            }
            return Double(String(decoding: chars[start..<i], as: UTF8.self)).map { CGFloat($0) }
        }
        func flag() -> Bool? {
            skip()
            guard i < chars.count, chars[i] == 48 || chars[i] == 49 else { return nil }
            defer { i += 1 }
            return chars[i] == 49
        }
        var p = CGPoint.zero, start = CGPoint.zero
        var lastControl: CGPoint?, lastQuad: CGPoint?
        var cmd: UInt8 = 77
        while i < chars.count {
            skip()
            guard i < chars.count else { break }
            if isCommand(chars[i]) { cmd = chars[i]; i += 1 }
            let rel = cmd >= 97
            let base = rel ? p : .zero
            func pt(_ x: CGFloat, _ y: CGFloat) -> CGPoint { CGPoint(x: base.x + x, y: base.y + y) }
            switch cmd | 32 {
            case 122:   // z
                path.closeSubpath(); p = start; lastControl = nil; lastQuad = nil
                continue
            case 109:   // m
                guard let x = number(), let y = number() else { i += 1; continue }
                p = pt(x, y); start = p; path.move(to: p)
                cmd = rel ? 108 : 76   // further pairs are lines
                lastControl = nil; lastQuad = nil
            case 108:   // l
                guard let x = number(), let y = number() else { i += 1; continue }
                p = pt(x, y); path.addLine(to: p); lastControl = nil; lastQuad = nil
            case 104:   // h
                guard let x = number() else { i += 1; continue }
                p = CGPoint(x: rel ? p.x + x : x, y: p.y); path.addLine(to: p); lastControl = nil; lastQuad = nil
            case 118:   // v
                guard let y = number() else { i += 1; continue }
                p = CGPoint(x: p.x, y: rel ? p.y + y : y); path.addLine(to: p); lastControl = nil; lastQuad = nil
            case 99:    // c
                guard let x1 = number(), let y1 = number(), let x2 = number(), let y2 = number(),
                      let x = number(), let y = number() else { i += 1; continue }
                let c1 = pt(x1, y1), c2 = pt(x2, y2)
                p = pt(x, y); path.addCurve(to: p, control1: c1, control2: c2); lastControl = c2; lastQuad = nil
            case 115:   // s
                guard let x2 = number(), let y2 = number(), let x = number(), let y = number() else { i += 1; continue }
                let c1 = lastControl.map { CGPoint(x: 2 * p.x - $0.x, y: 2 * p.y - $0.y) } ?? p
                let c2 = pt(x2, y2)
                p = pt(x, y); path.addCurve(to: p, control1: c1, control2: c2); lastControl = c2; lastQuad = nil
            case 113:   // q
                guard let x1 = number(), let y1 = number(), let x = number(), let y = number() else { i += 1; continue }
                let c1 = pt(x1, y1)
                p = pt(x, y); path.addQuadCurve(to: p, control: c1); lastQuad = c1; lastControl = nil
            case 116:   // t
                guard let x = number(), let y = number() else { i += 1; continue }
                let c1 = lastQuad.map { CGPoint(x: 2 * p.x - $0.x, y: 2 * p.y - $0.y) } ?? p
                p = pt(x, y); path.addQuadCurve(to: p, control: c1); lastQuad = c1; lastControl = nil
            case 97:    // a
                guard let rx = number(), let ry = number(), let rot = number(), let large = flag(), let sweep = flag(),
                      let x = number(), let y = number() else { i += 1; continue }
                let to = pt(x, y)
                arc(path, from: p, to: to, rx: rx, ry: ry, rotation: rot, large: large, sweep: sweep)
                p = to; lastControl = nil; lastQuad = nil
            default:
                i += 1
            }
        }
        return path
    }

    /// An SVG arc as cubic curves (the endpoint form turned to the centre form, quarter turns at most).
    static func arc(_ path: CGMutablePath, from p0: CGPoint, to p1: CGPoint, rx rxIn: CGFloat, ry ryIn: CGFloat,
                    rotation: CGFloat, large: Bool, sweep: Bool) {
        var rx = abs(rxIn), ry = abs(ryIn)
        guard rx > 0, ry > 0, p0 != p1 else { path.addLine(to: p1); return }
        let phi = rotation * .pi / 180, cosP = cos(phi), sinP = sin(phi)
        let dx = (p0.x - p1.x) / 2, dy = (p0.y - p1.y) / 2
        let x1 = cosP * dx + sinP * dy, y1 = -sinP * dx + cosP * dy
        let lambda = (x1 * x1) / (rx * rx) + (y1 * y1) / (ry * ry)
        if lambda > 1 { rx *= sqrt(lambda); ry *= sqrt(lambda) }
        let num = rx * rx * ry * ry - rx * rx * y1 * y1 - ry * ry * x1 * x1
        let den = rx * rx * y1 * y1 + ry * ry * x1 * x1
        var coef = sqrt(max(0, num / den))
        if large == sweep { coef = -coef }
        let cx1 = coef * rx * y1 / ry, cy1 = -coef * ry * x1 / rx
        let cx = cosP * cx1 - sinP * cy1 + (p0.x + p1.x) / 2
        let cy = sinP * cx1 + cosP * cy1 + (p0.y + p1.y) / 2
        func angle(_ ux: CGFloat, _ uy: CGFloat, _ vx: CGFloat, _ vy: CGFloat) -> CGFloat {
            let a = atan2(ux * vy - uy * vx, ux * vx + uy * vy)
            return a
        }
        let theta1 = angle(1, 0, (x1 - cx1) / rx, (y1 - cy1) / ry)
        var delta = angle((x1 - cx1) / rx, (y1 - cy1) / ry, (-x1 - cx1) / rx, (-y1 - cy1) / ry)
        if !sweep, delta > 0 { delta -= 2 * .pi } else if sweep, delta < 0 { delta += 2 * .pi }
        let segments = max(1, Int(ceil(abs(delta) / (.pi / 2))))
        let step = delta / CGFloat(segments)
        let k = 4.0 / 3.0 * tan(step / 4)
        var t = theta1
        func point(_ a: CGFloat) -> CGPoint {
            let x = rx * cos(a), y = ry * sin(a)
            return CGPoint(x: cx + cosP * x - sinP * y, y: cy + sinP * x + cosP * y)
        }
        func derivative(_ a: CGFloat) -> CGPoint {
            let x = -rx * sin(a), y = ry * cos(a)
            return CGPoint(x: cosP * x - sinP * y, y: sinP * x + cosP * y)
        }
        for _ in 0..<segments {
            let a = point(t), b = point(t + step), da = derivative(t), db = derivative(t + step)
            path.addCurve(to: b, control1: CGPoint(x: a.x + k * da.x, y: a.y + k * da.y),
                          control2: CGPoint(x: b.x - k * db.x, y: b.y - k * db.y))
            t += step
        }
    }
}

/// One Lucide icon as layers: its parts as shape layers in a 24-unit box,
/// stroked 2 units wide with round ends, as Lucide draws them.
final class LucideLayer: CALayer {
    let iconName: String
    private let box = CALayer()
    private(set) var partLayers: [String: CAShapeLayer] = [:]
    private var shapeLayers: [CAShapeLayer] = []

    var tint: CGColor = Palette.ink.cgColor {
        didSet { for l in shapeLayers { l.strokeColor = tint } }
    }

    init?(name: String, size: CGFloat, lineWidth: CGFloat = 2) {
        guard let parts = Lucide.parts(name) else { return nil }
        iconName = name
        super.init()
        bounds = CGRect(x: 0, y: 0, width: size, height: size)
        box.bounds = CGRect(x: 0, y: 0, width: 24, height: 24)
        box.isGeometryFlipped = true
        addSublayer(box)
        setNeedsLayout()
        for part in parts {
            let l = CAShapeLayer()
            l.bounds = CGRect(x: 0, y: 0, width: 24, height: 24)
            l.anchorPoint = CGPoint(x: part.origin.x / 24, y: part.origin.y / 24)
            l.position = part.origin
            l.path = Lucide.cgPath(part.shapes)
            l.fillColor = nil
            l.strokeColor = tint
            l.lineWidth = part.lineWidth ?? lineWidth
            l.lineCap = .round
            l.lineJoin = .round
            if part.hidden { l.opacity = 0 }
            if let clip = part.clip {
                let holder = CALayer()
                holder.frame = CGRect(x: 0, y: 0, width: 24, height: 24)
                let mask = CAShapeLayer()
                mask.path = Lucide.cgPath([clip])
                holder.mask = mask
                holder.addSublayer(l)
                box.addSublayer(holder)
            } else {
                box.addSublayer(l)
            }
            partLayers[part.id] = l
            shapeLayers.append(l)
        }
        layoutBox()
    }

    override init(layer: Any) {
        iconName = (layer as? LucideLayer)?.iconName ?? ""
        super.init(layer: layer)
    }

    required init?(coder: NSCoder) { fatalError("not used") }

    override func layoutSublayers() {
        super.layoutSublayers()
        layoutBox()
    }

    private func layoutBox() {
        let s = min(bounds.width, bounds.height) / 24
        // SVG's y goes down: the box flips unless the layers above already
        // do (a flipped view, the canvas's seam layer).
        box.isGeometryFlipped = !contentsAreFlipped()
        box.position = CGPoint(x: bounds.midX, y: bounds.midY)
        box.setAffineTransform(CGAffineTransform(scaleX: s, y: s))
        for l in shapeLayers { l.contentsScale = contentsScale }
    }

    /// The icon's own motion, once; nothing when the Mac asks for less motion.
    func play() {
        guard !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion else { return }
        LucideMotion.play(iconName, on: self)
    }

    func part(_ id: String) -> CAShapeLayer? { partLayers[id] }
}

/// The motions, keyframe for keyframe as the page showed them.
enum LucideMotion {
    static let out = CAMediaTimingFunction(controlPoints: 0.2, 0.8, 0.3, 1)
    static let io = CAMediaTimingFunction(controlPoints: 0.45, 0, 0.3, 1)
    static let inn = CAMediaTimingFunction(controlPoints: 0.6, 0, 0.9, 0.45)
    static let lin = CAMediaTimingFunction(name: .linear)

    static func t(_ x: CGFloat = 0, _ y: CGFloat = 0) -> CATransform3D { CATransform3DMakeTranslation(x, y, 0) }
    static func s(_ x: CGFloat, _ y: CGFloat? = nil) -> CATransform3D { CATransform3DMakeScale(x, y ?? x, 1) }
    static func r(_ deg: CGFloat) -> CATransform3D { CATransform3DMakeRotation(deg * .pi / 180, 0, 0, 1) }
    static func tr(_ x: CGFloat, _ y: CGFloat, _ deg: CGFloat) -> CATransform3D { CATransform3DRotate(t(x, y), deg * .pi / 180, 0, 0, 1) }
    static func ty(_ y: CGFloat, sy: CGFloat) -> CATransform3D { CATransform3DScale(t(0, y), 1, sy, 1) }

    /// Keyframes: (time 0…1, value, easing to the next).
    typealias Key = (CGFloat, Any, CAMediaTimingFunction)

    static func run(_ layer: CALayer?, _ keyPath: String, _ keys: [Key], ms: Double, delay: Double = 0) {
        guard let layer else { return }
        let a = CAKeyframeAnimation(keyPath: keyPath)
        a.values = keys.map { $0.1 is CATransform3D ? NSValue(caTransform3D: $0.1 as! CATransform3D) : $0.1 }
        a.keyTimes = keys.map { NSNumber(value: Double($0.0)) }
        a.timingFunctions = keys.dropLast().map(\.2)
        a.duration = ms / 1000
        if delay > 0 {
            a.beginTime = layer.convertTime(CACurrentMediaTime(), from: nil) + delay / 1000
            a.fillMode = .backwards
        }
        layer.add(a, forKey: "lucide.\(keyPath)")
    }

    static func play(_ name: String, on icon: LucideLayer) {
        let p = { (id: String) in icon.part(id) }
        let T = "transform"
        switch name {
        case "x":
            run(p("x"), T, [(0, s(1), out), (0.45, s(1.12), io), (0.78, s(0.985), io), (1, s(1), lin)], ms: 320)
        case "lock":
            run(p("sh"), T, [(0, tr(0, 0, 0), out), (0.3, tr(0, -2.2, -14), lin), (0.5, tr(0, -2.2, -14), inn),
                             (0.72, tr(0, 0.4, 0), out), (0.86, tr(0, -0.15, 0), io), (1, tr(0, 0, 0), lin)], ms: 600)
            run(p("body"), T, [(0, t(), lin), (0.7, t(), out), (0.78, t(0, 0.6), io), (1, t(), lin)], ms: 600)
        case "chevron-left", "chevron-right":
            let d: CGFloat = name == "chevron-left" ? -26 : 26
            icon.masksToBounds = true
            run(p("c"), T, [(0, t(), inn), (0.42, t(d), lin), (0.4201, t(-d), out), (1, t(), lin)], ms: 480)
        case "chevron-down", "chevron-up":
            let d: CGFloat = name == "chevron-down" ? 3.5 : -3.5
            run(p("c"), T, [(0, ty(0, sy: 1), out), (0.4, ty(d, sy: 0.82), io), (1, ty(0, sy: 1), lin)], ms: 380)
        case "plus":
            run(p("p"), T, [(0, s(1), out), (0.45, s(1.2), io), (0.78, s(0.97), io), (1, s(1), lin)], ms: 340)
        case "image-plus":
            // The plus arrives beside the picture.
            run(p("plus"), T, [(0, s(1), out), (0.45, s(1.3), io), (0.78, s(0.96), io), (1, s(1), lin)], ms: 360)
        case "minus":
            run(p("m"), T, [(0, s(1), out), (0.45, s(0.74), io), (0.78, s(1.03), io), (1, s(1), lin)], ms: 340)
        case "search":
            let radius: CGFloat = 1.5
            let keys: [Key] = (0...12).map { i in
                let a = CGFloat(i) / 12 * 2 * .pi
                return (CGFloat(i) / 12, t(-radius + radius * cos(a), -radius * sin(a)), io)
            }
            run(p("s"), T, keys, ms: 600)
        case "folder":
            run(p("closed"), "opacity", [(0, 1, lin), (0.16, 0, lin), (0.66, 0, lin), (0.82, 1, lin), (1, 1, lin)], ms: 560)
            run(p("open"), "opacity", [(0, 0, lin), (0.16, 1, lin), (0.66, 1, lin), (0.82, 0, lin), (1, 0, lin)], ms: 560)
        case "check":
            // The stroke runs off its end, then is written again from its start.
            run(p("ck"), "strokeStart", [(0, 0, inn), (0.32, 1, lin), (0.38, 0, lin), (1, 0, lin)], ms: 480)
            run(p("ck"), "strokeEnd", [(0, 1, lin), (0.32, 1, lin), (0.38, 0, out), (1, 1, lin)], ms: 480)
        case "history":
            // Time runs back: the arrow swings back and returns, the hands go round once backwards.
            run(p("ring"), T, [(0, r(0), out), (0.4, r(-38), io), (1, r(0), lin)], ms: 640)
            run(p("hands"), T, [(0, r(0), inn), (0.25, r(-90), lin), (0.5, r(-180), lin), (0.75, r(-270), out), (1, r(-360), lin)], ms: 640)
        case "reply":
            // The arrow goes back to the words replied to and returns (17.12: it stood still).
            run(p("head"), T, [(0, t(), out), (0.4, t(-2.6), io), (0.74, t(0.5), io), (1, t(), lin)], ms: 440)
            run(p("stem"), T, [(0, t(), out), (0.4, t(-1.1), io), (0.74, t(0.2), io), (1, t(), lin)], ms: 440)
        case "copy":
            run(p("f"), T, [(0, t(), out), (0.4, t(1.5, 1.5), io), (1, t(), lin)], ms: 380)
            run(p("b"), T, [(0, t(), out), (0.4, t(-1.2, -1.2), io), (1, t(), lin)], ms: 380)
        case "clipboard-paste":
            run(p("clip"), T, [(0, t(), out), (0.3, t(0, 0.7), io), (0.6, t(), lin), (1, t(), lin)], ms: 440)
            run(p("a"), T, [(0, t(), io), (0.35, t(-2.6), out), (0.72, t(1), io), (1, t(), lin)], ms: 440)
        case "scissors":
            run(p("a"), T, [(0, r(0), io), (0.22, r(-16), io), (0.46, r(0), io), (0.7, r(-16), io), (1, r(0), lin)], ms: 560)
            run(p("b"), T, [(0, r(0), io), (0.22, r(16), io), (0.46, r(0), io), (0.7, r(16), io), (1, r(0), lin)], ms: 560)
        case "text-select":
            run(p("fr"), T, [(0, s(1), out), (0.4, s(1.07), io), (1, s(1), lin)], ms: 420)
            let ink = icon.tint, blue = Palette.secondary.cgColor
            for (i, id) in ["l1", "l2", "l3"].enumerated() {
                run(p(id), "strokeColor", [(0, ink, out), (0.3, blue, lin), (0.7, blue, io), (1, ink, lin)], ms: 360, delay: Double(i) * 70)
            }
        case "a-arrow-up", "a-arrow-down":
            let up = name == "a-arrow-up"
            run(p("A"), T, [(0, s(1), out), (0.45, s(up ? 1.14 : 0.86), io), (1, s(1), lin)], ms: 380)
            run(p("ar"), T, [(0, t(), out), (0.4, t(0, up ? -2.2 : 2.2), io), (1, t(), lin)], ms: 380)
        case "file-code":
            // The brackets open a little and close again.
            run(p("L"), T, [(0, t(), out), (0.4, t(-1.4), io), (1, t(), lin)], ms: 420)
            run(p("R"), T, [(0, t(), out), (0.4, t(1.4), io), (1, t(), lin)], ms: 420)
        case "scroll-text":
            // Its lines are written again, one after the other.
            let D = 520.0, erase = 100.0
            for (i, id) in ["l1", "l2"].enumerated() {
                let s0 = CGFloat((erase + 90 * Double(i)) / D), e0 = CGFloat((erase + 90 * Double(i) + 160) / D)
                run(p(id), "strokeEnd", [(0, 1, inn), (CGFloat(erase / D), 0, lin), (s0, 0, out), (e0, 1, lin), (1, 1, lin)], ms: D)
            }
        case "globe":
            // The meridian turns once round the globe's axis.
            run(p("mer"), T, [(0, s(1, 1), io), (0.25, s(0.05, 1), lin), (0.5, s(-1, 1), io), (0.75, s(0.05, 1), lin), (1, s(1, 1), lin)], ms: 700)
        case "notepad-text":
            let D = 560.0, erase = 110.0
            for (i, id) in ["l1", "l2", "l3"].enumerated() {
                let s0 = CGFloat((erase + 80 * Double(i)) / D), e0 = CGFloat((erase + 80 * Double(i) + 150) / D)
                run(p(id), "strokeEnd", [(0, 1, inn), (CGFloat(erase / D), 0, lin), (s0, 0, out), (e0, 1, lin), (1, 1, lin)], ms: D)
            }
        case "square-terminal":
            run(p("pr"), T, [(0, t(), out), (0.2, t(1.2), io), (0.45, t(), lin), (1, t(), lin)], ms: 680)
            run(p("cu"), "opacity", [(0, 1, lin), (0.12, 1, lin), (0.14, 0, lin), (0.36, 0, lin), (0.38, 1, lin), (0.6, 1, lin),
                                     (0.62, 0, lin), (0.84, 0, lin), (0.86, 1, lin), (1, 1, lin)], ms: 680)
        case "laptop-minimal":
            run(p("gl"), T, [(0, t(-8), io), (0.2, t(-3.2), io), (0.8, t(11.2), io), (1, t(16), lin)], ms: 600)
            run(p("gl"), "opacity", [(0, 0, io), (0.2, 0.6, io), (0.8, 0.6, io), (1, 0, lin)], ms: 600)
        case "share":
            icon.masksToBounds = true
            run(p("ar"), T, [(0, t(), out), (0.16, t(0, 1.2), inn), (0.5, t(0, -26), lin), (0.56, t(0, -26), out), (1, t(), lin)], ms: 620)
            run(p("box"), T, [(0, t(), out), (0.16, t(0, 0.8), io), (0.4, t(), lin), (1, t(), lin)], ms: 620)
        case "square-arrow-out-up-right":
            run(p("ar"), T, [(0, t(), out), (0.4, t(2.4, -2.4), io), (0.75, t(-0.3, 0.3), io), (1, t(), lin)], ms: 400)
        case "question-mark":
            run(p("q"), T, [(0, r(0), out), (0.3, r(-16), io), (0.62, r(10), io), (0.84, r(-3), io), (1, r(0), lin)], ms: 560)
        case "moon":
            run(p("m"), T, [(0, r(0), io), (0.35, r(-18), io), (0.7, r(7), io), (1, r(0), lin)], ms: 640)
        case "link-2":
            run(p("L"), T, [(0, t(), io), (0.35, t(-1.8), out), (0.7, t(0.5), io), (1, t(), lin)], ms: 420)
            run(p("R"), T, [(0, t(), io), (0.35, t(1.8), out), (0.7, t(-0.5), io), (1, t(), lin)], ms: 420)
            run(p("M"), T, [(0, s(1, 1), io), (0.35, s(0.45, 1), out), (0.7, s(1.06, 1), io), (1, s(1, 1), lin)], ms: 420)
        case "sun":
            run(p("r"), T, [(0, r(0), io), (1, r(45), lin)], ms: 600)
            run(p("c"), T, [(0, s(1), out), (0.45, s(1.14), io), (1, s(1), lin)], ms: 600)
        default:
            break
        }
    }
}

/// A view around a LucideLayer: placed by frame, tinted, played on demand.
final class LucideIconView: NSView {
    let icon: LucideLayer

    init?(name: String, size: CGFloat, tint: NSColor, lineWidth: CGFloat = 2) {
        guard let icon = LucideLayer(name: name, size: size, lineWidth: lineWidth) else { return nil }
        self.icon = icon
        super.init(frame: NSRect(x: 0, y: 0, width: size, height: size))
        wantsLayer = true
        layer?.masksToBounds = false
        icon.tint = tint.cgColor
        layer?.addSublayer(icon)
    }

    required init?(coder: NSCoder) { fatalError("not used") }

    var tint: NSColor = Palette.ink { didSet { icon.tint = tint.cgColor } }

    override func layout() {
        super.layout()
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        icon.frame = bounds
        icon.contentsScale = window?.backingScaleFactor ?? 2
        CATransaction.commit()
    }

    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    func play() { icon.play() }
}
