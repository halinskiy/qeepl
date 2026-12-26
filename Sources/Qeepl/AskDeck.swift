import AppKit

/// Questions of agents in one place (0.4.196, "deck"):
/// a Claude that asks permission or a question and a note poll that waits
/// for the person become cards in the bottom left corner of the canvas. The
/// top card answers with a click: the option's digit goes to that terminal as
/// if typed there, a poll option is picked in its note like a click on it.
/// The person answers without flying between windows; the notification list
/// is not involved.
struct AskCard: Equatable {
    enum Kind: Equatable { case permission, question, poll, other }

    struct Option: Equatable {
        var number: Int
        var label: String
        var recommended = false
        /// Picking it hands the turn to the person's own words (Claude's
        /// "Type something", "No, and tell Claude what to do differently"):
        /// the camera goes to the window so they can type there.
        var needsWords = false
        var danger = false
    }

    var id: String
    var windowID: String
    var kind: Kind
    /// What the ✕ hides: this card with these answers. The
    /// same window asking anew, or a poll with new options, shows again.
    var dismissKey: String { id + "#" + options.map(\.label).joined(separator: "|") }
    var who: String
    var mac: String?
    var question: String
    var detail: [String] = []
    var options: [Option] = []
    /// Links the agent gave with a poll ("…/?v=4: eight worlds"): the
    /// options name things on that page, and without it the card loses its
    /// sense. Shown under the question, blue, and a click opens each.
    var links: [String] = []

    /// The links in the agent's words since the person last wrote, that is,
    /// in the words that came with these options. Three at most.
    static func links(in task: NoteText.Task) -> [String] {
        let since = task.thread.lastIndex { !$0.agent }.map { $0 + 1 } ?? 0
        let words = task.thread[since...].filter(\.agent).map(\.text).joined(separator: "\n")
        guard words.contains("http"),
              let detector = try? NSDataDetector(types: NSTextCheckingResult.CheckingType.link.rawValue) else { return [] }
        let ns = words as NSString
        var out: [String] = []
        for m in detector.matches(in: words, range: NSRange(location: 0, length: ns.length)) {
            let text = ns.substring(with: m.range)
            guard text.hasPrefix("http://") || text.hasPrefix("https://"), !out.contains(text) else { continue }
            out.append(text)
            if out.count == 3 { break }
        }
        return out
    }

    /// Whether the screen still asks what this card showed: the same
    /// question, command and answers. A digit sent after the screen moved on
    /// answered a question the person never saw (26.12).
    func stillAsked(in now: [AskCard]) -> Bool {
        now.contains { $0.windowID == windowID && $0.kind == kind && $0.question == question
            && $0.detail == detail && $0.options.map(\.label) == options.map(\.label) }
    }
}

/// Reads the prompt Claude Code draws at the bottom of its screen: a question
/// line, numbered options under it (`❯ 1. Yes`), and for a permission the
/// command above the question.
enum AskScreen {
    struct Prompt: Equatable {
        var question: String
        var detail: [String]
        var options: [AskCard.Option]
        var isPermission: Bool

    }

