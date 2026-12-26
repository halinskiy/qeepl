import AppKit

// MARK: - Title bar

final class TitlebarView: NSView, CursorProviding {
    override var isFlipped: Bool { true }
    weak var windowView: CanvasWindowView?

    var iconSymbol: String = "terminal.fill" { didSet { icon.symbol = iconSymbol } }
    /// Notes show only the close dot and a quiet title (0.4.79).
    var showsIcon = true { didSet { icon.isHidden = !showsIcon } }
    var title: String = "" { didSet { updateTitle() } }

    /// New words, or a turn of Claude's spinner before the same words: that
    /// draws no new picture of the window, not even the layout it asks for
    /// (24.12, `CanvasWindowView.title`).
    func setTitle(_ value: String, spinnerTurn: Bool) {
        settingSpinner = spinnerTurn
        defer { settingSpinner = false }
        title = value
    }
    private var settingSpinner = false
    /// Layout was asked for by a turn of the spinner, and by nothing else.
    private var layoutForSpinner = false
    private var layoutForOther = false
    override var needsLayout: Bool {
        get { super.needsLayout }
        set {
            if newValue { if settingSpinner { layoutForSpinner = true } else { layoutForOther = true } }
            super.needsLayout = newValue
        }
    }
    /// Light note cards need dark chrome text (0.4.76).
    var textColor: NSColor = Theme.titlebarText {
        didSet { updateTitle(); icon.color = textColor.withAlphaComponent(0.6); hostChip.plainInk = textColor }
    }
    var searchQuery = "" { didSet { if searchQuery != oldValue { updateTitle() } } }
    /// The agent in this window works right now and Highlight Working is on: the title takes the theme's
    /// primary color and three dots blink right of it.
    var working = false {
        didSet {
            guard working != oldValue else { return }
            updateTitle()
            dots.color = workingInk
            dots.isHidden = !working
            needsLayout = true
        }
    }
    /// The agent finished or waits for the person: the title takes the red of the window's frame until the window
    /// is looked at.
    var flagged = false { didSet { if flagged != oldValue { updateTitle() } } }
    /// The window in focus: its title bright, the others quiet. This is what
    /// shows focus; a bigger shadow under it was not seen (10.12).
    var focused = false { didSet { if focused != oldValue { updateTitle() } } }
    /// The title's own colour: quiet, or bright in the window in focus.
    var titleInk: NSColor { focused ? textColor.withAlphaComponent(0.95) : textColor }
    /// The primary on this header: its light face when the header is light (light terminals, light notes).
    private var workingInk: NSColor {
        let light = (textColor.usingColorSpace(.sRGB)?.brightnessComponent ?? 1) < 0.5
        return Palette.primary(light: light)
    }
    private let dots = WorkingDotsView()
    private var themeObserver: NSObjectProtocol?
    deinit { themeObserver.map(NotificationCenter.default.removeObserver) }
    var highlightedTitle: NSAttributedString { label.attributedStringValue }

    private func updateTitle() {
        let style = NSMutableParagraphStyle()
        style.alignment = .center
        style.lineBreakMode = .byTruncatingTail
        let text = NSMutableAttributedString(string: title, attributes: [
            .font: NSFont.systemFont(ofSize: 12, weight: .medium),
            .foregroundColor: working ? workingInk : flagged ? Theme.attentionBackground : titleInk, .paragraphStyle: style
        ])
        for range in WindowTitleSearch.ranges(in: title, query: searchQuery) {
            text.addAttributes([.backgroundColor: Palette.searchMatch,
                                .foregroundColor: Palette.shade], range: range)
        }
        if settingSpinner { label.setQuietly(text) } else { label.attributedStringValue = text }
        // The field is as wide as its words: a longer title needs a wider
        // field, or it stays cut to the old width ("Лин…", 23.12).
        needsLayout = true
    }
    /// Amber circle naming the Mac a mirror belongs to (or the ssh server);
    /// the name shows when the pointer opens it (0.4.168).
    var badgeText: String? {
        didSet {
            showHostWords()
            hostChip.isHidden = badgeText == nil
            needsLayout = true
        }
    }

    /// The other Mac's battery: a battery in the
    /// circle instead of the laptop, the charge in the words when it opens.
    var battery: MacBattery? {
        didSet {
            guard battery != oldValue else { return }
            hostChip.battery = battery
            showHostWords()
        }
    }

    /// What the Mac chip says when it opens.
    var hostWords: String { hostChip.text }
    /// The Mac chip (tests open it).
    var macChip: HeaderChip { hostChip }
    /// The battery the Mac chip draws, if any.
    var hostChipBattery: MacBattery? { hostChip.battery }

    private func showHostWords() {
        hostChip.text = [badgeText, battery?.words].compactMap { $0 }.joined(separator: " · ")
    }

    /// The host circle's symbol: a laptop for a Mac, a server for ssh.

    /// The host chip's colors: amber text darkens on a light terminal (0.4.94).
    func setBadgeColors(text: NSColor, background: NSColor) {
        badgeBackground = background
        hostChip.ink = text
        refreshHostFill()
    }
    private var badgeBackground = Theme.remoteBadgeBackground

    /// The amber is see-through; over the header's own colour it is opaque,
    /// so the open chip covers the title cleanly.
    private func refreshHostFill() {
        let under = layer?.backgroundColor.flatMap { NSColor(cgColor: $0) } ?? Theme.titlebarBackground // color: data
        let fill = HeaderChip.opaque(badgeBackground, over: under)
        if fill != hostChip.fill { hostChip.fill = fill }
    }

