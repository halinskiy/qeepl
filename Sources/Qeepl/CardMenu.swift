import AppKit

/// One choice in a card menu.
struct CardItem {
    var title: String
    var symbol: String
    var shortcut = ""
    var enabled = true
    /// A color choice (the note's color): such a group is one row of dots.
    var swatch: NSColor? = nil
    var selected = false
    /// Words under the pointer: why a grey item is grey (26.12).
    var tip: String? = nil
    var action: () -> Void
}

/// The menus Qeepl opens at the pointer: a soft card
/// in the ask deck's look instead of the system list. Option+right-click on
/// the canvas gives two big tiles (terminal, note); the window header and the note give
/// rows. The card grows out of the pointer, a click elsewhere, Esc, a scroll
/// or leaving Qeepl puts it away. One card at a time.
final class CardMenu: NSView {
    private(set) static weak var current: CardMenu?

    static let pad: CGFloat = 8
    static let tileHeight: CGFloat = 74
    static let rowHeight: CGFloat = 30

    private(set) var tiles: [CardTile] = []
    private(set) var rows: [CardRow] = []
    private(set) var links: [CardLink] = []
    private(set) var swatchRows: [CardSwatchRow] = []
    private var monitors: [Any] = []
    private var resignObserver: NSObjectProtocol?
    /// The menu bar opening (Settings, What's New, any item there) puts the
    /// card away like a click elsewhere (26.12: the card stayed over the
    /// Settings that opened from the menu bar).
    private var menuObserver: NSObjectProtocol?
    private(set) var isClosing = false
    /// The spot on the canvas the card belongs to, in its host's coordinates
    /// as the person sees it now (nil: gone). A card with one rides with the
    /// canvas: it opened at a plus, and when the camera moved it stayed on
    /// the screen while its plus went away (05.12).
    var anchor: (() -> NSPoint?)?
    private var anchorOffset = NSPoint.zero
    /// Once, when the card goes.
    var onClose: (() -> Void)?

    init(caption: String? = nil, tiles tileItems: [CardItem] = [], rows rowItems: [[CardItem]] = [],
         footer footerItems: [CardItem] = []) {
        let width: CGFloat = tileItems.isEmpty ? 220 : 240
        super.init(frame: NSRect(x: 0, y: 0, width: width, height: 10))
        wantsLayer = true
        layer?.backgroundColor = AskCardView.surface.cgColor
        layer?.cornerRadius = 16
        layer?.borderWidth = 1
        layer?.borderColor = Palette.ink.withAlphaComponent(0.10).cgColor
        let s = NSShadow()
        s.shadowColor = Palette.shade.withAlphaComponent(0.6)
        s.shadowBlurRadius = 22
        s.shadowOffset = NSSize(width: 0, height: -6)
        shadow = s
        setAccessibilityRole(.menu)

        let pad = Self.pad
        let inner = width - 2 * pad
        // Laid out from the top; the view is not flipped, so y is set at the end.
        var placed: [(NSView, CGFloat, CGFloat, CGFloat, CGFloat)] = []   // view, x, top, w, h
        var top = pad
        if let caption {
            let label = Self.label(caption, size: 11, weight: .semibold, alpha: 0.42)
            placed.append((label, pad + 4, top + 2, inner - 8, 16))
            top += 22
        }
        if !tileItems.isEmpty {
            let gap: CGFloat = 8
            let tw = ((inner - gap) / 2).rounded(.down)
            for (i, item) in tileItems.enumerated() {
                let tile = CardTile(item)
                tile.onClick = { [weak self] in self?.choose(item) }
                tiles.append(tile)
                let col = CGFloat(i % 2), line = CGFloat(i / 2)
                placed.append((tile, pad + col * (tw + gap), top + line * (Self.tileHeight + gap), tw, Self.tileHeight))
            }
            let lines = CGFloat((tileItems.count + 1) / 2)
            top += lines * Self.tileHeight + (lines - 1) * gap
        }
        for (g, group) in rowItems.enumerated() {
            if g > 0 || !tileItems.isEmpty {
                placed.append((Self.divider(), pad + 6, top + 4, inner - 12, 1))
                top += 9
            }
            if !group.isEmpty, group.allSatisfy({ $0.swatch != nil }) {
                let dots = CardSwatchRow(group) { [weak self] item in self?.choose(item) }
                swatchRows.append(dots)
                placed.append((dots, pad, top, inner, Self.rowHeight + 4))
                top += Self.rowHeight + 4
                continue
            }
            for item in group {
                let row = CardRow(item)
                row.onClick = { [weak self] in self?.choose(item) }
                rows.append(row)
                placed.append((row, pad, top, inner, Self.rowHeight))
                top += Self.rowHeight
            }
        }
        if !footerItems.isEmpty {
            placed.append((Self.divider(), pad + 6, top + 6, inner - 12, 1))
            top += 9
            for (i, item) in footerItems.enumerated() {
                let link = CardLink(item)
                link.onClick = { [weak self] in self?.choose(item) }
                links.append(link)
                let w = link.preferredWidth
                let x = i == 0 ? pad : width - pad - w
                placed.append((link, x, top, w, 26))
            }
            top += 26
        }
        let height = top + pad
        setFrameSize(NSSize(width: width, height: height))
        for (v, x, t, w, h) in placed {
            v.frame = NSRect(x: x, y: height - t - h, width: w, height: h)
            addSubview(v)
        }
    }

