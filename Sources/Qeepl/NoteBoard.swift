import AppKit

extension NoteText {
    /// Any task line at all: cheap, the board asks it on every refresh.
    static func hasTask(_ text: String) -> Bool {
        var found = false
        text.enumerateLines { line, stop in
            if isTask(line) { found = true; stop = true }
        }
        return found
    }

    /// A note saved before notes knew whose they are: an agent's when it
    /// holds tasks, an agent's reply or an agent's `%%` block.
    static func looksLikeAgents(_ text: String) -> Bool {
        var found = false
        text.enumerateLines { line, stop in
            if isTask(line) || line.hasPrefix(">> ") || line.hasPrefix("%%") { found = true; stop = true }
        }
        return found
    }
}

/// What the board shows of a note: its tasks as rows, read from the text.
/// The text stays the note: agents write it, the board only draws it and
/// writes the person's answers back into it.
struct NoteBoardModel: Equatable {
    enum State: Equatable { case open, working, done, failed, half, later }

    struct Message: Equatable {
        /// "Agent", "You" or the name of someone who wrote on the shared page.
        var who: String
        var agent: Bool
        var web: Bool
        var text: String
    }

    struct Row: Equatable {
        /// The card's own: the task's text, and for a second task of the
        /// same text that text and its number (26.12: two of one text
        /// shared one card and one answer).
        var key: String
        var state: State
        /// The person is the one to move: a poll without an answer, a
        /// question of the agent, a comment from the shared page.
        var waits: Bool
        var messages: [Message]
        var options: [String]
        var recommended: String?
        var chosen: String?
        var answered: Bool
        var estimate: TaskEstimate?
        /// The message the poll's options follow; -1 before every message.
        var pollAfter = -1
        /// The task's text, and which of the tasks of that text it is.
        var task = ""
        var occurrence = 0

        var livePoll: Bool { !options.isEmpty && !answered }

        static func key(_ text: String, occurrence: Int) -> String {
            occurrence == 0 ? text : text + "\u{1F}\(occurrence + 1)"
        }
    }

    /// A collapsible section of the note other than Later (`::: Ideas`):
    /// the agent makes it, the board shows it as a tab of its own.
    struct Section: Equatable {
        var title: String
        var rows: [Row]
    }

    var live: [Row] = []
    var later: [Row] = []
    var done: [Row] = []
    var sections: [Section] = []
    /// One `%% Title` … `%%` block: its title and its lines.
    struct NotesBlock: Equatable {
        var title: String
        var lines: [String]
    }
    var agentBlocks: [NotesBlock] = []
    var agentNotes: [String] { agentBlocks.flatMap { ($0.title.isEmpty ? [] : [$0.title]) + $0.lines } }

    /// The section a task put off with no date goes to ("Отложено" in a
    /// Russian note, "Later" in an English one).
    static func isLater(_ fold: String) -> Bool {
        let f = fold.trimmingCharacters(in: .whitespaces).lowercased()
        return ["отложено", "отложенное", "later", "put off", "postponed", "deferred"].contains(f)
    }

    /// Rows in sight before "Show N more": about a screen of a note, as in Tot.
    /// The Done tab lists the latest this many.
    static let doneShown = 100

    static func make(text: String, estimate: (String) -> TaskEstimate?) -> NoteBoardModel {
        var m = NoteBoardModel()
        let ls = NoteMerge.lines(text)
        m.agentBlocks = NoteText.serviceBlocks(ls).map { b in
            NotesBlock(title: ls[b.label].trimmingCharacters(in: CharacterSet(charactersIn: "% ")),
                       lines: ls[b.content].filter { !NoteMerge.isBlank($0) })
        }.filter { !$0.title.isEmpty || !$0.lines.isEmpty }
        var seen: [String: Int] = [:]
        for t in NoteText.tasks(in: text) {
            let occurrence = seen[t.text, default: 0]
            seen[t.text] = occurrence + 1
            var messages: [Message] = []
            var pollAfter = -1
            for e in t.thread {
                if let m = message(e) { messages.append(m) }
                if e.text.components(separatedBy: "\n").contains(where: {
                    $0.hasPrefix(NoteText.optionPrefix) || $0.hasPrefix(NoteText.recommendedPrefix) }) {
                    pollAfter = messages.count - 1
                }
            }
            var state: State
            switch t.box {
            case "x": state = .done
            case "!": state = .failed
            case "~": state = .half
            case ">": state = .working
            default: state = .open
            }
            if !t.archived, let f = t.fold, isLater(f), state == .open { state = .later }
            var row = Row(key: Row.key(t.text, occurrence: occurrence), state: state, waits: false, messages: messages, options: t.options,
                          recommended: t.recommended, chosen: t.chosen, answered: t.answered,
                          estimate: state == .working ? estimate(t.text) : nil)
            row.pollAfter = pollAfter
            row.task = t.text
            row.occurrence = occurrence
            row.waits = waits(row)
            if t.archived {
                m.done.append(row)
            } else if let f = t.fold, isLater(f) {
                m.later.append(row)
            } else if let f = t.fold {
                if let i = m.sections.firstIndex(where: { $0.title == f }) { m.sections[i].rows.append(row) }
                else { m.sections.append(Section(title: f, rows: [row])) }
            } else {
                m.live.append(row)
            }
        }
        if m.done.count > doneShown { m.done = Array(m.done.suffix(doneShown)) }
        m.done.reverse()
        return m
    }

    /// A run of the field as a message: options are not words, they show as
    /// pills under the thread.
    static func message(_ e: NoteText.Entry) -> Message? {
        let lines = e.text.components(separatedBy: "\n").filter {
            !$0.hasPrefix(NoteText.optionPrefix) && !$0.hasPrefix(NoteText.recommendedPrefix)
        }
        var text = lines.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return nil }
        if e.agent { return Message(who: L("Agent"), agent: true, web: false, text: text) }
        if NoteText.isWebComment(text), let r = text.range(of: " (web): ") {
            let name = String(text[..<r.lowerBound])
            text = String(text[r.upperBound...])
            return Message(who: name, agent: false, web: true, text: text)
        }
        return Message(who: L("You"), agent: false, web: false, text: text)
    }

    static func waits(_ r: Row) -> Bool {
        guard r.state != .done, r.state != .later else { return false }
        if r.livePoll { return true }
        guard let last = r.messages.last else { return false }
        if last.web { return true }
        return last.agent && last.text.contains("?")
    }

    /// The messages a task opens on: the person's last word and what came
    /// after it, at most the last two; the rest are dots ("3 earlier").
    static func firstShown(_ r: Row) -> Int {
        let n = r.messages.count
        guard n > 0 else { return 0 }
        var start = n - 1
        if let lp = r.messages.lastIndex(where: { !$0.agent }) { start = lp == n - 1 ? max(0, lp - 1) : lp }
        start = max(start, n - 2, 0)
        if r.livePoll { start = max(n - 1, 0) }
        return start
    }
}

/// The clock of a board's motion. On a busy Mac a frame comes late: the
/// motion takes longer then, it does not jump over what it had to show.
final class MotionClock {
    private static let longestFrame = 1.0 / 30
    private let duration: Double
    private var last = CACurrentMediaTime()
    private var gone = 0.0

    init(_ duration: Double) { self.duration = duration }

    /// How far the motion is now, 0 to 1.
    func tick() -> Double {
        let now = CACurrentMediaTime()
        gone += min(now - last, Self.longestFrame)
        last = now
        return min(1, gone / duration)
    }
}

/// The note as a board: tabs (Tasks, For the agent, Later, Done; the title
/// is only in the window's header),
/// about seven glass rows, a task opens in place with its thread, a poll as
/// pills and Claude's kind of input line. Everything else of the note (its
/// text, the agents' writes, sharing, the other Mac) goes on underneath.
final class NoteBoardView: NSView {
    enum Tab: Equatable { case tasks, agent, later, done, section(String) }

    weak var pane: NotePane?
    private(set) var model = NoteBoardModel()
    var tab: Tab = .tasks { didSet { if tab != oldValue { switchTab(from: oldValue) } } }
    private(set) var openKey: String?
    /// Words typed in a task's reply line, kept while the board is rebuilt.
    private var drafts: [String: String] = [:]
    /// The open task's reply line: the same view in every card built for it,
    /// so the caret, the selection and ⌘Z stay.
    private var reply: BoardReplyField?
    /// Long messages the person opened with More.
    private var unclamped: Set<String> = []
    /// Tasks whose earlier messages the person opened.
    private var history: Set<String> = []

    private let header = BoardHeader()
    let scroll = NSScrollView()
    private let doc = BoardFlipped()
    private var meterTimer: Timer?

    override var isFlipped: Bool { true }

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        // No scroller, as in the note's text: the wheel is enough, and with
        // a mouse plugged in macOS kept a legacy bar along the edge for good.
        scroll.hasVerticalScroller = false
        scroll.horizontalScrollElasticity = .none
        scroll.hasHorizontalScroller = false
        scroll.contentView = BoardClip()
        // After the clip is in (0.4.426): a new clip view draws the system's
        // background in the Mac's own appearance over the board's paper. On a
        // dark Mac with light notes the board stood dark under dark words
        // (a tester, 10.12), and the paper's lights never showed at all.
        scroll.drawsBackground = false
        scroll.documentView = doc
        addSubview(scroll)
        // The tabs scroll away with the tasks.
        doc.addSubview(header)
        header.onTab = { [weak self] in self?.tab = $0 }
        NotificationCenter.default.addObserver(self, selector: #selector(themeChanged),
                                               name: .qeeplColorThemeChanged, object: nil)
        // Light or dark notes: every card's words were built in the old
        // ink, and on a tester's Mac the board stood dark under dark words (10.12).
        NotificationCenter.default.addObserver(self, selector: #selector(themeChanged),
                                               name: .qeeplNoteAppearanceChanged, object: nil)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    deinit { meterTimer?.invalidate(); motion?.invalidate() }

    @objc private func themeChanged() { rebuild() }

    var look: BoardLook { BoardLook(ink: pane.map { Theme.noteColor($0.colorId).text } ?? Palette.ink, dark: NotePane.darkNotes) }

    private var paper: NSColor { pane.map { Theme.noteColor($0.colorId).background } ?? Palette.gray(0.11) }

    /// The note's paper, plain: the soft lights in its corners (0.4.410)
    /// read as stains under the cards.
    override func draw(_ dirtyRect: NSRect) {
        if layer?.backgroundColor != paper.cgColor { layer?.backgroundColor = paper.cgColor }
        paper.setFill()
        bounds.fill()
    }

    /// Where a task's estimate comes from; the note's journal unless a test says.
    var estimateFor: ((String) -> TaskEstimate?)?

    /// The note's text changed: read it again, keep what is open and typed.
    func update(text: String) {
        let next = NoteBoardModel.make(text: text) { [weak self] key in
            self?.estimateFor.map { $0(key) } ?? self?.pane?.taskEstimate(key)
        }
        // The person is picking words in a message: the board stays as it is
        // until they let go, then shows what came meanwhile.
        if textHeld {
            waitingText = text
            return
        }
        waitingText = nil
        guard next != model else { return }
        model = next
        if let key = openKey, !(model.live + model.later + model.done + model.sections.flatMap(\.rows)).contains(where: { $0.key == key }) { openKey = nil }
        if case .section(let title) = tab, !model.sections.contains(where: { $0.title == title }) { tab = .tasks }
        // An answer the person just chose or sent lands in its task with a motion.
        if let m = morphNext, m.key == openKey, Date() < m.until {
            morphNext = nil
            morphOpenCard { rebuild() }
            return
        }
        if closingTask != nil || glideNext { return toggle(to: openKey, leaving: closingTask) }
        rebuild()
    }

    private var waitingText: String?
    private var textHeld: Bool { reply?.isHeld == true || texts().contains(where: \.isHeld) }

    /// A message let go of its words: what the agent wrote meanwhile comes in.
    func textLetGo() {
        if let text = waitingText, !textHeld { update(text: text) }
    }

    /// Every message's text on the board, from the top.
    private func texts() -> [BoardTextView] {
        func walk(_ v: NSView) -> [BoardTextView] { (v as? BoardTextView).map { [$0] } ?? v.subviews.flatMap(walk) }
        return walk(doc)
    }

    /// One selection at a time: the words ⌘C copies are the only ones lit.
    func dropSelections(except text: BoardTextView?) {
        for t in texts() where t !== text && t.selectedRange().length > 0 { t.setSelectedRange(NSRange(location: 0, length: 0)) }
    }

    /// The task the person just answered in: its next rebuild moves.
    private var morphNext: (key: String, until: Date)?
    /// The task the person is closing right now: its card fades where it stands.
    private var closingTask: String?
    /// The next change of the text moves the cards into place (a closed task coming back).
    var glideNext = false

    /// The cross of a task: the task goes with its conversation. ⌘Z or Undo
    /// in the toast brings it back, and the note's history has it. A failed
    /// task is closed, any other deleted: the words say which.
    private func close(_ r: NoteBoardModel.Row, failed: Bool) {
        guard let pane else { return }
        let key = r.key
        pane.enclosingCanvasWindow?.pressedInside()
        closingTask = key
        defer { closingTask = nil }
        guard pane.closeTaskForPerson(r.task, occurrence: r.occurrence) else {
            Toast.shared.show(failed ? L("Couldn't close the task") : L("Couldn't delete the task"), kind: .error, duration: 4)
            return
        }
        keepDraft(nil, of: key)
        if !isHidden { window?.makeFirstResponder(self) }
        Toast.shared.show(failed ? L("Task closed") : L("Task deleted"), kind: .info, duration: 5,
                          button: ToastButton(title: L("Undo")) { [weak pane] in
                              // The toast with the button leaves first.
                              if let pane, !pane.undoCloseTask() {
                                  DispatchQueue.main.async { Toast.shared.show(L("Couldn't bring the task back"), kind: .error, duration: 4) }
                              }
                          })
    }

    /// Opens a task in place, as a click on its row does.
    func open(task key: String?) {
        openKey = key
        rebuild()
    }

    private var motion: Timer?
    /// A task is opening or closing: the window's picture must not freeze it.
    var isMoving: Bool { motion != nil }
    static let toggleDuration: TimeInterval = 0.24
    /// How long an answered poll's choice shows before its task folds.
    static let foldAfterAnswer: TimeInterval = 0.6

