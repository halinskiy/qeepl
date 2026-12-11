import AppKit
import QuartzCore

/// What a toast tells: it picks the icon, the light under the bar and the
/// colour of its button.
enum ToastKind: String {
    case info, success, progress, action, error

    var color: NSColor {
        switch self {
        case .success: Palette.success.dark
        case .progress: Palette.neutral(0xF2F2F4)
        case .action: Palette.action(light: false)
        case .info: Palette.secondary(light: false)
        case .error: Palette.error.dark
        }
    }

    /// The light from the bottom edge; a white one is quieter.
    var glowAlpha: CGFloat { self == .progress ? 0.16 : 0.34 }
}

/// A button on the right of the bar; it runs and the toast goes.
struct ToastButton {
    let title: String
    var quiet = false
    let action: () -> Void
}

/// Status and notices at the bottom of the canvas (0.4.341): a glass bar in
/// the middle and, under it, light of the toast's colour rising from the
/// screen edge. The words float up one by one, a progress fills the whole
/// bar. One at a time: a new toast takes the bar over, a progress that moves
/// on only moves its fill. A nil duration keeps it until replaced.
final class Toast {
    static let shared = Toast()

    /// The canvas's own things along the bottom (the deck of questions, the
    /// minimap, side panels), in the host's coordinates: the bar keeps clear
    /// of them.
    var chrome: (() -> [NSRect])?

    private weak var host: NSView?
    private(set) var bar: ToastBar?
    private(set) var glow: ToastGlowView?
    private var hideTimer: Timer?
    private var hideAfter: TimeInterval?
    private(set) var isLeaving = false
    private(set) var text: String?
    private(set) var kind: ToastKind = .info

    static let bottomGap: CGFloat = 26
    static let sideGap: CGFloat = 16
    static let minWidth: CGFloat = 360
    static let maxWidth: CGFloat = 760

    func attach(to view: NSView) { host = view }

    var isShown: Bool { bar.map { !$0.isHidden } ?? false && !isLeaving }

    func show(_ text: String, kind: ToastKind = .info, duration: TimeInterval? = 3.5,
              progress: Double? = nil, button: ToastButton? = nil) {
        guard let host else { return }
        let wasShown = isShown
        // A progress that moves on keeps its words where they are.
        let movesOn = wasShown && kind == .progress && self.kind == .progress && self.text == text
            && button == nil && bar?.hasButton == false
        self.text = text
        self.kind = kind
        let bar = self.bar ?? makeBar()
        let glow = self.glow ?? makeGlow()
        if !wasShown {
            // In front of whatever came after the last toast (panels, cards).
            host.addSubview(glow, positioned: .above, relativeTo: nil)
            host.addSubview(bar, positioned: .above, relativeTo: nil)
        }
        if isLeaving { stopLeaving() }
        if movesOn {
            bar.setProgress(progress, animated: true)
        } else {
            let (title, detail) = Self.split(text)
            // A long text is cut to the bar; all of it is under the pointer.
            bar.toolTip = text
            let room = place(bar, width: nil)
            bar.fill(title: title, detail: detail, kind: kind, progress: progress,
                     button: button.map { b in
                         ToastButton(title: b.title, quiet: b.quiet) { [weak self] in
                             b.action()
                             self?.hide()
                         }
                     }, maxWidth: room)
            place(bar, width: bar.fittingWidth)
            bar.layoutSubtreeIfNeeded()
            glow.show(kind: kind, under: bar.frame, in: host, animated: wasShown)
            if wasShown { bar.animateWords() } else { enter(bar, glow) }
        }
        hideTimer?.invalidate()
        hideTimer = nil
        hideAfter = duration
        if let duration, !bar.isHovered { startTimer(duration) }
    }

