import AppKit

final class NotificationHistoryView: NSView {
    var onSelect: ((String) -> Void)?
    var onDismiss: ((Set<String>) -> Void)?
    var onClearAll: (() -> Void)?
    var reduceMotion: () -> Bool = { NSWorkspace.shared.accessibilityDisplayShouldReduceMotion }
    private(set) var isOpen = false
    let scrollView = NoticeScrollView()
    private let document = NoticeDocumentView()
    private var cards: [NotificationCardView] = []
    /// Under the last card (0.4.139): one click instead of a cross per card.
    let clearButton = BannerPill(dark: true)
    private var notices: [AgentNotice] = []
    private var expanded: Set<AgentNotice.GroupKey> = []
    private var hideTimer: Timer?
    private var resignObserver: NSObjectProtocol?
    private var ownsWheelGesture = false
    private var transitionGeneration: UInt64 = 0
    override var isFlipped: Bool { true }

    override init(frame: NSRect) {
        super.init(frame: frame)
        scrollView.frame = bounds
        scrollView.autoresizingMask = [.width, .height]
        scrollView.drawsBackground = false
        scrollView.contentView.drawsBackground = false
        scrollView.hasVerticalScroller = false
        scrollView.hasHorizontalScroller = false
        scrollView.scrollerStyle = .overlay
        scrollView.horizontalScrollElasticity = .none
        scrollView.verticalScrollElasticity = .none
        scrollView.automaticallyAdjustsContentInsets = false
        scrollView.documentView = document
        scrollView.isHidden = true
        addSubview(scrollView)
        clearButton.title = L("Clear All")
        clearButton.setHoverTip(L("Remove every notification from the list"), after: HoverTip.pause)
        clearButton.translatesAutoresizingMaskIntoConstraints = true
        clearButton.onClick = { [weak self] in self?.clearAll() }
        document.addSubview(clearButton)
        resignObserver = NotificationCenter.default.addObserver(forName: NSWindow.didResignKeyNotification,
            object: nil, queue: .main) { [weak self] note in
                MainActor.assumeIsolated {
                    if (note.object as? NSWindow) === self?.window { self?.hide() }
                }
            }
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }
    deinit {
        hideTimer?.invalidate()
        if let resignObserver { NotificationCenter.default.removeObserver(resignObserver) }
    }

    func setNotices(_ notices: [AgentNotice]) {
        self.notices = notices
        rebuildCards()
    }

    private func rebuildCards() {
        let offset = scrollView.contentView.bounds.origin
        let existing = Dictionary(uniqueKeysWithValues: cards.map { ($0.notice.id, $0) })
        let groups = AgentNotice.grouped(notices)
        let visible = groups.flatMap { group in expanded.contains(group[0].groupKey) ? group : [group[0]] }
        let retained = Set(visible.map(\.id))
        for card in cards where !retained.contains(card.notice.id) { card.removeFromSuperview() }
        cards = visible.map { notice in
            let card = existing[notice.id] ?? NotificationCardView(notice: notice)
            let group = groups.first { $0[0].groupKey == notice.groupKey }!
            let collapsed = group.count > 1 && !expanded.contains(notice.groupKey)
            card.setSeen(notice.isSeen)
            card.configureGroup(count: group[0].id == notice.id ? group.count : 1, collapsed: collapsed)
            card.onToggleGroup = { [weak self] in
                guard let self else { return }
                if self.expanded.contains(notice.groupKey) { self.expanded.remove(notice.groupKey) }
                else { self.expanded.insert(notice.groupKey) }
                self.rebuildCards()
            }
            card.onDismiss = { [weak self] in
                self?.onDismiss?(Set(collapsed ? group.map(\.id) : [notice.id]))
            }
            // An arrival during dismissal must not flash through the fade.
            if !isOpen && !scrollView.isHidden { card.alphaValue = 0 }
            card.onSelect = { [weak self] id in
                self?.hide()
                self?.onSelect?(id)
            }
            if card.superview == nil { document.addSubview(card) }
            return card
        }
        layoutCards()
        scrollView.contentView.scroll(to: NSPoint(x: 0, y: min(offset.y,
            max(0, document.frame.height - scrollView.contentView.bounds.height))))
        if cards.isEmpty { hide() }
    }

