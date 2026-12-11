import AppKit
import QuartzCore

/// A soft light at the edge of the screen toward a window that waits for the
/// person beyond it (0.4.197: "едва-едва намекало, что там где-то
/// тебя ждёт терминал"). Narrow along the edge, blurred, slowly breathing; the
/// name shows under the pointer, a click flies there. Settings > Edge Glow:
/// on for a new person from 0.4.344 (`Onboarding.prepareAtLaunch`), off for
/// a Mac that had Qeepl before and never turned it on.
enum EdgeGlow {
    static let defaultsKey = "canvas.edgeGlow"

    static var enabled: Bool {
        get { UserDefaults.standard.bool(forKey: defaultsKey) }
        set { UserDefaults.standard.set(newValue, forKey: defaultsKey) }
    }

    /// The looks from the variants page (red since 29.11), `edgeGlow.style` 1…6.
    struct Style: Equatable {
        /// Along the edge, and how far into the screen the light reaches.
        var length: CGFloat
        var depth: CGFloat
        /// How far the light fades out past its shape.
        var blur: CGFloat
        var alpha: CGFloat
        /// Breath: from `low` of the light to all of it and back.
        var low: CGFloat
        var period: CFTimeInterval
        /// Lies flat on the edge and fades inward, ends melting along it.
        var hug = false
    }

    static let styles: [Style] = [
        Style(length: 160, depth: 9, blur: 5, alpha: 0.8, low: 0.35, period: 2.6),
        Style(length: 200, depth: 13, blur: 9, alpha: 0.6, low: 0.35, period: 3),
        Style(length: 300, depth: 16, blur: 13, alpha: 0.45, low: 0.4, period: 3.6),
        Style(length: 380, depth: 20, blur: 18, alpha: 0.32, low: 0.45, period: 4.2),
        Style(length: 280, depth: 14, blur: 2, alpha: 0.6, low: 0.35, period: 3.2, hug: true),
        Style(length: 440, depth: 20, blur: 2, alpha: 0.42, low: 0.4, period: 4, hug: true),
    ]
    static let styleKey = "canvas.edgeGlowStyle"
    /// My pick; `defaults write com.empq.qeepl canvas.edgeGlowStyle N` tries another.
    static var style: Style {
        let n = UserDefaults.standard.integer(forKey: styleKey)
        return styles[(1...styles.count).contains(n) ? n - 1 : chosen - 1]
    }
    static let chosen = 2
    /// Red like the frame of a window that waits (29.11: blue before).
    static var tint: NSColor { Palette.alert }

    enum Side: Equatable { case left, right, top, bottom }

    struct Spot: Equatable {
        var id: String
        var title: String
        var side: Side
        /// Where on that edge, in view coordinates (y on left/right, x on top/bottom).
        var along: CGFloat
        /// From the screen's middle to the window's, in view points.
        var distance: CGFloat
    }

    /// Where the light goes for a window at `rect` (view coordinates), or nil
    /// when the window is on screen.
    static func spot(id: String, title: String, rect: NSRect, in bounds: NSRect) -> Spot? {
        guard !bounds.insetBy(dx: 40, dy: 40).intersects(rect) else { return nil }
        let c = CGPoint(x: bounds.midX, y: bounds.midY)
        let dx = rect.midX - c.x, dy = rect.midY - c.y
        guard dx != 0 || dy != 0 else { return nil }
        let tx = dx > 0 ? (bounds.maxX - c.x) / dx : dx < 0 ? (bounds.minX - c.x) / dx : .infinity
        let ty = dy > 0 ? (bounds.maxY - c.y) / dy : dy < 0 ? (bounds.minY - c.y) / dy : .infinity
        let vertical = abs(tx) < abs(ty)
        let t = min(abs(tx), abs(ty))
        let p = CGPoint(x: c.x + dx * t, y: c.y + dy * t)
        // AppKit's y grows upward: a window above the screen is at larger y.
        let side: Side = vertical ? (dx > 0 ? .right : .left) : (dy > 0 ? .top : .bottom)
        return Spot(id: id, title: title, side: side, along: vertical ? p.y : p.x, distance: hypot(dx, dy))
    }
}