    func hide() {
        hideTimer?.invalidate()
        hideTimer = nil
        guard let bar, let glow, !bar.isHidden, !isLeaving else { return }
        isLeaving = true
        let down = host?.isFlipped == true ? 1.0 : -1.0
        let reduced = AskDeckView.reducedMotion
        CATransaction.begin()
        CATransaction.setCompletionBlock { [weak self] in
            guard let self, self.isLeaving else { return }
            self.isLeaving = false
            bar.isHidden = true
            glow.isHidden = true
            bar.layer?.removeAllAnimations()
            glow.layer?.removeAllAnimations()
            self.text = nil
        }
        let fade = CABasicAnimation(keyPath: "opacity")
        fade.fromValue = 1
        fade.toValue = 0
        fade.duration = 0.3
        fade.timingFunction = CAMediaTimingFunction(name: .easeIn)
        Self.hold(fade)
        bar.layer?.add(fade, forKey: "leaveFade")
        if !reduced {
            let move = CABasicAnimation(keyPath: "transform")
            move.fromValue = NSValue(caTransform3D: CATransform3DIdentity)
            move.toValue = NSValue(caTransform3D: CATransform3DMakeTranslation(0, 30 * down, 0))
            move.duration = 0.4
            move.timingFunction = CAMediaTimingFunction(controlPoints: 0.5, 0, 0.75, 0)
            Self.hold(move)
            bar.layer?.add(move, forKey: "leaveMove")
        }
        let dim = CABasicAnimation(keyPath: "opacity")
        dim.fromValue = 1
        dim.toValue = 0
        dim.duration = 0.6
        Self.hold(dim)
        glow.layer?.add(dim, forKey: "leaveFade")
        CATransaction.commit()
    }

    /// The first words of a sentence are its title: "Docked: this Claude
    /// now follows the note" reads as "Docked" and the rest quieter.
    static func split(_ text: String) -> (String, String?) {
        for mark in [": ", ". "] {
            guard let r = text.range(of: mark) else { continue }
            let head = String(text[..<r.lowerBound])
            let tail = String(text[r.upperBound...]).trimmingCharacters(in: .whitespaces)
            // Not inside quotes: "New poll in “Qeepl: tasks”" is one title.
            let opened = head.filter { $0 == "\u{201C}" }.count != head.filter { $0 == "\u{201D}" }.count
                || head.filter { $0 == "\"" }.count % 2 == 1
            if head.count <= 40, !tail.isEmpty, !head.contains("://"), !opened { return (head, tail) }
        }
        return (text, nil)
    }

    // MARK: - Pieces

    private func makeBar() -> ToastBar {
        let bar = ToastBar()
        bar.isHidden = true
        bar.onHover = { [weak self] inside in
            guard let self else { return }
            if inside {
                self.hideTimer?.invalidate()
                self.hideTimer = nil
            } else if let after = self.hideAfter {
                self.startTimer(min(after, 1.6))
            }
        }
        self.bar = bar
        return bar
    }

    private func makeGlow() -> ToastGlowView {
        let glow = ToastGlowView()
        glow.isHidden = true
        self.glow = glow
        return glow
    }

    private func startTimer(_ after: TimeInterval) {
        hideTimer?.invalidate()
        hideTimer = Timer.scheduledTimer(withTimeInterval: after, repeats: false) { [weak self] _ in
            self?.hide()
        }
    }

    /// The free stretch of the bottom edge between the canvas's own things;
    /// the bar sits in the middle of the canvas when it fits there, in the
    /// middle of the free stretch otherwise. Returns the widest it may be.
    @discardableResult
    private func place(_ bar: ToastBar, width: CGFloat?) -> CGFloat {
        guard let host else { return Self.maxWidth }
        let b = host.bounds
        let y = host.isFlipped ? b.height - Self.bottomGap - ToastBar.height : Self.bottomGap
        let band = NSRect(x: b.minX, y: y, width: b.width, height: ToastBar.height)
        var left = b.minX + Self.sideGap, right = b.maxX - Self.sideGap
        for r in chrome?() ?? [] where r.intersects(band) {
            if r.midX < b.midX { left = max(left, r.maxX + Self.sideGap) } else { right = min(right, r.minX - Self.sideGap) }
        }
        let room = max(240, min(Self.maxWidth, right - left))
        guard let width else { return room }
        let w = min(room, max(Self.minWidth, width))
        var x = b.midX - w / 2
        if x < left || x + w > right { x = max(left, min(right - w, (left + right) / 2 - w / 2)) }
        bar.frame = NSRect(x: round(x), y: round(y), width: round(w), height: ToastBar.height)
        bar.autoresizingMask = host.isFlipped ? [.minXMargin, .maxXMargin, .minYMargin] : [.minXMargin, .maxXMargin, .maxYMargin]
        return room
    }

