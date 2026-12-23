import AppKit

/// Note text view: clicks on a task's circle (delete), the Done and poll
/// rows, options and paths go through one hit test (`clickTarget`) instead
/// of placing the caret.
final class NoteTextView: NSTextView {
    /// A wrapping note has no horizontal document offset. The clip pins its
    /// own x, but AppKit can also move the document's frame or bounds: then
    /// every line and field moves sideways together, including its inset.
    override var frame: NSRect {
        get { super.frame }
        set {
            var pinned = newValue
            pinned.origin.x = 0
            guard pinned != super.frame else { return }
            super.frame = pinned
        }
    }

    override func setFrameOrigin(_ newOrigin: NSPoint) {
        let pinned = NSPoint(x: 0, y: newOrigin.y)
        guard pinned != super.frame.origin else { return }
        super.setFrameOrigin(pinned)
    }

    override var bounds: NSRect {
        get { super.bounds }
        set {
            var pinned = newValue
            pinned.origin.x = 0
            guard pinned != super.bounds else { return }
            super.bounds = pinned
        }
    }

    override func setBoundsOrigin(_ newOrigin: NSPoint) {
        let pinned = NSPoint(x: 0, y: newOrigin.y)
        guard pinned != super.bounds.origin else { return }
        super.setBoundsOrigin(pinned)
    }

    override func translateOrigin(to translation: NSPoint) {
        // NSView updates its transform directly here, bypassing setBoundsOrigin.
        guard translation.y != 0 else { return }
        super.translateOrigin(to: NSPoint(x: 0, y: translation.y))
    }

    private var canvasWindow: CanvasWindowView? {
        var v = superview
        while let view = v, !(view is CanvasWindowView) { v = view.superview }
        return v as? CanvasWindowView
    }

    /// NSTextView sets the I-beam on every move and over its whole visible
    /// rect, which hid the window's resize grips: the note edge never showed
    /// the resize cursor. Near the edge the grip cursor wins.
    private func showGripCursor(for event: NSEvent) -> Bool {
        guard let cursor = canvasWindow?.gripCursor(atWindowPoint: event.locationInWindow) else { return false }
        cursor.set()
        return true
    }

    /// Something lies over the note at the pointer (a panel, a card, the
    /// banner, another window). Tracking areas ignore what covers them, and
    /// the note set its I-beam over What's New's cross and every button there
    /// a covered note leaves the cursor to what is on top.
    func isCovered(at windowPoint: NSPoint) -> Bool {
        guard let content = window?.contentView else { return false }
        let p = content.superview?.convert(windowPoint, from: nil) ?? windowPoint
        guard let hit = content.hitTest(p) else { return false }
        return !(hit === self || hit.isDescendant(of: self))
    }

    override func mouseMoved(with event: NSEvent) {
        if isCovered(at: event.locationInWindow) {
            setHovered(nil)
            setHoveredTask(nil)
            setHoveredArchive(nil)
            return
        }
        updateHoveredTask(event)
        updateHoveredInput(event)
        let target = clickTarget(at: event.locationInWindow)
        setHoveredArchive(target.flatMap { if case .archive(let l) = $0 { return l } else { return nil } })
        if showGripCursor(for: event) { return }
        // NSTextView sets the I-beam on every move: over a cross or the
        // archive row the hand wins (0.4.104).
        if target != nil { NSCursor.pointingHand.set(); return }
        super.mouseMoved(with: event)
    }

    enum ClickTarget: Equatable {
        case circle(Int)    // checkbox character index
        case archive(Int)   // archive header line start
        case path(String)   // a file path on this Mac (0.4.105)
        case option(Int)    // an answer option's line start (0.4.116)
    }