    private static let optionRegex = try! NSRegularExpression(pattern: #"^(?:[❯›>]\s*)?(\d{1,2})[.)]\s+(.+?)\s*$"#)
    private static let frame = CharacterSet(charactersIn: "│╭╮╰╯─┃┌┐└┘")
    private static let marks: [Character] = ["☐", "☒", "✔", "⎿", "●", "⏺", "✻", "✶", "·"]

    static func clean(_ row: String) -> String {
        row.trimmingCharacters(in: .whitespaces).trimmingCharacters(in: frame).trimmingCharacters(in: .whitespaces)
    }

    static func option(_ line: String) -> (Int, String)? {
        let ns = line as NSString
        guard let m = optionRegex.firstMatch(in: line, range: NSRange(location: 0, length: ns.length)),
              let n = Int(ns.substring(with: m.range(at: 1))) else { return nil }
        var label = ns.substring(with: m.range(at: 2))
        // A description in a column of its own on the same row.
        if let column = label.range(of: #"\s{2,}"#, options: .regularExpression) { label = String(label[..<column.lowerBound]) }
        if label.hasSuffix("(esc)") { label = String(label.dropLast(5)).trimmingCharacters(in: .whitespaces) }
        return (n, label)
    }

    /// The last run of options numbered 1, 2, 3… on these lines (descriptions
    /// may sit between them), read from the bottom; nil without one or without
    /// Claude's ❯ on one of them.
    static func optionRun(_ lines: [String], gap: Int = 4) -> [(line: Int, n: Int, label: String)]? {
        var run: [(line: Int, n: Int, label: String)] = []
        // Claude's menus always mark the selected option with ❯; a numbered
        // list in its answer above the input box has no such mark.
        var cursor = false
        for i in stride(from: lines.count - 1, through: 0, by: -1) {
            guard let (n, label) = option(lines[i]) else { continue }
            if lines[i].hasPrefix("❯") || lines[i].hasPrefix("›") { cursor = true }
            if let first = run.first {
                if n == first.n - 1, first.line - i <= gap {
                    run.insert((i, n, label), at: 0)
                } else if first.n == 1 {
                    break
                } else {
                    run = [(i, n, label)]
                }
            } else {
                run = [(i, n, label)]
            }
            if run.first?.n == 1 { break }
        }
        guard run.count >= 2, run.first?.n == 1, cursor else { return nil }
        return run
    }

    /// Claude's menu at the bottom of the screen: the row where its block
    /// begins (the rule over it; the top row when Claude scrolled its own
    /// question away, "↑ 3 more lines") and whether it is Claude's question.
    /// The question line itself need not be in sight.
    static func menu(_ rows: [String]) -> (top: Int, claudes: Bool, cut: Bool)? {
        let lines = rows.suffix(40).map(clean)
        let offset = rows.count - lines.count
        let first: Int
        let labels: [String]
        var whole = true
        if let run = optionRun(lines) ?? (selectHint(lines) ? optionRun(lines, gap: 12) : nil) {
            // Under Claude's hint line an option's description may run longer
            // than four rows (01.12, a window: four rows of words in a narrow window).
            first = run[0].line
            labels = run.map(\.label)
        } else if selectHint(lines) {
            whole = false
            // A question taller than the window: Claude scrolls even its first
            // options and the ❯ away (01.12), its hint line still says what it is.
            let options = lines.indices.compactMap { i in option(lines[i]).map { (i, $0.1) } }
            // No numbered option at all: not a question but a panel of the
            // person's own ("/export", "/theme", "/memory"), found by its
            // keys line and its upper rule (09.12: taken for a cut question,
            // it gave the whole window to the raw terminal).
            guard let firstOption = options.first else { return nil }
            first = firstOption.0
            labels = options.map(\.1)
        } else {
            return nil
        }
        let claudes = labels.contains { $0.hasPrefix("Type something") || $0.hasPrefix("Chat about this") }
        // A permission: "Yes" first, or Claude's "Do you want to proceed?"
        // right over the options.
        let asked = lines[..<first].last { !$0.isEmpty } ?? ""
        let permission = !claudes && (labels.first.map { $0.lowercased() == "yes" || $0.lowercased().hasPrefix("yes,") } ?? false
                                      || asked.hasPrefix("Do you want"))
        var top = offset + first - 1
        while top >= 0, !ClaudeScreen.isRule(rows[top]) { top -= 1 }
        // No rule above the options: Claude cut its question to the window's
        // height ("↑ 6 more lines" under the menu, "│ обеих играх?" above
        // it). What is left of it is not the question: the menu starts at its
        // options, and the simple view over those rows has the question whole.
        // A permission is not in the conversation: its command and its
        // question are only what Claude still shows of them, so its rows are
        // the terminal, the whole window, as in a plain one (17.12, Kostya's
        // window of 21 rows: only "1. Yes 2. No" were left in sight).
        if top < 0, whole { return permission ? (0, claudes, false) : (offset + first, claudes, true) }
        // Taller still, its first options scrolled away too: cut all the same.
        return (max(0, top), claudes, !whole)
    }

    /// "Enter to select · ↑/↓ to navigate · Esc to cancel" at the bottom, on
    /// one row or wrapped onto two: the line under Claude's question.
    static func selectHint(_ lines: [String]) -> Bool {
        let tail = lines.filter { !$0.isEmpty }.suffix(3).joined(separator: " ")
        // Claude Code 2.1.346 writes its keys small ("enter to select").
        return tail.range(of: "Enter to select", options: .caseInsensitive) != nil && tail.contains("to navigate")
    }

    /// The prompt on these screen rows, or nil when there is none.
    static func parse(_ rows: [String]) -> Prompt? {
        let lines = rows.suffix(40).map(clean)
        guard let run = optionRun(lines) else { return nil }
        var q = run[0].line - 1
        while q >= 0, lines[q].isEmpty { q -= 1 }
        guard q >= 0, option(lines[q]) == nil else { return nil }
        var question = lines[q]
        // What it asks about: the block right above the question (a command
        // and its description), without Claude's status marks and headers.
        var d = q - 1
        while d >= 0, lines[d].isEmpty { d -= 1 }
        var detail: [String] = []
        while d >= 0, !lines[d].isEmpty, detail.count < 3 {
            let l = lines[d]
            if let c = l.first, marks.contains(c) { break }
            detail.insert(l, at: 0)
            d -= 1
        }
        let first = run[0].label.lowercased()
        let permission = question.lowercased().contains("proceed") || question.lowercased().contains("make this edit")
            || first == "yes" || first.hasPrefix("yes,")
        if !permission, detail.count > 1 { detail = [] }
        // A question longer than the window is wide: all its rows, not the last one.
        if !permission {
            var w = q - 1
            while w >= 0, q - w < 6, !lines[w].isEmpty, option(lines[w]) == nil, !ClaudeScreen.isRule(lines[w]),
                  let c = lines[w].first, !marks.contains(c), !"❯›>".contains(c) {
                question = lines[w] + " " + question
                w -= 1
            }
        }
        let options = run.map { o -> AskCard.Option in
            let l = o.label.lowercased()
            return AskCard.Option(number: o.n, label: o.label,
                                  needsWords: l.hasPrefix("type something") || l.hasPrefix("chat about")
                                    || l.contains("tell claude what to do"),
                                  danger: l == "no" || l.hasPrefix("no,") || l.hasPrefix("no "))
        }
        return Prompt(question: question, detail: permission ? detail : [], options: options, isPermission: permission)
    }
}

// MARK: - The deck

/// Bottom left of the canvas: the oldest question on top, up to two more
/// peeking from behind. Passes every click outside the top card to the canvas.
final class AskDeckView: NSView {
    // Larger and airier ("слишком маленькие, сливаются с фоном").
    static let width: CGFloat = 440
    static let peek: CGFloat = 12

    var onPick: ((AskCard, AskCard.Option) -> Void)?
    var onOpen: ((AskCard) -> Void)?
    var onClose: ((AskCard) -> Void)?
    private(set) var cards: [AskCard] = []
    var topCard: AskCardView? { top }
    private var top: AskCardView?
    private var ghosts: [NSView] = []

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        isHidden = true
    }

    required init?(coder: NSCoder) { fatalError("not used") }

    override func hitTest(_ point: NSPoint) -> NSView? {
        guard let top, !isHidden else { return nil }
        let local = convert(point, from: superview)
        return top.frame.contains(local) ? super.hitTest(point) : nil
    }

    /// New contents; the same cards keep their view (and the hover on it).
    /// A top card that goes (answered elsewhere, the agent moved on) leaves
    /// with a motion, and the next one comes out of the stack (
    /// cards came and went in one frame).
    func show(_ new: [AskCard]) {
        if leaving != nil { pending = new; return }
        guard new != cards else { return }
        let old = cards
        cards = new
        if let top, new.first?.id != old.first?.id {
            leave(top, .away) { [weak self] in self?.rebuild(entering: Self.entrance(of: new.first, after: old)) }
            return
        }
        rebuild(entering: top == nil ? Self.entrance(of: new.first, after: old) : nil)
    }

    /// The top card leaves (answered: to the left; put away: down), then the
    /// next one comes forward.
    func dropTop(answered: Bool = true, then: @escaping () -> Void) {
        guard let card = top else { return then() }
        leave(card, answered ? .answered : .dismissed, then: then)
    }

    // MARK: Motion

    enum Entrance { case fresh, forward }
    enum Exit { case answered, dismissed, away }

    /// Fades only, when the Mac asks for less motion.
    static var reducedMotion: Bool { NSWorkspace.shared.accessibilityDisplayShouldReduceMotion }
    static let leaveDuration: TimeInterval = 0.24
    /// The answer stays lit this long before the card goes: you see what you picked.
    static let answerBeat: TimeInterval = 0.12

    private var leaving: AskCardView?
    private var pending: [AskCard]?
    /// Cards still fading out: the deck stays shown until they are gone.
    private var fadingCards = 0

    private static func entrance(of card: AskCard?, after old: [AskCard]) -> Entrance? {
        guard let card else { return nil }
        return old.dropFirst().contains { $0.id == card.id } ? .forward : .fresh
    }

    /// The next card starts coming forward halfway through the leave: one
    /// motion hands over to the other, no empty frame between them.
    private func leave(_ card: AskCardView, _ exit: Exit, then: @escaping () -> Void) {
        leaving = card
        top = nil
        fadingCards += 1
        let delay = exit == .answered ? Self.answerBeat : 0
        DispatchQueue.main.asyncAfter(deadline: .now() + delay) {
            Self.animateExit(card, exit)
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + delay + Self.leaveDuration * 0.5) { [weak self] in
            guard let self else { return }
            self.leaving = nil
            then()
            if let p = self.pending {
                self.pending = nil
                self.show(p)
            }
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + delay + Self.leaveDuration) { [weak self] in
            card.removeFromSuperview()
            guard let self else { return }
            self.fadingCards -= 1
            if self.top == nil, self.fadingCards == 0 { self.isHidden = true }
        }
    }

    /// `layer` scaled by `s` around its middle, then moved: layer-backed views
    /// keep their anchor at the corner, so a plain scale would pull it there.
    static func transform(_ size: NSSize, scale s: CGFloat = 1, dx: CGFloat = 0, dy: CGFloat = 0) -> CATransform3D {
        var t = CATransform3DMakeTranslation(size.width / 2 + dx, size.height / 2 + dy, 0)
        t = CATransform3DScale(t, s, s, 1)
        return CATransform3DTranslate(t, -size.width / 2, -size.height / 2, 0)
    }

    private static func animateExit(_ card: AskCardView, _ exit: Exit) {
        guard let layer = card.layer else { return }
        let size = card.bounds.size
        let to: CATransform3D
        switch exit {
        case .answered: to = transform(size, scale: 0.98, dx: -44)
        case .dismissed, .away: to = transform(size, scale: 0.96, dy: -14)
        }
        let move = CABasicAnimation(keyPath: "transform")
        move.toValue = NSValue(caTransform3D: reducedMotion ? CATransform3DIdentity : to)
        let fade = CABasicAnimation(keyPath: "opacity")
        fade.toValue = 0
        let group = CAAnimationGroup()
        group.animations = [move, fade]
        group.duration = leaveDuration
        group.timingFunction = CAMediaTimingFunction(controlPoints: 0.4, 0, 0.8, 0.4)
        group.fillMode = .forwards
        group.isRemovedOnCompletion = false
        layer.add(group, forKey: "leave")
    }

    /// A new card springs up from below; the next card of the stack comes
    /// forward from where its edge peeked.
    private func animateEntrance(_ card: AskCardView, _ entrance: Entrance) {
        guard let layer = card.layer else { return }
        let size = card.bounds.size
        let from: CATransform3D
        let fromOpacity: Float
        switch entrance {
        case .fresh:
            from = Self.transform(size, scale: 0.96, dy: -18)
            fromOpacity = 0
        case .forward:
            from = Self.transform(size, scale: (size.width - 20) / size.width, dy: Self.peek)
            fromOpacity = 0.7
        }
        let fade = CABasicAnimation(keyPath: "opacity")
        fade.fromValue = fromOpacity
        fade.toValue = 1
        fade.duration = 0.2
        fade.timingFunction = CAMediaTimingFunction(name: .easeOut)
        layer.add(fade, forKey: "enterFade")
        guard !Self.reducedMotion else { return }
        let spring = CASpringAnimation(keyPath: "transform")
        spring.fromValue = NSValue(caTransform3D: from)
        spring.toValue = NSValue(caTransform3D: CATransform3DIdentity)
        spring.mass = 1
        spring.stiffness = 280
        spring.damping = 22
        spring.duration = spring.settlingDuration
        layer.add(spring, forKey: "enterMove")
    }

    private func rebuild(entering: Entrance? = nil) {
        let ghostsBefore = ghosts.count
        ghosts.forEach { $0.removeFromSuperview() }
        ghosts = []
        guard let first = cards.first else {
            top?.removeFromSuperview()
            top = nil
            isHidden = fadingCards == 0
            return
        }
        isHidden = false
        let w = Self.width
        let card = top ?? AskCardView()
        card.configure(first, index: 1, count: cards.count)
        card.onPick = { [weak self, weak card] o in
            card?.markChosen(o)
            self?.onPick?(first, o)
        }
        card.onOpen = { [weak self] in self?.onOpen?(first) }
        card.onClose = { [weak self] in self?.onClose?(first) }
        let h = card.fittingHeight(width: w)
        let behind = min(2, cards.count - 1)
        setFrameSize(NSSize(width: w, height: h + CGFloat(behind) * Self.peek))
        // Ghosts: the cards behind, their top edge only.
        for n in stride(from: behind, through: 1, by: -1) {
            let g = NSView()
            g.wantsLayer = true
            g.layer?.backgroundColor = AskCardView.surface.cgColor
            g.layer?.cornerRadius = 22
            g.layer?.borderWidth = 1
            g.layer?.borderColor = Palette.ink.withAlphaComponent(0.08).cgColor
            g.alphaValue = 1 - 0.3 * CGFloat(n)
            let inset = CGFloat(n) * 10
            g.frame = NSRect(x: inset, y: CGFloat(n) * Self.peek, width: w - inset * 2, height: h)
            addSubview(g, positioned: .below, relativeTo: nil)
            ghosts.append(g)
            // A card joining the stack slides its edge out from behind.
            if n > ghostsBefore, entering == nil, let layer = g.layer {
                let rise = CABasicAnimation(keyPath: "transform")
                rise.fromValue = NSValue(caTransform3D: CATransform3DMakeTranslation(0, -Self.peek, 0))
                rise.toValue = NSValue(caTransform3D: CATransform3DIdentity)
                rise.duration = 0.3
                rise.timingFunction = CAMediaTimingFunction(controlPoints: 0.2, 0.9, 0.3, 1)
                layer.add(rise, forKey: "rise")
            }
        }
        card.frame = NSRect(x: 0, y: 0, width: w, height: h)
        card.alphaValue = 1
        if card.superview !== self { addSubview(card) }
        top = card
        if let entering { animateEntrance(card, entering) }
    }
}

/// One question: who asks, what, and the answers as quiet pills.
final class AskCardView: NSView {
    /// A right click on the card is its own: passed on, the terminal under
    /// the card answered it with its card.
    override func rightMouseDown(with event: NSEvent) {}
    var onPick: ((AskCard.Option) -> Void)?
    var onOpen: (() -> Void)?
    var onClose: (() -> Void)?
    /// ✕ top right: a poll answered elsewhere (in a chat)
    /// stayed in the corner with no way to put it away.
    let closeButton = IconButton(symbol: IconButton.closeSymbol, label: L("Hide this question"), motion: .turn,
                                 pointSize: IconButton.closePointSize)

