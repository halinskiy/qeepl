import AppKit
import ObjectiveC

/// Qeepl's own hover words in place of the system tooltip (26.12, variant 1
/// "Terminal" that Kostya picked on the board): the terminal's font, regular
/// weight (the board's medium read too thick), on a small card like the menus,
/// standing right at the pointer and going with it. A grey menu item or a cut
/// name says it at once; close buttons, Send, numbers and a task's circle
/// wait `pause`, so moving across them nothing flickers. A click, a key or a
/// scroll puts it away until the pointer leaves.
///
/// Tracking areas, not the window's mouse-moved events: those go to the first
/// responder, and a focused terminal would hear the pointer from anywhere.
/// System menus (NSMenuItem) keep their own tooltips.
@MainActor
final class HoverTip: NSView {
    struct Words: Equatable {
        var text: String
        var key: String? = nil
        var delay: TimeInterval = 0
    }

    static let shared = HoverTip()
    /// For close buttons, Send, numbers and task circles.
    static let pause: TimeInterval = 0.4
    static let font = NSFont.monospacedSystemFont(ofSize: 12.5, weight: .regular)
    /// The board's offsets: right of the arrow and under it.
    static let offset = CGPoint(x: 14, y: 20)
    static let edge: CGFloat = 8
    static let maxTextWidth: CGFloat = 420
    static let pad = NSSize(width: 10, height: 6)

    private let label = NSTextField(wrappingLabelWithString: "")
    private let keyLabel = NSTextField(labelWithString: "")
    private(set) weak var owner: NSView?
    private(set) var words: Words?
    private var pending: Timer?
    private var watch: Timer?
    private var monitor: Any?
    /// Clicked or typed over: quiet until the pointer leaves it.
    private weak var hushed: NSView?

    private init() {
        super.init(frame: .zero)
        wantsLayer = true
        layer?.backgroundColor = AskCardView.surface.cgColor
        layer?.cornerRadius = 9
        layer?.cornerCurve = .continuous
        layer?.borderWidth = 1
        layer?.zPosition = 10_000
        layer?.borderColor = Palette.ink.withAlphaComponent(0.18).cgColor
        let s = NSShadow()
        s.shadowColor = Palette.shade.withAlphaComponent(0.53)
        s.shadowBlurRadius = 18
        s.shadowOffset = NSSize(width: 0, height: -6)
        shadow = s
        for (l, alpha) in [(label as NSTextField, CGFloat(0.92)), (keyLabel, 0.55)] {
            l.font = Self.font
            l.textColor = Palette.ink.withAlphaComponent(alpha)
            l.isSelectable = false
            l.drawsBackground = false
            addSubview(l)
        }
        label.maximumNumberOfLines = 0
        setAccessibilityElement(false)
    }

    required init?(coder: NSCoder) { fatalError("not used") }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    var isShown: Bool { superview != nil && !isHidden }
    var text: String { label.stringValue }
    var key: String { keyLabel.stringValue }

    // MARK: - From the tracked views

    /// The pointer came in or moved over `view` (`point` in the window, for
    /// tests; else where the pointer is).
    func pointed(at view: NSView, _ point: NSPoint? = nil) {
        guard hushed !== view, let window = view.window else { return }
        let p = point ?? window.mouseLocationOutsideOfEventStream
        let now = view.hoverTipWords(at: view.convert(p, from: nil))
        if owner === view, now == words {
            if isShown { place(at: point) }
            return
        }
        cancel()
        owner = view
        words = now
        guard let now else { return hide() }
        if now.delay <= 0 { return show(at: point) }
        isHidden = true
        let t = Timer(timeInterval: now.delay, repeats: false) { [weak self] _ in
            MainActor.assumeIsolated { self?.show() }
        }
        RunLoop.main.add(t, forMode: .common)
        pending = t
    }

    func left(_ view: NSView) {
        if hushed === view { hushed = nil }
        if owner === view { hide() }
    }

    /// The words of `view` changed while the pointer may be on it.
    func changed(_ view: NSView) {
        guard owner === view else { return }
        words = nil
        pointed(at: view)
    }

    // MARK: - Showing

    func show(at point: NSPoint? = nil) {
        pending?.invalidate()
        pending = nil
        guard let owner, let words, let window = owner.window, let content = window.contentView,
              !owner.isHiddenOrHasHiddenAncestor else { return hide() }
        label.stringValue = words.text
        keyLabel.stringValue = words.key ?? ""
        keyLabel.isHidden = words.key == nil
        let keyWidth = words.key == nil ? 0 : ceil(keyLabel.intrinsicContentSize.width) + 10
        let room = min(Self.maxTextWidth, content.bounds.width - 2 * Self.edge - 2 * Self.pad.width - keyWidth)
        let natural = ceil((words.text as NSString).size(withAttributes: [.font: Self.font]).width) + 4
        let textWidth = max(10, min(natural, room))
        label.preferredMaxLayoutWidth = textWidth
        let textHeight = ceil(label.cell?.cellSize(forBounds: NSRect(x: 0, y: 0, width: textWidth, height: .greatestFiniteMagnitude)).height ?? 17)
        setFrameSize(NSSize(width: textWidth + keyWidth + 2 * Self.pad.width, height: textHeight + 2 * Self.pad.height))
        label.frame = NSRect(x: Self.pad.width, y: Self.pad.height, width: textWidth, height: textHeight)
        keyLabel.frame = NSRect(x: label.frame.maxX + 10, y: Self.pad.height, width: max(0, keyWidth - 10), height: textHeight)
        if superview !== content || content.subviews.last !== self {
            removeFromSuperview()
            content.addSubview(self, positioned: .above, relativeTo: nil)
        }
        isHidden = false
        place(at: point)
        startWatching()
    }