    /// What a click at this window point would hit: a task's circle (a
    /// cross under the pointer, deletes the task) or the archive row.
    func clickTarget(at windowPoint: NSPoint) -> ClickTarget? {
        guard let lm = layoutManager as? NoteLayoutManager, let tc = textContainer,
              let storage = textStorage, storage.length > 0 else { return nil }
        let p = convert(windowPoint, from: nil)
        let inContainer = NSPoint(x: p.x - textContainerOrigin.x, y: p.y - textContainerOrigin.y)
        let glyph = lm.glyphIndex(for: inContainer, in: tc)
        let index = lm.characterIndexForGlyph(at: glyph)
        guard index < storage.length else { return nil }
        // A task's badge opens its poll or conversation and folds it back (0.4.185).
        let taskParagraph = (storage.mutableString as NSString).paragraphRange(for: NSRange(location: index, length: 0))
        if storage.attribute(.noteTaskBadge, at: taskParagraph.location, effectiveRange: nil) != nil,
           lm.archiveRowRect(lineStart: taskParagraph.location, in: tc).insetBy(dx: -3, dy: -3).contains(inContainer) {
            return .archive(taskParagraph.location)
        }
        if storage.attribute(.noteArchiveHeader, at: index, effectiveRange: nil) != nil {
            let line = (storage.mutableString as NSString).lineRange(for: NSRange(location: index, length: 0))
            return lm.archiveRowRect(lineStart: line.location, in: tc).contains(inContainer) ? .archive(line.location) : nil
        }
        if let state = storage.attribute(.noteOption, at: index, effectiveRange: nil) as? Int, state & 4 == 0 {
            let line = (storage.mutableString as NSString).lineRange(for: NSRange(location: index, length: 0))
            let fragment = lm.lineFragmentRect(forGlyphAt: glyph, effectiveRange: nil)
            if fragment.contains(inContainer) { return .option(line.location) }
        }
        if let path = storage.attribute(.notePath, at: index, effectiveRange: nil) as? String,
           lm.boundingRect(forGlyphRange: NSRange(location: glyph, length: 1), in: tc).insetBy(dx: -2, dy: -2).contains(inContainer) {
            return .path(path)
        }
        // The circle sits at the line start; the glyph under the point may
        // be the space after it.
        let ns = storage.mutableString as NSString
        let paragraph = ns.paragraphRange(for: NSRange(location: index, length: 0))
        var hit: ClickTarget?
        storage.enumerateAttribute(.noteCheckbox, in: NSRange(location: paragraph.location, length: min(12, paragraph.length))) { value, range, stop in
            guard value != nil else { return }
            let rect = lm.boundingRect(forGlyphRange: lm.glyphRange(forCharacterRange: range, actualCharacterRange: nil), in: tc)
            if rect.insetBy(dx: -4, dy: -2).contains(inContainer) { hit = .circle(range.location) }
            stop.pointee = true
        }
        return hit
    }

    private func setHoveredArchive(_ lineStart: Int?) {
        guard let lm = layoutManager as? NoteLayoutManager, let tc = textContainer, lm.hoveredArchive != lineStart else { return }
        for start in [lm.hoveredArchive, lineStart].compactMap({ $0 }) where start < (textStorage?.length ?? 0) {
            let r = lm.archiveRowRect(lineStart: start, in: tc)
            setNeedsDisplay(r.offsetBy(dx: textContainerOrigin.x, dy: textContainerOrigin.y).insetBy(dx: -2, dy: -2))
        }
        lm.hoveredArchive = lineStart
        (delegate as? NotePane)?.noteVisualChanged()
        openBadge(at: lineStart)
    }

    // MARK: Badges open under the pointer (0.4.193)

    /// How long a badge takes from its circle to its words.
    static let badgeOpenDuration: TimeInterval = 0.16
    private var badgeTimer: Timer?
    var hasMotionAnimation: Bool { badgeTimer != nil }
    private var badgeTarget: Int?
    private var badgeTickAt = Date()