    private let who = AskLinkLabel(labelWithString: "")
    private let count = NSTextField(labelWithString: "")
    private let question = NSTextField(wrappingLabelWithString: "")
    private let detail = NSTextField(wrappingLabelWithString: "")
    private var links: [AskURLLink] = []
    private var pills: [AskPill] = []
    private static let pad: CGFloat = 22
    /// A step lighter than the windows, with a hairline: it stands out
    /// from a terminal behind it.
    static let surface = Palette.neutral(0x252629)

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        layer?.backgroundColor = Self.surface.cgColor
        layer?.cornerRadius = 22
        layer?.borderWidth = 1
        layer?.borderColor = Palette.ink.withAlphaComponent(0.10).cgColor
        shadow = {
            let s = NSShadow()
            s.shadowColor = Palette.shade.withAlphaComponent(0.7)
            s.shadowBlurRadius = 40
            s.shadowOffset = NSSize(width: 0, height: -14)
            return s
        }()
        who.font = .systemFont(ofSize: 13)
        who.textColor = Palette.ink.withAlphaComponent(0.5)
        who.lineBreakMode = .byTruncatingTail
        who.showsHandCursor()
        who.onClick = { [weak self] in self?.onOpen?() }
        count.font = .systemFont(ofSize: 13)
        count.textColor = Palette.ink.withAlphaComponent(0.45)
        count.alignment = .right
        question.font = .systemFont(ofSize: 17, weight: .medium)
        question.textColor = Palette.ink.withAlphaComponent(0.95)
        question.maximumNumberOfLines = 4
        question.lineBreakMode = .byWordWrapping
        detail.font = .monospacedSystemFont(ofSize: 13.5, weight: .regular)
        detail.textColor = Palette.ink.withAlphaComponent(0.68)
        detail.maximumNumberOfLines = 3
        closeButton.onClick = { [weak self] in self?.onClose?() }
        closeButton.setHoverTip(L("Hide this question"), after: HoverTip.pause)
        for v in [who, count, question, detail, closeButton] { addSubview(v) }
    }

