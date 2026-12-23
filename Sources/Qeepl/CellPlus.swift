import AppKit

/// The plus in an empty cell: a dashed outline the
/// size of a window with a plus in its middle. On an empty canvas one plus
/// always waits at the camera and makes a terminal at once; with windows
/// around, holding Option over a free cell next to a window shows its plus,
/// and a click opens the canvas card for that cell. The plus is the dock knob
/// with a plus icon (consistency): white at rest, on hover the
/// knob's own fill and its 1.15 growth.
final class CellPlusLayerView: NSView {
    weak var controller: CanvasViewController?
    private(set) var cells: [CanvasGrid.Slot: PlusCellView] = [:]
    override var isFlipped: Bool { true }

    /// The whole cell takes the mouse, not only the knob (29.11: the
    /// pluses beside windows reacted only right on the plus).
    override func hitTest(_ point: NSPoint) -> NSView? {
        let local = convert(point, from: superview)
        return cells.values.first { $0.frame.contains(local) }
    }

    /// Shows exactly these cells: new ones fade in, gone ones fade out.
    func show(_ slots: [CanvasGrid.Slot], zoom: CGFloat, knobScale: CGFloat, empty: Bool) {
        let wanted = Set(slots)
        for (slot, cell) in cells where !wanted.contains(slot) {
            // A held cell only goes out of sight: the drag on it goes on.
            if cell.isHeld { cell.outOfSight = true; continue }
            cells[slot] = nil
            cell.fadeOut()
        }
        for slot in slots {
            let frame = CanvasGrid.frame(slot)
            let cell = cells[slot] ?? {
                let c = PlusCellView(frame: frame)
                c.knob.onClick = { [weak self, weak c] in
                    guard let self, let c else { return }
                    self.controller?.cellPlusClicked(slot, empty: c.makesTerminal)
                }
                addSubview(c)
                cells[slot] = c
                c.fadeIn()
                return c
            }()
            cell.outOfSight = false
            cell.frame = frame
            cell.makesTerminal = empty
            cell.restyle(zoom: zoom, knobScale: knobScale)
        }
    }
}

