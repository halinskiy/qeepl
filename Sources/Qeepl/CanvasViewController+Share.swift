import AppKit

/// Sharing from the right-click cards, the mark that the canvas is open to guests, and
/// their pointers over it (0.4.469).
extension CanvasViewController {
    func setupCanvasShare() {
        guestPointers.frame = view.bounds
        guestPointers.autoresizingMask = [.width, .height]
        view.addSubview(guestPointers, positioned: .above, relativeTo: snapOverlay)
        sharePill.isHidden = true
        sharePill.onClick = { [weak self] in self?.showShareCard() }
        view.addSubview(sharePill)
        let share = CanvasShare.shared
        share.onChange = { [weak self] in self?.refreshCanvasShare() }
        share.pointersMoved = { [weak self] in self?.refreshGuestPointers() }
        share.ownPointer = { [weak self] in self?.pointerOnCanvas() }
        share.start(self)
        refreshCanvasShare()
    }

    /// Where the person's pointer is on the canvas, while Qeepl is in front.
    private func pointerOnCanvas() -> CGPoint? {
        guard NSApp.isActive, let window = view.window, window.isVisible else { return nil }
        let p = view.convert(window.mouseLocationOutsideOfEventStream, from: nil)
        guard view.bounds.contains(p) else { return nil }
        let c = camera()
        return CGPoint(x: c.center.x + (p.x - view.bounds.midX) / c.zoom, y: c.center.y - (p.y - view.bounds.midY) / c.zoom)
    }

    /// A canvas point on the screen, in `view`.
    func screenPoint(ofCanvas p: CGPoint) -> CGPoint {
        let c = camera()
        return CGPoint(x: view.bounds.midX + (p.x - c.center.x) * c.zoom, y: view.bounds.midY - (p.y - c.center.y) * c.zoom)
    }

    func refreshGuestPointers() {
        guestPointers.show(CanvasShare.shared.guests.compactMap { g in
            g.at.map { (g.id, g.shownName, screenPoint(ofCanvas: $0)) }
        })
    }

    func refreshCanvasShare() {
        let share = CanvasShare.shared
        sharePill.isHidden = !share.isOn
        if !share.isOn { sharePill.forget() }
        if share.isOn {
            let typist = share.connected ? share.typist : nil
            sharePill.show(typist.map { L("%@ can type", share.label(of: $0)) } ?? Self.shareWords(connected: share.connected, guests: share.guests.count),
                           live: share.connected, stays: typist != nil)
        }
        placeSharePill()
        refreshGuestPointers()
    }

    static func shareWords(connected: Bool, guests: Int) -> String {
        if !connected { return L("Shared, no connection") }
        switch guests {
        case 0: return L("Shared by link")
        case 1: return L("Shared, 1 guest")
        default: return L("Shared, %d guests", guests)
        }
    }

    func placeSharePill() {
        sharePill.setFrameOrigin(NSPoint(x: 14, y: view.bounds.height - sharePill.frame.height - 14 - UpdateBanner.shared.reservedHeight))
    }

    private func showShareCard() {
        let card = CardMenu(rows: shareCardRows())
        card.show(in: view, at: NSPoint(x: sharePill.frame.minX, y: sharePill.frame.minY - 6))
    }

    func shareCardRows() -> [[CardItem]] {
        [[CardItem(title: L("Copy Link"), symbol: "link") { [weak self] in self?.copyCanvasLinkAction(nil) },
          CardItem(title: L("Open Link"), symbol: "arrow.up.forward.square") { [weak self] in self?.openCanvasLinkAction(nil) },
          CardItem(title: L("Select Shared Windows"), symbol: "macwindow") { [weak self] in self?.selectSharedWindows() }],
         (CanvasShare.shared.typist.map { [stopTypingItem($0)] } ?? []) +
         [CardItem(title: L("Stop Sharing"), symbol: "xmark") { [weak self] in self?.stopSharingCanvasAction(nil) }]]
    }