    /// Red circle on the right: the agent in this terminal finished and
    /// waits ("Done") or asks ("Needs You"). Cleared the moment the window is visited.
    var attentionText: String? {
        didSet {
            stateChip.text = attentionText.map(L) ?? ""
            stateChip.symbol = attentionText == "Done" ? "checkmark" : "questionmark"
            stateChip.isHidden = attentionText == nil
            needsLayout = true
        }
    }

    /// Rightmost circle: how many commands an agent runs out of sight; open,
    /// it says which ("codex running", "Python +2 running").
    var jobsText: String? {
        didSet {
            guard jobsText != oldValue else { return }
            jobsChip.text = jobsText ?? ""
            jobsChip.countText = jobs.isEmpty ? HeaderChip.jobCount(jobsText ?? "") : String(jobs.count)
            jobsChip.isHidden = jobsText == nil
            window?.invalidateCursorRects(for: jobsChip)
            if jobsText == nil { closeJobsColumn() } else { jobsColumn?.jobs = columnJobs }
            needsLayout = true
        }
    }

    /// Every command behind the jobs chip (0.4.193):
    /// a click on the chip drops them down as a column of pills.
    var jobs: [RunningJob] = [] {
        didSet {
            guard jobs != oldValue else { return }
            if !jobs.isEmpty { jobsChip.countText = String(jobs.count) }
            jobsColumn?.jobs = columnJobs
            needsLayout = true
        }
    }

    /// A Mac older than 0.4.193 sends only the chip's words: one pill of them.
    private var columnJobs: [RunningJob] {
        jobs.isEmpty ? (jobsText.map { [RunningJob(command: $0, since: nil)] } ?? []) : jobs
    }

    private var jobsColumn: JobsColumnView?
    private var columnMonitors: [Any] = []
    private var columnTimer: Timer?
    var isJobsColumnOpen: Bool { jobsColumn != nil }
    /// For tests: the column while it is open.
    var openJobsColumnView: JobsColumnView? { jobsColumn }

    func toggleJobsColumn() { isJobsColumnOpen ? closeJobsColumn() : openJobsColumn() }

