import AppKit

/// Update history (0.4.120): every release from docs/changelog.md, bundled
/// into the app, in a panel that slides in from the left. Opens from Help >
/// What's New and from the "Updated to …" banner after an update.

struct ChangelogRelease: Equatable {
    struct Item: Equatable {
        var level: Int
        var text: String
    }
    var version: String
    var date: String?
    var items: [Item]
}

enum Changelog {
    /// "## 0.4.119" or "## 0.1.0 (2026-10-12)" sections with "- " items,
    /// "  - " sub-items and indented continuation lines.
    static func parse(_ text: String) -> [ChangelogRelease] {
        var out: [ChangelogRelease] = []
        for raw in text.components(separatedBy: "\n") {
            let line = raw.replacingOccurrences(of: "\t", with: "    ")
            if line.hasPrefix("## ") {
                let head = line.dropFirst(3).trimmingCharacters(in: .whitespaces)
                var version = head
                var date: String?
                if let open = head.firstIndex(of: "("), head.hasSuffix(")") {
                    version = head[..<open].trimmingCharacters(in: .whitespaces)
                    date = String(head[head.index(after: open)..<head.index(before: head.endIndex)])
                }
                out.append(ChangelogRelease(version: version, date: date, items: []))
                continue
            }
            guard !out.isEmpty else { continue }
            let indent = line.prefix { $0 == " " }.count
            let body = line.trimmingCharacters(in: .whitespaces)
            guard !body.isEmpty else { continue }
            if body.hasPrefix("- ") || body.hasPrefix("* ") {
                out[out.count - 1].items.append(.init(level: indent >= 2 ? 1 : 0, text: String(body.dropFirst(2))))
            } else if !out[out.count - 1].items.isEmpty {
                out[out.count - 1].items[out[out.count - 1].items.count - 1].text += " " + body
            } else {
                out[out.count - 1].items.append(.init(level: 0, text: body))
            }
        }
        return out
    }

    /// The English changelog (changelog.en.md, from 0.4.229 on); the Russian
    /// one with every release stays in the repository for the record.
    static func bundled() -> [ChangelogRelease] {
        guard let url = Bundle.main.url(forResource: "changelog.en", withExtension: "md")
                ?? Bundle.main.url(forResource: "changelog", withExtension: "md"),
              let text = try? String(contentsOf: url, encoding: .utf8) else { return [] }
        return parse(text)
    }

    static var currentVersion: String {
        Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "dev"
    }

    /// The first sentence of an item: what changed, in plain words (every
    /// item starts so, AGENTS.md); the rest is behind «Подробнее».
    static func summary(_ text: String) -> String {
        var i = text.startIndex
        var inCode = false
        while i < text.endIndex {
            let c = text[i]
            if c == "`" { inCode.toggle() }
            let next = text.index(after: i)
            if !inCode, ".!?".contains(c), next == text.endIndex || text[next] == " " {
                return String(text[...i])
            }
            i = next
        }
        return text
    }

    /// Technical notes for agents ("Подробности: …"), shown only in full.
    static func isTechnical(_ item: ChangelogRelease.Item) -> Bool {
        item.level > 0 || item.text.hasPrefix("Подробности") || item.text.hasPrefix("Details")
    }

    /// Changes worth a button: a technical note or a longer text behind the
    /// first sentence.
    static func hasMore(_ r: ChangelogRelease) -> Bool {
        r.items.contains { isTechnical($0) || summary($0.text).count < $0.text.count }
    }

    /// "184 releases".
    static func releasesCount(_ n: Int) -> String { n == 1 ? "1 release" : "\(n) releases" }