    /// Opens or closes a task with a motion: the card grows to its thread
    /// or shrinks to its row, and the cards under it move along, frame by
    /// frame, so its edge is drawn anew at every step and not stretched.
    func toggle(to key: String?, leaving: String? = nil) {
        motion?.invalidate()
        motion = nil
        func spots() -> [String: NSRect] {
            var out: [String: NSRect] = [:]
            var others = 0
            for v in doc.subviews where v !== header {
                if let c = v as? BoardCard { out[c.key] = v.frame } else { out["#\(others)"] = v.frame; others += 1 }
            }
            return out
        }
        let before = spots()
        var oldViews: [(id: String, view: NSView)] = []
        var oldOthers = 0
        for v in doc.subviews where v !== header {
            if let c = v as? BoardCard { oldViews.append((c.key, v)) } else { oldViews.append(("#\(oldOthers)", v)); oldOthers += 1 }
        }
        // The card that closes keeps its thread while it shrinks: the new
        // closed card waits under it until the motion ends.
        let closing = openKey.flatMap { open in doc.subviews.first { ($0 as? BoardCard)?.key == open && open != key } }
        let opening = key != openKey ? key : nil
        let scrolled = scroll.contentView.bounds.origin.y
        openKey = key
        rebuild()
        // Where the board comes to rest: the row the person clicked stays
        // where it was. A task longer than the room under it moves up with
        // its own opening, never past its title; a jump down to its reply
        // line hid the question it was opened for.
        let finalHeight = doc.frame.height
        func rest() -> CGFloat {
            func spot(_ k: String) -> NSRect? { doc.subviews.first { ($0 as? BoardCard)?.key == k && $0 !== closing }?.frame }
            var y = scrolled
            if let opening, let old = before[opening], let now = spot(opening) {
                y = now.minY - (old.minY - scrolled)
                y = max(y, min(now.minY - 8, now.maxY + 12 - bounds.height))
            } else if let k = (closing as? BoardCard)?.key, let old = before[k], let now = spot(k) {
                y = now.minY - max(8, old.minY - scrolled)
            }
            return max(0, min(y, finalHeight - scroll.contentSize.height))
        }
        let target = rest()
        func roll(to y: CGFloat) {
            scroll.contentView.scroll(to: NSPoint(x: 0, y: y))
            scroll.reflectScrolledClipView(scroll.contentView)
        }
        guard window != nil, !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion else { return roll(to: target) }
        var stand: NSView?
        if let closing, let old = before[(closing as! BoardCard).key],
           let fresh = doc.subviews.first(where: { ($0 as? BoardCard)?.key == (closing as! BoardCard).key }) {
            closing.frame = old
            doc.addSubview(closing, positioned: .above, relativeTo: fresh)
            fresh.isHidden = true
            stand = fresh
        }
        var moves: [(view: NSView, from: NSRect, to: NSRect)] = []
        // Cards that only now fit under the button (a task closed) or no
        // longer fit (a task opened) ride on the edge of the card above them
        // and fade, instead of standing at once where the others still pass:
        // a new card stood over a card on its way up (10.12).
        var fades: [(view: NSView, from: NSRect, to: NSRect, appear: Bool)] = []
        var others = 0
        var edge: CGFloat = 0
        let now = Set(doc.subviews.compactMap { ($0 as? BoardCard)?.key })
        for v in doc.subviews where v !== header {
            let id: String
            if let c = v as? BoardCard { id = c.key } else { id = "#\(others)"; others += 1 }
            guard v !== closing else { continue }
            guard let from = before[id] else {
                if v is BoardCard {
                    fades.append((v, v.frame.offsetBy(dx: 0, dy: edge), v.frame, true))
                }
                continue
            }
            edge = from.maxY - v.frame.maxY
            guard from != v.frame else { continue }
            moves.append((v === stand ? closing! : v, NSRect(origin: from.origin, size: NSSize(width: v.frame.width, height: from.height)), v.frame))
        }
        let lastLiveY = doc.subviews.filter { $0 is BoardCard && $0 !== closing }.map(\.frame.maxY).max() ?? 0
        for (id, v) in oldViews where v is BoardCard && v !== closing && !now.contains(id) {
            guard let from = before[id], id == leaving || from.minY >= lastLiveY - 1 else { continue }
            doc.addSubview(v, positioned: .below, relativeTo: header)
            v.frame = from
            fades.append((v, from, id == leaving ? from : from.offsetBy(dx: 0, dy: -edge), false))
        }
        func land() {
            doc.setFrameSize(NSSize(width: doc.frame.width, height: finalHeight))
            roll(to: target)
            closing?.removeFromSuperview()
            stand?.isHidden = false
            for f in fades {
                if f.appear { f.view.alphaValue = 1; f.view.frame = f.to } else { f.view.removeFromSuperview() }
            }
        }
        guard !moves.isEmpty || !fades.isEmpty else { land(); return }
        for m in moves { m.view.frame = m.from }
        for f in fades { f.view.frame = f.from; f.view.alphaValue = f.appear ? 0 : 1 }
        // Tall enough for both ends of the way, or the scroll is cut short at its start.
        doc.setFrameSize(NSSize(width: doc.frame.width, height: max(finalHeight, scrolled + scroll.contentSize.height)))
        roll(to: scrolled)
        let clock = MotionClock(Self.toggleDuration)
        let timer = Timer(timeInterval: 1.0 / 60, repeats: true) { [weak self] t in
            let p = clock.tick()
            let e = p < 0.5 ? 2 * p * p : 1 - pow(-2 * p + 2, 2) / 2
            for m in moves {
                m.view.frame = NSRect(x: m.to.minX, y: m.from.minY + (m.to.minY - m.from.minY) * e,
                                      width: m.to.width, height: m.from.height + (m.to.height - m.from.height) * e)
            }
            for f in fades {
                f.view.setFrameOrigin(NSPoint(x: f.to.minX, y: f.from.minY + (f.to.minY - f.from.minY) * e))
                f.view.alphaValue = f.appear ? e : 1 - e
            }
            roll(to: scrolled + (target - scrolled) * e)
            self?.pane?.noteVisualChanged()
            if p >= 1 {
                t.invalidate()
                self?.motion = nil
                land()
            }
        }
        RunLoop.main.add(timer, forMode: .common)
        motion = timer
    }

    /// Something in the open task changed under the person's hand (More or
    /// Less, the earlier messages, an answer chosen or sent): the card grows
    /// or shrinks to its new height in a motion instead of jumping. What is
    /// the same above the change stays, what follows it rides on the moving
    /// edge, and the change shows as the edge passes. Drawn from pictures of
    /// the card before and after; the live card comes back at the end.
    /// `split` names where the card splits (in its thread), else the two
    /// pictures say it: the rows they share at the top and at the bottom.
    func morphOpenCard(split: ((BoardThread) -> CGFloat?)? = nil, _ change: () -> Void) {
        func openCard() -> BoardCard? { doc.subviews.first { ($0 as? BoardCard)?.key == openKey && openKey != nil } as? BoardCard }
        guard window != nil, !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion,
              let oldCard = openCard(), let oldPic = Self.picture(of: oldCard) else { change(); return }
        let key = oldCard.key
        var before: [String: NSRect] = [:]
        var others = 0
        for v in doc.subviews where v !== header {
            if let c = v as? BoardCard { before[c.key] = v.frame } else { before["#\(others)"] = v.frame; others += 1 }
        }
        let oldSplit = oldCard.thread.flatMap { t in split?(t).map { $0 + t.frame.minY } }
        change()
        guard let card = openCard(), card.key == key, let newPic = Self.picture(of: card) else { return }
        let oldH = oldCard.frame.height, newH = card.frame.height
        let cuts: (old: CGFloat, new: CGFloat, sameTail: Bool)
        if let oldSplit, let newSplit = card.thread.flatMap({ t in split?(t).map { $0 + t.frame.minY } }) {
            cuts = (oldSplit, newSplit, false)
        } else {
            let tail = Self.sharedBottom(oldPic, newPic)
            cuts = (oldH - tail, newH - tail, true)
        }
        guard oldH != newH || cuts.old != cuts.new else { return }
        var moves: [(view: NSView, from: NSRect, to: NSRect)] = []
        others = 0
        for v in doc.subviews where v !== header {
            let id: String
            if let c = v as? BoardCard { id = c.key } else { id = "#\(others)"; others += 1 }
            guard v !== card, let from = before[id], from.origin != v.frame.origin else { continue }
            moves.append((v, from, v.frame))
        }
        let morph = BoardMorph(old: oldPic, new: newPic, oldSize: oldCard.frame.size, newSize: card.frame.size,
                               cutOld: cuts.old, cutNew: cuts.new, sameTail: cuts.sameTail)
        morph.frame = NSRect(x: card.frame.minX, y: card.frame.minY, width: card.frame.width, height: oldH)
        doc.addSubview(morph, positioned: .above, relativeTo: card)
        card.alphaValue = 0
        for m in moves { m.view.setFrameOrigin(m.from.origin) }
        let clock = MotionClock(Self.toggleDuration)
        let timer = Timer(timeInterval: 1.0 / 60, repeats: true) { [weak self] t in
            let p = clock.tick()
            let e = CGFloat(p < 0.5 ? 2 * p * p : 1 - pow(-2 * p + 2, 2) / 2)
            morph.progress = e
            morph.setFrameSize(NSSize(width: morph.frame.width, height: morph.height))
            for m in moves {
                m.view.setFrameOrigin(NSPoint(x: m.to.minX, y: m.from.minY + (m.to.minY - m.from.minY) * e))
            }
            self?.pane?.noteVisualChanged()
            if p >= 1 {
                t.invalidate()
                self?.motion = nil
                morph.removeFromSuperview()
                card.alphaValue = 1
            }
        }
        RunLoop.main.add(timer, forMode: .common)
        motion = timer
    }

    /// The card as it is drawn now.
    static func picture(of v: NSView) -> NSBitmapImageRep? {
        guard v.bounds.width > 0, v.bounds.height > 0, let rep = v.bitmapImageRepForCachingDisplay(in: v.bounds) else { return nil }
        v.cacheDisplay(in: v.bounds, to: rep)
        return rep
    }

    /// How tall the run of rows the two pictures share at the bottom is, in
    /// points (never more than what they do not share at the top leaves).
    static func sharedBottom(_ a: NSBitmapImageRep, _ b: NSBitmapImageRep) -> CGFloat {
        guard a.pixelsWide == b.pixelsWide, a.bytesPerRow == b.bytesPerRow, a.bitsPerPixel == b.bitsPerPixel,
              let pa = a.bitmapData, let pb = b.bitmapData, a.size.height > 0 else { return 0 }
        let row = a.bytesPerRow
        let ha = a.pixelsHigh, hb = b.pixelsHigh
        func same(_ i: Int, _ j: Int) -> Bool { memcmp(pa + i * row, pb + j * row, row) == 0 }
        var top = 0
        while top < min(ha, hb), same(top, top) { top += 1 }
        var bottom = 0
        while bottom < min(ha, hb) - top, same(ha - 1 - bottom, hb - 1 - bottom) { bottom += 1 }
        return CGFloat(bottom) * a.size.height / CGFloat(ha)
    }

    static let tabDuration: TimeInterval = 0.28
    /// How far the tasks of a tab come in from the side.
    static let tabShift: CGFloat = 56

    /// Another tab: its line slides under it, the tasks of the old tab move
    /// out to one side and fade while the new ones come in from the other,
    /// the side the tab lies on.
    private func switchTab(from old: Tab) {
        let tabs = header.tabs
        let before = header.underlineRect
        let outgoing = doc.subviews.filter { $0 !== header }
        rebuild()
        guard window != nil, !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion else { return }
        let dir: CGFloat = (tabs.firstIndex(of: tab) ?? 0) >= (tabs.firstIndex(of: old) ?? 0) ? 1 : -1
        let incoming = doc.subviews.filter { $0 !== header }.map { ($0, $0.frame.origin.x) }
        for v in outgoing { doc.addSubview(v, positioned: .below, relativeTo: header) }
        let outs = outgoing.map { ($0, $0.frame.origin.x) }
        header.slide(from: before, progress: 0)
        func frame(_ e: CGFloat) {
            for (v, x) in incoming {
                v.setFrameOrigin(NSPoint(x: x + dir * Self.tabShift * (1 - e), y: v.frame.minY))
                v.alphaValue = e
            }
            for (v, x) in outs {
                v.setFrameOrigin(NSPoint(x: x - dir * Self.tabShift * e, y: v.frame.minY))
                v.alphaValue = 1 - e
            }
            header.slide(from: before, progress: e)
        }
        frame(0)
        let clock = MotionClock(Self.tabDuration)
        let timer = Timer(timeInterval: 1.0 / 60, repeats: true) { [weak self] t in
            guard let self else { t.invalidate(); return }
            let p = clock.tick()
            frame(CGFloat(1 - pow(1 - p, 3)))
            self.pane?.noteVisualChanged()
            if p >= 1 {
                t.invalidate()
                self.motion = nil
                outgoing.forEach { $0.removeFromSuperview() }
                self.header.slide(from: nil, progress: 1)
            }
        }
        RunLoop.main.add(timer, forMode: .common)
        motion = timer
    }

    override func layout() {
        super.layout()
        rebuildLayout()
    }

    override func resizeSubviews(withOldSize oldSize: NSSize) {
        super.resizeSubviews(withOldSize: oldSize)
        if oldSize.width != bounds.width || (showsEmpty && oldSize.height != bounds.height) { rebuild() } else { rebuildLayout() }
    }

    /// The tab shows its empty words, centred in the height of the note.
    private var showsEmpty = false

    // MARK: Building

    private static let side: CGFloat = 16
    private static let headerHeight: CGFloat = 8 + 44 + 14

    func rebuild() {
        let typing = window.flatMap { $0.firstResponder as? BoardReplyField }.flatMap { $0.isDescendant(of: self) ? $0 : nil }
        // Words selected in a message stay selected, with the keyboard for ⌘C.
        let old = texts()
        let pickedAt = old.firstIndex { $0.selectedRange().length > 0 }
        let picked = pickedAt.map { i in
            (words: old[i].string, range: old[i].selectedRange(), same: old[..<i].filter { $0.string == old[i].string }.count,
             keys: window?.firstResponder === old[i])
        }
        defer {
            if let picked {
                let same = texts().filter { $0.string == picked.words }
                if let text = same.indices.contains(picked.same) ? same[picked.same] : same.first {
                    text.setSelectedRange(picked.range)
                    if picked.keys { window?.makeFirstResponder(text) }
                }
            }
        }
        motion?.invalidate()
        motion = nil
        header.slide(from: nil, progress: 1)
        layer?.backgroundColor = paper.cgColor
        needsDisplay = true
        doc.subviews.forEach { $0.removeFromSuperview() }
        doc.addSubview(header)
        let look = self.look
        header.configure(tabs: [
            (.tasks, L("Tasks"), model.live.count),
            (.done, L("Done"), model.done.isEmpty ? nil : model.done.count),
            (.later, L("Later"), model.later.isEmpty ? nil : model.later.count),
        ] + model.sections.map { (.section($0.title), $0.title, $0.rows.count) } + [
            (.agent, L("Notes"), nil),
        ], current: tab, look: look)
        let width = max(200, bounds.width - Self.side * 2)
        // An empty tab says so in the middle of what is left of the note.
        let emptyHeight = max(140, bounds.height - Self.headerHeight - 40)
        func empty(_ words: String) -> NSView { BoardEmpty(words, width: width, height: emptyHeight, look: look) }
        var views: [NSView] = []
        switch tab {
        case .tasks:
            // Every task in a row, the board scrolls (Kostya 22.12: Show more
            // and Collapse went, the button was in the way).
            views += model.live.map { card($0, width: width, look: look) }
            if model.live.isEmpty { views.append(empty(L("No open tasks"))) }
        case .agent:
            if model.agentNotes.isEmpty { views.append(empty(L("No notes yet"))) }
            else { views += agentCards(width: width, look: look) }
        case .later:
            for r in model.later { views.append(card(r, width: width, look: look)) }
            if model.later.isEmpty { views.append(empty(L("Nothing put off"))) }
        case .done:
            for r in model.done { views.append(card(r, width: width, look: look)) }
            if model.done.isEmpty { views.append(empty(L("Nothing done yet"))) }
        case .section(let title):
            let rows = model.sections.first { $0.title == title }?.rows ?? []
            for r in rows { views.append(card(r, width: width, look: look)) }
            if rows.isEmpty { views.append(empty(L("Nothing here yet"))) }
        }
        showsEmpty = views.contains { $0 is BoardEmpty }
        var y: CGFloat = Self.headerHeight
        for v in views {
            v.setFrameOrigin(NSPoint(x: Self.side, y: y))
            doc.addSubview(v)
            y += v.frame.height + 8
        }
        doc.contentHeight = y + 24
        rebuildLayout()
        if let typing { window?.makeFirstResponder(typing.isDescendant(of: doc) ? typing : self) }
        updateMeterTimer()
        pane?.noteVisualChanged()
    }

    /// Gives the reply line the keyboard, the caret where it was, and brings
    /// the line up above the floating button.
    func focus(_ field: BoardReplyField) {
        guard window?.makeFirstResponder(field) == true else { return }
        revealCaret(of: field)
    }

    /// The task was opened by a click: the keyboard is in its reply line,
    /// the board stays where the opening leaves it. The first key brings the
    /// line into sight.
    private func focusOpened(_ field: BoardReplyField) { window?.makeFirstResponder(field) }

    /// Who takes the keyboard when the note becomes the active window: the
    /// open task's reply line, else the board itself. Never the note's text
    /// under the board: it is out of sight, and what was typed went into it.
    var keyTarget: NSView {
        guard let reply, reply.isDescendant(of: doc) else { return self }
        return reply
    }

    /// Words typed with the board itself in focus belong to the open task.
    override func keyDown(with event: NSEvent) {
        let mods = event.modifierFlags.intersection([.command, .control])
        guard mods.isEmpty, keyTarget !== self, let first = event.characters?.unicodeScalars.first,
              first.value >= 0x20, first.value != 0x7F, !(0xF700...0xF8FF).contains(first.value),
              window?.makeFirstResponder(keyTarget) == true else { return super.keyDown(with: event) }
        keyTarget.keyDown(with: event)
    }

