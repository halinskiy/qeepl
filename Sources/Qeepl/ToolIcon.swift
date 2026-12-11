import AppKit
import QuartzCore

/// The four tool icons (Fluent, 0.4.138) and their hover motions, chosen on
/// the variants pages: the cursor flies out over its tip and
/// back (B), the hand waves calmly (A2), the selection's dashes march round
/// while the pointer stays (C), the letters morph through Didot and Futura
/// and back (B1). Every motion starts and ends in the icon's own shape.
///
/// Layers work in the icons' 24 x 24 box with y up; the SVG data (y down) is
/// flipped when it is read, so a clockwise SVG turn is a negative angle here.
@MainActor
final class ToolIcon {
    let tool: CanvasTool
    /// The round clip: a flight leaves the button through its edge.
    let layer = CALayer()
    private let box = CALayer()
    private var shapes: [CAShapeLayer] = []
    private(set) var main: CAShapeLayer!
    private var ghosts: [CAShapeLayer] = []
    private(set) var morph: CAShapeLayer?
    private(set) var contour: CAShapeLayer?
    private var handles: [CAShapeLayer] = []
    private var color = Palette.ink.withAlphaComponent(0.75).cgColor
    private var playing = false
    private var hovering = false

    static let restDash: CGFloat = 10
    static let dashPeriod: CGFloat = 14

    init(tool: CanvasTool, size: CGFloat) {
        self.tool = tool
        layer.frame = CGRect(x: 0, y: 0, width: size, height: size)
        layer.cornerRadius = size / 2
        layer.masksToBounds = true
        box.bounds = CGRect(x: 0, y: 0, width: 24, height: 24)
        box.position = CGPoint(x: size / 2, y: size / 2)
        box.transform = CATransform3DMakeScale(18 / 24, 18 / 24, 1)
        layer.addSublayer(box)
        switch tool {
        case .cursor:
            let path = SVGPath.cgPath(ToolIconArt.cursor)
            ghosts = [0.14, 0.32].map { _ in shape(path, anchor: CGPoint(x: 12, y: 12), opacity: 0) }
            main = shape(path, anchor: CGPoint(x: 12, y: 12))
        case .hand:
            // Turns at the wrist.
            main = shape(SVGPath.cgPath(ToolIconArt.hand), anchor: CGPoint(x: 13, y: 22))
        case .select:
            let c = CAShapeLayer()
            c.frame = box.bounds
            c.path = SVGPath.cgPath("M5 5H19V19H5Z")
            c.fillColor = nil
            c.lineWidth = 2
            c.lineCap = .round
            c.lineDashPattern = [6, 8]
            c.lineDashPhase = Self.restDash
            box.addSublayer(c)
            shapes.append(c)
            contour = c
            for (x, y) in [(5.0, 5.0), (19.0, 5.0), (19.0, 19.0), (5.0, 19.0)] {
                let h = CAShapeLayer()
                h.bounds = CGRect(x: 0, y: 0, width: 4, height: 4)
                h.position = CGPoint(x: x, y: 24 - y)
                h.path = CGPath(ellipseIn: h.bounds, transform: nil)
                box.addSublayer(h)
                shapes.append(h)
                handles.append(h)
            }
            main = c
        case .text:
            let rest = shape(SVGPath.cgPath(ToolIconArt.textA + " " + ToolIconArt.textB), anchor: CGPoint(x: 12, y: 12))
            rest.fillRule = .evenOdd
            main = rest
            let m = shape(Self.morphPath(0), anchor: CGPoint(x: 12, y: 12), opacity: 0)
            m.fillRule = .evenOdd
            morph = m
        }
        setColor(color)
    }

    /// A shape in the box, turning and scaling about `anchor` (SVG units).
    private func shape(_ path: CGPath, anchor: CGPoint, opacity: Float = 1) -> CAShapeLayer {
        let s = CAShapeLayer()
        s.bounds = box.bounds
        s.anchorPoint = CGPoint(x: anchor.x / 24, y: (24 - anchor.y) / 24)
        s.position = CGPoint(x: anchor.x, y: 24 - anchor.y)
        s.path = path
        s.opacity = opacity
        box.addSublayer(s)
        shapes.append(s)
        return s
    }