    private func enter(_ bar: ToastBar, _ glow: ToastGlowView) {
        bar.isHidden = false
        glow.isHidden = false
        bar.layer?.removeAllAnimations()
        let fade = CABasicAnimation(keyPath: "opacity")
        fade.fromValue = 0
        fade.toValue = 1
        fade.duration = 0.3
        bar.layer?.add(fade, forKey: "enterFade")
        if !AskDeckView.reducedMotion {
            let down = host?.isFlipped == true ? 1.0 : -1.0
            let spring = CASpringAnimation(keyPath: "transform")
            spring.fromValue = NSValue(caTransform3D: CATransform3DMakeTranslation(0, 24 * down, 0))
            spring.toValue = NSValue(caTransform3D: CATransform3DIdentity)
            spring.mass = 1
            spring.stiffness = 260
            spring.damping = 19
            spring.duration = spring.settlingDuration
            bar.layer?.add(spring, forKey: "enterMove")
        }
        bar.animateWords()
    }

    private func stopLeaving() {
        isLeaving = false
        bar?.layer?.removeAllAnimations()
        glow?.layer?.removeAllAnimations()
        bar?.isHidden = true
        glow?.isHidden = true
    }

    fileprivate static func hold(_ a: CAAnimation) {
        a.fillMode = .forwards
        a.isRemovedOnCompletion = false
    }
}

// MARK: - The bar

final class ToastBar: NSView {
    static let height: CGFloat = 54
    static let radius: CGFloat = 18

    var onHover: ((Bool) -> Void)?
    private(set) var isHovered = false
    private(set) var kind: ToastKind = .info
    private(set) var progress: Double?
    var hasButton: Bool { pill != nil }

    private let clip = NSView()
    private let glass = NSVisualEffectView()
    private let tint = NSView()
    private let fill = CAGradientLayer()
    private let edge = CALayer()
    private let rim = ToastRim()
    let icon = ToastIcon()
    private(set) var words: [DrawnLabel] = []
    private let percent = DrawnLabel()
    private(set) var pill: ToastPill?
    private var wordsWidth: CGFloat = 0

    static let titleFont = NSFont.systemFont(ofSize: 15, weight: .semibold)
    static let detailFont = NSFont.systemFont(ofSize: 14.5, weight: .regular)

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        layer?.shadowColor = Palette.shade.cgColor
        layer?.shadowOpacity = 0.6
        layer?.shadowRadius = 30
        layer?.shadowOffset = NSSize(width: 0, height: -24)

        clip.wantsLayer = true
        clip.layer?.cornerRadius = Self.radius
        clip.layer?.cornerCurve = .continuous
        clip.layer?.masksToBounds = true
        addSubview(clip)

        glass.material = .hudWindow
        glass.blendingMode = .withinWindow
        glass.state = .active
        glass.appearance = NSAppearance(named: .darkAqua)
        clip.addSubview(glass)

        tint.wantsLayer = true
        tint.layer?.backgroundColor = Palette.neutral(0x1E1E20, alpha: 0.72).cgColor
        clip.addSubview(tint)

        fill.colors = [Palette.gray(1, alpha: 0.04).cgColor, Palette.gray(1, alpha: 0.13).cgColor]
        fill.startPoint = CGPoint(x: 0, y: 0.5)
        fill.endPoint = CGPoint(x: 1, y: 0.5)
        fill.isHidden = true
        // The front of the fill: bright enough to read as moving, soft
        // enough not to cut the words it passes.
        edge.backgroundColor = Palette.gray(1, alpha: 0.55).cgColor
        edge.shadowColor = Palette.ink.cgColor
        edge.shadowOpacity = 0.5
        edge.shadowRadius = 5
        edge.shadowOffset = .zero
        fill.addSublayer(edge)
        tint.layer?.addSublayer(fill)