    required init?(coder: NSCoder) { fatalError("not used") }

    // MARK: Showing

    /// Puts the card at `point` (in `host`'s coordinates): below and right of
    /// the pointer, or flipped to whichever side has room.
    func show(in host: NSView, at point: NSPoint) {
        Self.current?.close(animated: false)
        let b = host.bounds.insetBy(dx: 8, dy: 8)
        var origin = NSPoint(x: point.x + 2, y: point.y - 2 - frame.height)
        var corner = NSPoint(x: 0, y: frame.height)   // where it grows from, in its own coordinates
        if origin.x + frame.width > b.maxX { origin.x = point.x - 2 - frame.width; corner.x = frame.width }
        if origin.y < b.minY { origin.y = point.y + 2; corner.y = 0 }
        origin.x = min(max(origin.x, b.minX), max(b.minX, b.maxX - frame.width))
        origin.y = min(max(origin.y, b.minY), max(b.minY, b.maxY - frame.height))
        setFrameOrigin(NSPoint(x: origin.x.rounded(), y: origin.y.rounded()))
        if let spot = anchor?() { anchorOffset = NSPoint(x: frame.minX - spot.x, y: frame.minY - spot.y) }
        host.addSubview(self)
        Self.current = self
        animateIn(from: corner)
        watch()
    }

    /// Back beside its spot after the camera moved; gone with it off the canvas.
    func follow() {
        guard !isClosing, let anchor, let host = superview else { return }
        guard let spot = anchor() else { return close(animated: false) }
        let origin = NSPoint(x: (spot.x + anchorOffset.x).rounded(), y: (spot.y + anchorOffset.y).rounded())
        if origin != frame.origin { setFrameOrigin(origin) }
        if !host.bounds.intersects(frame) { close(animated: false) }
    }

    private func animateIn(from corner: NSPoint) {
        guard let layer else { return }
        let fade = CABasicAnimation(keyPath: "opacity")
        fade.fromValue = 0
        fade.toValue = 1
        fade.duration = 0.14
        fade.timingFunction = CAMediaTimingFunction(name: .easeOut)
        layer.add(fade, forKey: "cardFade")
        guard !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion else { return }
        var t = CATransform3DMakeTranslation(corner.x, corner.y, 0)
        t = CATransform3DScale(t, 0.9, 0.9, 1)
        t = CATransform3DTranslate(t, -corner.x, -corner.y, 0)
        let spring = CASpringAnimation(keyPath: "transform")
        spring.fromValue = NSValue(caTransform3D: t)
        spring.toValue = NSValue(caTransform3D: CATransform3DIdentity)
        spring.mass = 1
        spring.stiffness = 420
        spring.damping = 28
        spring.duration = spring.settlingDuration
        layer.add(spring, forKey: "cardGrow")
    }