    /// Scrolls the board so the caret's line stands in sight and clear of
    /// the floating button; the whole reply strip when it fits.
    func revealCaret(of field: BoardReplyField) {
        guard field.isDescendant(of: doc) else { return }
        let clip = scroll.contentView
        let floor = bounds.height
        let line = convert(field.caretLine.insetBy(dx: 0, dy: -BoardReplyField.room), from: field)
        let strip = convert(field.bounds, from: field)
        let wanted = strip.height <= floor - 24 ? strip : line
        var dy: CGFloat = 0
        if wanted.maxY + 12 > floor { dy = wanted.maxY + 12 - floor } else if wanted.minY < 0 { dy = wanted.minY }
        guard dy != 0 else { return }
        let maxY = max(0, doc.frame.height - clip.bounds.height)
        let to = NSPoint(x: 0, y: max(0, min(maxY, clip.bounds.origin.y + dy)))
        // A line or two with the typing; from further away it glides.
        guard abs(to.y - clip.bounds.origin.y) > 60, !isMoving, !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion else {
            clip.scroll(to: to)
            scroll.reflectScrolledClipView(clip)
            return
        }
        NSAnimationContext.runAnimationGroup { context in
            context.duration = 0.18
            context.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
            clip.animator().setBoundsOrigin(to)
        } completionHandler: { [weak self] in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.scroll.reflectScrolledClipView(self.scroll.contentView)
            }
        }
    }

    private func keepDraft(_ text: String?, of key: String) {
        drafts[key] = text
        if let id = pane?.noteID { BoardDrafts.shared.keep(text, note: id, task: key) }
    }

    private var draftsLoaded = false

    /// Answers left unsent before Qeepl went away: back in their tasks, the
    /// last one open with its words in sight.
    func loadDrafts() {
        guard !draftsLoaded, let id = pane?.noteID else { return }
        let keys = Set((model.live + model.later + model.sections.flatMap(\.rows)).map(\.key))
        guard !keys.isEmpty else { return }
        draftsLoaded = true
        let kept = BoardDrafts.shared.drafts(note: id)
        guard !kept.isEmpty else { return }
        for (key, draft) in kept {
            if keys.contains(key) { if drafts[key] == nil { drafts[key] = draft.text } }
            else { BoardDrafts.shared.keep(nil, note: id, task: key) }
        }
        let last = kept.filter { d in model.live.contains { $0.key == d.key } }.max { $0.value.at < $1.value.at }?.key
        if openKey == nil, let last { open(task: last) }
    }

    /// The open card grew with its reply line: it and the cards under it
    /// follow at once, as in any text being typed.
    private func grow(_ card: BoardCard, by delta: CGFloat) {
        let bottom = card.frame.maxY
        card.setFrameSize(NSSize(width: card.frame.width, height: card.frame.height + delta))
        for v in doc.subviews where v !== card && v !== header && v.frame.minY >= bottom - 1 {
            v.setFrameOrigin(NSPoint(x: v.frame.minX, y: v.frame.minY + delta))
        }
        doc.contentHeight += delta
        rebuildLayout()
        card.needsDisplay = true
        pane?.noteVisualChanged()
    }

    private func findReply(_ key: String) -> BoardReplyField? {
        func walk(_ v: NSView) -> BoardReplyField? {
            if let f = v as? BoardReplyField, f.taskKey == key { return f }
            for s in v.subviews { if let f = walk(s) { return f } }
            return nil
        }
        return walk(doc)
    }

    private func rebuildLayout() {
        header.frame = NSRect(x: Self.side, y: 0, width: max(0, bounds.width - Self.side * 2), height: Self.headerHeight)
        scroll.frame = bounds
        doc.frame = NSRect(x: 0, y: 0, width: scroll.contentSize.width, height: max(doc.contentHeight, scroll.contentSize.height))
    }

    /// The For the agent tab (0.4.419): a card per line with a path or an
    /// address, the other lines together as words, under their block's
    /// title when there are several blocks.
    private func agentCards(width: CGFloat, look: BoardLook) -> [NSView] {
        var views: [NSView] = []
        let blocks = model.agentBlocks
        for block in blocks {
            if blocks.count > 1, !block.title.isEmpty { views.append(BoardHeading(block.title, width: width, look: look)) }
            var words: [String] = []
            func flush() {
                guard !words.isEmpty else { return }
                views.append(BoardNotesCard(blocks: [NoteBoardModel.NotesBlock(title: "", lines: words)], width: width, look: look))
                words = []
            }
            for line in block.lines where !line.trimmingCharacters(in: .whitespaces).isEmpty {
                if let entry = BoardAgentEntry.read(line) {
                    flush()
                    views.append(BoardAgentCard(entry: entry, width: width, look: look))
                } else {
                    words.append(line)
                }
            }
            flush()
        }
        return views
    }

    private func card(_ r: NoteBoardModel.Row, width: CGFloat, look: BoardLook) -> BoardCard {
        let open = openKey == r.key
        let doneAt = tab == .done ? pane?.noteID.flatMap { NoteJournal.shared.doneAt(note: $0, key: r.task) } : nil
        let card = BoardCard(row: r, width: width, look: look, open: open, flat: tab == .done, doneAt: doneAt)
        card.onToggle = { [weak self] in
            guard let self else { return }
            self.pane?.enclosingCanvasWindow?.pressedInside()
            self.toggle(to: self.openKey == r.key ? nil : r.key)
            if self.openKey == r.key, let f = self.findReply(r.key) { self.focusOpened(f) }
        }
        card.onClose = { [weak self] in self?.close(r, failed: r.state == .failed) }
        if open {
            let field = reply.flatMap { $0.taskKey == r.key ? $0 : nil } ?? BoardReplyField(taskKey: r.key, draft: drafts[r.key] ?? "")
            reply = field
            let thread = BoardThread(row: r, width: width, look: look, reply: field,
                                     unclamped: unclamped, history: history.contains(r.key))
            thread.onHistory = { [weak self] in
                guard let self else { return }
                self.morphOpenCard {
                    if self.history.contains(r.key) { self.history.remove(r.key) } else { self.history.insert(r.key) }
                    self.rebuild()
                }
            }
            thread.onGrow = { [weak self, weak card] delta in if let card { self?.grow(card, by: delta) } }
            thread.onDraft = { [weak self] in self?.keepDraft($0, of: r.key) }
            thread.onSend = { [weak self] words in
                guard let self, let pane = self.pane else { return false }
                if let trouble = pane.replyForPerson(task: r.task, text: words, occurrence: r.occurrence) {
                    Toast.shared.show(L("Couldn't send the answer: %@", trouble), kind: .error, duration: 4)
                    return false
                }
                self.keepDraft(nil, of: r.key)
                self.morphNext = (r.key, Date().addingTimeInterval(2))
                return true
            }
            thread.onOption = { [weak self] n in
                guard let self, let pane = self.pane else { return }
                pane.enclosingCanvasWindow?.pressedInside()
                self.morphNext = (r.key, Date().addingTimeInterval(2))
                guard pane.chooseForPerson(task: r.task, number: n, occurrence: r.occurrence) else { return }
                // Answered, the task folds back to its row a moment later:
                // the question is done, and an open card with the options
                // left under the choice hid the tasks below it (17.12).
                DispatchQueue.main.asyncAfter(deadline: .now() + Self.foldAfterAnswer) { [weak self] in
                    guard let self, self.openKey == r.key, !self.isHidden else { return }
                    self.toggle(to: nil)
                }
            }
            thread.onMore = { [weak self] key in
                guard let self else { return }
                self.morphOpenCard(split: { $0.moreButtons[key]?.frame.minY }) {
                    if self.unclamped.contains(key) { self.unclamped.remove(key) } else { self.unclamped.insert(key) }
                    self.rebuild()
                }
            }
            card.attach(thread)
        }
        return card
    }

    // MARK: The estimate's fill moves while a task spins

    private func updateMeterTimer() {
        let spins = model.live.contains { $0.estimate?.since != nil }
        if spins, meterTimer == nil {
            meterTimer = Timer.scheduledTimer(withTimeInterval: 10, repeats: true) { [weak self] _ in
                MainActor.assumeIsolated {
                    guard let self, !self.visibleRect.isEmpty else { return }
                    func walk(_ v: NSView) {
                        if v is BoardCard || v is BoardStatus { v.needsDisplay = true }
                        if v is BoardCard { v.subviews.forEach { $0.needsDisplay = true } }
                        v.subviews.forEach(walk)
                    }
                    walk(self.doc)
                }
            }
        } else if !spins {
            meterTimer?.invalidate()
            meterTimer = nil
        }
    }

    // MARK: Right click: the note's card

    override func rightMouseDown(with event: NSEvent) {
        // Words the board draws itself (a task's title, a poll's option, a
        // card for the agent): the address in them.
        var v = doc.hitTest(doc.superview?.convert(event.locationInWindow, from: nil) ?? .zero)
        while let s = v, !(s is BoardWithLink), s !== doc { v = s.superview }
        if !showCard(for: event, text: nil, link: (v as? BoardWithLink)?.linkToCopy) { super.rightMouseDown(with: event) }
    }

    /// The note's card at the pointer, never macOS's menu: Cut, Copy and
    /// Paste for the text clicked in (a message, the reply line), then the
    /// note's own rows. The text under the board is not asked: it is hidden,
    /// and a path in it under the pointer would have offered to open a file.
    @discardableResult
    func showCard(for event: NSEvent, text: NSTextView?, link: URL? = nil) -> Bool {
        guard let pane, let w = pane.enclosingCanvasWindow, let controller = w.controller else { return false }
        let note = pane.textView
        let edit = text.map { [NoteTextView.editRows(for: $0)] } ?? []
        let under = text?.linkUnder(event.locationInWindow)
        let links = (under?.url ?? link).map { [LinkCard.rows($0)] } ?? []
        let card = controller.showRowsCard(links + edit + note.noteRows(window: w), for: event)
        if let text, let under { LinkCard.light(text, under.range, while: card) }
        return true
    }

    override func mouseDown(with event: NSEvent) {
        pane?.enclosingCanvasWindow?.pressedInside()
        window?.makeFirstResponder(self)
    }

    override var acceptsFirstResponder: Bool { true }
}

/// Colors of the board, all from the note's ink and the theme.
struct BoardLook {
    let ink: NSColor
    let dark: Bool

    private var tone: CGFloat { dark ? 1 : 0 }
    var dim: NSColor { ink.withAlphaComponent(0.62) }
    /// Words of a message: a step under the ink, as the simple view's.
    var body: NSColor { ink.withAlphaComponent(0.92) }
    var faint: NSColor { ink.withAlphaComponent(0.42) }
    var glass: NSColor { Palette.gray(tone, alpha: dark ? 0.045 : 0.035) }
    var glassHover: NSColor { Palette.gray(tone, alpha: dark ? 0.075 : 0.06) }
    var glassOpen: NSColor { Palette.gray(tone, alpha: dark ? 0.065 : 0.05) }
    var edge: NSColor { Palette.gray(tone, alpha: dark ? 0.07 : 0.08) }
    var edgeHover: NSColor { Palette.gray(tone, alpha: dark ? 0.13 : 0.14) }
    /// The edge of an outlined button under the pointer: the fill stays.
    var edgeChosen: NSColor { ink.withAlphaComponent(0.32) }
    var pill: NSColor { Palette.gray(tone, alpha: dark ? 0.08 : 0.07) }
    var pillHover: NSColor { Palette.gray(tone, alpha: dark ? 0.13 : 0.11) }
    /// Rows across a card that open or answer something: More, the earlier
    /// messages, a poll's options, the send button at rest.
    var row: NSColor { Palette.gray(tone, alpha: dark ? 0.05 : 0.04) }
    var rowHover: NSColor { Palette.gray(tone, alpha: dark ? 0.09 : 0.07) }
    var rowPressed: NSColor { Palette.gray(tone, alpha: dark ? 0.12 : 0.1) }
    var rowEdge: NSColor { Palette.gray(tone, alpha: dark ? 0.075 : 0.09) }
    /// The person's message, a strip as a prompt in the simple view.
    var strip: NSColor { Palette.gray(tone, alpha: dark ? 0.075 : 0.06) }
    /// The rule over the reply line.
    var rule: NSColor { Palette.gray(tone, alpha: dark ? 0.085 : 0.1) }
    /// The empty part of a time bar.
    var track: NSColor { ink.withAlphaComponent(0.14) }
    /// A glyph on a fill of the ink.
    /// The thin line under the tabs that parts them from the tasks.
    var tabLine: NSColor { Palette.gray(tone, alpha: dark ? 0.13 : 0.14) }
    /// The circles take the theme's primary: an open task a quiet ring of it.
    var ring: NSColor { primary.withAlphaComponent(0.6) }
    var primary: NSColor { Palette.primary(light: !dark) }
    var action: NSColor { Palette.action(light: !dark) }
    var secondary: NSColor { Palette.secondary(light: !dark) }
    var secondarySoft: NSColor { Palette.secondarySoft(light: !dark) }
    /// Paths, as the simple view and the note's text colour them.
    var code: NSColor { Palette.code.on(light: !dark) }
    var success: NSColor { Palette.success.on(light: !dark) }
    var error: NSColor { Palette.error.on(light: !dark) }
    var half: NSColor { primary }
    /// A failed task's circle while the pointer is on its row: white with a black cross, the other way round on light notes.
    var crossFill: NSColor { Palette.gray(tone) }
    var crossInk: NSColor { Palette.gray(1 - tone) }
    /// A glyph on a filled accent: dark, it reads on every theme's light fill.
    var onAccent: NSColor { Palette.onAccent }
}

/// The board's type: words of a message as big as a task's, with the
/// simple view's line height, so a thread reads like Claude's answers.
enum BoardType {
    static let body = NSFont.systemFont(ofSize: 17)
    static let lineHeight: CGFloat = 1.22
}

/// An empty tab: its words in the middle, a dash-dot line on each side
/// across the rest of the note.
final class BoardEmpty: NSView {
    private let words: String
    private let look: BoardLook
    override var isFlipped: Bool { true }

    init(_ words: String, width: CGFloat, height: CGFloat, look: BoardLook) {
        self.words = words
        self.look = look
        super.init(frame: NSRect(x: 0, y: 0, width: width, height: height))
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    override func draw(_ dirtyRect: NSRect) {
        let s = NSAttributedString(string: words, attributes: [.font: NSFont.systemFont(ofSize: 17), .foregroundColor: look.faint])
        let size = s.size()
        let x = (bounds.width - size.width) / 2, y = bounds.midY
        s.draw(at: NSPoint(x: x, y: y - size.height / 2))
        let line = NSBezierPath()
        line.move(to: NSPoint(x: 2, y: y))
        line.line(to: NSPoint(x: max(2, x - 18), y: y))
        line.move(to: NSPoint(x: min(bounds.width - 2, x + size.width + 18), y: y))
        line.line(to: NSPoint(x: bounds.width - 2, y: y))
        line.lineWidth = 1.5
        line.lineCapStyle = .round
        line.setLineDash([9, 6, 0.01, 6], count: 4, phase: 0)
        look.ink.withAlphaComponent(look.dark ? 0.2 : 0.22).setStroke()
        line.stroke()
    }
}

/// The open card while it changes height: the taller of its two pictures
/// down to the moving edge, and under the edge the tail the change pushes,
/// the old one fading into the new one (More turning into Less).
final class BoardMorph: NSView {
    private let old: NSImage
    private let new: NSImage
    private let oldSize: NSSize
    private let newSize: NSSize
    private let cutOld: CGFloat
    private let cutNew: CGFloat
    private let sameTail: Bool
    var progress: CGFloat = 0 { didSet { needsDisplay = true } }
    override var isFlipped: Bool { true }