    /// A release's changes as bullets: the first sentence of each, or with
    /// `full` the whole text and the technical notes (quieter, smaller).
    static func bullets(_ r: ChangelogRelease, full: Bool, size: CGFloat = 15) -> NSAttributedString {
        let out = NSMutableAttributedString()
        let text = Theme.hudText
        let muted = text.withAlphaComponent(0.55)
        let shown = r.items.filter { full || !isTechnical($0) }
        for (i, item) in shown.enumerated() {
            let tech = isTechnical(item)
            let p = NSMutableParagraphStyle()
            let indent: CGFloat = item.level == 0 ? 16 : 32
            p.firstLineHeadIndent = indent - 14
            p.headIndent = indent
            p.paragraphSpacing = 9
            p.lineSpacing = 3
            p.tabStops = [NSTextTab(textAlignment: .left, location: indent)]
            let line = NSMutableAttributedString(string: (item.level == 0 ? "•" : "◦") + "\t", attributes: [
                .font: NSFont.systemFont(ofSize: size), .foregroundColor: muted, .paragraphStyle: p])
            line.append(inline(full ? item.text : summary(item.text), color: tech ? muted : text, paragraph: p,
                               size: tech ? size - 1.5 : size))
            if i < shown.count - 1 { line.append(NSAttributedString(string: "\n", attributes: [.paragraphStyle: p])) }
            out.append(line)
        }
        return out
    }

    /// Plain text with `code` spans in a small mono face, **bold** unwrapped.
    static func inline(_ s: String, color: NSColor, paragraph: NSParagraphStyle, size: CGFloat = 15) -> NSAttributedString {
        let out = NSMutableAttributedString()
        let body: [NSAttributedString.Key: Any] = [.font: NSFont.systemFont(ofSize: size), .foregroundColor: color, .paragraphStyle: paragraph]
        let code: [NSAttributedString.Key: Any] = [.font: NSFont.monospacedSystemFont(ofSize: size - 2, weight: .regular),
                                                   .foregroundColor: color.withAlphaComponent(0.7), .paragraphStyle: paragraph]
        for (i, part) in s.replacingOccurrences(of: "**", with: "").components(separatedBy: "`").enumerated() {
            out.append(NSAttributedString(string: part, attributes: i % 2 == 1 ? code : body))
        }
        return out
    }
}

/// Styled text drawn as is, measured the same way; clicks pass through.
final class WhatsNewText: NSView {
    var text = NSAttributedString() { didSet { needsDisplay = true } }
    override var isFlipped: Bool { true }
    private static let options: NSString.DrawingOptions = [.usesLineFragmentOrigin, .usesFontLeading]

    func height(forWidth width: CGFloat) -> CGFloat {
        guard text.length > 0 else { return 0 }
        return ceil(text.boundingRect(with: NSSize(width: width, height: .greatestFiniteMagnitude), options: Self.options).height)
    }

    override func draw(_ dirtyRect: NSRect) { text.draw(with: bounds, options: Self.options) }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
}

/// The light pill of the banner's What's New («Подробнее» was a
/// blue link, not like our buttons, and did not open), with a chevron that
/// nudges on hover and points up while the release is open.
final class WhatsNewPill: BannerControl {
    static let height: CGFloat = 32
    private let label = NSTextField(labelWithString: "")
    private let turn = CALayer()      // the open/closed half turn
    private let chevron = CALayer()   // the hover nudge
    var isOpen = false {
        didSet {
            guard isOpen != oldValue else { return }
            turn.setAffineTransform(isOpen ? CGAffineTransform(rotationAngle: .pi) : .identity)
        }
    }
    var title: String {
        get { label.stringValue }
        set { label.stringValue = newValue; setAccessibilityLabel(newValue); needsLayout = true }
    }
    var preferredWidth: CGFloat { ceil(label.intrinsicContentSize.width) + 4 + 15 + 7 + 12 + 14 }

    override init(frame: NSRect) {
        super.init(frame: frame)
        translatesAutoresizingMaskIntoConstraints = true
        layer?.cornerRadius = Self.height / 2
        layer?.shadowColor = Palette.shade.cgColor
        label.font = NSFont.systemFont(ofSize: 14, weight: .semibold)
        label.textColor = Theme.accentText
        addSubview(label)
        turn.addSublayer(chevron)
        layer?.addSublayer(turn)
        restyle()
    }

    required init?(coder: NSCoder) { fatalError("not used") }

