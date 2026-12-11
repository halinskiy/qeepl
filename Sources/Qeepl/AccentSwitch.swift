import AppKit

/// Settings' on and off switch, drawn like the small NSSwitch of macOS 26 in
/// the dark (a 32 by 18 track, a 16 pt knob), but on is always the accent
/// colour. NSSwitch turns gray as soon as its window is not the key one, and
/// Settings stays in sight above the canvas after a click there (0.4.330:
/// the switches looked off while they were on).
final class AccentSwitch: NSControl {
    var state: NSControl.StateValue = .off {
        didSet { if state != oldValue { paint(animated: window != nil) } }
    }

    static let size = NSSize(width: 36, height: 22)
    static let track = NSSize(width: 32, height: 18)
    static let knobSide: CGFloat = 16
    private let trackLayer = CALayer()
    private let knobLayer = CALayer()
    private var accentObserver: NSObjectProtocol?

    override init(frame: NSRect) {
        super.init(frame: NSRect(origin: frame.origin, size: Self.size))
        wantsLayer = true
        trackLayer.cornerRadius = Self.track.height / 2
        knobLayer.cornerRadius = Self.knobSide / 2
        knobLayer.shadowColor = Palette.shade.cgColor
        knobLayer.shadowOpacity = 0.3
        knobLayer.shadowRadius = 1
        knobLayer.shadowOffset = CGSize(width: 0, height: -0.5)
        layer?.addSublayer(trackLayer)
        layer?.addSublayer(knobLayer)
        setAccessibilityElement(true)
        setAccessibilityRole(.checkBox)
        setAccessibilitySubrole(.switch)
        showsHandCursor(when: { [weak self] in self?.isEnabled ?? false })
        accentObserver = NotificationCenter.default.addObserver(forName: NSColor.systemColorsDidChangeNotification,
                                                                object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.paint(animated: false) }
        }
        paint(animated: false)
    }
    required init?(coder: NSCoder) { fatalError("not used") }

    override func resetCursorRects() {
        if isEnabled { addHandCursorRect() }
    }

    deinit {
        if let accentObserver { NotificationCenter.default.removeObserver(accentObserver) }
    }

    override var intrinsicContentSize: NSSize { Self.size }
    override func sizeToFit() { setFrameSize(Self.size) }
    override var isFlipped: Bool { true }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    /// On: the accent colour a little darker, as the system switch draws it.
    static var onColor: NSColor {
        NSColor.controlAccentColor.usingColorSpace(.sRGB)?.blended(withFraction: 0.15, of: Palette.shade) ?? .controlAccentColor // color: data
    }
    static let offColor = Palette.gray(0.27)
    static let knobColor = Palette.gray(0.8)

    override func layout() {
        super.layout()
        paint(animated: false)
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        paint(animated: false)
    }

    private func paint(animated: Bool) {
        CATransaction.begin()
        CATransaction.setDisableActions(!animated)
        CATransaction.setAnimationDuration(0.15)
        let t = NSRect(x: ((bounds.width - Self.track.width) / 2).rounded(),
                       y: ((bounds.height - Self.track.height) / 2).rounded(),
                       width: Self.track.width, height: Self.track.height)
        trackLayer.frame = t
        trackLayer.backgroundColor = (state == .on ? Self.onColor : Self.offColor).cgColor
        let inset = (Self.track.height - Self.knobSide) / 2
        let x = state == .on ? t.maxX - inset - Self.knobSide : t.minX + inset
        knobLayer.frame = NSRect(x: x, y: t.minY + inset, width: Self.knobSide, height: Self.knobSide)
        knobLayer.backgroundColor = Self.knobColor.cgColor
        CATransaction.commit()
        setAccessibilityValue(state == .on ? 1 : 0)
    }

    override func mouseDown(with event: NSEvent) {
        guard isEnabled else { return }
        toggle()
    }

    override func accessibilityPerformPress() -> Bool {
        toggle()
        return true
    }

    private func toggle() {
        state = state == .on ? .off : .on
        sendAction(action, to: target)
    }
}
