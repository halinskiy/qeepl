import AppKit

/// Resizing on a small screen (a tester, 23.11; 0.4.156). Zoomed out on a
/// 13-inch screen a window's edge is a few points wide: a press that missed it
/// by a hair fell on the empty canvas, which hands the click to the app below,
/// and over a terminal the I-beam hid the resize cursor, so there was no sign
/// where to grab. Now a window also takes a resize press up to 8 pt outside its
/// edge (the nearest window wins in a gap), and the resize cursor shows over
/// every window's grips, beating the content's own cursor.
extension CanvasViewController {
    /// How far outside its edges a window still takes a resize press, in world units.
    var outerGrip: CGFloat { min(8 / max(scrollView.magnification, 0.05), 60) }

    /// The window whose edge a canvas point just outside it belongs to: the
    /// nearest within `outerGrip`. Nil inside any window: that window decides.
    func outerGripOwner(at p: NSPoint) -> CanvasWindowView? {
        let wins = canvasWindows.filter { !$0.isLocked && !$0.isClosing && !$0.isHidden }
        if wins.contains(where: { $0.frame.contains(p) }) { return nil }
        let reach = outerGrip
        var best: (window: CanvasWindowView, distance: CGFloat)?
        for w in wins {
            let dx = max(w.frame.minX - p.x, 0, p.x - w.frame.maxX)
            let dy = max(w.frame.minY - p.y, 0, p.y - w.frame.maxY)
            let d = max(dx, dy)
            guard d <= reach else { continue }
            if best == nil || d < best!.distance { best = (w, d) }
        }
        return best?.window
    }

    /// The resize cursor for a point of the canvas window, nil off every grip.
    func canvasGripCursor(atWindowPoint point: NSPoint) -> NSCursor? {
        guard tool != .hand, !spacePanning, !spaceDragging, !overCanvasChrome(point) else { return nil }
        return gripCursorBelowChrome(atWindowPoint: point)
    }

    private func gripCursorBelowChrome(atWindowPoint point: NSPoint) -> NSCursor? {
        let p = worldView.convert(point, from: nil)
        let owner = canvasWindows.last(where: { !$0.isClosing && !$0.isHidden && $0.frame.contains(p) })
            ?? outerGripOwner(at: p)
        return owner?.gripCursor(atWindowPoint: point)
    }

    /// The pointing hand over what can be clicked (`showsHandCursor`, the
    /// rows of the new-note picker) and the open hand over a window's title
    /// bar, closed while it is carried (0.4.160: the hand did not
    /// always show over buttons, and a tester could not tell where a window is
    /// taken to move it). The view under the pointer and its ancestors are
    /// asked, nearest first.
    func contentCursor(atWindowPoint point: NSPoint) -> NSCursor? {
        guard tool != .hand, !spacePanning, !spaceDragging, let content = view.window?.contentView,
              let hit = content.hitTest(content.superview?.convert(point, from: nil) ?? point) else { return nil }
        return cursor(from: hit, atWindowPoint: point)
    }

    private func cursor(from hit: NSView, atWindowPoint point: NSPoint) -> NSCursor? {
        var v: NSView? = hit
        while let c = v {
            if c.wantsHandCursor { return .pointingHand }
            if let p = c as? CursorProviding { return p.cursor(atWindowPoint: point) }
            v = c.superview
        }
        return nil
    }

    /// A panel over the canvas (What's New, Settings, the banner, the tools)
    /// lies at this point: the windows under it have no say about the cursor
    /// there, not even their resize edges.
    func overCanvasChrome(_ point: NSPoint) -> Bool {
        guard let content = view.window?.contentView,
              let hit = content.hitTest(content.superview?.convert(point, from: nil) ?? point) else { return false }
        return !hit.isDescendant(of: worldView)
    }

    /// The canvas's cursor at a point of its window: a resize edge, the hand
    /// over what can be clicked, a view's own (`CursorProviding`); nil where
    /// the canvas has no opinion.
    func canvasCursor(atWindowPoint point: NSPoint) -> NSCursor? {
        if panningFromPlus { return .closedHand }
        guard tool != .hand, !spacePanning, !spaceDragging, let content = view.window?.contentView else { return nil }
        // One hit test for both questions: this runs on every move, twice.
        let hit = content.hitTest(content.superview?.convert(point, from: nil) ?? point)
        // A button of the canvas itself (the plus of an empty cell) beats the
        // resize edge a window keeps a few points outside itself.
        if let hit, hit.isDescendant(of: worldView), hit.enclosingCanvasWindow == nil,
           let own = cursor(from: hit, atWindowPoint: point) {
            return own
        }
        if hit == nil || hit!.isDescendant(of: worldView), let grip = gripCursorBelowChrome(atWindowPoint: point) {
            return grip
        }
        return hit.flatMap { cursor(from: $0, atWindowPoint: point) }
    }