/// The overlay that draws the lights over the canvas. Only the strips along
/// the edges where a light is take the mouse; everything else passes through.
final class EdgeGlowView: NSView {
    var onSelect: ((String) -> Void)?
    private(set) var spots: [EdgeGlow.Spot] = []
    private var layersByID: [String: CALayer] = [:]
    private var hitRects: [(id: String, rect: NSRect)] = []
    private let label = NSTextField(labelWithString: "")
    private let labelBox = NSView()

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        labelBox.wantsLayer = true
        labelBox.layer?.backgroundColor = Palette.shade.withAlphaComponent(0.62).cgColor
        labelBox.layer?.cornerRadius = 10
        labelBox.isHidden = true
        label.font = .systemFont(ofSize: 12)
        label.textColor = Palette.ink.withAlphaComponent(0.86)
        labelBox.addSubview(label)
        addSubview(labelBox)
    }

    required init?(coder: NSCoder) { fatalError("not used") }

    override func hitTest(_ point: NSPoint) -> NSView? {
        let local = convert(point, from: superview)
        return hitRects.contains(where: { $0.rect.contains(local) }) ? self : nil
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        trackingAreas.forEach(removeTrackingArea)
        for h in hitRects {
            addTrackingArea(NSTrackingArea(rect: h.rect, options: [.mouseEnteredAndExited, .mouseMoved, .activeAlways],
                                           owner: self, userInfo: ["id": h.id]))
        }
    }

    override func mouseEntered(with event: NSEvent) { showLabel(at: convert(event.locationInWindow, from: nil)) }
    override func mouseMoved(with event: NSEvent) { showLabel(at: convert(event.locationInWindow, from: nil)) }
    override func mouseExited(with event: NSEvent) { labelBox.isHidden = true }
    override func mouseDown(with event: NSEvent) {
        let p = convert(event.locationInWindow, from: nil)
        if let h = hitRects.first(where: { $0.rect.contains(p) }) {
            labelBox.isHidden = true
            onSelect?(h.id)
        }
    }

    private func showLabel(at p: NSPoint) {
        guard let h = hitRects.first(where: { $0.rect.contains(p) }),
              let s = spots.first(where: { $0.id == h.id }) else { labelBox.isHidden = true; return }
        label.stringValue = s.title
        label.sizeToFit()
        let size = NSSize(width: label.frame.width + 18, height: 22)
        label.frame.origin = NSPoint(x: 9, y: (size.height - label.frame.height) / 2)
        let inset = EdgeGlow.style.depth + 16
        var o: NSPoint
        switch s.side {
        case .left: o = NSPoint(x: inset, y: s.along - size.height / 2)
        case .right: o = NSPoint(x: bounds.maxX - inset - size.width, y: s.along - size.height / 2)
        case .top: o = NSPoint(x: s.along - size.width / 2, y: bounds.maxY - inset - size.height)
        case .bottom: o = NSPoint(x: s.along - size.width / 2, y: inset)
        }
        o.x = max(6, min(bounds.maxX - size.width - 6, o.x))
        o.y = max(6, min(bounds.maxY - size.height - 6, o.y))
        labelBox.frame = NSRect(origin: o, size: size)
        labelBox.isHidden = false
    }

    private var shownStyle: EdgeGlow.Style?

    func show(_ new: [EdgeGlow.Spot]) {
        let style = EdgeGlow.style
        guard new != spots || layersByID.count != new.count || style != shownStyle else { return }
        if style != shownStyle {
            // Another look: the layers are built for one, start over.
            layersByID.values.forEach { $0.removeFromSuperlayer() }
            layersByID = [:]
            shownStyle = style
        }
        spots = new
        var keep = Set<String>()
        hitRects = []
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        for s in new {
            keep.insert(s.id)
            let length = style.length, alpha = style.alpha, d = style.depth, b = style.blur
            let vertical = s.side == .left || s.side == .right
            // Whole on screen along its edge.
            let along = vertical ? max(length / 2 + 6, min(bounds.height - length / 2 - 6, s.along))
                                 : max(length / 2 + 6, min(bounds.width - length / 2 - 6, s.along))
            let layer = layersByID[s.id] ?? makeLayer(style)
            layersByID[s.id] = layer
            let frame: NSRect
            if style.hug {
                // Flat on the edge, fading inward; the ends melt along it.
                frame = switch s.side {
                case .left: NSRect(x: 0, y: along - length / 2, width: d, height: length)
                case .right: NSRect(x: bounds.maxX - d, y: along - length / 2, width: d, height: length)
                case .top: NSRect(x: along - length / 2, y: bounds.maxY - d, width: length, height: d)
                case .bottom: NSRect(x: along - length / 2, y: 0, width: length, height: d)
                }
            } else {
                // A soft spot centered on the edge, its fade widened by the blur.
                let w = (vertical ? d * 2 : length) + b * 2, h = (vertical ? length : d * 2) + b * 2
                frame = switch s.side {
                case .left: NSRect(x: -d - b, y: along - h / 2, width: w, height: h)
                case .right: NSRect(x: bounds.maxX - d - b, y: along - h / 2, width: w, height: h)
                case .top: NSRect(x: along - w / 2, y: bounds.maxY - d - b, width: w, height: h)
                case .bottom: NSRect(x: along - w / 2, y: -d - b, width: w, height: h)
                }
            }
            layer.frame = frame
            layer.contentsScale = window?.backingScaleFactor ?? 2
            layer.contents = EdgeGlow.image(style: style, side: s.side, size: frame.size, alpha: alpha,
                                            scale: layer.contentsScale)
            let strip: NSRect = switch s.side {
            case .left: NSRect(x: 0, y: along - length / 2, width: 40, height: length)
            case .right: NSRect(x: bounds.maxX - 40, y: along - length / 2, width: 40, height: length)
            case .top: NSRect(x: along - length / 2, y: bounds.maxY - 40, width: length, height: 40)
            case .bottom: NSRect(x: along - length / 2, y: 0, width: length, height: 40)
            }
            hitRects.append((s.id, strip))
        }
        for (id, l) in layersByID where !keep.contains(id) {
            l.removeFromSuperlayer()
            layersByID[id] = nil
        }
        CATransaction.commit()
        if !hitRects.contains(where: { $0.rect.contains(labelBox.frame.center) }) { labelBox.isHidden = true }
        window?.invalidateCursorRects(for: self)
        updateTrackingAreas()
    }

    private func makeLayer(_ style: EdgeGlow.Style) -> CALayer {
        let l = CALayer()
        let breath = CABasicAnimation(keyPath: "opacity")
        breath.fromValue = style.low
        breath.toValue = 1
        breath.duration = style.period / 2
        breath.autoreverses = true
        breath.repeatCount = .infinity
        breath.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
        l.add(breath, forKey: "breath")
        layer?.insertSublayer(l, below: labelBox.layer)
        return l
    }
}