    /// Anything else the person does puts the card away; the click itself
    /// still goes where it was aimed.
    private func watch() {
        let mouse = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown, .otherMouseDown]) { [weak self] e in
            guard let self, !self.isClosing else { return e }
            if e.window !== self.window || !self.frame.contains(self.superview?.convert(e.locationInWindow, from: nil) ?? .zero) {
                self.close()
            }
            return e
        }
        let keys = NSEvent.addLocalMonitorForEvents(matching: [.keyDown]) { [weak self] e in
            guard let self, !self.isClosing else { return e }
            self.close()
            return e.keyCode == 53 ? nil : e   // Esc only closes
        }
        let camera = NSEvent.addLocalMonitorForEvents(matching: [.scrollWheel, .magnify, .smartMagnify]) { [weak self] e in
            // A two-finger click on the trackpad (the right click itself)
            // sends a scroll that only may begin, without moving: the card
            // closed the moment it opened (0.4.248). Only a real move closes it.
            if e.type == .scrollWheel, Self.isRestingScroll(e) { return e }
            // A card on a spot of the canvas rides with it instead.
            if let self, !self.isClosing, self.anchor == nil { self.close() }
            return e
        }
        monitors = [mouse, keys, camera].compactMap { $0 }
        resignObserver = NotificationCenter.default.addObserver(forName: NSApplication.didResignActiveNotification,
                                                                object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.close() }
        }
        menuObserver = NotificationCenter.default.addObserver(forName: NSMenu.didBeginTrackingNotification,
                                                              object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.close() }
        }
    }

    /// Fingers resting on the trackpad, or lifted: no distance travelled.
    static func isRestingScroll(_ e: NSEvent) -> Bool {
        let moved = abs(e.scrollingDeltaX) + abs(e.scrollingDeltaY) > 0.5
        let resting = e.phase.contains(.mayBegin) || e.phase.contains(.cancelled) || e.phase.contains(.ended)
            || e.momentumPhase.contains(.ended) || e.momentumPhase.contains(.cancelled)
        return resting || !moved
    }

    private func choose(_ item: CardItem) {
        guard item.enabled, !isClosing else { return }
        close()
        item.action()
    }

    func close(animated: Bool = true) {
        guard !isClosing else { return }
        isClosing = true
        for m in monitors { NSEvent.removeMonitor(m) }
        monitors = []
        if let resignObserver { NotificationCenter.default.removeObserver(resignObserver) }
        resignObserver = nil
        if let menuObserver { NotificationCenter.default.removeObserver(menuObserver) }
        menuObserver = nil
        if Self.current === self { Self.current = nil }
        let closed = onClose
        onClose = nil
        closed?()
        guard animated, let layer, window != nil else { removeFromSuperview(); return }
        CATransaction.begin()
        CATransaction.setCompletionBlock { [weak self] in self?.removeFromSuperview() }
        let fade = CABasicAnimation(keyPath: "opacity")
        fade.fromValue = 1
        fade.toValue = 0
        fade.duration = 0.1
        fade.fillMode = .forwards
        fade.isRemovedOnCompletion = false
        layer.add(fade, forKey: "cardOut")
        CATransaction.commit()
    }

    // MARK: Parts

    static func label(_ text: String, size: CGFloat, weight: NSFont.Weight, alpha: CGFloat) -> NSTextField {
        let l = NSTextField(labelWithString: text)
        l.font = .systemFont(ofSize: size, weight: weight)
        l.textColor = Palette.ink.withAlphaComponent(alpha)
        l.lineBreakMode = .byTruncatingTail
        return l
    }

    /// The width a one-line label needs (its intrinsic size comes out short
    /// before the first layout and the text ended in "…").
    static func textWidth(_ label: NSTextField) -> CGFloat {
        let measured = (label.stringValue as NSString).size(withAttributes: [.font: label.font ?? .systemFont(ofSize: 13)]).width
        let cell = label.cell?.cellSize(forBounds: NSRect(x: 0, y: 0, width: 1000, height: 100)).width ?? 0
        return ceil(max(measured, cell)) + 8   // the cell's own inset
    }

    /// Lucide's icon for the symbol when it has one (0.4.276), else the SF Symbol.
    static func icon(_ name: String, size: CGFloat) -> NSView {
        if let lucide = Lucide.name(forSymbol: name),
           let v = LucideIconView(name: lucide, size: round(size * 1.3), tint: Palette.ink.withAlphaComponent(0.88)) {
            return v
        }
        return symbol(name, size: size)
    }

    static func symbol(_ name: String, size: CGFloat) -> NSImageView {
        let config = NSImage.SymbolConfiguration(pointSize: size, weight: .regular)
        let image = NSImage(systemSymbolName: name, accessibilityDescription: nil)?.withSymbolConfiguration(config)
        let v = NSImageView(image: image ?? NSImage())
        v.contentTintColor = Palette.ink.withAlphaComponent(0.88)
        v.imageScaling = .scaleProportionallyDown
        return v
    }

    private static func divider() -> NSView {
        let v = NSView()
        v.wantsLayer = true
        v.layer?.backgroundColor = Palette.ink.withAlphaComponent(0.08).cgColor
        return v
    }
}

