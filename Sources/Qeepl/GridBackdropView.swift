import AppKit

/// Screen-space dot grid behind the scroll view. One small tile (one grid
/// period, its four fine dots and the coarse dot baked in) is repeated by a
/// pair of replicators; panning only shifts the container (never more than
/// one period), zooming re-bakes the tile, a few hundred pixels, and
/// retunes the repeat. Before 0.3.27 the grid was WorldView's draw(_:): every
/// zoom frame re-rasterized the whole visible area into fresh full-screen
/// tiles. (A replicator per DOT was tried first and measured 7x more frame
/// hitches: thousands of instances re-rendered every frame.)
///
/// Same look as the old grid, verified pixel-identical: steps 28·2^k chosen
/// so the on-screen spacing stays in [21, 42) pt, the finer level fades in as
/// it spreads, dots are 2.2 pt on screen at any zoom, aligned to world
/// multiples of the step.
final class GridBackdropView: NSView {
    private let host = CALayer()
    private let container = CALayer()
    private let rows = CAReplicatorLayer()
    private let cols = CAReplicatorLayer()
    private let tile = CALayer()
    private var tileKey = ""
    /// What Solid shows: a shade, a picture over it, and Dim over both.
    private let ground = CALayer()
    private let shadeOver = CALayer()
    private(set) var groundPicture: CGImage?
    private(set) var groundTone = Theme.solidCanvas

