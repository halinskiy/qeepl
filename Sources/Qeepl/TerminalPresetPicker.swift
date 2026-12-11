import AppKit

/// The choice inside a new terminal (0.4.162): my three
/// Claudes and the plain shell, instead of looking for the right command in a
/// history full of other lines. Like the new-note picker: only people see it
/// (agents open terminals over IPC without it), arrows and Enter or a click
/// pick a row, 1…9 a preset at once. Esc, the "Terminal" row or typing
/// anything else leave the shell as it is; the terminal never closes. Focus
/// leaving it (the title bar pressed to move the window) keeps it open.
/// Drawn by hand in one flipped view that takes the keys itself.
final class TerminalPresetPicker: NSView, CursorProviding {
    typealias Choice = TerminalPresetPickerModel.Choice

    static let rowHeight: CGFloat = 36
    private static let inset: CGFloat = 32
    private static let listTop: CGFloat = 72
    /// The plain shell stands apart under the presets, as tall as New note in the note picker.
    private static let shellGap: CGFloat = 12
    private static let shellRowHeight: CGFloat = 44
    /// Everything but the preset rows: head, the Terminal row, footer.
    static let chromeHeight: CGFloat = listTop + shellGap + shellRowHeight + 8 + 24 + 16

    /// The choice, and the key that ended it by typing (it goes on to the shell).
    var onChoose: ((Choice, NSEvent?) -> Void)?
    private(set) var model = TerminalPresetPickerModel(presets: [])
    /// Each preset's subscription: its row in that color.
    private(set) var kinds: [Subscription?] = []
    private(set) var isOpen = false
    private(set) var scrollRow = 0
    private var wheel: CGFloat = 0
    /// The pointer over the always-filled Terminal row: it goes a shade
    /// darker, so the row answers the cursor like a button (Kostya, 11.12).
    private(set) var shellHovered = false
    private var palette = Theme.archivePicker(dark: true)
    /// The terminal's ground, drawn by the picker itself: a picture of the
    /// window (Cmd+Shift+C, sleep) does not take a layer's background.
    private var ground: NSColor = .clear
    // The same list as the note picker (10.12): the board's type, the chosen
    // row filled with the theme's primary.
    private let mono = NSFont.systemFont(ofSize: 16)
    private let monoBold = NSFont.systemFont(ofSize: 17, weight: .semibold)
    private var accent: NSColor { Palette.primary(light: !palette.isDark) }
    private var onAccent: NSColor { Palette.onAccent }
    private var onAccentMuted: NSColor { Palette.onAccent.withAlphaComponent(0.6) }

    override var isFlipped: Bool { true }
    override var acceptsFirstResponder: Bool { isOpen }

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        isHidden = true
        setAccessibilityElement(true)
        setAccessibilityRole(.list)
        setAccessibilityLabel(L("New terminal: preset"))
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    func open(presets: [TerminalPreset], light: Bool, background: NSColor) {
        model = TerminalPresetPickerModel(presets: presets)
        kinds = presets.map { Subscription.kind(of: $0.command) }
        palette = Theme.archivePicker(dark: !light)
        appearance = NSAppearance(named: light ? .aqua : .darkAqua)
        ground = background
        scrollRow = 0
        wheel = 0
        shellHovered = false
        isOpen = true
        isHidden = false
        needsDisplay = true
    }

    var visibleRows: Int {
        let fit = Int(max(0, bounds.height - Self.chromeHeight) / Self.rowHeight)
        return max(1, min(model.presets.count, fit))
    }

    // MARK: Geometry

    private func rowRect(_ visibleIndex: Int) -> NSRect {
        NSRect(x: 16, y: Self.listTop + CGFloat(visibleIndex) * Self.rowHeight, width: bounds.width - 32,
               height: Self.rowHeight)
    }
    private var listBottom: CGFloat { Self.listTop + CGFloat(visibleRows) * Self.rowHeight }
    private var shellRowRect: NSRect {
        NSRect(x: 16, y: listBottom + Self.shellGap, width: bounds.width - 32, height: Self.shellRowHeight)
    }

    func row(at p: NSPoint) -> Int? {
        if shellRowRect.contains(p) { return model.shellRow }
        for i in 0..<visibleRows where rowRect(i).contains(p) {
            let index = scrollRow + i
            return index < model.presets.count ? index : nil
        }
        return nil
    }

    // MARK: Drawing

