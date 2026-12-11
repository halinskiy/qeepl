import AppKit
import SwiftTerm

/// One of the person's prompts in a terminal's history: its buffer row, its
/// words and, from Claude's own file, when it was sent.
struct PromptMark: Equatable {
    var row: Int
    var text: String
    var at: Date?
}

/// Finds the person's prompts in a Claude conversation as the terminal
/// shows it. Claude Code echoes every prompt as
/// "❯ words" at the start of a line, its continuation indented by two
/// spaces. The same mark also stands in its input box (a rule right above
/// it) and before the chosen item of a menu ("❯ 1. Yes"): those are not
/// prompts.
enum PromptScan {
    static let mark = "❯ "

    static func prompts(in lines: [String]) -> [PromptMark] {
        var out: [PromptMark] = []
        for (i, line) in lines.enumerated() where line.hasPrefix(mark) {
            if i > 0, lines[i - 1].trimmingCharacters(in: .whitespaces).hasPrefix("─") { continue }
            var words = String(line.dropFirst(mark.count)).trimmingCharacters(in: .whitespaces)
            if words.isEmpty || words.range(of: #"^\d+[.)]\s"#, options: .regularExpression) != nil { continue }
            var j = i + 1
            while j < lines.count, j <= i + 3, lines[j].hasPrefix("  "),
                  !lines[j].trimmingCharacters(in: .whitespaces).isEmpty {
                words += " " + lines[j].trimmingCharacters(in: .whitespaces)
                j += 1
            }
            out.append(PromptMark(row: i, text: collapse(words)))
        }
        return out
    }

    /// Times from Claude's file: each prompt on screen takes the latest
    /// unused prompt there that starts with the same words.
    static func timed(_ marks: [PromptMark], with messages: [ClaudeTranscript.Message]) -> [PromptMark] {
        var prompts = messages.filter(\.user)
        var out = marks
        for k in out.indices.reversed() {
            let key = Self.key(out[k].text)
            guard !key.isEmpty, let m = prompts.lastIndex(where: { Self.key($0.text).hasPrefix(key) || key.hasPrefix(Self.key($0.text)) }) else { continue }
            out[k].at = prompts[m].at
            prompts.removeSubrange(m...)
        }
        return out
    }

    static func collapse(_ s: String) -> String {
        s.split(whereSeparator: { $0.isWhitespace }).joined(separator: " ")
    }

    private static func key(_ s: String) -> String {
        String(collapse(s).lowercased().prefix(28))
    }
}

/// Your prompts over a terminal (of the page): ticks
/// on the right edge while you hover the terminal or scroll it, one per
/// prompt; a tick shows the prompt's time and words, a click scrolls there.
/// Scrolled up, the prompt being answered stays pinned on top; a click on it
/// scrolls to it. Nothing shows while the conversation stays at its end.
final class PromptMarksView: NSView, CursorProviding {
    weak var terminal: TerminalView?
    /// Claude's conversation file of this terminal, when it runs here.
    var transcriptPath: () -> String? = { nil }
    /// Grows with every byte the terminal shows: the scan is redone only then.
    var revision: () -> UInt64 = { 0 }
    /// While the simple view covers the terminal (0.4.243), its prompts
    /// instead of the terminal's: a mark's row is its band's top in points,
    /// `lines` the conversation's height. nil: the terminal's own.
    var simpleMarks: () -> (marks: [PromptMark], lines: Int)? = { nil }
    /// A tick of the simple view was clicked.
    var simpleJump: ((PromptMark) -> Void)?

    /// The simple view scrolled: the ticks show for a moment, as after the terminal scrolled.
    func simpleScrolled() {
        lastScroll = Date()
        refresh()
    }
    var light = false { didSet { if light != oldValue { pinned.needsDisplay = true; rail.needsDisplay = true } } }