    /// Over the window's content, under the chip, above everything in the
    /// window (it is clipped to the window like the rest of its chrome).
    func openJobsColumn() {
        guard jobsColumn == nil, jobsText != nil, let host = superview else { return }
        let column = JobsColumnView()
        column.jobs = columnJobs
        host.addSubview(column, positioned: .above, relativeTo: nil)
        jobsColumn = column
        placeJobsColumn()
        let clicks = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown, .otherMouseDown]) { [weak self] event in
            if let self, event.window === self.window { self.closeJobsColumnUnlessOver(windowPoint: event.locationInWindow) }
            return event
        }
        let keys = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            guard let self, event.keyCode == 53, self.isJobsColumnOpen else { return event }
            return self.escapeClosesJobsColumn(firstResponder: event.window?.firstResponder) ? nil : event
        }
        columnMonitors = [clicks, keys].compactMap { $0 }
        // How long each runs keeps counting while the column is open.
        let t = Timer(timeInterval: 20, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.placeJobsColumn() }
        }
        RunLoop.main.add(t, forMode: .common)
        columnTimer = t
    }

    func closeJobsColumn() {
        guard let column = jobsColumn else { return }
        jobsColumn = nil
        column.removeFromSuperview()
        columnMonitors.forEach(NSEvent.removeMonitor)
        columnMonitors = []
        columnTimer?.invalidate()
        columnTimer = nil
    }

    /// A click anywhere but the chip and the pills closes the column (and
    /// still does what it does there).
    func closeJobsColumnUnlessOver(windowPoint: NSPoint) {
        guard let column = jobsColumn else { return }
        if !jobsChip.isHidden, jobsChip.frame.contains(convert(windowPoint, from: nil)) { return }
        let inColumn = column.convert(windowPoint, from: nil)
        if column.pills.contains(where: { !$0.isHidden && $0.frame.contains(inColumn) }) { return }
        closeJobsColumn()
    }

    /// Esc closes the column. It is swallowed only when this window has the
    /// keyboard: there it meant the column; elsewhere it goes on (Claude
    /// stops on Esc).
    func escapeClosesJobsColumn(firstResponder: NSResponder?) -> Bool {
        closeJobsColumn()
        guard let windowView, let view = firstResponder as? NSView else { return false }
        return view.isDescendant(of: windowView)
    }

    private func placeJobsColumn() {
        guard let column = jobsColumn, let host = column.superview else { return }
        let chip = host.convert(jobsChip.frame, from: self)
        let top = host.convert(bounds, from: self).maxY + 6
        let right = chip.maxX
        let size = column.fit(maxWidth: max(120, right - 10), maxHeight: max(24, host.bounds.height - top - 8))
        column.frame = NSRect(x: right - size.width, y: top, width: size.width, height: size.height)
    }

    override func viewWillMove(toWindow newWindow: NSWindow?) {
        super.viewWillMove(toWindow: newWindow)
        if newWindow == nil { closeJobsColumn() }
    }

    /// Who has a shared note's page open (0.4.109): faces at the right.
    var viewers: [NoteShare.Viewer] = [] {
        didSet {
            guard viewers != oldValue else { return }
            presence.viewers = viewers
            presence.isHidden = viewers.isEmpty
            needsLayout = true
        }
    }

    private let presence = PresenceFacesView()
    private let memory = DrawnLabel()

    /// What the window and its processes take, quiet at the right; amber
    /// from 2 GB (0.4.118).
    var memoryBytes: UInt64? {
        didSet {
            // Set every 15 s on every window: lay out only when it shows
            // something else (0.4.171).
            guard let bytes = memoryBytes, bytes >= 32 << 20 else {
                if !memory.isHidden { memory.isHidden = true; needsLayout = true }
                return
            }
            let label = MemoryWatch.format(bytes)
            memory.textColor = bytes >= 2 << 30 ? Palette.warning : textColor.withAlphaComponent(0.5)
            guard memory.isHidden || memory.stringValue != label else { return }
            memory.stringValue = label
            memory.isHidden = false
            needsLayout = true
        }
    }
    /// A note's size at the right (0.4.146): quiet gray, yellow from half of
    /// what Qeepl takes in one write, red close to it (`NoteSize.limit`).
    var noteBytes: Int? {
        didSet {
            guard let bytes = noteBytes else { size.isHidden = true; needsLayout = true; return }
            let text = NoteSize.format(bytes)
            let color = NoteSize.color(bytes, quiet: textColor.withAlphaComponent(0.5))
            guard text != size.stringValue || color != size.textColor || size.isHidden else { return }
            size.stringValue = text
            size.textColor = color
            size.isHidden = false
            needsLayout = true
        }
    }
    private let size = DrawnLabel()

    private let label = DrawnLabel()
    private let icon = PrerenderedSymbolView(color: Theme.titlebarIcon)
    private let closeButton = CloseDotButton()
    /// Where the close dot sits (titlebar coordinates): the window's resize
    /// grips step aside for it.
    var closeButtonFrame: NSRect { closeButton.frame }
    /// The Mac (or ssh server), Done / Needs You and the commands running,
    /// as circles that open on the pointer (0.4.168).
    private let hostChip = HeaderChip(symbol: "laptopcomputer", fill: Theme.titlebarBackground, ink: Theme.remoteBadgeText)
    private let stateChip = HeaderChip(symbol: "checkmark", fill: Theme.attentionBackground, ink: Theme.attentionText)
    private(set) var jobsChip = HeaderChip(symbol: nil, fill: Theme.jobBackground, ink: Theme.jobText)
    /// A program Qeepl started here (a restore, a wake) until it is up.
    private let startChip = HeaderChip(symbol: nil, fill: Theme.jobBackground, ink: Theme.jobText)
    /// The guest of a shared canvas who can type here; a click ends it.
    private(set) var guestChip = HeaderChip(symbol: "xmark", fill: Theme.jobBackground, ink: Palette.ink)
    /// Right to left.
    private var chips: [HeaderChip] { [guestChip, startChip, jobsChip, stateChip, hostChip] }

    var typingGuest: (name: String, color: NSColor)? {
        didSet {
            guard typingGuest?.name != oldValue?.name || typingGuest?.color != oldValue?.color else { return }
            guestChip.isHidden = typingGuest == nil
            if let g = typingGuest {
                let name = g.name.count > 14 ? g.name.prefix(13) + "…" : g.name[...]
                guestChip.text = L("%@ can type", String(name))
                guestChip.fill = g.color
                guestChip.setHoverTip(L("%@ can type here from the shared canvas. Click to stop.", g.name), after: HoverTip.pause)
            }
            needsLayout = true
        }
    }

    /// How the start of the terminal's program goes, and its name ("Claude"):
    /// a spinner while it starts, a question while its trust dialog waits,
    /// a mark when it does not come up or ends first. Nil once it is up.
    var start: (phase: ProgramStart, program: String)? {
        didSet {
            guard start?.phase != oldValue?.phase || start?.program != oldValue?.program else { return }
            refreshStartChip()
        }
    }

    /// For tests: the start chip's words and whether it spins.
    var startWords: String? { startChip.isHidden ? nil : startChip.text }
    var startSpins: Bool { !startChip.isHidden && startChip.spins }

    private func refreshStartChip() {
        guard let start else {
            startChip.isHidden = true
            needsLayout = true
            return
        }
        let name = start.program
        switch start.phase {
        case .starting:
            startChip.fill = Theme.jobBackground
            startChip.ink = Theme.jobText
            startChip.spins = true
            startChip.text = L("Starting %@…", name)
        case .asking:
            startChip.fill = Theme.attentionBackground
            startChip.ink = Theme.attentionText
            startChip.spins = false
            startChip.symbol = "questionmark"
            startChip.text = L("%@ asks whether to trust this folder", name)
        case .question:
            startChip.fill = Theme.attentionBackground
            startChip.ink = Theme.attentionText
            startChip.spins = false
            startChip.symbol = "questionmark"
            startChip.text = L("%@ waits for your answer", name)
        case .stuck:
            startChip.fill = Theme.attentionBackground
            startChip.ink = Theme.attentionText
            startChip.spins = false
            startChip.symbol = "exclamationmark"
            startChip.text = L("%@ has not started in %@ min", name, String(Int(RestoreTrust.stuckAfter / 60)))
        case .exited:
            startChip.fill = Theme.attentionBackground
            startChip.ink = Theme.attentionText
            startChip.spins = false
            startChip.symbol = "xmark"
            startChip.text = L("%@ ended before it started", name)
        }
        startChip.isHidden = false
        needsLayout = true
    }
    /// For tests: where the title sits, the circles shown.
    var titleFrame: NSRect { label.frame }
    var shownChips: [HeaderChip] { chips.filter { !$0.isHidden } }

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        layer?.backgroundColor = Theme.titlebarBackground.cgColor

        closeButton.onClick = { [weak self] in self?.windowView?.closeRequested() }
        addSubview(closeButton)

        icon.symbol = iconSymbol
        addSubview(icon)

        label.font = NSFont.systemFont(ofSize: 12, weight: .medium)
        label.textColor = Theme.titlebarText
        label.lineBreakMode = .byTruncatingTail
        label.alignment = .center
        addSubview(label)
        dots.isHidden = true
        addSubview(dots)
        themeObserver = NotificationCenter.default.addObserver(forName: .qeeplColorThemeChanged, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.updateTitle()
                self.dots.color = self.workingInk
            }
        }

        refreshHostFill()

        presence.isHidden = true
        addSubview(presence)
        memory.font = NSFont.monospacedDigitSystemFont(ofSize: 10.5, weight: .medium)
        memory.alignment = .right
        memory.isHidden = true
        size.font = NSFont.monospacedDigitSystemFont(ofSize: 10.5, weight: .medium)
        size.alignment = .right
        size.isHidden = true
        size.setHoverTip(L("Note size. Qeepl takes a note of up to %@ in one write", NoteSize.format(NoteSize.limit)), after: HoverTip.pause)
        addSubview(memory)
        addSubview(size)
        guestChip.staysOpen = true
        guestChip.onClick = { CanvasShare.shared.stopTyping() }
        guestChip.showsHandCursor(when: { true })
        jobsChip.onClick = { [weak self] in self?.toggleJobsColumn() }
        jobsChip.showsHandCursor(when: { [weak self] in self?.jobsText != nil })
        for chip in chips {
            chip.onOpenChange = { [weak self] chip in self?.chipOpened(chip) }
            // Under an open chip a circle does not open (0.4.170).
            chip.mayOpen = { [weak self] chip, event in
                guard let self else { return true }
                let p = self.convert(event.locationInWindow, from: nil)
                return !self.chips.contains { $0 !== chip && $0.isOpen && $0.frame.contains(p) }
            }
            addSubview(chip)
        }
    }

    /// A chip opens or closes: it slides to its new width, its words fade.
    /// One open chip at a time: the others close (0.4.170).
    private func chipOpened(_ chip: HeaderChip) {
        if chip.isOpen {
            for other in chips where other !== chip && other.isOpen { other.close() }
        }
        NSAnimationContext.runAnimationGroup({ ctx in
            ctx.duration = HeaderChip.openDuration
            ctx.timingFunction = CAMediaTimingFunction(name: .easeOut)
            ctx.allowsImplicitAnimation = true
            needsLayout = true
            layoutSubtreeIfNeeded()
            for c in chips where c !== chip { c.layoutSubtreeIfNeeded() }
            chip.needsLayout = true
            chip.layoutSubtreeIfNeeded()
            chip.showWords(chip.isOpen)
        }, completionHandler: { [weak self] in self?.closeChipsLeftByPointer() })
    }

    /// The row moved under a still pointer (a chip closed and the one it
    /// went to slid right): a chip the pointer is no longer over closes, as
    /// the pointer's next move would not tell it.
    private func closeChipsLeftByPointer() {
        guard let window else { return }
        let p = convert(window.mouseLocationOutsideOfEventStream, from: nil)
        for chip in chips where chip.isOpen && !chip.frame.insetBy(dx: -2, dy: -4).contains(p) { chip.setOpen(false) }
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    override func layout() {
        super.layout()
        // Its look changed: the window's picture is drawn again (MotionPictures).
        let spinnerOnly = layoutForSpinner && !layoutForOther
        layoutForSpinner = false
        layoutForOther = false
        if !spinnerOnly { enclosingCanvasWindow?.markPictureStale() }
        closeButton.frame = NSRect(x: 10, y: (bounds.height - 12) / 2, width: 12, height: 12)
        icon.frame = NSRect(x: 30, y: (bounds.height - 14) / 2, width: 16, height: 14)
        let inset: CGFloat = 52
        var right = bounds.width - 10
        if !size.isHidden {
            let w = ceil(size.intrinsicContentSize.width)
            size.frame = NSRect(x: right - w, y: ((bounds.height - 14) / 2).rounded(), width: w, height: 14)
            right -= w + 8
        }
        if !memory.isHidden {
            let w = ceil(memory.intrinsicContentSize.width)
            memory.frame = NSRect(x: right - w, y: ((bounds.height - 14) / 2).rounded(), width: w, height: 14)
            right -= w + 8
        }
        if !presence.isHidden {
            presence.textColor = textColor
            presence.ring = layer?.backgroundColor.flatMap { NSColor(cgColor: $0) } ?? Palette.shade // color: data
            let w = presence.preferredWidth
            presence.frame = NSRect(x: right - w, y: ((bounds.height - 18) / 2).rounded(), width: w, height: 18)
            right -= w + 8
        }
        // Circles right to left. The title is placed by their closed size, so
        // it never moves; an open chip grows left from its circle and the
        // circles left of it slide left with it, over the title (
        // the open chip went under its neighbour; one animation moves them all).
        refreshHostFill()
        let s = HeaderChip.size
        let shown = chips.filter { !$0.isHidden }
        let closed = shown.reduce(0) { $0 + $1.closedWidth + 5 }
        let chipsLeft = shown.isEmpty ? right + 8 : right - closed + 5
        // The title moves aside for an open chip, so the chip
        // may take the header up to where the title would start.
        let titleLeft: CGFloat = showsIcon ? inset : 30
        for chip in shown {
            let others = closed - chip.closedWidth - 5
            let room = max(chip.closedWidth, right - titleLeft - others)
            let w = chip.isOpen ? max(chip.closedWidth, min(chip.openWidth, room)) : chip.closedWidth
            chip.frame = NSRect(x: right - w, y: ((bounds.height - s) / 2).rounded(), width: w, height: s)
            right -= w + 5
        }
        // Centred in the window when it fits there; otherwise it takes all
        // the room between the icon and the chips (0.4.168: the symmetric
        // inset cut the title on both sides to "…").
        let symmetric = max(inset, bounds.width - chipsLeft + 8)
        let natural = ceil(label.intrinsicContentSize.width)
        let y = (bounds.height - 16) / 2
        if shown.contains(where: \.isOpen) {
            // A chip is open: the title slides left toward the close dot, as
            // far as it needs, and stays readable beside the chip.
            let space = max(0, right + 5 - 8 - titleLeft)
            // A few points of slack: a field exactly its text's width cuts it to "…".
            label.frame = NSRect(x: titleLeft, y: y, width: min(natural + 6, space), height: 16)
        } else if natural <= bounds.width - symmetric * 2 {
            // As wide as its words, centred by its place: opening a chip then
            // only moves it, and the move is animated with the chip (29.11:
            // a field as wide as the header re-centred its words at once).
            let w = min(natural + 6, bounds.width - symmetric * 2)
            label.frame = NSRect(x: ((bounds.width - w) / 2).rounded(), y: y, width: w, height: 16)
        } else {
            label.frame = NSRect(x: inset, y: y, width: max(0, chipsLeft - 8 - inset), height: 16)
        }
        if working {
            // Right of the words, wherever the title stands; a title cut to "…" leaves them room.
            if label.frame.maxX + WorkingDotsView.width + 6 > chipsLeft - 4 {
                label.frame.size.width = max(0, label.frame.width - WorkingDotsView.width - 6)
            }
            let words = min(natural, label.frame.width - 6)
            let x = (label.frame.midX + words / 2 + 6).rounded()
            dots.frame = NSRect(x: x, y: ((bounds.height - WorkingDotsView.height) / 2).rounded(),
                                width: WorkingDotsView.width, height: WorkingDotsView.height)
        }
        placeJobsColumn()
    }

    /// The open hand: here the window is taken to move it (0.4.160).
    func cursor(atWindowPoint point: NSPoint) -> NSCursor? {
        windowView?.isBeingDragged == true ? .closedHand : .openHand
    }

    /// The hand as a cursor rect too, over all of the header but the window's
    /// grips. AppKit sets the cursor from the cursor rects each time it builds
    /// them again, and it does whenever a view that has some moves or resizes:
    /// a canvas zoomed out shows many such views, and a header without a rect
    /// got the arrow until the next move of the pointer.
    var handArea: NSRect {
        // The visible rect reaches past the bounds (nothing on the canvas
        // clips), so the bounds limit it.
        var area = visibleRect.intersection(bounds)
        if let w = windowView { area = area.intersection(w.convert(w.gripFreeRect, to: self)) }
        return area.isNull ? .zero : area
    }

    override func resetCursorRects() {
        let area = handArea
        if !area.isEmpty, let cursor = cursor(atWindowPoint: .zero) { addCursorRect(area, cursor: cursor) }
    }

    /// Decorative children must never steal the window's drag handle.
    /// In particular NSTextField labels otherwise become text responders.
    override func hitTest(_ point: NSPoint) -> NSView? {
        guard let hit = super.hitTest(point) else { return nil }
        if hit === closeButton { return closeButton }
        // The jobs chip is a button: it opens the column of commands.
        if !jobsChip.isHidden, hit === jobsChip || hit.isDescendant(of: jobsChip) { return jobsChip }
        return self
    }

    /// The card comes from here and the click ends here: past a nil menu
    /// AppKit hands it on to the window, whose own card replaced this one.
    override func rightMouseDown(with event: NSEvent) {
        if let menu = menu(for: event) { NSMenu.popUpContextMenu(menu, with: event, for: self) }
    }

    /// The window's own card, the same as inside it (20.12: the header had
    /// only Lock Window).
    override func menu(for event: NSEvent) -> NSMenu? {
        guard let w = windowView, w.controller != nil else {
            let menu = NSMenu()
            menu.addItem(lockWindowMenuItem())
            return menu
        }
        w.showCard(for: event)
        return nil
    }

    override func mouseDown(with event: NSEvent) {
        if event.clickCount == 2 {
            if let windowView { windowView.controller?.flyToWindow(windowView) }
            return
        }
        windowView?.beginMove(with: event)
    }

    override func mouseDragged(with event: NSEvent) {
        windowView?.mouseDragged(with: event)
    }

    override func mouseUp(with event: NSEvent) {
        windowView?.mouseUp(with: event)
    }
}