    private func text(_ s: String, _ color: NSColor, bold: Bool = false) -> NSAttributedString {
        NSAttributedString(string: s, attributes: [.font: bold ? monoBold : mono, .foregroundColor: color])
    }
    /// One line, vertically centred in `rect`, cut with … when too long.
    private func draw(_ s: NSAttributedString, in rect: NSRect, alignment: NSTextAlignment = .left) {
        guard rect.width > 0 else { return }
        let m = NSMutableAttributedString(attributedString: s)
        let style = NSMutableParagraphStyle()
        style.lineBreakMode = .byTruncatingTail
        style.alignment = alignment
        m.addAttribute(.paragraphStyle, value: style, range: NSRange(location: 0, length: m.length))
        let h = ceil(monoBold.ascender - monoBold.descender + monoBold.leading)
        m.draw(with: NSRect(x: rect.minX, y: rect.midY - h / 2, width: rect.width, height: h),
               options: [.usesLineFragmentOrigin, .truncatesLastVisibleLine])
    }
    private func separator(at y: CGFloat) {
        palette.separator.setFill()
        NSRect(x: Self.inset, y: y, width: bounds.width - Self.inset * 2, height: 1).fill()
    }
    private func selectionBackground(_ rect: NSRect, hovered: Bool = false) {
        (hovered ? Palette.mix(Palette.shade, over: accent, Palette.filledRowHover) : accent).setFill()
        NSBezierPath(roundedRect: rect, xRadius: 12, yRadius: 12).fill()
    }
    private func keycap(_ s: String, right: CGFloat, midY: CGFloat, onFill: Bool) {
        let words = NSAttributedString(string: s, attributes: [
            .font: NSFont.systemFont(ofSize: 12), .foregroundColor: onFill ? onAccentMuted : palette.muted])
        let w = max(24, ceil(words.size().width) + 12)
        let cap = NSRect(x: right - w, y: midY - 10, width: w, height: 20)
        (onFill ? onAccent.withAlphaComponent(0.12) : palette.selection).setFill()
        NSBezierPath(roundedRect: cap, xRadius: 5, yRadius: 5).fill()
        let size = words.size()
        words.draw(at: NSPoint(x: cap.midX - size.width / 2, y: cap.midY - size.height / 2))
    }

    override func draw(_ dirtyRect: NSRect) {
        ground.setFill()
        bounds.fill()
        let w = bounds.width, right = w - Self.inset
        draw(text(L("New terminal"), palette.text, bold: true),
             in: NSRect(x: Self.inset, y: 24, width: w - Self.inset * 2, height: 24))
        separator(at: 64)

        let keyWidth: CGFloat = 24
        let nameWidth = min(240, max(120, (w - Self.inset * 2) * 0.35))
        for i in 0..<visibleRows {
            let index = scrollRow + i
            guard index < model.presets.count else { break }
            let p = model.presets[index], rect = rowRect(i)
            let selected = model.selection == index
            if selected { selectionBackground(rect.insetBy(dx: 0, dy: 1)) }
            var x = Self.inset
            // The subscription's color as a dot before the name.
            if index < kinds.count, let color = kinds[index]?.color {
                color.setFill()
                NSBezierPath(ovalIn: NSRect(x: x, y: rect.midY - 5, width: 10, height: 10)).fill()
                if selected {
                    onAccent.withAlphaComponent(0.5).setStroke()
                    NSBezierPath(ovalIn: NSRect(x: x, y: rect.midY - 5, width: 10, height: 10)).stroke()
                }
            }
            x += 22
            draw(text(p.name, selected ? onAccent : palette.text),
                 in: NSRect(x: x, y: rect.minY, width: nameWidth - 16 - 22, height: rect.height))
            let commandX = Self.inset + nameWidth
            draw(text(p.command, selected ? onAccentMuted : palette.muted),
                 in: NSRect(x: commandX, y: rect.minY, width: right - keyWidth - 24 - commandX, height: rect.height))
            if index < 9 { keycap("\(index + 1)", right: right, midY: rect.midY, onFill: selected) }
        }
        if model.presets.count > visibleRows {
            let track = rowRect(0).union(rowRect(visibleRows - 1))
            let share = CGFloat(visibleRows) / CGFloat(model.presets.count)
            let offset = CGFloat(scrollRow) / CGFloat(model.presets.count)
            palette.separator.setFill()
            NSBezierPath(roundedRect: NSRect(x: w - 10, y: track.minY + track.height * offset, width: 3,
                                             height: max(16, track.height * share)), xRadius: 1.5, yRadius: 1.5).fill()
        }

        // The plain shell is always filled, chosen or not, like New note in
        // the note picker; no icon before its name.
        let shell = shellRowRect
        selectionBackground(shell, hovered: shellHovered)
        draw(text(L("Terminal"), onAccent, bold: true),
             in: NSRect(x: Self.inset, y: shell.minY, width: nameWidth - 16, height: shell.height))
        draw(text(L("plain shell"), onAccentMuted),
             in: NSRect(x: Self.inset + nameWidth, y: shell.minY, width: right - 48 - Self.inset - nameWidth,
                        height: shell.height))
        keycap("esc", right: right, midY: shell.midY, onFill: true)

        let footerY = shell.maxY + 8
        draw(text("\u{2191}\u{2193} " + L("Select") + "   \u{21A9} " + L("Run"), palette.muted),
             in: NSRect(x: Self.inset, y: footerY, width: w / 2, height: 24))
        draw(text(L("type for shell"), palette.muted),
             in: NSRect(x: w / 2, y: footerY, width: right - w / 2, height: 24), alignment: .right)
    }

