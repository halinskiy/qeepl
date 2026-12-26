import AppKit

/// A sticky note on the canvas: a plain editable text view. Works as a quick
/// task list too (type `[ ]` / `[x]` lines); the text persists in the session
/// and is readable/writable over IPC, so agents can keep a todo in sync.
final class NotePane: NSView, NSTextViewDelegate {
    let textView = NoteTextView()
    private let scroll = NSScrollView()
    private let clip = NoteClipView()
    var onTextChange: ((String) -> Void)?
    /// The note's size in UTF-8 bytes after each change (the header shows it).
    var onSizeChange: ((Int) -> Void)?
    var onColorChange: (() -> Void)?
    /// Capped undo: a note edited for weeks must not grow its undo stack
    /// forever (NSTextView's default is unlimited).
    private let noteUndoManager: UndoManager = {
        let m = UndoManager()
        m.levelsOfUndo = 200
        return m
    }()

    func undoManager(for view: NSTextView) -> UndoManager? { noteUndoManager }

    /// Card color (Theme.noteColors id); "paper" (white) is the default.
    private(set) var colorId = "paper"
    /// Kept through restarts and the archive (0.4.93).
    var createdAt = Date()
    /// An agent's note (10.12): made by an agent, or an empty note an agent
    /// was docked to and wrote in. Only these are boards; the person's own
    /// note stays text in the editor, for agents a source to read. Notes
    /// from before this have none saved and count as an agent's when they
    /// hold tasks.
    var agentNote = false { didSet { if agentNote != oldValue { refreshBoard(now: true) } } }
    /// The canvas window's id: the key a shared note's link hangs on.
    var noteID: String? { didSet { board?.loadDrafts() } }
    /// Set on a note of the other Mac (0.4.125): its answers are confirmed
    /// there, its task dates and ticks come from there.
    weak var remote: RemoteNoteMirror?
    /// A confirmation was written (here, or for the other Mac): mirrors
    /// of this note get the tick too.
    var onMetaChange: (() -> Void)?

    var sharePayload: NoteShare.Payload {
        var p = NoteShare.Payload(text: text, title: NotePane.titleFrom(text: text), color: colorId, created: createdAt)
        // The tasks' dates go to the shared page too (0.4.114).
        if let noteID {
            for t in NoteText.tasks(in: text) {
                if let times = NoteJournal.shared.taskTimes(note: noteID, key: t.text) { p.times[t.text] = (times.created, times.updated) }
                if let e = NoteJournal.shared.estimate(note: noteID, key: t.text) { p.est[t.text] = e.wire }
            }
        }
        return p
    }

    /// All notes dark or all light, for the time of day (0.4.76). Dark by
    /// default, switched from a note's right-click card.
    static var darkNotes: Bool {
        get { UserDefaults.standard.object(forKey: "notes.dark") as? Bool ?? true }
        set {
            UserDefaults.standard.set(newValue, forKey: "notes.dark")
            NotificationCenter.default.post(name: .qeeplNoteAppearanceChanged, object: nil)
        }
    }

    /// Notes with tasks show as a board (0.4.407), always: the text view
    /// under it is the source the board reads, not a look of its own.
    static var boards: Bool { PtyKeeper.underTests ? boardsInTests : true }

    /// Tests of the note's text see the text; the board's own tests turn it on.
    static var boardsInTests = false

    /// The board over the text, while the note has tasks.
    private(set) var board: NoteBoardView?
    private var boardRevision = -1
    private var boardPending = false

    /// What scrolls in the note now: its board or its text.
    var readScroll: NSScrollView { boardShown ? board?.scroll ?? scroll : scroll }

    var boardShown: Bool { board?.isHidden == false }