    override func layout() {
        super.layout()
        let size = label.intrinsicContentSize
        label.frame = NSRect(x: 15, y: ((bounds.height - size.height) / 2).rounded(), width: ceil(size.width) + 4, height: size.height)
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        turn.bounds = CGRect(x: 0, y: 0, width: 12, height: 12)
        turn.position = CGPoint(x: label.frame.maxX + 3 + 6, y: bounds.midY)
        chevron.frame = turn.bounds
        CATransaction.commit()
    }

    override func viewDidChangeBackingProperties() {
        super.viewDidChangeBackingProperties()
        restyle()
    }

    override func restyle() {
        let bg = pressed ? Palette.neutral(0xE2E2E2) : hovered ? Palette.ink : Palette.neutral(0xF2F2F2)
        layer?.backgroundColor = bg.cgColor
        layer?.shadowOpacity = hovered ? 0.55 : 0.45
        layer?.shadowRadius = hovered ? 10 : 7
        layer?.shadowOffset = CGSize(width: 0, height: hovered ? -6 : -4)
        let scale = window?.backingScaleFactor ?? 2
        chevron.contentsScale = scale
        chevron.contentsGravity = .center
        if chevron.contents == nil || scale != chevron.contentsScale,
           let symbol = Lucide.image("chevron-down", size: 14, lineWidth: 2.4) {
            chevron.contents = IconButton.tinted(symbol, Theme.accentText, scale: scale)
        }
    }

    override func mouseEntered(with event: NSEvent) {
        super.mouseEntered(with: event)
        IconButton.play(isOpen ? .up : .down, on: chevron)
    }
}

/// An earlier release in the list: its number and first sentence on one
/// line; a click opens all of it right there.
final class WhatsNewRow: BannerControl {
    let release: ChangelogRelease
    private let version = NSTextField(labelWithString: "")
    private let first = NSTextField(labelWithString: "")
    private let body = WhatsNewText()
    static let pad: CGFloat = 10
    /// Where the first sentences start, the same in every line.
    var versionColumn: CGFloat = 0 { didSet { if versionColumn != oldValue { needsLayout = true } } }
    var versionWidth: CGFloat { ceil(version.intrinsicContentSize.width) }
    var isOpen = false {
        didSet { guard isOpen != oldValue else { return }; first.isHidden = isOpen; body.isHidden = !isOpen; needsLayout = true }
    }
    override var isFlipped: Bool { true }

    init(_ release: ChangelogRelease) {
        self.release = release
        super.init(frame: .zero)
        translatesAutoresizingMaskIntoConstraints = true
        layer?.cornerRadius = 12
        layer?.cornerCurve = .continuous
        version.stringValue = release.version
        version.font = NSFont.systemFont(ofSize: 15, weight: .semibold)
        version.textColor = Palette.ink.withAlphaComponent(0.88)
        first.stringValue = release.items.first { !Changelog.isTechnical($0) }
            .map { Changelog.summary($0.text).replacingOccurrences(of: "`", with: "").replacingOccurrences(of: "**", with: "") } ?? ""
        first.font = NSFont.systemFont(ofSize: 14)
        first.textColor = Palette.ink.withAlphaComponent(0.5)
        first.lineBreakMode = .byTruncatingTail
        first.cell?.truncatesLastVisibleLine = true
        body.text = Changelog.bullets(release, full: true)
        body.isHidden = true
        for v in [version, first, body] as [NSView] { addSubview(v) }
        setAccessibilityLabel(release.version)
        restyle()
    }

    required init?(coder: NSCoder) { fatalError("not used") }

    private static let lineHeight: CGFloat = 20

    func height(forWidth width: CGFloat) -> CGFloat {
        let line = Self.pad * 2 + Self.lineHeight
        return isOpen ? line + 8 + body.height(forWidth: width - Self.pad * 2) : line
    }