final class PlusCellView: NSView {
    let knob = PlusKnob()
    /// "New terminal" under the plus of an empty canvas (close
    /// to it, the two centered together).
    let caption = NSTextField(labelWithString: L("New terminal"))
    private let outline = CAShapeLayer()
    var makesTerminal = false
    override var isFlipped: Bool { true }

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        layer?.addSublayer(outline)
        outline.fillColor = nil
        outline.lineCap = .butt
        addSubview(knob)
        caption.textColor = Wallpaper.ink.withAlphaComponent(0.55)
        caption.alignment = .center
        caption.isHidden = true
        addSubview(caption)
        setAccessibilityElement(false)
        showsHandCursor()
    }
    required init?(coder: NSCoder) { fatalError("not used") }

    override func hitTest(_ point: NSPoint) -> NSView? { frame.contains(point) ? self : nil }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    // Only a click makes a window (0.4.354). Pressing a plus and dragging pans
    // the canvas like the hand: the pluses sit all around the windows, and a
    // drag that started on one used to end in a new window. A press held
    // longer than a click does nothing.
    /// How far the pointer may wander and still click, in screen points.
    static let clickSlop: CGFloat = 4
    /// Held longer than this, the press is not a click.
    static let clickLimit: TimeInterval = 0.5
    private var pressPoint: NSPoint?
    private var pressTime: TimeInterval = 0
    private var lastPoint = NSPoint.zero
    private var moved = false
    private var holdTimer: Timer?
    /// The button is down on this cell: it must stay in the layer until the
    /// button comes up, AppKit sends the rest of the drag to it.
    var isHeld: Bool { pressPoint != nil }
    /// Not wanted any more but still held: invisible until the button is up.
    var outOfSight = false { didSet { if outOfSight != oldValue { alphaValue = outOfSight ? 0 : 1 } } }
    /// The canvas follows this press like the hand.
    private(set) var isPanning = false
    private var canvas: CanvasViewController? { (superview as? CellPlusLayerView)?.controller }

    override func mouseDown(with event: NSEvent) {
        pressPoint = event.locationInWindow
        lastPoint = event.locationInWindow
        pressTime = event.timestamp
        moved = false
        isPanning = false
        knob.cellPressed = true
        holdTimer?.invalidate()
        // The knob lets go when the press stops being a click, so the hand
        // knows the release will not open anything.
        holdTimer = Timer.scheduledTimer(withTimeInterval: Self.clickLimit, repeats: false) { [weak self] _ in
            MainActor.assumeIsolated { self?.knob.cellPressed = false }
        }
    }

    override func mouseDragged(with event: NSEvent) {
        guard let start = pressPoint else { return }
        let p = event.locationInWindow
        if !moved {
            guard hypot(p.x - start.x, p.y - start.y) > Self.clickSlop else { return }
            moved = true
            knob.cellPressed = false
            holdTimer?.invalidate()
            isPanning = canvas?.cameraLockedOnEmptyCanvas == false
            canvas?.updateCellPlus()
        }
        guard isPanning, let canvas else { lastPoint = p; return }
        NSCursor.closedHand.set()
        // Window points, y up; the world is flipped.
        canvas.panFromPlus(by: NSPoint(x: p.x - lastPoint.x, y: lastPoint.y - p.y))
        lastPoint = p
    }

    override func mouseUp(with event: NSEvent) {
        holdTimer?.invalidate()
        holdTimer = nil
        knob.cellPressed = false
        let click = pressPoint != nil && !moved && event.timestamp - pressTime <= Self.clickLimit
            && bounds.contains(convert(event.locationInWindow, from: nil))
        let panned = isPanning
        pressPoint = nil
        isPanning = false
        if click { knob.onClick?() }
        if panned || moved { canvas?.updateCellPlus() }
    }

    /// The dashed line in the onboarding page's colours: white at rest, the
    /// dock knob's blue while the pointer is anywhere in the cell.
    static func outlineColor(lit: Bool) -> NSColor {
        lit ? LinkLayerView.blue.withAlphaComponent(0.9) : Wallpaper.ink.withAlphaComponent(0.6)
    }

    /// The canvas turned light or dark under it.
    func takeInk() {
        caption.textColor = Wallpaper.ink.withAlphaComponent(0.55)
        outline.strokeColor = Self.outlineColor(lit: knob.lit).cgColor
        knob.restyle()
    }
    var outlineIsLit: Bool { outline.strokeColor == Self.outlineColor(lit: true).cgColor }

    /// Screen-constant line and knob at any zoom, like the seam's.
    func restyle(zoom: CGFloat, knobScale: CGFloat) {
        let z = max(zoom, 0.05)
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        let w = 2.5 / z
        outline.frame = bounds
        outline.path = CGPath(roundedRect: bounds.insetBy(dx: w / 2, dy: w / 2),
                              cornerWidth: Theme.windowCornerRadius, cornerHeight: Theme.windowCornerRadius, transform: nil)
        outline.lineWidth = w
        outline.lineDashPattern = [NSNumber(value: Double(9 / z)), NSNumber(value: Double(7 / z))]
        outline.strokeColor = Self.outlineColor(lit: knob.lit).cgColor
        CATransaction.commit()
        let s = LinkLayerView.knobSize * knobScale
        caption.isHidden = !makesTerminal
        var knobFrame = NSRect(x: (bounds.width - s) / 2, y: (bounds.height - s) / 2, width: s, height: s)
        if makesTerminal {
            caption.font = .systemFont(ofSize: 13 * knobScale)
            let h = ceil(17 * knobScale), gap = 6 * knobScale
            let top = (bounds.height - (s + gap + h)) / 2
            knobFrame.origin.y = top
            caption.frame = NSRect(x: 0, y: top + s + gap, width: bounds.width, height: h)
        }
        // Set only when it moved: this runs on every mouse move.
        if knob.frame != knobFrame { knob.frame = knobFrame }
        knob.onHover = { [weak self] on in
            CATransaction.begin()
            CATransaction.setAnimationDuration(0.15)
            self?.outline.strokeColor = Self.outlineColor(lit: on).cgColor
            CATransaction.commit()
        }
    }

    func fadeIn() {
        alphaValue = 0
        NSAnimationContext.runAnimationGroup { ctx in
            ctx.duration = 0.15
            animator().alphaValue = 1
        }
    }

    func fadeOut() {
        NSAnimationContext.runAnimationGroup({ ctx in
            ctx.duration = 0.12
            animator().alphaValue = 0
        }, completionHandler: { [weak self] in self?.removeFromSuperview() })
    }
}