    init(old: NSBitmapImageRep, new: NSBitmapImageRep, oldSize: NSSize, newSize: NSSize, cutOld: CGFloat, cutNew: CGFloat, sameTail: Bool) {
        self.old = NSImage(size: oldSize)
        self.old.addRepresentation(old)
        self.new = NSImage(size: newSize)
        self.new.addRepresentation(new)
        self.oldSize = oldSize
        self.newSize = newSize
        self.cutOld = cutOld
        self.cutNew = cutNew
        self.sameTail = sameTail
        super.init(frame: .zero)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    var cut: CGFloat { cutOld + (cutNew - cutOld) * progress }
    var height: CGFloat { oldSize.height + (newSize.height - oldSize.height) * progress }

    /// Rows `from`..<`to` of a picture (top-down points) at `y`.
    private func draw(_ image: NSImage, size: NSSize, from: CGFloat, to: CGFloat, at y: CGFloat, alpha: CGFloat) {
        guard to > from, alpha > 0 else { return }
        image.draw(in: NSRect(x: 0, y: y, width: size.width, height: to - from),
                   from: NSRect(x: 0, y: size.height - to, width: size.width, height: to - from),
                   operation: .sourceOver, fraction: alpha, respectFlipped: true, hints: nil)
    }

    override func draw(_ dirtyRect: NSRect) {
        let cut = self.cut
        if cutNew >= cutOld { draw(new, size: newSize, from: 0, to: cut, at: 0, alpha: 1) }
        else { draw(old, size: oldSize, from: 0, to: cut, at: 0, alpha: 1) }
        if sameTail {
            draw(new, size: newSize, from: cutNew, to: newSize.height, at: cut, alpha: 1)
        } else {
            // The new tail under the old one, which is gone by halfway:
            // never two words on top of each other at half strength.
            draw(new, size: newSize, from: cutNew, to: newSize.height, at: cut, alpha: 1)
            draw(old, size: oldSize, from: cutOld, to: oldSize.height, at: cut, alpha: max(0, 1 - 2 * progress))
        }
    }
}

final class BoardFlipped: NSView {
    var contentHeight: CGFloat = 0
    override var isFlipped: Bool { true }
}

/// The board scrolls only up and down: a sideways swipe on the trackpad
/// moved the whole board off its left edge.
final class BoardClip: NSClipView {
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
}

// MARK: - Pieces

/// A label that wraps to a width, `lines` at most (0: all).
enum BoardLabel {
    static func make(_ s: String, font: NSFont, color: NSColor, width: CGFloat, lines: Int = 0, lineHeight: CGFloat = 1) -> NSTextField {
        let f = NSTextField(wrappingLabelWithString: s)
        f.font = font
        f.textColor = color
        if lineHeight != 1 {
            let p = NSMutableParagraphStyle()
            p.lineHeightMultiple = lineHeight
            p.lineBreakMode = .byWordWrapping
            f.attributedStringValue = NSAttributedString(string: s, attributes: [.font: font, .foregroundColor: color, .paragraphStyle: p])
        }
        f.maximumNumberOfLines = lines
        f.lineBreakMode = .byWordWrapping
        f.cell?.truncatesLastVisibleLine = true
        f.isSelectable = false
        f.preferredMaxLayoutWidth = width
        f.drawsBackground = false
        f.isBordered = false
        let size = f.sizeThatFits(NSSize(width: width, height: .greatestFiniteMagnitude))
        f.frame = NSRect(x: 0, y: 0, width: width, height: ceil(size.height))
        return f
    }

    /// One line, cut with an ellipsis.
    static func line(_ s: String, font: NSFont, color: NSColor) -> NSTextField {
        let f = NSTextField(labelWithString: s)
        f.font = font
        f.textColor = color
        f.lineBreakMode = .byTruncatingTail
        f.cell?.truncatesLastVisibleLine = true
        f.isSelectable = false
        return f
    }
}

/// Anything pressed on the board: hover, press, the hand, one action.
class BoardButton: NSView {
    var action: (() -> Void)?
    var paint: ((BoardButton, NSRect) -> Void)?
    private(set) var hovered = false {
        didSet {
            guard hovered != oldValue else { return }
            needsDisplay = true
            watchHover()
            // A picture of the window made while the pointer was here must not show it later.
            if !isHiddenOrHasHiddenAncestor { enclosingCanvasWindow?.markPictureStale() }
            onHover?(hovered)
        }
    }
    private(set) var pressed = false { didSet { if pressed != oldValue { needsDisplay = true } } }
    var onHover: ((Bool) -> Void)?

    override var isFlipped: Bool { true }

    override init(frame: NSRect) {
        super.init(frame: frame)
        showsHandCursor()
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect],
                                       owner: self, userInfo: nil))
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    @objc(mouseEntered:) override func mouseEntered(with event: NSEvent) { hovered = true }
    @objc(mouseExited:) override func mouseExited(with event: NSEvent) { hovered = false; pressed = false }

    /// Where the pointer is on the screen; tests put it somewhere.
    static var pointer: () -> NSPoint = { NSEvent.mouseLocation }

    /// A tracking area misses the way out when the button goes away under a
    /// still pointer: the camera moves the note, the window turns into its
    /// picture while the canvas moves, a panel or the screenshot tool comes
    /// over it (15.12: a cross stayed on a task long after the pointer left).
    /// So while hovered, the button looks four times a second whether the
    /// pointer is really on it.
    private var hoverCheck: Timer?

    private func watchHover() {
        guard hovered else {
            hoverCheck?.invalidate()
            hoverCheck = nil
            return
        }
        guard hoverCheck == nil else { return }
        let t = Timer(timeInterval: 0.25, repeats: true) { [weak self] _ in self?.checkHover() }
        RunLoop.main.add(t, forMode: .common)
        hoverCheck = t
    }

    func checkHover() {
        guard hovered, !pointerIsOn else { return }
        hovered = false
        pressed = false
    }

    /// The pointer is on the button and nothing stands over it there.
    var pointerIsOn: Bool {
        guard let window, window.isVisible, !isHiddenOrHasHiddenAncestor else { return false }
        let screen = Self.pointer()
        let inWindow = window.convertPoint(fromScreen: screen)
        guard visibleRect.contains(convert(inWindow, from: nil)) else { return false }
        if NSApp.windows.contains(window),
           NSWindow.windowNumber(at: screen, belowWindowWithWindowNumber: 0) != window.windowNumber { return false }
        guard let content = window.contentView else { return false }
        let hit = content.hitTest(content.superview?.convert(inWindow, from: nil) ?? inWindow)
        return hit.map { $0 === self || $0.isDescendant(of: self) } ?? false
    }

    /// A button made under a still pointer (the board rebuilt after a new
    /// task) lights at once: AppKit says nothing until the pointer moves.
    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if window == nil {
            hovered = false
            pressed = false
        } else if !hovered, pointerIsOn {
            hovered = true
        }
    }

    override func viewDidHide() {
        super.viewDidHide()
        checkHover()
    }

    override func mouseDown(with event: NSEvent) {
        enclosingCanvasWindow?.pressedInside()
        pressed = true
    }

    override func mouseUp(with event: NSEvent) {
        let inside = bounds.contains(convert(event.locationInWindow, from: nil))
        pressed = false
        if inside { action?() }
    }

    override func draw(_ dirtyRect: NSRect) { paint?(self, bounds) }

    /// Words over parts of the button, Qeepl's own (26.12, `HoverTip`; the
    /// button keeps them, so nothing freed is asked, as AppKit's tooltip
    /// owner was on 14.12).
    func addTip(_ words: String, in rect: NSRect, after delay: TimeInterval = 0) {
        addHoverTip(words, in: rect, after: delay)
    }
}

/// The title and the tabs under it. The tabs are words, not plates, so they
/// never read as more tasks: the chosen one is bold with a line under it, and
/// a thin line across the note parts the tabs from the tasks (0.4.416).
final class BoardHeader: NSView {
    var onTab: ((NoteBoardView.Tab) -> Void)?
    private var buttons: [BoardButton] = []
    private(set) var tabs: [NoteBoardView.Tab] = []
    private var current: NoteBoardView.Tab = .tasks
    private var look: BoardLook?
    private let line = BoardUnderline()
    /// The line on its way from the tab before: where it started, how far.
    private var sliding: (from: NSRect, progress: CGFloat)?
    static let underline: CGFloat = 3
    static let top: CGFloat = 8
    /// What each tab's words take: when they do not all fit in equal tabs,
    /// a tab gets room by its words ("For the agent" beside an agent's tab).
    private var naturals: [CGFloat] = []
    /// A tab's words come up under the pointer only when its tab cuts them
    /// short: a tip that repeats the words on the tab only gets in the way
    /// (26.12).
    private var labels: [String] = []

    override var isFlipped: Bool { true }

    func configure(tabs list: [(NoteBoardView.Tab, String, Int?)], current: NoteBoardView.Tab, look: BoardLook) {
        buttons.forEach { $0.removeFromSuperview() }
        self.look = look
        self.current = current
        tabs = list.map(\.0)
        line.color = look.ink
        needsDisplay = true
        labels = list.map(\.1)
        naturals = list.map { _, label, count in
            ceil(NSAttributedString(string: label + (count.map { "  \($0)" } ?? ""),
                                    attributes: [.font: NSFont.systemFont(ofSize: 17, weight: .semibold)]).size().width) + 24
        }
        buttons = list.map { item in
            let (tab, label, count) = item
            let b = BoardButton(frame: .zero)
            b.setAccessibilityLabel(label)
            b.action = { [weak self] in self?.onTab?(tab) }
            b.paint = { b, rect in
                let on = tab == current
                let words = NSMutableAttributedString(string: label, attributes: [
                    .font: NSFont.systemFont(ofSize: 17, weight: on ? .semibold : .regular),
                    .foregroundColor: on || b.hovered ? look.ink : look.dim])
                if let count {
                    words.append(NSAttributedString(string: "  \(count)", attributes: [
                        .font: NSFont.systemFont(ofSize: 17, weight: .medium), .foregroundColor: on ? look.ink.withAlphaComponent(0.7) : look.faint]))
                }
                let style = NSMutableParagraphStyle()
                style.lineBreakMode = .byTruncatingTail
                style.alignment = .center
                words.addAttribute(.paragraphStyle, value: style, range: NSRange(location: 0, length: words.length))
                let h = words.size().height
                words.draw(with: NSRect(x: 8, y: (rect.height - h) / 2, width: rect.width - 16, height: h),
                           options: [.usesLineFragmentOrigin, .truncatesLastVisibleLine])
            }
            addSubview(b, positioned: .below, relativeTo: line.superview === self ? line : nil)
            return b
        }
        if line.superview !== self { addSubview(line) }
        needsLayout = true
        layoutSubtreeIfNeeded()
    }

    /// Where the line stands under the current tab.
    private var target: NSRect {
        guard let i = tabs.firstIndex(of: current), i < buttons.count else { return .zero }
        let f = buttons[i].frame
        return NSRect(x: f.minX + 8, y: f.maxY - Self.underline, width: max(0, f.width - 16), height: Self.underline)
    }

    /// Where the line is drawn now, on its way or not.
    var underlineRect: NSRect { line.frame }

    /// Moves the line from `from` towards the current tab; nil puts it there.
    func slide(from: NSRect?, progress: CGFloat) {
        sliding = from.map { ($0, progress) }
        placeLine()
    }

    private func placeLine() {
        let to = target
        guard let s = sliding, s.from.width > 0, s.progress < 1 else { line.frame = to; return }
        let e = s.progress
        line.frame = NSRect(x: s.from.minX + (to.minX - s.from.minX) * e, y: to.minY,
                            width: s.from.width + (to.width - s.from.width) * e, height: to.height)
    }

    override func layout() {
        super.layout()
        let room = bounds.width
        let equal = buttons.isEmpty ? 0 : room / CGFloat(buttons.count)
        let fits = naturals.allSatisfy { $0 <= equal }
        let total = naturals.reduce(0, +)
        var x: CGFloat = 0
        for (i, b) in buttons.enumerated() {
            let w = fits || total <= 0 || i >= naturals.count ? equal : room * naturals[i] / total
            b.frame = NSRect(x: x, y: Self.top, width: w, height: 44)
            b.setHoverTip(i < naturals.count && i < labels.count && w + 0.5 < naturals[i] ? labels[i] : nil)
            x += w
        }
        placeLine()
    }

    override func draw(_ dirtyRect: NSRect) {
        guard let look, let first = buttons.first else { return }
        look.tabLine.setFill()
        NSRect(x: 0, y: first.frame.maxY - 1, width: bounds.width, height: 1).fill()
    }
}

/// The line under the current tab: a view of its own, so it can travel to
/// the next tab; drawn, so the window's picture has it too.
final class BoardUnderline: NSView {
    var color: NSColor = .clear { didSet { needsDisplay = true } }
    override var isFlipped: Bool { true }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
    override func draw(_ dirtyRect: NSRect) {
        color.setFill()
        NSBezierPath(roundedRect: bounds, xRadius: bounds.height / 2, yRadius: bounds.height / 2).fill()
    }
}

/// One task: a glass card with its row, and its thread under it once open.
final class BoardCard: NSView, BoardWithLink {
    var linkToCopy: URL? { LinkCard.first(in: row.task) }
    var onToggle: (() -> Void)?
    /// The cross the task's circle turns into was clicked.
    var onClose: (() -> Void)?
    private let row: NoteBoardModel.Row
    private let look: BoardLook
    private let open: Bool
    private let flat: Bool
    private let line: BoardButton
    private let circle: BoardCircle
    private var hovered = false { didSet { if hovered != oldValue { needsDisplay = true } } }
    static let rowHeight: CGFloat = 60
    var key: String { row.key }

    override var isFlipped: Bool { true }

    /// When a done task was finished, if Qeepl saw it happen.
    private let doneAt: Date?

    init(row: NoteBoardModel.Row, width: CGFloat, look: BoardLook, open: Bool, flat: Bool, doneAt: Date? = nil) {
        self.row = row
        self.doneAt = doneAt
        self.look = look
        self.open = open
        self.flat = flat
        line = BoardButton(frame: NSRect(x: 0, y: 0, width: width, height: Self.rowHeight))
        circle = BoardCircle(state: row.state, waits: row.waits, look: look)
        super.init(frame: NSRect(x: 0, y: 0, width: width, height: Self.rowHeight))
        wantsLayer = true
        // While it opens or closes, the thread under the row is cut by the
        // card's rounded edge.
        layer?.cornerRadius = 18
        layer?.masksToBounds = true
        line.action = { [weak self] in self?.onToggle?() }
        line.onHover = { [weak self] in self?.hovered = $0 }
        line.paint = { [weak self] b, rect in self?.paintRow(rect, pressed: b.pressed) }
        addSubview(line)
        circle.frame = NSRect(x: 16, y: (Self.rowHeight - 24) / 2, width: 24, height: 24)
        // Every task has two ways on: open it by its row, or close it by the
        // cross its circle turns into while the pointer is on the row.
        let cross = BoardCross(circle: circle, look: look)
        cross.action = { [weak self] in self?.onClose?() }
        line.addSubview(cross)
        line.onHover = { [weak self, weak cross] on in
            self?.hovered = on
            cross?.rowHovered = on
        }
        line.addTip(row.state == .failed && !flat ? L("Not done. Click to close the task")
                        : L("%@. Click to delete the task", Self.stateWords(row)),
                    in: circle.frame.insetBy(dx: -6, dy: -6), after: HoverTip.pause)
        if Self.showsDots(row) {
            let right = width - 14 - (row.estimate == nil ? 0 : 72 + 8)
            let w = Self.dotsWidth(row, look: look)
            let r = NSRect(x: right - w, y: (Self.rowHeight - 28) / 2, width: w, height: 28)
            line.addTip(Self.dotsWords(row), in: r.insetBy(dx: -4, dy: -4), after: HoverTip.pause)
        }
        // A name cut with "…" is whole in a tooltip; opening the task does
        // not give it more room.
        let words = titleRect(width: width)
        if titleWidth > words.width { line.addTip(row.task, in: words) }
    }

    private static let titleFont = NSFont.systemFont(ofSize: 17)
    private var titleWidth: CGFloat { ceil(NSAttributedString(string: row.task, attributes: [.font: Self.titleFont]).size().width) }