    private(set) var marks: [PromptMark] = []
    private(set) var totalLines = 0
    private var scanned: (revision: UInt64, lines: Int)?
    private var scannedAt = Date.distantPast
    private var hovering = false
    private var lastScroll = Date.distantPast
    /// When the person last scrolled here (the knob shows that long).
    var lastScrolled: Date { lastScroll }
    /// The simple view's column and knob: where the window is on its length.
    var simpleColumn: () -> PromptRailView.Column? = { nil }
    /// The simple view scrolled back: the prompt of what is read at its top.
    var simplePinned: () -> PromptMark? = { nil }
    private var hideWork: DispatchWorkItem?
    private let rail = PromptRailView()
    private let pinned = PinnedPromptView()

    /// The pinned prompt's frame and whether it shows, for the simple view's report.
    var geometryReport: String {
        String(format: "frame %.1f,%.1f %.1fx%.1f pinned %.1f,%.1f %.1fx%.1f a%.2f shown %@ pad %.1f",
               frame.minX, frame.minY, frame.width, frame.height, pinned.frame.minX, pinned.frame.minY,
               pinned.frame.width, pinned.frame.height, pinned.alphaValue, pinShown ? "yes" : "no", pinPad)
    }
    private let flash = CALayer()

    /// The prompt pinned on top, if any (tests read it).
    var pinnedMark: PromptMark? { pinShown ? pinned.mark : nil }
    private var pinShown = false

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        rail.alphaValue = 0
        pinned.alphaValue = 0
        addSubview(rail)
        addSubview(pinned)
        flash.opacity = 0
        layer?.addSublayer(flash)
        rail.owner = self
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .mouseMoved, .activeAlways, .inVisibleRect],
                                       owner: self, userInfo: nil))
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    override var isFlipped: Bool { true }

    override func layout() {
        super.layout()
        rail.frame = bounds
        placePinned()
    }

    /// Only the ticks and the pinned prompt take the mouse; everything else
    /// goes on to the terminal (selection, its own scroller).
    override func hitTest(_ point: NSPoint) -> NSView? {
        guard alphaValue > 0 else { return nil }
        return claims(convert(point, from: superview)) ? self : nil
    }

    /// The first click works while Qeepl is behind another app, as on its
    /// buttons: the canvas is seen through and clicked into from elsewhere.
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    // MARK: Geometry

    /// SwiftTerm's own scroller: the ticks stand on its column, as wide as its
    /// knob, at the height where the knob covers that prompt.
    func scrollerColumn() -> PromptRailView.Column? {
        guard let terminal, let sc = terminal.subviews.first(where: { $0 is NSScroller }) as? NSScroller else { return nil }
        let slot = convert(sc.rect(for: .knobSlot), from: sc)
        var knob = convert(sc.rect(for: .knob), from: sc)
        guard slot.width > 0, slot.height > 0 else { return nil }
        if knob.width <= 0 { knob = NSRect(x: slot.midX - 3.5, y: slot.minY, width: 7, height: 0) }
        // The overlay knob fades out a moment after scrolling.
        let indicator = terminal.subviews.first { $0.identifier?.rawValue == "SwiftTermOverlayScrollerIndicator" }
        let shown = indicator.map { !$0.isHidden && $0.alphaValue > 0.05 } ?? !sc.isHidden
        return .init(slot: slot, knob: knob, knobShown: shown && knob.height > 0)
    }

    /// The pinned prompt ends before the scroller's column (the
    /// ticks sat on top of it), its words cut short with "…" there.
    private func placePinned() {
        let end = (rail.column?.slot.minX ?? scrollerColumn()?.slot.minX ?? bounds.width) - 4
        pinned.pad = pinPad
        pinned.frame = NSRect(x: 0, y: 0, width: max(0, min(bounds.width, end)),
                              height: max(pinPad + 8, PinnedPromptView.height(terminal?.font)))
    }

    /// Over the simple view this view reaches the pane's top, above the
    /// conversation by the pane's margin: the pinned prompt covers that strip too.
    var pinPad: CGFloat = 0 { didSet { if pinPad != oldValue { placePinned() } } }

    /// The window lets the mouse through its resize grip on a tick or on the
    /// pinned prompt (both sit at its edges).
    /// By what is shown or fading in, not by the alpha of the moment: a
    /// pointer that came to rest during the fade kept the I-beam.
    func claims(_ p: NSPoint) -> Bool {
        guard !isHidden, terminal?.isHidden == false else { return false }
        if pinShown, pinned.frame.contains(p) { return true }
        return railWanted && rail.tick(near: p) != nil
    }

    /// Whether the rail is shown or on its way in.
    private var railWanted = false
    private var handKeeper: Timer?

    /// AppKit puts the terminal's I-beam back whenever it rebuilds cursor
    /// rects (the simple view resizes with every line of an answer), with no
    /// event to catch. While the pointer rests on a tick or the pinned
    /// prompt, the hand goes back at once.
    func keepHandIfClaimed() {
        guard handKeeper == nil, pointerClaimed() else { return }
        NSCursor.pointingHand.set()
        let t = Timer(timeInterval: 0.05, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.keepHand() }
        }
        RunLoop.main.add(t, forMode: .common)
        handKeeper = t
    }

    private func keepHand() {
        guard pointerClaimed() else {
            handKeeper?.invalidate()
            handKeeper = nil
            return
        }
        if NSCursor.current !== NSCursor.pointingHand { NSCursor.pointingHand.set() }
    }

    /// The pointer is on a tick here, and no other window or view is over it.
    private func pointerClaimed() -> Bool {
        guard let window, window.isVisible, let content = window.contentView,
              NSWindow.windowNumber(at: NSEvent.mouseLocation, belowWindowWithWindowNumber: 0) == window.windowNumber
        else { return false }
        let w = window.mouseLocationOutsideOfEventStream
        return content.hitTest(content.superview?.convert(w, from: nil) ?? w) === self
    }

    func cursor(atWindowPoint point: NSPoint) -> NSCursor? { .pointingHand }

    var rows: Int { terminal?.terminalDimensions.rows ?? 0 }
    /// A terminal row as SwiftTerm lays it out (over the simple view this
    /// view is taller than the terminal's rows).
    var lineHeight: CGFloat { terminal.map { TerminalCell.size($0).height } ?? 16 }

    /// The buffer row at the top of the screen.
    var topRow: Int {
        guard let terminal, totalLines > rows else { return 0 }
        return Int((terminal.scrollPosition * Double(totalLines - rows)).rounded())
    }

    var atEnd: Bool { (terminal?.scrollPosition ?? 1) >= 0.999 || totalLines <= rows }

    // MARK: Events

    /// The terminal scrolled (the person, or new output at the end).
    func scrolled() {
        guard let terminal, terminal.canScroll else { return hideAll() }
        if terminal.scrollPosition < 0.999 { lastScroll = Date() }
        // Every line of output scrolls the terminal: the ticks follow at most
        // ten times a second, and not at all out of sight (30.11: refreshing
        // on each line was an eighth of the Pro's main thread while the
        // canvas moved).
        guard !refreshQueued else { return }
        refreshQueued = true
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) { [weak self] in self?.refreshWhenStill() }
    }

    /// While the camera moves the ticks wait for it to stop (01.12: their
    /// refresh was 5% of the Pro's main thread during a pan).
    private func refreshWhenStill() {
        if SimpleClock.cameraMoving {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { [weak self] in self?.refreshWhenStill() }
            return
        }
        refreshQueued = false
        if visibleRect.isEmpty, !pinShown, !railWanted { return }
        refresh()
    }
    private var refreshQueued = false

    // The canvas moving under a still pointer enters this view too: the ticks lit up white on every pan (08.12).
    // Then they wait for the hand itself to move here (`mouseMoved`).
    override func mouseEntered(with event: NSEvent) {
        guard !SimpleClock.cameraMoving else { return }
        hovering = true; refresh()
    }
    override func mouseExited(with event: NSEvent) { hovering = false; rail.hovered = nil; pinned.hovered = false; refresh() }

    override func mouseMoved(with event: NSEvent) {
        if !hovering, !SimpleClock.cameraMoving { hovering = true; refresh() }
        let p = convert(event.locationInWindow, from: nil)
        pinned.hovered = pinShown && pinned.frame.contains(p)
        guard railWanted || pinShown else { return }
        rail.column = simpleMarks() == nil ? scrollerColumn() : simpleColumn()
        rail.hovered = rail.tick(near: p)
        if pinned.hovered { NSCursor.pointingHand.set() }
        // Asking the window server what lies under the pointer on every move
        // was 3% of the Pro's main thread during a pan (01.12): only on a tick
        // or the pinned prompt does the hand need keeping.
        if rail.hovered != nil || pinned.hovered { keepHandIfClaimed() }
    }

    override func mouseDown(with event: NSEvent) {}

    override func mouseUp(with event: NSEvent) {
        let p = convert(event.locationInWindow, from: nil)
        if pinShown, pinned.frame.contains(p), let mark = pinned.mark {
            if simpleMarks() != nil, let simpleJump { return simpleJump(mark) }
            return jump(to: mark)
        }
        guard let i = rail.tick(near: p), i < rail.marks.count else { return }
        if simpleMarks() != nil, let simpleJump { simpleJump(rail.marks[i]) } else { jump(to: rail.marks[i]) }
    }


    // MARK: State

    func refresh() {
        if let simple = simpleMarks() {
            // Over the simple view: one tick per prompt band, and while it is
            // scrolled back the prompt of what is read pinned on top, a click
            // away from its band, as over the terminal.
            let wantRail = hovering || Date().timeIntervalSince(lastScroll) < 1.2
            let current = simplePinned()
            guard wantRail || current != nil, !simple.marks.isEmpty, bounds.height > 0, terminal?.isHidden == false else { return hideAll() }
            rail.marks = simple.marks
            rail.totalLines = simple.lines
            rail.bright = Date().timeIntervalSince(lastScroll) < 1.2
            rail.light = light
            rail.column = simpleColumn()
            rail.drawsKnob = true
            rail.right = bounds.width - 4
            if let current {
                if pinned.mark != current { pinned.mark = current }
                pinned.font = terminal?.font
                pinned.light = light
                placePinned()
            }
            pinShown = current != nil
            fade(pinned, in: pinShown)
            fade(rail, in: wantRail)
            rail.needsDisplay = true
            if wantRail { scheduleHide() }
            return
        }
        // A sleeping window shows a still of its terminal (RenderSleep): nothing over it.
        guard let terminal, !terminal.isHidden, terminal.canScroll, bounds.height > 0 else { return hideAll() }
        let wantRail = hovering || Date().timeIntervalSince(lastScroll) < 1.2
        let scrolledUp = terminal.scrollPosition < 0.999
        guard wantRail || scrolledUp else { return hideAll() }
        scanIfNeeded()
        guard !marks.isEmpty else { return hideAll() }
        rail.marks = marks
        rail.totalLines = totalLines
        rail.light = light
        rail.column = scrollerColumn()
        rail.drawsKnob = false
        rail.right = bounds.width - 4
        placePinned()
        pinned.font = terminal.font
        fade(rail, in: wantRail)
        rail.bright = Date().timeIntervalSince(lastScroll) < 1.2
        let top = topRow
        // Pinned only inside an answer: with a prompt in the first lines of
        // the screen (after a jump to it, say) the bar would just cover it.
        let promptOnTop = marks.contains { $0.row >= top && $0.row <= top + 2 }
        let current = scrolledUp && !promptOnTop ? marks.last(where: { $0.row < top }) : nil
        if let current, pinned.mark != current { pinned.mark = current }
        pinned.light = light
        pinShown = current != nil
        if !pinShown { pinned.hovered = false }
        fade(pinned, in: pinShown)
        if wantRail { scheduleHide() }
    }

    private func scheduleHide() {
        hideWork?.cancel()
        let work = DispatchWorkItem { [weak self] in self?.refresh() }
        hideWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.3, execute: work)
    }

    private func hideAll() {
        pinShown = false
        pinned.hovered = false
        fade(rail, in: false)
        fade(pinned, in: false)
    }

    private func fade(_ v: NSView, in show: Bool) {
        if v === rail { railWanted = show }
        // Only with the pointer over this view: asking the window server where
        // it is, on every refresh, cost more than the ticks themselves.
        defer { if show, hovering { keepHandIfClaimed() } }
        let target: CGFloat = show ? 1 : 0
        guard v.alphaValue != target else { return }
        NSAnimationContext.runAnimationGroup { ctx in
            ctx.duration = show ? 0.18 : 0.3
            v.animator().alphaValue = target
        }
    }

    /// Reads the history again when it changed, at most twice a second
    /// while output streams (10 000 lines are a few ms of text to build).
    func scanIfNeeded(force: Bool = false) {
        guard let terminal else { return }
        let rev = revision()
        if !force, let s = scanned, s.revision == rev { return }
        if !force, scanned != nil, Date().timeIntervalSince(scannedAt) < 0.5 { return }
        let data = terminal.getBufferAsData(kind: .normal)
        var lines = String(decoding: data, as: UTF8.self).components(separatedBy: "\n")
        if lines.last == "" { lines.removeLast() }
        totalLines = lines.count
        var found = PromptScan.prompts(in: lines)
        if let path = transcriptPath() {
            found = PromptScan.timed(found, with: ClaudeTranscript.messages(path: path))
        }
        marks = found
        scanned = (rev, lines.count)
        scannedAt = Date()
    }

    /// The prompt comes to the top of the screen, a line of context above
    /// it, gliding there (the jump was instant), and glows for
    /// a moment once it arrives. The terminal scrolls by whole rows, so the
    /// glide steps the top row with an ease-out; Reduce Motion jumps.
    func jump(to mark: PromptMark) {
        guard let terminal else { return }
        let target = max(0, mark.row - 1)
        let start = topRow
        glide?.invalidate()
        lastScroll = Date()
        let distance = abs(target - start)
        guard distance > 1, !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion else {
            terminal.scrollTo(row: target)
            return arrived(at: mark)
        }
        // Longer for farther, within a third to half a second.
        let duration = min(0.5, 0.3 + 0.05 * log2(Double(distance)))
        let begin = CACurrentMediaTime()
        let timer = Timer(timeInterval: 1.0 / 60, repeats: true) { [weak self] t in
            MainActor.assumeIsolated {
                guard let self, let terminal = self.terminal else { return t.invalidate() }
                let p = min(1, (CACurrentMediaTime() - begin) / duration)
                let eased = 1 - pow(1 - p, 3)
                terminal.scrollTo(row: start + Int((Double(target - start) * eased).rounded()))
                self.lastScroll = Date()
                guard p >= 1 else { return }
                t.invalidate()
                self.glide = nil
                self.arrived(at: mark)
            }
        }
        RunLoop.main.add(timer, forMode: .common)
        glide = timer
    }

    private var glide: Timer?
    /// Gliding to a prompt right now (tests wait for it).
    var isGliding: Bool { glide != nil }

    private func arrived(at mark: PromptMark) {
        refresh()
        let y = CGFloat(mark.row - topRow) * lineHeight
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        flash.frame = NSRect(x: 0, y: y, width: bounds.width, height: lineHeight)
        flash.backgroundColor = Palette.action(light: light).withAlphaComponent(0.28).cgColor
        CATransaction.commit()
        let glow = CABasicAnimation(keyPath: "opacity")
        glow.fromValue = 1
        glow.toValue = 0
        glow.duration = 1.2
        glow.timingFunction = CAMediaTimingFunction(name: .easeOut)
        flash.add(glow, forKey: "glow")
    }

    static let timeFormat: DateFormatter = {
        let f = DateFormatter()
        f.dateFormat = "HH:mm"
        return f
    }()
}