// MARK: - Prerendered symbol

/// An SF Symbol rasterized once into a bitmap that serves every zoom level.
/// NSImageView re-renders its symbol whenever the backing scale changes, and
/// inside the magnified canvas that is EVERY frame of a zoom or camera
/// flight: measured as the largest share of our commit time on flights
/// (NSSymbolImageRep draw under display_if_needed, one per window).
final class PrerenderedSymbolView: NSView {
    var color: NSColor {
        didSet {
            guard color != oldValue, !symbol.isEmpty else { return }
            if let lucide { return lucide.tint = color.cgColor }
            layer?.contents = Self.image(symbol, color: color, size: bounds.size)
        }
    }
    /// Lucide's icon for the symbol when it has one (0.4.276): vector, sharp at
    /// every zoom, and with its own motion (`play`).
    private var lucide: LucideLayer?

    private func showSymbol() {
        lucide?.removeFromSuperlayer()
        lucide = nil
        if let name = Lucide.name(forSymbol: symbol), bounds.width > 0,
           let l = LucideLayer(name: name, size: min(bounds.width, bounds.height), lineWidth: 2.6) {
            l.tint = color.cgColor
            l.frame = bounds
            l.contentsScale = Self.scale
            l.setNeedsLayout()
            layer?.contents = nil
            layer?.addSublayer(l)
            lucide = l
        } else if !symbol.isEmpty {
            layer?.contents = Self.image(symbol, color: color, size: bounds.size)
        } else {
            layer?.contents = nil
        }
    }