    required init?(coder: NSCoder) { fatalError("not used") }

    /// The card holds the click: nothing under it on the canvas gets it.
    override func mouseDown(with event: NSEvent) {}

    func configure(_ card: AskCard, index: Int, count n: Int) {
        who.stringValue = card.mac.map { "\(card.who) · \($0)" } ?? card.who
        count.stringValue = n > 1 ? "\(index) / \(n)" : ""
        question.stringValue = card.question
        detail.stringValue = card.detail.joined(separator: "\n")
        detail.isHidden = card.detail.isEmpty
        links.forEach { $0.removeFromSuperview() }
        links = card.links.compactMap { text in
            guard let url = URL(string: text) else { return nil }
            let link = AskURLLink(url: url, text: text)
            addSubview(link)
            return link
        }
        pills.forEach { $0.removeFromSuperview() }
        let options = card.options.isEmpty ? [AskCard.Option(number: 0, label: L("Open window"))] : card.options
        pills = options.map { o in
            let p = AskPill(option: o)
            p.onClick = { [weak self] in
                if o.number == 0 { self?.onOpen?() } else { self?.onPick?(o) }
            }
            addSubview(p)
            return p
        }
        needsLayout = true
    }

    /// The picked answer lights up and the others fade back, for the beat
    /// before the card leaves; the trackpad clicks under the finger.
    func markChosen(_ option: AskCard.Option) {
        for p in pills { p.choose(p.option == option) }
        NSHapticFeedbackManager.defaultPerformer.perform(.generic, performanceTime: .now)
    }

