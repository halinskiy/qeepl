import AppKit

/// A window header chip as a small coloured circle with a symbol or a count
/// (the Mac, Done and job chips ate the title, down
/// to "…"). The pointer over it opens it into the full chip with its words,
/// growing to the left; the circles left of it slide over to make room, the
/// title stays where the closed circles left it; leaving it closes it again.
final class HeaderChip: NSView {
    /// A chip that is a button keeps its pointing hand when AppKit builds the
    /// cursor rects again; the header's open hand lies under it.
    override func resetCursorRects() {
        if wantsHandCursor { addCursorRect(bounds, cursor: .pointingHand) }
    }

    static let size: CGFloat = 18
    static let openDuration: TimeInterval = 0.18
    /// The Mac chip showing a battery: the battery alone, as big as the one in
    /// the menu bar, no circle.
    static let batteryWidth: CGFloat = 26

    private let label = ChipWordsView()
    private let glyph: PrerenderedSymbolView
    private let count = CenteredCountView()
    private let batteryGlyph = BatteryGlyphView()
    private let spinner = ChipSpinnerView()

    /// A spinner in the circle in place of the symbol: something is starting.
    var spins = false {
        didSet {
            guard spins != oldValue else { return }
            showGlyph()
        }
    }

    /// The full words, shown while open ("Sam’s MacBook Air", "Done").
    var text: String = "" {
        didSet {
            guard text != oldValue else { return }
            label.text = text
            placeParts()
            needsLayout = true
            superview?.needsLayout = true
        }
    }

    /// SF Symbol in the circle; nil shows `countText` instead.
    var symbol: String? {
        didSet {
            glyph.symbol = symbol ?? ""
            showGlyph()
        }
    }

    /// The Mac's battery in place of the symbol:
    /// the Mac chip shows both "the other Mac" and how charged it is.
    var battery: MacBattery? {
        didSet {
            guard battery != oldValue else { return }
            batteryGlyph.battery = battery
            showGlyph()
            paint()
            needsLayout = true
            superview?.needsLayout = true
        }
    }

    /// The colour of a battery and its words: the title's, never the amber.
    var plainInk: NSColor = Theme.titlebarText { didSet { paint() } }

    /// No circle under a battery; the words in the title's colour.
    private func paint() {
        let plain = battery != nil
        layer?.backgroundColor = plain ? NSColor.clear.cgColor : fill.cgColor
        label.color = plain ? plainInk : ink
        batteryGlyph.ink = plainInk
    }

    /// Its width closed: a circle, or the battery.
    var closedWidth: CGFloat { staysOpen ? openWidth : battery == nil ? Self.size : Self.batteryWidth }

    /// Always with its words, the pointer changes nothing: a guest who can
    /// type here is named all the time.
    var staysOpen = false {
        didSet {
            label.alphaValue = staysOpen ? 1 : 0
            superview?.needsLayout = true
        }
    }

    private func showGlyph() {
        batteryGlyph.isHidden = battery == nil
        glyph.isHidden = symbol == nil || battery != nil || spins
        count.isHidden = symbol != nil || battery != nil || spins
        spinner.isHidden = !spins
        spinner.spinning = spins
    }

    /// Digits in the circle when there is no symbol (jobs running: "3").
    var countText: String = "" { didSet { count.text = countText } }

    /// Opaque, so an open chip covers the title under it cleanly.
    var fill: NSColor = Theme.attentionBackground { didSet { paint() } }
    var ink: NSColor = Theme.attentionText {
        didSet {
            count.color = ink
            glyph.color = ink
            spinner.ink = ink
            paint()
        }
    }

    /// The pointer is over it: open, words showing.
    private(set) var isOpen = false
    var onOpenChange: ((HeaderChip) -> Void)?

    /// Width while open: words, a gap, the circle. The words are measured as
    /// they are drawn (Core Text), so they never end in "…".
    var openWidth: CGFloat {
        battery == nil ? label.textWidth + 8 + 7 + Self.size : Self.batteryWidth + 4 + label.textWidth + 2
    }

    /// A click on the chip (the jobs chip opens its column); nil: the chip is
    /// part of the titlebar, which takes the mouse to move the window.
    var onClick: (() -> Void)?