    /// The icon's motion, when it is Lucide's.
    func play() { lucide?.play() }
    /// Pixels per point of the cached bitmap: covers zoom 3 on a 2x screen.
    private static let scale: CGFloat = 6
    private static var cache: [String: CGImage] = [:]

    var symbol: String = "" {
        didSet {
            guard symbol != oldValue else { return }
            showSymbol()
        }
    }

    init(color: NSColor) {
        self.color = color
        super.init(frame: .zero)
        wantsLayer = true
        layer?.contentsGravity = .resizeAspect
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    override var wantsUpdateLayer: Bool { true }
    override func updateLayer() {}

    override func setFrameSize(_ newSize: NSSize) {
        let changed = newSize != frame.size
        super.setFrameSize(newSize)
        if changed, !symbol.isEmpty { showSymbol() }
    }

    private static func image(_ name: String, color: NSColor, size: NSSize) -> CGImage? {
        guard size.width > 0, size.height > 0 else { return nil }
        let key = "\(name)|\(size.width)x\(size.height)|\(color.description)"
        if let hit = cache[key] { return hit }
        let config = NSImage.SymbolConfiguration(pointSize: 10, weight: .semibold)
            .applying(.init(paletteColors: [color]))
        guard let symbol = NSImage(systemSymbolName: name, accessibilityDescription: nil)?
            .withSymbolConfiguration(config),
              let rep = NSBitmapImageRep(bitmapDataPlanes: nil,
                                         pixelsWide: Int(size.width * scale),
                                         pixelsHigh: Int(size.height * scale),
                                         bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true,
                                         isPlanar: false, colorSpaceName: .deviceRGB,
                                         bytesPerRow: 0, bitsPerPixel: 0) else { return nil }
        rep.size = size
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
        // Aspect-fit and centered, as NSImageView drew it.
        let s = symbol.size
        let k = min(size.width / s.width, size.height / s.height, 1)
        let r = NSRect(x: (size.width - s.width * k) / 2, y: (size.height - s.height * k) / 2,
                       width: s.width * k, height: s.height * k)
        symbol.draw(in: r)
        NSGraphicsContext.restoreGraphicsState()
        let image = rep.cgImage
        cache[key] = image
        return image
    }
}

// MARK: - Drawn label

/// A line of text drawn by its own draw(): on the screen and in a window's
/// picture alike. An NSTextField label goes to a text layer of AppKit's that
/// the screen draws thinner and dimmer than any drawing of it can come out:
/// in the pictures shown while the camera moves the titles, "Asleep" and the
/// memory were brighter (01.12, Kostya's screens: 180 against 137).
final class DrawnLabel: NSView {
    var font = NSFont.systemFont(ofSize: 12) { didSet { changed() } }
    var textColor = Theme.titlebarText { didSet { changed() } }
    var alignment = NSTextAlignment.left { didSet { changed() } }
    var lineBreakMode = NSLineBreakMode.byClipping { didSet { changed() } }
    private var plain = ""
    private var attributed: NSAttributedString?