    /// Lays everything out for this width and returns the height it needs.
    @discardableResult
    func fittingHeight(width: CGFloat) -> CGFloat {
        let pad = Self.pad
        let inner = width - pad * 2
        // Top-down positions, flipped into AppKit's bottom-up at the end.
        var y: CGFloat = 20
        var placed: [(NSView, NSRect)] = []
        placed.append((who, NSRect(x: pad, y: y, width: inner - 96, height: 17)))
        placed.append((count, NSRect(x: width - pad - 96, y: y, width: 60, height: 17)))
        let cs: CGFloat = 30
        placed.append((closeButton, NSRect(x: width - 12 - cs, y: 12, width: cs, height: cs)))
        // The question sits close under who asks; the links and the answers
        // keep one wider step between them.
        y += 19
        let gap: CGFloat = 16
        let qh = ceil(question.cell?.cellSize(forBounds: NSRect(x: 0, y: 0, width: inner, height: 400)).height ?? 18)
        placed.append((question, NSRect(x: pad, y: y, width: inner, height: qh)))
        y += qh
        if !detail.isHidden {
            y += 8
            let dh = ceil(detail.cell?.cellSize(forBounds: NSRect(x: 0, y: 0, width: inner, height: 200)).height ?? 15)
            placed.append((detail, NSRect(x: pad, y: y, width: inner, height: dh)))
            y += dh
        }
        if !links.isEmpty {
            // A line of links carries its own leading above the letters.
            y += gap - 4
            for (i, link) in links.enumerated() {
                if i > 0 { y += 2 }
                let lh = link.height(width: inner)
                placed.append((link, NSRect(x: pad, y: y, width: inner, height: lh)))
                y += lh
            }
        }
        y += gap
        var x = pad
        let ph = AskPill.height
        for p in pills {
            let pw = min(inner, p.preferredWidth)
            if x > pad, x + pw > width - pad {
                x = pad
                y += ph + 8
            }
            placed.append((p, NSRect(x: x, y: y, width: pw, height: ph)))
            x += pw + 8
        }
        y += ph + 22
        for (v, r) in placed { v.frame = NSRect(x: r.minX, y: y - r.maxY, width: r.width, height: r.height) }
        return y
    }
}