    init(symbol: String?, fill: NSColor, ink: NSColor) {
        glyph = PrerenderedSymbolView(color: ink)
        super.init(frame: NSRect(x: 0, y: 0, width: Self.size, height: Self.size))
        wantsLayer = true
        layer?.cornerRadius = Self.size / 2
        layer?.cornerCurve = .continuous
        layer?.masksToBounds = true
        label.alphaValue = 0
        addSubview(label)
        addSubview(glyph)
        addSubview(count)
        addSubview(batteryGlyph)
        batteryGlyph.isHidden = true
        addSubview(spinner)
        spinner.isHidden = true
        spinner.ink = ink
        // Observers do not run inside the class's own init: set the views
        // here (0.4.169, the glyph stayed empty).
        self.symbol = symbol
        self.fill = fill
        self.ink = ink
        glyph.symbol = symbol ?? ""
        glyph.isHidden = symbol == nil
        count.isHidden = symbol != nil
        count.color = ink
        layer?.backgroundColor = fill.cgColor
        label.color = ink
        isHidden = true
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect],
                                       owner: self))
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    override func layout() {
        super.layout()
        placeParts()
    }

    /// With every new size, not only on a layout pass: the header sets the
    /// open width inside its animation, and the words kept the frame of an
    /// earlier pass, cut to "Needs Y…" or empty.
    override func setFrameSize(_ newSize: NSSize) {
        super.setFrameSize(newSize)
        placeParts()
    }

    private func placeParts() {
        let s = Self.size
        // The circle's content sits at the right end: it stays put while the
        // chip opens to the left.
        glyph.frame = NSRect(x: bounds.width - s + 4, y: 4, width: s - 8, height: s - 8)
        count.frame = NSRect(x: bounds.width - s, y: 0, width: s, height: s)
        spinner.frame = NSRect(x: bounds.width - s + 4, y: 4, width: s - 8, height: s - 8)
        // As wide as the words, whatever the chip's width now: the chip clips
        // them while it is narrower (opening reveals them), never cuts them.
        if battery != nil {
            // The battery leads and the words follow it: the chip opens to
            // the left, the battery going with its edge.
            batteryGlyph.frame = NSRect(x: 1, y: ((s - 11) / 2).rounded(), width: Self.batteryWidth - 2, height: 11)
            label.frame = NSRect(x: Self.batteryWidth + 4, y: 0, width: label.textWidth, height: s)
        } else {
            label.frame = NSRect(x: 8, y: 0, width: label.textWidth, height: s)
        }
    }

    /// Closed by the header for another chip: no callback of its own.
    func close() {
        guard isOpen else { return }
        isOpen = false
        layer?.zPosition = 0
        showWords(false)
    }

    func setOpen(_ open: Bool) {
        guard open != isOpen, !staysOpen else { return }
        isOpen = open
        layer?.zPosition = open ? 10 : 0
        // The icon tells what the chip is about as it opens: the check is written
        // again, the question tilts its head, a glint crosses the laptop (0.4.276).
        if open { glyph.play() }
        onOpenChange?(self)
    }

    /// Words fade in as it opens, out as it closes.
    func showWords(_ show: Bool) { label.animator().alphaValue = show ? 1 : 0 }

    /// Whether the pointer may open it now: not while another open chip
    /// covers this circle (0.4.170: two chips opened at once and overlapped).
    var mayOpen: ((HeaderChip, NSEvent) -> Bool)?

    /// A short rest before opening: a pointer sweeping across the row does
    /// not open every circle on its way, and the row does not jump under it.
    static let openDelay: TimeInterval = 0.12
    private var pendingOpen: DispatchWorkItem?

    override func mouseEntered(with event: NSEvent) {
        guard mayOpen?(self, event) ?? true else { return }
        pendingOpen?.cancel()
        let work = DispatchWorkItem { [weak self] in
            guard let self, let window = self.window else { return }
            let p = self.convert(window.mouseLocationOutsideOfEventStream, from: nil)
            if self.bounds.contains(p) { self.setOpen(true) }
        }
        pendingOpen = work
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.openDelay, execute: work)
    }
    override func mouseExited(with event: NSEvent) {
        pendingOpen?.cancel()
        pendingOpen = nil
        setOpen(false)
    }

    override func mouseDown(with event: NSEvent) {
        guard onClick == nil else { return }
        super.mouseDown(with: event)
    }
    override func mouseUp(with event: NSEvent) {
        guard let onClick else { return super.mouseUp(with: event) }
        if bounds.contains(convert(event.locationInWindow, from: nil)) { onClick() }
    }

    /// Number of commands in a jobs chip's words: "Python +2 running" is 3.
    static func jobCount(_ text: String) -> String {
        guard let r = text.range(of: #"\+(\d+)"#, options: .regularExpression),
              let more = Int(text[r].dropFirst()) else { return "1" }
        return String(1 + more)
    }

    /// `color` painted over `background`: the chip stays the same colour,
    /// but nothing under it shows through.
    static func opaque(_ color: NSColor, over background: NSColor) -> NSColor {
        guard let c = color.usingColorSpace(.deviceRGB), let b = background.usingColorSpace(.deviceRGB) else { return color }
        let a = c.alphaComponent
        return NSColor(deviceRed: c.redComponent * a + b.redComponent * (1 - a), // color: data
                       green: c.greenComponent * a + b.greenComponent * (1 - a),
                       blue: c.blueComponent * a + b.blueComponent * (1 - a), alpha: 1)
    }
}