/// The dock knob (`LinkLayerView.makeKnob`: 34 pt, link icon 18 pt at 2.2)
/// with Lucide's plus. At rest only the white plus; hovered, the knob's
/// hover fill #A3C8FF, a near-black plus and the same 1.15 growth.
final class PlusKnob: BannerControl {
    private let disc = CALayer()
    private let icon = CAShapeLayer()
    var onHover: ((Bool) -> Void)?
    /// Hover from the pointer itself, as the dock knob does it
    /// (`updateCellPlus` on every move): a knob that appears under a resting
    /// pointer gets no mouseEntered, and the pluses beside windows appear
    /// with Option, often right under it.
    var pointerOver = false { didSet { if pointerOver != oldValue { restyle() } } }
    /// Pressed anywhere in its cell.
    var cellPressed = false { didSet { if cellPressed != oldValue { restyle() } } }
    var lit: Bool { hovered || pointerOver || cellPressed }
    var grownScale: CGFloat { disc.transform.m11 }

    override init(frame: NSRect) {
        super.init(frame: frame)
        translatesAutoresizingMaskIntoConstraints = true
        setAccessibilityLabel(L("New window here"))
        layer?.addSublayer(disc)
        layer?.addSublayer(icon)
        icon.fillColor = nil
        icon.lineCap = .round
        disc.shadowColor = Palette.shade.cgColor
        disc.shadowOffset = .zero
        disc.shadowRadius = 4
        restyle()
    }
    required init?(coder: NSCoder) { fatalError("not used") }

    override func layout() {
        super.layout()
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        // Bounds and position, not frame: the layers may be grown.
        let s = bounds.width
        let center = CGPoint(x: bounds.midX, y: bounds.midY)
        disc.bounds = bounds
        disc.position = center
        disc.cornerRadius = bounds.width / 2
        let iconSize = s * 18 / LinkLayerView.knobSize
        icon.bounds = NSRect(x: 0, y: 0, width: iconSize, height: iconSize)
        icon.position = center
        let path = CGMutablePath()
        path.move(to: CGPoint(x: 5, y: 12)); path.addLine(to: CGPoint(x: 19, y: 12))
        path.move(to: CGPoint(x: 12, y: 5)); path.addLine(to: CGPoint(x: 12, y: 19))
        var t = CGAffineTransform(scaleX: iconSize / 24, y: iconSize / 24)
        icon.path = path.copy(using: &t)
        icon.lineWidth = 2.2 * iconSize / 18
        CATransaction.commit()
    }

    override func restyle() {
        CATransaction.begin()
        CATransaction.setAnimationDuration(0.15)
        let on = lit
        disc.backgroundColor = on ? (pressed || cellPressed ? LinkLayerView.blue : LinkLayerView.hoverBlue).cgColor
            : NSColor.clear.cgColor
        disc.shadowOpacity = on ? 0.55 : 0
        icon.strokeColor = (on ? Palette.onAccent : Wallpaper.ink).cgColor
        // The growth goes on our own layers: AppKit resets the transform of
        // the view's layer whenever it sets the frame.
        let grow = on ? CATransform3DMakeScale(1.15, 1.15, 1) : CATransform3DIdentity
        disc.transform = grow
        icon.transform = grow
        CATransaction.commit()
        onHover?(on)
    }
}

extension CanvasViewController {
    /// An empty canvas does not move until the first window:
    /// the plus is the only thing there, the camera stays on it.
    var cameraLockedOnEmptyCanvas: Bool { canvasWindows.isEmpty && !isRestoring }

    /// Which cells get a plus right now (pure: tests call it).
    func cellPlusSlots(pointer: NSPoint?, option: Bool) -> (slots: [CanvasGrid.Slot], empty: Bool) {
        guard scrollView.magnification >= Self.dockMinZoom, !isRestoring else { return ([], false) }
        if canvasWindows.isEmpty {
            let c = camera().center
            let size = PaneKind.terminal.defaultSize
            let slot = CanvasGrid.slot(nearest: NSRect(x: c.x - size.width / 2, y: c.y - size.height / 2,
                                                       width: size.width, height: size.height), span: (1, 1))
            return ([slot], true)
        }
        guard option, let p = pointer else { return ([], false) }
        // Only the free cell under the pointer gets its plus, not every cell
        // around the window the pointer is on (29.11: pluses popped up while
        // the pointer rested on a neighbouring window).
        if canvasWindows.contains(where: { !$0.isHidden && $0.frame.contains(p) }) { return ([], false) }
        let reach = max(CanvasGrid.cell.width, CanvasGrid.cell.height) + CanvasGrid.gap
        let near = canvasWindows.filter { !$0.isHidden && $0.frame.insetBy(dx: -reach, dy: -reach).contains(p) }
        guard let w = near.min(by: { distance(p, $0.frame) < distance(p, $1.frame) }) else { return ([], false) }
        let s = CanvasGrid.slot(nearest: w.frame)
        var around: [CanvasGrid.Slot] = []
        for r in s.row..<(s.row + s.rows) {
            around.append(.init(col: s.col - 1, row: r, cols: 1, rows: 1))
            around.append(.init(col: s.col + s.cols, row: r, cols: 1, rows: 1))
        }
        for c in s.col..<(s.col + s.cols) {
            around.append(.init(col: c, row: s.row - 1, cols: 1, rows: 1))
            around.append(.init(col: c, row: s.row + s.rows, cols: 1, rows: 1))
        }
        let taken = takenSlots()
        return (around.filter { CanvasGrid.isFree($0, taken: taken) && CanvasGrid.frame($0).contains(p) }, false)
    }

