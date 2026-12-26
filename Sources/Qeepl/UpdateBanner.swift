import AppKit

/// The update banner in the window's top-right corner. Since 0.4.136 it is
/// a white pill with a short
/// action ("What's New", "Restart & Update") and a round close button beside
/// it; while an update downloads, a dark pill with the percent and a thin bar.
/// The whole pill is the target: the hand cursor over it, lighter on hover.
@MainActor
final class UpdateBanner {
    static let shared = UpdateBanner()

    private weak var host: NSView?
    private var container: NSStackView?
    let action = BannerPill()
    let close = BannerCloseButton()
    let status = BannerStatusPill()
    private var onButton: (() -> Void)?
    private var onClose: (() -> Void)?
    /// Room the banner takes at the top (0.4.54): the tools slide below it
    /// while it shows and return when it goes.
    static let height: CGFloat = 40
    /// The tools keep 14 pt below it, as from the window's edge (0.4.137;
    /// 8 sat too close to the pill).
    var reservedHeight: CGFloat { container == nil ? 0 : Self.height + 14 }
    var onLayoutChange: (() -> Void)?

    func attach(to view: NSView) { host = view }

    /// With a `buttonTitle` the pill shows that short action and `text` (the
    /// whole sentence, with the version) becomes its tooltip; without one the
    /// dark pill shows `text`, and `progress` (0...1) draws its bar.
    func show(text: String, buttonTitle: String?, progress: Double? = nil,
              onButton: (() -> Void)?, onClose: (() -> Void)? = nil) {
        guard let host else { return }
        self.onButton = onButton
        self.onClose = onClose

        if container == nil {
            let stack = NSStackView(views: [status, action, close])
            stack.orientation = .horizontal
            stack.alignment = .centerY
            stack.spacing = 8
            stack.translatesAutoresizingMaskIntoConstraints = false
            action.onClick = { [weak self] in self?.actionTapped() }
            close.onClick = { [weak self] in self?.closeTapped() }
            host.addSubview(stack)
            NSLayoutConstraint.activate([
                // Top-right corner, where the tools sit; they move down meanwhile.
                stack.topAnchor.constraint(equalTo: host.topAnchor, constant: 14),
                stack.trailingAnchor.constraint(equalTo: host.trailingAnchor, constant: -14),
                stack.heightAnchor.constraint(equalToConstant: Self.height),
            ])
            stack.alphaValue = 0
            NSAnimationContext.runAnimationGroup { ctx in
                ctx.duration = 0.25
                stack.animator().alphaValue = 1
            }
            container = stack
            onLayoutChange?()
        }

        if let title = buttonTitle {
            action.title = title
            action.setHoverTip(text, after: HoverTip.pause)
            action.isHidden = false
            close.isHidden = false
            status.isHidden = true
        } else {
            status.set(text: text, progress: progress)
            status.isHidden = false
            action.isHidden = true
            close.isHidden = true
        }
    }

    func hide() {
        guard let box = container else { return }
        container = nil
        onButton = nil
        onClose = nil
        onLayoutChange?()
        NSAnimationContext.runAnimationGroup({ ctx in
            ctx.duration = 0.2
            box.animator().alphaValue = 0
        }, completionHandler: {
            box.removeFromSuperview()
        })
    }

    private func actionTapped() {
        let handler = onButton
        hide()
        handler?()
    }

    private func closeTapped() {
        let handler = onClose
        hide()
        handler?()
    }
}