        rim.wantsLayer = true
        rim.layer?.cornerRadius = Self.radius
        rim.layer?.cornerCurve = .continuous
        rim.layer?.borderWidth = 1
        addSubview(rim)

        clip.addSubview(icon)
        percent.font = .systemFont(ofSize: 15, weight: .semibold)
        percent.textColor = Palette.ink
        percent.isHidden = true
        clip.addSubview(percent)

        addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect],
                                       owner: self, userInfo: nil))
    }

    required init?(coder: NSCoder) { fatalError("not used") }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    /// The bar is not a button (only its button is): a press on it stays here
    /// instead of reaching the canvas under it.
    override func mouseDown(with event: NSEvent) {}

    @objc(mouseEntered:) override func mouseEntered(with event: NSEvent) {
        isHovered = true
        onHover?(true)
    }

    @objc(mouseExited:) override func mouseExited(with event: NSEvent) {
        isHovered = false
        onHover?(false)
    }

    /// Words, icon, percent and button for one toast; `maxWidth` is the most
    /// the bar may take, the words are cut to fit it.
    func fill(title: String, detail: String?, kind: ToastKind, progress: Double?,
              button: ToastButton?, maxWidth: CGFloat) {
        self.kind = kind
        let c = kind.color
        rim.layer?.borderColor = (c.blended(withFraction: 0.55, of: Palette.ink) ?? c).withAlphaComponent(0.3).cgColor
        icon.show(kind, progress: progress)

        pill?.removeFromSuperview()
        pill = nil
        if let button {
            let p = ToastPill(title: button.title, color: c, quiet: button.quiet)
            p.onClick = button.action
            clip.addSubview(p)
            pill = p
        }
        self.progress = progress
        percent.isHidden = kind != .progress || progress == nil
        if let progress { percent.stringValue = Self.percentText(progress) }

        words.forEach { $0.removeFromSuperview() }
        words = []
        let fixed = 16 + 24 + 12 + (percent.isHidden ? 0 : 10 + percent.intrinsicContentSize.width)
            + (pill.map { 14 + $0.frame.width + 10 } ?? 18)
        var room = maxWidth - fixed
        var pieces: [(String, Bool)] = title.split(separator: " ").map { (String($0), true) }
        if let detail { pieces += detail.split(separator: " ").map { (String($0), false) } }
        wordsWidth = 0
        for (i, (word, isTitle)) in pieces.enumerated() {
            let gap: CGFloat = words.isEmpty ? 0 : (isTitle || !pieces[i - 1].1 ? Self.space(isTitle) : 8)
            let w = Self.width(word, title: isTitle)
            if gap + w <= room {
                add(Self.word(word, title: isTitle), gap: gap)
                room -= gap + w
                continue
            }
            // Cut here: what still fits of this word, or "…" after the last one.
            let ellipsis = Self.width("…", title: isTitle)
            if room - gap > ellipsis + 24 {
                add(Self.word(Self.cut(word, to: room - gap, title: isTitle), title: isTitle), gap: gap)
            } else if let last = words.last {
                last.stringValue += "…"
                wordsWidth += ellipsis
            }
            break
        }
        progressLayout()
        needsLayout = true
    }

    private func add(_ label: DrawnLabel, gap: CGFloat) {
        label.wantsLayer = true
        clip.addSubview(label)
        words.append(label)
        wordsWidth += gap + label.intrinsicContentSize.width - 4
        label.toolTip = nil
        objc_setAssociatedObject(label, &ToastBar.gapKey, gap, .OBJC_ASSOCIATION_RETAIN)
    }

    private static var gapKey: UInt8 = 0

    var fittingWidth: CGFloat {
        16 + 24 + 12 + wordsWidth + (percent.isHidden ? 0 : 10 + percent.intrinsicContentSize.width)
            + (pill.map { 14 + $0.frame.width + 10 } ?? 18)
    }

    func setProgress(_ p: Double?, animated: Bool) {
        progress = p
        icon.show(kind, progress: p)
        if let p {
            percent.stringValue = Self.percentText(p)
            percent.isHidden = false
        }
        CATransaction.begin()
        CATransaction.setAnimationDuration(animated ? 0.15 : 0)
        CATransaction.setAnimationTimingFunction(CAMediaTimingFunction(name: .linear))
        progressLayout()
        CATransaction.commit()
        needsLayout = true
    }

    private func progressLayout() {
        guard kind == .progress, let p = progress else { fill.isHidden = true; return }
        fill.isHidden = false
        let w = bounds.width * CGFloat(max(0, min(1, p)))
        fill.frame = NSRect(x: 0, y: 0, width: w, height: bounds.height)
        edge.frame = NSRect(x: max(0, w - 1.5), y: 0, width: 1.5, height: bounds.height)
    }

    override func layout() {
        super.layout()
        clip.frame = bounds
        glass.frame = clip.bounds
        tint.frame = clip.bounds
        rim.frame = bounds
        layer?.shadowPath = CGPath(roundedRect: bounds, cornerWidth: Self.radius, cornerHeight: Self.radius, transform: nil)
        let mid = bounds.midY
        icon.frame = NSRect(x: 16, y: round(mid - 12), width: 24, height: 24)
        // One baseline for the title and the quieter words after it, the
        // title's letters in the middle of the bar.
        let baseline = round(mid - (Self.titleFont.ascender + Self.titleFont.descender) / 2)
        var x: CGFloat = 16 + 24 + 12 - 2
        for label in words {
            let gap = objc_getAssociatedObject(label, &ToastBar.gapKey) as? CGFloat ?? 0
            let s = label.intrinsicContentSize
            x += gap
            // One baseline for the title and the quieter words after it.
            label.frame = NSRect(x: x, y: baseline - s.height + label.font.ascender, width: s.width, height: s.height)
            x += s.width - 4
        }
        if !percent.isHidden {
            let s = percent.intrinsicContentSize
            let right = pill.map { $0.frame.width + 10 + 14 } ?? 18
            percent.frame = NSRect(x: bounds.width - right - s.width + 2, y: baseline - s.height + percent.font.ascender,
                                   width: s.width, height: s.height)
        }
        if let pill {
            pill.setFrameOrigin(NSPoint(x: bounds.width - 10 - pill.frame.width, y: round(mid - pill.frame.height / 2)))
        }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        progressLayout()
        CATransaction.commit()
    }

    /// The words float up one by one.
    func animateWords() {
        guard !AskDeckView.reducedMotion else { return }
        let down: CGFloat = superview?.isFlipped == true ? 1 : -1
        let now = CACurrentMediaTime()
        for (i, label) in words.enumerated() {
            guard let layer = label.layer else { continue }
            let start = now + 0.12 + 0.045 * Double(i)
            let fade = CABasicAnimation(keyPath: "opacity")
            fade.fromValue = 0
            fade.toValue = 1
            fade.duration = 0.35
            fade.beginTime = start
            fade.fillMode = .backwards
            layer.add(fade, forKey: "wordFade")
            let rise = CASpringAnimation(keyPath: "transform")
            rise.fromValue = NSValue(caTransform3D: CATransform3DMakeTranslation(0, 10 * down, 0))
            rise.toValue = NSValue(caTransform3D: CATransform3DIdentity)
            rise.stiffness = 300
            rise.damping = 20
            rise.duration = rise.settlingDuration
            rise.beginTime = start
            rise.fillMode = .backwards
            layer.add(rise, forKey: "wordRise")
        }
    }

    static func percentText(_ p: Double) -> String { "\(Int((max(0, min(1, p)) * 100).rounded()))%" }

    private static func word(_ s: String, title: Bool) -> DrawnLabel {
        let label = DrawnLabel()
        label.font = title ? titleFont : detailFont
        label.textColor = title ? Palette.ink : Palette.gray(1, alpha: 0.6)
        label.stringValue = s
        return label
    }

    private static func width(_ s: String, title: Bool) -> CGFloat {
        ceil((s as NSString).size(withAttributes: [.font: title ? titleFont : detailFont]).width)
    }

    private static func space(_ title: Bool) -> CGFloat {
        ceil((" " as NSString).size(withAttributes: [.font: title ? titleFont : detailFont]).width)
    }

    /// The start of a word that fits `width` with "…" after it.
    private static func cut(_ word: String, to width: CGFloat, title: Bool) -> String {
        let font = title ? titleFont : detailFont
        var s = word
        while !s.isEmpty, ((s + "…") as NSString).size(withAttributes: [.font: font]).width > width { s.removeLast() }
        return s + "…"
    }
}