/// The name on a card: a click opens the agent's window.
final class AskLinkLabel: NSTextField {
    var onClick: (() -> Void)?
    override func mouseDown(with event: NSEvent) { onClick?() }
}

/// A link the agent gave with the question: blue like links in the simple
/// view, underlined under the pointer, a click opens it in the browser.
/// A view with a label inside, not an NSTextField: a field takes the
/// click for itself, and the hand audit only sees views with `onClick`.
final class AskURLLink: NSView {
    static var ink: NSColor { Palette.secondary }
    static let font = NSFont.systemFont(ofSize: 14)
    /// Tests put their own here: a click in a test opens no browser.
    static var open: (URL) -> Void {
        get { LinkCard.open }
        set { LinkCard.open = newValue }
    }

    let url: URL
    var onClick: (() -> Void)?
    private let label = NSTextField(wrappingLabelWithString: "")
    private let text: String
    private var hover = false { didSet { if hover != oldValue { paint() } } }

    init(url: URL, text: String) {
        self.url = url
        self.text = text
        super.init(frame: .zero)
        label.maximumNumberOfLines = 3
        label.lineBreakMode = .byCharWrapping
        label.isSelectable = false
        addSubview(label)
        paint()
        setHoverTip(text)
        onClick = { [url] in Self.open(url) }
        showsHandCursor()
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect],
                                       owner: self, userInfo: nil))
        setAccessibilityElement(true)
        setAccessibilityRole(.link)
        setAccessibilityLabel(text)
        // The link's blue is the theme's: another theme repaints the words.
        NotificationCenter.default.addObserver(self, selector: #selector(themeChanged), name: .qeeplColorThemeChanged, object: nil)
    }

    required init?(coder: NSCoder) { fatalError("not used") }

    @objc private func themeChanged() { paint() }

    /// A right click on the link copies or opens it. Passed on, it went
    /// through the card to the terminal under it, whose card had no Copy.
    override func rightMouseDown(with event: NSEvent) {
        guard let card = Self.showCard(for: event, over: self, url: url) else { return }
        lit = true
        card.onClose = { [weak self] in self?.lit = false }
    }

    /// Its card is open: the link stands on the selection's ground.
    private(set) var lit = false { didSet { if lit != oldValue { paint() } } }

    static func cardRows(url: URL) -> [[CardItem]] { [LinkCard.rows(url)] }

    @discardableResult
    static func showCard(for event: NSEvent, over view: NSView, url: URL) -> CardMenu? {
        guard let host = view.window?.contentView else { return nil }
        let card = CardMenu(rows: cardRows(url: url))
        card.show(in: host, at: host.convert(event.locationInWindow, from: nil))
        return card
    }

    private func paint() {
        var attrs: [NSAttributedString.Key: Any] = [
            .font: Self.font,
            .foregroundColor: hover ? Self.ink.highlight(withLevel: 0.25) ?? Self.ink : Self.ink,
        ]
        if hover { attrs[.underlineStyle] = NSUnderlineStyle.single.rawValue }
        if lit { attrs[.backgroundColor] = Palette.selection(light: false) }
        label.attributedStringValue = NSAttributedString(string: text, attributes: attrs)
    }

    func height(width: CGFloat) -> CGFloat {
        ceil(label.cell?.cellSize(forBounds: NSRect(x: 0, y: 0, width: width, height: 200)).height ?? 17)
    }

    override func setFrameSize(_ newSize: NSSize) {
        super.setFrameSize(newSize)
        label.frame = NSRect(origin: .zero, size: newSize)
    }

    /// The whole line is the link, the label under it never takes the click.
    override func hitTest(_ point: NSPoint) -> NSView? {
        frame.contains(point) && !isHidden ? self : nil
    }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override func mouseEntered(with event: NSEvent) { hover = true }
    override func mouseExited(with event: NSEvent) { hover = false }
    override func mouseDown(with event: NSEvent) {}
    override func mouseUp(with event: NSEvent) {
        if bounds.contains(convert(event.locationInWindow, from: nil)) { onClick?() }
    }
    override func accessibilityPerformPress() -> Bool { onClick?(); return true }
}