/// The ticks on the right edge and the tip of the one under the pointer.
final class PromptRailView: NSView {
    /// The person is scrolling: the ticks show solid.
    var bright = false { didSet { if bright != oldValue { needsDisplay = true } } }
    weak var owner: PromptMarksView?
    var marks: [PromptMark] = [] { didSet { if marks != oldValue { needsDisplay = true } } }
    var totalLines = 0 { didSet { if totalLines != oldValue { needsDisplay = true } } }
    var hovered: Int? { didSet { if hovered != oldValue { needsDisplay = true } } }
    var light = false
    /// Where the ticks end when there is no scroller to stand on.
    var right: CGFloat = 0 { didSet { if right != oldValue { needsDisplay = true } } }

    /// The scroller's track and knob, in this view's coordinates.
    struct Column: Equatable {
        var slot: NSRect
        var knob: NSRect
        var knobShown: Bool
    }
    var column: Column? { didSet { if column != oldValue { needsDisplay = true } } }
    /// Over the simple view there is no scroller: the rail draws the knob.
    var drawsKnob = false { didSet { if drawsKnob != oldValue { needsDisplay = true } } }

    /// The ticks' column: the knob's, or a strip at the right edge.
    var tickX: (minX: CGFloat, width: CGFloat) {
        if let c = column { return (c.knob.minX, max(4, c.knob.width)) }
        return (right - 8, 8)
    }