/// A control of the banner: hover, press and the hand cursor over all of it.
class BannerControl: NSView {
    var onClick: (() -> Void)?
    private(set) var hovered = false { didSet { if hovered != oldValue { restyle() } } }
    private(set) var pressed = false { didSet { if pressed != oldValue { restyle() } } }
    private var tracking: NSTrackingArea?

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        translatesAutoresizingMaskIntoConstraints = false
        setAccessibilityElement(true)
        setAccessibilityRole(.button)
        showsHandCursor()
    }

    required init?(coder: NSCoder) { fatalError("not used") }

    /// Draws the current state; subclasses set their colors here.
    func restyle() {}

    /// Lit when it comes under a pointer that stands still.
    var litUnderStillPointer: Bool { false }

    /// QA renders of the hover state.
    func setHoveredForTesting(_ on: Bool) { hovered = on }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let tracking { removeTrackingArea(tracking) }
        let t = NSTrackingArea(rect: bounds, options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect],
                               owner: self, userInfo: nil)
        addTrackingArea(t)
        tracking = t
        // A control that came or moved under a pointer that stands still gets
        // no mouseEntered: a toast's Cancel, made anew as its words change,
        // stayed unlit under the pointer (18.12). Not for menus: a card opens
        // under the pointer, and a row lights only once the pointer moves.
        if litUnderStillPointer, let window, window.isVisible {
            let p = convert(window.mouseLocationOutsideOfEventStream, from: nil)
            hovered = !isHidden && visibleRect.contains(p)
            if !hovered { pressed = false }
        }
    }

    /// The label inside never takes the click: the whole pill is the button.
    override func hitTest(_ point: NSPoint) -> NSView? { isHidden || !frame.contains(point) ? nil : self }

    override func resetCursorRects() { addCursorRect(bounds, cursor: .pointingHand) }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override func mouseEntered(with event: NSEvent) { hovered = true }
    override func mouseExited(with event: NSEvent) { hovered = false; pressed = false }
    override func mouseDown(with event: NSEvent) { pressed = true }

    override func mouseUp(with event: NSEvent) {
        let inside = bounds.contains(convert(event.locationInWindow, from: nil))
        pressed = false
        if inside { onClick?() }
    }

    override func accessibilityPerformPress() -> Bool {
        onClick?()
        return true
    }
}

/// The states of every white pill (the update banner's action, What's New,
/// a toast's button, the toolbar's chosen tool): greyer under the pointer,
/// greyer still while pressed, as the white buttons of dark interfaces do.
/// #F2 that turned white was no hover to the eye, and the pill's shadow is
/// cut at its edge, so it never showed (Костя 18.12: «ховер у ВСЕХ кнопок
/// должен быть»; `HoverVisibilityTests`).
enum LightPill {
    static let rest = Palette.neutral(0xF2F2F2)
    static let hover = Palette.neutral(0xD6D6D6)
    static let press = Palette.neutral(0xC4C4C4)

    /// The pill's own shadow.
    struct Shadow {
        var opacity: Float
        var radius: CGFloat
        var y: CGFloat
    }

    static func restyle(_ layer: CALayer?, hovered: Bool, pressed: Bool, shadow: Shadow) {
        guard let layer else { return }
        NSAnimationContext.runAnimationGroup { ctx in
            ctx.duration = 0.12
            ctx.allowsImplicitAnimation = true
            layer.backgroundColor = (pressed ? press : hovered ? hover : rest).cgColor
        }
        layer.shadowOpacity = shadow.opacity
        layer.shadowRadius = shadow.radius
        layer.shadowOffset = CGSize(width: 0, height: shadow.y)
    }
}

/// The white pill with the short action; `dark` is the quieter twin (the
/// notifications' Clear All, 0.4.139).
final class BannerPill: BannerControl {
    let dark: Bool
    private let label = NSTextField(labelWithString: "")
    var title: String {
        get { label.stringValue }
        set { label.stringValue = newValue; setAccessibilityLabel(newValue) }
    }

    /// Width that fits the title with the pill's 20 pt sides.
    var preferredWidth: CGFloat { ceil(label.intrinsicContentSize.width) + 40 }