    var stringValue: String {
        get { attributed?.string ?? plain }
        set { attributed = nil; plain = newValue; changed() }
    }

    /// Its own fonts and colours; the alignment and truncation are the label's.
    var attributedStringValue: NSAttributedString {
        get { attributed ?? NSAttributedString(string: plain, attributes: attributes) }
        set { attributed = newValue; changed() }
    }

    override var isFlipped: Bool { true }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    private var attributes: [NSAttributedString.Key: Any] {
        [.font: font, .foregroundColor: textColor, .paragraphStyle: paragraph]
    }

    private var paragraph: NSParagraphStyle {
        let p = NSMutableParagraphStyle()
        p.alignment = alignment
        p.lineBreakMode = lineBreakMode
        return p
    }

    private var shown: NSAttributedString {
        guard let attributed else { return NSAttributedString(string: plain, attributes: attributes) }
        let text = NSMutableAttributedString(attributedString: attributed)
        text.addAttribute(.paragraphStyle, value: paragraph, range: NSRange(location: 0, length: text.length))
        return text
    }

    /// As an NSTextField label measures: its words and two points each side.
    override var intrinsicContentSize: NSSize {
        NSSize(width: ceil(shown.size().width) + 4, height: ceil(font.ascender - font.descender + font.leading) + 1)
    }