    override func layout() {
        super.layout()
        layoutCards()
    }

    /// From the top, where the list opens (0.4.139: it sat at the bottom of a
    /// tall window, far from the corner that calls it), then Clear All.
    private func layoutCards() {
        let width = max(0, bounds.width - 24)
        let total = cards.reduce(CGFloat(0)) { $0 + $1.height(for: width) }
            + CGFloat(max(0, cards.count - 1)) * 9
        let button: CGFloat = cards.isEmpty ? 0 : 14 + UpdateBanner.height
        let height = max(bounds.height, total + button + 24)
        var y: CGFloat = 12
        for card in cards {
            let height = card.height(for: width)
            card.frame = NSRect(x: 12, y: y, width: width, height: height)
            y += height + 9
        }
        clearButton.isHidden = cards.isEmpty
        let w = min(width, clearButton.preferredWidth)
        clearButton.frame = NSRect(x: 12 + (width - w) / 2, y: y - 9 + 14, width: w, height: UpdateBanner.height)
        let size = NSSize(width: bounds.width, height: height)
        if document.frame.size != size { document.setFrameSize(size) }
    }

    func reveal() {
        hideTimer?.invalidate()
        // Off in Settings > Canvas > Notifications.
        guard !cards.isEmpty, !isOpen, !isHidden else { return }
        transitionGeneration &+= 1
        let fromHidden = scrollView.isHidden
        // Refresh relative dates on opening, without a permanent timer.
        for card in cards { card.refreshDate() }
        isOpen = true
        scrollView.isHidden = false
        layoutSubtreeIfNeeded()
        let time = CACurrentMediaTime()
        let reduced = reduceMotion()
        let visibleRect = scrollView.documentVisibleRect
        var visibleIndex = 0
        clearButton.alphaValue = 1
        for card in cards {
            guard card.frame.intersects(visibleRect) else {
                card.finishNoticeAnimation()
                continue
            }
            let delay = fromHidden && !reduced
                ? min(Double(visibleIndex) * NotificationMotion.stagger, NotificationMotion.maximumDelay) : 0
            card.animateNoticeVisibility(true, fromHidden: fromHidden, delay: delay, at: time,
                                         reducedMotion: reduced)
            visibleIndex += 1
        }
    }

    func hide() {
        hideTimer?.invalidate()
        guard isOpen else { return }
        isOpen = false
        transitionGeneration &+= 1
        let generation = transitionGeneration
        let reduced = reduceMotion()
        let time = CACurrentMediaTime()
        for card in cards where card.frame.intersects(scrollView.documentVisibleRect) {
            card.animateNoticeVisibility(false, at: time, reducedMotion: reduced)
        }
        NSAnimationContext.runAnimationGroup { ctx in
            ctx.duration = reduced ? NotificationMotion.reducedDuration : NotificationMotion.exit
            clearButton.animator().alphaValue = 0
        }
        let duration = reduced ? NotificationMotion.reducedDuration : NotificationMotion.exit
        DispatchQueue.main.asyncAfter(deadline: .now() + duration) { [weak self] in
            guard let self, self.transitionGeneration == generation, !self.isOpen else { return }
            self.scrollView.isHidden = true
            for card in self.cards { card.finishNoticeAnimation() }
        }
    }

    private func scheduleHide() {
        hideTimer?.invalidate()
        let timer = Timer(timeInterval: 0.6, repeats: false) { [weak self] _ in self?.hide() }
        hideTimer = timer
        RunLoop.main.add(timer, forMode: .common)
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        for area in trackingAreas { removeTrackingArea(area) }
        let options: NSTrackingArea.Options = [.mouseEnteredAndExited, .activeInKeyWindow]
        addTrackingArea(NSTrackingArea(rect: NSRect(x: 0, y: 0, width: 40, height: 40),
            options: options, owner: self, userInfo: ["corner": true]))
        addTrackingArea(NSTrackingArea(rect: bounds, options: options, owner: self,
            userInfo: ["corner": false]))
    }