    override var isFlipped: Bool { true }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    static let inset: CGFloat = 6
    static let strip: CGFloat = 16

    /// A row's height on the track: inside the knob exactly while that row
    /// is on screen.
    func y(of row: Int) -> CGFloat {
        if let c = column {
            return c.slot.minY + (CGFloat(row) + 0.5) / CGFloat(max(1, totalLines)) * c.slot.height
        }
        let h = bounds.height - Self.inset * 2
        return Self.inset + CGFloat(row) / CGFloat(max(1, totalLines - 1)) * h
    }

    /// The tick under a point in the strip on the right, if any.
    func tick(near p: NSPoint) -> Int? {
        let x = tickX
        guard p.x >= x.minX - 4, p.x <= x.minX + x.width + 4, !marks.isEmpty else { return nil }
        var best: (Int, CGFloat)?
        for (i, m) in marks.enumerated() {
            let d = abs(y(of: m.row) - p.y)
            if d <= 5, d < (best?.1 ?? .infinity) { best = (i, d) }
        }
        return best?.0
    }

    /// Opaque ticks: over the knob (itself see-through) a tick is a notch cut
    /// into it, never a second see-through layer.
    override func draw(_ dirtyRect: NSRect) {
        let x = tickX
        // See-through at rest, white while the person scrolls (0.4.248).
        let tick = light ? Palette.gray(0.32, alpha: bright ? 1 : 0.35) : Palette.gray(bright ? 0.92 : 0.82, alpha: bright ? 1 : 0.32)
        let notch = light ? Palette.gray(0.97) : Palette.gray(0.13)
        let knob = column.flatMap { $0.knobShown ? $0.knob : nil }
        if drawsKnob, let knob {
            (light ? Palette.shade.withAlphaComponent(0.28) : Palette.ink.withAlphaComponent(0.32)).setFill()
            NSBezierPath(roundedRect: knob, xRadius: knob.width / 2, yRadius: knob.width / 2).fill()
        }
        for (i, m) in marks.enumerated() {
            let on = i == hovered
            let h: CGFloat = on ? 4 : 3
            let r = NSRect(x: x.minX, y: (y(of: m.row) - h / 2).rounded(), width: x.width, height: h)
            let inKnob = knob.map { $0.insetBy(dx: 0, dy: 1).intersects(r) } ?? false
            (inKnob ? notch : (on ? (light ? Palette.shade : Palette.ink) : tick)).setFill()
            NSBezierPath(roundedRect: r, xRadius: h / 2, yRadius: h / 2).fill()
        }
        guard let hovered, hovered < marks.count else { return }
        drawTip(marks[hovered])
    }