/// An answer: rounded, a soft fill that brightens under the pointer.
final class AskPill: NSView {
    static let height: CGFloat = 40
    var onClick: (() -> Void)?
    let option: AskCard.Option
    private let label = NSTextField(labelWithString: "")
    private var hover = false { didSet { paint() } }
    private var chosen: Bool?

    /// On white (a light terminal's simple view) the fill and words go dark.
    private let light: Bool

    init(option: AskCard.Option, light: Bool = false) {
        self.option = option
        self.light = light
        super.init(frame: .zero)
        wantsLayer = true
        layer?.cornerRadius = 14
        label.stringValue = option.label
        label.font = .systemFont(ofSize: 15, weight: .medium)
        label.lineBreakMode = .byTruncatingTail
        label.textColor = light
            ? (option.recommended ? Palette.success.light : option.danger ? Palette.error.light : Palette.shade.withAlphaComponent(0.85))
            : option.recommended ? Palette.success.dark
            : option.danger ? Palette.errorSoft : Palette.ink.withAlphaComponent(0.92)
        label.setHoverTip(option.label)
        addSubview(label)
        paint()
        showsHandCursor()
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect],
                                       owner: self, userInfo: nil))
    }

    required init?(coder: NSCoder) { fatalError("not used") }

    /// A few points of slack: a label exactly its intrinsic width still truncates.
    var preferredWidth: CGFloat { ceil(label.intrinsicContentSize.width) + 44 }

    // Laid out with the frame, not later in a layout pass: the card measures
    // and draws in one go (the labels came out "Y…" before).
    override func setFrameSize(_ newSize: NSSize) {
        super.setFrameSize(newSize)
        let h = label.intrinsicContentSize.height
        label.frame = NSRect(x: 18, y: (newSize.height - h) / 2, width: max(0, newSize.width - 36), height: h)
    }

    private func paint() {
        let fill = chosen == true ? 0.3 : hover ? 0.2 : 0.11
        let change = CABasicAnimation(keyPath: "backgroundColor")
        change.duration = 0.12
        layer?.add(change, forKey: "paint")
        layer?.backgroundColor = (light ? Palette.shade.withAlphaComponent(fill * 0.6) : Palette.ink.withAlphaComponent(fill)).cgColor
    }

    /// The answer picked (lit) or not (faded back) while its card leaves.
    func choose(_ picked: Bool) {
        chosen = picked
        paint()
        if !picked { animator().alphaValue = 0.45 }
    }

    /// Pressed in, as a key: it shrinks a little under the click and springs
    /// back when let go ("чтобы был импакт").
    private func press(_ down: Bool) {
        guard let layer, !AskDeckView.reducedMotion else { return }
        let to = down ? AskDeckView.transform(bounds.size, scale: 0.95) : CATransform3DIdentity
        let from = layer.presentation()?.transform ?? layer.transform
        let anim: CABasicAnimation
        if down {
            anim = CABasicAnimation(keyPath: "transform")
            anim.duration = 0.1
            anim.timingFunction = CAMediaTimingFunction(name: .easeOut)
        } else {
            let spring = CASpringAnimation(keyPath: "transform")
            spring.stiffness = 420
            spring.damping = 18
            spring.duration = spring.settlingDuration
            anim = spring
        }
        anim.fromValue = NSValue(caTransform3D: from)
        anim.toValue = NSValue(caTransform3D: to)
        anim.fillMode = .forwards
        anim.isRemovedOnCompletion = false
        layer.add(anim, forKey: "press")
    }

    override func mouseEntered(with event: NSEvent) { hover = true }
    override func mouseExited(with event: NSEvent) { hover = false }
    override func mouseDown(with event: NSEvent) { press(true) }
    override func mouseUp(with event: NSEvent) {
        press(false)
        if bounds.contains(convert(event.locationInWindow, from: nil)) { onClick?() }
    }
}

// MARK: - Canvas