    override func mouseEntered(with event: NSEvent) {
        if event.trackingArea?.userInfo?["corner"] as? Bool != false
            || (!isOpen && !scrollView.isHidden) { reveal() }
        else if isOpen { hideTimer?.invalidate() }
    }

    override func mouseExited(with event: NSEvent) {
        if event.trackingArea?.userInfo?["corner"] as? Bool == true,
           bounds.contains(convert(event.locationInWindow, from: nil)) { return }
        scheduleHide()
    }

    func ownsScroll(at windowPoint: NSPoint) -> Bool {
        isOpen && bounds.contains(convert(windowPoint, from: nil))
    }

    func routeScroll(_ event: NSEvent) -> Bool {
        let fresh = event.phase.contains(.began) || event.phase.contains(.mayBegin)
            || (event.phase.isEmpty && event.momentumPhase.isEmpty)
        if fresh { ownsWheelGesture = ownsScroll(at: event.locationInWindow) }
        guard ownsWheelGesture else { return false }
        scrollView.scrollWheel(with: event)
        return true
    }

    /// Option-right-click clears too, also in the transparent gaps (the
    /// button under the list came in 0.4.139).
    func contextMenu(for event: NSEvent) -> NSMenu? {
        guard isOpen, event.modifierFlags.contains(.option),
              bounds.contains(convert(event.locationInWindow, from: nil)) else { return nil }
        let menu = NSMenu()
        let clear = NSMenuItem(title: L("Clear All"), action: #selector(clearAll), keyEquivalent: "")
        clear.target = self
        menu.addItem(clear)
        return menu
    }

    func presentContextMenu(for event: NSEvent) -> Bool {
        guard let menu = contextMenu(for: event) else { return false }
        hideTimer?.invalidate()
        NSMenu.popUpContextMenu(menu, with: event, for: self)
        return true
    }

    @objc private func clearAll() { onClearAll?() }

    /// The stack has no surface of its own. Empty margins, rounded corners
    /// and gaps keep the ordinary canvas/application-underneath hit target.
    override func hitTest(_ point: NSPoint) -> NSView? {
        guard isOpen, !isHidden else { return nil }
        let local = convert(point, from: superview)
        guard bounds.contains(local) else { return nil }
        for card in cards {
            let p = card.convert(local, from: self)
            if NSBezierPath(roundedRect: card.bounds, xRadius: 20, yRadius: 20).contains(p) {
                return card.hitTest(document.convert(local, from: self))
            }
        }
        if !clearButton.isHidden {
            let p = clearButton.convert(local, from: self)
            if NSBezierPath(roundedRect: clearButton.bounds, xRadius: UpdateBanner.height / 2, yRadius: UpdateBanner.height / 2).contains(p) {
                return clearButton
            }
        }
        return nil
    }
}

private final class NoticeDocumentView: NSView {
    override var isFlipped: Bool { true }
}

/// Keep wheel and trackpad momentum inside the history, including at the
/// ends. There is deliberately no scroller chrome or canvas scroll fallback.
final class NoticeScrollView: NSScrollView {
    override func scrollWheel(with event: NSEvent) {
        guard let documentView else { return }
        let delta = event.scrollingDeltaY * (event.hasPreciseScrollingDeltas ? 1 : 16)
        let maxY = max(0, documentView.frame.height - contentView.bounds.height)
        let y = min(maxY, max(0, contentView.bounds.minY - delta))
        contentView.scroll(to: NSPoint(x: 0, y: y))
        reflectScrolledClipView(contentView)
    }
}

/// Only this individual rounded card has a material; no sheet sits behind
/// the list. Dimensions match the approved preview, with a 1 pt text gap.
final class NotificationCardView: NSView {
    static let textGap: CGFloat = 1
    var onSelect: ((String) -> Void)?
    var onDismiss: (() -> Void)?
    var onToggleGroup: (() -> Void)?
    private(set) var isCollapsedGroup = false
    let notice: AgentNotice
    let dismissButton = HandButton()
    let groupButton = HandButton()
    private let material = NSVisualEffectView()
    private let tint = NSView()
    private let icon = NSImageView()
    let titleLabel = NSTextField(labelWithString: "")
    let bodyLabel = NSTextField(wrappingLabelWithString: "")
    let dateLabel = NSTextField(labelWithString: "")
    override var isFlipped: Bool { true }