    override func draw(_ dirtyRect: NSRect) {
        guard !stringValue.isEmpty else { return }
        shown.draw(with: NSRect(x: 2, y: 0, width: max(0, bounds.width - 4), height: max(bounds.height, font.pointSize * 1.4)),
                   options: [.usesLineFragmentOrigin, .truncatesLastVisibleLine])
    }

    private func changed() {
        invalidateIntrinsicContentSize()
        needsDisplay = true
        enclosingCanvasWindow?.markPictureStale()
    }

    /// New words the window's picture need not show (a turn of Claude's
    /// spinner in a title): drawn on the screen, the picture stays.
    func setQuietly(_ value: NSAttributedString) {
        attributed = value
        invalidateIntrinsicContentSize()
        needsDisplay = true
    }
}

// MARK: - Status chip

/// A quiet capsule with a properly centered label ("Asleep" on a dimmed
/// window): a bare NSTextField draws its text off-center inside a taller
/// frame.
final class ChipView: NSView {
    private let label = DrawnLabel()

    var text: String = "" {
        didSet {
            label.stringValue = text
            needsLayout = true
        }
    }

    var chipWidth: CGFloat { label.intrinsicContentSize.width + 16 }

    func setAppearance(background: NSColor, text: NSColor) {
        layer?.backgroundColor = background.cgColor
        label.textColor = text
    }

    init(background: NSColor = Theme.attentionBackground, text: NSColor = Theme.attentionText,
         weight: NSFont.Weight = .bold) {
        super.init(frame: .zero)
        wantsLayer = true
        layer?.backgroundColor = background.cgColor
        layer?.cornerRadius = 9
        layer?.cornerCurve = .continuous
        label.font = NSFont.systemFont(ofSize: 10, weight: weight)
        label.textColor = text
        label.alignment = .center
        addSubview(label)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    override func layout() {
        super.layout()
        let size = label.intrinsicContentSize
        label.frame = NSRect(x: (bounds.width - size.width) / 2,
                             y: ((bounds.height - size.height) / 2).rounded(),
                             width: size.width, height: size.height)
    }
}

// MARK: - Close button

final class CloseDotButton: NSView {
    var onClick: (() -> Void)?
    private var hovered = false {
        didSet { needsDisplay = true }
    }

    override init(frame: NSRect) {
        super.init(frame: frame)
        let tracking = NSTrackingArea(rect: .zero,
                                      options: [.mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect],
                                      owner: self)
        addTrackingArea(tracking)
        showsHandCursor()
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    override func draw(_ dirtyRect: NSRect) {
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }
        let circle = bounds.insetBy(dx: 0.5, dy: 0.5)
        ctx.setFillColor(Theme.closeButton.cgColor)
        ctx.fillEllipse(in: circle)
        if hovered {
            ctx.setStrokeColor(Palette.closeGlyph.cgColor)
            ctx.setLineWidth(1.3)
            ctx.setLineCap(.round)
            let inset: CGFloat = 3.6
            ctx.move(to: CGPoint(x: inset, y: inset))
            ctx.addLine(to: CGPoint(x: bounds.width - inset, y: bounds.height - inset))
            ctx.move(to: CGPoint(x: bounds.width - inset, y: inset))
            ctx.addLine(to: CGPoint(x: inset, y: bounds.height - inset))
            ctx.strokePath()
        }
    }

    /// The pointing hand over the dot, in front of the header's open hand.
    override func resetCursorRects() { addCursorRect(bounds, cursor: .pointingHand) }

    override func mouseEntered(with event: NSEvent) { hovered = true }
    override func mouseExited(with event: NSEvent) { hovered = false }
    override func mouseDown(with event: NSEvent) {}
    override func mouseUp(with event: NSEvent) {
        let p = convert(event.locationInWindow, from: nil)
        if bounds.contains(p) { onClick?() }
    }
}


// MARK: - Viewers of a shared note (0.4.109)

/// Overlapping faces of the people who have the shared page open, faded for
/// a tab in the background or behind another window, then "N viewing". The
/// colours match the page's (same hash of the viewer id).
final class PresenceFacesView: NSView {
    var viewers: [NoteShare.Viewer] = [] { didSet { needsDisplay = true } }
    var ring: NSColor = Palette.shade { didSet { needsDisplay = true } }
    var textColor: NSColor = Palette.ink { didSet { needsDisplay = true } }
    override var isFlipped: Bool { true }

    static let palette: [NSColor] = Palette.viewers
    static let size: CGFloat = 16
    static let step: CGFloat = 11
    static let maxFaces = 4

    static func color(for id: String) -> NSColor {
        var h: UInt32 = 0
        for unit in id.utf16 { h = h &* 31 &+ UInt32(unit) }
        return palette[Int(h % UInt32(palette.count))]
    }

