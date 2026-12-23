import AppKit

/// The choice inside a new window, one look for a terminal's presets and a
/// note's archive: the board's own tasks (0.4.447). A tab names the list,
/// the plain thing (Terminal, New note) is the first card, filled with the
/// theme's secondary, and under it a card per row. Drawn by hand in one
/// flipped view; a subclass says what the rows are.
class BoardPicker: NSView, CursorProviding {
    /// One card of the list.
    struct Card {
        enum Lead {
            /// A subscription's color.
            case dot(NSColor?)
            /// An archived note: how much of it was done.
            case tasks(done: Int, total: Int)
        }
        var lead: Lead
        var title: String
        /// Letters of the title a search found.
        var found: [NSRange] = []
        /// After the title, quiet: the other Mac's name.
        var note: String?
        /// At the right, quiet: the command, the day.
        var detail: String
        var pill: String?
    }

    static let inset: CGFloat = 16
    static let headerHeight: CGFloat = 50
    static let headerInset: CGFloat = 24
    static let mainTop: CGFloat = 64
    static let cardHeight = BoardCard.rowHeight
    static let gap: CGFloat = 8
    static let rowHeight = cardHeight + gap
    static let listTop = mainTop + rowHeight
    private static let radius: CGFloat = 18
    /// The last cards fade out here when the list goes on.
    private static let fade: CGFloat = 30

    static let words = NSFont.systemFont(ofSize: 17)
    static let wordsBold = NSFont.systemFont(ofSize: 17, weight: .semibold)
    private static let small = NSFont.systemFont(ofSize: 15)
    private static let pillFont = NSFont.monospacedDigitSystemFont(ofSize: 13, weight: .medium)

    var isOpen = false
    /// How far the list is scrolled, in points.
    private(set) var scrolled: CGFloat = 0
    /// The scroll gesture in hand began with Option: the list's to its end.
    private var ownsWheel = false
    /// The pointer over the filled first card: it goes a shade darker.
    private(set) var mainHovered = false
    private(set) var look = BoardLook(ink: Palette.ink, dark: true)
    /// Drawn by the picker itself: a picture of the window (Cmd+Shift+C,
    /// sleep) does not take a layer's background.
    private var ground: NSColor = .clear

    // MARK: What a subclass shows

    var cardCount: Int { 0 }
    func card(_ index: Int) -> Card { Card(lead: .dot(nil), title: "", detail: "") }
    /// 0 the first card, i ≥ 1 the card i - 1 of the list.
    var selection: Int { 0 }
    func select(row: Int) {}
    func chooseSelected() {}
    /// The tab over the cards and how many there are.
    var tab: (name: String, count: String) { ("", "") }
    var mainTitle: String { "" }
    var mainDetail: String? { nil }
    var mainKey: String { "" }
    /// Said where the list would be when it is empty.
    var emptyWords: String? { nil }

    // MARK: -

