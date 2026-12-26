import AppKit
import QuartzCore

/// What a toast tells: it picks the icon and the light under the bar.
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

    /// The bar's own colour (0.4.499): pale, so the dark words read on it.
    var fill: NSColor {
        switch self {
        case .success: Palette.toastSuccess
        case .error: Palette.toastError
        case .info: Palette.toastInfo
        case .progress: Palette.toastProgress
        case .action: Palette.action(light: false).blended(withFraction: 0.5, of: Palette.ink) ?? Palette.action(light: false)
        }
    }

    /// The light from the bottom edge; a white one is quieter.
    var glowAlpha: CGFloat { self == .progress ? 0.16 : 0.34 }
}

/// A glyph of its own instead of the kind's: docking says it with the
/// link of the dock button.
enum ToastGlyph {
    case link, unlink
}

/// A button on the right of the bar; it runs and the toast goes.
struct ToastButton {
    let title: String
    let action: () -> Void
}

/// Status and notices at the bottom of the canvas (0.4.341): a bar in the
/// middle and, under it, light of the toast's colour rising from the screen
/// edge. Since 0.4.499 the bar is a capsule of square pixels in the kind's
/// pale colour with dark words (Kostya chose P1 on the restore board): the
/// pixels rise out of the light and close up, and fall back into it when the
/// toast goes. A progress fills the whole bar. One at a time: a new toast
/// takes the bar over, a progress that moves on only moves its fill. A nil
/// duration keeps it until replaced.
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
    private var leaves = 0
    private(set) var text: String?
    private(set) var kind: ToastKind = .info

    static let bottomGap: CGFloat = 26
    static let sideGap: CGFloat = 16
    static let maxWidth: CGFloat = 460

    func attach(to view: NSView) { host = view }

    var isShown: Bool { bar.map { !$0.isHidden } ?? false && !isLeaving }

    func show(_ text: String, kind: ToastKind = .info, duration: TimeInterval? = 3.5,
              progress: Double? = nil, button: ToastButton? = nil, glyph: ToastGlyph? = nil) {
        guard let host else { return }
        let wasShown = isShown
        // A progress that moves on keeps its words and its button (a copy's
        // Cancel) where they are.
        let sameButton = button.map { bar?.pill?.title == $0.title } ?? (bar?.hasButton == false)
        let movesOn = wasShown && kind == .progress && self.kind == .progress && self.text == text && sameButton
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
        let pressed = button.map { b in
            { [weak self] in
                b.action()
                self?.hide()
            }
        }
        if movesOn {
            if let pressed { bar.pill?.onClick = pressed }
            bar.setProgress(progress, animated: true)
            // The first share brings the percent, which needs its room.
            if bar.frame.width < bar.fittingWidth - 1 { resize(bar) }
        } else {
            let (title, detail) = Self.split(text)
            // No tooltip: it only repeated the toast (0.4.486).
            bar.toolTip = nil
            let room = place(bar, width: nil)
            bar.fill(title: title, detail: detail, kind: kind, glyph: glyph, progress: progress,
                     button: button.flatMap { b in pressed.map { ToastButton(title: b.title, action: $0) } },
                     maxWidth: room)
            if wasShown { resize(bar) } else {
                place(bar, width: bar.fittingWidth)
                bar.layoutSubtreeIfNeeded()
            }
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
        leaves += 1
        let leave = leaves
        let finish = { [weak self] in
            guard let self, self.isLeaving, self.leaves == leave else { return }
            self.isLeaving = false
            bar.isHidden = true
            glow.isHidden = true
            bar.layer?.removeAllAnimations()
            bar.settle()
            glow.layer?.removeAllAnimations()
            self.text = nil
        }
        CATransaction.begin()
        if AskDeckView.reducedMotion {
            CATransaction.setCompletionBlock(finish)
            let fade = CABasicAnimation(keyPath: "opacity")
            fade.fromValue = 1
            fade.toValue = 0
            fade.duration = 0.3
            fade.timingFunction = CAMediaTimingFunction(name: .easeIn)
            Self.hold(fade)
            bar.layer?.add(fade, forKey: "leaveFade")
        } else {
            // The pixels fall back into the light.
            bar.fall()
            DispatchQueue.main.asyncAfter(deadline: .now() + ToastBar.fallTime, execute: finish)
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

    /// Every toast stays this much longer than it asks (0.4.486: they went
    /// before they were read).
    static let extraTime: TimeInterval = 2

    private func startTimer(_ after: TimeInterval) {
        hideTimer?.invalidate()
        hideTimer = Timer.scheduledTimer(withTimeInterval: after + Self.extraTime, repeats: false) { [weak self] _ in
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
        // As wide as its words: one short word in a bar of 360 pt looked lost.
        let w = min(room, width)
        var x = b.midX - w / 2
        if x < left || x + w > right { x = max(left, min(right - w, (left + right) / 2 - w / 2)) }
        bar.frame = NSRect(x: round(x), y: round(y), width: round(w), height: ToastBar.height)
        bar.autoresizingMask = host.isFlipped ? [.minXMargin, .maxXMargin, .minYMargin] : [.minXMargin, .maxXMargin, .maxYMargin]
        return room
    }

    /// A shown bar takes the width of its new words, its sides moving there.
    private func resize(_ bar: ToastBar) {
        let old = bar.frame
        place(bar, width: bar.fittingWidth)
        bar.layoutSubtreeIfNeeded()
        bar.stretch(from: old.offsetBy(dx: -bar.frame.minX, dy: -bar.frame.minY))
    }

    private func enter(_ bar: ToastBar, _ glow: ToastGlowView) {
        bar.isHidden = false
        glow.isHidden = false
        bar.layer?.removeAllAnimations()
        if AskDeckView.reducedMotion {
            bar.settle()
            let fade = CABasicAnimation(keyPath: "opacity")
            fade.fromValue = 0
            fade.toValue = 1
            fade.duration = 0.3
            bar.layer?.add(fade, forKey: "enterFade")
        } else {
            bar.rise()
            bar.animateWords(after: ToastBar.wordsAfterRise)
        }
    }

    private func stopLeaving() {
        isLeaving = false
        bar?.settle()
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
    static let height: CGFloat = 48
    /// The side of a pixel: the bar is eight of them high.
    static let pixel: CGFloat = 6
    /// From the toast's going to the last pixel gone.
    static let fallTime: TimeInterval = 0.8
    /// The words come once most pixels have landed.
    static let wordsAfterRise: CFTimeInterval = 0.42

    var onHover: ((Bool) -> Void)?
    private(set) var isHovered = false
    private(set) var kind: ToastKind = .info
    private(set) var progress: Double?
    var hasButton: Bool { pill != nil }

    /// Words, icon, percent and button.
    private let clip = NSView()
    /// The shape and its pixels, under the words.
    private let back = ToastPassView()
    /// The capsule at rest: rows of pixels, the round ends in steps.
    let body = CAShapeLayer()
    /// The pixels while the bar comes and goes.
    let pixels = CALayer()
    private let progressHost = CALayer()
    private let progressMask = CAShapeLayer()
    private let fill = CALayer()
    private let edge = CALayer()
    let icon = ToastIcon()
    private(set) var words: [DrawnLabel] = []
    private let percent = DrawnLabel()
    private(set) var pill: ToastPill?
    private var wordsWidth: CGFloat = 0
    private var motion = 0
    /// From the last letter to the edge of a bar without a button.
    static let tail: CGFloat = 20
    /// From the icon's box to the words: the tick's own margin makes the
    /// rest (23.12: at 12 the words stood away from the tick).
    static let iconGap: CGFloat = 4

    /// Where a label's text sits from its top: the line the text system
    /// draws, half a point under the font's ascender for the system font.
    static func baselineOffset(_ font: NSFont) -> CGFloat {
        if let known = baselineOffsets[font] { return known }
        let offset = NSLayoutManager().defaultBaselineOffset(for: font)
        baselineOffsets[font] = offset
        return offset
    }
    private static var baselineOffsets: [NSFont: CGFloat] = [:]
    /// From the button to the edge: two pixels, clear of the stepped end.
    static let pillMargin: CGFloat = 12
    /// Room for "100%" from the start: the bar keeps its width while the share grows.
    private static let percentRoom = 10 + ceil(("100%" as NSString).size(withAttributes: [.font: titleFont]).width) + 4

    static let titleFont = NSFont.systemFont(ofSize: 15, weight: .semibold)
    static let detailFont = NSFont.systemFont(ofSize: 14.5, weight: .regular)

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        layer?.shadowColor = Palette.shade.cgColor
        layer?.shadowOpacity = 0.45
        layer?.shadowRadius = 22
        layer?.shadowOffset = NSSize(width: 0, height: -14)

        back.wantsLayer = true
        addSubview(back)
        for l in [body, progressHost, pixels] { back.layer?.addSublayer(l) }
        progressHost.mask = progressMask
        fill.backgroundColor = Palette.shade.withAlphaComponent(0.1).cgColor
        fill.isHidden = true
        // The front of the fill: dark enough to read as moving, soft enough
        // not to cut the words it passes.
        edge.backgroundColor = Palette.shade.withAlphaComponent(0.32).cgColor
        fill.addSublayer(edge)
        progressHost.addSublayer(fill)

        clip.wantsLayer = true
        addSubview(clip)
        clip.addSubview(icon)
        percent.font = .systemFont(ofSize: 15, weight: .semibold)
        percent.textColor = Palette.onAccent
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

    // MARK: Shape

    /// How far each row of pixels stands in from the sides, bottom row
    /// first: the round ends of a capsule drawn in steps.
    static let insets: [CGFloat] = {
        let u = pixel, r = height / 2
        return (0..<Int(height / u)).map { row in
            let dy = abs(CGFloat(row) * u + u / 2 - r)
            var c = 0
            while c < Int(r / u) {
                let dx = r - (CGFloat(c) * u + u / 2)
                if dx * dx + dy * dy <= r * r { break }
                c += 1
            }
            return CGFloat(c) * u
        }
    }()

    /// The capsule in `rect`: one rectangle a row, always as many, so a
    /// bar that changes its width can move between two of them.
    static func shape(_ rect: NSRect) -> CGPath {
        let path = CGMutablePath()
        for (row, inset) in insets.enumerated() {
            path.addRect(CGRect(x: rect.minX + inset, y: rect.minY + CGFloat(row) * pixel,
                                width: max(0, rect.width - 2 * inset), height: pixel))
        }
        return path
    }

    /// The pixels of a bar `width` wide: whole ones from both ends, the
    /// middle column that is left over narrower.
    static func cells(width w: CGFloat) -> [CGRect] {
        let u = pixel, cap = height / 2
        var columns: [(x: CGFloat, w: CGFloat)] = []
        var x: CGFloat = 0
        while x + u <= cap + 0.01 { columns.append((x, u)); x += u }
        while x < w - cap - 0.01 { let cw = min(u, w - cap - x); columns.append((x, cw)); x += cw }
        x = max(x, w - cap)
        while x + u <= w + 0.01 { columns.append((x, u)); x += u }
        var out: [CGRect] = []
        for (row, inset) in insets.enumerated() {
            for c in columns where c.x >= inset - 0.01 && c.x + c.w <= w - inset + 0.01 {
                out.append(CGRect(x: c.x, y: CGFloat(row) * u, width: c.w, height: u))
            }
        }
        return out
    }

    /// The pixels rise out of the light below, the gaps between them close
    /// and their colour settles from a lighter one: then they are the shape.
    func rise() {
        motion += 1
        let mine = motion
        let base = kind.fill
        let lit = (base.blended(withFraction: 0.55, of: Palette.ink) ?? base).cgColor
        let u = Self.pixel, h = bounds.height
        let now = CACurrentMediaTime()
        let out = CAMediaTimingFunction(controlPoints: 0.215, 0.61, 0.355, 1)
        var last: CFTimeInterval = 0
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        // The shape goes at once (23.12: hidden outside this transaction it
        // faded for a quarter second, so the whole toast showed and went out
        // before its pixels rose).
        clearPixels()
        clip.layer?.removeAnimation(forKey: "wordsGo")
        layer?.removeAnimation(forKey: "shadowGo")
        body.removeAnimation(forKey: "transition")
        body.isHidden = true
        for r in Self.cells(width: bounds.width) {
            let cell = CALayer()
            cell.backgroundColor = base.cgColor
            cell.frame = r
            pixels.addSublayer(cell)
            let at = now + Double.random(in: 0..<0.28) + Double(r.midY / max(h, 1)) * 0.1
            let move = CABasicAnimation(keyPath: "position.y")
            move.fromValue = r.midY - 24
            let show = CABasicAnimation(keyPath: "opacity")
            show.fromValue = 0
            for a in [move, show] {
                a.beginTime = at
                a.duration = 0.3
                a.timingFunction = out
                a.fillMode = .backwards
            }
            let colour = CABasicAnimation(keyPath: "backgroundColor")
            colour.fromValue = lit
            let close = CABasicAnimation(keyPath: "bounds.size")
            close.fromValue = NSValue(size: NSSize(width: max(0, r.width - 1.2), height: u - 1.2))
            for a in [colour, close] {
                a.beginTime = at + 0.28
                a.duration = 0.25
                a.fillMode = .backwards
            }
            for (key, a) in [("move", move), ("show", show), ("colour", colour), ("close", close)] { cell.add(a, forKey: key) }
            last = max(last, at - now + 0.53)
        }
        let shadow = CABasicAnimation(keyPath: "shadowOpacity")
        shadow.fromValue = 0
        shadow.duration = 0.7
        shadow.beginTime = now + 0.2
        shadow.fillMode = .backwards
        layer?.add(shadow, forKey: "riseShadow")
        CATransaction.commit()
        DispatchQueue.main.asyncAfter(deadline: .now() + last + 0.02) { [weak self] in
            guard let self, self.motion == mine else { return }
            self.settle()
        }
    }

    /// The bar goes: words first, then the pixels drop away into the light
    /// one by one.
    func fall() {
        motion += 1
        clearPixels()
        let now = CACurrentMediaTime()
        let into = CAMediaTimingFunction(controlPoints: 0.55, 0.055, 0.675, 0.19)
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        body.isHidden = true
        for r in Self.cells(width: bounds.width) {
            let cell = CALayer()
            cell.backgroundColor = kind.fill.cgColor
            cell.frame = r.insetBy(dx: 0.6, dy: 0.6)
            pixels.addSublayer(cell)
            let at = now + Double.random(in: 0..<0.3)
            let drop = CABasicAnimation(keyPath: "position.y")
            drop.toValue = r.midY - 46
            let gone = CABasicAnimation(keyPath: "opacity")
            gone.toValue = 0
            for a in [drop, gone] {
                a.beginTime = at
                a.duration = 0.45
                a.timingFunction = into
                a.fillMode = .both
                a.isRemovedOnCompletion = false
            }
            cell.add(drop, forKey: "drop")
            cell.add(gone, forKey: "gone")
        }
        for (target, key) in [(clip.layer, "wordsGo"), (layer, "shadowGo")] {
            let fade = CABasicAnimation(keyPath: key == "wordsGo" ? "opacity" : "shadowOpacity")
            fade.toValue = 0
            fade.duration = key == "wordsGo" ? 0.15 : 0.3
            fade.fillMode = .forwards
            fade.isRemovedOnCompletion = false
            target?.add(fade, forKey: key)
        }
        CATransaction.commit()
    }

    /// The bar at rest: the shape, no pixels, words and shadow in place.
    func settle() {
        motion += 1
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        clearPixels()
        body.isHidden = false
        clip.layer?.removeAnimation(forKey: "wordsGo")
        layer?.removeAnimation(forKey: "shadowGo")
        CATransaction.commit()
    }

    private func clearPixels() {
        pixels.sublayers?.forEach { $0.removeFromSuperlayer() }
    }

    /// Words, icon, percent and button for one toast; `maxWidth` is the most
    /// the bar may take, the words are cut to fit it.
    func fill(title: String, detail: String?, kind: ToastKind, glyph: ToastGlyph? = nil, progress: Double?,
              button: ToastButton?, maxWidth: CGFloat) {
        // New words over pixels still on their way up: the shape takes over
        // and stretches to them.
        if !(pixels.sublayers ?? []).isEmpty { settle() }
        self.kind = kind
        body.fillColor = kind.fill.cgColor
        icon.show(kind, progress: progress, glyph: glyph)

        pill?.removeFromSuperview()
        pill = nil
        if let button {
            let p = ToastPill(title: button.title, ground: kind.fill)
            p.onClick = button.action
            clip.addSubview(p)
            pill = p
        }
        self.progress = progress
        percent.isHidden = kind != .progress || progress == nil
        if let progress { percent.stringValue = Self.percentText(progress) }

        words.forEach { $0.removeFromSuperview() }
        words = []
        let fixed = 16 + 24 + Self.iconGap + (percent.isHidden ? 0 : Self.percentRoom)
            + (pill.map { 14 + $0.frame.width + Self.pillMargin } ?? Self.tail)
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
        ceil(16 + 24 + Self.iconGap + wordsWidth + (percent.isHidden ? 0 : Self.percentRoom)
            + (pill.map { 14 + $0.frame.width + Self.pillMargin } ?? Self.tail))
    }

    /// The sides move from where they stood (`old`, in this view) to the
    /// bar's own: only the shape moves, the bar is in its place at once.
    func stretch(from old: NSRect) {
        guard !AskDeckView.reducedMotion, abs(old.width - bounds.width) > 1 || abs(old.minX) > 1 else { return }
        let from = Self.shape(NSRect(x: old.minX, y: 0, width: old.width, height: bounds.height))
        for (target, key) in [(body as CALayer, "path"), (progressMask, "path"), (layer, "shadowPath")] {
            let a = CABasicAnimation(keyPath: key)
            a.fromValue = from
            a.duration = 0.28
            a.timingFunction = CAMediaTimingFunction(controlPoints: 0.2, 0.9, 0.3, 1)
            target?.add(a, forKey: "stretch-" + key)
        }
    }

    func setProgress(_ p: Double?, animated: Bool) {
        progress = p
        icon.show(kind, progress: p, glyph: icon.glyph)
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
        back.frame = bounds
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        let shape = Self.shape(bounds)
        body.frame = bounds
        body.path = shape
        pixels.frame = bounds
        progressHost.frame = bounds
        progressMask.frame = bounds
        progressMask.path = shape
        layer?.shadowPath = shape
        progressLayout()
        CATransaction.commit()
        let mid = bounds.midY
        icon.frame = NSRect(x: 16, y: round(mid - 12), width: 24, height: 24)
        // One baseline for the title and the quieter words after it, the
        // title's capitals in the middle of the bar (23.12: centring the
        // ascender and descender put "Copied" a point low).
        let baseline = ((mid - Self.titleFont.capHeight / 2) * 2).rounded() / 2
        var x: CGFloat = 16 + 24 + Self.iconGap - 2
        for label in words {
            let gap = objc_getAssociatedObject(label, &ToastBar.gapKey) as? CGFloat ?? 0
            let s = label.intrinsicContentSize
            x += gap
            label.frame = NSRect(x: x, y: baseline - s.height + Self.baselineOffset(label.font), width: s.width, height: s.height)
            x += s.width - 4
        }
        if !percent.isHidden {
            let s = percent.intrinsicContentSize
            let right = pill.map { $0.frame.width + Self.pillMargin + 14 } ?? Self.tail
            percent.frame = NSRect(x: bounds.width - right - s.width + 2, y: baseline - s.height + Self.baselineOffset(percent.font),
                                   width: s.width, height: s.height)
        }
        if let pill {
            pill.setFrameOrigin(NSPoint(x: bounds.width - Self.pillMargin - pill.frame.width, y: round(mid - pill.frame.height / 2)))
        }
    }

    /// The words float up one by one, `after` from now.
    func animateWords(after: CFTimeInterval = 0.12) {
        guard !AskDeckView.reducedMotion else { return }
        let down: CGFloat = superview?.isFlipped == true ? 1 : -1
        let now = CACurrentMediaTime()
        for (i, label) in ([icon] + words).enumerated() {
            guard let layer = label.layer else { continue }
            let start = now + after + 0.045 * Double(i)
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
        label.textColor = title ? Palette.onAccent : Palette.onAccent.withAlphaComponent(0.62)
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

/// The bar's shape and pixels: under the words and never in the way of a
/// click.
final class ToastPassView: NSView {
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
}

// MARK: - Button

/// The toast's button: the white pill of the update banner and of What's
/// new (Костя 17.12: it was a grey or coloured box of its own, still under
/// the pointer), lighter under it, greyer while pressed.
final class ToastPill: BannerControl {
    static let height: CGFloat = 34
    private let label = NSTextField(labelWithString: "")
    var title: String { label.stringValue }

    /// The bar's own pale colour the pill stands on.
    let ground: NSColor?

    /// Under the pointer the pill takes the bar's own colour, darker: the
    /// grey of the other white pills was as light as a pale bar and melted
    /// into it (Костя 26.12: «начинает сливаться с фоном»).
    static func hover(on ground: NSColor) -> NSColor {
        ground.blended(withFraction: 0.16, of: Palette.shade) ?? LightPill.hover
    }

    static func press(on ground: NSColor) -> NSColor {
        ground.blended(withFraction: 0.26, of: Palette.shade) ?? LightPill.press
    }

    init(title: String, ground: NSColor? = nil) {
        self.ground = ground
        super.init(frame: .zero)
        translatesAutoresizingMaskIntoConstraints = true
        layer?.cornerRadius = Self.height / 2
        layer?.cornerCurve = .continuous
        layer?.shadowColor = Palette.shade.cgColor
        label.font = .systemFont(ofSize: 14, weight: .semibold)
        label.textColor = Theme.accentText
        label.stringValue = title
        addSubview(label)
        let s = label.intrinsicContentSize
        frame = NSRect(x: 0, y: 0, width: ceil(s.width) + 36, height: Self.height)
        label.frame = NSRect(x: 18, y: round((Self.height - s.height) / 2), width: ceil(s.width) + 2, height: s.height)
        setAccessibilityLabel(title)
        restyle()
    }

    required init?(coder: NSCoder) { fatalError("not used") }

    /// A new toast's button can come right under the pointer.
    override var litUnderStillPointer: Bool { true }

    /// The banner pill's states; its shadow is kept inside the bar's 12 pt.
    override func restyle() {
        LightPill.restyle(layer, hovered: hovered, pressed: pressed, shadow: .init(opacity: 0.4, radius: 4, y: -2))
        guard let ground, hovered || pressed else { return }
        let lit = pressed ? Self.press(on: ground) : Self.hover(on: ground)
        NSAnimationContext.runAnimationGroup { ctx in
            ctx.duration = 0.12
            ctx.allowsImplicitAnimation = true
            layer?.backgroundColor = lit.cgColor
        }
    }
}

// MARK: - Icon

/// A dark glyph drawn straight on the bar's pale colour (0.4.499; it was a
/// disc of the kind's colour on dark glass); a progress is a ring that fills
/// (or turns, while its share is unknown).
final class ToastIcon: NSView {
    private let glyphLayer = CAShapeLayer()
    private let dot = CAShapeLayer()
    private let track = CAShapeLayer()
    private let arc = CAShapeLayer()
    private(set) var kind: ToastKind?
    private(set) var glyph: ToastGlyph?
    private var shownProgress: Double?

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        for l in [glyphLayer, dot, track, arc] { layer?.addSublayer(l) }
        glyphLayer.fillColor = nil
        glyphLayer.strokeColor = Palette.onAccent.cgColor
        glyphLayer.lineCap = .round
        glyphLayer.lineJoin = .round
        dot.fillColor = Palette.onAccent.cgColor
        track.fillColor = nil
        track.strokeColor = Palette.onAccent.withAlphaComponent(0.18).cgColor
        track.lineWidth = 2.4
        arc.fillColor = nil
        arc.strokeColor = Palette.onAccent.cgColor
        arc.lineWidth = 2.4
        arc.lineCap = .round
    }

    required init?(coder: NSCoder) { fatalError("not used") }

    override var isFlipped: Bool { false }

    func show(_ kind: ToastKind, progress: Double?, glyph: ToastGlyph? = nil) {
        let was = self.kind
        self.kind = kind
        self.glyph = glyph
        shownProgress = progress
        let s = bounds.width > 0 ? bounds.width / 24 : 1
        // Points of the 24-unit drawing, y down as it was drawn.
        func p(_ x: CGFloat, _ y: CGFloat) -> CGPoint { CGPoint(x: x * s, y: (24 - y) * s) }
        let isProgress = kind == .progress && glyph == nil
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        // In the transaction: a layer's hidden fades by itself outside one.
        track.isHidden = !isProgress
        arc.isHidden = !isProgress
        for l in [glyphLayer, dot, track] { l.frame = CGRect(x: 0, y: 0, width: 24 * s, height: 24 * s) }
        glyphLayer.lineWidth = 2.4 * s
        if isProgress {
            let ring = CGPath(ellipseIn: CGRect(x: 2.2 * s, y: 2.2 * s, width: 19.6 * s, height: 19.6 * s), transform: nil)
            track.path = ring
            arc.frame = CGRect(x: 0, y: 0, width: 24 * s, height: 24 * s)
            // Starts at the top and runs clockwise.
            let path = CGMutablePath()
            path.addArc(center: CGPoint(x: 12 * s, y: 12 * s), radius: 9.8 * s, startAngle: .pi / 2,
                        endAngle: .pi / 2 - 2 * .pi, clockwise: true)
            arc.path = path
            glyphLayer.path = nil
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
            let g = CGMutablePath()
            let d = CGMutablePath()
            if let glyph {
                // Lucide's link-2; undocked, its halves stand apart.
                let flip = CGAffineTransform(a: s, b: 0, c: 0, d: -s, tx: 0, ty: 24 * s)
                let apart: CGFloat = glyph == .unlink ? 1.6 : 0
                g.addPath(SVGPathData.parse("M9 17H7A5 5 0 0 1 7 7h2"), transform: flip.translatedBy(x: -apart, y: 0))
                g.addPath(SVGPathData.parse("M15 7h2a5 5 0 1 1 0 10h-2"), transform: flip.translatedBy(x: apart, y: 0))
                if glyph == .link { g.move(to: CGPoint(x: 8, y: 12).applying(flip)); g.addLine(to: CGPoint(x: 16, y: 12).applying(flip)) }
            } else {
                switch kind {
                case .success:
                    g.move(to: p(6, 12.6)); g.addLine(to: p(10, 16.6)); g.addLine(to: p(18, 8.2))
                case .action:
                    g.move(to: p(12, 5.6)); g.addLine(to: p(12, 13.8))
                    d.addEllipse(in: CGRect(origin: p(10.4, 19.8), size: CGSize(width: 3.2 * s, height: 3.2 * s)))
                case .info:
                    d.addEllipse(in: CGRect(origin: p(10.4, 7.6), size: CGSize(width: 3.2 * s, height: 3.2 * s)))
                    g.move(to: p(12, 10.8)); g.addLine(to: p(12, 18.4))
                case .error:
                    g.move(to: p(7.4, 7.4)); g.addLine(to: p(16.6, 16.6))
                    g.move(to: p(16.6, 7.4)); g.addLine(to: p(7.4, 16.6))
                case .progress:
                    break
                }
            }
            glyphLayer.path = g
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
            for l in [glyphLayer, dot] { l.add(pop, forKey: "pop") }
        }
    }

    override func layout() {
        super.layout()
        if let kind {
            let was = self.kind
            self.kind = nil
            show(kind, progress: shownProgress, glyph: glyph)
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