/// A big choice: icon, name and its keys under it.
final class CardTile: BannerControl {
    let item: CardItem
    init(_ item: CardItem) {
        self.item = item
        super.init(frame: .zero)
        translatesAutoresizingMaskIntoConstraints = true
        layer?.cornerRadius = 12
        setAccessibilityLabel(item.title)
        let icon = CardMenu.icon(item.symbol, size: 18)
        let title = CardMenu.label(item.title, size: 13, weight: .medium, alpha: 0.92)
        let keys = CardMenu.label(item.shortcut, size: 10.5, weight: .regular, alpha: 0.38)
        for l in [title, keys] { l.alignment = .center }
        for v in [icon, title, keys] { addSubview(v) }
        parts = (icon, title, keys)
        restyle()
    }
    required init?(coder: NSCoder) { fatalError("not used") }
    private var parts: (NSView, NSTextField, NSTextField)?

    override func layout() {
        super.layout()
        guard let (icon, title, keys) = parts else { return }
        let w = bounds.width, h = bounds.height
        icon.frame = NSRect(x: (w - 22) / 2, y: h - 12 - 22, width: 22, height: 22)
        title.frame = NSRect(x: 4, y: h - 40 - 17, width: w - 8, height: 17)
        keys.frame = NSRect(x: 4, y: h - 58 - 14, width: w - 8, height: 14)
    }

    private var played = false
    override func restyle() {
        // 0.12 under the pointer was hardly seen next to 0.06 (18.12, `HoverVisibilityTests`).
        let a: CGFloat = pressed ? 0.22 : hovered ? 0.16 : 0.06
        layer?.backgroundColor = Palette.ink.withAlphaComponent(a).cgColor
        // Its icon's motion as the pointer comes in, once per entry.
        if hovered, !played, let icon = parts?.0 as? LucideIconView { icon.play() }
        played = hovered
    }
}