    /// A cursor update from a view something else covers at the pointer: a
    /// terminal under the What's New panel set its I-beam over the panel, and
    /// over a button of it the hand flickered. Tracking areas do not know what
    /// lies over them. Only a cover from outside the owner's own canvas window
    /// counts: inside one window its parts sort the cursor out themselves.
    func coveredCursorUpdate(_ event: NSEvent, at point: NSPoint) -> Bool {
        guard event.type == .cursorUpdate, let area = event.trackingArea,
              let owner = (area.owner as? NSView) ?? (area.owner as? HandCursorTracker)?.view,
              let content = view.window?.contentView,
              let hit = content.hitTest(content.superview?.convert(point, from: nil) ?? point) else { return false }
        if hit === owner || hit.isDescendant(of: owner) { return false }
        let ownerWindow = owner.enclosingCanvasWindow
        return ownerWindow == nil || ownerWindow !== hit.enclosingCanvasWindow
    }

    /// After AppKit handled a mouse event the canvas has the last word about
    /// the cursor. AppKit sets the arrow itself while it routes the entering
    /// and leaving of tracking areas (`_clearOverrideCursorAndSetArrow`), after
    /// every event monitor: whenever views under a resting pointer changed (a
    /// window fell asleep, a picture stood in for it during a pan, a chip
    /// grew), the hand over a button turned into the arrow. The farther out,
    /// the more windows on the screen, the more often (03.12, a real pointer).
    static func settleCursor(after event: NSEvent) {
        switch event.type {
        case .mouseMoved, .mouseEntered, .mouseExited, .cursorUpdate, .leftMouseUp, .rightMouseUp: break
        default: return
        }
        guard let window = event.window as? CanvasAppWindow,
              let canvas = window.contentViewController as? CanvasViewController else { return }
        let point = event.type == .mouseMoved ? event.locationInWindow : window.mouseLocationOutsideOfEventStream
        guard window.contentView?.bounds.contains(point) == true else { return }
        let decided: NSCursor?
        if let last = canvas.lastCursorDecision, last.time == event.timestamp, last.point == point {
            decided = last.cursor
        } else {
            decided = canvas.canvasCursor(atWindowPoint: point)
        }
        if let cursor = decided {
            if NSCursor.current !== cursor || event.type != .mouseMoved { cursor.set() }
        } else if event.type == .cursorUpdate, canvas.coveredCursorUpdate(event, at: point) {
            NSCursor.arrow.set()
        }
    }

    /// Sets the resize cursor over grips on every move and swallows the
    /// content's cursor updates there; leaving a grip gives the cursor back.
    func installGripCursorMonitor() -> Any? {
        HandCursorTracker.cursorAt = { [weak self] window, point in
            guard let self, window === self.view.window else { return nil }
            return self.canvasCursor(atWindowPoint: point)
        }
        return NSEvent.addLocalMonitorForEvents(matching: [.mouseMoved, .cursorUpdate, .flagsChanged]) { [weak self] event in
            guard let self, event.window === self.view.window else { return event }
            if event.type == .mouseMoved { self.wakeRestingWindow(atWindowPoint: event.locationInWindow) }
            // A modifier pressed or let go changes the cursor without a move:
            // Option over Claude's box is the crosshair at once.
            let point = event.type == .flagsChanged
                ? (self.view.window?.mouseLocationOutsideOfEventStream ?? event.locationInWindow) : event.locationInWindow
            let decided = self.canvasCursor(atWindowPoint: point)
            self.lastCursorDecision = (event.timestamp, point, decided)
            if let cursor = decided {
                cursor.set()
                self.gripCursorShown = true
                return event.type == .cursorUpdate ? nil : event
            }
            if self.coveredCursorUpdate(event, at: point) {
                NSCursor.arrow.set()
                return nil
            }
            if self.gripCursorShown {
                self.gripCursorShown = false
                if let window = self.view.window, let content = window.contentView {
                    NSCursor.arrow.set()
                    window.invalidateCursorRects(for: content)
                }
            }
            return event
        }
    }
}
