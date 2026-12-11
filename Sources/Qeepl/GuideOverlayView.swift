import AppKit

/// Transparent, non-interactive layer over the scroll view: the grid cells
/// of a drag and the selection rectangle. (Snap guides went in 0.4.171:
/// windows sit in grid cells since 0.4.27 and nothing snapped any more.)
final class GuideOverlayView: NSView {
    /// Grid cells while a window is dragged or resized (0.4.27, as WGrid's
    /// DragFeedback): every free cell outlined, the landing cell lighter,
    /// a cell another window holds orange (swap on drop, displaced on resize),
    /// blue where the windows in the way go on the drop.
    enum CellMark { case available, target, swap, displaced }
    var cells: [(rect: NSRect, mark: CellMark)] = [] {
        didSet {
            if cells.isEmpty && oldValue.isEmpty { return }
            needsDisplay = true
        }
    }
    /// Corner radius of a cell on screen (scales with the zoom).
    var cellRadius: CGFloat = 8

    /// Rubber-band selection rectangle (screen coordinates), shown while
    /// Option+dragging over empty canvas.
    var marqueeRect: NSRect? {
        didSet { needsDisplay = true }
    }

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    override func draw(_ dirtyRect: NSRect) {
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }
        for cell in cells {
            let path = NSBezierPath(roundedRect: cell.rect.insetBy(dx: 3, dy: 3),
                                    xRadius: cellRadius, yRadius: cellRadius)
            switch cell.mark {
            case .available:
                Palette.ink.withAlphaComponent(0.05).setFill()
                path.fill()
                Palette.ink.withAlphaComponent(0.2).setStroke()
                path.lineWidth = 1.5
            case .target:
                Palette.ink.withAlphaComponent(0.15).setFill()
                path.fill()
                Palette.ink.withAlphaComponent(0.7).setStroke()
                path.lineWidth = 2.5
            case .swap:
                Palette.action(light: false).withAlphaComponent(0.25).setFill()
                path.fill()
                Palette.action(light: false).withAlphaComponent(0.85).setStroke()
                path.lineWidth = 2.5
            case .displaced:
                Palette.secondary(light: false).withAlphaComponent(0.22).setFill()
                path.fill()
                Palette.secondary(light: false).withAlphaComponent(0.9).setStroke()
                path.lineWidth = 2.5
            }
            path.stroke()
        }
        if let marquee = marqueeRect {
            ctx.setFillColor(Theme.borderActive.withAlphaComponent(0.08).cgColor)
            ctx.fill(marquee)
            ctx.setStrokeColor(Theme.borderActive.withAlphaComponent(0.7).cgColor)
            ctx.setLineWidth(1)
            ctx.stroke(marquee.insetBy(dx: 0.5, dy: 0.5))
        }
    }
}