/// A row: icon, name, keys on the right. A disabled row is dim and silent.
final class CardRow: BannerControl {
    let item: CardItem
    init(_ item: CardItem) {
        self.item = item
        super.init(frame: .zero)
        translatesAutoresizingMaskIntoConstraints = true
        layer?.cornerRadius = 7
        setAccessibilityLabel(item.title)
        setAccessibilityEnabled(item.enabled)
        setHoverTip(item.tip)
        let icon = CardMenu.icon(item.symbol, size: 13)
        let title = CardMenu.label(item.title, size: 13, weight: .regular, alpha: 0.92)
        let keys = CardMenu.label(item.shortcut, size: 12, weight: .regular, alpha: 0.38)
        keys.alignment = .right
        for v in [icon, title, keys] { addSubview(v) }
        parts = (icon, title, keys)
        alphaValue = item.enabled ? 1 : 0.35
        restyle()
    }
    required init?(coder: NSCoder) { fatalError("not used") }
    private var parts: (NSView, NSTextField, NSTextField)?

    override func layout() {
        super.layout()
        guard let (icon, title, keys) = parts else { return }
        let h = bounds.height
        icon.frame = NSRect(x: 9, y: (h - 16) / 2, width: 16, height: 16)
        let kw = CardMenu.textWidth(keys)
        keys.frame = NSRect(x: bounds.width - 10 - kw, y: (h - 16) / 2, width: kw, height: 16)
        title.frame = NSRect(x: 32, y: (h - 17) / 2, width: max(0, keys.frame.minX - 38), height: 17)
    }

    private var played = false
    override func restyle() {
        guard item.enabled else { layer?.backgroundColor = nil; return }
        let a: CGFloat = pressed ? 0.14 : hovered ? 0.09 : 0
        layer?.backgroundColor = a == 0 ? nil : Palette.ink.withAlphaComponent(a).cgColor
        if hovered, !played, let icon = parts?.0 as? LucideIconView { icon.play() }
        played = hovered
    }

    override func mouseUp(with event: NSEvent) {
        guard item.enabled else { return }
        super.mouseUp(with: event)
    }
}

/// The note's colors in one row of dots; the current one ringed.
final class CardSwatchRow: NSView {
    private(set) var dots: [CardSwatch] = []
    init(_ items: [CardItem], choose: @escaping (CardItem) -> Void) {
        super.init(frame: .zero)
        for item in items {
            let dot = CardSwatch(item)
            dot.onClick = { choose(item) }
            dots.append(dot)
            addSubview(dot)
        }
    }
    required init?(coder: NSCoder) { fatalError("not used") }
    override func layout() {
        super.layout()
        let d: CGFloat = 22, gap: CGFloat = 8
        for (i, dot) in dots.enumerated() {
            dot.frame = NSRect(x: 9 + CGFloat(i) * (d + gap), y: (bounds.height - d) / 2, width: d, height: d)
        }
    }
}

final class CardSwatch: BannerControl {
    let item: CardItem
    init(_ item: CardItem) {
        self.item = item
        super.init(frame: .zero)
        translatesAutoresizingMaskIntoConstraints = true
        setAccessibilityLabel(item.title)
        setHoverTip(item.title)
        restyle()
    }
    required init?(coder: NSCoder) { fatalError("not used") }
    override func layout() { super.layout(); layer?.cornerRadius = bounds.width / 2; restyle() }
    override func restyle() {
        layer?.backgroundColor = item.swatch?.cgColor
        layer?.borderColor = Palette.ink.withAlphaComponent(item.selected ? 0.95 : hovered ? 0.6 : 0.18).cgColor
        layer?.borderWidth = item.selected ? 2.5 : 1.5
    }
}

/// The quiet choices at the bottom: words that brighten under the pointer.
final class CardLink: BannerControl {
    private let label: NSTextField
    init(_ item: CardItem) {
        label = CardMenu.label(item.shortcut.isEmpty ? item.title : "\(item.title)  \(item.shortcut)",
                               size: 11.5, weight: .regular, alpha: 0.5)
        super.init(frame: .zero)
        translatesAutoresizingMaskIntoConstraints = true
        layer?.cornerRadius = 6
        setAccessibilityLabel(item.title)
        addSubview(label)
        restyle()
    }
    required init?(coder: NSCoder) { fatalError("not used") }