    private func drawTip(_ m: PromptMark) {
        // Readable and short: one line cut with "…" (29.11: the words were small and the tip half the window wide).
        let font = NSFont.systemFont(ofSize: 14)
        let s = NSMutableAttributedString()
        if let at = m.at {
            s.append(NSAttributedString(string: PromptMarksView.timeFormat.string(from: at) + "  ",
                                        attributes: [.font: font, .foregroundColor: Palette.gray(0.62)]))
        }
        s.append(NSAttributedString(string: m.text, attributes: [.font: font, .foregroundColor: Palette.gray(0.93)]))
        let maxW = max(120, min(340, bounds.width * 0.5))
        let w = min(maxW, ceil(s.size().width) + 22)
        let h: CGFloat = 30
        let y = min(max(2, y(of: m.row) - h / 2), bounds.height - h - 2)
        let r = NSRect(x: tickX.minX - 10 - w, y: y, width: w, height: h)
        Palette.neutral(0x2B2B2E, alpha: 0.98).setFill()
        NSBezierPath(roundedRect: r, xRadius: 7, yRadius: 7).fill()
        let p = NSMutableParagraphStyle()
        p.lineBreakMode = .byTruncatingTail
        s.addAttribute(.paragraphStyle, value: p, range: NSRange(location: 0, length: s.length))
        s.draw(with: r.insetBy(dx: 11, dy: 6), options: [.usesLineFragmentOrigin, .truncatesLastVisibleLine])
    }
}