extension CanvasViewController {
    func setupAskDeck() {
        askDeck.onPick = { [weak self] card, option in self?.answerAsk(card, option) }
        askDeck.onClose = { [weak self] card in self?.dismissAsk(card) }
        askDeck.onOpen = { [weak self] card in
            guard let self, let w = self.canvasWindows.first(where: { $0.id == card.windowID }) else { return }
            self.flyToWindow(w)
        }
        view.addSubview(askDeck)
        let t = Timer(timeInterval: 1, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.refreshAskDeck() }
        }
        RunLoop.main.add(t, forMode: .common)
        askTimer = t
    }

    func layoutAskDeck() {
        askDeck.setFrameOrigin(NSPoint(x: 14, y: 14))
    }

    /// What a toast at the bottom keeps clear of: the deck of questions, the
    /// minimap and the side panels, where they show.
    func toastChrome() -> [NSRect] {
        guard let content = view.window?.contentView else { return [] }
        let parts: [NSView] = [askDeck, minimap, whatsNewPanel, settingsPanel]
        return parts.compactMap { v in
            guard v.superview != nil, !v.isHiddenOrHasHiddenAncestor, v.alphaValue > 0.01,
                  v.frame.width > 1, v.frame.height > 1 else { return nil }
            return v.convert(v.bounds, to: content)
        }
    }

    /// Once a second: what waits for the person right now.
    func refreshAskDeck() {
        guard !isRestoring, !didShutdown else { return }
        let now = Date()
        askAnswered = askAnswered.filter { now.timeIntervalSince($0.value) < 6 }
        let all = collectAskCards()
        // A hidden card stays hidden while it is the same question; once it
        // is gone (answered, the agent moved on) its key is forgotten.
        askDismissed.formIntersection(all.map(\.dismissKey))
        var cards = all.filter { askAnswered[$0.id] == nil && !askDismissed.contains($0.dismissKey) }
        for c in cards where askSeen[c.id] == nil { askSeen[c.id] = now }
        let live = Set(cards.map(\.id))
        askSeen = askSeen.filter { live.contains($0.key) }
        cards.sort { (askSeen[$0.id] ?? now) < (askSeen[$1.id] ?? now) }
        askDeck.show(cards)
        layoutAskDeck()
        updateEdgeGlow()
    }

    func collectAskCards(in windows: [CanvasWindowView]? = nil) -> [AskCard] {
        var out: [AskCard] = []
        for w in windows ?? canvasWindows where !w.isClosing && !w.isLocked {
            let mac = w.isMirror ? w.hostBadge : nil
            if let note = w.contentPane as? NotePane {
                guard !w.pendingPolls.isEmpty else { continue }
                for t in NoteText.tasks(in: note.text) where w.pendingPolls.contains(t.text) && !t.options.isEmpty {
                    let options = t.options.enumerated().map {
                        AskCard.Option(number: $0.offset + 1, label: $0.element, recommended: $0.element == t.recommended)
                    }
                    out.append(AskCard(id: w.id + "|" + t.text, windowID: w.id, kind: .poll, who: w.title, mac: mac,
                                       question: t.text, options: options, links: AskCard.links(in: t)))
                }
                continue
            }
            guard w.agentState == .asking else { continue }
            let rows: [String]
            if let t = w.contentPane as? TerminalPane {
                rows = t.terminal.visibleRowsText(0..<max(0, t.terminal.terminalDimensions.rows))
            } else if let m = w.contentPane as? RemoteTerminalPane {
                rows = m.terminal.visibleRowsText(0..<max(0, m.terminal.terminalDimensions.rows))
            } else {
                continue
            }
            if let p = AskScreen.parse(rows) {
                out.append(AskCard(id: w.id + "|" + p.question + "|" + p.options.map(\.label).joined(separator: "|"),
                                   windowID: w.id, kind: p.isPermission ? .permission : .question, who: w.title, mac: mac,
                                   question: p.question, detail: p.detail, options: p.options))
            } else {
                out.append(AskCard(id: w.id, windowID: w.id, kind: .other, who: w.title, mac: mac,
                                   question: w.agentMessage ?? L("Waiting for you")))
            }
        }
        return out
    }

    /// ✕ on the top card: put it away without answering.
    func dismissAsk(_ card: AskCard) {
        askDismissed.insert(card.dismissKey)
        Log.info("ask", "\(card.kind) in \(card.windowID.prefix(8)) hidden by the person")
        askDeck.dropTop(answered: false) { [weak self] in self?.refreshAskDeck() }
    }

    /// The person picked an answer on the top card.
    func answerAsk(_ card: AskCard, _ option: AskCard.Option) {
        guard let w = canvasWindows.first(where: { $0.id == card.windowID }) else { return }
        askAnswered[card.id] = Date()
        Log.info("ask", "\(card.kind) in \(w.id.prefix(8)) answered with option \(option.number)")
        askDeck.dropTop { [weak self] in
            guard let self else { return }
            switch card.kind {
            case .poll:
                if let pane = w.contentPane as? NotePane, !pane.chooseForPerson(task: card.question, number: option.number) {
                    Log.warn("ask", "poll option \(option.number) not found in \(w.id.prefix(8))")
                }
            default:
                // The card was read up to a second before the click and the
                // digit goes after the card's leave: read the screen again.
                guard card.stillAsked(in: self.collectAskCards(in: [w])) else {
                    Log.warn("ask", "\(card.kind) in \(w.id.prefix(8)) changed before the answer went: not sent")
                    Toast.shared.show(L("The question changed. Look again."), kind: .info, duration: 3)
                    self.refreshAskDeck()
                    return
                }
                let key = Data(String(option.number).utf8)
                if let t = w.contentPane as? TerminalPane {
                    t.sendRaw(key)
                } else if let m = w.contentPane as? RemoteTerminalPane {
                    m.onInput?(key)
                }
                if option.needsWords { self.flyToWindow(w) }
            }
            w.lastUsedAt = Date()
            self.refreshAskDeck()
        }
    }
}
