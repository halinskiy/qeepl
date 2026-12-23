import AppKit
import ObjectiveC

/// A pointing hand over everything clickable (every button
/// shows the hand on hover). A cursor rect alone loses to the window below:
/// tracking areas ignore what covers them, so a terminal or a note under a
/// banner button keeps setting its own I-beam. This sets the hand on entering,
/// on every move and on every cursor update while the pointer is over the
/// control, and gives the cursor back to the view below on leaving.
final class HandCursorTracker: NSObject {
    weak var view: NSView?
    var isActive: () -> Bool = { true }

    private var shows: Bool {
        guard let v = view, v.window != nil, !v.isHiddenOrHasHiddenAncestor, v.alphaValue > 0.01 else { return false }
        return isActive()
    }

    // Explicit selectors: NSTrackingArea sends `mouseEntered:` and friends, and
    // an NSObject (not an NSResponder) would export `mouseEnteredWith:`. macOS 26
    // then raised "unrecognized selector" on every move over a button, which
    // broke the rest of the mouse handling (a tester, 23.11; 0.4.153).
    @objc(mouseEntered:) func mouseEntered(with event: NSEvent) { if shows(at: event) { NSCursor.pointingHand.set() } }
    @objc(mouseMoved:) func mouseMoved(with event: NSEvent) { if shows(at: event) { NSCursor.pointingHand.set() } }
    @objc(cursorUpdate:) func cursorUpdate(with event: NSEvent) { if shows(at: event) { NSCursor.pointingHand.set() } }

    /// Clickable and on top at the pointer: a button under the What's New
    /// panel still gets its tracking events and set the hand over the panel.
    private func shows(at event: NSEvent) -> Bool {
        guard shows, let v = view, let content = v.window?.contentView else { return false }
        let point = content.superview?.convert(event.locationInWindow, from: nil) ?? event.locationInWindow
        guard let hit = content.hitTest(point) else { return false }
        // A parent that takes the clicks for its parts (a chip, a pill) is no cover.
        return hit === v || hit.isDescendant(of: v) || v.isDescendant(of: hit)
    }
    @objc(mouseExited:) func mouseExited(with event: NSEvent) {
        guard let window = view?.window else { return }
        // What lies under the pointer now names the cursor (the header's open
        // hand), the arrow only where nothing does.
        (Self.cursorAt?(window, event.locationInWindow) ?? .arrow).set()
        if let content = window.contentView { window.invalidateCursorRects(for: content) }
    }

    /// The canvas's cursor at a point of its window (set by the canvas).
    static var cursorAt: ((NSWindow, NSPoint) -> NSCursor?)?
}

private var handTrackerKey: UInt8 = 0

/// A view that names the cursor over a point of it (0.4.160): the canvas
/// sets it on every move and swallows the cursor updates of what lies under.
@MainActor
protocol CursorProviding: AnyObject {
    func cursor(atWindowPoint point: NSPoint) -> NSCursor?
}

extension NSView {
    /// Has `showsHandCursor` and is clickable right now.
    var wantsHandCursor: Bool {
        guard let t = objc_getAssociatedObject(self, &handTrackerKey) as? HandCursorTracker else { return false }
        return !isHiddenOrHasHiddenAncestor && alphaValue > 0.01 && t.isActive()
    }
}

extension NSView {
    /// The part of the view a cursor rect may cover, nil when none of it is
    /// seen. A view scrolled out of its clip has a null visible part, and
    /// AppKit throws on a null cursor rect (0.4.339 crashed on a Settings
    /// switch scrolled out of the panel).
    var cursorArea: NSRect? {
        let r = visibleRect.intersection(bounds)
        guard !r.isNull, !r.isEmpty, r.origin.x.isFinite, r.origin.y.isFinite else { return nil }
        return r
    }

    /// The hand over the seen part of the view, if any of it is seen.
    func addHandCursorRect() {
        if let area = cursorArea { addCursorRect(area, cursor: .pointingHand) }
    }
}

extension NSView {
    /// The pointing hand while the pointer is over this view (`active`: only
    /// while it is clickable, e.g. a hover-only button that is shown).
    func showsHandCursor(when active: @escaping () -> Bool = { true }) {
        let tracker = HandCursorTracker()
        tracker.view = self
        tracker.isActive = active
        objc_setAssociatedObject(self, &handTrackerKey, tracker, .OBJC_ASSOCIATION_RETAIN_NONATOMIC)
        addTrackingArea(NSTrackingArea(rect: .zero,
                                       options: [.mouseEnteredAndExited, .mouseMoved, .cursorUpdate, .activeAlways, .inVisibleRect],
                                       owner: tracker, userInfo: nil))
    }
}

/// An NSButton with the pointing hand over it.
final class HandButton: NSButton {
    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        showsHandCursor(when: { [weak self] in self?.isEnabled ?? false })
    }

    required init?(coder: NSCoder) { fatalError("not used") }
}