/// The bar's thin coloured ring: over everything and never in the way of
/// a click (it lay over the button and took its presses).
final class ToastRim: NSView {
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
}

// MARK: - Button

/// The toast's button: the toast's colour, dark words, the hand over it.
final class ToastPill: NSView {
    var onClick: (() -> Void)?
    private let label = DrawnLabel()
    private let fillColor: NSColor

    init(title: String, color: NSColor, quiet: Bool) {
        fillColor = quiet ? Palette.gray(1, alpha: 0.12) : color
        super.init(frame: .zero)
        wantsLayer = true
        layer?.cornerRadius = 11
        layer?.cornerCurve = .continuous
        layer?.backgroundColor = fillColor.cgColor
        label.font = .systemFont(ofSize: 13.5, weight: .semibold)
        label.textColor = quiet ? Palette.ink : Palette.onAccent
        label.stringValue = title
        addSubview(label)
        let s = label.intrinsicContentSize
        frame = NSRect(x: 0, y: 0, width: ceil(s.width - 4 + 32), height: 34)
        label.frame = NSRect(x: 14, y: round((34 - s.height) / 2), width: s.width, height: s.height)
        setAccessibilityRole(.button)
        setAccessibilityLabel(title)
        showsHandCursor()
    }

    required init?(coder: NSCoder) { fatalError("not used") }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override func resetCursorRects() { addHandCursorRect() }

