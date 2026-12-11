import AppKit

/// One of a few words, picked by a click: Settings' Language and Background
/// (0.4.281). AppKit's segmented control drew its dividers nearly black on
/// the dark group and spread its segments unevenly ("System" sat far from
/// its left edge): here every word has the same room on both sides, the
/// dividers are light lines, and the hand shows over it.
final class ChoiceControl: NSControl {
    private(set) var labels: [String]
    var selectedSegment = 0 { didSet { needsDisplay = true } }
    private var hovered: Int?
    private var pressed: Int?

    static let pad: CGFloat = 14
    static let inset: CGFloat = 2
    static let height: CGFloat = 26

    init(labels: [String]) {
        self.labels = labels
        super.init(frame: .zero)
        font = NSFont.systemFont(ofSize: NSFont.systemFontSize)
        setAccessibilityElement(true)
        setAccessibilityRole(.radioGroup)
        showsHandCursor()
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .mouseMoved, .activeAlways, .inVisibleRect],
                                       owner: self, userInfo: nil))
        setFrameSize(intrinsicContentSize)
    }

    required init?(coder: NSCoder) { fatalError("not used") }

    var segmentCount: Int { labels.count }
    func label(forSegment i: Int) -> String? { labels.indices.contains(i) ? labels[i] : nil }

    private var textFont: NSFont { font ?? NSFont.systemFont(ofSize: NSFont.systemFontSize) }

    private func wordWidth(_ i: Int) -> CGFloat {
        ceil((labels[i] as NSString).size(withAttributes: [.font: textFont]).width)
    }

    override var intrinsicContentSize: NSSize {
        let words = labels.indices.reduce(CGFloat(0)) { $0 + wordWidth($1) + Self.pad * 2 }
        return NSSize(width: words + Self.inset * 2, height: Self.height)
    }

    /// Each segment's rect: its word's width and the same room around it.
    func segmentRects() -> [NSRect] {
        var x = Self.inset
        return labels.indices.map { i in
            let w = wordWidth(i) + Self.pad * 2
            defer { x += w }
            return NSRect(x: x, y: Self.inset, width: w, height: bounds.height - Self.inset * 2)
        }
    }

    func segment(at p: NSPoint) -> Int? {
        segmentRects().firstIndex { $0.insetBy(dx: 0, dy: -Self.inset).contains(p) }
    }

    override func draw(_ dirtyRect: NSRect) {
        let ink = Palette.ink.withAlphaComponent(0.85)
        let track = NSBezierPath(roundedRect: bounds.insetBy(dx: 0.5, dy: 0.5), xRadius: 7, yRadius: 7)
        ink.withAlphaComponent(0.06).setFill()
        track.fill()
        ink.withAlphaComponent(0.12).setStroke()
        track.lineWidth = 1
        track.stroke()
        let rects = segmentRects()
        for (i, r) in rects.enumerated() where i != selectedSegment && (i == hovered || i == pressed) {
            ink.withAlphaComponent(i == pressed ? 0.12 : 0.06).setFill()
            NSBezierPath(roundedRect: r, xRadius: 5, yRadius: 5).fill()
        }
        if rects.indices.contains(selectedSegment) {
            ink.withAlphaComponent(0.22).setFill()
            NSBezierPath(roundedRect: rects[selectedSegment], xRadius: 5, yRadius: 5).fill()
        }
        // A light line between two words, none beside the chosen one.
        ink.withAlphaComponent(0.2).setFill()
        for i in 1..<max(1, rects.count) where i != selectedSegment && i - 1 != selectedSegment {
            let x = (rects[i].minX - 0.5).rounded(.down) + 0.5
            NSRect(x: x - 0.5, y: 7, width: 1, height: bounds.height - 14).fill()
        }
        let attrs: [NSAttributedString.Key: Any] = [.font: textFont, .foregroundColor: ink]
        for (i, r) in rects.enumerated() {
            let word = labels[i] as NSString
            let size = word.size(withAttributes: attrs)
            word.draw(at: NSPoint(x: r.midX - size.width / 2, y: (r.midY - size.height / 2).rounded()), withAttributes: attrs)
        }
    }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func mouseDown(with event: NSEvent) {
        pressed = segment(at: convert(event.locationInWindow, from: nil))
        needsDisplay = true
    }

    override func mouseUp(with event: NSEvent) {
        defer { pressed = nil; needsDisplay = true }
        guard let i = pressed, segment(at: convert(event.locationInWindow, from: nil)) == i else { return }
        select(i)
    }

    /// As a click on segment `i` does (tests, keyboard).
    func select(_ i: Int) {
        guard labels.indices.contains(i), i != selectedSegment else { return }
        selectedSegment = i
        sendAction(action, to: target)
    }

    @objc(mouseMoved:) override func mouseMoved(with event: NSEvent) {
        let now = segment(at: convert(event.locationInWindow, from: nil))
        if now != hovered { hovered = now; needsDisplay = true }
    }

    @objc(mouseExited:) override func mouseExited(with event: NSEvent) {
        hovered = nil
        needsDisplay = true
    }
}