    override init(frame: NSRect) {
        super.init(frame: frame)
        // Layer-hosting (layer assigned before wantsLayer): AppKit leaves our
        // sublayers alone. Bottom-left geometry; update() converts from the
        // flipped document explicitly.
        host.backgroundColor = Theme.canvasBackground.cgColor
        layer = host
        wantsLayer = true
        tile.contentsGravity = .resize
        cols.addSublayer(tile)
        rows.addSublayer(cols)
        container.addSublayer(rows)
        host.addSublayer(container)
        ground.isHidden = true
        ground.contentsGravity = .resizeAspectFill
        ground.masksToBounds = true
        ground.isOpaque = true
        ground.backgroundColor = groundTone.cgColor
        shadeOver.backgroundColor = Palette.shade.cgColor
        shadeOver.opacity = 0
        ground.addSublayer(shadeOver)
        host.addSublayer(ground)
        placeGround()
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    /// Transparent canvas: no fill and no dots, whatever is behind the window shows through.
    /// The fill keeps a hint of alpha: macOS sends scrolls on fully transparent pixels to the
    /// window below. ClickThrough handles intentional clicks on the background;
    /// Option+LMB, scrolling and zoom stay in Qeepl.
    var isTransparent = false { didSet { restyle() } }

    /// Solid: the picked ground and no dots; the near-black with
    /// dots read as "just black".
    var isSolid = false { didSet { restyle() } }

    var showsDots: Bool { !container.isHidden }

    private func restyle() {
        host.backgroundColor = isTransparent ? Palette.shade.withAlphaComponent(0.012).cgColor
            : isSolid ? groundTone.cgColor
            : Theme.canvasBackground.cgColor
        container.isHidden = isTransparent || isSolid
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        ground.isHidden = !isSolid
        CATransaction.commit()
    }

    /// Sets the ground of Solid, fading from the one before when `animated`.
    func setGround(tone: NSColor, picture: CGImage?, dim: CGFloat, animated: Bool) {
        groundTone = tone
        groundPicture = picture
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        if animated, isSolid, !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion {
            let fade = CATransition()
            fade.type = .fade
            fade.duration = 0.35
            ground.add(fade, forKey: "ground")
        }
        ground.backgroundColor = tone.cgColor
        ground.contents = picture
        shadeOver.opacity = Float(dim)
        if isSolid { host.backgroundColor = tone.cgColor }
        CATransaction.commit()
    }

    /// Only Dim moved (its slider): at once, without a fade.
    func setDim(_ dim: CGFloat) {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        shadeOver.opacity = Float(dim)
        CATransaction.commit()
    }

    var groundDim: CGFloat { CGFloat(shadeOver.opacity) }

    override func setFrameSize(_ newSize: NSSize) {
        super.setFrameSize(newSize)
        placeGround()
    }

    private func placeGround() {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        ground.frame = bounds
        shadeOver.frame = bounds
        CATransaction.commit()
    }

    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    /// `origin` is the world point at the view's top-left corner (the clip
    /// view's bounds origin in the flipped document).
    func update(origin: CGPoint, zoom: CGFloat) {
        guard zoom > 0, zoom.isFinite, origin.x.isFinite, origin.y.isFinite,
              bounds.width > 0, bounds.height > 0 else { return }
        var step: CGFloat = 28
        var guardCount = 0
        while step * zoom < 21, guardCount < 24 { step *= 2; guardCount += 1 }
        while step * zoom >= 42, guardCount < 48 { step /= 2; guardCount += 1 }
        let fineAlpha = min(1, max(0, (step * zoom - 21) / 21))
        let s = step * zoom          // fine spacing on screen
        let period = s * 2           // coarse spacing: the pattern repeats here
        let scale = window?.backingScaleFactor ?? 2

        CATransaction.begin()
        CATransaction.setDisableActions(true)
        let key = "\(Int((s * 8).rounded()))|\(Int((fineAlpha * 64).rounded()))|\(scale)"
        if key != tileKey {
            tileKey = key
            tile.contents = Self.bakeTile(spacing: s, fineAlpha: fineAlpha, scale: scale)
        }
        tile.frame = CGRect(x: 0, y: 0, width: period, height: period)
        // A world grid point lands on screen at n·s − origin·zoom (x from the
        // left, y from the TOP: the document is flipped). In this bottom-left
        // space a row's y is ≡ H + origin.y·zoom (mod s). Dots sit at s/2
        // inside the tile, hence the half-step shift. The container moves by
        // that phase mod one period, never further.
        let h = bounds.height
        let phaseX = (origin.x * zoom).truncatingRemainder(dividingBy: period)
        let phaseY = (h + origin.y * zoom).truncatingRemainder(dividingBy: period)
        container.frame = CGRect(x: -phaseX - s / 2 - period, y: phaseY - s / 2 - 2 * period,
                                 width: bounds.width + 4 * period,
                                 height: h + 4 * period)
        cols.instanceCount = Int(container.bounds.width / period) + 1
        cols.instanceTransform = CATransform3DMakeTranslation(period, 0, 0)
        rows.instanceCount = Int(container.bounds.height / period) + 1
        rows.instanceTransform = CATransform3DMakeTranslation(0, period, 0)
        CATransaction.commit()
    }

    /// One period of the pattern: fine dots at (s/2, s/2) + {0, s}², the
    /// coarse dot over the first of them (both levels add up there, as the
    /// old two-pass drawing did).
    private static func bakeTile(spacing s: CGFloat, fineAlpha: CGFloat, scale: CGFloat) -> CGImage? {
        let period = s * 2
        let px = max(1, Int((period * scale).rounded(.up)))
        guard let ctx = CGContext(data: nil, width: px, height: px, bitsPerComponent: 8,
                                  bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(),
                                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        ctx.scaleBy(x: CGFloat(px) / period, y: CGFloat(px) / period)
        let side: CGFloat = 2.2
        func dot(_ x: CGFloat, _ y: CGFloat, _ alpha: CGFloat) {
            guard alpha > 0.004 else { return }
            ctx.setFillColor(Theme.dotColor.withAlphaComponent(alpha).cgColor)
            ctx.fill(CGRect(x: x - side / 2, y: y - side / 2, width: side, height: side))
        }
        let fine = Theme.dotAlpha * fineAlpha
        for i in 0..<2 {
            for j in 0..<2 { dot(s / 2 + CGFloat(i) * s, s / 2 + CGFloat(j) * s, fine) }
        }
        dot(s / 2, s / 2, Theme.dotAlpha)
        return ctx.makeImage()
    }
}