    // MARK: Input

    func step(_ delta: Int) {
        model.step(delta)
        let i = model.selection
        if i < model.presets.count {
            if i < scrollRow { scrollRow = i }
            if i >= scrollRow + visibleRows { scrollRow = i - visibleRows + 1 }
        }
        needsDisplay = true
    }

    func select(_ row: Int) {
        model.select(row)
        needsDisplay = true
    }

    func choose() { finish(model.choice()) }

    func finish(_ choice: Choice, typed: NSEvent? = nil) {
        guard isOpen else { return }
        isOpen = false
        isHidden = true
        onChoose?(choice, typed)
    }

    /// Gone with its terminal, no choice made.
    func dismiss() {
        isOpen = false
        isHidden = true
        removeFromSuperview()
    }

    /// The key that would go to the shell had there been no picker. Handled:
    /// arrows, Tab, Enter, Esc, 1…9. Cmd shortcuts go on up the chain.
    @discardableResult
    func handleKey(keyCode: UInt16, characters: String?, modifiers: NSEvent.ModifierFlags,
                   event: NSEvent? = nil) -> Bool {
        guard isOpen else { return false }
        let flags = modifiers.intersection([.command, .control, .option, .shift])
        if flags.contains(.command) { return false }
        switch (keyCode, flags) {
        case (125, []): step(1)
        case (126, []): step(-1)
        case (48, []): step(1)
        case (48, [.shift]): step(-1)
        case (115, _): step(-model.rowCount)          // Home
        case (119, _): step(model.rowCount)           // End
        case (36, []), (76, []): choose()
        case (53, []): finish(.shell)
        default:
            if flags.isEmpty || flags == [.shift], let c = characters, c.count == 1, let d = Int(c),
               let pick = model.choice(digit: d) {
                finish(pick)
            } else {
                // Typing straight away: the shell it is, and the key goes there.
                finish(.shell, typed: event)
            }
        }
        return true
    }

    override func keyDown(with event: NSEvent) {
        if !handleKey(keyCode: event.keyCode, characters: event.characters, modifiers: event.modifierFlags,
                      event: event) {
            super.keyDown(with: event)
        }
    }

    /// The hand over a row, an arrow elsewhere: the terminal's I-beam under
    /// the picker does not show.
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

    /// The pointer at `p` (view points), or gone (nil): darkens the Terminal row under it.
    func hover(at p: NSPoint?) {
        let over = isOpen && p.map { shellRowRect.contains($0) } == true
        guard over != shellHovered else { return }
        shellHovered = over
        needsDisplay = true
    }

    override func mouseMoved(with event: NSEvent) {
        let p = convert(event.locationInWindow, from: nil)
        hover(at: p)
        guard isOpen, let r = row(at: p), r != model.selection else { return }
        select(r)
    }

    override func mouseExited(with event: NSEvent) { hover(at: nil) }

    override func mouseDown(with event: NSEvent) {
        guard isOpen else { return }
        guard let r = row(at: convert(event.locationInWindow, from: nil)) else {
            window?.makeFirstResponder(self)
            return
        }
        select(r)
        choose()
    }

    /// Scrolls over a long list move it, never the canvas under it.
    func routeScroll(_ event: NSEvent) -> Bool {
        guard isOpen, !isHiddenOrHasHiddenAncestor, let window, event.window === window,
              bounds.contains(convert(event.locationInWindow, from: nil)) else { return false }
        guard model.presets.count > visibleRows else { return false }
        wheel += event.hasPreciseScrollingDeltas ? event.scrollingDeltaY : event.scrollingDeltaY * Self.rowHeight
        while wheel <= -Self.rowHeight { scrollRow += 1; wheel += Self.rowHeight }
        while wheel >= Self.rowHeight { scrollRow -= 1; wheel -= Self.rowHeight }
        scrollRow = min(max(0, scrollRow), model.presets.count - visibleRows)
        needsDisplay = true
        return true
    }
}