    /// At the pointer: right of it and under it; above it near the bottom,
    /// left of it near the right edge.
    func place(at point: NSPoint? = nil) {
        guard let window, let content = superview else { return }
        let p = point ?? window.mouseLocationOutsideOfEventStream
        let w = frame.width, h = frame.height, room = content.convert(content.bounds, to: nil)
        var x = p.x + Self.offset.x
        var top = p.y - Self.offset.y
        if top - h < room.minY + Self.edge { top = p.y + 10 + h }
        if x + w > room.maxX - Self.edge { x = max(room.minX + Self.edge, p.x - w - 10) }
        setFrameOrigin(content.convert(NSRect(x: x, y: top - h, width: w, height: h), from: nil).origin)
    }

    func hide() {
        cancel()
        owner = nil
        words = nil
        isHidden = true
        removeFromSuperview()
    }

    func hush() {
        hushed = owner
        hide()
    }

    private func cancel() {
        pending?.invalidate()
        pending = nil
        watch?.invalidate()
        watch = nil
        if let monitor { NSEvent.removeMonitor(monitor) }
        monitor = nil
    }

    /// Gone with its view (a menu that closed), or put away by a click, a
    /// key or a scroll.
    private func startWatching() {
        if watch == nil {
            let t = Timer(timeInterval: 0.25, repeats: true) { [weak self] _ in
                MainActor.assumeIsolated {
                    guard let self else { return }
                    guard let owner = self.owner, owner.window != nil, !owner.isHiddenOrHasHiddenAncestor else { return self.hide() }
                }
            }
            RunLoop.main.add(t, forMode: .common)
            watch = t
        }
        if monitor == nil {
            monitor = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown, .otherMouseDown, .scrollWheel, .keyDown]) { [weak self] event in
                MainActor.assumeIsolated { self?.hush() }
                return event
            }
        }
    }
}

/// Receives the tracking area's events for one view.
private final class HoverTipTracker: NSResponder {
    weak var view: NSView?
    override func mouseEntered(with event: NSEvent) { if let view { HoverTip.shared.pointed(at: view) } }
    override func mouseMoved(with event: NSEvent) { if let view { HoverTip.shared.pointed(at: view) } }
    override func mouseExited(with event: NSEvent) { if let view { HoverTip.shared.left(view) } }
}

/// A view's words: for all of it, and for parts of it (a task's circle, a
/// cut name), the part first.
private final class HoverTipBox: NSObject {
    var whole: HoverTip.Words?
    var parts: [(rect: NSRect, words: HoverTip.Words)] = []
    var tracker: HoverTipTracker?
}

private nonisolated(unsafe) var boxKey: UInt8 = 0

extension NSView {
    private var hoverTipBox: HoverTipBox? { objc_getAssociatedObject(self, &boxKey) as? HoverTipBox }

    private func makeHoverTipBox() -> HoverTipBox {
        if let box = hoverTipBox { return box }
        let box = HoverTipBox(), tracker = HoverTipTracker()
        tracker.view = self
        box.tracker = tracker
        objc_setAssociatedObject(self, &boxKey, box, .OBJC_ASSOCIATION_RETAIN_NONATOMIC)
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .mouseMoved, .activeAlways, .inVisibleRect],
                                       owner: tracker, userInfo: nil))
        return box
    }

    /// What `HoverTip` says over the whole view.
    var hoverTipText: String? { hoverTipBox?.whole?.text }
    var hoverTipWords: HoverTip.Words? { hoverTipBox?.whole }
    /// The words of its parts, in order.
    var hoverTipParts: [String] { hoverTipBox?.parts.map(\.words.text) ?? [] }

    /// At `point` (in the view): a part's words, else the whole view's.
    func hoverTipWords(at point: NSPoint) -> HoverTip.Words? {
        guard let box = hoverTipBox else { return nil }
        return box.parts.first { $0.rect.contains(point) }?.words ?? box.whole
    }

    /// Qeepl's hover words in place of `toolTip` (26.12). `key` stands dimmer
    /// after the words (a tool's letter); `delay` for what is clear without
    /// words: `HoverTip.pause`.
    @MainActor
    func setHoverTip(_ text: String?, key: String? = nil, after delay: TimeInterval = 0) {
        toolTip = nil
        let words = text.flatMap { $0.isEmpty ? nil : HoverTip.Words(text: $0, key: key, delay: delay) }
        guard words != hoverTipBox?.whole else { return }
        if words == nil, hoverTipBox == nil { return }
        makeHoverTipBox().whole = words
        HoverTip.shared.changed(self)
    }

    /// Words for a part of the view.
    @MainActor
    func addHoverTip(_ text: String, in rect: NSRect, after delay: TimeInterval = 0) {
        makeHoverTipBox().parts.append((rect, HoverTip.Words(text: text, delay: delay)))
        HoverTip.shared.changed(self)
    }
}