    override func mouseDown(with event: NSEvent) { layer?.opacity = 0.75 }

    override func mouseUp(with event: NSEvent) {
        layer?.opacity = 1
        if bounds.contains(convert(event.locationInWindow, from: nil)) { onClick?() }
    }

    override func accessibilityPerformPress() -> Bool {
        onClick?()
        return true
    }
}

// MARK: - Icon

/// A filled circle of the toast's colour with a dark glyph cut into it; a
/// progress is a ring that fills (or turns, while its share is unknown).
final class ToastIcon: NSView {
    private let disc = CAShapeLayer()
    private let glyph = CAShapeLayer()
    private let dot = CAShapeLayer()
    private let track = CAShapeLayer()
    private let arc = CAShapeLayer()
    private(set) var kind: ToastKind?
    private var shownProgress: Double?

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        for l in [disc, glyph, dot, track, arc] { layer?.addSublayer(l) }
        glyph.fillColor = nil
        glyph.strokeColor = Palette.onAccent.cgColor
        glyph.lineWidth = 2.6
        glyph.lineCap = .round
        glyph.lineJoin = .round
        dot.fillColor = Palette.onAccent.cgColor
        track.fillColor = nil
        track.strokeColor = Palette.gray(1, alpha: 0.18).cgColor
        track.lineWidth = 2.6
        arc.fillColor = nil
        arc.lineWidth = 2.6
        arc.lineCap = .round
    }

    required init?(coder: NSCoder) { fatalError("not used") }

    override var isFlipped: Bool { false }

    func show(_ kind: ToastKind, progress: Double?) {
        let was = self.kind
        self.kind = kind
        shownProgress = progress
        let s = bounds.width > 0 ? bounds.width / 24 : 1
        // Points of the 24-unit drawing, y down as it was drawn.
        func p(_ x: CGFloat, _ y: CGFloat) -> CGPoint { CGPoint(x: x * s, y: (24 - y) * s) }
        let c = kind.color.cgColor
        let isProgress = kind == .progress
        disc.isHidden = isProgress
        track.isHidden = !isProgress
        arc.isHidden = !isProgress
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        for l in [disc, glyph, dot, track] { l.frame = CGRect(x: 0, y: 0, width: 24 * s, height: 24 * s) }
        if isProgress {
            let ring = CGPath(ellipseIn: CGRect(x: 1.8 * s, y: 1.8 * s, width: 20.4 * s, height: 20.4 * s), transform: nil)
            track.path = ring
            arc.frame = CGRect(x: 0, y: 0, width: 24 * s, height: 24 * s)
            // Starts at the top and runs clockwise.
            let path = CGMutablePath()
            path.addArc(center: CGPoint(x: 12 * s, y: 12 * s), radius: 10.2 * s, startAngle: .pi / 2,
                        endAngle: .pi / 2 - 2 * .pi, clockwise: true)
            arc.path = path
            arc.strokeColor = c
            glyph.path = nil
            dot.path = nil
            if let progress {
                arc.removeAnimation(forKey: "spin")
                arc.strokeEnd = CGFloat(max(0.02, min(1, progress)))
            } else {
                arc.strokeEnd = 0.28
                if arc.animation(forKey: "spin") == nil, !AskDeckView.reducedMotion {
                    arc.anchorPoint = CGPoint(x: 0.5, y: 0.5)
                    arc.position = CGPoint(x: 12 * s, y: 12 * s)
                    let spin = CABasicAnimation(keyPath: "transform.rotation.z")
                    spin.fromValue = 0
                    spin.toValue = -2 * Double.pi
                    spin.duration = 0.9
                    spin.repeatCount = .infinity
                    arc.add(spin, forKey: "spin")
                }
            }
        } else {
            arc.removeAnimation(forKey: "spin")
            disc.path = CGPath(ellipseIn: CGRect(x: 0, y: 0, width: 24 * s, height: 24 * s), transform: nil)
            disc.fillColor = c
            let g = CGMutablePath()
            let d = CGMutablePath()
            switch kind {
            case .success:
                g.move(to: p(7.2, 12.4)); g.addLine(to: p(10.4, 15.6)); g.addLine(to: p(16.8, 8.8))
            case .action:
                g.move(to: p(12, 6.8)); g.addLine(to: p(12, 13.4))
                d.addEllipse(in: CGRect(origin: p(10.4, 18.8), size: CGSize(width: 3.2 * s, height: 3.2 * s)))
            case .info:
                d.addEllipse(in: CGRect(origin: p(10.4, 9), size: CGSize(width: 3.2 * s, height: 3.2 * s)))
                g.move(to: p(12, 11)); g.addLine(to: p(12, 17.4))
            case .error:
                g.move(to: p(8.6, 8.6)); g.addLine(to: p(15.4, 15.4))
                g.move(to: p(15.4, 8.6)); g.addLine(to: p(8.6, 15.4))
            case .progress:
                break
            }
            glyph.lineWidth = 2.6 * s
            glyph.path = g
            dot.path = d
        }
        CATransaction.commit()
        // A progress that ends well: the ring becomes a tick with a pop.
        if was == .progress, kind == .success, !AskDeckView.reducedMotion {
            let pop = CASpringAnimation(keyPath: "transform.scale")
            pop.fromValue = 0.4
            pop.toValue = 1
            pop.stiffness = 400
            pop.damping = 14
            pop.duration = pop.settlingDuration
            for l in [disc, glyph, dot] { l.add(pop, forKey: "pop") }
        }
    }

    override func layout() {
        super.layout()
        if let kind {
            let was = self.kind
            self.kind = nil
            show(kind, progress: shownProgress)
            self.kind = was
        }
    }
}

