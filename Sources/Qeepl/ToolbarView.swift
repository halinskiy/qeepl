import AppKit

/// Figma-style tool switcher in the top-right corner, the minimap's twin.
/// Hidden until the pointer comes near it or a tool hotkey fires; then it
/// fades in, shows which of V / H / M / T is active, and fades away.
final class ToolbarView: NSView {
    var onSelect: ((CanvasTool) -> Void)?

    private struct Item {
        let tool: CanvasTool
        let key: String
    }

    private static let items: [Item] = [
        Item(tool: .cursor, key: "V"),
        Item(tool: .hand, key: "H"),
        Item(tool: .select, key: "M"),
        Item(tool: .text, key: "T"),
    ]

    /// No common plate, four
    /// round buttons of the update banner's size, the chosen one white like
    /// its pill, the others dark like its close button.
    static let buttonSize: CGFloat = 40
    private static let spacing: CGFloat = 8

    private(set) var buttons: [ToolCircle] = []
    private var hideTimer: Timer?
    private var pointerInside = false

    init() {
        let width = CGFloat(Self.items.count) * Self.buttonSize + CGFloat(Self.items.count - 1) * Self.spacing
        super.init(frame: NSRect(x: 0, y: 0, width: width, height: Self.buttonSize))
        wantsLayer = true
        alphaValue = 0

        for (i, item) in Self.items.enumerated() {
            let b = ToolCircle(tool: item.tool)
            b.translatesAutoresizingMaskIntoConstraints = true
            b.frame = NSRect(x: CGFloat(i) * (Self.buttonSize + Self.spacing), y: 0,
                             width: Self.buttonSize, height: Self.buttonSize)
            b.toolTip = "\(toolName(item.tool)) (\(item.key))"
            b.setAccessibilityLabel(toolName(item.tool))
            b.onClick = { [weak self] in self?.onSelect?(item.tool) }
            addSubview(b)
            buttons.append(b)
        }
        setActiveTool(.cursor)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    private func toolName(_ t: CanvasTool) -> String {
        switch t {
        case .cursor: return L("Move")
        case .hand: return L("Hand")
        case .select: return L("Select")
        case .text: return L("Text")
        }
    }

    func setActiveTool(_ t: CanvasTool) {
        for (i, item) in Self.items.enumerated() { buttons[i].isActive = item.tool == t }
    }

    /// Reveal briefly (tool switched); stays while the pointer is on it.
    func flash() {
        show()
        scheduleHide(after: 1.6)
    }

    private func show() {
        NSAnimationContext.runAnimationGroup { ctx in
            ctx.duration = 0.12
            animator().alphaValue = 1
        }
    }

    private func scheduleHide(after delay: TimeInterval) {
        hideTimer?.invalidate()
        hideTimer = Timer.scheduledTimer(withTimeInterval: delay, repeats: false) { [weak self] _ in
            guard let self, !self.pointerInside else { return }
            NSAnimationContext.runAnimationGroup { ctx in
                ctx.duration = 0.4
                self.animator().alphaValue = 0
            }
        }
    }

    // The hot zone is a bit bigger than the bar itself, so the bar appears
    // when the pointer merely approaches the corner.
    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        for area in trackingAreas { removeTrackingArea(area) }
        let zone = bounds.insetBy(dx: -28, dy: -28)
        addTrackingArea(NSTrackingArea(rect: zone,
                                       options: [.mouseEnteredAndExited, .activeInKeyWindow],
                                       owner: self, userInfo: nil))
    }

    override func mouseEntered(with event: NSEvent) {
        pointerInside = true
        show()
    }

    override func mouseExited(with event: NSEvent) {
        pointerInside = false
        scheduleHide(after: 0.6)
    }
}

/// One round tool button: the hand cursor, lighter on hover, white when chosen;
/// its Fluent icon plays its motion when the pointer comes onto it (0.4.138).
final class ToolCircle: BannerControl {
    let icon: ToolIcon
    var isActive = false { didSet { if isActive != oldValue { restyle() } } }

    init(tool: CanvasTool) {
        icon = ToolIcon(tool: tool, size: ToolbarView.buttonSize)
        super.init(frame: NSRect(x: 0, y: 0, width: ToolbarView.buttonSize, height: ToolbarView.buttonSize))
        layer?.cornerRadius = ToolbarView.buttonSize / 2
        layer?.borderWidth = 1
        layer?.shadowColor = Palette.shade.cgColor
        layer?.addSublayer(icon.layer)
        restyle()
    }

    required init?(coder: NSCoder) { fatalError("not used") }

    override func mouseEntered(with event: NSEvent) {
        super.mouseEntered(with: event)
        icon.hoverBegan()
    }

    override func mouseExited(with event: NSEvent) {
        super.mouseExited(with: event)
        icon.hoverEnded()
    }

    override func restyle() {
        let bg: NSColor
        if isActive { bg = pressed ? Palette.neutral(0xE2E2E2) : hovered ? Palette.ink : Palette.neutral(0xF2F2F2) }
        else { bg = pressed ? Palette.neutral(0x3A3A3C) : hovered ? Palette.neutral(0x2E2E30) : Theme.hudBackground }
        layer?.backgroundColor = bg.cgColor
        layer?.borderColor = (isActive ? Palette.neutral(0xF2F2F2) : Theme.hudBorder).cgColor
        layer?.shadowOpacity = isActive ? 0.45 : 0
        layer?.shadowRadius = 7
        layer?.shadowOffset = CGSize(width: 0, height: -4)
        icon.setColor(isActive ? Palette.shade.cgColor : Palette.ink.withAlphaComponent(hovered ? 1 : 0.75).cgColor)
    }
}