    func setColor(_ c: CGColor) {
        color = c
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        for s in shapes {
            if s === contour { s.strokeColor = c } else { s.fillColor = c }
        }
        CATransaction.commit()
    }

    // MARK: Hover

    func hoverBegan() {
        hovering = true
        play()
    }

    func hoverEnded() { hovering = false }

    /// Once per hover; the selection keeps marching while the pointer stays.
    func play() {
        guard !playing, !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion else { return }
        playing = true
        CATransaction.begin()
        CATransaction.setCompletionBlock { [weak self] in
            guard let self else { return }
            self.playing = false
            if self.tool == .select, self.hovering { self.play() }
            if self.tool == .text { self.endMorph() }
        }
        switch tool {
        case .cursor: flyOut()
        case .hand: wave()
        case .select: march()
        case .text: morphFaces()
        }
        CATransaction.commit()
    }

    var isPlaying: Bool { playing }

    // MARK: Cursor: out over the tip, in from the other side (B)

    private func flyOut() {
        let T = 1.15
        func t(_ x: CGFloat, _ y: CGFloat, _ s: CGFloat) -> NSValue {
            var m = CATransform3DMakeTranslation(x, -y, 0)
            m = CATransform3DScale(m, s, s, 1)
            return NSValue(caTransform3D: m)
        }
        let values = [t(0, 0, 1), t(2.5, 3, 1.06), t(-15, -17, 0.75), t(15, 17, 0.75), t(-1.5, -1.8, 1.04), t(0, 0, 1)]
        let times: [NSNumber] = [0, 0.18, 0.45, 0.452, 0.82, 1]
        let fns = [CAMediaTimingFunction(name: .easeOut), CAMediaTimingFunction(controlPoints: 0.55, 0, 0.8, 0.2),
                   CAMediaTimingFunction(name: .linear), CAMediaTimingFunction(controlPoints: 0.3, 0, 0.2, 1),
                   CAMediaTimingFunction(name: .easeInEaseOut)]
        main.add(keyframes("transform", values, times, fns, T), forKey: "fly")
        // A fading trail a little behind it.
        for (i, g) in ghosts.reversed().enumerated() {
            let k: Float = i == 0 ? 0.32 : 0.14
            let group = CAAnimationGroup()
            group.animations = [keyframes("transform", values, times, fns, T),
                                keyframes("opacity", [0, k, k, k, k, 0].map { NSNumber(value: $0) }, times, fns, T)]
            group.duration = T
            group.beginTime = CACurrentMediaTime() + 0.045 * Double(i + 1)
            group.fillMode = .backwards
            g.add(group, forKey: "trail")
        }
    }

    // MARK: Hand: a calm wave that settles like a spring (A2)

    private func wave() {
        let T = 1.9, amp = 20.0, hz = 1.7, decay = 1.9, lift = 0.5, n = 60
        var values: [NSValue] = []
        for i in 0...n {
            let s = Double(i) / Double(n) * T
            let env = exp(-decay * s) * (1 - exp(-s / 0.07))
            let a = i == n ? 0 : amp * env * sin(2 * .pi * hz * s)
            let up = lift * env * abs(sin(2 * .pi * hz * s))
            var m = CATransform3DMakeTranslation(0, CGFloat(up), 0)
            m = CATransform3DRotate(m, CGFloat(-a * .pi / 180), 0, 0, 1)
            values.append(NSValue(caTransform3D: m))
        }
        let anim = CAKeyframeAnimation(keyPath: "transform")
        anim.values = values
        anim.duration = T
        anim.calculationMode = .linear
        main.add(anim, forKey: "wave")
    }

    // MARK: Selection: marching dashes, the handles nod as they pass (C)

    private func march() {
        guard let contour else { return }
        let T = 1.1
        let dash = CABasicAnimation(keyPath: "lineDashPhase")
        dash.fromValue = Self.restDash
        dash.toValue = Self.restDash - Self.dashPeriod * 2
        dash.duration = T
        dash.timingFunction = CAMediaTimingFunction(name: .linear)
        contour.add(dash, forKey: "march")
        for (i, h) in handles.enumerated() {
            let nod = CAKeyframeAnimation(keyPath: "transform.scale")
            nod.values = [1, 1.3, 1]
            nod.duration = 0.32
            nod.beginTime = CACurrentMediaTime() + T / 4 * Double(i)
            nod.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
            h.add(nod, forKey: "nod")
        }
    }