    /// The room for the task's name: from the circle (and the day, on Done)
    /// to the pills.
    private func titleRect(width: CGFloat) -> NSRect {
        var right = width - 14
        if row.estimate != nil { right -= 72 + 8 }
        if Self.showsDots(row) { right -= Self.dotsWidth(row, look: look) + 8 }
        let left = 16 + 24 + 12 + (flat ? Self.dateColumn + 14 : 0)
        return NSRect(x: left, y: 0, width: max(0, right - left), height: Self.rowHeight)
    }

    static let dateFont = NSFont.monospacedDigitSystemFont(ofSize: 15, weight: .regular)
    private static let dateFormat: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "d MMM, HH:mm"
        return f
    }()
    static func doneWords(_ date: Date) -> String { dateFormat.string(from: date) }
    /// As wide as the widest day and month, so the words of every row start
    /// at one place.
    static let dateColumn: CGFloat = {
        let base = DateComponents(calendar: Calendar(identifier: .gregorian), year: 2026, day: 28, hour: 20, minute: 0)
        return (1...12).map { m -> CGFloat in
            var c = base
            c.month = m
            guard let d = c.date else { return 0 }
            return ceil(NSAttributedString(string: doneWords(d), attributes: [.font: dateFont]).size().width)
        }.max() ?? 100
    }()

    /// The dots stand for a conversation: one message (the agent's report
    /// every task has) says nothing, so they show from two on, or while a
    /// poll or a question waits.
    static func showsDots(_ r: NoteBoardModel.Row) -> Bool {
        r.messages.count >= 2 || r.livePoll || r.waits
    }

    static func moreLabel(_ r: NoteBoardModel.Row, look: BoardLook) -> NSAttributedString? {
        let extra = r.messages.count - min(r.messages.count, 3)
        return extra > 0 ? NSAttributedString(string: "+\(extra)", attributes: [
            .font: NSFont.systemFont(ofSize: 13, weight: .semibold), .foregroundColor: look.ink.withAlphaComponent(0.85)]) : nil
    }

    static func dotsWidth(_ r: NoteBoardModel.Row, look: BoardLook) -> CGFloat {
        let dots = CGFloat(max(min(r.messages.count, 3), 1))
        return 20 + dots * 10 + (dots - 1) * 6 + (moreLabel(r, look: look).map { $0.size().width + 7 } ?? 0)
    }

    /// The dots' tooltip: what they count.
    static func dotsWords(_ r: NoteBoardModel.Row) -> String {
        let n = r.messages.count
        let count = n == 1 ? L("1 message") : L("%d messages", n)
        if r.waits { return count + ", " + L("waits for your answer") }
        return count + ", " + L("the last ones as dots: white is the agent, grey is you")
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    /// What the circle says, in words: its tooltip.
    static func stateWords(_ r: NoteBoardModel.Row) -> String {
        switch r.state {
        case .done: return L("Done")
        case .failed: return L("Not done")
        case .half: return L("Half done")
        case .working: return L("The agent is on it")
        case .later: return L("Put off")
        case .open: return r.waits ? L("Waits for you") : L("Open")
        }
    }

    private(set) weak var thread: BoardThread?

    func attach(_ thread: BoardThread) {
        self.thread = thread
        thread.setFrameOrigin(NSPoint(x: 0, y: Self.rowHeight))
        addSubview(thread)
        setFrameSize(NSSize(width: frame.width, height: Self.rowHeight + thread.frame.height))
    }

    override func draw(_ dirtyRect: NSRect) {
        let r = bounds.insetBy(dx: 0.5, dy: 0.5)
        let path = NSBezierPath(roundedRect: r, xRadius: 18, yRadius: 18)
        (open ? look.glassOpen : hovered ? look.glassHover : look.glass).setFill()
        path.fill()
        (open || hovered ? look.edgeHover : look.edge).setStroke()
        path.lineWidth = 1
        path.stroke()
    }

    private func paintRow(_ rect: NSRect, pressed: Bool) {
        var right = rect.width - 14
        func pill(_ width: CGFloat, fill: NSColor) -> NSRect {
            let r = NSRect(x: right - width, y: (rect.height - 28) / 2, width: width, height: 28)
            fill.setFill()
            NSBezierPath(roundedRect: r, xRadius: 14, yRadius: 14).fill()
            right = r.minX - 8
            return r
        }
        // The estimate: the same pill as the dots', and inside it a bar as
        // tall as a dot, filled as far as the time went. Filled edge to edge,
        // the pill read taller than the dots' one next to it.
        if let e = row.estimate {
            let r = pill(72, fill: look.pill)
            let bar = NSRect(x: r.minX + 10, y: r.midY - 5, width: r.width - 20, height: 10)
            look.track.setFill()
            NSBezierPath(roundedRect: bar, xRadius: 5, yRadius: 5).fill()
            let done = NSRect(x: bar.minX, y: bar.minY, width: max(bar.height, bar.width * CGFloat(e.fraction())), height: bar.height)
            // One colour, late or not: pink among green rows read as a fault.
            look.secondary.setFill()
            NSBezierPath(roundedRect: done, xRadius: 5, yRadius: 5).fill()
        }
        // The thread as dots: one per message, the last three; the rest a number.
        if Self.showsDots(row) {
            let shown = row.messages.suffix(3)
            let more = Self.moreLabel(row, look: look)
            let w = Self.dotsWidth(row, look: look)
            let r = pill(w, fill: row.waits ? look.action.withAlphaComponent(hovered ? 0.24 : 0.16) : hovered ? look.pillHover : look.pill)
            var x = r.minX + 10
            if let more {
                more.draw(at: NSPoint(x: x, y: r.midY - more.size().height / 2))
                x += more.size().width + 7
            }
            let list = shown.isEmpty ? [nil] : shown.map { Optional($0) }
            for (i, m) in list.enumerated() {
                let last = i == list.count - 1
                let color: NSColor = row.waits && last ? look.action
                    : m?.agent == true ? look.ink.withAlphaComponent(0.85)
                    : m?.web == true ? look.secondarySoft : look.ink.withAlphaComponent(0.4)
                color.setFill()
                NSBezierPath(ovalIn: NSRect(x: x, y: r.midY - 5, width: 10, height: 10)).fill()
                x += 16
            }
        }
        // The task's words, cut to the room left. On the Done tab the day and
        // time it was finished stand before them in a column of their own.
        if flat, let doneAt {
            let when = NSAttributedString(string: Self.doneWords(doneAt), attributes: [.font: Self.dateFont, .foregroundColor: look.ink])
            when.draw(at: NSPoint(x: 16 + 24 + 12, y: (rect.height - when.size().height) / 2))
        }
        let room = titleRect(width: rect.width)
        let style = NSMutableParagraphStyle()
        style.lineBreakMode = .byTruncatingTail
        let ink = row.state == .done || row.state == .later ? look.dim : look.ink
        let s = NSAttributedString(string: row.task, attributes: [.font: Self.titleFont, .foregroundColor: ink, .paragraphStyle: style])
        let h = s.size().height
        s.draw(with: NSRect(x: room.minX, y: (rect.height - h) / 2, width: room.width, height: h),
               options: [.usesLineFragmentOrigin, .truncatesLastVisibleLine])
    }
}

/// The circle of a task. With the pointer anywhere on the task's row it
/// turns white with a black cross: the task can be closed here. The pointer
/// on the circle itself dims it a little, the part that takes the click;
/// anywhere else on the row opens the task.
final class BoardCross: BoardButton {
    /// The pointer is on the task's row.
    var rowHovered = false { didSet { if rowHovered != oldValue { turn() } } }
    private let circle: BoardCircle

    init(circle: BoardCircle, look: BoardLook) {
        self.circle = circle
        super.init(frame: circle.frame.insetBy(dx: -6, dy: -6))
        circle.setFrameOrigin(NSPoint(x: 6, y: 6))
        addSubview(circle)
        onHover = { [weak self] _ in self?.turn() }
        paint = { [weak self] b, rect in
            guard b.hovered || self?.rowHovered == true else { return }
            let r = rect.insetBy(dx: 6, dy: 6)
            look.crossFill.withAlphaComponent(b.pressed ? 0.62 : b.hovered ? 0.78 : 1).setFill()
            NSBezierPath(ovalIn: r).fill()
            Lucide.draw("x", in: NSRect(x: r.midX - 7.5, y: r.midY - 7.5, width: 15, height: 15), lineWidth: 3, color: look.crossInk)
        }
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    private func turn() {
        circle.isHidden = hovered || rowHovered
        needsDisplay = true
    }
}

/// The task's state in a circle: empty, the agent's turning arc, waiting
/// for the person (the theme's action, solid), done, failed, half done.
final class BoardCircle: NSView {
    private let state: NoteBoardModel.State
    private let waits: Bool
    private let look: BoardLook
    private let arc = CAShapeLayer()

    init(state: NoteBoardModel.State, waits: Bool, look: BoardLook) {
        self.state = state
        self.waits = waits
        self.look = look
        super.init(frame: NSRect(x: 0, y: 0, width: 24, height: 24))
        wantsLayer = true
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    override func layout() {
        super.layout()
        guard state == .working, let layer else { return }
        if arc.superlayer == nil {
            arc.fillColor = nil
            arc.strokeColor = look.secondary.cgColor
            arc.lineWidth = 2
            arc.lineCap = .round
            layer.addSublayer(arc)
            let spin = CABasicAnimation(keyPath: "transform.rotation.z")
            spin.fromValue = 0
            spin.toValue = -CGFloat.pi * 2
            spin.duration = 1
            spin.repeatCount = .infinity
            arc.add(spin, forKey: "spin")
        }
        arc.frame = bounds
        arc.path = CGPath(ellipseIn: bounds.insetBy(dx: 1, dy: 1), transform: nil)
        arc.strokeEnd = 0.28
    }

    override func draw(_ dirtyRect: NSRect) {
        let r = bounds.insetBy(dx: 1, dy: 1)
        let ring = NSBezierPath(ovalIn: r)
        ring.lineWidth = 2
        func glyph(_ name: String, _ color: NSColor) {
            Lucide.draw(name, in: NSRect(x: bounds.midX - 7.5, y: bounds.midY - 7.5, width: 15, height: 15), lineWidth: 3, color: color)
        }
        switch state {
        case .done:
            look.success.setFill(); NSBezierPath(ovalIn: bounds).fill(); glyph("check", look.onAccent)
        case .failed:
            look.error.setFill(); NSBezierPath(ovalIn: bounds).fill(); glyph("x", Palette.ink)
        case .working:
            look.secondary.withAlphaComponent(0.25).setStroke(); ring.stroke()
        case .half:
            look.half.setStroke(); ring.stroke()
            NSGraphicsContext.saveGraphicsState()
            NSBezierPath(rect: NSRect(x: 0, y: 0, width: bounds.midX, height: bounds.height)).addClip()
            look.half.setFill(); NSBezierPath(ovalIn: r).fill()
            NSGraphicsContext.restoreGraphicsState()
        case .later:
            look.ring.setStroke(); ring.setLineDash([3, 3], count: 2, phase: 0); ring.stroke()
        case .open:
            if waits {
                look.action.setFill(); NSBezierPath(ovalIn: bounds).fill()
            } else {
                look.ring.setStroke(); ring.stroke()
            }
        }
    }
}

/// An open task, read as a document: the time while the agent is on it,
/// the earlier messages as one row over the thread, the agent's words with
/// no frame, the person's in a strip (as a prompt in Claude's simple view),
/// a poll as rows across the card with the agent's pick outlined and
/// named, and the reply line under a thin rule.
final class BoardThread: NSView {
    var onDraft: ((String) -> Void)?
    /// False when the answer could not be written: its words come back.
    var onSend: ((String) -> Bool)?
    /// The reply line grew or shrank by so much: the card and what stands under it follow.
    var onGrow: ((CGFloat) -> Void)?
    var onOption: ((Int) -> Void)?
    var onMore: ((String) -> Void)?
    var onHistory: (() -> Void)?
    /// The More or Less under each long message, by its key: where the card
    /// splits when that message opens or closes.
    private(set) var moreButtons: [String: NSView] = [:]
    let reply: BoardReplyField
    private let send: BoardButton
    private let look: BoardLook
    private var prompt = NSTextField(labelWithString: "")
    private var hasWords = false { didSet { if hasWords != oldValue { send.needsDisplay = true } } }
    /// The reply strip with one line in it.
    static let replyHeight: CGFloat = 64
    static let pad: CGFloat = 16
    static let gap: CGFloat = 12
    /// The pointer over the reply line: it lights up like every other thing
    /// on the board that takes a click.
    private(set) var replyHovered = false {
        didSet {
            guard replyHovered != oldValue else { return }
            prompt.textColor = replyHovered ? look.ink : look.dim
            reply.hovered = replyHovered
            needsDisplay = true
        }
    }
    private var replyArea: NSTrackingArea?

    override var isFlipped: Bool { true }

    init(row: NoteBoardModel.Row, width: CGFloat, look: BoardLook, reply: BoardReplyField, unclamped: Set<String>, history: Bool) {
        // The person's answer to the poll is the checked option, not a message of its own;
        // words of their own instead of an option are one more option, checked.
        var row = row
        var own: String?
        if row.answered, let chosen = row.chosen, let i = row.messages.indices.first(where: {
            $0 > row.pollAfter && !row.messages[$0].agent && row.messages[$0].text == chosen }) {
            row.messages.remove(at: i)
        } else if row.answered, row.chosen == nil, !row.options.isEmpty, row.messages.indices.contains(row.pollAfter + 1),
                  !row.messages[row.pollAfter + 1].agent, !row.messages[row.pollAfter + 1].web {
            own = row.messages.remove(at: row.pollAfter + 1).text
        }
        self.look = look
        self.reply = reply
        send = BoardButton(frame: NSRect(x: 0, y: 0, width: 40, height: 40))
        super.init(frame: NSRect(x: 0, y: 0, width: width, height: 0))
        let inner = width - 2 * Self.pad
        var y: CGFloat = 2
        func put(_ v: NSView, gap: CGFloat = Self.gap) {
            v.setFrameOrigin(NSPoint(x: Self.pad, y: y))
            addSubview(v)
            y += v.frame.height + gap
        }
        if let e = row.estimate { put(BoardStatus(estimate: e, width: inner, look: look)) }
        var start = NoteBoardModel.firstShown(row)
        // The poll stays with its question: shown, the question shows too.
        if !row.options.isEmpty, row.pollAfter >= 0, row.pollAfter == start - 1 { start = row.pollAfter }
        if !row.options.isEmpty, row.livePoll { start = min(start, max(0, row.pollAfter)) }
        if start > 0 {
            let title = history ? L("Hide earlier") : start == 1 ? L("1 earlier message") : L("%d earlier messages", start)
            put(BoardRowButton(title, icon: nil, open: history, width: inner, look: look) { [weak self] in self?.onHistory?() })
        }
        let first = history ? 0 : start
        var pollShown = row.options.isEmpty || row.pollAfter < first - 1
        func putPoll() {
            guard !pollShown else { return }
            pollShown = true
            put(BoardPoll(row.options, live: row.livePoll, recommended: row.recommended, chosen: row.chosen, own: own,
                          width: inner, look: look) { [weak self] n in self?.onOption?(n) })
        }
        if row.pollAfter < first { putPoll() }
        for i in first..<row.messages.count {
            defer { if i == row.pollAfter { putPoll() } }
            let m = row.messages[i]
            let key = row.key + "#\(i)"
            if m.agent {
                let open = unclamped.contains(key)
                let words = BoardMessage(m.text, width: inner, look: look, clamped: !open)
                put(words, gap: words.isLong ? 10 : Self.gap)
                if words.isLong {
                    let more = BoardRowButton(open ? L("Less") : L("More"), icon: nil, open: open, width: inner, look: look) { [weak self] in self?.onMore?(key) }
                    moreButtons[key] = more
                    put(more)
                }
            } else {
                put(BoardStrip(m, width: inner, look: look))
            }
        }
        if row.messages.isEmpty, row.options.isEmpty {
            put(BoardLabel.make(L("No messages yet."), font: BoardType.body, color: look.faint, width: inner))
        }
        putPoll()
        // The reply line, as Claude Code's own: a rule above it, ❯ and the words.
        let top = y + 2
        let mid = top + Self.replyHeight / 2
        prompt = BoardLabel.line("❯", font: .systemFont(ofSize: 17, weight: .semibold), color: look.dim)
        prompt.sizeToFit()
        prompt.frame.origin = NSPoint(x: Self.pad + 2, y: mid - prompt.frame.height / 2)
        addSubview(prompt)
        reply.wear(look)
        hasWords = !reply.string.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        reply.onChange = { [weak self] s in
            self?.onDraft?(s)
            self?.hasWords = !s.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        }
        reply.onSend = { [weak self] in self?.sendNow() }
        reply.onHeight = { [weak self] in self?.fitReply() }
        addSubview(reply)
        // Send is always there: a quiet circle while the line is empty,
        // filled with the theme's primary once there is something to send.
        send.setHoverTip(L("Send"), after: HoverTip.pause)
        send.action = { [weak self] in self?.sendNow() }
        send.paint = { [weak self] b, rect in
            let ready = self?.hasWords == true
            let r = (b.pressed ? rect.insetBy(dx: 1, dy: 1) : rect).insetBy(dx: 0.5, dy: 0.5)
            let path = NSBezierPath(ovalIn: r)
            if ready {
                (b.hovered ? look.primary.withAlphaComponent(0.86) : look.primary).setFill()
                path.fill()
            } else {
                (b.hovered ? look.rowHover : look.row).setFill()
                path.fill()
                (b.hovered ? look.edgeHover : look.rowEdge).setStroke()
                path.lineWidth = 1
                path.stroke()
            }
            let tint = ready ? look.onAccent : b.hovered ? look.ink : look.dim
            Lucide.draw("arrow-up", in: NSRect(x: rect.midX - 9, y: rect.midY - 9 - (b.hovered && !b.pressed ? 1 : 0), width: 18, height: 18), lineWidth: 2.2, color: tint)
        }
        addSubview(send)
        ruleY = top
        let strip = placeReply(width: width)
        setFrameSize(NSSize(width: width, height: top + strip))
    }