// MARK: - Light from the bottom edge

/// The light of the toast's colour rising from the bottom edge under the
/// bar. Drawn once into a picture: a radial gradient layer looked like a
/// hard spot on screen (as EdgeGlow found).
final class ToastGlowView: NSView {
    static let size = CGSize(width: 1100, height: 300)
    /// How far the centre of the light lies below the edge.
    static let below: CGFloat = 30
    private static var images: [String: CGImage] = [:]

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        layer?.contentsGravity = .resize
    }

    required init?(coder: NSCoder) { fatalError("not used") }

    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    func show(kind: ToastKind, under bar: NSRect, in host: NSView, animated crossfade: Bool) {
        let w = min(Self.size.width, max(600, host.bounds.width * 0.9))
        let h = Self.size.height
        let centreY = host.isFlipped ? host.bounds.height + Self.below : -Self.below
        frame = NSRect(x: round(bar.midX - w / 2), y: round(centreY - h / 2), width: round(w), height: h)
        autoresizingMask = host.isFlipped ? [.minXMargin, .maxXMargin, .minYMargin] : [.minXMargin, .maxXMargin, .maxYMargin]
        let scale = host.window?.backingScaleFactor ?? 2
        let image = Self.image(kind.color, alpha: kind.glowAlpha, size: CGSize(width: w, height: h), scale: scale)
        if crossfade, !isHidden {
            let fade = CABasicAnimation(keyPath: "contents")
            fade.fromValue = layer?.contents
            fade.toValue = image
            fade.duration = 0.35
            layer?.add(fade, forKey: "recolour")
        } else if !AskDeckView.reducedMotion {
            // Rises from the edge: grows upward from the screen's bottom.
            let edge = host.isFlipped ? h / 2 - Self.below : h / 2 + Self.below
            let flat = CATransform3DTranslate(CATransform3DScale(CATransform3DMakeTranslation(0, edge, 0), 1, 0.4, 1), 0, -edge, 0)
            let grow = CABasicAnimation(keyPath: "transform")
            grow.fromValue = NSValue(caTransform3D: flat)
            grow.toValue = NSValue(caTransform3D: CATransform3DIdentity)
            grow.duration = 0.8
            grow.timingFunction = CAMediaTimingFunction(controlPoints: 0.2, 1, 0.3, 1)
            layer?.add(grow, forKey: "rise")
        }
        if !crossfade || isHidden {
            let fade = CABasicAnimation(keyPath: "opacity")
            fade.fromValue = 0
            fade.toValue = 1
            fade.duration = 0.6
            layer?.add(fade, forKey: "enterFade")
        }
        layer?.contents = image
        layer?.contentsScale = scale
        isHidden = false
    }

    static func image(_ color: NSColor, alpha: CGFloat, size: CGSize, scale: CGFloat) -> CGImage? {
        let c = color.usingColorSpace(.sRGB) ?? color
        let key = "\(c.redComponent)-\(c.greenComponent)-\(c.blueComponent)-\(alpha)-\(Int(size.width))x\(Int(size.height))-\(scale)"
        if let cached = images[key] { return cached }
        let w = max(1, Int(size.width * scale)), h = max(1, Int(size.height * scale))
        guard let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0,
                                  space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        let col = { (a: CGFloat) in CGColor(srgbRed: c.redComponent, green: c.greenComponent, blue: c.blueComponent, alpha: a) } // color: data
        let spot = CGGradient(colorsSpace: nil, colors: [col(alpha), col(alpha * 0.5), col(0)] as CFArray,
                              locations: [0, 0.45, 1])!
        let fw = CGFloat(w), fh = CGFloat(h)
        ctx.translateBy(x: fw / 2, y: fh / 2)
        ctx.scaleBy(x: 1, y: fh / fw)
        ctx.drawRadialGradient(spot, startCenter: .zero, startRadius: 0, endCenter: .zero, endRadius: fw / 2, options: [])
        guard let image = ctx.makeImage() else { return nil }
        if images.count > 24 { images = [:] }
        images[key] = image
        return image
    }
}