    /// "2 viewing" counts only tabs in front right now; the rest are "away"
    /// (0.4.115: a hidden tab kept saying "1 viewing").
    private var label: NSAttributedString {
        let active = viewers.filter(\.active).count
        let away = viewers.count - active
        let text = active > 0 ? "\(active) viewing" + (away > 0 ? " · \(away) away" : "") : "\(away) away"
        return NSAttributedString(string: text, attributes: [
            .font: NSFont.systemFont(ofSize: 11, weight: .medium), .foregroundColor: textColor.withAlphaComponent(0.75)])
    }

    private var discs: Int { min(viewers.count, Self.maxFaces) + (viewers.count > Self.maxFaces ? 1 : 0) }

    var preferredWidth: CGFloat {
        guard discs > 0 else { return 0 }
        return Self.size + CGFloat(discs - 1) * Self.step + 6 + ceil(label.size().width)
    }

    override func draw(_ dirtyRect: NSRect) {
        let d = Self.size
        let y = (bounds.height - d) / 2
        // Right to left, so the first face sits on top.
        for i in stride(from: discs - 1, through: 0, by: -1) {
            let rect = NSRect(x: CGFloat(i) * Self.step, y: y, width: d, height: d)
            ring.setFill()
            NSBezierPath(ovalIn: rect.insetBy(dx: -1.5, dy: -1.5)).fill()
            if i == Self.maxFaces {
                textColor.withAlphaComponent(0.18).setFill()
                NSBezierPath(ovalIn: rect).fill()
                let more = "+\(viewers.count - Self.maxFaces)" as NSString
                let attrs: [NSAttributedString.Key: Any] = [.font: NSFont.systemFont(ofSize: 8.5, weight: .bold), .foregroundColor: textColor]
                let s = more.size(withAttributes: attrs)
                more.draw(at: NSPoint(x: rect.midX - s.width / 2, y: rect.midY - s.height / 2), withAttributes: attrs)
                continue
            }
            let v = viewers[i]
            // Away: a grey face, plainly not looking (0.4.115).
            (v.active ? Self.color(for: v.id) : textColor.withAlphaComponent(0.22)).setFill()
            NSBezierPath(ovalIn: rect).fill()
            // Head and shoulders.
            (v.active ? Palette.ink.withAlphaComponent(0.95) : textColor.withAlphaComponent(0.55)).setFill()
            NSBezierPath(ovalIn: NSRect(x: rect.midX - 2.6, y: rect.minY + 3.2, width: 5.2, height: 5.2)).fill()
            let body = NSBezierPath()
            body.move(to: NSPoint(x: rect.midX - 4.6, y: rect.maxY - 2.6))
            body.curve(to: NSPoint(x: rect.midX + 4.6, y: rect.maxY - 2.6),
                       controlPoint1: NSPoint(x: rect.midX - 4.6, y: rect.midY + 0.6),
                       controlPoint2: NSPoint(x: rect.midX + 4.6, y: rect.midY + 0.6))
            body.close()
            body.fill()
        }
        let text = label
        let s = text.size()
        text.draw(at: NSPoint(x: d + CGFloat(discs - 1) * Self.step + 6, y: (bounds.height - s.height) / 2))
    }
}

/// Three dots that blink in turn right of a working window's title. Each dot is a drawn view, so a
/// picture of the window (cacheDisplay) still has them; the blink is an opacity animation on its layer.
final class WorkingDotsView: NSView {
    static let width: CGFloat = 15.5
    static let height: CGFloat = 4
    static let side: CGFloat = 3.5
    var color: NSColor = Palette.primary { didSet { dots.forEach { $0.color = color } } }
    private var dots: [Dot] = []

    final class Dot: NSView {
        var color: NSColor = Palette.primary { didSet { needsDisplay = true } }
        override func draw(_ dirtyRect: NSRect) { color.setFill(); NSBezierPath(ovalIn: bounds).fill() }
    }

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        for i in 0..<3 {
            let d = Dot(frame: NSRect(x: CGFloat(i) * (Self.side + 2.5), y: (Self.height - Self.side) / 2,
                                     width: Self.side, height: Self.side))
            d.wantsLayer = true
            d.alphaValue = 0.6
            addSubview(d)
            dots.append(d)
        }
    }
    required init?(coder: NSCoder) { fatalError() }

    override var isHidden: Bool { didSet { animate() } }
    override func viewDidMoveToWindow() { super.viewDidMoveToWindow(); animate() }

    /// Each dot lights up for a moment, one after another, 1.2 s around.
    private func animate() {
        let still = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        for (i, d) in dots.enumerated() {
            d.layer?.removeAnimation(forKey: "blink")
            guard !isHidden, window != nil, !still else { continue }
            let a = CAKeyframeAnimation(keyPath: "opacity")
            a.values = [0.25, 1, 0.25, 0.25]
            a.keyTimes = [0, 0.2, 0.4, 1]
            a.duration = 1.2
            a.repeatCount = .infinity
            a.beginTime = CACurrentMediaTime() + Double(i) * 0.2
            a.fillMode = .backwards
            d.layer?.add(a, forKey: "blink")
        }
    }

    override func hitTest(_ point: NSPoint) -> NSView? { nil }
}

/// Settings > Theme > Highlight Working: a working window's title in the theme's primary color with three dots.
enum WorkingHighlight {
    static let defaultsKey = "titles.highlightWorking"
    static var enabled: Bool {
        get { UserDefaults.standard.object(forKey: defaultsKey) as? Bool ?? true }
        set { UserDefaults.standard.set(newValue, forKey: defaultsKey) }
    }
}
