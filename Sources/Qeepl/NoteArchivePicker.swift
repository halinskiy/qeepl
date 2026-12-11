import AppKit

/// What the picker shows and picks, kept apart from drawing so it is testable.
struct NotePickerModel {
    enum Choice: Equatable {
        /// A new note; a typed query becomes its first line.
        case blank(title: String?)
        case restore(ArchivedNote)
        case cancel
    }

    private(set) var all: [ArchivedNote]
    private(set) var query = ""
    private(set) var matches: [ArchivedNote]
    /// Row 0 is "New note", row i ≥ 1 is matches[i - 1].
    private(set) var selection = 0

    init(notes: [ArchivedNote]) {
        all = notes
        matches = notes
    }

    var rowCount: Int { matches.count + 1 }

    /// Typing jumps to the best match, so Enter restores what was searched
    /// for; with nothing typed (or nothing found) Enter makes a new note.
    mutating func setQuery(_ text: String) {
        query = text
        matches = NoteArchive.search(all, query: text)
        let typed = !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        selection = typed && !matches.isEmpty ? 1 : 0
    }

    mutating func step(_ delta: Int) { select(selection + delta) }

    mutating func select(_ row: Int) { selection = min(max(0, row), rowCount - 1) }

    /// Enter picks the selected row; Cmd+Enter (`forceBlank`) a new note.
    func choice(forceBlank: Bool = false) -> Choice {
        if forceBlank || selection == 0 {
            let title = query.trimmingCharacters(in: .whitespacesAndNewlines)
            return .blank(title: title.isEmpty ? nil : title)
        }
        return .restore(matches[selection - 1])
    }
}

/// Option+Cmd+N, the New Note menu and "New Note Here" (0.4.93), styled after
/// `/resume` in Claude Code: start a blank note or bring a closed one back
/// from the archive, found by typing its name. Only people see it: agents
/// create notes over IPC without it. Drawn by hand in one flipped view; the
/// only subview is the search field, which keeps the keyboard throughout.
final class NoteArchivePicker: NSView, NSTextFieldDelegate, CursorProviding {
    typealias Choice = NotePickerModel.Choice

    static let width: CGFloat = 720
    static let rowHeight: CGFloat = 36
    /// Everything but the list: head, search, New note row, footer.
    static let chromeHeight: CGFloat = listTop + 8 + 24 + 16
    private static let listTop: CGFloat = 166
    private static let inset: CGFloat = 32

    let field = NSTextField()
    var onChoose: ((Choice) -> Void)?
    var onResize: (() -> Void)?
    /// The new, still empty note the picker sits in.
    weak var host: CanvasWindowView?
    private(set) var model = NotePickerModel(notes: [])
    private(set) var isOpen = false
    private(set) var scrollRow = 0
    private var maxRows = 10
    private var wheel: CGFloat = 0
    private var palette = Theme.archivePicker(dark: true)
    // The board's type, not the terminal's (10.12, variant 2 on qeepl-pickers).
    private let mono = NSFont.systemFont(ofSize: 16)
    private let monoBold = NSFont.systemFont(ofSize: 17, weight: .semibold)
    private var accent: NSColor { Palette.primary(light: !palette.isDark) }

    override var isFlipped: Bool { true }

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        layer?.cornerRadius = 12
        layer?.cornerCurve = .continuous
        layer?.borderWidth = 1
        layer?.shadowColor = Palette.shade.cgColor
        layer?.shadowRadius = 24
        layer?.shadowOffset = .zero
        isHidden = true
        field.isBordered = false
        field.drawsBackground = false
        field.focusRingType = .none
        field.font = mono
        field.cell?.usesSingleLineMode = true
        field.cell?.isScrollable = true
        field.cell?.wraps = false
        field.delegate = self
        field.setAccessibilityLabel(L("Search archive"))
        addSubview(field)
        setAccessibilityElement(true)
        setAccessibilityRole(.group)
        setAccessibilityLabel(L("New note or archive"))
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    func open(notes: [ArchivedNote], dark: Bool, maxRows: Int, embeddedIn background: NSColor? = nil) {
        model = NotePickerModel(notes: notes)
        palette = Theme.archivePicker(dark: dark)
        self.maxRows = max(1, min(10, maxRows))
        scrollRow = 0
        wheel = 0
        field.stringValue = ""
        appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
        // Inside a note it is the note's own content: its color, no frame.
        layer?.backgroundColor = (background ?? palette.background).cgColor
        layer?.borderColor = palette.border.cgColor
        layer?.borderWidth = background == nil ? 1 : 0
        layer?.cornerRadius = background == nil ? 12 : 0
        layer?.shadowOpacity = background == nil ? palette.shadowOpacity : 0
        field.textColor = palette.text
        field.placeholderAttributedString = NSAttributedString(
            string: L("Search archive"), attributes: [.font: mono, .foregroundColor: palette.muted])
        newHovered = false
        isOpen = true
        isHidden = false
        needsLayout = true
        needsDisplay = true
    }