    override var isFlipped: Bool { true }

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        isHidden = true
        setAccessibilityElement(true)
        NotificationCenter.default.addObserver(self, selector: #selector(themeChanged), name: .qeeplColorThemeChanged, object: nil)
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    @objc private func themeChanged() { needsDisplay = true }

    func show(dark: Bool, ground: NSColor) {
        let paper = Theme.noteColor(nil)
        look = BoardLook(ink: dark ? paper.dark.text : paper.light.text, dark: dark)
        appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
        self.ground = ground
        scrolled = 0
        ownsWheel = false
        mainHovered = false
        isOpen = true
        isHidden = false
        needsLayout = true
        needsDisplay = true
    }

    override func setFrameSize(_ size: NSSize) {
        super.setFrameSize(size)
        scrolled = min(scrolled, farthest)
        needsDisplay = true
    }

    /// Gone with its window, no choice made.
    func dismiss() {
        isOpen = false
        isHidden = true
        removeFromSuperview()
    }

    // MARK: Geometry

    var mainRect: NSRect { NSRect(x: Self.inset, y: Self.mainTop, width: bounds.width - Self.inset * 2, height: Self.cardHeight) }
    private var listRect: NSRect { NSRect(x: 0, y: Self.listTop, width: bounds.width, height: max(0, bounds.height - Self.listTop)) }
    /// The end of the scroll: the last card stands clear of the bottom edge.
    private var farthest: CGFloat { max(0, CGFloat(cardCount) * Self.rowHeight - Self.gap + Self.inset - listRect.height) }
    /// How many whole cards fit.
    var visibleRows: Int { max(1, Int((listRect.height + Self.gap) / Self.rowHeight)) }

    func cardRect(_ index: Int) -> NSRect {
        NSRect(x: Self.inset, y: Self.listTop + CGFloat(index) * Self.rowHeight - scrolled,
               width: bounds.width - Self.inset * 2, height: Self.cardHeight)
    }

    func row(at p: NSPoint) -> Int? {
        if mainRect.contains(p) { return 0 }
        guard listRect.contains(p) else { return nil }
        let index = Int((p.y - Self.listTop + scrolled) / Self.rowHeight)
        return index < cardCount && cardRect(index).contains(p) ? index + 1 : nil
    }

    /// Keeps the chosen card in sight after the arrows moved to it.
    func revealSelection() {
        let i = selection - 1
        if i >= 0 {
            let top = CGFloat(i) * Self.rowHeight
            // The next card's top shows under it, clear of the fade.
            scrolled = min(max(scrolled, top + Self.cardHeight + Self.fade - listRect.height), top)
            scrolled = min(max(0, scrolled), farthest)
        }
        needsDisplay = true
    }

    func scrollToTop() { scrolled = 0 }

    // MARK: Drawing

    /// One line, centred in the height of `rect`, cut with … when too long.
    private func draw(_ s: NSAttributedString, in rect: NSRect, alignment: NSTextAlignment = .left,
                      cut: NSLineBreakMode = .byTruncatingTail) {
        guard rect.width > 0 else { return }
        let m = NSMutableAttributedString(attributedString: s)
        let style = NSMutableParagraphStyle()
        style.lineBreakMode = cut
        style.alignment = alignment
        m.addAttribute(.paragraphStyle, value: style, range: NSRange(location: 0, length: m.length))
        let h = ceil(s.size().height)
        m.draw(with: NSRect(x: rect.minX, y: rect.midY - h / 2, width: rect.width, height: h),
               options: [.usesLineFragmentOrigin, .truncatesLastVisibleLine])
    }

    private func line(_ s: String, _ font: NSFont, _ color: NSColor) -> NSAttributedString {
        NSAttributedString(string: s, attributes: [.font: font, .foregroundColor: color])
    }

    /// A board pill at the right edge; gives back where it starts.
    private func pill(_ s: String, right: CGFloat, midY: CGFloat, fill: NSColor, ink: NSColor) -> CGFloat {
        let t = line(s, Self.pillFont, ink), size = t.size()
        let w = max(28, ceil(size.width) + 20)
        let r = NSRect(x: right - w, y: midY - 14, width: w, height: 28)
        fill.setFill()
        NSBezierPath(roundedRect: r, xRadius: 14, yRadius: 14).fill()
        t.draw(at: NSPoint(x: r.midX - size.width / 2, y: r.midY - size.height / 2))
        return r.minX
    }

    /// Where a card's circle stands, as on the board.
    private func leadBox(_ card: NSRect) -> NSRect { NSRect(x: card.minX + 16, y: card.midY - 12, width: 24, height: 24) }

    private func drawLead(_ lead: Card.Lead, in box: NSRect) {
        switch lead {
        case .dot(let color):
            (color ?? look.faint).setFill()
            NSBezierPath(ovalIn: box.insetBy(dx: 4.5, dy: 4.5)).fill()
        case .tasks(let done, let total) where total > 0 && done >= total:
            look.success.setFill()
            NSBezierPath(ovalIn: box).fill()
            Lucide.draw("check", in: box.insetBy(dx: 4.5, dy: 4.5), lineWidth: 3, color: look.onAccent)
        case .tasks(let done, let total):
            let ring = NSBezierPath(ovalIn: box.insetBy(dx: 1, dy: 1))
            ring.lineWidth = 2
            (total > 0 ? look.primary.withAlphaComponent(0.35) : look.track).setStroke()
            ring.stroke()
            guard total > 0, done > 0 else { return }
            look.primary.setStroke()
            let arc = NSBezierPath()
            // Flipped: from the top, clockwise.
            arc.appendArc(withCenter: NSPoint(x: box.midX, y: box.midY), radius: 11, startAngle: -90,
                          endAngle: -90 + 360 * CGFloat(done) / CGFloat(total), clockwise: false)
            arc.lineWidth = 2
            arc.lineCapStyle = .round
            arc.stroke()
        }
    }

    private func drawHeader() {
        let x = Self.headerInset, bottom = Self.headerHeight
        let name = line(tab.name, Self.wordsBold, look.ink)
        let words = NSMutableAttributedString(attributedString: name)
        words.append(line("  " + tab.count, Self.small, look.faint))
        draw(words, in: NSRect(x: x, y: 0, width: bounds.width - x * 2, height: bottom))
        look.tabLine.setFill()
        NSRect(x: x, y: bottom - 1, width: bounds.width - x * 2, height: 1).fill()
        look.ink.setFill()
        NSBezierPath(roundedRect: NSRect(x: x, y: bottom - BoardHeader.underline, width: ceil(name.size().width), height: BoardHeader.underline),
                     xRadius: 1.5, yRadius: 1.5).fill()
    }

    /// The plain thing, always filled, chosen or not.
    private func drawMain() {
        let r = mainRect, box = leadBox(r), fill = look.secondary
        (mainHovered ? Palette.mix(Palette.shade, over: fill, Palette.filledRowHover) : fill).setFill()
        NSBezierPath(roundedRect: r, xRadius: Self.radius, yRadius: Self.radius).fill()
        // The light look's secondaries are deep: white words on them.
        let ink = look.dark ? Palette.onAccent : Palette.ink
        ink.withAlphaComponent(0.14).setFill()
        NSBezierPath(ovalIn: box).fill()
        Lucide.draw("plus", in: box.insetBy(dx: 4.5, dy: 4.5), lineWidth: 3, color: ink)
        let right = pill(mainKey, right: r.maxX - 14, midY: r.midY, fill: ink.withAlphaComponent(0.14), ink: ink.withAlphaComponent(0.8)) - 12
        let words = NSMutableAttributedString(attributedString: line(mainTitle, Self.wordsBold, ink))
        if let detail = mainDetail { words.append(line("  " + detail, Self.words, ink.withAlphaComponent(0.68))) }
        draw(words, in: NSRect(x: box.maxX + 12, y: r.minY, width: right - box.maxX - 12, height: r.height))
    }

    /// The chosen card, by the arrows or the pointer, answers as the board's
    /// outlined buttons do (More, a poll's options): its edge and its words
    /// brighten, the fill stays.
    private func drawCard(_ index: Int) {
        let c = card(index), r = cardRect(index), box = leadBox(r), chosen = selection == index + 1
        let path = NSBezierPath(roundedRect: r.insetBy(dx: 0.5, dy: 0.5), xRadius: Self.radius, yRadius: Self.radius)
        look.glass.setFill()
        path.fill()
        (chosen ? look.edgeChosen : look.edge).setStroke()
        path.lineWidth = 1
        path.stroke()
        drawLead(c.lead, in: box)
        var right = r.maxX - 14
        if let p = c.pill { right = pill(p, right: right, midY: r.midY, fill: chosen ? look.pillHover : look.pill, ink: chosen ? look.ink : look.dim) - 12 }
        let left = box.maxX + 12
        let title = NSMutableAttributedString(attributedString: line(c.title, Self.words, chosen ? look.ink : look.dim))
        for f in c.found { title.addAttribute(.foregroundColor, value: look.secondary, range: f) }
        if let note = c.note { title.append(line("  " + note, Self.small, chosen ? look.dim : look.faint)) }
        let detail = line(c.detail, Self.small, chosen ? look.dim : look.faint)
        // The title first; what it leaves, up to 60 %, is the detail's.
        let room = right - left
        let want = ceil(detail.size().width) + 1
        let detailWidth = min(want, max(room * 0.4, min(room * 0.62, room - ceil(title.size().width) - 24)))
        draw(detail, in: NSRect(x: right - detailWidth, y: r.minY, width: detailWidth, height: r.height), alignment: .right, cut: .byTruncatingMiddle)
        draw(title, in: NSRect(x: left, y: r.minY, width: room - detailWidth - 20, height: r.height))
    }

    override func draw(_ dirtyRect: NSRect) {
        ground.setFill()
        bounds.fill()
        drawHeader()
        drawMain()
        let list = listRect
        guard list.height > 0 else { return }
        if cardCount == 0, let words = emptyWords {
            draw(line(words, Self.words, look.faint), in: NSRect(x: leadBox(mainRect).minX, y: Self.listTop, width: mainRect.width - 32, height: Self.cardHeight))
        }
        NSGraphicsContext.saveGraphicsState()
        NSBezierPath(rect: list).addClip()
        for i in 0..<cardCount where cardRect(i).intersects(list) { drawCard(i) }
        // The list goes on: its cut end melts into the window.
        let clear = ground.withAlphaComponent(0)
        if scrolled < farthest - 0.5 {
            let height = min(Self.fade, list.height)
            NSGradient(starting: clear, ending: ground)?.draw(in: NSRect(x: 0, y: list.maxY - height, width: list.width, height: height), angle: 90)
        }
        if scrolled > 0.5 {
            NSGradient(starting: ground, ending: clear)?.draw(in: NSRect(x: 0, y: list.minY, width: list.width, height: min(12, list.height)), angle: 90)
        }
        NSGraphicsContext.restoreGraphicsState()
    }

    // MARK: Pointer

    /// The hand over a card, an arrow elsewhere: the text cursor of what is
    /// under the picker does not show.
    func cursor(atWindowPoint point: NSPoint) -> NSCursor? {
        guard isOpen else { return nil }
        return row(at: convert(point, from: nil)) != nil ? .pointingHand : .arrow
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        trackingAreas.forEach(removeTrackingArea)
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseMoved, .mouseEnteredAndExited, .activeAlways, .inVisibleRect],
                                       owner: self))
    }

    /// The pointer at `p` (view points), or gone (nil).
    func hover(at p: NSPoint?) {
        let over = isOpen && p.map { mainRect.contains($0) } == true
        if over != mainHovered {
            mainHovered = over
            needsDisplay = true
        }
        guard isOpen, let p, let r = row(at: p), r != selection else { return }
        select(row: r)
        needsDisplay = true
    }

    override func mouseMoved(with event: NSEvent) { hover(at: convert(event.locationInWindow, from: nil)) }
    override func mouseExited(with event: NSEvent) { hover(at: nil) }

    /// Where the keyboard goes on a press beside the cards.
    func takeKeyboard() { window?.makeFirstResponder(self) }

    override func mouseDown(with event: NSEvent) {
        guard isOpen else { return }
        guard let r = row(at: convert(event.locationInWindow, from: nil)) else { takeKeyboard(); return }
        select(row: r)
        needsDisplay = true
        chooseSelected()
    }

    /// Option and the wheel move a long list, as everywhere in windows; the
    /// wheel alone stays the canvas's (14.12: the list went off by itself).
    func routeScroll(_ event: NSEvent) -> Bool {
        guard isOpen, !isHiddenOrHasHiddenAncestor, let window, event.window === window else { return false }
        let p = convert(event.locationInWindow, from: nil)
        // Decided where the gesture begins: its momentum goes the same way.
        let fresh = event.phase.contains(.began) || event.phase.contains(.mayBegin)
            || (event.phase.isEmpty && event.momentumPhase.isEmpty)
        if fresh {
            ownsWheel = event.modifierFlags.contains(.option) && !event.modifierFlags.contains(.command) && bounds.contains(p)
        }
        guard ownsWheel else { return false }
        let before = scrolled
        scrolled = min(max(0, scrolled - event.scrollingDeltaY * (event.hasPreciseScrollingDeltas ? 1 : Self.rowHeight / 2)), farthest)
        if scrolled != before {
            // The card that came under the pointer is the chosen one now.
            hover(at: p)
            needsDisplay = true
        }
        return true
    }
}