    private func selectSharedWindows() {
        let shown = CanvasShare.shared.shownWindows()
        for w in canvasWindows { w.isSelected = shown.contains { $0 === w } }
    }

    // MARK: - Right click

    /// Sharing in a window's card (20.12, out of the File menu): the window,
    /// or all the selected ones when it is one of them. Without the Select tool
    /// one starts from any window and adds the others one by one, under the
    /// same link.
    func shareCardItems(for w: CanvasWindowView) -> [CardItem] {
        let share = CanvasShare.shared, shown = share.shownWindows()
        let selected = canvasWindows.filter { $0.isSelected && !$0.isClosing }
        let picked = w.isSelected && selected.count > 1 ? selected : [w]
        let new = picked.filter { p in !shown.contains { $0 === p } }
        if shown.isEmpty {
            return [shareItem(picked.count > 1 ? L("Share %d Windows", picked.count) : L("Share Window")) { [weak self] in
                self?.shareCanvas(picked)
            }]
        }
        if !new.isEmpty {
            return [CardItem(title: new.count > 1 ? L("Add %d to Share", new.count) : L("Add to Share"),
                             symbol: "square.and.arrow.up") { [weak self] in
                self?.shareCanvas(CanvasShare.shared.shownWindows() + new)
            }]
        }
        var items = sharedCardItems()
        let rest = shown.filter { s in !picked.contains { $0 === s } }
        if share.state?.all == false, !rest.isEmpty {
            items.insert(CardItem(title: picked.count > 1 ? L("Hide %d from Guests", picked.count) : L("Hide from Guests"),
                                  symbol: "eye.slash") { CanvasShare.shared.keep(rest) }, at: 1)
        }
        if picked.count == 1, w.contentPane is NotePane {
            let on = share.canEdit(w), allowed = CanvasShare.allows(.edit)
            items.insert(CardItem(title: on ? L("Stop Guests Editing") : L("Let Guests Edit"), symbol: on ? "pencil.slash" : "pencil",
                                  enabled: on || allowed, tip: on || allowed ? nil : L("Guest editing is off")) {
                CanvasShare.shared.letEdit(w, !on)
            }, at: 1)
        }
        if picked.count == 1 { items.insert(contentsOf: typingCardItems(for: w), at: 1) }
        return items
    }

    /// Sharing in the card of the empty canvas.
    func shareCanvasCardItems() -> [CardItem] {
        if CanvasShare.shared.isOn { return sharedCardItems() }
        let selected = canvasWindows.filter { $0.isSelected && !$0.isClosing }
        if selected.count > 1 {
            return [shareItem(L("Share %d Windows", selected.count)) { [weak self] in self?.shareCanvas(selected) }]
        }
        guard !canvasWindows.isEmpty else { return [] }
        return [shareItem(L("Share Canvas…")) { [weak self] in self?.shareAllWindowsAction(nil) }]
    }


    /// Grey until Canvas Sharing is on in Settings, with the way there under
    /// the pointer (26.12). On Free it stays a door to Pro, as before.
    private func shareItem(_ title: String, action: @escaping () -> Void) -> CardItem {
        let ready = !Licensing.pro || CanvasShare.isReady
        return CardItem(title: title, symbol: "square.and.arrow.up", enabled: ready,
                        tip: ready ? nil : L("Canvas Sharing is off"), action: action)
    }

    private func sharedCardItems() -> [CardItem] {
        [CardItem(title: L("Copy Canvas Link"), symbol: "link") { [weak self] in self?.copyCanvasLinkAction(nil) },
         CardItem(title: L("Stop Sharing Canvas"), symbol: "xmark") { [weak self] in self?.stopSharingCanvasAction(nil) }]
    }