    /// The field editor exists only once the field has focus.
    func didFocus() {
        (field.currentEditor() as? NSTextView)?.insertionPointColor = palette.strong
    }

    var visibleRows: Int { max(1, min(model.matches.count, maxRows)) }

    override func layout() {
        super.layout()
        let countWidth: CGFloat = 128
        field.frame = NSRect(x: Self.inset + 24, y: 70, width: max(80, bounds.width - Self.inset * 2 - 24 - countWidth - 16),
                             height: 20)
        layer?.shadowPath = CGPath(roundedRect: bounds, cornerWidth: 12, cornerHeight: 12, transform: nil)
    }

    // MARK: Drawing

    private var newRowRect: NSRect { NSRect(x: 16, y: 112, width: bounds.width - 32, height: 44) }
    private func rowRect(_ visibleIndex: Int) -> NSRect {
        NSRect(x: 16, y: Self.listTop + CGFloat(visibleIndex) * Self.rowHeight, width: bounds.width - 32,
               height: Self.rowHeight)
    }
    private func text(_ s: String, _ color: NSColor, bold: Bool = false) -> NSAttributedString {
        NSAttributedString(string: s, attributes: [.font: bold ? monoBold : mono, .foregroundColor: color])
    }
    /// One line, vertically centred in `rect`, cut with … when too long.
    private func draw(_ s: NSAttributedString, in rect: NSRect, alignment: NSTextAlignment = .left) {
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
    /// The chosen row is filled with the theme's primary, like a chosen
    /// answer in a poll; its words go dark on it.
    private func selectionBackground(_ rect: NSRect, hovered: Bool = false) {
        (hovered ? Palette.mix(Palette.shade, over: accent, Palette.filledRowHover) : accent).setFill()
        NSBezierPath(roundedRect: rect, xRadius: 12, yRadius: 12).fill()
    }
    private var onAccent: NSColor { Palette.onAccent }
    private var onAccentMuted: NSColor { Palette.onAccent.withAlphaComponent(0.6) }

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
        let w = bounds.width, right = w - Self.inset
        let head = NSMutableAttributedString(attributedString: text(L("New note"), palette.text, bold: true))
        head.append(text("  / Archive", palette.muted))
        draw(head, in: NSRect(x: Self.inset, y: 24, width: w - Self.inset * 2, height: 24))

        if let glass = Lucide.image("search", size: 16, lineWidth: 2.4, color: palette.muted) {
            glass.draw(in: NSRect(x: Self.inset, y: 72, width: 16, height: 16))
        }
        let counted = model.query.isEmpty ? L("%d notes", model.all.count) : L("%d of %d", model.matches.count, model.all.count)
        draw(text(counted, palette.muted), in: NSRect(x: right - 128, y: 64, width: 128, height: 32), alignment: .right)
        separator(at: 104)

        // New note is always filled, chosen or not, like
        // Terminal in the preset picker.
        let newRow = newRowRect
        selectionBackground(newRow, hovered: newHovered)
        let typed = model.query.trimmingCharacters(in: .whitespacesAndNewlines)
        if let plus = Lucide.image("plus", size: 18, lineWidth: 2.4, color: onAccent) {
            plus.draw(in: NSRect(x: Self.inset, y: newRow.midY - 9, width: 18, height: 18))
        }
        let label = NSMutableAttributedString(attributedString: text(L("New note"), onAccent, bold: true))
        if !typed.isEmpty { label.append(text("  \u{201C}\(typed)\u{201D}", onAccentMuted)) }
        draw(label, in: NSRect(x: Self.inset + 28, y: newRow.minY, width: right - 64 - Self.inset - 28, height: newRow.height))
        keycap("\u{2318}\u{21A9}", right: right, midY: newRow.midY, onFill: true)

        if model.matches.isEmpty {
            draw(text(L("No notes found"), palette.muted), in: NSRect(x: Self.inset, y: Self.listTop, width: right - Self.inset,
                                                                    height: Self.rowHeight))
        }
        let dateWidth: CGFloat = 112, countWidth: CGFloat = 64
        for i in 0..<visibleRows {
            let index = scrollRow + i
            guard index < model.matches.count else { break }
            let note = model.matches[index], rect = rowRect(i)
            let selected = model.selection == index + 1
            if selected { selectionBackground(rect.insetBy(dx: 0, dy: 1)) }
            let ink = selected ? onAccent : palette.text, quiet = selected ? onAccentMuted : palette.muted
            let title = NSMutableAttributedString(attributedString: text(note.title, ink))
            for r in WindowTitleSearch.ranges(in: note.title, query: model.query) {
                title.addAttributes([.backgroundColor: palette.highlight, .foregroundColor: selected ? onAccent : palette.strong], range: r)
            }
            // Closed on the other Mac (0.4.125): its name after the title.
            if let host = note.host { title.append(text("   " + host, quiet)) }
            let titleRight = right - countWidth - 16 - dateWidth - 16
            draw(title, in: NSRect(x: Self.inset, y: rect.minY, width: titleRight - Self.inset, height: rect.height))
            draw(text(NoteArchive.dayLabel(note.created), quiet),
                 in: NSRect(x: titleRight + 16, y: rect.minY, width: dateWidth, height: rect.height), alignment: .right)
            draw(text(note.total > 0 ? "\(note.done)/\(note.total)" : "", quiet),
                 in: NSRect(x: right - countWidth, y: rect.minY, width: countWidth, height: rect.height), alignment: .right)
        }
        if model.matches.count > visibleRows {
            let track = rowRect(0).union(rowRect(visibleRows - 1))
            let share = CGFloat(visibleRows) / CGFloat(model.matches.count)
            let offset = CGFloat(scrollRow) / CGFloat(model.matches.count)
            palette.separator.setFill()
            NSBezierPath(roundedRect: NSRect(x: w - 10, y: track.minY + track.height * offset, width: 3,
                                             height: max(16, track.height * share)), xRadius: 1.5, yRadius: 1.5).fill()
        }

        let footerY = Self.listTop + CGFloat(visibleRows) * Self.rowHeight + 8
        let enter = model.selection == 0 ? L("Create") : L("Restore")
        draw(text("\u{2191}\u{2193} " + L("Select") + "   \u{21A9} " + enter, palette.muted),
             in: NSRect(x: Self.inset, y: footerY, width: w / 2, height: 24))
        draw(text("esc " + L("Cancel"), palette.muted), in: NSRect(x: right - 160, y: footerY, width: 160, height: 24),
             alignment: .right)
    }