    /// Reads the text into the board, at most four times a second.
    func refreshBoard(now: Bool = false) {
        // Not before the text is in place: the board goes over it.
        guard scroll.superview === self, now || !boardPending else { return }
        if !now {
            boardPending = true
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) { [weak self] in
                self?.boardPending = false
                self?.refreshBoard(now: true)
            }
            return
        }
        let text = textView.string
        let wanted = NotePane.boards && agentNote && NoteText.hasTask(text)
        if !wanted {
            if let board, !board.isHidden { board.isHidden = true; scroll.alphaValue = 1; noteVisualChanged() }
            return
        }
        if board == nil {
            let b = NoteBoardView(frame: bounds)
            b.pane = self
            // Hidden until shown below, which also clears the text under it:
            // made visible here, the first board left the text drawn (0.4.410).
            b.isHidden = true
            addSubview(b)
            board = b
        }
        guard let board else { return }
        if board.isHidden || boardRevision != textRevision {
            boardRevision = textRevision
            board.frame = bounds
            board.update(text: text)
        }
        if board.isHidden {
            board.isHidden = false
            // Not hidden: the window's motion pictures hide and show views
            // on their own, and would bring the text back under the board.
            scroll.alphaValue = 0
            if window?.firstResponder === textView { window?.makeFirstResponder(board) }
            board.rebuild()
        }
        board.loadDrafts()
    }

    /// Bumps on every change of the characters, not of their styles
    /// (0.4.202): the passes every 3 s ask it before reading the text. Notes
    /// run to 200 KB and the canvas holds dozens; copying and comparing them
    /// all each time was half of Qeepl's CPU on the Air (28.11).
    private(set) var textRevision = 0

    @objc private func storageEdited(_ n: Notification) {
        guard let s = n.object as? NSTextStorage, s === textView.textStorage else { return }
        if s.editedMask.contains(.editedCharacters) {
            textRevision &+= 1
            // Text from elsewhere (an agent, the other Mac, a restore) brings
            // the board up at once; typing in a plain note reads it at most
            // four times a second.
            refreshBoard(now: !boardShown && window?.firstResponder !== textView)
        }
        if !s.editedMask.intersection([.editedCharacters, .editedAttributes]).isEmpty {
            noteVisualChanged()
        }
    }

    /// Visual changes invalidate both kinds of cached window pictures. Style
    /// edits do not change textRevision: background text scans stay cheap.
    func noteVisualChanged() {
        enclosingCanvasWindow?.contentChanged()
        enclosingCanvasWindow?.markPictureStale()
    }


    func invalidateNoteDrawing() {
        textView.needsDisplay = true
        noteVisualChanged()
    }

    private var lastViewportOrigin: NSPoint?
    @objc private func noteViewportChanged() {
        let origin = clip.bounds.origin
        guard let previous = lastViewportOrigin else {
            lastViewportOrigin = origin
            return
        }
        guard abs(origin.y - previous.y) > 0.5 else { return }
        lastViewportOrigin = origin
        noteVisualChanged()
    }

    var text: String {
        get { textView.string }
        set {
            textView.string = newValue
            applyTypography()
        }
    }

    /// True while an agent's text is being applied (journal and share
    /// tell agent edits from typing by it).
    private(set) var applyingExternal = false
    /// Qeepl's own edit of the person's lines (an option picked): not
    /// checked like typing (0.4.160).
    private var trustedEdit = false
    /// The text being applied was typed by the person on the other Mac
    /// (0.4.125): the journal keeps it as theirs, not an agent's.
    private(set) var externalByPerson = false

    /// An agent's text (0.4.99). One undoable edit instead of a raw string
    /// swap: Cmd+Z brings the previous text back, the caret stays on the
    /// line it was on and the visible part of the note does not jump.
    /// The span of `old` that differs from `new` (UTF-16, never splitting a
    /// surrogate pair) and what replaces it.
    static func changedRange(_ old: String, _ new: String) -> (old: NSRange, new: String) {
        let a = Array(old.utf16), b = Array(new.utf16)
        let limit = min(a.count, b.count)
        var prefix = 0
        while prefix < limit, a[prefix] == b[prefix] { prefix += 1 }
        if prefix > 0, prefix < a.count || prefix < b.count, UTF16.isLeadSurrogate(a[prefix - 1]) { prefix -= 1 }
        var suffix = 0
        while suffix < limit - prefix, a[a.count - 1 - suffix] == b[b.count - 1 - suffix] { suffix += 1 }
        if suffix > 0, a.count - suffix < a.count, UTF16.isTrailSurrogate(a[a.count - suffix]) { suffix -= 1 }
        let range = NSRange(location: prefix, length: a.count - prefix - suffix)
        let replacement = (new as NSString).substring(with: NSRange(location: prefix, length: b.count - prefix - suffix))
        return (range, replacement)
    }

    func applyExternalText(_ new: String, byPerson mac: String? = nil) {
        let old = textView.string
        guard old != new else { return }
        if textView.hasMarkedText() { textView.unmarkText() }
        let oldLines = NoteMerge.lines(old), newLines = NoteMerge.lines(new)
        let hunks = NoteMerge.diff(oldLines, newLines)
        let sel = textView.selectedRange()
        let clip = scroll.contentView
        let lm = textView.layoutManager
        let tc = textView.textContainer
        // The line at the top of the visible area. The clip's origin is
        // not always 0 at the top (a fresh short note sits at -683), so the
        // view is kept by moving it exactly as far as that line moved.
        // Every line on screen is a candidate: when the top one goes where
        // it cannot be seen (a task closed into the folded Done), the next
        // one that stays visible holds the view (24.11: the note showed
        // empty until scrolled).
        var anchors: [(char: Int, y: CGFloat)] = []
        let oldOrigin = clip.bounds.origin.y
        if let lm, let tc, (old as NSString).length > 0 {
            let top = max(0, textView.visibleRect.minY - textView.textContainerOrigin.y)
            let rect = NSRect(x: 0, y: top, width: tc.size.width, height: max(1, textView.visibleRect.height))
            let glyphs = lm.glyphRange(forBoundingRect: rect, in: tc)
            lm.enumerateLineFragments(forGlyphRange: glyphs) { frag, _, _, range, stop in
                guard frag.height > 1 else { return }
                anchors.append((lm.characterIndexForGlyph(at: range.location), frag.minY))
                if anchors.count >= 120 { stop.pointee = true }
            }
            if anchors.isEmpty {
                let glyph = lm.glyphIndex(for: NSPoint(x: 0, y: top), in: tc)
                anchors = [(lm.characterIndexForGlyph(at: glyph), lm.lineFragmentRect(forGlyphAt: glyph, effectiveRange: nil).minY)]
            }
        }
        let mappedStart = Self.map(sel.location, old: oldLines, new: newLines, hunks: hunks)
        let mappedEnd = Self.map(NSMaxRange(sel), old: oldLines, new: newLines, hunks: hunks)
        applyingExternal = true
        externalByPerson = mac != nil
        defer { externalByPerson = false }
        // Its own undo step: typing before and after it undoes separately.
        textView.breakUndoCoalescing()
        // Only the part that changed (30.11): replacing all 300 KB put the
        // text view's caret at the end and laid out the whole note, the
        // folded archive included, half a second on every agent write.
        let changed = Self.changedRange(old, new)
        if textView.shouldChangeText(in: changed.old, replacementString: changed.new) {
            textView.textStorage?.replaceCharacters(in: changed.old, with: changed.new)
            textView.didChangeText()
        } else {
            textView.string = new
            restyleLines()
            onTextChange?(new)
            onSizeChange?(new.utf8.count)
        }
        applyingExternal = false
        textView.breakUndoCoalescing()
        noteUndoManager.setActionName(mac.map { L("Edit on %@", $0) } ?? L("Agent Edit"))
        textView.setSelectedRange(NSRange(location: mappedStart, length: max(0, mappedEnd - mappedStart)))
        if let lm, let tc, let storage = textView.textStorage, (new as NSString).length > 0 {
            lm.ensureLayout(for: tc)
            let length = (new as NSString).length
            var target = oldOrigin
            for a in anchors {
                let mapped = min(Self.map(a.char, old: oldLines, new: newLines, hunks: hunks), length - 1)
                guard storage.attribute(.noteHidden, at: mapped, effectiveRange: nil) == nil else { continue }
                let glyph = lm.glyphIndexForCharacter(at: mapped)
                let frag = lm.lineFragmentRect(forGlyphAt: glyph, effectiveRange: nil)
                guard frag.height > 1 else { continue }
                target = oldOrigin + (frag.minY - a.y)
                break
            }
            let held = holdScroll(target)
            // A focused text view scrolls to its caret once more after the
            // edit settles (seen in the app, not in tests): hold the view.
            DispatchQueue.main.async { [weak self, weak clip] in
                guard let self, let clip, abs(clip.bounds.origin.y - held) > 0.5 else { return }
                self.holdScroll(held)
            }
        }
    }

    /// Scrolls the note to `y`, never past either end of its text: an origin
    /// beyond the end showed an empty note until the person scrolled (24.11).
    /// Returns where it went.
    @discardableResult
    func holdScroll(_ y: CGFloat) -> CGFloat {
        let clip = scroll.contentView
        var r = clip.bounds
        r.origin = NSPoint(x: 0, y: y)
        let origin = clip.constrainBoundsRect(r).origin
        clip.scroll(to: NSPoint(x: 0, y: origin.y))
        scroll.reflectScrolledClipView(clip)
        return origin.y
    }

    /// A character offset in `old` carried over to `new` by line.
    static func map(_ location: Int, old: [String], new: [String], hunks: [NoteMerge.Hunk]) -> Int {
        var line = 0, col = location, start = 0
        for (i, l) in old.enumerated() {
            let len = l.utf16.count
            if location <= start + len || i == old.count - 1 { line = i; col = location - start; break }
            start += len + 1
        }
        var offset = 0
        var newLine = line
        var newCol = col
        for h in hunks {
            if h.start > line { break }
            if h.start <= line && line < h.end {
                if h.lines.isEmpty { newLine = h.start + offset; newCol = 0 }
                else { newLine = h.start + offset + min(line - h.start, h.lines.count - 1) }
                offset = .min
                break
            }
            offset += h.lines.count - (h.end - h.start)
        }
        if offset != .min { newLine = line + offset }
        newLine = max(0, min(newLine, new.count - 1))
        var loc = 0
        for i in 0..<newLine { loc += new[i].utf16.count + 1 }
        return loc + max(0, min(newCol, new[newLine].utf16.count))
    }

    init(text: String, agent: Bool? = nil) {
        agentNote = agent ?? NoteText.looksLikeAgents(text)
        super.init(frame: .zero)
        wantsLayer = true
        layer?.backgroundColor = Theme.noteColor(nil).background.cgColor
        NotificationCenter.default.addObserver(self, selector: #selector(appearanceChanged),
                                               name: .qeeplNoteAppearanceChanged, object: nil)
        NotificationCenter.default.addObserver(self, selector: #selector(storageEdited(_:)),
                                               name: NSTextStorage.didProcessEditingNotification, object: nil)

        // Force TextKit 1. The default TextKit 2 view loops forever inside a
        // zoomed canvas: NSTextView.layout → viewport layout →
        // _NSTextViewportElementView.setNeedsLayout → another window layout
        // pass, several hundred per display cycle, until macOS 26/27 kills
        // the app (the "unexpectedly quit while reopening windows" crash:
        // restoring a session with notes at zoom ≠ 1 died within
        // milliseconds). Reading layoutManager downgrades the view to
        // TextKit 1, whose layout has no viewport and is stable at any
        // magnification; CanvasTextItem already lives on TextKit 1 the same
        // way (fitToText touches layoutManager).
        _ = textView.layoutManager
        // Checkbox circles are drawn by our layout manager (0.4.80).
        let layout = NoteLayoutManager()
        textView.textContainer?.replaceLayoutManager(layout)
        layout.fieldRuns = { [weak self] block in self?.fieldRuns(block).runs ?? [] }
        layout.replyLine = { [weak self] in self?.dockedInputColor() }
        NotificationCenter.default.addObserver(forName: .qeeplClaudeRuleColorChanged, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.invalidateNoteDrawing() }
        }
        // Links and paths keep the accent they were styled with: a new color theme styles them again.
        NotificationCenter.default.addObserver(forName: .qeeplColorThemeChanged, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.applyTypography()
                self?.restyleLines()
                self?.invalidateNoteDrawing()
            }
        }
        layout.taskTime = { [weak self] key in self?.taskTimeLabel(key) }
        layout.paper = { [weak self] in self.map { Theme.noteColor($0.colorId).background } }
        layout.revealProgress = { [weak self] key in self?.revealed(key) ?? 0 }
        layout.revealedTasks = { [weak self] in self?.revealedTaskLines() ?? [] }
        layout.taskEstimate = { [weak self] key in self?.taskEstimate(key) }

        textView.drawsBackground = false
        textView.allowsUndo = true
        textView.isRichText = false
        textView.isAutomaticQuoteSubstitutionEnabled = false
        textView.isAutomaticDashSubstitutionEnabled = false
        textView.isAutomaticSpellingCorrectionEnabled = false
        // No Writing Tools in the note's menu and selection (0.4.198, short menu).
        if #available(macOS 15.0, *) { textView.writingToolsBehavior = .none }
        textView.textContainerInset = NSSize(width: 16, height: 16)
        textView.autoresizingMask = [.width]
        textView.isVerticallyResizable = true
        textView.isHorizontallyResizable = false
        textView.minSize = .zero
        textView.maxSize = NSSize(width: CGFloat.greatestFiniteMagnitude,
                                  height: CGFloat.greatestFiniteMagnitude)
        textView.textContainer?.widthTracksTextView = true
        textView.delegate = self
        textView.string = text
        applyTypography()

        // Vertical only (0.4.91): a trackpad swipe is never perfectly
        // vertical, and the sideways part slid the whole text left with a
        // rubber band. The clip view pins x to 0, the elasticity goes off.
        scroll.contentView = clip
        clip.postsBoundsChangedNotifications = true
        NotificationCenter.default.addObserver(self, selector: #selector(noteViewportChanged),
            name: NSView.boundsDidChangeNotification, object: clip)
        scroll.horizontalScrollElasticity = .none
        scroll.documentView = textView
        // No scroller at all: a note scrolls under the wheel like any page,
        // and a bar along its edge only took the eye. Without one there is
        // no 15 pt reserve either, so the text never reflows when a mouse is
        // plugged in.
        scroll.hasVerticalScroller = false
        scroll.drawsBackground = false
        // Frames, not constraints. Inside the zoomed canvas Auto Layout
        // pixel-aligns to SCREEN pixels, so at zoom ≠ 1 the scroll view got
        // a fractional frame (380.37×309.68 for a 380×310 pane): and on a
        // fractional width TextKit's background layout never converges: it
        // resizes the text view, reflows, resizes again, hundreds of times
        // per second. Enough of those in one display cycle and macOS 26/27
        // kills the app (the restore crash loop). The pane's own frame is
        // always integral, so plain frame layout stays integral too.
        addSubview(scroll)
        // The board stands from the first frame: built a quarter second
        // later (and later still while the canvas restores), the note showed
        // its bare text first and the board came over it.
        refreshBoard(now: true)
    }

    override func layout() {
        scroll.frame = bounds
        if let board, board.frame != bounds { board.frame = bounds }
        super.layout()
        // The text is exactly as wide as the visible area: never wider, or
        // there would be something to scroll sideways to.
        let w = scroll.contentSize.width
        if textView.frame.width != w { textView.setFrameSize(NSSize(width: w, height: textView.frame.height)) }
    }

    override func resizeSubviews(withOldSize oldSize: NSSize) {
        super.resizeSubviews(withOldSize: oldSize)
        scroll.frame = bounds
        board?.frame = bounds
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    deinit {
        spinnerTimer?.invalidate()
        pollPulseTimer?.invalidate()
    }

    private var noteTextColor: NSColor {
        Theme.noteColor(colorId).text
    }

    // 17/21 since 0.4.76 (was 15/18: hard to read at the usual zoom).
    static let bodyFont = NSFont.systemFont(ofSize: 17)
    // 26 since 0.4.99: the heading has to stand above section titles.
    static let titleFont = NSFont.systemFont(ofSize: 26, weight: .semibold)
    /// Air between lines: tasks and paragraphs never touch (14.11).
    static let lineGap: CGFloat = 7
    /// Between two tasks: a list, task under task, no dividers (0.4.185;
    /// was 39 around a divider line).
    static let taskGap: CGFloat = 12
    /// From a task to the quiet line of its own field under it.
    static let inlineTaskGap: CGFloat = 2
    /// Above that line while it shows.
    static let inlineGapBefore: CGFloat = 2
    /// A field line's own height, what an open quiet field grows to.
    static let inlineLineHeight: CGFloat = ceil(commentFont.ascender - commentFont.descender + commentFont.leading)

    private func applyTypography() {
        textView.textColor = noteTextColor
        textView.insertionPointColor = Theme.accent
        textView.linkTextAttributes = [
            // Dark cards: white links (underline marks them), blue read
            // poorly on graphite (0.4.78).
            .foregroundColor: NotePane.darkNotes ? noteTextColor : Palette.secondarySoft(light: true),
            .underlineStyle: NSUnderlineStyle.single.rawValue,
            .cursor: NSCursor.pointingHand,
        ]
        textView.selectedTextAttributes = [
            .backgroundColor: Theme.accent.withAlphaComponent(0.3),
        ]
        let style = NSMutableParagraphStyle()
        style.lineSpacing = 3.5
        style.paragraphSpacing = Self.lineGap
        textView.defaultParagraphStyle = style
        textView.typingAttributes = [
            .font: Self.bodyFont,
            .foregroundColor: noteTextColor,
            .paragraphStyle: style,
        ]
        restyleLines()
    }

    /// Apple-Notes-style typography: the first line is the card's heading,
    /// everything below is body text. Attributes only: never registers
    /// with undo and never changes the string.
    /// See `textDidChange`.
    private var pendingPlainEdit = false
    private var restyleWork: DispatchWorkItem?
    /// Long enough not to fire between two words (0.4.212: at 0.35 s the whole
    /// note was restyled after almost every word, 120 ms each on a big note).
    static let restylePause: TimeInterval = 1.0

    private func scheduleRestyle() {
        restyleWork?.cancel()
        let work = DispatchWorkItem { [weak self] in
            guard let self else { return }
            self.restyleWork = nil
            self.restyleLines()
            self.invalidateNoteDrawing()
        }
        restyleWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.restylePause, execute: work)
    }

    /// Typing or deleting plain characters in the body of one line, after
    /// visible text: nothing that changes what a line is (a new line, a
    /// marker at its start, brackets, code, links) and nothing to restyle
    /// before the pause.
    func isPlainLineEdit(_ range: NSRange, _ replacement: String?) -> Bool {
        guard !applyingExternal, !trustedEdit, let r = replacement, let storage = textView.textStorage else { return false }
        let ns = storage.mutableString
        guard range.location > 0, NSMaxRange(range) <= ns.length else { return false }
        let special = CharacterSet(charactersIn: "\n\r`[]()%:/\\*#>|<_~")
        if r.unicodeScalars.contains(where: special.contains) { return false }
        if range.length > 0, ns.substring(with: range).unicodeScalars.contains(where: special.contains) { return false }
        let line = ns.lineRange(for: NSRange(location: range.location, length: 0))
        guard range.location >= line.location + 4 else { return false }
        let prev = range.location - 1
        guard storage.attribute(.noteHidden, at: prev, effectiveRange: nil) == nil,
              ((storage.attribute(.font, at: prev, effectiveRange: nil) as? NSFont)?.pointSize ?? 0) >= 4 else { return false }
        return true
    }

    func restyleLines() {
        guard let storage = textView.textStorage else { return }
        let ns = textView.string as NSString
        let full = NSRange(location: 0, length: ns.length)
        guard full.length > 0 else { return }
        let style = NSMutableParagraphStyle()
        style.lineSpacing = 3.5
        style.paragraphSpacing = Self.lineGap
        storage.beginEditing()
        storage.setAttributes([
            .font: Self.bodyFont,
            .foregroundColor: noteTextColor,
            .paragraphStyle: style,
        ], range: full)
        let firstLine = ns.lineRange(for: NSRange(location: 0, length: 0))
        storage.addAttribute(.font, value: Self.titleFont, range: firstLine)
        let titleStyle = (style.mutableCopy() as! NSMutableParagraphStyle)
        titleStyle.paragraphSpacing = 16
        storage.addAttribute(.paragraphStyle, value: titleStyle, range: firstLine)
        // "[ ]" / "[x]" at a line start draw as round checkboxes; the text
        // itself stays, so agents read and write it as before (0.4.80).
        // Folded archives are hidden at the end anyway: the passes over the
        // whole note leave them out (30.11: a 300 KB note, 99% of it archive,
        // cost half a second of the main thread on every agent write).
        let folded = foldedArchiveRanges(ns)
        for part in Self.openParts(ns.length, folded: folded) {
        Self.checkboxRegex?.enumerateMatches(in: textView.string, range: part) { match, _, _ in
            guard let r = match?.range(at: 1) else { return }
            // "x" done, "~" half done (0.4.99, the share page knew it
            // already), " " open.
            let state = ns.substring(with: NSRange(location: r.location + 1, length: 1)).lowercased()
            // Monospaced, so every box takes the same width and the item
            // text lines up.
            storage.addAttributes([.foregroundColor: NSColor.clear,
                                   .noteCheckbox: state,
                                   .font: Self.checkboxFont], range: r)
            // A long task wraps under its own text, not under the circle.
            let paragraph = ns.paragraphRange(for: r)
            let hanging = (style.mutableCopy() as! NSMutableParagraphStyle)
            hanging.headIndent = Self.fieldIndent
            // Room for the thin divider to the next task (14.11); a task
            // with a comment field keeps its field close.
            let nextStart = NSMaxRange(paragraph)
            let nextLine = nextStart < ns.length
                ? ns.substring(with: ns.lineRange(for: NSRange(location: nextStart, length: 0))) : ""
            hanging.paragraphSpacing = NoteText.isComment(nextLine.trimmingCharacters(in: .newlines))
                ? Self.lineGap : Self.taskGap
            // The task in work with the agent's estimate: a bar under it (0.4.164).
            if state == ">", let key = NoteText.taskKey(ns.substring(with: paragraph).trimmingCharacters(in: .newlines)),
               taskEstimate(key) != nil {
                hanging.paragraphSpacing += Self.estimateSpace
                storage.addAttribute(.noteEstimate, value: key, range: paragraph)
            }
            storage.addAttribute(.paragraphStyle, value: hanging, range: paragraph)
        }
        }
        (textView.layoutManager as? NoteLayoutManager)?.russian = TaskEstimate.russian(textView.string)
        closedKeys = []
        quietLines = [:]
        // Closed tasks of folded archives, which the field pass skips: their
        // time under the pointer still says what they took.
        for range in folded {
            ns.enumerateSubstrings(in: range, options: .byLines) { [self] line, _, _, _ in
                guard let line, ["[x]", "[X]", "[~]", "[!]"].contains(where: { line.hasPrefix($0) }),
                      let key = NoteText.taskKey(line) else { return }
                closedKeys.insert(key)
            }
        }
        styleSectionHeadings(storage: storage, ns: ns, base: style, folded: folded)
        styleCommentFields(storage: storage, ns: ns, base: style, folded: folded)
        // Links agents leave in notes open on click (0.4.77), not looked for
        // in folded archives (30.11: the scan of a whole 300 KB note was a
        // tenth of each edit's cost there).
        for part in Self.openParts(ns.length, folded: folded) {
            Self.linkDetector?.enumerateMatches(in: textView.string, range: part) { match, _, _ in
                guard let match, let url = match.url, url.scheme == "http" || url.scheme == "https" else { return }
                storage.addAttribute(.link, value: url, range: match.range)
            }
        }
        styleServiceBlocks(storage: storage, ns: ns, base: style)
        stylePaths(storage: storage, ns: ns)
        // After links and paths (0.4.165): a folded poll's row and hidden lines
        // drop them; marked later they showed through as "a…" at the row's end
        // and a stray underline under it.
        stylePolls(storage: storage, ns: ns, base: style, folded: folded)
        styleArchive(storage: storage, ns: ns, base: style)
        storage.endEditing()
        updateSpinnerTimer()
        updatePollPulse()
        // Keep typing in the right style for wherever the caret is.
        let caretLine = ns.lineRange(for: NSRange(location: min(textView.selectedRange().location, ns.length), length: 0))
        textView.typingAttributes = [
            .font: caretLine.location == 0 ? Self.titleFont : Self.bodyFont,
            .foregroundColor: noteTextColor,
            .paragraphStyle: style,
        ]
    }

    // MARK: - Spinners (0.4.103)
    //
    // `[>]` = an agent works on that task now. The circle spins: only its
    // own small rect is redrawn, 15 times a second, and only while the
    // window is on screen and the note holds a spinner.

    private var spinnerTimer: Timer?

    private func updateSpinnerTimer() {
        let wasAnimating = hasMotionAnimation
        let has = (textView.string as NSString).range(of: "[>]").location != NSNotFound
        if has, spinnerTimer == nil {
            let t = Timer(timeInterval: 1.0 / 15, repeats: true) { [weak self] _ in self?.tickSpinners() }
            RunLoop.main.add(t, forMode: .common)
            spinnerTimer = t
        } else if !has {
            spinnerTimer?.invalidate()
            spinnerTimer = nil
        }
        if wasAnimating != hasMotionAnimation { noteVisualChanged() }
    }

    private var estimateTicks = 0

    private func tickSpinners() {
        guard let window, window.isVisible, window.occlusionState.contains(.visible),
              let storage = textView.textStorage, let lm = textView.layoutManager,
              let tc = textView.textContainer else { return }
        let visible = textView.visibleRect
        guard !visible.isEmpty else { return }
        let shown = visibleCharacters(visible, margin: Self.estimateSpace + 40)
        // The estimate bars move by the minute: a look every 4 s is enough.
        estimateTicks += 1
        if estimateTicks >= 60 {
            estimateTicks = 0
            storage.enumerateAttribute(.noteEstimate, in: shown) { value, range, _ in
                guard value != nil else { return }
                let glyphs = lm.glyphRange(forCharacterRange: range, actualCharacterRange: nil)
                var r = lm.boundingRect(forGlyphRange: glyphs, in: tc)
                r.origin.x = 0
                r.size.width = textView.bounds.width
                r.origin.y += textView.textContainerOrigin.y
                r.size.height += Self.estimateSpace + 12
                if r.intersects(visible) { textView.setNeedsDisplay(r) }
            }
        }
        storage.enumerateAttribute(.noteCheckbox, in: shown) { value, range, _ in
            guard value as? String == ">" else { return }
            let glyphs = lm.glyphRange(forCharacterRange: range, actualCharacterRange: nil)
            var r = lm.boundingRect(forGlyphRange: glyphs, in: tc)
            r.origin.x += textView.textContainerOrigin.x
            r.origin.y += textView.textContainerOrigin.y
            r = r.insetBy(dx: -4, dy: -6)
            if r.intersects(visible) { textView.setNeedsDisplay(r) }
        }
    }

    // MARK: - Archive (0.4.102)
    //
    // `::: Done` … `:::` holds finished tasks. Collapsed (the default) it is
    // one row: chevron, title, count; the lines inside stay in the text but
    // take no room (a hair-thin clear font, line height capped near zero)
    // and lose their checkbox and field drawing. A click on the row opens it.

    /// Open sections by lowercased title (0.4.132: each folds on its own).
    var expandedFolds: Set<String> = [] {
        didSet { if oldValue != expandedFolds { restyleLines(); invalidateNoteDrawing() } }
    }
    /// The Done archive open or closed.
    var archiveExpanded: Bool {
        get { expandedFolds.contains(NoteText.archiveTitle.lowercased()) }
        set {
            if newValue { expandedFolds.insert(NoteText.archiveTitle.lowercased()) }
            else { expandedFolds.remove(NoteText.archiveTitle.lowercased()) }
        }
    }
    static func foldKey(_ headerLine: String) -> String {
        let t = NoteText.blockTitle(headerLine).lowercased()
        return NoteText.doneTitles.contains(t) ? NoteText.archiveTitle.lowercased() : t
    }
    func toggleFold(headerLine: String) {
        let key = Self.foldKey(headerLine)
        if expandedFolds.contains(key) { expandedFolds.remove(key) } else { expandedFolds.insert(key) }
    }
    static let archivePad: CGFloat = fieldPad
    /// Row top sits as far from what is above as one task from the next.
    static let archiveGapBefore: CGFloat = archivePad
    static let archiveGapAfter: CGFloat = archivePad + 16
    static let archiveTitleFont = NSFont.systemFont(ofSize: 15, weight: .semibold)
    private static let hiddenFont = NSFont.systemFont(ofSize: 0.5)
    private static let hiddenStyle: NSParagraphStyle = {
        let p = NSMutableParagraphStyle()
        p.maximumLineHeight = 0.01
        p.minimumLineHeight = 0
        p.lineSpacing = 0
        p.paragraphSpacing = 0
        p.paragraphSpacingBefore = 0
        return p
    }()

    // MARK: Polls
    //
    // A poll the agent took the answer of folds into one row like Done:
    // chevron, "Poll, N messages: «answer»", one line ending in an ellipsis;
    // a click opens it. A new question with options opens it again by itself
    // (its options are new, so is its key). A poll waiting for the person
    // pulses: its frame orange, softly breathing, its radios orange.

    /// How far each quiet field is open, linear 0…1, by task key (0.4.185).
    var revealProgress: [String: CGFloat] = [:]
    /// What each moves to: the task the pointer rests on, the one with the caret.
    var revealTargets: Set<String> = []
    /// Each task's quiet field line, as last styled.
    var quietLines: [String: NSRange] = [:]
    var pointerTaskKey: String?
    var hoverRevealKey: String?
    var caretRevealKey: String?
    var hoverWork: DispatchWorkItem?
    var revealTimer: Timer?
    var lastRevealTick: CFTimeInterval = 0

    /// Answered polls the person opened (task and options as the key).
    var expandedPolls: Set<String> = [] {
        didSet { if oldValue != expandedPolls { restyleLines(); invalidateNoteDrawing() } }
    }
    static let pollFoldPrefix = "poll\u{1}"

    /// When the person last typed in this note.
    private var personTypedAt = Date.distantPast

    /// The task the person is in (the caret on its line or in its field)
    /// while this note has the keyboard or was typed in during the last
    /// minute: a poll there stays open and in place, even once the agent
    /// took the answer (30.11: Kostya was adding a second part, the agent
    /// answered the first, the poll folded and went down out of sight).
    func heldTasks() -> Set<String> {
        let here = textView.window?.firstResponder === textView && NSApp.isActive
        guard here || Date().timeIntervalSince(personTypedAt) < 60 else { return [] }
        return taskKeyAtCaret().map { [$0] } ?? []
    }

    private func taskKeyAtCaret() -> String? {
        let ns = textView.string as NSString
        var line = ns.lineRange(for: NSRange(location: min(textView.selectedRange().location, ns.length), length: 0))
        while true {
            let text = ns.substring(with: line).trimmingCharacters(in: .newlines)
            if NoteText.isTask(text) { return NoteText.taskKey(text) }
            guard NoteText.isComment(text), line.location > 0 else { return nil }
            line = ns.lineRange(for: NSRange(location: line.location - 1, length: 0))
        }
    }

    /// The note without its folded archives, in order.
    static func openParts(_ length: Int, folded: [NSRange]) -> [NSRange] {
        var parts: [NSRange] = []
        var from = 0
        for f in folded.sorted(by: { $0.location < $1.location }) where f.location >= from {
            if f.location > from { parts.append(NSRange(location: from, length: f.location - from)) }
            from = NSMaxRange(f)
        }
        if length > from { parts.append(NSRange(location: from, length: length - from)) }
        return parts
    }

    private func stylePolls(storage: NSTextStorage, ns: NSString, base: NSParagraphStyle, folded: [NSRange] = []) {
        let text = ns as String
        let held = heldTasks()
        let ls = NoteMerge.lines(text)
        var offsets: [Int] = []
        var o = 0
        for l in ls { offsets.append(o); o += (l as NSString).length + 1 }
        func enclosing(_ i: Int) -> NSRange {
            let end = i + 1 < offsets.count ? offsets[i + 1] : ns.length
            return NSRange(location: offsets[i], length: max(0, min(end, ns.length) - offsets[i]))
        }
        // Done and folded sections too (24.11: an opened Done showed every
        // poll in full, with no way to fold one); a folded one hides them all.
        // Parsed without the folded lines (blank in their place, so the line
        // numbers hold): every task there and its thread cost the most of it.
        let masked = folded.isEmpty ? text : ls.indices.map { i in
            folded.contains { $0.contains(offsets[i]) } ? "" : ls[i]
        }.joined(separator: "\n")
        let tasks = NoteText.tasks(in: masked).filter { t in
            t.line < offsets.count && !folded.contains { $0.contains(offsets[t.line]) }
        }
        for t in tasks where !t.options.isEmpty && t.line + 1 < ls.count {
            var j = t.line + 1
            while j < ls.count, NoteText.isComment(ls[j]) { j += 1 }
            let field = Array(ls[(t.line + 1)..<j])
            guard let lastOption = field.lastIndex(where: NoteText.isOptionLine) else { continue }
            if !t.answered {
                // Waiting for the person: the frame pulses.
                if t.box == " " || t.box == ">" {
                    storage.addAttribute(.notePollPending, value: true, range: enclosing(t.line + 1))
                }
                continue
            }
            // Taken: the person answered after the options and the agent wrote after that.
            var k = lastOption + 1
            while k < field.count, NoteText.isAgentComment(field[k]) { k += 1 }
            var answer = ""
            while k < field.count, !NoteText.isAgentComment(field[k]) {
                let body = NoteText.fieldBody([field[k]])
                if answer.isEmpty, !body.isEmpty { answer = body }
                k += 1
            }
            guard !answer.isEmpty, k < field.count else { continue }
            let key = t.text + "\u{1}" + t.options.joined(separator: "\u{1}")
            // A badge at the task's right end with the answer (0.4.185:
            // the row under the task was too big).
            // The person is in it: it stays open until they fold it.
            if held.contains(t.text) { expandedPolls.insert(key) }
            let badge = NoteBadge(kind: .poll, text: t.chosen ?? answer, open: expandedPolls.contains(key))
            putBadge(badge, foldKey: Self.pollFoldPrefix + key, taskLine: enclosing(t.line), storage: storage)
            if !badge.open { for i in (t.line + 1)..<j { hide(storage, enclosing(i)) } }
        }
        // Any conversation under a task folds the same way once the agent
        // spoke last and waits for nothing: a
        // thread there grew into a whole dialogue.
        for t in tasks where t.options.isEmpty && t.line + 1 < ls.count {
            var j = t.line + 1
            while j < ls.count, NoteText.isComment(ls[j]) { j += 1 }
            guard let fold = Self.threadFold(Array(ls[(t.line + 1)..<j])) else { continue }
            let key = Self.threadKeyPrefix + t.text + "\u{1}" + String(fold.turns)
            if held.contains(t.text) { expandedPolls.insert(key) }
            let badge = NoteBadge(kind: .thread, text: String(fold.turns), open: expandedPolls.contains(key))
            putBadge(badge, foldKey: Self.pollFoldPrefix + key, taskLine: enclosing(t.line), storage: storage)
            if !badge.open { for i in (t.line + 1)..<j { hide(storage, enclosing(i)) } }
        }
    }

    /// The badge on the task line, room kept for it at the right; folded,
    /// the task keeps only the list gap under it.
    private func putBadge(_ badge: NoteBadge, foldKey: String, taskLine: NSRange, storage: NSTextStorage) {
        guard taskLine.length > 0 else { return }
        let current = (storage.attribute(.paragraphStyle, at: taskLine.location, effectiveRange: nil) as? NSParagraphStyle)
            ?? textView.defaultParagraphStyle ?? .default
        let p = current.mutableCopy() as! NSMutableParagraphStyle
        p.tailIndent = -(NoteBadge.collapsed + NoteBadge.gap)
        if !badge.open {
            let bar = storage.attribute(.noteEstimate, at: taskLine.location, effectiveRange: nil) != nil ? Self.estimateSpace : 0
            p.paragraphSpacing = Self.taskGap + bar
        }
        storage.addAttributes([.paragraphStyle: p, .noteTaskBadge: badge, .noteFoldKey: foldKey], range: taskLine)
    }

    /// Fold keys of plain threads, beside the polls' (`expandedPolls`).
    static let threadKeyPrefix = "thread\u{1}"

    /// A task's field folds into one row when there is a conversation in it
    /// (at least two turns, an agent among them), the agent spoke last and
    /// did not ask anything (its last words do not end in a question mark).
    /// The row shows the number of turns and the agent's last words. Your new
    /// line or the agent's question opens it again by itself.
    static func threadFold(_ field: [String]) -> (turns: Int, last: String)? {
        var turns = 0
        var lastAgent: Bool?
        var lastWords: [String] = []
        for l in field {
            let body = NoteText.fieldBody([l])
            guard !body.isEmpty else { continue }
            let agent = NoteText.isAgentComment(l)
            if agent != lastAgent {
                turns += 1
                lastAgent = agent
                lastWords = []
            }
            lastWords.append(body)
        }
        guard turns >= 2, lastAgent == true else { return nil }
        let last = lastWords.joined(separator: " ")
        guard !last.trimmingCharacters(in: .whitespaces).hasSuffix("?") else { return nil }
        return (turns, last)
    }

    private var pollPulseTimer: Timer?

    /// A spinner turns or a poll breathes: drawn every frame, never a picture.
    var hasMotionAnimation: Bool {
        spinnerTimer != nil || pollPulseTimer != nil || revealTimer != nil || textView.hasMotionAnimation
            || (boardShown && board?.isMoving == true)
    }
    var isAnimating: Bool { hasMotionAnimation }

    /// 15 frames a second, only while a poll waits and the note is on screen.
    private func updatePollPulse() {
        let wasAnimating = hasMotionAnimation
        var has = false
        if let storage = textView.textStorage, storage.length > 0 {
            storage.enumerateAttribute(.notePollPending, in: NSRange(location: 0, length: storage.length)) { v, _, stop in
                if v != nil { has = true; stop.pointee = true }
            }
        }
        if has, pollPulseTimer == nil {
            let t = Timer(timeInterval: 1.0 / 15, repeats: true) { [weak self] _ in self?.tickPollPulse() }
            RunLoop.main.add(t, forMode: .common)
            pollPulseTimer = t
        } else if !has {
            pollPulseTimer?.invalidate()
            pollPulseTimer = nil
        }
        if wasAnimating != hasMotionAnimation { noteVisualChanged() }
    }

    /// The characters on screen, and `margin` points around them (0.4.171):
    /// the 15 fps ticks looked through the whole note, also when it was
    /// scrolled away or off the canvas's screen.
    private func visibleCharacters(_ visible: NSRect, margin: CGFloat) -> NSRange {
        guard let lm = textView.layoutManager, let tc = textView.textContainer else { return NSRange(location: 0, length: 0) }
        let rect = visible.offsetBy(dx: -textView.textContainerOrigin.x, dy: -textView.textContainerOrigin.y)
            .insetBy(dx: 0, dy: -margin)
        let glyphs = lm.glyphRange(forBoundingRect: rect, in: tc)
        return lm.characterRange(forGlyphRange: glyphs, actualGlyphRange: nil)
    }

    private func tickPollPulse() {
        guard let window, window.isVisible, window.occlusionState.contains(.visible),
              let storage = textView.textStorage, let lm = textView.layoutManager, let tc = textView.textContainer else { return }
        let visible = textView.visibleRect
        guard !visible.isEmpty else { return }
        storage.enumerateAttribute(.noteComment, in: visibleCharacters(visible, margin: 40)) { v, range, _ in
            guard v != nil, storage.attribute(.notePollPending, at: range.location, effectiveRange: nil) != nil else { return }
            var block = NSRange()
            _ = storage.attribute(.noteComment, at: range.location, longestEffectiveRange: &block,
                                  in: NSRange(location: 0, length: storage.length))
            let glyphs = lm.glyphRange(forCharacterRange: block, actualCharacterRange: nil)
            var r = lm.boundingRect(forGlyphRange: glyphs, in: tc)
            r.origin.x = 0
            r.size.width = textView.bounds.width
            r = r.offsetBy(dx: 0, dy: textView.textContainerOrigin.y).insetBy(dx: 0, dy: -28)
            if r.intersects(visible) { textView.setNeedsDisplay(r) }
        }
    }

    /// Whole folded lines of an archive: every attribute replaced at once.
    /// They are not drawn and take no clicks, so nothing earlier passes gave
    /// them is needed.
    private func hideFolded(_ storage: NSTextStorage, _ range: NSRange) {
        guard range.length > 0 else { return }
        storage.setAttributes([.font: Self.hiddenFont, .foregroundColor: NSColor.clear,
                               .paragraphStyle: Self.hiddenStyle, .noteHidden: true], range: range)
    }

    /// The lines of folded archives (Done, folded sections), which the
    /// passes over the whole note can skip.
    private func foldedArchiveRanges(_ ns: NSString) -> [NSRange] {
        var lines: [(text: String, enclosing: NSRange)] = []
        ns.enumerateSubstrings(in: NSRange(location: 0, length: ns.length), options: .byLines) { sub, _, enclosing, _ in
            lines.append((sub ?? "", enclosing))
        }
        return NoteText.archiveBlocks(lines.map(\.text)).compactMap { block in
            let inner = (block.lowerBound + 1)..<block.upperBound
            guard !expandedFolds.contains(Self.foldKey(lines[block.lowerBound].text)),
                  let first = inner.first, let last = inner.last else { return nil }
            let start = lines[first].enclosing.location
            return NSRange(location: start, length: NSMaxRange(lines[last].enclosing) - start)
        }
    }

    /// `wholeLines`: the range is complete paragraphs, so their height goes
    /// too. A part of a line (the `::: ` marker) must keep its paragraph's
    /// style: TextKit takes it from the first character of the line.
    private func hide(_ storage: NSTextStorage, _ range: NSRange, wholeLines: Bool = true) {
        guard range.length > 0 else { return }
        storage.removeAttribute(.noteCheckbox, range: range)
        storage.removeAttribute(.noteComment, range: range)
        storage.removeAttribute(.noteCommentEmpty, range: range)
        storage.removeAttribute(.noteInlineField, range: range)
        storage.removeAttribute(.noteQuietField, range: range)
        storage.removeAttribute(.noteOption, range: range)
        storage.removeAttribute(.noteSectionCount, range: range)
        storage.removeAttribute(.link, range: range)
        storage.removeAttribute(.notePath, range: range)
        storage.addAttributes([.font: Self.hiddenFont, .foregroundColor: NSColor.clear], range: range)
        if wholeLines {
            // A poll row inside a folded section folds away with it.
            for key in [NSAttributedString.Key.noteArchiveHeader, .noteTaskBadge, .noteFoldKey] {
                storage.removeAttribute(key, range: range)
            }
            storage.addAttributes([.paragraphStyle: Self.hiddenStyle, .noteHidden: true], range: range)
        }
    }

    private func styleArchive(storage: NSTextStorage, ns: NSString, base: NSParagraphStyle) {
        var lines: [(text: String, enclosing: NSRange, line: NSRange)] = []
        ns.enumerateSubstrings(in: NSRange(location: 0, length: ns.length), options: .byLines) { sub, range, enclosing, _ in
            lines.append((sub ?? "", enclosing, range))
        }
        let blocks = NoteText.archiveBlocks(lines.map(\.text))
        for block in blocks {
            let header = lines[block.lowerBound]
            // The blank line(s) above the row would double the gap.
            var k = block.lowerBound - 1
            while k > 0, NoteMerge.isBlank(lines[k].text) { hide(storage, lines[k].enclosing); k -= 1 }
            let inner = (block.lowerBound + 1)..<block.upperBound
            let count = inner.filter { NoteText.isTask(lines[$0].text) }.count
            let key = Self.foldKey(header.text)
            let open = expandedFolds.contains(key)
            // Header row: one line, a long title ends with an ellipsis
            // before the count instead of spilling out of the row (0.4.132).
            let p = (base.mutableCopy() as! NSMutableParagraphStyle)
            p.firstLineHeadIndent = 30
            p.headIndent = 30
            p.tailIndent = -56
            p.lineBreakMode = .byTruncatingTail
            p.paragraphSpacingBefore = Self.archiveGapBefore
            p.paragraphSpacing = Self.archiveGapAfter
            storage.addAttribute(.paragraphStyle, value: p, range: header.enclosing)
            storage.addAttributes([.font: Self.archiveTitleFont,
                                   .foregroundColor: noteTextColor.withAlphaComponent(0.75),
                                   .noteArchiveHeader: count, .noteFoldKey: key], range: header.enclosing)
            let text = header.text as NSString
            var markerLength = 3
            while markerLength < text.length, text.character(at: markerLength) == 0x20 { markerLength += 1 }
            hide(storage, NSRange(location: header.line.location, length: markerLength), wholeLines: false)
            // Content and the closing line. A folded block goes in one
            // stroke (30.11): line by line, a Done archive of 336 tasks took
            // thousands of attribute changes on every edit of the note.
            if !open, let first = inner.first, let last = inner.last {
                let start = lines[first].enclosing.location
                hideFolded(storage, NSRange(location: start, length: NSMaxRange(lines[last].enclosing) - start))
            } else {
                for i in inner where i == block.upperBound - 1 && NoteText.isArchiveEnd(lines[i].text) {
                    hide(storage, lines[i].enclosing)
                }
            }
        }
    }

    /// Where a caret that fell into hidden archive lines goes: the end of
    /// the archive's title row.
    ///
    /// 0.4.132: inside a folded section, or at the very end of a note that
    /// ends with one, it goes to the gap line above the first section row:
    /// a click under the rows then types a new line of the note, not text
    /// glued to the hidden `:::` (that made a new untitled section).
    func archiveCaretTarget(for location: Int) -> Int? {
        guard let storage = textView.textStorage, storage.length > 0, location <= storage.length else { return nil }
        let hidden = { (i: Int) in storage.attribute(.noteHidden, at: i, effectiveRange: nil) as? Bool == true }
        let atEnd = location == storage.length
        let ns = storage.string as NSString
        // Inside the invisible `::: ` of a row: typed text would break it.
        if !atEnd, storage.attribute(.noteArchiveHeader, at: location, effectiveRange: nil) != nil {
            let line = ns.lineRange(for: NSRange(location: location, length: 0))
            let text = ns.substring(with: line).trimmingCharacters(in: .newlines)
            let marker = text.prefix { $0 == ":" || $0 == " " }.utf16.count
            if location < line.location + marker { return line.location + text.utf16.count }
        }
        guard atEnd ? hidden(location - 1) : hidden(location) else { return nil }
        let ls = NoteMerge.lines(storage.string)
        var offsets: [Int] = []
        var o = 0
        for l in ls { offsets.append(o); o += l.utf16.count + 1 }
        let probe = atEnd ? location - 1 : location
        let index = max(0, (offsets.lastIndex { $0 <= probe }) ?? 0)
        let blocks = NoteText.archiveBlocks(ls)
        guard let block = blocks.first(where: { $0.contains(index) }) ?? (atEnd ? blocks.last : nil) else { return nil }
        if index == block.lowerBound, !atEnd {
            // The hidden `::: ` before a title: the end of the title row.
            let line = ns.lineRange(for: NSRange(location: offsets[index], length: 0))
            return line.location + (ns.substring(with: line) as NSString).trimmingCharacters(in: .newlines).utf16.count
        }
        guard let first = blocks.first?.lowerBound else { return nil }
        let above = first - 1
        guard above >= 0 else { return 0 }
        return NoteMerge.isBlank(ls[above]) ? offsets[above] : offsets[above] + ls[above].utf16.count
    }

    // MARK: - The agent's own notes (0.4.105)
    //
    // `%% Title` … `%%`: drawn in a dashed frame with the title on its top
    // line, the text inside at full colour, a divider below so the archive
    // row never reads as part of it.

    static let serviceFont = NSFont.systemFont(ofSize: 15)
    static let serviceLabelFont = NSFont.systemFont(ofSize: 11, weight: .semibold)
    static let servicePad: CGFloat = 12
    static let serviceGapBefore: CGFloat = 26
    static let serviceGapAfter: CGFloat = 34

    private func styleServiceBlocks(storage: NSTextStorage, ns: NSString, base: NSParagraphStyle) {
        var lines: [(text: String, enclosing: NSRange)] = []
        ns.enumerateSubstrings(in: NSRange(location: 0, length: ns.length), options: .byLines) { sub, _, enclosing, _ in
            lines.append((sub ?? "", enclosing))
        }
        let blocks = NoteText.serviceBlocks(lines.map(\.text))
        for (n, block) in blocks.enumerated() {
            let label = lines[block.label]
            // Blank lines above would add to the gap; a comment field above
            // leaves a wide one already.
            var k = block.label - 1
            while k > 0, NoteMerge.isBlank(lines[k].text) { hide(storage, lines[k].enclosing); k -= 1 }
            let afterField = k > 0 && NoteText.isComment(lines[k].text)
            let p = (base.mutableCopy() as! NSMutableParagraphStyle)
            p.paragraphSpacingBefore = block.label > 1 ? (afterField ? 0 : Self.serviceGapBefore) : 6
            p.paragraphSpacing = 6
            storage.removeAttribute(.kern, range: label.enclosing)
            storage.addAttributes([.paragraphStyle: p, .font: Self.serviceLabelFont, .foregroundColor: NSColor.clear,
                                   .noteServiceLabel: NoteText.serviceTitle(label.text).uppercased()], range: label.enclosing)
            var covered = label.enclosing
            for i in block.content {
                let c = (base.mutableCopy() as! NSMutableParagraphStyle)
                c.firstLineHeadIndent = Self.servicePad + 2
                c.headIndent = Self.servicePad + 2
                c.tailIndent = -(Self.servicePad + 2)
                c.lineSpacing = Self.fieldLineSpacing
                c.paragraphSpacing = i == block.content.upperBound - 1 ? Self.servicePad + Self.serviceGapAfter : 6
                storage.addAttributes([.paragraphStyle: c, .font: Self.serviceFont, .foregroundColor: noteTextColor],
                                      range: lines[i].enclosing)
                covered = NSUnionRange(covered, lines[i].enclosing)
            }
            if block.content.isEmpty {
                p.paragraphSpacing = Self.servicePad + Self.serviceGapAfter
            }
            storage.addAttribute(.noteService, value: n + 1, range: covered)
            // The closing fence and blank lines before it take no room.
            if NoteText.isServiceEnd(lines[block.span.upperBound - 1].text) {
                for i in block.content.upperBound..<block.span.upperBound { hide(storage, lines[i].enclosing) }
            }
        }
    }

    // MARK: - File paths (0.4.105)
    //
    // `~/dir/file.md` or `/Users/...` in a note: blue, a click opens the file,
    // Cmd+click shows it in Finder, the right-click menu has both and Copy.
    // Only paths that exist on this Mac.

    private static let pathRegex = try? NSRegularExpression(
        pattern: "(?<![\\w/.:~@-])(?:~/|/(?:Users|Applications|Volumes|private|tmp|opt|Library|System|etc|var)/)[^\\s()«»\"'`,;<>\\[\\]]+")

    static func expandPath(_ path: String) -> String { (path as NSString).expandingTildeInPath }

    private func stylePaths(storage: NSTextStorage, ns: NSString) {
        Self.pathRegex?.enumerateMatches(in: ns as String, range: NSRange(location: 0, length: ns.length)) { m, _, _ in
            guard var r = m?.range else { return }
            // A sentence's full stop or colon after the path is not part of it.
            while r.length > 2, let last = ns.substring(with: NSRange(location: NSMaxRange(r) - 1, length: 1)).unicodeScalars.first,
                  ".:!?".unicodeScalars.contains(last) { r.length -= 1 }
            let path = ns.substring(with: r)
            guard NotePaths.exists(Self.expandPath(path)).exists else { return }
            storage.addAttributes([.notePath: path, .foregroundColor: Self.agentColor], range: r)
        }
    }

    /// A note's words come from agents, the other Mac and guests (26.12): a
    /// path to a program shows in Finder, as a terminal's links do.
    func openPath(_ path: String, reveal: Bool) {
        let url = URL(fileURLWithPath: Self.expandPath(path))
        if reveal { OpenLink.revealFile(url) } else { OpenLink.file(url) }
    }

    // MARK: - Section headings (0.4.99)
    //
    // "1. ПОНЯТНО, ДЕЛАЮ" over a run of tasks: smaller, semibold and grey,
    // with air above, so a heading never reads like a line an agent wrote.

    static let headingFont = NSFont.systemFont(ofSize: 15, weight: .semibold)

    static func isSectionHeading(_ line: String, next: String?) -> Bool {
        // Cheap checks first: every line of the note comes through here.
        guard let first = line.first, !first.isWhitespace, !NoteText.isTask(line), !NoteText.isComment(line) else { return false }
        let t = line.trimmingCharacters(in: .whitespaces)
        guard !t.isEmpty, t.utf8.count <= 320, t.count <= 80, !t.hasPrefix(":::"), !t.hasPrefix("%%"),
              !["• ", "- ", "* ", "◦ "].contains(where: { t.hasPrefix($0) }) else { return false }
        let letters = t.unicodeScalars.filter { CharacterSet.letters.contains($0) }
        // Three letters at least: the first capital of a line being typed
        // ("В" before "Ва") made a heading and the line jumped (23.12).
        let caps = letters.count >= 3 && t == t.uppercased()
        return caps || (next.map(NoteText.isTask) ?? false)
    }

    private func styleSectionHeadings(storage: NSTextStorage, ns: NSString, base: NSParagraphStyle, folded: [NSRange] = []) {
        var lines: [(text: String, range: NSRange)] = []
        ns.enumerateSubstrings(in: NSRange(location: 0, length: ns.length), options: .byLines) { sub, range, _, _ in
            lines.append((sub ?? "", range))
        }
        func heading(_ i: Int) -> Bool {
            guard i > 0 else { return false }
            let next = lines[(i + 1)...].first { !NoteMerge.isBlank($0.text) }?.text
            return Self.isSectionHeading(lines[i].text, next: next)
        }
        for i in lines.indices where i > 0 {
            guard !folded.contains(where: { $0.contains(lines[i].range.location) }), heading(i) else { continue }
            // How many tasks the section holds, drawn after its title (0.4.122):
            // up to the next heading, the archive, the agent's notes.
            var count = 0
            var k = i + 1
            while k < lines.count {
                let t = lines[k].text
                if t.hasPrefix(":::") || t.hasPrefix("%%") || NoteText.isLegacyServiceHeading(t) || heading(k) { break }
                if NoteText.isTask(t) { count += 1 }
                k += 1
            }
            if count > 0 { storage.addAttribute(.noteSectionCount, value: count, range: lines[i].range) }
            let p = (base.mutableCopy() as! NSMutableParagraphStyle)
            // A comment field above already leaves its own gap.
            let afterField = lines[..<i].last { !NoteMerge.isBlank($0.text) }.map { NoteText.isComment($0.text) } ?? false
            p.paragraphSpacingBefore = i <= 1 ? 6 : (afterField ? 0 : 18)
            p.paragraphSpacing = 10
            let paragraph = ns.paragraphRange(for: lines[i].range)
            storage.addAttribute(.paragraphStyle, value: p, range: paragraph)
            storage.addAttributes([.font: Self.headingFont,
                                   .foregroundColor: noteTextColor.withAlphaComponent(0.55),
                                   .kern: 0.4], range: lines[i].range)
        }
    }

    // MARK: - Comment fields (0.4.99)
    //
    // A `> ` line under a task is that task's comment field: drawn as a
    // tinted box aligned with the task text, with a small gap before the next
    // task. The marker itself is invisible; an empty field shows a
    // placeholder. Plain text underneath, so agents read and write it as is.

    static let commentFont = NSFont.systemFont(ofSize: 16)
    /// Space inside a field above and below its text (taller boxes, 14.11).
    static let fieldPad: CGFloat = 11
    static let fieldGapBefore: CGFloat = fieldPad + 3
    /// Under a field's frame to the next task (0.4.185: 14, was 45 around a divider).
    static let fieldGapAfter: CGFloat = fieldPad + 14
    static let fieldLineSpacing: CGFloat = 2.5
    /// Where task text starts: after the checkbox run "[ ] ".
    static let fieldIndent: CGFloat = ("[ ]" as NSString).size(withAttributes: [.font: checkboxFont]).width
        + (" " as NSString).size(withAttributes: [.font: bodyFont]).width
    static let markerWidth: CGFloat = ("> " as NSString).size(withAttributes: [.font: commentFont]).width
    /// Fields span the whole note width; the text sits
    /// this far inside the box.
    static let commentInset: CGFloat = max(16, markerWidth)
    /// Groups: indent, `>`/`>>`, space, an option's `( ) `/`(+) ` (0.4.116), text.
    private static let commentLineRegex = try? NSRegularExpression(pattern: "^([ \\t]*)(>>?)( ?)((?:\\( \\)|\\(\\+\\)) )?(.*)$", options: [.anchorsMatchLines])

    private func styleCommentFields(storage: NSTextStorage, ns: NSString, base: NSParagraphStyle, folded: [NSRange] = []) {
        struct Line {
            let line: NSRange, enclosing: NSRange, marker: NSRange, lead: NSRange
            /// An option's `( ) ` / `(+) `: hidden at zero width.
            var prefix = NSRange(location: NSNotFound, length: 0)
            let empty: Bool, agent: Bool
            /// An answer option the agent offers; recommended draws green (0.4.116).
            let option: Bool, recommended: Bool
            let text: String
        }
        var lines: [Line] = []
        for part in Self.openParts(ns.length, folded: folded) {
        Self.commentLineRegex?.enumerateMatches(in: ns as String, range: part) { m, _, _ in
            guard let m else { return }
            let enclosing = ns.lineRange(for: NSRange(location: m.range.location, length: 0))
            let agent = m.range(at: 2).length == 2
            let prefix = m.range(at: 4)
            let option = agent && prefix.location != NSNotFound
            let marker = NSRange(location: m.range(at: 2).location, length: m.range(at: 2).length + m.range(at: 3).length)
            let bodyRange = option || prefix.location == NSNotFound ? m.range(at: 5) : NSUnionRange(prefix, m.range(at: 5))
            let body = ns.substring(with: bodyRange).trimmingCharacters(in: .whitespaces)
            var l = Line(line: m.range, enclosing: enclosing, marker: marker, lead: m.range(at: 1),
                         empty: body.isEmpty, agent: agent, option: option,
                         recommended: option && ns.substring(with: prefix).hasPrefix("(+)"), text: body)
            if option { l.prefix = prefix }
            lines.append(l)
        }
        }
        guard !lines.isEmpty else { return }
        var block = 0
        var i = 0
        while i < lines.count {
            var j = i + 1
            while j < lines.count, NSMaxRange(lines[j - 1].enclosing) == lines[j].enclosing.location { j += 1 }
            block += 1
            // A field with an agent's line is a thread: rows per speaker
            // turn, text after the avatars (0.4.105).
            let thread = lines[i..<j].contains(where: \.agent)
            let indent = Self.commentInset + (thread ? Self.avatarSpace : 0)
            // The task's dates go under its field (0.4.107).
            let above = lines[i].enclosing.location > 0
                ? ns.substring(with: ns.lineRange(for: NSRange(location: lines[i].enclosing.location - 1, length: 0))).trimmingCharacters(in: .newlines)
                : ""
            let taskKey = NoteText.taskKey(above)
            if let taskKey, ["[x]", "[X]", "[~]", "[!]"].contains(where: { above.hasPrefix($0) }) { closedKeys.insert(taskKey) }
            // Only the person's words under a task (or nothing yet): a quiet
            // line under it, no frame (0.4.185). Empty,
            // it takes no room until the pointer rests on the task or the
            // caret comes in; then it opens smoothly (`reveal`).
            if !thread, let taskKey {
                let empty = j - i == 1 && lines[i].empty
                let p = empty ? revealed(taskKey) : 1
                let taskLine = ns.lineRange(for: NSRange(location: lines[i].enclosing.location - 1, length: 0))
                if let ts = storage.attribute(.paragraphStyle, at: taskLine.location, effectiveRange: nil) as? NSParagraphStyle {
                    let m = ts.mutableCopy() as! NSMutableParagraphStyle
                    // The estimate bar keeps its room; the field sits close.
                    m.paragraphSpacing = max(Self.inlineTaskGap, ts.paragraphSpacing - Self.lineGap + Self.inlineTaskGap)
                    storage.addAttribute(.paragraphStyle, value: m, range: taskLine)
                }
                for k in i..<j {
                    let l = lines[k]
                    let markerWidth = (ns.substring(with: l.marker) as NSString).size(withAttributes: [.font: Self.commentFont]).width
                    let par = base.mutableCopy() as! NSMutableParagraphStyle
                    par.firstLineHeadIndent = Self.fieldIndent - markerWidth
                    par.headIndent = Self.fieldIndent
                    par.tailIndent = -(Self.fieldMarkInset + Self.fieldMarkSize + 10)
                    par.lineSpacing = Self.fieldLineSpacing * p
                    if empty {
                        par.minimumLineHeight = 0
                        par.maximumLineHeight = max(0.01, Self.inlineLineHeight * p)
                    }
                    par.paragraphSpacingBefore = k == i ? Self.inlineGapBefore * p : 0
                    par.paragraphSpacing = k == j - 1 ? Self.taskGap - Self.inlineTaskGap : 2
                    storage.addAttribute(.paragraphStyle, value: par, range: l.enclosing)
                    storage.addAttributes([.font: Self.commentFont, .noteComment: block, .noteInlineField: taskKey,
                                           .foregroundColor: noteTextColor.withAlphaComponent(0.72)], range: l.enclosing)
                    if empty {
                        storage.addAttribute(.noteQuietField, value: taskKey, range: l.enclosing)
                        quietLines[taskKey] = l.enclosing
                    }
                    storage.addAttribute(.foregroundColor, value: NSColor.clear, range: l.marker)
                    if l.lead.length > 0 {
                        storage.addAttributes([.foregroundColor: NSColor.clear, .font: NSFont.systemFont(ofSize: 1)], range: l.lead)
                    }
                }
                i = j
                continue
            }
            // Each group of options: which one the person's answer after it
            // names, and whether it is history. Words the agent adds in the
            // same turn (a hint, its own advice) keep the question open; once
            // the person answered and the agent spoke again (asked again),
            // the group goes quiet and stops taking clicks (0.4.127; 0.4.135
            // turn by turn, as on the page and on Windows).
            var groups: [Int: (chosen: String?, stale: Bool, answered: Bool)] = [:]
            var g0 = i
            while g0 < j {
                guard lines[g0].option else { g0 += 1; continue }
                var g1 = g0
                while g1 + 1 < j, lines[g1 + 1].option { g1 += 1 }
                var a0 = g1 + 1
                while a0 < j, lines[a0].agent { a0 += 1 }
                var a1 = a0
                while a1 < j, !lines[a1].agent { a1 += 1 }
                let answer = lines[a0..<a1].map(\.text).joined(separator: "\n")
                let chosen = NoteText.chosenOption(lines[g0...g1].map(\.text), answer: answer)
                // An empty answer line between agent turns answers nothing:
                // only a new set of options after it retires this one.
                let answered = !answer.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                let stale = a1 < j && (answered || lines[a1..<j].contains(where: \.option))
                for k in g0...g1 { groups[k] = (chosen, stale, answered) }
                g0 = g1 + 1
            }
            // "Or write your own" only while the agent's last turn offers options.
            let hasOptions = lines[i..<j].lastIndex(where: \.agent).map { lines[$0].option } ?? false
            // The person's last turn gets the room of Claude's input box
            // (0.4.244) until it is sent: a sent answer is a bubble like
            // the ones above it, lines written under it are the box (05.12).
            var inputFrom = j
            if thread, !lines[j - 1].agent {
                inputFrom = j - 1
                while inputFrom > i, !lines[inputFrom - 1].agent { inputFrom -= 1 }
                let turn = lines[inputFrom..<j].map { ns.substring(with: $0.enclosing).trimmingCharacters(in: .newlines) }
                inputFrom += sentLines(key: NoteText.fieldKey(above: above), lines: turn)
            }
            for k in i..<j {
                let l = lines[k]
                // The sent part of a turn and the lines written under it are
                // two bubbles: the cut between them is a turn's edge too.
                let runStart = k == i || lines[k - 1].agent != l.agent || (k == inputFrom && thread)
                let runEnd = k == j - 1 || lines[k + 1].agent != l.agent || (k + 1 == inputFrom && thread)
                let markerWidth = (ns.substring(with: l.marker) as NSString).size(withAttributes: [.font: Self.commentFont]).width
                let p = (base.mutableCopy() as! NSMutableParagraphStyle)
                let lineIndent = k >= inputFrom ? Self.inputTextIndent : indent + (l.option && thread ? Self.optionIndent : 0)
                p.firstLineHeadIndent = lineIndent - markerWidth
                p.headIndent = lineIndent
                // Room at the right for the confirmed tick; the agent's
                // bubble has none, its text keeps the same room as at the
                // left (0.4.132).
                p.tailIndent = l.agent && thread ? -(Self.bubbleGap + Self.bubblePad)
                    : -(Self.fieldMarkInset + Self.fieldMarkSize + 10)
                p.lineSpacing = Self.fieldLineSpacing
                // The agent's rows get more air above and below (17.11).
                let extra = l.agent ? Self.agentRowExtra : 0
                // A thread's frame sits a half gap further out (0.4.134): the
                // first and last bubble then keep the same room inside as the
                // ones between, the Reply line was 3 pt short below.
                let edge = thread ? Self.threadPad : 0
                p.paragraphSpacingBefore = k == i ? Self.fieldGapBefore + extra + edge
                    : (runStart ? Self.fieldPad + extra : (l.option && !lines[k - 1].option ? 6 : 0))
                p.paragraphSpacing = k == j - 1 ? Self.fieldGapAfter + edge
                    : (runEnd ? Self.fieldPad - Self.fieldLineSpacing + extra : (l.option ? 7 : 4))
                if k == inputFrom, k > i { p.paragraphSpacingBefore += Self.inputLineGap + Self.inputPad }
                if k == j - 1, inputFrom < j { p.paragraphSpacing += Self.inputPad }
                storage.addAttribute(.paragraphStyle, value: p, range: l.enclosing)
                storage.addAttributes([.font: Self.commentFont, .noteComment: block], range: l.enclosing)
                // The agent's words in the full text colour on their warm
                // bubble (0.4.127); only options of a question asked again fade.
                let stale = groups[k]?.stale ?? false
                if l.agent, stale {
                    storage.addAttribute(.foregroundColor, value: noteTextColor.withAlphaComponent(0.32), range: l.enclosing)
                }
                if l.option {
                    let selected = groups[k]?.chosen.map { $0.lowercased() == l.text.lowercased() } ?? false
                    // Answered (an option or own words): the others go quiet,
                    // still clickable to change the answer.
                    let quiet = !stale && (groups[k]?.answered ?? false) && !selected
                    if quiet {
                        storage.addAttribute(.foregroundColor, value: noteTextColor.withAlphaComponent(0.38), range: l.enclosing)
                    }
                    // Bits: 1 chosen, 2 recommended, 4 history (not clickable), 8 answered otherwise (dim).
                    storage.addAttribute(.noteOption, value: (selected ? 1 : 0) | (l.recommended && !stale && !quiet ? 2 : 0)
                                         | (stale ? 4 : 0) | (quiet ? 8 : 0), range: l.enclosing)
                }
                storage.addAttribute(.foregroundColor, value: NSColor.clear, range: l.marker)
                if l.prefix.location != NSNotFound {
                    storage.addAttributes([.foregroundColor: NSColor.clear, .font: NSFont.systemFont(ofSize: 0.5)], range: l.prefix)
                }
                if l.lead.length > 0 {
                    storage.addAttributes([.foregroundColor: NSColor.clear,
                                           .font: NSFont.systemFont(ofSize: 1)], range: l.lead)
                }
                if l.empty, !l.agent {
                    if j - i == 1 { storage.addAttribute(.noteCommentEmpty, value: "Comment", range: l.line) }
                    else if thread, k == j - 1, runStart {
                        storage.addAttribute(.noteCommentEmpty, value: hasOptions ? "Or write your own" : "Reply", range: l.line)
                    }
                }
            }
            i = j
        }
    }

    /// End of the invisible `> ` marker on the line holding `location`, if
    /// that line is a comment field.
    func commentMarkerRange(at location: Int) -> NSRange? {
        let ns = textView.string as NSString
        guard location <= ns.length else { return nil }
        let lineRange = ns.lineRange(for: NSRange(location: location, length: 0))
        let line = ns.substring(with: lineRange).trimmingCharacters(in: .newlines)
        guard NoteText.isComment(line), let gt = line.firstIndex(of: ">") else { return nil }
        var markerEnd = line.utf16.distance(from: line.startIndex, to: gt) + 1
        var after = line.index(after: gt)
        let agent = after < line.endIndex && line[after] == ">"
        if agent { markerEnd += 1; after = line.index(after: after) }
        if after < line.endIndex, line[after] == " " { markerEnd += 1; after = line.index(after: after) }
        // An option's `( ) ` / `(+) ` is part of the marker: the caret never edits it.
        if agent, line[after...].hasPrefix(NoteText.optionPrefix) || line[after...].hasPrefix(NoteText.recommendedPrefix) {
            markerEnd += NoteText.optionPrefix.utf16.count
        }
        return NSRange(location: lineRange.location, length: markerEnd)
    }

    // MARK: - Confirmed answers and threads (0.4.105)
    //
    // Return in a comment field confirms the person's answer: the note is
    // written to disk at once (and sent to the shared page, when the note is
    // shared), and their row shows a green tick for as long as that text
    // stays. A red cross when a write failed; Return again retries.
    //
    // `>> ` lines are the agent's. A field holding one draws as a thread:
    // one frame, a row per speaker turn (the agent's tinted), a small avatar
    // on each, and an empty `> ` line at the end to answer in.

    enum FieldMark { case saved, sending, failed }

    /// One speaker turn of a field: whole lines, the agent's or the person's.
    struct FieldRun {
        let range: NSRange
        let agent: Bool
        let body: String
        var mark: FieldMark?
        /// Lines the person adds under an answer already sent: the whole
        /// turn, which Return sends (agents read the turn as one answer).
        var turnBody: String?
        /// Sent with Return: read only, gray (05.12).
        var sent: Bool { !agent && (mark == .saved || mark == .sending) }
    }

    struct FieldInfo {
        let key: String
        let block: NSRange
        let run: FieldRun
        /// Which turn of the field (from its top).
        var index = 0
    }

    /// Answers whose confirmation is in flight or failed (a tick comes from
    /// the journal).
    private var fieldTrouble: [String: (mark: FieldMark, body: String)] = [:]

    /// A poll waiting for the person (0.4.161).
    static var pollOrange: NSColor { Palette.action }

    /// The agent's blue: its avatar and the tint of its rows.
    static var agentColor: NSColor { Palette.secondary(light: !darkNotes) }

    static let metaFont = NSFont.monospacedDigitSystemFont(ofSize: 11.5, weight: .regular)

    /// When the task was last touched, shown at its right end under the
    /// pointer (0.4.185; the dates line under every field went): "19:40"
    /// today, "24 Nov" before; a finished task with an estimate says what it took.
    func taskTimeLabel(_ key: String) -> String? {
        let updated: Date
        if let remote {
            guard let t = remote.taskTimes(key) else { return nil }
            updated = t.1
        } else {
            guard let noteID, let t = NoteJournal.shared.taskTimes(note: noteID, key: key) else { return nil }
            updated = t.updated
        }
        let russian = (textView.layoutManager as? NoteLayoutManager)?.russian ?? false
        if closedKeys.contains(key), let e = taskEstimate(key), e.elapsed() > 0 { return e.tookLabel(russian: russian) }
        let f = DateFormatter()
        f.locale = Locale(identifier: russian ? "ru_RU" : "en_GB")
        f.dateFormat = Calendar.current.isDateInToday(updated) ? "HH:mm" : "d MMM"
        return f.string(from: updated)
    }

    /// Tasks done, half done or not done, seen while styling their fields.
    private var closedKeys: Set<String> = []

    /// The agent's estimate of a task: this Mac's journal, or the owner's
    /// for a note of the other Mac.
    func taskEstimate(_ key: String) -> TaskEstimate? {
        if let remote { return remote.estimate(key) }
        guard let noteID else { return nil }
        return NoteJournal.shared.estimate(note: noteID, key: key)
    }

    /// An estimate came or changed: the bar shows or goes; the other Mac and
    /// the shared page get it.
    func estimatesChanged() {
        restyleLines()
        invalidateNoteDrawing()
        guard remote == nil else { return }
        onMetaChange?()
        if let noteID { NoteShare.shared.noteChanged(noteID: noteID) { [weak self] in self?.sharePayload } }
    }

    /// Room under the task in work for its bar and the words under it.
    static let estimateSpace: CGFloat = 30

    /// Extra padding above and below the agent's rows in a thread.
    static let agentRowExtra: CGFloat = 0
    /// The answer row as Claude's input box (0.4.244): its rule this far
    /// below the bubble above, the words this far inside it top and bottom
    /// (an easier row to hit), ❯ in this much room left of the words.
    static let inputLineGap: CGFloat = 8
    static let inputPad: CGFloat = 5
    /// The rule starts as far from the frame on the left as it ends on the
    /// right (0.4.247), ❯ at its start, the words right after it.
    static let inputTextIndent: CGFloat = bubbleGap + 22

    /// The row the person writes the answer in: the last turn, theirs. Sent
    /// or not it keeps this look (a tick once sent), so Return moves nothing;
    /// once the agent answers it becomes a blue bubble among the others.
    static func isInputRun(_ run: FieldRun, last: Bool) -> Bool {
        last && !run.agent && !run.sent
    }
    /// A bubble is this far from the frame and from the next bubble on
    /// every side, its text this far inside it (even room).
    static let bubbleGap: CGFloat = 6
    static let bubblePad: CGFloat = 10
    /// Extra room between a thread's frame and its first and last line: a
    /// bubble's text then sits as far from its top as from its bottom.
    static let threadPad: CGFloat = bubbleGap / 2
    /// Options sit inside the agent's bubble: a radio, then the text (0.4.127).
    static let optionIndent: CGFloat = 24
    /// Bubbles of a thread (0.4.127): the agent's warm, the person's sent
    /// answers gray (05.12, blue before): they are read, not edited.
    static func agentBubble(dark: Bool) -> NSColor { Palette.primary.withAlphaComponent(dark ? 0.22 : 0.15) }
    static func personBubble(dark: Bool) -> NSColor { Palette.neutral(0x8E8E93, alpha: dark ? 0.2 : 0.14) }

    static let fieldMarkSize: CGFloat = 18
    static let fieldMarkInset: CGFloat = 12
    static let avatarSize: CGFloat = 20
    /// Text in a thread starts after the avatar.
    static let avatarSpace: CGFloat = avatarSize + 10
    /// The person's initial for their avatar; nil (a silhouette is drawn)
    /// when the account name starts with no letter, like "7seas".
    static let personInitial: String? = {
        guard let first = NSFullUserName().trimmingCharacters(in: .whitespaces).first, first.isLetter else { return nil }
        return String(first).uppercased()
    }()

    /// Whole lines of the comment field holding `location`.
    func fieldBlock(at location: Int) -> NSRange? {
        let ns = textView.string as NSString
        guard location <= ns.length, commentMarkerRange(at: location) != nil else { return nil }
        func line(_ r: NSRange) -> String { ns.substring(with: r).trimmingCharacters(in: .newlines) }
        var start = ns.lineRange(for: NSRange(location: location, length: 0))
        while start.location > 0 {
            let prev = ns.lineRange(for: NSRange(location: start.location - 1, length: 0))
            guard NoteText.isComment(line(prev)) else { break }
            start = prev
        }
        var end = ns.lineRange(for: NSRange(location: location, length: 0))
        while NSMaxRange(end) < ns.length {
            let next = ns.lineRange(for: NSRange(location: NSMaxRange(end), length: 0))
            guard NoteText.isComment(line(next)) else { break }
            end = next
        }
        return NSRange(location: start.location, length: NSMaxRange(end) - start.location)
    }

    /// Which field the block is (the task above it) and its speaker turns.
    func fieldRuns(_ block: NSRange) -> (key: String, runs: [FieldRun]) {
        // The text as it is stored, not a copy: drawing asks this for every
        // field it draws (26.12, as in `NoteLayoutManager`).
        let ns: NSString = textView.textStorage?.mutableString ?? (textView.string as NSString)
        var ranges: [NSRange] = []
        ns.enumerateSubstrings(in: block, options: [.byLines, .substringNotRequired]) { _, _, enclosing, _ in
            ranges.append(enclosing)
        }
        let texts = ranges.map { ns.substring(with: $0).trimmingCharacters(in: .newlines) }
        let above = block.location > 0
            ? ns.substring(with: ns.lineRange(for: NSRange(location: block.location - 1, length: 0))).trimmingCharacters(in: .newlines)
            : nil
        let key = NoteText.fieldKey(above: above)
        func span(_ lines: Range<Int>) -> NSRange {
            NSRange(location: ranges[lines.lowerBound].location,
                    length: NSMaxRange(ranges[lines.upperBound - 1]) - ranges[lines.lowerBound].location)
        }
        var runs: [FieldRun] = []
        for r in NoteText.runs(texts) {
            var run = FieldRun(range: span(r.range), agent: r.agent, body: NoteText.fieldBody(Array(texts[r.range])))
            if !r.agent { run.mark = fieldMark(key: key, body: run.body) }
            // Lines written under an answer already sent: the sent part
            // stays a sent answer, the rest is the answer being written.
            // An empty line under a sent answer is the line being written.
            if !r.agent, r.range.count > 1 {
                let n = sentLines(key: key, lines: Array(texts[r.range]))
                if n > 0, n < r.range.count {
                    let cut = r.range.lowerBound + n
                    let head = NoteText.fieldBody(Array(texts[r.range.lowerBound..<cut]))
                    runs.append(FieldRun(range: span(r.range.lowerBound..<cut), agent: false, body: head,
                                         mark: fieldMark(key: key, body: head)))
                    run = FieldRun(range: span(cut..<r.range.upperBound), agent: false,
                                   body: NoteText.fieldBody(Array(texts[cut..<r.range.upperBound])),
                                   mark: run.sent ? nil : run.mark, turnBody: run.body)
                }
            }
            runs.append(run)
        }
        return (key, runs)
    }

    /// The field whose sent answer this edit would change, if any. Removing
    /// a whole task with its field is fine; so are new lines under an answer.
    func sentAnswerTouched(_ range: NSRange, replacement: String) -> NSRange? {
        let ns = textView.string as NSString
        let end = NSMaxRange(range)
        func char(_ i: Int) -> unichar? { i >= 0 && i < ns.length ? ns.character(at: i) : nil }
        let newline: unichar = 10
        var at = ns.lineRange(for: NSRange(location: min(range.location, ns.length), length: 0)).location
        var checked = -1
        while true {
            if at > checked, let block = fieldBlock(at: at) {
                checked = NSMaxRange(block) - 1
                let taskLine = block.location > 0 ? ns.lineRange(for: NSRange(location: block.location - 1, length: 0)).location : 0
                let wholeTask = range.location <= taskLine && end >= NSMaxRange(block)
                if !wholeTask {
                    for run in fieldRuns(block).runs where run.sent {
                        let ts = run.range.location
                        let te = NSMaxRange(run.range) - (char(NSMaxRange(run.range) - 1) == newline ? 1 : 0)
                        let touched: Bool
                        if range.length == 0 {
                            touched = range.location >= ts && range.location <= te
                                && !(range.location == te && replacement.hasPrefix("\n"))
                                && !(range.location == ts && replacement.hasSuffix("\n"))
                        } else if end == ts {
                            // Joining it to the line above.
                            touched = !((range.location == 0 || char(range.location - 1) == newline)
                                        && (replacement.isEmpty || replacement.hasSuffix("\n")))
                        } else if range.location == te {
                            // Joining the line below to it.
                            touched = !((end >= ns.length || char(end) == newline)
                                        && (replacement.isEmpty || replacement.hasPrefix("\n")))
                        } else {
                            touched = range.location < te && end > ts
                        }
                        if touched { return block }
                    }
                }
            }
            let next = NSMaxRange(ns.lineRange(for: NSRange(location: at, length: 0)))
            guard next > at, next <= end, next < ns.length else { break }
            at = next
        }
        return nil
    }

    private var writingUnderSent = false

    /// Typing aimed at a sent answer: it goes to the answer being written
    /// under it, a new line when there is none.
    private func writeUnderSentAnswer(_ s: String, block: NSRange) {
        guard !writingUnderSent else { return }
        writingUnderSent = true
        defer { writingUnderSent = false }
        func lineEnd(_ range: NSRange) -> Int {
            let ns = textView.string as NSString
            let line = ns.lineRange(for: NSRange(location: max(range.location, NSMaxRange(range) - 1), length: 0))
            return line.location + (ns.substring(with: line).trimmingCharacters(in: .newlines) as NSString).length
        }
        let at: Int
        if let last = fieldRuns(block).runs.last, !last.agent, !last.sent {
            at = lineEnd(last.range)
        } else {
            // The selection is not moved yet inside an edit: find the new line.
            focusAnswerLine(of: block)
            guard let grown = fieldBlock(at: block.location) else { return }
            at = lineEnd(grown)
        }
        textView.insertText(s, replacementRange: NSRange(location: at, length: 0))
        textView.setSelectedRange(NSRange(location: at + (s as NSString).length, length: 0))
        textView.scrollRangeToVisible(textView.selectedRange())
    }


    /// How many first lines of the person's turn `lines` were sent with
    /// Return already.
    func sentLines(key: String, lines: [String]) -> Int {
        for n in stride(from: lines.count, to: 0, by: -1) {
            let mark = fieldMark(key: key, body: NoteText.fieldBody(Array(lines[0..<n])))
            guard mark == .saved || mark == .sending else { continue }
            // Empty lines under it are not part of what was sent.
            var sent = n
            while sent > 1, NoteText.isEmptyComment(lines[sent - 1]) { sent -= 1 }
            return sent
        }
        return 0
    }

    /// The input box colour of the Claude terminal docked to this note.
    func dockedInputColor() -> NSColor? {
        guard let w = enclosingCanvasWindow, let canvas = w.controller else { return nil }
        return canvas.partners(of: w.id).lazy.compactMap { ($0.contentPane as? TerminalPane)?.claudeRuleColor }.first
    }

    /// The field and the speaker turn holding `location`.
    func field(at location: Int) -> FieldInfo? {
        guard let block = fieldBlock(at: location) else { return nil }
        let parts = fieldRuns(block)
        let ns = textView.string as NSString
        let line = ns.lineRange(for: NSRange(location: min(location, ns.length), length: 0)).location
        guard let i = parts.runs.firstIndex(where: { NSLocationInRange(line, $0.range) }) ?? parts.runs.indices.last else { return nil }
        return FieldInfo(key: parts.key, block: block, run: parts.runs[i], index: i)
    }

    func fieldMark(key: String, body: String) -> FieldMark? {
        guard !body.isEmpty else { return nil }
        if let t = fieldTrouble[key], t.body == body { return t.mark }
        if let remote { return remote.isConfirmed(key: key, answer: body) ? .saved : nil }
        guard let noteID, NoteJournal.shared.isConfirmed(note: noteID, key: key, answer: body) else { return nil }
        return .saved
    }

    /// The other Mac's answer marks changed: a pending tick that is
    /// confirmed there now is a plain tick (0.4.125).
    func remoteMarksChanged() {
        if let remote {
            fieldTrouble = fieldTrouble.filter { key, t in
                !(t.mark == .sending && remote.isConfirmed(key: key, answer: t.body))
            }
        }
        // An answer sent on the other Mac turns into its bubble here too.
        scheduleRestyle()
        invalidateNoteDrawing()
    }

    /// The other Mac did not take an answer in time (0.4.125).
    /// A sent answer changes its look in place: the view stays where it was.
    private func restyleKeepingView() {
        let clip = scroll.contentView
        let origin = clip.bounds.origin.y
        restyleLines()
        if let lm = textView.layoutManager, let tc = textView.textContainer { lm.ensureLayout(for: tc) }
        if abs(clip.bounds.origin.y - origin) > 0.5 { holdScroll(origin) }
    }


    func markFieldFailed(key: String, body: String) {
        guard fieldTrouble[key]?.body == body, fieldTrouble[key]?.mark == .sending else { return }
        fieldTrouble[key] = (.failed, body)
        restyleKeepingView()
        invalidateNoteDrawing()
    }

    /// A confirmation sent from the other Mac's mirror of this note.
    func confirmFromPeer(key: String, body: String) { confirm(key: key, body: body) }

    /// Return in the agent's rows: the caret goes to the answer line at the
    /// end of the field (made when missing).
    func focusAnswerLine(of block: NSRange) {
        let ns = textView.string as NSString
        let lastLine = ns.lineRange(for: NSRange(location: max(block.location, NSMaxRange(block) - 1), length: 0))
        let text = ns.substring(with: lastLine).trimmingCharacters(in: .newlines)
        let end = lastLine.location + (text as NSString).length
        if NoteText.isEmptyComment(text), !NoteText.isAgentComment(text) {
            focusField(at: end)
        } else {
            textView.insertText("\n" + NoteText.emptyField, replacementRange: NSRange(location: end, length: 0))
        }
    }

    /// Return in the person's answer: drop an empty last line, then write
    /// the note and the confirmation to disk, then the shared page if any.
    func confirmField(at location: Int) {
        guard var f = field(at: location), !f.run.agent, !f.run.body.isEmpty, noteID != nil || remote != nil else { return }
        let ns = textView.string as NSString
        let caretLine = ns.lineRange(for: NSRange(location: location, length: 0))
        if caretLine.location > f.run.range.location,
           NoteText.isEmptyComment(ns.substring(with: caretLine).trimmingCharacters(in: .newlines)) {
            // From the newline before it to the end of its text.
            let content = caretLine.length - (ns.substring(with: caretLine).hasSuffix("\n") ? 1 : 0)
            let gone = NSRange(location: caretLine.location - 1, length: content + 1)
            textView.insertText("", replacementRange: gone)
            f = field(at: gone.location) ?? f
        }
        confirm(key: f.key, body: f.run.turnBody ?? f.run.body)
    }

    /// Writes the note and the confirmation of `body` (an answer in the field
    /// `key`) to disk, then the shared page if any; the row shows the result.
    private func confirm(key: String, body: String, push: Bool = true) {
        if let remote {
            // The other Mac owns the note: it writes the confirmation, its
            // reply turns the pending mark into the tick (0.4.125).
            fieldTrouble[key] = (remote.confirm(key: key, body: body) ? .sending : .failed, body)
            restyleKeepingView()
            invalidateNoteDrawing()
            return
        }
        guard let noteID else { return }
        do {
            try NoteJournal.shared.confirm(note: noteID, key: key, body: body, text: textView.string)
        } catch {
            fieldTrouble[key] = (.failed, body)
            restyleKeepingView()
            Log.error("note", "note \(noteID.prefix(8)) answer not saved: \(error.localizedDescription)")
            Toast.shared.show(L("Couldn't save the answer: %@", "\(error.localizedDescription)"), kind: .error, duration: 5)
            invalidateNoteDrawing()
            return
        }
        fieldTrouble[key] = nil
        restyleKeepingView()
        Log.info("note", "note \(noteID.prefix(8)) answer confirmed (\(body.count) chars)")
        onMetaChange?()
        if push, NoteShare.shared.isShared(noteID) { pushAnswer(key: key, body: body) }
        invalidateNoteDrawing()
    }

    /// The confirmed answer onto the shared page at once. The toast asked for
    /// Return to try again, which did nothing on the board: a button now.
    private func pushAnswer(key: String, body: String) {
        guard let noteID else { return }
        fieldTrouble[key] = (.sending, body)
        let payload = sharePayload
        Task { @MainActor [weak self] in
            do {
                try await NoteShare.shared.pushNow(noteID: noteID, payload)
                if self?.fieldTrouble[key]?.body == body { self?.fieldTrouble[key] = nil }
            } catch {
                if self?.fieldTrouble[key]?.body == body { self?.fieldTrouble[key] = (.failed, body) }
                Log.warn("share", "note \(noteID.prefix(8)) answer not on the page: \(error.localizedDescription)")
                Toast.shared.show(L("Shared page not updated", error.localizedDescription), kind: .error, duration: 8,
                                  button: ToastButton(title: L("Try Again")) { [weak self] in self?.pushAnswer(key: key, body: body) })
            }
            self?.invalidateNoteDrawing()
        }
    }

    /// Picks an answer option: its text becomes the person's answer right
    /// after the options (replacing an earlier pick or draft there), and is
    /// confirmed at once (0.4.116).
    func chooseOption(at location: Int) {
        let ns = textView.string as NSString
        guard location < ns.length else { return }
        let line = ns.lineRange(for: NSRange(location: location, length: 0))
        let lineText = ns.substring(with: line).trimmingCharacters(in: .newlines)
        guard NoteText.isOptionLine(lineText), let block = fieldBlock(at: location) else { return }
        // Options of a question asked again later are history.
        if let state = textView.textStorage?.attribute(.noteOption, at: line.location, effectiveRange: nil) as? Int,
           state & 4 != 0 { return }
        let option = NoteText.optionText(lineText)
        var personStart: Int?, personEnd = 0
        var k = NSMaxRange(line)
        while k < NSMaxRange(block) {
            let l = ns.lineRange(for: NSRange(location: k, length: 0))
            let t = ns.substring(with: l).trimmingCharacters(in: .newlines)
            if NoteText.isAgentComment(t) {
                if personStart != nil { break }
            } else {
                if personStart == nil { personStart = l.location }
                personEnd = l.location + (t as NSString).length
            }
            k = NSMaxRange(l)
        }
        if let start = personStart {
            replaceKeepingView(NSRange(location: start, length: personEnd - start), with: NoteText.emptyField + option)
        } else {
            let last = ns.lineRange(for: NSRange(location: max(block.location, NSMaxRange(block) - 1), length: 0))
            let end = last.location + (ns.substring(with: last).trimmingCharacters(in: .newlines) as NSString).length
            replaceKeepingView(NSRange(location: end, length: 0), with: "\n" + NoteText.emptyField + option)
        }
        guard let newBlock = fieldBlock(at: location) else { return }
        let key = fieldRuns(newBlock).key
        confirm(key: key, body: option)
        Log.info("note", "note \(noteID?.prefix(8) ?? "-") option picked")
    }

    /// The person picked option `number` of a poll from the question cards
    /// (0.4.196): exactly a click on that option in the note, so a copy of
    /// another Mac's note sends it to its owner like any click. False when
    /// the task or the option is gone.
    @discardableResult
    func chooseForPerson(task: String, number: Int, occurrence: Int = 0) -> Bool {
        let text = textView.string
        guard number >= 1, let t = Self.task(task, occurrence, in: text) else { return false }
        let ls = NoteMerge.lines(text)
        var offsets: [Int] = []
        var o = 0
        for l in ls { offsets.append(o); o += (l as NSString).length + 1 }
        var j = t.line + 1
        while j < ls.count, NoteText.isComment(ls[j]) { j += 1 }
        // The last group of options in the field: the ones the agent asks now.
        var group: [Int] = []
        for k in (t.line + 1)..<j {
            if NoteText.isOptionLine(ls[k]) {
                if let last = group.last, last != k - 1 { group = [] }
                group.append(k)
            }
        }
        guard number <= group.count else { return false }
        let line = group[number - 1]
        chooseOption(at: offsets[line] + (ls[line] as NSString).length - 1)
        return true
    }

    /// The person answered a poll in chat, and the agent marks it for them
    /// ("let agents press the option for me"): the option
    /// becomes their answer right under the options, confirmed, as a click
    /// makes it, so the options go quiet and the poll folds. Their own lines
    /// stay. Nil when done, else why not.
    func pickForPerson(task: String, option query: String) -> String? {
        let text = textView.string
        guard let t = NoteText.tasks(in: text).first(where: { $0.text == task }) else { return "task not found" }
        guard !t.options.isEmpty else { return "this task has no poll" }
        let q = query.trimmingCharacters(in: .whitespaces).lowercased()
        let options = t.options
        let pick = options.first { $0.lowercased() == q }
            ?? Int(q).flatMap { $0 >= 1 && $0 <= options.count ? options[$0 - 1] : nil }
            ?? options.first { $0.lowercased().hasPrefix(q + ":") || $0.lowercased().hasPrefix(q + " ") }
            ?? options.first { !q.isEmpty && $0.lowercased().contains(q) }
        guard let option = pick else { return "no such option; the poll offers: " + options.joined(separator: " | ") }
        let ls = NoteMerge.lines(text)
        var offsets: [Int] = []
        var o = 0
        for l in ls { offsets.append(o); o += (l as NSString).length + 1 }
        var j = t.line + 1
        while j < ls.count, NoteText.isComment(ls[j]) { j += 1 }
        guard let last = ((t.line + 1)..<j).last(where: { NoteText.isOptionLine(ls[$0]) }) else { return "this task has no poll" }
        if last + 1 < j, !NoteText.isAgentComment(ls[last + 1]), NoteText.fieldBody([ls[last + 1]]) == option { return nil }
        let end = offsets[last] + (ls[last] as NSString).length
        // As an agent's write, not as typing: typing into a folded Done goes
        // to the line above the sections (0.4.170, the answers landed there).
        applyExternalText((text as NSString).replacingCharacters(in: NSRange(location: end, length: 0),
                                                                 with: "\n" + NoteText.emptyField + option))
        if let block = fieldBlock(at: offsets[last]) { confirm(key: fieldRuns(block).key, body: option) }
        Log.info("note", "note \(noteID?.prefix(8) ?? "-") option picked for the person")
        return nil
    }

    /// The person's own words for a task, sent from Telegram (0.4.179): a
    /// confirmed answer row in its field, after the agent's last row, as if
    /// they typed it there and pressed Return. Nil when done, else why not.
    func answerForPerson(task: String, text answer: String) -> String? {
        let body = answer.replacingOccurrences(of: "\n", with: " ").trimmingCharacters(in: .whitespaces)
        guard !body.isEmpty else { return "empty answer" }
        let text = textView.string
        guard let t = NoteText.tasks(in: text).first(where: { $0.text == task }) else { return "task not found" }
        let ls = NoteMerge.lines(text)
        var offsets: [Int] = []
        var o = 0
        for l in ls { offsets.append(o); o += (l as NSString).length + 1 }
        var j = t.line + 1
        while j < ls.count, NoteText.isComment(ls[j]) { j += 1 }
        let last = j - 1
        let edited: String
        if last > t.line, !NoteText.isAgentComment(ls[last]), NoteText.fieldBody([ls[last]]).isEmpty {
            // The empty answer line under the agent's row takes the words.
            edited = (text as NSString).replacingCharacters(in: NSRange(location: offsets[last], length: (ls[last] as NSString).length),
                                                            with: NoteText.emptyField + body)
        } else {
            let end = offsets[last] + (ls[last] as NSString).length
            edited = (text as NSString).replacingCharacters(in: NSRange(location: end, length: 0), with: "\n" + NoteText.emptyField + body)
        }
        applyExternalText(edited)
        if last > t.line, let block = fieldBlock(at: offsets[last]) { confirm(key: fieldRuns(block).key, body: body) }
        Log.info("note", "note \(noteID?.prefix(8) ?? "-") answered for the person from Telegram")
        return nil
    }

    /// The person's answer from the board's reply line: written into the
    /// task's field as typing (so a copy of the other Mac's note passes it to
    /// its owner) and confirmed, as Return in the field does. Nil when done,
    /// else why not.
    func replyForPerson(task: String, text answer: String, guest: Bool = false, occurrence: Int = 0) -> String? {
        // Every line of the answer is a line of the task's field, as Shift+Return makes them in the text.
        let lines = answer.components(separatedBy: .newlines).map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
        let body = lines.joined(separator: "\n" + NoteText.emptyField)
        guard !body.isEmpty else { return "empty answer" }
        let text = textView.string
        guard let t = Self.task(task, occurrence, in: text) else { return "task not found" }
        let ls = NoteMerge.lines(text)
        var offsets: [Int] = []
        var o = 0
        for l in ls { offsets.append(o); o += (l as NSString).length + 1 }
        var j = t.line + 1
        while j < ls.count, NoteText.isComment(ls[j]) { j += 1 }
        let last = j - 1
        let at: Int
        if last > t.line, !NoteText.isAgentComment(ls[last]), NoteText.fieldBody([ls[last]]).isEmpty {
            replaceKeepingView(NSRange(location: offsets[last], length: (ls[last] as NSString).length), with: NoteText.emptyField + body)
            at = offsets[last]
        } else {
            let end = offsets[last] + (ls[last] as NSString).length
            replaceKeepingView(NSRange(location: end, length: 0), with: "\n" + NoteText.emptyField + body)
            at = end + 1
        }
        guard textView.string != text else { return "the note refused the edit" }
        if guest {
            markGuestSent(task: task)
            return nil
        }
        if let block = fieldBlock(at: at) { let f = fieldRuns(block); confirm(key: f.key, body: f.runs.last.map { $0.turnBody ?? $0.body } ?? body) }
        Log.info("note", "note \(noteID?.prefix(8) ?? "-") answered from the board")
        return nil
    }

    /// The task of that text, the first or the nth of that text (a board card, 26.12).
    static func task(_ text: String, _ occurrence: Int, in note: String) -> NoteText.Task? {
        let named = NoteText.tasks(in: note).filter { $0.text == text }
        return named.indices.contains(occurrence) ? named[occurrence] : named.first
    }

    /// A guest's line came into the field of `task` (the share page, a
    /// canvas by link): it shows sent, as the page sent it whole, but only
    /// when what the person wrote above it was sent already. A guest never
    /// sends the person's draft, and agents never read a guest's line as
    /// the person's answer (26.12).
    func markGuestSent(task: String) {
        guard let t = NoteText.tasks(in: textView.string).first(where: { $0.text == task }) else { return }
        let key = "task:" + task
        let body: String?
        if let remote { body = t.guestSent { remote.isConfirmed(key: key, answer: $0) } }
        else if let noteID { body = t.guestSent { NoteJournal.shared.isConfirmed(note: noteID, key: key, answer: $0) } }
        else { body = nil }
        if let body { confirm(key: key, body: body, push: false) }
    }

    /// A click edit (an option picked) that leaves the view and the caret
    /// where they were (0.4.133). `insertText` moved the caret to the answer
    /// and scrolled to it, and a caret left elsewhere in a long note sent the
    /// view hundreds of points away on each pick.
    func replaceKeepingView(_ range: NSRange, with string: String) {
        let clip = scroll.contentView
        let origin = clip.bounds.origin.y
        let sel = textView.selectedRange()
        let delta = (string as NSString).length - range.length
        func carried(_ i: Int) -> Int { i >= NSMaxRange(range) ? i + delta : (i > range.location ? range.location : i) }
        trustedEdit = true
        defer { trustedEdit = false }
        guard textView.shouldChangeText(in: range, replacementString: string) else { return }
        textView.textStorage?.replaceCharacters(in: range, with: string)
        textView.didChangeText()
        let start = carried(sel.location), end = carried(NSMaxRange(sel))
        adjustingSelection = true
        textView.setSelectedRange(NSRange(location: start, length: max(0, end - start)))
        adjustingSelection = false
        lastCaret = start
        func hold() {
            guard abs(clip.bounds.origin.y - origin) > 0.5 else { return }
            holdScroll(origin)
        }
        hold()
        DispatchQueue.main.async { [weak self] in
            guard self != nil else { return }
            hold()
        }
    }

    // MARK: Only Return sends an answer (05.12)
    //
    // Leaving an answer, clicking another window or a pause sent it too
    // (0.4.106): a half-written answer went to Claude. Now only Return
    // does; leaving a field of the other Mac's note still passes what was
    // typed to its owner, as a draft.

    private var caretField: String?
    private var windowKeyObserver: NSObjectProtocol?

    /// The caret moved out of a field: the other Mac's note gets the draft.
    private func trackCaretField() {
        guard !applyingExternal else { return }
        let sel = textView.selectedRange()
        let now = sel.length == 0 ? field(at: sel.location).map(\.key) : nil
        guard now != caretField else { return }
        let left = caretField != nil
        caretField = now
        if left { remote?.flush() }
    }

    func textDidEndEditing(_ notification: Notification) {
        dropLeftEmptyTask(caret: nil)
        // The other Mac's note: what was typed goes on leaving it (22.11).
        remote?.flush()
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if let windowKeyObserver { NotificationCenter.default.removeObserver(windowKeyObserver) }
        windowKeyObserver = nil
        guard let window else { return }
        // Another app or window in front: the other Mac's note gets the draft.
        windowKeyObserver = NotificationCenter.default.addObserver(
            forName: NSWindow.didResignKeyNotification, object: window, queue: .main) { [weak self] _ in
                self?.dropLeftEmptyTask(caret: nil)
                self?.remote?.flush()
            }
    }

    /// The empty task the caret is in, by where its line starts.
    private var emptyTaskAt: Int?

    /// A task with nothing in it goes once the person leaves it (29.11: a
    /// `[ ] ` made by Enter and then abandoned stayed in the note). Only a
    /// task whose line and field are both empty; `caret` nil = the note
    /// itself was left.
    func dropLeftEmptyTask(caret: Int?) {
        guard let at = emptyTaskAt else { return }
        let ns = textView.string as NSString
        guard at < ns.length else { emptyTaskAt = nil; return }
        let line = ns.paragraphRange(for: NSRange(location: at, length: 0))
        if let caret, ns.paragraphRange(for: NSRange(location: min(caret, ns.length), length: 0)).location == line.location {
            return
        }
        emptyTaskAt = nil
        guard Self.isEmptyTaskLine(ns.substring(with: line)) else { return }
        var end = NSMaxRange(line)
        while end < ns.length {
            let next = ns.paragraphRange(for: NSRange(location: end, length: 0))
            let text = ns.substring(with: next).trimmingCharacters(in: .whitespacesAndNewlines)
            guard NoteText.isComment(text) else { break }
            guard text == ">" else { return }   // someone wrote in its field: it stays
            end = NSMaxRange(next)
        }
        let range = NSRange(location: line.location, length: end - line.location)
        guard textView.shouldChangeText(in: range, replacementString: "") else { return }
        let sel = textView.selectedRange()
        textView.textStorage?.replaceCharacters(in: range, with: "")
        textView.didChangeText()
        if sel.location >= NSMaxRange(range) {
            adjustingSelection = true
            textView.setSelectedRange(NSRange(location: sel.location - range.length, length: sel.length))
            adjustingSelection = false
        }
    }

    /// Return on a task with nothing in it: its box and its empty field go,
    /// the line stays, plain, with the caret on it. False when there is no
    /// empty field under it or the edit is refused.
    func eraseEmptyTask(line: NSRange) -> Bool {
        let ns = textView.string as NSString
        guard Self.isEmptyTaskLine(ns.substring(with: line)) else { return false }
        var fieldsEnd = NSMaxRange(line)
        while fieldsEnd < ns.length {
            let next = ns.paragraphRange(for: NSRange(location: fieldsEnd, length: 0))
            guard ns.substring(with: next).trimmingCharacters(in: .whitespacesAndNewlines) == ">" else { break }
            fieldsEnd = NSMaxRange(next)
        }
        guard fieldsEnd > NSMaxRange(line) else { return false }
        let range = NSRange(location: line.location, length: fieldsEnd - line.location)
        let keep = ns.character(at: fieldsEnd - 1) == 10 ? "\n" : ""
        guard textView.shouldChangeText(in: range, replacementString: keep) else { return false }
        textView.textStorage?.replaceCharacters(in: range, with: keep)
        textView.didChangeText()
        emptyTaskAt = nil
        textView.setSelectedRange(NSRange(location: line.location, length: 0))
        return true
    }

    static func isEmptyTaskLine(_ line: String) -> Bool {
        line.trimmingCharacters(in: .whitespacesAndNewlines) == "[ ]"
    }

    /// Remembers the empty task the caret now stands in, if any.
    private func trackEmptyTask() {
        let ns = textView.string as NSString
        let caret = textView.selectedRange().location
        guard textView.selectedRange().length == 0, caret <= ns.length else { emptyTaskAt = nil; return }
        let line = ns.paragraphRange(for: NSRange(location: min(caret, ns.length), length: 0))
        emptyTaskAt = Self.isEmptyTaskLine(ns.substring(with: line)) ? line.location : nil
    }

    private var lastCaret = 0
    private var adjustingSelection = false

    /// The caret never lands inside the invisible marker: typing there would
    /// break the field. Moving left out of a field goes to the line above.
    func textViewDidChangeSelection(_ notification: Notification) {
        guard !adjustingSelection else { return }
        let sel = textView.selectedRange()
        defer {
            dropLeftEmptyTask(caret: textView.selectedRange().location)
            trackEmptyTask()
            lastCaret = textView.selectedRange().location
            trackCaretField()
            caretMovedForReveal()
        }
        if sel.length == 0, let target = archiveCaretTarget(for: sel.location) {
            adjustingSelection = true
            textView.setSelectedRange(NSRange(location: target, length: 0))
            adjustingSelection = false
            return
        }
        guard sel.length == 0, let marker = commentMarkerRange(at: sel.location),
              sel.location < NSMaxRange(marker) else { return }
        adjustingSelection = true
        if lastCaret == NSMaxRange(marker), marker.location > 0 {
            textView.setSelectedRange(NSRange(location: marker.location - 1, length: 0))
        } else {
            textView.setSelectedRange(NSRange(location: NSMaxRange(marker), length: 0))
        }
        adjustingSelection = false
    }

    /// Caret position at the end of the next (or previous) comment field.
    func adjacentField(from location: Int, forward: Bool) -> Int? {
        let ns = textView.string as NSString
        let current = ns.lineRange(for: NSRange(location: min(location, ns.length), length: 0))
        var blocks: [NSRange] = []
        ns.enumerateSubstrings(in: NSRange(location: 0, length: ns.length), options: [.byLines, .substringNotRequired]) { _, line, _, _ in
            guard NoteText.isComment(ns.substring(with: line)) else { return }
            if let last = blocks.last, NSMaxRange(last) + 1 == line.location {
                blocks[blocks.count - 1] = NSUnionRange(last, line)
            } else {
                blocks.append(line)
            }
        }
        let target = forward
            ? blocks.first { $0.location > current.location }
            : blocks.last { NSMaxRange($0) < current.location }
        return target.map { NSMaxRange($0) }
    }

    private static let checkboxFont = NSFont.monospacedSystemFont(ofSize: 15, weight: .regular)
    private static let checkboxRegex = try? NSRegularExpression(pattern: "^[ \\t]*(\\[[ xX~!>]\\])(?= )",
                                                               options: [.anchorsMatchLines])

    /// Deletes the task whose circle is at `index`, with its comment field,
    /// as one undoable edit; the text before goes to the note's journal.
    @discardableResult
    func deleteTask(at index: Int) -> Bool {
        guard let storage = textView.textStorage, index < storage.length,
              storage.attribute(.noteCheckbox, at: index, effectiveRange: nil) != nil else { return false }
        return deleteTaskLine(at: index)
    }

    /// Deletes the task on the line at `index` with its field. A task in a
    /// folded section (Later, Done) has no circle in the text, but the board
    /// shows it and can close it too.
    private func deleteTaskLine(at index: Int) -> Bool {
        guard let storage = textView.textStorage, index < storage.length else { return false }
        let ns = textView.string as NSString
        let task = ns.paragraphRange(for: NSRange(location: index, length: 0))
        var end = NSMaxRange(task)
        while end < ns.length {
            let next = ns.paragraphRange(for: NSRange(location: end, length: 0))
            guard NoteText.isComment(ns.substring(with: next).trimmingCharacters(in: .newlines)) else { break }
            end = NSMaxRange(next)
        }
        var range = NSRange(location: task.location, length: end - task.location)
        // The last task has no newline after it: take the one before it.
        if end == ns.length, range.location > 0, !ns.substring(with: range).hasSuffix("\n") {
            range = NSRange(location: range.location - 1, length: range.length + 1)
        }
        if let noteID { NoteJournal.shared.snapshot(noteID, textView.string, source: "before:delete-task") }
        (textView.layoutManager as? NoteLayoutManager)?.hoveredCheckbox = nil
        let clip = scroll.contentView
        let origin = clip.bounds.origin
        guard textView.shouldChangeText(in: range, replacementString: "") else { return false }
        storage.replaceCharacters(in: range, with: "")
        textView.didChangeText()
        noteUndoManager.setActionName(L("Delete Task"))
        textView.setSelectedRange(NSRange(location: min(range.location, (textView.string as NSString).length), length: 0))
        holdScroll(origin.y)
        // ⌘Z right after brings the task back, ⌘⇧Z deletes it again (29.11):
        // the keys go to the note only while its text has the focus, and a
        // click on the cross did not give it.
        if let window = textView.window, window.firstResponder !== textView { window.makeFirstResponder(textView) }
        return true
    }

    /// The cross on the board: the task goes with its conversation, as a
    /// click on its circle in a plain note. The keyboard stays with the
    /// board: in the text under it typing would not be seen. `archived`
    /// tells a done task on the Done tab from a live one with the same words.
    func closeTaskForPerson(_ task: String, archived: Bool = false, occurrence: Int? = nil) -> Bool {
        let text = textView.string
        let named = NoteText.tasks(in: text).filter { $0.text == task }
        let picked = occurrence.flatMap { named.indices.contains($0) ? named[$0] : nil }
        guard let t = picked ?? named.first(where: { $0.archived == archived }) ?? named.first else { return false }
        let start = NoteMerge.lines(text).prefix(t.line).reduce(0) { $0 + ($1 as NSString).length + 1 }
        let ls = NoteMerge.lines(text)
        var end = t.line + 1
        while end < ls.count, NoteText.isComment(ls[end]) { end += 1 }
        guard deleteTaskLine(at: start) else { return false }
        closedTask = (Array(ls[t.line..<end]), t.section, t.fold)
        closedTaskAt = Date()
        refreshBoard(now: true)
        Log.info("note", "note \(noteID?.prefix(8) ?? "-") a task closed on the board")
        return true
    }

    /// The task last closed on the board, with its conversation and where it stood.
    private var closedTask: (lines: [String], section: String?, fold: String?)?
    private(set) var closedTaskAt = Date.distantPast

    /// Brings back the task closed on the board: its own place while the note
    /// is as it was, else the end of its section (a section left empty goes
    /// seconds later, and an agent may have written since).
    func undoCloseTask() -> Bool {
        guard let task = closedTask else { return false }
        closedTask = nil
        let before = textView.string
        board?.glideNext = true
        defer { board?.glideNext = false }
        if noteUndoManager.canUndo, noteUndoManager.undoActionName == L("Delete Task") {
            noteUndoManager.undo()
        } else {
            var ls = NoteMerge.lines(before)
            if let fold = task.fold { NoteText.insertIntoFold(task.lines, fold: fold, lines: &ls) }
            else { NoteText.insertItem(task.lines, section: task.section, lines: &ls) }
            let after = ls.joined(separator: "\n")
            let r = Self.changedRange(before, after)
            replaceKeepingView(r.old, with: r.new)
        }
        refreshBoard(now: true)
        return textView.string != before
    }

    private static let linkDetector = try? NSDataDetector(types: NSTextCheckingResult.CheckingType.link.rawValue)

    func textView(_ textView: NSTextView, clickedOnLink link: Any, at charIndex: Int) -> Bool {
        let url = (link as? URL) ?? (link as? String).flatMap(URL.init(string:))
        guard let url else { return false }
        NSWorkspace.shared.open(url)
        return true
    }

    func textDidChange(_ notification: Notification) {
        if !applyingExternal { personTypedAt = Date() }
        // Plain typing inside a line keeps its neighbours' style and the
        // whole note is styled once typing pauses (0.4.206: a
        // 78 K note took 128 ms a key, all of it in restyleLines).
        if pendingPlainEdit {
            pendingPlainEdit = false
            scheduleRestyle()
        } else {
            restyleWork?.cancel()
            restyleWork = nil
            restyleLines()
        }
        onTextChange?(textView.string)
        onSizeChange?(textView.string.utf8.count)
    }

    // MARK: - Card color

    func applyColor(_ id: String?) {
        colorId = Theme.noteColor(id).id
        layer?.backgroundColor = Theme.noteColor(colorId).background.cgColor
        applyTypography()
        if boardShown { board?.rebuild() }
    }

    @objc private func appearanceChanged() {
        applyColor(colorId)
        onColorChange?()
        refreshBoard(now: true)
        board?.rebuild()
    }

    @objc func toggleDarkNotes(_ sender: Any?) {
        NotePane.darkNotes.toggle()
    }

    /// Right click ("пользуюсь от силы Lock Window"): only the
    /// editing basics and Lock Window. Color, Dark Notes and sharing live in
    /// View > Note Settings (`settingsItems`), the system extras are gone.
    func textView(_ view: NSTextView, menu: NSMenu, for event: NSEvent,
                  at charIndex: Int) -> NSMenu? {
        let short = NSMenu()
        short.delegate = AutoFillStripper.shared
        short.addItem(withTitle: L("Cut"), action: #selector(NSText.cut(_:)), keyEquivalent: "")
        short.addItem(withTitle: L("Copy"), action: #selector(NSText.copy(_:)), keyEquivalent: "")
        short.addItem(withTitle: L("Paste"), action: #selector(NSText.paste(_:)), keyEquivalent: "")
        short.addItem(.separator())
        short.addItem(lockWindowMenuItem())
        return short
    }

    /// View > Note Settings for this note: its color, Dark Notes for every
    /// note, and sharing (0.4.198, moved out of the right-click menu).
    func settingsItems() -> [NSMenuItem] {
        var items: [NSMenuItem] = []
        let colorItem = NSMenuItem(title: L("Note Color"), action: nil, keyEquivalent: "")
        let sub = NSMenu()
        sub.autoenablesItems = false
        for c in Theme.noteColors {
            let item = NSMenuItem(title: L(c.name), action: #selector(colorAction(_:)),
                                  keyEquivalent: "")
            item.target = self
            item.representedObject = c.id
            item.state = c.id == colorId ? .on : .off
            let swatch = NSImage(size: NSSize(width: 14, height: 14), flipped: false) { rect in
                c.swatch.setFill()
                NSBezierPath(ovalIn: rect.insetBy(dx: 1.5, dy: 1.5)).fill()
                return true
            }
            item.image = swatch
            sub.addItem(item)
        }
        colorItem.submenu = sub
        items.append(colorItem)
        let dark = NSMenuItem(title: L("Dark Notes"), action: #selector(toggleDarkNotes(_:)), keyEquivalent: "")
        dark.target = self
        dark.state = NotePane.darkNotes ? .on : .off
        items.append(dark)
        if let link = remote?.shareURL {
            items.append(.separator())
            let copy = NSMenuItem(title: L("Copy Share Link"), action: #selector(copyMirrorShareLink(_:)), keyEquivalent: "")
            copy.target = self
            copy.representedObject = link
            items.append(copy)
        } else if remote != nil {
            items.append(.separator())
            let share = NSMenuItem(title: L("Share Note"), action: #selector(shareNote(_:)), keyEquivalent: "")
            share.target = self
            share.image = Lucide.image("share", size: 16)
            items.append(share)
        }
        if let noteID {
            items.append(.separator())
            if NoteShare.shared.isAvailable, NoteShare.shared.isShared(noteID) {
                let copy = NSMenuItem(title: L("Copy Share Link"), action: #selector(copyShareLink(_:)), keyEquivalent: "")
                copy.target = self
                items.append(copy)
                let stop = NSMenuItem(title: L("Stop Sharing"), action: #selector(stopSharing(_:)), keyEquivalent: "")
                stop.target = self
                items.append(stop)
            } else {
                let share = NSMenuItem(title: L("Share Note"), action: #selector(shareNote(_:)), keyEquivalent: "")
                share.target = self
                share.image = Lucide.image("share", size: 16)
                items.append(share)
            }
        }
        return items
    }

    // MARK: - Sharing (0.4.97)

    @objc func shareNote(_ sender: Any?) {
        guard let noteID else {
            // A note of the other Mac (its menu had no Share Note):
            // that Mac shares it with its key, the link comes back here (0.4.191).
            guard let remote else { return }
            if remote.requestShare() {
                Toast.shared.show(L("Sharing on the other Mac…"), kind: .progress, duration: 2.5)
            } else {
                Toast.shared.show(L("The other Mac is not connected"), kind: .error, duration: 2.5)
            }
            return
        }
        // Sharing is Qeepl Pro (05.12).
        guard Licensing.pro else {
            (NSApp.delegate as? AppDelegate)?.canvas?.showSettings(.pro)
            return
        }
        // Not set up on this Mac: connect the person's own Cloudflare first
        // (0.4.154), on the Note Sharing page of Settings (0.4.333).
        guard NoteShare.shared.isAvailable else {
            (NSApp.delegate as? AppDelegate)?.canvas?.showSettings(.sharing) { [weak self] ok in
                if ok { self?.shareNote(nil) }
            }
            return
        }
        guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            Toast.shared.show(L("Nothing to share yet"), kind: .info, duration: 2.5)
            return
        }
        let payload = sharePayload
        Toast.shared.show(L("Sharing…"), kind: .progress, duration: 1.5)
        Task { @MainActor in
            do {
                let url = try await NoteShare.shared.share(noteID: noteID, payload)
                CopyTarget.putShared(url)
            } catch {
                Log.error("share", "note \(noteID.prefix(8)) share failed: \(error.localizedDescription)")
                Toast.shared.show(L("Couldn't share: %@", "\(error.localizedDescription)"), kind: .error, duration: 4)
            }
        }
    }

    /// The other Mac asked to share this note from its copy: shared here; the
    /// link goes back with the note's state (`onMetaChange` → `ownChanged`).
    func shareForPeer() {
        guard let noteID, NoteShare.shared.isAvailable,
              !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            Log.error("share", "the other Mac asked to share a note this Mac cannot share")
            return
        }
        if NoteShare.shared.isShared(noteID) { onMetaChange?(); return }
        let payload = sharePayload
        Task { @MainActor in
            do {
                _ = try await NoteShare.shared.share(noteID: noteID, payload)
                onMetaChange?()
            } catch {
                Log.error("share", "note \(noteID.prefix(8)) share for the other Mac failed: \(error.localizedDescription)")
            }
        }
    }

    /// The other Mac shared this note: its link is copied here (0.4.125).
    @objc func copyMirrorShareLink(_ sender: NSMenuItem) {
        guard let link = sender.representedObject as? String, let url = URL(string: link) else { return }
        CopyTarget.putShared(url)
    }

    @objc func copyShareLink(_ sender: Any?) {
        guard let noteID, let url = NoteShare.shared.url(for: noteID) else { return }
        CopyTarget.putShared(url)
    }

    @objc func stopSharing(_ sender: Any?) {
        guard let noteID else { return }
        Task { @MainActor in
            do {
                try await NoteShare.shared.unshare(noteID: noteID)
                Toast.shared.show(L("Sharing stopped"), kind: .info, duration: 3)
            } catch {
                Log.error("share", "note \(noteID.prefix(8)) unshare failed: \(error.localizedDescription)")
                Toast.shared.show(L("Couldn't stop sharing: %@", "\(error.localizedDescription)"), kind: .error, duration: 4)
            }
        }
    }

    @objc private func colorAction(_ sender: NSMenuItem) {
        guard let id = sender.representedObject as? String else { return }
        applyColor(id)
        onColorChange?()
    }

    // MARK: - Lists (bullets, numbers, checkboxes)

    /// "- " or "* " at the start of a line turns into a bullet, like every
    /// notes app. The replacement goes through insertText, so undo works.
    func textView(_ textView: NSTextView,
                  shouldChangeTextIn affectedRange: NSRange,
                  replacementString: String?) -> Bool {
        // The agent's lines are its words (0.4.160): typing in them goes to
        // the answer line under them, nothing else changes them.
        if !applyingExternal, !trustedEdit,
           !NoteText.editKeepsAgentLines(textView.string as NSString, range: affectedRange,
                                         replacement: replacementString ?? "") {
            if let s = replacementString, !s.isEmpty, affectedRange.length == 0,
               let f = field(at: affectedRange.location), f.run.agent {
                focusAnswerLine(of: f.block)
                let caret = textView.selectedRange()
                if caret.location != affectedRange.location { textView.insertText(s, replacementRange: caret) }
            } else if let part = NoteText.fieldTextPart(textView.string as NSString, range: affectedRange),
                      part != affectedRange, part.length > 0 || !(replacementString ?? "").isEmpty {
                // Only the person's text goes; the answer line stays (24.11).
                textView.insertText(replacementString ?? "", replacementRange: part)
            }
            return false
        }
        // An answer sent with Return is read only (05.12): Claude has it
        // already, a change would reach nobody. Typing there goes on in the
        // answer under it.
        if !applyingExternal, !trustedEdit, !(textView.undoManager?.isUndoing ?? false),
           !(textView.undoManager?.isRedoing ?? false), let block = sentAnswerTouched(affectedRange, replacement: replacementString ?? "") {
            if let s = replacementString, !s.trimmingCharacters(in: .newlines).isEmpty {
                writeUnderSentAnswer(s, block: block)
            }
            return false
        }
        // Typing into a folded section's hidden lines lands on the line
        // above the section rows instead (0.4.132).
        if let s = replacementString, !s.isEmpty, !applyingExternal, affectedRange.length == 0,
           let target = archiveCaretTarget(for: affectedRange.location), target != affectedRange.location {
            textView.setSelectedRange(NSRange(location: target, length: 0))
            textView.insertText(s, replacementRange: NSRange(location: target, length: 0))
            return false
        }
        pendingPlainEdit = isPlainLineEdit(affectedRange, replacementString)
        if pendingPlainEdit, let storage = textView.textStorage {
            // The new letters wear the style of the letter before them, as the
            // restyle after the pause will give them (0.4.212):
            // with the text view's own typing attributes an answer's letters
            // came out 17 pt instead of 16, without the comment mark, and the
            // answer's bubble ran out of its field until the pause.
            var attrs = storage.attributes(at: affectedRange.location - 1, effectiveRange: nil)
            for key in [NSAttributedString.Key.link, .notePath, .toolTip, .cursor, .attachment] { attrs[key] = nil }
            textView.typingAttributes = attrs
        }
        guard replacementString == " ",
              affectedRange.length == 0 else { return true }
        let ns = textView.string as NSString
        let lineStart = ns.lineRange(for: NSRange(location: affectedRange.location, length: 0)).location
        let linePrefix = ns.substring(with: NSRange(location: lineStart,
                                                    length: affectedRange.location - lineStart))
        let trimmed = linePrefix.drop { $0 == " " }
        guard trimmed == "-" || trimmed == "*" else { return true }
        let indent = String(linePrefix.prefix(linePrefix.count - trimmed.count))
        textView.insertText(indent + "• ",
                            replacementRange: NSRange(location: lineStart,
                                                      length: affectedRange.location - lineStart))
        return false
    }

    /// Return continues the list: the new line starts with the same marker
    /// (numbers increment, checked boxes reset to empty). Return on a line
    /// that is ONLY a marker ends the list instead, clearing the marker.
    func textView(_ textView: NSTextView, doCommandBy selector: Selector) -> Bool {
        if let handled = handleFieldCommand(selector) { return handled }
        guard selector == #selector(NSResponder.insertNewline(_:)) else { return false }
        let caret = textView.selectedRange()
        guard caret.length == 0 else { return false }
        let ns = textView.string as NSString
        let lineRange = ns.lineRange(for: NSRange(location: caret.location, length: 0))
        let beforeCaret = ns.substring(with: NSRange(location: lineRange.location,
                                                     length: caret.location - lineRange.location))
        guard let marker = Self.listMarker(of: beforeCaret) else { return false }
        if beforeCaret == marker.whole {
            // Empty item: leave the list, erase the marker. An empty task
            // takes its empty field along (30.11: the "Comment" box stayed
            // under the plain line the second Return left).
            if eraseEmptyTask(line: lineRange) { return true }
            textView.insertText("", replacementRange: NSRange(location: lineRange.location,
                                                              length: beforeCaret.utf16.count))
            return true
        }
        textView.insertText("\n" + marker.next, replacementRange: caret)
        return true
    }

    /// Tab and Shift+Tab hop between comment fields, Return in an empty
    /// field goes to the next one, Backspace never eats the marker.
    private func handleFieldCommand(_ selector: Selector) -> Bool? {
        let caret = textView.selectedRange()
        guard caret.length == 0 else { return nil }
        let marker = commentMarkerRange(at: caret.location)
        let ns = textView.string as NSString
        switch selector {
        case #selector(NSResponder.insertTab(_:)):
            guard marker != nil || NoteText.isTask(ns.substring(with: ns.lineRange(for: NSRange(location: caret.location, length: 0)))) else { return nil }
            if let next = adjacentField(from: caret.location, forward: true) { focusField(at: next) }
            return true
        case #selector(NSResponder.insertBacktab(_:)):
            guard marker != nil else { return nil }
            if let prev = adjacentField(from: caret.location, forward: false) { focusField(at: prev) }
            return true
        case #selector(NSResponder.insertNewline(_:)),
             #selector(NSResponder.insertLineBreak(_:)),
             #selector(NSResponder.insertNewlineIgnoringFieldEditor(_:)):
            guard marker != nil, let f = field(at: caret.location) else { return nil }
            // In the agent's rows: to the line for the answer.
            if f.run.agent {
                focusAnswerLine(of: f.block)
                return true
            }
            // Shift+Return (and the other line-break keys): a new line in
            // the field. Return: confirm the answer (0.4.105).
            let shift = NSApp.currentEvent.map { $0.type == .keyDown && $0.modifierFlags.contains(.shift) } ?? false
            if shift || selector != #selector(NSResponder.insertNewline(_:)) {
                textView.insertText("\n" + NoteText.emptyField, replacementRange: caret)
                return true
            }
            if f.run.body.isEmpty {
                if let next = adjacentField(from: caret.location, forward: true) { focusField(at: next) }
                else { return nil }
                return true
            }
            confirmField(at: caret.location)
            return true
        case #selector(NSResponder.deleteBackward(_:)):
            guard let marker, caret.location == NSMaxRange(marker) else { return nil }
            guard marker.location > 0 else { return true }
            let prevLine = ns.lineRange(for: NSRange(location: marker.location - 1, length: 0))
            let prevText = ns.substring(with: prevLine).trimmingCharacters(in: .newlines)
            let thisText = ns.substring(with: ns.lineRange(for: marker)).trimmingCharacters(in: .newlines)
            // Join with the line above only within one speaker's turn.
            if NoteText.isComment(prevText), NoteText.isAgentComment(prevText) == NoteText.isAgentComment(thisText) {
                // Join with the comment line above.
                textView.insertText("", replacementRange: NSRange(location: marker.location - 1, length: marker.length + 1))
            }
            return true
        default:
            return nil
        }
    }

    private func focusField(at location: Int) {
        textView.setSelectedRange(NSRange(location: location, length: 0))
        textView.scrollRangeToVisible(NSRange(location: location, length: 0))
    }

    /// Recognized line markers: indented "• " / "- " / "* " / "◦ ",
    /// "N. " / "N) ", and the task boxes "[ ] " / "[x] ".
    static func listMarker(of line: String) -> (whole: String, next: String)? {
        let indent = String(line.prefix { $0 == " " })
        let rest = String(line.dropFirst(indent.count))
        for bullet in ["• ", "- ", "* ", "◦ "] where rest.hasPrefix(bullet) {
            return (indent + bullet, indent + bullet)
        }
        for box in ["[ ] ", "[x] ", "[X] ", "[~] ", "[!] ", "[>] "] where rest.hasPrefix(box) {
            return (indent + box, indent + "[ ] ")
        }
        if let dot = rest.firstIndex(where: { $0 == "." || $0 == ")" }),
           dot != rest.startIndex,
           rest[rest.startIndex..<dot].allSatisfy(\.isNumber),
           rest[rest.index(after: dot)...].hasPrefix(" "),
           let n = Int(rest[rest.startIndex..<dot]) {
            let sep = rest[dot]
            return (indent + rest[rest.startIndex...dot] + " ",
                    indent + "\(n + 1)\(sep) ")
        }
        return nil
    }

    /// First non-empty line, for the window title.
    /// A titled new note continues on its second line.
    func moveCaretToEnd() {
        textView.setSelectedRange(NSRange(location: (textView.string as NSString).length, length: 0))
    }

    /// A title that is only the start of an agent block or a folded section.
    static func isMarkupTitle(_ title: String) -> Bool {
        let t = title.trimmingCharacters(in: .whitespaces)
        return t.hasPrefix("%%") || t.hasPrefix(":::")
    }

    static func titleFrom(text: String, fallback: String = L("Note")) -> String {
        // Line by line from the top: it runs on every keystroke, and splitting
        // a 100 K note into all its lines each time was waste (0.4.212).
        // An agent block (%% … %%) or a folded section (::: … :::) is not the
        // title, even at the top: the header showed "%% For the agent".
        var rest = Substring(text)
        var inside: Character?
        while !rest.isEmpty {
            let end = rest.firstIndex(of: "\n") ?? rest.endIndex
            let t = rest[..<end].trimmingCharacters(in: .whitespaces)
            rest = end < rest.endIndex ? rest[rest.index(after: end)...] : ""
            if let fence = inside {
                // A task inside means the block ended above it, as NoteText reads it.
                if fence == "%", NoteText.isTask(t) { inside = nil } else {
                    if t == String(repeating: fence, count: fence == "%" ? 2 : 3) { inside = nil }
                    continue
                }
            }
            if t.hasPrefix("%%") {
                // "%% Title %%" on one line is a whole block.
                if !(t.count > 4 && t.hasSuffix("%%")) && t != "%%" { inside = "%" }
                continue
            }
            if t.hasPrefix(":::") {
                if t != ":::" { inside = ":" }
                continue
            }
            if !t.isEmpty { return String(t.prefix(60)) }
        }
        return fallback
    }
}