    /// Everything, and what opens later: asked once more, the canvas holds
    /// terminals with whatever they print.
    @objc func shareAllWindowsAction(_ sender: Any?) {
        guard !canvasWindows.isEmpty, let window = view.window else { return }
        let alert = NSAlert()
        alert.messageText = L("Share every window of this canvas?")
        alert.informativeText = L("Anyone with the link sees all its terminals and notes live, and every window you open here later. They cannot type or change anything unless you let them, window by window.")
        alert.addButton(withTitle: L("Share All"))
        alert.addButton(withTitle: L("Cancel"))
        alert.beginSheetModal(for: window) { [weak self] r in
            if r == .alertFirstButtonReturn { self?.shareCanvas(nil) }
        }
    }

    private func shareCanvas(_ windows: [CanvasWindowView]?) {
        guard Licensing.pro else { return showSettings(.pro) }
        guard CanvasShare.shared.isAvailable else {
            showSettings(.canvasSharing) { [weak self] ok in if ok { self?.shareCanvas(windows) } }
            return
        }
        Toast.shared.show(L("Sharing…"), kind: .progress, duration: nil)
        let profile = session.activeProfileID
        Task { @MainActor in
            do {
                CopyTarget.putShared(try await CanvasShare.shared.share(windows, profile: profile))
            } catch {
                Log.error("share", "canvas share failed: \(error.localizedDescription)")
                Toast.shared.show(L("Couldn't share: %@", error.localizedDescription), kind: .error, duration: 4)
            }
        }
    }

    @objc func copyCanvasLinkAction(_ sender: Any?) {
        if let url = CanvasShare.shared.url { CopyTarget.putShared(url) }
    }

    @objc func openCanvasLinkAction(_ sender: Any?) {
        if let url = CanvasShare.shared.url { LinkCard.open(url) }
    }

    @objc func stopSharingCanvasAction(_ sender: Any?) {
        CanvasShare.shared.stop()
        Toast.shared.show(L("Sharing stopped"), kind: .info, duration: 3)
    }
}

/// The mark that the canvas is shared: a small dot in the corner. Its words
/// come out under the pointer and for a few seconds when something changed,
/// then it is a dot again (20.12: the white pill that always stood there was
/// too loud). A click opens the card with Copy Link and Stop Sharing.
final class CanvasSharePill: BannerControl {
    static let height: CGFloat = 30
    static let wordsStay: TimeInterval = 4
    private let label = NSTextField(labelWithString: "")
    private let dot = CALayer()
    private var fold: Timer?
    private(set) var isOpen = false
    /// The words stay: a guest can type.
    private var stays = false
    var title: String { label.stringValue }

    override init(frame: NSRect) {
        super.init(frame: frame)
        translatesAutoresizingMaskIntoConstraints = true
        layer?.cornerRadius = Self.height / 2
        layer?.cornerCurve = .continuous
        layer?.masksToBounds = true
        label.font = .systemFont(ofSize: 13, weight: .medium)
        label.textColor = Palette.ink.withAlphaComponent(0.85)
        addSubview(label)
        dot.cornerRadius = 4
        dot.frame = CGRect(x: 11, y: 11, width: 8, height: 8)
        layer?.addSublayer(dot)
        setFrameSize(NSSize(width: Self.height, height: Self.height))
        restyle()
    }

    required init?(coder: NSCoder) { fatalError("not used") }