    // MARK: Input

    func step(_ delta: Int) {
        model.step(delta)
        let i = model.selection - 1
        if i >= 0 {
            if i < scrollRow { scrollRow = i }
            if i >= scrollRow + visibleRows { scrollRow = i - visibleRows + 1 }
        }
        needsDisplay = true
    }

    func choose(forceBlank: Bool = false) { finish(model.choice(forceBlank: forceBlank)) }

    func finish(_ choice: Choice) {
        guard isOpen else { return }
        isOpen = false
        isHidden = true
        onChoose?(choice)
    }

    func setQuery(_ text: String) {
        model.setQuery(text)
        scrollRow = 0
        onResize?()
        needsDisplay = true
    }

    private func row(at p: NSPoint) -> Int? {
        if newRowRect.contains(p) { return 0 }
        for i in 0..<visibleRows where rowRect(i).contains(p) {
            let index = scrollRow + i
            return index < model.matches.count ? index + 1 : nil
        }
        return nil
    }

    /// The hand over a row, the text cursor in the field, an arrow elsewhere:
    /// the note's own I-beam under the picker does not show (0.4.160).
    func cursor(atWindowPoint point: NSPoint) -> NSCursor? {
        let p = convert(point, from: nil)
        if row(at: p) != nil { return .pointingHand }
        return field.frame.contains(p) ? .iBeam : .arrow
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        trackingAreas.forEach(removeTrackingArea)
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseMoved, .mouseEnteredAndExited, .activeAlways, .inVisibleRect],
                                       owner: self))
    }

    /// The pointer over the always-filled New note row: it goes a shade
    /// darker, so the row answers the cursor like a button (Kostya, 11.12).
    private(set) var newHovered = false

    /// The pointer at `p` (view points), or gone (nil): darkens the New note row under it.
    func hover(at p: NSPoint?) {
        let over = isOpen && p.map { newRowRect.contains($0) } == true
        guard over != newHovered else { return }
        newHovered = over
        needsDisplay = true
    }

    override func mouseExited(with event: NSEvent) { hover(at: nil) }

    override func mouseMoved(with event: NSEvent) {
        hover(at: convert(event.locationInWindow, from: nil))
        guard isOpen, let r = row(at: convert(event.locationInWindow, from: nil)), r != model.selection else { return }
        model.select(r)
        needsDisplay = true
    }

    override func mouseDown(with event: NSEvent) {
        guard let r = row(at: convert(event.locationInWindow, from: nil)) else {
            window?.makeFirstResponder(field)
            didFocus()
            return
        }
        model.select(r)
        needsDisplay = true
        choose()
    }

    /// Scrolls over the panel move the list, never the canvas under it.
    func routeScroll(_ event: NSEvent) -> Bool {
        guard isOpen, let window, event.window === window,
              bounds.contains(convert(event.locationInWindow, from: nil)) else { return false }
        guard model.matches.count > visibleRows else { return true }
        wheel += event.hasPreciseScrollingDeltas ? event.scrollingDeltaY : event.scrollingDeltaY * Self.rowHeight
        while wheel <= -Self.rowHeight { scrollRow += 1; wheel += Self.rowHeight }
        while wheel >= Self.rowHeight { scrollRow -= 1; wheel -= Self.rowHeight }
        scrollRow = min(max(0, scrollRow), model.matches.count - visibleRows)
        needsDisplay = true
        return true
    }

    func controlTextDidChange(_ obj: Notification) { setQuery(field.stringValue) }

    /// Focus left the field: the picker stays (0.4.160). It used to drop the
    /// note, and pressing the note's title to move it took the focus too:
    /// My new note vanished under my hand (24.11). Only Esc, a choice
    /// or the note's red dot end it now; a press on the note gives the
    /// field its focus back.
    func controlTextDidEndEditing(_ obj: Notification) {}

    /// Gone with its note, no choice made.
    func dismiss() {
        isOpen = false
        isHidden = true
        removeFromSuperview()
    }

    func control(_ control: NSControl, textView: NSTextView, doCommandBy commandSelector: Selector) -> Bool {
        let command = NSApp.currentEvent?.modifierFlags.contains(.command) == true
        switch commandSelector {
        case #selector(NSResponder.moveDown(_:)): step(1)
        case #selector(NSResponder.moveUp(_:)): step(-1)
        case #selector(NSResponder.pageDown(_:)), #selector(NSResponder.scrollPageDown(_:)): step(visibleRows)
        case #selector(NSResponder.pageUp(_:)), #selector(NSResponder.scrollPageUp(_:)): step(-visibleRows)
        case #selector(NSResponder.insertNewline(_:)): choose(forceBlank: command)
        case #selector(NSResponder.insertLineBreak(_:)),
             #selector(NSResponder.insertNewlineIgnoringFieldEditor(_:)): choose(forceBlank: true)
        case Selector(("noop:")):
            // Cmd+Return has no standard binding and arrives as noop:.
            guard command, NSApp.currentEvent?.keyCode == 36 || NSApp.currentEvent?.keyCode == 76 else { return false }
            choose(forceBlank: true)
        case #selector(NSResponder.cancelOperation(_:)): finish(.cancel)
        default: return false
        }
        return true
    }
}