/// The prompt being answered, pinned on top while you read back.
final class PinnedPromptView: NSView {
    var mark: PromptMark? { didSet { needsDisplay = true } }
    /// Under the pointer: a shade lighter, it is a button (29.11).
    var hovered = false { didSet { if hovered != oldValue { needsDisplay = true } } }
    /// Room on top before the words: the pane's margin it covers.
    var pad: CGFloat = 0 { didSet { if pad != oldValue { needsDisplay = true } } }
    /// The terminal's own font: the pinned line reads like the line it repeats.
    var font: NSFont? { didSet { if font != oldValue { needsDisplay = true } } }
    var light = false { didSet { if light != oldValue { needsDisplay = true } } }

    override var isFlipped: Bool { true }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    override func draw(_ dirtyRect: NSRect) {
        guard let mark else { return }
        let ground = light ? Palette.gray(hovered ? 0.86 : 0.91, alpha: 0.97)
            : hovered ? Palette.neutral(0x373739, alpha: 0.98)
            : Palette.neutral(0x2A2A2C, alpha: 0.97)
        ground.setFill()
        bounds.fill()
        (light ? Palette.shade.withAlphaComponent(0.12) : Palette.ink.withAlphaComponent(0.1)).setFill()
        NSRect(x: 0, y: bounds.height - 1, width: bounds.width, height: 1).fill()
        let mono = font ?? NSFont.monospacedSystemFont(ofSize: max(10, min(14, bounds.height - 8)), weight: .regular)
        let s = NSMutableAttributedString()
        if let at = mark.at {
            s.append(NSAttributedString(string: PromptMarksView.timeFormat.string(from: at) + "  ",
                                        attributes: [.font: mono, .foregroundColor: light ? Palette.gray(0.4) : Palette.gray(0.6)]))
        }
        s.append(NSAttributedString(string: PromptScan.mark + mark.text,
                                    attributes: [.font: mono, .foregroundColor: light ? Palette.gray(0.1) : Palette.gray(0.95)]))
        let p = NSMutableParagraphStyle()
        p.lineBreakMode = .byTruncatingTail
        s.addAttribute(.paragraphStyle, value: p, range: NSRange(location: 0, length: s.length))
        // The same room above and below the words (29.11: more above, and
        // the letters' feet cut below), the bottom hairline not counted.
        let words = NSRect(x: 8, y: Self.margin, width: bounds.width - 16, height: Self.lineHeight(mono))
        s.draw(with: words, options: [.usesLineFragmentOrigin, .truncatesLastVisibleLine])
    }

    static let margin: CGFloat = 5
    static func lineHeight(_ font: NSFont) -> CGFloat { ceil(font.ascender - font.descender + font.leading) }
    /// The bar's height for this font: a line of words, the margin on both sides, the hairline.
    static func height(_ font: NSFont?) -> CGFloat {
        lineHeight(font ?? .monospacedSystemFont(ofSize: 13, weight: .regular)) + margin * 2 + 1
    }
}