    override func layout() {
        super.layout()
        let vw = max(versionWidth, versionColumn)
        let vh = version.intrinsicContentSize.height
        version.frame = NSRect(x: Self.pad, y: Self.pad + (Self.lineHeight - vh) / 2, width: versionWidth + 2, height: vh)
        let fh = first.intrinsicContentSize.height
        first.frame = NSRect(x: Self.pad + vw + 10, y: Self.pad + (Self.lineHeight - fh) / 2 + 0.5,
                             width: max(0, bounds.width - Self.pad * 2 - vw - 10), height: fh)
        let w = bounds.width - Self.pad * 2
        body.frame = NSRect(x: Self.pad, y: Self.pad + Self.lineHeight + 8, width: w, height: body.height(forWidth: w))
    }

    override func restyle() {
        layer?.backgroundColor = Palette.ink.withAlphaComponent(pressed ? 0.09 : hovered ? 0.05 : 0).cgColor
    }
}

/// The installed release's card; its contents laid out from the top.
final class WhatsNewCard: NSView {
    override var isFlipped: Bool { true }
}

/// The scrolling list (without the "installed now"
/// label): the installed release large on its card with «Все подробности»,
/// then «Раньше», a line per earlier release that opens on a click.
final class WhatsNewList: NSView {
    override var isFlipped: Bool { true }
    let hero = WhatsNewCard()
    private let heroVersion = NSTextField(labelWithString: "")
    private let heroText = WhatsNewText()
    let more = WhatsNewPill()
    private let caption = NSTextField(labelWithString: "")
    private(set) var rows: [WhatsNewRow] = []
    private var heroRelease: ChangelogRelease?
    var onToggle: ((String) -> Void)?
    static let inset: CGFloat = 22

    override init(frame: NSRect) {
        super.init(frame: frame)
        hero.wantsLayer = true
        hero.layer?.backgroundColor = Palette.ink.withAlphaComponent(0.05).cgColor
        hero.layer?.cornerRadius = 18
        hero.layer?.cornerCurve = .continuous
        heroVersion.font = NSFont.systemFont(ofSize: 26, weight: .bold)
        heroVersion.textColor = Palette.ink.withAlphaComponent(0.9)
        caption.attributedStringValue = NSAttributedString(string: L("EARLIER"), attributes: [
            .font: NSFont.systemFont(ofSize: 12, weight: .semibold), .kern: 0.7,
            .foregroundColor: Palette.ink.withAlphaComponent(0.4)])
        more.onClick = { [weak self] in
            guard let v = self?.heroRelease?.version else { return }
            self?.onToggle?(v)
        }
        for v in [heroVersion, heroText, more] as [NSView] { hero.addSubview(v) }
        addSubview(hero)
        addSubview(caption)
    }

    required init?(coder: NSCoder) { fatalError("not used") }

    func load(_ releases: [ChangelogRelease], current: String) {
        rows.forEach { $0.removeFromSuperview() }
        let top = releases.first { $0.version == current } ?? releases.first
        heroRelease = top
        heroVersion.stringValue = top?.version ?? ""
        more.isHidden = top.map { !Changelog.hasMore($0) } ?? true
        rows = releases.filter { $0.version != top?.version }.map { r in
            let row = WhatsNewRow(r)
            row.onClick = { [weak self] in self?.onToggle?(r.version) }
            addSubview(row)
            return row
        }
        caption.isHidden = rows.isEmpty
        // A usual version's width ("0.4.888"); a rare long one only moves its own line.
        let column = ceil(("0.4.888" as NSString).size(withAttributes: [.font: NSFont.systemFont(ofSize: 15, weight: .semibold)]).width)
        rows.forEach { $0.versionColumn = column }
    }