    var preferredWidth: CGFloat { CardMenu.textWidth(label) + 12 }

    override func layout() {
        super.layout()
        label.frame = NSRect(x: 6, y: (bounds.height - 15) / 2, width: bounds.width - 12, height: 15)
    }

    override func restyle() {
        label.textColor = Palette.ink.withAlphaComponent(pressed ? 1 : hovered ? 0.88 : 0.5)
        layer?.backgroundColor = hovered ? Palette.ink.withAlphaComponent(0.1).cgColor : nil
    }
}

// MARK: - The three menus

extension CanvasViewController {
    /// Option+right-click on the empty canvas (without presets:
    /// the new terminal asks which to run itself).
    @discardableResult
    func showCanvasCard(for event: NSEvent, cell: NSRect? = nil) -> CardMenu {
        let world = worldView.convert(event.locationInWindow, from: nil)
        func frame(_ kind: PaneKind) -> NSRect {
            if let cell { return cell }   // the plus's cell (variant 7)
            let s = kind.defaultSize
            return NSRect(x: (world.x - s.width / 2).rounded(), y: (world.y - s.height / 2).rounded(),
                          width: s.width, height: s.height)
        }
        // The plus's card only makes a window.
        let share = cell == nil ? shareCanvasCardItems() : []
        let shareRows = share.isEmpty ? [] : [share]
        let card = CardMenu(
            tiles: [CardItem(title: L("Terminal"), symbol: "apple.terminal", shortcut: "⌘T") { [weak self] in
                        _ = self?.newTerminalByPerson(frame: frame(.terminal)) },
                    CardItem(title: L("Note"), symbol: "note.text", shortcut: "⌥⌘N") { [weak self] in
                        self?.newNoteByPerson(frame: frame(.note)) }],
            rows: shareRows)
        // The two tiles and sharing (29.11, 20.12): Overview and Actual Size stay in View
        // and on ⌘9 / ⌘0.
        let spot = seenWorldPoint(fromWindow: event.locationInWindow)
        card.anchor = { [weak self] in
            guard let self else { return nil }
            return self.view.convert(self.seenWindowPoint(fromWorld: spot), from: nil)
        }
        card.show(in: view, at: view.convert(event.locationInWindow, from: nil))
        return card
    }

    /// Rows at the pointer, anywhere over the canvas window.
    @discardableResult
    func showRowsCard(_ rows: [[CardItem]], for event: NSEvent) -> CardMenu {
        let card = CardMenu(rows: rows)
        card.show(in: view, at: view.convert(event.locationInWindow, from: nil))
        return card
    }
}

extension CanvasWindowView {
    /// The end of every window's card, whatever it holds: sharing and Lock Window.
    func windowCardItems() -> [CardItem] {
        (controller?.shareCardItems(for: self) ?? []) + [lockCardItem()]
    }

    /// The card of what the window holds, for a right click outside its text:
    /// on the header or an empty part.
    func showCard(for event: NSEvent) {
        if let t = ((contentPane as? TerminalPane)?.terminal ?? (contentPane as? RemoteTerminalPane)?.terminal) as? PaneTerminalView {
            // No link is under this pointer.
            t.rightClickFromAbove = true
            t.rightClickedLink = nil
            return t.rightMouseDown(with: event)
        }
        guard let pane = contentPane as? NotePane else {
            controller?.showRowsCard([windowCardItems()], for: event)
            return
        }
        let text = pane.textView
        let edit = !pane.boardShown ? [NoteTextView.editRows(for: text)] : []
        controller?.showRowsCard(edit + text.noteRows(window: self), for: event)
    }

    /// "Lock Window" as a card row.
    func lockCardItem() -> CardItem {
        CardItem(title: L("Lock Window"), symbol: "lock") { [weak self] in
            guard let self else { return }
            self.controller?.setLocked(self, true)
        }
    }
}
