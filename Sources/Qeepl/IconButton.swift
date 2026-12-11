import AppKit
import QuartzCore

/// A small round icon button with the manners of the tools:
/// the pointing hand, a soft disc under the pointer, a darker one pressed,
/// and a short motion of the icon on hover that starts and ends in its own
/// shape, like the tool icons. Icons Lucide has are drawn by `LucideLayer`
/// with a motion on their meaning (0.4.276: the cross grows a little instead
/// of turning); the others keep the SF Symbol and the plain motions.
final class IconButton: NSView {
    enum Motion { case up, down, turn, none }

    var onClick: (() -> Void)?
    var isEnabled = true { didSet { if isEnabled != oldValue { if !isEnabled { hovered = false; pressed = false }; restyle() } } }
    var tint: NSColor = Theme.hudText { didSet { restyle() } }

    private let motion: Motion
    private let symbol: NSImage?
    private let iconLayer = CALayer()
    /// Lucide's icon in place of the SF Symbol (0.4.276), with its own motion.
    private let lucide: LucideLayer?
    private(set) var hovered = false { didSet { if hovered != oldValue { restyle() } } }
    private var pressed = false { didSet { if pressed != oldValue { restyle() } } }

    init(symbol name: String, label: String, motion: Motion, pointSize: CGFloat = 12) {
        self.motion = motion
        lucide = Lucide.name(forSymbol: name).flatMap { LucideLayer(name: $0, size: round(pointSize * 1.34)) }
        symbol = lucide != nil ? nil : NSImage(systemSymbolName: name, accessibilityDescription: label)?
            .withSymbolConfiguration(.init(pointSize: pointSize, weight: .regular))
        super.init(frame: NSRect(x: 0, y: 0, width: 24, height: 24))
        wantsLayer = true
        layer?.masksToBounds = false
        iconLayer.contentsGravity = .center
        layer?.addSublayer(iconLayer)
        if let lucide { layer?.addSublayer(lucide) }
        setAccessibilityElement(true)
        setAccessibilityRole(.button)
        setAccessibilityLabel(label)
        showsHandCursor(when: { [weak self] in self?.isEnabled ?? false })
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect],
                                       owner: self, userInfo: nil))
        restyle()
    }

    required init?(coder: NSCoder) { fatalError("not used") }

    /// Its own hand rect too, as every button has, so a rebuild of the cursor
    /// rects never leaves it to the window under it.
    override func resetCursorRects() {
        if isEnabled { addHandCursorRect() }
    }

    override func layout() {
        super.layout()
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        layer?.cornerRadius = min(bounds.width, bounds.height) / 2
        iconLayer.bounds = CGRect(origin: .zero, size: symbol?.size ?? .zero)
        iconLayer.position = CGPoint(x: bounds.midX, y: bounds.midY)
        if let lucide {
            lucide.position = CGPoint(x: bounds.midX, y: bounds.midY)
            lucide.contentsScale = window?.backingScaleFactor ?? 2
        }
        CATransaction.commit()
    }

    override func viewDidChangeBackingProperties() {
        super.viewDidChangeBackingProperties()
        restyle()
    }

    /// The disc and the icon's colour for the current state.
    private func restyle() {
        let alpha: CGFloat = !isEnabled ? 0.3 : (hovered || pressed) ? 1 : 0.7
        layer?.backgroundColor = !isEnabled ? nil
            : Palette.ink.withAlphaComponent(pressed ? 0.17 : hovered ? 0.09 : 0).cgColor
        let scale = window?.backingScaleFactor ?? 2
        iconLayer.contentsScale = scale
        iconLayer.contents = symbol.flatMap { Self.tinted($0, tint.withAlphaComponent(alpha), scale: scale) }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        lucide?.tint = tint.withAlphaComponent(alpha).cgColor
        CATransaction.commit()
    }

    /// The symbol in one colour, drawn at the screen's pixel density: a
    /// bitmap of size × scale pixels whose point size is the symbol's, so the
    /// layer shows it at its real size (0.4.206: `cgImage(forProposedRect:)`
    /// with a scaled rect and a scaled ctm gave a 4× image, the cross came out
    /// twice too big).
    static func tinted(_ image: NSImage, _ color: NSColor, scale: CGFloat) -> CGImage? {
        let size = image.size
        let w = Int(ceil(size.width * scale)), h = Int(ceil(size.height * scale))
        guard w > 0, h > 0,
              let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: w, pixelsHigh: h, bitsPerSample: 8,
                                         samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                                         colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0) else { return nil }
        rep.size = size
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
        let rect = NSRect(origin: .zero, size: size)
        image.draw(in: rect)
        color.set()
        rect.fill(using: .sourceAtop)
        NSGraphicsContext.restoreGraphicsState()
        return rep.cgImage
    }

    /// The hover motion, once per entry; nothing when the person asked the
    /// Mac to reduce motion.
    func playMotion() {
        if let lucide { return lucide.play() }
        Self.play(motion, on: iconLayer)
    }

    /// The cross of every close button is the same SF Symbol at the same size
    /// (the card's cross was bigger than the banner's).
    static let closeSymbol = "xmark"
    static let closePointSize: CGFloat = 12

    static func play(_ motion: Motion, on iconLayer: CALayer) {
        guard motion != .none, !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion else { return }
        iconLayer.removeAnimation(forKey: "hover")
        switch motion {
        case .up, .down:
            let a = CAKeyframeAnimation(keyPath: "transform.translation.y")
            let d: CGFloat = motion == .up ? 2.5 : -2.5   // layer y points up
            a.values = [0, d, 0]
            a.keyTimes = [0, 0.4, 1]
            a.timingFunctions = [CAMediaTimingFunction(name: .easeOut), CAMediaTimingFunction(name: .easeInEaseOut)]
            a.duration = 0.38
            iconLayer.add(a, forKey: "hover")
        case .turn:
            let a = CABasicAnimation(keyPath: "transform.rotation.z")
            a.fromValue = 0
            a.toValue = -CGFloat.pi / 2
            a.duration = 0.3
            a.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
            iconLayer.add(a, forKey: "hover")
        case .none:
            break
        }
    }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override func mouseEntered(with event: NSEvent) {
        guard isEnabled else { return }
        hovered = true
        playMotion()
    }
    override func mouseExited(with event: NSEvent) { hovered = false; pressed = false }
    override func mouseDown(with event: NSEvent) { if isEnabled { pressed = true } }
    override func mouseUp(with event: NSEvent) {
        let inside = bounds.contains(convert(event.locationInWindow, from: nil))
        pressed = false
        if inside, isEnabled { onClick?() }
    }

    /// QA renders and tests.
    func setHoveredForTesting(_ on: Bool) { hovered = on }
    var hasHoverMotion: Bool {
        iconLayer.animation(forKey: "hover") != nil
            || lucide?.partLayers.values.contains { $0.animationKeys()?.isEmpty == false } == true
    }
}