    /// Lays everything out for `width` and returns the height it takes.
    @discardableResult
    func arrange(width: CGFloat, expanded: Set<String>) -> CGFloat {
        let inset = Self.inset
        var y: CGFloat = 2
        if let top = heroRelease {
            let open = expanded.contains(top.version)
            heroText.text = Changelog.bullets(top, full: open, size: 16)
            more.title = open ? L("Collapse") : L("All details")
            more.isOpen = open
            let cardW = width - inset * 2, textW = cardW - 36
            var h: CGFloat = 16
            let vh = ceil(heroVersion.intrinsicContentSize.height)
            heroVersion.frame = NSRect(x: 18, y: h, width: textW, height: vh)
            h += vh + 10
            let th = heroText.height(forWidth: textW)
            heroText.frame = NSRect(x: 18, y: h, width: textW, height: th)
            h += th
            if !more.isHidden {
                h += 12
                more.frame = NSRect(x: 18, y: h, width: more.preferredWidth, height: WhatsNewPill.height)
                h += WhatsNewPill.height
            }
            h += 16
            hero.frame = NSRect(x: inset, y: y, width: cardW, height: h)
            y += h + 22
        }
        if !rows.isEmpty {
            let ch = ceil(caption.intrinsicContentSize.height)
            caption.frame = NSRect(x: inset, y: y, width: width - inset * 2, height: ch)
            y += ch + 6
        }
        for row in rows {
            row.isOpen = expanded.contains(row.release.version)
            let w = width - (inset - WhatsNewRow.pad) * 2
            let h = row.height(forWidth: w)
            row.frame = NSRect(x: inset - WhatsNewRow.pad, y: y, width: w, height: h)
            row.needsLayout = true
            y += h + 2
        }
        return y + 26
    }
}

/// The panel itself: a card at the left edge, title, close, the list.
final class WhatsNewPanel: NSView {
    static let width: CGFloat = 420
    private let scroll = NSScrollView()
    let list = WhatsNewList()
    private let title = NSTextField(labelWithString: L("What's New"))
    private let subtitle = NSTextField(labelWithString: "")
    let close = IconButton(symbol: IconButton.closeSymbol, label: L("Close"), motion: .turn, pointSize: IconButton.closePointSize)
    private var clickMonitor: Any?
    private(set) var isOpen = false
    /// Releases opened in full (not kept across launches).
    private(set) var expanded = Set<String>()
    override var isFlipped: Bool { true }
    override var acceptsFirstResponder: Bool { true }

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        // The question cards' surface: solid, a step lighter
        // than the windows, with a hairline; text over the canvas was hard to read.
        layer?.backgroundColor = AskCardView.surface.cgColor
        layer?.cornerRadius = 22
        layer?.cornerCurve = .continuous
        layer?.borderWidth = 1
        layer?.borderColor = Palette.ink.withAlphaComponent(0.10).cgColor
        shadow = NSShadow()
        layer?.shadowColor = Palette.shade.cgColor
        layer?.shadowOpacity = 0.35
        layer?.shadowRadius = 18

        title.font = NSFont.systemFont(ofSize: 20, weight: .semibold)
        title.textColor = Theme.hudText
        subtitle.font = NSFont.systemFont(ofSize: 13)
        subtitle.textColor = Theme.hudText.withAlphaComponent(0.55)
        close.onClick = { [weak self] in self?.hide() }
        close.toolTip = L("Close (Esc)")

        list.onToggle = { [weak self] version in self?.toggle(version: version) }
        scroll.documentView = list
        scroll.drawsBackground = false
        scroll.hasVerticalScroller = true
        scroll.scrollerStyle = .overlay
        scroll.autohidesScrollers = true
        for v in [title, subtitle, close, scroll] as [NSView] { addSubview(v) }
        isHidden = true
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    override func layout() {
        super.layout()
        title.frame = NSRect(x: 22, y: 18, width: bounds.width - 76, height: 26)
        subtitle.frame = NSRect(x: 22, y: 46, width: bounds.width - 76, height: 18)
        close.frame = NSRect(x: bounds.width - 46, y: 14, width: 30, height: 30)
        scroll.frame = NSRect(x: 0, y: 76, width: bounds.width, height: max(0, bounds.height - 76))
        arrange()
    }

    /// The list at the scroll view's width, never shorter than it.
    private func arrange() {
        let width = scroll.contentSize.width
        guard width > 0 else { return }
        let h = list.arrange(width: width, expanded: expanded)
        list.frame = NSRect(x: 0, y: 0, width: width, height: max(h, scroll.contentSize.height))
    }

    private var ownsWheel = false