/// A ring with a gap turning in a chip's circle: a shape layer, sharp at
/// every zoom, turned by Core Animation (no redraw per frame), only while shown.
final class ChipSpinnerView: NSView {
    private let ring = CAShapeLayer()
    var ink: NSColor = Palette.ink { didSet { ring.strokeColor = ink.cgColor } }
    var spinning = false {
        didSet {
            guard spinning != oldValue else { return }
            refreshMotion()
        }
    }

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        ring.fillColor = nil
        ring.lineWidth = 1.6
        ring.lineCap = .round
        ring.strokeStart = 0
        ring.strokeEnd = 0.72
        layer?.addSublayer(ring)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    override func layout() {
        super.layout()
        let r = bounds.insetBy(dx: ring.lineWidth / 2, dy: ring.lineWidth / 2)
        ring.frame = bounds
        ring.path = CGPath(ellipseIn: r, transform: nil)
    }

    override func setFrameSize(_ newSize: NSSize) {
        super.setFrameSize(newSize)
        needsLayout = true
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        refreshMotion()
    }

    override var isHidden: Bool { didSet { refreshMotion() } }

    private func refreshMotion() {
        guard spinning, window != nil, !isHidden else { return ring.removeAnimation(forKey: "spin") }
        guard ring.animation(forKey: "spin") == nil else { return }
        let spin = CABasicAnimation(keyPath: "transform.rotation.z")
        spin.fromValue = 0
        spin.toValue = -2 * Double.pi
        spin.duration = 0.9
        spin.repeatCount = .infinity
        ring.add(spin, forKey: "spin")
    }
}

/// The count in a circle, centred on its glyphs (0.4.170: a text field put
/// "1" off the middle of its circle).
final class CenteredCountView: NSView {
    var text = "" { didSet { needsDisplay = true } }
    var color: NSColor = Palette.ink { didSet { needsDisplay = true } }
    var font = NSFont.systemFont(ofSize: 10, weight: .bold)

    override func draw(_ dirtyRect: NSRect) {
        guard !text.isEmpty, let ctx = NSGraphicsContext.current?.cgContext else { return }
        let line = CTLineCreateWithAttributedString(NSAttributedString(string: text, attributes: [
            .font: font, .foregroundColor: color]))
        let glyphs = CTLineGetBoundsWithOptions(line, .useGlyphPathBounds)
        ctx.textMatrix = .identity
        ctx.textPosition = CGPoint(x: bounds.midX - glyphs.midX, y: bounds.midY - glyphs.midY)
        CTLineDraw(line, ctx)
    }

}

/// A battery as in the menu bar: outline and tip in the title's colour, the
/// fill as long as the charge, the same colour, red at 20% or less off power,
/// green while charging. No bolt, no circle. Shape layers:
/// sharp at any zoom.
final class BatteryGlyphView: NSView {
    static let low = Palette.errorSoft
    static let charging = Palette.success.dark

    var battery: MacBattery? { didSet { if battery != oldValue { refresh() } } }
    var ink: NSColor = Theme.remoteBadgeText { didSet { if ink != oldValue { refresh() } } }

    private let body = CAShapeLayer()
    private let tip = CAShapeLayer()
    private let level = CAShapeLayer()

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        for l in [body, tip, level] { layer?.addSublayer(l) }
        body.fillColor = nil
        body.lineWidth = 1.2
        refresh()
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    override func setFrameSize(_ newSize: NSSize) {
        super.setFrameSize(newSize)
        refresh()
    }

    /// The fill's colour for this charge (tests read it).
    static func fillColor(for b: MacBattery, ink: NSColor) -> NSColor {
        b.charging ? charging : b.isLow ? low : ink.withAlphaComponent(0.85)
    }

    private func refresh() {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        defer { CATransaction.commit() }
        let w = bounds.width, h = bounds.height
        guard w > 0, h > 0, let b = battery else { return }
        let bodyRect = NSRect(x: 0.6, y: 0.6, width: w - 3.2, height: h - 1.2)
        body.path = CGPath(roundedRect: bodyRect, cornerWidth: 3, cornerHeight: 3, transform: nil)
        body.strokeColor = ink.withAlphaComponent(0.55).cgColor
        tip.path = CGPath(roundedRect: NSRect(x: w - 1.8, y: h / 2 - 2, width: 1.8, height: 4),
                          cornerWidth: 0.8, cornerHeight: 0.8, transform: nil)
        tip.fillColor = ink.withAlphaComponent(0.55).cgColor
        let inner = bodyRect.insetBy(dx: 1.8, dy: 1.8)
        let share = CGFloat(max(4, min(100, b.percent))) / 100
        level.path = CGPath(roundedRect: NSRect(x: inner.minX, y: inner.minY, width: inner.width * share, height: inner.height),
                            cornerWidth: 1.5, cornerHeight: 1.5, transform: nil)
        level.fillColor = Self.fillColor(for: b, ink: ink).cgColor
    }
}