    func show(_ words: String, live: Bool, stays: Bool = false) {
        let held = self.stays != stays
        self.stays = stays
        dot.backgroundColor = (live ? Palette.success.dark : Palette.neutral(0x8A8A8E)).cgColor
        guard words != title else {
            if held { restyle() }
            return
        }
        label.stringValue = words
        setAccessibilityLabel(words)
        let s = label.intrinsicContentSize
        label.frame = NSRect(x: 28, y: round((Self.height - s.height) / 2), width: ceil(s.width) + 2, height: s.height)
        fold?.invalidate()
        let t = Timer(timeInterval: Self.wordsStay, repeats: false) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.fold = nil
                self?.restyle()
            }
        }
        RunLoop.main.add(t, forMode: .common)
        fold = t
        restyle()
    }

    /// The share ended: the next one tells its words anew.
    func forget() {
        fold?.invalidate()
        fold = nil
        stays = false
        label.stringValue = ""
        restyle()
    }

    override func restyle() {
        isOpen = !title.isEmpty && (hovered || stays || fold != nil)
        let width = isOpen ? label.frame.maxX + 12 : Self.height
        NSAnimationContext.runAnimationGroup { ctx in
            ctx.duration = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion || window == nil ? 0 : 0.18
            ctx.allowsImplicitAnimation = true
            animator().setFrameSize(NSSize(width: width, height: Self.height))
            label.animator().alphaValue = isOpen ? 1 : 0
            layer?.backgroundColor = (!isOpen ? Theme.hudBackground.withAlphaComponent(0) : pressed ? Palette.neutral(0x3A3A3C)
                                      : hovered ? Palette.neutral(0x2E2E30) : Theme.hudBackground).cgColor
            layer?.borderWidth = isOpen ? 1 : 0
            layer?.borderColor = Theme.hudBorder.cgColor
            dot.opacity = isOpen ? 1 : 0.6
        }
    }
}

/// Guests' pointers with their names, over the canvas and never in the way.
final class GuestPointersView: NSView {
    private final class Pointer {
        let arrow = CAShapeLayer()
        let tag = CALayer()
        let name = CATextLayer()
        var words = ""
    }
    private var pointers: [String: Pointer] = [:]
    var shownIDs: Set<String> { Set(pointers.keys) }

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
    }

    required init?(coder: NSCoder) { fatalError("not used") }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    /// The color the page gives the same guest.
    static func color(_ id: String) -> NSColor {
        let h = id.unicodeScalars.reduce(UInt32(0)) { $0 &* 31 &+ $1.value }
        return Palette.guests[Int(h) % Palette.guests.count]
    }

    func show(_ list: [(id: String, name: String, at: CGPoint)]) {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        defer { CATransaction.commit() }
        let ids = Set(list.map(\.id))
        for (id, p) in pointers where !ids.contains(id) {
            p.arrow.removeFromSuperlayer()
            pointers[id] = nil
        }
        for g in list {
            let p = pointers[g.id] ?? make(g.id)
            if p.words != g.name { name(p, g.name) }
            p.arrow.position = g.at
            p.arrow.isHidden = !bounds.contains(g.at)
        }
    }

    private func make(_ id: String) -> Pointer {
        let p = Pointer(), color = Self.color(id).cgColor
        let path = CGMutablePath()
        path.addLines(between: [CGPoint(x: 0, y: 0), CGPoint(x: 15.5, y: -9), CGPoint(x: 8.5, y: -10.8), CGPoint(x: 4.9, y: -17.4)])
        path.closeSubpath()
        p.arrow.path = path
        p.arrow.fillColor = color
        p.arrow.strokeColor = Palette.ink.cgColor
        p.arrow.lineWidth = 1.5
        p.arrow.lineJoin = .round
        p.tag.backgroundColor = color
        p.tag.cornerRadius = 8
        p.name.font = NSFont.systemFont(ofSize: 13, weight: .semibold)
        p.name.fontSize = 13
        p.name.foregroundColor = Palette.ink.cgColor
        p.name.truncationMode = .end
        p.name.contentsScale = window?.backingScaleFactor ?? 2
        p.tag.addSublayer(p.name)
        p.arrow.addSublayer(p.tag)
        layer?.addSublayer(p.arrow)
        pointers[id] = p
        return p
    }

    private func name(_ p: Pointer, _ words: String) {
        p.words = words
        p.name.string = words
        let w = min(200, ceil((words as NSString).size(withAttributes: [.font: NSFont.systemFont(ofSize: 13, weight: .semibold)]).width) + 1)
        p.tag.frame = CGRect(x: 14, y: -42, width: w + 16, height: 24)
        p.name.frame = CGRect(x: 8, y: 4, width: w, height: 16)
    }
}