extension EdgeGlow {
    private static var images: [String: CGImage] = [:]

    /// The light drawn once per look, edge and size (a radial
    /// CAGradientLayer came out as a hard solid spot on screen).
    static func image(style: Style, side: Side, size: CGSize, alpha: CGFloat, scale: CGFloat) -> CGImage? {
        let key = "\(style.length)-\(style.depth)-\(style.hug)-\(side)-\(Int(size.width))x\(Int(size.height))-\(alpha)-\(scale)"
        if let cached = images[key] { return cached }
        let w = max(1, Int(size.width * scale)), h = max(1, Int(size.height * scale))
        guard let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0,
                                  space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        let c = tint.usingColorSpace(.sRGB) ?? tint
        let col = { (a: CGFloat) in CGColor(srgbRed: c.redComponent, green: c.greenComponent, blue: c.blueComponent, alpha: a) } // color: data
        let fw = CGFloat(w), fh = CGFloat(h)
        if style.hug {
            let inward = CGGradient(colorsSpace: nil, colors: [col(alpha), col(alpha * 0.4), col(0)] as CFArray,
                                    locations: [0, 0.45, 1])!
            let (from, to): (CGPoint, CGPoint) = switch side {
            case .left: (CGPoint(x: 0, y: 0), CGPoint(x: fw, y: 0))
            case .right: (CGPoint(x: fw, y: 0), CGPoint(x: 0, y: 0))
            case .top: (CGPoint(x: 0, y: fh), CGPoint(x: 0, y: 0))
            case .bottom: (CGPoint(x: 0, y: 0), CGPoint(x: 0, y: fh))
            }
            ctx.drawLinearGradient(inward, start: from, end: to, options: [])
            // The ends melt: keep the middle, fade both ends to nothing.
            let ends = CGGradient(colorsSpace: nil,
                                  colors: [Palette.shade.withAlphaComponent(0).cgColor, Palette.shade.cgColor,
                                           Palette.shade.cgColor, Palette.shade.withAlphaComponent(0).cgColor] as CFArray,
                                  locations: [0, 0.3, 0.7, 1])!
            ctx.setBlendMode(.destinationIn)
            let vertical = side == .left || side == .right
            ctx.drawLinearGradient(ends, start: .zero, end: vertical ? CGPoint(x: 0, y: fh) : CGPoint(x: fw, y: 0), options: [])
        } else {
            // An ellipse filling the image: a circle squeezed by the aspect.
            let spot = CGGradient(colorsSpace: nil, colors: [col(alpha), col(alpha * 0.45), col(0)] as CFArray,
                                  locations: [0, 0.4, 1])!
            ctx.translateBy(x: fw / 2, y: fh / 2)
            ctx.scaleBy(x: 1, y: fh / fw)
            ctx.drawRadialGradient(spot, startCenter: .zero, startRadius: 0, endCenter: .zero, endRadius: fw / 2, options: [])
        }
        guard let image = ctx.makeImage() else { return nil }
        if images.count > 64 { images = [:] }
        images[key] = image
        return image
    }
}