    init(notice: AgentNotice) {
        self.notice = notice
        super.init(frame: .zero)
        showsHandCursor()
        wantsLayer = true
        layer?.cornerRadius = 20
        layer?.cornerCurve = .continuous
        layer?.masksToBounds = true
        layer?.borderWidth = 0.5
        layer?.borderColor = Palette.ink.withAlphaComponent(0.15).cgColor
        material.material = .hudWindow
        material.blendingMode = .withinWindow
        material.state = .active
        material.wantsLayer = true
        addSubview(material)
        tint.wantsLayer = true
        addSubview(tint)
        applyTint()
        icon.wantsLayer = true
        icon.layer?.cornerRadius = 9
        icon.layer?.backgroundColor = Palette.gray(0.89).cgColor
        icon.image = NSImage(size: NSSize(width: 22, height: 22), flipped: false) { _ in
            Palette.gray(0.2).setStroke()
            let path = NSBezierPath()
            path.lineWidth = 1.7
            path.lineCapStyle = .round
            path.lineJoinStyle = .round
            path.move(to: NSPoint(x: 4, y: 16))
            path.line(to: NSPoint(x: 9, y: 11))
            path.line(to: NSPoint(x: 4, y: 6))
            path.move(to: NSPoint(x: 12, y: 6))
            path.line(to: NSPoint(x: 18, y: 6))
            path.stroke()
            return true
        }
        icon.contentTintColor = Palette.gray(0.2)
        icon.imageScaling = .scaleNone
        addSubview(icon)
        titleLabel.stringValue = notice.title
        titleLabel.font = .systemFont(ofSize: 13, weight: .semibold)
        titleLabel.lineBreakMode = .byTruncatingTail
        bodyLabel.stringValue = notice.body
        bodyLabel.font = .systemFont(ofSize: 13)
        bodyLabel.maximumNumberOfLines = 3
        bodyLabel.lineBreakMode = .byTruncatingTail
        dateLabel.font = .systemFont(ofSize: 11)
        dateLabel.textColor = Palette.ink.withAlphaComponent(0.55)
        dateLabel.alignment = .right
        for label in [titleLabel, bodyLabel, dateLabel] {
            label.isSelectable = false
            addSubview(label)
        }
        dismissButton.image = Lucide.image("x", size: 11, lineWidth: 2.4)
        dismissButton.setAccessibilityLabel(L("Remove notification"))
        dismissButton.target = self
        dismissButton.action = #selector(dismissNotice)
        dismissButton.isHidden = true
        groupButton.font = .systemFont(ofSize: 10, weight: .semibold)
        groupButton.target = self
        groupButton.action = #selector(toggleGroup)
        groupButton.isHidden = true
        for button in [dismissButton, groupButton] {
            button.isBordered = false
            button.wantsLayer = true
            button.layer?.backgroundColor = Palette.gray(0.32).cgColor
            button.layer?.cornerRadius = 10
            button.contentTintColor = Palette.ink
            addSubview(button)
        }
        refreshDate()
        setAccessibilityElement(true)
        setAccessibilityRole(.button)
        setAccessibilityLabel("\(notice.title), \(notice.body), \(notice.date.formatted())")
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    func configureGroup(count: Int, collapsed: Bool) {
        isCollapsedGroup = collapsed
        groupButton.isHidden = count < 2
        groupButton.title = collapsed ? "\(count)" : "−"
        groupButton.setAccessibilityLabel(collapsed ? L("Expand %d notifications", count) : L("Collapse notifications"))
        dismissButton.setAccessibilityLabel(collapsed ? L("Remove the group") : L("Remove notification"))
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        for area in trackingAreas { removeTrackingArea(area) }
        addTrackingArea(NSTrackingArea(rect: bounds, options: [.mouseEnteredAndExited, .activeInKeyWindow],
                                     owner: self, userInfo: nil))
    }
    override func mouseEntered(with event: NSEvent) {
        dismissButton.isHidden = false
        hovered = true
    }
    override func mouseExited(with event: NSEvent) {
        dismissButton.isHidden = true
        hovered = false
    }
    // The whole card is a button: pointer cursor and a lighter tint on hover (0.4.55).
    override func resetCursorRects() { addCursorRect(bounds, cursor: .pointingHand) }

    private var seen = false
    private var hovered = false { didSet { applyTint() } }

    /// Seen cards are darker and their text dimmer than fresh ones.
    func setSeen(_ value: Bool) {
        guard value != seen else { return }
        seen = value
        applyTint()
        for label in [titleLabel, bodyLabel] { label.alphaValue = value ? 0.6 : 1 }
    }

    private func applyTint() {
        let white: CGFloat = (seen ? 0.12 : 0.23) + (hovered ? 0.07 : 0)
        tint.layer?.backgroundColor = Palette.gray(white, alpha: seen ? 0.8 : 0.65).cgColor
    }
    @objc private func dismissNotice() { onDismiss?() }
    @objc private func toggleGroup() { onToggleGroup?() }

    override func hitTest(_ point: NSPoint) -> NSView? {
        let p = convert(point, from: superview)
        guard bounds.contains(p) else { return nil }
        for button in [dismissButton, groupButton] where !button.isHidden && button.frame.contains(p) { return button }
        return self
    }

    func refreshDate() {
        let formatter = DateFormatter()
        formatter.timeStyle = .short
        if !Calendar.current.isDateInToday(notice.date) {
            formatter.dateStyle = .short
            formatter.doesRelativeDateFormatting = true
        }
        dateLabel.stringValue = formatter.string(from: notice.date)
        needsLayout = true
    }

    private func bodyHeight(for width: CGFloat) -> CGFloat {
        // Match the preview's line-height, and leave enough space for three
        // lines when an agent sends a longer permission question.
        let measured = bodyLabel.cell?.cellSize(forBounds: NSRect(x: 0, y: 0,
            width: max(1, width - 74), height: 1000)).height ?? 18
        return min(54, max(18, ceil(measured)))
    }

    func height(for width: CGFloat) -> CGFloat {
        max(76, 28 + 18 + Self.textGap + bodyHeight(for: width))
    }

    override func layout() {
        super.layout()
        material.frame = bounds
        tint.frame = bounds
        icon.frame = NSRect(x: 14, y: (bounds.height - 34) / 2, width: 34, height: 34)
        let textWidth = max(1, bounds.width - 74)
        let bodyHeight = bodyHeight(for: bounds.width)
        let textTop = (bounds.height - (18 + Self.textGap + bodyHeight)) / 2
        let dateWidth = min(ceil(dateLabel.intrinsicContentSize.width), textWidth * 0.52)
        titleLabel.frame = NSRect(x: 60, y: textTop, width: max(1, textWidth - dateWidth - 8), height: 18)
        dateLabel.frame = NSRect(x: bounds.width - 14 - dateWidth, y: textTop + 2,
                                width: dateWidth, height: 16)
        bodyLabel.frame = NSRect(x: 60, y: textTop + 18 + Self.textGap, width: textWidth, height: bodyHeight)
        dismissButton.frame = NSRect(x: 5, y: 5, width: 20, height: 20)
        groupButton.frame = NSRect(x: 34, y: icon.frame.maxY - 10, width: 22, height: 20)
    }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override func mouseDown(with event: NSEvent) {}
    override func mouseUp(with event: NSEvent) {
        guard bounds.contains(convert(event.locationInWindow, from: nil)) else { return }
        if isCollapsedGroup { onToggleGroup?() } else { onSelect?(notice.windowID) }
    }
    override func accessibilityPerformPress() -> Bool {
        if isCollapsedGroup { onToggleGroup?() } else { onSelect?(notice.windowID) }
        return true
    }
}