    /// The reply view fills its strip between ❯ and Send, so a click
    /// anywhere in it lands in the words. ❯ stays with the first line, Send
    /// with the last one.
    private func placeReply(width: CGFloat) -> CGFloat {
        let x = prompt.frame.maxX + 10
        let w = width - Self.pad - 40 - 12 - x
        let strip = max(Self.replyHeight, reply.height(for: w))
        reply.frame = NSRect(x: x, y: ruleY, width: w, height: strip)
        send.setFrameOrigin(NSPoint(x: width - Self.pad - 40, y: ruleY + strip - Self.replyHeight / 2 - 20))
        return strip
    }

    private func fitReply() {
        let old = frame.height
        let strip = placeReply(width: frame.width)
        guard ruleY + strip != old else { return }
        setFrameSize(NSSize(width: frame.width, height: ruleY + strip))
        updateTrackingAreas()
        needsDisplay = true
        onGrow?(ruleY + strip - old)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    private var ruleY: CGFloat = 0

    private var replyStrip: NSRect { NSRect(x: 0, y: ruleY, width: bounds.width, height: max(0, bounds.height - ruleY)) }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let a = replyArea { removeTrackingArea(a) }
        let a = NSTrackingArea(rect: replyStrip, options: [.mouseEnteredAndExited, .activeAlways], owner: self, userInfo: nil)
        addTrackingArea(a)
        replyArea = a
    }

    @objc(mouseEntered:) override func mouseEntered(with event: NSEvent) { replyHovered = true }
    @objc(mouseExited:) override func mouseExited(with event: NSEvent) { replyHovered = false }

    /// A click anywhere on the reply line puts the keyboard into it, the
    /// caret where the click points.
    override func mouseDown(with event: NSEvent) {
        guard replyStrip.contains(convert(event.locationInWindow, from: nil)) else { return super.mouseDown(with: event) }
        enclosingCanvasWindow?.pressedInside()
        window?.makeFirstResponder(reply)
        reply.placeCaret(atWindowPoint: event.locationInWindow)
    }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    private func sendNow() {
        let typed = reply.string
        let words = typed.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !words.isEmpty else { return }
        // Cleared first: the note's change may build the card anew right away.
        reply.set("")
        hasWords = false
        guard onSend?(words) != false else {
            reply.set(typed)
            hasWords = true
            return
        }
        fitReply()
    }

    override func draw(_ dirtyRect: NSRect) {
        if replyHovered {
            look.ink.withAlphaComponent(look.dark ? 0.04 : 0.035).setFill()
            replyStrip.fill()
        }
        (replyHovered ? look.edgeHover : look.rule).setFill()
        NSRect(x: 0, y: ruleY, width: bounds.width, height: 1).fill()
    }

    static func number(_ v: Double) -> String { v == v.rounded() ? String(Int(v)) : String(format: "%.1f", v) }
}

/// The reply line: Return sends, Shift+Return (Option, Control) is a new
/// line. Long words wrap and the line grows with them. A text view of its
/// own, not a text field: a field lives in the window's one shared editor,
/// so its caret and selection were gone as soon as another window took the
/// keyboard, and its one line slid under the edges. The board keeps the view
/// while the task is open and puts it into every card it builds anew, so
/// the caret, the selection and ⌘Z live through a rebuild.
final class BoardReplyField: PickableTextView, NSTextViewDelegate {
    let taskKey: String
    var onChange: ((String) -> Void)?
    var onSend: (() -> Void)?
    /// The words need more lines or fewer.
    var onHeight: (() -> Void)?
    private var faint = Palette.gray(0.5)
    private let typingUndo = UndoManager()
    static let font = NSFont.systemFont(ofSize: 17)
    /// One line of words and the room around it: the whole reply strip.
    static let lineHeight: CGFloat = 24
    static let room: CGFloat = 20

    init(taskKey: String, draft: String = "") {
        self.taskKey = taskKey
        let storage = NSTextStorage(), layout = SimpleLayoutManager(), container = NSTextContainer()
        storage.addLayoutManager(layout)
        container.lineFragmentPadding = 0
        container.widthTracksTextView = true
        layout.addTextContainer(container)
        ownStorage = storage
        super.init(frame: .zero, textContainer: container)
        layout.selectionOwner = self
        isRichText = false
        importsGraphics = false
        allowsUndo = true
        drawsBackground = false
        isVerticallyResizable = false
        isHorizontallyResizable = false
        isAutomaticQuoteSubstitutionEnabled = false
        isAutomaticDashSubstitutionEnabled = false
        isAutomaticSpellingCorrectionEnabled = false
        isAutomaticTextReplacementEnabled = false
        textContainerInset = NSSize(width: 0, height: Self.room)
        delegate = self
        string = draft
        setSelectedRange(NSRange(location: (draft as NSString).length, length: 0))
    }

    private let ownStorage: NSTextStorage

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    /// The note's ink; asked again at every rebuild, the theme may have changed.
    func wear(_ look: BoardLook) {
        faint = look.faint
        let p = NSMutableParagraphStyle()
        p.minimumLineHeight = Self.lineHeight
        p.maximumLineHeight = Self.lineHeight
        // The letters in the middle of their line, not at its foot.
        let natural = Self.font.ascender - Self.font.descender
        let lift = max(0, (Self.lineHeight - natural) / 2)
        let attributes: [NSAttributedString.Key: Any] = [.font: Self.font, .foregroundColor: look.ink, .paragraphStyle: p, .baselineOffset: lift]
        typingAttributes = attributes
        defaultParagraphStyle = p
        textStorage?.setAttributes(attributes, range: NSRange(location: 0, length: textStorage?.length ?? 0))
        insertionPointColor = look.ink
        selectedTextAttributes = [.backgroundColor: Palette.selection(light: !look.dark)]
        needsDisplay = true
    }

    /// As tall as its words in `width`, one line at least.
    func height(for width: CGFloat) -> CGFloat {
        if frame.width != width { setFrameSize(NSSize(width: width, height: frame.height)) }
        guard let lm = layoutManager, let tc = textContainer else { return Self.lineHeight + 2 * Self.room }
        lm.ensureLayout(for: tc)
        return max(Self.lineHeight, ceil(lm.usedRect(for: tc).height)) + 2 * Self.room
    }

    /// New words put in by the board, not typed: an answer sent, or given back.
    func set(_ words: String) {
        string = words
        setSelectedRange(NSRange(location: (words as NSString).length, length: 0))
        typingUndo.removeAllActions()
        needsDisplay = true
    }

    /// The caret where a click beside the words points.
    func placeCaret(atWindowPoint p: NSPoint) {
        setSelectedRange(NSRange(location: characterIndexForInsertion(at: convert(p, from: nil)), length: 0))
    }

    /// The line the caret stands in, in the view's own points.
    var caretLine: NSRect {
        guard let lm = layoutManager, let tc = textContainer else { return bounds }
        lm.ensureLayout(for: tc)
        let at = selectedRange().location, length = (string as NSString).length
        var line = at >= length ? lm.extraLineFragmentRect : .zero
        if line.isEmpty, length > 0 {
            line = lm.lineFragmentRect(forGlyphAt: lm.glyphIndexForCharacter(at: min(at, length - 1)), effectiveRange: nil)
        }
        if line.isEmpty { line = NSRect(x: 0, y: 0, width: bounds.width, height: Self.lineHeight) }
        return line.offsetBy(dx: textContainerOrigin.x, dy: textContainerOrigin.y)
    }

    // MARK: Keys

    func textView(_ textView: NSTextView, doCommandBy selector: Selector) -> Bool {
        switch selector {
        case #selector(NSResponder.insertNewline(_:)):
            if NSApp.currentEvent?.type == .keyDown, NSApp.currentEvent?.modifierFlags.contains(.shift) == true { newLine() } else { onSend?() }
        case #selector(NSResponder.insertNewlineIgnoringFieldEditor(_:)), #selector(NSResponder.insertLineBreak(_:)):
            newLine()
        case #selector(NSResponder.cancelOperation(_:)):
            window?.makeFirstResponder(board)
        case #selector(NSResponder.insertTab(_:)), #selector(NSResponder.insertBacktab(_:)):
            break
        default: return false
        }
        return true
    }

    func newLine() { insertText("\n", replacementRange: selectedRange()) }

    func undoManager(for view: NSTextView) -> UndoManager? { typingUndo }

    func textDidChange(_ notification: Notification) {
        onChange?(string)
        onHeight?()
        needsDisplay = true
        board?.revealCaret(of: self)
    }

    /// ⌘V with a picture (a screenshot) puts it into the answer as
    /// `[Image: <file>]`: the picture is saved next to the session and the
    /// agent reads the file. A plain text view has no Paste for a picture,
    /// so the key is taken here before the menu.
    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        let mods = event.modifierFlags.intersection([.command, .option, .control, .shift])
        if mods == .command, window?.firstResponder === self, InputSelection.isKey(event, "v", keyCode: 9), pastePictureMark() { return true }
        return super.performKeyEquivalent(with: event)
    }

    override func paste(_ sender: Any?) {
        if !pastePictureMark() { pasteAsPlainText(sender) }
    }

    private func pastePictureMark() -> Bool {
        guard let mark = Self.pastePicture(from: CopyTarget.pasteboard) else { return false }
        insertText(mark, replacementRange: selectedRange())
        return true
    }

    /// The mark for a picture on the pasteboard, nil when there is text to
    /// paste or no picture.
    static func pastePicture(from board: NSPasteboard, folder: URL = SessionStore.directory.appendingPathComponent("pictures")) -> String? {
        if let s = board.string(forType: .string), !s.isEmpty { return nil }
        if let urls = board.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL],
           let file = urls.first(where: { NSImage(contentsOf: $0) != nil }) {
            return "[Image: \(file.path)] "
        }
        guard let image = NSImage(pasteboard: board), let tiff = image.tiffRepresentation,
              let png = NSBitmapImageRep(data: tiff)?.representation(using: .png, properties: [:]) else { return nil }
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let stamp = ISO8601DateFormatter.shared.string(from: Date()).replacingOccurrences(of: ":", with: "-")
        let file = folder.appendingPathComponent("answer-\(stamp)-\(UUID().uuidString.prefix(4)).png")
        do { try png.write(to: file) } catch {
            Log.error("note", "could not save a pasted picture: \(error.localizedDescription)")
            return nil
        }
        return "[Image: \(file.path)] "
    }

    // MARK: Mouse

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func mouseDown(with event: NSEvent) {
        enclosingCanvasWindow?.pressedInside()
        board?.dropSelections(except: nil)
        super.mouseDown(with: event)
    }

    override func letGo() {
        super.letGo()
        if !isHeld { board?.textLetGo() }
    }

    override func rightMouseDown(with event: NSEvent) {
        if board?.showCard(for: event, text: self) != true { super.rightMouseDown(with: event) }
    }

    override func menu(for event: NSEvent) -> NSMenu? {
        board?.showCard(for: event, text: self) == true ? nil : super.menu(for: event)
    }

    var board: NoteBoardView? {
        var v = superview
        while let s = v, !(s is NoteBoardView) { v = s.superview }
        return v as? NoteBoardView
    }

    var hovered = false { didSet { if hovered != oldValue { needsDisplay = true } } }

    override func draw(_ dirtyRect: NSRect) {
        super.draw(dirtyRect)
        guard string.isEmpty, !hasMarkedText() else { return }
        let words = NSAttributedString(string: L("Reply"), attributes: [
            .font: Self.font, .foregroundColor: hovered ? insertionPointColor.withAlphaComponent(0.62) : faint])
        words.draw(at: NSPoint(x: 0, y: Self.room + (Self.lineHeight - words.size().height) / 2))
    }
}

/// The time of a task at work, at the top of its thread: the agent's
/// turning arc, "In work", how far into the estimate, and a bar under it
/// in the colours of the row's.
final class BoardStatus: NSView {
    private let estimate: TaskEstimate
    private let look: BoardLook
    static let font = NSFont.systemFont(ofSize: 16, weight: .semibold)
    override var isFlipped: Bool { true }

    init(estimate: TaskEstimate, width: CGFloat, look: BoardLook) {
        self.estimate = estimate
        self.look = look
        // No spinner of its own: the task's circle right above already turns.
        super.init(frame: NSRect(x: 0, y: 0, width: width, height: 34))
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    override func draw(_ dirtyRect: NSRect) {
        let label = NSAttributedString(string: L("In work"), attributes: [.font: Self.font, .foregroundColor: look.ink])
        label.draw(at: NSPoint(x: 0, y: 11 - label.size().height / 2))
        let minutes = Int((estimate.elapsed() / 60).rounded())
        let words = L("%d of %@–%@ min", minutes, BoardThread.number(estimate.from), BoardThread.number(estimate.to))
        let detail = NSAttributedString(string: words, attributes: [
            .font: NSFont.monospacedDigitSystemFont(ofSize: 16, weight: .regular), .foregroundColor: look.dim])
        detail.draw(at: NSPoint(x: bounds.width - detail.size().width, y: 11 - detail.size().height / 2))
        let bar = NSRect(x: 0, y: 30, width: bounds.width, height: 4)
        look.track.setFill()
        NSBezierPath(roundedRect: bar, xRadius: 2, yRadius: 2).fill()
        look.secondary.setFill()
        NSBezierPath(roundedRect: NSRect(x: 0, y: bar.minY, width: max(4, bar.width * CGFloat(estimate.fraction())), height: 4),
                     xRadius: 2, yRadius: 2).fill()
    }
}

/// A row across the card that opens or closes something. The earlier
/// messages and More or Less are this one button, so every such row comes
/// in the same words, size and colour; its icons play on hover. It has no
/// fill of its own, only the edge, which brightens under the pointer: the
/// gray rows under it are poll options, and More must not read as one more
/// of them (Kostya, 11.12).
final class BoardRowButton: BoardButton {
    static let height: CGFloat = 48
    static let font = NSFont.systemFont(ofSize: 16)
    let title: String
    private var icons: [LucideIconView] = []