    private func distance(_ p: NSPoint, _ r: NSRect) -> CGFloat {
        let dx = max(r.minX - p.x, 0, p.x - r.maxX), dy = max(r.minY - p.y, 0, p.y - r.maxY)
        return hypot(dx, dy)
    }

    /// Redraws the pluses for the pointer and Option as they are now
    /// (`pointer` in world points and `option` stand in for them in tests).
    func updateCellPlus(_ event: NSEvent? = nil, pointer worldPointer: NSPoint? = nil, option: Bool? = nil) {
        guard cellPlus.superview != nil else { return }
        let flags = (event?.modifierFlags ?? NSEvent.modifierFlags).intersection([.command, .option, .control, .shift])
        var pointer = worldPointer
        if pointer == nil, let window = view.window {
            let screen = NSEvent.mouseLocation
            let inWindow = window.convertPoint(fromScreen: screen)
            pointer = worldView.convert(inWindow, from: nil)
        }
        // With Blur or Solid the canvas takes every click as with Option, so
        // the plus under the pointer shows without it too (29.11).
        let withOption = option ?? (flags == .option || !ClickThrough.passesClicks(background: CanvasBackgroundAppearance.level()))
        // The camera moved under a still pointer (pinch, scroll, flight): no plus until the hand moves. Zooming
        // brought empty cells under the pointer and pluses came up beside windows nobody pointed at (08.12).
        if event?.type == .mouseMoved || event?.type == .flagsChanged { plusWaitsForPointer = false }
        var (slots, empty) = isPersonDragging || panningFromPlus || plusWaitsForPointer ? ([], false)
            : cellPlusSlots(pointer: pointer, option: withOption)
        if let open = cellPlusCardSlot, !slots.contains(open) { slots.append(open); empty = false }
        cellPlus.show(slots, zoom: scrollView.magnification, knobScale: knobScale, empty: empty)
        // Anywhere in the cell lights it, as on the onboarding page.
        for cell in cellPlus.cells.values {
            let area = cellPlus.convert(cell.frame, to: worldView)
            cell.knob.pointerOver = pointer.map { area.contains($0) } ?? false
        }
    }

    func setupCellPlus() {
        cellPlus.frame = worldView.bounds
        cellPlus.controller = self
        worldView.addSubview(cellPlus, positioned: .below, relativeTo: linkLayer)
        let m = NSEvent.addLocalMonitorForEvents(matching: [.flagsChanged, .mouseMoved]) { [weak self] e in
            self?.updateCellPlus(e)
            return e
        }
        if let m { eventMonitors.append(m) }
        updateCellPlus()
    }

    /// A drag that began on a plus is moving the canvas.
    var panningFromPlus: Bool { cellPlus.cells.values.contains { $0.isPanning } }

    /// The hand's pan, from a drag that began on a plus: `delta` in screen
    /// points, y down.
    func panFromPlus(by delta: NSPoint) {
        var origin = cameraOrigin()
        origin.x -= delta.x / seenZoom
        origin.y -= delta.y / seenZoom
        applyOrigin(origin)
        userMovedCamera()
    }

    /// The first plus on an empty canvas makes a terminal at once (its own
    /// preset choice inside); next to windows the card offers terminal or note.
    func cellPlusClicked(_ slot: CanvasGrid.Slot, empty: Bool, event: NSEvent? = NSApp.currentEvent) {
        let frame = CanvasGrid.frame(slot)
        if empty {
            let w = newTerminalByPerson(frame: frame)
            showOnboardingHint(over: w)
        } else if let event {
            let card = showCanvasCard(for: event, cell: frame)
            cellPlusCardSlot = slot
            card.onClose = { [weak self] in
                guard let self, self.cellPlusCardSlot == slot else { return }
                self.cellPlusCardSlot = nil
                self.updateCellPlus()
            }
        }
        updateCellPlus()
    }
}