    init(dark: Bool = false) {
        self.dark = dark
        super.init(frame: .zero)
        layer?.cornerRadius = UpdateBanner.height / 2
        layer?.shadowColor = Palette.shade.cgColor
        label.font = NSFont.systemFont(ofSize: 14, weight: .semibold)
        label.textColor = dark ? Palette.ink.withAlphaComponent(0.9) : Theme.accentText
        label.translatesAutoresizingMaskIntoConstraints = false
        addSubview(label)
        NSLayoutConstraint.activate([
            heightAnchor.constraint(equalToConstant: UpdateBanner.height),
            label.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 20),
            label.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -20),
            label.centerYAnchor.constraint(equalTo: centerYAnchor),
        ])
        restyle()
    }

    required init?(coder: NSCoder) { fatalError("not used") }

    override func restyle() {
        if dark {
            layer?.backgroundColor = (pressed ? Palette.neutral(0x3A3A3C) : hovered ? Palette.neutral(0x2E2E30) : Theme.hudBackground).cgColor
            layer?.borderWidth = 1
            layer?.borderColor = Theme.hudBorder.cgColor
            layer?.shadowOpacity = 0
            return
        }
        LightPill.restyle(layer, hovered: hovered, pressed: pressed, shadow: .init(opacity: 0.45, radius: 7, y: -4))
    }
}

/// The round close button beside the pill.
final class BannerCloseButton: BannerControl {
    /// The same cross as every close button: Lucide's, a little bigger under
    /// the pointer and back (0.4.276; it used to turn a quarter round).
    private let icon = LucideLayer(name: "x", size: round(IconButton.closePointSize * 1.34))

    override init(frame: NSRect) {
        super.init(frame: frame)
        layer?.cornerRadius = UpdateBanner.height / 2
        layer?.borderWidth = 1
        layer?.borderColor = Theme.hudBorder.cgColor
        if let icon { layer?.addSublayer(icon) }
        NSLayoutConstraint.activate([
            widthAnchor.constraint(equalToConstant: UpdateBanner.height),
            heightAnchor.constraint(equalToConstant: UpdateBanner.height),
        ])
        setAccessibilityLabel(L("Close"))
        setHoverTip(L("Close"), after: HoverTip.pause)
        restyle()
    }

    required init?(coder: NSCoder) { fatalError("not used") }

    override func layout() {
        super.layout()
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        icon?.position = CGPoint(x: bounds.midX, y: bounds.midY)
        icon?.contentsScale = window?.backingScaleFactor ?? 2
        CATransaction.commit()
    }

    override func mouseEntered(with event: NSEvent) {
        super.mouseEntered(with: event)
        icon?.play()
    }

    override func restyle() {
        layer?.backgroundColor = (hovered ? Palette.neutral(0x323232) : Theme.hudBackground).cgColor
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        icon?.tint = Palette.ink.withAlphaComponent(hovered ? 1 : 0.6).cgColor
        CATransaction.commit()
    }

    override func viewDidChangeBackingProperties() {
        super.viewDidChangeBackingProperties()
        restyle()
    }
}

/// The dark pill while an update downloads: the percent and a thin bar.
final class BannerStatusPill: NSView {
    private let label = NSTextField(labelWithString: "")
    private let bar = CALayer()
    private var progress: Double?

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        translatesAutoresizingMaskIntoConstraints = false
        layer?.cornerRadius = UpdateBanner.height / 2
        layer?.masksToBounds = true
        layer?.backgroundColor = Theme.hudBackground.cgColor
        layer?.borderWidth = 1
        layer?.borderColor = Theme.hudBorder.cgColor
        bar.backgroundColor = Palette.ink.withAlphaComponent(0.55).cgColor
        layer?.addSublayer(bar)
        label.font = NSFont.monospacedDigitSystemFont(ofSize: 14, weight: .semibold)
        label.textColor = Theme.hudText
        label.translatesAutoresizingMaskIntoConstraints = false
        addSubview(label)
        NSLayoutConstraint.activate([
            heightAnchor.constraint(equalToConstant: UpdateBanner.height),
            label.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 20),
            label.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -20),
            label.centerYAnchor.constraint(equalTo: centerYAnchor),
        ])
    }

    required init?(coder: NSCoder) { fatalError("not used") }

    func set(text: String, progress: Double?) {
        label.stringValue = text
        self.progress = progress
        needsLayout = true
    }

    override func layout() {
        super.layout()
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        let p = max(0, min(1, progress ?? 0))
        bar.isHidden = progress == nil
        bar.frame = CGRect(x: 0, y: 0, width: bounds.width * p, height: 3)
        CATransaction.commit()
    }
}