    init(_ title: String, icon: String?, open: Bool, width: CGFloat, look: BoardLook, action: @escaping () -> Void) {
        self.title = title
        super.init(frame: NSRect(x: 0, y: 0, width: width, height: Self.height))
        self.action = action
        var textX: CGFloat = 14
        if let icon, let v = LucideIconView(name: icon, size: 18, tint: look.dim) {
            v.frame = NSRect(x: 14, y: (Self.height - 18) / 2, width: 18, height: 18)
            addSubview(v)
            icons.append(v)
            textX = 14 + 18 + 12
        }
        if let v = LucideIconView(name: open ? "chevron-up" : "chevron-down", size: 18, tint: look.faint) {
            v.frame = NSRect(x: width - 14 - 18, y: (Self.height - 18) / 2, width: 18, height: 18)
            addSubview(v)
            icons.append(v)
        }
        onHover = { [weak self] on in if on { self?.icons.forEach { $0.play() } } }
        paint = { b, rect in
            let r = rect.insetBy(dx: 0.5, dy: 0.5)
            let path = NSBezierPath(roundedRect: r, xRadius: 12, yRadius: 12)
            if b.pressed {
                look.rowHover.setFill()
                path.fill()
            }
            // Under the pointer only the edge brightens (Kostya, 11.12): no fill.
            (b.hovered ? look.edgeChosen : look.edgeHover.withAlphaComponent(look.edgeHover.alphaComponent * 0.8)).setStroke()
            path.lineWidth = 1
            path.stroke()
            let s = NSAttributedString(string: title, attributes: [.font: Self.font, .foregroundColor: b.hovered ? look.ink : look.dim])
            s.draw(at: NSPoint(x: textX, y: (rect.height - s.size().height) / 2))
        }
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }
}

/// Words of a message in the board's type, links and paths as in the For
/// the agent tab: selectable, links open. A long one closed is the same
/// text with only its first four lines laid out, fading out.
final class BoardMessage: NSView {
    static let shownLines = 4
    private(set) var isLong = false
    private let storage = NSTextStorage()
    private let layout = SimpleLayoutManager()
    private let container = NSTextContainer()
    override var isFlipped: Bool { true }

    init(_ words: String, width: CGFloat, look: BoardLook, clamped: Bool, color: NSColor? = nil) {
        super.init(frame: NSRect(x: 0, y: 0, width: width, height: 0))
        let p = NSMutableParagraphStyle()
        p.lineHeightMultiple = BoardType.lineHeight
        let s = NSMutableAttributedString(string: words, attributes: [.font: BoardType.body, .foregroundColor: color ?? look.body, .paragraphStyle: p])
        BoardNotesCard.paint(s, look: look)
        storage.setAttributedString(s)
        storage.addLayoutManager(layout)
        container.lineFragmentPadding = 0
        container.size = NSSize(width: width, height: .greatestFiniteMagnitude)
        layout.addTextContainer(container)
        layout.ensureLayout(for: container)
        var lineBottoms: [CGFloat] = []
        layout.enumerateLineFragments(forGlyphRange: layout.glyphRange(for: container)) { rect, _, _, _, _ in
            lineBottoms.append(rect.maxY)
        }
        isLong = lineBottoms.count > Self.shownLines
        let clamps = isLong && clamped
        let height = clamps ? ceil(lineBottoms[Self.shownLines - 1]) : ceil(layout.usedRect(for: container).height)
        // Set back once measured: a closed message lays out no more than it shows.
        if clamps { container.maximumNumberOfLines = Self.shownLines }
        let text = BoardTextView(frame: NSRect(x: 0, y: 0, width: width, height: height), textContainer: container)
        text.isVerticallyResizable = false
        text.isHorizontallyResizable = false
        text.isEditable = false
        text.isSelectable = true
        text.drawsBackground = false
        text.textContainerInset = .zero
        text.linkTextAttributes = [.foregroundColor: look.secondary, .underlineStyle: NSUnderlineStyle.single.rawValue,
                                   .cursor: NSCursor.pointingHand]
        text.selectedTextAttributes = [.backgroundColor: Palette.selection(light: !look.dark)]
        layout.selectionOwner = text
        text.fades = clamps
        text.setFrameSize(NSSize(width: width, height: height))
        addSubview(text)
        setFrameSize(NSSize(width: width, height: height))
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }
}

/// Something on the board that draws its words itself and may have an address in them.
protocol BoardWithLink: NSView {
    var linkToCopy: URL? { get }
}

/// A message's words as a text view on the board: a press there makes the
/// note's window the active one, as anywhere else in it.
final class BoardTextView: PickableTextView {
    /// A closed message: its lines fade out over the last two.
    var fades = false

    override func draw(_ dirtyRect: NSRect) {
        guard fades, let cg = NSGraphicsContext.current?.cgContext else { return super.draw(dirtyRect) }
        cg.saveGState()
        cg.clip(to: bounds)
        cg.beginTransparencyLayer(auxiliaryInfo: nil)
        super.draw(dirtyRect)
        if let fade = CGGradient(colorsSpace: CGColorSpace(name: CGColorSpace.sRGB),
                                 colors: [Palette.shade.withAlphaComponent(0).cgColor, Palette.shade.cgColor] as CFArray,
                                 locations: [0, 1]) {
            cg.setBlendMode(.destinationOut)
            cg.drawLinearGradient(fade, start: CGPoint(x: 0, y: bounds.height * 0.5), end: CGPoint(x: 0, y: bounds.height), options: [])
        }
        cg.endTransparencyLayer()
        cg.restoreGState()
    }

    override func letGo() {
        super.letGo()
        if !isHeld { board?.textLetGo() }
    }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    private var board: NoteBoardView? {
        var v = superview
        while let s = v, !(s is NoteBoardView) { v = s.superview }
        return v as? NoteBoardView
    }

    override func rightMouseDown(with event: NSEvent) {
        if board?.showCard(for: event, text: self) != true { super.rightMouseDown(with: event) }
    }

    /// Control-click asks for a menu: the card instead.
    override func menu(for event: NSEvent) -> NSMenu? {
        board?.showCard(for: event, text: self) == true ? nil : super.menu(for: event)
    }

    override func mouseDown(with event: NSEvent) {
        enclosingCanvasWindow?.pressedInside()
        board?.dropSelections(except: self)
        window?.makeFirstResponder(self)
        super.mouseDown(with: event)
    }
}

/// The person's message: their words in a strip, as a prompt in Claude's
/// simple view. Someone from the shared page has their name over it.
final class BoardStrip: NSView {
    private let look: BoardLook
    override var isFlipped: Bool { true }

    init(_ m: NoteBoardModel.Message, width: CGFloat, look: BoardLook) {
        self.look = look
        super.init(frame: NSRect(x: 0, y: 0, width: width, height: 0))
        var y: CGFloat = 10
        if m.web {
            let who = BoardLabel.line(m.who, font: .systemFont(ofSize: 14, weight: .medium), color: look.dim)
            who.sizeToFit()
            who.frame.origin = NSPoint(x: 14, y: y)
            addSubview(who)
            y += who.frame.height + 4
        }
        let words = BoardMessage(m.text, width: width - 28, look: look, clamped: false, color: look.ink)
        words.setFrameOrigin(NSPoint(x: 14, y: y))
        addSubview(words)
        setFrameSize(NSSize(width: width, height: y + words.frame.height + 11))
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    override func draw(_ dirtyRect: NSRect) {
        look.strip.setFill()
        NSBezierPath(roundedRect: bounds, xRadius: 14, yRadius: 14).fill()
    }
}

/// A poll: its options as rows across the card. While it waits, the
/// agent's pick is gray like the rest, a star in the theme's primary in its
/// circle's place (Kostya, 11.12: no colored ring or fill); once
/// answered, the chosen one is checked and the rest go quiet, still there
/// to change the answer. Options numbered "1. …" show their number instead
/// of a circle, two to a line when there are many.
final class BoardPoll: NSView {
    override var isFlipped: Bool { true }