    /// The badge under the pointer opens leftwards over the task text, the
    /// one it left folds back, like the window header's chips.
    private func openBadge(at lineStart: Int?) {
        guard let lm = layoutManager as? NoteLayoutManager, let storage = textStorage else { return }
        let target = lineStart.flatMap { $0 < storage.length && storage.attribute(.noteTaskBadge, at: $0, effectiveRange: nil) != nil ? $0 : nil }
        badgeTarget = target
        if let target, lm.badgeOpen[target] == nil { lm.badgeOpen[target] = 0 }
        guard badgeTimer == nil, !lm.badgeOpen.isEmpty else { return }
        badgeTickAt = Date()
        let t = Timer(timeInterval: 1.0 / 60, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.tickBadges() }
        }
        RunLoop.main.add(t, forMode: .common)
        badgeTimer = t
        (delegate as? NotePane)?.noteVisualChanged()
    }

    private func tickBadges(now: Date = Date()) {
        guard let lm = layoutManager as? NoteLayoutManager, let tc = textContainer else { return }
        let step = CGFloat(now.timeIntervalSince(badgeTickAt) / Self.badgeOpenDuration)
        badgeTickAt = now
        var moving = false
        for (start, p) in lm.badgeOpen {
            let goal: CGFloat = start == badgeTarget ? 1 : 0
            let next = goal > p ? min(goal, p + step) : max(goal, p - step)
            // The widest the badge gets: what is drawn now and what it covers.
            lm.badgeOpen[start] = 1
            let full = (textStorage?.length ?? 0) > start ? lm.archiveRowRect(lineStart: start, in: tc) : .zero
            lm.badgeOpen[start] = next == 0 && goal == 0 ? nil : next
            setNeedsDisplay(full.offsetBy(dx: textContainerOrigin.x, dy: textContainerOrigin.y).insetBy(dx: -8, dy: -3))
            if next != goal { moving = true }
        }
        if !moving {
            badgeTimer?.invalidate()
            badgeTimer = nil
            (delegate as? NotePane)?.noteVisualChanged()
        }
    }

    // MARK: Hover cross (0.4.103)

    private var hoverArea: NSTrackingArea?

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let hoverArea { removeTrackingArea(hoverArea) }
        let area = NSTrackingArea(rect: .zero, options: [.mouseMoved, .mouseEnteredAndExited, .activeInActiveApp, .inVisibleRect],
                                  owner: self, userInfo: nil)
        addTrackingArea(area)
        hoverArea = area
    }

    override func mouseExited(with event: NSEvent) {
        super.mouseExited(with: event)
        setHoveredInput(nil)
        setHovered(nil)
        setHoveredArchive(nil)
        setHoveredTask(nil)
    }

    /// The task row under the pointer: its circle turns into a cross, the
    /// row tints, its quiet field opens after a rest (0.4.185). Over a quiet
    /// line under a task, that task stays the one under the pointer.
    private func updateHoveredTask(_ event: NSEvent) {
        guard let lm = layoutManager, let tc = textContainer, let storage = textStorage, storage.length > 0 else {
            setHovered(nil)
            return setHoveredTask(nil)
        }
        let p = convert(event.locationInWindow, from: nil)
        let inContainer = NSPoint(x: p.x - textContainerOrigin.x, y: p.y - textContainerOrigin.y)
        let glyph = lm.glyphIndex(for: inContainer, in: tc)
        guard lm.lineFragmentRect(forGlyphAt: glyph, effectiveRange: nil).contains(inContainer) else {
            setHovered(nil)
            return setHoveredTask(nil)
        }
        let index = lm.characterIndexForGlyph(at: glyph)
        let ns = storage.mutableString as NSString
        var paragraph = ns.paragraphRange(for: NSRange(location: min(index, ns.length - 1), length: 0))
        func circle(in paragraph: NSRange) -> Int? {
            var found: Int?
            storage.enumerateAttribute(.noteCheckbox, in: NSRange(location: paragraph.location, length: min(12, paragraph.length))) { value, range, stop in
                if value != nil { found = range.location; stop.pointee = true }
            }
            return found
        }
        setHovered(circle(in: paragraph))
        while paragraph.location > 0, storage.attribute(.noteInlineField, at: paragraph.location, effectiveRange: nil) != nil {
            paragraph = ns.paragraphRange(for: NSRange(location: paragraph.location - 1, length: 0))
        }
        setHoveredTask(circle(in: paragraph) != nil ? paragraph.location : nil)
    }

    private func setHoveredTask(_ start: Int?) {
        guard let lm = layoutManager as? NoteLayoutManager, lm.hoveredTask != start else { return }
        lm.hoveredTask = start
        (delegate as? NotePane)?.noteVisualChanged()
        needsDisplay = true
        guard let pane = delegate as? NotePane else { return }
        let ns = string as NSString
        let key = start.flatMap { s -> String? in
            guard s < ns.length else { return nil }
            return NoteText.taskKey(ns.substring(with: ns.paragraphRange(for: NSRange(location: s, length: 0))).trimmingCharacters(in: .newlines))
        }
        pane.hoverTask(key)
    }

    /// The answer row under the pointer tints (0.4.244): it reads as a
    /// field to click into.
    private func updateHoveredInput(_ event: NSEvent) {
        guard let lm = layoutManager as? NoteLayoutManager, let tc = textContainer, let storage = textStorage,
              storage.length > 0, let pane = delegate as? NotePane else { return setHoveredInput(nil) }
        let p = convert(event.locationInWindow, from: nil)
        let inContainer = NSPoint(x: p.x - textContainerOrigin.x, y: p.y - textContainerOrigin.y)
        let glyph = lm.glyphIndex(for: inContainer, in: tc)
        let index = lm.characterIndexForGlyph(at: glyph)
        guard index < storage.length, storage.attribute(.noteComment, at: index, effectiveRange: nil) != nil,
              storage.attribute(.noteInlineField, at: index, effectiveRange: nil) == nil,
              lm.lineFragmentRect(forGlyphAt: glyph, effectiveRange: nil).contains(inContainer),
              let info = pane.field(at: index) else { return setHoveredInput(nil) }
        let runs = pane.fieldRuns(info.block).runs
        let input = info.index == runs.count - 1 && NotePane.isInputRun(info.run, last: true) && runs.contains(where: \.agent)
        setHoveredInput(input ? info.run.range.location : nil)
    }

    private func setHoveredInput(_ location: Int?) {
        guard let lm = layoutManager as? NoteLayoutManager, lm.hoveredInput != location else { return }
        lm.hoveredInput = location
        (delegate as? NotePane)?.noteVisualChanged()
        needsDisplay = true
    }

    private func setHovered(_ location: Int?) {
        guard let lm = layoutManager as? NoteLayoutManager, lm.hoveredCheckbox != location else { return }
        for loc in [lm.hoveredCheckbox, location].compactMap({ $0 }) { invalidateCircle(at: loc) }
        lm.hoveredCheckbox = location
        (delegate as? NotePane)?.noteVisualChanged()
    }

    private func invalidateCircle(at location: Int) {
        guard let lm = layoutManager, let tc = textContainer, let storage = textStorage, location < storage.length else { return }
        let glyphs = lm.glyphRange(forCharacterRange: NSRange(location: location, length: 3), actualCharacterRange: nil)
        var r = lm.boundingRect(forGlyphRange: glyphs, in: tc)
        r.origin.x += textContainerOrigin.x
        r.origin.y += textContainerOrigin.y
        setNeedsDisplay(r.insetBy(dx: -4, dy: -6))
    }

    override func cursorUpdate(with event: NSEvent) {
        if isCovered(at: event.locationInWindow) { return }
        if showGripCursor(for: event) { return }
        if clickTarget(at: event.locationInWindow) != nil { NSCursor.pointingHand.set(); return }
        super.cursorUpdate(with: event)
    }

    override func resetCursorRects() {
        guard let window = canvasWindow else { return super.resetCursorRects() }
        // I-beam everywhere except the grips, which keep the window's cursors.
        let free = window.convert(window.gripFreeRect, to: self).intersection(visibleRect)
        if !free.isEmpty { addCursorRect(free, cursor: .iBeam) }
    }

    override func mouseDown(with event: NSEvent) {
        enclosingCanvasWindow?.pressedInside()
        switch clickTarget(at: event.locationInWindow) {
        case .archive?:
            // The archive row opens and closes (0.4.102).
            if case .archive(let start)? = clickTarget(at: event.locationInWindow), let pane = delegate as? NotePane {
                if let key = textStorage?.attribute(.noteFoldKey, at: start, effectiveRange: nil) as? String,
                   key.hasPrefix(NotePane.pollFoldPrefix) {
                    // A task's badge opens its poll or conversation; again, it folds.
                    let poll = String(key.dropFirst(NotePane.pollFoldPrefix.count))
                    if pane.expandedPolls.contains(poll) { pane.expandedPolls.remove(poll) } else { pane.expandedPolls.insert(poll) }
                    return
                }
                let ns = string as NSString
                pane.toggleFold(headerLine: ns.substring(with: ns.lineRange(for: NSRange(location: start, length: 0))).trimmingCharacters(in: .newlines))
            }
            return
        case .circle(let index)?:
            // The circle shows a cross under the pointer; a click deletes
            // the task with its comment field. Cmd+Z undoes.
            if let pane = delegate as? NotePane, pane.deleteTask(at: index) { return }
        case .path(let path)?:
            // Click opens the file, Cmd+click shows it in Finder (0.4.105).
            (delegate as? NotePane)?.openPath(path, reveal: event.modifierFlags.contains(.command))
            return
        case .option(let lineStart)?:
            // Picking an option answers with it (0.4.116).
            (delegate as? NotePane)?.chooseOption(at: lineStart)
            return
        case nil:
            break
        }
        super.mouseDown(with: event)
    }

    /// No Services submenu in the note's short right-click menu (0.4.198).
    override func validRequestor(forSendType sendType: NSPasteboard.PasteboardType?,
                                 returnType: NSPasteboard.PasteboardType?) -> Any? { nil }

    /// The card is the whole answer to a right click. Passed on (AppKit
    /// passes a click whose menu is nil up the chain), it reached the canvas,
    /// whose own card (Terminal, Note) took its place (30.11).
    override func rightMouseDown(with event: NSEvent) {
        if openCard(for: event) { return }
        super.rightMouseDown(with: event)
    }

    /// The card, with the link or the path under the pointer lit while it is open.
    private func openCard(for event: NSEvent) -> Bool {
        guard let w = enclosingCanvasWindow, let controller = w.controller else { return false }
        let card = controller.showRowsCard(cardRows(for: event, window: w), for: event)
        if let link = linkUnder(event.locationInWindow) { LinkCard.light(self, link.range, while: card) }
        return true
    }

    override func copy(_ sender: Any?) {
        if let words = CopyTarget.selected(in: self) { CopyTarget.put(words) }
    }

    override func cut(_ sender: Any?) { CopyTarget.cut(from: self) }

    /// Right click: a card at the pointer with Cut,
    /// Copy, Paste and Lock Window, or, on a file path, open it, show it in
    /// Finder, copy it. Outside a canvas the system menus below stay.
    override func menu(for event: NSEvent) -> NSMenu? {
        if openCard(for: event) { return nil }
        guard case .path(let path)? = clickTarget(at: event.locationInWindow) else { return super.menu(for: event) }
        let menu = NSMenu()
        let open = NSMenuItem(title: L("Open"), action: #selector(openPathItem(_:)), keyEquivalent: "")
        open.representedObject = path
        let reveal = NSMenuItem(title: L("Show in Finder"), action: #selector(revealPathItem(_:)), keyEquivalent: "")
        reveal.representedObject = path
        let copy = NSMenuItem(title: L("Copy Path"), action: #selector(copyPathItem(_:)), keyEquivalent: "")
        copy.representedObject = path
        for item in [open, reveal, copy] { item.target = self; menu.addItem(item) }
        return menu
    }

    func cardRows(for event: NSEvent, window w: CanvasWindowView) -> [[CardItem]] {
        if case .path(let path)? = clickTarget(at: event.locationInWindow) {
            let pane = delegate as? NotePane
            return [[CardItem(title: L("Open"), symbol: "arrow.up.forward.square") { pane?.openPath(path, reveal: false) },
                     CardItem(title: L("Show in Finder"), symbol: "folder") { pane?.openPath(path, reveal: true) },
                     CardItem(title: L("Copy Path"), symbol: "doc.on.doc") {
                         CopyTarget.put(path, said: L("Path copied"))
                     }]]
        }
        let link = linkUnder(event.locationInWindow).map { [LinkCard.rows($0.url)] } ?? []
        return link + [Self.editRows(for: self)] + noteRows(window: w)
    }

    /// Cut, Copy and Paste for a text in the note. A message on the board is
    /// only read: its selected words, or all of it.
    static func editRows(for text: NSTextView) -> [CardItem] {
        // The words as they are now: the agent may write into the note while
        // the card is open, and the text it was opened on is gone by then.
        let words = CopyTarget.selected(in: text)
        let picked = words != nil
        if !text.isEditable {
            let all = text.string
            return [CardItem(title: picked ? L("Copy") : L("Copy Message"), symbol: "doc.on.doc", shortcut: picked ? "⌘C" : "",
                             enabled: !all.isEmpty) { CopyTarget.put(words ?? all) }]
        }
        let pastable = NSPasteboard.general.canReadObject(forClasses: [NSString.self], options: nil)
        return [
            CardItem(title: L("Cut"), symbol: "scissors", shortcut: "⌘X", enabled: picked) { [weak text] in if let text { CopyTarget.cut(from: text) } },
            CardItem(title: L("Copy"), symbol: "doc.on.doc", shortcut: "⌘C", enabled: picked) { if let words { CopyTarget.put(words) } },
            CardItem(title: L("Paste"), symbol: "doc.on.clipboard", shortcut: "⌘V", enabled: pastable) { [weak text] in text?.paste(nil) }]
    }

    /// The note's own rows: its colour, light or dark, sharing, Lock Window.
    func noteRows(window w: CanvasWindowView) -> [[CardItem]] {
        var groups: [[CardItem]] = []
        // The note's look and sharing, from View > Note Settings before the
        // menus went minimal (0.4.229): its color as dots, light or dark, share.
        if let pane = delegate as? NotePane {
            func fire(_ item: NSMenuItem) { if let a = item.action { NSApp.sendAction(a, to: item.target, from: item) } }
            var dots: [CardItem] = [], more: [CardItem] = []
            for item in pane.settingsItems() where !item.isSeparatorItem {
                if let sub = item.submenu {
                    for c in sub.items {
                        let swatch = Theme.noteColors.first { $0.id == c.representedObject as? String }?.swatch
                        dots.append(CardItem(title: c.title, symbol: "", swatch: swatch ?? Palette.gray(0.5), selected: c.state == .on) { fire(c) })
                    }
                } else if item.action == #selector(NotePane.toggleDarkNotes(_:)) {
                    let dark = NotePane.darkNotes
                    more.append(CardItem(title: dark ? L("Light Notes") : L("Dark Notes"), symbol: dark ? "sun.max" : "moon") {
                        NotePane.darkNotes.toggle()
                    })
                } else {
                    let symbol = item.title.contains("Stop") ? "xmark.circle" : item.title.contains("Copy") ? "link" : "square.and.arrow.up"
                    more.append(CardItem(title: item.title, symbol: symbol) { fire(item) })
                }
            }
            if !dots.isEmpty { groups.append(dots) }
            if !more.isEmpty { groups.append(more) }
        }
        groups.append(w.windowCardItems())
        return groups
    }

    @objc private func openPathItem(_ sender: NSMenuItem) {
        guard let path = sender.representedObject as? String else { return }
        (delegate as? NotePane)?.openPath(path, reveal: false)
    }

    @objc private func revealPathItem(_ sender: NSMenuItem) {
        guard let path = sender.representedObject as? String else { return }
        (delegate as? NotePane)?.openPath(path, reveal: true)
    }

    @objc private func copyPathItem(_ sender: NSMenuItem) {
        guard let path = sender.representedObject as? String else { return }
        CopyTarget.put(NotePane.expandPath(path), said: L("Path copied"))
    }
}


/// Clip view of a note: scrolls vertically only.
final class NoteClipView: NSClipView {
    override func constrainBoundsRect(_ proposedBounds: NSRect) -> NSRect {
        var r = super.constrainBoundsRect(proposedBounds)
        r.origin.x = 0
        return r
    }

    override func setBoundsOrigin(_ newOrigin: NSPoint) {
        super.setBoundsOrigin(NSPoint(x: 0, y: newOrigin.y))
    }

    override func scroll(to newOrigin: NSPoint) {
        super.scroll(to: NSPoint(x: 0, y: newOrigin.y))
    }

    override var bounds: NSRect {
        get { super.bounds }
        set { super.bounds = NSRect(x: 0, y: newValue.origin.y, width: newValue.width, height: newValue.height) }
    }
}