private extension NSRect {
    var center: NSPoint { NSPoint(x: midX, y: midY) }
}

extension CanvasViewController {
    func setupEdgeGlow() {
        edgeGlow.frame = view.bounds
        edgeGlow.autoresizingMask = [.width, .height]
        edgeGlow.onSelect = { [weak self] id in
            guard let self, let w = self.canvasWindows.first(where: { $0.id == id }) else { return }
            self.flyToWindow(w)
        }
        view.addSubview(edgeGlow, positioned: .below, relativeTo: askDeck)
    }

    /// On every camera move and once a second: a light toward each window
    /// off screen that waits for the person: one that asks, a note with an
    /// open poll, and one that finished (its red frame, 29.11: the finished
    /// ones got no light).
    func updateEdgeGlow() {
        guard EdgeGlow.enabled, !isRestoring else {
            if !edgeGlow.spots.isEmpty { edgeGlow.show([]) }
            edgeGlow.isHidden = true
            return
        }
        edgeGlow.isHidden = false
        var spots: [EdgeGlow.Spot] = []
        for w in canvasWindows where !w.isClosing && !w.isLocked && Self.waitsForPerson(w) {
            let rect = view.convert(w.frame, from: worldView)
            if let s = EdgeGlow.spot(id: w.id, title: w.title, rect: rect, in: view.bounds) { spots.append(s) }
        }
        // The nearest five; more would be noise at the edges.
        spots.sort { $0.distance < $1.distance }
        edgeGlow.show(Array(spots.prefix(5)))
    }

    /// Whatever wants a look: the window's attention (asks, finished, an
    /// open poll) or an agent asking right now.
    static func waitsForPerson(_ w: CanvasWindowView) -> Bool {
        w.attention != nil || w.agentState == .asking
    }

    @objc func toggleEdgeGlowAction(_ sender: Any?) {
        EdgeGlow.enabled.toggle()
        Log.info("view", "edge glow \(EdgeGlow.enabled ? "on" : "off")")
        updateEdgeGlow()
    }
}