    static func numbered(_ options: [String]) -> Bool {
        options.count > 1 && options.allSatisfy { $0.range(of: #"^\d{1,2}[.)]\s"#, options: .regularExpression) != nil }
    }

    /// `own`: the person answered in words of their own; they stand under the
    /// options as one more, checked, the whole width.
    init(_ options: [String], live: Bool, recommended: String?, chosen: String?, own: String? = nil, width: CGFloat, look: BoardLook,
         pick: @escaping (Int) -> Void) {
        super.init(frame: NSRect(x: 0, y: 0, width: width, height: 0))
        let numbered = Self.numbered(options)
        let columns = numbered && options.count > 4 ? 2 : 1
        let gap: CGFloat = 8
        let w = (width - gap * CGFloat(columns - 1)) / CGFloat(columns)
        let buttons = options.enumerated().map { i, o in
            BoardOption(o, number: numbered ? i + 1 : nil, recommended: live && o == recommended,
                        picked: !live && o == chosen, quiet: !live && o != chosen, width: w, look: look) { pick(i + 1) }
        }
        var y: CGFloat = 0
        for start in stride(from: 0, to: buttons.count, by: columns) {
            let line = buttons[start..<min(start + columns, buttons.count)]
            let h = line.map(\.frame.height).max() ?? BoardRowButton.height
            for (k, b) in line.enumerated() {
                b.frame = NSRect(x: CGFloat(k) * (w + gap), y: y, width: w, height: h)
                addSubview(b)
            }
            y += h + gap
        }
        if let own {
            let b = BoardOption(own, number: nil, recommended: false, picked: true, quiet: false, inert: true, width: width, look: look) {}
            b.frame.origin = NSPoint(x: 0, y: y)
            addSubview(b)
            y += b.frame.height + gap
        }
        setFrameSize(NSSize(width: width, height: max(0, y - gap)))
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }
}

/// One option of a poll: the same row as More, with a circle (or its
/// number) before the words.
final class BoardOption: BoardButton, BoardWithLink {
    let title: String
    var linkToCopy: URL? { LinkCard.first(in: title) }

    /// A five-pointed star filling `rect`, its points slightly round.
    static func star(in rect: NSRect) -> NSBezierPath {
        let path = NSBezierPath()
        let c = NSPoint(x: rect.midX, y: rect.midY + rect.height * 0.04)
        let outer = rect.width / 2, inner = outer * 0.45
        for i in 0..<10 {
            let r = i % 2 == 0 ? outer : inner
            // Flipped view: the first point straight up is -y.
            let a = -CGFloat.pi / 2 + CGFloat(i) * .pi / 5
            let p = NSPoint(x: c.x + r * cos(a), y: c.y + r * sin(a))
            i == 0 ? path.move(to: p) : path.line(to: p)
        }
        path.close()
        path.lineJoinStyle = .round
        return path
    }

    /// The person's own answer: drawn as an option, but nothing to press.
    private var inert = false

    init(_ option: String, number: Int?, recommended: Bool, picked: Bool, quiet: Bool, inert: Bool = false, width: CGFloat, look: BoardLook,
         action: @escaping () -> Void) {
        let words = number == nil ? option : option.replacingOccurrences(of: #"^\d{1,2}[.)]\s+"#, with: "", options: .regularExpression)
        title = words
        let style = NSMutableParagraphStyle()
        style.lineHeightMultiple = 1.1
        // The agent's pick is a star in the circle's place, no word; a
        // numbered option keeps its number and has the star at its end.
        let tagStar = recommended && !picked && number != nil
        let tag: NSAttributedString? = nil
        // A picked option without a number draws no mark: its words start at
        // the edge, not after an empty place (10.12).
        let textX: CGFloat = number == nil && picked ? 16 : 14 + 20 + 12
        let textWidth = width - textX - 14 - (tag.map { $0.size().width + 12 } ?? 0) - (tagStar ? 16 + 12 : 0)
        let font = BoardRowButton.font
        let measure = NSAttributedString(string: words, attributes: [.font: font, .paragraphStyle: style])
        let textHeight = ceil(measure.boundingRect(with: NSSize(width: max(40, textWidth), height: .greatestFiniteMagnitude),
                                                   options: [.usesLineFragmentOrigin, .usesFontLeading]).height)
        super.init(frame: NSRect(x: 0, y: 0, width: width, height: max(BoardRowButton.height, textHeight + 24)))
        self.action = action
        self.inert = inert
        if quiet { alphaValue = 0.5 }
        onHover = { [weak self] on in if quiet { self?.alphaValue = on ? 0.8 : 0.5 } }
        paint = { b, rect in
            let hovered = b.hovered && !inert, pressed = b.pressed && !inert
            let r = rect.insetBy(dx: 0.5, dy: 0.5)
            let path = NSBezierPath(roundedRect: r, xRadius: 12, yRadius: 12)
            // The chosen one is filled with the theme's primary, nothing more:
            // no check, no ring.
            if picked {
                (hovered ? look.primary.withAlphaComponent(0.88) : look.primary).setFill()
                path.fill()
            } else {
                (pressed ? look.rowPressed : hovered ? look.rowHover : look.row).setFill()
                path.fill()
                (hovered ? look.edgeHover : look.rowEdge).setStroke()
                path.lineWidth = 1
                path.stroke()
            }
            let mark = NSRect(x: 14, y: rect.midY - 10, width: 20, height: 20)
            if let number {
                let n = NSAttributedString(string: "\(number)", attributes: [
                    .font: NSFont.monospacedDigitSystemFont(ofSize: 16, weight: .semibold),
                    .foregroundColor: picked ? look.onAccent : look.faint])
                n.draw(at: NSPoint(x: mark.midX - n.size().width / 2, y: mark.midY - n.size().height / 2))
                if tagStar {
                    look.primary.setFill()
                    Self.star(in: NSRect(x: rect.width - 14 - 16, y: rect.midY - 8, width: 16, height: 16)).fill()
                }
            } else if recommended && !picked {
                look.primary.setFill()
                Self.star(in: mark).fill()
            } else if !picked {
                let ring = NSBezierPath(ovalIn: mark.insetBy(dx: 1, dy: 1))
                ring.lineWidth = 2
                (hovered ? look.ink.withAlphaComponent(0.6) : look.ink.withAlphaComponent(0.38)).setStroke()
                ring.stroke()
            }
            let ink = picked ? look.onAccent : hovered ? look.ink : look.body
            let s = NSAttributedString(string: words, attributes: [.font: font, .foregroundColor: ink, .paragraphStyle: style])
            s.draw(with: NSRect(x: textX, y: rect.midY - textHeight / 2, width: textWidth, height: textHeight),
                   options: [.usesLineFragmentOrigin, .usesFontLeading])
            if let tag {
                tag.draw(at: NSPoint(x: rect.width - 14 - tag.size().width, y: rect.midY - tag.size().height / 2))
            }
        }
    }

    override func hitTest(_ point: NSPoint) -> NSView? { inert ? nil : super.hitTest(point) }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }
}

/// The agent's own notes (`%% … %%`): a flat glass card. Each block's
/// title a quiet label, its lines in the thread's words (17 pt, 1.22, as the
/// simple view reads), a paragraph apiece; paths in the code colour, links in
/// the link colour and pressed open. Selectable. The room above the first
/// line's letters and under the last one's is the same (09.12: TextKit's
/// line height left more air on top).
/// One line of a `%%` block read as a card of the For the agent tab
/// (0.4.419): what it points at, its name, the path or the address, and any
/// words after them. Lines without a path or an address stay words.
struct BoardAgentEntry: Equatable {
    enum Kind: Equatable { case file, folder, log, link }
    var title: String
    var value: String
    var rest: String
    var kind: Kind

    static let paths = try? NSRegularExpression(pattern: "(?<![\\w:/.])(~/|/)[^\\s,;«»\"'`]+")

    static func read(_ line: String) -> BoardAgentEntry? {
        let ns = line as NSString
        let all = NSRange(location: 0, length: ns.length)
        var found: (range: NSRange, kind: Kind)?
        if let links = try? NSDataDetector(types: NSTextCheckingResult.CheckingType.link.rawValue) {
            for m in links.matches(in: line, range: all) where ns.substring(with: m.range).lowercased().hasPrefix("http") {
                found = (m.range, .link)
                break
            }
        }
        if let m = paths?.firstMatch(in: line, range: all), found.map({ m.range.location < $0.range.location }) ?? true {
            var r = widened(m.range, in: ns)
            // A path in brackets or at a sentence's end keeps its own letters only.
            while r.length > 1, ").,:".contains(ns.substring(with: NSRange(location: NSMaxRange(r) - 1, length: 1))) { r.length -= 1 }
            found = (r, kind(ofPath: ns.substring(with: r)))
        }
        guard let found else { return nil }
        let value = ns.substring(with: found.range)
        var title = ns.substring(to: found.range.location).trimmingCharacters(in: .whitespaces)
        while let last = title.last, ":—–-(`".contains(last) {
            title.removeLast()
            title = title.trimmingCharacters(in: .whitespaces)
        }
        while let first = title.first, "-•*`".contains(first) {
            title.removeFirst()
            title = title.trimmingCharacters(in: .whitespaces)
        }
        if title.isEmpty {
            title = found.kind == .link ? (URL(string: value)?.host ?? value) : (value as NSString).lastPathComponent
        }
        var rest = ns.substring(from: NSMaxRange(found.range)).trimmingCharacters(in: .whitespaces)
        while let first = rest.first, "`—–".contains(first) {
            rest.removeFirst()
            rest = rest.trimmingCharacters(in: .whitespaces)
        }
        return BoardAgentEntry(title: title, value: value, rest: rest, kind: found.kind)
    }

    /// "~/Library/Application Support/…": a path with spaces in it is taken
    /// as far as it exists on disk, not cut at the first space.
    static func widened(_ r: NSRange, in ns: NSString) -> NSRange {
        let rest = ns.substring(from: r.location) as NSString
        var cuts = [rest.length]
        for i in 0..<rest.length where rest.character(at: i) == 32 { cuts.append(i) }
        for cut in cuts.sorted(by: >) where cut > r.length {
            var candidate = rest.substring(to: cut)
            while let last = candidate.last, ").,:;`".contains(last) { candidate.removeLast() }
            if NotePaths.exists((candidate as NSString).expandingTildeInPath).exists {
                return NSRange(location: r.location, length: (candidate as NSString).length)
            }
        }
        return r
    }

    static func kind(ofPath path: String) -> Kind {
        let full = (path as NSString).expandingTildeInPath
        if full.hasSuffix(".log") || full.contains("/Logs/") { return .log }
        let found = NotePaths.exists(full)
        if found.exists { return found.folder ? .folder : .file }
        return (full as NSString).pathExtension.isEmpty ? .folder : .file
    }

    /// The address without its scheme: what the eye reads.
    var shown: String {
        guard kind == .link else { return (value as NSString).abbreviatingWithTildeInPath }
        var v = value.replacingOccurrences(of: #"^https?://"#, with: "", options: .regularExpression)
        if v.hasSuffix("/") { v.removeLast() }
        return v
    }
}

/// A card of the For the agent tab, in the shape of a task's card: the
/// entry's name, the path or the address under it, no icon before them; on hover Copy and Open (Finder for a path), pills as tall as a
/// task's pills. A click on the card opens it too.
final class BoardAgentCard: BoardButton, BoardWithLink {
    static let height: CGFloat = 66
    let entry: BoardAgentEntry
    private let look: BoardLook
    private var pills: [BoardButton] = []

    init(entry: BoardAgentEntry, width: CGFloat, look: BoardLook) {
        self.entry = entry
        self.look = look
        super.init(frame: NSRect(x: 0, y: 0, width: width, height: Self.height))
        let open = entry.kind == .link
        var right = width - 14
        for (title, symbol, act) in [(open ? L("Open") : L("Finder"), open ? "square-arrow-out-up-right" : "folder", { [weak self] in self?.openEntry() }),
                                     (L("Copy"), "copy", { [weak self] in self?.copyEntry() })] as [(String, String, () -> Void)] {
            let pill = Self.pill(title, icon: symbol, look: look, action: act)
            pill.setFrameOrigin(NSPoint(x: right - pill.frame.width, y: (Self.height - pill.frame.height) / 2))
            right = pill.frame.minX - 6
            pill.alphaValue = 0
            addSubview(pill)
            pills.append(pill)
        }
        action = { [weak self] in self?.openEntry() }
        onHover = { [weak self] on in
            guard let self else { return }
            NSAnimationContext.runAnimationGroup { c in
                c.duration = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion ? 0 : 0.15
                for p in self.pills { p.animator().alphaValue = on ? 1 : 0 }
            }
        }
        paint = { [weak self] b, rect in self?.paintCard(rect, hovered: b.hovered) }
        setAccessibilityLabel(entry.title)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    /// A pill as tall and round as the dots' and the time's on a task's row.
    static func pill(_ title: String, icon name: String, look: BoardLook, action: @escaping () -> Void) -> BoardButton {
        let font = NSFont.systemFont(ofSize: 14, weight: .medium)
        let words = NSAttributedString(string: title, attributes: [.font: font])
        let width = ceil(9 + 15 + 6 + words.size().width + 11)
        let b = BoardButton(frame: NSRect(x: 0, y: 0, width: width, height: 28))
        b.wantsLayer = true
        b.action = action
        // Its line as thick as the 18 pt icons' beside it.
        let glyph = LucideIconView(name: name, size: 15, tint: look.ink.withAlphaComponent(0.85), lineWidth: 2.4)
        if let glyph {
            glyph.frame = NSRect(x: 9, y: 6.5, width: 15, height: 15)
            b.addSubview(glyph)
        }
        b.onHover = { on in if on { glyph?.play() } }
        b.paint = { b, rect in
            (b.hovered ? look.pillHover : look.pill).setFill()
            NSBezierPath(roundedRect: rect, xRadius: 14, yRadius: 14).fill()
            let s = NSAttributedString(string: title, attributes: [.font: font, .foregroundColor: b.hovered ? look.ink : look.ink.withAlphaComponent(0.85)])
            s.draw(at: NSPoint(x: 9 + 15 + 6, y: (rect.height - s.size().height) / 2))
        }
        b.setAccessibilityLabel(title)
        return b
    }

    private func paintCard(_ rect: NSRect, hovered: Bool) {
        let r = rect.insetBy(dx: 0.5, dy: 0.5)
        let path = NSBezierPath(roundedRect: r, xRadius: 18, yRadius: 18)
        (pressed ? look.glassOpen : hovered ? look.glassHover : look.glass).setFill()
        path.fill()
        (hovered ? look.edgeHover : look.edge).setStroke()
        path.lineWidth = 1
        path.stroke()
        let left: CGFloat = 18
        // The words keep their room under the pointer: ended before the pills,
        // a line a little too long for it was squeezed and the words moved
        // (10.12). Their end fades out under the pills instead.
        let width = max(0, rect.width - 16 - left)
        let fadeEnd = hovered ? (pills.map(\.frame.minX).min() ?? rect.width) - 8 : nil
        let ctx = NSGraphicsContext.current?.cgContext
        if fadeEnd != nil { ctx?.beginTransparencyLayer(auxiliaryInfo: nil) }
        let cut = NSMutableParagraphStyle()
        cut.lineBreakMode = .byTruncatingTail
        let title = NSAttributedString(string: entry.title, attributes: [.font: NSFont.systemFont(ofSize: 17), .foregroundColor: look.ink, .paragraphStyle: cut])
        let th = ceil(title.size().height)
        let sub = NSMutableAttributedString()
        let middle = NSMutableParagraphStyle()
        middle.lineBreakMode = .byTruncatingMiddle
        let subFont = NSFont.systemFont(ofSize: 15)
        sub.append(NSAttributedString(string: entry.shown, attributes: [
            .font: subFont, .foregroundColor: entry.kind == .link ? look.secondary : look.code]))
        if !entry.rest.isEmpty {
            let rest = NSMutableAttributedString(string: "  " + entry.rest, attributes: [.font: subFont, .foregroundColor: look.faint])
            if let paths = BoardAgentEntry.paths {
                for m in paths.matches(in: rest.string, range: NSRange(location: 0, length: rest.length)) {
                    rest.addAttribute(.foregroundColor, value: look.code, range: m.range)
                }
            }
            sub.append(rest)
        }
        sub.addAttribute(.paragraphStyle, value: entry.rest.isEmpty ? middle : cut, range: NSRange(location: 0, length: sub.length))
        let sh = ceil(sub.size().height)
        let top = (rect.height - th - 3 - sh) / 2
        title.draw(with: NSRect(x: left, y: top, width: width, height: th), options: [.usesLineFragmentOrigin, .truncatesLastVisibleLine])
        sub.draw(with: NSRect(x: left, y: top + th + 3, width: width, height: sh), options: [.usesLineFragmentOrigin, .truncatesLastVisibleLine])
        if let end = fadeEnd, let ctx {
            let fade: CGFloat = 32
            ctx.setBlendMode(.destinationOut)
            let clear = Palette.ink.withAlphaComponent(0).cgColor, solid = Palette.ink.cgColor
            if let g = CGGradient(colorsSpace: nil, colors: [clear, solid] as CFArray, locations: [0, 1]) {
                ctx.saveGState()
                ctx.clip(to: CGRect(x: end - fade, y: rect.minY, width: fade, height: rect.height))
                ctx.drawLinearGradient(g, start: CGPoint(x: end - fade, y: 0), end: CGPoint(x: end, y: 0), options: [])
                ctx.restoreGState()
            }
            ctx.setFillColor(solid)
            ctx.fill(CGRect(x: end, y: rect.minY, width: rect.maxX - end, height: rect.height))
            ctx.setBlendMode(.normal)
            ctx.endTransparencyLayer()
        }
    }

    func copyEntry() {
        let link = entry.kind == .link
        CopyTarget.put(link ? entry.value : (entry.value as NSString).expandingTildeInPath, said: link ? L("Link copied") : L("Path copied"))
    }

    var linkToCopy: URL? {
        entry.kind == .link ? URL(string: entry.value) : URL(fileURLWithPath: (entry.value as NSString).expandingTildeInPath)
    }

    static var opener: (BoardAgentEntry) -> Void = { entry in
        if entry.kind == .link, let url = URL(string: entry.value) {
            NSWorkspace.shared.open(url)
        } else {
            NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: (entry.value as NSString).expandingTildeInPath)])
        }
    }

    func openEntry() { Self.opener(entry) }
}

/// A quiet heading over a block's cards, when the note keeps more than one.
final class BoardHeading: NSView {
    private let words: NSAttributedString
    override var isFlipped: Bool { true }

    init(_ title: String, width: CGFloat, look: BoardLook) {
        words = NSAttributedString(string: title, attributes: [.font: NSFont.systemFont(ofSize: 14, weight: .semibold), .foregroundColor: look.dim])
        super.init(frame: NSRect(x: 0, y: 0, width: width, height: 30))
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    override func draw(_ dirtyRect: NSRect) { words.draw(at: NSPoint(x: 6, y: 8)) }
}

final class BoardNotesCard: NSView {
    private let look: BoardLook
    let text: BoardTextView
    static let pad: CGFloat = 18
    override var isFlipped: Bool { true }

    init(blocks: [NoteBoardModel.NotesBlock], width: CGFloat, look: BoardLook) {
        self.look = look
        let storage = NSTextStorage(), layout = SimpleLayoutManager(), container = NSTextContainer()
        storage.addLayoutManager(layout)
        layout.addTextContainer(container)
        text = BoardTextView(frame: .zero, textContainer: container)
        layout.selectionOwner = text
        super.init(frame: NSRect(x: 0, y: 0, width: width, height: 0))
        let inner = width - 2 * Self.pad
        text.selectedTextAttributes = [.backgroundColor: Palette.selection(light: !look.dark)]
        text.isEditable = false
        text.isSelectable = true
        text.drawsBackground = false
        text.isRichText = true
        text.textContainerInset = .zero
        text.textContainer?.lineFragmentPadding = 0
        text.textContainer?.widthTracksTextView = false
        text.textContainer?.containerSize = NSSize(width: inner, height: .greatestFiniteMagnitude)
        text.linkTextAttributes = [.foregroundColor: look.secondary, .underlineStyle: NSUnderlineStyle.single.rawValue,
                                   .cursor: NSCursor.pointingHand]
        text.textStorage?.setAttributedString(Self.words(blocks, look: look))
        addSubview(text)
        guard let lm = text.layoutManager, let tc = text.textContainer, lm.numberOfGlyphs > 0 else {
            setFrameSize(NSSize(width: width, height: 2 * Self.pad))
            return
        }
        lm.ensureLayout(for: tc)
        // The letters' own top and bottom: the first line's ascender, the last
        // line's descender, whatever room the line height put around them.
        let first = lm.lineFragmentRect(forGlyphAt: 0, effectiveRange: nil)
        let firstFont = text.textStorage?.attribute(.font, at: 0, effectiveRange: nil) as? NSFont ?? BoardType.body
        let top = first.minY + lm.location(forGlyphAt: 0).y - firstFont.ascender
        let lastGlyph = lm.numberOfGlyphs - 1
        let last = lm.lineFragmentRect(forGlyphAt: lastGlyph, effectiveRange: nil)
        let lastChar = lm.characterIndexForGlyph(at: lastGlyph)
        let lastFont = text.textStorage?.attribute(.font, at: lastChar, effectiveRange: nil) as? NSFont ?? BoardType.body
        let bottom = last.minY + lm.location(forGlyphAt: lastGlyph).y - lastFont.descender
        let used = lm.usedRect(for: tc)
        text.frame = NSRect(x: Self.pad, y: Self.pad - top, width: inner, height: ceil(max(used.height, bottom)))
        setFrameSize(NSSize(width: width, height: ceil(bottom - top + 2 * Self.pad)))
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    static func words(_ blocks: [NoteBoardModel.NotesBlock], look: BoardLook) -> NSAttributedString {
        let out = NSMutableAttributedString()
        for (i, block) in blocks.enumerated() {
            let label = NSMutableParagraphStyle()
            label.paragraphSpacingBefore = i == 0 ? 0 : 20
            label.paragraphSpacing = 8
            if !block.title.isEmpty {
                out.append(NSAttributedString(string: block.title + "\n", attributes: [
                    .font: NSFont.systemFont(ofSize: 14, weight: .semibold), .foregroundColor: look.dim, .paragraphStyle: label]))
            }
            for (n, line) in block.lines.enumerated() {
                let p = NSMutableParagraphStyle()
                p.lineHeightMultiple = BoardType.lineHeight
                p.paragraphSpacing = 6
                if block.title.isEmpty, n == 0, i > 0 { p.paragraphSpacingBefore = 20 }
                let words = NSMutableAttributedString(string: line, attributes: [
                    .font: BoardType.body, .foregroundColor: look.body, .paragraphStyle: p])
                paint(words, look: look)
                out.append(words)
                out.append(NSAttributedString(string: "\n", attributes: [.font: BoardType.body, .paragraphStyle: p]))
            }
        }
        if out.string.hasSuffix("\n") { out.deleteCharacters(in: NSRange(location: out.length - 1, length: 1)) }
        return out
    }

    /// Paths in the code colour, links as links, as the simple view has them;
    /// drawn without a text view, links keep the same colour and line.
    static func paint(_ words: NSMutableAttributedString, look: BoardLook) {
        let s = words.string as NSString
        let all = NSRange(location: 0, length: s.length)
        if let paths = try? NSRegularExpression(pattern: "(?<![\\w:/.])(~/|/)[^\\s,;«»\"']+") {
            for m in paths.matches(in: words.string, range: all) {
                words.addAttribute(.foregroundColor, value: Palette.code.on(light: !look.dark), range: m.range)
                // A right click copies it; "/usage" is a command, not a path.
                var r = m.range
                while r.length > 1, ".:)]".contains(s.substring(with: NSRange(location: NSMaxRange(r) - 1, length: 1))) { r.length -= 1 }
                let path = s.substring(with: r)
                if path.dropFirst(path.hasPrefix("~/") ? 2 : 1).contains("/") || SimpleMarkdown.existingFile(path) != nil {
                    words.addAttribute(.notePath, value: path, range: r)
                }
            }
        }
        if let links = try? NSDataDetector(types: NSTextCheckingResult.CheckingType.link.rawValue) {
            for m in links.matches(in: words.string, range: all) {
                // Web pages and mail only (26.12): any other is words.
                guard let url = OpenLink.markdown(m.url) else { continue }
                words.addAttributes([.link: url, .foregroundColor: look.secondary,
                                     .underlineStyle: NSUnderlineStyle.single.rawValue], range: m.range)
            }
        }
    }

    override func draw(_ dirtyRect: NSRect) {
        let path = NSBezierPath(roundedRect: bounds.insetBy(dx: 0.5, dy: 0.5), xRadius: 18, yRadius: 18)
        look.glass.setFill()
        path.fill()
        look.edge.setStroke()
        path.stroke()
    }
}