    /// Wheel and trackpad over the open panel scroll its list; the canvas
    /// event monitor asks first, as it does the notification panel.
    func routeScroll(_ event: NSEvent) -> Bool {
        let fresh = event.phase.contains(.began) || event.phase.contains(.mayBegin)
            || (event.phase.isEmpty && event.momentumPhase.isEmpty)
        if fresh { ownsWheel = isOpen && !isHidden && bounds.contains(convert(event.locationInWindow, from: nil)) }
        guard ownsWheel, isOpen else { return false }
        scroll.scrollWheel(with: event)
        return true
    }

    func load(_ releases: [ChangelogRelease], current: String) {
        expanded = []
        subtitle.stringValue = Changelog.releasesCount(releases.count)
        list.load(releases, current: current)
        arrange()
        scroll.contentView.scroll(to: .zero)
        scroll.reflectScrolledClipView(scroll.contentView)
    }

    /// Opens or closes one release; the view stays where it was.
    func toggle(version: String) {
        if expanded.contains(version) { expanded.remove(version) } else { expanded.insert(version) }
        let origin = scroll.contentView.bounds.origin
        arrange()
        scroll.contentView.scroll(to: origin)
        scroll.reflectScrolledClipView(scroll.contentView)
    }

    override func keyDown(with event: NSEvent) {
        if event.keyCode == 53 { hide() } else { super.keyDown(with: event) }
    }
    override func cancelOperation(_ sender: Any?) { hide() }

    /// Slides in from the left edge of `host`.
    func show(in host: NSView) {
        if superview !== host { removeFromSuperview(); host.addSubview(self) }
        let target = NSRect(x: 12, y: 12, width: min(Self.width, host.bounds.width - 24), height: max(200, host.bounds.height - 24))
        autoresizingMask = [.height]
        frame = target.offsetBy(dx: -(target.width + 24), dy: 0)
        isHidden = false
        alphaValue = 0
        isOpen = true
        NSAnimationContext.runAnimationGroup { ctx in
            ctx.duration = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion ? 0 : 0.22
            ctx.timingFunction = CAMediaTimingFunction(name: .easeOut)
            animator().frame = target
            animator().alphaValue = 1
        }
        window?.makeFirstResponder(self)
        // A click anywhere outside closes it.
        clickMonitor = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown]) { [weak self] e in
            guard let self, self.isOpen, e.window === self.window else { return e }
            let p = self.convert(e.locationInWindow, from: nil)
            if !self.bounds.contains(p) { self.hide() }
            return e
        }
    }

    func hide() {
        guard isOpen else { return }
        isOpen = false
        if let clickMonitor { NSEvent.removeMonitor(clickMonitor) }
        clickMonitor = nil
        if window?.firstResponder === self { window?.makeFirstResponder(nil) }
        let target = frame.offsetBy(dx: -(frame.width + 24), dy: 0)
        NSAnimationContext.runAnimationGroup({ ctx in
            ctx.duration = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion ? 0 : 0.18
            ctx.timingFunction = CAMediaTimingFunction(name: .easeIn)
            animator().frame = target
            animator().alphaValue = 0
        }, completionHandler: { [weak self] in
            guard let self, !self.isOpen else { return }
            self.isHidden = true
        })
    }
}

extension CanvasViewController {
    func showWhatsNew() {
        let panel = whatsNewPanel
        panel.load(Changelog.bundled(), current: Changelog.currentVersion)
        panel.show(in: view)
        Telemetry.shared.track("whats_new_open", [:])
    }

    /// After an update: "Updated to Qeepl x · What's New" in the banner,
    /// once per version (a fresh install says nothing).
    func announceUpdateIfNeeded() {
        let key = "whatsNew.lastVersion"
        let current = Changelog.currentVersion
        let last = UserDefaults.standard.string(forKey: key)
        UserDefaults.standard.set(current, forKey: key)
        guard let last, last != current, current != "dev" else { return }
        DispatchQueue.main.asyncAfter(deadline: .now() + 2) { [weak self] in
            UpdateBanner.shared.show(text: L("Updated to Qeepl %@", current), buttonTitle: L("What's New"),
                                     onButton: { [weak self] in
                                         UpdateBanner.shared.hide()
                                         self?.showWhatsNew()
                                     }, onClose: nil)
        }
    }
}