    // MARK: Text: Fluent, Didot, Futura, Fluent, point by point (B1)

    static func morphPath(_ face: Int) -> CGPath {
        let path = CGMutablePath()
        for contour in ToolIconArt.morphFaces[face].split(separator: "|") {
            let v = contour.split(separator: " ").compactMap { Double($0) }
            guard v.count >= 4 else { continue }
            path.move(to: CGPoint(x: v[0], y: 24 - v[1]))
            for i in stride(from: 2, to: v.count - 1, by: 2) { path.addLine(to: CGPoint(x: v[i], y: 24 - v[i + 1])) }
            path.closeSubpath()
        }
        return path
    }

    private static let faces: [CGPath] = (0..<ToolIconArt.morphFaces.count).map { morphPath($0) }

    private func morphFaces() {
        guard let morph else { return }
        let move = 0.52, hold = 0.22, T = 3 * move + 2 * hold
        let f = Self.faces
        let values = [f[0], f[1], f[1], f[2], f[2], f[0]]
        var times: [Double] = [0]
        for d in [move, hold, move, hold, move] { times.append(times.last! + d) }
        let ease = CAMediaTimingFunction(controlPoints: 0.65, 0, 0.35, 1), lin = CAMediaTimingFunction(name: .linear)
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        main.opacity = 0
        morph.opacity = 1
        CATransaction.commit()
        morph.add(keyframes("path", values, times.map { NSNumber(value: $0 / T) }, [ease, lin, ease, lin, ease], T), forKey: "morph")
    }

    private func endMorph() {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        morph?.opacity = 0
        main.opacity = 1
        CATransaction.commit()
    }

    private func keyframes(_ key: String, _ values: [Any], _ times: [NSNumber], _ fns: [CAMediaTimingFunction], _ T: Double) -> CAKeyframeAnimation {
        let a = CAKeyframeAnimation(keyPath: key)
        a.values = values
        a.keyTimes = times
        a.timingFunctions = fns
        a.duration = T
        return a
    }
}

/// Absolute SVG path data (M L H V C Q Z, as svgpath's abs/unarc/unshort
/// writes it) into a CGPath flipped into a 24 x 24 box with y up.
enum SVGPath {
    static func cgPath(_ d: String) -> CGPath {
        let path = CGMutablePath()
        var tokens: [String] = []
        var cur = ""
        for ch in d {
            if ch.isLetter {
                if !cur.isEmpty { tokens.append(cur); cur = "" }
                tokens.append(String(ch))
            } else if ch == " " || ch == "," {
                if !cur.isEmpty { tokens.append(cur); cur = "" }
            } else if ch == "-", !cur.isEmpty, cur.last != "e" {
                tokens.append(cur); cur = "-"
            } else {
                cur.append(ch)
            }
        }
        if !cur.isEmpty { tokens.append(cur) }
        var i = 0, cmd: Character = "M"
        var p = CGPoint.zero
        func num() -> CGFloat { defer { i += 1 }; return CGFloat(Double(tokens[i]) ?? 0) }
        func pt() -> CGPoint { let x = num(), y = num(); return CGPoint(x: x, y: 24 - y) }
        while i < tokens.count {
            if let c = tokens[i].first, c.isLetter {
                cmd = c
                i += 1
                if cmd == "Z" || cmd == "z" { path.closeSubpath(); continue }
            }
            switch cmd {
            case "M": p = pt(); path.move(to: p); cmd = "L"
            case "L": p = pt(); path.addLine(to: p)
            case "H": p = CGPoint(x: num(), y: p.y); path.addLine(to: p)
            case "V": p = CGPoint(x: p.x, y: 24 - num()); path.addLine(to: p)
            case "C": let a = pt(), b = pt(); p = pt(); path.addCurve(to: p, control1: a, control2: b)
            case "Q": let a = pt(); p = pt(); path.addQuadCurve(to: p, control: a)
            default: i += 1
            }
        }
        return path
    }
}
